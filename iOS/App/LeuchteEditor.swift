import SwiftUI

/// Light channel ("Leuchte") editor of an MQB central electronics module: the 35 output channels of the BCM, each with
/// its load type, light functions A–H, brightness values and raw control bytes. Every field is written through the
/// normal coding sheet (backup, server-computed write, re-read verification, rollback).
struct LeuchteEditorView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    @State private var query = ""

    private struct ChannelGroup: Identifiable {
        let id: String
        let label: String
        let range: ClosedRange<Int>
    }

    private let groups = [
        ChannelGroup(id: "front", label: String(localized: "Ön aydınlatma"), range: 0...17),
        ChannelGroup(id: "rear", label: String(localized: "Arka aydınlatma"), range: 18...29),
        ChannelGroup(id: "interior", label: String(localized: "İç aydınlatma"), range: 30...34),
    ]

    private func matches(_ channel: LeuchteCatalog.Channel) -> Bool {
        query.isEmpty || channel.name.localizedCaseInsensitiveContains(query) || channel.hint.localizedCaseInsensitiveContains(query)
    }

    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    @State private var group = "all"

    private func color(_ id: String) -> Color {
        switch id {
        case "front": return theme.amber
        case "rear": return theme.red
        default: return theme.violet
        }
    }

    private func symbol(_ id: String) -> String {
        switch id {
        case "front": return "car.front.waves.up.fill"
        case "rear": return "car.rear.fill"
        default: return "lamp.ceiling.fill"
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                CodingHero(tint: theme.amber, symbol: "lightbulb.max.fill", eyebrow: String(localized: "Leuchte editörü"),
                           title: String(localized: "Aydınlatma kanalları"),
                           subtitle: String(localized: "Her kanal bir çıkışı yönetir: lamba tipi, hangi durumda yanacağı (A–H) ve parlaklığı.")) {
                    HStack(spacing: 8) {
                        GlassChip(symbol: "square.grid.3x3.fill",
                                  text: String(format: String(localized: "%lld kanal"), catalog.channels.count))
                        GlassChip(symbol: catalog.writable ? "lock.shield.fill" : "lock.fill",
                                  text: catalog.writable ? String(localized: "Yedekli yazma") : String(localized: "Yalnız görüntüleme"))
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterChip(title: String(localized: "Tümü"), count: catalog.channels.filter(matches).count,
                                   selected: group == "all") { group = "all" }
                        ForEach(groups) { item in
                            let count = catalog.channels.filter { item.range.contains($0.index) && matches($0) }.count
                            FilterChip(title: item.label, symbol: symbol(item.id), count: count,
                                       selected: group == item.id) { group = item.id }
                        }
                    }
                    .padding(.vertical, 4).padding(.horizontal, 2)
                }
                ForEach(groups.filter { group == "all" || group == $0.id }) { item in
                    let channels = catalog.channels.filter { item.range.contains($0.index) && matches($0) }
                    if !channels.isEmpty {
                        CodingSectionTitle(title: item.label, color: color(item.id), count: channels.count)
                        ForEach(channels) { channel in
                            NavigationLink {
                                LeuchteChannelView(app: app, account: account, module: module, catalog: catalog, channel: channel)
                            } label: {
                                channelCard(channel, tint: color(item.id), symbol: symbol(item.id))
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
        }
        .background(theme.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Kanal ara")
        .navigationTitle("Leuchte editörü")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .animation(.easeOut(duration: 0.2), value: group)
    }

    private func channelCard(_ channel: LeuchteCatalog.Channel, tint: Color, symbol: String) -> some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                Text(verbatim: "\(channel.index)")
                    .font(.title3.weight(.heavy).monospacedDigit()).foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: tint.opacity(0.35), radius: 6, y: 3)
                Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                    .frame(width: 20, height: 20).background(theme.panel, in: Circle())
                    .offset(x: 5, y: 5)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: channel.hint).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    .multilineTextAlignment(.leading).lineLimit(2)
                Text(verbatim: channel.name).font(.caption.monospaced()).foregroundStyle(theme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.caption.weight(.heavy)).foregroundStyle(tint)
                .frame(width: 28, height: 28).background(tint.opacity(0.12), in: Circle())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftedCard(radius: 18)
        .contentShape(Rectangle())
    }
}

struct LeuchteChannelView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    let channel: LeuchteCatalog.Channel
    @Environment(\.colorScheme) private var scheme
    @State private var block: [UInt8] = []
    @State private var reading = false
    @State private var problem: String?
    /// Changed values per field key, edited in place and written together in one step.
    @State private var values: [String: Int] = [:]
    @State private var choosing: LeuchteCatalog.Field?
    /// Unused pairs the user opened by hand (pairs in use or with changes are always open).
    @State private var opened: Set<String> = []
    @State private var showSummary = false
    @State private var showLogin = false
    @State private var loginCode = ""
    @State private var working = false
    @State private var steps: [FeatureWriteSheet.ProgressStep] = []
    @State private var progressStep = 0
    @State private var result: (ok: Bool, text: String)?

    private var theme: Palette { Palette(night: scheme == .dark) }

    private struct Pair: Identifiable {
        let id: String
        let letters: String
        let functions: [String]
        let dim: String
        let direction: String
    }

    private let pairs = [
        Pair(id: "ab", letters: "A / B", functions: ["fa", "fb"], dim: "dab", direction: "rab"),
        Pair(id: "cd", letters: "C / D", functions: ["fc", "fd"], dim: "dcd", direction: "rcd"),
        Pair(id: "ef", letters: "E / F", functions: ["fe", "ff"], dim: "def", direction: "ref"),
        Pair(id: "gh", letters: "G / H", functions: ["fg", "fh"], dim: "dgh", direction: "rgh"),
    ]

    private var editable: Bool { catalog.writable && !block.isEmpty && !working }

    private func field(_ key: String) -> LeuchteCatalog.Field? {
        catalog.fields.first { $0.key == key && $0.byte < block.count }
    }

    /// Fields edited in place (the raw control bytes keep the single-field sheet).
    private func inlineEditable(_ field: LeuchteCatalog.Field) -> Bool {
        field.kind != "raw" && field.byte < block.count && !(field.kind == "dir" && catalog.options(for: field).isEmpty)
    }

    private func original(_ field: LeuchteCatalog.Field) -> Int { Int(block[field.byte] & field.mask) }
    private func value(_ field: LeuchteCatalog.Field) -> Int { values[field.key] ?? original(field) }
    private func isChanged(_ field: LeuchteCatalog.Field) -> Bool { values[field.key].map { $0 != original(field) } == true }

    private var changes: [(field: LeuchteCatalog.Field, value: Int)] {
        catalog.fields.compactMap { field in
            guard inlineEditable(field), let v = values[field.key], v != original(field) else { return nil }
            return (field, v)
        }
    }

    private var loginValue: UInt32? {
        guard module.login != nil else { return nil }
        let digits = loginCode.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isNumber) else { return nil }
        return UInt32(digits)
    }

    private func label(_ field: LeuchteCatalog.Field, _ value: Int) -> String {
        let hex = String(format: "%02X", value)
        return catalog.options(for: field).first { $0.value.uppercased() == hex }?.label
            ?? String(format: String(localized: "Bilinmeyen değer (0x%@)"), hex)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                headerCard
                if !block.isEmpty {
                    if let type = field("type") { typeCard(type) }
                    ForEach(pairs) { pair in pairCard(pair) }
                    if module.login != nil && catalog.writable { loginCard }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(theme.background.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { if catalog.writable && !block.isEmpty { writeBar } }
        .overlay { if working { progressOverlay } }
        .animation(.easeOut(duration: 0.2), value: working)
        .animation(.easeOut(duration: 0.2), value: changes.count)
        .navigationTitle(Text(verbatim: "Leuchte \(channel.index)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(working)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await read() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(reading || working || !changes.isEmpty || !app.connected)
                    .accessibilityLabel(Text("Tekrar oku"))
            }
        }
        .task {
            if loginCode.isEmpty { loginCode = module.login ?? "" }
            if block.isEmpty { await read() }
        }
        .sheet(item: $choosing) { field in
            LeuchteOptionPicker(title: field.label, options: catalog.options(for: field), selected: value(field),
                                original: original(field)) { values[field.key] = $0 }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: cards

    private func card<Content: View>(highlight: Color? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liftedCard(radius: 22, highlight: highlight)
    }

    private var headerCard: some View {
        CodingHero(tint: theme.amber, badge: "\(channel.index)", eyebrow: "Leuchte \(channel.index)",
                   title: channel.hint, subtitle: channel.name) {
            VStack(alignment: .leading, spacing: 10) {
                if reading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Kanal araçtan okunuyor…").font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.white.opacity(0.18), in: Capsule())
                } else if let problem {
                    Text(verbatim: problem).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button { Task { await read() } } label: {
                        Label("Tekrar oku", systemImage: "arrow.clockwise").font(.caption.weight(.bold))
                            .foregroundStyle(theme.amber)
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.white, in: Capsule())
                    }
                    .buttonStyle(PressScale())
                } else if block.isEmpty {
                    GlassChip(symbol: "antenna.radiowaves.left.and.right.slash", text: String(localized: "Araca bağlanınca okunur"))
                } else {
                    HStack(spacing: 8) {
                        let used = pairs.filter { pair in pair.functions.compactMap(field).contains { value($0) != 0 } }.count
                        GlassChip(symbol: "switch.2", text: String(format: String(localized: "%lld/4 fonksiyon çifti"), used))
                        if catalog.writable {
                            GlassChip(symbol: "engine.combustion", text: String(localized: "Rölantide yazılabilir"))
                        } else {
                            GlassChip(symbol: "lock.fill", text: String(localized: "Yalnız görüntüleme"))
                        }
                    }
                }
            }
        }
    }

    private func typeCard(_ type: LeuchteCatalog.Field) -> some View {
        card(highlight: isChanged(type) ? theme.amber : nil) {
            cardTitle(Text("Lamba"), symbol: "lightbulb.fill", color: theme.amber, detail: nil)
            choiceRow(type, title: String(localized: "Lamba tipi"))
        }
    }

    private func pairFields(_ pair: Pair) -> [LeuchteCatalog.Field] {
        (pair.functions + [pair.dim, pair.direction]).compactMap(field)
    }

    /// A pair is shown open when it drives something, has a pending change, or the user opened it; an unused pair
    /// is a single collapsed line ("E / F · kullanılmıyor").
    private func pairCard(_ pair: Pair) -> some View {
        let fns = pair.functions.compactMap(field)
        let active = fns.contains { value($0) != 0 }
        let changed = pairFields(pair).contains(where: isChanged)
        let open = active || changed || opened.contains(pair.id)
        let tint = active ? theme.accent : theme.muted
        return card(highlight: changed ? theme.amber : nil) {
            Button {
                guard !active && !changed else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    if opened.contains(pair.id) { opened.remove(pair.id) } else { opened.insert(pair.id) }
                }
            } label: {
                HStack(spacing: 12) {
                    Text(verbatim: pair.letters.replacingOccurrences(of: " ", with: ""))
                        .font(.subheadline.weight(.heavy)).foregroundStyle(active ? .white : theme.muted)
                        .frame(width: 46, height: 40)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .topLeading, endPoint: .bottomTrailing))
                            } else {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.raised)
                            }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: String(format: String(localized: "Fonksiyon %@"), pair.letters))
                            .font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
                        Text(verbatim: active ? pairSummary(pair) : String(localized: "Kullanılmıyor"))
                            .font(.caption).foregroundStyle(tint).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if changed { changedBadge }
                    if !active && !changed {
                        Image(systemName: "chevron.down").font(.caption.weight(.heavy)).foregroundStyle(theme.muted)
                            .frame(width: 28, height: 28).background(theme.raised, in: Circle())
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(fns.enumerated()), id: \.element.key) { index, fn in
                    choiceRow(fn, title: String(format: String(localized: "Fonksiyon %@"), String(pair.letters.split(separator: "/")[index]).trimmingCharacters(in: .whitespaces)))
                }
                if let dim = field(pair.dim) { dimRow(dim) }
                if let dir = field(pair.direction), inlineEditable(dir) { directionRow(dir) }
            }
        }
    }

    /// "%60 · Kısa far" — brightness and the functions in use, for a pair's header line.
    private func pairSummary(_ pair: Pair) -> String {
        var parts: [String] = []
        if let dim = field(pair.dim) { parts.append(display(dim, value(dim))) }
        for fn in pair.functions.compactMap(field) where value(fn) != 0 { parts.append(shortTitle(fn, label: label(fn, value(fn)))) }
        return parts.joined(separator: " · ")
    }

    private func shortTitle(_ field: LeuchteCatalog.Field, label: String) -> String {
        label.components(separatedBy: " (").first ?? label
    }

    private func cardTitle(_ title: Text, symbol: String, color: Color, detail: String?) -> some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 34)
            title.font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
            Spacer()
            if let detail { Text(verbatim: detail).font(.caption).foregroundStyle(theme.muted) }
        }
    }

    private var changedBadge: some View {
        Label("Değişti", systemImage: "pencil").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4).background(theme.amber, in: Capsule())
    }

    /// Background of an editable tile: amber when it holds a pending change.
    private func tile<Content: View>(_ changed: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(changed ? theme.amber.opacity(0.1) : theme.raised.opacity(0.55),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(changed ? theme.amber.opacity(0.55) : .clear, lineWidth: 1).allowsHitTesting(false))
    }

    /// The value of a field in plain words: a list label, a brightness percentage or a direction.
    private func display(_ field: LeuchteCatalog.Field, _ value: Int) -> String {
        if field.kind == "dim" {
            let ceiling = max(field.max ?? 100, 1)
            return "%\(Int((Double(value) / Double(ceiling) * 100).rounded()))"
        }
        if field.kind == "dir", let option = catalog.options(for: field).first(where: { Int($0.value, radix: 16) == value }) {
            return shortDirection(option)
        }
        return label(field, value)
    }

    /// "Eski: %28 → Yeni: %0" under a changed row.
    @ViewBuilder private func diffLine(_ field: LeuchteCatalog.Field) -> some View {
        if isChanged(field) {
            HStack(spacing: 6) {
                Text(String(format: String(localized: "Eski: %@"), display(field, original(field)))).strikethrough().foregroundStyle(theme.muted)
                Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(theme.amber)
                Text(String(format: String(localized: "Yeni: %@"), display(field, value(field)))).fontWeight(.semibold).foregroundStyle(theme.amber)
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    /// Short field name for the change summary ("Işık fonksiyonu G", "Parlaklık G/H").
    private func shortTitle(_ field: LeuchteCatalog.Field) -> String {
        field.label.components(separatedBy: " (").first ?? field.label
    }

    /// A list field (type / function): its current label, tapping opens a searchable picker.
    private func choiceRow(_ field: LeuchteCatalog.Field, title: String) -> some View {
        Button { if editable { choosing = field } } label: {
            tile(isChanged(field)) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                            if isChanged(field) { changedBadge }
                        }
                        Text(verbatim: label(field, value(field)))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(value(field) == 0 && field.kind == "function" ? theme.muted : theme.text)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        diffLine(field)
                    }
                    Spacer(minLength: 8)
                    if editable {
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.bold)).foregroundStyle(theme.accent)
                            .frame(width: 28, height: 28).background(theme.accent.opacity(0.12), in: Circle())
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    private func dimRow(_ field: LeuchteCatalog.Field) -> some View {
        let ceiling = max(field.max ?? 100, 1)
        let percent = Int((Double(value(field)) / Double(ceiling) * 100).rounded())
        return tile(isChanged(field)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "sun.max.fill").font(.caption.weight(.bold)).foregroundStyle(theme.amber)
                    Text("Parlaklık").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                    if isChanged(field) { changedBadge }
                    Spacer()
                    Text(verbatim: "%\(percent)").font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(isChanged(field) ? theme.amber : theme.text)
                        .contentTransition(.numericText())
                }
                HStack(spacing: 10) {
                    Image(systemName: "sun.min").font(.caption).foregroundStyle(theme.muted)
                    Slider(value: Binding(get: { Double(min(value(field), ceiling)) }, set: { values[field.key] = Int($0.rounded()) }),
                           in: 0...Double(ceiling), step: 1)
                        .tint(theme.amber)
                        .disabled(!editable)
                    Image(systemName: "sun.max").font(.caption).foregroundStyle(theme.muted)
                }
                diffLine(field)
            }
        }
    }

    private func directionRow(_ field: LeuchteCatalog.Field) -> some View {
        let options = catalog.options(for: field)
        return tile(isChanged(field)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down").font(.caption.weight(.bold)).foregroundStyle(theme.accent)
                    Text("Karartma yönü").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                    if isChanged(field) { changedBadge }
                }
                HStack(spacing: 4) {
                    ForEach(options, id: \.value) { option in
                        let code = Int(option.value, radix: 16) ?? -1
                        let selected = value(field) == code
                        Button { withAnimation(.easeOut(duration: 0.15)) { values[field.key] = code } } label: {
                            Text(verbatim: shortDirection(option)).font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected ? .white : theme.text)
                                .frame(maxWidth: .infinity).padding(.vertical, 9)
                                .background {
                                    if selected {
                                        Capsule().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing))
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!editable)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(theme.panel, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.border, lineWidth: 0.75))
                diffLine(field)
            }
        }
    }

    private func shortDirection(_ option: CodingOption) -> String {
        let text = option.label ?? option.value
        return text.components(separatedBy: " (").first ?? text
    }

    /// Login code prefilled from the server, folded away under "Gelişmiş" (opened by hand or after a refused access).
    private var loginCard: some View {
        card {
            Button { withAnimation(.easeOut(duration: 0.2)) { showLogin.toggle() } } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: "gearshape.fill", color: theme.muted, size: 34)
                    Text("Gelişmiş").font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.heavy)).foregroundStyle(theme.muted)
                        .frame(width: 28, height: 28).background(theme.raised, in: Circle())
                        .rotationEffect(.degrees(showLogin ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showLogin {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(theme.accent)
                    Text("Login kodu").font(.subheadline)
                    Spacer()
                    TextField("Login kodu", text: $loginCode)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .font(.subheadline.monospacedDigit()).frame(maxWidth: 120)
                }
                .padding(12)
                .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: write bar + progress

    /// Always visible above the home indicator: a floating bar with the pending changes and the write button.
    private var writeBar: some View {
        VStack(spacing: 10) {
            if let result, changes.isEmpty {
                Label(result.text, systemImage: result.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(result.ok ? theme.green : theme.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showSummary && !changes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(changes, id: \.field.key) { change in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: shortTitle(change.field)).font(.caption.weight(.semibold)).foregroundStyle(theme.text)
                            Spacer(minLength: 8)
                            Text(verbatim: display(change.field, original(change.field))).font(.caption).foregroundStyle(theme.muted).strikethrough()
                            Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(theme.amber)
                            Text(verbatim: display(change.field, change.value)).font(.caption.weight(.semibold)).foregroundStyle(theme.amber)
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .padding(12)
                .background(theme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                if changes.isEmpty {
                    Label("Bir değeri değiştir, sonra yaz", systemImage: "hand.tap.fill").font(.footnote).foregroundStyle(theme.muted)
                    Spacer()
                } else {
                    Button { withAnimation(.easeOut(duration: 0.2)) { showSummary.toggle() } } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: "\(changes.count)").font(.subheadline.weight(.heavy).monospacedDigit())
                                .foregroundStyle(.white).frame(width: 24, height: 24).background(theme.amber, in: Circle())
                            Image(systemName: "chevron.up").font(.caption2.weight(.bold)).rotationEffect(.degrees(showSummary ? 180 : 0))
                        }
                        .foregroundStyle(theme.amber)
                        .padding(.horizontal, 10).frame(height: 50)
                        .background(theme.amber.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(Text("Değişiklik özeti"))
                    Button { withAnimation { values = [:] } } label: {
                        Image(systemName: "arrow.uturn.backward").font(.body.weight(.semibold)).foregroundStyle(theme.text)
                            .frame(width: 50, height: 50)
                            .background(theme.raised, in: Circle())
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(Text("Değişiklikleri geri al"))
                }
                Button { Task { await write() } } label: {
                    GradientCapsuleLabel(title: "Yaz", symbol: "square.and.arrow.down.on.square.fill",
                                         enabled: !(working || changes.isEmpty || (module.login != nil && loginValue == nil)), height: 50)
                        .frame(maxWidth: changes.isEmpty ? 130 : .infinity)
                }
                .buttonStyle(PressScale())
                .disabled(working || changes.isEmpty || (module.login != nil && loginValue == nil))
            }
        }
        .floatingActionBar()
    }

    private var progressOverlay: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            Color.black.opacity(scheme == .dark ? 0.35 : 0.22).ignoresSafeArea()
            CodingProgressCard(subtitle: "Leuchte \(channel.index) · \(channel.hint)", steps: steps,
                               progressStep: progressStep, inList: false)
                .padding(.horizontal, 28)
                .frame(maxWidth: 420)
        }
        .transition(.opacity)
    }

    // MARK: actions

    private func read() async {
        guard app.connected, !reading else { return }
        reading = true
        problem = nil
        defer { reading = false }
        do {
            block = try await app.codingRead(module: module, read: "22 \(channel.did.prefix(2)) \(channel.did.suffix(2))", did: channel.did)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func advance(to step: Int) {
        progressStep = min(max(step, 0), max(steps.count - 1, 0))
        if steps.indices.contains(progressStep) { app.adapter.note("İŞLEM • \(steps[progressStep].title)") }
    }

    /// One read, one backup, one 2E, one read-back verification (server feature "leuchte:<channel>:block").
    private func write() async {
        guard !working, !changes.isEmpty else { return }
        let readiness = app.codingReadiness(engineMayRun: true)
        guard case .ok(let c) = readiness else {
            if case .blocked(let reason) = readiness { result = (false, reason) }
            return
        }
        steps = [
            .init(title: String(localized: "Güvenli hazırlık"), detail: String(localized: "Yedek alınıyor ve doğrulanıyor")),
            .init(title: String(localized: "Araca yazma"), detail: String(format: String(localized: "%lld değişiklik tek seferde gönderiliyor"), changes.count)),
            .init(title: String(localized: "Doğrulama"), detail: String(localized: "Değer araçtan onaylanıyor")),
        ]
        progressStep = 0
        result = nil
        withAnimation { working = true }
        defer { withAnimation { working = false } }
        app.adapter.note("İŞLEM • \(steps[0].title)")
        let vin = app.codingVIN
        let spec = changes.map { "\($0.field.key)=\(String(format: "%02X", $0.value))" }.joined(separator: ";")
        var operation: String?
        do {
            let current = try await app.codingRead(module: module, read: "22 \(channel.did.prefix(2)) \(channel.did.suffix(2))", did: channel.did)
            guard current == block else {
                throw OBDError.rejected(String(localized: "Kanal okunduktan sonra değişmiş. Değişiklikleri geri alıp yeniden dene."))
            }
            // The backup must be stored before any physical write; a failure here aborts.
            if !app.emulated { // the ECU emulator is not a car: nothing of it is stored as a backup
                let car = CodingBackupEntry.describe(app.vehicle)
                try CodingBackupStore.saveVerified(CodingBackupEntry(vin: vin, moduleID: module.id, moduleName: module.name,
                    address: module.address, response: module.response, login: module.login, did: channel.did.uppercased(),
                    featureName: "Leuchte \(channel.index) · \(channel.hint)", value: current, stateLabel: nil, date: Date(),
                    vehicle: car.vehicle, platform: car.platform))
            }
            let id = await app.codingIdentity(module: module)
            let plan = try await account.prepareWrite(module: module.id, feature: "leuchte:\(channel.index):block", value: spec,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm,
                                                      millivolts: c.millivolts, part: id?.part, dataset: id?.dataset)
            operation = plan.operation
            advance(to: 1)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: channel.did,
                                                     login: loginValue, profile: plan.profile)
            advance(to: 2)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            if state == "verified", !app.emulated {
                CodingBackupStore.attach(operation: plan.operation, id: "\(vin).\(module.id).\(channel.did.uppercased())", before: current)
            }
            block = observed
            if state == "verified" {
                values = [:]
                result = (true, String(localized: "Tüm değişiklikler tek seferde yazıldı ve doğrulandı."))
            } else {
                result = (false, String(format: String(localized: "Yazma doğrulanamadı (durum: %@). Değer beklenen gibi değil."), state))
            }
        } catch {
            if let operation { _ = try? await account.confirmWrite(operation: operation, observed: nil) }
            if error is Session.CodingAccessError { showLogin = true }
            result = (false, error.localizedDescription)
        }
    }
}

/// A searchable list of a Leuchte field's options (load types, light functions); the choice is applied in place.
struct LeuchteOptionPicker: View {
    let title: String
    let options: [CodingOption]
    let selected: Int
    let original: Int
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [CodingOption] {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return options }
        return options.filter { ($0.label ?? "").localizedCaseInsensitiveContains(term) || $0.value.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !options.contains(where: { Int($0.value, radix: 16) == original }) && query.isEmpty {
                    row(String(format: String(localized: "Bilinmeyen değer (0x%@)"), String(format: "%02X", original)), code: original)
                }
                ForEach(filtered, id: \.value) { option in
                    row(option.label ?? option.value, code: Int(option.value, radix: 16) ?? -1)
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ara")
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } }
            }
        }
    }

    private func row(_ text: String, code: Int) -> some View {
        Button {
            onPick(code)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: String(format: "%02X", max(code, 0)))
                    .font(.caption.monospaced().weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .leading)
                Text(verbatim: text).foregroundStyle(.primary)
                Spacer()
                if code == original && code != selected {
                    Text("Araçtaki").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                if code == selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
