<?php
declare(strict_types=1);

/*
 * Panel ve sunucunun uçtan uca testi: sitenin geçici bir kopyasını PHP'nin gömülü sunucusuyla açar ve tarayıcı gibi
 * davranır (giriş, 2FA, her sayfa, işlemler, roller, CSRF, kodlama verisi düzenleme, güncelleme kurma, 2.x yükseltmesi).
 * Varsayılan veritabanı SQLite'tır. Gerçek MySQL'de koşturmak için (CI):
 *   OBDEEP_TEST_MYSQL='mysql:host=127.0.0.1;port=3306;dbname=obdeep_test;charset=utf8mb4' OBDEEP_TEST_MYSQL_USER=root OBDEEP_TEST_MYSQL_PASS=root php tests/panel.php
 * Run: php tests/panel.php
 */

$root = dirname(__DIR__);
spl_autoload_register(static function (string $class) use ($root): void {
    if (str_starts_with($class, 'OBDeep\\')) require $root . '/app/lib/' . str_replace('\\', '/', substr($class, 7)) . '.php';
});

$failures = 0; $checks = 0;
function check(bool $ok, string $what): void {
    global $failures, $checks;
    $checks++;
    if (!$ok) { $failures++; fwrite(STDERR, "FAIL: $what\n"); }
}

$mysql = getenv('OBDEEP_TEST_MYSQL') ?: '';
$tmp = sys_get_temp_dir() . '/obdeep-panel-' . bin2hex(random_bytes(4));
$site = "$tmp/site";
mkdir("$tmp/profiles", 0700, true);
mkdir("$tmp/private", 0700, true);
// Sitenin kopyası (testler kendi dosyalarını değiştirebilsin; güncelleme testi klasörleri yer değiştirir).
exec('cp -R ' . escapeshellarg($root) . ' ' . escapeshellarg($site));
foreach (['config/config.php', 'storage/installed.php'] as $f) @unlink("$site/$f");

$port = 18000 + random_int(0, 1999);
$url = "http://127.0.0.1:$port";
$keys = [];
foreach (['storage', 'exchange', 'signing', 'pepper'] as $k) $keys[$k] = base64_encode(random_bytes(32));
$db = $mysql !== '' ? ['dsn' => $mysql, 'user' => getenv('OBDEEP_TEST_MYSQL_USER') ?: 'root', 'pass' => getenv('OBDEEP_TEST_MYSQL_PASS') ?: ''] : ['dsn' => "sqlite:$tmp/db.sqlite"];
$config = ['app' => ['name' => 'OBDeep', 'url' => $url], 'db' => $db, 'security' => ['master_key' => bin2hex(random_bytes(48))], 'keys' => $keys,
    'allow_http' => true, 'limits' => ['modules_per_day' => 100, 'platforms_per_day' => 10]];
$cfgFile = "$tmp/config.php";
file_put_contents($cfgFile, '<?php return ' . var_export($config, true) . ';');
$env = 'OBDEEP_CONFIG=' . escapeshellarg($cfgFile) . ' OBDEEP_PRIVATE=' . escapeshellarg("$tmp/private") . ' OBDEEP_TZ=UTC';
date_default_timezone_set('UTC');

function pdo(): PDO {
    global $db;
    static $pdo = null;
    if ($pdo) return $pdo;
    $pdo = new PDO($db['dsn'], $db['user'] ?? null, $db['pass'] ?? null, [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC]);
    return $pdo;
}
function one(string $sql, array $args = []): mixed { $s = pdo()->prepare($sql); $s->execute($args); return $s->fetchColumn(); }

if ($mysql !== '') {
    foreach (pdo()->query('SHOW TABLES')->fetchAll(PDO::FETCH_COLUMN) as $t) { pdo()->exec('SET FOREIGN_KEY_CHECKS=0'); pdo()->exec("DROP TABLE `$t`"); }
    pdo()->exec('SET FOREIGN_KEY_CHECKS=1');
}

// --- 1) 2.x veritabanı: eski şema, eski panel hesabı (2FA'lı), eski olay ve bakım ayarı -------------------------------
$crypto = OBDeep\Crypto::fromConfig($keys);
$legacySql = (string)preg_replace('/^--.*$/m', '', (string)file_get_contents(__DIR__ . '/fixtures/schema-2x.sql'));
if ($mysql === '') { define('ROOT', $site); require_once "$site/app/sqlite.php"; }
foreach (array_filter(array_map('trim', preg_split('/;\s*(?:\r?\n|$)/', $legacySql))) as $stmt) {
    if (!preg_match('/^CREATE TABLE/i', $stmt)) continue;
    pdo()->exec($mysql === '' ? nbSqliteDdl($stmt) : $stmt);
}
$totpRaw = random_bytes(20);
pdo()->prepare('INSERT INTO admins (id, login, password_hash, role, totp_secret, totp_last_step, recovery_codes, created_at, last_login, disabled) VALUES (1, ?, ?, ?, ?, 0, ?, ?, 0, 0)')
    ->execute(['patron', password_hash('Eski-Panel-Sifre-2024', PASSWORD_ARGON2ID), 'owner', $crypto->seal($totpRaw, 'admin-totp:1'), json_encode([password_hash('AAAAA-BBBBB', PASSWORD_DEFAULT)]), time() - 86400 * 30]);
pdo()->prepare('INSERT INTO security_events (at, severity, kind, user_id, ip_hash, detail) VALUES (?, ?, ?, NULL, ?, ?)')->execute([time() - 3600, 'high', 'refresh_reuse', 'x', 'eski olay']);
pdo()->prepare('INSERT INTO settings (name, value, updated_at) VALUES (?, ?, ?)')->execute(['maintenance', '1', time()]);

// Kodlama profilleri (sentetik) ve araç eşlemesi: içe aktarıcı eski şemaya yazar.
function profile(string $series, string $module, int $features): array {
    $list = [];
    for ($i = 0; $i < $features; $i++) {
        $c = ['did' => '0600', 'command_read' => '22 06 00', 'byte_index' => $i % 4, 'bit_mask' => '01', 'value_on' => '01', 'value_off' => '00', 'value_kind' => 'bit'];
        $list[] = ['id' => "f$i", 'category' => 'comfort', 'label' => "Özellik $i", 'description' => 'Açıklama', 'value_kind' => 'bit', 'conditions' => [$c], 'source' => 'gizli'];
    }
    return ['vehicle_series' => $series, 'make' => 'VAG', 'model' => explode('_', $series)[1] . " — $module", 'ecu_module' => $module, 'can_address' => '714', 'can_response' => '77E',
        'addressing' => 'uds', 'writable' => true, 'categories' => ['comfort' => ['icon' => 'bed', 'label' => 'Konfor']], 'features' => $list];
}
file_put_contents("$tmp/profiles/a.json", json_encode(profile('VAG_5K_BCM', 'BCM', 12)));
file_put_contents("$tmp/profiles/b.json", json_encode(profile('VAG_5K_AIRBAG', 'AIRBAG_15', 3)));
file_put_contents("$tmp/profiles/c.json", json_encode(profile('VAG_3C_DASH', 'DASH_17', 4)));
file_put_contents("$tmp/map.json", json_encode(['generations' => [['id' => 'volkswagen-golf-6', 'make' => 'Volkswagen', 'model' => 'Golf', 'name' => 'Golf 6', 'years' => '2008–2013', 'vin' => ['5K'], 'series' => ['VAG:5K']]]]));
exec("$env " . PHP_BINARY . ' ' . escapeshellarg("$site/bin/import.php") . ' --profiles=' . escapeshellarg("$tmp/profiles") . ' --map=' . escapeshellarg("$tmp/map.json") . ' 2>&1', $out, $code);
check($code === 0, 'import into the 2.x schema: ' . implode(' | ', array_slice($out, -3)));

// --- 2) Yükseltme: bin/migrate.php -------------------------------------------------------------------------------
exec("$env " . PHP_BINARY . ' ' . escapeshellarg("$site/bin/migrate.php") . ' 2>&1', $out2, $code);
check($code === 0, 'migrate runs: ' . implode(' | ', array_slice($out2, -4)));
check((string)one("SELECT username FROM admins WHERE id = 1") === 'patron', 'legacy admin moved');
check((string)one("SELECT role FROM admins WHERE id = 1") === 'admin', 'owner becomes admin');
check(one("SELECT totp_enabled_at FROM admins WHERE id = 1") !== null, 'legacy 2FA kept');
check((int)one("SELECT COUNT(*) FROM security_events WHERE kind = 'refresh_reuse' AND severity = 'critical'") === 1, 'legacy events moved and mapped');
check((string)one("SELECT config_value FROM app_config WHERE config_key = 'maintenance_mode'") === 'true', 'legacy maintenance flag moved');
check((int)one('SELECT COUNT(*) FROM modules') === 3, 'modules survive the upgrade');
check((string)one("SELECT setting_value FROM site_settings WHERE setting_key = 'schema_version'") === '31', 'schema version stored');
exec("$env " . PHP_BINARY . ' ' . escapeshellarg("$site/bin/migrate.php") . ' 2>&1', $out3, $code);
check($code === 0 && (int)one('SELECT COUNT(*) FROM admins') === 1, 'migrate is idempotent');
pdo()->exec("UPDATE app_config SET config_value = 'false' WHERE config_key = 'maintenance_mode'");

// --- 3) Sunucuyu aç --------------------------------------------------------------------------------------------------
$log = "$tmp/server.log";
$server = proc_open("exec env PHP_CLI_SERVER_WORKERS=4 $env " . PHP_BINARY . " -d display_errors=0 -S 127.0.0.1:$port -t " . escapeshellarg($site) . ' ' . escapeshellarg("$site/index.php"), [1 => ['file', $log, 'a'], 2 => ['file', $log, 'a']], $pipes);
for ($i = 0; $i < 50; $i++) { if (@fsockopen('127.0.0.1', $port)) break; usleep(100000); }
register_shutdown_function(function () use ($server, $tmp, $failures) { proc_terminate($server); if (!$failures) exec('rm -rf ' . escapeshellarg($tmp)); });

$jar = [];
function http(string $method, string $path, array $post = [], bool $ajax = false, string $who = 'main', array $files = [], array $headers = []): array {
    global $url, $jar;
    $ch = curl_init($url . $path);
    $cookie = implode('; ', array_map(fn($k, $v) => "$k=$v", array_keys($jar[$who] ?? []), $jar[$who] ?? []));
    $h = array_merge($headers, $cookie !== '' ? ['Cookie: ' . $cookie] : [], $ajax ? ['X-Requested-With: nb-ajax'] : []);
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_HEADER => true, CURLOPT_CUSTOMREQUEST => $method, CURLOPT_HTTPHEADER => $h, CURLOPT_TIMEOUT => 60]);
    if ($method === 'POST') curl_setopt($ch, CURLOPT_POSTFIELDS, $files ? $post + $files : http_build_query($post));
    $raw = (string)curl_exec($ch);
    $status = (int)curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    $hs = (int)curl_getinfo($ch, CURLINFO_HEADER_SIZE);
    curl_close($ch);
    $head = substr($raw, 0, $hs); $body = substr($raw, $hs);
    foreach (preg_split('/\r\n/', $head) as $line) {
        if (stripos($line, 'Set-Cookie:') === 0 && preg_match('/^Set-Cookie:\s*([^=]+)=([^;]*)/i', $line, $m)) {
            if ($m[2] === '' || $m[2] === 'deleted' || stripos($line, 'expires=Thu, 01 Jan 1970') !== false) unset($jar[$who][$m[1]]); else $jar[$who][$m[1]] = $m[2];
        }
    }
    $location = preg_match('/^Location:\s*(\S+)/mi', $head, $m) ? $m[1] : '';
    return [$status, $body, $location, $head];
}
function csrfOf(string $html): string { return preg_match('/name="csrf" value="([a-f0-9]+)"/', $html, $m) ? $m[1] : ''; }
function act(string $action, array $fields = [], string $who = 'main', string $page = 'dashboard', array $files = []): array {
    [, $html] = http('GET', '/admin?p=' . $page, [], false, $who);
    [$status, $body] = http('POST', '/admin?p=' . $page, ['csrf' => csrfOf($html), 'action' => $action] + $fields, true, $who, $files);
    $json = json_decode($body, true);
    return is_array($json) ? $json + ['_status' => $status] : ['ok' => false, 'message' => 'HTTP ' . $status . ' ' . mb_substr(strip_tags($body), 0, 200), '_status' => $status];
}
function totpNow(string $b32): string {
    $alpha = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'; $bits = '';
    foreach (str_split(strtoupper(preg_replace('/[^A-Za-z2-7]/', '', $b32))) as $c) $bits .= str_pad(decbin(strpos($alpha, $c)), 5, '0', STR_PAD_LEFT);
    $key = ''; foreach (str_split($bits, 8) as $b) if (strlen($b) === 8) $key .= chr(bindec($b));
    $hash = hash_hmac('sha1', pack('N*', 0, intdiv(time(), 30)), $key, true);
    $o = ord($hash[19]) & 15;
    return str_pad((string)(((ord($hash[$o]) & 127) << 24 | ord($hash[$o + 1]) << 16 | ord($hash[$o + 2]) << 8 | ord($hash[$o + 3])) % 1000000), 6, '0', STR_PAD_LEFT);
}
function rawB32(string $raw): string { $a = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'; $bits = ''; foreach (str_split($raw) as $c) $bits .= str_pad(decbin(ord($c)), 8, '0', STR_PAD_LEFT); $o = ''; foreach (str_split($bits, 5) as $ch) $o .= $a[bindec(str_pad($ch, 5, '0'))]; return $o; }

// --- 4) Herkese açık sayfalar ve API ---------------------------------------------------------------------------------
[$s, $b] = http('GET', '/health');
check($s === 200 && (json_decode($b, true)['ok'] ?? false) === true, 'health');
[$s, $b] = http('GET', '/');
check($s === 200 && str_contains($b, 'OBDeep') && str_contains($b, 'Content-Security-Policy') === false, 'landing page');
[$s, $b] = http('GET', '/gizlilik');
check($s === 200 && str_contains($b, 'Gizlilik politikası'), 'privacy page');
[$s, $b] = http('GET', '/yok-boyle-bir-sayfa');
check($s === 404 && str_contains($b, 'Sayfa bulunamadı'), 'custom 404');
[$s, $b] = http('GET', '/config/config.php');
check($s === 404 && !str_contains($b, '<?php'), 'config not served');
[$s, $b] = http('GET', '/api/v1/status');
$st = json_decode($b, true);
check($s === 200 && $st['coding'] === 'enabled' && $st['version'] === '3.1.3' && $st['maintenance'] === false, 'api status');

// --- 5) Giriş ve 2FA (2.x'ten taşınan sır) ---------------------------------------------------------------------------
[$s, $html] = http('GET', '/admin');
check($s === 200 && str_contains($html, 'Giriş yap') && csrfOf($html) !== '', 'login page');
[$s, $b] = http('POST', '/admin', ['csrf' => csrfOf($html), 'action' => 'login', 'login' => 'patron', 'password' => 'yanlis-sifre']);
check(str_contains($b, 'Kullanıcı adı ya da şifre hatalı'), 'wrong password refused');
[, $html] = http('GET', '/admin');
[$s, $b, $loc] = http('POST', '/admin', ['csrf' => csrfOf($html), 'action' => 'login', 'login' => 'patron', 'password' => 'Eski-Panel-Sifre-2024']);
check($s === 302 && $loc === '/admin', 'password accepted (argon2 hash from 2.x)');
[, $html] = http('GET', '/admin');
check(str_contains($html, 'Doğrulama kodu'), '2FA asked');
$loginStep = intdiv(time(), 30);
[$s, $b, $loc] = http('POST', '/admin', ['csrf' => csrfOf($html), 'action' => 'login_2fa', 'code' => totpNow(rawB32($totpRaw))]);
check($s === 302 && $loc === '/admin', '2FA from 2.x secret works');
[$s, $html] = http('GET', '/admin');
check($s === 200 && str_contains($html, 'Kontrol merkezi') && str_contains($html, 'OBDeep'), 'dashboard after login');
check(str_contains($html, 'Güncelleme tamamlandı'), 'migration report shown once');

// --- 6) Her sayfa açılır --------------------------------------------------------------------------------------------
$pages = ['dashboard' => 'Kontrol merkezi', 'status' => 'Güvenlik durumu', 'users' => 'Kullanıcılar', 'premium' => 'Premium', 'coding' => 'Kodlama işlemleri', 'stats' => 'İstatistikler',
    'catalog' => 'Araçlar ve modüller', 'app' => 'Uygulama ayarları', 'health' => 'API sağlığı', 'shield' => 'Koruma ve yedek', 'team' => 'Ekip', 'audit' => 'Denetim günlüğü',
    'errors' => 'Hatalar', 'update' => 'Güncelleme', 'logs' => 'Sistem günlüğü', 'settings' => 'Sistem ve sürüm', 'profile' => 'Hesabım'];
foreach ($pages as $p => $title) {
    [$s, $b] = http('GET', '/admin?p=' . $p);
    check($s === 200 && str_contains($b, '<h1>' . $title . '</h1>') && !preg_match('/Fatal error|Warning:|Notice:|Uncaught/', $b), "page $p");
}
[$s, $b] = http('GET', '/admin?p=settings');
check(str_contains($b, 'Eşleşmiyor'), 'settings shows the signing key does not match the pinned app key (test keys)');
[$s, $b] = http('GET', '/admin/static/deck.js');
check($s === 200 && str_contains($b, 'nb-ajax'), 'deck script served after login');

// --- 7) CSRF ve yetki -------------------------------------------------------------------------------------------------
[$s, $b] = http('POST', '/admin?p=users', ['action' => 'user_create', 'login' => 'x'], true);
check($s === 403 && str_contains($b, 'Güvenlik doğrulaması'), 'POST without CSRF refused');

// --- 8) Hesaplar ----------------------------------------------------------------------------------------------------
$r = act('user_create', ['login' => 'Ahmet.Usta', 'password' => 'Kirmizi-Arac-2026x', 'days' => '30', 'max_devices' => '2', 'note' => 'sipariş 1001'], 'main', 'users');
check(($r['ok'] ?? false) && str_contains((string)($r['redirect'] ?? ''), 'p=player'), 'user_create: ' . ($r['message'] ?? ''));
$uid = (int)one("SELECT id FROM users WHERE login = 'ahmet.usta'");
check($uid > 0 && (int)one('SELECT premium_until FROM users WHERE id = ?', [$uid]) > time() + 29 * 86400, 'user created lowercase with premium');
$r = act('user_create', ['login' => 'ahmet.usta', 'password' => 'Kirmizi-Arac-2026x'], 'main', 'users');
check(!($r['ok'] ?? true) && str_contains($r['message'], 'zaten'), 'duplicate login refused');
$r = act('user_create', ['login' => 'zayif', 'password' => '12345'], 'main', 'users');
check(!($r['ok'] ?? true), 'weak password refused');
[$s, $b] = http('GET', "/admin?p=player&id=$uid");
check($s === 200 && str_contains($b, 'ahmet.usta') && str_contains($b, 'sipariş 1001'), 'user file');
$r = act('premium_grant', ['user_id' => $uid, 'days' => '0'], 'main', 'premium');
check(($r['ok'] ?? false) && (int)one('SELECT premium_until FROM users WHERE id = ?', [$uid]) >= 4102444800, 'forever premium');
$r = act('user_devices', ['user_id' => $uid, 'max_devices' => '3'], 'main', 'users');
check(($r['ok'] ?? false) && (int)one('SELECT max_devices FROM users WHERE id = ?', [$uid]) === 3, 'device limit saved');
$r = act('user_note', ['user_id' => $uid, 'note' => 'VIP müşteri'], 'main', 'users');
check(($r['ok'] ?? false) && one('SELECT note FROM users WHERE id = ?', [$uid]) === 'VIP müşteri', 'note saved');
[$s, $b] = http('GET', '/admin?search=ahmet', [], true);
$found = json_decode($b, true)['players'] ?? [];
check(count($found) === 1 && $found[0]['username'] === 'ahmet.usta' && $found[0]['level'] === 'Premium', 'quick search');

// API: panelde açılan hesapla uygulama girişi
$device = '0000000a-0000-4000-8000-00000000000a';
$apiLogin = function () use ($url, $device): array {
    $ch = curl_init("$url/api/v1/auth/session");
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_POST => true, CURLOPT_HTTPHEADER => ['Content-Type: application/json'], CURLOPT_POSTFIELDS => json_encode(['name' => 'ahmet.usta', 'password' => 'Kirmizi-Arac-2026x', 'device' => $device, 'device_name' => 'iPhone 15'])]);
    $b = (string)curl_exec($ch); $s = (int)curl_getinfo($ch, CURLINFO_RESPONSE_CODE); curl_close($ch);
    return [$s, json_decode($b, true) ?: []];
};
[$s, $tok] = $apiLogin();
check($s === 200 && isset($tok['access_token']), 'app login with a panel-created account');
check((int)one('SELECT COUNT(*) FROM devices WHERE user_id = ?', [$uid]) === 1, 'device registered');
$r = act('user_ban', ['user_id' => $uid, 'reason' => 'test'], 'main', 'users');
check(($r['ok'] ?? false) && one('SELECT status FROM users WHERE id = ?', [$uid]) === 'suspended', 'suspend');
[$s, $b] = $apiLogin();
check($s === 403 && ($b['error'] ?? '') === 'account_suspended', 'suspended account cannot log in');
$r = act('user_unban', ['user_id' => $uid], 'main', 'users');
check(($r['ok'] ?? false) && one('SELECT status FROM users WHERE id = ?', [$uid]) === 'active', 'reactivate');
$did = (int)one('SELECT id FROM devices WHERE user_id = ?', [$uid]);
$r = act('user_logout_device', ['user_id' => $uid, 'device_id' => $did], 'main', 'users');
check(($r['ok'] ?? false) && (int)one('SELECT revoked FROM devices WHERE id = ?', [$did]) === 1, 'device revoked');
$r = act('user_reset_devices', ['user_id' => $uid], 'main', 'users');
check(($r['ok'] ?? false) && (int)one('SELECT COUNT(*) FROM devices WHERE user_id = ?', [$uid]) === 0, 'devices reset');

// --- 9) Uygulama ayarları -------------------------------------------------------------------------------------------
$r = act('app_save', ['section' => 'maintenance', 'maintenance_mode' => 'on', 'maintenance_message' => 'Bakımdayız'], 'main', 'app');
check(($r['ok'] ?? false), 'maintenance on');
[$s, $b] = http('GET', '/api/v1/status');
check(json_decode($b, true)['maintenance'] === true && json_decode($b, true)['message'] === 'Bakımdayız', 'status reports maintenance');
[$s, $b] = $apiLogin();
check($s === 503 && ($b['error'] ?? '') === 'maintenance' && ($b['message'] ?? '') === 'Bakımdayız', 'API paused in maintenance, with the panel note');
act('app_save', ['section' => 'maintenance', 'maintenance_message' => 'Bakımdayız'], 'main', 'app');
$r = act('app_save', ['section' => 'coding'], 'main', 'app');
[$s, $b] = http('GET', '/api/v1/status');
check(($r['ok'] ?? false) && json_decode($b, true)['coding'] === 'disabled', 'coding switch off');
act('app_save', ['section' => 'coding', 'coding_enabled' => 'on'], 'main', 'app');
[$s, $b] = http('GET', '/api/v1/status');
check(json_decode($b, true)['coding'] === 'enabled' && json_decode($b, true)['maintenance'] === false, 'back to normal');
act('app_save', ['section' => 'coding', 'coding_enabled' => 'on', 'allow_unverified_writes' => 'on'], 'main', 'app');
check(one("SELECT config_value FROM app_config WHERE config_key = 'allow_unverified_writes'") === 'true', 'unverified writes toggled on');
act('app_save', ['section' => 'coding', 'coding_enabled' => 'on'], 'main', 'app');
check(one("SELECT config_value FROM app_config WHERE config_key = 'allow_unverified_writes'") === 'false', 'unverified writes default back off');
$r = act('app_save', ['section' => 'accounts', 'default_max_devices' => '2', 'new_user_premium_days' => '0'], 'main', 'app');
[$s, $b] = http('GET', '/api/v1/status');
check(($r['ok'] ?? false) && json_decode($b, true)['registration'] === false, 'registration switched off from the panel');
act('app_save', ['section' => 'accounts', 'registration_enabled' => 'on', 'default_max_devices' => '2', 'new_user_premium_days' => '0'], 'main', 'app');
[$s, $b] = http('GET', '/api/v1/status');
check(json_decode($b, true)['registration'] === true, 'registration back on');
$r = act('app_save', ['section' => 'version', 'min_app_version' => 'abc'], 'main', 'app');
check(!($r['ok'] ?? true), 'bad version refused');

// --- 10) Kodlama verisi ---------------------------------------------------------------------------------------------
$bcm = (int)one("SELECT id FROM modules WHERE ecu_module = 'BCM'");
$airbag = (int)one("SELECT id FROM modules WHERE ecu_module = 'AIRBAG_15'");
[$s, $b] = http('GET', "/admin?p=module&id=$bcm");
check($s === 200 && str_contains($b, 'Özellik 3') && str_contains($b, '0600'), 'module page decrypts features');
$r = act('feature_save', ['module_id' => $bcm, 'feature_id' => 'f3', 'label' => 'Konfor kapanışı', 'did' => '06 01', 'byte_index' => '7', 'bit_mask' => '80', 'value_on' => '80', 'value_off' => '00'], 'main', 'module&id=' . $bcm);
check(($r['ok'] ?? false), 'feature_save: ' . ($r['message'] ?? ''));
$m = pdo()->query("SELECT payload, profile_key FROM modules WHERE id = $bcm")->fetch();
$data = json_decode($crypto->open((string)$m['payload'], (string)$m['profile_key']), true);
$f3 = array_values(array_filter($data['features'], fn($f) => $f['id'] === 'f3'))[0];
check($f3['label'] === 'Konfor kapanışı' && $f3['conditions'][0]['did'] === '0601' && $f3['conditions'][0]['byte_index'] === 7 && $f3['conditions'][0]['bit_mask'] === '80' && $f3['conditions'][0]['command_read'] === '22 06 01', 'feature re-encrypted with new values');
check(($f3['source'] ?? '') === 'gizli', 'private fields kept in storage');
check((int)one('SELECT COUNT(*) FROM feature_edits WHERE module_id = ?', [$bcm]) >= 5, 'edit history recorded');
$r = act('feature_save', ['module_id' => $bcm, 'feature_id' => 'f3', 'bit_mask' => 'XYZ'], 'main', 'module&id=' . $bcm);
check(!($r['ok'] ?? true) && str_contains($r['message'], 'onaltılık'), 'invalid hex refused');
$r = act('feature_save', ['module_id' => $bcm, 'feature_id' => 'f3', 'byte_index' => '999'], 'main', 'module&id=' . $bcm);
check(!($r['ok'] ?? true), 'byte index out of range refused');
$r = act('module_save', ['module_id' => $airbag, 'writable' => 'on'], 'main', 'module&id=' . $airbag);
check(!($r['ok'] ?? true) && str_contains($r['message'], 'salt okunur'), 'safety module cannot be made writable');
$r = act('module_save', ['module_id' => $bcm, 'write_blocked_reason' => 'SFD kilidi'], 'main', 'module&id=' . $bcm);
check(($r['ok'] ?? false) && (int)one('SELECT writable FROM modules WHERE id = ?', [$bcm]) === 0, 'module made read-only');
act('module_save', ['module_id' => $bcm, 'writable' => 'on'], 'main', 'module&id=' . $bcm);
$r = act('module_save', ['module_id' => $bcm, 'writable' => 'on', 'login_code' => '12a45'], 'main', 'module&id=' . $bcm);
check(!($r['ok'] ?? true), 'non-numeric login code refused');
$r = act('module_save', ['module_id' => $bcm, 'writable' => 'on', 'login_code' => '31347'], 'main', 'module&id=' . $bcm);
check(($r['ok'] ?? false) && one('SELECT login_code FROM modules WHERE id = ?', [$bcm]) === '31347', 'login code saved per module');
[$s, $b] = http('GET', '/admin?p=module&id=' . $bcm);
check($s === 200 && str_contains($b, 'Login kodu'), 'module page shows the login code field');
$unmapped = (int)one("SELECT id FROM platforms WHERE series = '3C'");
$r = act('platform_link', ['platform_id' => $unmapped, 'generation_id' => 'volkswagen-golf-6'], 'main', 'catalog');
check(($r['ok'] ?? false) && (int)one("SELECT COUNT(*) FROM generation_platforms WHERE platform_id = ?", [$unmapped]) === 1, 'platform linked to a generation');
$r = act('generation_save', ['generation_id' => 'volkswagen-golf-6', 'name' => 'Golf VI', 'years' => '2008–2012', 'vin_codes' => '5k, 1k'], 'main', 'catalog');
check(($r['ok'] ?? false) && one("SELECT vin_codes FROM generations WHERE id = 'volkswagen-golf-6'") === '5K,1K', 'generation saved');
foreach (['/admin?p=catalog', '/admin?p=catalog&make=Volkswagen', '/admin?p=catalog&g=volkswagen-golf-6', '/admin?p=catalog&view=unmapped', '/admin?p=catalog&q=BCM', "/admin?p=module&id=$bcm&q=Konfor"] as $path) {
    [$s, $b] = http('GET', $path);
    check($s === 200 && !preg_match('/Fatal error|Warning:|Uncaught/', $b), "catalog view $path");
}

// --- 11) Ekip ve roller ---------------------------------------------------------------------------------------------
$r = act('team_create', ['username' => 'izleyici', 'email' => 'izleyici@example.com', 'password' => 'Mavi-Gozlem-2026x', 'role' => 'viewer', 'confirm_password' => 'Eski-Panel-Sifre-2024'], 'main', 'team');
check(($r['ok'] ?? false), 'viewer created: ' . ($r['message'] ?? ''));
[, $html] = http('GET', '/admin', [], false, 'viewer');
http('POST', '/admin', ['csrf' => csrfOf($html), 'action' => 'login', 'login' => 'izleyici', 'password' => 'Mavi-Gozlem-2026x'], false, 'viewer');
[$s, $b] = http('GET', '/admin?p=users', [], false, 'viewer');
check($s === 200 && str_contains($b, 'İzleyici hesabıyla'), 'viewer sees pages read-only');
$r = act('premium_grant', ['user_id' => $uid, 'days' => '30'], 'viewer', 'users');
check(!($r['ok'] ?? true) && str_contains($r['message'], 'yetkiniz yok'), 'viewer cannot change data');
[$s, $b] = http('GET', '/admin?p=team', [], false, 'viewer');
check(!str_contains($b, '<h1>Ekip</h1>'), 'viewer cannot open admin-only pages');

// --- 12) Kendi 2FA: kapat ve yeniden kur ----------------------------------------------------------------------------
$r = act('totp_disable', ['code' => totpNow(rawB32($totpRaw)), 'confirm_password' => 'Eski-Panel-Sifre-2024'], 'main', 'profile');
if (intdiv(time(), 30) === $loginStep) {
    // Aynı 30 saniyelik pencerede, girişte kullanılan kod ikinci kez geçmez.
    check(!($r['ok'] ?? true), 'a TOTP code cannot be used twice');
    // 2.x'ten taşınan kurtarma kodu çalışır:
    $r = act('totp_disable', ['code' => 'AAAAA-BBBBB', 'confirm_password' => 'Eski-Panel-Sifre-2024'], 'main', 'profile');
    check(($r['ok'] ?? false), '2FA disabled with a recovery code carried over from 2.x: ' . ($r['message'] ?? ''));
} else {
    // Pencere değişti: yeni kod geçerli ve 2FA kapanmış olmalı.
    check(($r['ok'] ?? false), '2FA disabled with a fresh code: ' . ($r['message'] ?? ''));
}
$r = act('totp_begin', [], 'main', 'profile');
$secret = str_replace(' ', '', (string)($r['data']['secret'] ?? ''));
check(($r['ok'] ?? false) && strlen($secret) === 32 && str_starts_with((string)$r['data']['uri'], 'otpauth://totp/OBDeep%20Panel'), '2FA setup started');
sleep(1);
$r = act('totp_enable', ['code' => totpNow($secret), 'confirm_password' => 'Eski-Panel-Sifre-2024'], 'main', 'profile');
check(($r['ok'] ?? false) && count($r['data']['recovery'] ?? []) === 8, '2FA enabled with recovery codes');

// --- 13) Hatalar, güvenlik, denetim zinciri -------------------------------------------------------------------------
$r = act('error_test', [], 'main', 'errors');
check(($r['ok'] ?? false) && (int)one("SELECT COUNT(*) FROM error_groups WHERE level = 'Test'") === 1, 'error test recorded');
$r = act('errors_resolve_all', [], 'main', 'errors');
check(($r['ok'] ?? false) && (int)one("SELECT COUNT(*) FROM error_groups WHERE status = 'open'") === 0, 'errors resolved');
$r = act('security_scan', [], 'main', 'status');
check(($r['ok'] ?? false) && str_contains($r['message'], 'kapalı'), 'exposure scan: ' . ($r['message'] ?? ''));
$r = act('sec_ack', ['id' => 0], 'main', 'status');
check(($r['ok'] ?? false), 'events acknowledged');
[$s, $b] = http('GET', '/admin?p=audit');
check(str_contains($b, 'Zincir sağlam'), 'audit chain intact');
check((int)one("SELECT COUNT(*) FROM admin_audit_log WHERE action = 'feature_save'") === 1, 'coding edits audited');

// --- 14) Güncelleme: kendi paketinin bir üst sürümü ------------------------------------------------------------------
$pkg = "$tmp/pkg"; exec('cp -R ' . escapeshellarg($root) . ' ' . escapeshellarg($pkg));
file_put_contents("$pkg/app/version.php", "<?php\nreturn '3.1.4';\n");
foreach (['config/config.php', 'storage/installed.php'] as $f) @unlink("$pkg/$f");
$zipPath = "$tmp/obdeep-backend-3.1.4.zip";
$zip = new ZipArchive(); $zip->open($zipPath, ZipArchive::CREATE);
$it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($pkg, FilesystemIterator::SKIP_DOTS));
foreach ($it as $file) { $rel = substr($file->getPathname(), strlen($pkg) + 1); if (!str_starts_with($rel, 'tests/')) $zip->addFile($file->getPathname(), 'obdeep-backend/' . $rel); }
$zip->close();
$r = act('update_upload', [], 'main', 'update', ['zip' => new CURLFile($zipPath, 'application/zip', 'obdeep-backend-3.1.4.zip')]);
check(($r['ok'] ?? false), 'update uploaded and analysed: ' . ($r['message'] ?? ''));
[$s, $b] = http('GET', '/admin?p=update');
check(str_contains($b, '3.1.3') && str_contains($b, '3.1.4') && str_contains($b, 'OBDeep'), 'update report shows versions and project');
$pending = preg_match('/name="upload_id" value="([a-f0-9]+)"/', $b, $mm) ? $mm[1] : '';
$r = act('update_apply', ['upload_id' => $pending, 'confirm_password' => 'Eski-Panel-Sifre-2024'], 'main', 'update');
check(($r['ok'] ?? false) && str_contains((string)$r['message'], '3.1.4'), 'update applied: ' . mb_substr((string)($r['message'] ?? ''), 0, 300));
[$s, $b] = http('GET', '/health');
check((json_decode($b, true)['version'] ?? '') === '3.1.4', 'new version live');
check(is_file("$site/storage/hub/backups/" . (scandir("$site/storage/hub/backups")[2] ?? 'x')), 'code backup kept');

// PHP'nin kendi başlangıç uyarıları (ör. CI'daki JIT/kapsama eklentisi: "in Unknown on line 0") koddan değil.
$serverLog = (string)preg_replace('/^.*in Unknown on line 0.*$/m', '', (string)@file_get_contents($log));
check(!preg_match('/PHP (Fatal|Warning|Parse)/', $serverLog), 'no PHP warnings in the server log' . (preg_match('/PHP (Fatal|Warning|Parse)[^\n]*/', $serverLog, $wm) ? ': ' . $wm[0] : ''));
$errs = pdo()->query("SELECT level, message, file, line FROM error_groups WHERE level <> 'Test'")->fetchAll();
check(!$errs, 'no server errors recorded' . ($errs ? ': ' . json_encode(array_slice($errs, 0, 3), JSON_UNESCAPED_UNICODE) : ''));

echo "$checks panel checks, $failures failed" . ($mysql !== '' ? ' (MySQL)' : ' (SQLite)') . "\n";
exit($failures ? 1 : 0);
