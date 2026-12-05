<?php
declare(strict_types=1);

if (PHP_SAPI !== 'cli' && realpath((string)($_SERVER['SCRIPT_FILENAME'] ?? '')) === __FILE__) { http_response_code(404); exit; }

if (PHP_SAPI !== 'cli' && !headers_sent()) {
    if (function_exists('header_remove')) header_remove('X-Powered-By');
    header('X-Content-Type-Options: nosniff');
    header('X-Frame-Options: DENY');
    header('Referrer-Policy: same-origin');
    header('Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), usb=(), interest-cohort=()');
    header('Cross-Origin-Opener-Policy: same-origin');
    header('X-Permitted-Cross-Domain-Policies: none');
    $obHttps = (($_SERVER['HTTPS'] ?? '') !== '' && ($_SERVER['HTTPS'] ?? '') !== 'off') || strtolower((string)($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '')) === 'https' || (int)($_SERVER['SERVER_PORT'] ?? 0) === 443;
    if ($obHttps) header('Strict-Transport-Security: max-age=63072000; includeSubDomains');
}

if (!defined('ROOT')) define('ROOT', dirname(__DIR__));
const OB_NAME = 'OBDeep';
/** Ed25519 public key pinned in the iOS app (CodingAPI.swift, Server.signingKey). The server's signing key must match it. */
const OB_APP_SIGNING_KEY = 'tL2gJaXeUZ3qyqY9hC3h5lhrgHZNLlgDOPkZQXMn0Ks=';

// Kodlama motoru (OBDeep\App, Auth, Coding, Crypto, Db, Guard, Settings) app/lib altında.
spl_autoload_register(static function (string $class): void {
    if (str_starts_with($class, 'OBDeep\\')) {
        $file = ROOT . '/app/lib/' . str_replace('\\', '/', substr($class, 7)) . '.php';
        if (is_file($file)) require $file;
    }
});

/*
 * Gizli klasör: yedekler ve günlükler web kökünün dışında (mümkünse) tutulur.
 * Dışarısı yazılamıyorsa storage altında tahmin edilemez adlı bir klasör kullanılır.
 */
function nbPrivateDir(string $sub = ''): string {
    static $base = null;
    if ($base === null) {
        $forced = getenv('OBDEEP_PRIVATE') ?: '';
        $outside = dirname(ROOT) . '/obdeep-private';
        if ($forced !== '' && (@is_dir($forced) || @mkdir($forced, 0700, true))) $base = $forced;
        elseif ((@is_dir($outside) || @mkdir($outside, 0700, true)) && @is_writable($outside)) $base = $outside;
        else {
            $map = ROOT . '/storage/private.php';
            $name = is_file($map) ? (string)(include $map) : '';
            if (!preg_match('/^p-[a-f0-9]{32}$/', $name)) {
                $name = 'p-' . bin2hex(random_bytes(16));
                @file_put_contents($map, "<?php\nif (!defined('ROOT')) { http_response_code(404); exit; }\nreturn '$name';\n", LOCK_EX);
            }
            $base = ROOT . '/storage/' . $name;
            if (!is_dir($base)) @mkdir($base, 0700, true);
            if (!is_file("$base/index.php")) @file_put_contents("$base/index.php", "<?php http_response_code(404);\n");
        }
    }
    if ($sub === '') return $base;
    $dir = $base . '/' . $sub;
    if (!is_dir($dir)) @mkdir($dir, 0700, true);
    return $dir;
}

/**
 * Ayar dosyası: config/config.php. 2.x kurulumlarında ayarlar private/config/config.php içindeydi; o dosya
 * yerinde kalır ve okunur, böylece anahtarlar (uygulamanın sabitlediği imza anahtarı dahil) aynen sürer.
 */
function obConfigFile(): ?string {
    $env = getenv('OBDEEP_CONFIG') ?: '';
    foreach (array_filter([$env, ROOT . '/config/config.php', ROOT . '/private/config/config.php', dirname(ROOT) . '/obdeep/config/config.php']) as $file) {
        if (is_file($file)) return $file;
    }
    return null;
}

function obConfigNormalize(array $c): array {
    if (!is_array($c['app'] ?? null)) $c['app'] = [];
    if (empty($c['app']['url'])) {
        $host = preg_replace('/[^A-Za-z0-9.:-]/', '', (string)($_SERVER['HTTP_HOST'] ?? ''));
        $c['app']['url'] = $host !== '' ? 'https://' . $host : 'https://obdeep.aydworks.com.tr';
    }
    $c['app']['name'] ??= 'OBDeep';
    if (!is_array($c['security'] ?? null)) $c['security'] = [];
    // 2.x ayarlarında ayrı bir ana anahtar yoktu: depolama anahtarından türetilir (her istekte aynı sonuç).
    if (strlen((string)($c['security']['master_key'] ?? '')) < 32 && !empty($c['keys']['storage'])) {
        $c['security']['master_key'] = bin2hex(hash_hkdf('sha256', (string)base64_decode((string)$c['keys']['storage'], true), 48, 'obdeep/panel-master'));
    }
    // 2.x eski panel ayarları: Telegram ve IP listesi panel ayarlarına taşınır (setup.php).
    return $c;
}

ini_set('display_errors', '0');
ini_set('log_errors', '1');
if (is_writable(nbPrivateDir('logs'))) ini_set('error_log', nbPrivateDir('logs') . '/php-' . date('Y-m') . '.log');
$obConfigFile = obConfigFile();
$CONFIG = $obConfigFile !== null ? require $obConfigFile : [];
if (!is_array($CONFIG)) $CONFIG = [];
if ($CONFIG) $CONFIG = obConfigNormalize($CONFIG);
date_default_timezone_set(getenv('OBDEEP_TZ') ?: 'Europe/Istanbul');

require_once ROOT . '/app/web.php';

set_exception_handler(function (Throwable $e): void {
    nbReport($e);
    if (str_starts_with(routePath(), '/api/')) {
        jsonOut(['error' => 'server_error'], 500);
    }
    webError(500);
});

require_once ROOT . '/app/errors.php';

function cfg(string $path, mixed $default = null): mixed {
    global $CONFIG;
    $value = $CONFIG;
    foreach (explode('.', $path) as $key) {
        if (!is_array($value) || !array_key_exists($key, $value)) return $default;
        $value = $value[$key];
    }
    return $value;
}

/** MySQL bağlantısı. 'dsn' verilmişse (2.x ayarları ve testler) o kullanılır. */
function db(): PDO {
    static $pdo;
    if ($pdo instanceof PDO) return $pdo;
    $d = cfg('db');
    if (!is_array($d) || (empty($d['dsn']) && empty($d['name']))) throw new RuntimeException('Veritabanı ayarı yok; önce /install çalıştırılmalı.');
    $dsn = !empty($d['dsn']) ? (string)$d['dsn'] : "mysql:host={$d['host']};port=" . (int)($d['port'] ?? 3306) . ";dbname={$d['name']};charset=" . ($d['charset'] ?? 'utf8mb4');
    $pdo = new PDO($dsn, $d['user'] ?? null, $d['pass'] ?? null, [
        PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        PDO::ATTR_EMULATE_PREPARES => false,
    ]);
    if (dbDriver() === 'sqlite') { require_once ROOT . '/app/sqlite.php'; nbSqliteInit($pdo); }
    else { try { $pdo->exec("SET time_zone='" . date('P') . "'"); } catch (PDOException $e) { nbReport($e); } }
    return $pdo;
}

function dbDriver(): string {
    static $driver = null;
    if ($driver !== null) return $driver;
    $d = cfg('db');
    $dsn = is_array($d) ? (string)($d['dsn'] ?? '') : '';
    return $driver = str_starts_with($dsn, 'sqlite:') ? 'sqlite' : 'mysql';
}

function q(string $sql, array $params = []): PDOStatement {
    if (dbDriver() === 'sqlite') { db(); $sql = nbSqliteSql($sql); }
    $statement = db()->prepare($sql);
    $statement->execute($params);
    return $statement;
}

/** Kodlama motorunun bağlantısı: panel ve API aynı PDO'yu kullanır. */
function obDb(): OBDeep\Db {
    static $db = null;
    return $db ??= OBDeep\Db::fromPdo(db());
}

function obCrypto(): OBDeep\Crypto {
    static $crypto = null;
    return $crypto ??= OBDeep\Crypto::fromConfig((array)cfg('keys', []));
}

/** Sunucunun imza anahtarının açık hali (uygulamadaki sabitle karşılaştırmak için). */
function obSigningPublicKey(): string {
    try { return (string)(obCrypto()->publicKeys()['signing'] ?? ''); } catch (Throwable $e) { return ''; }
}

function jsonOut(mixed $data, int $code = 200): never {
    while (ob_get_level() > 0) ob_end_clean();
    http_response_code($code);
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    echo json_encode($data, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
    exit;
}

function routePath(): string {
    $path = parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/';
    return '/' . trim($path, '/');
}

/* ---------------- Uygulamanın uzaktan ayarları (app_config) ---------------- */

function &configCache(bool $reset = false): array {
    static $cache = null;
    if ($reset) $cache = null;
    if ($cache === null) {
        $cache = [];
        foreach (q('SELECT config_key,config_value FROM app_config')->fetchAll() as $row) $cache[$row['config_key']] = (string)$row['config_value'];
    }
    return $cache;
}

function configValue(string $key, mixed $default = null): mixed {
    $cache = &configCache();
    if (!array_key_exists($key, $cache)) return $default;
    $raw = $cache[$key];
    $decoded = json_decode($raw, true);
    return json_last_error() === JSON_ERROR_NONE ? $decoded : $raw;
}

function configBool(string $key, bool $default = false): bool {
    $value = configValue($key, $default);
    if (is_string($value)) return in_array(strtolower($value), ['1', 'true', 'yes', 'on'], true);
    return (bool)$value;
}

function saveConfigValue(string $key, mixed $value): void {
    $encoded = json_encode($value, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    q('INSERT INTO app_config(config_key,config_value) VALUES(?,?) ON DUPLICATE KEY UPDATE config_value=VALUES(config_value)', [$key, $encoded]);
    $cache = &configCache();
    $cache[$key] = (string)$encoded;
}

/* ---------------- Sunucu tarafı ayarlar (site_settings) ---------------- */

function site(string $key, string $default = ''): string {
    $value = q('SELECT setting_value FROM site_settings WHERE setting_key=?', [$key])->fetchColumn();
    return $value === false ? $default : (string)$value;
}

function saveSite(string $key, string $value): void {
    q('INSERT INTO site_settings(setting_key,setting_value) VALUES(?,?) ON DUPLICATE KEY UPDATE setting_value=VALUES(setting_value)', [$key, $value]);
}

/* ---------------- Anahtarlar ve şifreleme ---------------- */

function nbKey(string $purpose): string {
    static $cache = [];
    return $cache[$purpose] ??= hash_hkdf('sha256', (string)cfg('security.master_key'), 32, 'obdeep/v3/' . $purpose);
}

function encryptSecret(string $value): string {
    if ($value === '') return '';
    $iv = random_bytes(12); $tag = '';
    $cipher = openssl_encrypt($value, 'aes-256-gcm', nbKey('secrets'), OPENSSL_RAW_DATA, $iv, $tag, 'obdeep-secret');
    if ($cipher === false) throw new RuntimeException('Şifreleme başarısız.');
    return 'v2:' . base64_encode($iv . $tag . $cipher);
}

function decryptSecret(string $value): string {
    if ($value === '' || !str_starts_with($value, 'v2:')) return '';
    $raw = base64_decode(substr($value, 3), true);
    if ($raw === false || strlen($raw) < 28) return '';
    $plain = openssl_decrypt(substr($raw, 28), 'aes-256-gcm', nbKey('secrets'), OPENSSL_RAW_DATA, substr($raw, 0, 12), substr($raw, 12, 16), 'obdeep-secret');
    return $plain === false ? '' : $plain;
}

/** Gizli site ayarı (şifreli saklanır). */
function secretSetting(string $key): string { return decryptSecret(site($key)); }
function saveSecretSetting(string $key, string $value): void { saveSite($key, $value === '' ? '' : encryptSecret($value)); }

/* ---------------- Hız sınırı ---------------- */

function clientIpHash(): string {
    return hash('sha256', (string)($_SERVER['REMOTE_ADDR'] ?? 'local'));
}

function throttle(string $bucket, int $limit, int $windowSeconds): void {
    $hash = hash('sha256', $bucket);
    $now = time();
    $cutoff = $now - $windowSeconds;
    try {
        q('INSERT INTO rate_limits(bucket,window_start,hits) VALUES(?,?,1) ON DUPLICATE KEY UPDATE hits=IF(window_start<=?,1,hits+1), window_start=IF(window_start<=?,?,window_start)', [$hash, $now, $cutoff, $cutoff, $now]);
        $hits = (int)q('SELECT hits FROM rate_limits WHERE bucket=?', [$hash])->fetchColumn();
        if (random_int(1, 200) === 1) q('DELETE FROM rate_limits WHERE window_start<?', [$now - 86400]);
    } catch (PDOException $e) {
        nbReport($e);
        return;
    }
    if ($hits > $limit) {
        header('Retry-After: ' . $windowSeconds);
        jsonOut(['ok' => false, 'error' => 'Çok fazla istek. Biraz sonra tekrar dene.'], 429);
    }
}

/* ---------------- Panel CSRF ---------------- */

function csrf(): string {
    if (empty($_SESSION['csrf'])) $_SESSION['csrf'] = bin2hex(random_bytes(24));
    return (string)$_SESSION['csrf'];
}

function checkCsrf(): void {
    if (empty($_SESSION['csrf']) || !is_string($_POST['csrf'] ?? null) || !hash_equals((string)$_SESSION['csrf'], (string)$_POST['csrf'])) {
        webError(419);
    }
}

/* ---------------- Zincirli denetim günlüğü ---------------- */

function auditRowHash(string $prev, array $row): string {
    return hash_hmac('sha256', implode('|', [$prev, (string)$row['admin_id'], (string)$row['action'], (string)$row['details'], (string)$row['ip'], (string)$row['created_at']]), nbKey('audit'));
}

function logAdmin(?int $id, string $action, array $details = []): void {
    $row = ['admin_id' => $id, 'action' => mb_substr($action, 0, 80), 'details' => json_encode($details, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES), 'ip' => substr((string)($_SERVER['REMOTE_ADDR'] ?? 'cli'), 0, 45), 'created_at' => date('Y-m-d H:i:s')];
    $own = !db()->inTransaction();
    if ($own) db()->beginTransaction();
    try {
        $prev = (string)(q('SELECT row_hash FROM admin_audit_log WHERE row_hash IS NOT NULL ORDER BY id DESC LIMIT 1 FOR UPDATE')->fetchColumn() ?: 'genesis');
        q('INSERT INTO admin_audit_log(admin_id,action,details,ip,created_at,prev_hash,row_hash) VALUES(?,?,?,?,?,?,?)', [$row['admin_id'], $row['action'], $row['details'], $row['ip'], $row['created_at'], $prev, auditRowHash($prev, $row)]);
        if ($own) db()->commit();
    } catch (Throwable $e) {
        if ($own && db()->inTransaction()) db()->rollBack();
        throw $e;
    }
}

function auditVerify(int $limit = 50000): array {
    $prev = 'genesis'; $checked = 0;
    foreach (q('SELECT id,admin_id,action,details,ip,created_at,prev_hash,row_hash FROM admin_audit_log WHERE row_hash IS NOT NULL ORDER BY id ASC LIMIT ' . (int)$limit)->fetchAll() as $row) {
        $checked++;
        if (!hash_equals((string)$row['prev_hash'], $prev) || !hash_equals((string)$row['row_hash'], auditRowHash($prev, $row))) return ['ok' => false, 'checked' => $checked, 'broken_at' => (int)$row['id']];
        $prev = (string)$row['row_hash'];
    }
    return ['ok' => true, 'checked' => $checked, 'broken_at' => null];
}

require_once ROOT . '/app/setup.php';
require_once ROOT . '/app/security.php';
require_once ROOT . '/app/hardening.php';
require_once ROOT . '/app/guard.php';
require_once ROOT . '/app/obdeep.php';

if (PHP_SAPI !== 'cli') {
    $setup = setupState();
    $installRoute = in_array(routePath(), ['/install', '/install.php'], true);
    if ($setup === 'unconfigured' && !nbInstalled()) {
        if (!$installRoute && !str_starts_with(routePath(), '/assets/')) {
            if (str_starts_with(routePath(), '/api/')) jsonOut(['error' => 'not_installed'], 503);
            header('Location: /install'); exit;
        }
    } elseif ($setup !== 'ready') {
        setupRecovery($setup);
    }
}
if ($CONFIG && setupState() === 'ready') ensureSchema();

/* ---------------- Panel oturumları veritabanında ---------------- */

final class DbSessionHandler implements SessionHandlerInterface {
    private static function key(string $id): string { return hash('sha256', $id); }
    public function open(string $path, string $name): bool { return true; }
    public function close(): bool { return true; }
    public function read(string $id): string|false {
        $data = q('SELECT data FROM admin_sessions WHERE id=? AND last_seen>DATE_SUB(NOW(),INTERVAL 30 DAY)', [self::key($id)])->fetchColumn();
        return $data === false ? '' : (string)$data;
    }
    public function write(string $id, string $data): bool {
        $uid = isset($_SESSION['admin_id']) ? (int)$_SESSION['admin_id'] : null;
        q('INSERT INTO admin_sessions(id,data,user_id,ip,user_agent,remember,last_seen) VALUES(?,?,?,?,?,?,NOW()) ON DUPLICATE KEY UPDATE data=VALUES(data),user_id=VALUES(user_id),ip=VALUES(ip),user_agent=VALUES(user_agent),remember=VALUES(remember),last_seen=NOW()',
            [self::key($id), $data, $uid, clientIp(), mb_substr((string)($_SERVER['HTTP_USER_AGENT'] ?? ''), 0, 250), !empty($_SESSION['remember']) ? 1 : 0]);
        return true;
    }
    public function destroy(string $id): bool { q('DELETE FROM admin_sessions WHERE id=?', [self::key($id)]); return true; }
    public function gc(int $max_lifetime): int|false {
        q('DELETE FROM admin_sessions WHERE last_seen<DATE_SUB(NOW(),INTERVAL 30 DAY) OR (user_id IS NULL AND last_seen<DATE_SUB(NOW(),INTERVAL 3 HOUR))');
        return 0;
    }
}

function sessionCookie(int $days): void {
    setcookie(session_name(), (string)session_id(), ['expires' => $days > 0 ? time() + $days * 86400 : 0, 'path' => '/', 'secure' => isHttps(), 'httponly' => true, 'samesite' => 'Lax']);
}

$obPath = (string)parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH);
if (PHP_SAPI !== 'cli' && session_status() !== PHP_SESSION_ACTIVE && (str_starts_with($obPath, '/admin') || str_starts_with($obPath, '/install') || $obPath === '/approve')) {
    ini_set('session.use_strict_mode', '1');
    ini_set('session.use_only_cookies', '1');
    ini_set('session.gc_maxlifetime', (string)(30 * 86400));
    // __Host- öneki yalnızca path=/ ve secure ile geçerlidir; ikisi de sağlanıyor.
    session_name(isHttps() ? '__Host-obsid' : 'obsid');
    session_set_cookie_params(['lifetime' => 0, 'httponly' => true, 'secure' => isHttps(), 'samesite' => 'Lax', 'path' => '/']);
    if ($CONFIG && setupState() === 'ready') session_set_save_handler(new DbSessionHandler(), true);
    session_start();
    if (!empty($_SESSION['remember']) && (int)($_SESSION['cookie_refreshed'] ?? 0) < time() - 86400) { $_SESSION['cookie_refreshed'] = time(); sessionCookie(30); }
}
if ($CONFIG && setupState() === 'ready' && strlen((string)cfg('security.master_key', '')) < 32) {
    throw new RuntimeException('config/config.php içinde güvenli bir master_key tanımlayın.');
}

function b64url(string $value): string {
    return rtrim(strtr(base64_encode($value), '+/', '-_'), '=');
}

function b64urlDecode(string $value): string|false {
    $padding = strlen($value) % 4;
    if ($padding) $value .= str_repeat('=', 4 - $padding);
    return base64_decode(strtr($value, '-_', '+/'), true);
}

/** Komut satırı araçları (bin/) için: normalize edilmiş ayarlar. */
function obdeep_config(): array {
    global $CONFIG;
    if (!$CONFIG) throw new RuntimeException('Ayar dosyası yok: önce /install ile kur ya da config/config.php oluştur.');
    return $CONFIG;
}
