<?php
declare(strict_types=1);

namespace OBDeep\Admin;

use OBDeep\Db;

/**
 * Applies a backend update from a ZIP and can roll it back.
 *
 * The ZIP must contain `manifest.json` ({"version": "...", "files": {"src/Foo.php": "<sha256>", ...}}) and the
 * files themselves under `payload/`. Every file's sha256 is verified against the manifest, every target path must
 * sit under an allowed root (src/, schema/, data/) with no "..", and the whole set is written only after all
 * checks pass. The current copies are backed up first; any write failure restores the backup, so an update is
 * all-or-nothing. History and backups let the admin roll back to an earlier version.
 */
final class Updater
{
    private const ALLOWED = ['src/', 'schema/', 'data/'];
    private const MAX_FILES = 2000;
    private const MAX_BYTES = 64 * 1024 * 1024;

    public function __construct(private readonly Db $db, private readonly string $base)
    {
    }

    public function backupsDir(): string
    {
        return $this->base . '/backups';
    }

    /** @return array{version:string,files:int,sha256:string,backup:string} on success; throws UpdateError otherwise. */
    public function apply(string $zipPath, ?int $adminId, int $now): array
    {
        if (!class_exists(\ZipArchive::class)) {
            $this->record($adminId, '-', 'update', 0, '', '', 'failed', 'ZipArchive yok', $now);
            throw new UpdateError('Sunucuda ZIP desteği yok.');
        }
        $sha = hash_file('sha256', $zipPath) ?: '';
        $zip = new \ZipArchive();
        if ($zip->open($zipPath) !== true) {
            throw new UpdateError('ZIP açılamadı.');
        }
        try {
            $manifest = $this->manifest($zip);
            $version = $manifest['version'];
            $files = $manifest['files'];
            $plan = [];
            $total = 0;
            foreach ($files as $path => $expected) {
                $this->checkPath($path);
                $data = $zip->getFromName('payload/' . $path);
                if ($data === false) {
                    throw new UpdateError("Pakette eksik dosya: $path");
                }
                $total += strlen($data);
                if ($total > self::MAX_BYTES) {
                    throw new UpdateError('Güncelleme paketi çok büyük.');
                }
                if (!hash_equals(strtolower((string) $expected), hash('sha256', $data))) {
                    throw new UpdateError("Bütünlük hatası: $path");
                }
                $plan[$path] = $data;
            }
            if ($plan === []) {
                throw new UpdateError('Pakette dosya yok.');
            }
            $backup = $this->backup(array_keys($plan), $version, $now);
            try {
                foreach ($plan as $path => $data) {
                    $this->write($this->base . '/' . $path, $data);
                }
            } catch (\Throwable $error) {
                $this->restore($backup);
                $this->record($adminId, $version, 'update', count($plan), $sha, $backup, 'rolled_back', $error->getMessage(), $now);
                throw new UpdateError('Yazma hatası, değişiklikler geri alındı: ' . $error->getMessage());
            }
            $this->record($adminId, $version, 'update', count($plan), $sha, $backup, 'applied', '', $now);
            return ['version' => $version, 'files' => count($plan), 'sha256' => $sha, 'backup' => $backup];
        } finally {
            $zip->close();
        }
    }

    public function rollback(string $backup, ?int $adminId, int $now): int
    {
        if (!preg_match('/^[0-9]{8}-[0-9]{6}-[A-Za-z0-9._-]{1,40}$/', $backup)) {
            throw new UpdateError('Geçersiz yedek adı.');
        }
        $dir = $this->backupsDir() . '/' . $backup;
        if (!is_dir($dir)) {
            throw new UpdateError('Yedek bulunamadı.');
        }
        $count = $this->restore($backup);
        $this->record($adminId, $this->versionOf($backup), 'rollback', $count, '', $backup, 'applied', '', $now);
        return $count;
    }

    public function history(int $limit = 50): array
    {
        return $this->db->all('SELECT h.*, a.login FROM update_history h LEFT JOIN admins a ON a.id = h.admin_id ORDER BY h.id DESC LIMIT ' . max(1, min(200, $limit)));
    }

    public function backups(): array
    {
        $list = [];
        foreach (glob($this->backupsDir() . '/*', GLOB_ONLYDIR) ?: [] as $dir) {
            $list[] = ['name' => basename($dir), 'at' => (int) filemtime($dir), 'files' => iterator_count(new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS)))];
        }
        usort($list, static fn(array $a, array $b): int => $b['at'] <=> $a['at']);
        return $list;
    }

    private function manifest(\ZipArchive $zip): array
    {
        $raw = $zip->getFromName('manifest.json');
        $data = $raw === false ? null : json_decode($raw, true);
        if (!is_array($data) || !is_string($data['version'] ?? null) || !preg_match('/^[A-Za-z0-9._-]{1,40}$/', $data['version'])
            || !is_array($data['files'] ?? null) || count($data['files']) > self::MAX_FILES || $data['files'] === []) {
            throw new UpdateError('manifest.json geçersiz.');
        }
        foreach ($data['files'] as $path => $hash) {
            if (!is_string($path) || !is_string($hash) || !preg_match('/^[0-9a-f]{64}$/i', $hash)) {
                throw new UpdateError('manifest.json dosya listesi geçersiz.');
            }
        }
        return $data;
    }

    private function checkPath(string $path): void
    {
        if (str_contains($path, '..') || str_contains($path, "\0") || str_starts_with($path, '/') || strlen($path) > 200) {
            throw new UpdateError("Güvensiz yol: $path");
        }
        foreach (self::ALLOWED as $root) {
            if (str_starts_with($path, $root)) {
                return;
            }
        }
        throw new UpdateError("İzin verilmeyen yol: $path");
    }

    /** Copies the current version of each file into backups/<stamp>-<version>/, keeping relative structure. */
    private function backup(array $paths, string $version, int $now): string
    {
        $name = gmdate('Ymd-His', $now) . '-' . preg_replace('/[^A-Za-z0-9._-]/', '', $version);
        $dir = $this->backupsDir() . '/' . $name;
        foreach ($paths as $path) {
            $source = $this->base . '/' . $path;
            if (is_file($source)) {
                $this->write($dir . '/' . $path, (string) file_get_contents($source));
            } else {
                // Record that this path did not exist, so rollback can delete it.
                $this->write($dir . '/' . $path . '.absent', '');
            }
        }
        $this->prune();
        return $name;
    }

    private function restore(string $backup): int
    {
        $dir = $this->backupsDir() . '/' . $backup;
        $count = 0;
        $iterator = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS));
        foreach ($iterator as $file) {
            $relative = substr($file->getPathname(), strlen($dir) + 1);
            if (str_ends_with($relative, '.absent')) {
                @unlink($this->base . '/' . substr($relative, 0, -strlen('.absent')));
            } else {
                $this->write($this->base . '/' . $relative, (string) file_get_contents($file->getPathname()));
            }
            $count++;
        }
        return $count;
    }

    /** Keeps the newest 10 backups. */
    private function prune(): void
    {
        $dirs = glob($this->backupsDir() . '/*', GLOB_ONLYDIR) ?: [];
        usort($dirs, static fn(string $a, string $b): int => filemtime($b) <=> filemtime($a));
        foreach (array_slice($dirs, 10) as $old) {
            $this->removeTree($old);
        }
    }

    private function removeTree(string $dir): void
    {
        $iterator = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($dir, \FilesystemIterator::SKIP_DOTS), \RecursiveIteratorIterator::CHILD_FIRST);
        foreach ($iterator as $file) {
            $file->isDir() ? @rmdir($file->getPathname()) : @unlink($file->getPathname());
        }
        @rmdir($dir);
    }

    private function versionOf(string $backup): string
    {
        return preg_replace('/^[0-9]{8}-[0-9]{6}-/', '', $backup);
    }

    /** Atomic write: temp file in the same directory, then rename. */
    private function write(string $path, string $data): void
    {
        $dir = dirname($path);
        if (!is_dir($dir) && !mkdir($dir, 0750, true) && !is_dir($dir)) {
            throw new \RuntimeException("klasör oluşturulamadı: $dir");
        }
        $temp = $dir . '/.tmp-' . bin2hex(random_bytes(6));
        if (file_put_contents($temp, $data, LOCK_EX) === false || !rename($temp, $path)) {
            @unlink($temp);
            throw new \RuntimeException("yazılamadı: " . basename($path));
        }
        @chmod($path, 0640);
    }

    private function record(?int $adminId, string $version, string $action, int $files, string $sha, string $backup, string $result, string $detail, int $now): void
    {
        $this->db->run('INSERT INTO update_history (at, admin_id, version, action, files, sha256, backup, result, detail) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [$now, $adminId, mb_substr($version, 0, 40), $action, $files, $sha, mb_substr($backup, 0, 80), $result, mb_substr($detail, 0, 200)]);
    }
}

final class UpdateError extends \RuntimeException
{
}
