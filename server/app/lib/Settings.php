<?php
declare(strict_types=1);

namespace OBDeep;

/**
 * The app-facing switches the admin panel manages (app_config: JSON values keyed by name).
 * 'maintenance' is the 2.x name of 'maintenance_mode'.
 */
final class Settings
{
    private const ALIASES = ['maintenance' => 'maintenance_mode'];

    public function __construct(private readonly Db $db)
    {
    }

    public function get(string $name, string $default = ''): string
    {
        $raw = $this->db->value('SELECT config_value FROM app_config WHERE config_key = ?', [self::ALIASES[$name] ?? $name]);
        if ($raw === null) {
            return $default;
        }
        $value = json_decode((string) $raw, true);
        return is_scalar($value) ? (is_bool($value) ? ($value ? '1' : '0') : (string) $value) : (string) $raw;
    }

    public function bool(string $name, bool $default = false): bool
    {
        return in_array(strtolower($this->get($name, $default ? '1' : '0')), ['1', 'true', 'yes', 'on'], true);
    }

    public function set(string $name, string|bool|int $value): void
    {
        $key = self::ALIASES[$name] ?? $name;
        $encoded = json_encode($value, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        if ($this->db->run('UPDATE app_config SET config_value = ? WHERE config_key = ?', [$encoded, $key])->rowCount() === 0) {
            $this->db->insertIgnore('app_config', ['config_key' => $key, 'config_value' => $encoded]);
        }
    }
}
