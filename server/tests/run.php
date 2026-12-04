<?php
declare(strict_types=1);

// End-to-end tests against SQLite with synthetic profiles. Run: php tests/run.php
require dirname(__DIR__) . '/src/bootstrap.php';
require __DIR__ . '/schema.php';

use OBDeep\App;
use OBDeep\Auth;

$failures = 0;
$checks = 0;
function check(bool $ok, string $what): void
{
    global $failures, $checks;
    $checks++;
    if (!$ok) {
        $failures++;
        fwrite(STDERR, "FAIL: $what\n");
    }
}

// --- fixture: database, keys, synthetic profiles --------------------------------------------
$dir = sys_get_temp_dir() . '/obdeep-test-' . bin2hex(random_bytes(4));
mkdir("$dir/profiles", 0700, true);
$database = "$dir/db.sqlite";
(new PDO("sqlite:$database"))->exec(obdeep_sqlite_schema());
$keys = [];
foreach (['storage', 'exchange', 'signing', 'pepper'] as $name) {
    $keys[$name] = base64_encode(random_bytes(32));
}
$config = ['db' => ['dsn' => "sqlite:$database"], 'keys' => $keys, 'allow_http' => false,
    'limits' => ['modules_per_day' => 3, 'platforms_per_day' => 1, 'refusals_before_suspend' => 3]];
file_put_contents("$dir/config.php", '<?php return ' . var_export($config, true) . ';');

function profile(string $series, string $make, string $model, int $features): array
{
    $list = [];
    for ($i = 0; $i < $features; $i++) {
        $list[] = ['id' => "f$i", 'category' => 'comfort', 'label' => "Ozellik $i", 'description' => 'SECRET-DESCRIPTION',
            'source' => 'private-source', 'source_file' => 'x.xml', 'command_write' => '2E 30 01 05', 'command_read' => '22 30 01',
            'byte_index' => 3, 'bit_mask' => 'FF', 'value_on' => '05', 'writable' => true, 'conditions' => []];
    }
    return ['vehicle_series' => $series, 'make' => $make, 'model' => "$model — MOD", 'ecu_module' => 'MOD', 'can_address' => '7E0',
        'can_response' => '7E8', 'addressing' => 'uds', 'writable' => true, 'write_blocked_reason' => null,
        'categories' => ['comfort' => ['icon' => 'bed', 'label' => 'Konfor']], 'features' => $list, 'feature_count' => $features];
}
file_put_contents("$dir/profiles/A.json", json_encode(profile('VAG_TEST_1K_09', 'VAG', '1K', 320)));
file_put_contents("$dir/profiles/B.json", json_encode(profile('VAG_TEST_1K_17', 'VAG', '1K', 2)));
file_put_contents("$dir/profiles/C.json", json_encode(profile('VAG_TEST_5K_09', 'VAG', '5K', 4)));
// Raw control character inside a string, as some real files have.
file_put_contents("$dir/profiles/D.json", str_replace('Ozellik 0', "Ozellik\x01 0", json_encode(profile('VAG_TEST_3C_09', 'VAG', '3C', 1))));
file_put_contents("$dir/profiles/E.json", '{"broken": ');
file_put_contents("$dir/map.json", json_encode(['generations' => [
    ['id' => 'volkswagen-golf-5', 'make' => 'Volkswagen', 'model' => 'Golf', 'name' => 'Golf 5', 'years' => '2003–2009', 'vin' => ['1K'], 'series' => ['VAG:1K']],
    ['id' => 'volkswagen-golf-6', 'make' => 'Volkswagen', 'model' => 'Golf', 'name' => 'Golf 6', 'years' => '2008–2013', 'vin' => ['5K'], 'series' => ['VAG:5K']],
]]));
exec('OBDEEP_CONFIG=' . escapeshellarg("$dir/config.php") . ' ' . PHP_BINARY . ' ' . escapeshellarg(dirname(__DIR__) . '/bin/import.php')
    . ' --profiles=' . escapeshellarg("$dir/profiles") . ' --map=' . escapeshellarg("$dir/map.json") . ' 2>&1', $output, $code);
check($code === 0, 'importer exit code');
check(str_contains(implode("\n", $output), '4 modules') && str_contains(implode("\n", $output), 'failed: E.json'), 'importer counts and reports the broken file: ' . implode(' | ', $output));

$pdo = new PDO("sqlite:$database");
$pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$raw = implode('', $pdo->query('SELECT payload FROM modules')->fetchAll(PDO::FETCH_COLUMN));
check(!str_contains($raw, 'SECRET') && !str_contains($raw, 'Ozellik'), 'module payloads are not readable in the database');

// --- helpers ------------------------------------------------------------------------------
$app = new App($config);
$now = 1_800_000_000;
$https = ['HTTPS' => 'on', 'REMOTE_ADDR' => '203.0.113.7'];
function call(string $method, string $path, array|string|null $body = null, ?string $token = null, array $query = [], array $server = []): array
{
    global $app, $now, $https;
    $server += $https;
    if ($token !== null) {
        $server['HTTP_AUTHORIZATION'] = "Bearer $token";
    }
    if ($body !== null) {
        $server['CONTENT_TYPE'] = 'application/json';
    }
    [$status, $headers, $result] = $app->handle($method, $path, $query, is_string($body) ? $body : (string) json_encode($body), $server, $now);
    return [$status, $result, $headers];
}

/** The iOS client's envelope, written independently with sodium/openssl. */
final class Client
{
    private string $secret;
    public string $public;

    public function __construct(private readonly string $serverExchange, private readonly string $serverSigning)
    {
        $this->secret = random_bytes(32);
        $this->public = sodium_crypto_scalarmult_base($this->secret);
    }

    private function key(string $stamp, string $direction): string
    {
        return hash_hkdf('sha256', sodium_crypto_scalarmult($this->secret, $this->serverExchange), 32, "obdeep/coding/v1/$direction", $stamp);
    }

    public function request(array $message, string $stage, int $at): array
    {
        $stamp = random_bytes(16);
        $nonce = random_bytes(12);
        $tag = '';
        $cipher = openssl_encrypt(json_encode($message + ['at' => $at]), 'aes-256-gcm', $this->key($stamp, 'request'), OPENSSL_RAW_DATA, $nonce, $tag, "$stage:$stamp", 16);
        return [['request_id' => base64_encode($stamp), 'client_key' => base64_encode($this->public), 'payload' => base64_encode($nonce . $cipher . $tag)], $stamp];
    }

    public function open(array $reply, string $stage, string $stamp): ?array
    {
        $binding = "$stage:$stamp";
        if (base64_decode($reply['request_id'] ?? '') !== $stamp
            || !sodium_crypto_sign_verify_detached(base64_decode($reply['signature']), "$binding:" . $reply['payload'], $this->serverSigning)) {
            return null;
        }
        $box = base64_decode($reply['payload']);
        $plain = openssl_decrypt(substr($box, 12, -16), 'aes-256-gcm', $this->key($stamp, 'response'), OPENSSL_RAW_DATA, substr($box, 0, 12), substr($box, -16), $binding);
        return $plain === false ? null : json_decode($plain, true);
    }
}

// --- transport rules --------------------------------------------------------------------------
[$status, $body] = call('GET', '/api/v1/status', null, null, [], ['HTTPS' => '']);
check($status === 403 && $body['error'] === 'https_required', 'plain HTTP refused');
[$status, $body] = call('GET', '/api/v1/status', null, null, [], ['HTTP_ORIGIN' => 'https://evil.example']);
check($status === 403 && $body['error'] === 'browser_requests_refused', 'browser origin refused');
[$status, $body] = call('GET', '/api/v1/status');
check($status === 200 && $body['coding'] === 'enabled', 'status');
[$status, $body] = call('POST', '/api/v1/auth/session', '[1,2]');
check($status === 400, 'JSON list body refused');
[$status] = call('GET', '/api/v1/nope');
check($status === 404, 'unknown route');

// --- accounts, devices, sessions ------------------------------------------------------------
$pdo->prepare('INSERT INTO users (login, password_hash, status, premium_until, max_devices, created_at) VALUES (?, ?, ?, ?, ?, ?)')
    ->execute(['usta', Auth::hashPassword('dogru-parola-123'), 'active', 0, 2, $now]);
$device = fn(int $n): string => sprintf('%08x-0000-4000-8000-%012x', $n, $n);
[$status, $body] = call('POST', '/api/v1/auth/session', ['name' => 'usta', 'password' => 'yanlis', 'device' => $device(1)]);
check($status === 401 && $body['error'] === 'invalid_credentials', 'wrong password');
[$status, $body] = call('POST', '/api/v1/auth/session', ['name' => 'kimse', 'password' => 'yanlis', 'device' => $device(1)]);
check($status === 401 && $body['error'] === 'invalid_credentials', 'unknown user looks the same');
[$status, $tokens] = call('POST', '/api/v1/auth/session', ['name' => 'USTA', 'password' => 'dogru-parola-123', 'device' => $device(1)]);
check($status === 200 && strlen($tokens['access_token']) === 43, 'login');
[$status] = call('POST', '/api/v1/auth/session', ['name' => 'usta', 'password' => 'dogru-parola-123', 'device' => $device(2)]);
check($status === 200, 'second device allowed');
[$status, $body] = call('POST', '/api/v1/auth/session', ['name' => 'usta', 'password' => 'dogru-parola-123', 'device' => $device(3)]);
check($status === 403 && $body['error'] === 'device_limit', 'third device refused');
check((int) $pdo->query("SELECT COUNT(*) FROM security_events WHERE kind = 'device_limit'")->fetchColumn() === 1, 'device limit logged');
check(!str_contains(implode('', $pdo->query('SELECT access_hash || refresh_hash FROM sessions')->fetchAll(PDO::FETCH_COLUMN)), $tokens['access_token']), 'tokens stored only as hashes');

[$status, $account] = call('GET', '/api/v1/account', null, $tokens['access_token']);
check($status === 200 && $account['premium'] === false && count($account['devices']) === 2, 'account');
[$status, $fresh] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $tokens['refresh_token']]);
check($status === 200 && $fresh['access_token'] !== $tokens['access_token'], 'refresh rotates');
[$status] = call('GET', '/api/v1/account', null, $tokens['access_token']);
check($status === 401, 'old access token dead after refresh');
[$status, $body] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $tokens['refresh_token']]);
check($status === 401, 'refresh token reuse refused');
[$status] = call('GET', '/api/v1/account', null, $fresh['access_token']);
check($status === 401, 'reuse revokes the whole session');
check((int) $pdo->query("SELECT COUNT(*) FROM security_events WHERE kind = 'refresh_reuse'")->fetchColumn() === 1, 'reuse logged');

[$status, $tokens] = call('POST', '/api/v1/auth/session', ['name' => 'usta', 'password' => 'dogru-parola-123', 'device' => $device(1)]);
$token = $tokens['access_token'];

// --- coding: premium gate, module list, encrypted module ------------------------------------
[$status, $body] = call('GET', '/api/v1/coding/modules', null, $token, ['generation' => 'volkswagen-golf-5']);
check($status === 402 && $body['error'] === 'premium_required', 'coding needs premium');
$pdo->exec("UPDATE users SET premium_until = " . ($now + 86400) . " WHERE login = 'usta'");
[$status, $body] = call('GET', '/api/v1/coding/modules', null, $token, ['generation' => "x'; DROP TABLE users;--"]);
check($status === 400, 'generation id validated');
[$status, $list] = call('GET', '/api/v1/coding/modules', null, $token, ['generation' => 'volkswagen-golf-5']);
check($status === 200 && count($list['modules']) === 2 && $list['modules'][0]['writable'] === false, 'module list for Golf 5');
[$status, $keys] = call('GET', '/api/v1/coding/keys', null, $token);
check($status === 200 && isset($keys['exchange'], $keys['signing']), 'public keys');

$client = new Client(base64_decode($keys['exchange']), base64_decode($keys['signing']));
$big = $list['modules'][0]['features'] === 320 ? $list['modules'][0]['id'] : $list['modules'][1]['id'];
[$request, $stamp] = $client->request(['module' => $big, 'page' => 2], 'module', $now);
[$status, $reply] = call('POST', '/api/v1/coding/module', $request, $token);
$opened = $status === 200 ? $client->open($reply, 'module', $stamp) : null;
check(is_array($opened) && $opened['pages'] === 3 && count($opened['features']) === 20, 'encrypted, signed, paged module');
$feature = $opened['features'][0] ?? [];
check(!isset($feature['source'], $feature['source_file'], $feature['command_write']) && $feature['writable'] === false && $feature['command_read'] === '22 30 01', 'private fields stripped, writes disabled');

$tampered = $reply;
$tampered['payload'][10] = $tampered['payload'][10] === 'A' ? 'B' : 'A';
check($client->open($tampered, 'module', $stamp) === null, 'tampered reply rejected by client');
[$request] = $client->request(['module' => $big, 'page' => 0], 'module', $now - 120);
[$status] = call('POST', '/api/v1/coding/module', $request, $token);
check($status === 400, 'stale request refused');
[$request] = $client->request(['module' => $big, 'page' => 0], 'module', $now);
$request['payload'] = base64_encode(random_bytes(60));
[$status] = call('POST', '/api/v1/coding/module', $request, $token);
check($status === 400, 'forged envelope refused');

// --- quotas and suspension ------------------------------------------------------------------
$open = function (int $module) use ($client, $token, &$now): int {
    [$request] = $client->request(['module' => $module, 'page' => 0], 'module', $now);
    return call('POST', '/api/v1/coding/module', $request, $token)[0];
};
$small = $big === $list['modules'][0]['id'] ? $list['modules'][1]['id'] : $list['modules'][0]['id'];
check($open($small) === 200, 'second module on the same platform');
check($open($big) === 200, 'module opened earlier today stays allowed');
$golf6 = (int) $pdo->query("SELECT m.id FROM modules m JOIN platforms p ON p.id = m.platform_id WHERE p.series = '5K'")->fetchColumn();
check($open($golf6) === 429, 'second platform over the daily quota');
check($open($golf6) === 429 && $open($golf6) === 429, 'still refused');
check($open($golf6) === 403, 'repeated refusals suspend the account');
[$status, $body] = call('GET', '/api/v1/account', null, $token);
check($status === 401 || $body['error'] === 'account_suspended', 'suspended account locked out');
check((int) $pdo->query("SELECT COUNT(*) FROM security_events WHERE kind = 'scraping_suspended'")->fetchColumn() === 1, 'suspension logged');

// --- brute force --------------------------------------------------------------------------
$codes = [];
for ($i = 0; $i < 10; $i++) {
    [$status, , $headers] = call('POST', '/api/v1/auth/session', ['name' => 'hedef', 'password' => "p$i", 'device' => $device(9)]);
    $codes[] = $status;
}
check(in_array(429, $codes, true) && isset($headers['Retry-After']), 'login brute force throttled');

exec('rm -rf ' . escapeshellarg($dir));
printf("%d checks, %d failed\n", $checks, $failures);
exit($failures === 0 ? 0 : 1);
