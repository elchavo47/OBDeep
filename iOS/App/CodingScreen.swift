import SwiftUI

/// Coding tab. Server state (maintenance, coding switch, account rules) is re-checked when the tab opens, when the app
/// returns to the foreground and on a timer while the tab is visible, so panel changes apply without a restart.
/// Technical status (server online, readiness checks) is never shown; only what the user can act on.
struct CodingScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var modules: [CodingModule] = []
    @State private var loadedKey: String?
    @State private var loading = false
    @State private var problem: String?
    @State private var query = ""
    @State private var hits: [CodingSearchHit] = []
    @State private var openHit: CodingSearchHit?
    @State private var searching = false
    private var theme: Palette { Palette(night: scheme == .dark) }

    init(app: Session) {
        self.app = app
        self.account = app.codingAccount
    }

    private var generation: String? { app.vehicle?.catalogID }
    /// Everything the module list depends on; a change reloads it (maintenance ending, premium granted, …).
    private var loadKey: String {
        "\(generation ?? "")|\(account.signedIn)|\(account.premium)|\(account.service == .ready)"
    }
    private var screenState: String {
        switch account.service {
        case .maintenance: return "maintenance"
        case .codingOff: return "paused"
        default: return account.signedIn ? "in" : "out"
        }
    }
    /// Slower while everything is fine, faster while we wait for maintenance or a connection to come back.
    private var pollInterval: UInt64 {
        switch account.service {
        case .ready: return 45
        case .unknown: return 20
        default: return 12
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Kodlama").font(.largeTitle.bold()).tracking(-1)
            content
        }
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.88), value: screenState)
        .task {
            account.load()
            await account.sync(force: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pollInterval * 1_000_000_000)
                if Task.isCancelled { break }
                await account.sync()
            }
        }
        .onChange(of: phase) { phase in
            if phase == .active { Task { await account.sync(force: true) } }
        }
        .task(id: loadKey) { await loadModules() }
        .task(id: query) { await runSearch() }
        .sheet(item: $openHit) { hit in
            FeatureWriteSheet(app: app, account: account, module: hit.module, feature: hit.feature)
        }
    }

    @ViewBuilder private var content: some View {
        switch account.service {
        case .maintenance(let note):
            ServiceNoticeCard(kind: .maintenance, note: note) { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        case .codingOff:
            ServiceNoticeCard(kind: .paused, note: "") { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        default:
            VStack(alignment: .leading, spacing: 16) {
                hero
                if account.service == .offline { offlineNote }
                if account.signedIn {
                    AccountCard(account: account)
                    if !account.premium {
                        LockedCard(support: account.support)
                    } else if generation == nil {
                        vehicleNeeded
                    } else {
                        moduleSection
                    }
                } else {
                    AuthCard(account: account)
                }
            }
            .transition(.opacity)
        }
    }

    // MARK: hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "cpu")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gizli özellikler").font(.title3.bold())
                    Text("Aracına özel özellikleri keşfet, güvenle aç ya da kapat.")
                        .font(.subheadline).opacity(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                chip(symbol: "car.side.fill", text: app.vehicle.map { Text(verbatim: $0.catalogName ?? $0.title) } ?? Text("Araç seçilmedi"))
                if !modules.isEmpty {
                    chip(symbol: "square.stack.3d.up.fill", text: Text("\(modules.count) modül"))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: modules.count)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.hero, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Circle().fill(.white.opacity(0.07)).frame(width: 140, height: 140).offset(x: 40, y: -50).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func chip(symbol: String, text: Text) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            text.font(.caption.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(.white.opacity(0.17), in: Capsule())
    }

    private var offlineNote: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.body.weight(.semibold)).foregroundStyle(theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("İnternet bağlantısı yok").font(.subheadline.weight(.semibold))
                Text("Bağlantı gelince liste kendiliğinden yenilenir.").font(.caption).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 8)
            Button { Task { await account.sync(force: true) } } label: {
                Image(systemName: "arrow.clockwise").font(.subheadline.weight(.bold))
                    .frame(width: 34, height: 34).background(theme.raised, in: Circle())
            }.buttonStyle(.plain).accessibilityLabel(Text("Tekrar dene"))
        }
        .panel(14)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var vehicleNeeded: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: "car.side.fill", color: theme.accent, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text("Aracını seç").font(.headline)
                Text("Ayarlar → Araç Profili’nden aracını düzenleyip kasasını seç.").font(.subheadline).foregroundStyle(theme.muted)
            }
        }.panel()
    }

    // MARK: modules

    private var visibleModules: [CodingModule] {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return modules }
        return modules.filter {
            $0.name.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(term)
                || $0.categories.values.contains { $0.label.localizedCaseInsensitiveContains(term) }
        }
    }

    private var moduleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Modüller", symbol: "square.stack.3d.up.fill", color: theme.violet)
                Spacer()
                if loading && !modules.isEmpty { ProgressView().controlSize(.small) }
            }
            if !modules.isEmpty {
                FieldBox {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
                        TextField("Modül veya özellik ara", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                        if searching { ProgressView().controlSize(.small) }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.muted) }
                                .buttonStyle(.plain).accessibilityLabel(Text("Temizle"))
                        }
                    }
                }
            }
            if let problem {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.amber)
                    Text(problem).font(.subheadline)
                    Spacer(minLength: 0)
                    Button("Tekrar dene") { Task { await loadModules(force: true) } }.font(.subheadline.weight(.semibold))
                }
                .padding(12)
                .background(theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if loading && modules.isEmpty {
                ForEach(0..<4, id: \.self) { _ in placeholderRow }
            } else if modules.isEmpty && problem == nil && loadedKey != nil {
                Text("Bu kasa için kodlama verisi yok.").font(.subheadline).foregroundStyle(theme.muted)
            } else if !modules.isEmpty && visibleModules.isEmpty && hits.isEmpty && !searching {
                Text("Aramana uyan modül yok.").font(.subheadline).foregroundStyle(theme.muted)
            }
            ForEach(visibleModules) { module in
                NavigationLink {
                    ModuleFeaturesView(app: app, account: account, module: module)
                } label: { moduleRow(module) }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
            featureResults
        }
        .panel()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: modules)
    }

    /// Feature matches from the whole generation, shown below the modules while searching. Tap opens the write sheet.
    @ViewBuilder private var featureResults: some View {
        let term = query.trimmingCharacters(in: .whitespaces)
        if term.count >= 2 {
            Divider().overlay(theme.muted.opacity(0.25)).padding(.vertical, 2)
            HStack {
                SectionHeader(title: "Özellikler", symbol: "slider.horizontal.3", color: theme.accent)
                Spacer()
                if !hits.isEmpty { Text("\(hits.count)").font(.caption.weight(.semibold)).foregroundStyle(theme.muted) }
            }
            if searching && hits.isEmpty {
                ForEach(0..<3, id: \.self) { _ in placeholderRow }
            } else if hits.isEmpty {
                Text("Aramana uyan özellik yok.").font(.subheadline).foregroundStyle(theme.muted)
            }
            ForEach(hits) { hit in
                Button { openHit = hit } label: { featureHitRow(hit) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func featureHitRow(_ hit: CodingSearchHit) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: "slider.horizontal.3", color: theme.accent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: hit.feature.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(verbatim: hit.module.name.replacingOccurrences(of: "_", with: " "))
                    .font(.caption.weight(.medium)).foregroundStyle(theme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            FitBadge(fit: hit.feature.fit)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
        }
        .padding(11)
        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2, let generation, account.signedIn, account.premium, account.service == .ready else {
            hits = []; searching = false; return
        }
        try? await Task.sleep(nanoseconds: 350_000_000) // debounce: wait for typing to settle
        if Task.isCancelled { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await account.searchFeatures(generation: generation, query: term)
            if !Task.isCancelled { hits = found }
        } catch {
            if let client = error as? ClientError, client.isServiceState || client.endsSession { account.absorb(client) }
            // Other errors stay silent — module-name filtering above still works.
        }
    }

    private func moduleRow(_ module: CodingModule) -> some View {
        HStack(spacing: 12) {
            IconTile(symbol: module.writable ? "cpu" : "lock.fill", color: module.writable ? theme.violet : theme.muted, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: module.name.replacingOccurrences(of: "_", with: " "))
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(module.features) özellik").font(.caption.weight(.medium)).foregroundStyle(theme.accent)
                    let labels = module.categories.values.map(\.label).sorted().prefix(2).joined(separator: ", ")
                    if !labels.isEmpty {
                        Text(verbatim: "· " + labels).font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 6)
            if !module.writable {
                Text("Salt okunur").font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(theme.raised, in: Capsule())
            }
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
        }
        .padding(11)
        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }

    private var placeholderRow: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.raised).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(theme.raised).frame(width: 150, height: 11)
                RoundedRectangle(cornerRadius: 4).fill(theme.raised).frame(width: 90, height: 9)
            }
            Spacer()
        }
        .padding(11)
        .background(theme.raised.opacity(0.3), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }

    private func loadModules(force: Bool = false) async {
        guard account.signedIn, account.premium, account.service == .ready, let generation else {
            if !account.signedIn || !account.premium || generation == nil { modules = []; loadedKey = nil }
            return
        }
        let key = loadKey
        if !force, loadedKey == key, !modules.isEmpty { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let list = try await account.modules(generation: generation)
            guard !Task.isCancelled else { return }
            if list != modules { modules = list }
            loadedKey = key
        } catch {
            guard !Task.isCancelled else { return }
            // Maintenance, a paused service or a lost session switch the whole screen instead of an inline error.
            if let client = error as? ClientError, client.isServiceState || client.endsSession {
                account.absorb(client)
                return
            }
            problem = error.localizedDescription
        }
    }
}

// MARK: - Maintenance / paused

/// Shown instead of the coding screen while the server is in maintenance (with the panel's note) or coding is paused.
struct ServiceNoticeCard: View {
    enum Kind { case maintenance, paused }
    let kind: Kind
    let note: String
    let retry: () async -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var checking = false

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        let tint = kind == .maintenance ? theme.amber : theme.accent
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(tint.opacity(0.12)).frame(width: 132, height: 132)
                    .scaleEffect(pulse ? 1.08 : 0.92).opacity(pulse ? 0.55 : 1)
                Circle().fill(tint.opacity(0.18)).frame(width: 96, height: 96)
                Image(systemName: kind == .maintenance ? "wrench.and.screwdriver.fill" : "pause.circle.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .top, endPoint: .bottom))
                    .rotationEffect(.degrees(pulse && kind == .maintenance ? -8 : 0))
            }
            .padding(.top, 8)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım çalışması" : "Kodlama kısa bir süre kapalı"))
                    .font(.title2.bold()).multilineTextAlignment(.center)
                if kind == .maintenance, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.body).foregroundStyle(theme.text).multilineTextAlignment(.center)
                        .padding(14).frame(maxWidth: .infinity)
                        .background(theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    Text(LocalizedStringKey(kind == .maintenance ? "Hizmeti iyileştirmek için kısa bir bakım yapıyoruz." : "Kodlama geçici olarak durduruldu. Canlı veri ve arıza kodları çalışmaya devam ediyor."))
                        .font(.body).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                }
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım bittiğinde bu ekran kendiliğinden kapanır. Canlı veri ve arıza kodları çalışmaya devam eder." : "Tekrar açıldığında bu ekran kendiliğinden kapanır."))
                    .font(.footnote).foregroundStyle(theme.muted).multilineTextAlignment(.center)
            }

            Button {
                guard !checking else { return }
                checking = true
                Task { await retry(); checking = false }
            } label: {
                HStack(spacing: 8) {
                    if checking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                    Text("Şimdi kontrol et")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 18).padding(.vertical, 11)
                .background(theme.raised, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(checking)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .panel(22)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

// MARK: - Account

/// Signed-in account: name, membership and the device allowance the server reports.
struct AccountCard: View {
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDevices = false
    @State private var confirmLogout = false
    @State private var appeared = false

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                avatar(theme)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: account.name.isEmpty ? "—" : account.name)
                        .font(.headline).lineLimit(1)
                    badge(theme)
                }
                Spacer(minLength: 8)
                Menu {
                    Button(role: .destructive) { confirmLogout = true } label: {
                        Label("Çıkış yap", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.bold)).foregroundStyle(theme.muted)
                        .frame(width: 36, height: 36).background(theme.raised, in: Circle())
                }
                .accessibilityLabel(Text("Hesap seçenekleri"))
            }

            HStack(spacing: 10) {
                membershipStat(theme)
                devicesStat(theme)
            }

            if showDevices, !account.devices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(account.devices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone").foregroundStyle(device.current ? theme.accent : theme.muted)
                            Text(verbatim: device.name.isEmpty ? "—" : device.name).font(.subheadline).lineLimit(1)
                            Spacer()
                            if device.current {
                                Text("Bu cihaz").font(.caption2.weight(.semibold)).foregroundStyle(theme.accent)
                                    .padding(.horizontal, 8).padding(.vertical, 3).background(theme.accent.opacity(0.12), in: Capsule())
                            } else {
                                Text(Date(timeIntervalSince1970: TimeInterval(device.last_seen)), style: .date)
                                    .font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .panel()
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 8)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.85)) { appeared = true } }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86), value: showDevices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.devices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.premiumUntil)
        .confirmationDialog(Text("Çıkış yapılsın mı?"), isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Çıkış yap", role: .destructive) { Task { await account.logout() } }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    private var initials: String {
        let letters = account.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2).compactMap(\.first)
        let text = String(letters.isEmpty ? Array(account.name.prefix(1)) : letters).uppercased()
        return text.isEmpty ? "?" : text
    }

    private func avatar(_ theme: Palette) -> some View {
        Text(verbatim: initials)
            .font(.system(size: 19, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 52, height: 52)
            .background(theme.hero, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if account.premium {
                    Image(systemName: "crown.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(theme.amber, in: Circle())
                        .overlay(Circle().strokeBorder(theme.panel, lineWidth: 2))
                        .offset(x: 5, y: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .accessibilityHidden(true)
    }

    private func badge(_ theme: Palette) -> some View {
        let tint = account.premium ? theme.amber : theme.muted
        return HStack(spacing: 4) {
            Image(systemName: account.premium ? "crown.fill" : "person.fill").font(.system(size: 9, weight: .bold))
            Text(LocalizedStringKey(account.premium ? "Premium üye" : "Standart üye")).font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(tint.opacity(0.13), in: Capsule())
    }

    private var daysLeft: Int? {
        guard let until = account.premiumUntil, account.premium else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                      to: Calendar.current.startOfDay(for: until)).day ?? 0)
    }

    /// A far-future expiry is the server's way of saying the membership never ends — show it as unlimited, not a date.
    private var unlimited: Bool {
        guard let until = account.premiumUntil else { return false }
        return until.timeIntervalSinceNow > 50 * 365.25 * 86400
    }

    private func membershipStat(_ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Üyelik", systemImage: "calendar").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
            if unlimited {
                Text("Sınırsız").font(.subheadline.weight(.semibold))
                Text("Süresiz üyelik").font(.caption).foregroundStyle(theme.muted)
            } else if let until = account.premiumUntil, account.premium {
                Text(until, format: .dateTime.day().month(.abbreviated).year()).font(.subheadline.weight(.semibold))
                if let daysLeft {
                    Text("\(daysLeft) gün kaldı").font(.caption).foregroundStyle(daysLeft <= 7 ? theme.amber : theme.muted)
                        .contentTransition(.numericText())
                }
            } else {
                Text("Premium yok").font(.subheadline.weight(.semibold))
                Text("Kodlama için gerekli").font(.caption).foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func devicesStat(_ theme: Palette) -> some View {
        Button { if !account.devices.isEmpty { showDevices.toggle() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Cihazlar", systemImage: "iphone").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                    Spacer(minLength: 0)
                    if !account.devices.isEmpty {
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(theme.muted)
                            .rotationEffect(.degrees(showDevices ? 180 : 0))
                    }
                }
                if let limit = account.maxDevices, limit > 0 {
                    Text(verbatim: "\(account.devicesUsed) / \(limit)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    HStack(spacing: 4) {
                        ForEach(0..<min(limit, 10), id: \.self) { index in
                            Capsule().fill(index < account.devicesUsed ? (account.devicesUsed >= limit ? theme.amber : theme.accent) : theme.border)
                                .frame(height: 5)
                        }
                    }
                } else {
                    Text(verbatim: "—").font(.subheadline.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Hesaptaki cihazları göster"))
    }
}

/// Signed in without premium.
private struct LockedCard: View {
    let support: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconTile(symbol: "crown.fill", color: theme.amber, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Premium gerekli").font(.headline)
                    Text("Modülleri görmek ve kodlama yapmak için premium üyelik gerekir.").font(.subheadline).foregroundStyle(theme.muted)
                }
            }
            if let mail = URL(string: "mailto:" + support), !support.isEmpty {
                Link(destination: mail) {
                    Label("Destek ile iletişime geç", systemImage: "envelope.fill").font(.subheadline.weight(.semibold))
                }
            }
        }.panel()
    }
}

// MARK: - Sign in / sign up

/// One card for both flows; the server decides whether sign-up is open. Validation mirrors the server's rules.
struct AuthCard: View {
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modeSpace
    @State private var mode = Mode.login
    @State private var name = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var reveal = false
    @FocusState private var focus: Field?

    enum Mode { case login, register }
    enum Field { case name, password, confirm }

    private var nameValid: Bool { name.range(of: "^[a-z0-9][a-z0-9_.-]{2,31}$", options: .regularExpression) != nil }
    private var lengthOK: Bool { password.count >= 8 && password.count <= 200 }
    private var mixOK: Bool { password.contains(where: \.isLetter) && password.contains(where: \.isNumber) }
    private var matchOK: Bool { !confirm.isEmpty && confirm == password }
    private var canSubmit: Bool {
        guard !account.busy else { return false }
        switch mode {
        case .login: return !name.isEmpty && !password.isEmpty
        case .register: return nameValid && lengthOK && mixOK && matchOK
        }
    }

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 16) {
            if let notice = account.notice { noticeView(notice, theme) }

            HStack(spacing: 12) {
                IconTile(symbol: mode == .login ? "person.crop.circle.fill" : "person.crop.circle.badge.plus", color: theme.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(mode == .login ? "Hesabına giriş yap" : "Hesap oluştur")).font(.headline)
                    Text(LocalizedStringKey(mode == .login ? "Kodlama için hesabınla devam et." : "Birkaç saniyede ücretsiz hesabını aç."))
                        .font(.subheadline).foregroundStyle(theme.muted)
                }
            }

            if account.registrationOpen { modePicker(theme) }

            VStack(spacing: 10) {
                field(theme, symbol: "person.fill") {
                    TextField(LocalizedStringKey(mode == .login ? "Kullanıcı adı" : "Kullanıcı adı seç"), text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.username).keyboardType(.asciiCapable)
                        .focused($focus, equals: .name).submitLabel(.next)
                        .onSubmit { focus = .password }
                        .onChange(of: name) { value in
                            let lowered = value.lowercased()
                            if mode == .register, lowered != value { name = lowered }
                        }
                }
                field(theme, symbol: "lock.fill") {
                    HStack {
                        Group {
                            if reveal { TextField("Parola", text: $password) } else { SecureField("Parola", text: $password) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(mode == .login ? .password : .newPassword)
                        .focused($focus, equals: .password)
                        .submitLabel(mode == .login ? .go : .next)
                        .onSubmit { if mode == .login { submit() } else { focus = .confirm } }
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash.fill" : "eye.fill").foregroundStyle(theme.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(reveal ? Text("Parolayı gizle") : Text("Parolayı göster"))
                    }
                }
                if mode == .register {
                    field(theme, symbol: "checkmark.shield.fill") {
                        Group {
                            if reveal { TextField("Parola tekrar", text: $confirm) } else { SecureField("Parola tekrar", text: $confirm) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.newPassword)
                        .focused($focus, equals: .confirm).submitLabel(.go)
                        .onSubmit(submit)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    VStack(alignment: .leading, spacing: 6) {
                        rule("3–32 karakter; harf, rakam, nokta, alt çizgi ya da tire", ok: nameValid, theme)
                        rule("En az 8 karakterlik parola", ok: lengthOK, theme)
                        rule("Parolada harf ve rakam", ok: mixOK, theme)
                        rule("Parolalar aynı", ok: matchOK, theme)
                    }
                    .padding(.horizontal, 4)
                    .transition(.opacity)
                }
            }

            if let error = account.error {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(theme.red)
                    Text(error).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(theme.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            Button(action: submit) {
                HStack(spacing: 8) {
                    if account.busy { ProgressView().tint(.white) }
                    Text(LocalizedStringKey(mode == .login ? "Giriş yap" : "Hesabı oluştur")).font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(theme.hero, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .opacity(canSubmit || account.busy ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .panel(18)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: mode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.error)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.notice)
        .onChange(of: account.registrationOpen) { open in if !open { mode = .login } }
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        let submitted = password
        password = ""
        confirm = ""
        Task {
            if mode == .login { await account.login(name: name, password: submitted) }
            else { await account.register(name: name, password: submitted) }
        }
    }

    private func modePicker(_ theme: Palette) -> some View {
        HStack(spacing: 4) {
            ForEach([Mode.login, Mode.register], id: \.self) { item in
                Button {
                    guard mode != item else { return }
                    mode = item
                    account.error = nil
                    password = ""; confirm = ""
                } label: {
                    Text(LocalizedStringKey(item == .login ? "Giriş yap" : "Hesap oluştur"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mode == item ? theme.text : theme.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.panel)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.08), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: modeSpace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func field<Content: View>(_ theme: Palette, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(theme.muted).frame(width: 20)
            content()
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func rule(_ text: LocalizedStringKey, ok: Bool, _ theme: Palette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ok ? theme.green : theme.muted)
            Text(text).font(.caption).foregroundStyle(ok ? theme.text : theme.muted)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ok)
    }

    private func noticeView(_ notice: AccountNotice, _ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: notice.symbol).font(.title3.weight(.semibold)).foregroundStyle(theme.amber)
                    .frame(width: 40, height: 40).background(theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(notice.title).font(.subheadline.weight(.bold))
                    Text(notice.detail).font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { account.notice = nil } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                }.buttonStyle(.plain).accessibilityLabel(Text("Kapat"))
            }
            if !account.support.isEmpty, let mail = URL(string: "mailto:" + account.support) {
                Link(destination: mail) {
                    Label("Destek ile iletişime geç", systemImage: "envelope.fill").font(.caption.weight(.semibold))
                }
            }
        }
        .padding(14)
        .background(theme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.amber.opacity(0.3), lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
