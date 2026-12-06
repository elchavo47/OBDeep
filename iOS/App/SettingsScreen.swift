import SwiftUI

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
    @ObservedObject var account: CodingAccount
    @Binding var pairing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var editor: Vehicle? = nil
    @State private var pendingDelete: Vehicle? = nil
    @State private var filter = ""
    @State private var reset = false
    var theme: Palette { Palette(night: scheme == .dark) }

    init(app: Session, pairing: Binding<Bool>) {
        self.app = app
        self._pairing = pairing
        self.account = app.codingAccount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ayarlar").font(.largeTitle.bold()).tracking(-1)
            accountSection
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

    @ViewBuilder private var accountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Hesap", symbol: "person.crop.circle", color: theme.accent)
            if account.signedIn {
                AccountCard(account: account)
                if !account.premium { LockedCard(support: account.support) }
            } else {
                AuthCard(account: account)
            }
        }
        .task { account.load(); await account.sync(force: true) }
        .onChange(of: phase) { if $0 == .active { Task { await account.sync(force: true) } } }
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
