import SwiftUI
import UIKit

/// Feature list of one module. Writable features open a sheet that reads the current value from the car,
/// sends the server-computed write, verifies the re-read, and can restore the original.
struct ModuleFeaturesView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    @Environment(\.dismiss) private var dismiss
    let module: CodingModule
    /// When arriving from a global search hit: open this feature's write sheet once the module's data has loaded.
    var autoOpenFeatureId: String? = nil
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
    /// The module with CAN addresses + login, resolved from the first fetched page (the list no longer carries them).
    @State private var resolved: CodingModule?
    /// Light channel editor, when the server offers it for this module (MQB central electronics).
    @State private var leuchte: LeuchteCatalog?
    /// Full module backup list, when the server has one for this module (VAG MQB / MLBevo / PQ26).
    @State private var backupList: ModuleBackupList?
    @State private var countedOpening = false

    /// DID → labels of the loaded features that live in that block, so a backup can name its blocks.
    private var blockNames: [String: [String]] {
        var out: [String: [String]] = [:]
        for feature in features {
            let dids = Set(([feature.did] + feature.writeBlocks.map(\.did)).compactMap { $0?.uppercased() })
            for did in dids where !(out[did]?.contains(feature.label) ?? false) { out[did, default: []].append(feature.label) }
        }
        return out
    }

    @Environment(\.colorScheme) private var scheme
    /// True until the first page, the module identity and (when known) the car-specific page are all in hand: the
    /// list is shown once, never filled → emptied → refilled.
    @State private var preparing = true
    private var theme: Palette { Palette(night: scheme == .dark) }

    private enum FeatureFilter: Hashable { case all, writable, match, category(String) }
    @State private var filter = FeatureFilter.all

    private var searched: [CodingFeature] {
        features.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || ($0.detail ?? "").localizedCaseInsensitiveContains(query) }
    }

    private var visibleFeatures: [CodingFeature] {
        searched.filter { feature in
            switch filter {
            case .all: return true
            case .writable: return feature.writable
            case .match: return feature.fit == "match"
            case .category(let id): return feature.category == id
            }
        }
    }

    /// Categories of the loaded settings, in the order they first appear (the server's order).
    private struct CategoryItem: Identifiable { let id: String; let category: CodingCategory }
    private var presentCategories: [CategoryItem] {
        var seen = Set<String>()
        var out: [CategoryItem] = []
        for feature in features {
            guard let id = feature.category, let category = categories[id], seen.insert(id).inserted else { continue }
            out.append(CategoryItem(id: id, category: category))
        }
        return out
    }

    private var system: ModuleSystem { ModuleName(module.name).system }
    private var tint: Color { system.color(theme) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                headerCard
                if preparing {
                    skeletonCard
                } else {
                    if query.isEmpty && (leuchte != nil || backupList != nil) { toolsCard }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(theme.amber)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if !features.isEmpty { filterBar }
                    CodingSectionTitle(title: String(localized: "Ayarlar"), color: tint, count: visibleFeatures.count)
                    if !visibleFeatures.isEmpty {
                        ForEach(visibleFeatures) { feature in featureRow(feature) }
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 34)).foregroundStyle(theme.muted)
                            Text(query.isEmpty ? "Bu filtrede ayar yok." : "Aramana uyan özellik yok.")
                                .font(.subheadline).foregroundStyle(theme.muted)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 28)
                        .liftedCard()
                    }
                    if page + 1 < pages || loading {
                        Button { Task { await load(page + 1) } } label: {
                            HStack(spacing: 8) {
                                if loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.down.circle.fill") }
                                Text(loading ? "Yükleniyor…" : "Daha fazla yükle").font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(theme.accent)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(theme.accent.opacity(0.1), in: Capsule())
                            .overlay(Capsule().strokeBorder(theme.accent.opacity(0.3), lineWidth: 1))
                        }
                        .buttonStyle(PressScale()).disabled(loading)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
        }
        .background(theme.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Özellik ara")
        .navigationTitle(Text(verbatim: ModuleName(module.name).title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .animation(.easeOut(duration: 0.2), value: filter)
        // Daily quota, maintenance or a paused service takes over the whole coding tab; step out of this module so
        // the user sees that screen instead of an inline error here.
        .onChange(of: account.service) { service in if service.takesOver { dismiss() } }
        .task {
            guard features.isEmpty else { preparing = false; return }
            // Page 0 carries the CAN addresses + login the identity read needs. With a known identity the server
            // sorts the car's own variant first, so that page is fetched again — all behind the skeleton, and the
            // list appears once.
            await load(0)
            identifying = true
            identity = await app.codingIdentity(module: resolved ?? module)
            identifying = false
            if identity?.part != nil {
                let first = features
                features = []; page = 0; pages = 1
                await load(0)
                if features.isEmpty && problem != nil { features = first } // keep the first list if the refetch failed
            }
            withAnimation(.easeOut(duration: 0.2)) { preparing = false }
            // Opened from a search hit: open that feature's sheet, loading further pages until it is in hand (big
            // modules page their features, so the hit is often past page 0). Consistent: a tapped hit always opens.
            if let fid = autoOpenFeatureId {
                filter = .all
                await openSearchTarget(fid)
            }
        }
        .sheet(item: $editing) { feature in
            FeatureWriteSheet(app: app, account: account, module: resolved ?? module, feature: feature)
        }
    }

    /// The module as a coloured hero: its system, plain name, technical name, and which variant of it is in the car
    /// (with it the server lists the matching settings first).
    private var headerCard: some View {
        let plain = ModuleName(module.name)
        let writable = features.filter(\.writable).count
        return CodingHero(tint: tint, symbol: system.symbol, eyebrow: String(localized: "Kodlama modülü"),
                          title: plain.title, subtitle: module.name.replacingOccurrences(of: "_", with: " ")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if identifying || (preparing && app.connected) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text("Modül hazırlanıyor…").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.white.opacity(0.18), in: Capsule())
                    } else if let part = identity?.part {
                        GlassChip(symbol: "checkmark.seal.fill", text: part + (identity?.dataset.map { " · " + $0 } ?? ""))
                    } else {
                        GlassChip(symbol: app.connected ? "questionmark.circle" : "antenna.radiowaves.left.and.right.slash",
                                  text: app.connected ? String(localized: "Sürüm okunamadı") : String(localized: "Araç bağlı değil"))
                    }
                    if !preparing && !features.isEmpty {
                        GlassChip(symbol: "slider.horizontal.3",
                                  text: String(format: String(localized: "%lld yazılabilir"), writable) + (page + 1 < pages ? "+" : ""))
                    }
                }
                Text(identity?.part != nil ? "Aracındaki modül sürümüne uyan ayarlar en üstte."
                     : (app.connected ? "Modül sürümü okunamadı; ayarların hepsi gösteriliyor."
                        : "Araca bağlanınca uygulama modül sürümünü okur ve aracına uygun ayarları ayırır."))
                    .font(.caption).opacity(0.85).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: String(localized: "Tümü"), count: searched.count, selected: filter == .all) { filter = .all }
                FilterChip(title: String(localized: "Yazılabilir"), symbol: "pencil", count: searched.filter(\.writable).count,
                           selected: filter == .writable) { filter = .writable }
                let matches = searched.filter { $0.fit == "match" }.count
                if matches > 0 {
                    FilterChip(title: String(localized: "Aracına uygun"), symbol: "checkmark.seal.fill", count: matches,
                               selected: filter == .match) { filter = .match }
                }
                ForEach(presentCategories) { item in
                    FilterChip(title: item.category.label, symbol: Self.symbol(item.category.icon),
                               selected: filter == .category(item.id)) { filter = .category(item.id) }
                }
            }
            .padding(.vertical, 4).padding(.horizontal, 2)
        }
    }

    /// An SF Symbol name from the server, or nil when this iOS does not have it.
    private static func symbol(_ name: String?) -> String? {
        guard let name, !name.isEmpty, UIImage(systemName: name) != nil else { return nil }
        return name
    }

    private var skeletonCard: some View {
        VStack(spacing: 12) {
            ForEach(0..<5, id: \.self) { index in
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.raised).frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 5).fill(theme.raised).frame(width: index % 2 == 0 ? 200 : 150, height: 13)
                        RoundedRectangle(cornerRadius: 4).fill(theme.raised.opacity(0.7)).frame(height: 10)
                        RoundedRectangle(cornerRadius: 4).fill(theme.raised.opacity(0.7)).frame(width: 110, height: 10)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .liftedCard(radius: 18)
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel(Text("Modül hazırlanıyor…"))
    }

    /// Leuchte editor and full module backup, when the server offers them for this module: big gradient tiles.
    private var toolsCard: some View {
        HStack(spacing: 12) {
            if let leuchte {
                NavigationLink {
                    LeuchteEditorView(app: app, account: account, module: resolved ?? module, catalog: leuchte)
                } label: {
                    toolTile("lightbulb.max.fill", [theme.amber, theme.red.opacity(0.9)], title: "Leuchte editörü",
                             detail: String(localized: "Far, stop, sinyal ve iç aydınlatma kanalları"), artwork: "LeuchteHero")
                }
                .buttonStyle(PressScale())
            }
            if let backupList {
                NavigationLink {
                    ModuleBackupView(app: app, account: account, module: resolved ?? module, list: backupList, names: blockNames)
                } label: {
                    toolTile("externaldrive.fill.badge.timemachine", [theme.accent, theme.violet], title: "Tam modül yedeği",
                             detail: String(format: String(localized: "%lld ayar bloğu: yedekle, karşılaştır, geri yükle"), backupList.dids.count))
                }
                .buttonStyle(PressScale())
            }
        }
    }

    private func toolTile(_ symbol: String, _ colors: [Color], title: LocalizedStringKey, detail: String, artwork: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: symbol).font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption.weight(.heavy))
                    .frame(width: 26, height: 26).background(.white.opacity(0.2), in: Circle())
            }
            Spacer(minLength: 6)
            Text(title).font(.subheadline.weight(.heavy)).multilineTextAlignment(.leading)
                .shadow(color: .black.opacity(artwork == nil ? 0 : 0.8), radius: 3, y: 1)
            Text(verbatim: detail).font(.caption2.weight(.semibold)).opacity(artwork == nil ? 0.85 : 0.95).lineLimit(3)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(artwork == nil ? 0 : 0.8), radius: 3, y: 1)
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background {
            if let artwork {
                // The picture fills the tile; a dark fade from the bottom keeps the title readable over it.
                GeometryReader { geo in
                    Image(artwork).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                        .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.15), .black.opacity(0.85)],
                                                startPoint: .top, endPoint: .bottom))
                }
            } else {
                CodingHeroBackground(tint: colors[0], second: colors[1])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: colors[0].opacity(0.3), radius: 12, y: 6)
    }

    /// Every feature is a card and opens its sheet; a read-only one opens it read-only (the car's value, no write).
    /// The stripe on the left is the setting's fit to the car's module variant.
    private func featureRow(_ feature: CodingFeature) -> some View {
        let fitColor = theme.fitColor(feature.fit)
        let iconColor = feature.writable ? tint : theme.muted
        let icon = Self.symbol(feature.category.flatMap { categories[$0]?.icon }) ?? (feature.writable ? "slider.horizontal.3" : "eye")
        return Button { editing = feature } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(iconColor)
                    .frame(width: 42, height: 42)
                    .background(iconColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: feature.label).font(.subheadline.weight(.semibold))
                        .foregroundStyle(feature.writable ? theme.text : theme.muted)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if let detail = feature.detail, !detail.isEmpty {
                        Text(verbatim: detail).font(.caption).foregroundStyle(theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: CodingFit.symbol(feature.fit)).font(.caption2.weight(.bold))
                            Text(verbatim: CodingFit.text(feature.fit)).font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(fitColor)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(fitColor.opacity(0.12), in: Capsule())
                        if let category = feature.category, let label = categories[category]?.label {
                            Text(verbatim: label).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(theme.raised, in: Capsule())
                                .lineLimit(1)
                        }
                        if !feature.writable {
                            Label("Salt okunur", systemImage: "lock.fill").font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.heavy))
                    .foregroundStyle(feature.writable ? theme.accent : theme.muted)
                    .frame(width: 28, height: 28)
                    .background((feature.writable ? theme.accent : theme.muted).opacity(0.12), in: Circle())
            }
            .padding(14).padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                Capsule().fill(fitColor).frame(width: 4).padding(.vertical, 18).padding(.leading, 6)
            }
            .liftedCard(radius: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    /// Open a feature that was reached from global search: load pages until it is found, then present its sheet. A
    /// read-only feature opens too (the sheet shows it read-only), so tapping a hit always lands on the feature.
    private func openSearchTarget(_ fid: String) async {
        while features.first(where: { $0.id == fid }) == nil, page + 1 < pages, !loading {
            await load(page + 1)
        }
        if let match = features.first(where: { $0.id == fid }) {
            editing = match
        } else {
            problem = "Bu ayar aracının modül sürümünde bulunamadı."
        }
    }

    private func load(_ next: Int) async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let opening = next == 0 && !countedOpening
            let result = try await account.features(module: module.id, page: next, part: identity?.part, dataset: identity?.dataset, open: opening)
            if opening { countedOpening = true }
            if next == 0 {
                resolved = result.moduleInfo(features: module.features) // carries CAN + login for the write sheet
                leuchte = result.leuchte
                backupList = result.backup
            }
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
    @State private var numericValue = 0
    @State private var lastOperation: String?
    @State private var localBackup: [UInt8]?
    @State private var steps: [ProgressStep] = []
    @State private var progressStep = 0
    @State private var message: String?
    @State private var loginCode = ""
    @State private var logStart: Int?
    @State private var showLog = false
    var theme: Palette { Palette(night: scheme == .dark) }

    enum Phase { case reading, ready, working, done, failed }

    /// One line in the premium write stepper: a short, plain-language title and a one-line detail. No UDS commands or
    /// hex ever reach this — the end user sees "Araca yazılıyor", the engineer sees the hex in the coding log.
    struct ProgressStep { let title: String; let detail: String }

    /// The module asks for a VAG login code before writing; it comes prefilled with the known code.
    private var needsLogin: Bool { module.login != nil }
    private var loginValue: UInt32? {
        guard needsLogin else { return nil }
        let digits = loginCode.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isNumber) else { return nil }
        return UInt32(digits)
    }
    private var loginValid: Bool { !needsLogin || loginValue != nil }

    private var vin: String { app.codingVIN }

    // MARK: numeric field (Method 1) — a number chosen within the range derived from the condition's bit-mask.
    private var isNumeric: Bool { feature.kind == "numeric" }
    private var numericMask: UInt8 { feature.bitMask.flatMap { UInt8($0, radix: 16) } ?? 0xFF }
    private var numericShift: Int { numericMask == 0 ? 0 : numericMask.trailingZeroBitCount }
    private var numericMax: Int { feature.valueMax ?? Int(numericMask >> UInt8(numericShift)) }
    private var numericCurrent: Int {
        guard let bi = feature.byteIndex, bi < current.count else { return 0 }
        return Int((current[bi] & numericMask) >> UInt8(numericShift))
    }
    /// The chosen number positioned back into the field's bits, as a hex byte the server accepts (see allowedValue).
    private func numericHex(_ logical: Int) -> String {
        String(format: "%02X", UInt8((logical << numericShift) & Int(numericMask)))
    }

    private var options: [CodingOption] {
        if !feature.options.isEmpty { return feature.options }
        var list: [CodingOption] = []
        if let on = feature.valueOn { list.append(CodingOption(value: on, label: "Açık")) }
        if let off = feature.valueOff { list.append(CodingOption(value: off, label: "Kapalı")) }
        return list
    }

    /// The login code is filled in from the server and hidden; it shows under "Gelişmiş", or by itself when the
    /// module refused the security access.
    @State private var showLogin = false

    private func sheetCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liftedCard(radius: 22)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    headerHero
                    phaseContent
                    if let logStart {
                        CodingLogSection(adapter: app.adapter, from: logStart) { showLog = true }
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if case .ready = phase, feature.writable { writeBar }
            }
            .navigationTitle("Kodlama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { showLog = true } label: { Image(systemName: "doc.text.magnifyingglass") }
                        .accessibilityLabel(Text("Debug günlüğünü aç"))
                }
            }
            .task { await start() }
        }
        .fullScreenCover(isPresented: $showLog) {
            CodingLogViewer(adapter: app.adapter, from: logStart ?? 0, module: module.name, feature: feature.label)
        }
    }

    /// The setting's header: a coloured hero in the module's system colour, its name, description, fit and category.
    private var headerHero: some View {
        let plain = ModuleName(module.name)
        return CodingHero(tint: plain.system.color(theme), symbol: feature.writable ? plain.system.symbol : "eye.fill",
                          eyebrow: plain.title, title: feature.label, subtitle: feature.detail) {
            HStack(spacing: 8) {
                GlassChip(symbol: CodingFit.symbol(feature.fit), text: CodingFit.text(feature.fit))
                GlassChip(symbol: feature.writable ? "pencil" : "lock.fill",
                          text: feature.writable ? String(localized: "Yazılabilir") : String(localized: "Salt okunur"))
            }
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch phase {
        case .reading:
            sheetCard {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Araçtan mevcut değer okunuyor…").font(.subheadline).foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
        case .ready where !feature.writable:
            // Read-only: the same sheet from every entry (module list or search) — the car's value, no write.
            sheetCard {
                HStack(spacing: 14) {
                    Image(systemName: "car.side.fill").font(.title2).foregroundStyle(theme.accent)
                        .frame(width: 54, height: 54).background(theme.accent.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Araçtaki değer").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                        Text(verbatim: currentText).font(.title2.weight(.bold)).foregroundStyle(theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Label("Bu ayar yalnız görüntülenebilir.", systemImage: "lock.fill").font(.footnote).foregroundStyle(theme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(theme.raised, in: Capsule())
            }
        case .ready:
            compareCard
            sheetCard { valueControls }
            if feature.fit == "unknown" || feature.fit == nil {
                Label("Bu ayar senin modül sürümünde doğrulanmadı. Yazdıktan sonra aracı kontrol et; gerekirse geri al.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(theme.amber)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if localBackup != nil {
                sheetCard {
                    Button(role: .destructive) { Task { await restore() } } label: {
                        Label("Telefondaki yedeği geri yükle", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
                    }
                    .disabled(!loginValid)
                    Text("Yazmadan önce telefona kaydedilen değer geri yazılır ve araçtan yeniden okunarak doğrulanır.")
                        .font(.caption).foregroundStyle(theme.muted)
                }
            }
            if needsLogin { advancedCard }
        case .working:
            CodingProgressCard(subtitle: feature.label, steps: steps, progressStep: progressStep, inList: false)
        case .done:
            resultCard(message ?? String(localized: "Yazıldı ve doğrulandı."), icon: "checkmark.seal.fill", tint: theme.green)
            if lastOperation != nil || localBackup != nil {
                Button { Task { await restore() } } label: {
                    Label("Eski değere geri dön", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(theme.raised, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        case .failed:
            resultCard(message ?? String(localized: "İşlem başarısız."), icon: "exclamationmark.triangle.fill", tint: theme.amber)
            if localBackup != nil {
                Button(role: .destructive) { Task { await restore() } } label: {
                    Label("Test öncesi değeri geri yükle", systemImage: "arrow.uturn.backward.circle.fill")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(theme.red.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if needsLogin && showLogin { advancedCard }
            Button { Task { await start() } } label: {
                Label("Tekrar dene", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(theme.raised, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// Big "Şu an → Yeni" card: the car's value and the chosen one, updating live as the controls change.
    private var compareCard: some View {
        let changed = !choice.isEmpty && newLabel != currentText
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Label("Araçta", systemImage: "car.side.fill").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                Text(verbatim: currentText).font(.title3.weight(.bold)).foregroundStyle(theme.text)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            ZStack {
                Circle().fill(LinearGradient(colors: changed ? [theme.accent, theme.violet] : [theme.raised, theme.raised],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "arrow.right").font(.subheadline.weight(.heavy)).foregroundStyle(changed ? .white : theme.muted)
            }
            .frame(width: 34, height: 34)
            .shadow(color: changed ? theme.accent.opacity(0.35) : .clear, radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 5) {
                Label("Yeni", systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
                Text(verbatim: newLabel).font(.title3.weight(.bold)).foregroundStyle(changed ? theme.accent : theme.text)
                    .lineLimit(2).minimumScaleFactor(0.7).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(changed ? theme.accent.opacity(0.08) : .clear)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .liftedCard(radius: 22, highlight: changed ? theme.accent : nil)
        .animation(.easeOut(duration: 0.18), value: changed)
    }

    @ViewBuilder private var valueControls: some View {
        if isNumeric {
            // A number: round − / + buttons around a big value, and a slider for the whole range.
            HStack(spacing: 16) {
                stepButton("minus", enabled: numericValue > 0) { numericValue -= 1 }
                VStack(spacing: 2) {
                    Text(verbatim: "\(numericValue)").font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(theme.accent).contentTransition(.numericText())
                    Text(String(format: String(localized: "0 – %lld arası"), numericMax)).font(.caption).foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity)
                stepButton("plus", enabled: numericValue < numericMax) { numericValue += 1 }
            }
            .onChange(of: numericValue) { choice = numericHex($0) }
            if numericMax > 0 {
                Slider(value: Binding(get: { Double(numericValue) }, set: { numericValue = Int($0.rounded()) }),
                       in: 0...Double(numericMax), step: 1)
                    .tint(theme.accent)
            }
        } else if options.isEmpty {
            Text("Bu özellik için seçenek yok.").font(.subheadline).foregroundStyle(theme.muted)
        } else {
            HStack {
                Text("Yeni değeri seç").font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
                Spacer()
                Text(verbatim: "\(options.count)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(theme.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(theme.raised, in: Capsule())
            }
            VStack(spacing: 8) {
                ForEach(options, id: \.value) { option in optionRow(option) }
            }
        }
    }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.12)) { action() } } label: {
            Image(systemName: symbol).font(.title3.weight(.bold))
                .foregroundStyle(enabled ? theme.accent : theme.muted.opacity(0.5))
                .frame(width: 52, height: 52)
                .background(enabled ? theme.accent.opacity(0.12) : theme.raised, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    /// One selectable option: a full-width tappable row with a radio mark; the car's current value is tagged.
    private func optionRow(_ option: CodingOption) -> some View {
        let selected = choice == option.value
        let isCurrent = feature.stateLabel(for: current) == (option.label ?? option.value)
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { choice = option.value }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(selected ? Color.clear : theme.muted.opacity(0.45), lineWidth: 2)
                    if selected {
                        Circle().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(.white)
                    }
                }
                .frame(width: 24, height: 24)
                Text(verbatim: option.label ?? option.value).font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(theme.text).multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                if isCurrent {
                    Label("Araçtaki", systemImage: "car.side.fill").font(.caption2.weight(.bold)).foregroundStyle(theme.green)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(theme.green.opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(selected ? theme.accent.opacity(0.1) : theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(selected ? theme.accent.opacity(0.6) : theme.border.opacity(0.5), lineWidth: selected ? 1.5 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    /// "Gelişmiş": the module login code, prefilled from the server. Opened by hand or after a refused access.
    private var advancedCard: some View {
        sheetCard {
            Button { withAnimation(.easeOut(duration: 0.2)) { showLogin.toggle() } } label: {
                HStack {
                    Label("Gelişmiş", systemImage: "gearshape").font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                        .rotationEffect(.degrees(showLogin ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showLogin {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(theme.accent)
                    TextField("Login kodu", text: $loginCode)
                        .keyboardType(.numberPad)
                        .font(.body.monospacedDigit())
                        .onChange(of: loginCode) { value in
                            let digits = String(value.filter(\.isNumber).prefix(6))
                            if digits != value { loginCode = digits }
                        }
                }
                .padding(12)
                .background(theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("Modülün güvenlik erişimi bu kodla açılır. Bilinen kod hazır geldi; araç farklı bir kod istiyorsa değiştir.")
                    .font(.caption).foregroundStyle(theme.muted)
            }
        }
    }

    /// Always visible at the bottom while choosing: a floating bar with the write button and the backup promise.
    private var writeBar: some View {
        VStack(spacing: 8) {
            Button { Task { await write() } } label: {
                GradientCapsuleLabel(title: "Araca yaz", symbol: "square.and.arrow.down.on.square.fill",
                                     enabled: !(choice.isEmpty || !loginValid))
            }
            .buttonStyle(PressScale())
            .disabled(choice.isEmpty || !loginValid)
            Label("Yazmadan önce yedek alınır. Yazılamazsa ya da araç reddederse değer değişmez.", systemImage: "lock.shield.fill")
                .font(.caption2).foregroundStyle(theme.muted).multilineTextAlignment(.center)
        }
        .floatingActionBar()
    }

    private func resultCard(_ text: String, icon: String, tint: Color) -> some View {
        sheetCard {
            VStack(spacing: 14) {
                ZStack {
                    Circle().fill(tint.opacity(0.12)).frame(width: 96, height: 96)
                    Circle().fill(tint.opacity(0.2)).frame(width: 68, height: 68)
                    Image(systemName: icon).font(.system(size: 34, weight: .semibold)).foregroundStyle(tint)
                }
                Text(verbatim: text).multilineTextAlignment(.center).font(.callout.weight(.medium)).foregroundStyle(theme.text)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
        }
    }

    private var newLabel: String {
        if isNumeric { return "\(numericValue)" }
        guard !choice.isEmpty else { return "—" }
        return options.first(where: { $0.value == choice })?.label ?? choice
    }


    /// The current setting in plain words (the matching option's label), never the raw data block — the hex stays in
    /// the coding log for anyone who wants it.
    private var currentText: String {
        guard !current.isEmpty else { return "—" }
        if isNumeric { return "\(numericCurrent)" }
        // A light channel field knows its byte, so its current option can be named (or shown as an unknown code).
        if feature.isLeuchte, let byte = leuchteCurrentHex {
            return options.first(where: { $0.value.uppercased() == byte })?.label
                ?? String(format: String(localized: "Bilinmeyen değer (0x%@)"), byte)
        }
        // A list setting: the option whose bits match the byte the app read (single-byte option values only).
        if !feature.options.isEmpty {
            return feature.stateLabel(for: current) ?? String(localized: "Bilinmiyor")
        }
        guard let on = feature.isOn(in: current) else { return "—" }
        let value = on ? feature.valueOn : feature.valueOff
        return options.first(where: { $0.value == value })?.label ?? (on ? "Açık" : "Kapalı")
    }

    /// The current value of a light channel field, as two hex digits, masked to the field's own bits (a dimming
    /// direction owns only bit 7 of its pair's dim byte).
    private var leuchteCurrentHex: String? {
        guard let bi = feature.byteIndex, bi < current.count else { return nil }
        let mask = feature.bitMask.flatMap { UInt8($0, radix: 16) } ?? 0xFF
        return String(format: "%02X", current[bi] & mask)
    }

    private func start() async {
        if logStart == nil {
            // The shared adapter log is capped. Starting at its old count after it rotated meant the coding sheet
            // could point past the end forever and display nothing. A coding sheet owns a fresh, stable transcript.
            app.adapter.clearLog()
            logStart = 0
            app.adapter.note("DEBUG BAŞLADI · modül=\(module.name) · özellik=\(feature.label)")
        }
        phase = .reading
        message = nil
        if loginCode.isEmpty, let known = module.login { loginCode = known }
        // Surface any persisted pre-write backup immediately, before the live read: it must stay visible after the
        // user leaves and re-enters the module even with no adapter connected or when the read below fails.
        if let did = feature.did, !app.emulated { loadLocalBackup(did: did) }
        // Viewing a read-only setting needs only a connection; the write preconditions apply to writable ones.
        if !feature.writable, !app.connected { fail(String(localized: "Bu ayar yalnız görüntülenebilir. Mevcut değeri görmek için araca bağlan.")); return }
        if feature.writable, case .blocked(let reason) = app.codingReadiness(engineMayRun: feature.isLeuchte) { fail(reason); return }
        guard let did = feature.did, let read = feature.readCommand else { fail("Bu özellik için okuma tanımı yok."); return }
        if vin.isEmpty, app.connected, !app.emulated, let read = try? await app.readVIN(), ELM.isVIN(read) {
            app.sessionVIN = read.uppercased() // read now so coding needs no trip to the vehicle editor
        }
        guard !vin.isEmpty || !feature.writable else { fail("Önce araçtan VIN oku (Ayarlar → Araç Profili)."); return }
        do {
            current = try await app.codingRead(module: module, read: read, did: did)
            restoreLocalBackupState(did: did)
            if feature.writable, choice.isEmpty {
                // Default to a value that is actually one of the offered options, so the picker shows a real
                // selection and the server never rejects it. Only an on/off toggle can be seeded from the reading.
                // Read-only features leave the choice empty (the write button stays disabled anyway).
                if isNumeric {
                    numericValue = numericCurrent
                    choice = numericHex(numericValue)
                } else if feature.isLeuchte {
                    // Start on the channel's own value (never on "off" by default); an unknown code leaves the
                    // choice empty, so nothing can be written until the user picks a value.
                    let byte = leuchteCurrentHex
                    choice = options.first(where: { $0.value.uppercased() == byte })?.value ?? ""
                } else {
                    let toggle = feature.options.isEmpty ? (feature.isOn(in: current) == true ? feature.valueOff : feature.valueOn) : nil
                    choice = toggle ?? options.first?.value ?? ""
                }
            }
            phase = .ready
        } catch { fail(error.localizedDescription) }
    }

    private func write() async {
        // A fast double tap can enqueue two Tasks before SwiftUI replaces the ready form with the progress row.
        // Only the first one may claim the adapter/coding operation.
        guard case .ready = phase else { return }
        guard case .ok(let c) = app.codingReadiness(engineMayRun: feature.isLeuchte) else {
            if case .blocked(let r) = app.codingReadiness(engineMayRun: feature.isLeuchte) { fail(r) }
            return
        }
        guard let did = feature.did else { fail("Tanım eksik."); return }
        if feature.isMultiBlock { await writeMultiBlock(c); return }
        beginProgress([
            ProgressStep(title: "Güvenli hazırlık", detail: "Yedek alınıyor ve doğrulanıyor"),
            ProgressStep(title: "Araca yazma", detail: "Yeni ayar modüle gönderiliyor"),
            ProgressStep(title: "Doğrulama", detail: "Değer araçtan onaylanıyor")
        ])
        phase = .working
        var operationID: String?
        do {
            // The backup must be persisted and verified before any physical write; a failure here aborts.
            try rememberLocalBackup(did: did)
            let id = await app.codingIdentity(module: module)
            let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                      part: id?.part, dataset: id?.dataset)
            operationID = plan.operation
            advanceProgress(to: 1)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did,
                                                     login: loginValue, profile: plan.profile)
            advanceProgress(to: 2)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            lastOperation = plan.operation
            if state == "verified", !app.emulated {
                CodingBackupStore.attach(operation: plan.operation, id: backupID(did: did), before: current)
            }
            current = observed
            if state == "verified" { phase = .done; message = "Yazıldı ve doğrulandı." }
            else { phase = .failed; message = "Yazma doğrulanamadı (durum: \(state)). Değer beklenen gibi değil." }
        } catch {
            // Report the outcome even on failure so the operation doesn't linger on the server as "prepared"
            // (shown as "Bekliyor"); an unreported result is exactly why every code looked pending.
            if let operationID { _ = try? await account.confirmWrite(operation: operationID, observed: nil) }
            if error is Session.CodingAccessError { showLogin = true } // refused security access: show the login code
            fail(error.localizedDescription)
        }
    }

    /// A feature spread over several data blocks (e.g. a left/right pair): write each DID in turn, each through the
    /// same guarded prepare → write → verify path as a single block. Every block's pre-write bytes and server operation
    /// go into a persisted journal BEFORE its physical write, so a failure — or the app dying halfway — can always put
    /// the written blocks back through the server's restore plan (with the ECU's own write recipe). A block the car
    /// already holds (server says "unchanged") is skipped, not an error.
    private func writeMultiBlock(_ c: Session.CodingConditions) async {
        let blocks = feature.writeBlocks
        beginProgress([
            ProgressStep(title: "Güvenli hazırlık", detail: "Bağlantı kuruldu"),
            ProgressStep(title: "Bloklara yazma", detail: "\(blocks.count) veri bloğu sırayla yazılıyor"),
            ProgressStep(title: "Doğrulama", detail: "Her blok araçtan onaylanıyor")
        ])
        phase = .working
        var journal = CodingJournal(vin: vin, moduleID: module.id, moduleName: module.name, address: module.address,
                                    response: module.response, login: loginValue.map { String($0) } ?? module.login,
                                    feature: feature.label, date: Date(), blocks: [])
        var written = 0
        let id = await app.codingIdentity(module: module)
        advanceProgress(to: 1)
        do {
            for block in blocks {
                let before = try await app.codingRead(module: module, read: block.read, did: block.did)
                var operation: String?
                do {
                    let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                              current: UDS.hex(before), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                              part: id?.part, dataset: id?.dataset, did: block.did)
                    operation = plan.operation
                    journal.blocks.append(.init(did: block.did, read: block.read, before: before, operation: plan.operation))
                    if !app.emulated { try CodingJournalStore.save(journal) } // persisted before the physical write
                    let observed = try await app.codingWrite(module: module, command: plan.command, did: block.did, login: loginValue, profile: plan.profile)
                    let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
                    operation = nil // reported
                    guard state == "verified" else {
                        throw OBDError.rejected("\(block.did): yazma doğrulanamadı (durum: \(state))")
                    }
                    written += 1
                } catch ClientError.unchanged {
                    continue // this block already holds the target value — nothing to write or roll back
                } catch {
                    // The write may or may not have landed: tell the server so the operation does not stay "prepared".
                    if let operation { _ = try? await account.confirmWrite(operation: operation, observed: nil) }
                    throw error
                }
            }
            advanceProgress(to: 2)
            CodingJournalStore.clear()
            // No single "undo" for a multi-block write (one operation would revert only one block); to revert, the
            // user picks the other value and writes again — the same path applies it to every block.
            phase = .done
            message = written == 0 ? "Değer zaten bu; değişiklik yok." : "Yazıldı ve doğrulandı (\(written) blok)."
        } catch {
            var restored = true
            for block in journal.blocks.reversed() {
                if !(await app.rollbackJournalBlock(block, module: module, login: loginValue, conditions: c)) { restored = false }
            }
            if restored { CodingJournalStore.clear() }
            fail(error.localizedDescription + (journal.blocks.isEmpty ? "" : (restored
                ? " Yazılan bloklar eski değerine geri alındı."
                : " Bazı bloklar geri alınamadı — Ayarlar → Yedekler'deki \"Yarım kalan yazma\" ile tekrar dene.")))
        }
    }

    private func restore() async {
        guard let did = feature.did else { return }
        // Don't silently do nothing when the car isn't ready — tell the user why. The backup is untouched here (it is
        // only cleared on the verified success path below), so it stays available for another try.
        guard case .ok(let c) = app.codingReadiness(engineMayRun: feature.isLeuchte) else {
            if case .blocked(let reason) = app.codingReadiness(engineMayRun: feature.isLeuchte) { fail(reason) }
            return
        }
        beginProgress([
            ProgressStep(title: "Güvenli hazırlık", detail: "Yedek değer alınıyor"),
            ProgressStep(title: "Geri yazma", detail: "Eski ayar modüle gönderiliyor"),
            ProgressStep(title: "Doğrulama", detail: "Değer araçtan onaylanıyor")
        ])
        phase = .working
        do {
            let observed: [UInt8]
            if let operation = lastOperation {
                let plan = try await account.prepareRestore(operation: operation, current: UDS.hex(current), vin: vin,
                                                            speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
                advanceProgress(to: 1)
                observed = try await app.codingWrite(module: module, command: plan.command, did: did,
                                                     login: loginValue, profile: plan.profile)
                advanceProgress(to: 2)
                // Require the server to confirm the restore landed (observed == expected) before the backup is
                // cleared below; otherwise a failed/unverified restore would still delete the only copy (OB-09).
                let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
                guard state == "verified" else { throw OBDError.rejected("Sunucu geri yüklemeyi doğrulamadı (durum: \(state)).") }
            } else if let backup = localBackup, let original = CodingBackupStore.all().first(where: { $0.id == backupID(did: did) }),
                      original.value == backup, let operation = original.operation {
                // The original's own server operation: the server plans the restore with the ECU's write recipe.
                let plan = try await account.prepareRestore(operation: operation, current: UDS.hex(current), vin: vin,
                                                            speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
                advanceProgress(to: 1)
                observed = try await app.codingWrite(module: module, command: plan.command, did: did,
                                                     login: loginValue, profile: plan.profile)
                advanceProgress(to: 2)
                let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
                guard state == "verified" else { throw OBDError.rejected("Sunucu geri yüklemeyi doğrulamadı (durum: \(state)).") }
            } else if let backup = localBackup, let identifier = ELM.hex(did), identifier.count == 2 {
                // A backup with no server operation (older builds): only the VAG write path exists for it, so it is
                // refused on other makes instead of sending VAG identification blocks to a foreign ECU.
                guard app.isVAGCar else {
                    throw OBDError.rejected(String(localized: "Bu yedek sunucu planı olmadan alınmış; VAG dışı araçta doğrudan geri yüklenemez."))
                }
                let request = UDS.request([0x2E] + identifier + backup)
                app.adapter.note("YEREL GERİ YÜKLEME: DID \(did) · hedef=\(UDS.hex(backup))")
                advanceProgress(to: 1)
                observed = try await app.codingWriteTest(module: module, command: request, did: did,
                                                         login: loginValue, mode: .vagFingerprintSecure)
                advanceProgress(to: 2)
                guard observed == backup else { throw OBDError.rejected("Geri okunan değer yedekle uyuşmuyor") }
            } else {
                throw OBDError.noData
            }
            current = observed
            lastOperation = nil
            clearLocalBackup(did: did)
            phase = .done
            message = "Eski değere dönüldü."
        } catch { fail(error.localizedDescription) }
    }

    /// Test routes used to lose their server operation when an older build mis-parsed a landed write as failure.
    /// Keep the raw DID locally before every test so rollback never depends on the option list containing "Kapalı".
    private func rememberLocalBackup(did: String) throws {
        guard localBackup == nil else { return } // already backed up this session
        guard !current.isEmpty else { throw OBDError.rejected("Yedek alınamadı: mevcut değer okunamadı.") }
        // Persist BEFORE any physical write and confirm it is readable back; only then mark it taken. A keychain
        // failure here aborts the write instead of telling the user a backup exists when it does not (OB).
        // The ECU emulator is not a car: its values are kept for this sheet only and never stored as a backup.
        if app.emulated {
            localBackup = current
            app.adapter.note("EMÜLATÖR: yedek yalnızca bu ekranda tutuldu (kaydedilmedi)")
            return
        }
        try SecureStore.write(current, key: localBackupKey(did: did))
        let car = CodingBackupEntry.describe(app.vehicle)
        try CodingBackupStore.saveVerified(CodingBackupEntry(vin: vin, moduleID: module.id, moduleName: module.name,
            address: module.address, response: module.response, login: module.login, did: did.uppercased(),
            featureName: feature.label, value: current, stateLabel: feature.stateLabel(for: current), date: Date(),
            vehicle: car.vehicle, platform: car.platform))
        guard let check: [UInt8] = SecureStore.read(localBackupKey(did: did)), check == current else {
            throw OBDError.rejected("Yedek doğrulanamadı.")
        }
        localBackup = current
        app.adapter.note("YEREL YEDEK: DID \(did) · \(UDS.hex(current))")
    }

    /// Loads a persisted pre-write backup without a live read, so the "restore" affordance survives leaving and
    /// re-entering a module (and shows even offline). The read-time `restoreLocalBackupState` then reconciles it
    /// against the current value. Backups live in the keychain (device-only); any plaintext copy an older build left
    /// in UserDefaults is migrated and erased first.
    private func loadLocalBackup(did: String) {
        guard localBackup == nil else { return }
        migrateLegacyBackup(did: did)
        if let saved: [UInt8] = SecureStore.read(localBackupKey(did: did)), !saved.isEmpty {
            localBackup = saved
        }
    }

    private func restoreLocalBackupState(did: String) {
        let key = localBackupKey(did: did)
        migrateLegacyBackup(did: did)
        // The backup is shown up front by loadLocalBackup (survives re-entry, even offline). Here, once a live read
        // confirms the module already holds the backed-up value, there is nothing to restore, so drop the backup and
        // hide the button; otherwise keep it available.
        if let saved: [UInt8] = SecureStore.read(key), !saved.isEmpty {
            if saved == current { SecureStore.delete(key); localBackup = nil }
            else { localBackup = saved }
        }

        // One-time recovery for the field write made by builds that did not persist test backups. It is deliberately
        // gated by module, DID and the exact observed before/after blocks, so it cannot touch another BCM revision.
        let changed = "2A29002C180F640000000000004C0000"
        let original = "2A29002C180F64000000000000000000"
        if localBackup == nil, module.name == "CENTRAL_ELECTRONICS_09", did.uppercased() == "0566",
           UDS.hex(current) == changed, let bytes = ELM.hex(original) {
            localBackup = bytes
            try? SecureStore.write(bytes, key: key)
            app.adapter.note("YEREL YEDEK KURTARILDI: DID 0566 · saha günlüğündeki özgün değer")
        }
    }

    /// Earlier builds persisted pre-write backups in UserDefaults in the clear, where a filesystem/UserDefaults dump
    /// could read them. Move any such record into the keychain (device-only) and erase the plaintext copy.
    private func migrateLegacyBackup(did: String) {
        let key = localBackupKey(did: did)
        guard let data = UserDefaults.standard.data(forKey: key), !data.isEmpty else { return }
        try? SecureStore.write([UInt8](data), key: key)
        UserDefaults.standard.removeObject(forKey: key)
    }

    private func clearLocalBackup(did: String) {
        localBackup = nil
        SecureStore.delete(localBackupKey(did: did))
        UserDefaults.standard.removeObject(forKey: localBackupKey(did: did)) // also drop any legacy plaintext copy
        // The central original (Settings → Yedekler) is never removed by a restore; only the user deletes it.
    }

    private func backupID(did: String) -> String { "\(vin).\(module.id).\(did.uppercased())" }

    private func localBackupKey(did: String) -> String {
        "coding.backup.\(vin).\(module.id).\(did.uppercased())"
    }

    private func beginProgress(_ list: [ProgressStep]) {
        steps = list
        progressStep = 0
        if let first = list.first { app.adapter.note("İŞLEM • \(first.title)") }
    }

    private func advanceProgress(to step: Int) {
        progressStep = min(max(step, 0), max(steps.count - 1, 0))
        if steps.indices.contains(progressStep) { app.adapter.note("İŞLEM • \(steps[progressStep].title)") }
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
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    private var count: Int { from < adapter.log.count ? adapter.log.count - from : 0 }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").font(.footnote.weight(.semibold)).foregroundStyle(theme.muted)
                Text("Teknik günlük").font(.footnote.weight(.semibold)).foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: "\(count)").font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(theme.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(theme.raised.opacity(0.5), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Debug günlüğünü aç"))
    }
}

/// Full-screen, live coding transcript. Keeping one line per row makes long ELM replies readable and selectable;
/// horizontal scrolling preserves every byte instead of wrapping a frame into an ambiguous block.
private struct CodingLogViewer: View {
    @ObservedObject var adapter: Adapter
    let from: Int
    let module: String
    let feature: String
    @Environment(\.dismiss) private var dismiss
    @State private var followTail = true
    @State private var copied = false

    private var lines: [String] { from < adapter.log.count ? Array(adapter.log[from...]) : [] }
    private var exportText: String {
        (["OBDeep kodlama debug", "Modül: \(module)", "Özellik: \(feature)", "Satır: \(lines.count)",
          "(Paylaşımda güvenlik erişimi ve VIN değerleri gizlendi)", ""] + lines.map(Self.redactForShare))
            .joined(separator: "\n")
    }

    /// Masks security-access material (27 04 key, 67 03 seed) and the VIN (62 F1 90 response) in a shared/copied log.
    /// Only these command/response lines are touched — coding data blocks (e.g. 2E/62 06 00) are left intact so a
    /// shared log is still useful for diagnosis.
    private static func redactForShare(_ line: String) -> String {
        var s = line
        for pattern in [#"(?i)(→\s*27\s*04)([\s0-9A-Fa-f]*)"#, #"(?i)(←?\s*67\s*03)([\s0-9A-Fa-f]*)"#, #"(?i)(62\s*F1\s*90)([\s0-9A-Fa-f]+)"#] {
            s = s.replacingOccurrences(of: pattern, with: "$1 ••", options: .regularExpression)
        }
        return s
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text("Canlı").font(.caption.weight(.semibold))
                    Text(verbatim: "\(lines.count) satır").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button { followTail.toggle() } label: {
                        Label(followTail ? "Otomatik kaydırma açık" : "Otomatik kaydırma kapalı",
                              systemImage: followTail ? "arrow.down.to.line.compact" : "pause.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground))

                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            if lines.isEmpty {
                                Text("Günlük satırı bekleniyor…").foregroundStyle(.secondary)
                            }
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                Text(verbatim: line)
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(tint(for: line))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(index)
                            }
                        }
                        .padding(12)
                    }
                    .background(Color(.systemBackground))
                    .onAppear { scrollToTail(proxy) }
                    .onChange(of: lines.count) { _ in scrollToTail(proxy) }
                }
            }
            .navigationTitle("Kodlama Debug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = exportText
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel(Text(copied ? "Kopyalandı" : "Tümünü kopyala"))
                    ShareLink(item: exportText) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(Text("Günlüğü paylaş"))
                }
            }
        }
    }

    private func scrollToTail(_ proxy: ScrollViewProxy) {
        guard followTail, let last = lines.indices.last else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottomLeading) }
    }

    private func tint(for line: String) -> Color {
        let upper = line.uppercased()
        if line.contains("✗") || upper.contains("ERR") || upper.contains("BAŞARISIZ") { return .red }
        if upper.contains("7F") || upper.contains("UYARI") || upper.contains("ATLANDI") { return .orange }
        if line.contains("→") { return .blue }
        if line.contains("←") { return .green }
        if upper.contains("TEST") || upper.contains("YAZMA YOLU") { return .purple }
        return .primary
    }
}

/// The write-in-progress view: a premium vertical stepper. A completed step is a green check, the active step a
/// spinning accent ring, a pending step a hollow dot; a filled rail links them and a top bar tracks overall
/// progress. Plain language only, with a standing reassurance that a backup was taken. Used as a List/Form section.
struct CodingProgressCard: View {
    let subtitle: String
    let steps: [FeatureWriteSheet.ProgressStep]
    let progressStep: Int
    /// false = a free-standing card (e.g. a popup over a blurred screen) instead of a List/Form section.
    var inList = true

    var body: some View {
        if inList {
            Section {
                content
                    .padding(.vertical, 6)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }
        } else {
            content
                .padding(18)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        }
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.15))
                        Image(systemName: "cpu").font(.system(size: 20)).foregroundStyle(.tint)
                    }.frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Araca yazılıyor").font(.headline)
                        Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if !steps.isEmpty {
                        Text(verbatim: "\(min(progressStep + 1, steps.count))/\(steps.count)")
                            .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(.tint)
                    }
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2))
                        Capsule().fill(Color.accentColor).frame(width: geo.size.width * progressFraction)
                    }
                }.frame(height: 4).padding(.top, 14).padding(.bottom, inList ? 20 : 16)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        stepRow(index: index, step: step, isLast: index == steps.count - 1)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill").font(.footnote).foregroundStyle(.secondary)
                    Text("Yedek alındı · kesinti olsa bile ayarların güvende").font(.caption).foregroundStyle(.secondary)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.09)))
                .padding(.top, inList ? 18 : 14)
            }
    }

    private var progressFraction: Double {
        guard !steps.isEmpty else { return 0 }
        return (Double(progressStep) + 0.5) / Double(steps.count)
    }

    @ViewBuilder
    private func stepRow(index: Int, step: FeatureWriteSheet.ProgressStep, isLast: Bool) -> some View {
        let done = index < progressStep
        let active = index == progressStep
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                ZStack {
                    if done {
                        Circle().fill(Color.green.opacity(0.18)).frame(width: 30, height: 30)
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.green)
                    } else if active {
                        Circle().stroke(Color.accentColor.opacity(0.25), lineWidth: 3).frame(width: 30, height: 30)
                        ProgressView().controlSize(.small).tint(.accentColor)
                    } else {
                        Circle().stroke(Color.secondary.opacity(0.35), lineWidth: 1).frame(width: 30, height: 30)
                    }
                }
                .frame(width: 30, height: 30)
                if !isLast {
                    Rectangle().fill(done ? Color.green.opacity(0.5) : Color.secondary.opacity(0.22))
                        .frame(width: 2).frame(maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: step.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(active ? Color.accentColor : (done ? .primary : .secondary))
                Text(verbatim: step.detail).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            .padding(.bottom, isLast ? 0 : (inList ? 20 : 14))
            Spacer(minLength: 0)
        }
        // Each row is as tall as its text; the rail fills exactly that height (never the whole popup).
        .fixedSize(horizontal: false, vertical: true)
    }
}
