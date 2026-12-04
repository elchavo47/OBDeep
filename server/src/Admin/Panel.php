<?php
declare(strict_types=1);

namespace OBDeep\Admin;

use OBDeep\Crypto;
use OBDeep\Db;
use OBDeep\Guard;

/**
 * Admin panel front controller.
 * Sign-in is password + mandatory TOTP. The session cookie is __Host-, Secure, HttpOnly, SameSite=Strict, stored
 * hashed, bound to the browser, 30 min idle / 12 h absolute. Every POST carries a CSRF token and must come from this
 * origin. Sensitive actions need a fresh TOTP (step-up). Every change lands in admin_audit.
 */
final class Panel
{
    public const ROLE_NAMES = ['owner' => 'Sahip', 'admin' => 'Yönetici', 'viewer' => 'İzleyici'];
    private const IDLE = 1800;
    private const ABSOLUTE = 43200;
    private const STEP_UP = 600;

    public readonly Db $db;
    public readonly Guard $guard;
    public readonly Crypto $crypto;
    public ?array $admin = null;
    /** Uploaded files for the current request ($_FILES), used by the update page. */
    public array $files = [];
    /** @var list<array{0:string,1:string}> */
    public array $flash = [];
    private array $cookies = [];
    /** Why the last POST was refused (shown to the user, no secrets). */
    private string $refusal = '';

    public function __construct(public readonly array $config, public readonly string $base, private readonly array $server, private readonly array $cookieJar, public readonly int $now)
    {
        $this->db = new Db($config['db']);
        $this->guard = new Guard($this->db, $config, (string) ($server['REMOTE_ADDR'] ?? '0.0.0.0'));
        $this->crypto = Crypto::fromConfig($config['keys']);
    }

    public static function rank(string $role): int
    {
        return ['viewer' => 1, 'admin' => 2, 'owner' => 3][$role] ?? 0;
    }

    private function cookieName(): string
    {
        return empty($this->config['allow_http']) ? '__Host-obdeep_admin' : 'obdeep_admin';
    }

    private function uaHash(): string
    {
        return substr(hash_hmac('sha256', (string) ($this->server['HTTP_USER_AGENT'] ?? ''), (string) $this->config['keys']['pepper']), 0, 24);
    }

    /** @return array{0:int,1:array,2:string} status, headers, html */
    public function handle(string $method, string $path, array $query, array $post, array $files = []): array
    {
        $headers = [];
        $this->files = $files;
        try {
            if (empty($this->config['allow_http']) && strtolower((string) ($this->server['HTTPS'] ?? '')) !== 'on' && ($this->server['HTTPS'] ?? '') !== '1') {
                return [403, [], 'HTTPS gerekli.'];
            }
            $allow = $this->config['admin_ip_allowlist'] ?? [];
            if ($allow !== [] && !in_array((string) ($this->server['REMOTE_ADDR'] ?? ''), $allow, true)) {
                $this->guard->event('medium', 'admin_ip_blocked');
                return [404, [], 'Bulunamadı.'];
            }
            $this->guard->limitIp('admin', 240, 60, $this->now);
            $this->loadSession();
            if ($method === 'POST') {
                $this->checkPost($post);
            }
            $pages = new Pages($this);
            $route = trim($path, '/');
            if ($this->admin === null || !empty($this->admin['pending'])) {
                $html = match (true) {
                    $route === 'verify' && $this->admin !== null => $method === 'POST' ? $this->verify($post) : $pages->verify(),
                    $route === 'login' && $method === 'POST' => $this->login($post),
                    $route === 'verify' && isset($query['next']) => $this->cookieLost(),
                    default => $this->admin !== null ? $this->redirect('verify') : ($route === 'login' ? $pages->login() : $this->redirect('login')),
                };
            } else {
                $this->touch();
                $html = $method === 'POST' ? $pages->action($route, $post) : $pages->view($route, $query);
            }
        } catch (Redirect $redirect) {
            $headers['Location'] = $redirect->target;
            $this->saveFlash();
            return [303, $headers + $this->cookieHeaders(), ''];
        } catch (\OBDeep\ApiError $error) {
            if (in_array($error->error, ['csrf', 'cross_site', 'cross_origin'], true)) {
                // An expired or stale form is the usual cause: send the user back to sign in instead of a dead end.
                $this->guard->event('low', 'admin_form_refused', $this->admin['id'] ?? null, $error->error . ' ' . $this->refusal);
                $this->flash[] = ['bad', 'Form doğrulanamadı, tekrar giriş yap. (Kod: ' . $error->error . ($this->refusal !== '' ? ' — ' . $this->refusal : '') . ')'];
                if ($this->admin !== null && empty($this->admin['pending'])) {
                    $this->saveFlash();
                    return [303, ['Location' => $this->base . '/'] + $this->cookieHeaders(), ''];
                }
                if ($this->admin !== null) {
                    $this->db->run('DELETE FROM admin_sessions WHERE id_hash = ?', [$this->admin['id_hash']]);
                }
                $this->clearCookie();
                $this->saveFlash();
                return [303, ['Location' => $this->base . '/login'] + $this->cookieHeaders(), ''];
            }
            $message = $error->status === 429 ? 'Çok fazla deneme. Biraz bekleyip tekrar dene.' : 'İstek reddedildi.';
            $html = View::page('Hata', '<p>' . View::h($message) . '</p><p class="muted">Kod: ' . View::h($error->error) . '</p>'
                . '<p><a href="' . View::h($this->base . '/login') . '">Giriş sayfasına dön</a></p>', null, '', [], $this->base);
            return [$error->status, $this->cookieHeaders(), $html];
        }
        return [200, $this->cookieHeaders(), $html];
    }

    // MARK: session

    private function loadSession(): void
    {
        $raw = (string) ($this->cookieJar[$this->cookieName()] ?? '');
        $this->flash = json_decode((string) ($this->cookieJar['obdeep_flash'] ?? ''), true) ?: [];
        if (isset($this->cookieJar['obdeep_flash'])) {
            $this->cookies[] = 'obdeep_flash=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict' . (empty($this->config['allow_http']) ? '; Secure' : '');
        }
        if (!preg_match('/^[A-Za-z0-9_-]{43}$/', $raw)) {
            return;
        }
        $row = $this->db->one(
            'SELECT s.*, a.login, a.role, a.disabled, a.totp_secret, a.totp_last_step FROM admin_sessions s JOIN admins a ON a.id = s.admin_id WHERE s.id_hash = ?',
            [hash('sha256', $raw, true)]);
        $idle = !empty($row['pending']) ? 600 : self::IDLE;
        if ($row === null || (int) $row['disabled'] === 1 || !hash_equals($row['ua_hash'], $this->uaHash())
            || $this->now - (int) $row['last_seen'] > $idle || $this->now - (int) $row['created_at'] > self::ABSOLUTE) {
            if ($row !== null) {
                $this->db->run('DELETE FROM admin_sessions WHERE id_hash = ?', [$row['id_hash']]);
            }
            $this->clearCookie();
            return;
        }
        $this->admin = $row + ['id' => (int) $row['admin_id']];
    }

    private function startSession(int $adminId, bool $pending): void
    {
        $raw = rtrim(strtr(base64_encode(random_bytes(32)), '+/', '-_'), '=');
        $this->db->run('DELETE FROM admin_sessions WHERE last_seen < ?', [$this->now - self::ABSOLUTE]);
        $this->db->run('INSERT INTO admin_sessions (id_hash, admin_id, csrf, ua_hash, ip_hash, created_at, last_seen, step_up_until, pending) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [hash('sha256', $raw, true), $adminId, bin2hex(random_bytes(32)), $this->uaHash(), $this->guard->ipHash(), $this->now, $this->now, $pending ? 0 : $this->now + self::STEP_UP, $pending ? 1 : 0]);
        $this->cookies[] = $this->cookieName() . '=' . $raw . '; Path=/; HttpOnly; SameSite=Strict' . (empty($this->config['allow_http']) ? '; Secure' : '');
    }

    private function touch(): void
    {
        $this->db->run('UPDATE admin_sessions SET last_seen = ? WHERE id_hash = ?', [$this->now, $this->admin['id_hash']]);
    }

    public function endSession(): never
    {
        if ($this->admin !== null) {
            $this->db->run('DELETE FROM admin_sessions WHERE id_hash = ?', [$this->admin['id_hash']]);
        }
        $this->clearCookie();
        $this->redirect('login');
    }

    private function clearCookie(): void
    {
        $this->cookies[] = $this->cookieName() . '=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict' . (empty($this->config['allow_http']) ? '; Secure' : '');
    }

    private function cookieHeaders(): array
    {
        return $this->cookies === [] ? [] : ['Set-Cookie' => $this->cookies];
    }

    /** CSRF token, same-origin browser signal and Origin host must all agree. */
    private function checkPost(array $post): void
    {
        $site = (string) ($this->server['HTTP_SEC_FETCH_SITE'] ?? '');
        if ($site !== '' && !in_array($site, ['same-origin', 'none'], true)) {
            throw new \OBDeep\ApiError(403, 'cross_site');
        }
        $origin = strtolower((string) parse_url((string) ($this->server['HTTP_ORIGIN'] ?? ''), PHP_URL_HOST));
        $hosts = array_filter(array_map(static fn($h): string => strtolower(preg_replace('/:\d+$/', '', (string) $h)),
            [$this->server['HTTP_HOST'] ?? '', $this->server['SERVER_NAME'] ?? '', !empty($this->config['trusted_proxy']) ? ($this->server['HTTP_X_FORWARDED_HOST'] ?? '') : '']));
        if ($origin !== '' && $origin !== 'null' && !in_array($origin, $hosts, true)) {
            $this->refusal = "origin=$origin host=" . implode('|', $hosts);
            throw new \OBDeep\ApiError(403, 'cross_origin');
        }
        $token = is_string($post['_csrf'] ?? null) ? $post['_csrf'] : '';
        $ok = $this->admin !== null ? hash_equals((string) $this->admin['csrf'], $token) : $this->validLoginToken($token);
        if (!$ok) {
            $this->refusal = $this->admin === null
                ? ($token === '' ? 'form token missing' : 'login token invalid or older than 1 h')
                : 'session token mismatch';
            throw new \OBDeep\ApiError(403, 'csrf');
        }
    }

    /**
     * Pre-login CSRF token: signed and time-limited, bound to this browser's user agent. Needs no cookie, so it
     * survives proxies and caches in front of the host that drop or mangle cookies on the login page.
     */
    public function loginToken(): string
    {
        $at = (string) $this->now;
        return $at . '.' . hash_hmac('sha256', 'admin-login|' . $at . '|' . $this->uaHash(), (string) $this->config['keys']['pepper']);
    }

    private function validLoginToken(string $token): bool
    {
        if (!preg_match('/^(\d{10})\.([a-f0-9]{64})$/', $token, $m) || $this->now - (int) $m[1] > 3600 || (int) $m[1] > $this->now + 60) {
            return false;
        }
        return hash_equals(hash_hmac('sha256', 'admin-login|' . $m[1] . '|' . $this->uaHash(), (string) $this->config['keys']['pepper']), $m[2]);
    }

    // MARK: sign-in

    /** Password was right but the browser came back without the session cookie: say so instead of looping. */
    private function cookieLost(): never
    {
        $this->guard->event('medium', 'admin_cookie_lost', null, 'cookie names: ' . implode(',', array_keys($this->cookieJar)));
        $this->flash[] = ['bad', 'Parola doğru ama tarayıcı oturum çerezini geri göndermedi (Kod: no_cookie). Gizli sekme, çerez engelleyici ya da sunucu önbelleği olabilir.'];
        $this->redirect('login');
    }

    private function login(array $post): string
    {
        $login = strtolower(trim((string) ($post['login'] ?? '')));
        $password = (string) ($post['password'] ?? '');
        $this->guard->limitIp('admin_login', 10, 900, $this->now);
        $this->guard->limit('admin_login:' . hash('sha256', $login), 6, 900, $this->now);
        $admin = $this->db->one('SELECT * FROM admins WHERE login = ?', [$login]);
        $hash = $admin['password_hash'] ?? \OBDeep\Auth::hashPassword(bin2hex(random_bytes(8)));
        $locked = $admin !== null && (int) $admin['locked_until'] > $this->now;
        if (!password_verify($password, $hash) || $admin === null || $locked || (int) $admin['disabled'] === 1) {
            usleep(random_int(200_000, 500_000));
            if ($admin !== null && !$locked) {
                $failed = (int) $admin['failed_logins'] + 1;
                $this->db->run('UPDATE admins SET failed_logins = ?, locked_until = ? WHERE id = ?',
                    [$failed, $failed >= 5 ? $this->now + 900 : 0, $admin['id']]);
                if ($failed >= 5) {
                    $this->guard->event('high', 'admin_locked', null, $login);
                }
            }
            $this->audit('login_failed', $login, '', null);
            $this->flash[] = ['bad', 'Giriş bilgileri hatalı ya da hesap geçici olarak kilitli.'];
            $this->redirect('login');
        }
        $this->startSession((int) $admin['id'], true);
        $this->redirect('verify?next=1');
    }

    private function verify(array $post): string
    {
        $code = preg_replace('/\s+/', '', (string) ($post['code'] ?? ''));
        $this->guard->limit('admin_totp:' . $this->admin['id'], 6, 900, $this->now);
        $ok = $this->checkCode($code);
        if (!$ok) {
            usleep(random_int(200_000, 500_000));
            $this->audit('totp_failed', $this->admin['login']);
            $this->flash[] = ['bad', 'Kod doğrulanamadı.'];
            $this->redirect('verify');
        }
        // Fresh session id after full sign-in (no fixation), pending one removed.
        $this->db->run('DELETE FROM admin_sessions WHERE id_hash = ?', [$this->admin['id_hash']]);
        $this->db->run('UPDATE admins SET failed_logins = 0, locked_until = 0, last_login = ? WHERE id = ?', [$this->now, $this->admin['id']]);
        $this->startSession($this->admin['id'], false);
        $this->audit('login', $this->admin['login']);
        if (($this->config['alerts']['admin_login'] ?? true) === true) {
            $this->guard->event('high', 'admin_login', null, $this->admin['login']);
        }
        $this->redirect('');
    }

    /** TOTP (no replay) or a one-time recovery code. */
    public function checkCode(string $code): bool
    {
        $secret = $this->crypto->open((string) $this->admin['totp_secret'], 'admin-totp:' . $this->admin['id']);
        $step = Totp::verify($secret, $code, $this->now, (int) $this->admin['totp_last_step']);
        if ($step !== null) {
            $this->db->run('UPDATE admins SET totp_last_step = ? WHERE id = ?', [$step, $this->admin['id']]);
            $this->admin['totp_last_step'] = $step;
            return true;
        }
        $normalized = strtoupper($code);
        $codes = json_decode((string) $this->db->value('SELECT recovery_codes FROM admins WHERE id = ?', [$this->admin['id']]), true) ?: [];
        foreach ($codes as $index => $hash) {
            if (password_verify($normalized, $hash)) {
                unset($codes[$index]);
                $this->db->run('UPDATE admins SET recovery_codes = ? WHERE id = ?', [json_encode(array_values($codes)), $this->admin['id']]);
                $this->guard->event('high', 'admin_recovery_code_used', null, $this->admin['login']);
                return true;
            }
        }
        return false;
    }

    // MARK: authorisation

    public function require(string $role): void
    {
        if (self::rank($this->admin['role']) < self::rank($role)) {
            throw new \OBDeep\ApiError(403, 'forbidden');
        }
    }

    public function steppedUp(): bool
    {
        return (int) $this->admin['step_up_until'] > $this->now;
    }

    public function stepUp(string $code): bool
    {
        $this->guard->limit('admin_stepup:' . $this->admin['id'], 6, 900, $this->now);
        if (!$this->checkCode($code)) {
            return false;
        }
        $this->db->run('UPDATE admin_sessions SET step_up_until = ? WHERE id_hash = ?', [$this->now + self::STEP_UP, $this->admin['id_hash']]);
        $this->admin['step_up_until'] = $this->now + self::STEP_UP;
        return true;
    }

    // MARK: helpers

    public function audit(string $action, string $target = '', string $detail = '', ?int $adminId = -1): void
    {
        $this->db->run('INSERT INTO admin_audit (at, admin_id, action, target, detail, ip_hash) VALUES (?, ?, ?, ?, ?, ?)',
            [$this->now, $adminId === -1 ? ($this->admin['id'] ?? null) : $adminId, $action, mb_substr($target, 0, 120), mb_substr($detail, 0, 250), $this->guard->ipHash()]);
    }

    public function redirect(string $to): never
    {
        throw new Redirect($this->base . '/' . ltrim($to, '/'));
    }

    private function saveFlash(): void
    {
        if ($this->flash !== []) {
            $this->cookies[] = 'obdeep_flash=' . rawurlencode(json_encode(array_slice($this->flash, 0, 5))) . '; Path=/; Max-Age=60; HttpOnly; SameSite=Strict'
                . (empty($this->config['allow_http']) ? '; Secure' : '');
        }
    }

    public static function headers(): array
    {
        return [
            'Content-Type' => 'text/html; charset=utf-8',
            'Cache-Control' => 'no-store',
            'X-Content-Type-Options' => 'nosniff',
            'X-Frame-Options' => 'DENY',
            'Referrer-Policy' => 'no-referrer',
            'Permissions-Policy' => 'camera=(), microphone=(), geolocation=(), payment=()',
            'Cross-Origin-Opener-Policy' => 'same-origin',
            'Content-Security-Policy' => "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self' data:; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
            'Strict-Transport-Security' => 'max-age=31536000; includeSubDomains',
            'X-Robots-Tag' => 'noindex, nofollow',
        ];
    }
}

final class Redirect extends \RuntimeException
{
    public function __construct(public readonly string $target)
    {
        parent::__construct('redirect');
    }
}
