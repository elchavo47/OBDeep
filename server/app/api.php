<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * Uygulamanın konuştuğu API (/api/v1/...), sağlık kontrolü (/health) ve zamanlanmış görev (/cron).
 * /api/v1 sözleşmesi OBDeep\App'tedir (iOS CodingAPI.swift ve CodingEnvelope.swift ile birebir):
 * şifreli ve imzalı zarflar, cihaz sınırı, kodlama yazma akışı. Bu dosya yalnızca yönlendirir.
 */

$path = routePath();
$method = (string)($_SERVER['REQUEST_METHOD'] ?? 'GET');

if ($path === '/health') {
    $db = true;
    try { q('SELECT 1')->fetchColumn(); } catch (Throwable $e) { $db = false; }
    jsonOut(['ok' => $db, 'service' => 'obdeep', 'version' => boxVersion(), 'time' => time()], $db ? 200 : 503);
}

if ($path === '/cron') {
    $key = (string)($_GET['key'] ?? '');
    $expected = site('cron_key');
    if ($expected === '' || !hash_equals($expected, $key)) jsonOut(['ok' => false, 'error' => 'Yetkisiz.'], 403);
    @set_time_limit(300); @ignore_user_abort(true);
    jsonOut(['ok' => true] + runCron());
}

if ($method === 'OPTIONS') { http_response_code(204); exit; }

// Trafikle çalışan zamanlayıcı: hosting cron'u yoksa yedek ve temizlik yine yapılır.
lazyCronTick();

global $CONFIG;
$raw = $method === 'POST' ? (string)file_get_contents('php://input', false, null, 0, 16385) : '';
[$status, $headers, $body] = (new OBDeep\App($CONFIG, obDb()))->handle($method, $path, $_GET, $raw, $_SERVER);
OBDeep\App::emit($status, $headers, $body);
exit;
