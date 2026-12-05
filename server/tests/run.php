<?php
declare(strict_types=1);

// End-to-end tests against SQLite with synthetic profiles. Run: php tests/run.php
spl_autoload_register(static function (string $class): void {
    if (str_starts_with($class, 'OBDeep\\')) {
        require dirname(__DIR__) . '/app/lib/' . str_replace('\\', '/', substr($class, 7)) . '.php';
    }
});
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

function profile(string $series, string $make, string $model, int $features, array $ecu = ['MOD', '7E0', '7E8']): array
{
    $list = [];
    for ($i = 0; $i < $features; $i++) {
        $condition = ['did' => '3001', 'command_read' => '22 30 01', 'byte_index' => 0, 'bit_mask' => 'FF',
            'value_on' => '01', 'value_off' => '00', 'value_kind' => 'enum',
            'values' => [['value' => '00', 'label' => 'Kapalı'], ['value' => '01', 'label' => 'Açık']]];
        $list[] = ['id' => "f$i", 'category' => 'comfort', 'label' => "Ozellik $i", 'description' => 'SECRET-DESCRIPTION',
            'source' => 'private-source', 'source_file' => 'x.xml', 'command_write' => '2E 30 01 05', 'command_read' => '22 30 01',
            'byte_index' => 0, 'bit_mask' => 'FF', 'value_on' => '01', 'value_kind' => 'enum', 'conditions' => [$condition]];
        // Module-variant data: f1 targets the test part, f2 another part, f3 excludes it, f4 comes from another
        // ODX dataset, f5 is verified.
        $fit = [1 => ['ecu_part' => ['5Q0937084AG', '5Q0937084AH']], 2 => ['ecu_part' => ['5Q0937084AA']],
            3 => ['ecu_part_exclude' => ['5Q0937084AG']], 4 => ['source' => 'VAG UDS coding (ODX EV_BCMMQB)'], 5 => ['verified' => true]];
        $list[$i] = ($fit[$i] ?? []) + $list[$i];
    }
    [$ecu, $address, $response] = $ecu;
    return ['vehicle_series' => $series, 'make' => $make, 'model' => "$model — $ecu", 'ecu_module' => $ecu, 'can_address' => $address,
        'can_response' => $response, 'addressing' => 'uds', 'writable' => true, 'write_blocked_reason' => null,
        'categories' => ['comfort' => ['icon' => 'bed', 'label' => 'Konfor']], 'features' => $list, 'feature_count' => $features];
}
file_put_contents("$dir/profiles/A.json", json_encode(profile('VAG_TEST_1K_09', 'VAG', '1K', 320)));
file_put_contents("$dir/profiles/B.json", json_encode(profile('VAG_TEST_1K_17', 'VAG', '1K', 2, ['GATEWAY', '710', '77A'])));
// Same ECU as A on the same generation with fewer features: the list shows it once (the richer one).
file_put_contents("$dir/profiles/F.json", json_encode(profile('VAG_TEST_1K_12', 'VAG', '1K', 3)));
file_put_contents("$dir/profiles/C.json", json_encode(profile('VAG_TEST_5K_09', 'VAG', '5K', 4)));
// Raw control character inside a string, as some real files have.
file_put_contents("$dir/profiles/D.json", str_replace('Ozellik 0', "Ozellik\x01 0", json_encode(profile('VAG_TEST_3C_09', 'VAG', '3C', 1))));
file_put_contents("$dir/profiles/E.json", '{"broken": ');
file_put_contents("$dir/map.json", json_encode(['generations' => [
    ['id' => 'volkswagen-golf-5', 'make' => 'Volkswagen', 'model' => 'Golf', 'name' => 'Golf 5', 'years' => '2003–2009', 'vin' => ['1K'], 'series' => ['VAG:1K']],
    ['id' => 'volkswagen-golf-6', 'make' => 'Volkswagen', 'model' => 'Golf', 'name' => 'Golf 6', 'years' => '2008–2013', 'vin' => ['5K'], 'series' => ['VAG:5K']],
]]));
exec('OBDEEP_CONFIG=' . escapeshellarg("$dir/config.php") . ' OBDEEP_PRIVATE=' . escapeshellarg("$dir/private") . ' ' . PHP_BINARY . ' ' . escapeshellarg(dirname(__DIR__) . '/bin/import.php')
    . ' --profiles=' . escapeshellarg("$dir/profiles") . ' --map=' . escapeshellarg("$dir/map.json") . ' 2>&1', $output, $code);
check($code === 0, 'importer exit code');
check(str_contains(implode("\n", $output), '5 modules') && str_contains(implode("\n", $output), 'failed: E.json'), 'importer counts and reports the broken file: ' . implode(' | ', $output));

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
[$status, $keys] = call('GET', '/api/v1/coding/keys', null, $token);
check($status === 200 && isset($keys['exchange'], $keys['signing']), 'public keys');
$client = new Client(base64_decode($keys['exchange']), base64_decode($keys['signing']));
$listModules = function (string $generation, string $token) use ($client, &$now): array {
    [$request, $stamp] = $client->request(['generation' => $generation], 'modules', $now);
    [$status, $reply] = call('POST', '/api/v1/coding/modules', $request, $token);
    return [$status, $status === 200 ? $client->open($reply, 'modules', $stamp) : $reply, $reply];
};
[$status, $body] = $listModules('volkswagen-golf-5', $token);
check($status === 402 && $body['error'] === 'premium_required', 'coding needs premium');
$pdo->exec("UPDATE users SET premium_until = " . ($now + 86400) . " WHERE login = 'usta'");
[$status, $body] = call('GET', '/api/v1/coding/modules', null, $token, ['generation' => 'volkswagen-golf-5']);
check($status === 410 && $body['error'] === 'upgrade_required' && !isset($body['modules']), 'plain module list is gone');
[$status] = $listModules("x'; DROP TABLE users;--", $token);
check($status === 400, 'generation id validated');
[$status, $list, $raw] = $listModules('volkswagen-golf-5', $token);
check($status === 200 && is_array($list) && count($list['modules']) === 2, 'encrypted module list for Golf 5');
check(!isset($raw['modules']) && !str_contains(json_encode($raw), 'features'), 'module list is not readable on the wire');
check(is_array($list) && $list['modules'][0]['writable'] === true, 'non-safety module reported writable');
check(is_array($list) && $list['modules'][0]['login'] === '20103', 'VAG module offers the common login code');
check(\OBDeep\Coding::loginCode(['ecu_module' => 'CENTRAL_ELECTRICS', 'make' => 'VAG']) === '31347'
    && \OBDeep\Coding::loginCode(['ecu_module' => 'AIRBAG_15', 'make' => 'VAG']) === null
    && \OBDeep\Coding::loginCode(['ecu_module' => 'MOD', 'make' => 'BMW']) === null
    && \OBDeep\Coding::loginCode(['ecu_module' => 'MOD', 'make' => 'BMW', 'login_code' => '12345']) === '12345', 'login code rules (panel value, central electrics, safety, other makes)');

$big = $list['modules'][0]['features'] === 320 ? $list['modules'][0]['id'] : $list['modules'][1]['id'];
[$request, $stamp] = $client->request(['module' => $big, 'page' => 2], 'module', $now);
[$status, $reply] = call('POST', '/api/v1/coding/module', $request, $token);
$opened = $status === 200 ? $client->open($reply, 'module', $stamp) : null;
check(is_array($opened) && $opened['pages'] === 3 && count($opened['features']) === 20, 'encrypted, signed, paged module');
$feature = $opened['features'][0] ?? [];
// No identity sent: every feature is unknown for the car, so by default (unverified writes off) it is read-only.
check(!isset($feature['source'], $feature['source_file'], $feature['command_write']) && $feature['writable'] === false && $feature['command_read'] === '22 30 01', 'private fields stripped, unknown feature read-only, read command kept');

// Module identity read from the car (22 F187 / F19E): matching features first, foreign ones hidden or read-only.
[$request, $stamp] = $client->request(['module' => $big, 'page' => 0, 'part' => '5q0937084ag', 'dataset' => 'EV_BCMCONTI'], 'module', $now);
[$status, $fitted] = call('POST', '/api/v1/coding/module', $request, $token);
$fitted = $status === 200 ? $client->open($fitted, 'module', $stamp) : null;
$byId = is_array($fitted) ? array_column($fitted['features'], null, 'id') : [];
check(is_array($fitted) && ($fitted['features'][0]['id'] ?? '') === 'f1' && $fitted['features'][0]['fit'] === 'match' && $fitted['matched'] === 1,
    'feature listing the car part comes first, marked match');
check(!isset($byId['f2']) && !isset($byId['f3']), 'features for other parts or excluding this part are not sent');
check(($byId['f5']['fit'] ?? '') === 'verified' && ($byId['f0']['fit'] ?? '') === 'unknown' && !isset($byId['f0']['ecu_part']), 'verified / unknown fit, part lists stripped');
check(($byId['f1']['writable'] ?? null) === true && ($byId['f5']['writable'] ?? null) === true && ($byId['f0']['writable'] ?? null) === false, 'matched and verified features are writable; unknown stays read-only');
check(is_array($fitted) && $fitted['pages'] === 3 && count($fitted['features']) === 150, 'paging counts the filtered list');
[$request, $stamp] = $client->request(['module' => $big, 'page' => 2, 'part' => '5Q0937084AG', 'dataset' => 'EV_BCMCONTI'], 'module', $now);
[$status, $last] = call('POST', '/api/v1/coding/module', $request, $token);
$last = $status === 200 ? $client->open($last, 'module', $stamp) : null;
$tail = is_array($last) ? end($last['features']) : [];
check(($tail['id'] ?? '') === 'f4' && $tail['fit'] === 'other' && $tail['writable'] === false && count($last['features']) === 18, 'feature from another module dataset is last and read-only');

// --- global feature search (across modules, Turkish-folded) -------------------------------------
[$request, $stamp] = $client->request(['generation' => 'volkswagen-golf-5', 'query' => 'özellık'], 'search', $now);
[$status, $reply] = call('POST', '/api/v1/coding/search', $request, $token);
$found = $status === 200 ? $client->open($reply, 'search', $stamp) : null;
check(is_array($found) && count($found['results']) > 0
    && isset($found['results'][0]['module']['id'], $found['results'][0]['feature']['id'], $found['results'][0]['feature']['fit']),
    'search finds features across modules (Turkish-folded), with module + feature');
check(is_array($found) && !isset($found['results'][0]['feature']['source'], $found['results'][0]['feature']['ecu_part']),
    'search results strip private fields');
[$request, $stamp] = $client->request(['generation' => 'volkswagen-golf-5', 'query' => 'zzzxqw'], 'search', $now);
$none = $client->open(call('POST', '/api/v1/coding/search', $request, $token)[1], 'search', $stamp);
check(is_array($none) && $none['results'] === [], 'search with no match returns an empty list');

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


// --- coding write flow: prepare -> write -> verify -> restore ----------------------------------
$pdo->prepare('INSERT INTO users (login, password_hash, status, premium_until, max_devices, created_at) VALUES (?, ?, ?, ?, 3, 1)')
    ->execute(['coder', Auth::hashPassword('dogru-parola-123'), 'active', $now + 86400]);
$val = function (string $sql, array $args) use ($pdo) { $s = $pdo->prepare($sql); $s->execute($args); return $s->fetchColumn(); };
[$status, $tokens] = call('POST', '/api/v1/auth/session', ['name' => 'coder', 'password' => 'dogru-parola-123', 'device' => $device(20)]);
$token = $tokens['access_token'];
[, $list] = $listModules('volkswagen-golf-5', $token);
$writeModule = $list['modules'][0]['id'];
$vin = 'WVWZZZ1KZ8W000001';
$client = new Client(base64_decode($keys['exchange']), base64_decode($keys['signing']));
// The write-flow mechanics below drive an unverified feature (f0); open unverified writes for this block. The gate
// itself is tested with the setting off right after.
$allowUnverified = function (bool $on) use ($pdo): void {
    $pdo->prepare('DELETE FROM app_config WHERE config_key = ?')->execute(['allow_unverified_writes']);
    $pdo->prepare('INSERT INTO app_config (config_key, config_value) VALUES (?, ?)')->execute(['allow_unverified_writes', json_encode($on)]);
};
$allowUnverified(true);

[$req, $stamp] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 800, 'millivolts' => 14000], 'prepare', $now);
[$status] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 409, 'write refused while the engine runs');

[$req, $stamp] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
[$status, $reply] = call('POST', '/api/v1/coding/prepare', $req, $token);
$plan = $status === 200 ? $client->open($reply, 'prepare', $stamp) : null;
check(is_array($plan) && $plan['command'] === '2E 30 01 01 00' && $plan['expected'] === '0100', 'prepare derives the 2E write command and expected bytes');

[$req] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => 'FF', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
[$status] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 400, 'value outside the feature options refused');

[$req, $stamp] = $client->request(['operation' => $plan['operation'], 'observed' => '0000'], 'result', $now);
[$status, $reply] = call('POST', '/api/v1/coding/result', $req, $token);
check($status === 200 && $client->open($reply, 'result', $stamp)['state'] === 'failed', 'wrong re-read marks the write failed');

[$req, $stamp] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
$plan = $client->open(call('POST', '/api/v1/coding/prepare', $req, $token)[1], 'prepare', $stamp);
[$req, $stamp] = $client->request(['operation' => $plan['operation'], 'observed' => '0100'], 'result', $now);
[$status, $reply] = call('POST', '/api/v1/coding/result', $req, $token);
check($status === 200 && $client->open($reply, 'result', $stamp)['state'] === 'verified', 'matching re-read verifies the write');
check($val('SELECT state FROM coding_operations WHERE id = ?', [$plan['operation']]) === 'verified', 'operation stored as verified');
check(!str_contains((string) $val('SELECT CAST(encrypted_snapshot AS TEXT) FROM coding_backups WHERE operation_id = ?', [$plan['operation']]), '0100'), 'backup stored encrypted');

[$req, $stamp] = $client->request(['operation' => $plan['operation'], 'current' => '0100', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'restore', $now);
[$status, $reply] = call('POST', '/api/v1/coding/restore', $req, $token);
$undo = $status === 200 ? $client->open($reply, 'restore', $stamp) : null;
check(is_array($undo) && $undo['command'] === '2E 30 01 00 00' && $undo['restore'] === true, 'restore returns the original bytes');

[$req, $stamp] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
call('POST', '/api/v1/coding/prepare', $req, $token);
[$status] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 409 || $status === 400, 'a prepare request id cannot be replayed');

$pdo->prepare('INSERT INTO platforms (id, make, series) VALUES (900, ?, ?)')->execute(['VAG', 'SAFETY']);
$pdo->prepare('INSERT INTO modules (id, platform_id, profile_key, ecu_module, feature_count, categories, payload, payload_sha256, imported_at) VALUES (900, 900, ?, ?, 1, ?, ?, ?, 1)')
    ->execute(['airbag-key', 'AIRBAG_15', '{}', (\OBDeep\Crypto::fromConfig($config['keys']))->seal(json_encode(['features' => [['id' => 'f0', 'value_kind' => 'enum', 'label' => 'x', 'conditions' => [['did' => '1000', 'byte_index' => 0, 'bit_mask' => 'FF', 'value_kind' => 'enum', 'values' => [['value' => '01']]]]]]]), 'airbag-key'), hash('sha256', 'x', true)]);
[$req] = $client->request(['module' => 900, 'feature' => 'f0', 'value' => '01', 'current' => '00', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
[$status, $body] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 403 && $body['error'] === 'safety_critical_module', 'airbag module stays read-only');

// --- unverified-write gate (the car's module variant must confirm the feature) -----------------
$allowUnverified(false);
[$req] = $client->request(['module' => $writeModule, 'feature' => 'f0', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000], 'prepare', $now);
[$status, $body] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 409 && $body['error'] === 'unverified_profile', 'unknown feature is blocked when unverified writes are off');

[$req, $stamp] = $client->request(['module' => $writeModule, 'feature' => 'f1', 'value' => '01', 'current' => '0000', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000, 'part' => '5Q0937084AG'], 'prepare', $now);
[$status, $reply] = call('POST', '/api/v1/coding/prepare', $req, $token);
$matched = $status === 200 ? $client->open($reply, 'prepare', $stamp) : null;
check(is_array($matched) && $matched['command'] === '2E 30 01 01 00', 'a part-matched feature writes even with the gate on');

[$req] = $client->request(['module' => $writeModule, 'feature' => 'f1', 'value' => '01', 'current' => '0100', 'vin' => $vin, 'speed' => 0, 'rpm' => 0, 'millivolts' => 14000, 'part' => '5Q0937084AG'], 'prepare', $now);
[$status, $body] = call('POST', '/api/v1/coding/prepare', $req, $token);
check($status === 409 && $body['error'] === 'unchanged', 'a no-op write reports unchanged, not a generic error');

// --- self-service registration -----------------------------------------------------------------
$setConfig = function (string $key, mixed $value) use ($pdo): void {
    $pdo->prepare('DELETE FROM app_config WHERE config_key = ?')->execute([$key]);
    $pdo->prepare('INSERT INTO app_config (config_key, config_value) VALUES (?, ?)')->execute([$key, json_encode($value)]);
};
[$status, $st] = call('GET', '/api/v1/status');
check($status === 200 && $st['registration'] === true && array_key_exists('support', $st), 'status advertises registration and support');
$setConfig('registration_enabled', false);
[$status, $body] = call('POST', '/api/v1/auth/register', ['name' => 'yeni.kullanici', 'password' => 'guclu-sifre-9', 'device' => $device(40)]);
check($status === 403 && $body['error'] === 'registration_closed', 'registration can be closed from the panel');
$setConfig('registration_enabled', true);
$setConfig('default_max_devices', 1);
$setConfig('new_user_premium_days', 7);
[$status, $body] = call('POST', '/api/v1/auth/register', ['name' => 'a', 'password' => 'guclu-sifre-9', 'device' => $device(40)]);
check($status === 400 && $body['error'] === 'invalid_name', 'registration validates the name');
[$status, $body] = call('POST', '/api/v1/auth/register', ['name' => 'yeni.kullanici', 'password' => 'kisa', 'device' => $device(40)]);
check($status === 400 && $body['error'] === 'weak_password', 'registration needs a strong password');
[$status, $reg] = call('POST', '/api/v1/auth/register', ['name' => 'Yeni.Kullanici', 'password' => 'guclu-sifre-9', 'device' => $device(40), 'device_name' => 'iPhone']);
check($status === 200 && strlen($reg['access_token'] ?? '') === 43, 'registration signs the device in');
[$status, $body] = call('POST', '/api/v1/auth/register', ['name' => 'yeni.kullanici', 'password' => 'guclu-sifre-9', 'device' => $device(41)]);
check($status === 409 && $body['error'] === 'name_taken', 'taken name refused');
[$status, $acc] = call('GET', '/api/v1/account', null, $reg['access_token']);
check($status === 200 && $acc['name'] === 'yeni.kullanici' && $acc['max_devices'] === 1 && $acc['devices_used'] === 1 && $acc['premium'] === true,
    'new account gets the panel defaults (device limit, trial premium)');
check(($acc['devices'][0]['current'] ?? null) === true && !isset($acc['devices'][0]['identifier']) && !str_contains(json_encode($acc), $device(40)),
    'account marks this device and never echoes device identifiers');

// --- account rules applied on every request -------------------------------------------------
$uid = (int) $pdo->query("SELECT id FROM users WHERE login = 'yeni.kullanici'")->fetchColumn();
$pdo->exec("UPDATE users SET max_devices = 2 WHERE id = $uid");
[$status, $second] = call('POST', '/api/v1/auth/session', ['name' => 'yeni.kullanici', 'password' => 'guclu-sifre-9', 'device' => $device(42)]);
check($status === 200, 'raised limit lets a second device in');
$pdo->exec("UPDATE users SET max_devices = 1 WHERE id = $uid");
[$status, $body] = call('GET', '/api/v1/account', null, $second['access_token']);
check($status === 403 && $body['error'] === 'device_limit', 'lowered limit locks the newest device on its next request');
[$status, $body] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $second['refresh_token']]);
check($status === 403 && $body['error'] === 'device_limit', 'and its refresh');
[$status] = call('GET', '/api/v1/account', null, $reg['access_token']);
check($status === 200, 'the oldest device keeps access');
$pdo->exec("UPDATE devices SET revoked = 1 WHERE user_id = $uid AND identifier = '" . $device(40) . "'");
[$status, $body] = call('GET', '/api/v1/account', null, $reg['access_token']);
check($status === 403 && $body['error'] === 'device_revoked', 'revoked device is told so');
[$status, $body] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $reg['refresh_token']]);
check($status === 403 && $body['error'] === 'device_revoked', 'revoked device cannot refresh');
$pdo->exec("UPDATE devices SET revoked = 0 WHERE user_id = $uid");
$pdo->exec("UPDATE sessions SET revoked = 1 WHERE device_id IN (SELECT id FROM devices WHERE user_id = $uid)");
[$status, $body] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $reg['refresh_token']]);
check($status === 401 && $body['error'] === 'session_revoked', 'ended session is reported as such');
$pdo->exec("UPDATE users SET status = 'suspended' WHERE id = $uid");
[$status, $body] = call('POST', '/api/v1/auth/refresh', ['refresh_token' => $reg['refresh_token']]);
check($status === 403 && $body['error'] === 'account_suspended', 'suspended account cannot refresh');

// --- maintenance carries the panel message ---------------------------------------------------
$setConfig('maintenance_mode', true);
$setConfig('maintenance_message', 'Sunucu taşınıyor, 20 dakika.');
[$status, $body] = call('GET', '/api/v1/account', null, $token);
check($status === 503 && $body['error'] === 'maintenance' && $body['message'] === 'Sunucu taşınıyor, 20 dakika.', 'maintenance reply carries the panel message');
[$status, $st] = call('GET', '/api/v1/status');
check($status === 200 && $st['maintenance'] === true && $st['message'] === 'Sunucu taşınıyor, 20 dakika.', 'status reports maintenance and message');
$setConfig('maintenance_mode', false);
[$status, $st] = call('GET', '/api/v1/status');
check($status === 200 && $st['maintenance'] === false, 'maintenance off is visible at once');


exec('rm -rf ' . escapeshellarg($dir));
printf("%d checks, %d failed\n", $checks, $failures);
exit($failures === 0 ? 0 : 1);
