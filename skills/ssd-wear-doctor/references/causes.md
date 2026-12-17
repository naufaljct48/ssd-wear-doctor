# Causes of SSD wear on developer machines

Status labels:
- **VERIFIED**: measured before AND after the fix on a real machine.
- **MEASURED**: the writes were measured on a real machine; the fix was not measured yet.
- **OBSERVED**: seen on a real machine (file sizes, activity), but the GB it writes were not isolated.
- **SCENARIO**: arithmetic example to judge whether a suspect is big enough. Measure before acting.

Scale check: 100 GB/day = 1.16 MB/s around the clock, or 3.5 MB/s over an 8-hour day.
A suspect that cannot reach that rate cannot be your main writer.

## Databases and tests

| Status | Sample | Cause | Impact | Fix | Verify |
|---|---|---|---|---|---|
| VERIFIED | Laravel, 702 migrations, one 7-test file | `RefreshDatabase` replays every migration in every new phpunit process | 1,050 MB + 68 s per run -> 167 MB + 7 s | Schema dump incl. rows seeded by migrations: [laravel-tests.md](laravel-tests.md) | `mysqld` write counter before/after one run; identical failure list with and without the dump |
| MEASURED | Same machine, binlog counted | `CREATE TABLE migrations` = one full rebuild | 40-130 rebuilds on normal days, 1,269 on a heavy day (~1 TB) | Same as above; no `--parallel` until rebuilds are cheap | `mysqlbinlog binlog.NNN \| grep -ci '^create table .migrations.'` |
| MEASURED | MySQL 8, 100 MB redo | Small redo forces frequent checkpoints | redo ~38%, doublewrite ~22% of MySQL writes during tests | `SET PERSIST innodb_redo_log_capacity = 1073741824` (dynamic since 8.0.30) | `performance_schema.file_summary_by_event_name` before/after the same test run |
| MEASURED | MySQL binlog ON | Row events | 0.1% of MySQL writes during tests | Nothing: not worth losing point-in-time recovery | same query |
| SCENARIO | 8 parallel test workers | Each worker migrates its own database | 8x the per-run cost | Make the per-run cost small first | count `CREATE TABLE migrations` per run |
| SCENARIO | PostgreSQL | WAL + full-page writes after each checkpoint | grows with checkpoint frequency | tune `max_wal_size` / `checkpoint_timeout` for dev | `pg_stat_wal`, `pg_stat_bgwriter` |

## Memory

| Status | Sample | Cause | Impact | Fix | Verify |
|---|---|---|---|---|---|
| MEASURED | 16 GB RAM, commit 19 GB (agents + 2 browsers + DB + IDE) | Pagefile | up to 42 GB/day page-out | Fewer simultaneous heavy apps, one browser with memory saver, more RAM. NEVER disable the pagefile | `_PAGEOUT` in the logger; `Memory\Pages Output/sec` |
| SCENARIO | Hibernate / Fast Startup | Hibernate writes used RAM to `hiberfil.sys`; Fast Startup writes only the kernel session (smaller) on "Shut down" | full hibernate: up to the used RAM (2-8 GB typical); Fast Startup: less | Only if you shut down several times a day: turn Fast Startup off (admin, see [Undo](#undo)) | SMART before/after one shutdown |

## Browsers and desktop apps

| Status | Sample | Cause | Impact | Fix | Verify |
|---|---|---|---|---|---|
| OBSERVED | Chat web app (e.g. WhatsApp Web) open all day | IndexedDB (LevelDB) compaction; a 300 MB store kept being rewritten | not isolated: the per-process counter overstates 3-5x | Close the tab when unused; clear site data once to shrink the store | NTFS/volume counters with the tab open vs closed, same 10 minutes |
| OBSERVED | Second Chromium browser with wallet + downloader extensions | Extension LevelDB churn, 45 MB History rewritten | not isolated; probably small | Remove unused extensions | same A/B |
| SCENARIO | Electron apps (5 x 1 GB/day) | Caches + local DBs | 5 GB/day | Quit what you do not use | Process Monitor by app data dir |

## Builds, packages, virtual machines

| Status | Sample | Cause | Impact | Fix | Verify |
|---|---|---|---|---|---|
| OBSERVED | Rust, one `target` per worktree | Every worktree rebuilds all dependencies | a `target` dir is ~2.2 GB after one clean build (a lower bound of what the build wrote); 70 GB of target dirs had piled up | One shared `CARGO_TARGET_DIR`; delete finished lanes | size + mtime of target dirs; logger during a build |
| SCENARIO | `npm ci` 1.5 GB x 20 / day | Reinstall from scratch | 30 GB/day | `npm install` in the dev loop, `ci` in CI only | logger |
| SCENARIO | `flutter clean` 2 GB x 15 | Clean rebuilds | 30 GB/day | Hot reload / incremental | logger |
| SCENARIO | WSL2 / Docker / Android emulator | Guest writes land in a .vhdx; size does not change while blocks are rewritten | up to hundreds of GB/day for a busy guest DB | Measure inside the guest (`iotop`) | volume counter vs NTFS counter |

## Downloads, games, everything else

| Status | Sample | Cause | Impact | Fix | Verify |
|---|---|---|---|---|---|
| MEASURED | Unsigned game launcher (PyInstaller) | Downloads/unpacks the game on every start | 7.7 GB in the first 10 minutes, peak 4.8 GB/min | Do not keep re-launching; check its cache folder | process counter + volume counter while starting it |
| SCENARIO | Download manager / torrent preallocation | Full-size zero-filled files | up to the file size per download | Sparse allocation if offered | volume counter vs file size |
| SCENARIO | Screen/game recording 50 Mbps | Video | 22.5 GB/hour | Record on demand | output folder size |
| MEASURED | AI coding agent CLI (Antigravity `agy`), one read-only task, no tests | Rewrites its own conversation/summary SQLite files on every step; the task also spawned 5 sub-conversations | 240 MB in 200 s (~72 MB/min, ~4 GB per hour of agent work) while its data folder grew only 14 MB; idle baseline ~10 MB/min | Fewer agent sessions in parallel; finish/close idle sessions. Note the agent's TOOLS (tests, builds) usually write far more than the agent itself | disk + NTFS counters for a quiet baseline, then the same window with one agent task; watch the process tree every 2 s |
| SCENARIO | AI agent logs/transcripts | Text | a few GB/day at most | Retention settings | folder mtime/size |

## Myths (do NOT do these)
- **Disable TRIM / defrag the SSD / "SSD optimizer" tools.** TRIM lowers wear; defrag rewrites data.
- **Disable the pagefile.** If commit > RAM apps crash; writes move nowhere useful.
- **Move caches from C: to D:** when both are partitions of the same SSD. Zero effect.
- **Disable database durability (doublewrite, redo, fsync) on a machine with real data.** A crash
  corrupts it; in our test workload the saving was ~20-40% of the database's share only.
- **Disable the binlog "for SSD".** Measured 0.1% of MySQL writes.
- **Blame the browser from per-process numbers.** They count network and IPC.
- **"Health 50% means the SSD is dying."** See [faq.md](faq.md).
- **RAM disk for databases on a 16 GB machine.** Moves the writes to the pagefile.
- **Disable Search indexing / SysMain for the SSD.** Negligible on our test machine; a broken
  index can write a lot, so check the logger (`SearchIndexer`, `svchost` SysMain) before touching it.

## Undo
| Change | Undo |
|---|---|
| MySQL `SET PERSIST innodb_redo_log_capacity = ...` (or any `SET PERSIST x`) | `RESET PERSIST innodb_redo_log_capacity;` then `SET GLOBAL innodb_redo_log_capacity = 104857600;` (the 8.0 default) |
| MySQL `SET PERSIST innodb_flush_log_at_trx_commit = 2` (dev only) | `RESET PERSIST innodb_flush_log_at_trx_commit; SET GLOBAL innodb_flush_log_at_trx_commit = 1;` |
| Fast Startup off: `reg add "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power" /v HiberbootEnabled /t REG_DWORD /d 0 /f` | same command with `/d 1` |
| Laravel schema dump | delete `database/schema/mysql-schema.sql`; tests replay all migrations again |
| Logger | `install-logger.ps1 -Uninstall` |
