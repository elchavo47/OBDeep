<?php
declare(strict_types=1);

spl_autoload_register(static function (string $class): void {
    if (str_starts_with($class, 'OBDeep\\')) {
        require __DIR__ . '/' . str_replace('\\', '/', substr($class, 7)) . '.php';
    }
});

/** Config lives outside the web root. OBDEEP_CONFIG may point elsewhere. */
function obdeep_config(): array
{
    $path = getenv('OBDEEP_CONFIG') ?: dirname(__DIR__) . '/config/config.php';
    if (!is_file($path)) {
        throw new RuntimeException('Missing config: copy config/config.example.php to config/config.php');
    }
    return require $path;
}
