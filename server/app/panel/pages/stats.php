<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$now = time();
$one = fn(string $sql, array $args = []): int => (int)q($sql, $args)->fetchColumn();
$days = 30;
$start = strtotime('-' . ($days - 1) . ' days', strtotime('today'));
// Unix zaman damgalı sütunları gün gün sayar (MySQL ve SQLite'ta aynı çalışsın diye PHP'de gruplanır).
$series = function (string $sql, array $args, bool $distinct = false) use ($days, $start): array {
    $map = [];
    foreach (q($sql, $args)->fetchAll(PDO::FETCH_NUM) as [$at, $who]) {
        $d = date('Y-m-d', (int)$at);
        if ($distinct) $map[$d][$who] = true; else $map[$d] = ($map[$d] ?? 0) + 1;
    }
    $out = [];
    for ($i = 0; $i < $days; $i++) { $t = strtotime("+$i days", $start); $d = date('Y-m-d', $t); $out[] = ['label' => date('d.m', $t), 'value' => $distinct ? count($map[$d] ?? []) : (int)($map[$d] ?? 0)]; }
    return $out;
};
$active = $series('SELECT at, user_id FROM module_access WHERE at>=? UNION ALL SELECT created_at, user_id FROM coding_operations WHERE created_at>=?', [$start, $start], true);
$opens = $series('SELECT at, user_id FROM module_access WHERE at>=?', [$start]);
$writes = $series('SELECT created_at, user_id FROM coding_operations WHERE created_at>=?', [$start]);
$k = [
    'wau' => $one('SELECT COUNT(DISTINCT user_id) FROM devices WHERE last_seen>=?', [$now - 7 * 86400]),
    'mau' => $one('SELECT COUNT(DISTINCT user_id) FROM devices WHERE last_seen>=?', [$now - 30 * 86400]),
    'opens' => $one('SELECT COUNT(*) FROM module_access WHERE at>=?', [$now - 30 * 86400]),
    'writes' => $one('SELECT COUNT(*) FROM coding_operations WHERE created_at>=?', [$now - 30 * 86400]),
];
$topPlatforms = q('SELECT p.make, p.series, COUNT(*) c, COUNT(DISTINCT a.user_id) users FROM module_access a JOIN platforms p ON p.id=a.platform_id WHERE a.at>=? GROUP BY p.id, p.make, p.series ORDER BY c DESC LIMIT 12', [$now - 30 * 86400])->fetchAll();
$topModules = q('SELECT m.id, m.ecu_module, p.make, p.series, COUNT(*) c FROM module_access a JOIN modules m ON m.id=a.module_id JOIN platforms p ON p.id=a.platform_id WHERE a.at>=? GROUP BY m.id, m.ecu_module, p.make, p.series ORDER BY c DESC LIMIT 12', [$now - 30 * 86400])->fetchAll();
$topUsers = q('SELECT u.id, u.login, COUNT(*) c FROM module_access a JOIN users u ON u.id=a.user_id WHERE a.at>=? GROUP BY u.id, u.login ORDER BY c DESC LIMIT 10', [$now - 30 * 86400])->fetchAll();
$makes = q('SELECT p.make, COUNT(*) c FROM module_access a JOIN platforms p ON p.id=a.platform_id WHERE a.at>=? GROUP BY p.make ORDER BY c DESC LIMIT 8', [$now - 30 * 86400])->fetchAll();
?>
<section class="kpis">
  <?=kpi('Haftalık aktif', nbNum($k['wau']), 'Son 7 günde bağlanan hesap')?>
  <?=kpi('Aylık aktif', nbNum($k['mau']), 'Son 30 gün')?>
  <?=kpi('Açılan modül (30 gün)', nbNum($k['opens']), 'Günde ort. ' . nbNum($k['opens'] / 30, 1))?>
  <?=kpi('ECU yazması (30 gün)', nbNum($k['writes']), 'Günde ort. ' . nbNum($k['writes'] / 30, 1))?>
</section>
<div class="cols-2">
  <?php card('Günlük kodlama yapan hesap', 'Son 30 gün · modül açan ya da yazan'); echo barChart($active, 'hesap'); cardEnd(); ?>
  <?php card('Günlük açılan modül', 'Son 30 gün'); echo barChart($opens, 'modül', true); cardEnd(); ?>
</div>
<div class="cols-2">
  <?php card('En çok kodlanan araçlar', 'Son 30 gün · platforma göre');
  $rank = 0;
  tableView([['#', 'num'], 'Araç', ['Hesap', 'num'], ['Açılış', 'num']], $topPlatforms, function ($r) use (&$rank) {
      echo '<td class="num rank r' . (++$rank) . '">' . $rank . '</td><td><b>' . h($r['make']) . '</b> ' . h($r['series']) . '</td><td class="num">' . nbNum($r['users']) . '</td><td class="num strong">' . nbNum($r['c']) . '</td>';
  }, 'Son 30 günde modül açılmadı.');
  cardEnd(); ?>
  <?php card('Günlük ECU yazması', 'Son 30 gün'); echo barChart($writes, 'yazma'); cardEnd(); ?>
</div>
<div class="cols-2">
  <?php card('En çok açılan modüller', 'Son 30 gün');
  tableView(['Modül', 'Araç', ['Açılış', 'num']], $topModules, function ($r) {
      echo '<td><a href="/admin?p=module&amp;id=' . (int)$r['id'] . '"><b>' . h($r['ecu_module']) . '</b></a></td><td>' . h($r['make'] . ' ' . $r['series']) . '</td><td class="num strong">' . nbNum($r['c']) . '</td>';
  }, 'Veri yok.');
  cardEnd(); ?>
  <div class="stack">
  <?php card('En çok kodlayanlar', 'Son 30 gün');
  tableView(['Kullanıcı', ['Açılış', 'num']], $topUsers, function ($u) {
      echo '<td>' . userCell($u, (int)$u['id']) . '</td><td class="num strong">' . nbNum($u['c']) . '</td>';
  }, 'Veri yok.');
  cardEnd(); ?>
  <?php card('Markalar', 'Son 30 gün · açılan modül');
  tableView(['Marka', ['Açılış', 'num']], $makes, function ($r) {
      echo '<td>' . h($r['make']) . '</td><td class="num strong">' . nbNum($r['c']) . '</td>';
  }, 'Veri yok.');
  cardEnd(); ?>
  </div>
</div>
