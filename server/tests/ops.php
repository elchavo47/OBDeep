<?php
declare(strict_types=1);

// Ops tests: maintenance mode, API logging, ZIP update + integrity + rollback. Run: php tests/ops.php
require dirname(__DIR__) . '/src/bootstrap.php';
require __DIR__ . '/schema.php';

use OBDeep\Admin\Updater;
use OBDeep\Admin\UpdateError;
use OBDeep\App;
use OBDeep\Auth;
use OBDeep\Db;
use OBDeep\Settings;

$failures = 0;
$checks = 0;
function check(bool $ok, string $what): void
{
    global $failures, $checks;
    $checks++;
    if (!$ok) { $failures++; fwrite(STDERR, "FAIL: $what\n"); }
}

$dir = sys_get_temp_dir() . '/obdeep-ops-' . bin2hex(random_bytes(4));
mkdir($dir, 0700, true);
$database = "$dir/db.sqlite";
(new PDO("sqlite:$database"))->exec(obdeep_sqlite_schema());
$keys = [];
foreach (['storage', 'exchange', 'signing', 'pepper'] as $n) { $keys[$n] = base64_encode(random_bytes(32)); }
$config = ['db' => ['dsn' => "sqlite:$database"], 'keys' => $keys, 'allow_http' => false, 'limits' => []];
$db = new Db($config['db']);

// --- maintenance mode + logging --------------------------------------------------------------
$app = new App($config);
$https = ['HTTPS' => 'on', 'REMOTE_ADDR' => '203.0.113.9'];
$now = 1_800_000_000;
(new Settings($db))->set('maintenance', '1');
[$status, , $body] = $app->handle('GET', '/api/v1/coding/modules', [], '', $https, $now);
check($status === 503 && $body['error'] === 'maintenance', 'maintenance pauses coding endpoints');
[$status, , $body] = $app->handle('GET', '/api/v1/status', [], '', $https, $now);
check($status === 200 && $body['maintenance'] === true, 'status still answers during maintenance and reports it');
(new Settings($db))->set('maintenance', '0');
[$status] = $app->handle('GET', '/api/v1/coding/modules', [], '', $https, $now);
check($status === 401, 'coding reachable again after maintenance off');
check((int) $db->value("SELECT COUNT(*) FROM api_log WHERE status = 503") >= 1, 'maintenance block logged');
check((int) $db->value("SELECT COUNT(*) FROM api_log WHERE status = 401") >= 1, 'auth failure logged');

// --- ZIP update: apply, integrity, rollback, traversal ---------------------------------------
mkdir("$dir/base/src", 0700, true);
file_put_contents("$dir/base/src/App.php", "OLD");
$updater = new Updater($db, "$dir/base");

function makeZip(string $path, string $version, array $files): void
{
    @unlink($path);
    $zip = new ZipArchive();
    $zip->open($path, ZipArchive::CREATE);
    $manifest = ['version' => $version, 'files' => []];
    foreach ($files as $rel => $content) {
        $manifest['files'][$rel] = hash('sha256', $content);
        $zip->addFromString('payload/' . $rel, $content);
    }
    $zip->addFromString('manifest.json', json_encode($manifest));
    $zip->close();
}

makeZip("$dir/up1.zip", '2.1.0', ['src/App.php' => 'NEW CODE', 'src/New.php' => 'brand new']);
$result = $updater->apply("$dir/up1.zip", 1, $now);
check($result['version'] === '2.1.0' && $result['files'] === 2, 'update applied, two files');
check(file_get_contents("$dir/base/src/App.php") === 'NEW CODE', 'existing file replaced');
check(file_get_contents("$dir/base/src/New.php") === 'brand new', 'new file written');
check((int) $db->value("SELECT COUNT(*) FROM update_history WHERE result = 'applied'") === 1, 'history records the apply');
check(is_dir("$dir/base/backups/" . $result['backup']), 'backup directory created');

// Integrity failure leaves everything untouched.
$bad = "$dir/bad.zip";
$zip = new ZipArchive();
$zip->open($bad, ZipArchive::CREATE);
$zip->addFromString('manifest.json', json_encode(['version' => '2.2.0', 'files' => ['src/App.php' => str_repeat('0', 64)]]));
$zip->addFromString('payload/src/App.php', 'TAMPERED');
$zip->close();
try { $updater->apply($bad, 1, $now); check(false, 'integrity mismatch should throw'); }
catch (UpdateError) { check(true, 'integrity mismatch refused'); }
check(file_get_contents("$dir/base/src/App.php") === 'NEW CODE', 'file untouched after integrity failure');

// Path traversal refused.
makeZip("$dir/eviltmp.zip", '9.9.9', []);
$zip = new ZipArchive();
$zip->open("$dir/evil.zip", ZipArchive::CREATE);
$zip->addFromString('manifest.json', json_encode(['version' => '9.9.9', 'files' => ['../config/config.php' => hash('sha256', 'x')]]));
$zip->addFromString('payload/../config/config.php', 'x');
$zip->close();
try { $updater->apply("$dir/evil.zip", 1, $now); check(false, 'traversal should throw'); }
catch (UpdateError) { check(true, 'path traversal refused'); }
check(!is_file("$dir/config/config.php"), 'no file written outside the base');

// Rollback restores the previous version and removes the file that did not exist before.
$count = $updater->rollback($result['backup'], 1, $now);
check(file_get_contents("$dir/base/src/App.php") === 'OLD', 'rollback restored the original file');
check(!is_file("$dir/base/src/New.php"), 'rollback removed the file the update added');
check((int) $db->value("SELECT COUNT(*) FROM update_history WHERE action = 'rollback' AND result = 'applied'") === 1, 'rollback recorded');

exec('rm -rf ' . escapeshellarg($dir));
printf("%d ops checks, %d failed\n", $checks, $failures);
exit($failures === 0 ? 0 : 1);
