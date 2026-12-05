<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$now = time();
$search = mb_substr(trim((string)($_GET['q'] ?? '')), 0, 80);
$status = (string)($_GET['status'] ?? '');
$sort = (string)($_GET['sort'] ?? 'new');
$where = ['1=1']; $args = [];
if ($search !== '') {
    $like = '%' . addcslashes(mb_strtolower($search), '%_\\') . '%';
    $where[] = '(u.login LIKE ? OR u.note LIKE ? OR u.id=?)';
    array_push($args, $like, $like, ctype_digit($search) ? (int)$search : 0);
}
$seen = '(SELECT MAX(d.last_seen) FROM devices d WHERE d.user_id=u.id)';
$filters = [
    'premium' => "u.premium_until>$now",
    'free' => "u.premium_until<=$now AND u.status='active'",
    'suspended' => "u.status<>'active'",
    'idle' => "COALESCE($seen,0)<" . ($now - 30 * 86400),
];
if (isset($filters[$status])) $where[] = $filters[$status];
$orders = ['new' => 'u.id DESC', 'seen' => 'seen IS NULL, seen DESC', 'opens' => 'opens DESC, u.id DESC', 'name' => 'u.login ASC'];
$sql = ' WHERE ' . implode(' AND ', $where);
$total = (int)q('SELECT COUNT(*) FROM users u' . $sql, $args)->fetchColumn();
$per = 30; $pn = max(1, (int)($_GET['n'] ?? 1)); $offset = ($pn - 1) * $per;
$rows = q("SELECT u.*, $seen seen, (SELECT COUNT(*) FROM devices d WHERE d.user_id=u.id AND d.revoked=0) devices, (SELECT COUNT(*) FROM module_access a WHERE a.user_id=u.id AND a.at>" . ($now - 30 * 86400) . ") opens FROM users u" . $sql . ' ORDER BY ' . ($orders[$sort] ?? $orders['new']) . " LIMIT $per OFFSET $offset", $args)->fetchAll();
$counts = [];
foreach ($filters as $k => $w) $counts[$k] = (int)q("SELECT COUNT(*) FROM users u WHERE $w")->fetchColumn();
$qs = fn(array $over) => h(http_build_query(array_filter(array_merge(['p' => 'users', 'q' => $search, 'status' => $status, 'sort' => $sort, 'n' => $pn], $over), fn($v) => $v !== '' && $v !== null)));
?>
<?php if (can('user_create')): ?>
<details class="disclosure create-user"<?=$total === 0 ? ' open' : ''?>>
  <summary class="btn primary"><?=icon('plus')?><span>Yeni kullanıcı</span></summary>
  <div class="disclosure-body">
  <?php card('Yeni kullanıcı', 'Uygulamada bu kullanıcı adı ve şifreyle giriş yapılır. Şifreyi kullanıcıya güvenli bir yoldan ilet.');
  formStart('user_create', 'grid-fields');
  field('Kullanıcı adı', 'login', '', 'text', ['required' => true, 'maxlength' => 120, 'autocomplete' => 'off', 'placeholder' => 'örn. ahmet.yilmaz', 'hint' => 'Küçük harf; harf, rakam ve . _ @ + - kullanılabilir.']);
  field('Şifre', 'password', '', 'password', ['required' => true, 'hint' => 'En az 12 karakter, harf ve rakam.']);
  $trial = (int)configValue('new_user_premium_days', 0);
  selectField('Premium', 'days', ['' => $trial ? "Genel ayar ($trial gün deneme)" : 'Genel ayar (premium yok)', 'none' => 'Premium yok', '30' => '1 ay', '90' => '3 ay', '180' => '6 ay', '365' => '1 yıl', '0' => 'Süresiz'], '');
  selectField('Cihaz sınırı', 'max_devices', ['1' => '1 cihaz', '2' => '2 cihaz', '3' => '3 cihaz', '4' => '4 cihaz', '5' => '5 cihaz'], (string)(int)configValue('default_max_devices', 2));
  field('Ekip notu', 'note', '', 'text', ['maxlength' => 255, 'wide' => true, 'hint' => 'Yalnızca panelde görünür; örn. müşteri adı ya da sipariş numarası.']);
  echo '<div class="row-actions wide">' . button('Hesabı aç', 'primary', ['icon' => 'plus']) . '</div>';
  formEnd(); cardEnd(); ?>
  </div>
</details>
<?php endif ?>
<form method="get" class="toolbar">
  <input type="hidden" name="p" value="users">
  <label class="search-field"><?=icon('search')?><input class="input" name="q" value="<?=h($search)?>" placeholder="Kullanıcı adı, not ya da numara" aria-label="Kullanıcı ara"></label>
  <div class="seg" role="group" aria-label="Durum">
    <?php foreach (['' => 'Tümü', 'premium' => 'Premium', 'free' => 'Premium değil', 'suspended' => 'Askıda', 'idle' => '30 gündür yok'] as $k => $v): ?>
    <a class="<?=$status === $k ? 'on' : ''?>" href="/admin?<?=$qs(['status' => $k, 'n' => 1])?>"><?=h($v)?><?php if ($k !== ''): ?><em><?=nbNum($counts[$k])?></em><?php endif ?></a>
    <?php endforeach ?>
  </div>
  <?php selectField('Sırala', 'sort', ['new' => 'En yeni', 'seen' => 'Son görülme', 'opens' => 'En çok modül açan', 'name' => 'Kullanıcı adı'], $sort); ?>
  <input type="hidden" name="status" value="<?=h($status)?>">
  <?=button('Uygula', 'ghost')?>
</form>
<?php
card(nbNum($total) . ' kullanıcı', $search !== '' ? '"' . $search . '" araması' : '');
tableView(['Kullanıcı', 'Üyelik', ['Cihaz', 'num'], ['Modül (30 gün)', 'num'], 'Son görülme', ''], $rows, function ($u) {
    echo '<td>' . userCell($u, (int)$u['id'], ($u['note'] ? mb_strimwidth((string)$u['note'], 0, 40, '…') . ' · ' : '') . '#' . $u['id']) . '</td>';
    echo '<td>' . ($u['status'] !== 'active' ? pill('Askıda', 'bad') : statusPill(obIsPremium($u) ? 'premium' : 'free')) . '<small class="muted block">' . h(obIsPremium($u) ? obPremiumText($u) : ((int)$u['premium_until'] > 0 ? obPremiumText($u) : '')) . '</small></td>';
    echo '<td class="num">' . nbNum($u['devices']) . ' / ' . (int)$u['max_devices'] . '</td><td class="num">' . nbNum($u['opens']) . '</td><td class="nowrap">' . h(obUnixAgo($u['seen'] !== null ? (int)$u['seen'] : null)) . '</td>';
    echo '<td class="end"><a class="btn small ghost" href="/admin?p=player&amp;id=' . (int)$u['id'] . '">Aç</a></td>';
}, $search !== '' ? 'Bu aramayla eşleşen kullanıcı yok.' : 'Henüz kullanıcı yok. "Yeni kullanıcı" ile ilk hesabı aç.');
?>
<nav class="pager">
  <span><?=nbNum(min($total, $offset + 1))?>–<?=nbNum(min($total, $offset + $per))?> / <?=nbNum($total)?></span>
  <?php if ($pn > 1): ?><a class="btn small ghost" href="/admin?<?=$qs(['n' => $pn - 1])?>"><?=icon('back')?> Önceki</a><?php endif ?>
  <?php if ($offset + $per < $total): ?><a class="btn small ghost" href="/admin?<?=$qs(['n' => $pn + 1])?>">Sonraki <?=icon('arrow')?></a><?php endif ?>
</nav>
<?php cardEnd(); ?>
