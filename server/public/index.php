<?php
declare(strict_types=1);

ini_set('display_errors', '0');
ini_set('expose_php', '0');
// On shared hosting, point this at the folder that holds src/ and config/ outside public_html.
require dirname(__DIR__) . '/src/bootstrap.php';

$path = parse_url((string) ($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH) ?: '/';
$script = (string) ($_SERVER['SCRIPT_NAME'] ?? '');
// Installed in a sub-folder (e.g. /api/index.php): strip that folder from the path.
$base = str_ends_with($script, '.php') ? rtrim(str_replace('\\', '/', dirname($script)), '/') : '';
if ($base !== '' && str_starts_with($path, $base . '/')) {
    $path = substr($path, strlen($base));
}
[$status, $headers, $body] = (new OBDeep\App(obdeep_config()))->handle(
    (string) ($_SERVER['REQUEST_METHOD'] ?? 'GET'), $path, $_GET, (string) file_get_contents('php://input', false, null, 0, 16385), $_SERVER);
OBDeep\App::emit($status, $headers, $body);
