# ssd-wear-doctor — one-shot check (no admin, ~70 seconds).
#   powershell -NoProfile -ExecutionPolicy Bypass -File ssd-check.ps1 [-SampleSec 60]
# Prints: writes since boot (total + per volume), live write rate vs what processes admit,
# top writers in the sample, RAM / pagefile pressure, and a verdict against a daily target.
param([int]$SampleSec = 60, [double]$TargetGBPerDay = 100)

$ErrorActionPreference = 'SilentlyContinue'
$SampleSec = [math]::Max(5, $SampleSec)
function Get-DiskW { [double](Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk -Filter "Name='_Total'").DiskWriteBytesPersec }

$os = Get-CimInstance Win32_OperatingSystem
$upH = [math]::Max(0.1, ((Get-Date) - $os.LastBootUpTime).TotalHours)
$total = (Get-DiskW) / 1GB
"== Since last full boot ({0:N1} h ago, includes sleep/hibernate)" -f $upH
if ($upH -lt 1) { "   (booted less than an hour ago: the per-day projection below is rough)" }
"   Written: {0:N1} GB  = {1:N1} GB/h  = ~{2:N0} GB per 24 h" -f $total, ($total / $upH), ($total / $upH * 24)
Get-CimInstance Win32_PerfRawData_PerfDisk_LogicalDisk | Where-Object Name -match '^[A-Z]:$' | ForEach-Object { "   {0} {1:N1} GB" -f $_.Name, ($_.DiskWriteBytesPersec / 1GB) }
$disks = @(Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk | Where-Object Name -ne '_Total')
if ($disks.Count -gt 1) { "   Note: {0} physical disks ({1}); the total includes all of them (HDD, USB too)." -f $disks.Count, (($disks | ForEach-Object Name) -join '; ') }
$po = (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).PagesOutputPersec * 4KB / 1GB
"   Page-out (upper bound of pagefile writes): {0:N1} GB" -f $po
"   (With Fast Startup on, 'Shut down' keeps the boot time and these counters; only Restart resets them.)"

"== Sampling $SampleSec s ..."
$a = @{}; Get-CimInstance Win32_Process | ForEach-Object { $a["$($_.ProcessId)|$($_.Name)"] = [double]$_.WriteTransferCount }
$d0 = Get-DiskW
Start-Sleep -Seconds $SampleSec
$d1 = Get-DiskW
$rows = Get-CimInstance Win32_Process | ForEach-Object {
    $k = "$($_.ProcessId)|$($_.Name)"
    $base = if ($a.ContainsKey($k)) { $a[$k] } else { 0 }
    [pscustomobject]@{ Process = $_.Name; PID = $_.ProcessId; MB = [math]::Round([math]::Max(0, [double]$_.WriteTransferCount - $base) / 1MB, 1); Command = ("$($_.CommandLine)" -replace '\s+', ' ') }
}
$diskMB = [math]::Max(0, $d1 - $d0) / 1MB
$claimed = ($rows | Measure-Object MB -Sum).Sum
if (-not $claimed) { $claimed = 0 }
"   Disk wrote {0:N0} MB ({1:N1} GB/h). Processes admit {2:N0} MB." -f $diskMB, ($diskMB / 1024 * 3600 / $SampleSec), $claimed
if ($diskMB -gt 50 -and $claimed -lt $diskMB * 0.5) { "   -> Most writes are not charged to a live process: see references/measurement.md" }
if ($claimed -gt $diskMB * 1.5 -and $claimed -gt 50) { "   -> Processes admit MORE than the disk wrote: network/IPC is being counted (typical for browsers)." }
$rows | Where-Object MB -gt 1 | Sort-Object MB -Descending | Select-Object -First 10 Process, PID, MB, @{ n = 'Command'; e = { $_.Command.Substring(0, [math]::Min(90, $_.Command.Length)) } } | Format-Table -AutoSize | Out-String -Width 200

"== Memory"
$commit = (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).CommittedBytes / 1GB
"   RAM {0:N1} GB, free {1:N1} GB, committed {2:N1} GB" -f ($os.TotalVisibleMemorySize / 1MB), ($os.FreePhysicalMemory / 1MB), $commit
Get-CimInstance Win32_PageFileUsage | ForEach-Object { "   Pagefile {0}: size {1} MB, in use {2} MB, peak {3} MB" -f $_.Name, $_.AllocatedBaseSize, $_.CurrentUsage, $_.PeakUsage }
if ($commit -gt $os.TotalVisibleMemorySize / 1MB) { "   -> Commit exceeds RAM: the pagefile is being used. Fewer heavy apps or more RAM cuts writes." }

"== Verdict"
$perDay = $total / $upH * 24
if ($perDay -le $TargetGBPerDay) { "   OK: ~{0:N0} GB/day <= target {1} GB/day." -f $perDay, $TargetGBPerDay }
else { "   HIGH: ~{0:N0} GB/day > target {1} GB/day. Install the logger (install-logger.ps1) and read references/causes.md." -f $perDay, $TargetGBPerDay }
"   Lifetime total host writes: CrystalDiskInfo or 'smartctl -a' (smartmontools)."
"   % used only (admin): Get-PhysicalDisk | Get-StorageReliabilityCounter | fl Wear,PowerOnHours  (not filled on every drive)"
