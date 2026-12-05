<?php
/**
 * Kontrol botunun OBDeep'e özel işleri (ajan, imzayı doğruladıktan ve uygulamayı yükledikten sonra çağırır).
 * Değiştiren işlemler panelin kendi eylemlerinden geçer: aynı kurallar, aynı günlük kaydı, aynı bildirimler.
 */
if (!defined('ROOT')) { http_response_code(404); exit; }

function hubBotAdmin(): array {
    static $admin = null;
    if ($admin) return $admin;
    $admin = q("SELECT * FROM admins WHERE role='admin' AND status='active' ORDER BY id LIMIT 1")->fetch();
    if (!$admin) throw new RuntimeException('Panelde aktif yönetici hesabı yok.');
    return $admin;
}

function hubPanel(string $action, array $params = []): string {
    foreach (['core', 'ui', 'actions'] as $file) require_once ROOT . '/app/panel/' . $file . '.php';
    $admin = hubBotAdmin();
    $GLOBALS['HUB_BOT_CALL'] = true;
    $GLOBALS['NB_ADMIN'] = $admin;
    $_POST = $params + ['action' => $action];
    $result = panelAction($admin);
    return is_array($result) ? (string)($result['message'] ?? 'Tamam.') : (string)$result;
}

function hubCount(string $sql, array $args = []): int {
    try { return (int)q($sql, $args)->fetchColumn(); } catch (Throwable $e) { return 0; }
}

function hubUserCard(array $u): array {
    $premium = obIsPremium($u);
    return [
        'id' => (int)$u['id'],
        'name' => (string)$u['login'],
        'email' => (string)($u['note'] ?? ''),
        'status' => $u['status'] === 'active' ? 'active' : 'banned',
        'reason' => (string)($u['ban_reason'] ?? ''),
        'premium' => $premium,
        'premium_until' => $premium ? date('Y-m-d H:i:s', (int)$u['premium_until']) : null,
        'app_version' => '',
        'last_login' => isset($u['last_seen']) && $u['last_seen'] ? date('Y-m-d H:i:s', (int)$u['last_seen']) : null,
        'created' => date('Y-m-d H:i:s', (int)$u['created_at']),
    ];
}

function hubAppOp(string $op, array $p): array {
    $now = time();
    switch ($op) {
        case 'status': {
            $dbSize = 0;
            try { $dbSize = (int)q('SELECT COALESCE(SUM(data_length+index_length),0) FROM information_schema.tables WHERE table_schema=DATABASE()')->fetchColumn(); } catch (Throwable $e) {}
            return [
                'project' => 'obdeep',
                'name' => 'OBDeep',
                'version' => boxVersion(),
                'schema' => (int)site('schema_version', '0'),
                'php' => PHP_VERSION,
                'db_mb' => round($dbSize / 1048576, 1),
                'disk_free_gb' => ($free = @disk_free_space(ROOT)) ? round($free / 1073741824, 1) : null,
                'users' => hubCount('SELECT COUNT(*) FROM users'),
                'new_24h' => hubCount('SELECT COUNT(*) FROM users WHERE created_at>?', [$now - 86400]),
                'active_24h' => hubCount('SELECT COUNT(DISTINCT user_id) FROM devices WHERE last_seen>?', [$now - 86400]),
                'premium' => hubCount('SELECT COUNT(*) FROM users WHERE premium_until>?', [$now]),
                'modules_24h' => hubCount('SELECT COUNT(*) FROM module_access WHERE at>?', [$now - 86400]),
                'writes_24h' => hubCount('SELECT COUNT(*) FROM coding_operations WHERE created_at>?', [$now - 86400]),
                'open_errors' => hubCount("SELECT COUNT(*) FROM error_groups WHERE status='open'"),
                'maintenance' => ['on' => configBool('maintenance_mode'), 'message' => (string)configValue('maintenance_message', '')],
                'last_cron' => site('cron_last_run') ?: null,
                'labels' => ['users' => 'Kullanıcı', 'active_24h' => 'Bugün bağlanan', 'premium' => 'Premium', 'modules_24h' => 'Açılan modül', 'writes_24h' => 'ECU yazması'],
            ];
        }
        case 'stats': {
            $days = max(2, min(30, (int)($p['days'] ?? 7)));
            $start = strtotime('-' . ($days - 1) . ' days', strtotime('today'));
            $count = function (string $sql) use ($start): array {
                $map = [];
                foreach (q($sql, [$start])->fetchAll(PDO::FETCH_COLUMN) as $t) { $d = date('Y-m-d', (int)$t); $map[$d] = ($map[$d] ?? 0) + 1; }
                return $map;
            };
            $new = $count('SELECT created_at FROM users WHERE created_at>=?');
            $opens = $count('SELECT at FROM module_access WHERE at>=?');
            $writes = $count('SELECT created_at FROM coding_operations WHERE created_at>=?');
            $labels = []; $series = ['new' => [], 'modules' => [], 'writes' => []];
            for ($i = 0; $i < $days; $i++) {
                $d = date('Y-m-d', strtotime("+$i days", $start));
                $labels[] = $d;
                $series['new'][] = (int)($new[$d] ?? 0);
                $series['modules'][] = (int)($opens[$d] ?? 0);
                $series['writes'][] = (int)($writes[$d] ?? 0);
            }
            return ['days' => $labels, 'series' => $series, 'names' => ['new' => 'Yeni kullanıcı', 'modules' => 'Açılan modül', 'writes' => 'ECU yazması'], 'top_today' => []];
        }
        case 'errors': {
            $rows = q("SELECT sig,level,message,file,line,occurrences,last_seen,status FROM error_groups WHERE status='open' ORDER BY last_seen DESC LIMIT 12")->fetchAll();
            return ['errors' => $rows, 'open' => hubCount("SELECT COUNT(*) FROM error_groups WHERE status='open'"), 'muted' => hubCount("SELECT COUNT(*) FROM error_groups WHERE status='muted'")];
        }
        case 'error_action': {
            $action = (string)($p['action'] ?? '');
            if ($action === 'resolve_all') return ['message' => hubPanel('errors_resolve_all')];
            if (!in_array($action, ['resolve', 'mute'], true)) throw new RuntimeException('Geçersiz işlem.');
            return ['message' => hubPanel('error_' . $action, ['sig' => (string)($p['sig'] ?? '')])];
        }
        case 'users': {
            $term = trim((string)($p['q'] ?? ''));
            if ($term === '') throw new RuntimeException('Aranacak bir şey yaz.');
            if (preg_match('/^#?(\d+)$/', $term, $m)) $ids = [(int)$m[1]];
            else { $like = '%' . addcslashes(mb_strtolower($term), '%_\\') . '%'; $ids = q('SELECT id FROM users WHERE login LIKE ? OR note LIKE ? ORDER BY id DESC LIMIT 8', [$like, $like])->fetchAll(PDO::FETCH_COLUMN); }
            return ['users' => array_values(array_map('hubUserCard', array_filter(array_map(fn($id) => obFindUser((int)$id), $ids))))];
        }
        case 'user': {
            $u = obFindUser((int)($p['id'] ?? 0));
            if (!$u) throw new RuntimeException('Kullanıcı bulunamadı.');
            $card = hubUserCard($u);
            $card['devices'] = (int)$u['device_count'];
            $card['modules'] = hubCount('SELECT COUNT(*) FROM module_access WHERE user_id=?', [$card['id']]);
            $card['writes'] = hubCount('SELECT COUNT(*) FROM coding_operations WHERE user_id=?', [$card['id']]);
            return ['user' => $card];
        }
        case 'user_action': {
            $id = (int)($p['id'] ?? 0);
            $reason = mb_substr(trim((string)($p['reason'] ?? '')), 0, 200);
            switch ((string)($p['action'] ?? '')) {
                case 'ban': return ['message' => hubPanel('user_ban', ['user_id' => $id, 'reason' => $reason])];
                case 'activate': return ['message' => hubPanel('user_unban', ['user_id' => $id])];
                case 'premium': return ['message' => hubPanel('premium_grant', ['user_id' => $id, 'days' => (int)($p['days'] ?? 30)])];
                case 'premium_revoke': return ['message' => hubPanel('premium_revoke', ['user_id' => $id])];
                case 'kick': return ['message' => hubPanel('user_logout_all', ['user_id' => $id])];
                case 'reset_devices': return ['message' => hubPanel('user_reset_devices', ['user_id' => $id])];
            }
            throw new RuntimeException('Bilinmeyen kullanıcı işlemi.');
        }
        case 'broadcast':
            return ['message' => 'OBDeep\'te bildirim gönderilmez; duyuru için bakım mesajını kullan.'];
        case 'maintenance': {
            $on = !empty($p['on']);
            saveConfigValue('maintenance_mode', $on);
            if (isset($p['message']) && trim((string)$p['message']) !== '') saveConfigValue('maintenance_message', mb_substr(trim((string)$p['message']), 0, 200));
            logAdmin((int)hubBotAdmin()['id'], 'maintenance_' . ($on ? 'on' : 'off'), ['via' => 'telegram']);
            watchRefresh();
            return ['message' => $on ? 'Bakım modu açıldı. Uygulama bakım mesajını gösteriyor.' : 'Bakım modu kapatıldı. OBDeep herkese açık.', 'maintenance' => ['on' => $on, 'message' => (string)configValue('maintenance_message', '')]];
        }
        case 'coding': {
            $on = !empty($p['on']);
            saveConfigValue('coding_enabled', $on);
            logAdmin((int)hubBotAdmin()['id'], 'coding_' . ($on ? 'on' : 'off'), ['via' => 'telegram']);
            watchRefresh();
            return ['message' => $on ? 'Kodlama açıldı.' : 'Kodlama durduruldu; teşhis çalışmaya devam ediyor.'];
        }
        case 'db_backup': {
            $GLOBALS['HUB_BOT_CALL'] = true;
            return ['message' => sendDatabaseBackup(!empty($p['full']))];
        }
        case 'daily': {
            $status = hubAppOp('status', []);
            $from = strtotime('yesterday'); $to = strtotime('today');
            $yesterday = [
                'new' => hubCount('SELECT COUNT(*) FROM users WHERE created_at>=? AND created_at<?', [$from, $to]),
                'modules' => hubCount('SELECT COUNT(*) FROM module_access WHERE at>=? AND at<?', [$from, $to]),
                'writes' => hubCount('SELECT COUNT(*) FROM coding_operations WHERE created_at>=? AND created_at<?', [$from, $to]),
            ];
            return ['status' => $status, 'yesterday' => $yesterday, 'names' => ['new' => 'Yeni kullanıcı', 'modules' => 'Açılan modül', 'writes' => 'ECU yazması'], 'highlight' => null];
        }
    }
    throw new RuntimeException('Bilinmeyen işlem: ' . $op);
}
