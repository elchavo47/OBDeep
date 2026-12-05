<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$edit = can('app_save');
$dis = $edit ? [] : ['disabled' => true];
?>
<div class="cols-2">
  <?php card('Bakım modu', 'Açıkken uygulama giriş ve kodlama yerine bu mesajı gösterir. Canlı veri ve arıza kodu okuma telefonda çalışmaya devam eder.');
  formStart('app_save', 'stack'); hidden('section', 'maintenance');
  echo toggle('Bakım modu', 'maintenance_mode', configBool('maintenance_mode'), 'Bütün kullanıcıları etkiler', 'Bakım modu bütün kullanıcılar için açılacak.');
  area('Kullanıcıya gösterilecek mesaj', 'maintenance_message', (string)configValue('maintenance_message', ''), $dis + ['maxlength' => 300]);
  if ($edit) echo '<div class="row-actions">' . button('Kaydet') . '</div>';
  formEnd(); cardEnd(); ?>

  <?php card('Kodlama', 'Bakım modunu açmadan yalnızca kodlamayı durdurur: girişler ve hesaplar çalışır, kodlama listesi açılmaz. Şüpheli bir modül ya da yanlış veri fark ettiğinde kullan.');
  formStart('app_save', 'stack'); hidden('section', 'coding');
  echo toggle('Kodlama açık', 'coding_enabled', configBool('coding_enabled', true), 'Kapatınca uygulama "kodlama şu an kapalı" der', 'Kodlama herkes için durdurulacak.');
  echo toggle('Doğrulanmamış modül yazımına izin ver', 'allow_unverified_writes', configBool('allow_unverified_writes'), 'Kapalıyken yalnızca araca uygun ya da doğrulanmış ayarlar yazılabilir (önerilir)', 'Doğrulanmamış modül sürümlerine de yazma açılacak; yanlış kodlama riski artar.');
  if ($edit) echo '<div class="row-actions">' . button('Kaydet') . '</div>';
  formEnd(); cardEnd(); ?>
</div>
<div class="cols-2">
  <?php card('Sürüm', 'Minimum sürümün altındaki uygulamalara güncelleme önerilir.');
  formStart('app_save', 'stack'); hidden('section', 'version');
  field('Minimum uygulama sürümü', 'min_app_version', (string)configValue('min_app_version', '1.0'), 'text', $dis + ['hint' => 'Örnek: 1.2 ya da 2.0.1']);
  if ($edit) echo '<div class="row-actions">' . button('Kaydet') . '</div>';
  formEnd(); cardEnd(); ?>

  <?php card('Yeni hesaplar', 'Uygulamadan kayıt olanlar ve panelden açılan hesaplar bu varsayılanlarla başlar. Cihaz sınırı her istekte sunucuda denetlenir.');
  formStart('app_save', 'stack'); hidden('section', 'accounts');
  echo toggle('Uygulamadan hesap oluşturma', 'registration_enabled', configBool('registration_enabled', true), 'Kapalıyken uygulama yalnızca giriş ekranını gösterir', 'Uygulamadan yeni hesap açılabilecek.');
  echo '<div class="grid-2">';
  selectField('Cihaz sınırı', 'default_max_devices', ['1' => '1 cihaz', '2' => '2 cihaz', '3' => '3 cihaz', '4' => '4 cihaz', '5' => '5 cihaz'], (string)(int)configValue('default_max_devices', 2));
  field('Deneme premiumu (gün)', 'new_user_premium_days', (string)(int)configValue('new_user_premium_days', 0), 'number', $dis + ['min' => 0, 'max' => 365, 'hint' => '0 ise yeni hesaplar premiumsuz başlar.']);
  echo '</div>';
  field('Destek e-postası', 'support_email', (string)configValue('support_email', ''), 'email', $dis);
  if ($edit) echo '<div class="row-actions">' . button('Kaydet') . '</div>';
  formEnd(); cardEnd(); ?>
</div>
<?php card('Uygulamanın uyduğu sınırlar', 'Kötüye kullanıma karşı sunucuda sabit; değiştirmek için config.php > limits.'); ?>
<ul class="kv">
  <?php $limits = (array)cfg('limits', []);
  foreach (['requests_per_minute_per_ip' => ['IP başına dakikalık istek', 120], 'module_lists_per_hour' => ['Saatlik modül listesi', 60], 'module_requests_per_minute' => ['Dakikalık modül isteği', 30], 'modules_per_day' => ['Günlük açılabilen modül', 60], 'platforms_per_day' => ['Günlük farklı araç platformu', 4], 'refusals_before_suspend' => ['Otomatik askıya almadan önceki ret', 25]] as $key => [$label, $default]): ?>
  <li><span><?=h($label)?></span><b><?=nbNum((int)($limits[$key] ?? $default))?></b></li>
  <?php endforeach ?>
</ul>
<?php cardEnd(); ?>
