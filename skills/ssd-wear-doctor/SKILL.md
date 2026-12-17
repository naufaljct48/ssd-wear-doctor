---
name: ssd-wear-doctor
description: Find out what is wearing out an SSD and cut it, with measurements instead of guesses. Use when the user asks about SSD health / wear / "Percentage Used" / TBW / CrystalDiskInfo or smartctl numbers, says the disk writes too much or the laptop swaps, or before heavy write workloads on a developer machine (full test suites, many parallel AI agents, big builds, VMs). Works on Windows without admin rights (scripts included); Linux and macOS recipes in the references.
---

# SSD wear doctor

Goal: a **named writer with numbers** (GB/day before and after a fix), never a list of generic tips.
Every claim you make must come from a measurement on THIS machine, or be labelled "not verified".

## 0. Ground rules
- Script paths below (`scripts/...`, `references/...`) are relative to THIS skill's folder (the one
  containing this `SKILL.md`), not to the user's project.
- Read-only first. Never change system settings, databases, browsers or the registry without the
  user's OK. Never suggest disabling TRIM, the pagefile, database durability or the antivirus as a
  first step (see `references/causes.md` -> Myths).
- Per-process counters lie in both directions (`references/measurement.md`):
  browsers/Electron look 3-5x bigger (network + IPC counted); kernel-side writes (memory-mapped
  files, filesystem work, snapshots, virtual disks) are charged to nobody. Always compare the sum of
  processes with the physical-disk counter.
- Units: drives are rated in decimal TB (TBW). NVMe "Data Units Written" x 512,000 bytes.

## 1. Size the problem (2 minutes)
Windows (no admin):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/windows/ssd-check.ps1
```
Linux / macOS: `scripts/linux/ssd-check.sh`, `scripts/macos/ssd-check.sh` (read the header first).

Then get SMART from the user (needs admin/root, or CrystalDiskInfo / smartctl):
`Percentage Used`, `Data Units Written`, `Power On Hours`, `Available Spare`, `Media Errors`.
- GB written per power-on hour = Data Units Written x 512,000 / 1e9 / Power On Hours.
- Healthy developer laptop: well under 100 GB/day. Remaining life = (rated TBW - written) / rate.
- `references/faq.md` explains what the health % means (50% is not a failure; watch Available Spare
  and Media Errors instead).

## 2. Log for a normal working day
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/windows/install-logger.ps1   # starts now + at logon
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/windows/ssd-report.ps1 -Minutes   # next day
```
The logger (10 s samples, ~2% of one core, ~100 MB RAM) records physical disk, each volume, NTFS
writes per volume (paging = flushed, app-cached, app-direct), page-out, every process that wrote >= 2 MB, and the top CPU
users during write bursts.

## 3. Attribute
Read the report in this order and stop at the first that explains most of the GB:
1. **Process sum ~= disk** -> the top process rows are your writers. Open `references/causes.md`.
2. **Disk >> process sum, NTFS paging ~= disk** -> memory-mapped or cached writes flushed by the
   kernel. Find the files: Resource Monitor (admin) -> Disk -> sort by Write, during a burst.
3. **Disk >> NTFS (both paging and non-paging)** -> the writer is below NTFS: VSS snapshots,
   volume/encryption drivers, virtual disks (WSL2/Hyper-V/emulators). Use WPR (admin).
4. **Page-out high** -> RAM pressure. Fix memory, not the disk.
5. **Bursts only** -> correlate burst minutes with what was running (`-Minutes` timeline,
   `_BURST_CPU` rows), then reproduce: start the suspect for 3 minutes while running
   `ssd-check.ps1 -SampleSec 180`.
Admin recipes (Resource Monitor, Process Monitor, WPR/WPA): `references/measurement.md`.

## 4. Fix, then prove it
For each writer: apply the smallest fix from `references/causes.md`, re-measure the SAME workload
(same command, same duration) and report **before -> after** in MB or GB/day. No before/after
numbers = not fixed.

## 5. Report
Short table: writer | evidence (counter + numbers) | GB/day | fix | after. Then what is still
unexplained, and the next measurement that would explain it.

## Known big wins on developer machines (details + verification in references)
- Test suites that rebuild the database every run (Laravel `RefreshDatabase` replays every
  migration): measured 1,050 MB -> 167 MB per run with a schema dump -> `references/laravel-tests.md`.
- Too little RAM for the number of agents/IDEs/browsers -> pagefile writes.
- Chat/web apps with IndexedDB/LevelDB compaction kept open all day.
- Game launchers / emulators / download managers writing whole files repeatedly.
- One shared build-cache dir instead of one per worktree (Rust `target`, Gradle, node_modules).
