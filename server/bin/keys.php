<?php
declare(strict_types=1);

// Prints fresh keys for config.php. Generate once; keep them secret and backed up.
if (PHP_SAPI !== 'cli') {
    exit(1);
}
$keys = [];
foreach (['storage', 'exchange', 'signing', 'pepper'] as $name) {
    $keys[$name] = base64_encode(random_bytes(32));
}
$public = base64_encode(sodium_crypto_sign_publickey(sodium_crypto_sign_seed_keypair(base64_decode($keys['signing']))));
echo "'keys' => " . var_export($keys, true) . ",\n\n";
echo "Signing public key (pin this in the app): $public\n";
