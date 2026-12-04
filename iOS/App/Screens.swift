import SwiftUI

struct AdapterScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var adapter: Adapter
    @Environment(\.dismiss) private var dismiss
    @State private var accessories = AccessoryLink.available()
    var body: some View {
        NavigationStack {
            Form {
                if app.connected || app.working {
                    Section {
                        Button("Bağlantıyı kes", role: .destructive) { app.disconnect() }
                    }
                }
                Section("Wi-Fi TCP") {
                    TextField("IP adresi", text: $app.garage.preferences.host).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", text: $app.garage.preferences.port).keyboardType(.numberPad)
                    Button("Wi-Fi ile bağlan") { app.connectTCP(); dismiss() }.disabled(app.working)
                }
                Section("Protokol") {
                    Picker("OBD protokolü", selection: Binding(
                        get: { app.garage.preferences.protocolOverride ?? "0" },
                        set: { app.garage.preferences.protocolOverride = $0 }
                    )) {
                        Text("Otomatik").tag("0")
                        Text("SAE J1850 PWM").tag("1")
                        Text("SAE J1850 VPW").tag("2")
                        Text("ISO 9141-2").tag("3")
                        Text("ISO 14230-4 · 5 baud").tag("4")
                        Text("ISO 14230-4 · fast").tag("5")
                        Text("CAN · 11 bit / 500 kbps").tag("6")
                        Text("CAN · 29 bit / 500 kbps").tag("7")
                        Text("CAN · 11 bit / 250 kbps").tag("8")
                        Text("CAN · 29 bit / 250 kbps").tag("9")
                    }.disabled(app.working || app.connected)
                }
                if !accessories.isEmpty {
                    Section("MFi Bluetooth Classic") {
                        ForEach(accessories) { item in
                            Button(item.name) { app.connectAccessory(item); dismiss() }.disabled(app.working)
                        }
                    }
                }
                Section("Bluetooth LE") {
                    Button("Adaptörleri tara") { adapter.scan() }
                    Text(adapter.bluetooth).font(.footnote).foregroundStyle(.secondary)
                    ForEach(adapter.choices) { choice in
                        Button(choice.name) { app.connectBLE(choice); dismiss() }.disabled(app.working)
                    }
                }
            }
            .navigationTitle("OBD-II adaptörü")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } } }
        }.onDisappear { adapter.stopScan() }
    }
}

struct SettingsScreen: View {
    @ObservedObject var app: Session
    @Binding var pairing: Bool
    @State private var editor: Vehicle?
    @State private var pendingDelete: Vehicle?
    @State private var filter = ""
    @State private var reset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ayarlar").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Garajım", systemImage: "car.side").font(.headline)
                    Spacer()
                    Button { editor = Vehicle() } label: { Label("Araç ekle", systemImage: "plus") }.font(.subheadline)
                }
                if app.garage.vehicles.isEmpty {
                    Text("Garajına bir araç ekle. Genel OBD-II teşhisi araç profili seçmeden de çalışır.").font(.subheadline).foregroundStyle(.secondary)
                }
                if app.garage.vehicles.count > 1 {
                    TextField("Marka, model veya araç adı ara", text: $filter).textFieldStyle(.roundedBorder)
                }
                ForEach(app.garage.vehicles.filter { filter.isEmpty || ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(filter) }
                    .sorted { $0.favorite != $1.favorite ? $0.favorite : $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { vehicle in
                    HStack {
                        Button {
                            app.activate(vehicle.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vehicle.title).fontWeight(.semibold)
                                Text(vehicle.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        if vehicle.id == app.vehicle?.id {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor).accessibilityLabel("Aktif araç")
                        }
                        Spacer()
                        Menu {
                            Button { editor = vehicle } label: { Label("Düzenle", systemImage: "pencil") }
                            Button(role: .destructive) { pendingDelete = vehicle } label: { Label("Sil", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis.circle").font(.title3).padding(6) }
                    }
                }
            }.panel()
            VStack(alignment: .leading, spacing: 10) {
                Label("Bağlantı", systemImage: "link").font(.headline)
                Button("Adaptör ayarları") { pairing = true }
                Toggle("Otomatik yeniden bağlan", isOn: $app.garage.preferences.reconnect)
                Toggle("Açılışta son Wi-Fi adaptörüne bağlan", isOn: Binding(
                    get: { app.garage.preferences.autoConnect ?? false },
                    set: { app.garage.preferences.autoConnect = $0 }
                ))
                TextField("Sunucu URL’si (HTTPS)", text: $app.garage.preferences.backend)
                    .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                TextField("Sertifika SHA-256 (Base64)", text: Binding(
                    get: { app.garage.preferences.fingerprints ?? "" },
                    set: { app.garage.preferences.fingerprints = $0 }
                )).autocorrectionDisabled().textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                Text("Hesap bağlantısı için güncel sertifika parmak izini gir. Yedek izi virgülle ekleyebilirsin.")
                    .font(.caption).foregroundStyle(.secondary)
            }.panel()
            VStack(alignment: .leading, spacing: 10) {
                Label("Görünüm", systemImage: "circle.lefthalf.filled").font(.headline)
                Picker("Tema", selection: $app.garage.preferences.theme) {
                    Text("Gündüz").tag("light")
                    Text("Gece").tag("dark")
                    Text("Sistem").tag("system")
                }.pickerStyle(.segmented)
                Picker("Dil", selection: Binding(
                    get: { app.garage.preferences.language ?? "tr" },
                    set: { app.garage.preferences.language = $0 }
                )) {
                    Text("Türkçe").tag("tr")
                    Text("English").tag("en")
                }
                Toggle("Animasyonlar", isOn: $app.garage.preferences.animations)
                Toggle("Dokunsal geri bildirim", isOn: $app.garage.preferences.haptics)
            }.panel()
            VStack(alignment: .leading, spacing: 10) {
                Label("Ölçü birimleri", systemImage: "ruler").font(.headline)
                Picker("Hız", selection: $app.garage.preferences.speed) {
                    Text("km/h").tag("km/h"); Text("mph").tag("mph")
                }
                Picker("Sıcaklık", selection: $app.garage.preferences.temperature) {
                    Text("°C").tag("°C"); Text("°F").tag("°F")
                }
                Picker("Basınç", selection: $app.garage.preferences.pressure) {
                    ForEach(["kPa", "bar", "PSI"], id: \.self) { Text($0).tag($0) }
                }
            }.panel()
            VStack(alignment: .leading, spacing: 10) {
                Label("Yerel veriler", systemImage: "lock.shield").font(.headline)
                Text("Araç profilleri ve DTC geçmişi cihazda saklanır.").font(.subheadline).foregroundStyle(.secondary)
                Menu {
                    Button("Aktif profilin tarama geçmişini sil", role: .destructive) { app.clearHistory() }
                } label: { Text("Tarama geçmişini yönet") }
            }.panel()
            VStack(alignment: .leading, spacing: 10) {
                Label("Uygulama", systemImage: "info.circle").font(.headline)
                let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                Text("OBDeep \(appVersion)").font(.subheadline).foregroundStyle(.secondary)
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("OBDeep, araç profillerini, seçtiğin ayarları ve DTC tarama geçmişini yalnızca cihazda saklar.")
                            Text("VIN, sen araçtan okumayı seçersen saklanır. VIN eşleştirme için NHTSA’ya gönderim ayrı onay ister.")
                            Text("Sunucu hesabı isteğe bağlıdır ve oturum belirteçleri Keychain’de saklanır.")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }.navigationTitle("Gizlilik").toolbar(.visible, for: .navigationBar)
                } label: { Text("Gizlilik") }
                Button("Ayarları sıfırla", role: .destructive) { reset = true }
            }.panel()
        }
        .confirmationDialog("Ayarlar sıfırlansın mı?", isPresented: $reset, titleVisibility: .visible) {
            Button("Ayarları sıfırla", role: .destructive) { app.resetPreferences() }
        } message: { Text("Araç profilleri ve tarama geçmişi saklanır.") }
        .sheet(item: $editor) { vehicle in VehicleEditor(vehicle: vehicle, app: app, save: app.saveVehicle) }
        .confirmationDialog("Araç ve tarama geçmişi silinsin mi?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible, presenting: pendingDelete) { vehicle in
            Button("Aracı sil", role: .destructive) { app.deleteVehicle(vehicle); pendingDelete = nil }
        }
    }
}

struct VehicleEditor: View {
    @State var vehicle: Vehicle
    @ObservedObject var app: Session
    @State private var vinConsent = false
    @State private var lookupConsent = false
    @State private var finding = false
    @State private var showingCatalog = false
    @State private var status: String?
    let save: (Vehicle) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Araç kimliği") {
                    TextField("Araç adı", text: $vehicle.name)
                    TextField("Marka", text: $vehicle.brand)
                    TextField("Model", text: $vehicle.model)
                    Button("Çevrimiçi katalogdan seç") { showingCatalog = true }
                    TextField("Nesil", text: $vehicle.generation)
                    TextField("Model yılı", text: $vehicle.year).keyboardType(.numberPad)
                    TextField("Platform", text: $vehicle.platform)
                }
                Section("VIN") {
                    if let vin = vehicle.vin {
                        Text(vin).font(.system(.body, design: .monospaced)).privacySensitive()
                        Button("VIN ile araç bilgilerini eşleştir") { lookupConsent = true }.disabled(finding)
                        Button("VIN’i kaldır", role: .destructive) { vehicle.vin = nil }.disabled(finding)
                    }
                    Button("Araçtan VIN oku") { vinConsent = true }.disabled(!app.connected || app.working || finding)
                    if finding { ProgressView() }
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
                Section("Motor ve şanzıman") {
                    TextField("Motor tipi", text: $vehicle.engine)
                    TextField("Motor kodu", text: $vehicle.engineCode)
                    TextField("Yakıt", text: $vehicle.fuel)
                    TextField("Şanzıman", text: $vehicle.transmission)
                    TextField("Kırmızı bölge başlangıcı (rpm)", text: $vehicle.redline).keyboardType(.numberPad)
                    Toggle("Favori araç", isOn: $vehicle.favorite)
                }
            }
            .sheet(isPresented: $showingCatalog) {
                CatalogPicker(year: Int(vehicle.year)) { make, model in
                    vehicle.brand = make
                    vehicle.model = model
                }
            }
            .confirmationDialog("VIN kaydedilsin mi?", isPresented: $vinConsent, titleVisibility: .visible) {
                Button("VIN’i oku") {
                    Task {
                        do { vehicle.vin = try await app.readVIN(); status = nil }
                        catch { status = error.localizedDescription }
                    }
                }
            } message: {
                Text("VIN, bu araç profilinde cihazda saklanır.")
            }
            .confirmationDialog("VIN, NHTSA vPIC servisine gönderilsin mi?", isPresented: $lookupConsent, titleVisibility: .visible) {
                Button("VIN ile eşleştir") { Task { await lookup() } }
            } message: {
                Text("NHTSA’ya yalnızca VIN gönderilir. Servisin sağladığı alanlar, boşsa profil taslağına yazılır.")
            }
            .navigationTitle("Araç profili")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") {
                        vehicle.brand = vehicle.brand.trimmingCharacters(in: .whitespacesAndNewlines)
                        vehicle.model = vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(vehicle); dismiss()
                    }.disabled(vehicle.brand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               (!vehicle.redline.isEmpty && !(1000...12000).contains(Int(vehicle.redline) ?? 0)))
                }
            }
        }
    }

    private func lookup() async {
        guard let vin = vehicle.vin, ELM.isVIN(vin), !finding else { return }
        finding = true
        defer { finding = false }
        do {
            let result = try await VINLookup.details(vin)
            guard vehicle.vin == vin else { return }
            if vehicle.brand.isEmpty { vehicle.brand = result.make ?? "" }
            if vehicle.model.isEmpty { vehicle.model = result.model ?? "" }
            if vehicle.year.isEmpty { vehicle.year = result.year ?? "" }
            if vehicle.fuel.isEmpty { vehicle.fuel = result.fuel ?? "" }
            if vehicle.transmission.isEmpty { vehicle.transmission = result.transmission ?? "" }
            status = String(localized: "VIN eşleştirmesi tamamlandı.")
        } catch {
            status = error.localizedDescription
        }
    }

}

struct DiagnosticsScreen: View {
    @ObservedObject var app: Session
    @State private var confirm = false
    @State private var selectedReport: Report?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Arıza teşhisi").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Label("OBD-II taraması", systemImage: "waveform.path.ecg").font(.headline)
                    Spacer()
                    if let mil = app.report?.mil {
                        Text(mil ? "MIL açık" : "MIL kapalı").font(.caption.bold()).foregroundStyle(mil ? Color.orange : Color.secondary)
                    }
                }
                if let title = app.scanTitle {
                    Text(LocalizedStringKey(title)).font(.subheadline.bold())
                    ProgressView(value: Double(app.stage), total: 4)
                    Text("Tamamlanan adım \(app.stage)/4").font(.caption).foregroundStyle(.secondary)
                    Button("Taramayı durdur") { app.cancelDiagnostics() }
                } else {
                    Text(app.connected ? "Kayıtlı, bekleyen ve kalıcı hata kodlarını tara." : "Taramaya başlamak için adaptöre bağlan.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button("Taramayı başlat") { app.feedback(); app.diagnosticScan() }.buttonStyle(.borderedProminent)
                        Button("Kodları sil", role: .destructive) { confirm = true }.buttonStyle(.bordered)
                    }.disabled(!app.connected || app.working)
                }
            }.panel()
            if let report = app.report { ReportView(report: report, previous: previousReport(for: report)) }
            if !app.history.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Tarama geçmişi").font(.headline)
                    ForEach(app.history) { item in
                        Button {
                            selectedReport = item
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LocalizedStringKey(item.label)).fontWeight(.medium)
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                }
                                Spacer()
                                if item.hasResponse && item.unavailable.isEmpty {
                                    Text("\(item.codes.count) kod").foregroundStyle(.secondary)
                                } else {
                                    Text(item.hasResponse ? "Kısmi tarama" : "Yanıt yok").foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.caption)
                            }.font(.subheadline)
                        }
                    }
                }.panel()
            }
        }
        .confirmationDialog("Arıza bilgileri silinsin mi?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Sil ve tekrar tara", role: .destructive) { app.diagnosticScan(clear: true) }
        } message: {
            Text("Araç durmalı ve motor kapalı, kontak açık olmalı. Freeze Frame ve emisyon hazırlık bilgileri sıfırlanabilir. Fiziksel arıza onarılmaz. Kalıcı DTC’ler kalabilir.")
        }
        .sheet(item: $selectedReport) { report in
            NavigationStack {
                ScrollView { ReportView(report: report, previous: previousReport(for: report)).padding() }.navigationTitle("Tarama sonucu")
            }
        }
    }

    private func previousReport(for report: Report) -> Report? {
        guard let index = app.history.firstIndex(where: { $0.id == report.id }) else { return nil }
        let older = app.history.dropFirst(index + 1)
        if report.phase == .afterClear, let id = report.clearID {
            return older.first { $0.clearID == id && $0.phase == .beforeClear }
        }
        return app.vehicle == nil ? nil : older.first
    }

}

struct ReportView: View {
    let report: Report
    let previous: Report?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedStringKey(report.label)).font(.headline)
                Spacer()
                if let text = report.exportText {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Raporu paylaş")
                }
            }
            ForEach(Report.groups, id: \.self) { group in
                HStack {
                    Text(LocalizedStringKey(group))
                    Spacer()
                    if report.unavailable.contains(group) {
                        Text("Yanıt yok").foregroundStyle(.secondary)
                    } else {
                        Text("\(report.codes.filter { $0.status == group }.count) kod").monospacedDigit()
                    }
                }.font(.subheadline)
            }
            if !report.hasResponse {
                Text("Hiçbir kod grubu doğrulanamadı.").font(.subheadline)
            } else if report.codes.isEmpty {
                Text(report.unavailable.isEmpty ? "ECU arıza kodu bildirmedi." : "Yanıt veren gruplarda arıza kodu dönmedi.")
                    .font(.subheadline)
            }
            if let previous {
                let change = report.changes(since: previous)
                if !change.added.isEmpty || !change.absent.isEmpty {
                    Divider()
                    Text("Önceki taramaya göre").font(.subheadline.bold())
                    ForEach(change.added) { item in
                        Label {
                            HStack {
                                Text(item.code).monospaced()
                                Text("Yeni görüldü")
                                Text(LocalizedStringKey(item.status)).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "plus.circle") }
                        .font(.caption)
                    }
                    ForEach(change.absent) { item in
                        Label {
                            HStack {
                                Text(item.code).monospaced()
                                Text("Bu taramada dönmedi")
                                Text(LocalizedStringKey(item.status)).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "minus.circle") }
                        .font(.caption)
                    }
                }
            }
            ForEach(report.codes) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.code).font(.system(.headline, design: .monospaced))
                        Text(LocalizedStringKey(item.status)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(LocalizedStringKey(item.title)).font(.subheadline)
                }
            }
            if !report.unavailable.isEmpty {
                Text("Yanıt alınamayan gruplar: \(report.unavailable.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let freeze = report.freezeCode { Text("Freeze Frame DTC: \(freeze)").font(.caption) }
            if let readings = report.freezeReadings {
                ForEach(readings) { item in
                    Text("\(item.label): \(item.value.formatted(.number.precision(.fractionLength(0...1)))) \(item.unit)")
                        .font(.caption.monospacedDigit())
                }
            }
            if let monitors = report.monitors, !monitors.isEmpty {
                Divider()
                Text("Emisyon hazırlığı").font(.subheadline.bold())
                ForEach(monitors.keys.sorted(), id: \.self) { name in
                    HStack {
                        Text(LocalizedStringKey(name))
                        Spacer()
                        Text(monitors[name] == true ? "Hazır" : "Hazır değil").foregroundStyle(.secondary)
                    }.font(.caption)
                }
            }
        }.panel()
    }
}

struct CodingScreen: View {
    @ObservedObject var app: Session
    @State private var status = "Sunucu ayarlanmadı"
    @State private var loading = false

    private var address: String { app.garage.preferences.backend }
    private var fingerprints: String { app.garage.preferences.fingerprints ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Kodlama").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "cpu").font(.title)
                Text("Kodlama kullanıma kapalı").font(.title2.bold())
                Text("Araç kodlama tanımları doğrulandığında bu bölümden erişilebilecek.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Label(app.vehicle?.subtitle ?? "Araç seçilmedi", systemImage: "car.side").font(.subheadline)
                Label(LocalizedStringKey(status), systemImage: "server.rack").font(.subheadline)
                Button("Sunucuyu denetle") { Task { await check() } }.buttonStyle(.bordered).disabled(loading)
            }.panel()
            if !address.isEmpty && !fingerprints.isEmpty {
                AccountPanel(account: app.codingAccount, address: address, fingerprints: fingerprints)
            }
        }
        .task(id: address + "|" + fingerprints) { await check() }
    }

    private func check() async {
        guard !address.isEmpty else { status = "Sunucu ayarlanmadı"; return }
        loading = true
        defer { loading = false }
        do {
            let api = try CodingAPI(address: address, fingerprints: fingerprints)
            let valid = try await api.health()
            if !Task.isCancelled { status = valid ? "Sunucu çevrimiçi" : "Sunucu yanıtı doğrulanamadı" }
        } catch {
            if !Task.isCancelled { status = "Sunucuya ulaşılamadı" }
        }
    }
}

private struct AccountPanel: View {
    @ObservedObject var account: CodingAccount
    let address: String
    let fingerprints: String
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sunucu hesabı").font(.headline)
            if account.signedIn {
                Button("Oturumu doğrula") { Task { await account.validate(address, fingerprints: fingerprints) } }
                Button("Çıkış yap", role: .destructive) {
                    Task { await account.validate(address, fingerprints: fingerprints, logout: true) }
                }
            } else {
                TextField("Kullanıcı adı", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                SecureField("Parola", text: $password).textContentType(.password).textFieldStyle(.roundedBorder)
                Button("Giriş yap") {
                    let submitted = password
                    password = ""
                    Task { await account.login(address, fingerprints: fingerprints, name: name, password: submitted) }
                }.buttonStyle(.borderedProminent).disabled(name.isEmpty || password.isEmpty || account.busy)
            }
            if let error = account.error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }.panel().task(id: address + "|" + fingerprints) { account.load(address, fingerprints: fingerprints) }
    }
}
