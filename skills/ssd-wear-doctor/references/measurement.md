# Measuring disk writes without fooling yourself

Four different numbers exist. Do not mix them:

| Layer | Windows (no admin) | Linux | macOS |
|---|---|---|---|
| What apps asked to write | `Win32_Process.WriteTransferCount` / `\Process(*)\IO Write Bytes/sec` | `/proc/<pid>/io` `wchar` | Activity Monitor -> Disk -> Bytes Written |
| What the filesystem did | `Win32_PerfRawData_Counters_NtfsBucketizedPerformance` (per volume, paging / non-paging) | `/proc/<pid>/io` `write_bytes`, `/proc/vmstat` | `fs_usage -f filesys` (root) |
| What reached the disk | `Win32_PerfRawData_PerfDisk_PhysicalDisk` / `LogicalDisk` `DiskWriteBytesPersec` (cumulative since boot) | `/sys/block/<dev>/stat` field 7 x 512 | `ioreg -r -c IOBlockStorageDriver -l` -> Statistics -> Bytes (Write) |
| What the SSD received | SMART Data Units Written (admin, CrystalDiskInfo, `smartctl`) | `smartctl -A`, `nvme smart-log` (root) | `smartctl -A` if the controller supports it |

The SSD's own NAND writes (write amplification, garbage collection) sit below all of these and are
only visible in vendor SMART fields, if at all.

## Windows: what the counters miss (verified on Windows 11)

| Test | Physical disk | NTFS | Process counter |
|---|---|---|---|
| FileStream writes 512 MB to D: | 512 MB | 512 MB app-cached + 512 MB paging (1,024 if you wrongly add them) | 512 MB |
| MySQL 8 runs 702 migrations (after the redo log was enlarged) | 675 MB | 672 MB | ~780 MB |
| Browser, one minute idle-ish | small | small | 3-5x more than the disk wrote |

- **Overcount:** `WriteTransferCount` includes network sockets, pipes and device I/O. Chromium
  browsers and Electron apps (WhatsApp Web, Slack, Teams, VS Code...) inflate it a lot.
- **Undercount ("writes nobody admits to"):** stores through memory-mapped files, cache-manager
  lazy writes, NTFS metadata/zero-fill, VSS snapshot copy-on-write, BitLocker conversion,
  hibernation / Fast Startup, virtual disks (WSL2/Hyper-V/Android emulators) are flushed by the
  kernel and are not charged to the process that caused them. `System` (PID 4) does not reliably
  show them either. Sources: Microsoft docs on [file caching](https://learn.microsoft.com/en-us/windows/win32/fileio/file-caching),
  [FlushViewOfFile](https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-flushviewoffile),
  [IO_COUNTERS](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-io_counters);
  that file, network and device I/O are all counted is stated in the PerfMon help text of
  `\Process(*)\IO Write Bytes/sec` (`typeperf -qx Process` / Performance Monitor -> Show description).
- **Sampling:** a process that lives less than one sampling interval can vanish between two
  samples. The logger counts new PIDs from zero, which catches anything that lives >= 1 interval.
  Builds are the typical case: `cargo`/`rustc`, `go build`, compilers and linkers start one short
  process per crate or package, so per-process rows undercount them. Measure a build as a window:
  `ssd-check.ps1 -SampleSec <build seconds>` started just before the build; the disk total is exact.

### Reading the NTFS counters (no admin)
`Win32_PerfRawData_Counters_NtfsBucketizedPerformance`, instances like `D: | Write: Paging, NonCached, Sync`,
property `Value3Totalbytesforalloperations` (cumulative bytes). The logger sums them per volume into
three rows:
- `_NTFS_<X>_NPC` (NonPaging, Cached) = buffered application writes into the file cache.
- `_NTFS_<X>_NPNC` (NonPaging, NonCached) = direct (unbuffered) application writes: databases, VM disks.
- `_NTFS_<X>_PG` (Paging) = what the cache/memory manager flushed to disk (also memory-mapped files). NOT the pagefile:
  NTFS paging I/O happens with `Memory\Pages Output` at zero.
- A buffered write appears in NPC and later in PG. Never add those two; compare each with the volume's disk counter.

| Pattern during a burst | Meaning |
|---|---|
| Process sum ~= disk | Ordinary writer; the top process is it |
| NTFS paging ~= disk, processes low | Memory-mapped / cached files flushed by the kernel |
| NTFS non-paging non-cached ~= disk | Direct (unbuffered) writer: databases, VM disks |
| Disk >> NTFS paging and non-paging | Below NTFS: snapshot, volume/encryption driver, raw disk |
| Page-out ~= disk | RAM pressure (pagefile) |

Units: the Windows scripts divide by 1024 (MiB/GiB); drive ratings (TBW) and the Linux/macOS
scripts use 1000. 1 GiB = 1.074 GB, a 7% difference that does not change any conclusion.

Linux note: `write_bytes` is counted when a page is dirtied; a temporary file deleted before it is
flushed still counts there and again in `cancelled_write_bytes`. Subtract the latter.

## Admin tools that name the FILE (Windows)
1. **Resource Monitor** (`resmon`, run as admin) -> Disk tab -> Disk Activity -> sort by
   *Write (B/sec)*. Shows process + file for the last minute. Easiest; keep it open during a burst.
2. **Process Monitor** (Sysinternals). Filter `Operation is WriteFile` + `Path begins with D:\` (or the
   suspect process). Enable *Advanced Output* to see paging I/O by the kernel. Tools -> File Summary
   gives bytes per file.
3. **Windows Performance Recorder** (built in):
   ```
   wpr -start DiskIO -start FileIO -filemode
   ... reproduce 3-10 minutes ...
   wpr -stop %USERPROFILE%\io.etl
   ```
   Open in Windows Performance Analyzer (Microsoft Store / ADK) -> Storage -> Disk Usage ->
   group by Process, then Path Name. Traces grow ~100-200 MB/minute; keep them short.

## Linux
```bash
# whole device, 60 s
d=nvme0n1; a=$(awk '{print $7}' /sys/block/$d/stat); sleep 60; b=$(awk '{print $7}' /sys/block/$d/stat)
echo "$(( (b-a)*512/1000000 )) MB in 60 s"
# per process (root for other users' processes)
sudo iotop -aoP        # accumulated, only processes doing I/O
pidstat -d 10          # sysstat
```
`write_bytes` in `/proc/<pid>/io` is charged when a page is dirtied, including shared mmap writes
(kernel `Documentation/filesystems/proc.rst`); rewriting an already-dirty page is not charged again.
Do not add `dm-*`, partitions and the disk together: the same write appears at every layer.

## macOS
- Activity Monitor -> Disk -> Bytes Written (per process).
- `sudo fs_usage -w -f diskio -t 30` -> process, file and size of each disk I/O.
- `vm_stat 1` and `sysctl vm.swapusage` for swap.
- `iostat` on macOS reports combined read+write in `MB/s`; do not quote it as writes.
- Do not disable System Integrity Protection to measure an SSD.
