<?php
declare(strict_types=1);

namespace OBDeep;

/** Rate limits, security event log and alerts. */
final class Guard
{
    public function __construct(private readonly Db $db, private readonly array $config, private readonly string $ip)
    {
    }

    /** Fixed-window limit. Throws 429 with Retry-After once $max is exceeded within $window seconds. */
    public function limit(string $scope, int $max, int $window, ?int $now = null): void
    {
        $now ??= time();
        $bucket = intdiv($now, $window);
        if ($this->db->increment($scope, $bucket) > $max) {
            throw new ApiError(429, 'rate_limited', ($bucket + 1) * $window - $now);
        }
    }

    public function limitIp(string $action, int $max, int $window, ?int $now = null): void
    {
        $this->limit('ip:' . $action . ':' . $this->ipHash(), $max, $window, $now);
    }

    public function ipHash(): string
    {
        return substr(hash_hmac('sha256', $this->ip, (string) $this->config['keys']['pepper']), 0, 24);
    }

    public function event(string $severity, string $kind, ?int $userId = null, string $detail = ''): void
    {
        $this->db->run('INSERT INTO security_events (at, severity, kind, user_id, ip_hash, detail) VALUES (?, ?, ?, ?, ?, ?)',
            [time(), $severity, $kind, $userId, $this->ipHash(), mb_substr($detail, 0, 250)]);
        if ($severity === 'high') {
            $this->alert("[$kind] user=" . ($userId ?? '-') . ' ' . $detail);
        }
    }

    /** Optional Telegram alert for high-severity events; never blocks or fails the request. */
    private function alert(string $text): void
    {
        $token = $this->config['alerts']['telegram_token'] ?? '';
        $chat = $this->config['alerts']['telegram_chat'] ?? '';
        if ($token === '' || $chat === '' || !function_exists('curl_init')) {
            return;
        }
        $curl = curl_init('https://api.telegram.org/bot' . $token . '/sendMessage');
        curl_setopt_array($curl, [CURLOPT_POST => true, CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 3,
            CURLOPT_POSTFIELDS => ['chat_id' => $chat, 'text' => 'OBDeep: ' . mb_substr($text, 0, 300)]]);
        curl_exec($curl);
        curl_close($curl);
    }

    /** Housekeeping, run opportunistically: old counters and expired sessions. */
    public function sweep(int $now): void
    {
        if (random_int(1, 200) !== 1) {
            return;
        }
        $this->db->run('DELETE FROM rate_counts WHERE bucket < ?', [intdiv($now, 86400) - 2]);
        $this->db->run('DELETE FROM sessions WHERE refresh_until < ?', [$now - 86400]);
        $this->db->run('DELETE FROM module_access WHERE day < ?', [(int) gmdate('Ymd', $now - 90 * 86400)]);
        // Expired coding operations and their backups (no DB foreign key, so clean up here).
        $this->db->run('DELETE FROM coding_operations WHERE expires_at < ?', [$now - 7 * 86400]);
        $this->db->run('DELETE FROM coding_backups WHERE operation_id NOT IN (SELECT id FROM coding_operations)');
    }
}
