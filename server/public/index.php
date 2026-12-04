<?php
declare(strict_types=1);

// Single entry point: clean URLs for everything (/api/v1/..., /admin/..., /install) with one root .htaccess rule.
// Works on LiteSpeed, Apache and nginx (try_files ... /index.php) because no sub-folder rewrite rules are needed.
ini_set('display_errors', '0');
ini_set('expose_php', '0');
$root = require __DIR__ . '/locate.php';
require $root . '/src/bootstrap.php';

$path = parse_url((string) ($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH) ?: '/';
$script = (string) ($_SERVER['SCRIPT_NAME'] ?? '');
// Installed in a sub-folder (e.g. /api/index.php): strip that folder from the path.
$base = str_ends_with($script, '.php') ? rtrim(str_replace('\\', '/', dirname($script)), '/') : '';
if ($script !== '' && str_starts_with($path, $script . '/')) {
    $path = substr($path, strlen($script));
} elseif ($base !== '' && str_starts_with($path, $base . '/')) {
    $path = substr($path, strlen($base));
}
$config = obdeep_config();
header_remove('X-Powered-By');

/** Sends status, headers (string or list of strings) and body. */
function obdeep_send(int $status, array $headers, string $body): void
{
    http_response_code($status);
    foreach ($headers as $name => $value) {
        foreach ((array) $value as $line) {
            header("$name: $line", false);
        }
    }
    echo $body;
}

if ($path === '/admin' || str_starts_with($path, '/admin/')) {
    if (!is_array($config['db'] ?? null)) {
        obdeep_send(503, OBDeep\Admin\Panel::headers(), 'Önce kurulumu tamamla.');
        return;
    }
    $panel = new OBDeep\Admin\Panel($config, $base . '/admin', $_SERVER, $_COOKIE, time());
    [$status, $headers, $html] = $panel->handle((string) $_SERVER['REQUEST_METHOD'], substr($path, 6) ?: '/', $_GET, $_POST, $_FILES);
    obdeep_send($status, OBDeep\Admin\Panel::headers() + $headers, $html);
    return;
}
if ($path === '/install' || str_starts_with($path, '/install/')) {
    set_time_limit(60);
    [$status, $headers, $html] = (new OBDeep\Installer($config, $base . '/install', $_SERVER, $_COOKIE, $root))
        ->handle((string) $_SERVER['REQUEST_METHOD'], $_GET, $_POST);
    obdeep_send($status, OBDeep\Admin\Panel::headers() + $headers, $html);
    return;
}
[$status, $headers, $body] = (new OBDeep\App($config))->handle(
    (string) ($_SERVER['REQUEST_METHOD'] ?? 'GET'), $path, $_GET, (string) file_get_contents('php://input', false, null, 0, 16385), $_SERVER);
OBDeep\App::emit($status, $headers, $body);
