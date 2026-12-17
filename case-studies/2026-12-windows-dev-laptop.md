# Case study: a Windows developer laptop writing ~600 GB/day

Machine: Windows 11, 16 GB RAM, one 512 GB QLC NVMe SSD (C: and D: are partitions of it).
Workload: Laravel + MySQL 8 (local stack), several AI coding agents in parallel running tests,
Rust builds, two Chromium browsers, a chat web app, an Android emulator installed.

## Starting point (SMART, CrystalDiskInfo)
| Field | Value |
|---|---|
| Power On Hours | 1,005 |
| Host writes | 37,354 GB |
| Host reads | 22,663 GB (writes > reads: unusual for a laptop) |
| Percentage Used | 11% (health 89%) |
| Available Spare | 100% |
| Media errors / Critical warning | 0 / 0 |
| Unsafe shutdowns | 49 |

37 GB per powered hour. Rated endurance for this model is not published clearly (150 or 300 TBW in
different sources). At 150 TBW: a few hundred powered days left at this rate.

## What we measured (17 Dec 2026, no admin rights)
- Physical-disk counter: 588 GB in 23.6 h since boot, then ~620 GB per 24 h. C: and D: about equal.
- Sum of per-process writes of live processes: only ~4% of that at first; with a 10 s logger ~20%.

### 1. Tests rebuilding the database: VERIFIED fix
- One phpunit run of one file: `mysqld` wrote 1,050 MB in 68 s, almost all from replaying 702
  migrations (`RefreshDatabase` -> `migrate:fresh` in every new process).
- Cross-checked at volume level: one full migration = ~900 MB on disk, matching `mysqld`.
- Binlog history: 40-130 full rebuilds per normal day, 1,269 on the heaviest day.
- Fix: schema dump including rows that migrations seed (see `references/laravel-tests.md`).
- After: **167 MB and 7 s** per run. Full suite (13,722 tests): failure list identical with and
  without the dump.
- But: MySQL's lifetime redo (file counter ~323,000 x 3.2 MB ~ 1 TB) puts MySQL at roughly 1-3 TB of
  the 37 TB. Tests were wasteful, not the main cause. On the day before the investigation there were
  only 10 rebuilds.

### 2. MySQL settings: changed, after not measured yet
`performance_schema` during a test run: data files 40%, redo 38%, doublewrite 22%, binlog 0.1%.
Changed (dynamic, persisted): `innodb_redo_log_capacity` 100 MB -> 1 GB, `innodb_flush_log_at_trx_commit=2`,
`sync_binlog=0`, unused `key_buffer_size` 256 MB -> 8 MB (RAM). Kept: binlog (recovery), doublewrite
(this machine has unsafe shutdowns).

### 3. Game launcher: MEASURED
An unsigned PyInstaller launcher for a Flash-emulated game wrote 7.7 GB in its first 10 minutes
(peak 4.8 GB/min at volume level), downloading and unpacking the game on start.

### 4. Pagefile: MEASURED
Commit 18-19 GB on 15.7 GB RAM; page-out up to 42-55 GB since boot. Several agents + two browsers
+ database + IDE. Pagefile stays on (disabling it crashes apps).

### 5. Browsers: smaller than they look
Per-process counters claimed several GB/hour for the browser and the chat web app. Comparing with
the physical-disk counter showed they count network and IPC: the real disk share was at most ~20%
of the claim. Still worth closing the chat tab when idle (its 300 MB IndexedDB compacts all day).

### 6. Ruled out with controlled tests
| Suspect | Test | Result |
|---|---|---|
| The logger is blind | wrote a 640 MB file | caught exactly |
| Database work is hidden from process counters | 781 tests, 11 min | disk 829 MB vs `mysqld` 964 MB |
| NTFS counters miss database writes | full migration (after the redo log was raised to 1 GB) | NTFS 672 MB vs disk 675 MB |
| Rust / Go / Flutter builds | none ran; build dirs unchanged | not that day |

### 7. Still open
Two bursts of ~4 GB/min (15 and 40 minutes) on C: and then D:, charged to no process, with page-out
at zero. The only program running in both windows was the game above; not proven. Next step:
logger now records NTFS per volume (disk >> NTFS = below the filesystem) and CPU users during
bursts; Resource Monitor during the next burst names the file.

## Lessons
1. The physical-disk counter is the truth; per-process numbers are hints in both directions.
2. Prove each suspect with a controlled before/after, or say it is unproven.
3. The biggest easy win for agent-heavy dev machines is making the test database cheap to rebuild.
