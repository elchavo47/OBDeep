<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * Kurulum durumu, sürüm ve otomatik veritabanı güncellemesi.
 * Yeni sürüm sunucuya açıldığında ilk istekte ensureSchema() eksik tablo ve sütunları oluşturur, mevcut veriye
 * dokunmaz ve panelde "Güncelleme tamamlandı" raporu gösterir. 2.x OBDeep kurulumundan geçişte eski panelin
 * hesapları (aynı şifre, aynı iki adımlı giriş), güvenlik olayları ve bakım ayarı yeni yapıya taşınır.
 */

const OB_SCHEMA_VERSION = 31;

function boxVersion(): string {
    static $version = null;
    if ($version === null) $version = is_file(ROOT . '/app/version.php') ? (string)(require ROOT . '/app/version.php') : '3.0.0';
    return $version;
}

/** Veritabanındaki tablolar (MySQL ya da testlerde SQLite). */
function nbTables(): array {
    if (dbDriver() === 'sqlite') return db()->query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")->fetchAll(PDO::FETCH_COLUMN);
    return db()->query("SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_TYPE='BASE TABLE'")->fetchAll(PDO::FETCH_COLUMN);
}

function nbColumns(string $table): array {
    if (!preg_match('/^\w+$/', $table)) return [];
    if (dbDriver() === 'sqlite') return array_column(db()->query("PRAGMA table_info($table)")->fetchAll(), 'name');
    return q('SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME=?', [$table])->fetchAll(PDO::FETCH_COLUMN);
}

function setupState(bool $refresh = false): string {
    static $state = null;
    if (!$refresh && $state !== null) return $state;
    if (obConfigFile() === null) return $state = 'unconfigured';
    try {
        $tables = nbTables();
        if (!$tables) return $state = 'empty';
        return $state = array_diff(['users', 'admins'], $tables) ? 'partial' : 'ready';
    } catch (PDOException $e) {
        nbReport($e);
        return $state = (int)($e->errorInfo[1] ?? 0) === 1049 ? 'missing_database' : 'unreachable';
    }
}

function setupRecovery(string $state): never {
    http_response_code(503);
    header('Content-Type: text/html; charset=utf-8');
    header('Cache-Control: no-store');
    header("Content-Security-Policy: default-src 'none'; style-src 'self'; font-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'");
    if (str_starts_with(routePath(), '/api/')) {
        header('Content-Type: application/json; charset=utf-8');
        echo '{"error":"maintenance"}';
        exit;
    }
    $messages = [
        'partial' => ['Veritabanı eksik görünüyor', 'Temel tablolar bulunamadı. Veri kaybını önlemek için site durduruldu. Hosting panelinden veritabanı yedeğini geri yükleyin.'],
        'empty' => ['Veritabanı boş', 'Bu site daha önce kurulmuş ama veritabanında hiç tablo yok. Güvenlik nedeniyle kurulum sihirbazı açılmaz. Yedeği geri yükleyin ya da sıfırdan kurmak için config/config.php ve storage/installed.php dosyalarını hosting dosya yöneticisinden silin.'],
        'missing_database' => ['Veritabanı bulunamadı', 'Ayar dosyasındaki veritabanı adı sunucuda yok. Hosting panelinizdeki veritabanı adını kontrol edin.'],
        'unreachable' => ['Veritabanına ulaşılamıyor', 'Veritabanı sunucusu yanıt vermiyor ya da bağlantı bilgileri hatalı. Birkaç dakika sonra tekrar deneyin; düzelmezse ayar dosyasını hosting panelinizle karşılaştırın.'],
        'unconfigured' => ['Kurulum kilitli', 'Bu sunucu daha önce kurulmuş (storage/installed.php var) ama ayar dosyası bulunamadı. config/config.php dosyasını yedekten geri yükleyin.'],
    ];
    [$title, $message] = $messages[$state] ?? $messages['unreachable'];
    echo webLayout('Bakım · OBDeep', '<main class="err" id="icerik">' . webBrand() . '<h1>' . webH($title) . '</h1><p>' . webH($message) . '</p></main>', 'error-page');
    exit;
}

/** Uygulamanın uzaktan ayarlarının varsayılanları. Eksik olanlar güncellemede eklenir, mevcut değerlere dokunulmaz. */
function boxConfigDefaults(): array {
    return [
        'maintenance_mode' => false,
        'maintenance_message' => 'Kısa bir bakım yapıyoruz, birazdan geri döneceğiz.',
        'coding_enabled' => true,
        'min_app_version' => '1.0',
        'default_max_devices' => 2,
        'new_user_premium_days' => 0,
        'registration_enabled' => true,
        'allow_unverified_writes' => false,
        'support_email' => '',
    ];
}

/** Ham 2.x TOTP sırrını (20 bayt) base32'ye çevirir; yeni panel sırrı base32 metin olarak saklar. */
function nbBase32(string $raw): string {
    $bits = '';
    foreach (str_split($raw) as $c) $bits .= str_pad(decbin(ord($c)), 8, '0', STR_PAD_LEFT);
    $out = '';
    foreach (str_split($bits, 5) as $chunk) $out .= NB_B32[bindec(str_pad($chunk, 5, '0'))];
    return $out;
}

function ensureSchema(bool $force = false): void {
    try {
        $current = (int)(q("SELECT setting_value FROM site_settings WHERE setting_key='schema_version'")->fetchColumn() ?: 0);
        $storedApp = (string)(q("SELECT setting_value FROM site_settings WHERE setting_key='app_version'")->fetchColumn() ?: '');
    } catch (PDOException $e) { $current = 0; $storedApp = ''; }
    if (!$force && $current >= OB_SCHEMA_VERSION && $storedApp === boxVersion()) return;
    if (dbDriver() === 'sqlite' && !$force) return; // testlerde şema bin/migrate.php ile kurulur

    if (!(int)q("SELECT GET_LOCK('obdeep_schema', 15)")->fetchColumn()) return;
    $report = []; $started = microtime(true);
    $note = function (string $what, string $name) use (&$report): void { $report[] = ['what' => $what, 'name' => $name]; };
    $tableExists = fn(string $table): bool => in_array($table, nbTables(), true);
    $has = fn(string $table, string $column): bool => in_array($column, nbColumns($table), true);
    $mk = function (string $table, string $ddl) use ($tableExists, $note): void { if ($tableExists($table)) return; db()->exec(dbDriver() === 'sqlite' ? nbSqliteDdl($ddl) : $ddl); $note('Tablo oluşturuldu', $table); };
    $rename = fn(string $from, string $to) => db()->exec(dbDriver() === 'sqlite' ? "ALTER TABLE $from RENAME TO $to" : "RENAME TABLE $from TO $to");
    $add = function (string $table, string $column, string $ddl) use ($has, $tableExists, $note): void { if (!$tableExists($table) || $has($table, $column)) return; q("ALTER TABLE `$table` ADD COLUMN $ddl"); $note('Sütun eklendi', "$table.$column"); };
    try {
        // 0) 2.x panelinin aynı adlı ama farklı yapıdaki tabloları kenara alınır (veri silinmez).
        if ($tableExists('admins') && $has('admins', 'login') && !$has('admins', 'username')) {
            if ($tableExists('admin_sessions') && $has('admin_sessions', 'id_hash')) { q('DROP TABLE admin_sessions'); $note('Eski panel oturumları kapatıldı', 'admin_sessions'); }
            if (!$tableExists('admins_v2')) { $rename('admins', 'admins_v2'); $note('Eski panel hesapları taşınmak üzere ayrıldı', 'admins → admins_v2'); }
        }
        if ($tableExists('security_events') && $has('security_events', 'at') && !$has('security_events', 'message')) {
            if (!$tableExists('security_events_v2')) { $rename('security_events', 'security_events_v2'); $note('Eski güvenlik olayları ayrıldı', 'security_events → security_events_v2'); }
        }

        // 1) Şemadaki bütün tablolar (yoksa oluştur)
        foreach (array_filter(array_map('trim', preg_split('/;\s*(?:\r?\n|$)/', (string)(require ROOT . '/database/schema.php')))) as $statement) {
            if (preg_match('/^CREATE TABLE\s+`?(\w+)`?/i', $statement, $tm)) $mk($tm[1], preg_replace('/^CREATE TABLE\s+/i', 'CREATE TABLE IF NOT EXISTS ', $statement));
        }

        // 2) Eksik sütunlar
        $add('users', 'ban_reason', 'ban_reason VARCHAR(255) NULL DEFAULT NULL');
        $add('modules', 'login_code', 'login_code VARCHAR(6) NULL DEFAULT NULL');

        // 3) 2.x panel hesapları: aynı şifre, aynı iki adımlı giriş (sır yeni anahtarla yeniden şifrelenir)
        if ($tableExists('admins_v2') && !(int)q('SELECT COUNT(*) FROM admins')->fetchColumn()) {
            $crypto = null;
            try { $crypto = obCrypto(); } catch (Throwable $e) { nbReport($e, 'Eski 2FA sırları'); }
            foreach (q('SELECT * FROM admins_v2 ORDER BY id')->fetchAll() as $a) {
                $secret = null; $enabled = null; $recovery = null;
                if ($crypto && (string)$a['totp_secret'] !== '') {
                    try {
                        $raw = $crypto->open((string)$a['totp_secret'], 'admin-totp:' . $a['id']);
                        $secret = encryptSecret(nbBase32($raw)); $enabled = date('Y-m-d H:i:s');
                        $recovery = (string)($a['recovery_codes'] ?? '[]');
                    } catch (Throwable $e) { $note('2FA sırrı okunamadı, yeniden kurulmalı', 'admins #' . $a['id']); }
                }
                $role = ['owner' => 'admin', 'admin' => 'admin', 'editor' => 'support', 'support' => 'support'][(string)$a['role']] ?? 'viewer';
                q('INSERT INTO admins(id,username,password,role,status,totp_secret,totp_last_step,totp_recovery,totp_enabled_at,last_login_at,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)', [
                    (int)$a['id'], mb_strtolower((string)$a['login']), (string)$a['password_hash'], $role, (int)($a['disabled'] ?? 0) ? 'suspended' : 'active',
                    $secret, 0, $recovery, $enabled, (int)$a['last_login'] > 0 ? date('Y-m-d H:i:s', (int)$a['last_login']) : null, date('Y-m-d H:i:s', (int)$a['created_at'] ?: time()),
                ]);
                $note('Panel hesabı taşındı', (string)$a['login'] . ($secret ? ' (2FA korunarak)' : ''));
            }
        }

        // 4) 2.x güvenlik olayları ortak tabloya
        if ($tableExists('security_events_v2') && site('legacy_events_imported') === '') {
            $n = (int)q("INSERT INTO security_events(severity,kind,message,user_id,created_at)
                SELECT CASE severity WHEN 'high' THEN 'critical' WHEN 'medium' THEN 'warn' ELSE 'info' END, kind, CONCAT(kind, CASE WHEN detail<>'' THEN CONCAT(' · ', detail) ELSE '' END), user_id, FROM_UNIXTIME(at)
                FROM security_events_v2 ORDER BY id")->rowCount();
            saveSite('legacy_events_imported', date('Y-m-d H:i:s'));
            if ($n) $note('Güvenlik olayı taşındı', $n . ' kayıt');
        }

        // 5) 2.x ayarları: bakım modu, Telegram ve IP listesi panele
        $existing = array_flip(q('SELECT config_key FROM app_config')->fetchAll(PDO::FETCH_COLUMN));
        if (!isset($existing['maintenance_mode']) && $tableExists('settings') && $has('settings', 'name')) {
            $old = q("SELECT value FROM settings WHERE name='maintenance'")->fetchColumn();
            if ($old !== false) { q('INSERT INTO app_config(config_key,config_value) VALUES(?,?)', ['maintenance_mode', json_encode($old === '1')]); $existing['maintenance_mode'] = 0; $note('Ayar taşındı', 'Bakım modu'); }
        }
        if (site('telegram_bot_token') === '' && (string)cfg('alerts.telegram_token', '') !== '') {
            saveSite('telegram_bot_token', encryptSecret((string)cfg('alerts.telegram_token')));
            saveSite('telegram_chat_id', (string)cfg('alerts.telegram_chat', ''));
            $note('Ayar taşındı', 'Telegram botu');
        }
        if (site('admin_ip_allowlist') === '' && ($ips = (array)cfg('admin_ip_allowlist', [])) !== []) { saveSite('admin_ip_allowlist', implode("\n", $ips)); $note('Ayar taşındı', 'Panel IP listesi'); }
        if ($tableExists('admin_audit') && site('legacy_audit_imported') === '') {
            $n = (int)q('SELECT COUNT(*) FROM admin_audit')->fetchColumn();
            if ($n > 0) logAdmin(null, 'legacy_import', ['eski_kayit' => $n, 'not' => '2.x işlem kaydı korunuyor (admin_audit tablosu).']);
            saveSite('legacy_audit_imported', date('Y-m-d H:i:s'));
        }

        // 6) Uygulama ayarlarının varsayılanları
        foreach (boxConfigDefaults() as $key => $value) {
            if (isset($existing[$key])) continue;
            q('INSERT INTO app_config(config_key,config_value) VALUES(?,?)', [$key, json_encode($value, JSON_UNESCAPED_UNICODE)]);
            $note('Ayar eklendi', $key);
        }
        if (site('cron_key') === '') saveSite('cron_key', bin2hex(random_bytes(20)));

        $from = $current; $fromApp = $storedApp;
        q("INSERT INTO site_settings(setting_key,setting_value) VALUES('schema_version',?) ON DUPLICATE KEY UPDATE setting_value=VALUES(setting_value)", [(string)OB_SCHEMA_VERSION]);
        q("INSERT INTO site_settings(setting_key,setting_value) VALUES('app_version',?) ON DUPLICATE KEY UPDATE setting_value=VALUES(setting_value)", [boxVersion()]);
        foreach (nbRelocateSensitiveFiles() as $done) $note('Güvenlik', $done);
        nbMarkInstalled();
        if ($fromApp !== '' || $report) {
            $payload = ['id' => bin2hex(random_bytes(6)), 'at' => date('Y-m-d H:i:s'), 'from_app' => $fromApp !== '' ? $fromApp : ($tableExists('admins_v2') ? '2.x' : 'ilk kurulum'), 'to_app' => boxVersion(), 'from_schema' => $from, 'to_schema' => OB_SCHEMA_VERSION, 'items' => $report, 'ms' => (int)round((microtime(true) - $started) * 1000)];
            q("INSERT INTO site_settings(setting_key,setting_value) VALUES('migration_report',?) ON DUPLICATE KEY UPDATE setting_value=VALUES(setting_value)", [json_encode($payload, JSON_UNESCAPED_UNICODE)]);
        }
    } catch (Throwable $e) {
        nbReport($e, 'Şema güncellemesi');
        try { q("INSERT INTO site_settings(setting_key,setting_value) VALUES('migration_error',?) ON DUPLICATE KEY UPDATE setting_value=VALUES(setting_value)", [json_encode(['at' => date('Y-m-d H:i:s'), 'message' => mb_substr($e->getMessage(), 0, 400), 'items' => $report], JSON_UNESCAPED_UNICODE)]); } catch (Throwable $ignored) {}
        throw $e;
    } finally {
        q("SELECT RELEASE_LOCK('obdeep_schema')");
    }
    try { q("DELETE FROM site_settings WHERE setting_key='migration_error'"); } catch (Throwable $ignored) {}
}

function nbMarkInstalled(): void {
    $file = ROOT . '/storage/installed.php';
    if (!is_file($file)) @file_put_contents($file, "<?php\n// OBDeep kurulumu tamamlandı: " . date('c') . "\n// Sıfırdan kurulum için (yalnızca boş veritabanına) bu dosyayı ve config/config.php dosyasını silin.\nhttp_response_code(404);\n", LOCK_EX);
}
function nbInstalled(): bool { return is_file(ROOT . '/storage/installed.php') || obConfigFile() !== null; }

/** Web kökünden okunabilecek hassas dosyaları kaldırır ya da gizli klasöre taşır. */
function nbRelocateSensitiveFiles(): array {
    $done = [];
    foreach (['/schema.sql', '/upgrade.sql', '/database/schema.sql'] as $rel) {
        if (is_file(ROOT . $rel) && @unlink(ROOT . $rel)) $done[] = 'Dışarıdan okunabilen dosya kaldırıldı: ' . ltrim($rel, '/');
    }
    foreach (['logs' => glob(ROOT . '/storage/logs/*.log') ?: [], 'backups' => array_merge(glob(ROOT . '/storage/backups/*.zip') ?: [], glob(ROOT . '/storage/backups/*.gz') ?: [])] as $kind => $files) {
        $n = 0;
        foreach ($files as $f) if (@rename($f, nbPrivateDir($kind) . '/' . basename($f)) || @unlink($f)) $n++;
        if ($n) $done[] = $n . ($kind === 'logs' ? ' hata günlüğü' : ' yedek dosyası') . ' gizli klasöre taşındı';
    }
    return $done;
}
