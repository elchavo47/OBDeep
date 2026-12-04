<?php
// Copy to config.php (never commit it). Generate keys with: php bin/keys.php
return [
    'db' => [
        'dsn' => 'mysql:host=localhost;dbname=obdeep;charset=utf8mb4',
        'user' => 'obdeep',
        'pass' => 'change-me',
    ],
    'keys' => [
        'storage' => '',   // AES-256-GCM key for module blobs (base64, 32 bytes). Losing it makes the data unreadable.
        'exchange' => '',  // X25519 private key (base64, 32 bytes)
        'signing' => '',   // Ed25519 seed (base64, 32 bytes). Its public key is pinned in the app.
        'pepper' => '',    // HMAC key for token and IP hashes (base64, 32 bytes)
    ],
    'limits' => [
        'requests_per_minute_per_ip' => 120,
        'module_lists_per_hour' => 60,
        'module_requests_per_minute' => 30,
        'modules_per_day' => 60,
        'platforms_per_day' => 4,
        'refusals_before_suspend' => 25,
    ],
    'alerts' => ['telegram_token' => '', 'telegram_chat' => ''],
    // Behind Cloudflare: true + 'HTTP_CF_CONNECTING_IP'. Otherwise leave false.
    'trusted_proxy' => false,
    'trusted_proxy_ip_header' => '',
    'allow_http' => false,
];
