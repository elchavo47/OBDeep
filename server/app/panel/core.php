<?php
if (!defined('ROOT')) { http_response_code(404); exit; }




function h($value): string { return htmlspecialchars((string)$value, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }
function requiredText(string $key, int $max = 255): string {
    $value = trim((string)($_POST[$key] ?? ''));
    if ($value === '' || mb_strlen($value) > $max) throw new RuntimeException('Alan boş ya da çok uzun: ' . fieldLabel($key));
    return $value;
}
function fieldLabel(string $key): string {
    return ['title' => 'başlık', 'message' => 'mesaj', 'username' => 'kullanıcı adı', 'email' => 'e-posta', 'login' => 'kullanıcı adı', 'name' => 'ad', 'note' => 'not', 'label' => 'özellik adı'][$key] ?? $key;
}
function loginBucket(): string { return hash('sha256', 'login|' . (string)($_SERVER['REMOTE_ADDR'] ?? 'local')); }
function nbNum($v, int $dec = 0): string { return number_format((float)$v, $dec, ',', '.'); }
function nbDate(?string $value, string $format = 'd.m.Y H:i'): string { return $value ? date($format, strtotime($value)) : '—'; }

function nbRemaining(int $seconds): string {
    $s = max(0, $seconds);
    if ($s >= 86400) return intdiv($s, 86400) . ' gün ' . intdiv($s % 86400, 3600) . ' sa';
    if ($s >= 3600) return intdiv($s, 3600) . ' sa ' . intdiv($s % 3600, 60) . ' dk';
    return max(1, intdiv($s, 60)) . ' dk';
}
function nbAgo(?string $value): string {
    if (!$value) return 'hiç';
    $d = time() - strtotime($value);
    if ($d < 60) return 'az önce';
    if ($d < 3600) return intdiv($d, 60) . ' dk önce';
    if ($d < 86400) return intdiv($d, 3600) . ' sa önce';
    if ($d < 86400 * 30) return intdiv($d, 86400) . ' gün önce';
    return date('d.m.Y', strtotime($value));
}


const NB_ROLES = ['admin' => 'Yönetici', 'support' => 'Destek', 'viewer' => 'İzleyici'];
const NB_ROLE_HINTS = [
    'admin' => 'Her şeye erişir: kullanıcılar, premium, kodlama verisi, uygulama ayarları, ekip ve güvenlik.',
    'support' => 'Kullanıcıları bulur, hesap açar, premium verir/uzatır, cihazları sıfırlar, hesabı askıya alır ve not ekler. Ayarlara ve kodlama verisine dokunamaz.',
    'viewer' => 'Her şeyi görür, hiçbir şeyi değiştiremez. Ortaklar ve muhasebe için.',
];

function panelPages(): array {
    $all = ['admin', 'support', 'viewer'];
    return [
        'dashboard' => ['grid', 'Kontrol merkezi', 'Genel', $all],
        'status' => ['shield', 'Güvenlik durumu', 'Genel', ['admin', 'viewer']],
        'users' => ['users', 'Kullanıcılar', 'Kullanıcılar', $all],
        'player' => ['users', 'Kullanıcı dosyası', null, $all],
        'premium' => ['bolt', 'Premium', 'Kullanıcılar', $all],
        'coding' => ['chip', 'Kodlama işlemleri', 'Kullanıcılar', $all],
        'stats' => ['chart', 'İstatistikler', 'Kullanıcılar', $all],
        'catalog' => ['car', 'Araçlar ve modüller', 'Kodlama verisi', $all],
        'module' => ['chip', 'ECU modülü', null, $all],
        'app' => ['sliders', 'Uygulama ayarları', 'Uygulama', ['admin']],
        'health' => ['pulse', 'API sağlığı', 'Uygulama', ['admin', 'viewer']],
        'shield' => ['lock', 'Koruma ve yedek', 'Sistem', ['admin']],
        'team' => ['team', 'Ekip', 'Sistem', ['admin']],
        'audit' => ['list', 'Denetim günlüğü', 'Sistem', ['admin', 'viewer']],
        'errors' => ['bug', 'Hatalar', 'Sistem', ['admin']],
        'update' => ['upload', 'Güncelleme', 'Sistem', ['admin']],
        'logs' => ['terminal', 'Sistem günlüğü', 'Sistem', ['admin']],
        'settings' => ['gear', 'Sistem ve sürüm', 'Sistem', ['admin']],
        'profile' => ['user', 'Hesabım', null, $all],
    ];
}

function canSee(array $admin, string $page): bool {
    $p = panelPages()[$page] ?? null;
    return $p !== null && in_array($admin['role'], $p[3], true);
}

function actionAllowed(string $role, string $action): bool {
    if ($role === 'admin') return true;
    $everyone = ['logout', 'profile', 'session_revoke', 'sessions_revoke', 'totp_begin', 'totp_enable', 'totp_disable', 'totp_regen', 'migration_ack', 'device_remove'];
    $map = [
        'support' => ['user_create', 'premium_grant', 'premium_revoke', 'user_note', 'user_ban', 'user_unban', 'user_logout_all', 'user_logout_device', 'user_devices', 'user_reset_devices'],
        'viewer' => [],
    ];
    return in_array($action, $everyone, true) || in_array($action, $map[$role] ?? [], true);
}

function can(string $action): bool { return actionAllowed((string)($GLOBALS['NB_ADMIN']['role'] ?? ''), $action); }

function panelUser(): ?array {
    if (empty($_SESSION['admin_id']) && empty($_SESSION['pending_2fa']) && empty($_SESSION['pending_approval'])) panelRestoreRemembered();
    if (empty($_SESSION['admin_id']) || !empty($_SESSION['pending_2fa'])) return null;
    $user = q('SELECT * FROM admins WHERE id=?', [$_SESSION['admin_id']])->fetch();
    $staff = $user && $user['status'] === 'active' && isset(NB_ROLES[$user['role']]);
    
    if (!$staff || !isset($_SESSION['auth_hash']) || !hash_equals((string)$_SESSION['auth_hash'], hash('sha256', $user['password'] . '|' . ($user['totp_enabled_at'] ?? '')))) { panelDropSession(); return null; }
    
    // Tarayıcı bağı: iOS/Safari güncellemesinde değişen sürüm numaraları sayılmaz (yoksa her güncellemede çıkış olur).
    if (isset($_SESSION['ua']) && !hash_equals((string)$_SESSION['ua'], panelUaHash())) {
        if (hash_equals((string)$_SESSION['ua'], userAgentHash())) $_SESSION['ua'] = panelUaHash();
        else { panelDropSession(); return null; }
    }
    $idle = !empty($_SESSION['remember']) ? 30 * 86400 : 2 * 3600;
    if (time() - (int)($_SESSION['last_seen'] ?? 0) > $idle) { panelDropSession(); return null; }
    if (time() - (int)($_SESSION['last_seen'] ?? 0) > 60) $_SESSION['last_seen'] = time();
    return $user;
}

function panelDropSession(): void {
    $_SESSION = [];
    if (session_status() === PHP_SESSION_ACTIVE) session_regenerate_id(true);
}

function panelSessionHash(array $user): string { return hash('sha256', $user['password'] . '|' . ($user['totp_enabled_at'] ?? '')); }

function panelStartSession(array $user, bool $remember): void {
    session_regenerate_id(true);
    $_SESSION = ['csrf' => bin2hex(random_bytes(24)), 'admin_id' => (int)$user['id'], 'auth_hash' => panelSessionHash($user), 'last_seen' => time(), 'login_at' => time(), 'ua' => panelUaHash()];
    if ($remember) { $_SESSION['remember'] = true; $_SESSION['cookie_refreshed'] = time(); sessionCookie(30); panelIssueRemember($user); }
    else panelForgetRemember();
}

/** Sürüm numaraları atılmış tarayıcı imzası. */
function panelUaHash(): string {
    return hash('sha256', (string)preg_replace('/[0-9._]+/', '', (string)($_SERVER['HTTP_USER_AGENT'] ?? '')));
}

// --- "Beni hatırla" jetonu -------------------------------------------------------------------
// Oturum çerezi herhangi bir sebeple kaybolsa da (tarayıcı kapatma, iOS'un çerezi silmesi, sunucuda
// oturum satırının gitmesi) 30 gün boyunca ayrı, tek kullanımlık bir jetonla oturum yeniden açılır.
// Jeton her kullanımda yenilenir; şifre ya da iki adımlı giriş değişince, oturum panelden kapatılınca
// ve çıkış yapılınca geçersiz olur. Veritabanında yalnızca doğrulayıcının özeti tutulur.

function panelRememberCookie(): string { return (isHttps() ? '__Host-' : '') . 'obrem'; }

function panelRememberTable(): void {
    static $ready = false;
    if ($ready) return;
    q("CREATE TABLE IF NOT EXISTS admin_remember (selector CHAR(24) PRIMARY KEY, validator_hash CHAR(64) NOT NULL, user_id BIGINT UNSIGNED NOT NULL, sid_hash CHAR(64) NOT NULL, auth_hash CHAR(64) NOT NULL, created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, expires_at DATETIME NOT NULL, INDEX idx_admin_remember_user(user_id), INDEX idx_admin_remember_exp(expires_at)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4");
    $ready = true;
}

function panelRememberSetCookie(string $value, int $expires): void {
    setcookie(panelRememberCookie(), $value, ['expires' => $expires, 'path' => '/', 'secure' => isHttps(), 'httponly' => true, 'samesite' => 'Lax']);
    if ($value === '') unset($_COOKIE[panelRememberCookie()]); else $_COOKIE[panelRememberCookie()] = $value;
}

function panelRememberSelector(): ?string {
    $raw = (string)($_COOKIE[panelRememberCookie()] ?? '');
    return preg_match('/^([a-f0-9]{24})\.[a-f0-9]{64}$/', $raw, $m) ? $m[1] : null;
}

function panelIssueRemember(array $user): void {
    try {
        panelRememberTable();
        if ($old = panelRememberSelector()) q('DELETE FROM admin_remember WHERE selector=?', [$old]);
        $selector = bin2hex(random_bytes(12));
        $validator = bin2hex(random_bytes(32));
        q('INSERT INTO admin_remember(selector,validator_hash,user_id,sid_hash,auth_hash,expires_at) VALUES(?,?,?,?,?,DATE_ADD(NOW(),INTERVAL 30 DAY))',
            [$selector, hash('sha256', $validator), (int)$user['id'], hash('sha256', (string)session_id()), panelSessionHash($user)]);
        panelRememberSetCookie($selector . '.' . $validator, time() + 30 * 86400);
        if (random_int(1, 20) === 1) q('DELETE FROM admin_remember WHERE expires_at<NOW()');
    } catch (Throwable $e) {}
}

/** Bu tarayıcının jetonunu siler (çıkış). */
function panelForgetRemember(): void {
    if ($selector = panelRememberSelector()) { try { q('DELETE FROM admin_remember WHERE selector=?', [$selector]); } catch (Throwable $e) {} }
    if (isset($_COOKIE[panelRememberCookie()])) panelRememberSetCookie('', time() - 3600);
}

/** Bir kullanıcının jetonlarını siler; $keepCurrent ise bu tarayıcınınki kalır. */
function panelForgetUserTokens(int $userId, bool $keepCurrent = false): void {
    try {
        $keep = $keepCurrent ? (panelRememberSelector() ?? '') : '';
        q('DELETE FROM admin_remember WHERE user_id=? AND selector<>?', [$userId, $keep]);
    } catch (Throwable $e) {}
}

/** Paneldeki "oturumu kapat" (id öneki) ile aynı oturumun jetonunu siler. */
function panelForgetSessionToken(int $userId, string $sidPrefix): void {
    try { q('DELETE FROM admin_remember WHERE user_id=? AND sid_hash LIKE ?', [$userId, $sidPrefix . '%']); } catch (Throwable $e) {}
}

function panelRestoreRemembered(): void {
    $raw = (string)($_COOKIE[panelRememberCookie()] ?? '');
    if (!preg_match('/^([a-f0-9]{24})\.([a-f0-9]{64})$/', $raw, $m)) return;
    try {
        panelRememberTable();
        $row = q('SELECT * FROM admin_remember WHERE selector=? AND expires_at>NOW()', [$m[1]])->fetch();
        if (!$row || !hash_equals((string)$row['validator_hash'], hash('sha256', $m[2]))) { panelForgetRemember(); return; }
        $user = q('SELECT * FROM admins WHERE id=?', [(int)$row['user_id']])->fetch();
        if (!$user || $user['status'] !== 'active' || !isset(NB_ROLES[$user['role']]) || !hash_equals((string)$row['auth_hash'], panelSessionHash($user))) {
            q('DELETE FROM admin_remember WHERE selector=?', [$m[1]]);
            panelForgetRemember();
            return;
        }
        q('DELETE FROM admin_sessions WHERE id=?', [(string)$row['sid_hash']]);
        panelStartSession($user, true); // jeton burada yenilenir
        logAdmin((int)$user['id'], 'login_remembered');
    } catch (Throwable $e) {}
}


function loginLocked(string $login): ?string {
    $ip = clientIp();
    $ipFails = (int)q('SELECT COUNT(*) FROM admin_logins WHERE ip=? AND success=0 AND created_at>DATE_SUB(NOW(),INTERVAL 15 MINUTE)', [$ip])->fetchColumn();
    if ($ipFails >= 10) return 'Çok fazla hatalı deneme. 15 dakika sonra tekrar deneyin.';
    if ($login !== '') {
        $accFails = (int)q('SELECT COUNT(*) FROM admin_logins WHERE login=? AND success=0 AND created_at>DATE_SUB(NOW(),INTERVAL 15 MINUTE)', [mb_substr($login, 0, 120)])->fetchColumn();
        if ($accFails >= 8) return 'Bu hesap için çok fazla hatalı deneme yapıldı. 15 dakika sonra tekrar deneyin.';
    }
    return null;
}


function loginSlowdown(): void {
    $fails = (int)q('SELECT COUNT(*) FROM admin_logins WHERE ip=? AND success=0 AND created_at>DATE_SUB(NOW(),INTERVAL 15 MINUTE)', [clientIp()])->fetchColumn();
    if ($fails > 0) usleep(min(3000, 250 * $fails) * 1000);
}







function securityChecks(): array {
    static $cache = null;
    if ($cache !== null) return $cache;
    $c = [];
    $add = function (string $group, string $title, string $state, string $detail, string $link = '', string $fix = '') use (&$c): void { $c[] = compact('group', 'title', 'state', 'detail', 'link', 'fix'); };
    $json = fn(string $key): ?array => ($v = json_decode(site($key), true)) && is_array($v) ? $v : null;
    $hoursSince = fn(?string $at): ?float => $at ? (time() - strtotime($at)) / 3600 : null;

    $url = (string)cfg('app.url', '');
    $add('Sunucu', 'HTTPS', str_starts_with($url, 'https://') && isHttps() ? 'ok' : 'bad', str_starts_with($url, 'https://') && isHttps() ? 'Bağlantılar şifreli; tarayıcılara yalnızca HTTPS kullanmaları söyleniyor (HSTS).' : 'Site HTTPS üzerinden açılmıyor. Oturum çerezleri ve jetonlar açıkta gidebilir.', 'settings', 'Hosting panelinden SSL sertifikasını etkinleştirin ve site adresini https:// ile kaydedin.');
    $scan = $json('exposure_scan');
    if (!$scan) $add('Sunucu', 'Dışarıdan erişim taraması', 'warn', 'Henüz tarama yapılmadı. Gizli dosyaların (ayarlar, yedekler, günlükler) dışarıya kapalı olduğu doğrulanmadı.', 'status', 'Güvenlik durumu sayfasında "Şimdi tara" düğmesine basın.');
    elseif (!empty($scan['open'])) $add('Sunucu', 'Dışarıdan erişim taraması', 'bad', 'İçeriği dışarıdan okunabilen dosyalar: ' . implode(', ', array_map(fn($o) => rawurldecode($o['path']), $scan['open'])) . '.', 'status', 'Paketi yeniden yükleyip tekrar tarayın; düzelmezse hosting firmasına .htaccess desteğini sorun.');
    elseif (!empty($scan['error'])) $add('Sunucu', 'Dışarıdan erişim taraması', 'warn', (string)$scan['error'], 'status');
    else $add('Sunucu', 'Dışarıdan erişim taraması', ($hoursSince($scan['at']) ?? 999) > 72 ? 'warn' : 'ok', count($scan['checked'] ?? []) . ' gizli yol denendi, hiçbirinin içeriği dışarıdan okunamıyor. Son tarama: ' . nbAgo($scan['at']) . '.', 'status');
    $add('Sunucu', 'Kurulum sihirbazı', is_file(ROOT . '/storage/installed.php') ? 'ok' : 'warn', is_file(ROOT . '/storage/installed.php') ? 'Kilitli. Veritabanı boşalsa bile kimse siteyi yeniden kuramaz.' : 'Kilit dosyası yok; bir sonraki istekte oluşturulacak.', 'status');
    $legacy = array_values(array_filter(['locate.php', 'private/src/bootstrap.php', 'private/src/Admin/Panel.php', 'assets/panel.css', 'assets/panel.js'], fn($f) => is_file(ROOT . '/' . $f)));
    $cfgFile = (string)obConfigFile();
    if (str_contains($cfgFile, '/private/config/')) $add('Sunucu', 'Ayar dosyasının yeri', 'info', 'Ayarlar hâlâ 2.x yerinden (private/config/config.php) okunuyor. Çalışıyor; config/config.php\'ye taşınırsa eski klasör silinebilir.', 'settings', 'Sistem ve sürüm sayfasında "Ayar dosyasını taşı" düğmesine bas.');
    elseif ($legacy) $add('Sunucu', 'Eski sürüm dosyaları', 'info', '2.x\'ten kalan dosyalar duruyor: ' . implode(', ', $legacy) . '. Dışarıya kapalılar ama silmen daha temiz.', 'settings', 'Hosting dosya yöneticisinden locate.php dosyasını ve private klasörünü sil.');
    $add('Sunucu', 'PHP sürümü', version_compare(PHP_VERSION, '8.2.0', '>=') ? 'ok' : 'warn', 'PHP ' . PHP_VERSION . (version_compare(PHP_VERSION, '8.2.0', '>=') ? '' : '. Güvenlik güncellemesi alan bir sürüme (8.2+) geçin.'), '', 'Hosting panelinden PHP sürümünü 8.2 ya da üstüne çıkarın.');
    $missing = array_keys(array_filter(['sodium' => !extension_loaded('sodium'), 'openssl' => !extension_loaded('openssl'), 'zip' => !class_exists('ZipArchive'), 'curl' => !function_exists('curl_init')]));
    $add('Sunucu', 'PHP eklentileri', $missing ? 'bad' : 'ok', $missing ? 'Eksik eklenti: ' . implode(', ', $missing) . '. Kodlama şifrelemesi, güncelleme ve Telegram bunlara bağlı.' : 'sodium, openssl, zip ve curl açık.', '', 'Hosting panelinin PHP eklentileri bölümünden aç.');
    $key = (string)cfg('security.master_key', '');
    $add('Sunucu', 'Ana anahtar', strlen($key) >= 64 ? 'ok' : 'warn', strlen($key) >= 64 ? 'Güçlü (' . strlen($key) . ' karakter). Şifreli ayarlar ve denetim zinciri bundan türetilen ayrı anahtarları kullanır.' : 'Ana anahtar kısa. config.php içindeki master_key en az 64 rastgele karakter olmalı.');
    $free = @disk_free_space(ROOT);
    if ($free !== false) $add('Sunucu', 'Disk alanı', $free < 300 * 1048576 ? 'warn' : 'ok', nbNum($free / 1073741824, 1) . ' GB boş.');
    $migErr = $json('migration_error');
    if ($migErr) $add('Sunucu', 'Veritabanı güncellemesi', 'bad', 'Son güncelleme yarım kaldı: ' . $migErr['message'], 'logs', 'Sistem günlüğündeki hatayı inceleyin; sorun giderilince panel güncellemeyi kendisi tekrar dener.');
    else $add('Sunucu', 'Veritabanı güncellemesi', 'ok', 'Şema sürümü ' . site('schema_version', '?') . ', sunucu ' . boxVersion() . '.');

    // Kodlama
    $pub = obSigningPublicKey();
    $pinned = $pub !== '' && hash_equals(OB_APP_SIGNING_KEY, $pub);
    $add('Kodlama', 'İmza anahtarı', $pinned ? 'ok' : 'bad', $pinned ? 'Uygulamadaki sabit anahtarla aynı; uygulama bu sunucunun yanıtlarını doğrular.' : 'Sunucunun imza anahtarı uygulamadakiyle eşleşmiyor (' . ($pub !== '' ? mb_substr($pub, 0, 12) . '…' : 'okunamadı') . '). Uygulama bütün kodlama yanıtlarını reddeder.', 'settings', 'Eski sunucudaki config.php dosyasındaki keys bölümünü geri koy; yeni anahtarla çalışmak için uygulamadaki anahtar da değişmeli.');
    $modules = (int)q('SELECT COUNT(*) FROM modules')->fetchColumn();
    $add('Kodlama', 'Kodlama veritabanı', $modules > 0 ? 'ok' : 'bad', $modules > 0 ? nbNum($modules) . ' ECU modülü, ' . nbNum((int)q('SELECT COUNT(*) FROM platforms')->fetchColumn()) . ' platform yüklü.' : 'Hiç modül yok; uygulamada kodlama listesi boş görünür.', 'catalog', 'Profilleri sunucuya yükleyip php bin/import.php --profiles=... komutunu çalıştır.');
    $unmapped = (int)q('SELECT COUNT(*) FROM platforms p WHERE NOT EXISTS (SELECT 1 FROM generation_platforms gp WHERE gp.platform_id=p.id)')->fetchColumn();
    if ($modules > 0) $add('Kodlama', 'Araç eşlemesi', $unmapped > 0 ? 'info' : 'ok', $unmapped > 0 ? nbNum($unmapped) . ' platform henüz bir araç modeline bağlı değil; bunlara yalnızca şasi numarasıyla ulaşılır.' : 'Bütün platformlar bir araç modeline bağlı.', 'catalog');
    if (!configBool('coding_enabled', true)) $add('Kodlama', 'Kodlama', 'warn', 'Kapalı. Uygulamada kodlama listesi açılmıyor.', 'app');
    $failed = (int)q("SELECT COUNT(*) FROM coding_operations WHERE state IN ('failed','unknown') AND created_at>?", [time() - 86400])->fetchColumn();
    $add('Kodlama', 'Yazma sonuçları (24 saat)', $failed >= 5 ? 'warn' : 'ok', $failed ? $failed . ' yazma doğrulanamadı. Kodlama işlemleri sayfasında hangi modül olduğuna bak.' : 'Doğrulanamayan yazma yok.', 'coding');
    if (configBool('maintenance_mode')) $add('Kodlama', 'Bakım modu', 'warn', 'Açık. Kullanıcılar şu an uygulamada giriş ve kodlama yapamıyor.', 'app');

    // Panel
    $admins = q("SELECT id,username,totp_enabled_at FROM admins WHERE status='active'")->fetchAll();
    $no2fa = array_values(array_filter($admins, fn($a) => empty($a['totp_enabled_at'])));
    $add('Panel', 'İki adımlı giriş', $no2fa ? (staffTwoFactorRequired() ? 'info' : 'warn') : 'ok', $no2fa ? count($no2fa) . ' ekip hesabında kapalı' . (staffTwoFactorRequired() ? ' (ilk girişte açmak zorunda).' : '. Şifre çalınırsa panel açık kalır.') : 'Bütün ekip hesaplarında açık.', 'profile', 'Hesabım sayfasından iki adımlı girişi aç.');
    $fails = (int)q('SELECT COUNT(*) FROM admin_logins WHERE success=0 AND created_at>DATE_SUB(NOW(),INTERVAL 1 DAY)')->fetchColumn();
    $add('Panel', 'Hatalı girişler (24 saat)', $fails >= 25 ? 'bad' : ($fails >= 8 ? 'warn' : 'ok'), $fails . ' hatalı deneme' . ($fails >= 8 ? '. Panel adresine deneme yapılıyor olabilir; IP kısıtı açmayı düşün.' : '.'), 'shield');
    $add('Panel', 'Panel IP kısıtı', site('admin_ip_allowlist') !== '' ? 'ok' : 'info', site('admin_ip_allowlist') !== '' ? 'Panel yalnızca izin verilen adreslerden açılıyor.' : 'Kapalı. Sabit IP\'n varsa açmak saldırı yüzeyini küçültür.', 'shield');
    $audit = $json('audit_verify');
    if (!$audit || ($hoursSince($audit['at'] ?? null) ?? 99) > 1 || ($GLOBALS['NB_FRESH_CHECKS'] ?? false)) { $audit = ['at' => date('Y-m-d H:i:s')] + auditVerify(); saveSite('audit_verify', json_encode($audit)); }
    $add('Panel', 'Denetim günlüğü zinciri', $audit['ok'] ? 'ok' : 'bad', $audit['ok'] ? $audit['checked'] . ' kayıt doğrulandı, hiçbiri silinmemiş ya da değiştirilmemiş.' : '#' . $audit['broken_at'] . ' numaralı kayıtta zincir kırık: kayıtlar veritabanından değiştirilmiş ya da silinmiş.', 'audit');
    $wl = $json('watch_last');
    if ($wl && strtotime((string)$wl['at']) > time() - 7 * 86400) $add('Panel', 'Panel dışı değişiklik', 'bad', implode(', ', (array)$wl['changed']) . ' panel dışından değişti (' . nbAgo($wl['at']) . ').', 'status', 'Sen yapmadıysan veritabanı ve hosting şifrelerini değiştir.');
    else $add('Panel', 'Panel dışı değişiklik izleme', 'ok', 'Uygulama ayarları, ekip hesapları, premium üyelikler ve kodlama verisi izleniyor; panel dışından değişirse Telegram\'a uyarı gider.', 'status');
    $add('Panel', 'Yeni cihaz onayı', loginApprovalOn() ? 'ok' : 'info', loginApprovalOn() ? 'Panele yeni cihazdan girişte Telegram onayı isteniyor.' : (telegramConfigured() ? 'Kapalı.' : 'Telegram bağlı değil; yeni cihaz onayı çalışmıyor.'), 'shield');

    // Yedek ve uyarı
    $add('Yedek ve uyarı', 'Telegram uyarıları', telegramConfigured() ? 'ok' : 'warn', telegramConfigured() ? 'Bağlı. Yeni konumdan giriş, servis kesintisi ve güvenlik olayları anında gelir.' : 'Bağlı değil. Güvenlik olaylarından haberin olmaz.', 'shield', 'Koruma ve yedek sayfasından bot belirtecini ve sohbet kimliğini gir.');
    $last = site('backup_last'); $lastAt = $last !== '' ? substr($last, 0, 19) : null;
    if (site('backup_enabled', '0') !== '1') $add('Yedek ve uyarı', 'Günlük yedek', 'warn', 'Kapalı. Veritabanı kaybolursa geri dönüş yolu yok.', 'shield', 'Koruma ve yedek sayfasından günlük yedeği aç.');
    elseif (str_contains($last, 'HATA')) $add('Yedek ve uyarı', 'Günlük yedek', 'bad', 'Son yedek alınamadı: ' . $last, 'shield');
    else $add('Yedek ve uyarı', 'Günlük yedek', ($hoursSince($lastAt) ?? 999) > 36 ? 'warn' : 'ok', $lastAt ? 'Son yedek ' . nbAgo($lastAt) . '.' : 'Açık, henüz yedek alınmadı (gece 04:00\'ten sonra alınır).', 'shield');
    $add('Yedek ve uyarı', 'Yedek şifresi', decryptSecret(site('backup_password')) !== '' ? 'ok' : (site('backup_enabled', '0') === '1' ? 'warn' : 'info'), decryptSecret(site('backup_password')) !== '' ? 'Yedekler AES-256 ile şifreli gidiyor.' : 'Yedekler şifresiz gidiyor; Telegram hesabın ele geçirilirse kullanıcı verisi okunabilir (kodlama verisi yine de şifreli).', 'shield');
    $cronAt = site('cron_real_run'); $lazyAt = site('cron_lazy_run');
    if (($hoursSince($cronAt ?: null) ?? 999) > 0.5 && $lazyAt !== '' && ($hoursSince($lazyAt) ?? 999) <= 1) $add('Yedek ve uyarı', 'Zamanlanmış görev', 'info', 'Hosting\'in görevi ulaşmıyor; görevler panel ve uygulama trafiğiyle çalışıyor (son ' . nbAgo($lazyAt) . '). Gece kimse kullanmazsa yedek gecikebilir.', 'settings', 'Sistem ve sürüm sayfasındaki cron komutunu hosting paneline ekle.');
    else $add('Yedek ve uyarı', 'Zamanlanmış görev', ($hoursSince($cronAt ?: null) ?? 999) <= 0.5 ? 'ok' : (($hoursSince($cronAt ?: null) ?? 999) <= 6 ? 'warn' : 'info'), $cronAt ? 'Son çalışma ' . nbAgo($cronAt) . '.' : 'Hosting cron\'u kurulmamış; temizlik, yedek ve gece taramaları trafikle çalışır.', 'settings', 'Sistem ve sürüm sayfasındaki cron komutunu hosting paneline ekle (5 dakikada bir).');

    $crit = (int)q("SELECT COUNT(*) FROM security_events WHERE severity='critical' AND acknowledged_at IS NULL AND created_at>DATE_SUB(NOW(),INTERVAL 7 DAY)")->fetchColumn();
    $warns = (int)q("SELECT COUNT(*) FROM security_events WHERE severity='warn' AND acknowledged_at IS NULL AND created_at>DATE_SUB(NOW(),INTERVAL 7 DAY)")->fetchColumn();
    $add('Yedek ve uyarı', 'Güvenlik olayları (7 gün)', $crit ? 'bad' : ($warns ? 'warn' : 'ok'), $crit || $warns ? "$crit kritik, $warns uyarı incelenmeyi bekliyor." : 'İncelenmemiş olay yok.', 'status');
    return $cache = $c;
}

function checkSummary(array $checks): array {
    $n = ['ok' => 0, 'warn' => 0, 'bad' => 0, 'info' => 0];
    foreach ($checks as $c) $n[$c['state']]++;
    return $n;
}
