<?php
declare(strict_types=1);

/** Turns schema/mysql.sql into SQLite DDL so tests run against the real schema. */
function obdeep_sqlite_schema(): string
{
    $sql = (string) file_get_contents(dirname(__DIR__) . '/schema/mysql.sql');
    $sql = preg_replace('/^SET NAMES.*$/m', '', $sql);
    $sql = preg_replace('/\)\s*ENGINE=[^;]*;/', ');', $sql);
    $sql = preg_replace('/(?:BIG)?INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY/', 'INTEGER PRIMARY KEY AUTOINCREMENT', $sql);
    $sql = preg_replace('/\b(?:BIG|TINY)?INT(?:\(\d+\))?(?: UNSIGNED)?\b/', 'INTEGER', $sql);
    $sql = str_replace(' CHARACTER SET utf8mb4 COLLATE utf8mb4_bin', '', $sql);
    $sql = preg_replace('/UNIQUE KEY \w+ \(/', 'UNIQUE (', $sql);
    $sql = preg_replace('/^\s*KEY \w+ \([^)]*\),?\s*$/m', '', $sql);
    $sql = preg_replace('/CONSTRAINT \w+ FOREIGN KEY/', 'FOREIGN KEY', $sql);
    $sql = str_replace(['MEDIUMBLOB', 'VARBINARY(128)', 'BINARY(32)'], 'BLOB', $sql);
    return preg_replace('/,(\s*\);)/', '$1', $sql);
}
