# OBDeep sunucusu 3.x (PHP + MySQL)

Uygulamanın kodlama API'si (`/api/v1`) ve yönetim paneli (`/admin`, OBDeep Control Deck). Paylaşımlı hosting
(cPanel, LiteSpeed, Apache) için yazıldı. PHP 8.1+ (sodium, openssl, pdo_mysql, mbstring, zip, curl) ve
MySQL 5.7+/MariaDB 10.3+ ister. Bütün adresler uzantısızdır ve tek `index.php` üzerinden çalışır; yalnızca kök
klasördeki `.htaccess` kuralı gerekir (alt klasör yönlendirmesi yok, LiteSpeed uyumlu).

## Klasörler

```
index.php, .htaccess   tek giriş noktası
app/                   kod (dışarıya kapalı): panel, API yönlendirme, güvenlik, yedek, güncelleme ajanı
app/lib/               kodlama motoru: App, Auth, Coding, Crypto (uygulamayla şifreli/imzalı zarflar), Guard
assets/                panel ve tanıtım sayfası stilleri, yazı tipleri, simgeler
config/                config.php (kurulumda yazılır; ASLA paylaşma, depoya koyma)
database/schema.php    şema; eksik tablo ve sütunlar ilk istekte kendiliğinden eklenir
storage/               kurulum kilidi, kontrol botu anahtarı, kod yedekleri (dışarıya kapalı)
bin/                   komut satırı: import.php, migrate.php, account.php, keys.php, unlock.php
data/                  vehicle_map.json (kasa kodu → araç modeli)
```

## 2.x'ten yükseltme (mevcut sunucu)

1. Panel > Koruma ve yedek'ten (ya da phpMyAdmin'den) veritabanı yedeği al.
2. Paketteki her şeyi sitenin klasörüne (`subdomains/obdeep.../`) **üzerine yazarak** kopyala. Gizli dosyaları
   (`.htaccess`) göstermeyi aç. Eski `private/` klasörüne ve `locate.php`'ye dokunma: ayarlar ve kodlama anahtarları
   oradan okunur, uygulamanın sabitlediği imza anahtarı aynen kalır.
3. `/admin` adresini aç. İlk istekte veritabanı kendiliğinden güncellenir: eski panel hesapların **aynı şifre ve aynı
   iki adımlı girişle** taşınır, eski güvenlik olayları ve bakım ayarı aktarılır, kodlama verisine dokunulmaz.
   Ne yapıldığı bir pencerede gösterilir.
4. Sistem ve sürüm > "Ayar dosyasını taşı" ile ayarları `config/config.php`'ye al. Doğru çalıştığını gördükten sonra
   `private/` klasörünü ve `locate.php`'yi silebilirsin (Güvenlik durumu sayfası hatırlatır).

Sonraki güncellemeler panelden: Güncelleme > zip yükle. Paket incelenir, kod yedeği alınır, site açılmazsa eski
sürüme saniyeler içinde dönülür. `config`, `storage` ve `private` klasörlerine dokunulmaz.

## Temiz kurulum

`https://alanadin/install`: boş veritabanı, site adresi ve ilk yönetici. Sihirbaz kodlama anahtarlarını üretir;
eski sunucudan taşıyorsan dört anahtarı (storage, exchange, signing, pepper) sihirbazdaki "anahtar taşı" bölümüne
yapıştır. Uygulama imza anahtarını sabitler: yeni anahtarla kodlama, uygulamadaki anahtar güncellenene kadar çalışmaz
(Güvenlik durumu sayfası bunu gösterir).

Kodlama verisi: `php bin/import.php --profiles=/yol/profiles` (aynı config.php ile). SSH yoksa
`--sql=out` ile parça SQL dosyaları üret ve phpMyAdmin'de sırayla içe aktar.

Zamanlanmış görev (Sistem ve sürüm sayfasında adresi var): her 5 dakikada bir `curl -s "https://alanadin/cron?key=..."`.
Kurulmazsa temizlik ve günlük yedek panel ve uygulama trafiğiyle çalışır.

## Panel

Kontrol merkezi, güvenlik durumu (sunucu, kodlama anahtarı, yedek, panel kontrolleri tek ekranda), kullanıcılar ve
kullanıcı dosyası (premium, cihaz sınırı, cihaz iptali, şifre, askıya alma), premium, kodlama işlemleri (ECU
yazmaları, doğrulanan/kabul edilmeyen), istatistikler, araçlar ve modüller (marka → model → platform → ECU modülü,
özelliklerin DID / bayt / bit maskesi / değer düzenlemesi, platform bağlama), uygulama ayarları (bakım modu,
kodlamayı durdurma, sürüm), API sağlığı, koruma ve yedek (Telegram uyarıları, şifreli günlük yedek, IP kısıtı, yeni
cihaz onayı, kritik işlemde Telegram kodu), ekip ve roller (yönetici, destek, izleyici), zincirli denetim günlüğü,
hatalar, güncelleme, sistem günlüğü, hesabım (2FA, oturumlar).

## Koruma katmanları

- **Şifreli saklama.** Her modül sıkıştırılıp AES-256-GCM ile şifrelenmiş saklanır; veritabanı dökümü tek başına okunamaz.
- **Şifreli ve imzalı aktarım.** İstekler TLS'e ek olarak tek kullanımlık X25519 anahtarıyla şifrelenir, yanıtlar Ed25519 ile imzalanır.
- **Hesap ve cihaz.** Parolalar Argon2id; jetonların yalnızca HMAC özetleri tutulur; yenileme jetonu ikinci kez kullanılırsa oturum kapanır. Hesap başına cihaz sınırı.
- **Kodlama güvenliği.** Hava yastığı, fren/ESP ve direksiyon modülleri salt okunur (panelden de açılamaz). Her yazmadan önce şifreli yedek alınır, yazma sonrası yeniden okunup doğrulanır.
- **Kazıma koruması.** Modül modül, sayfa sayfa veri; günlük modül ve platform kotası; kotaya tekrar takılan hesap otomatik askıya alınır.
- **Panel.** Veritabanında oturum, CSRF, katı CSP (satır içi betik yok), 15 dakikada 10 hatalı girişte kilit, isteğe bağlı 2FA zorunluluğu, panel dışı değişiklik izleme, dışarıdan erişim taraması.

## Test

```
php tests/run.php     # API: şifreli zarflar, cihaz sınırı, kazıma koruması, yazma akışı (SQLite)
php tests/panel.php   # panel uçtan uca: 2.x yükseltmesi, giriş/2FA, her sayfa, işlemler, roller, güncelleme kurma
```

`OBDEEP_TEST_MYSQL` verilirse panel testi gerçek MySQL'de koşar (CI böyle çalıştırır). Testler yalnızca sentetik
veri kullanır; gerçek profil verisi depoya **asla** eklenmez.
