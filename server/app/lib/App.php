<?php
declare(strict_types=1);

namespace OBDeep;

/** Front controller: JSON in, JSON out, no cookies, no CORS, HTTPS only. */
final class App
{
    public const VERSION = '3.1.4';
    private const MAX_BODY = 16384;

    private ?Db $db = null;
    private ?Guard $guard = null;

    public function __construct(private readonly array $config, private readonly ?Db $shared = null)
    {
    }

    /** @return array{0:int,1:array,2:array} status, headers, body */
    public function handle(string $method, string $path, array $query, string $rawBody, array $server, ?int $now = null): array
    {
        $now ??= time();
        $started = microtime(true);
        $headers = [];
        try {
            if (empty($this->config['allow_http']) && !self::https($server, $this->config)) {
                throw new ApiError(403, 'https_required');
            }
            if (($server['HTTP_ORIGIN'] ?? '') !== '') {
                throw new ApiError(403, 'browser_requests_refused');
            }
            if ($this->shared === null && !is_array($this->config['db'] ?? null)) {
                throw new ApiError(503, 'not_installed');
            }
            $this->db = $this->shared ?? new Db($this->config['db']);
            $db = $this->db;
            $guard = new Guard($db, $this->config, self::clientIp($server, $this->config));
            $this->guard = $guard;
            $guard->sweep($now);
            $guard->limitIp('all', (int) ($this->config['limits']['requests_per_minute_per_ip'] ?? 120), 60);
            // Maintenance mode: everything but the status probe is paused; the app shows the message and retries.
            $settings = new Settings($db);
            if ($settings->bool('maintenance') && $path !== '/api/v1/status') {
                throw new ApiError(503, 'maintenance', null, ['message' => $settings->get('maintenance_message')]);
            }
            $auth = new Auth($db, $guard, (string) $this->config['keys']['pepper']);
            $coding = new Coding($db, Crypto::fromConfig($this->config['keys']), $guard, $this->config['limits'] ?? []);
            $body = $method === 'POST' ? self::json($rawBody, $server) : [];
            $bearer = $server['HTTP_AUTHORIZATION'] ?? $server['REDIRECT_HTTP_AUTHORIZATION'] ?? null;

            $result = match ("$method $path") {
                'GET /api/v1/status' => ['service' => 'obdeep', 'version' => self::VERSION, 'coding' => $coding->enabled() ? 'enabled' : 'disabled',
                    'maintenance' => $settings->bool('maintenance'), 'message' => $settings->get('maintenance_message'),
                    'registration' => $settings->bool('registration_enabled', true), 'support' => $settings->get('support_email')],
                'POST /api/v1/auth/session' => $auth->login($body, $now),
                'POST /api/v1/auth/register' => $auth->register($body, $now, $settings),
                'POST /api/v1/auth/refresh' => $auth->refresh($body, $now),
                'POST /api/v1/auth/logout' => $auth->logout($auth->require($bearer, $now)),
                'GET /api/v1/account' => $auth->account($auth->require($bearer, $now), $now),
                'GET /api/v1/coding/keys' => (static fn(array $session): array => $coding->keys())($auth->require($bearer, $now)),
                'GET /api/v1/coding/modules' => throw new ApiError(410, 'upgrade_required'),
                'POST /api/v1/coding/modules' => $coding->modules($auth->require($bearer, $now), $body, $now),
                'POST /api/v1/coding/module' => $coding->module($auth->require($bearer, $now), $body, $now),
                'POST /api/v1/coding/search' => $coding->search($auth->require($bearer, $now), $body, $now),
                'POST /api/v1/coding/prepare' => $coding->prepare($auth->require($bearer, $now), $body, $now),
                'POST /api/v1/coding/result' => $coding->result($auth->require($bearer, $now), $body, $now),
                'POST /api/v1/coding/restore' => $coding->restore($auth->require($bearer, $now), $body, $now),
                default => throw new ApiError(404, 'not_found'),
            };
            $this->log($method, $path, 200, $now, $started, '');
            return [200, $headers, $result];
        } catch (ApiError $error) {
            if ($error->retryAfter !== null) {
                $headers['Retry-After'] = (string) max(1, $error->retryAfter);
            }
            $this->log($method, $path, $error->status, $now, $started, $error->error);
            return [$error->status, $headers, ['error' => $error->error] + $error->extra];
        } catch (\Throwable $error) {
            // Never log bodies or credentials: class, file and line only.
            error_log('obdeep: ' . get_class($error) . ' at ' . basename($error->getFile()) . ':' . $error->getLine());
            $this->log($method, $path, 500, $now, $started, get_class($error));
            return [500, $headers, ['error' => 'server_error']];
        }
    }

    /**
     * Every request counts towards the 5-minute health buckets (panel > API sağlığı); errors are always logged
     * individually and successes are sampled, so the admin can see traffic without a huge table.
     */
    private function log(string $method, string $path, int $status, int $now, float $started, string $detail): void
    {
        if ($this->db === null || $this->guard === null) {
            return;
        }
        $this->metric($status, $now, $started);
        if ($status < 400 && random_int(1, 25) !== 1) {
            return;
        }
        try {
            $this->db->run('INSERT INTO api_log (at, method, path, status, ms, ip_hash, detail) VALUES (?, ?, ?, ?, ?, ?, ?)',
                [$now, substr($method, 0, 8), mb_substr($path, 0, 120), $status, (int) min(60000, (microtime(true) - $started) * 1000), $this->guard->ipHash(), mb_substr($detail, 0, 80)]);
            if (random_int(1, 50) === 1) {
                $this->db->run('DELETE FROM api_log WHERE at < ?', [$now - 7 * 86400]);
            }
        } catch (\Throwable) {
            // logging must never break a response
        }
    }

    private function metric(int $status, int $now, float $started): void
    {
        try {
            $ms = (int) round((microtime(true) - $started) * 1000);
            $bucket = date('Y-m-d H:i:00', intdiv($now, 300) * 300);
            $client = $status >= 400 && $status < 500 ? 1 : 0;
            $server = $status >= 500 ? 1 : 0;
            $changed = $this->db->run('UPDATE api_metrics SET requests = requests + 1, client_errors = client_errors + ?, server_errors = server_errors + ?,
                total_ms = total_ms + ?, max_ms = CASE WHEN max_ms < ? THEN ? ELSE max_ms END WHERE bucket = ?', [$client, $server, $ms, $ms, $ms, $bucket])->rowCount();
            if ($changed === 0) {
                $this->db->insertIgnore('api_metrics', ['bucket' => $bucket, 'requests' => 1, 'client_errors' => $client, 'server_errors' => $server, 'total_ms' => $ms, 'max_ms' => $ms]);
            }
        } catch (\Throwable) {
            // metrics must never break a response
        }
    }

    private static function json(string $raw, array $server): array
    {
        if (strlen($raw) > self::MAX_BODY) {
            throw new ApiError(413, 'body_too_large');
        }
        if (!str_starts_with(strtolower((string) ($server['CONTENT_TYPE'] ?? '')), 'application/json')) {
            throw new ApiError(415, 'json_required');
        }
        try {
            $data = json_decode($raw, true, 8, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            throw new ApiError(400, 'invalid_json');
        }
        if (!is_array($data) || array_is_list($data) && $data !== []) {
            throw new ApiError(400, 'invalid_json');
        }
        return $data;
    }

    private static function https(array $server, array $config): bool
    {
        if (($server['HTTPS'] ?? '') !== '' && strtolower((string) $server['HTTPS']) !== 'off') {
            return true;
        }
        return !empty($config['trusted_proxy']) && strtolower((string) ($server['HTTP_X_FORWARDED_PROTO'] ?? '')) === 'https';
    }

    private static function clientIp(array $server, array $config): string
    {
        $header = $config['trusted_proxy_ip_header'] ?? '';
        if (!empty($config['trusted_proxy']) && $header !== '' && filter_var($server[$header] ?? '', FILTER_VALIDATE_IP)) {
            return (string) $server[$header];
        }
        return (string) ($server['REMOTE_ADDR'] ?? '0.0.0.0');
    }

    public static function emit(int $status, array $headers, array $body): void
    {
        http_response_code($status);
        header_remove('X-Powered-By');
        $defaults = [
            'Content-Type' => 'application/json; charset=utf-8',
            'Cache-Control' => 'no-store',
            'X-Content-Type-Options' => 'nosniff',
            'X-Frame-Options' => 'DENY',
            'Referrer-Policy' => 'no-referrer',
            'Content-Security-Policy' => "default-src 'none'; frame-ancestors 'none'",
            'Strict-Transport-Security' => 'max-age=31536000; includeSubDomains',
            'Cross-Origin-Resource-Policy' => 'same-origin',
        ];
        foreach ($headers + $defaults as $name => $value) {
            header("$name: $value");
        }
        echo json_encode($body, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    }
}
