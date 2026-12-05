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

    /** Severity names of the coding engine (high/medium/low) map onto the panel's (critical/warn/info). */
    private const SEVERITY = ['high' => 'critical', 'medium' => 'warn', 'low' => 'info'];

    public function event(string $severity, string $kind, ?int $userId = null, string $detail = ''): void
    {
        $level = self::SEVERITY[$severity] ?? (in_array($severity, ['critical', 'warn', 'info'], true) ? $severity : 'info');
        $message = mb_substr(self::describe($kind) . ($detail !== '' ? ' · ' . $detail : ''), 0, 500);
        $this->db->run('INSERT INTO security_events (severity, kind, message, user_id, fingerprint, created_at) VALUES (?, ?, ?, ?, ?, ?)',
            [$level, mb_substr($kind, 0, 40), $message, $userId, substr($this->ipHash(), 0, 40), date('Y-m-d H:i:s')]);
        if ($level === 'critical' && function_exists('securityAlert')) {
            try {
                \securityAlert('🚨 ' . $message . ($userId ? "\nKullanıcı #$userId" : ''));
            } catch (\Throwable) {
                // alerts never break a request
            }
        }
    }

    private static function describe(string $kind): string
    {
        return [
            'login_failed' => 'Hatalı uygulama girişi',
            'device_limit' => 'Cihaz sınırına takılan giriş',
            'device_added' => 'Hesaba yeni cihaz eklendi',
            'account_registered' => 'Uygulamadan yeni hesap oluşturuldu',
            'refresh_reuse' => 'Yenileme jetonu ikinci kez kullanıldı; oturum kapatıldı (jeton çalınmış olabilir)',
            'quota_exceeded' => 'Günlük kodlama sınırı aşıldı',
            'scraping_suspended' => 'Toplu veri çekme denemesi: hesap otomatik askıya alındı',
            'coding_write_verified' => 'ECU yazması yapıldı ve doğrulandı',
            'coding_write_failed' => 'ECU yazmayı kabul etmedi (yeniden okunan değer farklı)',
            'coding_write_unknown' => 'ECU yazmasının sonucu belirsiz',
        ][$kind] ?? $kind;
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
