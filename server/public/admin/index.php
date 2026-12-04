<?php
declare(strict_types=1);

ini_set('display_errors', '0');
ini_set('expose_php', '0');
require (require dirname(__DIR__) . '/locate.php') . '/src/bootstrap.php';

$config = obdeep_config();
if (!is_array($config['db'] ?? null)) {
    http_response_code(503);
    exit('Önce kurulumu tamamla.');
}
$path = parse_url((string) ($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH) ?: '/';
$base = rtrim(dirname((string) $_SERVER['SCRIPT_NAME']), '/');
$route = str_starts_with($path, $base) ? substr($path, strlen($base)) : '/';
$panel = new OBDeep\Admin\Panel($config, $base, $_SERVER, $_COOKIE, time());
[$status, $headers, $html] = $panel->handle((string) $_SERVER['REQUEST_METHOD'], $route, $_GET, $_POST);

http_response_code($status);
header_remove('X-Powered-By');
foreach (OBDeep\Admin\Panel::headers() as $name => $value) {
    header("$name: $value");
}
foreach ($headers as $name => $value) {
    foreach ((array) $value as $line) {
        header("$name: $line", false);
    }
}
echo $html;
