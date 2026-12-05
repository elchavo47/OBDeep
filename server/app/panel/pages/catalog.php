<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$one = fn(string $sql, array $args = []) => (int)q($sql, $args)->fetchColumn();
$make = mb_substr(trim((string)($_GET['make'] ?? '')), 0, 40);
$gid = mb_substr(trim((string)($_GET['g'] ?? '')), 0, 80);
$view = (string)($_GET['view'] ?? '');
$search = mb_substr(trim((string)($_GET['q'] ?? '')), 0, 60);
$canEdit = $admin['role'] === 'admin';
$k = [
    'makes' => $one('SELECT COUNT(DISTINCT make) FROM generations'),
    'generations' => $one('SELECT COUNT(*) FROM generations'),
    'platforms' => $one('SELECT COUNT(*) FROM platforms'),
    'modules' => $one('SELECT COUNT(*) FROM modules'),
    'features' => $one('SELECT COALESCE(SUM(feature_count),0) FROM modules'),
    'writable' => $one('SELECT COUNT(*) FROM modules WHERE writable=1'),
    'unmapped' => $one('SELECT COUNT(*) FROM platforms p WHERE NOT EXISTS (SELECT 1 FROM generation_platforms gp WHERE gp.platform_id=p.id)'),
    'imported' => $one('SELECT COALESCE(MAX(imported_at),0) FROM modules'),
];
/** Bir platformun modül tablosu. */
$moduleTable = function (array $modules, string $gidParam = '') {
    tableView(['ECU modülü', ['Özellik', 'num'], 'Adres', 'Yazma', ''], $modules, function ($m) use ($gidParam) {
        $safety = obIsSafety((string)$m['ecu_module']);
        echo '<td><a href="/admin?p=module&amp;id=' . (int)$m['id'] . $gidParam . '"><b>' . h($m['ecu_module']) . '</b></a><small class="block muted mono">' . h($m['profile_key']) . '</small></td>';
        echo '<td class="num">' . nbNum($m['feature_count']) . '</td><td class="mono small">' . h(trim(($m['can_address'] ?? '') . ($m['can_response'] ? ' → ' . $m['can_response'] : '')) ?: '—') . '</td>';
        echo '<td>' . ($safety ? pill('Güvenlik: salt okunur', 'bad') : ((int)$m['writable'] ? pill('Yazılabilir', 'good') : pill('Salt okunur', 'neutral'))) . ($m['write_blocked_reason'] ? '<small class="block muted">' . h($m['write_blocked_reason']) . '</small>' : '') . '</td>';
        echo '<td class="end"><a class="btn small ghost" href="/admin?p=module&amp;id=' . (int)$m['id'] . $gidParam . '">Özellikler</a></td>';
    }, 'Bu platformda modül yok.');
};
?>
<section class="kpis">
  <?=kpi('Araç modeli', nbNum($k['generations']), nbNum($k['makes']) . ' marka')?>
  <?=kpi('Platform', nbNum($k['platforms']), $k['unmapped'] ? '<a href="/admin?p=catalog&amp;view=unmapped">' . nbNum($k['unmapped']) . ' tanesi araca bağlı değil</a>' : 'Hepsi bir araca bağlı', $k['unmapped'] ? 'warn' : '')?>
  <?=kpi('ECU modülü', nbNum($k['modules']), nbNum($k['writable']) . ' tanesi yazmaya açık', $k['modules'] ? '' : 'bad')?>
  <?=kpi('Kodlama özelliği', nbNum($k['features']), $k['imported'] ? 'Son yükleme ' . h(obUnixDate($k['imported'], 'd.m.Y')) : 'Henüz yüklenmedi')?>
</section>
<form method="get" class="toolbar">
  <input type="hidden" name="p" value="catalog">
  <label class="search-field"><?=icon('search')?><input class="input" name="q" value="<?=h($search)?>" placeholder="Modül, kasa kodu ya da model ara (örn. BCM, 5K, Golf)" aria-label="Kodlama verisinde ara"></label>
  <?=button('Ara', 'ghost')?>
  <div class="seg" role="group" aria-label="Görünüm">
    <a class="<?=$view === '' && $make === '' && $gid === '' && $search === '' ? 'on' : ''?>" href="/admin?p=catalog">Markalar</a>
    <a class="<?=$view === 'unmapped' ? 'on' : ''?>" href="/admin?p=catalog&amp;view=unmapped">Araca bağlı olmayan<?php if ($k['unmapped']): ?><em><?=nbNum($k['unmapped'])?></em><?php endif ?></a>
  </div>
</form>
<?php
if ($k['modules'] === 0) {
    card('Kodlama veritabanı boş');
    echo emptyState('Henüz modül yüklenmedi', 'Profilleri sunucuya yükle, sonra komut satırından: php bin/import.php --profiles=/yol/profiles. Uygulama yalnızca yüklenen araçları gösterir.');
    cardEnd();
}

if ($search !== '') {
    $like = '%' . addcslashes($search, '%_\\') . '%';
    $mods = q('SELECT m.id, m.ecu_module, m.profile_key, m.feature_count, m.can_address, m.can_response, m.writable, m.write_blocked_reason, p.make, p.series FROM modules m JOIN platforms p ON p.id=m.platform_id WHERE m.ecu_module LIKE ? OR m.profile_key LIKE ? OR p.series LIKE ? ORDER BY p.make, p.series, m.ecu_module LIMIT 200', [$like, $like, $like])->fetchAll();
    $gens = q('SELECT * FROM generations WHERE name LIKE ? OR model LIKE ? OR make LIKE ? OR vin_codes LIKE ? ORDER BY make, model, name LIMIT 50', [$like, $like, $like, $like])->fetchAll();
    if ($gens) {
        card('Araç modelleri', count($gens) . ' sonuç');
        tableView(['Model', 'Yıllar', 'VIN kodları', ''], $gens, function ($g) {
            echo '<td><b>' . h($g['make'] . ' ' . $g['name']) . '</b></td><td>' . h($g['years'] ?: '—') . '</td><td class="mono small">' . h($g['vin_codes'] ?: '—') . '</td><td class="end"><a class="btn small ghost" href="/admin?p=catalog&amp;g=' . h(rawurlencode((string)$g['id'])) . '">Aç</a></td>';
        });
        cardEnd();
    }
    card('ECU modülleri', count($mods) . ' sonuç' . (count($mods) === 200 ? ' (ilk 200)' : ''));
    tableView(['ECU modülü', 'Araç', ['Özellik', 'num'], 'Yazma', ''], $mods, function ($m) {
        $safety = obIsSafety((string)$m['ecu_module']);
        echo '<td><a href="/admin?p=module&amp;id=' . (int)$m['id'] . '"><b>' . h($m['ecu_module']) . '</b></a><small class="block muted mono">' . h($m['profile_key']) . '</small></td><td>' . h($m['make'] . ' ' . $m['series']) . '</td><td class="num">' . nbNum($m['feature_count']) . '</td>';
        echo '<td>' . ($safety ? pill('Güvenlik', 'bad') : ((int)$m['writable'] ? pill('Yazılabilir', 'good') : pill('Salt okunur', 'neutral'))) . '</td><td class="end"><a class="btn small ghost" href="/admin?p=module&amp;id=' . (int)$m['id'] . '">Özellikler</a></td>';
    }, 'Bu aramayla eşleşen modül yok.');
    cardEnd();
    return;
}

if ($gid !== '') {
    $g = q('SELECT * FROM generations WHERE id=?', [$gid])->fetch();
    if (!$g) { card(); echo emptyState('Araç modeli bulunamadı'); cardEnd(); return; }
    $platforms = q('SELECT p.* FROM platforms p JOIN generation_platforms gp ON gp.platform_id=p.id WHERE gp.generation_id=? ORDER BY p.series', [$gid])->fetchAll();
    $gq = '&amp;g=' . h(rawurlencode($gid));
    echo '<p><a class="crumb" href="/admin?p=catalog&amp;make=' . h(rawurlencode((string)$g['make'])) . '">' . icon('back') . ' ' . h($g['make']) . '</a></p>';
    echo '<div class="cols-2">';
    card($g['make'] . ' ' . $g['name'], ($g['years'] ? $g['years'] . ' · ' : '') . count($platforms) . ' platform');
    echo '<ul class="kv"><li><span>Kimlik</span><b class="mono">' . h($g['id']) . '</b></li><li><span>Model</span><b>' . h($g['model']) . '</b></li><li><span>Şasi numarası kodları</span><b class="mono">' . h($g['vin_codes'] ?: '—') . '</b></li><li><span>Genel profil</span><b>' . ((int)$g['generic'] ? 'Evet' : 'Hayır') . '</b></li></ul>';
    cardEnd();
    if ($canEdit) {
        card('Model bilgisi', 'Ad ve yıllar panelde, şasi numarası kodları uygulamanın aracı otomatik tanımasında kullanılır.');
        formStart('generation_save', 'stack'); hidden('generation_id', $gid);
        echo '<div class="grid-fields">'; field('Görünen ad', 'name', (string)$g['name'], 'text', ['required' => true, 'maxlength' => 120]); field('Yıllar', 'years', (string)$g['years'], 'text', ['maxlength' => 20, 'placeholder' => '2008–2013']); echo '</div>';
        field('Şasi numarası kodları', 'vin_codes', (string)$g['vin_codes'], 'text', ['mono' => true, 'maxlength' => 120, 'hint' => 'VIN\'in 7-8. hanesindeki model kodları, virgülle. Örn. 5K,1K']);
        echo '<div class="row-actions">' . button('Kaydet') . '</div>'; formEnd(); cardEnd();
    }
    echo '</div>';
    foreach ($platforms as $p) {
        $mods = q('SELECT * FROM modules WHERE platform_id=? ORDER BY ecu_module', [(int)$p['id']])->fetchAll();
        $unlink = '';
        if ($canEdit) { ob_start(); formStart('platform_unlink', 'inline'); hidden('platform_id', (int)$p['id']); hidden('generation_id', $gid); echo button('Bağlantıyı kaldır', 'ghost small danger-text', ['confirm' => $p['series'] . ' bu modelden ayrılsın mı? Uygulamada bu modelin kodlama listesinden çıkar.']); formEnd(); $unlink = (string)ob_get_clean(); }
        card($p['make'] . ' · ' . $p['series'], count($mods) . ' modül · ' . nbNum(array_sum(array_column($mods, 'feature_count'))) . ' özellik', '', $unlink);
        $moduleTable($mods, $gq);
        cardEnd();
    }
    if ($canEdit) {
        $candidates = q('SELECT p.id, p.make, p.series, (SELECT COUNT(*) FROM modules m WHERE m.platform_id=p.id) n FROM platforms p WHERE NOT EXISTS (SELECT 1 FROM generation_platforms gp WHERE gp.platform_id=p.id AND gp.generation_id=?) ORDER BY (SELECT COUNT(*) FROM generation_platforms gx WHERE gx.platform_id=p.id), p.make, p.series LIMIT 500', [$gid])->fetchAll();
        card('Platform bağla', 'Bu modele bir platform (kasa kodu) daha ekle; uygulamada bu modelin kodlama listesinde görünür.');
        formStart('platform_link', 'toolbar'); hidden('generation_id', $gid);
        $opts = [];
        foreach ($candidates as $c) $opts[(string)$c['id']] = $c['make'] . ' · ' . $c['series'] . ' (' . $c['n'] . ' modül)';
        selectField('Platform', 'platform_id', $opts, '');
        echo button('Bağla', 'primary', ['icon' => 'plus']); formEnd(); cardEnd();
    }
    if (!$platforms) { card(); echo emptyState('Bu modele bağlı platform yok', 'Uygulamada bu model seçilirse kodlama listesi boş görünür.'); cardEnd(); }
    return;
}

if ($view === 'unmapped') {
    $rows = q('SELECT p.*, (SELECT COUNT(*) FROM modules m WHERE m.platform_id=p.id) n, (SELECT COALESCE(SUM(feature_count),0) FROM modules m WHERE m.platform_id=p.id) f FROM platforms p WHERE NOT EXISTS (SELECT 1 FROM generation_platforms gp WHERE gp.platform_id=p.id) ORDER BY n DESC, p.make, p.series LIMIT 300')->fetchAll();
    $gens = [];
    foreach (q('SELECT id, make, name FROM generations ORDER BY make, name')->fetchAll() as $g) $gens[(string)$g['id']] = $g['make'] . ' ' . $g['name'];
    card('Araca bağlı olmayan platformlar', 'Bunlar uygulamanın araç listesinde görünmez; yalnızca şasi numarası tanındığında açılır. Bir modele bağlayınca listede de görünür.');
    tableView(['Platform', ['Modül', 'num'], ['Özellik', 'num'], ''], $rows, function ($p) use ($gens, $canEdit) {
        echo '<td><b>' . h($p['make']) . '</b> <span class="mono">' . h($p['series']) . '</span></td><td class="num">' . nbNum($p['n']) . '</td><td class="num">' . nbNum($p['f']) . '</td><td class="actions">';
        if ($canEdit && $gens) { formStart('platform_link', 'inline'); hidden('platform_id', (int)$p['id']); echo '<select class="input small" name="generation_id" aria-label="Araç modeli">'; foreach ($gens as $id => $name) echo '<option value="' . h($id) . '">' . h($name) . '</option>'; echo '</select> ' . button('Bağla', 'ghost small'); formEnd(); }
        echo '</td>';
    }, 'Bütün platformlar bir araca bağlı.');
    cardEnd();
    return;
}

if ($make !== '') {
    $rows = q('SELECT g.*, (SELECT COUNT(*) FROM generation_platforms gp WHERE gp.generation_id=g.id) platforms, (SELECT COUNT(*) FROM generation_platforms gp JOIN modules m ON m.platform_id=gp.platform_id WHERE gp.generation_id=g.id) modules FROM generations g WHERE g.make=? ORDER BY g.model, g.name', [$make])->fetchAll();
    echo '<p><a class="crumb" href="/admin?p=catalog">' . icon('back') . ' Markalar</a></p>';
    card($make, count($rows) . ' model');
    tableView(['Model', 'Yıllar', 'VIN kodları', ['Platform', 'num'], ['Modül', 'num'], ''], $rows, function ($g) {
        echo '<td><b>' . h($g['name']) . '</b><small class="block muted">' . h($g['model']) . '</small></td><td>' . h($g['years'] ?: '—') . '</td><td class="mono small">' . h($g['vin_codes'] ?: '—') . '</td>';
        echo '<td class="num">' . nbNum($g['platforms']) . '</td><td class="num">' . ((int)$g['modules'] ? nbNum($g['modules']) : pill('Boş', 'warn')) . '</td><td class="end"><a class="btn small ghost" href="/admin?p=catalog&amp;g=' . h(rawurlencode((string)$g['id'])) . '">Aç</a></td>';
    }, 'Bu markada model yok.');
    cardEnd();
    return;
}

$gensBy = array_column(q('SELECT make, COUNT(*) gens, COUNT(DISTINCT model) models FROM generations GROUP BY make')->fetchAll(), null, 'make');
$modsBy = array_column(q('SELECT t.make, COUNT(*) modules, COUNT(DISTINCT t.platform_id) platforms, COALESCE(SUM(t.feature_count),0) features FROM (SELECT DISTINCT g.make, m.id, m.platform_id, m.feature_count FROM generations g JOIN generation_platforms gp ON gp.generation_id=g.id JOIN modules m ON m.platform_id=gp.platform_id) t GROUP BY t.make')->fetchAll(), null, 'make');
$rows = [];
foreach ($gensBy as $mk => $g) $rows[] = ['make' => $mk, 'models' => (int)$g['models'], 'gens' => (int)$g['gens'], 'platforms' => (int)($modsBy[$mk]['platforms'] ?? 0), 'modules' => (int)($modsBy[$mk]['modules'] ?? 0), 'features' => (int)($modsBy[$mk]['features'] ?? 0)];
usort($rows, fn($a, $b) => $b['modules'] <=> $a['modules'] ?: strcmp($a['make'], $b['make']));
card('Markalar', 'Uygulamadaki araç seçimi bu listeden gelir.');
tableView(['Marka', ['Model', 'num'], ['Kasa / nesil', 'num'], ['Platform', 'num'], ['Modül', 'num'], ['Özellik', 'num'], ''], $rows, function ($r) {
    echo '<td><b>' . h($r['make']) . '</b></td><td class="num">' . nbNum($r['models']) . '</td><td class="num">' . nbNum($r['gens']) . '</td><td class="num">' . nbNum($r['platforms']) . '</td><td class="num strong">' . nbNum($r['modules']) . '</td><td class="num">' . nbNum($r['features']) . '</td>';
    echo '<td class="end"><a class="btn small ghost" href="/admin?p=catalog&amp;make=' . h(rawurlencode($r['make'])) . '">Aç</a></td>';
}, 'Araç listesi boş. php bin/import.php ile profilleri ve araç eşlemesini yükle.');
cardEnd();
