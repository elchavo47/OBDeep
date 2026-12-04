<?php
declare(strict_types=1);

namespace OBDeep\Admin;

use OBDeep\Admin\View as V;
use OBDeep\Auth;

/** Panel pages (GET) and actions (POST). Every query is prepared; every output goes through V::h(). */
final class Pages
{
    private const SENSITIVE = 'Bu işlem için doğrulama kodu (authenticator) gerekli.';

    public function __construct(private readonly Panel $p)
    {
    }

    private function csrf(): string
    {
        return (string) $this->p->admin['csrf'];
    }

    private function page(string $title, string $html, string $active): string
    {
        return V::page($title, $html, $this->p->admin, $active, $this->p->flash, $this->p->base);
    }

    // MARK: gate

    public function login(): string
    {
        $form = V::form($this->p->base . '/login', $this->p->loginToken(), [],
            '<label>Kullanıcı adı<input name="login" autocomplete="username" required maxlength="60" autofocus></label>'
            . '<label>Parola<input name="password" type="password" autocomplete="current-password" required maxlength="200"></label>'
            . '<button class="primary">Devam</button>', '', 'card narrow');
        return V::page('Yönetim girişi', $form, null, '', $this->p->flash, $this->p->base);
    }

    public function verify(): string
    {
        $form = V::form($this->p->base . '/verify', $this->csrf(), [],
            '<p>Authenticator uygulamasındaki 6 haneli kodu ya da bir kurtarma kodunu gir.</p>'
            . '<label>Kod<input name="code" inputmode="numeric" autocomplete="one-time-code" required maxlength="11" autofocus></label>'
            . '<button class="primary">Doğrula</button>', '', 'card narrow');
        return V::page('İki adımlı doğrulama', $form, null, '', $this->p->flash, $this->p->base);
    }

    // MARK: routing

    public function view(string $route, array $query): string
    {
        return match ($route) {
            '' => $this->dashboard(),
            'users' => $this->users($query),
            'users/view' => $this->user((int) ($query['id'] ?? 0)),
            'events' => $this->events($query),
            'catalog' => $this->catalog(),
            'ops' => $this->ops($query),
            'update' => $this->updates(),
            'audit' => $this->auditLog(),
            'security' => $this->security(),
            'admins' => $this->admins(),
            'profile' => $this->profile(),
            default => $this->page('Bulunamadı', '<p class="empty">Sayfa yok.</p>', ''),
        };
    }

    public function action(string $route, array $post): string
    {
        return match ($route) {
            'logout' => $this->p->endSession(),
            'users/create' => $this->createUser($post),
            'users/update' => $this->updateUser($post),
            'ops/maintenance' => $this->toggleMaintenance($post),
            'update/apply' => $this->applyUpdate($post),
            'update/rollback' => $this->rollbackUpdate($post),
            'admins/create' => $this->createAdmin($post),
            'admins/update' => $this->updateAdmin($post),
            'profile/password' => $this->changePassword($post),
            'profile/recovery' => $this->newRecovery($post),
            default => $this->p->redirect(''),
        };
    }

    // MARK: dashboard

    private function dashboard(): string
    {
        $db = $this->p->db;
        $now = $this->p->now;
        $day = (int) gmdate('Ymd', $now);
        $users = (int) $db->value('SELECT COUNT(*) FROM users');
        $premium = (int) $db->value('SELECT COUNT(*) FROM users WHERE premium_until > ?', [$now]);
        $suspended = (int) $db->value("SELECT COUNT(*) FROM users WHERE status = 'suspended'");
        $devices = (int) $db->value('SELECT COUNT(*) FROM devices WHERE revoked = 0');
        $active = (int) $db->value('SELECT COUNT(DISTINCT device_id) FROM sessions WHERE revoked = 0 AND refresh_until > ? AND created_at > ?', [$now, $now - 86400 * 7]);
        $modules = (int) $db->value('SELECT COUNT(*) FROM modules');
        $features = (int) $db->value('SELECT COALESCE(SUM(feature_count), 0) FROM modules');
        $generations = (int) $db->value('SELECT COUNT(*) FROM generations');
        $opens = (int) $db->value('SELECT COUNT(*) FROM module_access WHERE day = ?', [$day]);
        $expiring = (int) $db->value('SELECT COUNT(*) FROM users WHERE premium_until > ? AND premium_until < ?', [$now, $now + 7 * 86400]);
        $bySeverity = [];
        foreach ($db->all('SELECT severity, COUNT(*) AS n FROM security_events WHERE at > ? GROUP BY severity', [$now - 86400]) as $row) {
            $bySeverity[$row['severity']] = (int) $row['n'];
        }
        $html = '<section class="stats">'
            . V::stat('Kullanıcı', V::number($users), $suspended > 0 ? "$suspended askıda" : '')
            . V::stat('Premium aktif', V::number($premium), $expiring > 0 ? "$expiring kişinin süresi 7 gün içinde bitiyor" : '')
            . V::stat('Kayıtlı cihaz', V::number($devices), V::number($active) . ' cihaz son 7 günde giriş yaptı')
            . V::stat('Bugün açılan modül', V::number($opens))
            . V::stat('Kodlama verisi', V::number($modules) . ' modül', V::number($features) . ' özellik · ' . V::number($generations) . ' araç nesli')
            . V::stat('Son 24 saat olay', V::number(array_sum($bySeverity)), ($bySeverity['high'] ?? 0) . ' yüksek · ' . ($bySeverity['medium'] ?? 0) . ' orta')
            . '</section>';
        $top = $db->all('SELECT u.id, u.login, COUNT(*) AS n, COUNT(DISTINCT a.platform_id) AS platforms FROM module_access a JOIN users u ON u.id = a.user_id
            WHERE a.day = ? GROUP BY u.id, u.login ORDER BY n DESC LIMIT 8', [$day]);
        $html .= '<section class="card"><h2>Bugün en çok modül açanlar</h2>' . V::table(['Kullanıcı', 'Modül', 'Platform'], array_map(fn(array $r): array => [
            '<a href="' . V::h($this->p->base . '/users/view?id=' . $r['id']) . '">' . V::h($r['login']) . '</a>', V::h($r['n']), V::h($r['platforms'])], $top), 'Bugün açılan modül yok') . '</section>';
        $html .= '<section class="card"><h2>Son yüksek önemli olaylar</h2>' . $this->eventTable($db->all("SELECT * FROM security_events WHERE severity = 'high' ORDER BY id DESC LIMIT 8")) . '</section>';
        return $this->page('Genel bakış', $html, '');
    }

    // MARK: users

    private function users(array $query): string
    {
        $q = trim((string) ($query['q'] ?? ''));
        $filter = (string) ($query['f'] ?? '');
        $page = max(0, (int) ($query['p'] ?? 0));
        $where = [];
        $args = [];
        if ($q !== '') {
            $where[] = "login LIKE ? ESCAPE '!'";
            $args[] = '%' . strtr(mb_substr($q, 0, 60), ['!' => '!!', '%' => '!%', '_' => '!_']) . '%';
        }
        if ($filter === 'premium') {
            $where[] = 'premium_until > ?';
            $args[] = $this->p->now;
        } elseif ($filter === 'suspended') {
            $where[] = "status = 'suspended'";
        }
        $sql = $where === [] ? '' : ' WHERE ' . implode(' AND ', $where);
        $total = (int) $this->p->db->value("SELECT COUNT(*) FROM users$sql", $args);
        $rows = $this->p->db->all("SELECT u.*, (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id AND d.revoked = 0) AS devices FROM users u$sql ORDER BY u.id DESC LIMIT 25 OFFSET " . ($page * 25), $args);
        $html = '<section class="card"><form method="get" class="inline">'
            . '<input name="q" value="' . V::h($q) . '" placeholder="Kullanıcı ara" maxlength="60">'
            . '<select name="f"><option value="">Hepsi</option><option value="premium"' . ($filter === 'premium' ? ' selected' : '') . '>Premium</option>'
            . '<option value="suspended"' . ($filter === 'suspended' ? ' selected' : '') . '>Askıda</option></select><button>Ara</button></form>';
        $html .= V::table(['Kullanıcı', 'Durum', 'Premium', 'Cihaz', 'Kayıt'], array_map(fn(array $u): array => [
            '<a href="' . V::h($this->p->base . '/users/view?id=' . $u['id']) . '">' . V::h($u['login']) . '</a>',
            $u['status'] === 'active' ? V::badge('Aktif', 'good') : V::badge('Askıda', 'bad'),
            (int) $u['premium_until'] > $this->p->now ? V::badge(V::date((int) $u['premium_until']) . ' kadar', 'accent') : V::badge('Yok', 'muted'),
            V::h($u['devices'] . ' / ' . $u['max_devices']),
            V::h(V::date((int) $u['created_at'])),
        ], $rows), 'Kullanıcı bulunamadı');
        if ($total > 25) {
            $html .= '<p class="pager">' . ($page > 0 ? '<a href="?' . V::h(http_build_query(['q' => $q, 'f' => $filter, 'p' => $page - 1])) . '">← Önceki</a> ' : '')
                . V::h(($page * 25 + 1) . '–' . min($total, ($page + 1) * 25) . ' / ' . $total)
                . (($page + 1) * 25 < $total ? ' <a href="?' . V::h(http_build_query(['q' => $q, 'f' => $filter, 'p' => $page + 1])) . '">Sonraki →</a>' : '') . '</p>';
        }
        $html .= '</section>';
        if (Panel::rank($this->p->admin['role']) >= 2) {
            $html .= '<section class="card"><h2>Yeni kullanıcı</h2>' . V::form($this->p->base . '/users/create', $this->csrf(), [],
                '<div class="grid"><label>Kullanıcı adı<input name="login" required pattern="[A-Za-z0-9_.@+-]{3,120}" maxlength="120"></label>'
                . '<label>Parola (en az 12 karakter)<input name="password" type="password" required minlength="12" maxlength="200" autocomplete="new-password"></label>'
                . '<label>Premium (gün)<input name="days" type="number" min="0" max="3650" value="30"></label>'
                . '<label>Cihaz sınırı<input name="devices" type="number" min="1" max="5" value="2"></label></div>'
                . '<label>Not<input name="note" maxlength="200"></label><button class="primary">Oluştur</button>') . '</section>';
        }
        return $this->page('Kullanıcılar', $html, 'users');
    }

    private function user(int $id): string
    {
        $db = $this->p->db;
        $u = $db->one('SELECT * FROM users WHERE id = ?', [$id]);
        if ($u === null) {
            return $this->page('Kullanıcı', '<p class="empty">Kullanıcı yok.</p>', 'users');
        }
        $now = $this->p->now;
        $canEdit = Panel::rank($this->p->admin['role']) >= 2;
        $premium = (int) $u['premium_until'] > $now;
        $html = '<section class="stats">'
            . V::stat('Durum', $u['status'] === 'active' ? 'Aktif' : 'Askıda')
            . V::stat('Premium', $premium ? V::date((int) $u['premium_until']) : 'Yok', $premium ? intdiv((int) $u['premium_until'] - $now, 86400) . ' gün kaldı' : '')
            . V::stat('Cihaz sınırı', (string) $u['max_devices'])
            . V::stat('Kayıt', V::date((int) $u['created_at']), (string) ($u['note'] ?? ''))
            . '</section>';
        $f = fn(string $do, string $body, string $confirm = '', array $extra = []): string => V::form($this->p->base . '/users/update', $this->csrf(), ['id' => $id, 'do' => $do] + $extra, $body, $confirm, 'inline');
        if ($canEdit) {
            $html .= '<section class="card"><h2>Premium</h2><div class="row">'
                . $f('premium', '<button>+30 gün</button>', '', ['days' => 30]) . $f('premium', '<button>+90 gün</button>', '', ['days' => 90])
                . $f('premium', '<button>+365 gün</button>', '', ['days' => 365])
                . ($premium ? $f('premium_off', '<button class="danger">Premium’u kaldır</button>', 'Premium kaldırılsın mı?') : '') . '</div></section>';
            $html .= '<section class="card"><h2>Hesap</h2><div class="row">'
                . $f('devices', '<select name="max">' . implode('', array_map(static fn(int $n): string => '<option' . ($n === (int) $u['max_devices'] ? ' selected' : '') . '>' . $n . '</option>', range(1, 5))) . '</select><button>Cihaz sınırını kaydet</button>')
                . ($u['status'] === 'active'
                    ? $f('suspend', '<button class="danger">Askıya al</button>', 'Hesap askıya alınsın ve tüm oturumları kapatılsın mı?')
                    : $f('activate', '<button>Aktifleştir</button>'))
                . $f('reset_devices', '<button class="danger">Tüm cihazları sıfırla</button>', 'Bütün cihazlar ve oturumlar silinsin mi?') . '</div>'
                . $f('password', '<label>Yeni parola<input name="password" type="password" minlength="12" maxlength="200" required autocomplete="new-password"></label>'
                    . '<label>Doğrulama kodu<input name="code" inputmode="numeric" maxlength="11" required autocomplete="one-time-code"></label><button>Parolayı değiştir</button>')
                . '</section>';
        }
        $devices = $db->all('SELECT * FROM devices WHERE user_id = ? ORDER BY last_seen DESC', [$id]);
        $html .= '<section class="card"><h2>Cihazlar</h2>' . V::table(['Cihaz', 'Kimlik', 'Eklendi', 'Son görülme', ''], array_map(fn(array $d): array => [
            V::h($d['name'] !== '' ? $d['name'] : 'Adsız'), '<code>' . V::h(substr($d['identifier'], 0, 8)) . '…</code>', V::h(V::date((int) $d['created_at'])), V::h(V::ago((int) $d['last_seen'], $now)),
            (int) $d['revoked'] === 1 ? V::badge('İptal', 'muted') : ($canEdit ? $f('revoke_device', '<button class="link danger">İptal et</button>', 'Bu cihaz iptal edilsin mi?', ['device' => $d['id']]) : ''),
        ], $devices), 'Cihaz yok') . '</section>';
        $opens = $db->all('SELECT a.at, a.day, m.ecu_module, p.make, p.series FROM module_access a JOIN modules m ON m.id = a.module_id JOIN platforms p ON p.id = a.platform_id
            WHERE a.user_id = ? ORDER BY a.at DESC LIMIT 30', [$id]);
        $html .= '<section class="card"><h2>Son açılan modüller</h2>' . V::table(['Zaman', 'Platform', 'Modül'], array_map(static fn(array $r): array => [
            V::h(V::date((int) $r['at'])), V::h($r['make'] . ' ' . $r['series']), V::h($r['ecu_module'])], $opens)) . '</section>';
        $html .= '<section class="card"><h2>Güvenlik olayları</h2>' . $this->eventTable($db->all('SELECT * FROM security_events WHERE user_id = ? ORDER BY id DESC LIMIT 30', [$id])) . '</section>';
        if (Panel::rank($this->p->admin['role']) >= 3) {
            $html .= '<section class="card danger-zone"><h2>Kalıcı silme</h2>' . $f('delete',
                '<label>Doğrulama kodu<input name="code" inputmode="numeric" maxlength="11" required autocomplete="one-time-code"></label><button class="danger">Kullanıcıyı sil</button>',
                'Kullanıcı, cihazları ve oturumları kalıcı olarak silinecek. Emin misin?') . '</section>';
        }
        return $this->page($u['login'], $html, 'users');
    }

    private static function strong(string $password, string $login): bool
    {
        if (strlen($password) < 12 || strlen($password) > 200 || stripos($password, $login) !== false) {
            return false;
        }
        $classes = (int) preg_match('/[a-z]/', $password) + (int) preg_match('/[A-Z]/', $password) + (int) preg_match('/\d/', $password) + (int) preg_match('/[^A-Za-z0-9]/', $password);
        return $classes >= 3 || strlen($password) >= 16;
    }

    private function createUser(array $post): never
    {
        $this->p->require('admin');
        $login = strtolower(trim((string) ($post['login'] ?? '')));
        $password = (string) ($post['password'] ?? '');
        if (!preg_match('/^[a-z0-9_.@+-]{3,120}$/', $login) || $this->p->db->value('SELECT 1 FROM users WHERE login = ?', [$login]) !== null) {
            $this->p->flash[] = ['bad', 'Kullanıcı adı geçersiz ya da kullanılıyor.'];
            $this->p->redirect('users');
        }
        if (!self::strong($password, $login)) {
            $this->p->flash[] = ['bad', 'Parola en az 12 karakter olmalı ve en az üç karakter türü içermeli (ya da 16+ karakter).'];
            $this->p->redirect('users');
        }
        $days = max(0, min(3650, (int) ($post['days'] ?? 0)));
        $this->p->db->run('INSERT INTO users (login, password_hash, status, premium_until, max_devices, created_at, note) VALUES (?, ?, ?, ?, ?, ?, ?)', [
            $login, Auth::hashPassword($password), 'active', $days > 0 ? $this->p->now + $days * 86400 : 0,
            max(1, min(5, (int) ($post['devices'] ?? 2))), $this->p->now, mb_substr(trim((string) ($post['note'] ?? '')), 0, 200),
        ]);
        $id = (int) $this->p->db->pdo->lastInsertId();
        $this->p->audit('user_create', $login, "premium $days gün");
        $this->p->flash[] = ['good', "$login oluşturuldu."];
        $this->p->redirect('users/view?id=' . $id);
    }

    private function updateUser(array $post): never
    {
        $this->p->require('admin');
        $db = $this->p->db;
        $id = (int) ($post['id'] ?? 0);
        $u = $db->one('SELECT * FROM users WHERE id = ?', [$id]);
        if ($u === null) {
            $this->p->redirect('users');
        }
        $back = 'users/view?id=' . $id;
        $revokeAll = static fn() => $db->run('UPDATE sessions SET revoked = 1 WHERE device_id IN (SELECT id FROM devices WHERE user_id = ?)', [$id]);
        $do = (string) ($post['do'] ?? '');
        if (in_array($do, ['password', 'delete'], true) && !$this->p->steppedUp() && !$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect($back);
        }
        switch ($do) {
            case 'premium':
                $days = max(1, min(3650, (int) ($post['days'] ?? 0)));
                $until = max($this->p->now, (int) $u['premium_until']) + $days * 86400;
                $db->run('UPDATE users SET premium_until = ? WHERE id = ?', [$until, $id]);
                $this->p->audit('premium_extend', $u['login'], "+$days gün → " . V::date($until));
                $this->p->flash[] = ['good', 'Premium ' . V::date($until) . ' tarihine uzatıldı.'];
                break;
            case 'premium_off':
                $db->run('UPDATE users SET premium_until = 0 WHERE id = ?', [$id]);
                $this->p->audit('premium_remove', $u['login']);
                $this->p->flash[] = ['good', 'Premium kaldırıldı.'];
                break;
            case 'devices':
                $max = max(1, min(5, (int) ($post['max'] ?? 2)));
                $db->run('UPDATE users SET max_devices = ? WHERE id = ?', [$max, $id]);
                $this->p->audit('device_limit', $u['login'], (string) $max);
                $this->p->flash[] = ['good', 'Cihaz sınırı kaydedildi.'];
                break;
            case 'suspend':
            case 'activate':
                $db->run('UPDATE users SET status = ? WHERE id = ?', [$do === 'suspend' ? 'suspended' : 'active', $id]);
                if ($do === 'suspend') {
                    $revokeAll();
                }
                $this->p->audit('user_' . $do, $u['login']);
                $this->p->flash[] = ['good', $do === 'suspend' ? 'Hesap askıya alındı, oturumlar kapatıldı.' : 'Hesap aktifleştirildi.'];
                break;
            case 'reset_devices':
                $revokeAll();
                $db->run('DELETE FROM devices WHERE user_id = ?', [$id]);
                $this->p->audit('devices_reset', $u['login']);
                $this->p->flash[] = ['good', 'Cihazlar sıfırlandı.'];
                break;
            case 'revoke_device':
                $device = (int) ($post['device'] ?? 0);
                $db->run('UPDATE devices SET revoked = 1 WHERE id = ? AND user_id = ?', [$device, $id]);
                $db->run('UPDATE sessions SET revoked = 1 WHERE device_id = ?', [$device]);
                $this->p->audit('device_revoke', $u['login'], (string) $device);
                $this->p->flash[] = ['good', 'Cihaz iptal edildi.'];
                break;
            case 'password':
                $password = (string) ($post['password'] ?? '');
                if (!self::strong($password, $u['login'])) {
                    $this->p->flash[] = ['bad', 'Parola yeterince güçlü değil.'];
                    break;
                }
                $db->run('UPDATE users SET password_hash = ? WHERE id = ?', [Auth::hashPassword($password), $id]);
                $revokeAll();
                $this->p->audit('user_password', $u['login']);
                $this->p->flash[] = ['good', 'Parola değişti, oturumlar kapatıldı.'];
                break;
            case 'delete':
                $this->p->require('owner');
                $db->transaction(static function () use ($db, $id): void {
                    $db->run('DELETE FROM module_access WHERE user_id = ?', [$id]);
                    $db->run('DELETE FROM users WHERE id = ?', [$id]);
                });
                $this->p->audit('user_delete', $u['login']);
                $this->p->flash[] = ['good', $u['login'] . ' silindi.'];
                $this->p->redirect('users');
        }
        $this->p->redirect($back);
    }

    // MARK: events, catalog, audit, security

    private function eventTable(array $rows): string
    {
        $tones = ['high' => 'bad', 'medium' => 'warn', 'low' => 'muted'];
        return V::table(['Zaman', 'Önem', 'Olay', 'Kullanıcı', 'Ayrıntı'], array_map(fn(array $e): array => [
            V::h(V::date((int) $e['at'])), V::badge($e['severity'], $tones[$e['severity']] ?? 'muted'), V::h($e['kind']),
            $e['user_id'] !== null ? '<a href="' . V::h($this->p->base . '/users/view?id=' . $e['user_id']) . '">#' . V::h($e['user_id']) . '</a>' : '—',
            V::h($e['detail']),
        ], $rows), 'Olay yok');
    }

    private function events(array $query): string
    {
        $severity = in_array($query['s'] ?? '', ['high', 'medium', 'low'], true) ? $query['s'] : '';
        $rows = $severity === '' ? $this->p->db->all('SELECT * FROM security_events ORDER BY id DESC LIMIT 200')
            : $this->p->db->all('SELECT * FROM security_events WHERE severity = ? ORDER BY id DESC LIMIT 200', [$severity]);
        $links = '';
        foreach (['' => 'Hepsi', 'high' => 'Yüksek', 'medium' => 'Orta', 'low' => 'Düşük'] as $key => $label) {
            $links .= '<a class="chip' . ($severity === $key ? ' on' : '') . '" href="?s=' . V::h($key) . '">' . V::h($label) . '</a>';
        }
        return $this->page('Güvenlik olayları', '<section class="card"><p class="row">' . $links . '</p>' . $this->eventTable($rows) . '</section>', 'events');
    }

    private function catalog(): string
    {
        $rows = $this->p->db->all('SELECT g.make, COUNT(DISTINCT g.id) AS generations, COUNT(DISTINCT m.id) AS modules, COALESCE(SUM(m.feature_count), 0) AS features
            FROM generations g LEFT JOIN generation_platforms gp ON gp.generation_id = g.id LEFT JOIN modules m ON m.platform_id = gp.platform_id
            GROUP BY g.make ORDER BY g.make');
        $unmapped = (int) $this->p->db->value('SELECT COUNT(*) FROM platforms p WHERE NOT EXISTS (SELECT 1 FROM generation_platforms gp WHERE gp.platform_id = p.id)');
        $imported = (int) $this->p->db->value('SELECT MAX(imported_at) FROM modules');
        $html = '<section class="stats">' . V::stat('Son yükleme', V::date($imported)) . V::stat('Araca eşlenmemiş platform', (string) $unmapped, 'VIN ile yine bulunabilir') . '</section>'
            . '<section class="card"><h2>Markaya göre</h2>' . V::table(['Marka', 'Nesil', 'Modül', 'Özellik'], array_map(static fn(array $r): array => [
                V::h($r['make']), V::h($r['generations']), V::h(V::number((int) $r['modules'])), V::h(V::number((int) $r['features']))], $rows)) . '</section>';
        return $this->page('Kodlama verisi', $html, 'catalog');
    }

    private function auditLog(): string
    {
        $rows = $this->p->db->all('SELECT l.*, a.login FROM admin_audit l LEFT JOIN admins a ON a.id = l.admin_id ORDER BY l.id DESC LIMIT 200');
        return $this->page('Denetim kaydı', '<section class="card">' . V::table(['Zaman', 'Yönetici', 'İşlem', 'Hedef', 'Ayrıntı'], array_map(static fn(array $r): array => [
            V::h(V::date((int) $r['at'])), V::h($r['login'] ?? '—'), V::h($r['action']), V::h($r['target']), V::h($r['detail'])], $rows)) . '</section>', 'audit');
    }

    private function security(): string
    {
        $c = $this->p->config;
        $base = dirname(__DIR__, 2);
        $config = $base . '/config/config.php';
        $checks = [
            ['PHP sürümü', PHP_VERSION_ID >= 80100, PHP_VERSION],
            ['sodium ve openssl', extension_loaded('sodium') && extension_loaded('openssl'), ''],
            ['Argon2id parola özeti', defined('PASSWORD_ARGON2ID'), defined('PASSWORD_ARGON2ID') ? '' : 'bcrypt kullanılıyor'],
            ['HTTPS zorunlu', empty($c['allow_http']), ''],
            ['Hata çıktısı kapalı', !filter_var(ini_get('display_errors'), FILTER_VALIDATE_BOOLEAN), ''],
            ['config.php başkalarınca okunamaz', is_file($config) && (fileperms($config) & 0o004) === 0, 'chmod 600 önerilir'],
            ['Kurulum kilitli', is_file($base . '/config/installed.lock'), ''],
            ['Özel klasör korumalı', is_file($base . '/index.php') && is_file($base . '/config/index.php') && is_file($base . '/data/import/index.php'), 'her klasörde 403 dönen index.php'],
            ['Kurulum klasörü silindi', !is_dir(($_SERVER['DOCUMENT_ROOT'] ?? '') . '/install'), 'kurulumdan sonra install/ klasörünü sil'],
            ['Telegram uyarıları', ($c['alerts']['telegram_token'] ?? '') !== '' && ($c['alerts']['telegram_chat'] ?? '') !== '', 'Yüksek önemli olaylar anında bildirilir'],
            ['Panel IP kısıtı', ($c['admin_ip_allowlist'] ?? []) !== [], 'İsteğe bağlı: admin_ip_allowlist'],
            ['Birden fazla sahip yok', (int) $this->p->db->value("SELECT COUNT(*) FROM admins WHERE role = 'owner' AND disabled = 0") <= 2, ''],
            ['Kodlama verisi yüklü', $this->p->db->value('SELECT 1 FROM modules LIMIT 1') !== null, ''],
        ];
        $rows = array_map(static fn(array $c): array => [V::h($c[0]), $c[1] ? V::badge('Tamam', 'good') : V::badge('Kontrol et', 'warn'), V::h($c[2])], $checks);
        return $this->page('Güvenlik kontrolü', '<section class="card">' . V::table(['Kontrol', 'Durum', 'Not'], $rows) . '</section>', 'security');
    }

    // MARK: operations (maintenance, logs, health)

    private function settings(): \OBDeep\Settings
    {
        return new \OBDeep\Settings($this->p->db);
    }

    private function ops(array $query): string
    {
        $this->p->require('admin');
        $db = $this->p->db;
        $now = $this->p->now;
        $maintenance = $this->settings()->bool('maintenance');
        $errors = (int) $db->value('SELECT COUNT(*) FROM api_log WHERE status >= 500 AND at > ?', [$now - 86400]);
        $client = (int) $db->value('SELECT COUNT(*) FROM api_log WHERE status >= 400 AND status < 500 AND at > ?', [$now - 86400]);
        $writes = (int) $db->value("SELECT COUNT(*) FROM coding_operations WHERE state = 'verified' AND created_at > ?", [$now - 86400]);
        $html = '<section class="card"><h2>Bakım modu</h2><div class="row">'
            . V::badge($maintenance ? 'Açık' : 'Kapalı', $maintenance ? 'warn' : 'good')
            . V::form($this->p->base . '/ops/maintenance', $this->csrf(), ['on' => $maintenance ? '0' : '1'],
                '<button class="' . ($maintenance ? 'primary' : 'danger') . '">' . ($maintenance ? 'Bakımı kapat' : 'Bakıma al') . '</button>',
                $maintenance ? '' : 'Bakım modunda uygulama kodlama verisine erişemez. Devam?')
            . '</div><p class="muted">Bakım açıkken uygulama yalnızca durum bilgisini alır; kodlama uçları 503 döner.</p></section>';
        $html .= '<section class="stats">'
            . V::stat('Son 24s sunucu hatası', V::number($errors), $errors > 0 ? 'incele' : 'temiz')
            . V::stat('Son 24s istemci hatası', V::number($client))
            . V::stat('Son 24s doğrulanan kodlama', V::number($writes))
            . V::stat('Veritabanı', $this->databaseSize())
            . V::stat('PHP', PHP_VERSION)
            . V::stat('Boş disk', $this->diskFree())
            . '</section>';
        $severity = in_array($query['s'] ?? '', ['server', 'client'], true) ? $query['s'] : 'server';
        $range = $severity === 'client' ? [400, 500] : [500, 600];
        $rows = $db->all('SELECT * FROM api_log WHERE status >= ? AND status < ? ORDER BY id DESC LIMIT 100', $range);
        $tabs = '<a class="chip' . ($severity === 'server' ? ' on' : '') . '" href="?r=ops&amp;s=server">Sunucu (5xx)</a>'
            . '<a class="chip' . ($severity === 'client' ? ' on' : '') . '" href="?r=ops&amp;s=client">İstemci (4xx)</a>';
        $html .= '<section class="card"><h2>API hata kaydı</h2><p class="row">' . $tabs . '</p>'
            . V::table(['Zaman', 'Yöntem', 'Yol', 'Durum', 'ms', 'Ayrıntı'], array_map(static fn(array $r): array => [
                V::h(V::date((int) $r['at'])), V::h($r['method']), V::h($r['path']),
                V::badge((string) $r['status'], (int) $r['status'] >= 500 ? 'bad' : 'warn'), V::h($r['ms']), V::h($r['detail'])], $rows), 'Kayıt yok') . '</section>';
        return $this->page('İşletim', $html, 'ops');
    }

    private function toggleMaintenance(array $post): never
    {
        $this->p->require('admin');
        $on = ($post['on'] ?? '') === '1';
        $this->settings()->set('maintenance', $on ? '1' : '0');
        $this->p->audit($on ? 'maintenance_on' : 'maintenance_off');
        $this->p->guard->event('medium', $on ? 'maintenance_on' : 'maintenance_off', null, (string) $this->p->admin['login']);
        $this->p->flash[] = ['good', $on ? 'Bakım modu açıldı.' : 'Bakım modu kapatıldı.'];
        $this->p->redirect('ops');
    }

    private function databaseSize(): string
    {
        try {
            if ($this->p->db->driver === 'sqlite') {
                $path = (string) $this->p->db->value("SELECT file FROM pragma_database_list WHERE name = 'main'");
                return $path !== '' ? $this->bytes((int) @filesize($path)) : '—';
            }
            $mb = (float) $this->p->db->value('SELECT COALESCE(SUM(data_length + index_length), 0) / 1048576 FROM information_schema.tables WHERE table_schema = DATABASE()');
            return number_format($mb, 1, ',', '.') . ' MB';
        } catch (\Throwable) {
            return '—';
        }
    }

    private function diskFree(): string
    {
        $free = @disk_free_space(dirname(__DIR__, 2));
        return $free === false ? '—' : $this->bytes((int) $free);
    }

    private function bytes(int $n): string
    {
        $units = ['B', 'KB', 'MB', 'GB', 'TB'];
        $i = 0;
        $value = (float) $n;
        while ($value >= 1024 && $i < count($units) - 1) { $value /= 1024; $i++; }
        return number_format($value, $i === 0 ? 0 : 1, ',', '.') . ' ' . $units[$i];
    }

    // MARK: backend update (ZIP)

    private function updater(): Updater
    {
        return new Updater($this->p->db, dirname(__DIR__, 2));
    }

    private function updates(): string
    {
        $this->p->require('owner');
        $updater = $this->updater();
        $upload = '<section class="card"><h2>ZIP ile güncelleme</h2>'
            . '<form method="post" action="' . V::h($this->p->base . '/update/apply') . '" enctype="multipart/form-data" data-confirm="Güncelleme uygulansın mı? Mevcut dosyalar otomatik yedeklenecek.">'
            . '<input type="hidden" name="_csrf" value="' . V::h($this->csrf()) . '">'
            . '<label>Güncelleme paketi (.zip)<input type="file" name="package" accept=".zip" required></label>'
            . '<label>Doğrulama kodu<input name="code" inputmode="numeric" maxlength="11" required autocomplete="one-time-code"></label>'
            . '<button class="primary">Yükle ve uygula</button></form>'
            . '<p class="muted">Paket <code>manifest.json</code> (sürüm + dosya sha256) ve <code>payload/</code> içermeli. '
            . 'Her dosyanın bütünlüğü doğrulanır; yalnızca src/, schema/, data/ altındaki dosyalar yazılır; uygulamadan önce otomatik yedek alınır ve hata olursa geri alınır.</p></section>';
        $backups = $updater->backups();
        $restore = '<section class="card"><h2>Yedekler</h2>' . V::table(['Yedek', 'Tarih', 'Dosya', ''], array_map(fn(array $b): array => [
            V::h($b['name']), V::h(V::date($b['at'])), V::h($b['files']),
            V::form($this->p->base . '/update/rollback', $this->csrf(), ['backup' => $b['name']],
                '<input name="code" inputmode="numeric" maxlength="11" placeholder="Kod" required autocomplete="one-time-code"><button class="danger">Geri dön</button>',
                'Bu yedeğe geri dönülsün mü?', 'inline'),
        ], $backups), 'Henüz yedek yok') . '</section>';
        $history = $updater->history(50);
        $log = '<section class="card"><h2>Güncelleme geçmişi</h2>' . V::table(['Zaman', 'Sürüm', 'İşlem', 'Dosya', 'Sonuç', 'Yönetici', 'Ayrıntı'], array_map(static fn(array $h): array => [
            V::h(V::date((int) $h['at'])), V::h($h['version']), V::h($h['action']), V::h($h['files']),
            V::badge($h['result'], $h['result'] === 'applied' ? 'good' : ($h['result'] === 'failed' ? 'bad' : 'warn')),
            V::h($h['login'] ?? '—'), V::h($h['detail'])], $history)) . '</section>';
        return $this->page('Güncelleme', $upload . $restore . $log, 'update');
    }

    private function applyUpdate(array $post): string
    {
        $this->p->require('owner');
        if (!$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect('update');
        }
        $file = $this->p->files['package'] ?? null;
        if (!is_array($file) || ($file['error'] ?? 1) !== 0 || !is_uploaded_file((string) ($file['tmp_name'] ?? ''))) {
            $this->p->flash[] = ['bad', 'Dosya yüklenemedi.'];
            $this->p->redirect('update');
        }
        try {
            $result = $this->updater()->apply((string) $file['tmp_name'], (int) $this->p->admin['id'], $this->p->now);
            $this->p->audit('update_apply', $result['version'], $result['files'] . ' dosya');
            $this->p->guard->event('high', 'backend_updated', null, $result['version'] . ' by ' . $this->p->admin['login']);
            $this->p->flash[] = ['good', 'Güncelleme uygulandı: sürüm ' . $result['version'] . ', ' . $result['files'] . ' dosya. Yedek: ' . $result['backup']];
        } catch (UpdateError $error) {
            $this->p->flash[] = ['bad', 'Güncelleme başarısız: ' . $error->getMessage()];
        }
        $this->p->redirect('update');
    }

    private function rollbackUpdate(array $post): string
    {
        $this->p->require('owner');
        if (!$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect('update');
        }
        try {
            $count = $this->updater()->rollback((string) ($post['backup'] ?? ''), (int) $this->p->admin['id'], $this->p->now);
            $this->p->audit('update_rollback', (string) ($post['backup'] ?? ''), $count . ' dosya');
            $this->p->guard->event('high', 'backend_rolled_back', null, (string) ($post['backup'] ?? ''));
            $this->p->flash[] = ['good', 'Yedeğe dönüldü: ' . $count . ' dosya geri yüklendi.'];
        } catch (UpdateError $error) {
            $this->p->flash[] = ['bad', 'Geri alma başarısız: ' . $error->getMessage()];
        }
        $this->p->redirect('update');
    }

    // MARK: admins and profile

    private function admins(): string
    {
        $this->p->require('owner');
        $rows = $this->p->db->all('SELECT * FROM admins ORDER BY id');
        $html = '<section class="card">' . V::table(['Yönetici', 'Rol', 'Durum', 'Son giriş', ''], array_map(function (array $a): array {
            $self = (int) $a['id'] === (int) $this->p->admin['id'];
            $roles = '';
            foreach (Panel::ROLE_NAMES as $key => $label) {
                $roles .= '<option value="' . $key . '"' . ($a['role'] === $key ? ' selected' : '') . '>' . V::h($label) . '</option>';
            }
            $code = '<input name="code" inputmode="numeric" maxlength="11" placeholder="Kod" required autocomplete="one-time-code">';
            return [V::h($a['login']), V::h(Panel::ROLE_NAMES[$a['role']] ?? $a['role']), (int) $a['disabled'] === 1 ? V::badge('Kapalı', 'bad') : V::badge('Açık', 'good'),
                V::h(V::date((int) $a['last_login'])),
                $self ? '<span class="muted">Sen</span>' : V::form($this->p->base . '/admins/update', $this->csrf(), ['id' => $a['id']],
                    '<select name="role">' . $roles . '</select><select name="do"><option value="role">Rolü kaydet</option><option value="toggle">'
                    . ((int) $a['disabled'] === 1 ? 'Aç' : 'Kapat') . '</option><option value="reset_2fa">2FA sıfırla</option></select>' . $code . '<button>Uygula</button>', '', 'inline')];
        }, $rows)) . '</section>';
        $html .= '<section class="card"><h2>Yeni yönetici</h2>' . V::form($this->p->base . '/admins/create', $this->csrf(), [],
            '<div class="grid"><label>Kullanıcı adı<input name="login" required pattern="[a-z0-9_.-]{3,60}" maxlength="60"></label>'
            . '<label>Geçici parola<input name="password" type="password" required minlength="12" maxlength="200" autocomplete="new-password"></label>'
            . '<label>Rol<select name="role"><option value="viewer">İzleyici</option><option value="admin">Yönetici</option><option value="owner">Sahip</option></select></label>'
            . '<label>Senin doğrulama kodun<input name="code" inputmode="numeric" maxlength="11" required autocomplete="one-time-code"></label></div><button class="primary">Oluştur</button>') . '</section>';
        return $this->page('Yöneticiler', $html, 'admins');
    }

    /** Creates TOTP secret and recovery codes for an admin; returns the one-time enrolment HTML. */
    public static function enrol(\OBDeep\Db $db, \OBDeep\Crypto $crypto, int $adminId, string $login): string
    {
        $secret = Totp::secret();
        $codes = Totp::recoveryCodes();
        $db->run('UPDATE admins SET totp_secret = ?, totp_last_step = 0, recovery_codes = ? WHERE id = ?', [
            $crypto->seal($secret, 'admin-totp:' . $adminId), json_encode(array_map(static fn(string $c): string => password_hash($c, PASSWORD_DEFAULT), $codes)), $adminId]);
        return '<section class="card"><h2>' . V::h($login) . ' için iki adımlı doğrulama</h2>'
            . '<p>Google Authenticator, Microsoft Authenticator ya da 1Password’e <b>elle anahtar girerek</b> ekle. Bu ekran bir daha gösterilmez.</p>'
            . '<p class="secret">' . V::h(implode(' ', str_split(Totp::base32($secret), 4))) . '</p>'
            . '<p class="muted">Hesap: OBDeep:' . V::h($login) . ' · Tür: zamana dayalı · 6 hane · 30 sn</p>'
            . '<h3>Kurtarma kodları</h3><p>Telefonunu kaybedersen bunlarla girersin; her biri bir kez çalışır. Güvenli bir yere yaz.</p>'
            . '<ul class="codes">' . implode('', array_map(static fn(string $c): string => '<li>' . V::h($c) . '</li>', $codes)) . '</ul></section>';
    }

    private function createAdmin(array $post): string
    {
        $this->p->require('owner');
        if (!$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect('admins');
        }
        $login = strtolower(trim((string) ($post['login'] ?? '')));
        $role = array_key_exists($post['role'] ?? '', Panel::ROLE_NAMES) ? $post['role'] : 'viewer';
        $password = (string) ($post['password'] ?? '');
        if (!preg_match('/^[a-z0-9_.-]{3,60}$/', $login) || $this->p->db->value('SELECT 1 FROM admins WHERE login = ?', [$login]) !== null || !self::strong($password, $login)) {
            $this->p->flash[] = ['bad', 'Kullanıcı adı kullanılıyor ya da parola zayıf.'];
            $this->p->redirect('admins');
        }
        $this->p->db->run('INSERT INTO admins (login, password_hash, role, totp_secret, recovery_codes, created_at) VALUES (?, ?, ?, ?, ?, ?)',
            [$login, Auth::hashPassword($password), $role, '', '[]', $this->p->now]);
        $id = (int) $this->p->db->pdo->lastInsertId();
        $this->p->audit('admin_create', $login, $role);
        $this->p->guard->event('high', 'admin_created', null, "$login ($role) by " . $this->p->admin['login']);
        return $this->page('Yönetici oluşturuldu', self::enrol($this->p->db, $this->p->crypto, $id, $login) . '<p><a href="' . V::h($this->p->base . '/admins') . '">Yöneticilere dön</a></p>', 'admins');
    }

    private function updateAdmin(array $post): string
    {
        $this->p->require('owner');
        $db = $this->p->db;
        $id = (int) ($post['id'] ?? 0);
        $target = $db->one('SELECT * FROM admins WHERE id = ?', [$id]);
        if ($target === null || $id === (int) $this->p->admin['id']) {
            $this->p->redirect('admins');
        }
        if (!$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect('admins');
        }
        $kill = static fn() => $db->run('DELETE FROM admin_sessions WHERE admin_id = ?', [$id]);
        switch ((string) ($post['do'] ?? '')) {
            case 'role':
                $role = array_key_exists($post['role'] ?? '', Panel::ROLE_NAMES) ? $post['role'] : $target['role'];
                $db->run('UPDATE admins SET role = ? WHERE id = ?', [$role, $id]);
                $kill();
                $this->p->audit('admin_role', $target['login'], $role);
                $this->p->flash[] = ['good', 'Rol güncellendi.'];
                break;
            case 'toggle':
                $db->run('UPDATE admins SET disabled = ? WHERE id = ?', [(int) $target['disabled'] === 1 ? 0 : 1, $id]);
                $kill();
                $this->p->audit((int) $target['disabled'] === 1 ? 'admin_enable' : 'admin_disable', $target['login']);
                $this->p->flash[] = ['good', 'Güncellendi.'];
                break;
            case 'reset_2fa':
                $kill();
                $this->p->audit('admin_2fa_reset', $target['login']);
                $this->p->guard->event('high', 'admin_2fa_reset', null, $target['login'] . ' by ' . $this->p->admin['login']);
                return $this->page('2FA sıfırlandı', self::enrol($db, $this->p->crypto, $id, $target['login']) . '<p><a href="' . V::h($this->p->base . '/admins') . '">Yöneticilere dön</a></p>', 'admins');
        }
        $this->p->redirect('admins');
    }

    private function profile(): string
    {
        $left = count(json_decode((string) $this->p->db->value('SELECT recovery_codes FROM admins WHERE id = ?', [$this->p->admin['id']]), true) ?: []);
        $sessions = (int) $this->p->db->value('SELECT COUNT(*) FROM admin_sessions WHERE admin_id = ? AND pending = 0', [$this->p->admin['id']]);
        $code = '<label>Doğrulama kodu<input name="code" inputmode="numeric" maxlength="11" required autocomplete="one-time-code"></label>';
        $html = '<section class="stats">' . V::stat('Kalan kurtarma kodu', (string) $left) . V::stat('Açık oturum', (string) $sessions) . '</section>'
            . '<section class="card"><h2>Parola değiştir</h2>' . V::form($this->p->base . '/profile/password', $this->csrf(), [],
                '<div class="grid"><label>Mevcut parola<input name="current" type="password" required autocomplete="current-password"></label>'
                . '<label>Yeni parola<input name="password" type="password" minlength="12" maxlength="200" required autocomplete="new-password"></label>' . $code
                . '</div><button class="primary">Değiştir</button>') . '<p class="muted">Parola değişince diğer tüm oturumların kapanır.</p></section>'
            . '<section class="card"><h2>Yeni kurtarma kodları</h2>' . V::form($this->p->base . '/profile/recovery', $this->csrf(), [], $code . '<button>Oluştur</button>',
                'Eski kurtarma kodları ve authenticator anahtarı geçersiz olacak. Devam?') . '</section>';
        return $this->page('Profilim', $html, 'profile');
    }

    private function changePassword(array $post): never
    {
        $db = $this->p->db;
        $id = (int) $this->p->admin['id'];
        $hash = (string) $db->value('SELECT password_hash FROM admins WHERE id = ?', [$id]);
        $password = (string) ($post['password'] ?? '');
        if (!password_verify((string) ($post['current'] ?? ''), $hash) || !$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))
            || !self::strong($password, (string) $this->p->admin['login'])) {
            $this->p->flash[] = ['bad', 'Mevcut parola, kod ya da yeni parola uygun değil.'];
            $this->p->redirect('profile');
        }
        $db->run('UPDATE admins SET password_hash = ? WHERE id = ?', [Auth::hashPassword($password), $id]);
        $db->run('DELETE FROM admin_sessions WHERE admin_id = ? AND id_hash <> ?', [$id, $this->p->admin['id_hash']]);
        $this->p->audit('admin_password', (string) $this->p->admin['login']);
        $this->p->flash[] = ['good', 'Parolan değişti, diğer oturumlar kapatıldı.'];
        $this->p->redirect('profile');
    }

    private function newRecovery(array $post): string
    {
        if (!$this->p->stepUp(preg_replace('/\s+/', '', (string) ($post['code'] ?? '')))) {
            $this->p->flash[] = ['bad', self::SENSITIVE];
            $this->p->redirect('profile');
        }
        $this->p->audit('admin_2fa_renew', (string) $this->p->admin['login']);
        $this->p->guard->event('high', 'admin_2fa_reset', null, (string) $this->p->admin['login'] . ' (self)');
        $this->p->db->run('DELETE FROM admin_sessions WHERE admin_id = ? AND id_hash <> ?', [$this->p->admin['id'], $this->p->admin['id_hash']]);
        return $this->page('Yeni doğrulama bilgileri', self::enrol($this->p->db, $this->p->crypto, (int) $this->p->admin['id'], (string) $this->p->admin['login']), 'profile');
    }
}
