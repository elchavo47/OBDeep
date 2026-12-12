import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Coding tab. Server state (maintenance, coding switch, account rules) is re-checked when the tab opens, when the app
/// returns to the foreground and on a timer while the tab is visible, so panel changes apply without a restart.
/// Technical status (server online, readiness checks) is never shown; only what the user can act on.
struct CodingScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfinishedWrite = false
    @State private var modules: [CodingModule] = []
    @State private var loadedKey: String?
    @State private var loading = false
    @State private var problem: String?
    @State private var query = ""
    @State private var hits: [CodingSearchHit] = []
    @State private var searching = false
    @State private var showAdapter = false
    private var theme: Palette { Palette(night: scheme == .dark) }

    let openSettings: () -> Void

    init(app: Session, openSettings: @escaping () -> Void = {}) {
        self.app = app
        self.account = app.codingAccount
        self.openSettings = openSettings
    }

    private var generation: String? { app.vehicle?.catalogID }
    /// Everything the module list depends on; a change reloads it (maintenance ending, premium granted, …).
    private var loadKey: String {
        "\(generation ?? "")|\(account.signedIn)|\(account.premium)|\(account.service == .ready)"
    }
    private var screenState: String {
        switch account.service {
        case .maintenance: return "maintenance"
        case .updateRequired: return "update"
        case .integrityBlocked: return "blocked"
        case .codingOff: return "paused"
        case .quotaReached: return "quota"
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
        .sheet(isPresented: $showAdapter) { AdapterScreen(app: app, adapter: app.adapter) }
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
    }

    @ViewBuilder private var content: some View {
        switch account.service {
        case .maintenance(let note):
            ServiceNoticeCard(kind: .maintenance, note: note) { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        case .updateRequired(let min):
            ServiceNoticeCard(kind: .updateRequired, note: min) { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        case .integrityBlocked:
            ServiceNoticeCard(kind: .integrityBlocked, note: "") { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        case .codingOff:
            ServiceNoticeCard(kind: .paused, note: "") { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        case .quotaReached:
            ServiceNoticeCard(kind: .quota, note: "") { await account.sync(force: true) }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        default:
            VStack(alignment: .leading, spacing: 16) {
                hero
                if account.service == .offline { offlineNote }
                if account.signedIn {
                    if !account.premium {
                        LockedCard(support: account.support)
                    } else if generation == nil {
                        vehicleNeeded
                    } else {
                        // The header pill already says "ECU bağlı"; the strip only shows when there is no car link.
                        if !app.connected { statusStrip }
                        moduleSection
                    }
                } else {
                    signInPrompt
                }
                if let debug = account.lastServerDebug {
                    ServerResponseDebugPanel(debug: debug)
                }
            }
            .transition(.opacity)
        }
    }

    // MARK: hero

    /// Compact header: the car photo backdrop, the selected car's brand badge, the title and two chips. Kept short so
    /// the search and the module list start high on the first screen.
    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            BrandBadge(make: app.vehicle?.brand ?? "", size: 50)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 6) {
                Text("Gizli özellikler").font(.title3.bold())
                HStack(spacing: 6) {
                    chip(symbol: "car.side.fill", text: app.vehicle.map { Text(verbatim: $0.catalogName ?? $0.title) } ?? Text("Araç seçilmedi"))
                    if !modules.isEmpty {
                        chip(symbol: "square.stack.3d.up.fill", text: Text("\(modules.count) modül"))
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: modules.count)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        .background {
            HeroArtwork(name: "CodingHero", anchor: .trailing, shade: 0.72)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: connection + summary strip

    /// A tap-through status card above the module list: connection state (live / emulator / offline) on the left,
    /// a module + feature tally on the right. Tapping opens the adapter screen, where the ECU emulator also lives,
    /// so the coding tab's first screen shows where the user stands and how to connect.
    private var statusStrip: some View {
        let featureCount = modules.reduce(0) { $0 + $1.features }
        let connected = app.connected
        let emu = app.emulated
        return Button { showAdapter = true } label: {
            HStack(spacing: 12) {
                IconTile(symbol: emu ? "cpu" : (connected ? "checkmark.circle.fill" : "bolt.horizontal.circle"),
                         color: emu ? theme.violet : (connected ? theme.green : theme.accent), size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(emu ? "Emülatör modu" : (connected ? "Araca bağlı" : "Bağlı değil"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(emu ? "Sanal modül · test" : (connected ? (app.adapterName.isEmpty ? "Hazır" : app.adapterName) : "Bağlanmak için dokun"))
                        .font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if !modules.isEmpty {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(modules.count)").font(.headline).foregroundStyle(.white)
                        Text(featureCount > 0 ? "modül · \(featureCount) özellik" : "modül")
                            .font(.caption2).foregroundStyle(.white.opacity(0.75))
                    }
                }
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .padding(14)
            .background { HeroArtwork(name: "AdapterHero", anchor: .bottomTrailing, shade: 0.8) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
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

    private var signInPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "person.crop.circle.badge.exclamationmark", color: theme.accent, size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kodlama için giriş gerekli").font(.headline)
                    Text("Hesabına Ayarlar sekmesinden giriş yap; girişten sonra kodlamaya buradan devam edebilirsin.")
                        .font(.subheadline).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(action: openSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                    Text("Ayarlar’a git")
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }.panel()
    }

    // MARK: modules

    private var visibleModules: [CodingModule] {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return modules }
        return modules.filter {
            $0.name.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(term)
                || ModuleName($0.name).title.localizedCaseInsensitiveContains(term)
                || $0.categories.values.contains { $0.label.localizedCaseInsensitiveContains(term) }
        }
    }

    /// The visible modules grouped by vehicle system, in a fixed order; inside a group by plain name.
    private struct ModuleGroup: Identifiable {
        let system: ModuleSystem
        let modules: [CodingModule]
        var id: Int { system.rawValue }
    }

    private var moduleGroups: [ModuleGroup] {
        let grouped = Dictionary(grouping: visibleModules) { ModuleName($0.name).system }
        return ModuleSystem.allCases.compactMap { system in
            guard let list = grouped[system], !list.isEmpty else { return nil }
            let sorted = list.sorted {
                let a = ModuleName($0.name).title, b = ModuleName($1.name).title
                return a == b ? $0.name < $1.name : a.localizedCompare(b) == .orderedAscending
            }
            return ModuleGroup(system: system, modules: sorted)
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
            if unfinishedWrite {
                NavigationLink {
                    CodingBackupsView(app: app, account: account)
                        .onDisappear { unfinishedWrite = CodingJournalStore.load() != nil }
                } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "exclamationmark.triangle.fill", color: theme.amber, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Yarım işlemi kurtar").font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                            Text("Bir kodlama yarıda kaldı. Dokun, blokları yazmadan önceki haline döndür.")
                                .font(.caption).foregroundStyle(theme.muted).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.amber)
                    }
                    .padding(12)
                    .background(theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(theme.amber.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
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
            ForEach(moduleGroups) { group in
                HStack(spacing: 8) {
                    Image(systemName: group.system.symbol).font(.caption.weight(.bold)).foregroundStyle(group.system.color(theme))
                    Text(group.system.title).font(.footnote.weight(.semibold)).foregroundStyle(theme.muted)
                    Spacer()
                    Text(verbatim: "\(group.modules.count)").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                }
                .padding(.top, 6).padding(.horizontal, 4)
                ForEach(group.modules) { module in
                    NavigationLink {
                        ModuleFeaturesView(app: app, account: account, module: module)
                    } label: { moduleRow(module) }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            featureResults
        }
        .panel()
        .onAppear { unfinishedWrite = CodingJournalStore.load() != nil }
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
                NavigationLink {
                    ModuleFeaturesView(app: app, account: account, module: hit.module, autoOpenFeatureId: hit.feature.id)
                } label: { featureHitRow(hit) }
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
        let plain = ModuleName(module.name)
        let technical = module.name.replacingOccurrences(of: "_", with: " ")
        return HStack(spacing: 12) {
            IconTile(symbol: module.writable ? plain.system.symbol : "lock.fill",
                     color: module.writable ? plain.system.color(theme) : theme.muted, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: plain.title)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(module.features) özellik").font(.caption.weight(.medium)).foregroundStyle(theme.accent)
                    if plain.title != technical {
                        Text(verbatim: "· " + technical).font(.caption).foregroundStyle(theme.muted).lineLimit(1)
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
        defer {
            loading = false
            account.refreshServerDebug()
        }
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

/// Temporary diagnostics for the coding tab. It shows redacted HTTP/crypto results without exposing tokens or
/// encrypted coding payloads, so a 502/503 or signing-key mismatch can be identified on-device.
private struct ServerResponseDebugPanel: View {
    let debug: ServerResponseDebug
    @Environment(\.colorScheme) private var scheme
    @State private var copied = false
    private var theme: Palette { Palette(night: scheme == .dark) }

    private var statusText: String { debug.statusCode.map(String.init) ?? "yok" }

    private var diagnosticText: String {
        var lines = [
            "OBDeep server response diagnostic",
            "time=\(ISO8601DateFormatter().string(from: debug.timestamp))",
            "method=\(debug.method)",
            "path=\(debug.path)",
            "status=\(statusText)",
            "bytes=\(debug.responseBytes)",
            "stage=\(debug.stage ?? "-")",
            "outcome=\(debug.outcome)",
            "detail=\(debug.detail)"
        ]
        if let preview = debug.responsePreview, !preview.isEmpty { lines.append("response=\(preview)") }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                IconTile(symbol: "ladybug.fill", color: theme.amber, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sunucu yanıtı debug").font(.headline)
                    Text("Geçici tanı ekranı").font(.caption).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 6)
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = diagnosticText
                    #endif
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Kopyalandı" : "Kopyala", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
            debugRow("HTTP", statusText)
            debugRow("İstek", "\(debug.method) \(debug.path)")
            debugRow("Aşama", debug.stage ?? "-")
            debugRow("Sonuç", debug.outcome)
            debugRow("Yanıt", "\(debug.responseBytes) byte")
            if !debug.detail.isEmpty {
                Text(debug.detail).font(.caption).foregroundStyle(theme.muted).textSelection(.enabled)
            }
            if let preview = debug.responsePreview, !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .panel(14)
    }

    private func debugRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(theme.muted).frame(width: 54, alignment: .leading)
            Text(value).font(.caption.monospaced()).foregroundStyle(theme.text).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Maintenance / paused


// MARK: - Account


/// Signed in without premium: the crown artwork fills the card, with bold white copy below.
struct LockedCard: View {
    let support: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let night = Palette(night: true)
        let base = Color(red: 0.02, green: 0.02, blue: 0.03)
        return VStack(alignment: .leading, spacing: 0) {
            Image("PremiumRequiredHero").resizable().aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [base.opacity(0), base], startPoint: .top, endPoint: .bottom).frame(height: 120)
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: "crown.fill").font(.caption.weight(.bold))
                        Text("Premium").font(.caption.weight(.bold))
                    }
                    .foregroundStyle(night.amber)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().strokeBorder(night.amber.opacity(0.5), lineWidth: 1))
                    .padding(16)
                    .scaleEffect(pulse ? 1.03 : 1)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text("Premium gerekli").font(.title2.bold()).foregroundStyle(.white)
                Text("Modülleri görmek ve kodlama yapmak için premium üyelik gerekir.")
                    .font(.body).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                if let mail = URL(string: "mailto:" + support), !support.isEmpty {
                    Link(destination: mail) {
                        Label("Destek ile iletişime geç", systemImage: "envelope.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 48)
                            .background(.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 20).padding(.top, 2)
        }
        .background(base)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

// MARK: - Sign in / sign up

