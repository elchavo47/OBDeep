<?php
declare(strict_types=1);

/**
 * Account administration from the command line (until the admin panel exists).
 *
 *   php bin/account.php add NAME                 asks for a password
 *   php bin/account.php premium NAME DAYS        extends premium by DAYS from today or from the current end
 *   php bin/account.php devices NAME N           sets the device limit
 *   php bin/account.php reset-devices NAME       revokes every device and session
 *   php bin/account.php suspend|activate NAME
 *   php bin/account.php show NAME
 *   php bin/account.php events [N]               latest security events
 */
require dirname(__DIR__) . '/src/bootstrap.php';

use OBDeep\Auth;
use OBDeep\Db;

if (PHP_SAPI !== 'cli') {
    exit(1);
}
$db = new Db(obdeep_config()['db']);
[$command, $name, $value] = array_pad(array_slice($argv, 1), 3, null);
$name = $name === null ? null : strtolower($name);
$user = $name === null ? null : $db->one('SELECT * FROM users WHERE login = ?', [$name]);
$now = time();
$need = static function () use ($user, $name): array {
    if ($user === null) {
        fwrite(STDERR, "no such account: $name\n");
        exit(1);
    }
    return $user;
};

switch ($command) {
    case 'add':
        if ($name === null || !preg_match('/^[a-z0-9_.@+-]{3,120}$/', $name) || $user !== null) {
            fwrite(STDERR, "invalid or existing name\n");
            exit(1);
        }
        fwrite(STDOUT, 'Password (min 12 chars): ');
        system('stty -echo 2>/dev/null');
        $password = trim((string) fgets(STDIN));
        system('stty echo 2>/dev/null');
        echo "\n";
        if (strlen($password) < 12) {
            fwrite(STDERR, "password too short\n");
            exit(1);
        }
        $db->run('INSERT INTO users (login, password_hash, status, premium_until, max_devices, created_at) VALUES (?, ?, ?, 0, 2, ?)',
            [$name, Auth::hashPassword($password), 'active', $now]);
        echo "created $name\n";
        break;
    case 'premium':
        $row = $need();
        $days = (int) $value;
        $until = max($now, (int) $row['premium_until']) + $days * 86400;
        $db->run('UPDATE users SET premium_until = ? WHERE id = ?', [$days > 0 ? $until : 0, $row['id']]);
        echo $days > 0 ? "premium until " . gmdate('Y-m-d H:i', $until) . " UTC\n" : "premium removed\n";
        break;
    case 'devices':
        $db->run('UPDATE users SET max_devices = ? WHERE id = ?', [max(1, min(10, (int) $value)), $need()['id']]);
        echo "ok\n";
        break;
    case 'reset-devices':
        $row = $need();
        $db->run('UPDATE sessions SET revoked = 1 WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)', [$row['id']]);
        $db->run('DELETE FROM devices WHERE user_id = ?', [$row['id']]);
        echo "devices cleared\n";
        break;
    case 'suspend':
    case 'activate':
        $row = $need();
        $db->run('UPDATE users SET status = ? WHERE id = ?', [$command === 'suspend' ? 'suspended' : 'active', $row['id']]);
        if ($command === 'suspend') {
            $db->run('UPDATE sessions SET revoked = 1 WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)', [$row['id']]);
        }
        echo "ok\n";
        break;
    case 'show':
        $row = $need();
        unset($row['password_hash']);
        $row['devices'] = $db->all('SELECT identifier, name, last_seen, revoked FROM devices WHERE user_id = ?', [$row['id']]);
        echo json_encode($row, JSON_PRETTY_PRINT | JSON_UNESCAPED_UNICODE), "\n";
        break;
    case 'events':
        foreach ($db->all('SELECT at, severity, kind, user_id, detail FROM security_events ORDER BY id DESC LIMIT ' . max(1, min(500, (int) ($name ?? 50)))) as $event) {
            printf("%s %-6s %-20s user=%s %s\n", gmdate('Y-m-d H:i', (int) $event['at']), $event['severity'], $event['kind'], $event['user_id'] ?? '-', $event['detail']);
        }
        break;
    default:
        fwrite(STDERR, "commands: add, premium, devices, reset-devices, suspend, activate, show, events\n");
        exit(2);
}
