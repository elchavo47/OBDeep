<?php
declare(strict_types=1);
// Veritabanını bu sürümün şemasına getirir (panel bunu ilk istekte kendisi de yapar): php bin/migrate.php
if (PHP_SAPI !== 'cli') { http_response_code(404); exit; }
require dirname(__DIR__) . '/app/bootstrap.php';
if (!$CONFIG) { fwrite(STDERR, "Ayar dosyası yok.\n"); exit(1); }
ensureSchema(true);
$report = json_decode(site('migration_report'), true) ?: ['items' => []];
foreach ((array)($report['items'] ?? []) as $item) echo '- ', $item['what'], ': ', $item['name'], "\n";
echo 'Şema ', site('schema_version'), ', sürüm ', boxVersion(), " hazır.\n";
