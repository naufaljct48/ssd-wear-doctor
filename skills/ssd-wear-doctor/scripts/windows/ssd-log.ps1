# ssd-wear-doctor — disk write logger for Windows. No admin rights needed.
#
# Every $IntervalSec seconds it appends to <LogDir>\writes-YYYYMMDD.csv:
#   _DISK        MB physically written to disk (all physical disks, pagefile, kernel)
#   _DISK_<X>    MB written to volume X: (C, D, ...)
#   _PAGEOUT     MB of RAM pages written out (upper bound for pagefile writes)
#   _NTFS_<X>_PG    NTFS paging writes on volume X: data flushed by the cache/memory manager
#   _NTFS_<X>_NPC   NTFS non-paging CACHED writes: what applications handed to the file cache
#   _NTFS_<X>_NPNC  NTFS non-paging NON-CACHED writes: direct (unbuffered) application writes
#                A buffered write shows up in NPC first and again in PG when it is flushed, so
#                never add PG and NPC together; compare each with _DISK_<X>.
#   <process>    MB written by that process (Win32_Process.WriteTransferCount delta)
#   _BURST_CPU:<process>  on a burst (>= BurstMB in one interval): the 5 processes that
#                used the most CPU seconds in that interval (value column = CPU seconds).
#                A hint only — a pure writer uses little CPU.
#
# Small deltas are not lost: a counter's baseline only moves when a row is written, so a
# process writing 1 MB every interval shows up as one 2 MB row every second interval.
#
# Caveats (see references/measurement.md):
#   * WriteTransferCount counts ALL write I/O of a process, including network and pipes.
#     Chromium browsers and Electron apps look 3-5x bigger than their real disk writes.
#   * Some disk writes are charged to no process at all (memory-mapped files flushed by
#     the kernel, NTFS zero-fill, hibernation). Compare the process sum with _DISK.
#
# One copy per user: a second instance exits immediately.

param(
    [int]$IntervalSec = 10,
    [double]$MinMB = 2,
    # 80 MB in 10 s ~ 500 MB/min, the same threshold ssd-report.ps1 -Minutes uses.
    [double]$BurstMB = 80,
    [int]$KeepDays = 14,
    [string]$LogDir = (Join-Path $env:USERPROFILE 'ssd-wear-log')
)

$ErrorActionPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $LogDir | Out-Null

$mutex = New-Object System.Threading.Mutex($false, 'Local\ssd-wear-doctor-logger')
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { exit 0 }

function Clean-Field([string]$s, [int]$max = 140) {
    $s = $s -replace '[\r\n,"]', ' '
    if ($s.Length -gt $max) { $s = $s.Substring(0, $max) }
    $s
}

# Returns the delta in MB to log (or $null), and moves the baseline only when it logs.
# A counter that went backwards (reboot of the counter, PID reuse) restarts its baseline.
function Step-Counter([hashtable]$prev, [string]$key, [double]$now, [double]$minMB) {
    if (-not $prev.ContainsKey($key) -or $now -lt $prev[$key]) { $prev[$key] = $now; return $null }
    $d = ($now - $prev[$key]) / 1MB
    if ($d -lt $minMB) { return $null }
    $prev[$key] = $now
    return $d
}

$prevSys = @{}
$prevVol = @{}
$prevNtfs = @{}
$prevProc = @{}
$prevCpu = $null
$firstPass = $true

while ($true) {
    $now = Get-Date
    $out = Join-Path $LogDir ("writes-{0}.csv" -f $now.ToString('yyyyMMdd'))
    if (-not (Test-Path $out)) {
        'time,name,pid,mb,command' | Set-Content -Encoding utf8 $out
        Get-ChildItem $LogDir -Filter 'writes-*.csv' | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -Force
    }
    $ts = $now.ToString('s')
    $lines = New-Object System.Collections.Generic.List[string]

    # A failed CIM query returns $null: skip that counter this round instead of treating it as 0.
    $burst = $false
    $diskObj = Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk -Filter "Name='_Total'"
    if ($diskObj) {
        $d = Step-Counter $prevSys '_DISK' ([double]$diskObj.DiskWriteBytesPersec) 0
        if ($null -ne $d) {
            $burst = $d -ge $BurstMB
            $lines.Add("$ts,_DISK,0,$([math]::Round($d, 1)),")
        }
    }
    $memObj = Get-CimInstance Win32_PerfRawData_PerfOS_Memory
    if ($memObj) {
        $d = Step-Counter $prevSys '_PAGEOUT' ([double]$memObj.PagesOutputPersec * 4096) 0
        if ($null -ne $d) { $lines.Add("$ts,_PAGEOUT,0,$([math]::Round($d, 1)),") }
    }

    foreach ($v in Get-CimInstance Win32_PerfRawData_PerfDisk_LogicalDisk) {
        if ($v.Name -notmatch '^[A-Z]:$') { continue }
        $d = Step-Counter $prevVol $v.Name ([double]$v.DiskWriteBytesPersec) 0.1
        if ($null -ne $d) { $lines.Add("$ts,_DISK_$($v.Name.TrimEnd(':')),0,$([math]::Round($d, 1)),") }
    }

    # NTFS view of the same writes, per volume (no admin). If a volume's disk counter is far
    # above all of them, the writer sits below NTFS (snapshot, volume driver, encryption).
    $ntfs = @{}
    foreach ($n in Get-CimInstance Win32_PerfRawData_Counters_NtfsBucketizedPerformance) {
        if ($n.Name -notmatch '^([A-Z]): \| Write: (Paging|NonPaging), (Cached|NonCached)') { continue }
        $kind = if ($Matches[2] -eq 'Paging') { 'PG' } elseif ($Matches[3] -eq 'Cached') { 'NPC' } else { 'NPNC' }
        $k = "_NTFS_$($Matches[1])_$kind"
        $ntfs[$k] = [double]$ntfs[$k] + [double]$n.Value3Totalbytesforalloperations
    }
    foreach ($k in $ntfs.Keys) {
        $d = Step-Counter $prevNtfs $k $ntfs[$k] 0.1
        if ($null -ne $d) { $lines.Add("$ts,$k,0,$([math]::Round($d, 1)),") }
    }

    $procs = @(Get-CimInstance Win32_Process)
    if ($procs.Count -gt 0) {
        $cpuNow = @{}
        foreach ($p in $procs) { $cpuNow["$($p.ProcessId)|$($p.Name)"] = [double]$p.KernelModeTime + [double]$p.UserModeTime }
        if ($burst -and $prevCpu) {
            $cpuNow.GetEnumerator() | ForEach-Object {
                $base = if ($prevCpu.ContainsKey($_.Key)) { $prevCpu[$_.Key] } else { 0 }
                [pscustomobject]@{ Key = $_.Key; Sec = [math]::Max(0, ($_.Value - $base) / 1e7) }
            } | Where-Object { $_.Key -notlike '0|*' } | Sort-Object Sec -Descending | Select-Object -First 5 | ForEach-Object {
                $id, $nm = $_.Key.Split('|', 2)
                $cmd = Clean-Field "$(($procs | Where-Object ProcessId -eq ([int]$id)).CommandLine)"
                $lines.Add("$ts,_BURST_CPU:$(Clean-Field $nm 60),$id,$([math]::Round($_.Sec, 1)),$cmd")
            }
        }
        $prevCpu = $cpuNow

        $alive = @{}
        foreach ($p in $procs) {
            $key = "$($p.ProcessId)|$($p.Name)"
            $alive[$key] = $true
            $w = [double]$p.WriteTransferCount
            # First pass: baseline only. Later: a process we have not seen counts from zero.
            if (-not $prevProc.ContainsKey($key)) { $prevProc[$key] = if ($firstPass) { $w } else { 0 } }
            $d = Step-Counter $prevProc $key $w $MinMB
            if ($null -ne $d) {
                $lines.Add("$ts,$(Clean-Field $p.Name 60),$($p.ProcessId),$([math]::Round($d, 1)),$(Clean-Field "$($p.CommandLine)")")
            }
        }
        foreach ($k in @($prevProc.Keys)) { if (-not $alive.ContainsKey($k)) { $prevProc.Remove($k) } }
        $firstPass = $false
    }

    if ($lines.Count -gt 0) { Add-Content -Encoding utf8 -Path $out -Value $lines }

    Start-Sleep -Seconds $IntervalSec
}
