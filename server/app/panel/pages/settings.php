<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
$base = rtrim((string)cfg('app.url'), '/');
$keys = []; try { $keys = obCrypto()->publicKeys(); } catch (Throwable $e) { nbReport($e); }
$pinned = isset($keys['signing']) && hash_equals(OB_APP_SIGNING_KEY, (string)$keys['signing']);
$cfgFile = (string)obConfigFile();
$legacyCfg = str_contains($cfgFile, '/private/config/');
$cronUrl = $base . '/cron?key=' . site('cron_key');
?>
<div class="cols-2">
  <?php card('Sunucu'); ?>
  <ul class="kv">
    <li><span>Sürüm</span><b><?=h(boxVersion())?></b></li>
    <li><span>Veritabanı şeması</span><b><?=h(site('schema_version', '?'))?></b></li>
    <li><span>PHP</span><b><?=h(PHP_VERSION)?></b></li>
    <li><span>Veritabanı</span><b><?=h((string)q('SELECT VERSION()')->fetchColumn())?></b></li>
    <li><span>API adresi</span><b class="mono"><?=h($base . '/api/v1')?></b></li>
    <li><span>Sağlık kontrolü</span><b class="mono"><?=h($base . '/health')?></b></li>
    <li><span>Saat dilimi</span><b><?=h(date_default_timezone_get())?> · <?=date('d.m.Y H:i')?></b></li>
    <li><span>Ayar dosyası</span><b class="mono"><?=h($legacyCfg ? 'private/config/config.php (2.x yeri)' : 'config/config.php')?></b></li>
  </ul>
  <?php if ($legacyCfg && $admin['role'] === 'admin'): formStart('config_migrate', 'stack'); ?>
    <p class="notice info"><?=icon('info')?><span>Ayarlar 2.x'in gizli klasöründen okunuyor. Taşıyınca anahtarlar aynen kalır; sonra eski private klasörünü ve locate.php dosyasını silebilirsin.</span></p>
    <?php passwordConfirm(); echo button('Ayar dosyasını taşı', 'ghost', ['icon' => 'upload', 'confirm' => 'Ayarlar config/config.php dosyasına yazılsın mı?']); ?>
  <?php formEnd(); endif ?>
  <?php cardEnd(); ?>

  <?php card('Kodlama anahtarları', 'Uygulama ile sunucu arasındaki şifreli ve imzalı zarfların açık anahtarları. Özel anahtarlar yalnızca config.php içindedir; panel göstermez.', '', $pinned ? pill('Uygulamayla eşleşiyor', 'good') : pill('Eşleşmiyor', 'bad')); ?>
  <ul class="kv">
    <li><span>İmza (Ed25519)</span><b class="mono small"><?=h((string)($keys['signing'] ?? '—'))?></b></li>
    <li><span>Uygulamadaki sabit</span><b class="mono small"><?=h(OB_APP_SIGNING_KEY)?></b></li>
    <li><span>Anahtar değişimi (X25519)</span><b class="mono small"><?=h((string)($keys['exchange'] ?? '—'))?></b></li>
  </ul>
  <?php if (!$pinned): ?><p class="notice bad"><?=icon('alert')?><span>İmza anahtarı uygulamadakiyle aynı değil; uygulama bu sunucudan gelen kodlama yanıtlarını reddeder. Eski config.php dosyasındaki keys bölümünü geri koy.</span></p><?php endif ?>
  <?php cardEnd(); ?>
</div>

<div class="cols-2">
  <?php card('Zamanlanmış görev', 'Temizlik, premium süreleri, günlük yedek ve gece güvenlik taraması. Hosting panelinde 5 dakikada bir çağrılmalı.'); ?>
  <ul class="kv">
    <li><span>Son çalışma (cron)</span><b><?=h(site('cron_real_run') ? nbAgo(site('cron_real_run')) : 'hiç')?></b></li>
    <li><span>Son çalışma (trafikle)</span><b><?=h(site('cron_lazy_run') ? nbAgo(site('cron_lazy_run')) : 'hiç')?></b></li>
  </ul>
  <?php if ($admin['role'] === 'admin'): field('Cron adresi', 'cron_url', $cronUrl, 'text', ['readonly' => true, 'mono' => true, 'wide' => true, 'hint' => 'Hosting > Cron Jobs: */5 * * * * curl -s "' . $cronUrl . '" > /dev/null']); ?>
  <div class="btn-row">
    <?php formStart('cron_run', 'inline'); echo button('Şimdi çalıştır', 'ghost small', ['icon' => 'refresh']); formEnd(); ?>
    <?php formStart('cron_key_regen', 'inline'); echo button('Adresi yenile', 'ghost small danger-text', ['confirm' => 'Eski cron adresi çalışmaz; hosting panelindeki görevi güncellemen gerekir.']); formEnd(); ?>
  </div>
  <?php endif ?>
  <?php cardEnd(); ?>

  <?php card('Komut satırı araçları', 'SSH ya da hosting terminalinden, sitenin klasöründe çalıştırılır.'); ?>
  <ul class="steps compact">
    <li><b>php bin/import.php --profiles=/yol/profiles</b><span>Kodlama profillerini (JSON) şifreleyip veritabanına yükler; araç eşlemesi data/vehicle_map.json'dan gelir.</span></li>
    <li><b>php bin/account.php</b><span>Komut satırından uygulama hesabı açar ya da premium verir.</span></li>
    <li><b>php bin/unlock.php</b><span>Panel IP kısıtında dışarıda kalırsan kısıtı kaldırır.</span></li>
  </ul>
  <?php cardEnd(); ?>
</div>
<?php card('Güncelleme nasıl yapılır', 'Yeni bir backend paketi geldiğinde.', '', '<a class="btn primary small" href="/admin?p=update">' . icon('upload') . '<span>Panelden güncelle</span></a>'); ?>
<ol class="steps">
  <li><b>Kolay yol: Güncelleme sayfasından zip'i yükle.</b><span>Paket incelenir, kod yedeği alınır, site açılmazsa eski sürüme kendiliğinden dönülür.</span></li>
  <li><b>Ya da zip'i sitenin klasörüne çıkar, üzerine yaz.</b><span>config, storage ve private klasörleri pakette yok; dokunulmaz.</span></li>
  <li><b>Paneli aç.</b><span>Veritabanında eksik olan tablo, sütun ve ayarlar ilk açılışta otomatik oluşturulur. Ne yapıldığı bir pencerede gösterilir.</span></li>
  <li><b>Güvenlik durumuna bak.</b><span>"Şimdi tara" ile gizli dosyaların dışarıya kapalı olduğunu doğrula.</span></li>
</ol>
<?php cardEnd(); ?>
