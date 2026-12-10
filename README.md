# OBDeep

iPhone ve iPad için SwiftUI, Android için yerel Java kullanan OBD-II teşhis uygulamasının kaynak kodu. Apple paket kimliği `com.aydworks.obdeep`. Hedef iOS/iPadOS 16 ve üzeri. Ad ve paket kimliği Apple Developer hesabına kaydedilmeden bağımsız olarak kaynak düzeyinde tanımlıdır.

## iOS derleme

macOS üzerinde Xcode ve XcodeGen gereklidir.

```sh
brew install xcodegen
xcodegen generate
open OBDeep.xcodeproj
```

Cihaz derlemesinde Xcode'dan geliştirme takımını seç. Depodaki GitHub Actions iş akışı macOS üzerinde simülatör testlerini çalıştırır ve başarılı cihaz derlemesinden imzasız IPA üretir. İmzasız IPA, cihazda kurulum veya App Store dağıtımı için ayrıca imzalanmalıdır.

## Adaptör ve teşhis

- Ayarlar → Adaptör ayarları bölümünden BLE adaptörü tara veya Wi-Fi adaptörünün IP/port bilgilerini gir.
- BLE tarafında FFF0/FFF2/FFF1 ve Nordic UART hizmet/karakteristik eşleştirmeleri bulunur. Adaptörün hizmetleri ve ELM komut dili uyumlu olmalıdır.
- ELM başlatılırken otomatik protokol seçilir. Ana Sayfa kadranları ECU yanıtlarına göre çalışır. Uyumlu PID yoksa durum kartta görünür.
- DTC ekranında genel OBD-II kayıtlı, bekleyen ve kalıcı kodlar ayrı sorgulanır. Geçmiş aktif araç profiliyle saklanır. Silme işlemi ek onay ve hız/devir doğrulaması gerektirir.
- Kodlama sekmesi seçili profili ve yapılandırılmış HTTPS sunucusunun durumunu gösterir. Sunucu, izinli kurallar için işlem hazırlama, yetkilendirme ve okuma sonucu doğrulama akışını sunar. Depoda gerçek bir ECU kuralı yoktur ve mobil istemci ECU’ya kodlama yazmaz.
- iOS, üreticinin izin verdiği ve uygulamada belirtilen MFi protokolleriyle External Accessory bağlantısını destekleyecek taşıma katmanına sahiptir. `project.yml` içindeki `UISupportedExternalAccessoryProtocols` listesini gerçek üretici bilgisiyle doldur.
- iOS araç düzenleme ekranında izinle VIN okunabilir; VIN cihazda saklanır, yalnızca kodlama isteklerinde şifreli olarak sunucuya gider (yedeği aynı araca bağlamak için).
- iOS araç profili yalnızca katalogdan seçilir; serbest metinli form ve internetten model listesi yoktur. Katalog, kodlama veritabanındaki araçların aynısıdır (`iOS/App/VehicleCatalog.json`) ve çevrimdışı çalışır. Katalog marka → model → kasa yapısındadır ve `server/data/vehicle_map.json` dosyasından `python3 scripts/build_vehicle_catalog.py` ile üretilir. Adaptör bağlıyken VIN okunarak araç otomatik tanınır: VIN’in ilk üç karakteri markayı verir; VAG ve Mercedes’te VIN’deki model kodu kasayı bulur. Birden fazla kasa eşleşirse kullanıcıya yalnızca o seçenekler sorulur.
- Adaptör ekranındaki demo modu, araca bağlanmadan simüle edilmiş canlı verilerle gösterge panelini çalıştırır. Demo modunda DTC tarama, silme ve VIN okuma kapalıdır.
- Kodlama tanımları sunucudadır; kodlama internet bağlantısı olmadan çalışmaz.
- Arıza açıklamaları çevrimdışıdır. VAG arıza numaraları `VAGFaults.json` içinde; markaya özel ve genel OBD-II açıklamaları şifreli `iOS/App/DTCPack.bin` paketindedir (AES-256-GCM). Uygulama önce aracın markasının setine, sonra genel OBD-II setine bakar; metin uygulamanın dilinde, yoksa İngilizce gösterilir.
- Paket kaynak listeleri depoya konmaz. Yeni paket: `OBDEEP_DTC_KEY=<64 hex> python3 scripts/build_dtc_pack.py --src <kaynak klasörü> --out iOS/App/DTCPack.bin`. Anahtar yalnızca GitHub deposunun Actions secret'ı `OBDEEP_DTC_KEY` olarak durur; iOS derlemesinde `scripts/write_dtc_key.py` onu `DTCPackKey.swift` içine yazar. Anahtarsız derlemede paket kapalı kalır, uygulama yalnızca VAG tablosuyla çalışır.

## Android derleme

JDK 17, Gradle 8.11.1 ve Android SDK Platform 35 kullanılır. Android 8 ve üzeri hedeflenir.

```sh
gradle -p android assembleDebug
```

APK çıktısı `android/app/build/outputs/apk/debug/app-debug.apk`. Android uygulaması BLE, eşleştirilmiş Bluetooth Classic ve Wi-Fi TCP taşıma seçeneklerini içerir. DTC ve canlı veri donanım doğrulamasını [doğrulama notlarından](docs/TESTS.md) takip et.

## Sunucu

Python 3.12 ve SQLite 3.35+ kullanır. Ayrı bir HTTPS sunucusuna kurulur. Uygulamada Ayarlar → Bağlantı alanına tam HTTPS adresi girilir. Hesap erişimi için PEM yaprak sertifikasının DER biçiminden Base64 SHA-256 özeti eklenir. Sertifika değişimi öncesinde eski ve yeni değer virgülle ayrılarak girilebilir.

```sh
openssl x509 -in leaf.pem -outform DER | openssl dgst -sha256 -binary | openssl base64 -A
```

```sh
cd backend
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
python app.py migrate
python app.py add-user operator
gunicorn --bind 127.0.0.1:8080 --workers 2 app:application
```

Gunicorn portunu dış dünyaya açma. HTTPS ters proxy, gelen forwarded başlıklarını yeniden yazmalı ve sadece doğrulanmış proxy üzerinden WSGI’ye `https` iletmeli. Uygulama oran sınırları için WSGI `REMOTE_ADDR` kullanır. Kurulumda bu adres TLS proxy'siyse limit tüm proxyye uygulanır. İstemci IP'siyle sınırlandırma için bu kontrolü proxy üzerinde de uygula. `OBDEEP_DATABASE` ile kalıcı SQLite dosyası belirlenir. Hata ve erişim kayıtlarında HTTP gövdeleri ile Authorization başlığı kapalı tutulur.

```sh
cd backend
python -m unittest -v
```

[API](docs/API.md) · [Güvenlik ve sınırlar](docs/SECURITY.md) · [Test durumu](docs/TESTS.md)
