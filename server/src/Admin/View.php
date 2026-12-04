<?php
declare(strict_types=1);

namespace OBDeep\Admin;

/** HTML helpers. Everything printed goes through h(); no inline script or style (strict CSP). */
final class View
{
    public static function h(mixed $value): string
    {
        return htmlspecialchars((string) $value, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
    }

    public static function date(int $at): string
    {
        return $at > 0 ? (new \DateTimeImmutable('@' . $at))->setTimezone(new \DateTimeZone('Europe/Istanbul'))->format('d.m.Y H:i') : '—';
    }

    public static function number(int|float $value): string
    {
        return number_format((float) $value, 0, ',', '.');
    }

    public static function ago(int $at, int $now): string
    {
        if ($at <= 0) {
            return 'hiç';
        }
        $d = max(0, $now - $at);
        return match (true) {
            $d < 60 => 'az önce',
            $d < 3600 => intdiv($d, 60) . ' dk önce',
            $d < 86400 => intdiv($d, 3600) . ' sa önce',
            default => intdiv($d, 86400) . ' gün önce',
        };
    }

    public static function badge(string $text, string $tone): string
    {
        return '<span class="badge ' . self::h($tone) . '">' . self::h($text) . '</span>';
    }

    /** POST form with CSRF token. $fields are hidden inputs; $body is trusted HTML built with h(). */
    public static function form(string $action, string $csrf, array $fields, string $body, string $confirm = '', string $class = ''): string
    {
        $html = '<form method="post" action="' . self::h($action) . '"' . ($class !== '' ? ' class="' . self::h($class) . '"' : '')
            . ($confirm !== '' ? ' data-confirm="' . self::h($confirm) . '"' : '') . '>'
            . '<input type="hidden" name="_csrf" value="' . self::h($csrf) . '">';
        foreach ($fields as $name => $value) {
            $html .= '<input type="hidden" name="' . self::h($name) . '" value="' . self::h($value) . '">';
        }
        return $html . $body . '</form>';
    }

    public static function page(string $title, string $content, ?array $admin, string $active, array $flash, string $base): string
    {
        $nav = '';
        if ($admin !== null) {
            $items = [
                '' => ['Genel bakış', 'viewer'], 'users' => ['Kullanıcılar', 'viewer'], 'events' => ['Güvenlik olayları', 'viewer'],
                'catalog' => ['Kodlama verisi', 'viewer'], 'ops' => ['İşletim', 'admin'], 'update' => ['Güncelleme', 'owner'],
                'audit' => ['Denetim kaydı', 'viewer'], 'security' => ['Güvenlik kontrolü', 'viewer'],
                'admins' => ['Yöneticiler', 'owner'], 'profile' => ['Profilim', 'viewer'],
            ];
            foreach ($items as $path => [$label, $role]) {
                if (Panel::rank($admin['role']) >= Panel::rank($role)) {
                    $nav .= '<a href="' . self::h($base . '/' . $path) . '"' . ($active === $path ? ' class="on"' : '') . '>' . self::h($label) . '</a>';
                }
            }
        }
        $messages = '';
        foreach ($flash as [$tone, $text]) {
            $messages .= '<div class="flash ' . self::h($tone) . '">' . self::h($text) . '</div>';
        }
        $side = $admin === null ? '' : '<aside><div class="brand">OBDeep<small>Yönetim</small></div><nav>' . $nav . '</nav>'
            . '<div class="me"><span>' . self::h($admin['login']) . '</span>' . self::badge(Panel::ROLE_NAMES[$admin['role']] ?? $admin['role'], 'muted')
            . self::form($base . '/logout', (string) $admin['csrf'], [], '<button class="link">Çıkış</button>') . '</div></aside>';
        return '<!doctype html><html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
            . '<meta name="robots" content="noindex, nofollow"><title>' . self::h($title) . ' · OBDeep</title>'
            . '<link rel="stylesheet" href="' . self::h($base) . '/../assets/panel.css"><script src="' . self::h($base) . '/../assets/panel.js" defer></script></head>'
            . '<body class="' . ($admin === null ? 'gate' : 'app') . '">' . $side . '<main><h1>' . self::h($title) . '</h1>' . $messages . $content . '</main></body></html>';
    }

    public static function table(array $head, array $rows, string $empty = 'Kayıt yok'): string
    {
        if ($rows === []) {
            return '<p class="empty">' . self::h($empty) . '</p>';
        }
        $html = '<div class="scroll"><table><thead><tr>';
        foreach ($head as $cell) {
            $html .= '<th>' . self::h($cell) . '</th>';
        }
        $html .= '</tr></thead><tbody>';
        foreach ($rows as $row) {
            $html .= '<tr>' . implode('', array_map(static fn(string $cell): string => "<td>$cell</td>", $row)) . '</tr>';
        }
        return $html . '</tbody></table></div>';
    }

    public static function stat(string $label, string $value, string $hint = ''): string
    {
        return '<div class="stat"><span>' . self::h($label) . '</span><strong>' . self::h($value) . '</strong>'
            . ($hint !== '' ? '<small>' . self::h($hint) . '</small>' : '') . '</div>';
    }
}
