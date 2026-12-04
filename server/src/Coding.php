<?php
declare(strict_types=1);

namespace OBDeep;

/**
 * Coding catalogue. Only premium accounts on a registered device can read it, one module at a time,
 * with daily quotas. Module contents are stored encrypted and travel inside signed, encrypted envelopes.
 * ECU write commands never leave the server.
 */
final class Coding
{
    private const PAGE = 150;
    /** Fields that stay on the server. */
    private const PRIVATE_FIELDS = ['source', 'source_repo', 'source_file', 'module_ref', 'command_write', 'cafd_id'];

    public function __construct(private readonly Db $db, private readonly Crypto $crypto, private readonly Guard $guard, private readonly array $limits)
    {
    }

    public function enabled(): bool
    {
        return $this->db->value('SELECT 1 FROM modules LIMIT 1') !== null;
    }

    public function keys(): array
    {
        return $this->crypto->publicKeys();
    }

    private function requirePremium(array $context, int $now): void
    {
        if ((int) $context['user']['premium_until'] <= $now) {
            throw new ApiError(402, 'premium_required');
        }
    }

    /** Module list (metadata only) for a vehicle generation from the bundled catalogue. */
    public function modules(array $context, array $query, int $now): array
    {
        $this->requirePremium($context, $now);
        $userId = (int) $context['user']['id'];
        $this->guard->limit('modules:' . $userId, (int) ($this->limits['module_lists_per_hour'] ?? 60), 3600, $now);
        $generation = $query['generation'] ?? '';
        if (!is_string($generation) || !preg_match('/^[a-z0-9-]{2,80}$/', $generation)) {
            throw new ApiError(400, 'invalid_generation');
        }
        $known = $this->db->one('SELECT id, make, generic FROM generations WHERE id = ?', [$generation]);
        if ($known === null) {
            throw new ApiError(404, 'generation_not_found');
        }
        $rows = $this->db->all(
            'SELECT DISTINCT m.id, m.ecu_module, m.can_address, m.can_response, m.addressing, m.writable, m.write_blocked_reason, m.feature_count, m.categories
             FROM modules m JOIN generation_platforms gp ON gp.platform_id = m.platform_id
             WHERE gp.generation_id = ? AND m.feature_count > 0 ORDER BY m.ecu_module, m.id', [$generation]);
        return [
            'generation' => $generation,
            'modules' => array_map(static fn(array $row): array => [
                'id' => (int) $row['id'],
                'name' => $row['ecu_module'],
                'address' => $row['can_address'],
                'response' => $row['can_response'],
                'addressing' => $row['addressing'],
                'writable' => false, // mobile clients never write; see docs/SECURITY.md
                'write_blocked_reason' => $row['write_blocked_reason'],
                'features' => (int) $row['feature_count'],
                'categories' => json_decode((string) $row['categories'], true) ?: (object) [],
            ], $rows),
        ];
    }

    /** Encrypted request: {"module": int, "page": int}. */
    public function module(array $context, array $body, int $now): array
    {
        $this->requirePremium($context, $now);
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'module', $now);
        $userId = (int) $context['user']['id'];
        $this->guard->limit('module:' . $userId, (int) ($this->limits['module_requests_per_minute'] ?? 30), 60, $now);

        $moduleId = $message['module'] ?? null;
        $page = $message['page'] ?? 0;
        if (!is_int($moduleId) || !is_int($page) || $page < 0 || $page > 1000) {
            throw new ApiError(400, 'invalid_module_request');
        }
        $module = $this->db->one('SELECT id, platform_id, profile_key, ecu_module, feature_count, categories, payload FROM modules WHERE id = ?', [$moduleId]);
        if ($module === null) {
            throw new ApiError(404, 'module_not_found');
        }
        $this->meter($userId, (int) $module['id'], (int) $module['platform_id'], $now);

        $data = json_decode($this->crypto->open((string) $module['payload'], (string) $module['profile_key']), true, 64, JSON_THROW_ON_ERROR);
        $features = array_map(static function (array $feature): array {
            foreach (self::PRIVATE_FIELDS as $field) {
                unset($feature[$field]);
            }
            $feature['writable'] = false;
            return $feature;
        }, $data['features'] ?? []);
        $pages = max(1, (int) ceil(count($features) / self::PAGE));
        $reply = [
            'module' => (int) $module['id'],
            'name' => $module['ecu_module'],
            'page' => $page,
            'pages' => $pages,
            'categories' => json_decode((string) $module['categories'], true) ?: (object) [],
            'features' => array_slice($features, $page * self::PAGE, self::PAGE),
        ];
        return $this->crypto->sealResponse($reply, 'module', $peer, $stamp);
    }

    /**
     * Daily metering against bulk copying. A module already opened today is always allowed again.
     * A new module counts against modules_per_day and platforms_per_day; requests refused by the quota
     * are counted too, and too many refusals suspend the account with a high-severity alert.
     */
    private function meter(int $userId, int $moduleId, int $platformId, int $now): void
    {
        $day = (int) gmdate('Ymd', $now);
        if ($this->db->value('SELECT 1 FROM module_access WHERE user_id = ? AND day = ? AND module_id = ?', [$userId, $day, $moduleId]) !== null) {
            return;
        }
        $modules = 1 + (int) $this->db->value('SELECT COUNT(*) FROM module_access WHERE user_id = ? AND day = ?', [$userId, $day]);
        $knownPlatform = $this->db->value('SELECT 1 FROM module_access WHERE user_id = ? AND day = ? AND platform_id = ? LIMIT 1', [$userId, $day, $platformId]) !== null;
        $platforms = ($knownPlatform ? 0 : 1) + (int) $this->db->value('SELECT COUNT(DISTINCT platform_id) FROM module_access WHERE user_id = ? AND day = ?', [$userId, $day]);
        if ($modules > (int) ($this->limits['modules_per_day'] ?? 60) || $platforms > (int) ($this->limits['platforms_per_day'] ?? 4)) {
            $refused = $this->db->increment('refused:' . $userId, intdiv($now, 86400));
            if ($refused > (int) ($this->limits['refusals_before_suspend'] ?? 25)) {
                $this->db->run("UPDATE users SET status = 'suspended' WHERE id = ?", [$userId]);
                $this->db->run('UPDATE sessions SET revoked = 1 WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)', [$userId]);
                $this->guard->event('high', 'scraping_suspended', $userId, "$refused refused module requests today");
                throw new ApiError(403, 'account_suspended');
            }
            if ($refused === 1) {
                $this->guard->event('medium', 'quota_exceeded', $userId, "$platforms platforms, $modules modules today");
            }
            throw new ApiError(429, 'daily_quota', 86400 - $now % 86400);
        }
        $this->db->run('INSERT INTO module_access (user_id, day, module_id, platform_id, at) VALUES (?, ?, ?, ?, ?)', [$userId, $day, $moduleId, $platformId, $now]);
    }
}
