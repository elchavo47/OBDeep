<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$now = time();
$view = (string)($_GET['v'] ?? 'all');
$states = ['all' => 'Tümü', 'verified' => 'Doğrulandı', 'failed' => 'Kabul edilmedi', 'unknown' => 'Belirsiz', 'prepared' => 'Bekliyor', 'restore' => 'Geri yüklemeler'];
if (!isset($states[$view])) $view = 'all';
$one = fn(string $sql, array $args = []) => (int)q($sql, $args)->fetchColumn();
$since = $now - 30 * 86400;
$k = [
    'today' => $one('SELECT COUNT(*) FROM coding_operations WHERE created_at>=?', [strtotime('today')]),
    'verified' => $one("SELECT COUNT(*) FROM coding_operations WHERE state='verified' AND created_at>=?", [$since]),
    'refused' => $one("SELECT COUNT(*) FROM coding_operations WHERE state IN ('failed','unknown') AND created_at>=?", [$since]),
    'restore' => $one('SELECT COUNT(*) FROM coding_operations WHERE is_restore=1 AND created_at>=?', [$since]),
    'all30' => $one('SELECT COUNT(*) FROM coding_operations WHERE created_at>=?', [$since]),
];
$where = match ($view) { 'all' => '1=1', 'restore' => 'o.is_restore=1', default => 'o.state=' . db()->quote($view) };
$rows = q("SELECT o.*, u.login, m.ecu_module, m.profile_key, m.payload, p.make, p.series FROM coding_operations o LEFT JOIN users u ON u.id=o.user_id LEFT JOIN modules m ON m.id=o.module_id LEFT JOIN platforms p ON p.id=m.platform_id WHERE $where ORDER BY o.created_at DESC LIMIT 150")->fetchAll();
// Özellik adları şifreli modül verisinde: her modül bir kez açılır.
$labels = [];
$labelOf = function (array $r) use (&$labels): string {
    if ($r['payload'] === null) return '';
    $mid = (int)$r['module_id'];
    if (!isset($labels[$mid])) {
        $labels[$mid] = [];
        try { foreach (obModuleData($r)['features'] ?? [] as $f) $labels[$mid][(string)($f['id'] ?? '')] = (string)($f['label'] ?? ''); } catch (Throwable $e) { nbReport($e, 'Modül etiketi'); }
    }
    return $labels[$mid][(string)$r['feature_id']] ?? '';
};
$top = q("SELECT m.id, m.ecu_module, p.make, p.series, COUNT(*) c, SUM(CASE WHEN o.state='verified' THEN 1 ELSE 0 END) ok, SUM(CASE WHEN o.state IN ('failed','unknown') THEN 1 ELSE 0 END) bad FROM coding_operations o JOIN modules m ON m.id=o.module_id JOIN platforms p ON p.id=m.platform_id WHERE o.created_at>=? GROUP BY m.id, m.ecu_module, p.make, p.series ORDER BY c DESC LIMIT 10", [$since])->fetchAll();
$rate = $k['verified'] + $k['refused'] > 0 ? (int)round($k['verified'] / ($k['verified'] + $k['refused']) * 100) : null;
?>
<section class="kpis">
  <?=kpi('Bugün', nbNum($k['today']), 'Hazırlanan ECU yazması')?>
  <?=kpi('Doğrulanan (30 gün)', nbNum($k['verified']), $rate !== null ? 'Başarı oranı %' . $rate : 'Henüz sonuç yok', 'good')?>
  <?=kpi('Kabul edilmeyen (30 gün)', nbNum($k['refused']), 'ECU yazmayı reddetti ya da sonuç farklı', $k['refused'] ? 'warn' : '')?>
  <?=kpi('Geri yükleme (30 gün)', nbNum($k['restore']), 'Yedekten eski değere dönüş')?>
</section>
<p class="notice info"><?=icon('shield')?><span>Her yazmadan önce ECU'nun o anki değeri şifreli olarak yedeklenir; uygulama yazdıktan sonra değeri yeniden okuyup sunucuya bildirir. Hava yastığı, fren ve direksiyon modüllerine yazma isteği sunucuda reddedilir.</span></p>
<div class="seg tabs-seg" role="tablist">
  <?php foreach ($states as $key => $label): ?><a class="<?=$view === $key ? 'on' : ''?>" href="/admin?p=coding&amp;v=<?=$key?>"><?=h($label)?></a><?php endforeach ?>
</div>
<?php card($states[$view], 'Son 150 işlem');
tableView(['Araç ve modül', 'Özellik', 'Kullanıcı', 'Sonuç', 'Zaman'], $rows, function ($r) use ($labelOf) {
    [$label, $tone] = obOperationState((string)$r['state']);
    $feature = $labelOf($r);
    echo '<td>' . ($r['ecu_module'] !== null ? '<a class="track" href="/admin?p=module&amp;id=' . (int)$r['module_id'] . '"><span class="track-ph">' . icon('chip') . '</span><span><b>' . h($r['ecu_module']) . '</b><small class="block muted">' . h($r['make'] . ' ' . $r['series']) . '</small></span></a>' : '<span class="muted">Silinmiş modül #' . (int)$r['module_id'] . '</span>') . '</td>';
    echo '<td class="wrap">' . ($feature !== '' ? '<b>' . h($feature) . '</b><small class="block muted mono">' . h($r['feature_id']) . '</small>' : '<span class="mono small">' . h($r['feature_id']) . '</span>') . ($r['is_restore'] ? ' ' . pill('Geri yükleme', 'accent') : '') . '</td>';
    echo '<td>' . ($r['login'] ? userCell($r, (int)$r['user_id']) : '<span class="muted">Silinmiş hesap</span>') . '</td><td>' . pill($label, $tone) . '</td><td class="nowrap">' . h(obUnixDate((int)$r['created_at'])) . '</td>';
}, 'Bu filtreyle kodlama işlemi yok.');
cardEnd(); ?>
<?php card('En çok yazılan modüller', 'Son 30 gün');
tableView(['Modül', 'Araç', ['Yazma', 'num'], ['Doğrulanan', 'num'], ['Kabul edilmeyen', 'num']], $top, function ($r) {
    echo '<td><a href="/admin?p=module&amp;id=' . (int)$r['id'] . '"><b>' . h($r['ecu_module']) . '</b></a></td><td>' . h($r['make'] . ' ' . $r['series']) . '</td><td class="num strong">' . nbNum($r['c']) . '</td><td class="num">' . nbNum($r['ok']) . '</td><td class="num">' . ((int)$r['bad'] ? pill(nbNum($r['bad']), 'warn') : '0') . '</td>';
}, 'Son 30 günde yazma yok.');
cardEnd();
