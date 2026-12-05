<?php
// OBDeep sunucu ayarları örneği. Kurulum sihirbazı (/install) config.php dosyasını kendisi yazar;
// elle kuracaksan bunu config.php olarak kopyala. config.php'yi asla paylaşma ve depoya koyma.
// 2.x'ten yükseltmede bu dosyaya gerek yok: private/config/config.php olduğu gibi okunur.
return [
    'app' => ['name' => 'OBDeep', 'url' => 'https://obdeep.example.com'],
    'db' => ['host' => 'localhost', 'port' => 3306, 'name' => 'obdeep', 'user' => 'obdeep', 'pass' => 'CHANGE_ME', 'charset' => 'utf8mb4'],
    // Panel sırlarını (Telegram belirteci, 2FA, yedek şifresi) ve denetim zincirini koruyan ana anahtar: 96 onaltılık karakter.
    'security' => ['master_key' => 'CHANGE_ME_TO_96_HEX_CHARS'],
    // Kodlama anahtarları (base64, 32 bayt): php bin/keys.php. signing'in açık anahtarı uygulamaya gömülüdür.
    'keys' => ['storage' => '', 'exchange' => '', 'signing' => '', 'pepper' => ''],
    'limits' => [
        'requests_per_minute_per_ip' => 120,
        'module_lists_per_hour' => 60,
        'module_requests_per_minute' => 30,
        'modules_per_day' => 60,
        'platforms_per_day' => 4,
        'refusals_before_suspend' => 25,
    ],
    // Cloudflare arkasında: true + 'HTTP_CF_CONNECTING_IP'. Değilse false bırak.
    'trusted_proxy' => false,
    'trusted_proxy_ip_header' => '',
];
