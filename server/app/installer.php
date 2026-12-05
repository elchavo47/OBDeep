<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * OBDeep kurulum sihirbazı (yalnızca boş bir sunucu için).
 * - Boş veritabanı: bütün tabloları kurar, ilk yönetici hesabını açar, kodlama anahtarlarını üretir.
 * - 2.x kurulumu (private/config/config.php var) burada hiç açılmaz: ayarlar ve anahtarlar olduğu gibi okunur,
 *   veritabanı ilk istekte kendiliğinden yeni yapıya getirilir.
 * Kurulum bittikten sonra kalıcı olarak kilitlenir.
 */

if (nbInstalled()) { if (setupState() === 'ready') { header('Location: /admin'); exit; } setupRecovery(setupState()); }
header('Cache-Control: no-store');
header("Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; font-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'");
header('X-Robots-Tag: noindex');

$host = preg_replace('/[^A-Za-z0-9.:-]/', '', (string)($_SERVER['HTTP_HOST'] ?? 'localhost'));
$error = '';
$values = ['app_url' => (isHttps() ? 'https://' : 'http://') . $host, 'db_host' => 'localhost', 'db_port' => '3306', 'db_name' => '', 'db_user' => '', 'admin_user' => '', 'admin_email' => ''];
function installH($v): string { return htmlspecialchars((string)$v, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }

$requirements = [
    'PHP 8.1 veya üstü' => version_compare(PHP_VERSION, '8.1.0', '>='),
    'PDO MySQL' => extension_loaded('pdo_mysql'),
    'sodium (kodlama şifrelemesi)' => extension_loaded('sodium'),
    'OpenSSL' => extension_loaded('openssl'),
    'mbstring' => extension_loaded('mbstring'),
    'zip (güncelleme ve yedek)' => class_exists('ZipArchive'),
    'cURL (Telegram)' => extension_loaded('curl'),
    'config ve storage yazılabilir' => is_writable(ROOT . '/config') && is_writable(ROOT . '/storage'),
];
$ready = !in_array(false, $requirements, true);

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'POST') {
    checkCsrf();
    foreach ($values as $key => $default) $values[$key] = trim((string)($_POST[$key] ?? $default));
    $lock = null;
    try {
        if (!$ready) throw new RuntimeException('Sunucu gereksinimleri karşılanmıyor (yukarıdaki listeye bak).');
        $dbHost = $values['db_host'];
        $port = filter_var($values['db_port'], FILTER_VALIDATE_INT);
        $name = $values['db_name'];
        $user = $values['db_user'];
        $pass = (string)($_POST['db_pass'] ?? '');
        $admin = mb_strtolower($values['admin_user']);
        $email = strtolower($values['admin_email']);
        $password = (string)($_POST['admin_pass'] ?? '');
        $url = rtrim($values['app_url'], '/');

        if (!preg_match('/^[a-zA-Z0-9_.:-]+$/', $dbHost) || !$port || $port < 1 || $port > 65535 || !preg_match('/^[a-zA-Z0-9_]{1,64}$/', $name) || $user === '') throw new RuntimeException('Veritabanı bilgilerini kontrol edin.');
        if (!filter_var($url, FILTER_VALIDATE_URL) || !in_array(parse_url($url, PHP_URL_SCHEME), ['http', 'https'], true)) throw new RuntimeException('Geçerli bir HTTP/HTTPS site adresi girin.');
        if (!preg_match('/^[a-z0-9._-]{3,32}$/', $admin)) throw new RuntimeException('Yönetici kullanıcı adı 3-32 karakter olmalı; harf, rakam, nokta, tire.');
        if ($email !== '' && !filter_var($email, FILTER_VALIDATE_EMAIL)) throw new RuntimeException('Yönetici e-postası geçerli değil.');
        if (!nbPasswordStrong($password)) throw new RuntimeException('Şifre en az 12 karakter olmalı, harf ve rakam içermeli; yaygın şifreler kabul edilmez.');

        // Kodlama anahtarları: eski sunucudan taşınıyorsa dördü birden girilir (uygulama imza anahtarını sabitler).
        $keys = [];
        $given = array_filter(array_map(fn($k) => trim((string)($_POST['key_' . $k] ?? '')), ['storage' => 'storage', 'exchange' => 'exchange', 'signing' => 'signing', 'pepper' => 'pepper']));
        if ($given) {
            foreach (['storage', 'exchange', 'signing', 'pepper'] as $k) {
                $raw = base64_decode((string)($given[$k] ?? ''), true);
                if ($raw === false || strlen($raw) !== 32) throw new RuntimeException('Mevcut anahtarları taşıyorsan dördünü de eski config.php\'deki gibi (base64, 32 bayt) gir: ' . $k);
                $keys[$k] = $given[$k];
            }
        } else {
            foreach (['storage', 'exchange', 'signing', 'pepper'] as $k) $keys[$k] = base64_encode(random_bytes(32));
        }

        $lock = fopen(nbPrivateDir() . '/install.lock', 'c');
        if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) throw new RuntimeException('Başka bir kurulum devam ediyor.');

        $pdo = new PDO("mysql:host=$dbHost;port=$port;dbname=$name;charset=utf8mb4", $user, $pass, [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
        $tables = $pdo->query('SHOW TABLES')->fetchAll(PDO::FETCH_COLUMN);
        if ($tables) throw new RuntimeException('Bu veritabanı boş değil. OBDeep için boş bir veritabanı seç (2.x kurulumunu yükseltmek için sihirbaz gerekmez; eski ayar dosyası yerinde durmalı).');

        $cfg = [
            'app' => ['name' => 'OBDeep', 'url' => $url],
            'db' => ['host' => $dbHost, 'port' => $port, 'name' => $name, 'user' => $user, 'pass' => $pass, 'charset' => 'utf8mb4'],
            'security' => ['master_key' => bin2hex(random_bytes(48))],
            'keys' => $keys,
            'limits' => ['requests_per_minute_per_ip' => 120, 'module_lists_per_hour' => 60, 'module_requests_per_minute' => 30, 'modules_per_day' => 60, 'platforms_per_day' => 4, 'refusals_before_suspend' => 25],
            'trusted_proxy' => false,
            'trusted_proxy_ip_header' => '',
        ];
        $contents = "<?php\n// OBDeep sunucu ayarları. Bu dosyayı kimseyle paylaşma; keys kaybolursa kodlama verisi okunamaz, master_key kaybolursa şifreli panel ayarları okunamaz.\nreturn " . var_export($cfg, true) . ";\n";
        $temp = ROOT . '/config/.install-' . bin2hex(random_bytes(8)) . '.tmp';
        if (file_put_contents($temp, $contents, LOCK_EX) === false) throw new RuntimeException('Ayar dosyası oluşturulamadı.');
        chmod($temp, 0600);
        if (!rename($temp, ROOT . '/config/config.php')) throw new RuntimeException('Ayar dosyası kaydedilemedi.');

        $GLOBALS['CONFIG'] = obConfigNormalize($cfg);
        ensureSchema(true);
        q("INSERT INTO admins(username,email,password,role,status) VALUES(?,?,?,'admin','active')", [$admin, $email !== '' ? $email : null, password_hash($password, PASSWORD_DEFAULT)]);
        saveSite('cron_key', bin2hex(random_bytes(20)));
        logAdmin(null, 'install', ['mode' => 'fresh', 'version' => boxVersion(), 'keys' => $given ? 'taşındı' : 'yeni']);
        watchRefresh();
        nbMarkInstalled();

        session_regenerate_id(true);
        $_SESSION['csrf'] = bin2hex(random_bytes(24));
        header('Location: /admin');
        exit;
    } catch (Throwable $e) {
        nbReport($e);
        @unlink(ROOT . '/config/config.php'); @unlink(ROOT . '/storage/installed.php');
        $error = $e instanceof RuntimeException && !($e instanceof PDOException) ? $e->getMessage() : ($e instanceof PDOException ? 'Veritabanına bağlanılamadı ya da tablo oluşturulamadı: ' . $e->getMessage() : 'Kurulum tamamlanamadı. Ayrıntı PHP hata günlüğünde.');
    } finally {
        if (is_resource($lock)) { flock($lock, LOCK_UN); fclose($lock); }
    }
}
?>
<!doctype html>
<html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow"><title>Kurulum · OBDeep</title><link rel="icon" href="/assets/favicon.svg" type="image/svg+xml"><link rel="stylesheet" href="/assets/deck.css?v=<?=installH(boxVersion())?>"><script src="/assets/theme.js?v=<?=installH(boxVersion())?>"></script></head>
<body class="setup"><main class="card setup-card">
<header class="card-head"><div class="auth-brand"><?=brandMarkInstall()?><span>OBDeep<small>İlk kurulum</small></span></div></header>
<h1>Sunucuyu ayağa kaldıralım</h1><p class="muted">Boş bir veritabanı, site adresi ve ilk yönetici hesabı. Kurulum bittikten sonra bu sayfa kalıcı olarak kilitlenir.</p>
<ul class="req-list">
<?php foreach ($requirements as $label => $ok): ?><li class="<?=$ok ? 'ok' : 'bad'?>"><span class="dot <?=$ok ? 'ok' : 'bad'?>"></span><?=installH($label)?><?php if (!$ok && $label === 'PHP 8.1 veya üstü'): ?> <small>(şu an <?=installH(PHP_VERSION)?>)</small><?php endif ?></li><?php endforeach ?>
</ul>
<?php if ($error): ?><div class="notice bad" role="alert"><span><?=installH($error)?></span></div><?php endif ?>
<form method="post" action="/install" class="grid-fields" data-noajax><input type="hidden" name="csrf" value="<?=installH(csrf())?>">
<?php foreach (['app_url' => 'Site adresi', 'db_host' => 'Veritabanı sunucusu', 'db_port' => 'Veritabanı portu', 'db_name' => 'Boş veritabanı adı', 'db_user' => 'Veritabanı kullanıcı adı'] as $key => $label): ?><label class="field"><span class="field-label"><?=installH($label)?></span><input class="input" name="<?=$key?>" value="<?=installH($values[$key])?>" type="<?=$key === 'db_port' ? 'number' : ($key === 'app_url' ? 'url' : 'text')?>" required></label><?php endforeach ?>
<label class="field"><span class="field-label">Veritabanı şifresi</span><input class="input" name="db_pass" type="password" autocomplete="off"></label>
<label class="field"><span class="field-label">Yönetici kullanıcı adı</span><input class="input" name="admin_user" value="<?=installH($values['admin_user'])?>" maxlength="32" minlength="3" required autocapitalize="none"></label>
<label class="field"><span class="field-label">Yönetici e-posta <small class="muted">(isteğe bağlı)</small></span><input class="input" name="admin_email" value="<?=installH($values['admin_email'])?>" type="email"></label>
<label class="field"><span class="field-label">Yönetici şifresi</span><input class="input" name="admin_pass" type="password" minlength="12" required autocomplete="new-password"><span class="field-hint">En az 12 karakter, harf ve rakam.</span></label>
<details class="disclosure wide"><summary>Eski sunucudan anahtar taşı (isteğe bağlı)</summary><div class="disclosure-body grid-fields">
<p class="field-hint wide">Uygulama sunucunun imza anahtarını sabitler. Yeni anahtar üretilirse kodlama, uygulamadaki anahtar güncellenene kadar çalışmaz. Eski sunucu varsa onun config.php dosyasındaki keys değerlerini buraya yapıştır.</p>
<?php foreach (['storage' => 'Depolama (storage)', 'exchange' => 'Anahtar değişimi (exchange)', 'signing' => 'İmza (signing)', 'pepper' => 'Pepper'] as $k => $label): ?><label class="field"><span class="field-label"><?=installH($label)?></span><input class="input mono" name="key_<?=$k?>" autocomplete="off" spellcheck="false"></label><?php endforeach ?>
</div></details>
<p class="field-hint wide">Kurulumdan sonra panel <b>/admin</b> adresinde açılır. Kodlama profillerini yüklemek için: <b>php bin/import.php --profiles=/yol</b>.</p>
<button class="btn primary"<?=$ready ? '' : ' disabled'?>>Kurulumu tamamla</button></form></main></body></html>
<?php
function brandMarkInstall(): string {
    return '<svg class="box-mark ob-mark lg" viewBox="0 0 48 48" aria-hidden="true"><path class="t" d="M11 35a15 15 0 1 1 26 0"/><path class="l" d="M24 30 33.5 18.5"/><circle class="r" cx="24" cy="30" r="3.8"/></svg>';
}
