<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * OBDeep'e özgü panel yardımcıları: uygulama hesapları, premium, cihazlar, kodlama işlemleri ve
 * şifreli kodlama verisinin (ECU modülleri ve özellikleri) panelden okunup düzenlenmesi.
 * Uygulamanın konuştuğu API'nin kendisi app/lib altındaki OBDeep\App'tedir; burası yalnızca panel ve cron içindir.
 */

/** "Süresiz" premium: 2100-01-01. premium_until sütunu işaretsiz tam sayı olduğu için gerçek bir tarih tutulur. */
const OB_FOREVER = 4102444800;

/** Uygulamanın gördüğü kodlama ekranındaki kategoriler (Coding.php ve CodingAPI.swift ile aynı). */
const OB_VALUE_KINDS = ['enum' => 'Seçenekli', 'bit' => 'Bit (aç/kapa)', 'hex' => 'Onaltılık değer', 'hex_toggle' => 'Onaltılık aç/kapa', 'info' => 'Yalnızca bilgi'];

/** Güvenlik açısından kritik modüller (Coding::SAFETY ile aynı desen): panelden de yazılabilir yapılamaz. */
const OB_SAFETY = '/AIRBAG|SRS|_03|ABS|ESP|ESC|BRAKE|FREN|STEER|DIREKSIYON|\bEPS\b|\bSAS\b|RESTRAINT|ACSM/i';

function obIsSafety(string $ecuModule): bool { return (bool)preg_match(OB_SAFETY, $ecuModule); }

function obFindUser(int $id): ?array {
    if ($id <= 0) return null;
    $u = q('SELECT u.*, (SELECT MAX(d.last_seen) FROM devices d WHERE d.user_id=u.id) last_seen, (SELECT COUNT(*) FROM devices d WHERE d.user_id=u.id AND d.revoked=0) device_count FROM users u WHERE u.id=?', [$id])->fetch();
    return $u ?: null;
}

function obFindUserByLogin(string $login): ?array {
    $id = q('SELECT id FROM users WHERE login=?', [mb_strtolower(trim($login))])->fetchColumn();
    return $id ? obFindUser((int)$id) : null;
}

function obIsPremium(array $u): bool { return (int)($u['premium_until'] ?? 0) > time(); }
function obIsForever(array $u): bool { return (int)($u['premium_until'] ?? 0) >= OB_FOREVER; }

function obPremiumText(array $u): string {
    if (!obIsPremium($u)) return (int)($u['premium_until'] ?? 0) > 0 ? 'Bitti · ' . date('d.m.Y', (int)$u['premium_until']) : 'Yok';
    return obIsForever($u) ? 'Süresiz' : date('d.m.Y', (int)$u['premium_until']) . ' tarihine kadar';
}

function obUnixDate(?int $at, string $format = 'd.m.Y H:i'): string { return $at ? date($format, $at) : '—'; }
function obUnixAgo(?int $at): string { return $at ? nbAgo(date('Y-m-d H:i:s', $at)) : 'hiç'; }

/** Premium verir ya da uzatır; 0 gün = süresiz. Bitiş tarihini (unix) döner. */
function obGrantPremium(int $userId, int $days, ?int $adminId, string $action = 'grant'): int {
    $u = obFindUser($userId);
    if (!$u) throw new RuntimeException('Kullanıcı bulunamadı.');
    $until = $days === 0 ? OB_FOREVER : min(OB_FOREVER, max(time(), (int)$u['premium_until']) + $days * 86400);
    q('UPDATE users SET premium_until=? WHERE id=?', [$until, $userId]);
    q('INSERT INTO premium_log(user_id,admin_id,action,days,until_at) VALUES(?,?,?,?,?)', [$userId, $adminId, $action, $days, $until]);
    return $until;
}

function obRevokePremium(int $userId, ?int $adminId): void {
    q('UPDATE users SET premium_until=0 WHERE id=?', [$userId]);
    q("INSERT INTO premium_log(user_id,admin_id,action,days,until_at) VALUES(?,?,'revoke',0,0)", [$userId, $adminId]);
}

/** Süresi dolan premiumlar için geçmişe bir "süresi doldu" kaydı düşer (premium hesaplanır, bayrak yoktur). */
function obExpirePremiums(): int {
    $now = time();
    $since = (int)site('premium_expire_mark', (string)($now - 86400));
    $rows = q('SELECT id,premium_until FROM users WHERE premium_until>? AND premium_until<=?', [$since, $now])->fetchAll();
    foreach ($rows as $r) q("INSERT INTO premium_log(user_id,admin_id,action,days,until_at) VALUES(?,NULL,'expire',0,?)", [(int)$r['id'], (int)$r['premium_until']]);
    saveSite('premium_expire_mark', (string)$now);
    return count($rows);
}

/** Kodlama motorunun bakım temizliği (Guard::sweep'in her seferinde çalışan hali). */
function obEngineSweep(): void {
    $now = time();
    q('DELETE FROM rate_counts WHERE bucket<?', [intdiv($now, 86400) - 2]);
    q('DELETE FROM sessions WHERE refresh_until<?', [$now - 86400]);
    q('DELETE FROM module_access WHERE day<?', [(int)gmdate('Ymd', $now - 90 * 86400)]);
    q('DELETE FROM coding_operations WHERE expires_at<?', [$now - 7 * 86400]);
    q('DELETE FROM coding_backups WHERE operation_id NOT IN (SELECT id FROM coding_operations)');
    q('DELETE FROM api_log WHERE at<?', [$now - 14 * 86400]);
    q('DELETE FROM api_metrics WHERE bucket<DATE_SUB(NOW(),INTERVAL 30 DAY)');
    q('DELETE FROM security_events WHERE created_at<DATE_SUB(NOW(),INTERVAL 180 DAY)');
}

function obUserDevices(int $userId): array {
    return q('SELECT d.*, (SELECT COUNT(*) FROM sessions s WHERE s.device_id=d.id AND s.revoked=0 AND s.refresh_until>?) open_sessions FROM devices d WHERE d.user_id=? ORDER BY d.revoked ASC, d.last_seen DESC', [time(), $userId])->fetchAll();
}

/** Bir cihazı iptal eder (cihaz sınırından düşer) ve oturumlarını kapatır. */
function obRevokeDevice(int $userId, int $deviceId): bool {
    $n = q('UPDATE devices SET revoked=1 WHERE id=? AND user_id=?', [$deviceId, $userId])->rowCount();
    q('UPDATE sessions SET revoked=1 WHERE device_id=?', [$deviceId]);
    return $n > 0;
}

function obLogoutAll(int $userId): int {
    return q('UPDATE sessions SET revoked=1 WHERE revoked=0 AND device_id IN (SELECT id FROM devices WHERE user_id=?)', [$userId])->rowCount();
}

/* ---------------- Kodlama verisi ---------------- */

function obModule(int $id): ?array {
    $m = q('SELECT m.*, p.make, p.series FROM modules m JOIN platforms p ON p.id=m.platform_id WHERE m.id=?', [$id])->fetch();
    return $m ?: null;
}

/** Modülün şifreli özellik listesini açar: ['features' => [...]] */
function obModuleData(array $module): array {
    $data = json_decode(obCrypto()->open((string)$module['payload'], (string)$module['profile_key']), true, 64, JSON_THROW_ON_ERROR);
    return is_array($data) ? $data : ['features' => []];
}

/** Düzenlenen özellik listesini yeniden şifreler (içe aktarıcıyla aynı biçim). */
function obModuleSave(array $module, array $data): void {
    $list = array_values((array)($data['features'] ?? []));
    $json = json_encode(['features' => $list], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE | JSON_THROW_ON_ERROR);
    $db = obDb();
    $db->run('UPDATE modules SET payload=?, payload_sha256=?, feature_count=? WHERE id=?', [obCrypto()->seal($json, (string)$module['profile_key']), hash('sha256', $json, true), count($list), (int)$module['id']]);
}

/** Bir özelliğin yazma koşulu (uygulamanın kullandığı ilk koşul). */
function obCondition(array $feature): array { return is_array($feature['conditions'][0] ?? null) ? $feature['conditions'][0] : []; }

/** Uygulamanın bu özelliği yazmaya çalışıp çalışamayacağı (Coding::module ile aynı kural). */
function obFeatureWritable(array $module, array $feature): bool {
    return !obIsSafety((string)$module['ecu_module']) && in_array($feature['value_kind'] ?? '', ['enum', 'hex', 'hex_toggle', 'bit'], true) && obCondition($feature) !== [];
}

function obHex(string $value, int $minBytes = 1, int $maxBytes = 64): ?string {
    $clean = strtoupper(preg_replace('/[\s:]/', '', $value) ?? '');
    if ($clean === '' || !preg_match('/^([0-9A-F]{2})+$/', $clean)) return null;
    $n = strlen($clean) / 2;
    return $n >= $minBytes && $n <= $maxBytes ? $clean : null;
}

/** Kodlama işlemlerinin okunur durum adı. */
function obOperationState(string $state): array {
    return ['prepared' => ['Uygulamada bekliyor', 'info'], 'verified' => ['Yazıldı ve doğrulandı', 'good'], 'failed' => ['ECU kabul etmedi', 'bad'], 'unknown' => ['Sonuç belirsiz', 'warn']][$state] ?? [$state, 'neutral'];
}

/** Uygulama sürümü karşılaştırma. */
function boxVersionLess(string $a, string $b): bool {
    return version_compare(preg_replace('/[^0-9.]/', '', $a) ?: '0', preg_replace('/[^0-9.]/', '', $b) ?: '0', '<');
}
