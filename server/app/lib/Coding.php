<?php
declare(strict_types=1);

namespace OBDeep;

/**
 * Coding catalogue and write flow. Premium accounts on a registered device read modules (quota-limited) and,
 * for a chosen feature, get a computed UDS write: the server derives the WriteDataByIdentifier (0x2E) command
 * from the feature's read command and the bytes the app read from the ECU, stores an encrypted before/after
 * backup, and returns it inside a signed, encrypted envelope. The app writes it to the ECU and reports the
 * re-read for verification. Safety-critical modules (airbag, ABS/ESP, steering) stay read-only.
 */
final class Coding
{
    private const PAGE = 150;
    private const SEARCH_LIMIT = 60;
    /** Fields the catalogue keeps on the server (provenance only; the write is derived, not taken from here). */
    private const PRIVATE_FIELDS = ['source', 'source_repo', 'source_file', 'module_ref', 'command_write', 'cafd_id'];
    private const WRITE_TTL = 120;
    private const SAFETY = '/AIRBAG|SRS|_03|ABS|ESP|ESC|BRAKE|FREN|STEER|DIREKSIYON|\bEPS\b|\bSAS\b|RESTRAINT|ACSM/i';

    public function __construct(private readonly Db $db, private readonly Crypto $crypto, private readonly Guard $guard, private readonly array $limits)
    {
    }

    public function enabled(): bool
    {
        return $this->switchedOn() && $this->db->value('SELECT 1 FROM modules LIMIT 1') !== null;
    }

    /** Panel > Uygulama ayarları > Kodlama: the admin can pause coding without maintenance mode. */
    private function switchedOn(): bool
    {
        return (new Settings($this->db))->get('coding_enabled', '1') !== '0';
    }

    /** When off (the default), a write is allowed only for a feature verified for, or part-matched to, the car's module. */
    private function allowUnverified(): bool
    {
        return (new Settings($this->db))->bool('allow_unverified_writes');
    }

    public function keys(): array
    {
        return $this->crypto->publicKeys();
    }

    private function requirePremium(array $context, int $now): void
    {
        if (!$this->switchedOn()) {
            throw new ApiError(503, 'coding_disabled');
        }
        if ((int) $context['user']['premium_until'] <= $now) {
            throw new ApiError(402, 'premium_required');
        }
    }

    /**
     * Module list (metadata only) for a vehicle generation. Encrypted both ways like module():
     * request {"generation": string}, stage "modules". The plain GET is gone (410) so a proxy sees nothing.
     */
    public function modules(array $context, array $body, int $now): array
    {
        $this->requirePremium($context, $now);
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'modules', $now);
        $userId = (int) $context['user']['id'];
        $this->guard->limit('modules:' . $userId, (int) ($this->limits['module_lists_per_hour'] ?? 60), 3600, $now);
        $generation = $message['generation'] ?? '';
        if (!is_string($generation) || !preg_match('/^[a-z0-9-]{2,80}$/', $generation)) {
            throw new ApiError(400, 'invalid_generation');
        }
        $known = $this->db->one('SELECT id, make, generic FROM generations WHERE id = ?', [$generation]);
        if ($known === null) {
            throw new ApiError(404, 'generation_not_found');
        }
        $rows = $this->db->all(
            'SELECT DISTINCT m.id, m.ecu_module, m.can_address, m.can_response, m.addressing, m.writable, m.write_blocked_reason, m.login_code, m.feature_count, m.categories, p.make
             FROM modules m JOIN generation_platforms gp ON gp.platform_id = m.platform_id JOIN platforms p ON p.id = m.platform_id
             WHERE gp.generation_id = ? AND m.feature_count > 0 ORDER BY m.ecu_module, m.id', [$generation]);
        // A generation spans several platforms that often carry the same ECU: show it once, the richest variant.
        $unique = [];
        foreach ($rows as $row) {
            $key = strtolower((string) $row['ecu_module']) . '|' . strtoupper((string) $row['can_address']) . '|' . strtoupper((string) $row['can_response']);
            if (!isset($unique[$key]) || (int) $row['feature_count'] > (int) $unique[$key]['feature_count']) {
                $unique[$key] = $row;
            }
        }
        $reply = [
            'generation' => $generation,
            'modules' => array_values(array_map(static fn(array $row): array => [
                'id' => (int) $row['id'],
                'name' => $row['ecu_module'],
                'address' => $row['can_address'],
                'response' => $row['can_response'],
                'addressing' => $row['addressing'],
                // Whether the app may attempt a write at all; safety-critical ECUs stay read-only.
                'writable' => !preg_match(self::SAFETY, (string) $row['ecu_module']),
                'write_blocked_reason' => $row['write_blocked_reason'],
                'login' => self::loginCode($row),
                'features' => (int) $row['feature_count'],
                'categories' => json_decode((string) $row['categories'], true) ?: (object) [],
            ], $unique)),
        ];
        return $this->crypto->sealResponse($reply, 'modules', $peer, $stamp);
    }

    private static function identity(mixed $value, string $pattern): ?string
    {
        if (!is_string($value)) {
            return null;
        }
        $value = strtoupper(preg_replace('/[^A-Za-z0-9_]/', '', $value));
        return preg_match($pattern, $value) ? $value : null;
    }

    /**
     * How a feature fits the module in the car. Null: its part list leaves this part out (not shown).
     * Datasets compare by family (EV_BCMCONTI vs EV_BCMMQB), ignoring version suffixes.
     */
    public static function fit(array $feature, ?string $part, ?string $dataset): ?string
    {
        $parts = array_map(static fn($p): string => strtoupper((string) $p), (array) ($feature['ecu_part'] ?? []));
        $excluded = array_map(static fn($p): string => strtoupper((string) $p), (array) ($feature['ecu_part_exclude'] ?? []));
        if ($part !== null) {
            if (in_array($part, $excluded, true)) {
                return null;
            }
            if ($parts !== []) {
                return in_array($part, $parts, true) ? 'match' : null;
            }
        }
        if ($dataset !== null && preg_match('/\bEV_([A-Z0-9]+)/', strtoupper((string) ($feature['source'] ?? '') . ' ' . ($feature['source_file'] ?? '')), $m)) {
            $family = static fn(string $name): string => preg_replace('/^EV_|_?\d+$/', '', $name);
            if ($family('EV_' . $m[1]) !== $family($dataset)) {
                return 'other';
            }
        }
        return !empty($feature['verified']) ? 'verified' : 'unknown';
    }

    /**
     * VAG login code the app offers before a write (UDS 0x27 level 3, key = seed + code). The panel can set one per
     * module; otherwise the codes published for MQB: 31347 for central electrics, 20103 for most other modules.
     * Null for other makes (no login step) and for safety-critical modules (never written).
     */
    public static function loginCode(array $row): ?string
    {
        $set = trim((string) ($row['login_code'] ?? ''));
        if ($set !== '') {
            return $set;
        }
        if (strtoupper((string) ($row['make'] ?? '')) !== 'VAG' || preg_match(self::SAFETY, (string) ($row['ecu_module'] ?? ''))) {
            return null;
        }
        return preg_match('/CENT|BCM|BORDNETZ|BODY|ZENTRAL/i', (string) $row['ecu_module']) ? '31347' : '20103';
    }

    /**
     * Encrypted request: {"module": int, "page": int, "part"?: string, "dataset"?: string}. With the module's part
     * number (22 F187) and ASAM dataset (22 F19E) read from the car, each feature gets a "fit":
     * match (its ecu_part list names this part), verified, unknown, or other (from another module dataset:
     * read-only). Features whose part list leaves this part out are not sent. Matches come first.
     */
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
        $part = self::identity($message['part'] ?? null, '/^[A-Z0-9]{6,20}$/');
        $dataset = self::identity($message['dataset'] ?? null, '/^[A-Z0-9_]{3,40}$/');
        $module = $this->db->one('SELECT id, platform_id, profile_key, ecu_module, feature_count, categories, payload FROM modules WHERE id = ?', [$moduleId]);
        if ($module === null) {
            throw new ApiError(404, 'module_not_found');
        }
        $this->meter($userId, (int) $module['id'], (int) $module['platform_id'], $now);

        $data = json_decode($this->crypto->open((string) $module['payload'], (string) $module['profile_key']), true, 64, JSON_THROW_ON_ERROR);
        $safety = (bool) preg_match(self::SAFETY, (string) $module['ecu_module']);
        $allowUnverified = $this->allowUnverified();
        $features = [];
        foreach ($data['features'] ?? [] as $feature) {
            $fit = self::fit($feature, $part, $dataset);
            if ($fit === null) {
                continue; // written for other part numbers
            }
            foreach (self::PRIVATE_FIELDS as $field) {
                unset($feature[$field]);
            }
            unset($feature['ecu_part'], $feature['ecu_part_exclude']);
            // The app may attempt a write only for a feature confirmed for this module variant (part-matched or
            // verified), unless the panel opens unverified writes. Never for safety-critical modules, another
            // dataset's feature, or a non-writable kind. Where the car's ECU needs dealer/SFD authorisation it
            // simply refuses the write; that is reported.
            $feature['writable'] = !$safety && $fit !== 'other' && ($allowUnverified || $fit === 'match' || $fit === 'verified')
                && in_array($feature['value_kind'] ?? '', ['enum', 'hex', 'hex_toggle', 'bit'], true)
                && is_array($feature['conditions'][0] ?? null);
            $feature['fit'] = $fit;
            $features[] = $feature;
        }
        $rank = ['match' => 0, 'verified' => 1, 'unknown' => 2, 'other' => 3];
        $order = array_keys($features);
        usort($order, static fn(int $a, int $b): int => [$rank[$features[$a]['fit']], $a] <=> [$rank[$features[$b]['fit']], $b]);
        $features = array_map(static fn(int $i): array => $features[$i], $order);
        $pages = max(1, (int) ceil(count($features) / self::PAGE));
        $reply = [
            'module' => (int) $module['id'],
            'name' => $module['ecu_module'],
            'page' => $page,
            'pages' => $pages,
            'categories' => json_decode((string) $module['categories'], true) ?: (object) [],
            'features' => array_slice($features, $page * self::PAGE, self::PAGE),
            'matched' => count(array_filter($features, static fn(array $f): bool => $f['fit'] === 'match')),
        ];
        return $this->crypto->sealResponse($reply, 'module', $peer, $stamp);
    }

    /**
     * Search features across every module of a generation, without opening a module. Encrypted request
     * {"generation": string, "query": string}, stage "search". Returns matches {module, feature} where the feature
     * label (or its category) contains the query, matched Turkish-insensitively (case + diacritics folded). Each
     * result carries a module stub and the feature in the same shape as module(), so the app can open the write
     * sheet directly. Fit is DB-based here (no per-module identity); the real match/verified gate runs at prepare.
     */
    public function search(array $context, array $body, int $now): array
    {
        $this->requirePremium($context, $now);
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'search', $now);
        $userId = (int) $context['user']['id'];
        $this->guard->limit('search:' . $userId, (int) ($this->limits['module_requests_per_minute'] ?? 30), 60, $now);
        $generation = $message['generation'] ?? '';
        if (!is_string($generation) || !preg_match('/^[a-z0-9-]{2,80}$/', $generation)) {
            throw new ApiError(400, 'invalid_generation');
        }
        $needle = self::fold((string) ($message['query'] ?? ''));
        if (mb_strlen($needle) < 2) {
            return $this->crypto->sealResponse(['results' => []], 'search', $peer, $stamp);
        }
        if ($this->db->one('SELECT id FROM generations WHERE id = ?', [$generation]) === null) {
            throw new ApiError(404, 'generation_not_found');
        }
        $rows = $this->db->all(
            'SELECT DISTINCT m.id, m.ecu_module, m.can_address, m.can_response, m.login_code, m.feature_count, m.categories, m.profile_key, m.payload, p.make
             FROM modules m JOIN generation_platforms gp ON gp.platform_id = m.platform_id JOIN platforms p ON p.id = m.platform_id
             WHERE gp.generation_id = ? AND m.feature_count > 0 ORDER BY m.ecu_module, m.id', [$generation]);
        $unique = [];
        foreach ($rows as $row) {
            $key = strtolower((string) $row['ecu_module']) . '|' . strtoupper((string) $row['can_address']) . '|' . strtoupper((string) $row['can_response']);
            if (!isset($unique[$key]) || (int) $row['feature_count'] > (int) $unique[$key]['feature_count']) {
                $unique[$key] = $row;
            }
        }
        $allowUnverified = $this->allowUnverified();
        $rank = ['match' => 0, 'verified' => 1, 'unknown' => 2, 'other' => 3];
        $results = [];
        foreach ($unique as $row) {
            if (count($results) >= self::SEARCH_LIMIT) break;
            $safety = (bool) preg_match(self::SAFETY, (string) $row['ecu_module']);
            $categories = json_decode((string) $row['categories'], true) ?: [];
            try {
                $data = json_decode($this->crypto->open((string) $row['payload'], (string) $row['profile_key']), true, 64, JSON_THROW_ON_ERROR);
            } catch (\Throwable) {
                continue;
            }
            $moduleStub = [
                'id' => (int) $row['id'], 'name' => $row['ecu_module'], 'address' => $row['can_address'],
                'response' => $row['can_response'], 'writable' => !$safety, 'login' => self::loginCode($row),
                'features' => (int) $row['feature_count'], 'categories' => $categories ?: (object) [],
            ];
            foreach ($data['features'] ?? [] as $feature) {
                if (count($results) >= self::SEARCH_LIMIT) break;
                $fit = self::fit($feature, null, null);
                if ($fit === null) {
                    continue;
                }
                $label = (string) ($feature['label'] ?? '');
                $catLabel = (string) ($categories[$feature['category'] ?? '']['label'] ?? '');
                if (!str_contains(self::fold($label), $needle) && !str_contains(self::fold($catLabel), $needle)) {
                    continue;
                }
                foreach (self::PRIVATE_FIELDS as $f) {
                    unset($feature[$f]);
                }
                unset($feature['ecu_part'], $feature['ecu_part_exclude']);
                $feature['writable'] = !$safety && $fit !== 'other' && ($allowUnverified || $fit === 'match' || $fit === 'verified')
                    && in_array($feature['value_kind'] ?? '', ['enum', 'hex', 'hex_toggle', 'bit'], true) && is_array($feature['conditions'][0] ?? null);
                $feature['fit'] = $fit;
                $results[] = ['module' => $moduleStub, 'feature' => $feature, '_r' => $rank[$fit] ?? 9, '_l' => self::fold($label)];
            }
        }
        usort($results, static fn(array $a, array $b): int => [$a['_r'], $a['_l']] <=> [$b['_r'], $b['_l']]);
        $results = array_map(static function (array $r): array {
            unset($r['_r'], $r['_l']);
            return $r;
        }, $results);
        return $this->crypto->sealResponse(['results' => $results], 'search', $peer, $stamp);
    }

    /** Fold text for Turkish-insensitive search: lower-case and strip the common diacritics. */
    private static function fold(string $s): string
    {
        $s = mb_strtolower(trim($s), 'UTF-8');
        return strtr($s, ['ş' => 's', 'ğ' => 'g', 'ü' => 'u', 'ö' => 'o', 'ç' => 'c', 'ı' => 'i', 'â' => 'a', 'î' => 'i', 'û' => 'u', "i̇" => 'i']);
    }

    // MARK: write flow

    /**
     * Prepare a write. Encrypted request:
     *   {module:int, feature:string, value:"HH"(hex target), current:"HH.."(data block the app read via 22),
     *    vin:"...", speed:int, rpm:int, millivolts:int}
     * Returns an encrypted, signed envelope: {operation, did, command, expected, label}. The app sends `command`
     * to the ECU, re-reads with `22 did`, and calls /result with the observed data.
     */
    public function prepare(array $context, array $body, int $now): array
    {
        $this->requirePremium($context, $now);
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'prepare', $now);
        $feature = $this->locateFeature($message);
        $condition = $feature['conditions'][0];
        // Block writes the car's own module variant does not confirm (unknown/other/excluded fit), unless the panel
        // opens unverified writes. The app sends the part number (22 F187) and ASAM dataset (22 F19E) it read.
        $part = self::identity($message['part'] ?? null, '/^[A-Z0-9]{6,20}$/');
        $dataset = self::identity($message['dataset'] ?? null, '/^[A-Z0-9_]{3,40}$/');
        if (!$this->allowUnverified() && !in_array(self::fit($feature, $part, $dataset), ['match', 'verified'], true)) {
            throw new ApiError(409, 'unverified_profile');
        }
        $this->checkPreconditions($message);

        $value = self::hexBytes($message['value'] ?? null, 1, 32);
        $current = self::hexBytes($message['current'] ?? null, 1, 512);
        if ($value === null || $current === null || !$this->allowedValue($condition, $message['value'])) {
            throw new ApiError(400, 'invalid_coding_value');
        }
        $patched = $this->patch($current, $condition, $value);
        if ($patched === $current) {
            throw new ApiError(409, 'unchanged');
        }
        return $this->allocate($context, $peer, $stamp, (int) $message['module'], (string) ($message['vin'] ?? ''), $feature, $current, $patched, false, $now);
    }

    /** Re-apply the original bytes of a verified operation. Request: {operation, vin, speed, rpm, millivolts}. */
    public function restore(array $context, array $body, int $now): array
    {
        $this->requirePremium($context, $now);
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'restore', $now);
        $this->checkPreconditions($message);
        $source = $message['operation'] ?? '';
        $row = is_string($source) ? $this->db->one(
            "SELECT o.* FROM coding_operations o WHERE o.id = ? AND o.user_id = ? AND o.state = 'verified'",
            [$source, (int) $context['user']['id']]) : null;
        if ($row === null) {
            throw new ApiError(404, 'backup_not_found');
        }
        $backup = $this->backup($source);
        $feature = $this->locateFeature(['module' => (int) $row['module_id'], 'feature' => $row['feature_id']]);
        $current = self::hexBytes($message['current'] ?? null, 1, 512);
        if ($current === null || bin2hex($current) !== $backup['target']) {
            throw new ApiError(409, 'restore_value_changed');
        }
        return $this->allocate($context, $peer, $stamp, (int) $row['module_id'], (string) ($message['vin'] ?? ''), $feature, $current, hex2bin($backup['original']), true, $now);
    }

    /** Verify the write. Request: {operation, observed:"HH.."}. Compares the re-read with the expected bytes. */
    public function result(array $context, array $body, int $now): array
    {
        [$peer, $stamp, $message] = $this->crypto->openRequest($body, 'result', $now);
        $source = $message['operation'] ?? '';
        $observed = self::hexBytes($message['observed'] ?? null, 1, 512);
        $row = is_string($source) ? $this->db->one(
            'SELECT * FROM coding_operations WHERE id = ? AND user_id = ?', [$source, (int) $context['user']['id']]) : null;
        if ($row === null || !hash_equals($row['client_key'], $peer)) {
            throw new ApiError(404, 'operation_not_found');
        }
        if ($row['state'] !== 'prepared' || $now > (int) $row['expires_at'] + 90) {
            throw new ApiError(409, 'operation_expired');
        }
        $state = 'failed';
        if ($observed !== null && hash_equals($row['expected_hash'], hash('sha256', $observed, true))) {
            $state = 'verified';
        } elseif ($observed === null && ($message['result'] ?? '') === 'unknown') {
            $state = 'unknown';
        }
        $this->db->run('UPDATE coding_operations SET state = ? WHERE id = ?', [$state, $source]);
        $this->guard->event($state === 'verified' ? 'low' : 'medium', 'coding_write_' . $state, (int) $context['user']['id'], $row['feature_id']);
        return $this->crypto->sealResponse(['operation' => $source, 'state' => $state], 'result', $peer, $stamp);
    }

    /** Store the backup and return the signed, encrypted write envelope. */
    private function allocate(array $context, string $peer, string $stamp, int $moduleId, string $vin, array $feature, string $original, string $patched, bool $isRestore, int $now): array
    {
        $condition = $feature['conditions'][0];
        $did = strtoupper(preg_replace('/[^0-9A-Fa-f]/', '', (string) $condition['did']));
        if (strlen($did) !== 4) {
            throw new ApiError(503, 'invalid_feature_definition');
        }
        $operation = self::uuid($stamp);
        $command = '2E ' . substr($did, 0, 2) . ' ' . substr($did, 2, 2) . ' ' . strtoupper(wordwrap(bin2hex($patched), 2, ' ', true));
        $stage = $isRestore ? 'restore' : 'prepare';
        $inserted = $this->db->run(
            "INSERT INTO coding_operations (id, session_id, user_id, module_id, feature_id, vehicle_hash, client_key, expected_hash, created_at, expires_at, state, is_restore)
             SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'prepared', ? WHERE NOT EXISTS (SELECT 1 FROM coding_operations WHERE id = ?)",
            [$operation, (int) $context['session'], (int) $context['user']['id'], $moduleId, (string) $feature['id'],
             $this->vehicleHash($vin), $peer, hash('sha256', $patched, true), $now, $now + self::WRITE_TTL, $isRestore ? 1 : 0, $operation]);
        if ($inserted->rowCount() !== 1) {
            throw new ApiError(409, 'request_already_used');
        }
        $snapshot = json_encode(['original' => bin2hex($original), 'target' => bin2hex($patched)], JSON_THROW_ON_ERROR);
        $this->db->run('INSERT INTO coding_backups (operation_id, encrypted_snapshot) VALUES (?, ?)',
            [$operation, $this->crypto->seal($snapshot, 'operation:' . $operation)]);
        $this->guard->event('low', $isRestore ? 'coding_restore_prepared' : 'coding_write_prepared', (int) $context['user']['id'], (string) $feature['id']);
        return $this->crypto->sealResponse([
            'operation' => $operation,
            'did' => $did,
            'command' => $command,
            'expected' => strtoupper(bin2hex($patched)),
            'read' => strtoupper(str_replace(' ', '', (string) $condition['command_read'])),
            'label' => (string) ($feature['label'] ?? ''),
            'expires_in' => self::WRITE_TTL,
            'restore' => $isRestore,
        ], $stage, $peer, $stamp);
    }

    private function locateFeature(array $message): array
    {
        $moduleId = $message['module'] ?? null;
        $featureId = $message['feature'] ?? null;
        if (!is_int($moduleId) || !is_string($featureId) || strlen($featureId) > 80) {
            throw new ApiError(400, 'invalid_module_request');
        }
        $module = $this->db->one('SELECT ecu_module, profile_key, payload FROM modules WHERE id = ?', [$moduleId]);
        if ($module === null) {
            throw new ApiError(404, 'module_not_found');
        }
        if (preg_match(self::SAFETY, (string) $module['ecu_module'])) {
            throw new ApiError(403, 'safety_critical_module');
        }
        $data = json_decode($this->crypto->open((string) $module['payload'], (string) $module['profile_key']), true, 64, JSON_THROW_ON_ERROR);
        foreach ($data['features'] ?? [] as $feature) {
            if (($feature['id'] ?? null) === $featureId) {
                if (!in_array($feature['value_kind'] ?? '', ['enum', 'hex', 'hex_toggle', 'bit'], true) || !is_array($feature['conditions'][0] ?? null)) {
                    throw new ApiError(409, 'feature_not_writable');
                }
                return $feature;
            }
        }
        throw new ApiError(404, 'feature_not_found');
    }

    /** Patch the data block: replace `value` bytes at byte_index, applying bit_mask for single-byte masked writes. */
    private function patch(string $current, array $condition, string $value): string
    {
        $index = (int) ($condition['byte_index'] ?? -1);
        if ($index < 0 || $index + strlen($value) > strlen($current)) {
            throw new ApiError(409, 'unexpected_ecu_length');
        }
        $bytes = $current;
        if (strlen($value) === 1 && isset($condition['bit_mask'])) {
            $mask = hexdec((string) $condition['bit_mask']) & 0xFF;
            $bytes[$index] = chr((ord($current[$index]) & ~$mask) | (ord($value) & $mask));
        } else {
            for ($i = 0; $i < strlen($value); $i++) {
                $bytes[$index + $i] = $value[$i];
            }
        }
        return $bytes;
    }

    private function allowedValue(array $condition, mixed $raw): bool
    {
        $value = strtoupper((string) $raw);
        $kind = $condition['value_kind'] ?? '';
        if ($kind === 'enum') {
            foreach ($condition['values'] ?? [] as $option) {
                if (strtoupper((string) ($option['value'] ?? '')) === $value) {
                    return true;
                }
            }
            return false;
        }
        $allowed = array_map('strtoupper', array_filter([$condition['value_on'] ?? null, $condition['value_off'] ?? null, '00'], 'is_string'));
        return in_array($value, $allowed, true);
    }

    private function checkPreconditions(array $message): void
    {
        $mv = $message['millivolts'] ?? null;
        if (($message['speed'] ?? null) !== 0 || ($message['rpm'] ?? null) !== 0 || !is_int($mv) || $mv < 11500 || $mv > 15500) {
            throw new ApiError(409, 'preconditions_failed');
        }
    }

    private function vehicleHash(string $vin): string
    {
        return hash('sha256', 'obdeep/vin/' . strtoupper($vin), true);
    }

    private function backup(string $operation): array
    {
        $row = $this->db->one('SELECT encrypted_snapshot FROM coding_backups WHERE operation_id = ?', [$operation]);
        if ($row === null) {
            throw new ApiError(404, 'backup_not_found');
        }
        return json_decode($this->crypto->open((string) $row['encrypted_snapshot'], 'operation:' . $operation), true, 8, JSON_THROW_ON_ERROR);
    }

    private static function hexBytes(mixed $value, int $min, int $max): ?string
    {
        if (!is_string($value)) {
            return null;
        }
        $clean = strtoupper(preg_replace('/\s+/', '', $value));
        if (!preg_match('/^(?:[0-9A-F]{2})+$/', $clean) || strlen($clean) / 2 < $min || strlen($clean) / 2 > $max) {
            return null;
        }
        return hex2bin($clean);
    }

    private static function uuid(string $stamp): string
    {
        $b = str_pad(substr($stamp, 0, 16), 16, "\0");
        $b[6] = chr((ord($b[6]) & 0x0F) | 0x40);
        $b[8] = chr((ord($b[8]) & 0x3F) | 0x80);
        return vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split(bin2hex($b), 4));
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
