<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * Herkese açık sayfalar: tanıtım (landing), gizlilik ve özel hata sayfaları.
 * API isteklerinde hata sayfası yerine JSON döner.
 *
 * Sayfalar script çalıştırmaz: bütün 3D ve animasyonlar /assets/web.css içindedir,
 * bu yüzden CSP sıkı kalır (script-src yok, satır içi stil yok).
 */

function webH($v): string { return htmlspecialchars((string)$v, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }

/** OBDeep işareti: gösterge yayı, kırmızı ibre ve göbek. */
function webMark(string $class = 'mark'): string {
    return '<svg class="' . webH($class) . '" viewBox="8 8 32 32" aria-hidden="true"><path d="M12.6 31.5a12.4 12.4 0 1 1 22.8 0" fill="none" stroke="#4C8DFF" stroke-width="4.2" stroke-linecap="round"/><path d="M24 27.4 31.6 17.6" fill="none" stroke="#FF4D5E" stroke-width="3" stroke-linecap="round"/><circle cx="24" cy="27.4" r="3.2" fill="#E8EDF5"/></svg>';
}

/** Altı yüzlü CSS küpü. Tamamen dekoratif. */
function webCube(string $class = ''): string {
    return '<div class="cube' . ($class !== '' ? ' ' . webH($class) : '') . '" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i><i></i></div>';
}

function webBrand(string $class = 'brand', bool $link = true): string {
    $inner = webMark() . '<span>OBDeep</span>';
    return $link
        ? '<a class="' . webH($class) . '" href="/" aria-label="OBDeep ana sayfa">' . $inner . '</a>'
        : '<span class="' . webH($class) . '">' . $inner . '</span>';
}

function webHeaders(int $status): void {
    if (headers_sent()) return;
    http_response_code($status);
    header('Content-Type: text/html; charset=utf-8');
    header('X-Frame-Options: DENY');
    header('X-Content-Type-Options: nosniff');
    header('Referrer-Policy: same-origin');
    header("Content-Security-Policy: default-src 'none'; style-src 'self'; font-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'");
}

function webLayout(string $title, string $body, string $bodyClass = '', string $description = ''): string {
    $v = function_exists('boxVersion') ? boxVersion() : '3';
    return '<!doctype html><html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">'
        . '<title>' . webH($title) . '</title>'
        . ($description !== '' ? '<meta name="description" content="' . webH($description) . '">' : '')
        . '<meta name="theme-color" content="#030304"><meta name="color-scheme" content="dark">'
        . '<link rel="icon" href="/assets/favicon.svg" type="image/svg+xml"><link rel="apple-touch-icon" href="/assets/panel-touch.png">'
        . '<link rel="preload" as="font" type="font/woff2" crossorigin href="/assets/fonts/unbounded-latin-wght-normal.woff2">'
        . '<link rel="stylesheet" href="/assets/web.css?v=' . webH($v) . '"></head><body class="' . webH($bodyClass) . '">'
        . '<a class="skip" href="#icerik">İçeriğe geç</a>' . $body . '</body></html>';
}

function webFooter(bool $withLinks = true): string {
    $right = $withLinks
        ? '<a href="/gizlilik">Gizlilik</a><span>© ' . date('Y') . ' AYD Works</span><a href="https://aydworks.com.tr">aydworks.com.tr</a>'
        : '<span>© ' . date('Y') . ' AYD Works</span>';
    return '<footer class="foot">' . webBrand('brand small', false) . '<p>' . $right . '</p></footer>';
}

/** Tanıtım sayfası (kök adres). */
function webLanding(): never {
    webHeaders(200);
    header('Cache-Control: public, max-age=300');
    $features = [
        ['M3 12h4l3-8 4 16 3-8h4', 'Canlı göstergeler', 'Hız, devir, su ve yağ sıcaklığı akıcı kadranlarda; seçtiğin değeri canlı grafikte izle.'],
        ['M12 4l9 16H3zM12 10v4M12 17h.01', 'Arıza kodları', 'Motor, şasi, gövde ve ağ kodlarını oku, açıklamasıyla gör; güvenlik kontrolüyle sil.'],
        ['M9 3h6v4H9zM5 7h14v14H5zM9 12h6M9 16h4', 'ECU kodlama', 'Aracına uygun özellikleri aç ya da kapat. Her yazmadan önce yedek alınır, sonra yeniden okunup doğrulanır.'],
        ['M4 7h16M4 12h10M4 17h7', 'Şasi numarasıyla tanıma', 'VIN okunur, marka, model ve kasa kendiliğinden seçilir; kodlama listesi yalnızca senin aracın için gelir.'],
        ['M12 3 4 6v6c0 5 3.4 8.3 8 9 4.6-.7 8-4 8-9V6z', 'Güvenli tasarım', 'Hava yastığı, fren ve direksiyon modülleri salt okunur. Araç dururken, kontak açık ve akü yeterliyken yazılır.'],
        ['M7 7l10 10-5 5V2l5 5L7 17', 'Her adaptörle', 'Bluetooth LE (klon ELM327 dahil), Wi-Fi ve MFi adaptörler. Bağlantı kopsa da kaldığı yerden devam eder.'],
    ];
    $steps = [
        ['Adaptörü tak.', 'OBD-II soketine bir ELM327 uyumlu adaptör tak, kontağı aç.'],
        ['Uygulamayı aç, bağlan.', 'OBDeep adaptörü bulur; aracını şasi numarasından tanır.'],
        ['İzle, tara, kodla.', 'Göstergeler canlı akar. Arıza kodlarını oku; premium hesapla kodlamaya geç.'],
    ];
    ob_start(); ?>
<header class="nav">
  <?=webBrand()?>
  <nav aria-label="Ana menü"><a href="#ozellikler">Özellikler</a><a href="#nasil">Nasıl başlarım</a></nav>
</header>
<main id="icerik">
  <section class="hero">
    <div class="hero-copy">
      <p class="eyebrow">iPhone için OBD-II teşhis ve ECU kodlama</p>
      <h1><span>Aracının</span> <span>derinine</span> <span>in.</span></h1>
      <p class="lead">OBDeep; canlı verileri gösterir, arıza kodlarını okur ve aracının gizli özelliklerini güvenle açıp kapatmanı sağlar. Sade, hızlı, reklamsız.</p>
      <div class="cta">
        <a class="btn primary" href="#nasil">Nasıl çalışır?</a>
        <a class="btn ghost" href="#ozellikler">Neler yapıyor?</a>
      </div>
    </div>
    <div class="scene" aria-hidden="true">
      <div class="floor"></div>
      <?=webCube('cube-big')?>
      <?=webCube('cube-a')?>
      <?=webCube('cube-b')?>
      <div class="phone-turn">
        <div class="phone">
          <div class="screen">
            <div class="ph-top"><span>Canlı veri</span></div>
            <div class="ph-art"><?=webMark('ph-mark')?></div>
            <div class="ph-eq"><i></i><i></i><i></i><i></i><i></i><i></i><i></i></div>
            <div class="ph-title"><b>Volkswagen Golf</b><span>Motor devri · 2.140 rpm</span></div>
            <div class="ph-bar"><i></i></div>
            <div class="ph-time"><span>Su 91 °C</span><span>Yağ 98 °C</span></div>
            <div class="ph-ctrl"><span class="s"></span><span class="p"></span><span class="play"></span><span class="n"></span><span class="s"></span></div>
            <div class="ph-sleep"><span>⚡</span> 14,2 V</div>
          </div>
        </div>
      </div>
    </div>
  </section>

  <section class="features" id="ozellikler">
    <h2>Bir teşhis uygulamasında olması gereken her şey</h2>
    <div class="grid">
      <?php foreach ($features as [$path, $title, $text]): ?>
      <article><svg viewBox="0 0 24 24" aria-hidden="true"><path d="<?=webH($path)?>"/></svg><h3><?=webH($title)?></h3><p><?=webH($text)?></p></article>
      <?php endforeach ?>
    </div>
  </section>

  <section class="steps" id="nasil">
    <h2>Nasıl başlarım?</h2>
    <ol>
      <?php foreach ($steps as [$title, $text]): ?>
      <li><b><?=webH($title)?></b><span><?=webH($text)?></span></li>
      <?php endforeach ?>
    </ol>
    <div class="cta"><a class="btn primary" href="https://aydworks.com.tr/contact">AYD Works'e yaz</a></div>
  </section>
</main>
<?=webFooter()?>
<?php
    echo webLayout('OBDeep · Aracının derinine in', (string)ob_get_clean(), 'landing', 'OBDeep: iPhone için OBD-II teşhis, canlı veri, arıza kodları ve güvenli ECU kodlama.');
    exit;
}

/** Gizlilik politikası. */
function webPrivacy(): never {
    webHeaders(200);
    header('Cache-Control: public, max-age=3600');
    $tr = [
        ['Kısaca', 'OBDeep reklam göstermez, seni takip etmez ve verilerini kimseye satmaz. Canlı veriler, arıza kodları ve araç profilin telefonunda kalır.'],
        ['Hesap bilgileri', 'Kodlama için hesap açılırsa kullanıcı adını, şifrenin geri çevrilemez özetini ve hesabına bağlı cihazların adını saklarız. Bunlar yalnızca giriş yapman ve cihaz sınırının çalışması için kullanılır.'],
        ['Araç bilgisi', 'Kodlama yaparken şasi numarası sunucuya şifreli gider ve yalnızca geri çevrilemez özeti saklanır. Her yazmadan önce alınan değer yedeği şifreli tutulur; geri yükleme için kullanılır.'],
        ['Kullanım ve güvenlik kayıtları', 'Hizmeti çalıştırmak ve kötüye kullanımı önlemek için giriş denemeleri, IP adresinin özeti, uygulama sürümü ve açılan kodlama modülleri sınırlı süre kayıt altında tutulur.'],
        ['Paylaşım', 'Verilerin yalnızca hizmeti sağlamak için gereken yerlerde işlenir: sunucularımızın barındırıldığı altyapı sağlayıcısı. Yasal bir zorunluluk olmadıkça başka kimseyle paylaşılmaz.'],
        ['Silme', 'Hesabının ve ona bağlı verilerin silinmesini AYD Works\'ten isteyebilirsin; silinen hesap geri getirilemez.'],
        ['İletişim', 'Sorun ya da talebin için aydworks.com.tr üzerinden AYD Works ile iletişime geçebilirsin.'],
    ];
    $en = [
        ['In short', 'OBDeep shows no ads, does not track you and never sells your data. Live data, trouble codes and your vehicle profile stay on your phone.'],
        ['Account', 'If a coding account is created we store your username, a one-way hash of your password and the names of the devices linked to it, used only to sign you in and enforce the device limit.'],
        ['Vehicle data', 'When coding, the VIN is sent encrypted and only a one-way hash of it is stored. The value backup taken before each write is kept encrypted and used to restore.'],
        ['Usage and security logs', 'To run the service and prevent abuse, sign-in attempts, a hash of your IP address, app version and the coding modules you open are kept for a limited time.'],
        ['Sharing', 'Data is processed only where needed to provide the service: the hosting provider of our servers. It is not shared with anyone else unless required by law.'],
        ['Deletion', 'You can ask AYD Works to delete your account and its data; a deleted account cannot be restored.'],
        ['Contact', 'Reach AYD Works via aydworks.com.tr.'],
    ];
    $section = function (array $rows): string {
        $out = '';
        foreach ($rows as [$heading, $text]) $out .= '<section><h2>' . webH($heading) . '</h2><p>' . webH($text) . '</p></section>';
        return $out;
    };
    $body = '<header class="nav">' . webBrand() . '<nav aria-label="Dil"><a href="#tr">Türkçe</a><a href="#en">English</a></nav></header>'
        . '<main class="legal" id="icerik">' . webCube('cube-legal')
        . '<article id="tr"><h1>Gizlilik politikası</h1><p class="fine">Son güncelleme: 5 Aralık 2026</p>' . $section($tr) . '</article>'
        . '<article id="en" lang="en"><h1>Privacy policy</h1><p class="fine">Last updated: December 5, 2026</p>' . $section($en) . '</article>'
        . '</main>' . webFooter(false);
    echo webLayout('Gizlilik · OBDeep', $body, 'landing', 'OBDeep gizlilik politikası');
    exit;
}

/** Özel hata sayfası; API yollarında JSON döner. */
function webError(int $code, string $message = ''): never {
    $map = [
        400 => ['Geçersiz istek', 'Bu isteği anlayamadık. Bağlantı eksik ya da bozuk olabilir.'],
        401 => ['Giriş gerekli', 'Bu sayfayı görmek için önce giriş yapman gerekiyor.'],
        403 => ['Erişim yok', 'Bu sayfaya erişim izni yok. Dosyalar ve iç klasörler dışarıya kapalıdır.'],
        404 => ['Sayfa bulunamadı', 'Aradığın sayfa taşınmış ya da hiç var olmamış olabilir.'],
        405 => ['Bu yöntem desteklenmiyor', 'Bu adres bu tür isteği kabul etmiyor.'],
        419 => ['Oturum süresi doldu', 'Güvenlik doğrulaması başarısız oldu. Sayfayı yenileyip tekrar dene.'],
        429 => ['Biraz yavaş', 'Kısa sürede çok fazla istek geldi. Birkaç dakika sonra tekrar dene.'],
        500 => ['Bir şeyler ters gitti', 'Sunucuda beklenmeyen bir hata oluştu. Ekip bilgilendirildi.'],
        502 => ['Servise ulaşılamadı', 'Arka plandaki bir servis yanıt vermedi. Biraz sonra tekrar dene.'],
        503 => ['Kısa bir bakımdayız', 'OBDeep şu an bakımda. Birazdan geri döneceğiz.'],
    ];
    $status = $code === 419 ? 403 : $code;
    [$title, $text] = $map[$code] ?? ['Hata', 'İstek tamamlanamadı.'];
    if ($message !== '') $text = $message;

    $path = function_exists('routePath') ? routePath() : (string)parse_url((string)($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH);
    $wantsJson = str_starts_with($path, '/api/') || str_contains((string)($_SERVER['HTTP_ACCEPT'] ?? ''), 'application/json') || ($_SERVER['HTTP_X_REQUESTED_WITH'] ?? '') === 'nb-ajax';
    if ($wantsJson) {
        if (!headers_sent()) {
            http_response_code($status);
            header('Content-Type: application/json; charset=utf-8');
            header('Cache-Control: no-store');
        }
        echo json_encode(['ok' => false, 'error' => $text, 'message' => $text, 'status' => $status], JSON_UNESCAPED_UNICODE);
        exit;
    }

    if (headers_sent()) {
        echo '<p>' . webH($title . ': ' . $text) . '</p>';
        exit;
    }
    webHeaders($status);
    header('Cache-Control: no-store');
    $back = str_starts_with($path, '/admin') ? ['/admin', 'Panele dön'] : ['/', 'Ana sayfaya dön'];
    $requestId = isset($_SERVER['UNIQUE_ID']) ? substr((string)$_SERVER['UNIQUE_ID'], 0, 12) : '';
    $body = '<main class="err" id="icerik">' . webBrand()
        . '<div class="err-stage" aria-hidden="true">' . webCube('cube-err') . '<div class="err-code">' . webH((string)$code) . '</div></div>'
        . '<h1>' . webH($title) . '</h1><p>' . webH($text) . '</p>'
        . '<div class="cta"><a class="btn primary" href="' . webH($back[0]) . '">' . webH($back[1]) . '</a>'
        . ($code === 401 ? '<a class="btn ghost" href="/admin">Giriş yap</a>' : '')
        . '</div><small>Hata kodu ' . webH((string)$code) . ($requestId !== '' ? ', istek ' . webH($requestId) : '') . '</small></main>';
    echo webLayout($title . ' · OBDeep', $body, 'error-page');
    exit;
}
