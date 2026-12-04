# Doğrulama durumu

| Kontrol | Sonuç |
|---|---|
| Python API ve güvenlik birimleri | 10 test geçti |
| Xcode proje tarifi ve varlık yapısı | Statik doğrulama |
| Swift, iOS hedefi ve simülatör | XCTest ve CI tanımlı. CI kaydını kontrol et. |
| Android APK ve Java parser | Derleme ve parser CI’da çalışır |
| Kayıtlı ELM327 oturumları (`Tests/Fixtures/elm`) | Çoklu ECU, CAN ve ISO 9141 VIN, DTC, K-line `BUS INIT`, hata yanıtları iki decoder’da da oynatılır |
| Fiziksel BLE ve Wi-Fi ELM/STN adaptörleri | Doğrulama bekliyor |
| Gerçek CAN ve eski OBD protokolleri | Doğrulama bekliyor |
| OBD Mode 04 ve son tarama | Kontrollü düzenek ve fiziksel araç doğrulaması bekliyor |
| Üreticiye özel UDS ve ECU yazma | Devre dışı |

Cihaz doğrulamasında adaptör keşfini ve yerel ağ iznini, hızı ve devri bağımsız tarayıcıyla karşılaştırmayı, bağlantı kesildikten sonra stale örneklerin temizlenmesini, çoklu ECU çıktılarını ve geri dönen kalıcı DTC durumunu kontrol et. Mode 04 için motor kapalı/kontak açık test düzeneği kullan. BLE profilleri adaptör modeline göre fiziksel olarak doğrulanmalı.

MFi Bluetooth Classic taşıma katmanı üretici onaylı protokol değeriyle yapılandırılmalıdır. VIN okuma, ECU protokolünün uygun yanıt biçimine bağlıdır. VIN ile araç tanıma VAG ve Mercedes için kasaya, diğer markalarda markaya kadar iner. Üreticiye özel DTC ve Freeze Frame alanları için gerçek ECU tanımları gerekir.

Android’de OEM ECU kodlaması, hesap entegrasyonu ve çevrimiçi VIN kataloğu henüz uygulanmadı. iOS mobil kodlama istemcisinde şifreli zarf ve imza doğrulama katmanı bulunur. Fiziksel ECU yazma yolu ve aktif gerçek kodlama verileri sağlanmadı.