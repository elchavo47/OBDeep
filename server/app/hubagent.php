<?php
/**
 * AYD Works Kontrol Botu — site ajanı (NeonBreak, Box ve OBDeep'te aynı dosya).
 *
 * index.php '/_hub/agent' isteğini uygulama yüklenmeden ÖNCE buraya yollar; böylece ajan, uygulama kodu
 * bozulsa bile çalışır. Her başarılı çağrıda kendini storage/hub/agent.php'ye kopyalar: app/ klasörü
 * tamamen bozulursa bot "?rescue=1" ile bu kopyayı çağırıp yedeğe geri döner.
 *
 * Güvenlik: her istek paneldeki "Kontrol botu" anahtarıyla HMAC-SHA256 imzalıdır; zaman damgası ±120 sn,
 * aynı istek ikinci kez kabul edilmez. Anahtar yoksa ajan tamamen kapalıdır (404).
 *
 * Güncelleme güvenliği: zip'in doğru projeye ait olduğu, temel dosyaların varlığı, her PHP dosyasının
 * sözdizimi, site dışına dosya yazma girişimi ve sürüm kontrol edilir; config/storage/uploads/logs'a
 * asla yazılmaz (yalnızca eksik iskelet dosyaları eklenir). OBDeep'te 2.x'in private klasörü (eski ayarlar) de korunur. Kurmadan önce kod yedeklenir, kurduktan sonra
 * site kendini test eder; açılmazsa saniyeler içinde eski sürüme döner.
 */
declare(strict_types=1);

const HUB_AGENT_VERSION = '1.0.1';
const HUB_PROTECTED = ['config', 'storage', 'uploads', 'logs', 'private'];
const HUB_KEEP_BACKUPS = 6;

if (!defined('HUB_SITE_ROOT')) define('HUB_SITE_ROOT', dirname(__DIR__));
// Ajan uygulamadan önce çalışır; yedek/geçmiş saatleri sunucunun varsayılanına (çoğu zaman UTC) kaymasın.
date_default_timezone_set('Europe/Istanbul');
define('HUB_DIR', HUB_SITE_ROOT . '/storage/hub');

function hubOut(array $data, int $code = 200): never {
    http_response_code($code);
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    echo json_encode($data, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
    exit;
}

function hubFail(string $message, int $code = 400): never { hubOut(['ok' => false, 'error' => $message], $code); }

function hubEnsureDir(string $dir): void {
    if (!is_dir($dir) && !@mkdir($dir, 0750, true) && !is_dir($dir)) throw new RuntimeException('Klasör oluşturulamadı: ' . basename($dir));
    if (!is_file(HUB_DIR . '/.htaccess') && is_dir(HUB_DIR)) @file_put_contents(HUB_DIR . '/.htaccess', "Require all denied\n");
}

function hubKey(): ?string {
    $file = HUB_DIR . '/key.php';
    if (!is_file($file)) return null;
    $data = @include $file;
    $key = is_array($data) ? (string)($data['key'] ?? '') : '';
    return strlen($key) >= 40 ? $key : null;
}

/** Projeyi kök klasördeki işaret dosyalarından tanır. */
function hubProjectOf(callable $exists): ?string {
    if ($exists('app/board.php') && $exists('app/league.php')) return 'neonbreak';
    if ($exists('app/box.php') && $exists('app/store.php')) return 'box';
    if ($exists('app/obdeep.php') && $exists('app/lib/Coding.php')) return 'obdeep';
    return null;
}

function hubProjectName(?string $project): string {
    return ['neonbreak' => 'NeonBreak', 'box' => 'Box', 'obdeep' => 'OBDeep'][$project ?? ''] ?? 'Bilinmeyen';
}

function hubVersionFrom(string $source): ?string {
    return preg_match("/return\\s+'([0-9]+(?:\\.[0-9]+){1,3})'/", $source, $m) ? $m[1] : null;
}

function hubInstalledVersion(): ?string {
    $file = HUB_SITE_ROOT . '/app/version.php';
    return is_file($file) ? hubVersionFrom((string)file_get_contents($file)) : null;
}

function hubSiteUrl(): string {
    $configFile = is_file(HUB_SITE_ROOT . '/config/config.php') ? HUB_SITE_ROOT . '/config/config.php' : HUB_SITE_ROOT . '/private/config/config.php';
    $config = is_file($configFile) ? (@include $configFile) : [];
    $url = is_array($config) ? (string)($config['app']['url'] ?? '') : '';
    if ($url === '') {
        $host = preg_replace('/[^A-Za-z0-9.:-]/', '', (string)($_SERVER['HTTP_HOST'] ?? 'localhost'));
        $url = 'https://' . $host;
    }
    return rtrim($url, '/');
}

// ----------------------------------------------------------------------------------------------
// İmza doğrulama
// ----------------------------------------------------------------------------------------------

function hubVerifiedRequest(): array {
    $key = hubKey();
    if ($key === null) { http_response_code(404); exit; }
    if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') hubFail('POST gerekli.', 405);
    $raw = (string)file_get_contents('php://input', false, null, 0, 6 * 1024 * 1024);
    $sig = (string)($_SERVER['HTTP_X_HUB_SIGNATURE'] ?? '');
    if ($sig === '' || !hash_equals(hash_hmac('sha256', $raw, $key), $sig)) { usleep(250000); hubFail('İmza geçersiz.', 401); }
    $req = json_decode($raw, true);
    if (!is_array($req)) hubFail('İstek okunamadı.');
    $ts = (int)($req['ts'] ?? 0);
    if (abs(time() - $ts) > 120) hubFail('İsteğin süresi geçmiş (saat farkı).', 401);
    $nonce = preg_replace('/[^a-f0-9]/', '', (string)($req['nonce'] ?? ''));
    if (strlen($nonce) < 16) hubFail('İstek kimliği eksik.', 401);
    hubEnsureDir(HUB_DIR);
    $file = HUB_DIR . '/nonces.json';
    $fp = fopen($file, 'c+');
    if ($fp) {
        flock($fp, LOCK_EX);
        $seen = json_decode((string)stream_get_contents($fp), true) ?: [];
        $now = time();
        $seen = array_filter($seen, fn($t) => $t > $now - 600);
        if (isset($seen[$nonce])) { flock($fp, LOCK_UN); fclose($fp); hubFail('Bu istek zaten işlendi.', 409); }
        $seen[$nonce] = $now;
        ftruncate($fp, 0); rewind($fp); fwrite($fp, json_encode($seen));
        flock($fp, LOCK_UN); fclose($fp);
    }
    return $req;
}

// ----------------------------------------------------------------------------------------------
// Zip inceleme
// ----------------------------------------------------------------------------------------------

/** Zip'teki girişleri okur; tek bir üst klasörün içindeyse (ör. "src/") o önek atılır. */
function hubZipEntries(ZipArchive $zip): array {
    $names = [];
    for ($i = 0; $i < $zip->numFiles; $i++) {
        $stat = $zip->statIndex($i);
        if (!$stat) continue;
        $name = str_replace('\\', '/', (string)$stat['name']);
        if ($name === '' || str_starts_with($name, '__MACOSX/') || basename($name) === '.DS_Store') continue;
        $names[] = ['index' => $i, 'name' => $name, 'size' => (int)$stat['size']];
    }
    $prefix = '';
    $tops = array_unique(array_map(fn($e) => explode('/', $e['name'])[0], $names));
    if (count($tops) === 1) {
        $only = reset($tops);
        $hasRootFile = (bool)array_filter($names, fn($e) => $e['name'] === $only);
        if (!$hasRootFile && !in_array($only, ['app', 'assets'], true)) $prefix = $only . '/';
    }
    $out = [];
    foreach ($names as $e) {
        $rel = $prefix !== '' ? substr($e['name'], strlen($prefix)) : $e['name'];
        if ($rel === '' || $rel === false) continue;
        $out[] = ['index' => $e['index'], 'rel' => $rel, 'dir' => str_ends_with($rel, '/'), 'size' => $e['size'], 'orig' => $e['name']];
    }
    return $out;
}

function hubSafeRel(string $rel): bool {
    if ($rel === '' || str_starts_with($rel, '/') || preg_match('#(^|/)\.\.(/|$)#', $rel) || str_contains($rel, "\0") || preg_match('/^[A-Za-z]:/', $rel)) return false;
    return true;
}

function hubIsSymlink(ZipArchive $zip, int $index): bool {
    $opsys = 0; $attr = 0;
    if (!$zip->getExternalAttributesIndex($index, $opsys, $attr)) return false;
    return $opsys === ZipArchive::OPSYS_UNIX && ((($attr >> 16) & 0170000) === 0120000);
}

function hubLint(string $source): ?string {
    try {
        token_get_all($source, TOKEN_PARSE);
        return null;
    } catch (ParseError $e) {
        return 'satır ' . $e->getLine() . ': ' . mb_substr($e->getMessage(), 0, 160);
    } catch (Throwable $e) {
        return mb_substr($e->getMessage(), 0, 160);
    }
}

/** Zip'i baştan sona inceler; kurulabilir mi, ne değişecek? Hiçbir dosyaya yazmaz. */
function hubAnalyze(string $zipPath, bool $isBackup = false): array {
    if (!class_exists('ZipArchive')) throw new RuntimeException('Sunucuda PHP zip eklentisi yok.');
    $zip = new ZipArchive();
    if ($zip->open($zipPath) !== true) throw new RuntimeException('Zip açılamadı ya da bozuk.');
    $problems = []; $warnings = [];
    $entries = hubZipEntries($zip);
    if (count($entries) === 0) $problems[] = 'Zip boş.';
    if (count($entries) > 8000) $problems[] = 'Zip çok fazla dosya içeriyor (' . count($entries) . ').';
    $total = 0; $files = []; $phpCount = 0; $lintErrors = [];
    foreach ($entries as $e) {
        if (!hubSafeRel($e['rel'])) { $problems[] = 'Site dışına yazmaya çalışan dosya yolu: ' . mb_substr($e['orig'], 0, 80); continue; }
        if (hubIsSymlink($zip, $e['index'])) { $problems[] = 'Kısayol (symlink) içeriyor: ' . mb_substr($e['rel'], 0, 80); continue; }
        $total += $e['size'];
        if ($e['dir']) continue;
        $files[$e['rel']] = $e;
    }
    if ($total > 300 * 1024 * 1024) $problems[] = 'Zip açıldığında 300 MB\'tan büyük.';

    $has = fn(string $rel) => isset($files[$rel]);
    $project = hubProjectOf($has);
    $siteProject = hubProjectOf(fn(string $rel) => is_file(HUB_SITE_ROOT . '/' . $rel));
    if ($project === null) $problems[] = 'Bu zip tanınan bir backend değil (OBDeep, Box ya da NeonBreak işaret dosyaları yok).';
    elseif ($siteProject !== null && $project !== $siteProject) $problems[] = 'Yanlış site: bu zip ' . hubProjectName($project) . ' için, bu site ' . hubProjectName($siteProject) . '.';
    foreach (['index.php', '.htaccess', 'app/bootstrap.php', 'app/version.php', 'app/api.php'] as $required) {
        if (!$has($required)) $problems[] = 'Eksik temel dosya: ' . $required;
    }
    $version = $has('app/version.php') ? hubVersionFrom((string)$zip->getFromIndex($files['app/version.php']['index'])) : null;
    if ($has('app/version.php') && $version === null) $problems[] = 'app/version.php okunamadı.';

    // Sözdizimi denetimi (yalnızca yönetilen klasörler; config/storage'daki örnek dosyalar dahil).
    foreach ($files as $rel => $e) {
        if (!str_ends_with($rel, '.php')) continue;
        $phpCount++;
        if ($e['size'] > 4 * 1024 * 1024) continue;
        $error = hubLint((string)$zip->getFromIndex($e['index']));
        if ($error !== null) $lintErrors[] = $rel . ' — ' . $error;
    }
    if ($lintErrors) $problems[] = count($lintErrors) . ' PHP dosyasında kod hatası var.';

    // Ne değişecek?
    $changed = 0; $added = 0; $protectedSkipped = 0; $protectedAdded = 0; $tops = [];
    foreach ($files as $rel => $e) {
        $top = explode('/', $rel)[0];
        $target = HUB_SITE_ROOT . '/' . $rel;
        if (in_array($top, HUB_PROTECTED, true)) {
            if (is_file($target)) $protectedSkipped++; else $protectedAdded++;
            continue;
        }
        $tops[$top] = true;
        if (!is_file($target)) $added++;
        elseif (filesize($target) !== $e['size'] || md5_file($target) !== md5((string)$zip->getFromIndex($e['index']))) $changed++;
    }
    $removed = 0;
    foreach (array_keys($tops) as $top) {
        $path = HUB_SITE_ROOT . '/' . $top;
        if (!is_dir($path)) continue;
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS));
        foreach ($it as $f) {
            if (!$f->isFile()) continue;
            $rel = substr(str_replace('\\', '/', $f->getPathname()), strlen(HUB_SITE_ROOT) + 1);
            if (!isset($files[$rel])) $removed++;
        }
    }
    $installed = hubInstalledVersion();
    $direction = 'same';
    if ($version !== null && $installed !== null) {
        $cmp = version_compare($version, $installed);
        $direction = $cmp > 0 ? 'up' : ($cmp < 0 ? 'down' : 'same');
    }
    if (!$isBackup && $direction === 'down') $warnings[] = 'Bu, kurulu sürümden eski bir sürüm.';
    if (!$isBackup && $direction === 'same') $warnings[] = 'Bu sürüm zaten kurulu (aynı numara).';
    if ($has('index.php') && !str_contains((string)$zip->getFromIndex($files['index.php']['index']), '/_hub/agent')) $warnings[] = 'Bu sürümün index.php dosyasında kontrol botu bağlantısı yok; kurulursa bot bu siteye ulaşamaz.';
    $zip->close();
    return [
        'ok' => !$problems,
        'project' => $project,
        'project_name' => hubProjectName($project),
        'version' => $version,
        'installed' => $installed,
        'direction' => $direction,
        'files' => count($files),
        'php_files' => $phpCount,
        'lint_errors' => array_slice($lintErrors, 0, 8),
        'changed' => $changed,
        'added' => $added,
        'removed' => $removed,
        'protected_skipped' => $protectedSkipped,
        'protected_added' => $protectedAdded,
        'tops' => array_keys($tops),
        'size' => filesize($zipPath),
        'problems' => array_slice(array_values(array_unique($problems)), 0, 10),
        'warnings' => $warnings,
    ];
}

// ----------------------------------------------------------------------------------------------
// Kurulum, yedek, geri dönüş
// ----------------------------------------------------------------------------------------------

function hubRemoveTree(string $path): void {
    if (is_link($path) || is_file($path)) { @unlink($path); return; }
    if (!is_dir($path)) return;
    $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::CHILD_FIRST);
    foreach ($it as $f) $f->isDir() && !$f->isLink() ? @rmdir($f->getPathname()) : @unlink($f->getPathname());
    @rmdir($path);
}

/** Yönetilen (config/storage/uploads/logs dışındaki) her şeyi zip'ler. */
function hubBackupCode(string $label): array {
    hubEnsureDir(HUB_DIR . '/backups');
    $version = hubInstalledVersion() ?? '0';
    $name = date('Ymd-His') . '_' . preg_replace('/[^0-9.]/', '', $version) . '_' . preg_replace('/[^a-z]/', '', $label) . '.zip';
    $path = HUB_DIR . '/backups/' . $name;
    $zip = new ZipArchive();
    if ($zip->open($path, ZipArchive::CREATE | ZipArchive::OVERWRITE) !== true) throw new RuntimeException('Yedek dosyası oluşturulamadı.');
    $count = 0;
    foreach (scandir(HUB_SITE_ROOT) ?: [] as $top) {
        if ($top === '.' || $top === '..' || in_array($top, HUB_PROTECTED, true) || str_starts_with($top, '.hub-')) continue;
        $full = HUB_SITE_ROOT . '/' . $top;
        if (is_link($full)) continue;
        if (is_file($full)) {
            if (preg_match('/\.(zip|gz|tar|sql|log)$/i', $top)) continue;
            $zip->addFile($full, $top); $count++; continue;
        }
        if (!is_dir($full)) continue;
        $zip->addEmptyDir($top);
        $it = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($full, FilesystemIterator::SKIP_DOTS), RecursiveIteratorIterator::SELF_FIRST);
        foreach ($it as $f) {
            if ($f->isLink()) continue;
            $rel = substr(str_replace('\\', '/', $f->getPathname()), strlen(HUB_SITE_ROOT) + 1);
            if ($f->isDir()) $zip->addEmptyDir($rel); else { $zip->addFile($f->getPathname(), $rel); $count++; }
        }
    }
    if (!$zip->close()) throw new RuntimeException('Yedek yazılamadı (disk dolu olabilir).');
    if ($count === 0) { @unlink($path); throw new RuntimeException('Yedeklenecek dosya bulunamadı.'); }
    $backups = glob(HUB_DIR . '/backups/*.zip') ?: [];
    rsort($backups);
    foreach (array_slice($backups, HUB_KEEP_BACKUPS) as $old) @unlink($old);
    return ['name' => $name, 'files' => $count, 'size' => filesize($path), 'version' => $version];
}

function hubListBackups(): array {
    $out = [];
    $files = glob(HUB_DIR . '/backups/*.zip') ?: [];
    rsort($files);
    foreach ($files as $file) {
        $name = basename($file);
        $parts = explode('_', substr($name, 0, -4));
        $out[] = ['name' => $name, 'version' => $parts[1] ?? '?', 'label' => $parts[2] ?? '', 'at' => date('Y-m-d H:i', (int)filemtime($file)), 'size' => filesize($file)];
    }
    return $out;
}

/** Sitenin kendi /health adresini çağırır. */
function hubHealth(?string $expectVersion, int $tries = 3): array {
    $url = hubSiteUrl() . '/health';
    $last = ['ok' => false, 'status' => 0, 'error' => 'denenmedi', 'ms' => 0];
    for ($i = 0; $i < $tries; $i++) {
        if ($i > 0) sleep(2);
        $start = microtime(true);
        $body = false; $status = 0; $error = '';
        if (function_exists('curl_init')) {
            $ch = curl_init($url . '?hub=' . bin2hex(random_bytes(4)));
            curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 20, CURLOPT_CONNECTTIMEOUT => 8, CURLOPT_FOLLOWLOCATION => false, CURLOPT_USERAGENT => 'AYDWorksHub/' . HUB_AGENT_VERSION]);
            $body = curl_exec($ch);
            $status = (int)curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
            $error = curl_error($ch);
            curl_close($ch);
        } else {
            $ctx = stream_context_create(['http' => ['timeout' => 20, 'ignore_errors' => true, 'header' => 'User-Agent: AYDWorksHub']]);
            $body = @file_get_contents($url, false, $ctx);
            $status = isset($http_response_header[0]) && preg_match('/\s(\d{3})\s/', $http_response_header[0], $m) ? (int)$m[1] : 0;
        }
        $ms = (int)round((microtime(true) - $start) * 1000);
        $json = is_string($body) ? json_decode($body, true) : null;
        if ($status === 0) { $last = ['ok' => null, 'status' => 0, 'error' => $error ?: 'bağlanılamadı', 'ms' => $ms]; continue; }
        $okJson = is_array($json) && !empty($json['ok']);
        $versionOk = $expectVersion === null || !is_array($json) || !isset($json['version']) || (string)$json['version'] === $expectVersion;
        if ($status === 200 && $okJson && $versionOk) return ['ok' => true, 'status' => 200, 'ms' => $ms, 'version' => $json['version'] ?? null];
        $snippet = is_string($body) ? trim(mb_substr(strip_tags($body), 0, 240)) : '';
        $last = ['ok' => false, 'status' => $status, 'error' => !$versionOk ? 'yeni sürüm yanıt vermiyor (eski kod çalışıyor)' : ($snippet !== '' ? $snippet : 'boş yanıt'), 'ms' => $ms];
    }
    return $last;
}

function hubOpcacheReset(): void {
    if (function_exists('opcache_reset')) @opcache_reset();
    clearstatcache(true);
}

/**
 * Zip'i kurar. Adımlar: kilit → yedek → geçici klasöre açma → klasörleri saniyeden kısa sürede yer değiştirme
 * → korunan klasörlere yalnızca eksik dosyalar → önbellek temizliği → sağlık testi → gerekirse geri dönüş.
 */
function hubApply(string $zipPath, array $options = []): array {
    $isRestore = !empty($options['restore']);
    $steps = [];
    $t0 = microtime(true);
    $step = function (string $label, bool $ok = true, string $detail = '') use (&$steps, $t0) {
        $steps[] = ['label' => $label, 'ok' => $ok, 'detail' => $detail, 't' => round(microtime(true) - $t0, 1)];
    };
    hubEnsureDir(HUB_DIR);
    $lock = fopen(HUB_DIR . '/update.lock', 'c');
    if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) throw new RuntimeException('Şu an başka bir güncelleme sürüyor.');
    @set_time_limit(300);
    @ignore_user_abort(true);

    $report = hubAnalyze($zipPath, $isRestore);
    if (!$report['ok']) { flock($lock, LOCK_UN); return ['ok' => false, 'stage' => 'check', 'report' => $report, 'steps' => $steps, 'error' => implode(' ', $report['problems'])]; }
    if (!$isRestore && $report['direction'] === 'down' && empty($options['allow_downgrade'])) { flock($lock, LOCK_UN); return ['ok' => false, 'stage' => 'check', 'report' => $report, 'steps' => $steps, 'error' => 'Eski sürüm için ayrıca onay gerekli.']; }
    $before = hubHealth(null, 1);
    $step('Ön kontrol', true, $before['ok'] ? 'site çalışıyor · ' . $before['ms'] . ' ms' : ($before['ok'] === null ? 'site kendine ulaşamıyor, dış test bota kalıyor' : 'site şu an da açılmıyor (HTTP ' . $before['status'] . ')'));

    $backup = hubBackupCode($isRestore ? 'restore' : 'update');
    $step('Yedek alındı', true, $backup['version'] . ' · ' . $backup['files'] . ' dosya · ' . round($backup['size'] / 1048576, 1) . ' MB');

    $id = date('His') . bin2hex(random_bytes(3));
    $stage = HUB_SITE_ROOT . '/.hub-stage-' . $id;
    $old = HUB_SITE_ROOT . '/.hub-old-' . $id;
    hubRemoveTree($stage);
    if (!@mkdir($stage, 0755) || !@mkdir($old, 0755)) { flock($lock, LOCK_UN); throw new RuntimeException('Geçici klasör oluşturulamadı (yazma izni?).'); }

    $zip = new ZipArchive();
    $zip->open($zipPath);
    $entries = hubZipEntries($zip);
    $protectedAdds = [];
    foreach ($entries as $e) {
        if (!hubSafeRel($e['rel'])) continue;
        $top = explode('/', $e['rel'])[0];
        if (in_array($top, HUB_PROTECTED, true)) { if (!$e['dir']) $protectedAdds[] = $e; continue; }
        $target = $stage . '/' . rtrim($e['rel'], '/');
        if ($e['dir']) { if (!is_dir($target)) @mkdir($target, 0755, true); continue; }
        $dir = dirname($target);
        if (!is_dir($dir)) @mkdir($dir, 0755, true);
        $data = $zip->getFromIndex($e['index']);
        if ($data === false || file_put_contents($target, $data) === false) {
            $zip->close(); hubRemoveTree($stage); hubRemoveTree($old); flock($lock, LOCK_UN);
            throw new RuntimeException('Dosya açılamadı: ' . $e['rel'] . ' (disk dolu olabilir). Site değişmedi.');
        }
    }
    $step('Dosyalar hazırlandı', true, $report['files'] . ' dosya geçici klasörde');

    // Yer değiştirme
    $moved = []; $placed = [];
    $tops = array_values(array_diff(scandir($stage) ?: [], ['.', '..']));
    $swapError = null;
    foreach ($tops as $top) {
        $live = HUB_SITE_ROOT . '/' . $top;
        if (file_exists($live) || is_link($live)) {
            if (!@rename($live, $old . '/' . $top)) { $swapError = $top . ' yerinden alınamadı'; break; }
            $moved[] = $top;
        }
        if (!@rename($stage . '/' . $top, $live)) { $swapError = $top . ' yerleştirilemedi'; break; }
        $placed[] = $top;
    }
    $restoreSwap = function () use (&$placed, &$moved, $old, $stage) {
        foreach (array_reverse($placed) as $top) { $live = HUB_SITE_ROOT . '/' . $top; if (file_exists($live)) @rename($live, $stage . '/' . $top . '.failed'); }
        foreach (array_reverse($moved) as $top) @rename($old . '/' . $top, HUB_SITE_ROOT . '/' . $top);
    };
    if ($swapError !== null) {
        $restoreSwap();
        $zip->close(); hubRemoveTree($stage); hubRemoveTree($old); hubOpcacheReset(); flock($lock, LOCK_UN);
        $step('Yerleştirme', false, $swapError . ' — eski dosyalar geri kondu');
        return ['ok' => false, 'stage' => 'swap', 'report' => $report, 'steps' => $steps, 'error' => $swapError . '. Site eski haline döndü.', 'backup' => $backup['name']];
    }
    $step('Yeni sürüm yerleştirildi', true, implode(', ', $tops));

    $addedProtected = 0;
    foreach ($protectedAdds as $e) {
        $target = HUB_SITE_ROOT . '/' . $e['rel'];
        if (file_exists($target)) continue;
        $dir = dirname($target);
        if (!is_dir($dir)) @mkdir($dir, 0755, true);
        $data = $zip->getFromIndex($e['index']);
        if ($data !== false && @file_put_contents($target, $data) !== false) $addedProtected++;
    }
    $zip->close();
    if ($addedProtected) $step('Korunan klasörler', true, $addedProtected . ' eksik dosya eklendi, mevcutlara dokunulmadı');

    hubOpcacheReset();
    sleep(1);
    $health = hubHealth($report['version'], 3);
    if ($health['ok'] === false) {
        $step('Site testi', false, 'HTTP ' . $health['status'] . ' · ' . $health['error']);
        $restoreSwap();
        hubOpcacheReset();
        sleep(1);
        $after = hubHealth(null, 2);
        $step('Eski sürüme dönüldü', $after['ok'] !== false, $after['ok'] ? 'site çalışıyor · ' . $after['ms'] . ' ms' : ($after['ok'] === null ? 'test edilemedi' : 'HTTP ' . $after['status']));
        hubRemoveTree($stage); hubRemoveTree($old);
        flock($lock, LOCK_UN);
        hubLog(['event' => 'update_failed', 'version' => $report['version'], 'error' => $health['error']]);
        return ['ok' => false, 'stage' => 'health', 'rolled_back' => true, 'report' => $report, 'steps' => $steps, 'health' => $health, 'error' => 'Yeni sürüm açılmadı: HTTP ' . $health['status'] . ' — ' . $health['error'], 'backup' => $backup['name'], 'seconds' => round(microtime(true) - $t0, 1)];
    }
    $step('Site testi', true, $health['ok'] ? 'çalışıyor · ' . $health['ms'] . ' ms' . (isset($health['version']) ? ' · sürüm ' . $health['version'] : '') : 'site kendine ulaşamıyor; bot dışarıdan test edecek');
    hubRemoveTree($stage); hubRemoveTree($old);
    flock($lock, LOCK_UN);
    hubLog(['event' => $isRestore ? 'restored' : 'updated', 'from' => $report['installed'], 'to' => $report['version']]);
    return ['ok' => true, 'report' => $report, 'steps' => $steps, 'health' => $health, 'backup' => $backup['name'], 'seconds' => round(microtime(true) - $t0, 1), 'needs_external_check' => $health['ok'] === null];
}

function hubLog(array $entry): void {
    try {
        hubEnsureDir(HUB_DIR);
        $entry['at'] = date('Y-m-d H:i:s');
        @file_put_contents(HUB_DIR . '/history.log', json_encode($entry, JSON_UNESCAPED_UNICODE) . "\n", FILE_APPEND | LOCK_EX);
    } catch (Throwable $e) {}
}

function hubHistory(int $limit = 10): array {
    $file = HUB_DIR . '/history.log';
    if (!is_file($file)) return [];
    $lines = array_slice(file($file, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [], -$limit);
    return array_reverse(array_values(array_filter(array_map(fn($l) => json_decode($l, true), $lines))));
}

// ----------------------------------------------------------------------------------------------
// Parça parça zip yükleme (hosting'in istek boyutu sınırına takılmamak için)
// ----------------------------------------------------------------------------------------------

function hubUploadPath(string $id): string {
    if (!preg_match('/^[a-f0-9]{16,40}$/', $id)) throw new RuntimeException('Yükleme kimliği geçersiz.');
    return HUB_DIR . '/incoming/' . $id;
}

function hubCleanIncoming(): void {
    foreach (glob(HUB_DIR . '/incoming/*') ?: [] as $file) if (filemtime($file) < time() - 3 * 3600) @unlink($file);
}

/** Uygulama kodu yüklenmeden ajanın kendi işleri; başkaları için null döner. */
function hubCoreOp(string $op, array $p, bool $rescue): ?array {
    switch ($op) {
        case 'ping':
            return ['ok' => true, 'agent' => HUB_AGENT_VERSION, 'project' => hubProjectOf(fn($r) => is_file(HUB_SITE_ROOT . '/' . $r)), 'version' => hubInstalledVersion(), 'php' => PHP_VERSION, 'rescue' => $rescue, 'zip' => class_exists('ZipArchive'), 'time' => time(), 'backups' => count(hubListBackups())];
        case 'upload_chunk':
            hubEnsureDir(HUB_DIR . '/incoming');
            hubCleanIncoming();
            $path = hubUploadPath((string)($p['upload_id'] ?? ''));
            $index = (int)($p['index'] ?? -1); $total = (int)($p['total'] ?? 0);
            if ($index < 0 || $total < 1 || $total > 40 || $index >= $total) throw new RuntimeException('Parça numarası geçersiz.');
            $data = base64_decode((string)($p['data'] ?? ''), true);
            if ($data === false) throw new RuntimeException('Parça okunamadı.');
            if ($index === 0) @unlink($path . '.part');
            elseif (!is_file($path . '.part')) throw new RuntimeException('Yükleme baştan başlamalı.');
            if (file_put_contents($path . '.part', $data, FILE_APPEND | LOCK_EX) === false) throw new RuntimeException('Parça yazılamadı (disk dolu?).');
            if ($index < $total - 1) return ['ok' => true, 'received' => $index + 1];
            $hash = (string)($p['sha256'] ?? '');
            if (!hash_equals($hash, (string)hash_file('sha256', $path . '.part'))) { @unlink($path . '.part'); throw new RuntimeException('Dosya eksik ya da bozuk geldi, tekrar dene.'); }
            rename($path . '.part', $path . '.zip');
            return ['ok' => true, 'complete' => true, 'size' => filesize($path . '.zip')];
        case 'analyze':
            $path = hubUploadPath((string)($p['upload_id'] ?? '')) . '.zip';
            if (!is_file($path)) throw new RuntimeException('Yüklenen zip bulunamadı.');
            return ['ok' => true, 'report' => hubAnalyze($path)];
        case 'apply':
            $path = hubUploadPath((string)($p['upload_id'] ?? '')) . '.zip';
            if (!is_file($path)) throw new RuntimeException('Yüklenen zip bulunamadı (süresi geçmiş olabilir).');
            $result = hubApply($path, ['allow_downgrade' => !empty($p['allow_downgrade'])]);
            if ($result['ok']) @unlink($path);
            return $result;
        case 'discard':
            $path = hubUploadPath((string)($p['upload_id'] ?? ''));
            @unlink($path . '.zip'); @unlink($path . '.part');
            return ['ok' => true];
        case 'backups':
            return ['ok' => true, 'backups' => hubListBackups(), 'history' => hubHistory(8), 'installed' => hubInstalledVersion()];
        case 'backup_code':
            return ['ok' => true, 'backup' => hubBackupCode('manual')];
        case 'rollback':
            $name = basename((string)($p['backup'] ?? ''));
            if ($name === '' || !preg_match('/^[0-9-]+_[0-9.]+_[a-z]*\.zip$/', $name)) {
                $list = hubListBackups();
                $pick = null;
                foreach ($list as $b) { if ($b['label'] === 'update' || $b['label'] === 'restore') { $pick = $b; break; } }
                if (!$pick) throw new RuntimeException('Geri dönülecek yedek yok.');
                $name = $pick['name'];
            }
            $path = HUB_DIR . '/backups/' . $name;
            if (!is_file($path)) throw new RuntimeException('Yedek bulunamadı.');
            // Geri dönüş zip'i sonraki yedek temizliğinde silinmesin diye kopyası üzerinden kurulur.
            $copy = HUB_DIR . '/incoming/restore-' . bin2hex(random_bytes(4)) . '.zip';
            hubEnsureDir(HUB_DIR . '/incoming');
            copy($path, $copy);
            try { $result = hubApply($copy, ['restore' => true]); } finally { @unlink($copy); }
            $result['restored_from'] = $name;
            return $result;
        case 'health':
            return ['ok' => true, 'health' => hubHealth(null, 1)];
    }
    return null;
}

/** index.php'nin çağırdığı giriş noktası. */
function hubAgentMain(): never {
    $rescue = isset($_GET['rescue']) || basename(__DIR__) === 'hub';
    $req = hubVerifiedRequest();
    $op = (string)($req['op'] ?? '');
    $params = is_array($req['params'] ?? null) ? $req['params'] : [];
    try {
        $result = hubCoreOp($op, $params, $rescue);
        if ($result === null) {
            if ($rescue) hubFail('Kurtarma modunda bu işlem yapılamaz; önce siteyi geri yükleyin.', 409);
            // Uygulama işleri: önce sitenin kendisi yüklenir.
            if (!defined('HUB_APP_LOADED')) {
                define('HUB_APP_LOADED', true);
                require HUB_SITE_ROOT . '/app/bootstrap.php';
            }
            require_once HUB_SITE_ROOT . '/app/hubops.php';
            $result = hubAppOp($op, $params);
        }
        if (!$rescue) hubSelfCopy();
        hubOut($result + ['ok' => true]);
    } catch (Throwable $e) {
        hubOut(['ok' => false, 'error' => $e->getMessage()], 200);
    }
}

/** Ajanın son halini korunan klasöre kopyalar (kurtarma için). */
function hubSelfCopy(): void {
    try {
        $target = HUB_DIR . '/agent.php';
        $self = __FILE__;
        if ($self === $target) return;
        if (!is_file($target) || md5_file($target) !== md5_file($self)) @copy($self, $target);
    } catch (Throwable $e) {}
}
