<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$v = (string)($_GET['v'] ?? 'active');
$now = time();
$one = fn(string $sql, array $args = []) => (int)q($sql, $args)->fetchColumn();
$k = [
    'active' => $one('SELECT COUNT(*) FROM users WHERE premium_until>?', [$now]),
    'forever' => $one('SELECT COUNT(*) FROM users WHERE premium_until>=?', [OB_FOREVER]),
    'expiring' => $one('SELECT COUNT(*) FROM users WHERE premium_until>? AND premium_until<?', [$now, $now + 7 * 86400]),
    'month' => $one("SELECT COUNT(*) FROM premium_log WHERE action IN ('grant','trial') AND created_at>=DATE_SUB(NOW(),INTERVAL 30 DAY)"),
    'expired' => $one("SELECT COUNT(*) FROM premium_log WHERE action='expire' AND created_at>=DATE_SUB(NOW(),INTERVAL 30 DAY)"),
];
?>
<section class="kpis">
  <?=kpi('Aktif premium', nbNum($k['active']), nbNum($k['forever']) . ' tanesi süresiz', 'good')?>
  <?=kpi('7 gün içinde bitecek', nbNum($k['expiring']), 'Süre eklemek için kullanıcıyı aç', $k['expiring'] ? 'warn' : '')?>
  <?=kpi('Son 30 günde açılan', nbNum($k['month']))?>
  <?=kpi('Son 30 günde biten', nbNum($k['expired']))?>
</section>
<?php if (can('premium_grant')): card('Hızlı premium', 'Kullanıcı adıyla ya da numarayla bul, aç.'); ?>
<form method="get" class="toolbar"><input type="hidden" name="p" value="users"><input type="hidden" name="status" value="free"><label class="search-field"><?=icon('search')?><input class="input" name="q" placeholder="Kullanıcı adı ya da numara" aria-label="Kullanıcı ara"></label><?=button('Bul', 'primary')?></form>
<?php cardEnd(); endif ?>
<div class="seg tabs-seg" role="tablist">
  <?php foreach (['active' => 'Aktif üyeler', 'expiring' => 'Bitmek üzere', 'log' => 'Geçmiş'] as $key => $label): ?><a class="<?=$v === $key ? 'on' : ''?>" href="/admin?p=premium&amp;v=<?=$key?>"><?=h($label)?></a><?php endforeach ?>
</div>
<?php
if ($v === 'log') {
    $labels = ['grant' => 'Açıldı', 'extend' => 'Uzatıldı', 'revoke' => 'Kapatıldı', 'trial' => 'Deneme', 'expire' => 'Süresi doldu'];
    $rows = q('SELECT p.*,u.login,a.username admin_name FROM premium_log p LEFT JOIN users u ON u.id=p.user_id LEFT JOIN admins a ON a.id=p.admin_id ORDER BY p.id DESC LIMIT 150')->fetchAll();
    card('Premium geçmişi', 'Son 150 işlem');
    tableView(['Kullanıcı', 'İşlem', 'Bitiş', 'Kim', 'Zaman'], $rows, function ($r) use ($labels) {
        echo '<td>' . ($r['login'] ? userCell($r, (int)$r['user_id']) : '<span class="muted">Silinmiş hesap</span>') . '</td><td>' . pill($labels[$r['action']] ?? $r['action'], in_array($r['action'], ['revoke', 'expire'], true) ? 'neutral' : 'good') . ($r['days'] ? ' <small class="muted">' . (int)$r['days'] . ' gün</small>' : '') . '</td><td>' . h((int)$r['until_at'] >= OB_FOREVER ? 'Süresiz' : ((int)$r['until_at'] ? date('d.m.Y', (int)$r['until_at']) : '—')) . '</td><td>' . h($r['admin_name'] ?? 'Sistem') . '</td><td class="nowrap">' . h(nbAgo($r['created_at'])) . '</td>';
    }, 'Henüz premium işlemi yok.');
    cardEnd();
} else {
    $rows = $v === 'expiring'
        ? q('SELECT u.*, (SELECT MAX(d.last_seen) FROM devices d WHERE d.user_id=u.id) seen FROM users u WHERE u.premium_until>? AND u.premium_until<? ORDER BY u.premium_until ASC LIMIT 300', [$now, $now + 7 * 86400])->fetchAll()
        : q('SELECT u.*, (SELECT MAX(d.last_seen) FROM devices d WHERE d.user_id=u.id) seen FROM users u WHERE u.premium_until>? ORDER BY u.premium_until ASC LIMIT 300', [$now])->fetchAll();
    card(nbNum(count($rows)) . ' kullanıcı');
    tableView(['Kullanıcı', 'Bitiş', 'Kalan', 'Son görülme', ''], $rows, function ($u) use ($now) {
        $left = (int)$u['premium_until'] - $now;
        echo '<td>' . userCell($u, (int)$u['id']) . '</td><td>' . h(obIsForever($u) ? 'Süresiz' : date('d.m.Y H:i', (int)$u['premium_until'])) . '</td>';
        echo '<td>' . (obIsForever($u) ? pill('Süresiz', 'good') : pill(nbRemaining($left), $left < 3 * 86400 ? 'warn' : 'neutral')) . '</td><td class="nowrap">' . h(obUnixAgo($u['seen'] !== null ? (int)$u['seen'] : null)) . '</td>';
        echo '<td class="end"><a class="btn small ghost" href="/admin?p=player&amp;id=' . (int)$u['id'] . '">Aç</a></td>';
    }, $v === 'expiring' ? 'Önümüzdeki 7 günde bitecek premium yok.' : 'Henüz premium üye yok.');
    cardEnd();
}
