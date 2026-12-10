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
            preferences
        }
        .sheet(item: $editor) { vehicle in VehicleEditor(vehicle: vehicle, app: app, save: app.saveVehicle) }
        .confirmationDialog("Araç ve tarama geçmişi silinsin mi?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible, presenting: pendingDelete) { vehicle in
            Button("Aracı sil", role: .destructive) { app.deleteVehicle(vehicle); pendingDelete = nil }
        }
    }

    // MARK: Account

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

    // MARK: Vehicle profiles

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
                            BrandBadge(make: vehicle.brand, size: 40)
                                .overlay(alignment: .topTrailing) {
                                    if vehicle.favorite {
                                        Image(systemName: "star.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                            .padding(3).background(theme.amber, in: Circle()).offset(x: 5, y: -5)
                                    }
                                }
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

    // MARK: Preferences — tidy category rows that open focused sub-screens

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Tercihler", symbol: "slider.horizontal.3", color: theme.accent)
            VStack(spacing: 0) {
                NavigationLink { connectionSettings } label: {
                    categoryRow("Bağlantı", "Adaptör, otomatik bağlanma", "link", theme.cyan)
                }.buttonStyle(.plain)
                rowDivider
                NavigationLink { appearanceSettings } label: {
                    categoryRow("Görünüm", "Tema · Dil · Animasyon", "circle.lefthalf.filled", theme.violet)
                }.buttonStyle(.plain)
                rowDivider
                NavigationLink { unitsSettings } label: {
                    categoryRow("Ölçü birimleri", unitsSubtitle, "ruler", theme.amber)
                }.buttonStyle(.plain)
                rowDivider
                NavigationLink { dataSettings } label: {
                    categoryRow("Veri ve gizlilik", "Yerel veriler, tarama geçmişi", "lock.shield", theme.green)
                }.buttonStyle(.plain)
                rowDivider
                NavigationLink { CodingBackupsView(app: app, account: account) } label: {
                    categoryRow("Yedekler", "Kod ve tam modül yedekleri", "arrow.uturn.backward.square", theme.cyan)
                }.buttonStyle(.plain)
                rowDivider
                NavigationLink { appSettings } label: {
                    categoryRow("Uygulama", "OBDeep \(appVersion)", "info.circle", theme.muted)
                }.buttonStyle(.plain)
            }
        }.panel()
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var unitsSubtitle: String {
        let p = app.garage.preferences
        return "\(p.speed) · \(p.temperature) · \(p.pressure)"
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 47)
    }

    private func categoryRow(_ title: LocalizedStringKey, _ subtitle: String, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 13) {
            IconTile(symbol: symbol, color: color, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body)
                Text(verbatim: subtitle).font(.caption).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    // MARK: Sub-screens

    private var connectionSettings: some View {
        SettingsPage(title: "Bağlantı") {
            VStack(alignment: .leading, spacing: 12) {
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
        }
    }

    private var appearanceSettings: some View {
        SettingsPage(title: "Görünüm") {
            appearanceCard("Tema", symbol: "circle.lefthalf.filled", color: theme.violet) {
                HStack(spacing: 10) {
                    themeTile("Gündüz", symbol: "sun.max.fill", tag: "light", colors: [Color(red: 1, green: 0.8, blue: 0.3), Color(red: 1, green: 0.55, blue: 0.2)])
                    themeTile("Gece", symbol: "moon.stars.fill", tag: "dark", colors: [Color(red: 0.2, green: 0.25, blue: 0.55), Color(red: 0.08, green: 0.1, blue: 0.25)])
                    themeTile("Sistem", symbol: "iphone", tag: "system", colors: [theme.accent, theme.violet])
                }
            }
            appearanceCard("Dil", symbol: "globe", color: theme.accent) {
                HStack(spacing: 10) {
                    languageTile("Türkçe", code: "TR", tag: "tr")
                    languageTile("English", code: "EN", tag: "en")
                }
            }
            appearanceCard("Kadran ibresi", symbol: "gauge.with.needle.fill", color: theme.red) {
                HStack(spacing: 14) {
                    Dial(title: "", unit: "km/h", value: 120, maximum: 280, step: 10, redline: nil, tint: theme.accent, animate: false)
                        .frame(width: 110, height: 118)
                        .environment(\.dialNeedle, NeedleStyle(rawValue: app.garage.preferences.needle ?? "") ?? .red)
                        .allowsHitTesting(false)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 10) {
                        ForEach(NeedleStyle.allCases) { style in needleSwatch(style) }
                    }
                }
            }
            appearanceCard("Hareket ve dokunuş", symbol: "hand.tap.fill", color: theme.green) {
                switchRow("Animasyonlar", detail: "Kadranlar ve geçişler hareketli", symbol: "sparkles", isOn: $app.garage.preferences.animations)
                switchRow("Dokunsal geri bildirim", detail: "Dokununca hafif titreşim", symbol: "iphone.radiowaves.left.and.right", isOn: $app.garage.preferences.haptics)
            }
        }
    }

    private func appearanceCard<Content: View>(_ title: LocalizedStringKey, symbol: String, color: Color, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, color: color, size: 32)
                Text(title).font(.headline)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftedCard(radius: 22)
    }

    private func themeTile(_ title: LocalizedStringKey, symbol: String, tag: String, colors: [Color]) -> some View {
        let selected = app.garage.preferences.theme == tag
        return Button { app.feedback(); withAnimation(.easeOut(duration: 0.2)) { app.garage.preferences.theme = tag } } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 64)
                    .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(selected ? theme.text : theme.muted)
            }
            .padding(6)
            .background(selected ? theme.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(selected ? theme.accent : theme.border.opacity(0.6), lineWidth: selected ? 2 : 0.75))
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func languageTile(_ title: String, code: String, tag: String) -> some View {
        let selected = (app.garage.preferences.language ?? "tr") == tag
        return Button { app.feedback(); app.garage.preferences.language = tag } label: {
            HStack(spacing: 10) {
                Text(verbatim: code).font(.caption.weight(.heavy)).foregroundStyle(selected ? .white : theme.muted)
                    .frame(width: 34, height: 34)
                    .background {
                        if selected {
                            Circle().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .topLeading, endPoint: .bottomTrailing))
                        } else {
                            Circle().fill(theme.raised)
                        }
                    }
                Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent) }
            }
            .padding(10)
            .background(selected ? theme.accent.opacity(0.1) : theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(selected ? theme.accent : .clear, lineWidth: 1.5))
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func needleSwatch(_ style: NeedleStyle) -> some View {
        let selected = (NeedleStyle(rawValue: app.garage.preferences.needle ?? "") ?? .red) == style
        return Button {
            app.feedback()
            withAnimation(.easeOut(duration: 0.15)) { app.garage.preferences.needle = style == .red ? nil : style.rawValue }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle().fill(style.color(theme)).frame(width: 30, height: 30)
                    if selected { Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(style == .classic ? theme.panel : .white) }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? style.color(theme) : .clear, lineWidth: 2))
                Text(style.title).font(.caption2.weight(.semibold)).foregroundStyle(selected ? theme.text : theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func switchRow(_ title: LocalizedStringKey, detail: LocalizedStringKey, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(theme.accent)
                    .frame(width: 34, height: 34).background(theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(theme.muted)
                }
            }
        }
        .tint(theme.accent)
        .padding(12)
        .background(theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var unitsSettings: some View {
        SettingsPage(title: "Ölçü birimleri") {
            VStack(alignment: .leading, spacing: 12) {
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
        }
    }

    private var dataSettings: some View {
        SettingsPage(title: "Veri ve gizlilik") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Araç profilleri ve DTC geçmişi yalnızca cihazda saklanır.").font(.subheadline).foregroundStyle(theme.muted)
                Menu {
                    Button("Aktif profilin tarama geçmişini sil", role: .destructive) { app.clearHistory() }
                } label: { ChevronRow(title: "Tarama geçmişini yönet") }
            }.panel()
        }
    }

    private var appSettings: some View {
        SettingsPage(title: "Uygulama") {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: "OBDeep \(appVersion)").font(.subheadline).foregroundStyle(theme.muted)
                NavigationLink {
                    SettingsPage(title: "Gizlilik") {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("OBDeep, araç profillerini, seçtiğin ayarları ve DTC tarama geçmişini yalnızca cihazda saklar.")
                            Text("VIN, araçtan okumayı seçersen cihazda saklanır; araç cihazda tanınır. Kodlama yaparken VIN, yedeğin aynı araca geri yüklenmesi için şifreli olarak sunucuya gönderilir.")
                            Text("Sunucu hesabı isteğe bağlıdır ve oturum belirteçleri Keychain’de saklanır.")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: { ChevronRow(title: "Gizlilik") }.buttonStyle(.plain)
                Divider()
                Button("Ayarları sıfırla", role: .destructive) { reset = true }
            }.panel()
        }
        .confirmationDialog("Ayarlar sıfırlansın mı?", isPresented: $reset, titleVisibility: .visible) {
            Button("Ayarları sıfırla", role: .destructive) { app.resetPreferences() }
        } message: { Text("Araç profilleri ve tarama geçmişi saklanır.") }
    }
}

/// A focused settings sub-screen: the app's panel look, scrolled, with a navigation title.
private struct SettingsPage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
