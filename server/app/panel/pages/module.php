<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$m = obModule((int)($_GET['id'] ?? 0));
if (!$m) { card(); echo emptyState('Modül bulunamadı', 'Kodlama verisi yeniden yüklenmiş olabilir.') . '<p><a class="btn ghost" href="/admin?p=catalog">Araçlar ve modüller</a></p>'; cardEnd(); return; }
$canEdit = $admin['role'] === 'admin';
$safety = obIsSafety((string)$m['ecu_module']);
try { $data = obModuleData($m); $broken = ''; } catch (Throwable $e) { nbReport($e, 'Modül açılamadı'); $data = ['features' => []]; $broken = 'Modül verisi açılamadı. Sunucunun depolama anahtarı veriyi yükleyen anahtarla aynı olmalı (config.php > keys > storage).'; }
$features = array_values((array)($data['features'] ?? []));
$categories = json_decode((string)$m['categories'], true) ?: [];
$catLabel = fn(string $c) => (string)($categories[$c]['label'] ?? ($c !== '' ? $c : 'Diğer'));
$search = mb_substr(trim((string)($_GET['q'] ?? '')), 0, 60);
$cat = (string)($_GET['c'] ?? '');
$list = array_filter($features, function ($f) use ($search, $cat) {
    if ($cat !== '' && (string)($f['category'] ?? '') !== $cat) return false;
    if ($search === '') return true;
    $hay = mb_strtolower(($f['label'] ?? '') . ' ' . ($f['id'] ?? '') . ' ' . ($f['description'] ?? '') . ' ' . (obCondition($f)['did'] ?? ''));
    return str_contains($hay, mb_strtolower($search));
});
$per = 60; $total = count($list); $pn = max(1, (int)($_GET['n'] ?? 1)); $offset = ($pn - 1) * $per;
$page = array_slice($list, $offset, $per);
$writable = array_filter($features, fn($f) => obFeatureWritable($m, $f));
$generations = q('SELECT g.id, g.make, g.name FROM generations g JOIN generation_platforms gp ON gp.generation_id=g.id WHERE gp.platform_id=? ORDER BY g.make, g.name', [(int)$m['platform_id']])->fetchAll();
$edits = q('SELECT e.*, a.username FROM feature_edits e LEFT JOIN admins a ON a.id=e.admin_id WHERE e.module_id=? ORDER BY e.id DESC LIMIT 30', [(int)$m['id']])->fetchAll();
$usage = (int)q('SELECT COUNT(*) FROM module_access WHERE module_id=? AND at>?', [(int)$m['id'], time() - 30 * 86400])->fetchColumn();
$writes = (int)q('SELECT COUNT(*) FROM coding_operations WHERE module_id=?', [(int)$m['id']])->fetchColumn();
$qs = fn(array $over) => h(http_build_query(array_filter(array_merge(['p' => 'module', 'id' => (int)$m['id'], 'q' => $search, 'c' => $cat, 'n' => $pn], $over), fn($v) => $v !== '' && $v !== null)));
$facts = [
    ['Araç', $m['make'] . ' · ' . $m['series']], ['Profil', (string)$m['profile_key']],
    ['CAN adresi', trim(($m['can_address'] ?? '—') . ($m['can_response'] ? ' → ' . $m['can_response'] : ''))], ['Adresleme', (string)($m['addressing'] ?: '—')],
    ['Özellik', nbNum(count($features)) . ' · ' . nbNum(count($writable)) . ' yazılabilir'], ['Kullanım (30 gün)', nbNum($usage) . ' açılış · ' . nbNum($writes) . ' yazma'],
];
?>
<section class="dossier">
  <div class="dossier-id">
    <span class="avatar xl module-mark"><?=icon('chip')?></span>
    <div>
      <h2><?=h($m['ecu_module'])?> <span class="muted">#<?=(int)$m['id']?></span></h2>
      <p class="pills"><?=$safety ? pill('Güvenlik modülü: salt okunur', 'bad') : ((int)$m['writable'] ? pill('Yazmaya açık', 'good') : pill('Salt okunur', 'neutral'))?><?php foreach ($generations as $g): ?><a class="pill info" href="/admin?p=catalog&amp;g=<?=h(rawurlencode((string)$g['id']))?>"><?=h($g['make'] . ' ' . $g['name'])?></a><?php endforeach ?></p>
      <?php if ($m['write_blocked_reason']): ?><p class="muted">Not: <?=h($m['write_blocked_reason'])?></p><?php endif ?>
    </div>
  </div>
  <dl class="facts"><?php foreach ($facts as [$k, $v]): ?><div><dt><?=h($k)?></dt><dd><?=h($v)?></dd></div><?php endforeach ?></dl>
</section>
<?php if ($broken !== ''): ?><p class="notice bad"><?=icon('alert')?><span><?=h($broken)?></span></p><?php endif ?>

<?php if ($canEdit): ?>
<div class="cols-2">
  <?php card('Yazma izni', $safety ? 'Hava yastığı, fren, ESP ve direksiyon modülleri güvenlik nedeniyle her zaman salt okunur; sunucu bu modüllere yazma isteğini reddeder.' : 'Kapalıyken uygulama bu modülün özelliklerini yalnızca okur. Açıkken yazma; yedek, ön koşul ve doğrulama adımlarıyla yapılır.');
  formStart('module_save', 'stack'); hidden('module_id', (int)$m['id']);
  echo $safety ? '<p class="notice warn">' . icon('lock') . '<span>Bu modül salt okunur kalır.</span></p>' : toggle('Yazmaya açık', 'writable', (bool)(int)$m['writable'], 'Uygulamada "Yaz" düğmesi görünür.', 'Bu modülün özelliklerine yazma açılacak.');
  field('Not', 'write_blocked_reason', (string)$m['write_blocked_reason'], 'text', ['maxlength' => 60, 'hint' => 'Örn. "SFD kilidi: üretici yetkisi gerekir". Panelde görünür.']);
  if (!$safety) field('Login kodu', 'login_code', (string)($m['login_code'] ?? ''), 'text', ['maxlength' => 6, 'inputmode' => 'numeric', 'placeholder' => (string)(\OBDeep\Coding::loginCode(['ecu_module' => $m['ecu_module'], 'make' => $m['make'] ?? '']) ?? ''), 'hint' => 'Uygulama yazmadan önce bu kodla güvenlik erişimi açar ve kullanıcıya hazır gösterir. Boşsa VAG için bilinen kod (31347 / 20103) kullanılır.']);
  echo '<div class="row-actions">' . button('Kaydet') . '</div>'; formEnd(); cardEnd(); ?>
  <?php card('Düzenleme geçmişi', 'Bu modülde panelden yapılan son değişiklikler');
  tableView(['Alan', 'Eski → yeni', 'Kim', 'Zaman'], $edits, function ($e) {
      echo '<td><b>' . h($e['field']) . '</b><small class="block muted mono">' . h($e['feature_id']) . '</small></td><td class="mono small wrap">' . h(($e['old_value'] !== '' ? $e['old_value'] : '∅') . ' → ' . ($e['new_value'] !== '' ? $e['new_value'] : '∅')) . '</td><td>' . h($e['username'] ?? 'sistem') . '</td><td class="nowrap">' . h(nbAgo($e['created_at'])) . '</td>';
  }, 'Henüz düzenleme yok.');
  cardEnd(); ?>
</div>
<?php endif ?>

<form method="get" class="toolbar">
  <input type="hidden" name="p" value="module"><input type="hidden" name="id" value="<?=(int)$m['id']?>">
  <label class="search-field"><?=icon('search')?><input class="input" name="q" value="<?=h($search)?>" placeholder="Özellik adı, kimliği ya da DID" aria-label="Özellik ara"></label>
  <?php $cats = ['' => 'Bütün kategoriler']; foreach ($features as $f) { $c = (string)($f['category'] ?? ''); $cats[$c] = $catLabel($c); } selectField('Kategori', 'c', $cats, $cat); ?>
  <?=button('Uygula', 'ghost')?>
</form>
<?php card(nbNum($total) . ' özellik', $canEdit ? 'Satırdaki "Düzenle" ile DID, bayt sırası, bit maskesi ve değerleri değiştir. Kayıt şifreli olarak yeniden yazılır.' : 'Değerler uygulamanın ECU\'ya yazacağı ham baytlardır.');
$kinds = OB_VALUE_KINDS;
tableView(['Özellik', 'Tür', 'DID', ['Bayt', 'num'], 'Maske', 'Açık / kapalı', ''], $page, function ($f) use ($m, $canEdit, $kinds, $catLabel) {
    $c = obCondition($f);
    $w = obFeatureWritable($m, $f);
    echo '<td class="wrap"><b>' . h($f['label'] ?? $f['id'] ?? '?') . '</b><small class="block muted">' . h($catLabel((string)($f['category'] ?? ''))) . ' · <span class="mono">' . h((string)($f['id'] ?? '')) . '</span></small>' . (!empty($f['description']) ? '<small class="block muted">' . h(mb_strimwidth((string)$f['description'], 0, 140, '…')) . '</small>' : '') . '</td>';
    echo '<td>' . pill($kinds[$f['value_kind'] ?? ''] ?? (string)($f['value_kind'] ?? '?'), $w ? 'info' : 'neutral') . '</td>';
    echo '<td class="mono">' . h((string)($c['did'] ?? '—')) . '</td><td class="num mono">' . h(isset($c['byte_index']) ? (string)$c['byte_index'] : '—') . '</td><td class="mono">' . h((string)($c['bit_mask'] ?? '—')) . '</td>';
    echo '<td class="mono small">' . h((string)($c['value_on'] ?? '—') . ' / ' . (string)($c['value_off'] ?? '—')) . (!empty($c['values']) && is_array($c['values']) ? '<small class="block muted">' . count($c['values']) . ' seçenek</small>' : '') . '</td><td class="end">';
    if ($canEdit) {
        echo '<details class="pop"><summary class="btn small ghost">Düzenle</summary><div class="pop-body wide-pop">';
        formStart('feature_save', 'stack'); hidden('module_id', (int)$m['id']); hidden('feature_id', (string)($f['id'] ?? ''));
        field('Görünen ad', 'label', (string)($f['label'] ?? ''), 'text', ['required' => true, 'maxlength' => 120]);
        area('Açıklama', 'description', (string)($f['description'] ?? ''), ['rows' => 2, 'maxlength' => 600]);
        echo '<div class="grid-fields">';
        selectField('Değer türü', 'value_kind', $kinds, (string)($f['value_kind'] ?? 'enum'));
        field('Kategori', 'category', (string)($f['category'] ?? ''), 'text', ['maxlength' => 40]);
        field('DID (2 bayt)', 'did', (string)($c['did'] ?? ''), 'text', ['mono' => true, 'maxlength' => 6, 'placeholder' => '0600', 'hint' => 'Okuma: 22 + DID, yazma: 2E + DID.']);
        field('Bayt sırası', 'byte_index', isset($c['byte_index']) ? (string)$c['byte_index'] : '', 'number', ['min' => 0, 'max' => 255, 'hint' => 'Okunan veri bloğunda 0\'dan başlayan sıra.']);
        field('Bit maskesi', 'bit_mask', (string)($c['bit_mask'] ?? ''), 'text', ['mono' => true, 'maxlength' => 4, 'placeholder' => 'FF', 'hint' => 'Tek bayt; yalnızca bu bitler değişir.']);
        field('Açık değeri', 'value_on', (string)($c['value_on'] ?? ''), 'text', ['mono' => true, 'maxlength' => 24, 'placeholder' => '01']);
        field('Kapalı değeri', 'value_off', (string)($c['value_off'] ?? ''), 'text', ['mono' => true, 'maxlength' => 24, 'placeholder' => '00']);
        echo '</div><p class="muted small">Değişiklik bu modülü açan bütün kullanıcılara bir sonraki açılışta gider. Yanlış bayt ya da maske aracın ayarını bozabilir; emin değilsen değiştirme.</p>';
        echo button('Kaydet', 'primary', ['confirm' => 'Kodlama verisi değişecek. Bayt sırası ve maskeyi kontrol ettin mi?']); formEnd();
        echo '</div></details>';
    }
    echo '</td>';
}, $search !== '' || $cat !== '' ? 'Bu filtreyle özellik yok.' : 'Bu modülde özellik yok.');
?>
<nav class="pager">
  <span><?=nbNum(min($total, $offset + 1))?>–<?=nbNum(min($total, $offset + $per))?> / <?=nbNum($total)?></span>
  <?php if ($pn > 1): ?><a class="btn small ghost" href="/admin?<?=$qs(['n' => $pn - 1])?>"><?=icon('back')?> Önceki</a><?php endif ?>
  <?php if ($offset + $per < $total): ?><a class="btn small ghost" href="/admin?<?=$qs(['n' => $pn + 1])?>">Sonraki <?=icon('arrow')?></a><?php endif ?>
</nav>
<?php cardEnd(); ?>
