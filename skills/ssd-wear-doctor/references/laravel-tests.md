# Case: Laravel test runs replay every migration (VERIFIED, before/after measured)

## Sample
A developer machine where AI coding agents run `phpunit` dozens of times a day.
One run of a single test file with 7 tests, MySQL 8.0.30, 702 migrations:

| | Before | After (schema dump) |
|---|---|---|
| Written by `mysqld` | 1,050 MB | 167 MB |
| Wall time | 68 s | 7 s |

Measured with `Win32_Process.WriteTransferCount` of `mysqld.exe` before/after the run, cross-checked
against the volume counter (`Win32_PerfRawData_PerfDisk_LogicalDisk`): one full migration = ~900 MB
on disk, matching what `mysqld` admits. The binlog showed 40-130 `CREATE TABLE migrations` per
normal day and over 1,200 on a heavy day.

Why other pages show slightly different numbers for "702 migrations": 1,050 MB / 68 s is one test
file (migrations + 7 tests) with MySQL's default 100 MB redo log; ~1.1 GB / 64 s is the migrations
alone, same settings; 675 MB on disk is the migrations alone AFTER the redo log was raised to 1 GB
(fewer checkpoints). All three agree: about 1 GB per run before the fix.

## Cause
`Illuminate\Foundation\Testing\RefreshDatabase` runs `migrate:fresh` once per PHP process
(`RefreshDatabaseState::$migrated` is static and starts `false`). Every new `phpunit` command is a
new process, so every run drops all tables and replays every migration. Each `CREATE TABLE` /
`ALTER TABLE` creates or rebuilds `.ibd` files and writes redo + doublewrite. A test that commits
outside the test transaction (DDL, `TRUNCATE`) resets the flag and triggers ANOTHER full
`migrate:fresh` in the middle of the run.

## Impact
~1 GB written and ~1 minute lost per run, multiplied by every run of every agent. 50 runs/day is
~50 GB/day; a heavy day can be 1 TB+. Parallel testing (`--parallel`, ParaTest) multiplies it by
the number of workers, because each worker migrates its own database.

## Fix
1. Generate a schema dump. Laravel loads `database/schema/<connection>-schema.sql` when the
   database has no migrations yet, then runs only migrations newer than the dump:
   ```bash
   php artisan schema:dump          # never --prune unless you mean it
   ```
2. **Check for data that migrations insert.** `schema:dump` keeps the schema and the `migrations`
   table only. If a migration seeds rows (menus, permissions, reference types) your tests will
   silently lose them. Find them on a freshly migrated empty database:
   ```sql
   -- every non-empty table after `php artisan migrate` on an empty database
   SELECT table_name, table_rows FROM information_schema.tables
   WHERE table_schema = DATABASE() AND table_rows > 0;   -- table_rows is an estimate; confirm with COUNT(*)
   ```
   Append those rows to the dump (`mysqldump --no-create-info --compact --complete-insert db t1 t2`),
   wrapped in `SET TIME_ZONE='+00:00'` / `FOREIGN_KEY_CHECKS=0` because `--compact` drops the
   session header while the dump footer has already restored them.
3. Regenerate the dump from ZERO: on an empty database `migrate` itself loads the existing dump, so
   pass `--schema-path=<non-existent file>` when you rebuild it, write to a temp file and rename.
   A reference Artisan command that does all of this in a throw-away database is in
   [`examples/DumpTestSchemaCommand.php`](examples/DumpTestSchemaCommand.php).
4. Commit the dump. If your `.gitignore` has `*.sql`, add `!/database/schema/mysql-schema.sql`.
5. Production is not affected: the dump is only loaded when the `migrations` table is empty.
   A brand-new install will need the `mysql` CLI on the server (or `--schema-path=/nonexistent`).

## Verify
- Run one test file and watch the output: `Loading stored database schemas` must appear and only
  the newer migrations run.
- Measure `mysqld` writes before/after one run (Windows):
  ```powershell
  $p = Get-CimInstance Win32_Process -Filter "Name='mysqld.exe'"; $w0 = $p.WriteTransferCount
  vendor/bin/phpunit tests/Feature/SomeTest.php
  "{0:N0} MB" -f (((Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ProcessId)").WriteTransferCount - $w0) / 1MB)
  ```
- Run the full suite with and without the dump: the list of failures must be identical.

## What did NOT help (measured)
- `SET sql_log_bin=0` for tests: the binlog was 0.1% of MySQL's writes.
- Bigger buffer pool: it was not full.

## Next step (not measured here)
Keep one test database per agent/lane and skip `migrate:fresh` when a fingerprint of the
migration files matches (set `RefreshDatabaseState::$migrated = true` in `TestCase::setUpTraits()`).
Near-zero migration writes per run, but rows leak between runs if a test commits outside its
transaction — only adopt with a dirty-marker and a forced-refresh switch.
