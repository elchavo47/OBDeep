<?php
declare(strict_types=1);

/**
 * Imports the coding profiles (one JSON file per ECU module) and the vehicle map.
 *
 *   php bin/import.php --profiles=/path/to/profiles            # writes straight into the configured database
 *   php bin/import.php --profiles=/path/to/profiles --sql=out  # writes out/NNN.sql.php chunks for the web installer
 *
 * The catalogue tables (generations, platforms, generation_platforms, modules) are replaced as a whole.
 * Module contents are gzip-compressed and AES-256-GCM encrypted with keys.storage from config.php,
 * so a database dump alone does not reveal them. Run it with the same config.php the server uses.
 */
require dirname(__DIR__) . '/src/bootstrap.php';

use OBDeep\Crypto;
use OBDeep\Db;

const BINARY_COLUMNS = ['payload', 'payload_sha256'];

interface Sink
{
    public function reset(): void;
    public function insert(string $table, array $row): void;
    public function finish(): void;
}

final class DbSink implements Sink
{
    private int $pending = 0;

    public function __construct(private readonly Db $db)
    {
    }

    public function reset(): void
    {
        $this->db->pdo->beginTransaction();
        foreach (['generation_platforms', 'modules', 'platforms', 'generations'] as $table) {
            $this->db->run("DELETE FROM $table");
        }
    }

    public function insert(string $table, array $row): void
    {
        $columns = implode(', ', array_keys($row));
        $marks = implode(', ', array_fill(0, count($row), '?'));
        $statement = $this->db->pdo->prepare("INSERT INTO $table ($columns) VALUES ($marks)");
        $position = 1;
        foreach ($row as $column => $value) {
            $type = match (true) {
                is_int($value) => PDO::PARAM_INT,
                $value === null => PDO::PARAM_NULL,
                in_array($column, BINARY_COLUMNS, true) => PDO::PARAM_LOB,
                default => PDO::PARAM_STR,
            };
            $statement->bindValue($position++, $value, $type);
        }
        $statement->execute();
    }

    public function finish(): void
    {
        $this->db->pdo->commit();
    }
}

final class SqlSink implements Sink
{
    private int $part = 0;
    private int $size = 0;
    /** @var resource|null */
    private $file = null;

    public function __construct(private readonly string $directory, private readonly int $limit)
    {
        if (!is_dir($directory) && !mkdir($directory, 0700, true)) {
            throw new RuntimeException("cannot create $directory");
        }
    }

    public function reset(): void
    {
        $this->write("SET NAMES utf8mb4;\nSET FOREIGN_KEY_CHECKS=0;\nDELETE FROM generation_platforms;\nDELETE FROM modules;\nDELETE FROM platforms;\nDELETE FROM generations;\nSET FOREIGN_KEY_CHECKS=1;\n");
    }

    public function insert(string $table, array $row): void
    {
        $values = [];
        foreach ($row as $column => $value) {
            $values[] = match (true) {
                $value === null => 'NULL',
                is_int($value) => (string) $value,
                in_array($column, BINARY_COLUMNS, true) || !preg_match('//u', $value) => '0x' . bin2hex($value),
                default => "'" . addcslashes($value, "\\'\0\n\r\x1a") . "'",
            };
        }
        $this->write('INSERT INTO ' . $table . ' (' . implode(', ', array_keys($row)) . ') VALUES (' . implode(', ', $values) . ");\n");
    }

    private function write(string $sql): void
    {
        if ($this->file === null || $this->size + strlen($sql) > $this->limit) {
            if ($this->file !== null) {
                fclose($this->file);
            }
            // .php with an exit guard: even a server that ignores .htaccess will not hand the file out.
            $this->file = fopen(sprintf('%s/%03d.sql.php', $this->directory, ++$this->part), 'wb');
            $this->size = 0;
            fwrite($this->file, "<?php exit; ?>\nSET NAMES utf8mb4;\n");
        }
        fwrite($this->file, $sql);
        $this->size += strlen($sql);
    }

    public function finish(): void
    {
        if ($this->file !== null) {
            fclose($this->file);
        }
        fprintf(STDERR, "\nwrote %d SQL files to %s, import them in order\n", $this->part, $this->directory);
    }
}

if (PHP_SAPI !== 'cli') {
    exit(1);
}
$options = getopt('', ['profiles:', 'map::', 'sql::', 'chunk-mb::']);
$profiles = $options['profiles'] ?? '';
$map = $options['map'] ?? dirname(__DIR__) . '/data/vehicle_map.json';
if (!is_dir($profiles)) {
    fwrite(STDERR, "usage: php bin/import.php --profiles=DIR [--map=FILE] [--sql=OUTDIR] [--chunk-mb=20]\n");
    exit(2);
}
$config = obdeep_config();
$crypto = Crypto::fromConfig($config['keys']);
$sink = isset($options['sql'])
    ? new SqlSink((string) $options['sql'], (int) ($options['chunk-mb'] ?? 20) * 1024 * 1024)
    : new DbSink(new Db($config['db']));

/** Parses a profile; tolerates raw control characters inside strings, which some files contain. */
function read_profile(string $path): ?array
{
    $raw = (string) file_get_contents($path);
    $data = json_decode($raw, true, 512);
    if (!is_array($data)) {
        $escaped = preg_replace_callback('/[\x00-\x08\x0B\x0C\x0E-\x1F]/', static fn(array $m): string => sprintf('\\u%04x', ord($m[0])), $raw);
        $escaped = preg_replace_callback('/"(?:[^"\\\\]|\\\\.)*"/s', static fn(array $m): string => str_replace(["\r", "\n", "\t"], ['\\r', '\\n', '\\t'], $m[0]), (string) $escaped);
        $data = json_decode((string) $escaped, true, 512);
    }
    return is_array($data) ? $data : null;
}

$started = microtime(true);
$now = time();
$sink->reset();

$generations = json_decode((string) file_get_contents($map), true, 64, JSON_THROW_ON_ERROR)['generations'];
$seriesToGenerations = [];
foreach ($generations as $generation) {
    $sink->insert('generations', [
        'id' => $generation['id'], 'make' => $generation['make'], 'model' => $generation['model'], 'name' => $generation['name'],
        'years' => $generation['years'] ?? '', 'generic' => empty($generation['generic']) ? 0 : 1,
        'vin_codes' => implode(',', $generation['vin'] ?? []),
    ]);
    foreach ($generation['series'] as $series) {
        $seriesToGenerations[$series][] = $generation['id'];
    }
}

$platformIds = [];
$moduleId = 0;
$features = 0;
$failed = [];
$files = glob(rtrim($profiles, '/') . '/*.json') ?: [];
sort($files);
foreach ($files as $index => $path) {
    $profile = read_profile($path);
    if ($profile === null || !is_string($profile['make'] ?? null) || !is_string($profile['model'] ?? null)) {
        $failed[] = basename($path);
        continue;
    }
    $make = $profile['make'];
    $series = trim(explode(' — ', $profile['model'])[0]);
    $key = $make . ':' . $series;
    if (!isset($platformIds[$key])) {
        $platformIds[$key] = count($platformIds) + 1;
        $sink->insert('platforms', ['id' => $platformIds[$key], 'make' => $make, 'series' => $series]);
        foreach ($seriesToGenerations[$key] ?? [] as $generationId) {
            $sink->insert('generation_platforms', ['generation_id' => $generationId, 'platform_id' => $platformIds[$key]]);
        }
    }
    $profileKey = (string) ($profile['vehicle_series'] ?? basename($path, '.json'));
    $list = is_array($profile['features'] ?? null) ? array_values($profile['features']) : [];
    $json = json_encode(['features' => $list], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE | JSON_THROW_ON_ERROR);
    $sink->insert('modules', [
        'id' => ++$moduleId,
        'platform_id' => $platformIds[$key],
        'profile_key' => mb_substr($profileKey, 0, 120),
        'ecu_module' => mb_substr((string) ($profile['ecu_module'] ?? $profileKey), 0, 80),
        'can_address' => isset($profile['can_address']) ? mb_substr((string) $profile['can_address'], 0, 16) : null,
        'can_response' => isset($profile['can_response']) ? mb_substr((string) $profile['can_response'], 0, 16) : null,
        'addressing' => isset($profile['addressing']) ? mb_substr((string) $profile['addressing'], 0, 40) : null,
        'writable' => empty($profile['writable']) ? 0 : 1,
        'write_blocked_reason' => isset($profile['write_blocked_reason']) ? mb_substr((string) $profile['write_blocked_reason'], 0, 60) : null,
        'feature_count' => count($list),
        'categories' => json_encode($profile['categories'] ?? new stdClass(), JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE),
        'payload' => $crypto->seal($json, mb_substr($profileKey, 0, 120)),
        'payload_sha256' => hash('sha256', $json, true),
        'imported_at' => $now,
    ]);
    $features += count($list);
    if ($index % 500 === 0) {
        fprintf(STDERR, "\r%d/%d", $index, count($files));
    }
}
$sink->finish();

$unmapped = array_diff_key($platformIds, $seriesToGenerations);
fprintf(STDERR, "\r%d modules, %d features, %d platforms (%d without a vehicle name), %d failed in %.0fs\n",
    $moduleId, $features, count($platformIds), count($unmapped), count($failed), microtime(true) - $started);
foreach ($failed as $name) {
    fwrite(STDERR, "  failed: $name\n");
}
