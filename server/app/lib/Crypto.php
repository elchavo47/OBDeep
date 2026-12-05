<?php
declare(strict_types=1);

namespace OBDeep;

/**
 * Wire format shared with iOS CodingEnvelope.swift (and the former Python server):
 *  - X25519 between the client's one-request key and the server exchange key
 *  - HKDF-SHA256, salt = 16-byte request id, info = "obdeep/coding/v1/request|response"
 *  - AES-256-GCM, combined = nonce(12) || ciphertext || tag(16), AAD = "<stage>:" || request id
 *  - response signature = Ed25519(AAD || ":" || base64(payload))
 * Storage blobs: 0x01 || nonce || AES-256-GCM(gzip(json)), AAD = "OBDeep/module/v1:" || record key.
 */
final class Crypto
{
    private string $exchangeSecret;
    private string $exchangePublic;
    private string $signSecret;
    private string $signPublic;

    public function __construct(private readonly string $storageKey, string $exchangeSeed, string $signingSeed)
    {
        foreach ([$storageKey, $exchangeSeed, $signingSeed] as $key) {
            if (strlen($key) !== 32) {
                throw new \InvalidArgumentException('Keys must be 32 bytes');
            }
        }
        $this->exchangeSecret = $exchangeSeed;
        $this->exchangePublic = sodium_crypto_scalarmult_base($exchangeSeed);
        $pair = sodium_crypto_sign_seed_keypair($signingSeed);
        $this->signSecret = sodium_crypto_sign_secretkey($pair);
        $this->signPublic = sodium_crypto_sign_publickey($pair);
    }

    public static function fromConfig(array $keys): self
    {
        $decode = static function (string $name) use ($keys): string {
            $raw = base64_decode((string) ($keys[$name] ?? ''), true);
            if ($raw === false || strlen($raw) !== 32) {
                throw new \RuntimeException("config keys.$name must be 32 bytes, base64");
            }
            return $raw;
        };
        return new self($decode('storage'), $decode('exchange'), $decode('signing'));
    }

    public function publicKeys(): array
    {
        return ['exchange' => base64_encode($this->exchangePublic), 'signing' => base64_encode($this->signPublic)];
    }

    // MARK: storage

    public function seal(string $plaintext, string $context): string
    {
        $nonce = random_bytes(12);
        $tag = '';
        $cipher = openssl_encrypt(gzencode($plaintext, 9), 'aes-256-gcm', $this->storageKey, OPENSSL_RAW_DATA, $nonce, $tag, 'OBDeep/module/v1:' . $context, 16);
        if ($cipher === false) {
            throw new \RuntimeException('encryption failed');
        }
        return "\x01" . $nonce . $cipher . $tag;
    }

    public function open(string $blob, string $context): string
    {
        if (strlen($blob) < 29 || $blob[0] !== "\x01") {
            throw new \RuntimeException('invalid storage blob');
        }
        $plain = openssl_decrypt(substr($blob, 13, -16), 'aes-256-gcm', $this->storageKey, OPENSSL_RAW_DATA,
            substr($blob, 1, 12), substr($blob, -16), 'OBDeep/module/v1:' . $context);
        $inflated = $plain === false ? false : gzdecode($plain);
        if ($inflated === false) {
            throw new \RuntimeException('storage blob failed authentication');
        }
        return $inflated;
    }

    // MARK: request / response envelopes

    /** @return array{0:string,1:string,2:array} client key, request id, decrypted message */
    public function openRequest(array $body, string $stage, int $now, int $maxSkew = 30): array
    {
        $peer = self::b64($body['client_key'] ?? null, 32);
        $stamp = self::b64($body['request_id'] ?? null, 16);
        $combined = self::b64($body['payload'] ?? null);
        if ($peer === null || $stamp === null || $combined === null || strlen($combined) < 28 || strlen($combined) > 4096) {
            throw new ApiError(400, 'invalid_coding_envelope');
        }
        $binding = $stage . ':' . $stamp;
        $key = $this->derive($peer, $stamp, 'request');
        $plain = openssl_decrypt(substr($combined, 12, -16), 'aes-256-gcm', $key, OPENSSL_RAW_DATA,
            substr($combined, 0, 12), substr($combined, -16), $binding);
        $message = $plain === false ? null : json_decode($plain, true, 8);
        if (!is_array($message) || !is_int($message['at'] ?? null) || abs($message['at'] - $now) > $maxSkew) {
            throw new ApiError(400, 'invalid_coding_envelope');
        }
        return [$peer, $stamp, $message];
    }

    public function sealResponse(array $message, string $stage, string $peer, string $stamp): array
    {
        $binding = $stage . ':' . $stamp;
        $nonce = random_bytes(12);
        $tag = '';
        $json = json_encode($message, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
        $cipher = openssl_encrypt($json, 'aes-256-gcm', $this->derive($peer, $stamp, 'response'), OPENSSL_RAW_DATA, $nonce, $tag, $binding, 16);
        $payload = base64_encode($nonce . $cipher . $tag);
        $signature = sodium_crypto_sign_detached($binding . ':' . $payload, $this->signSecret);
        return ['request_id' => base64_encode($stamp), 'payload' => $payload, 'signature' => base64_encode($signature)];
    }

    private function derive(string $peer, string $stamp, string $direction): string
    {
        try {
            $shared = sodium_crypto_scalarmult($this->exchangeSecret, $peer);
        } catch (\SodiumException) {
            throw new ApiError(400, 'invalid_coding_envelope');
        }
        return hash_hkdf('sha256', $shared, 32, 'obdeep/coding/v1/' . $direction, $stamp);
    }

    private static function b64(mixed $value, ?int $size = null): ?string
    {
        if (!is_string($value) || strlen($value) > 8192) {
            return null;
        }
        $raw = base64_decode($value, true);
        return $raw === false || ($size !== null && strlen($raw) !== $size) ? null : $raw;
    }
}
