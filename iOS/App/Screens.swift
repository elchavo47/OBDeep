import SwiftUI

// MARK: - Adapter

struct SignalBars: View {
    let bars: Int
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let theme = Palette(night: scheme == .dark)
        let color = bars >= 3 ? theme.green : (bars == 2 ? theme.amber : theme.red)
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(level <= bars ? color : theme.border)
                    .frame(width: 4.5, height: 5 + CGFloat(level) * 3.5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Sinyal gücü"))
        .accessibilityValue(Text(verbatim: "\(bars)/4"))
    }
}

/// Text field styled as a filled, rounded box — used across the premium screens.
struct FieldBox<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(Palette(night: scheme == .dark).raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct AdapterScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var adapter: Adapter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var accessories = AccessoryLink.available()
    @State private var advanced = false
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    status
                    bluetooth
                    if !accessories.isEmpty { accessory }
                    wifi
                    protocolCard
                    demo
                }
                .padding(18).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("OBD-II adaptörü")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } } }
        }
        .tint(theme.accent)
        .onAppear { adapter.scan() }
        .onDisappear { adapter.stopScan() }
    }

    private var status: some View {
        HStack(spacing: 14) {
            Image(systemName: app.connected ? "checkmark.seal.fill" : (app.working ? "hourglass" : "cable.connector.horizontal"))
                .font(.system(size: 26, weight: .semibold))
                .frame(width: 52, height: 52)
                .background(.white.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(app.connected ? "Bağlı" : (app.working ? "Bağlanıyor…" : (app.demo ? "Demo modu" : "Bağlı değil")))
                    .font(.title3.bold())
                Text(app.connected ? app.adapterName : "Aşağıdan bir adaptör seç")
                    .font(.subheadline).opacity(0.85).lineLimit(1)
            }
            Spacer()
            if app.connected || app.working || app.demo {
                Button(app.demo ? "Demodan çık" : "Kes", role: .destructive) { app.disconnect() }
                    .buttonStyle(.borderedProminent).tint(.white.opacity(0.22))
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(theme.hero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var bluetooth: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Bluetooth LE", symbol: "antenna.radiowaves.left.and.right", color: theme.accent)
                Spacer()
                ProgressView().opacity(adapter.choices.isEmpty ? 1 : 0)
                Button { adapter.stopScan(); adapter.scan() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Adaptörleri tara")
            }
            Text(LocalizedStringKey(adapter.bluetooth)).font(.footnote).foregroundStyle(theme.muted)
            if adapter.choices.isEmpty {
                Text("Yakındaki adaptörler aranıyor…").font(.subheadline).foregroundStyle(theme.muted).padding(.vertical, 6)
            }
            ForEach(adapter.choices) { choice in
                Button { app.connectBLE(choice); dismiss() } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: choice.obd ? "car.fill" : "dot.radiowaves.right", color: choice.obd ? theme.green : theme.accent, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: choice.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if choice.obd {
                                    Text("OBD adaptörü").font(.caption2.weight(.bold)).foregroundStyle(theme.green)
                                        .padding(.horizontal, 6).padding(.vertical, 2).background(theme.green.opacity(0.14), in: Capsule())
                                }
                            }
                            if let rssi = choice.rssi {
                                Text(verbatim: "\(rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                            } else {
                                Text("Sinyal bilinmiyor").font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                        Spacer()
                        SignalBars(bars: choice.bars)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: choice.bars)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }
                    .padding(10)
                    .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(app.working)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: adapter.choices.count)
        .panel()
    }

    private var accessory: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "MFi Bluetooth Classic", symbol: "link", color: theme.violet)
            ForEach(accessories) { item in
                Button { app.connectAccessory(item); dismiss() } label: {
                    HStack {
                        Text(verbatim: item.name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }.padding(10).background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }.buttonStyle(.plain).disabled(app.working)
            }
        }.panel()
    }

    private var wifi: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Wi-Fi TCP", symbol: "wifi", color: theme.cyan)
            HStack(spacing: 10) {
                FieldBox { TextField("IP adresi", text: $app.garage.preferences.host).textInputAutocapitalization(.never).autocorrectionDisabled() }
                FieldBox { TextField("Port", text: $app.garage.preferences.port).keyboardType(.numberPad) }.frame(width: 100)
            }
            Button { app.connectTCP(); dismiss() } label: {
                Text("Wi-Fi ile bağlan").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.borderedProminent).disabled(app.working)
        }.panel()
    }

    private var protocolCard: some View {
        DisclosureGroup(isExpanded: $advanced) {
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
            }
            .pickerStyle(.menu)
            .disabled(app.working || app.connected)
            .padding(.top, 8)
        } label: {
            SectionHeader(title: "Protokol", symbol: "slider.horizontal.3", color: theme.muted)
        }.panel()
    }

    private var demo: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Adaptörün yok mu?", symbol: "play.circle", color: theme.amber)
            Text("Demo modu, uygulamayı araca bağlanmadan simüle edilmiş canlı verilerle gösterir.")
                .font(.subheadline).foregroundStyle(theme.muted)
            Button {
                if app.demo { app.disconnect() } else { app.startDemo(); dismiss() }
            } label: {
                Text(app.demo ? "Demodan çık" : "Demo modunu başlat").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.bordered).disabled(app.working)
        }.panel()
    }
}

// MARK: - Settings

private struct ChevronRow: View {
    let title: LocalizedStringKey
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }
}

struct SettingsScreen: View {
    @ObservedObject var app: Session
    @Binding var pairing: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var editor: Vehicle?
    @State private var pendingDelete: Vehicle?
    @State private var filter = ""
    @State private var reset = false
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ayarlar").font(.largeTitle.bold()).tracking(-1)
            profiles
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Bağlantı", symbol: "link", color: theme.cyan)
                Button { pairing = true } label: { ChevronRow(title: "Adaptör ayarları") }.buttonStyle(.plain)
                Divider()
                Toggle("Otomatik yeniden bağlan", isOn: $app.garage.preferences.reconnect)
                Toggle("Açılışta son adaptöre bağlan", isOn: Binding(
                    get: { app.garage.preferences.autoConnectAdapter ?? true },
                    set: { app.garage.preferences.autoConnectAdapter = $0 }
                ))
                Toggle("Açılışta son Wi-Fi adaptörüne bağlan", isOn: Binding(
                    get: { app.garage.preferences.autoConnect ?? false },
                    set: { app.garage.preferences.autoConnect = $0 }
                ))
            }.panel()
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Görünüm", symbol: "circle.lefthalf.filled", color: theme.violet)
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
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Ölçü birimleri", symbol: "ruler", color: theme.amber)
                Picker("Hız", selection: $app.garage.preferences.speed) {
                    Text("km/h").tag("km/h"); Text("mph").tag("mph")
                }.pickerStyle(.segmented)
                Picker("Sıcaklık", selection: $app.garage.preferences.temperature) {
                    Text("°C").tag("°C"); Text("°F").tag("°F")
                }.pickerStyle(.segmented)
                Picker("Basınç", selection: $app.garage.preferences.pressure) {
                    ForEach(["kPa", "bar", "PSI"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
            }.panel()
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Yerel veriler", symbol: "lock.shield", color: theme.green)
                Text("Araç profilleri ve DTC geçmişi cihazda saklanır.").font(.subheadline).foregroundStyle(theme.muted)
                Menu {
                    Button("Aktif profilin tarama geçmişini sil", role: .destructive) { app.clearHistory() }
                } label: { ChevronRow(title: "Tarama geçmişini yönet") }
            }.panel()
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Uygulama", symbol: "info.circle", color: theme.muted)
                let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                Text(verbatim: "OBDeep \(appVersion)").font(.subheadline).foregroundStyle(theme.muted)
                NavigationLink {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("OBDeep, araç profillerini, seçtiğin ayarları ve DTC tarama geçmişini yalnızca cihazda saklar.")
                            Text("VIN, sen araçtan okumayı seçersen cihazda saklanır ve aracı tanımak için yalnızca cihazda kullanılır.")
                            Text("Sunucu hesabı isteğe bağlıdır ve oturum belirteçleri Keychain’de saklanır.")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }.navigationTitle("Gizlilik").toolbar(.visible, for: .navigationBar)
                } label: { ChevronRow(title: "Gizlilik") }.buttonStyle(.plain)
                Divider()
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

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Araç Profili", symbol: "car.side.fill", color: theme.accent)
                Spacer()
                Button { editor = Vehicle() } label: { Label("Araç ekle", systemImage: "plus") }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
            if app.garage.vehicles.isEmpty {
                Text("Bir araç profili ekle. Genel OBD-II teşhisi araç profili seçmeden de çalışır.")
                    .font(.subheadline).foregroundStyle(theme.muted)
            }
            if app.garage.vehicles.count > 1 {
                FieldBox {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
                        TextField("Marka, model veya araç adı ara", text: $filter)
                    }
                }
            }
            ForEach(app.garage.vehicles.filter { filter.isEmpty || ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(filter) }
                .sorted { $0.favorite != $1.favorite ? $0.favorite : $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { vehicle in
                let active = vehicle.id == app.vehicle?.id
                HStack(spacing: 12) {
                    Button { app.activate(vehicle.id) } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: vehicle.favorite ? "star.fill" : "car.fill", color: active ? theme.accent : theme.muted, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: vehicle.title).fontWeight(.semibold)
                                Text(verbatim: vehicle.subtitle).font(.caption).foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 4)
                            if active {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent).accessibilityLabel("Aktif araç")
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        Button { editor = vehicle } label: { Label("Düzenle", systemImage: "pencil") }
                        Button(role: .destructive) { pendingDelete = vehicle } label: { Label("Sil", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle").font(.title3).padding(6) }
                }
                .padding(10)
                .background(active ? theme.accent.opacity(0.1) : theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }.panel()
    }
}

// MARK: - Vehicle profile editor (catalog only, no free-text form)

struct VehicleEditor: View {
    @State var vehicle: Vehicle
    @ObservedObject var app: Session
    @State private var vinConsent = false
    @State private var finding = false
    @State private var showingCatalog = false
    @State private var pickerMake: String?
    @State private var candidates: [VehicleMatch] = []
    @State private var status: String?
    let save: (Vehicle) -> Void
    @Environment(\.dismiss) private var dismiss

    private var years: [String] {
        let current = Calendar.current.component(.year, from: Date())
        var list = (1996...(current + 1)).reversed().map(String.init)
        if !vehicle.year.isEmpty && !list.contains(vehicle.year) { list.insert(vehicle.year, at: 0) }
        return list
    }
    private var redlines: [String] {
        var list = stride(from: 4000, through: 9500, by: 250).map(String.init)
        if !vehicle.redline.isEmpty && !list.contains(vehicle.redline) { list.append(vehicle.redline) }
        return list.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }
    private var chosen: Bool { !vehicle.brand.isEmpty && !vehicle.model.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { vinConsent = true } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "barcode.viewfinder", color: .green, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Aracı VIN ile otomatik tanı").font(.headline)
                                Text(app.connected ? "Adaptör üzerinden VIN okunur" : "Önce adaptöre bağlan")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if finding { ProgressView() }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!app.connected || app.working || finding)
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                } footer: {
                    Text("Tanınmazsa aşağıdan marka, model ve kasayı seç.")
                }
                Section {
                    Button { pickerMake = nil; showingCatalog = true } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "car.side.fill", color: .blue, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                if chosen {
                                    Text(verbatim: "\(vehicle.brand) \(vehicle.catalogName ?? vehicle.model)").font(.headline)
                                } else {
                                    Text("Marka, model ve kasa seç").font(.headline)
                                }
                                if chosen && vehicle.catalogID == nil {
                                    Text("Kodlama için kasa seçilmedi").font(.caption).foregroundStyle(.orange)
                                } else {
                                    Text("Liste kodlama veritabanıyla aynıdır").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Picker("Model yılı", selection: $vehicle.year) {
                        Text("Belirtilmedi").tag("")
                        ForEach(years, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                } header: { Text("Araç") }
                Section("VIN") {
                    if let vin = vehicle.vin {
                        Text(vin).font(.system(.body, design: .monospaced)).privacySensitive()
                        Button("VIN’i kaldır", role: .destructive) { vehicle.vin = nil }.disabled(finding)
                    }
                    if vehicle.vin == nil {
                        Text("VIN henüz okunmadı").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Kırmızı bölge başlangıcı", selection: $vehicle.redline) {
                        Text("Otomatik").tag("")
                        ForEach(redlines, id: \.self) { Text(verbatim: "\($0) rpm").tag($0) }
                    }
                    Toggle("Favori araç", isOn: $vehicle.favorite)
                } header: { Text("Gösterge") }
            }
            .sheet(isPresented: $showingCatalog) {
                CatalogPicker(initialMake: pickerMake) { make, model, generation in
                    vehicle.brand = make
                    vehicle.model = model
                    vehicle.catalogID = generation?.id
                    vehicle.catalogName = generation?.name
                }
            }
            .confirmationDialog("VIN kaydedilsin mi?", isPresented: $vinConsent, titleVisibility: .visible) {
                Button("VIN’i oku") {
                    Task {
                        finding = true
                        defer { finding = false }
                        do {
                            let vin = try await app.readVIN()
                            vehicle.vin = vin
                            await identify(vin)
                        } catch { status = error.localizedDescription }
                    }
                }
            } message: {
                Text("VIN, bu araç profilinde cihazda saklanır.")
            }
            .confirmationDialog("Hangisi senin aracın?", isPresented: Binding(get: { !candidates.isEmpty }, set: { if !$0 { candidates = [] } }),
                                titleVisibility: .visible, presenting: candidates) { list in
                ForEach(list) { match in
                    Button(match.make + " " + match.generation.name + " · " + match.generation.years) { apply(match) }
                }
            } message: { _ in Text("VIN birden fazla kasayla eşleşti.") }
            .navigationTitle("Araç Profili")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") {
                        vehicle.brand = vehicle.brand.trimmingCharacters(in: .whitespacesAndNewlines)
                        vehicle.model = vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(vehicle); dismiss()
                    }.disabled(!chosen)
                }
            }
        }
    }

    private func apply(_ match: VehicleMatch) {
        vehicle.brand = match.make
        vehicle.model = match.model
        vehicle.catalogID = match.generation.id
        vehicle.catalogName = match.generation.name
        if vehicle.year.isEmpty, let range = match.generation.range, range.lowerBound == range.upperBound {
            vehicle.year = String(range.lowerBound)
        }
        status = String(localized: "Araç VIN ile tanındı.")
        candidates = []
    }

    /// Offline: manufacturer from VIN characters 1–3, generation from the model code where the make encodes it.
    private func identify(_ vin: String) async {
        let result = VINResolver.resolve(vin, in: await VehicleCatalog.shared.makes(),
                                         currentYear: Calendar.current.component(.year, from: Date()))
        switch result.matches.count {
        case 1: apply(result.matches[0])
        case 2...: candidates = Array(result.matches.prefix(8))
        default:
            if let make = result.makes.first {
                status = String(localized: "Marka bulundu, modeli ve kasayı seç.")
                pickerMake = make
                showingCatalog = true
            } else {
                status = String(localized: "VIN ile araç bulunamadı, listeden seç.")
            }
        }
    }
}

// MARK: - Diagnostics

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
                    Text(app.connected ? "Kayıtlı, bekleyen ve kalıcı hata kodlarını tara."
                         : (app.demo ? "Demo modu: örnek arıza kodları simüle edilir." : "Taramaya başlamak için adaptöre bağlan."))
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button("Taramayı başlat") { app.feedback(); app.diagnosticScan() }.buttonStyle(.borderedProminent)
                        Button("Kodları sil", role: .destructive) { confirm = true }.buttonStyle(.bordered)
                    }.disabled(!(app.connected || app.demo) || app.working)
                }
            }.panel()
            moduleScanPanel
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

    /// Every control module of the make asked for its own trouble codes (ABS, climate, body, …).
    private var moduleScanPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Tüm modüller", systemImage: "square.stack.3d.up.fill").font(.headline)
            if let progress = app.moduleProgress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                HStack {
                    Text(verbatim: "\(progress.done)/\(progress.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if !progress.name.isEmpty { Text(LocalizedStringKey(progress.name)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    Button("Taramayı durdur") { app.cancelDiagnostics() }.font(.caption)
                }
            } else {
                Text("Motor, ABS, klima, merkezi elektronik ve diğer bütün modüllerin hata kodlarını tek tek okur.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Modülleri tara") { app.feedback(); app.scanModules() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!app.connected || app.working)
            }
            if !app.moduleResults.isEmpty {
                let faulty = app.moduleResults.filter { !($0.codes ?? []).isEmpty }
                let unreadable = app.moduleResults.filter { $0.codes == nil }.count
                let clean = app.moduleResults.count - faulty.count - unreadable
                HStack(spacing: 8) {
                    Image(systemName: faulty.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(faulty.isEmpty ? .green : .orange)
                    Text(faulty.isEmpty ? "\(app.moduleResults.count) modül tarandı · tümü temiz"
                                        : "\(faulty.count) modülde arıza · \(app.moduleResults.count) modül tarandı")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                ForEach(faulty) { faultyModuleCard($0) }
                if clean > 0 { scanSummaryLine("checkmark.circle.fill", .green, "\(clean) modül temiz") }
                if unreadable > 0 { scanSummaryLine("minus.circle", .gray, "\(unreadable) modül yanıt vermedi") }
                if let text = moduleScanText {
                    ShareLink(item: text) { Label("Sonucu paylaş", systemImage: "square.and.arrow.up").font(.subheadline) }
                        .padding(.top, 2)
                }
            }
        }.panel()
    }

    /// One faulty module as a compact card: the module, a fault count and its codes with a colored status dot each.
    private func faultyModuleCard(_ result: Session.ModuleScanResult) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(verbatim: result.module.code).font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Color.orange.opacity(0.15), in: Capsule()).foregroundStyle(.orange)
                Group {
                    if result.module.localized { Text(LocalizedStringKey(result.module.name)) } else { Text(verbatim: result.module.name) }
                }.font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("\(result.codes?.count ?? 0)").font(.caption.weight(.bold)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Color.orange.opacity(0.15), in: Capsule())
            }
            ForEach(result.codes ?? [], id: \.code) { code in
                HStack(spacing: 8) {
                    Circle().fill(dtcColor(code)).frame(width: 7, height: 7)
                    Text(verbatim: code.code).font(.footnote.monospaced().weight(.semibold))
                    Spacer()
                    Text(dtcLabel(code)).font(.caption2.weight(.medium)).foregroundStyle(dtcColor(code))
                }
            }
        }
        .padding(11)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.18), lineWidth: 1))
    }

    private func scanSummaryLine(_ icon: String, _ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).foregroundStyle(color)
            Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func dtcColor(_ c: UDSTroubleCode) -> Color {
        if c.active { return .red }
        if c.confirmed { return .orange }
        if c.pending { return .yellow }
        return .gray
    }
    private func dtcLabel(_ c: UDSTroubleCode) -> LocalizedStringKey {
        if c.active { return "Aktif" }
        if c.confirmed { return "Kayıtlı" }
        if c.pending { return "Bekleyen" }
        return "Geçmiş"
    }

    private var moduleScanText: String? {
        guard !app.moduleResults.isEmpty else { return nil }
        var lines = ["OBDeep modül taraması" + (app.moduleScanDate.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")]
        for result in app.moduleResults {
            let codes = result.codes.map { $0.isEmpty ? "hata yok" : $0.map { "\($0.code) [\(String(format: "%02X", $0.status))]" }.joined(separator: ", ") } ?? "okunamadı"
            lines.append("\(result.module.code) \(result.module.name): \(codes)")
        }
        return lines.joined(separator: "\n")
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

    /// Stored/pending/permanent map to the same colour language as the module scan.
    private func statusColor(_ status: String) -> Color {
        switch status {
        case "Kalıcı": return .red
        case "Kayıtlı": return .orange
        case "Bekleyen": return .yellow
        default: return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(report.label)).font(.headline)
                Spacer()
                if let text = report.exportText {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Raporu paylaş")
                }
            }

            HStack(spacing: 7) {
                ForEach(Report.groups, id: \.self) { group in
                    let off = report.unavailable.contains(group)
                    let count = report.codes.filter { $0.status == group }.count
                    let color = off ? Color.gray : statusColor(group)
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        Text(LocalizedStringKey(group)).font(.caption.weight(.medium))
                        Text(off ? "—" : "\(count)")
                            .font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(color)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(color.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 0)
            }

            if !report.hasResponse {
                Text("Hiçbir kod grubu doğrulanamadı.").font(.subheadline).foregroundStyle(.secondary)
            } else if report.codes.isEmpty {
                Label(report.unavailable.isEmpty ? "ECU arıza kodu bildirmedi." : "Yanıt veren gruplarda arıza kodu dönmedi.",
                      systemImage: "checkmark.seal.fill")
                    .font(.subheadline).foregroundStyle(.green)
            }

            if let previous {
                let change = report.changes(since: previous)
                if !change.added.isEmpty || !change.absent.isEmpty {
                    Divider()
                    Text("Önceki taramaya göre").font(.subheadline.bold())
                    ForEach(change.added) { diffRow($0, icon: "plus.circle.fill", color: .orange, note: "Yeni görüldü") }
                    ForEach(change.absent) { diffRow($0, icon: "minus.circle.fill", color: .green, note: "Bu taramada dönmedi") }
                }
            }

            ForEach(report.codes) { codeCard($0) }

            if !report.unavailable.isEmpty {
                Text("Yanıt alınamayan gruplar: \(report.unavailable.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if report.freezeCode != nil || !(report.freezeReadings?.isEmpty ?? true) { freezeBlock }

            if let monitors = report.monitors, !monitors.isEmpty { readinessBlock(monitors) }
        }.panel()
    }

    /// One DTC as a compact tinted card: colour dot, code, status and family, with the description under it.
    private func codeCard(_ item: DiagnosticCode) -> some View {
        let color = statusColor(item.status)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(verbatim: item.code).font(.system(.subheadline, design: .monospaced).weight(.bold))
                Text(LocalizedStringKey(item.status)).font(.caption2.weight(.medium)).foregroundStyle(color)
                Spacer()
                Text(verbatim: item.category).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(LocalizedStringKey(item.title)).font(.caption).foregroundStyle(.secondary).padding(.leading, 15)
        }
        .padding(.vertical, 8).padding(.horizontal, 11)
        .background(color.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.16), lineWidth: 1))
    }

    private func diffRow(_ item: DiagnosticCode, icon: String, color: Color, note: LocalizedStringKey) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.caption).foregroundStyle(color)
            Text(verbatim: item.code).font(.caption.monospaced().weight(.semibold))
            Text(note).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(LocalizedStringKey(item.status)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var freezeBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "camera.viewfinder").font(.caption).foregroundStyle(.secondary)
                Text("Freeze Frame").font(.caption.weight(.semibold))
                if let freeze = report.freezeCode {
                    Text(verbatim: freeze).font(.caption.monospaced().weight(.bold)).foregroundStyle(.orange)
                }
                Spacer()
            }
            if let readings = report.freezeReadings, !readings.isEmpty {
                HStack(spacing: 7) {
                    ForEach(readings) { item in
                        VStack(spacing: 1) {
                            Text("\(item.value.formatted(.number.precision(.fractionLength(0...1)))) \(item.unit)")
                                .font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            Text(verbatim: item.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func readinessBlock(_ monitors: [String: Bool]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Emisyon hazırlığı").font(.subheadline.bold())
            ForEach(monitors.keys.sorted(), id: \.self) { name in
                let ready = monitors[name] == true
                HStack(spacing: 8) {
                    Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.caption).foregroundStyle(ready ? .green : .orange)
                    Text(LocalizedStringKey(name)).font(.caption)
                    Spacer()
                    Text(ready ? "Hazır" : "Hazır değil").font(.caption.weight(.medium)).foregroundStyle(ready ? .green : .orange)
                }
            }
        }
    }
}

// MARK: - Coding

/// Feature list of one module. Writable features open a sheet that reads the current value from the car,
/// sends the server-computed write, verifies the re-read, and can restore the original.
struct ModuleFeaturesView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    @State private var features: [CodingFeature] = []
    @State private var categories: [String: CodingCategory] = [:]
    @State private var page = 0
    @State private var pages = 1
    @State private var loading = false
    @State private var problem: String?
    @State private var query = ""
    @State private var editing: CodingFeature?
    @State private var identity: (part: String?, dataset: String?)?
    @State private var identifying = false

    var body: some View {
        List {
            identitySection
            if let problem { Text(problem).foregroundStyle(.orange) }
            ForEach(features.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || ($0.detail ?? "").localizedCaseInsensitiveContains(query) }) { feature in
                Button { if feature.writable { editing = feature } } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: feature.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            if let detail = feature.detail, !detail.isEmpty {
                                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                FitBadge(fit: feature.fit)
                                if let category = feature.category, let label = categories[category]?.label {
                                    Text(verbatim: label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if feature.writable {
                            Image(systemName: "slider.horizontal.3").foregroundStyle(.tint)
                        } else {
                            Text("Salt okunur").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!feature.writable)
            }
            if page + 1 < pages || loading {
                HStack {
                    Spacer()
                    if loading { ProgressView() } else { Button("Daha fazla yükle") { Task { await load(page + 1) } } }
                    Spacer()
                }
            }
        }
        .searchable(text: $query, prompt: "Özellik ara")
        .navigationTitle(module.name.replacingOccurrences(of: "_", with: " "))
        .toolbar(.visible, for: .navigationBar)
        .task {
            guard features.isEmpty else { return }
            identifying = true
            identity = await app.codingIdentity(module: module)
            identifying = false
            await load(0)
        }
        .sheet(item: $editing) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
    }

    /// Which module variant is in the car; with it the server puts matching settings first and leaves out the rest.
    @ViewBuilder private var identitySection: some View {
        Section {
            if identifying {
                HStack(spacing: 10) { ProgressView(); Text("Modül sürümü araçtan okunuyor…").font(.subheadline).foregroundStyle(.secondary) }
            } else if let part = identity?.part {
                VStack(alignment: .leading, spacing: 4) {
                    Label { Text(verbatim: part + (identity?.dataset.map { " · " + $0 } ?? "")).font(.subheadline.monospaced().weight(.semibold)) }
                        icon: { Image(systemName: "cpu").foregroundStyle(.green) }
                    Text("Aracındaki modüle uygun ayarlar en üstte. Başka modül sürümleri için yazılmış ayarlar gösterilmez.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Label {
                    Text(app.connected ? "Modül sürümü okunamadı; ayarların hepsi gösteriliyor." : "Araca bağlanınca uygulama modül sürümünü okur ve aracına uygun ayarları ayırır.")
                        .font(.caption).foregroundStyle(.secondary)
                } icon: { Image(systemName: "info.circle").foregroundStyle(.secondary) }
            }
        }
    }

    private func load(_ next: Int) async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let result = try await account.features(module: module.id, page: next, part: identity?.part, dataset: identity?.dataset)
            features.append(contentsOf: result.features)
            categories.merge(result.categories) { current, _ in current }
            page = result.page
            pages = result.pages
        } catch {
            if let client = error as? ClientError, client.isServiceState || client.endsSession { account.absorb(client) }
            problem = error.localizedDescription
        }
    }
}

/// The write flow for one feature: read current from the ECU, choose a value, write, verify, optionally restore.
struct FeatureWriteSheet: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let feature: CodingFeature
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var phase = Phase.reading
    @State private var current: [UInt8] = []
    @State private var choice = ""
    @State private var lastOperation: String?
    @State private var message: String?
    @State private var loginCode = ""
    @State private var logStart: Int?
    var theme: Palette { Palette(night: scheme == .dark) }

    enum Phase { case reading, ready, working, done, failed }

    /// The module asks for a VAG login code before writing; it comes prefilled with the known code.
    private var needsLogin: Bool { module.login != nil }
    private var loginValue: UInt32? {
        guard needsLogin else { return nil }
        let digits = loginCode.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isNumber) else { return nil }
        return UInt32(digits)
    }
    private var loginValid: Bool { !needsLogin || loginValue != nil }

    private var vin: String { app.vehicle?.vin ?? "" }
    private var options: [CodingOption] {
        if !feature.options.isEmpty { return feature.options }
        var list: [CodingOption] = []
        if let on = feature.valueOn { list.append(CodingOption(value: on, label: "Açık")) }
        if let off = feature.valueOff { list.append(CodingOption(value: off, label: "Kapalı")) }
        return list
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: feature.label).font(.title3.weight(.semibold))
                        if let detail = feature.detail, !detail.isEmpty {
                            Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
                        }
                        FitBadge(fit: feature.fit)
                    }
                    .padding(.vertical, 4)
                }
                switch phase {
                case .reading:
                    statusRow("Araçtan mevcut değer okunuyor…", spinning: true)
                case .ready:
                    Section {
                        valueCompareRow
                        if options.isEmpty {
                            Text("Bu özellik için seçenek yok.").foregroundStyle(.secondary)
                        } else if options.count <= 3 {
                            Picker("", selection: $choice) {
                                ForEach(options, id: \.value) { Text(verbatim: $0.label ?? $0.value).tag($0.value) }
                            }.pickerStyle(.segmented).labelsHidden()
                        } else {
                            Picker("Yeni", selection: $choice) {
                                ForEach(options, id: \.value) { Text(verbatim: $0.label ?? $0.value).tag($0.value) }
                            }.pickerStyle(.menu)
                        }
                    } header: { Text("Değer") }
                    if needsLogin {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "key.fill").foregroundStyle(.tint)
                                TextField("Login kodu", text: $loginCode)
                                    .keyboardType(.numberPad)
                                    .font(.body.monospacedDigit())
                                    .onChange(of: loginCode) { value in
                                        let digits = String(value.filter(\.isNumber).prefix(6))
                                        if digits != value { loginCode = digits }
                                    }
                            }
                        } header: { Text("Login kodu") } footer: {
                            Text("Modülün güvenlik erişimi bu kodla açılır. Bilinen kod hazır geldi; araç farklı bir kod istiyorsa değiştir.")
                        }
                    }
                    Section {
                        Button { Task { await write() } } label: {
                            Label("Araca yaz", systemImage: "square.and.arrow.down.on.square.fill")
                                .fontWeight(.semibold).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(choice.isEmpty || !loginValid)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Yazmadan önce yedek alınır. Yazılamazsa ya da araç reddederse değer değişmez.", systemImage: "arrow.uturn.backward")
                            if feature.fit == "unknown" || feature.fit == nil {
                                Label("Bu ayar senin modül sürümünde doğrulanmadı. Yazdıktan sonra aracı kontrol et; gerekirse geri al.", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }.font(.caption)
                    }
                case .working:
                    statusRow("Yazılıyor ve doğrulanıyor…", spinning: true)
                case .done:
                    resultRow(message ?? "Yazıldı ve doğrulandı.", icon: "checkmark.seal.fill", tint: .green)
                    if lastOperation != nil {
                        Section { Button("Eski değere geri dön") { Task { await restore() } } }
                    }
                case .failed:
                    resultRow(message ?? "İşlem başarısız.", icon: "exclamationmark.triangle.fill", tint: .orange)
                    Section {
                        Button { Task { await start() } } label: {
                            Label("Tekrar dene", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered).controlSize(.large)
                    }
                }
                if let logStart { CodingLogSection(adapter: app.adapter, from: logStart) }
            }
            .navigationTitle("Kodlama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } } }
            .task { await start() }
        }
    }

    /// A premium "now → new" comparison: the current setting on the left, the selected new one on the right, updating
    /// live as the picker changes.
    private var valueCompareRow: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Şu an").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: currentText).font(.headline)
            }
            Spacer(minLength: 12)
            Image(systemName: "arrow.right").font(.subheadline.weight(.bold)).foregroundStyle(.tertiary)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Yeni").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: newLabel).font(.headline).foregroundStyle(.tint)
            }
        }.padding(.vertical, 2)
    }

    private var newLabel: String {
        guard !choice.isEmpty else { return "—" }
        return options.first(where: { $0.value == choice })?.label ?? choice
    }

    private func statusRow(_ text: LocalizedStringKey, spinning: Bool) -> some View {
        Section {
            HStack(spacing: 12) {
                if spinning { ProgressView() }
                Text(text).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 10)
        }
    }

    private func resultRow(_ text: String, icon: String, tint: Color) -> some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 46)).foregroundStyle(tint)
                Text(verbatim: text).multilineTextAlignment(.center).font(.callout)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        }
    }

    /// The current setting in plain words (the matching option's label), never the raw data block — the hex stays in
    /// the coding log for anyone who wants it.
    private var currentText: String {
        guard !current.isEmpty else { return "—" }
        // Only an on/off toggle can be mapped from the data block the app holds; a multi-value enum can't be (the
        // byte index lives on the server), so show "—" rather than a label that contradicts the options.
        guard feature.options.isEmpty, let on = feature.isOn(in: current) else { return "—" }
        let value = on ? feature.valueOn : feature.valueOff
        return options.first(where: { $0.value == value })?.label ?? (on ? "Açık" : "Kapalı")
    }

    private func start() async {
        if logStart == nil { logStart = app.adapter.log.count }
        phase = .reading
        message = nil
        if loginCode.isEmpty, let known = module.login { loginCode = known }
        if case .blocked(let reason) = app.codingReadiness() { fail(reason); return }
        guard let did = feature.did, let read = feature.readCommand else { fail("Bu özellik için okuma tanımı yok."); return }
        guard !vin.isEmpty else { fail("Önce araçtan VIN oku (Ayarlar → Araç Profili)."); return }
        do {
            current = try await app.codingRead(module: module, read: read, did: did)
            if choice.isEmpty {
                // Default to a value that is actually one of the offered options, so the picker shows a real
                // selection and the server never rejects it. Only an on/off toggle can be seeded from the reading.
                let toggle = feature.options.isEmpty ? (feature.isOn(in: current) == true ? feature.valueOff : feature.valueOn) : nil
                choice = toggle ?? options.first?.value ?? ""
            }
            phase = .ready
        } catch { fail(error.localizedDescription) }
    }

    private func write() async {
        guard case .ok(let c) = app.codingReadiness() else { if case .blocked(let r) = app.codingReadiness() { fail(r) }; return }
        guard let did = feature.did else { fail("Tanım eksik."); return }
        phase = .working
        do {
            let id = await app.codingIdentity(module: module)
            let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                      part: id?.part, dataset: id?.dataset)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did, login: loginValue)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            lastOperation = plan.operation
            current = observed
            if state == "verified" { phase = .done; message = "Yazıldı ve doğrulandı." }
            else { phase = .failed; message = "Yazma doğrulanamadı (durum: \(state)). Değer beklenen gibi değil." }
        } catch { fail(error.localizedDescription) }
    }

    private func restore() async {
        guard case .ok(let c) = app.codingReadiness(), let operation = lastOperation, let did = feature.did else { return }
        phase = .working
        do {
            let plan = try await account.prepareRestore(operation: operation, current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did, login: loginValue)
            _ = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            current = observed
            lastOperation = nil
            phase = .done
            message = "Eski değere dönüldü."
        } catch { fail(error.localizedDescription) }
    }

    private func fail(_ text: String?) {
        phase = .failed
        message = text
    }
}

/// What the app and the module said during this coding sheet (every command, reply and refusal), shareable,
/// so a failing feature can be diagnosed.
private struct CodingLogSection: View {
    @ObservedObject var adapter: Adapter
    let from: Int

    private var lines: [String] { from < adapter.log.count ? Array(adapter.log[from...]) : [] }

    var body: some View {
        if !lines.isEmpty {
            Section {
                Text(verbatim: lines.suffix(120).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                HStack {
                    Text("Kodlama günlüğü")
                    Spacer()
                    ShareLink(item: lines.joined(separator: "\n")) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(Text("Paylaş"))
                }
            }
        }
    }
}

/// How a coding feature fits the module in the car (server-side, from its part number and dataset).
struct FitBadge: View {
    let fit: String?
    var body: some View {
        switch fit ?? "" {
        case "match": badge("Aracına uygun", .green)
        case "verified": badge("Doğrulanmış", .blue)
        case "other": badge("Başka modül sürümü", .secondary)
        default: badge("Doğrulanmamış", .orange)
        }
    }

    private func badge(_ text: LocalizedStringKey, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
