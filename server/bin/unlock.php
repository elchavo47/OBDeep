<?php
declare(strict_types=1);
// Panel IP kısıtında dışarıda kalınca: php bin/unlock.php (yalnızca komut satırından çalışır).
if (PHP_SAPI !== 'cli') { http_response_code(404); exit; }
require dirname(__DIR__) . '/app/bootstrap.php';
$old = site('admin_ip_allowlist');
saveSite('admin_ip_allowlist', '');
logAdmin(null, 'ip_allowlist_cleared', ['via' => 'cli', 'had' => $old !== '']);
echo $old === '' ? "Panel IP kısıtı zaten kapalıydı.\n" : "Panel IP kısıtı kaldırıldı. Panele girip Koruma ve yedek sayfasından yeniden ayarlayabilirsin.\n";
