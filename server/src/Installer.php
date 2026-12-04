<?php
declare(strict_types=1);

namespace OBDeep;

use OBDeep\Admin\Pages;
use OBDeep\Admin\Totp;
use OBDeep\Admin\View as V;

/**
 * One-time web installer: setup token → requirements → database → tables → coding data (resumable, in batches)
 * → owner account with mandatory TOTP → lock. Once config/installed.lock exists it answers 404 forever.
 */
final class Installer
{
    private string $configDir;
    private string $dataDir;

    public function __construct(private readonly array $config, private readonly string $base, private readonly array $server, private readonly array $cookies, private readonly string $root)
    {
        $this->configDir = $root . '/config';
        $this->dataDir = $root . '/data/import';
    }

    /** @return array{0:int,1:array,2:string} */
    public function handle(string $method, array $query, array $post): array
    {
        if (is_file($this->configDir . '/installed.lock')) {
            return [404, [], 'Not found'];
        }
        if (empty($this->config['allow_http']) && strtolower((string) ($this->server['HTTPS'] ?? '')) !== 'on' && ($this->server['HTTPS'] ?? '') !== '1') {
            return [403, [], 'HTTPS gerekli.'];
        }
        $token = (string) ($this->config['setup_token'] ?? '');
        if (strlen($token) < 24) {
            return [503, [], 'config.php içinde setup_token yok.'];
        }
        $pass = hash_hmac('sha256', 'install:' . $token, (string) $this->config['keys']['pepper']);
        $csrf = hash_hmac('sha256', 'install-csrf:' . $token, (string) $this->config['keys']['pepper']);
        $headers = [];
        $authed = hash_equals($pass, (string) ($this->cookies['obdeep_install'] ?? ''));

        if ($method === 'POST') {
            $site = (string) ($this->server['HTTP_SEC_FETCH_SITE'] ?? '');
            if (($site !== '' && !in_array($site, ['same-origin', 'none'], true)) || ($authed && !hash_equals($csrf, (string) ($post['_csrf'] ?? '')))) {
                return [403, [], 'Reddedildi.'];
            }
        }
        if (!$authed) {
            if ($method === 'POST' && hash_equals($token, (string) ($post['token'] ?? ''))) {
                $headers['Set-Cookie'] = 'obdeep_install=' . $pass . '; Path=/; HttpOnly; SameSite=Strict; Max-Age=7200' . (empty($this->config['allow_http']) ? '; Secure' : '');
                return [303, $headers + ['Location' => $this->base . '/?step=check'], ''];
            }
            if ($method === 'POST') {
                sleep(2);
            }
            return [200, [], $this->page('Kurulum', '<form method="post" class="card narrow"><p>Kurulum anahtarını gir (KURULUM.md içinde).</p>'
                . '<label>Kurulum anahtarı<input name="token" type="password" required autocomplete="off" autofocus></label><button class="primary">Başla</button></form>')];
        }

        $step = (string) ($query['step'] ?? 'check');
        try {
            return match ($step) {
                'check' => [200, [], $this->check()],
                'db' => $method === 'POST' ? $this->saveDb($post) : [200, [], $this->dbForm($csrf)],
                'schema' => $this->schema(),
                'import' => $this->import(),
                'admin' => $method === 'POST' ? $this->createOwner($post, $csrf) : [200, [], $this->ownerForm($csrf)],
                'verify' => $this->verifyOwner($post),
                default => [303, ['Location' => $this->base . '/?step=check'], ''],
            };
        } catch (\Throwable $error) {
            error_log('obdeep install: ' . get_class($error) . ' at ' . basename($error->getFile()) . ':' . $error->getLine());
            return [500, [], $this->page('Hata', '<p class="flash bad">' . V::h($error instanceof \PDOException ? 'Veritabanı hatası: ' . $error->getMessage() : 'Beklenmeyen hata.') . '</p>'
                . '<p><a href="' . V::h($this->base . '/?step=' . $step) . '">Tekrar dene</a></p>')];
        }
    }

    private function page(string $title, string $html): string
    {
        $steps = ['check' => 'Gereksinimler', 'db' => 'Veritabanı', 'import' => 'Kodlama verisi', 'admin' => 'Yönetici'];
        return V::page($title, '<p class="muted">' . V::h(implode(' → ', $steps)) . '</p>' . $html, null, '', [], $this->base);
    }

    private function next(string $step, string $label = 'Devam'): string
    {
        return '<p><a class="chip on" href="' . V::h($this->base . '/?step=' . $step) . '">' . V::h($label) . ' →</a></p>';
    }

    private function check(): string
    {
        $files = glob($this->dataDir . '/*.sql.php') ?: [];
        $checks = [
            ['PHP 8.1 veya üstü', PHP_VERSION_ID >= 80100, PHP_VERSION],
            ['sodium, openssl, pdo_mysql, mbstring', extension_loaded('sodium') && extension_loaded('openssl') && extension_loaded('pdo_mysql') && extension_loaded('mbstring'), ''],
            ['Argon2id', defined('PASSWORD_ARGON2ID'), defined('PASSWORD_ARGON2ID') ? '' : 'yoksa bcrypt kullanılır'],
            ['config klasörü yazılabilir', is_writable($this->configDir), $this->configDir],
            ['Anahtarlar tanımlı', count(array_filter($this->config['keys'] ?? [])) === 4, ''],
            ['Kodlama verisi dosyaları', $files !== [], count($files) . ' dosya'],
            ['Özel klasör korumalı', is_file($this->root . '/index.php') && is_file($this->configDir . '/index.php') && is_file($this->root . '/data/import/index.php'), 'her klasörde 403 dönen index.php'],
        ];
        $ok = $checks[0][1] && $checks[1][1] && $checks[3][1] && $checks[4][1] && $checks[5][1];
        return $this->page('Gereksinimler', '<section class="card">' . V::table(['Kontrol', 'Durum', 'Not'], array_map(static fn(array $c): array => [
            V::h($c[0]), $c[1] ? V::badge('Tamam', 'good') : V::badge('Eksik', 'bad'), V::h($c[2])], $checks)) . '</section>'
            . ($ok ? $this->next('db') : '<p class="flash bad">Eksikleri giderip sayfayı yenile.</p>'));
    }

    private function dbForm(string $csrf, string $error = ''): string
    {
        return $this->page('Veritabanı', ($error !== '' ? '<p class="flash bad">' . V::h($error) . '</p>' : '')
            . '<form method="post" class="card narrow"><input type="hidden" name="_csrf" value="' . V::h($csrf) . '">'
            . '<label>Sunucu<input name="host" value="localhost" required></label><label>Veritabanı adı<input name="name" required></label>'
            . '<label>Kullanıcı<input name="user" required autocomplete="off"></label><label>Parola<input name="pass" type="password" autocomplete="off"></label>'
            . '<button class="primary">Bağlan ve kaydet</button></form>');
    }

    private function saveDb(array $post): array
    {
        $host = (string) ($post['host'] ?? '');
        $name = (string) ($post['name'] ?? '');
        if (!preg_match('/^[A-Za-z0-9._:-]{1,120}$/', $host) || !preg_match('/^[A-Za-z0-9_$-]{1,64}$/', $name)) {
            return [200, [], $this->dbForm((string) ($post['_csrf'] ?? ''), 'Sunucu ya da veritabanı adı geçersiz.')];
        }
        $db = ['dsn' => "mysql:host=$host;dbname=$name;charset=utf8mb4", 'user' => (string) ($post['user'] ?? ''), 'pass' => (string) ($post['pass'] ?? '')];
        try {
            new Db($db);
        } catch (\PDOException) {
            return [200, [], $this->dbForm((string) ($post['_csrf'] ?? ''), 'Bağlanılamadı. Bilgileri kontrol et.')];
        }
        $file = $this->configDir . '/db.php';
        file_put_contents($file, "<?php\n// Written by the installer.\nreturn " . var_export($db, true) . ";\n", LOCK_EX);
        @chmod($file, 0600);
        return [303, ['Location' => $this->base . '/?step=schema'], ''];
    }

    private function db(): Db
    {
        $file = $this->configDir . '/db.php';
        if (!is_file($file)) {
            throw new \RuntimeException('database not configured');
        }
        return new Db(require $file);
    }

    private function schema(): array
    {
        $db = $this->db();
        $sql = (string) file_get_contents($this->root . '/schema/mysql.sql');
        $sql = preg_replace('/^--.*$/m', '', str_replace('CREATE TABLE ', 'CREATE TABLE IF NOT EXISTS ', $sql));
        foreach (array_filter(array_map('trim', explode(";\n", (string) $sql))) as $statement) {
            $db->pdo->exec($statement);
        }
        @unlink($this->configDir . '/install-state.json');
        return [303, ['Location' => $this->base . '/?step=import'], ''];
    }

    /** Runs the SQL chunk files a batch at a time (≈8 s per request) and resumes from the saved byte offset. */
    private function import(): array
    {
        $files = glob($this->dataDir . '/*.sql.php') ?: [];
        sort($files);
        $stateFile = $this->configDir . '/install-state.json';
        $state = json_decode((string) @file_get_contents($stateFile), true) ?: ['file' => 0, 'offset' => 0];
        $total = array_sum(array_map('filesize', $files));
        if ($state['file'] >= count($files)) {
            return [303, ['Location' => $this->base . '/?step=admin'], ''];
        }
        $db = $this->db();
        $started = microtime(true);
        $handle = fopen($files[$state['file']], 'rb');
        fseek($handle, (int) $state['offset']);
        $db->pdo->beginTransaction();
        while (microtime(true) - $started < 8 && ($line = fgets($handle)) !== false) {
            $line = trim($line);
            if ($line !== '' && !str_starts_with($line, '<?php')) {
                $db->pdo->exec($line);
            }
        }
        $db->pdo->commit();
        $state['offset'] = ftell($handle);
        if (feof($handle)) {
            $state = ['file' => $state['file'] + 1, 'offset' => 0];
        }
        fclose($handle);
        file_put_contents($stateFile, json_encode($state), LOCK_EX);
        $done = array_sum(array_map('filesize', array_slice($files, 0, $state['file']))) + $state['offset'];
        $percent = $total > 0 ? (int) floor($done * 100 / $total) : 100;
        $html = '<section class="card"><p>Kodlama verisi yükleniyor. Sayfayı kapatma; kendiliğinden devam eder.</p>'
            . '<progress max="100" value="' . $percent . '"></progress><p class="muted">%' . $percent . ' · dosya ' . min($state['file'] + 1, count($files)) . ' / ' . count($files) . '</p></section>';
        return [200, ['Refresh' => '0; url=' . $this->base . '/?step=import'], $this->page('Kodlama verisi', $html)];
    }

    private function ownerForm(string $csrf, string $error = ''): string
    {
        return $this->page('Sahip hesabı', ($error !== '' ? '<p class="flash bad">' . V::h($error) . '</p>' : '')
            . '<form method="post" class="card narrow"><input type="hidden" name="_csrf" value="' . V::h($csrf) . '">'
            . '<label>Kullanıcı adı<input name="login" required pattern="[a-z0-9_.-]{3,60}" maxlength="60" autocomplete="username"></label>'
            . '<label>Parola (en az 12 karakter, harf + rakam + sembol)<input name="password" type="password" required minlength="12" maxlength="200" autocomplete="new-password"></label>'
            . '<button class="primary">Oluştur</button></form>');
    }

    private function createOwner(array $post, string $csrf): array
    {
        $db = $this->db();
        $login = strtolower(trim((string) ($post['login'] ?? '')));
        $password = (string) ($post['password'] ?? '');
        $classes = (int) preg_match('/[a-z]/', $password) + (int) preg_match('/[A-Z]/', $password) + (int) preg_match('/\d/', $password) + (int) preg_match('/[^A-Za-z0-9]/', $password);
        if (!preg_match('/^[a-z0-9_.-]{3,60}$/', $login) || strlen($password) < 12 || ($classes < 3 && strlen($password) < 16)) {
            return [200, [], $this->ownerForm($csrf, 'Kullanıcı adı ya da parola uygun değil.')];
        }
        $db->run("DELETE FROM admins WHERE disabled = 1 AND last_login = 0 AND role = 'owner'");
        $db->run('INSERT INTO admins (login, password_hash, role, totp_secret, recovery_codes, created_at, disabled) VALUES (?, ?, ?, ?, ?, ?, 1)',
            [$login, Auth::hashPassword($password), 'owner', '', '[]', time()]);
        $id = (int) $db->pdo->lastInsertId();
        $enrol = Pages::enrol($db, Crypto::fromConfig($this->config['keys']), $id, $login);
        return [200, [], $this->page('İki adımlı doğrulama', $enrol . '<form method="post" action="' . V::h($this->base . '/?step=verify') . '" class="card narrow">'
            . '<input type="hidden" name="_csrf" value="' . V::h($csrf) . '"><input type="hidden" name="id" value="' . $id . '">'
            . '<label>Uygulamadaki 6 haneli kod<input name="code" inputmode="numeric" maxlength="6" required autocomplete="one-time-code"></label>'
            . '<button class="primary">Doğrula ve kurulumu bitir</button></form>')];
    }

    private function verifyOwner(array $post): array
    {
        $db = $this->db();
        $admin = $db->one("SELECT * FROM admins WHERE id = ? AND role = 'owner' AND disabled = 1 AND last_login = 0", [(int) ($post['id'] ?? 0)]);
        if ($admin === null) {
            return [303, ['Location' => $this->base . '/?step=admin'], ''];
        }
        $secret = Crypto::fromConfig($this->config['keys'])->open((string) $admin['totp_secret'], 'admin-totp:' . $admin['id']);
        $step = Totp::verify($secret, preg_replace('/\s+/', '', (string) ($post['code'] ?? '')), time(), 0);
        if ($step === null) {
            return [200, [], $this->page('Kod yanlış', '<p class="flash bad">Kod doğrulanamadı. Saatin doğru olduğundan emin ol; '
                . 'anahtarı yeniden eklemek için sahip hesabını tekrar oluştur.</p>' . $this->next('admin', 'Sahip hesabını yeniden oluştur'))];
        }
        $db->run('UPDATE admins SET disabled = 0, totp_last_step = ? WHERE id = ?', [$step, $admin['id']]);
        $db->run('INSERT INTO admin_audit (at, admin_id, action, target, detail, ip_hash) VALUES (?, ?, ?, ?, ?, ?)',
            [time(), $admin['id'], 'install_complete', $admin['login'], '', '']);
        file_put_contents($this->configDir . '/installed.lock', date('c') . "\n", LOCK_EX);
        @unlink($this->configDir . '/install-state.json');
        return [200, ['Set-Cookie' => 'obdeep_install=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict' . (empty($this->config['allow_http']) ? '; Secure' : '')],
            $this->page('Kurulum tamamlandı', '<section class="card"><p>Kurulum kilitlendi; bu sayfa artık açılmaz.</p>'
                . '<p>Güvenlik için <code>install</code> klasörünü sunucudan silebilirsin.</p></section>'
                . '<p><a class="chip on" href="' . V::h(rtrim(dirname($this->base), '/') . '/admin') . '">Yönetim paneline git →</a></p>')];
    }
}
