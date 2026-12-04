# OBDeep API v1

Her uç HTTPS ister. JSON isteklerde `Content-Type: application/json` kullanılır. Başarı gövdeleri önbelleğe alınmaz.

| Yöntem ve yol | Gövde veya erişim | Sonuç |
|---|---|---|
| GET /api/v1/status | Genel | Servis, sürüm ve `coding: disabled` |
| POST /api/v1/auth/session | `name`, `password`, `device` UUID | 15 dakikalık erişim ve dönen yenileme belirteci |
| POST /api/v1/auth/refresh | `refresh_token` | Yeni erişim ve yenileme belirteçleri, önceki erişim belirteci iptal edilir |
| POST /api/v1/auth/logout | Bearer erişim belirteci | Oturum iptali |
| GET /api/v1/coding/features | Bearer erişim belirteci | `{"enabled":false,"features":[]}` |

Bilinmeyen yollar 404, geçersiz oturum 401, kota aşımı 429 döndürür. `error` alanı makine tarafından okunabilir hata kodudur. Yenileme belirtecinin ikinci kullanımı oturumu iptal eder. Yenileme ömrü ilk oturumdan itibaren yedi gündür.


## Kodlama işlem protokolü

| Yöntem ve yol | Erişim | Sonuç |
|---|---|---|
| GET /api/v1/vehicles/brands | Genel, isteğe bağlı `q` | En fazla 40 benzersiz marka |
| GET /api/v1/vehicles/models | Genel, `brand` ve isteğe bağlı `q` | Seçili markaya ait modeller |
| GET /api/v1/vehicles/platforms | Genel, `brand`, `model` ve isteğe bağlı `q` | Seçili modele ait platformlar |
| GET /api/v1/coding/features | Bearer ve platform izni, `platform`, `hardware`, `software` | Eşleşen son özellik sürümleri |
| GET /api/v1/coding/keys | Bearer | Uç şifreleme ve imza açık anahtarları |
| POST /api/v1/coding/prepare | Bearer ve şifreli istek | Araç, izin ve koşul kontrolü, şifreli sunucu yedeği, 45 saniyelik plan |
| POST /api/v1/coding/authorize | Bearer ve şifreli istek | Tek kullanımlık, kısa ömürlü, imzalı ve şifreli hesaplanmış hedef |
| POST /api/v1/coding/result | Bearer ve şifreli istek | Yeniden okunan değere göre doğrulanmış, başarısız veya belirsiz durum |
| POST /api/v1/coding/restore | Bearer ve şifreli istek | Doğrulanmış işlem yedeğinden, güncel değeri denetleyerek yeni bir onay planı hazırlar |

İstek gövdesindeki `request_id`, `client_key` ve `payload` Base64 biçimindedir. İstemcinin X25519 anahtarı aynı işlem boyunca bellekte tutulur. İstek/yanıt için ayrı HKDF bağlamları kullanılır. Şifreli yükün AAD alanı ASCII işlem adı, iki nokta ve ham 16 baytlık istek kimliğidir. Yetkilendirme onayı sıra 1, sonuç sıra 2 gerektirir. Sunucu yanıtı Ed25519 ile imzalanır. Araç kimliği, oturum, istemci anahtarı, kural revizyonu ve sonuç sırası sunucuda bağlanır. Gerçek kural ve üç ayrı anahtar sağlanana kadar kodlama uçları kapalıdır.
