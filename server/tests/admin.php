<?php
declare(strict_types=1);

// Admin panel security tests (SQLite). Run: php tests/admin.php
require dirname(__DIR__) . '/src/bootstrap.php';
require __DIR__ . '/schema.php';

use OBDeep\Admin\Pages;
use OBDeep\Admin\Panel;
use OBDeep\Admin\Totp;
use OBDeep\Auth;
use OBDeep\Crypto;
use OBDeep\Db;

$failures = 0;
$checks = 0;
function check(bool $ok, string $what): void
{
    global $failures, $checks;
    $checks++;
    if (!$ok) {
        $failures++;
        fwrite(STDERR, "FAIL: $what\n");
    }
}

$file = sys_get_temp_dir() . '/obdeep-admin-' . bin2hex(random_bytes(4)) . '.sqlite';
(new PDO("sqlite:$file"))->exec(obdeep_sqlite_schema());
$keys = [];
foreach (['storage', 'exchange', 'signing', 'pepper'] as $name) {
    $keys[$name] = base64_encode(random_bytes(32));
}
$config = ['db' => ['dsn' => "sqlite:$file"], 'keys' => $keys, 'alerts' => ['admin_login' => false]];
$db = new Db($config['db']);
$crypto = Crypto::fromConfig($keys);
$db->run('INSERT INTO admins (login, password_hash, role, totp_secret, recovery_codes, created_at) VALUES (?, ?, ?, ?, ?, ?)', ['patron', Auth::hashPassword('Uzun-Parola-2026!'), 'owner', '', '[]', 1]);
$db->run('INSERT INTO admins (login, password_hash, role, totp_secret, recovery_codes, created_at) VALUES (?, ?, ?, ?, ?, ?)', ['bakici', Auth::hashPassword('Baska-Parola-2026!'), 'viewer', '', '[]', 1]);
Pages::enrol($db, $crypto, 1, 'patron');
Pages::enrol($db, $crypto, 2, 'bakici');
$secret = fn(int $id): string => $crypto->open((string) $db->value('SELECT totp_secret FROM admins WHERE id = ?', [$id]), "admin-totp:$id");
$db->run('INSERT INTO users (login, password_hash, status, premium_until, max_devices, created_at) VALUES (?, ?, ?, 0, 2, 1)', ['musteri', Auth::hashPassword('x'), 'active']);

$now = 1_800_000_000;
$jar = [];
$ua = 'Mozilla/5.0 test';
function hit(string $method, string $path, array $post = [], array $extra = []): array
{
    global $config, $jar, $now, $ua;
    $server = $extra + ['HTTPS' => 'on', 'REMOTE_ADDR' => '198.51.100.4', 'HTTP_USER_AGENT' => $ua, 'HTTP_HOST' => 'obdeep.test'];
    $panel = new Panel($config, '/admin', $server, $jar, $now);
    [$status, $headers, $html] = $panel->handle($method, $path, [], $post);
    foreach ((array) ($headers['Set-Cookie'] ?? []) as $line) {
        [$pair] = explode(';', $line, 2);
        [$name, $value] = explode('=', $pair, 2);
        if (str_contains($line, 'Max-Age=0')) {
            unset($jar[$name]);
        } else {
            $jar[$name] = $value;
        }
    }
    return [$status, $headers, $html];
}
function field(string $html, string $name = '_csrf'): string
{
    return preg_match('/name="' . preg_quote($name, '/') . '" value="([^"]*)"/', $html, $m) ? html_entity_decode($m[1]) : '';
}
function signIn(string $login, string $password, string $code): void
{
    [, , $html] = hit('GET', '/login');
    hit('POST', '/login', ['_csrf' => field($html), 'login' => $login, 'password' => $password]);
    [, , $html] = hit('GET', '/verify');
    hit('POST', '/verify', ['_csrf' => field($html), 'code' => $code]);
}

// Gate
[$status, $headers] = hit('GET', '/');
check($status === 303 && str_ends_with($headers['Location'], '/login'), 'anonymous user goes to login');
[$status] = hit('GET', '/login', [], ['HTTPS' => '']);
check($status === 403, 'panel refuses plain HTTP');
[$status, $headers, $html] = hit('GET', '/login');
check($status === 200 && !isset($headers['Set-Cookie']), 'login page needs no cookie');
[$status, $headers] = hit('POST', '/login', ['_csrf' => 'wrong', 'login' => 'patron', 'password' => 'Uzun-Parola-2026!']);
check($status === 303 && str_ends_with($headers['Location'], '/login') && !isset($jar['__Host-obdeep_admin']), 'login without CSRF token refused, back to login');
[, , $html] = hit('GET', '/login');
[$status, $headers] = hit('POST', '/login', ['_csrf' => field($html), 'login' => 'patron', 'password' => 'Uzun-Parola-2026!'], ['HTTP_SEC_FETCH_SITE' => 'cross-site']);
check($status === 303 && str_ends_with($headers['Location'], '/login') && !isset($jar['__Host-obdeep_admin']), 'cross-site POST refused');
check((int) $db->value("SELECT COUNT(*) FROM security_events WHERE kind = 'admin_form_refused'") === 2, 'refused forms logged');
[, , $html] = hit('GET', '/login');

// Password ok, TOTP pending: nothing else reachable
[, , $html] = hit('GET', '/login');
[, $headers] = hit('POST', '/login', ['_csrf' => field($html), 'login' => 'patron', 'password' => 'Uzun-Parola-2026!'], ['HTTP_ORIGIN' => 'https://OBDEEP.test:443']);
check(isset($jar['__Host-obdeep_admin']), 'session cookie uses the __Host- prefix; origin port and case ignored');
check(str_contains(implode(' ', (array) $headers['Set-Cookie']), 'HttpOnly; SameSite=Strict; Secure'), 'session cookie is HttpOnly, Strict, Secure');
$pendingCookie = $jar['__Host-obdeep_admin'];
[$status, $headers] = hit('GET', '/users');
check($status === 303 && str_ends_with($headers['Location'], '/verify'), 'pending session cannot open pages');
[, , $html] = hit('GET', '/verify');
[$status, $headers] = hit('POST', '/verify', ['_csrf' => field($html), 'code' => '000000']);
check(str_ends_with($headers['Location'] ?? '', '/verify'), 'wrong TOTP stays on verify');
$code = Totp::code($secret(1), intdiv($now, 30));
hit('POST', '/verify', ['_csrf' => field($html), 'code' => $code]);
check(($jar['__Host-obdeep_admin'] ?? '') !== $pendingCookie, 'session id rotates after 2FA (no fixation)');
[$status, , $html] = hit('GET', '/');
check($status === 200 && str_contains($html, 'Genel bakış'), 'dashboard after 2FA');
check(!str_contains($html, '<script>') && !str_contains($html, 'style='), 'no inline script or style');
check($db->value("SELECT COUNT(*) FROM admin_audit WHERE action = 'login'") == 1, 'login audited');

// Replay of the same TOTP code is refused
$jar = [];
[, , $html] = hit('GET', '/login');
hit('POST', '/login', ['_csrf' => field($html), 'login' => 'patron', 'password' => 'Uzun-Parola-2026!']);
[, , $html] = hit('GET', '/verify');
[, $headers] = hit('POST', '/verify', ['_csrf' => field($html), 'code' => $code]);
check(str_ends_with($headers['Location'] ?? '', '/verify'), 'TOTP code cannot be replayed');

// Actions: CSRF, step-up, XSS escaping
$now += 31;
$jar = [];
signIn('patron', 'Uzun-Parola-2026!', Totp::code($secret(1), intdiv($now, 30)));
[, , $html] = hit('GET', '/users');
$csrf = field($html);
[$status] = hit('POST', '/users/create', ['_csrf' => 'x', 'login' => 'yeni', 'password' => 'Guclu-Parola-99!']);
check($status === 303 && $db->value("SELECT 1 FROM users WHERE login = 'yeni'") === null, 'action without CSRF refused');
hit('POST', '/users/create', ['_csrf' => $csrf, 'login' => 'zayif', 'password' => 'kisa']);
check($db->value("SELECT 1 FROM users WHERE login = 'zayif'") === null, 'weak password refused');
hit('POST', '/users/create', ['_csrf' => $csrf, 'login' => 'yeni<b>', 'password' => 'Guclu-Parola-99!']);
check($db->value("SELECT 1 FROM users WHERE login LIKE 'yeni<%'") === null, 'invalid login refused');
hit('POST', '/users/create', ['_csrf' => $csrf, 'login' => 'yeni', 'password' => 'Guclu-Parola-99!', 'days' => 30, 'note' => '<script>alert(1)</script>']);
$id = (int) $db->value("SELECT id FROM users WHERE login = 'yeni'");
check($id > 0 && (int) $db->value('SELECT premium_until FROM users WHERE id = ?', [$id]) === $now + 30 * 86400, 'user created with 30 days premium');
$hit = hit('GET', '/users/view', [], []);
$panel = new Panel($config, '/admin', ['HTTPS' => 'on', 'REMOTE_ADDR' => '198.51.100.4', 'HTTP_USER_AGENT' => $ua], $jar, $now);
[, , $html] = $panel->handle('GET', '/users/view', ['id' => $id], []);
check(str_contains($html, '&lt;script&gt;') && !str_contains($html, '<script>alert'), 'stored note is escaped');
hit('POST', '/users/update', ['_csrf' => $csrf, 'id' => $id, 'do' => 'premium', 'days' => 90]);
check((int) $db->value('SELECT premium_until FROM users WHERE id = ?', [$id]) === $now + 120 * 86400, 'premium extended from current end');
$now += 700; // step-up window from sign-in has expired
hit('POST', '/users/update', ['_csrf' => $csrf, 'id' => $id, 'do' => 'delete', 'code' => '123456']);
check($db->value('SELECT 1 FROM users WHERE id = ?', [$id]) !== null, 'delete without a valid code refused');
hit('POST', '/users/update', ['_csrf' => $csrf, 'id' => $id, 'do' => 'delete', 'code' => Totp::code($secret(1), intdiv($now, 30))]);
check($db->value('SELECT 1 FROM users WHERE id = ?', [$id]) === null, 'delete with step-up code');

// Viewer role
$jar = [];
signIn('bakici', 'Baska-Parola-2026!', Totp::code($secret(2), intdiv($now, 30)));
[, , $html] = hit('GET', '/users');
check(!str_contains($html, '/users/create'), 'viewer sees no create form');
[$status] = hit('POST', '/users/update', ['_csrf' => field($html), 'id' => 1, 'do' => 'suspend']);
check($status === 403 && $db->value("SELECT status FROM users WHERE id = 1") === 'active', 'viewer cannot change users');
[$status] = hit('GET', '/admins');
check($status === 403, 'viewer cannot open admins');

// Session bound to the browser, idle timeout
$saved = $jar;
$ua = 'Other browser';
[$status, $headers] = hit('GET', '/');
check($status === 303, 'stolen cookie from another browser rejected');
$ua = 'Mozilla/5.0 test';
$jar = $saved;
$now += 1801;
[$status] = hit('GET', '/');
check($status === 303, 'idle session expires');

// Proxies that drop cookies: login token still works; a lost session cookie is explained, not looped
$jar = [];
[, , $html] = hit('GET', '/login');
$token = field($html);
$now += 3601;
[, $headers] = hit('POST', '/login', ['_csrf' => $token, 'login' => 'patron', 'password' => 'Uzun-Parola-2026!']);
check(!isset($jar['__Host-obdeep_admin']) && str_contains(urldecode((string) ($jar['obdeep_flash'] ?? '')), 'older than 1 h'), 'login token expires after an hour, reason shown');
[, , $html] = hit('GET', '/login');
hit('POST', '/login', ['_csrf' => field($html), 'login' => 'patron', 'password' => 'Uzun-Parola-2026!']);
unset($jar['__Host-obdeep_admin']);
[, $headers] = hit('GET', '/verify', [], []);
check(str_ends_with($headers['Location'] ?? '', '/login'), 'verify without a session goes back to login');
$panel = new Panel($config, '/admin', ['HTTPS' => 'on', 'REMOTE_ADDR' => '198.51.100.4', 'HTTP_USER_AGENT' => $ua], $jar, $now);
[, $headers] = $panel->handle('GET', '/verify', ['next' => '1'], []);
check(str_contains(urldecode(implode(' ', (array) ($headers['Set-Cookie'] ?? []))), 'no_cookie'), 'lost session cookie after a good password is explained');

// Lockout (fresh rate-limit window)
$now += 901;
$jar = [];
for ($i = 0; $i < 5; $i++) {
    [, , $html] = hit('GET', '/login');
    hit('POST', '/login', ['_csrf' => field($html), 'login' => 'bakici', 'password' => "yanlis$i"]);
}
check((int) $db->value("SELECT locked_until FROM admins WHERE login = 'bakici'") > $now, 'five failures lock the admin');
[, , $html] = hit('GET', '/login');
[, $headers] = hit('POST', '/login', ['_csrf' => field($html), 'login' => 'bakici', 'password' => 'Baska-Parola-2026!']);
check(str_ends_with($headers['Location'] ?? '', '/login'), 'locked admin cannot sign in even with the right password');

@unlink($file);
printf("%d admin checks, %d failed\n", $checks, $failures);
exit($failures === 0 ? 0 : 1);
