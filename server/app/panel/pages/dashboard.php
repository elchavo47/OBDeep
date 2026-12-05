<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$now = time();
$today = strtotime('today'); $yesterday = strtotime('yesterday');
$one = fn(string $sql, array $args = []): int => (int)q($sql, $args)->fetchColumn();
$dayKey = fn(int $t): int => (int)gmdate('Ymd', $t);
$hd = [
    'total' => $one('SELECT COUNT(*) FROM users'),
    'active' => $one('SELECT COUNT(DISTINCT user_id) FROM devices WHERE last_seen>=?', [$today]),
    'active_y' => $one('SELECT COUNT(DISTINCT user_id) FROM devices WHERE last_seen>=? AND last_seen<?', [$yesterday, $today]),
    'new' => $one('SELECT COUNT(*) FROM users WHERE created_at>=?', [$today]),
    'new_y' => $one('SELECT COUNT(*) FROM users WHERE created_at>=? AND created_at<?', [$yesterday, $today]),
    'premium' => $one('SELECT COUNT(*) FROM users WHERE premium_until>?', [$now]),
    'opens' => $one('SELECT COUNT(*) FROM module_access WHERE at>=?', [$today]),
    'opens_y' => $one('SELECT COUNT(*) FROM module_access WHERE at>=? AND at<?', [$yesterday, $today]),
    'writes' => $one('SELECT COUNT(*) FROM coding_operations WHERE created_at>=?', [$today]),
    'writes_y' => $one('SELECT COUNT(*) FROM coding_operations WHERE created_at>=? AND created_at<?', [$yesterday, $today]),
    'verified' => $one("SELECT COUNT(*) FROM coding_operations WHERE created_at>=? AND state='verified'", [$today]),
    'refused' => $one("SELECT COUNT(*) FROM coding_operations WHERE created_at>=? AND state IN ('failed','unknown')", [$today]),
    'expiring' => $one('SELECT COUNT(*) FROM users WHERE premium_until>? AND premium_until<?', [$now, $now + 3 * 86400]),
    'modules' => $one('SELECT COUNT(*) FROM modules'),
];
$opensMap = array_column(q('SELECT day d, COUNT(*) c FROM module_access WHERE day>=? GROUP BY day', [$dayKey($now - 13 * 86400)])->fetchAll(), 'c', 'd');
$writesRows = q('SELECT created_at FROM coding_operations WHERE created_at>=?', [strtotime('-13 days', $today)])->fetchAll(PDO::FETCH_COLUMN);
$writesMap = [];
foreach ($writesRows as $t) { $k = date('Y-m-d', (int)$t); $writesMap[$k] = ($writesMap[$k] ?? 0) + 1; }
$opens = []; $writes = [];
for ($i = 13; $i >= 0; $i--) {
    $t = strtotime("-$i days", $today);
    $opens[] = ['label' => date('d.m', $t), 'value' => (int)($opensMap[$dayKey($t)] ?? 0)];
    $writes[] = ['label' => date('d.m', $t), 'value' => (int)($writesMap[date('Y-m-d', $t)] ?? 0)];
}
$problems = array_values(array_filter($checks, fn($c) => in_array($c['state'], ['bad', 'warn'], true)));
usort($problems, fn($a, $b) => ($a['state'] === 'bad' ? 0 : 1) <=> ($b['state'] === 'bad' ? 0 : 1));
$hour = (int)date('G');
$greet = $hour < 6 ? 'İyi geceler' : ($hour < 12 ? 'Günaydın' : ($hour < 18 ? 'İyi günler' : 'İyi akşamlar'));
$errNew = canSee($admin, 'errors') ? $one("SELECT COUNT(*) FROM error_groups WHERE status='open' AND first_seen>=DATE_SUB(NOW(),INTERVAL 1 DAY)") : 0;
$pinned = hash_equals(OB_APP_SIGNING_KEY, obSigningPublicKey());
?>
<?php if (configBool('maintenance_mode')): ?>
<a class="alert-strip warn" href="/admin?p=app"><?=icon('alert')?><span><b>Bakım modu açık.</b> Uygulama şu an kullanıcılara bakım ekranı gösteriyor.</span><?=icon('arrow')?></a>
<?php endif ?>
<?php if (!configBool('coding_enabled', true)): ?>
<a class="alert-strip warn" href="/admin?p=app"><?=icon('chip')?><span><b>Kodlama durduruldu.</b> Uygulamada kodlama listesi açılmıyor; teşhis çalışıyor.</span><?=icon('arrow')?></a>
<?php endif ?>
<?php if (!$pinned): ?>
<a class="alert-strip bad" href="/admin?p=settings"><?=icon('key')?><span><b>İmza anahtarı uygulamayla eşleşmiyor.</b> Uygulama bütün kodlama yanıtlarını reddeder.</span><?=icon('arrow')?></a>
<?php endif ?>
<?php if ($errNew): ?>
<a class="alert-strip warn" href="/admin?p=errors"><?=icon('bug')?><span><b><?=nbNum($errNew)?> yeni hata türü</b> son 24 saatte görüldü.</span><?=icon('arrow')?></a>
<?php endif ?>

<section class="integrity <?=$summary['bad'] ? 'is-bad' : ($summary['warn'] ? 'is-warn' : 'is-ok')?>">
  <div class="integrity-copy">
    <p class="integrity-greet"><?=h($greet)?>, <?=h($admin['username'])?>.</p>
    <h2><?php if (!$checks): ?>Bugün OBDeep'te neler oluyor<?php elseif ($summary['bad']): ?><?=$summary['bad']?> sorun hemen bakılmalı<?php elseif ($summary['warn']): ?><?=$summary['warn']?> konu dikkatini bekliyor<?php else: ?>Her şey yolunda<?php endif ?></h2>
    <p><?=$checks ? count($checks) . ' kontrolden ' . $summary['ok'] . ' tanesi sorunsuz geçti.' : 'Aşağıdaki sayılar bugünün özeti.'?></p>
  </div>
  <?php if ($checks): ?>
  <div class="integrity-wall" role="img" aria-label="Kontroller">
    <?php foreach ($checks as $c): ?><a class="brick s-<?=h($c['state'])?>" href="/admin?p=status" title="<?=h($c['title'] . ': ' . $c['detail'])?>"></a><?php endforeach ?>
  </div>
  <?php endif ?>
  <?php if ($problems): ?>
  <ul class="issues">
    <?php foreach (array_slice($problems, 0, 5) as $c): ?>
    <li class="issue <?=h($c['state'])?>"><?=icon($c['state'] === 'bad' ? 'alert' : 'info')?><div><b><?=h($c['title'])?></b><span><?=h($c['detail'])?></span></div><?php if ($c['link'] !== '' && canSee($admin, $c['link'])): ?><a class="btn small ghost" href="/admin?p=<?=h($c['link'])?>">Aç</a><?php endif ?></li>
    <?php endforeach ?>
  </ul>
  <?php endif ?>
</section>

<section class="kpis">
  <?=kpi('Bugün bağlanan', nbNum($hd['active']), trend($hd['active'], $hd['active_y']))?>
  <?=kpi('Yeni hesap', nbNum($hd['new']), trend($hd['new'], $hd['new_y']))?>
  <?=kpi('Premium üye', nbNum($hd['premium']), $hd['total'] ? nbNum($hd['total']) . ' hesabın %' . round($hd['premium'] / $hd['total'] * 100) . '\'i' : 'Henüz hesap yok', 'good')?>
  <?=kpi('Açılan modül', nbNum($hd['opens']), trend($hd['opens'], $hd['opens_y']))?>
  <?=kpi('ECU yazması', nbNum($hd['writes']), $hd['writes'] ? nbNum($hd['verified']) . ' doğrulandı' . ($hd['refused'] ? ' · <span class="trend down">' . nbNum($hd['refused']) . ' kabul edilmedi</span>' : '') : trend($hd['writes'], $hd['writes_y']), $hd['refused'] ? 'warn' : '')?>
  <?=kpi('Kodlama verisi', nbNum($hd['modules']), $hd['modules'] ? 'ECU modülü yüklü' : '<span class="trend down">Veritabanı boş</span>', $hd['modules'] ? '' : 'bad')?>
</section>

<?php $quick = [['users', 'Kullanıcı bul', 'users'], ['bolt', 'Premium ver', 'premium'], ['chip', 'Kodlama işlemleri', 'coding'], ['car', 'Araçlar ve modüller', 'catalog'], ['sliders', 'Uygulama ayarı', 'app'], ['shield', 'Güvenlik', 'status']];
$quick = array_values(array_filter($quick, fn($x) => canSee($admin, $x[2]))); ?>
<nav class="quick-actions" aria-label="Hızlı işlemler">
  <?php foreach ($quick as [$ic, $label, $page]): $n = $page === 'premium' ? $hd['expiring'] : ($page === 'coding' ? $hd['refused'] : 0); ?>
  <a href="/admin?p=<?=h($page)?>" class="quick<?=$n ? ' has' : ''?>"><?=icon($ic)?><span><?=h($label)?></span><?php if ($n): ?><em><?=$n?></em><?php endif ?></a>
  <?php endforeach ?>
</nav>

<div class="cols-2">
  <?php card('Açılan kodlama modülleri', 'Son 14 gün'); echo barChart($opens, 'modül', true); cardEnd(); ?>
  <?php card('ECU yazmaları', 'Son 14 gün · hazırlanan, doğrulanan ve reddedilen dahil'); echo barChart($writes, 'yazma'); cardEnd(); ?>
</div>

<div class="cols-2 wide-left">
  <?php
  $recent = q('SELECT o.*, u.login, m.ecu_module, p.make, p.series FROM coding_operations o LEFT JOIN users u ON u.id=o.user_id LEFT JOIN modules m ON m.id=o.module_id LEFT JOIN platforms p ON p.id=m.platform_id ORDER BY o.created_at DESC LIMIT 8')->fetchAll();
  card('Son kodlama işlemleri', '', '', canSee($admin, 'coding') ? '<a class="btn small ghost" href="/admin?p=coding">Tümü</a>' : '');
  tableView(['Araç ve modül', 'Kullanıcı', 'Sonuç', 'Zaman'], $recent, function ($r) {
      [$label, $tone] = obOperationState((string)$r['state']);
      echo '<td><span class="track"><span class="track-ph">' . icon('chip') . '</span><span><b>' . h(($r['ecu_module'] ?? '?') . ($r['is_restore'] ? ' · geri yükleme' : '')) . '</b><small class="block muted">' . h(trim(($r['make'] ?? '') . ' ' . ($r['series'] ?? '')) . ' · ' . $r['feature_id']) . '</small></span></span></td>';
      echo '<td>' . ($r['login'] ? userCell($r, (int)$r['user_id']) : '<span class="muted">Silinmiş hesap</span>') . '</td><td>' . pill($label, $tone) . '</td><td class="nowrap">' . h(obUnixAgo((int)$r['created_at'])) . '</td>';
  }, 'Henüz kodlama işlemi yok.');
  cardEnd();
  ?>
  <?php card('Kodlama durumu'); ?>
  <ul class="queue">
    <li><a href="/admin?p=settings" class="<?=$pinned ? '' : 'has'?>"><?=icon('key')?><span>İmza anahtarı</span><b><?=$pinned ? 'Uygulamayla aynı' : 'Eşleşmiyor'?></b></a></li>
    <li><a href="/admin?p=catalog"><?=icon('car')?><span>Araç modeli</span><b><?=nbNum($one('SELECT COUNT(*) FROM generations'))?></b></a></li>
    <li><a href="/admin?p=catalog"><?=icon('chip')?><span>Yazmaya açık modül</span><b><?=nbNum($one('SELECT COUNT(*) FROM modules WHERE writable=1'))?> / <?=nbNum($hd['modules'])?></b></a></li>
    <li><a href="/admin?p=premium&amp;v=expiring" class="<?=$hd['expiring'] ? 'has' : ''?>"><?=icon('bolt')?><span>3 gün içinde bitecek premium</span><b><?=nbNum($hd['expiring'])?></b></a></li>
    <li><a href="/admin?p=app"><?=icon('phone')?><span>Minimum uygulama sürümü</span><b><?=h((string)configValue('min_app_version', '1.0'))?></b></a></li>
  </ul>
  <?php $events = canSee($admin, 'status') ? q("SELECT * FROM security_events WHERE severity<>'info' ORDER BY id DESC LIMIT 4")->fetchAll() : [];
  if ($events): ?>
  <h3 class="sub-head">Son güvenlik olayları</h3>
  <ul class="events">
    <?php foreach ($events as $e): ?><li class="<?=h($e['severity'])?><?=$e['acknowledged_at'] ? ' done' : ''?>"><?=stateDot($e['severity'] === 'critical' ? 'bad' : 'warn')?><span><?=h($e['message'])?><small><?=h(nbAgo($e['created_at']))?></small></span></li><?php endforeach ?>
  </ul>
  <?php endif ?>
  <?php cardEnd(); ?>
</div>
