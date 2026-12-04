<?php
declare(strict_types=1);

namespace OBDeep;

/** Small key/value settings backed by the `settings` table (maintenance flag, etc.). */
final class Settings
{
    public function __construct(private readonly Db $db)
    {
    }

    public function get(string $name, string $default = ''): string
    {
        $value = $this->db->value('SELECT value FROM settings WHERE name = ?', [$name]);
        return $value === null ? $default : (string) $value;
    }

    public function bool(string $name): bool
    {
        return $this->get($name) === '1';
    }

    public function set(string $name, string $value): void
    {
        $sql = $this->db->driver === 'mysql'
            ? 'INSERT INTO settings (name, value, updated_at) VALUES (?, ?, ?) ON DUPLICATE KEY UPDATE value = VALUES(value), updated_at = VALUES(updated_at)'
            : 'INSERT INTO settings (name, value, updated_at) VALUES (?, ?, ?) ON CONFLICT (name) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at';
        $this->db->run($sql, [$name, mb_substr($value, 0, 255), time()]);
    }
}
