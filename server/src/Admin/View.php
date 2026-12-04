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

    /** path => [label, role, group, icon]. Grouped icon rail; also feeds the Ctrl+K command palette. */
    private const NAV = [
        '' => ['Genel bakış', 'viewer', 'Genel', 'grid'],
        'users' => ['Kullanıcılar', 'viewer', 'Genel', 'users'],
        'catalog' => ['Kodlama verisi', 'viewer', 'Veri', 'chip'],
        'ops' => ['İşletim', 'admin', 'İşletim', 'activity'],
        'update' => ['Güncelleme', 'owner', 'İşletim', 'upload'],
        'events' => ['Güvenlik olayları', 'viewer', 'İşletim', 'alert'],
        'security' => ['Güvenlik kontrolü', 'viewer', 'İşletim', 'shield'],
        'admins' => ['Yöneticiler', 'owner', 'Yönetim', 'key'],
        'audit' => ['Denetim kaydı', 'viewer', 'Yönetim', 'list'],
        'profile' => ['Profilim', 'viewer', 'Yönetim', 'user'],
    ];

    private static function icon(string $name): string
    {
        $paths = [
            'grid' => '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/>',
            'users' => '<circle cx="9" cy="8" r="3.2"/><path d="M3.5 20a5.5 5.5 0 0 1 11 0"/><path d="M16 5.2a3.2 3.2 0 0 1 0 6M17.5 20a5.5 5.5 0 0 0-3-5"/>',
            'chip' => '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/>',
            'activity' => '<path d="M3 12h4l3 8 4-16 3 8h4"/>',
            'upload' => '<path d="M12 15V3M8 7l4-4 4 4"/><path d="M4 15v4a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-4"/>',
            'alert' => '<path d="M12 3l9 16H3z"/><path d="M12 10v4M12 17h.01"/>',
            'shield' => '<path d="M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z"/><path d="M9 12l2 2 4-4"/>',
            'key' => '<circle cx="8" cy="8" r="4"/><path d="M11 11l9 9M17 17l2-2M15 15l2-2"/>',
            'list' => '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
            'user' => '<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>',
            'search' => '<circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/>',
            'sun' => '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M2 12h2M20 12h2M5 5l1.5 1.5M17.5 17.5L19 19M19 5l-1.5 1.5M6.5 17.5L5 19"/>',
            'logout' => '<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="M16 17l5-5-5-5M21 12H9"/>',
        ];
        return '<svg class="i" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' . ($paths[$name] ?? '') . '</svg>';
    }

    public static function page(string $title, string $content, ?array $admin, string $active, array $flash, string $base): string
    {
        $shell = '';
        $topbar = '';
        if ($admin !== null) {
            $groups = [];
            $index = [];
            foreach (self::NAV as $path => [$label, $role, $group, $icon]) {
                if (Panel::rank($admin['role']) < Panel::rank($role)) {
                    continue;
                }
                $href = $base . '/' . ($path === '' ? '' : '?r=' . $path);
                $groups[$group][] = '<a href="' . self::h($href) . '"' . ($active === $path ? ' class="on"' : '') . '>'
                    . self::icon($icon) . '<span>' . self::h($label) . '</span></a>';
                $index[] = ['t' => $label, 'g' => $group, 'u' => $href];
            }
            $nav = '';
            foreach ($groups as $name => $links) {
                $nav .= '<div class="rail-group"><span class="rail-label">' . self::h($name) . '</span>' . implode('', $links) . '</div>';
            }
            $me = '<div class="rail-foot"><div class="me"><div class="avatar">' . self::h(mb_strtoupper(mb_substr($admin['login'], 0, 1))) . '</div>'
                . '<div class="me-text"><b>' . self::h($admin['login']) . '</b>' . self::badge(Panel::ROLE_NAMES[$admin['role']] ?? $admin['role'], 'muted') . '</div></div>'
                . self::form($base . '/logout', (string) $admin['csrf'], [], self::icon('logout') . '<span>Çıkış</span>', '', 'logout') . '</div>';
            $shell = '<aside class="rail" id="rail"><a class="rail-brand" href="' . self::h($base) . '"><span class="mark">OB</span><span>OBDeep<small>Yönetim</small></span></a>'
                . '<nav class="rail-nav">' . $nav . '</nav>' . $me . '</aside><div class="scrim"></div>';
            $topbar = '<header class="topbar"><button class="menu-btn" aria-label="Menü">' . self::icon('list') . '</button>'
                . '<h1>' . self::h($title) . '</h1><div class="top-actions">'
                . '<button type="button" id="search-trigger" class="search-btn" data-index="' . self::h(json_encode($index, JSON_UNESCAPED_UNICODE)) . '">' . self::icon('search') . '<span>Ara</span><kbd>⌘K</kbd></button>'
                . '<button type="button" id="theme-toggle" class="icon-btn" aria-label="Tema">' . self::icon('sun') . '</button></div></header>';
        }
        $messages = '';
        foreach ($flash as [$tone, $text]) {
            $messages .= '<div class="flash ' . self::h($tone) . '" data-flash="' . self::h($tone) . '">' . self::h($text) . '</div>';
        }
        $main = $admin === null
            ? '<main class="gate-main"><div class="gate-brand"><span class="mark">OB</span><b>OBDeep</b><small>Yönetim</small></div>' . $messages . $content . '</main>'
            : '<main id="main" tabindex="-1">' . $topbar . '<div class="page">' . $messages . $content . '</div></main>';
        return '<!doctype html><html lang="tr" data-theme="dark"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
            . '<meta name="robots" content="noindex, nofollow"><meta name="theme-color" content="#0a0e18"><title>' . self::h($title) . ' · OBDeep</title>'
            . '<link rel="stylesheet" href="' . self::h($base) . '/../assets/panel.css"><script src="' . self::h($base) . '/../assets/panel.js" defer></script></head>'
            . '<body class="' . ($admin === null ? 'gate' : 'app') . '"><div id="loadbar"></div>' . $shell . $main . '<div id="toasts" aria-live="polite"></div></body></html>';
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
