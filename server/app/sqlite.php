<?php
/*
 * Yalnızca testler için: panel ve sunucu kodu MySQL için yazılır; testler SQLite üzerinde koştuğunda
 * birkaç MySQL kalıbı (NOW(), DATE_SUB(... INTERVAL n GÜN), ON DUPLICATE KEY UPDATE, IF(), FOR UPDATE)
 * burada SQLite'a çevrilir. Canlı sunucu bu dosyayı hiç yüklemez (MySQL'de dbDriver() 'mysql' döner).
 * CI aynı testleri gerçek MySQL üzerinde de çalıştırır.
 */
if (!defined('ROOT')) { http_response_code(404); exit; }

function nbSqliteInit(PDO $pdo): void {
    $fmt = fn(int $t, bool $dateOnly) => date($dateOnly ? 'Y-m-d' : 'Y-m-d H:i:s', $t);
    $shift = function ($value, $seconds, int $sign) use ($fmt) {
        if ($value === null) return null;
        $dateOnly = is_string($value) && strlen($value) === 10;
        $base = is_numeric($value) && !is_string($value) ? (int)$value : strtotime((string)$value);
        if ($base === false) return null;
        $s = (int)$seconds;
        if ($s % 2592000 === 0 && $s !== 0 && $s >= 2592000) { // aylar/yıllar takvimle
            $months = intdiv($s, 2592000);
            return $fmt((int)strtotime(($sign > 0 ? '+' : '-') . $months . ' months', $base), $dateOnly);
        }
        return $fmt($base + $sign * $s, $dateOnly);
    };
    $pdo->sqliteCreateFunction('NOW', fn() => date('Y-m-d H:i:s'), 0);
    $pdo->sqliteCreateFunction('CURDATE', fn() => date('Y-m-d'), 0);
    $pdo->sqliteCreateFunction('nb_iv', function ($n, $unit) {
        $mult = ['SECOND' => 1, 'MINUTE' => 60, 'HOUR' => 3600, 'DAY' => 86400, 'WEEK' => 604800, 'MONTH' => 2592000, 'YEAR' => 31104000][$unit] ?? 1;
        return (int)$n * $mult;
    }, 2);
    $pdo->sqliteCreateFunction('DATE_SUB', fn($v, $s) => $shift($v, $s, -1), 2);
    $pdo->sqliteCreateFunction('DATE_ADD', fn($v, $s) => $shift($v, $s, 1), 2);
    $pdo->sqliteCreateFunction('UNIX_TIMESTAMP', fn($v = null) => $v === null ? time() : (int)strtotime((string)$v), -1);
    $pdo->sqliteCreateFunction('FROM_UNIXTIME', fn($v) => $v === null ? null : date('Y-m-d H:i:s', (int)$v), 1);
    $pdo->sqliteCreateFunction('GET_LOCK', fn() => 1, -1);
    $pdo->sqliteCreateFunction('RELEASE_LOCK', fn() => 1, -1);
    $pdo->sqliteCreateFunction('GREATEST', fn(...$a) => max($a), -1);
    $pdo->sqliteCreateFunction('LEAST', fn(...$a) => min($a), -1);
    $pdo->sqliteCreateFunction('CONCAT', fn(...$a) => implode('', array_map('strval', $a)), -1);
    $pdo->sqliteCreateFunction('FIELD', function ($v, ...$list) { $i = array_search($v, $list, false); return $i === false ? 0 : $i + 1; }, -1);
    $pdo->sqliteCreateFunction('FLOOR', fn($v) => $v === null ? null : (int)floor((float)$v), 1);
    $pdo->sqliteCreateFunction('VERSION', fn() => 'SQLite ' . $pdo->query('select sqlite_version()')->fetchColumn(), 0);
    $pdo->sqliteCreateFunction('DATABASE', fn() => 'main', 0);
    $pdo->exec('PRAGMA foreign_keys = ON');
}

function nbSqliteSql(string $sql): string {
    static $cache = [];
    if (isset($cache[$sql])) return $cache[$sql];
    $s = $sql;
    $s = preg_replace('/\bINSERT\s+IGNORE\b/i', 'INSERT OR IGNORE', $s);
    $s = preg_replace('/\s+FOR\s+UPDATE\b/i', '', $s);
    if (preg_match('/\bON\s+DUPLICATE\s+KEY\s+UPDATE\b/i', $s)) {
        $s = preg_replace('/\bON\s+DUPLICATE\s+KEY\s+UPDATE\b/i', 'ON CONFLICT DO UPDATE SET', $s);
        $s = preg_replace('/\bVALUES\((\w+)\)/i', 'excluded.$1', $s);
    }
    $s = preg_replace_callback('/INTERVAL\s+(\?|\d+|\w+)\s+(SECOND|MINUTE|HOUR|DAY|WEEK|MONTH|YEAR)\b/i', fn($m) => 'nb_iv(' . $m[1] . ",'" . strtoupper($m[2]) . "')", $s);
    $s = preg_replace('/(?<![\w.])IF\(/i', 'IIF(', $s);
    return $cache[$sql] = $s;
}

/** schema.php'deki MySQL CREATE TABLE ifadesini SQLite'a çevirir (dizinler atlanır; testler için yeterli). */
function nbSqliteDdl(string $sql): string {
    $s = preg_replace('/\)\s*ENGINE=[^;]*$/s', ')', trim($sql));
    $s = preg_replace('/(?:BIG)?INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY/', 'INTEGER PRIMARY KEY AUTOINCREMENT', $s);
    $s = preg_replace('/\b(?:BIG|TINY|SMALL)?INT(?:\(\d+\))?(?: UNSIGNED)?\b/', 'INTEGER', $s);
    $s = str_replace([' CHARACTER SET utf8mb4 COLLATE utf8mb4_bin', ' ON UPDATE CURRENT_TIMESTAMP'], '', $s);
    $s = preg_replace('/UNIQUE KEY \w+ \(/', 'UNIQUE (', $s);
    $s = preg_replace('/^\s*KEY \w+ \([^)]*\),?\s*$/m', '', $s);
    $s = preg_replace('/CONSTRAINT \w+ FOREIGN KEY/', 'FOREIGN KEY', $s);
    $s = preg_replace('/\b(?:MEDIUMBLOB|VARBINARY\(\d+\)|BINARY\(\d+\))/', 'BLOB', $s);
    return preg_replace('/,(\s*\))\s*$/', '$1', $s);
}
