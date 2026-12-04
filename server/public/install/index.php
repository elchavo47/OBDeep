<?php
declare(strict_types=1);

ini_set('display_errors', '0');
set_time_limit(60);
$root = require dirname(__DIR__) . '/locate.php';
require $root . '/src/bootstrap.php';

$base = rtrim(dirname((string) $_SERVER['SCRIPT_NAME']), '/');
[$status, $headers, $html] = (new OBDeep\Installer(obdeep_config(), $base, $_SERVER, $_COOKIE, $root))
    ->handle((string) $_SERVER['REQUEST_METHOD'], $_GET, $_POST);
http_response_code($status);
header_remove('X-Powered-By');
foreach (OBDeep\Admin\Panel::headers() + $headers as $name => $value) {
    header("$name: $value");
}
echo $html;
