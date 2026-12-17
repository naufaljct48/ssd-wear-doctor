# ssd-wear-doctor — summarise the logger CSV.
#   powershell -NoProfile -ExecutionPolicy Bypass -File ssd-report.ps1                 # today
#   powershell -NoProfile -ExecutionPolicy Bypass -File ssd-report.ps1 -Date 20261218  # one day
#   powershell -NoProfile -ExecutionPolicy Bypass -File ssd-report.ps1 -Days 7         # last 7 days
#   powershell -NoProfile -ExecutionPolicy Bypass -File ssd-report.ps1 -Minutes        # + per-minute timeline of bursts
param(
    [string]$Date = (Get-Date -f yyyyMMdd),
    [int]$Days = 0,
    [int]$Top = 15,
    [switch]$Minutes,
    [double]$TargetGBPerDay = 100,
    [string]$LogDir = (Join-Path $env:USERPROFILE 'ssd-wear-log')
)

function Sum-MB($rows) { $s = ($rows | Measure-Object mb -Sum).Sum; if ($s) { $s } else { 0 } }

function Show-Day([string]$file) {
    $rows = Import-Csv $file
    if (-not $rows) { return }
    $diskRows = @($rows | Where-Object name -eq '_DISK')
    $disk = Sum-MB $diskRows
    $page = Sum-MB ($rows | Where-Object name -eq '_PAGEOUT')
    $first = ($rows | Select-Object -First 1).time; $last = ($rows | Select-Object -Last 1).time
    $span = [math]::Max(0.01, ([datetime]$last - [datetime]$first).TotalHours)
    # Hours the machine was actually awake: sum of gaps between logger ticks, ignoring gaps
    # longer than 2 minutes (sleep, hibernate, shutdown).
    $awake = 0.0
    for ($i = 1; $i -lt $diskRows.Count; $i++) {
        $gap = ([datetime]$diskRows[$i].time - [datetime]$diskRows[$i - 1].time).TotalSeconds
        if ($gap -gt 0 -and $gap -le 120) { $awake += $gap }
    }
    $awake = [math]::Max(0.01, $awake / 3600)

    "=== {0}  ({1} -> {2}: {3:N1} h span, {4:N1} h awake)" -f (Split-Path $file -Leaf), $first, $last, $span, $awake
    "Physical disk writes : {0:N1} GB  ({1:N1} GB per awake hour)" -f ($disk / 1024), ($disk / 1024 / $awake)
    "Page-out (upper bound of pagefile writes): {0:N1} GB" -f ($page / 1024)
    $rows | Where-Object { $_.name -like '_DISK_*' } | Group-Object name | ForEach-Object {
        $vol = $_.Name.Substring(6)
        $dv = (Sum-MB $_.Group) / 1024
        $pg = (Sum-MB ($rows | Where-Object name -eq "_NTFS_${vol}_PG")) / 1024
        # _NP = logs written before the cached / non-cached split.
        $npc = (Sum-MB ($rows | Where-Object { $_.name -eq "_NTFS_${vol}_NPC" -or $_.name -eq "_NTFS_${vol}_NP" })) / 1024
        $npnc = (Sum-MB ($rows | Where-Object name -eq "_NTFS_${vol}_NPNC")) / 1024
        "  volume {0}: disk {1:N1} GB | NTFS paging {2:N1}, app cached {3:N1}, app direct {4:N1} GB" -f $vol, $dv, $pg, $npc, $npnc
        $gap = $dv - [math]::Max($pg + $npnc, $npc)
        if ($dv -gt 1 -and $gap -gt $dv * 0.5) {
            # Pagefile writes bypass the NTFS counters; page-out is their upper bound.
            if ($page / 1024 -ge $gap * 0.7) { "    -> most of ${vol}: writes look like pagefile (page-out {0:N1} GB): RAM pressure, see causes.md -> Memory." -f ($page / 1024) }
            else { "    -> most of ${vol}: writes did not go through NTFS file writes: look below NTFS (VSS snapshots, volume/encryption driver, virtual disks)." }
        }
    }

    $procs = @($rows | Where-Object { $_.name -notlike '_*' } | Group-Object name | ForEach-Object {
        [pscustomobject]@{ Process = $_.Name; GB = [math]::Round((Sum-MB $_.Group) / 1024, 2); Example = ($_.Group | Sort-Object { [double]$_.mb } -Descending | Select-Object -First 1).command }
    } | Sort-Object GB -Descending)
    $sum = ($procs | Measure-Object GB -Sum).Sum
    if (-not $sum) { $sum = 0 }
    "Sum of per-process writes: {0:N1} GB (browsers/Electron overstate: network + IPC are counted)" -f $sum
    if ($disk -gt 0 -and $sum * 1024 -lt $disk * 0.5) {
        "WARNING: more than half of the disk writes are not charged to any live process."
        "         Likely: memory-mapped files flushed by the kernel, very short-lived processes, or pagefile."
        "         See references/measurement.md -> 'Windows: what the counters miss'."
    }

    $bursts = $rows | Where-Object { $_.name -like '_BURST_CPU:*' }
    if ($bursts) {
        "Write bursts: {0} intervals. CPU users during bursts (hint only):" -f (($bursts | Select-Object -ExpandProperty time -Unique).Count)
        $bursts | Group-Object { $_.name.Substring(11) } | ForEach-Object { [pscustomobject]@{ Process = $_.Name; Times = $_.Count; CpuSec = [math]::Round((Sum-MB $_.Group), 1) } } | Sort-Object Times -Descending | Select-Object -First 8 | Format-Table -AutoSize | Out-String -Width 200
    }

    if ($procs.Count -gt 0) { $procs | Select-Object -First $Top | Format-Table -AutoSize | Out-String -Width 220 }
    else { "   (no process wrote >= the logger's MinMB in one go)" }

    if ($Minutes) {
        "Per-minute timeline (minutes with > 500 MB written):"
        $tl = @($rows | Group-Object { ([datetime]$_.time).ToString('HH:mm') } | ForEach-Object {
            $g = $_.Group
            $d = Sum-MB ($g | Where-Object name -eq '_DISK')
            $claimed = Sum-MB ($g | Where-Object { $_.name -notlike '_*' })
            $vols = ($g | Where-Object { $_.name -like '_DISK_*' } | Group-Object name | ForEach-Object { "$($_.Name.Substring(6))=$([math]::Round((Sum-MB $_.Group)))" }) -join ' '
            [pscustomobject]@{ Minute = $_.Name; DiskMB = [math]::Round($d); ClaimedMB = [math]::Round($claimed); Volumes = $vols }
        } | Where-Object { $_.DiskMB -gt 500 })
        if ($tl.Count -gt 0) { $tl | Format-Table -AutoSize | Out-String -Width 200 } else { "   (none)" }
    }
}

if ($Days -gt 0) {
    Get-ChildItem $LogDir -Filter 'writes-*.csv' | Sort-Object Name | Select-Object -Last $Days | ForEach-Object { Show-Day $_.FullName }
} else {
    $f = Join-Path $LogDir "writes-$Date.csv"
    if (Test-Path $f) { Show-Day $f } else { "No log for $Date in $LogDir. Is the logger running? Get-CimInstance Win32_Process | ? CommandLine -like '*ssd-log.ps1*'" }
}

$b = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$d = (Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk -Filter "Name='_Total'").DiskWriteBytesPersec
$h = [math]::Max(0.1, ((Get-Date) - $b).TotalHours)
"Since last full boot {0} (includes sleep): {1:N1} GB written ({2:N1} GB/h). Your target: <= {3} GB/day." -f $b, ($d / 1GB), (($d / 1GB) / $h), $TargetGBPerDay
$n = @(Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk | Where-Object Name -ne '_Total').Count
if ($n -gt 1) { "Note: $n physical disks; the _DISK totals include all of them (HDD, USB too). Per-volume lines above are exact." }
