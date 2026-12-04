<?php
declare(strict_types=1);

namespace OBDeep;

/** Accounts, devices and rotating sessions. Tokens are stored only as keyed hashes. */
final class Auth
{
    public const ACCESS_TTL = 900;
    public const REFRESH_TTL = 30 * 86400;
    private const LOGIN = '/^[A-Za-z0-9_.@+-]{3,120}$/';
    private const UUID = '/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/';
    private const TOKEN = '/^[A-Za-z0-9_-]{43}$/';

    public function __construct(private readonly Db $db, private readonly Guard $guard, private readonly string $pepper)
    {
    }

    public static function hashPassword(string $password): string
    {
        return password_hash($password, defined('PASSWORD_ARGON2ID') ? PASSWORD_ARGON2ID : PASSWORD_BCRYPT);
    }

    public function digest(string $token): string
    {
        return hash_hmac('sha256', $token, $this->pepper, true);
    }

    private static function token(): string
    {
        return rtrim(strtr(base64_encode(random_bytes(32)), '+/', '-_'), '=');
    }

    public function login(array $body, int $now): array
    {
        $name = $body['name'] ?? null;
        $password = $body['password'] ?? null;
        $device = $body['device'] ?? null;
        $label = is_string($body['device_name'] ?? null) ? mb_substr(trim($body['device_name']), 0, 60) : '';
        if (!is_string($name) || !preg_match(self::LOGIN, $name) || !is_string($password) || strlen($password) < 1 || strlen($password) > 200) {
            throw new ApiError(400, 'invalid_credentials_format');
        }
        if (!is_string($device) || !preg_match(self::UUID, strtolower($device))) {
            throw new ApiError(400, 'invalid_device');
        }
        $name = strtolower($name);
        $device = strtolower($device);
        $this->guard->limitIp('login', 20, 600);
        $this->guard->limit('login:' . hash('sha256', $name), 8, 900);

        $user = $this->db->one('SELECT * FROM users WHERE login = ?', [$name]);
        // Unknown account: still run a full hash verification so timing does not reveal it.
        $hash = $user['password_hash'] ?? self::hashPassword(bin2hex(random_bytes(8)));
        if (!password_verify($password, $hash) || $user === null) {
            $this->guard->event('low', 'login_failed', $user['id'] ?? null);
            throw new ApiError(401, 'invalid_credentials');
        }
        if ($user['status'] !== 'active') {
            throw new ApiError(403, 'account_suspended');
        }
        if (password_needs_rehash($hash, defined('PASSWORD_ARGON2ID') ? PASSWORD_ARGON2ID : PASSWORD_BCRYPT)) {
            $this->db->run('UPDATE users SET password_hash = ? WHERE id = ?', [self::hashPassword($password), $user['id']]);
        }

        try {
            return $this->session($user, $device, $label, $now);
        } catch (ApiError $error) {
            if ($error->error === 'device_limit') {
                $this->guard->event('medium', 'device_limit', (int) $user['id']);
            }
            throw $error;
        }
    }

    private function session(array $user, string $device, string $label, int $now): array
    {
        return $this->db->transaction(function (Db $db) use ($user, $device, $label, $now): array {
            $known = $db->one('SELECT id, revoked FROM devices WHERE user_id = ? AND identifier = ?', [$user['id'], $device]);
            if ($known !== null && (int) $known['revoked'] === 1) {
                throw new ApiError(403, 'device_revoked');
            }
            if ($known === null) {
                $active = (int) $db->value('SELECT COUNT(*) FROM devices WHERE user_id = ? AND revoked = 0', [$user['id']]);
                if ($active >= (int) $user['max_devices']) {
                    throw new ApiError(403, 'device_limit');
                }
                $db->run('INSERT INTO devices (user_id, identifier, name, created_at, last_seen, revoked) VALUES (?, ?, ?, ?, ?, 0)',
                    [$user['id'], $device, $label, $now, $now]);
                $deviceId = (int) $db->pdo->lastInsertId();
                $this->guard->event('low', 'device_added', (int) $user['id'], $label);
            } else {
                $deviceId = (int) $known['id'];
            }
            $db->run('UPDATE sessions SET revoked = 1 WHERE device_id = ? AND revoked = 0', [$deviceId]);
            [$access, $refresh] = [self::token(), self::token()];
            $db->run('INSERT INTO sessions (device_id, access_hash, refresh_hash, created_at, expires_at, refresh_until, revoked) VALUES (?, ?, ?, ?, ?, ?, 0)',
                [$deviceId, $this->digest($access), $this->digest($refresh), $now, $now + self::ACCESS_TTL, $now + self::REFRESH_TTL]);
            $db->run('UPDATE devices SET last_seen = ? WHERE id = ?', [$now, $deviceId]);
            return self::pair($access, $refresh);
        });
    }

    public function refresh(array $body, int $now): array
    {
        $token = $body['refresh_token'] ?? null;
        if (!is_string($token) || !preg_match(self::TOKEN, $token)) {
            throw new ApiError(401, 'invalid_refresh');
        }
        $this->guard->limitIp('refresh', 60, 600);
        $hash = $this->digest($token);
        $retired = $this->db->one('SELECT session_id FROM retired_refresh WHERE digest = ?', [$hash]);
        if ($retired !== null) {
            // A rotated refresh token came back: someone holds a copy. Kill the session (committed, outside
            // any transaction, so the error below cannot roll it back).
            $this->db->run('UPDATE sessions SET revoked = 1 WHERE id = ?', [$retired['session_id']]);
            $this->guard->event('high', 'refresh_reuse', null, 'session ' . $retired['session_id']);
            throw new ApiError(401, 'invalid_refresh');
        }
        return $this->db->transaction(function (Db $db) use ($hash, $now): array {
            $session = $db->one(
                "SELECT s.id, s.refresh_until FROM sessions s JOIN devices d ON d.id = s.device_id JOIN users u ON u.id = d.user_id
                 WHERE s.refresh_hash = ? AND s.revoked = 0 AND s.refresh_until > ? AND d.revoked = 0 AND u.status = 'active'", [$hash, $now]);
            if ($session === null) {
                throw new ApiError(401, 'invalid_refresh');
            }
            [$access, $refresh] = [self::token(), self::token()];
            $db->run('INSERT INTO retired_refresh (digest, session_id, retired_at) VALUES (?, ?, ?)', [$hash, $session['id'], $now]);
            $db->run('UPDATE sessions SET access_hash = ?, refresh_hash = ?, expires_at = ? WHERE id = ?',
                [$this->digest($access), $this->digest($refresh), min((int) $session['refresh_until'], $now + self::ACCESS_TTL), $session['id']]);
            return self::pair($access, $refresh);
        });
    }

    /** @return array{session:int,device:int,user:array} */
    public function require(?string $header, int $now): array
    {
        $parts = preg_split('/\s+/', trim((string) $header));
        if (count($parts) !== 2 || strcasecmp($parts[0], 'Bearer') !== 0 || !preg_match(self::TOKEN, $parts[1])) {
            throw new ApiError(401, 'invalid_session');
        }
        $row = $this->db->one(
            "SELECT s.id AS session_id, d.id AS device_id, u.id, u.login, u.status, u.premium_until, u.max_devices
             FROM sessions s JOIN devices d ON d.id = s.device_id JOIN users u ON u.id = d.user_id
             WHERE s.access_hash = ? AND s.expires_at > ? AND s.revoked = 0 AND d.revoked = 0", [$this->digest($parts[1]), $now]);
        if ($row === null) {
            throw new ApiError(401, 'invalid_session');
        }
        if ($row['status'] !== 'active') {
            throw new ApiError(403, 'account_suspended');
        }
        return ['session' => (int) $row['session_id'], 'device' => (int) $row['device_id'], 'user' => $row];
    }

    public function logout(array $context): array
    {
        $this->db->run('UPDATE sessions SET revoked = 1 WHERE id = ?', [$context['session']]);
        return ['revoked' => true];
    }

    public function account(array $context, int $now): array
    {
        $user = $context['user'];
        $devices = $this->db->all('SELECT identifier, name, created_at, last_seen FROM devices WHERE user_id = ? AND revoked = 0 ORDER BY created_at', [$user['id']]);
        return [
            'name' => $user['login'],
            'premium' => (int) $user['premium_until'] > $now,
            'premium_until' => (int) $user['premium_until'],
            'max_devices' => (int) $user['max_devices'],
            'devices' => $devices,
        ];
    }

    private static function pair(string $access, string $refresh): array
    {
        return ['access_token' => $access, 'refresh_token' => $refresh, 'expires_in' => self::ACCESS_TTL, 'token_type' => 'Bearer'];
    }
}
