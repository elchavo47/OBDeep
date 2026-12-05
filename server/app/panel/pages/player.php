<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$uid = (int)($_GET['id'] ?? 0);
$u = obFindUser($uid);
if (!$u) { card(); echo emptyState('Kullanıcı bulunamadı', 'Numara yanlış olabilir ya da hesap silinmiş.') . '<p><a class="btn ghost" href="/admin?p=users">Kullanıcılara dön</a></p>'; cardEnd(); return; }
$now = time();
$isPrem = obIsPremium($u);
$devices = obUserDevices($uid);
$opens30 = (int)q('SELECT COUNT(*) FROM module_access WHERE user_id=? AND at>?', [$uid, $now - 30 * 86400])->fetchColumn();
$writes = q('SELECT state, COUNT(*) c FROM coding_operations WHERE user_id=? GROUP BY state', [$uid])->fetchAll();
$writeCount = array_sum(array_column($writes, 'c'));
$verified = (int)(array_column($writes, 'c', 'state')['verified'] ?? 0);
$plog = q('SELECT p.*,a.username admin_name FROM premium_log p LEFT JOIN admins a ON a.id=p.admin_id WHERE p.user_id=? ORDER BY p.id DESC LIMIT 20', [$uid])->fetchAll();
$opens = q('SELECT a.at, m.id module_id, m.ecu_module, p.make, p.series FROM module_access a JOIN modules m ON m.id=a.module_id JOIN platforms p ON p.id=a.platform_id WHERE a.user_id=? ORDER BY a.at DESC LIMIT 20', [$uid])->fetchAll();
$ops = q('SELECT o.*, m.ecu_module, p.make, p.series FROM coding_operations o LEFT JOIN modules m ON m.id=o.module_id LEFT JOIN platforms p ON p.id=m.platform_id WHERE o.user_id=? ORDER BY o.created_at DESC LIMIT 30', [$uid])->fetchAll();
$events = q('SELECT * FROM security_events WHERE user_id=? ORDER BY id DESC LIMIT 20', [$uid])->fetchAll();
$activeDevices = count(array_filter($devices, fn($d) => !(int)$d['revoked']));
$facts = [
    ['Üyelik', $isPrem ? 'Premium' : 'Premium değil'], ['Premium bitişi', obPremiumText($u)],
    ['Cihaz', $activeDevices . ' / ' . (int)$u['max_devices']], ['Açılan modül (30 gün)', nbNum($opens30)],
    ['ECU yazması', nbNum($writeCount) . ($writeCount ? ' · ' . nbNum($verified) . ' doğrulandı' : '')],
    ['Kayıt', obUnixDate((int)$u['created_at'], 'd.m.Y')], ['Son görülme', obUnixAgo($u['last_seen'] !== null ? (int)$u['last_seen'] : null)],
];
$labels = ['grant' => 'Premium açıldı', 'extend' => 'Premium uzatıldı', 'revoke' => 'Premium kapatıldı', 'trial' => 'Deneme verildi', 'expire' => 'Süresi doldu'];
?>
<section class="dossier">
  <div class="dossier-id">
    <?=avatarHtml(['username' => $u['login']], 'xl')?>
    <div>
      <h2><?=h($u['login'])?> <span class="muted">#<?=$uid?></span></h2>
      <p class="pills"><?=statusPill($isPrem ? 'premium' : 'free')?><?php if ($u['status'] !== 'active'): ?><?=pill('Askıda', 'bad')?><?php endif ?><?php if ($u['note']): ?><?=pill((string)$u['note'], 'neutral')?><?php endif ?></p>
      <?php if ($u['status'] !== 'active' && $u['ban_reason']): ?><p class="muted">Gerekçe: <?=h($u['ban_reason'])?></p><?php endif ?>
    </div>
  </div>
  <dl class="facts"><?php foreach ($facts as [$k, $v]): ?><div><dt><?=h($k)?></dt><dd><?=h($v)?></dd></div><?php endforeach ?></dl>
</section>

<div class="cols-2">
  <?php if (can('premium_grant')): card('Premium', $isPrem ? 'Açık. Süre eklersen mevcut bitişin üstüne eklenir.' : 'Premium olmadan uygulama kodlama listesini açmaz; teşhis ve canlı veri çalışır.'); ?>
    <?php formStart('premium_grant', 'stack'); hidden('user_id', $uid); ?>
    <div class="segmented" role="radiogroup" aria-label="Süre">
      <?php foreach ([7 => '1 hafta', 30 => '1 ay', 90 => '3 ay', 365 => '1 yıl', 0 => 'Süresiz'] as $d => $l): ?>
      <label><input type="radio" name="days" value="<?=$d?>"<?=$d === 30 ? ' checked' : ''?>><span><?=h($l)?></span></label>
      <?php endforeach ?>
    </div>
    <div class="btn-row"><?=button($isPrem ? 'Süre ekle' : 'Premium aç', 'primary', ['icon' => 'bolt'])?></div>
    <?php formEnd(); ?>
    <?php if ($isPrem): formStart('premium_revoke'); hidden('user_id', $uid); echo button('Premiumu kapat', 'danger ghost', ['confirm' => 'Premium hemen kapanacak. Emin misin?']); formEnd(); endif ?>
  <?php cardEnd(); endif ?>

  <?php card('Hesap'); ?>
    <?php if (can('user_devices')): formStart('user_devices', 'stack'); hidden('user_id', $uid);
    selectField('Cihaz sınırı', 'max_devices', ['1' => '1 cihaz', '2' => '2 cihaz', '3' => '3 cihaz', '4' => '4 cihaz', '5' => '5 cihaz'], (string)(int)$u['max_devices'], ['hint' => 'Aynı hesapla en fazla bu kadar telefon giriş yapabilir. Sınır dolunca yeni telefon "cihaz sınırı" hatası alır.']);
    echo '<div class="row-actions">' . button('Kaydet', 'ghost') . '</div>'; formEnd(); endif ?>
    <?php if (can('user_note')): formStart('user_note', 'stack'); hidden('user_id', $uid); field('Ekip notu', 'note', (string)$u['note'], 'text', ['maxlength' => 255, 'hint' => 'Yalnızca panelde görünür.']); echo '<div class="row-actions">' . button('Notu kaydet', 'ghost') . '</div>'; formEnd(); endif ?>
  <?php cardEnd(); ?>
</div>

<div class="cols-2 wide-left">
  <div class="stack">
  <?php card('Kodlama işlemleri', 'Son 30 · ECU\'ya yazılan, doğrulanan ve geri yüklenen değerler');
  tableView(['Araç ve modül', 'Özellik', 'Sonuç', 'Zaman'], $ops, function ($r) {
      [$label, $tone] = obOperationState((string)$r['state']);
      echo '<td><a class="track" href="/admin?p=module&amp;id=' . (int)$r['module_id'] . '"><span class="track-ph">' . icon('chip') . '</span><span><b>' . h($r['ecu_module'] ?? 'Silinmiş modül') . '</b><small class="block muted">' . h(trim(($r['make'] ?? '') . ' ' . ($r['series'] ?? ''))) . '</small></span></a></td>';
      echo '<td class="mono small">' . h($r['feature_id']) . ($r['is_restore'] ? ' ' . pill('Geri yükleme', 'accent') : '') . '</td><td>' . pill($label, $tone) . '</td><td class="nowrap">' . h(obUnixDate((int)$r['created_at'])) . '</td>';
  }, 'Bu hesapla henüz kodlama yapılmadı.');
  cardEnd(); ?>
  <?php card('Açtığı modüller', 'Son 20 · günlük sınır bunlardan sayılır');
  tableView(['Modül', 'Araç', 'Zaman'], $opens, function ($r) {
      echo '<td><a href="/admin?p=module&amp;id=' . (int)$r['module_id'] . '"><b>' . h($r['ecu_module']) . '</b></a></td><td>' . h($r['make'] . ' ' . $r['series']) . '</td><td class="nowrap">' . h(obUnixDate((int)$r['at'])) . '</td>';
  }, 'Henüz modül açmadı.');
  cardEnd(); ?>
  </div>
  <div class="stack">
    <?php card('Cihazlar', $activeDevices . ' / ' . (int)$u['max_devices'] . ' kullanımda');
    tableView(['Cihaz', 'Son kullanım', ''], $devices, function ($d) use ($uid) {
        echo '<td><span class="track"><span class="track-ph">' . icon('phone') . '</span><span><b>' . h($d['name'] !== '' ? $d['name'] : 'Adsız cihaz') . '</b>' . ((int)$d['revoked'] ? ' ' . pill('İptal', 'neutral') : '') . '<br><small class="muted mono">' . h(substr((string)$d['identifier'], 0, 8)) . '… · eklendi ' . h(obUnixDate((int)$d['created_at'], 'd.m.Y')) . '</small></span></span></td>';
        echo '<td class="nowrap">' . h(obUnixAgo((int)$d['last_seen'])) . '</td><td class="nowrap">';
        if (!(int)$d['revoked'] && can('user_logout_device')) { formStart('user_logout_device'); hidden('user_id', $uid); hidden('device_id', $d['id']); echo button('İptal et', 'ghost small', ['confirm' => ($d['name'] ?: 'Bu cihaz') . ' iptal edilsin mi? Oturumu kapanır ve cihaz sınırından düşer.']); formEnd(); }
        echo '</td>';
    }, 'Henüz giriş yapılmış cihaz yok.');
    if ($devices) {
        echo '<div class="btn-row">';
        if (can('user_logout_all')) { formStart('user_logout_all', 'inline'); hidden('user_id', $uid); echo button('Oturumları kapat', 'ghost small', ['confirm' => 'Kullanıcı bütün cihazlarda yeniden giriş yapmak zorunda kalacak.']); formEnd(); }
        if (can('user_reset_devices')) { formStart('user_reset_devices', 'inline'); hidden('user_id', $uid); echo button('Cihazları sıfırla', 'ghost small danger-text', ['confirm' => 'Bütün cihaz kayıtları silinsin mi? Kullanıcı yeni telefonuyla giriş yapabilir.']); formEnd(); }
        echo '</div>';
    }
    cardEnd(); ?>
    <?php card('Premium geçmişi');
    tableView(['İşlem', 'Kim', 'Zaman'], $plog, function ($p) use ($labels) { echo '<td>' . h($labels[$p['action']] ?? $p['action']) . ($p['days'] ? ' <small class="muted">' . (int)$p['days'] . ' gün</small>' : '') . '</td><td>' . h($p['admin_name'] ?? 'Sistem') . '</td><td class="nowrap">' . h(nbDate($p['created_at'])) . '</td>'; }, 'Kayıt yok.');
    cardEnd(); ?>
    <?php card('Güvenlik olayları');
    tableView(['Olay', 'Zaman'], $events, function ($e) {
        $tone = ['critical' => 'bad', 'warn' => 'warn'][$e['severity']] ?? 'info';
        echo '<td class="wrap">' . stateDot($tone === 'info' ? 'ok' : $tone) . ' ' . h($e['message']) . '</td><td class="nowrap">' . h(nbAgo($e['created_at'])) . '</td>';
    }, 'Olay yok.');
    cardEnd(); ?>
  </div>
</div>

<?php if (can('user_ban') || can('user_delete') || can('user_password')): card('Tehlikeli bölge', '', 'danger-zone'); ?>
  <div class="cols-2">
    <div class="stack">
    <?php if ($u['status'] !== 'active'): if (can('user_unban')): formStart('user_unban'); hidden('user_id', $uid); echo button('Hesabı yeniden aç', 'primary'); formEnd(); endif;
    elseif (can('user_ban')): formStart('user_ban', 'stack'); hidden('user_id', $uid); field('Askıya alma gerekçesi', 'reason', '', 'text', ['hint' => 'Yalnızca panelde görünür; uygulama "hesap askıda" der.']); echo '<div class="row-actions">' . button('Askıya al', 'danger', ['confirm' => 'Hesap askıya alınacak ve bütün cihazlardan çıkarılacak.']) . '</div>'; formEnd(); endif ?>
    <?php if (can('user_password')): formStart('user_password', 'stack'); hidden('user_id', $uid); field('Yeni şifre', 'new_password', '', 'password', ['required' => true, 'hint' => 'Açık oturumlar kapanır; kullanıcı yeni şifreyle girer.']); echo '<div class="row-actions">' . button('Şifreyi değiştir', 'ghost', ['icon' => 'key']) . '</div>'; formEnd(); endif ?>
    </div>
    <div>
    <?php if (can('user_delete')): formStart('user_delete', 'stack'); hidden('user_id', $uid); field('Onay için kullanıcı adını yaz', 'confirm_login', '', 'text', ['required' => true, 'autocomplete' => 'off']); passwordConfirm(); echo '<div class="row-actions">' . button('Hesabı kalıcı sil', 'danger', ['confirm' => 'Hesap, cihazları ve kodlama kayıtları silinecek. Bu geri alınamaz.']) . '</div>'; formEnd(); endif ?>
    </div>
  </div>
<?php cardEnd(); endif ?>
