# OBDeep API v1 (sunucu 3.1)

Her uç HTTPS ister. Tarayıcı kaynaklı (`Origin` başlıklı) istekler reddedilir. JSON isteklerde `Content-Type: application/json` kullanılır. Yanıtlar `Cache-Control: no-store` ile döner.

## Hesap ve oturum

| Yöntem ve yol | Gövde veya erişim | Sonuç |
|---|---|---|
| GET /api/v1/status | Genel | `service`, `version`, `coding` (`enabled`/`disabled`), `maintenance`, `message` (paneldeki bakım notu), `registration`, `support` |
| POST /api/v1/auth/register | `name`, `password`, `device` UUID, isteğe bağlı `device_name` | Hesabı açar ve cihazı oturuma alır (giriş ile aynı belirteçler) |
| POST /api/v1/auth/session | `name`, `password`, `device` UUID, isteğe bağlı `device_name` | 15 dakikalık erişim ve 30 günlük, her kullanımda dönen yenileme belirteci |
| POST /api/v1/auth/refresh | `refresh_token` | Yeni erişim ve yenileme belirteçleri |
| POST /api/v1/auth/logout | Bearer | Oturum iptali |
| GET /api/v1/account | Bearer | `name`, `premium`, `premium_until`, `max_devices`, `devices_used`, `devices[]` (`name`, `created_at`, `last_seen`, `current`) |

Kayıt kuralları: Ad 3–32 karakter olmalı, küçük harf, rakam, `.`, `_` ve `-` içerebilir. Parola en az 8 karakter olmalı, en az bir harf ve bir rakam içermelidir. Yeni hesap paneldeki varsayılan cihaz sınırı ve deneme premiumu ile başlar. Panelden kayıt kapatılabilir.

Cihaz sınırı ve hesap durumu her kimlikli istekte ve her yenilemede sunucuda yeniden denetlenir. Panelde yapılan değişiklik bir sonraki istekte geçerli olur. Sınır düşürülürse en eski `max_devices` cihaz erişimini korur.

## Hata kodları

`error` alanı makine tarafından okunabilir koddur.

| Durum | Kod | Anlamı |
|---|---|---|
| 400 | `invalid_name`, `weak_password`, `invalid_device`, `invalid_credentials_format` | Form geçersiz |
| 401 | `invalid_credentials` | Ad veya parola yanlış |
| 401 | `invalid_session`, `invalid_refresh` | Belirteç geçersiz veya süresi dolmuş |
| 401 | `session_revoked` | Oturum panelden sonlandırılmış |
| 402 | `premium_required` | Kodlama premium ister |
| 403 | `account_suspended` | Hesap askıda |
| 403 | `device_limit` | Hesabın cihaz sınırı dolu |
| 403 | `device_revoked` | Bu cihazın erişimi panelden kaldırılmış |
| 403 | `registration_closed` | Uygulamadan kayıt kapalı |
| 409 | `name_taken` | Ad kullanımda |
| 410 | `upgrade_required` | Eski uç; uygulama güncellenmeli |
| 429 | `rate_limited`, `daily_quota` | Hız veya günlük sınır (`Retry-After`) |
| 503 | `maintenance` | Bakım modu; gövdede `message` vardır |
| 503 | `coding_disabled` | Kodlama panelden durdurulmuş |

## Kodlama (şifreli zarf)

| Yöntem ve yol | Erişim | Sonuç |
|---|---|---|
| GET /api/v1/coding/keys | Bearer | Sunucunun X25519 değişim ve Ed25519 imza açık anahtarları |
| POST /api/v1/coding/modules | Bearer, premium, aşama `modules`, `{generation}` | Kasaya ait modül listesi |
| POST /api/v1/coding/module | Bearer, premium, aşama `module`, `{module, page, part?, dataset?}` | Modülün bir sayfa özelliği; her özellikte `fit` |
| POST /api/v1/coding/search | Bearer, premium, aşama `search`, `{generation, query}` | Kasadaki tüm modüllerde özellik araması; her eşleşme `{module, feature}` döner (Türkçe-uyumlu: büyük/küçük ve aksan katlanır) |
| POST /api/v1/coding/prepare | Bearer, premium, aşama `prepare` | Koşul kontrolü, şifreli yedek, 0x2E yazma planı |
| POST /api/v1/coding/result | Bearer, aşama `result` | Yeniden okunan değere göre doğrulama |
| POST /api/v1/coding/restore | Bearer, aşama `restore` | Yedekten geri dönüş planı |

Zarf gövdesi `client_key`, `request_id` ve `payload` alanlarından oluşur, hepsi Base64'tür.
- **İstemci anahtarı:** İstemci her istek için yeni bir X25519 anahtarı üretir.
- **Anahtar türetme:** HKDF-SHA256 ile yapılır. Tuz istek kimliğidir, bağlam ise `obdeep/coding/v1/request` ya da `obdeep/coding/v1/response`.
- **Şifreleme:** AES-256-GCM kullanılır. AAD, `<aşama>:` ile ham istek kimliğinin birleşimidir. Mesajdaki `at` saati ±30 saniye içinde olmalıdır.
- **İmza:** Yanıt Ed25519 ile imzalanır. Uygulama imza anahtarını `Server.signingKey` ile karşılaştırır; eşleşmeyen yanıt reddedilir.

Modül listesindeki `login` alanı, VAG modüllerinde yazmadan önce kullanılan login kodudur. Panelde modül için girilen değer kullanılır. Boşsa bilinen kod gelir: merkezi elektronikte 31347, diğer modüllerde 20103. Diğer markalarda ve güvenlik modüllerinde bu alan `null` olur. Uygulama yazmadan önce şu adımları izler:

1. `10 03` ile genişletilmiş oturuma geçer.
2. `27 03` ile seed ister.
3. Anahtarı seed + kod olarak hesaplar ve `27 04` ile gönderir.
4. `2E` ile yazar.

Modül login sunmuyorsa (`7F 27 12` gibi bir yanıt verirse) ve yazmayı `7F 2E 33` ile reddederse, uygulama bunun SFD kilidi olduğunu bildirir. SFD kilidi yalnızca üreticinin çevrimiçi token'ıyla açılır.

Uygulama araçtan okuduğu modül parça numarasını (`22 F187`) ve ASAM veri setini (`22 F19E`) `part` ve `dataset` alanlarıyla gönderir. Sunucu her özelliğe bir `fit` değeri verir:
- `match`: Özelliğin `ecu_part` listesinde bu parça numarası var.
- `verified`: Özellik doğrulanmış.
- `unknown`: Özellik hakkında bilgi yok.
- `other`: Özellik başka bir ODX veri setinden geliyor; salt okunurdur.

`ecu_part` listesinde bu parça numarası olmayan ya da `ecu_part_exclude` ile bu parça numarasını dışarıda bırakan özellikler hiç gönderilmez. Liste `match` özellikler en üstte olacak şekilde sıralanır, sayfalama da bu filtrelenmiş listeye göre yapılır.

Yazma, yalnızca aracın modül sürümünün doğruladığı özelliklerde açıktır: `fit` `match` ya da `verified` olmalıdır. `unknown` ve `other` özellikler salt okunurdur (`writable=false`) ve `prepare` bunları `409 unverified_profile` ile reddeder. Panelde `allow_unverified_writes` açılırsa bu kısıt kalkar (varsayılan kapalı). Uygulama `prepare` isteğine araçtan okuduğu `part` ve `dataset` alanlarını ekler.

`prepare` hata kodları: `400 invalid_coding_value` (değer geçersiz), `409 unchanged` (değişiklik yok), `409 unexpected_ecu_length` (okunan veri beklenen uzunlukta değil), `409 unverified_profile` (modül sürümü doğrulanmadı), `409 feature_not_writable` / `404 feature_not_found`, `503 invalid_feature_definition`, `403 safety_critical_module`, `409 preconditions_failed`. Uygulama her birini ayrı bir mesaja çevirir; genel "sunucu yanıtı doğrulanamadı" yalnızca gerçek imza/çözme hatasında gösterilir.

23 bayt gibi uzun bir `2E` yazma komutu ELM327'ye tek satırda sığmaz (klon Vgate `ERR75` döndürür). Uygulama 7 baytı aşan yükü CAN otomatik biçimlendirmesini kapatıp (`ATCAF0`) elde ISO-TP First Frame + Consecutive Frame olarak gönderir, sonra `ATCAF1`'e döner. 7 bayt ve altı tek karede gider.

Kaynak alanları (`source*`, `command_write`, `cafd_id`) ve parça listeleri hiçbir zaman gönderilmez. Airbag, ABS/ESP ve direksiyon modülleri salt okunurdur.
