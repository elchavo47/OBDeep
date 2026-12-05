<?php
if (!defined('ROOT')) { http_response_code(404); exit; }
updateEngine();

$installed = hubInstalledVersion();
$backups = hubListBackups();
$history = hubHistory(8);
$zipOk = class_exists('ZipArchive');
$mb = fn($b) => round(((int)$b) / 1048576, 1) . ' MB';
$lastOk = null;
foreach ($history as $e) { if (in_array($e['event'] ?? '', ['updated', 'restored'], true)) { $lastOk = $e; break; } }

// Yüklenmiş ve bekleyen zip
$pending = null; $report = null; $pendingError = '';
if (!empty($_SESSION['update_pending'])) {
    $pendingId = (string)$_SESSION['update_pending'];
    try {
        $path = hubUploadPath($pendingId) . '.zip';
        if (is_file($path)) { $report = hubAnalyze($path); $pending = $pendingId; }
        else unset($_SESSION['update_pending']);
    } catch (Throwable $e) { $pendingError = $e->getMessage(); }
}
?>
<section class="kpis four">
  <?=kpi('Kurulu sürüm', (string)($installed ?? '?'), 'Backend (app/version.php)')?>
  <?=kpi('Son güncelleme', $lastOk ? (string)($lastOk['to'] ?? '?') : '—', $lastOk ? h((string)$lastOk['at']) : 'Panelden henüz güncelleme yapılmadı')?>
  <?=kpi('Kod yedeği', nbNum(count($backups)), 'Son ' . HUB_KEEP_BACKUPS . ' yedek saklanır', count($backups) ? 'good' : 'warn')?>
  <?=kpi('Zip desteği', $zipOk ? 'Var' : 'Yok', $zipOk ? 'Yükleme limiti: ' . h((string)ini_get('upload_max_filesize')) : 'PHP zip eklentisi kapalı', $zipOk ? '' : 'bad')?>
</section>

<?php if (!$zipOk): ?>
<p class="notice bad"><?=icon('alert')?><span>Sunucuda PHP zip eklentisi kapalı; panelden güncelleme çalışmaz. Hosting panelinden "zip" eklentisini aç ya da dosyaları FTP ile yükle.</span></p>
<?php elseif ($pending && $report): ?>
  <?php card('Yüklenen paket: ' . ($report['version'] ?? '?'), 'Henüz kurulmadı. Aşağıdaki özeti kontrol et.'); ?>
  <ul class="kv">
    <li><span>Proje</span><b><?=h($report['project_name'])?></b></li>
    <li><span>Sürüm</span><b><?=h((string)($report['installed'] ?? '?'))?> → <?=h((string)($report['version'] ?? '?'))?> <?=$report['direction'] === 'up' ? pill('Yeni', 'good') : ($report['direction'] === 'down' ? pill('Daha eski', 'warn') : pill('Aynı sürüm', 'neutral'))?></b></li>
    <li><span>Değişecek dosya</span><b><?=nbNum($report['changed'])?></b></li>
    <li><span>Eklenecek dosya</span><b><?=nbNum($report['added'])?></b></li>
    <li><span>Silinecek dosya</span><b><?=$report['removed'] ? pill(nbNum($report['removed']), 'warn') : '0'?></b></li>
    <li><span>Korunan (config, storage…)</span><b><?=nbNum($report['protected_skipped'])?> dosyaya dokunulmaz</b></li>
    <li><span>PHP dosyası</span><b><?=nbNum($report['php_files'])?> · sözdizimi hatasız</b></li>
  </ul>
  <?php foreach ($report['warnings'] as $w): ?><p class="notice warn"><?=icon('alert')?><span><?=h($w)?></span></p><?php endforeach ?>
  <?php if ($report['removed'] > 0): ?><p class="notice warn"><?=icon('alert')?><span>Zipte olmayan <?=nbNum($report['removed'])?> dosya silinecek. Bu işlem klasörleri pakete göre eşitler; yalnızca birkaç dosyalık parça paketse kurma, tam backend paketini kullan.</span></p><?php endif ?>
  <?php formStart('update_apply', 'stack'); hidden('upload_id', $pending); ?>
    <?php if ($report['direction'] === 'down'): ?><label class="field"><span class="field-label"><input type="checkbox" name="allow_downgrade" value="1"> Daha eski sürüme inmeyi onaylıyorum</span></label><?php endif ?>
    <p class="muted">Kurulumdan önce kod yedeği alınır. Site açılmazsa birkaç saniye içinde eski sürüme kendiliğinden dönülür. Veritabanı eksikleri ilk açılışta otomatik tamamlanır.</p>
    <?php passwordConfirm(); echo button('Güncellemeyi kur', 'primary', ['icon' => 'upload', 'confirm' => 'Sürüm ' . ($report['version'] ?? '?') . ' kurulsun mu? Önce yedek alınır.']); ?>
  <?php formEnd(); formStart('update_discard', 'inline'); echo button('Vazgeç, zip\'i sil', 'ghost small'); formEnd(); cardEnd(); ?>
<?php else: ?>
  <?php card('Yeni sürüm yükle', 'Tam backend paketini (zip) seç. Kurulmadan önce incelenir, hiçbir şey hemen değişmez.'); ?>
  <?php if ($pendingError): ?><p class="notice bad"><?=icon('alert')?><span><?=h($pendingError)?></span></p><?php endif ?>
  <?php formStart('update_upload', 'stack', ['files' => true]); ?>
    <label class="field"><span class="field-label">Backend zip dosyası</span><input class="input" type="file" name="zip" accept=".zip,application/zip" required><span class="field-hint">Örn. obdeep-backend-3.0.1.zip. config, storage ve private klasörlerine dokunulmaz.</span></label>
    <?=button('Yükle ve incele', 'primary', ['icon' => 'upload'])?>
  <?php formEnd(); cardEnd(); ?>
<?php endif ?>

<div class="cols-2">
  <?php card('Kod yedekleri', 'Her güncellemeden önce otomatik alınır. İstediğine dönebilirsin. Veritabanı yedeği Koruma ve yedek sayfasında.');  ?>
  <?php if ($zipOk) { formStart('update_backup', 'inline'); echo button('Şimdi yedek al', 'ghost small', ['icon' => 'download']); formEnd(); } ?>
  <?php tableView(['Yedek', 'Sürüm', ['', 'actions']], $backups, function ($b) use ($mb) {
      echo '<td>' . h($b['at']) . '<small class="block muted">' . h($mb($b['size'])) . ' · ' . h(['update' => 'güncelleme öncesi', 'restore' => 'geri dönüş öncesi', 'manual' => 'elle'][$b['label']] ?? $b['label']) . '</small></td>';
      echo '<td class="mono">' . h($b['version']) . '</td><td class="actions">';
      formStart('update_rollback', 'inline'); hidden('backup', $b['name']);
      echo '<input class="input small" type="password" name="confirm_password" placeholder="Şifren" autocomplete="current-password" required> ';
      echo button('Bu sürüme dön', 'ghost small danger-text', ['confirm' => $b['version'] . ' sürümüne dönülsün mü? Önce şu anki halin yedeği alınır.']); formEnd();
      echo '</td>';
  }, 'Henüz yedek yok. İlk güncellemede otomatik alınır.'); cardEnd(); ?>
  <?php card('Güncelleme geçmişi', 'Panelden ve kontrol botundan yapılanlar.'); ?>
  <?php tableView(['Zaman', 'Olay', 'Sürüm'], $history, function ($e) {
      $names = ['updated' => ['Güncellendi', 'good'], 'restored' => ['Geri dönüldü', 'neutral'], 'update_failed' => ['Başarısız (geri dönüldü)', 'bad']];
      [$label, $tone] = $names[$e['event'] ?? ''] ?? [(string)($e['event'] ?? '?'), 'neutral'];
      echo '<td class="nowrap">' . h((string)($e['at'] ?? '')) . '</td><td>' . pill($label, $tone) . '</td><td class="mono">' . h(trim((string)($e['from'] ?? '') . ' → ' . (string)($e['to'] ?? $e['version'] ?? ''), ' →')) . '</td>';
  }, 'Henüz kayıt yok.'); cardEnd(); ?>
</div>
