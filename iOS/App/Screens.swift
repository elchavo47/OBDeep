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
                        IconTile(symbol: "dot.radiowaves.right", color: theme.accent, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: choice.name).font(.subheadline.weight(.semibold)).lineLimit(1)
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
                        Spacer()
                        Text(verbatim: item.category).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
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

// MARK: - Coding

struct CodingScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @State private var online: Bool?
    @State private var modules: [CodingModule] = []
    @State private var loading = false
    @State private var problem: String?
    var theme: Palette { Palette(night: scheme == .dark) }

    init(app: Session) {
        self.app = app
        self.account = app.codingAccount
    }

    private var generation: String? { app.vehicle?.catalogID }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Kodlama").font(.largeTitle.bold()).tracking(-1)
            hero
            checklist
            AccountPanel(account: account)
            if account.signedIn, account.premium, generation != nil { moduleList }
        }
        .task { await check(); account.load(); if account.signedIn { await account.refreshAccount() } }
        .task(id: "\(generation ?? "")|\(account.signedIn)|\(account.premium)") { await loadModules() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "cpu")
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 58, height: 58)
                    .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kodlama kataloğu").font(.title3.bold())
                    Text("Aracına ait modülleri ve özellikleri görüntüle. Uygulama ECU’ya yazmaz.")
                        .font(.subheadline).opacity(0.85)
                }
            }
            HStack(spacing: 8) {
                chip(symbol: "car.side.fill", text: app.vehicle.map { Text(verbatim: $0.catalogName ?? $0.title) } ?? Text("Araç seçilmedi"), dot: nil)
                chip(symbol: "server.rack", text: online == true ? Text("Sunucu çevrimiçi") : (online == false ? Text("Sunucuya ulaşılamadı") : Text("Denetleniyor")),
                     dot: online == true ? theme.green : (online == false ? theme.amber : theme.muted))
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.hero, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func chip(symbol: String, text: Text, dot: Color?) -> some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Image(systemName: symbol).font(.caption.weight(.semibold))
            text.font(.caption.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.white.opacity(0.16), in: Capsule())
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Hazırlık", symbol: "checklist", color: theme.accent)
            requirement("Araç profili ve kasa seçildi", done: generation != nil)
            requirement("Sunucuya internet üzerinden ulaşıldı", done: online == true)
            requirement("Hesaba giriş yapıldı", done: account.signedIn)
            requirement("Premium üyelik aktif", done: account.premium)
            if app.vehicle != nil && generation == nil {
                Text("Ayarlar → Araç Profili’nden aracını düzenleyip kasasını seç.").font(.caption).foregroundStyle(theme.muted)
            }
        }.panel()
    }

    private var moduleList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Modüller", symbol: "square.stack.3d.up.fill", color: theme.violet)
                Spacer()
                if loading { ProgressView() }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(theme.amber) }
            if !loading && modules.isEmpty && problem == nil {
                Text("Bu kasa için kodlama verisi yok.").font(.subheadline).foregroundStyle(theme.muted)
            }
            ForEach(modules) { module in
                NavigationLink {
                    ModuleFeaturesView(app: app, account: account, module: module)
                } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "cpu", color: theme.violet, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: module.name.replacingOccurrences(of: "_", with: " ")).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(verbatim: "\(module.features) · " + module.categories.values.map(\.label).sorted().prefix(3).joined(separator: ", "))
                                .font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }
                    .padding(10)
                    .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.panel()
    }

    private func requirement(_ title: LocalizedStringKey, done: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .font(.body.weight(.semibold))
                .foregroundStyle(done ? theme.green : theme.muted)
            Text(title).font(.subheadline)
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? Text("Tamam") : Text("Eksik"))
    }

    private func check() async {
        let healthy = (try? await CodingAPI().health()) ?? false
        if !Task.isCancelled { online = healthy }
    }

    private func loadModules() async {
        guard account.signedIn, account.premium, let generation else { modules = []; return }
        loading = true
        problem = nil
        defer { loading = false }
        do { modules = try await account.modules(generation: generation) }
        catch { if !Task.isCancelled { problem = error.localizedDescription; modules = [] } }
    }
}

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

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.orange) }
            ForEach(features.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || ($0.detail ?? "").localizedCaseInsensitiveContains(query) }) { feature in
                Button { if feature.writable { editing = feature } } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: feature.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            if let detail = feature.detail, !detail.isEmpty {
                                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                            }
                            if let category = feature.category, let label = categories[category]?.label {
                                Text(verbatim: label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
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
        .task { if features.isEmpty { await load(0) } }
        .sheet(item: $editing) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
    }

    private func load(_ next: Int) async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let result = try await account.features(module: module.id, page: next)
            features.append(contentsOf: result.features)
            categories.merge(result.categories) { current, _ in current }
            page = result.page
            pages = result.pages
        } catch { problem = error.localizedDescription }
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
    var theme: Palette { Palette(night: scheme == .dark) }

    enum Phase { case reading, ready, working, done, failed }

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
                    Text(verbatim: feature.label).font(.headline)
                    if let detail = feature.detail, !detail.isEmpty { Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary) }
                }
                switch phase {
                case .reading:
                    Section { HStack { ProgressView(); Text("Araçtan mevcut değer okunuyor…").foregroundStyle(.secondary) } }
                case .ready:
                    Section("Mevcut değer") {
                        Text(verbatim: currentText)
                    }
                    Section("Yeni değer") {
                        if options.isEmpty {
                            Text("Bu özellik için seçenek yok.").foregroundStyle(.secondary)
                        } else {
                            Picker("Değer", selection: $choice) {
                                ForEach(options, id: \.value) { option in
                                    Text(verbatim: option.label ?? option.value).tag(option.value)
                                }
                            }.pickerStyle(.inline).labelsHidden()
                        }
                    }
                    Section {
                        Button("Araca yaz") { Task { await write() } }
                            .disabled(choice.isEmpty)
                        Text("Yazmadan önce yedek alınır. Yazılamazsa ya da araç reddederse değer değişmez.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .working:
                    Section { HStack { ProgressView(); Text("Yazılıyor ve doğrulanıyor…").foregroundStyle(.secondary) } }
                case .done:
                    Section { Label(message ?? "Yazıldı ve doğrulandı.", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                    if lastOperation != nil {
                        Section { Button("Eski değere geri dön") { Task { await restore() } } }
                    }
                case .failed:
                    Section { Label(message ?? "İşlem başarısız.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Section { Button("Tekrar dene") { Task { await start() } } }
                }
            }
            .navigationTitle("Kodlama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } } }
            .task { await start() }
        }
    }

    private var currentText: String {
        guard !current.isEmpty else { return "—" }
        let hex = UDS.hex(current)
        if let on = feature.isOn(in: current) { return (on ? "Açık" : "Kapalı") + " (\(hex))" }
        return hex
    }

    private func start() async {
        phase = .reading
        message = nil
        if case .blocked(let reason) = app.codingReadiness() { fail(reason); return }
        guard let did = feature.did, let read = feature.readCommand else { fail("Bu özellik için okuma tanımı yok."); return }
        guard !vin.isEmpty else { fail("Önce araçtan VIN oku (Ayarlar → Araç Profili)."); return }
        do {
            current = try await app.codingRead(module: module, read: read, did: did)
            if choice.isEmpty { choice = feature.isOn(in: current) == true ? (feature.valueOff ?? options.first?.value ?? "") : (feature.valueOn ?? options.last?.value ?? "") }
            phase = .ready
        } catch { fail(error.localizedDescription) }
    }

    private func write() async {
        guard case .ok(let c) = app.codingReadiness() else { if case .blocked(let r) = app.codingReadiness() { fail(r) }; return }
        guard let did = feature.did else { fail("Tanım eksik."); return }
        phase = .working
        do {
            let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did)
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
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did)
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

private struct AccountPanel: View {
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Hesap", symbol: "person.badge.key.fill", color: theme.violet)
            if account.signedIn {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: account.name.isEmpty ? "—" : account.name).font(.subheadline.weight(.semibold))
                        if let until = account.premiumUntil, account.premium {
                            Text("Premium bitişi: \(until.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(theme.muted)
                        } else {
                            Text("Premium üyelik yok").font(.caption).foregroundStyle(theme.amber)
                        }
                    }
                    Spacer()
                    Button("Çıkış yap", role: .destructive) { Task { await account.logout() } }.buttonStyle(.bordered)
                }
            } else {
                FieldBox { TextField("Kullanıcı adı", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username) }
                FieldBox { SecureField("Parola", text: $password).textContentType(.password) }
                Button {
                    let submitted = password
                    password = ""
                    Task { await account.login(name: name, password: submitted) }
                } label: {
                    HStack {
                        if account.busy { ProgressView().tint(.white) }
                        Text("Giriş yap").font(.subheadline.weight(.semibold))
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }.buttonStyle(.borderedProminent).disabled(name.isEmpty || password.isEmpty || account.busy)
            }
            if let error = account.error { Text(error).font(.caption).foregroundStyle(theme.amber) }
        }.panel()
    }
}
