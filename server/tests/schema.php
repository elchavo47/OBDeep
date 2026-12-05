<?php
declare(strict_types=1);

/** database/schema.php'yi SQLite DDL'ine çevirir; API testleri gerçek şemayla koşar. */
function obdeep_sqlite_schema(): string
{
    if (!defined('ROOT')) {
        define('ROOT', dirname(__DIR__));
    }
    require_once ROOT . '/app/sqlite.php';
    $out = [];
    foreach (array_filter(array_map('trim', preg_split('/;\s*(?:\r?\n|$)/', (string) (require ROOT . '/database/schema.php')))) as $statement) {
        if (preg_match('/^CREATE TABLE/i', $statement)) {
            $out[] = nbSqliteDdl($statement) . ';';
        }
    }
    return implode("\n", $out);
}
