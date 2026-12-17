<?php

namespace App\Console\Commands;

use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Process;
use Illuminate\Support\Str;
use RuntimeException;
use Throwable;

/**
 * php artisan schema:dump-tests
 *
 * Rebuilds database/schema/mysql-schema.sql so RefreshDatabase loads a ready schema
 * instead of replaying every migration on every phpunit run (measured, one test file:
 * 702 migrations = ~1,050 MB written by MySQL and ~68 s per run; with the dump ~167 MB and ~7 s).
 *
 * Requirements: Laravel 11.15+ (getTableListing with schema:/schemaQualified:), MySQL 8 and the
 * MySQL 8 `mysqldump` client (MariaDB's mysqldump rejects --set-gtid-purged / --column-statistics:
 * drop those two options there).
 *
 * Differences from plain `schema:dump`:
 *  - Rows that migrations INSERT (menus, permissions, reference types...) are appended;
 *    plain schema:dump keeps only the `migrations` table and tests silently lose them.
 *  - Always from zero: `migrate` in the scratch database gets --schema-path pointing to
 *    a non-existent file, otherwise Laravel would load the OLD dump into the empty database.
 *  - Atomic: written to .tmp and renamed, a failure never leaves a half dump.
 *  - Safe: everything happens in a throw-away database `schema_dump_<random>`; the database
 *    in .env is never touched. Needs CREATE/DROP DATABASE rights. MySQL only.
 */
class DumpTestSchemaCommand extends Command
{
    protected $signature = 'schema:dump-tests {--database= : Connection name (default connection if omitted)}';

    protected $description = 'Rebuild database/schema/mysql-schema.sql (schema + rows seeded by migrations) so tests stop replaying every migration';

    public function handle(): int
    {
        $name = $this->option('database') ?: config('database.default');
        $originalConfig = config("database.connections.{$name}");

        if (($originalConfig['driver'] ?? null) !== 'mysql') {
            $this->error("Connection {$name} is not MySQL.");

            return self::FAILURE;
        }

        // Parsed config (DB_URL already split) without `url`, so switching database is not overridden.
        $resolved = DB::connection($name)->getConfig();
        unset($resolved['url'], $resolved['name']);

        $scratch = 'schema_dump_'.Str::lower(Str::random(8));
        $path = database_path('schema/'.$name.'-schema.sql');
        $tmpPath = $path.'.tmp';
        // Only [A-Za-z0-9_] can reach the SQL below.
        $charset = preg_replace('/\W/', '', $resolved['charset'] ?? 'utf8mb4');
        $collation = preg_replace('/\W/', '', $resolved['collation'] ?? 'utf8mb4_unicode_ci');

        $this->useConfig($name, array_merge($resolved, ['database' => null]));
        DB::connection($name)->statement("CREATE DATABASE `{$scratch}` CHARACTER SET {$charset} COLLATE {$collation}");

        try {
            $this->useConfig($name, array_merge($resolved, ['database' => $scratch]));

            if (DB::connection($name)->getDatabaseName() !== $scratch) {
                throw new RuntimeException("Connection did not switch to {$scratch}; aborting so the working database stays untouched.");
            }

            $this->info("Running every migration from zero in scratch database {$scratch} ...");
            $migrated = $this->call('migrate', [
                '--database' => $name,
                '--force' => true,
                '--schema-path' => database_path('schema/.does-not-exist-'.Str::random(8).'.sql'),
            ]);
            if ($migrated !== self::SUCCESS) {
                $this->error('Migrations failed; the schema file was not changed.');

                return self::FAILURE;
            }

            if ($this->call('schema:dump', ['--database' => $name, '--path' => $tmpPath]) !== self::SUCCESS || ! is_file($tmpPath)) {
                $this->error('schema:dump failed; the schema file was not changed.');

                return self::FAILURE;
            }

            $tables = $this->tablesSeededByMigrations($name);
            if ($tables !== []) {
                $data = $this->wrapSession($this->dumpData($resolved, $scratch, $tables));
                if (file_put_contents($tmpPath, "\n-- Rows inserted by migrations (schema:dump-tests)\n".$data, FILE_APPEND) === false) {
                    throw new RuntimeException("Could not write {$tmpPath}.");
                }
            }

            $content = str_replace("\r\n", "\n", (string) file_get_contents($tmpPath));
            if (file_put_contents($tmpPath, $content) === false || ! rename($tmpPath, $path)) {
                throw new RuntimeException("Could not replace {$path}.");
            }

            $this->info('Done: '.$path.' (rows included: '.($tables === [] ? '-' : implode(', ', $tables)).')');

            return self::SUCCESS;
        } finally {
            if (is_file($tmpPath)) {
                @unlink($tmpPath);
            }
            $this->useConfig($name, array_merge($resolved, ['database' => null]));
            try {
                DB::connection($name)->statement("DROP DATABASE IF EXISTS `{$scratch}`");
            } catch (Throwable $e) {
                $this->warn("Could not drop scratch database {$scratch}: ".$e->getMessage());
            }
            $this->useConfig($name, $originalConfig);
        }
    }

    /**
     * @param  array<string, mixed>  $config
     */
    private function useConfig(string $name, array $config): void
    {
        config(["database.connections.{$name}" => $config]);
        DB::purge($name);
    }

    /**
     * @return list<string>
     */
    private function tablesSeededByMigrations(string $name): array
    {
        $connection = DB::connection($name);
        $migrationsTable = config('database.migrations', 'migrations');
        $migrationsTable = is_array($migrationsTable) ? ($migrationsTable['table'] ?? 'migrations') : $migrationsTable;

        $tables = [];
        foreach ($connection->getSchemaBuilder()->getTableListing(schema: $connection->getDatabaseName(), schemaQualified: false) as $table) {
            if ($table !== $migrationsTable && $connection->table($table)->exists()) {
                $tables[] = $table;
            }
        }

        sort($tables);

        return $tables;
    }

    /**
     * mysqldump --compact drops the session header, but the schema file has already restored
     * TIME_ZONE and FOREIGN_KEY_CHECKS before this point: without this wrapper TIMESTAMP values
     * (exported in UTC) shift by the server offset and INSERT order could violate foreign keys.
     */
    private function wrapSession(string $data): string
    {
        return "/*!40103 SET @OLD_TIME_ZONE=@@TIME_ZONE */;\n"
            ."/*!40103 SET TIME_ZONE='+00:00' */;\n"
            ."/*!40014 SET @OLD_FOREIGN_KEY_CHECKS=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0 */;\n"
            ."/*!40101 SET @OLD_SQL_MODE=@@SQL_MODE, SQL_MODE='NO_AUTO_VALUE_ON_ZERO' */;\n"
            .$data
            ."/*!40101 SET SQL_MODE=@OLD_SQL_MODE */;\n"
            ."/*!40014 SET FOREIGN_KEY_CHECKS=@OLD_FOREIGN_KEY_CHECKS */;\n"
            ."/*!40103 SET TIME_ZONE=@OLD_TIME_ZONE */;\n";
    }

    /**
     * @param  array<string, mixed>  $config
     * @param  list<string>  $tables
     */
    private function dumpData(array $config, string $database, array $tables): string
    {
        $connectionArgs = ! empty($config['unix_socket'])
            ? ['--socket='.$config['unix_socket']]
            : ['--host='.(is_array($config['host'] ?? null) ? $config['host'][0] : ($config['host'] ?? '127.0.0.1')), '--port='.($config['port'] ?? 3306)];

        $command = array_merge(
            ['mysqldump', '--no-create-info', '--skip-triggers', '--compact', '--complete-insert', '--skip-extended-insert', '--no-tablespaces', '--set-gtid-purged=OFF', '--column-statistics=0'],
            $connectionArgs,
            ['--user='.$config['username'], '--', $database],
            $tables,
        );

        $result = Process::timeout(600)->env(['MYSQL_PWD' => (string) ($config['password'] ?? '')])->run($command);

        if (! $result->successful()) {
            throw new RuntimeException('mysqldump (data) failed: '.$result->errorOutput());
        }

        return $result->output();
    }
}
