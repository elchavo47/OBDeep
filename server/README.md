# OBDeep kodlama sunucusu (PHP + MySQL)

Paylaşımlı hosting (cPanel/Plesk) için yazıldı. PHP 8.1+ (sodium, openssl, pdo_mysql) ve MySQL 5.7+/MariaDB 10.3+ ister.

## Kurulum

En kolay yol web sihirbazı: `https://alanadin/install` (kurulum anahtarı `config.php` içindeki `setup_token`). Veritabanını test eder, tabloları kurar, `data/import/*.sql` dosyalarını parça parça yükler, sahip hesabını zorunlu 2FA ile oluşturur ve kendini kilitler. Yönetim paneli: `https://alanadin/admin`. Bütün adresler uzantısızdır ve tek `index.php` üzerinden çalışır; yalnızca kök klasördeki `.htaccess` kuralı gerekir (LiteSpeed, Apache; nginx’te `try_files $uri /index.php?$query_string`).

Elle kurulum:

1. **Dosyalar.** `server/public/` içeriğini web köküne (`public_html/` ya da `public_html/api/`) yükle. `server/src`, `server/config`, `server/bin`, `server/data` klasörlerini web kökünün **dışına** koy (örneğin `/home/kullanici/obdeep/`). Ardından `public/index.php` içindeki `require` yolunu bu klasöre çevir. Hosting izin vermiyorsa klasörleri web kökünde bırakabilirsin; her birinde erişimi kapatan `.htaccess` var.
2. **Anahtarlar.** Kendi bilgisayarında `php bin/keys.php` çalıştır. Çıkan dört anahtarı `config/config.php` dosyasına yaz (şablon: `config/config.example.php`). Anahtarları yedekle: `storage` kaybolursa kodlama verisi okunamaz. Çıktıdaki imza açık anahtarı uygulamaya sabitlenecek.
3. **Veritabanı.** phpMyAdmin’de boş bir veritabanı aç ve `schema/mysql.sql` dosyasını içe aktar.
4. **Kodlama verisi.** Kendi bilgisayarında, sunucudakiyle aynı `config.php` ile:
   - Uzak MySQL erişimi varsa: `php bin/import.php --profiles=/yol/profiles`
   - Yoksa: `php bin/import.php --profiles=/yol/profiles --sql=out` komutunu çalıştır ve `out/001.sql`, `002.sql`… dosyalarını phpMyAdmin’de sırayla içe aktar (her biri en fazla 20 MB).
5. **Hesap.** SSH varsa `php bin/account.php add kullanici` ve `php bin/account.php premium kullanici 30`. Admin paneli sonraki adımda gelecek.
6. **HTTPS.** Sertifika zorunlu; sunucu düz HTTP isteklerini reddeder. Cloudflare arkasındaysan `trusted_proxy => true` ve `trusted_proxy_ip_header => 'HTTP_CF_CONNECTING_IP'` ayarla.

## Koruma katmanları

- **Şifreli saklama.** Her modül gzip ile sıkıştırılıp AES-256-GCM ile şifrelenmiş olarak saklanır. Veritabanı dökümü tek başına okunamaz.
- **Şifreli ve imzalı aktarım.** İstek ve yanıtlar, TLS’e ek olarak tek kullanımlık X25519 anahtarıyla şifrelenir. Yanıtlar Ed25519 ile imzalanır. Uygulama, sertifika parmak izini ve imza anahtarını sabitler.
- **Hesap ve cihaz.** Parolalar Argon2id ile saklanır. Token’lar 15 dakika geçerlidir ve sunucuda yalnızca HMAC özetleri tutulur. Yenileme token’ı her kullanımda döner; eski bir token tekrar kullanılırsa oturum kapanır ve uyarı düşer. Hesap başına cihaz sınırı vardır (varsayılan 2).
- **Premium.** Kodlama uçlarına yalnızca premium süresi devam eden hesaplar erişebilir.
- **Kazıma koruması.** Veri yalnızca modül modül ve 150’şer özellik olarak verilir. Günlük modül ve platform kotası vardır. Kotaya tekrar tekrar takılan hesap otomatik askıya alınır ve uyarı düşer (isteğe bağlı Telegram).
- **İstek kuralları.** Tarayıcıdan gelen (`Origin` başlıklı) istekler, 16 KB’den büyük gövdeler ve JSON olmayan istekler reddedilir. IP başına istek sınırı ve giriş deneme sınırı vardır.
- **Gizli kalan alanlar.** Kaynak bilgisi (`source*`), `command_write` ve `cafd_id` sunucudan hiç çıkmaz. Mobil uygulama ECU’ya yazmaz.

Hiçbir yöntem, uygulamanın ekranda gösterdiği veriyi, kendi hesabıyla ve cihazıyla bakan birinden tamamen saklayamaz. Bu katmanlar toplu kopyalamayı pahalı, yavaş ve fark edilir hale getirir. Sıradaki adım iOS App Attest ile yalnızca gerçek uygulamanın bağlanabilmesi.

## Test

`php tests/run.php` (API) ve `php tests/admin.php` (panel güvenliği) sentetik verilerle çalışır (SQLite). Gerçek profil verisi repoya **asla** eklenmez.

## Bakım

- `php bin/account.php events` — son güvenlik olayları
- `data/vehicle_map.json` — platform kodu → model adı eşlemesi
- `data/unmapped_series.tsv` — henüz adı eşlenmemiş platformlar (doldurulmayı bekliyor)
