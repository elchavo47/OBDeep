<?php
declare(strict_types=1);

namespace OBDeep;

use PDO;
use PDOStatement;

/** Thin PDO wrapper. Every query is prepared; emulated prepares are off. */
final class Db
{
    public readonly PDO $pdo;
    public readonly string $driver;

    public function __construct(array $config)
    {
        $this->pdo = new PDO($config['dsn'], $config['user'] ?? null, $config['pass'] ?? null, [
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
            PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
            PDO::ATTR_EMULATE_PREPARES => false,
            PDO::ATTR_STRINGIFY_FETCHES => false,
        ]);
        $this->driver = (string) $this->pdo->getAttribute(PDO::ATTR_DRIVER_NAME);
        if ($this->driver === 'sqlite') {
            $this->pdo->exec('PRAGMA foreign_keys = ON');
        } elseif ($this->driver === 'mysql') {
            $this->pdo->exec("SET SESSION sql_mode = 'STRICT_ALL_TABLES,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO'");
        }
    }

    public function run(string $sql, array $params = []): PDOStatement
    {
        $statement = $this->pdo->prepare($sql);
        $statement->execute($params);
        return $statement;
    }

    public function one(string $sql, array $params = []): ?array
    {
        $row = $this->run($sql, $params)->fetch();
        return $row === false ? null : $row;
    }

    public function all(string $sql, array $params = []): array
    {
        return $this->run($sql, $params)->fetchAll();
    }

    public function value(string $sql, array $params = []): mixed
    {
        $value = $this->run($sql, $params)->fetchColumn();
        return $value === false ? null : $value;
    }

    public function transaction(callable $work): mixed
    {
        $this->pdo->beginTransaction();
        try {
            $result = $work($this);
            $this->pdo->commit();
            return $result;
        } catch (\Throwable $error) {
            $this->pdo->rollBack();
            throw $error;
        }
    }

    /** Atomically increments a counter row and returns the new value. */
    public function increment(string $scope, int $bucket): int
    {
        $sql = $this->driver === 'mysql'
            ? 'INSERT INTO rate_counts (scope, bucket, count) VALUES (?, ?, 1) ON DUPLICATE KEY UPDATE count = count + 1'
            : 'INSERT INTO rate_counts (scope, bucket, count) VALUES (?, ?, 1) ON CONFLICT (scope, bucket) DO UPDATE SET count = count + 1';
        $this->run($sql, [$scope, $bucket]);
        return (int) $this->value('SELECT count FROM rate_counts WHERE scope = ? AND bucket = ?', [$scope, $bucket]);
    }

    /** Inserts a row unless the unique key already exists. */
    public function insertIgnore(string $table, array $row): void
    {
        $columns = implode(', ', array_keys($row));
        $marks = implode(', ', array_fill(0, count($row), '?'));
        $verb = $this->driver === 'mysql' ? 'INSERT IGNORE' : 'INSERT OR IGNORE';
        $this->run("$verb INTO $table ($columns) VALUES ($marks)", array_values($row));
    }
}
