<?php
declare(strict_types=1);

namespace OBDeep\Admin;

/** RFC 6238 TOTP (SHA-1, 30 s, 6 digits) — what every authenticator app speaks. */
final class Totp
{
    private const ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

    public static function secret(): string
    {
        return random_bytes(20);
    }

    public static function base32(string $raw): string
    {
        $bits = '';
        foreach (str_split($raw) as $byte) {
            $bits .= str_pad(decbin(ord($byte)), 8, '0', STR_PAD_LEFT);
        }
        $out = '';
        foreach (str_split($bits, 5) as $chunk) {
            $out .= self::ALPHABET[bindec(str_pad($chunk, 5, '0'))];
        }
        return $out;
    }

    public static function code(string $secret, int $step): string
    {
        $hash = hash_hmac('sha1', pack('J', $step), $secret, true);
        $offset = ord($hash[19]) & 0x0F;
        $value = ((ord($hash[$offset]) & 0x7F) << 24) | (ord($hash[$offset + 1]) << 16) | (ord($hash[$offset + 2]) << 8) | ord($hash[$offset + 3]);
        return str_pad((string) ($value % 1_000_000), 6, '0', STR_PAD_LEFT);
    }

    /** Accepts the current step ±1. Returns the matched step, refusing any step at or before $lastStep (no replay). */
    public static function verify(string $secret, string $code, int $now, int $lastStep): ?int
    {
        if (!preg_match('/^\d{6}$/', $code)) {
            return null;
        }
        $current = intdiv($now, 30);
        foreach ([$current - 1, $current, $current + 1] as $step) {
            if ($step > $lastStep && hash_equals(self::code($secret, $step), $code)) {
                return $step;
            }
        }
        return null;
    }

    public static function uri(string $secret, string $account): string
    {
        return 'otpauth://totp/' . rawurlencode('OBDeep:' . $account) . '?secret=' . self::base32($secret) . '&issuer=OBDeep&digits=6&period=30';
    }

    /** Ten one-time recovery codes; only their hashes are stored. */
    public static function recoveryCodes(): array
    {
        $codes = [];
        for ($i = 0; $i < 10; $i++) {
            $codes[] = implode('-', str_split(strtoupper(bin2hex(random_bytes(5))), 5));
        }
        return $codes;
    }
}
