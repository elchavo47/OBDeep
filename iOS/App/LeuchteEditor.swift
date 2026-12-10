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
        let title: LocalizedStringKey
        let range: ClosedRange<Int>
    }

    private let groups = [
        ChannelGroup(id: "front", title: "Ön aydınlatma", range: 0...17),
        ChannelGroup(id: "rear", title: "Arka aydınlatma", range: 18...29),
        ChannelGroup(id: "interior", title: "İç aydınlatma", range: 30...34),
    ]

    private func matches(_ channel: LeuchteCatalog.Channel) -> Bool {
        query.isEmpty || channel.name.localizedCaseInsensitiveContains(query) || channel.hint.localizedCaseInsensitiveContains(query)
    }

    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(symbol: "lightbulb.fill", color: theme.amber, size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Her kanal bir çıkışı yönetir: lamba tipi, hangi durumda yanacağı (A–H fonksiyonları) ve parlaklığı. Değişiklikten önce yedek alınır, yazılan değer araçtan geri okunarak doğrulanır.")
                            .font(.caption).foregroundStyle(theme.muted)
                        if !catalog.writable {
                            Label("Bu modül şu an yalnızca görüntülenebilir.", systemImage: "lock.fill")
                                .font(.caption).foregroundStyle(theme.muted)
                        }
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                ForEach(groups) { group in
                    let channels = catalog.channels.filter { group.range.contains($0.index) && matches($0) }
                    if !channels.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title).font(.footnote.weight(.semibold)).foregroundStyle(theme.muted).padding(.leading, 6)
                            VStack(spacing: 0) {
                                ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                                    NavigationLink {
                                        LeuchteChannelView(app: app, account: account, module: module, catalog: catalog, channel: channel)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(verbatim: "\(channel.index)")
                                                .font(.subheadline.monospacedDigit().weight(.bold)).foregroundStyle(theme.amber)
                                                .frame(width: 34, height: 34)
                                                .background(theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(verbatim: channel.hint).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                                                Text(verbatim: channel.name).font(.caption).foregroundStyle(theme.muted)
                                            }
                                            Spacer(minLength: 6)
                                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                                        }
                                        .padding(.horizontal, 14).padding(.vertical, 11)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    if index < channels.count - 1 {
                                        Rectangle().fill(theme.border.opacity(0.6)).frame(height: 0.5).padding(.leading, 60)
                                    }
                                }
                            }
                            .background(theme.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(theme.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Kanal ara")
        .navigationTitle("Leuchte editörü")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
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
            VStack(spacing: 14) {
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

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
    }

    private var headerCard: some View {
        card {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [theme.amber.opacity(0.85), theme.amber], startPoint: .top, endPoint: .bottom))
                    Text(verbatim: "\(channel.index)").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: channel.hint).font(.headline)
                    Text(verbatim: channel.name).font(.caption).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            if reading {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Kanal araçtan okunuyor…").font(.subheadline).foregroundStyle(theme.muted) }
                    .padding(.horizontal, 16).padding(.bottom, 14)
            } else if let problem {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: problem).font(.caption).foregroundStyle(theme.amber)
                    Button("Tekrar oku") { Task { await read() } }.font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            } else if block.isEmpty {
                Text("Araca bağlanınca kanalın mevcut ayarları burada görünür.").font(.caption).foregroundStyle(theme.muted)
                    .padding(.horizontal, 16).padding(.bottom, 14)
            } else if catalog.writable {
                HStack(spacing: 6) {
                    Image(systemName: "engine.combustion").font(.caption2.weight(.bold))
                    Text("Motor çalışırken de yazılabilir · araç hareketsiz olmalı").font(.caption2.weight(.medium))
                }
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(theme.raised.opacity(0.7), in: Capsule())
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
    }

    private func typeCard(_ type: LeuchteCatalog.Field) -> some View {
        card {
            sectionTitle(Text("Lamba"), symbol: "lightbulb.fill", color: theme.amber)
            choiceRow(type, title: String(localized: "Lamba tipi"))
                .padding(.bottom, 6)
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
        return card {
            Button {
                guard !active && !changed else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    if opened.contains(pair.id) { opened.remove(pair.id) } else { opened.insert(pair.id) }
                }
            } label: {
                HStack {
                    sectionTitle(Text(verbatim: String(format: String(localized: "Fonksiyon %@"), pair.letters)), symbol: "switch.2", color: active ? theme.accent : theme.muted)
                    Spacer()
                    if changed {
                        changedBadge.padding(.top, 14)
                    } else if !active {
                        Text("Kullanılmıyor").font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(theme.raised, in: Capsule())
                            .padding(.top, 14)
                    }
                    if !active && !changed {
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                            .rotationEffect(.degrees(open ? 180 : 0)).padding(.top, 14)
                    }
                    Spacer().frame(width: 16)
                }
                .padding(.bottom, open ? 0 : 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ForEach(Array(fns.enumerated()), id: \.element.key) { index, fn in
                    choiceRow(fn, title: String(format: String(localized: "Fonksiyon %@"), String(pair.letters.split(separator: "/")[index]).trimmingCharacters(in: .whitespaces)))
                    divider
                }
                if let dim = field(pair.dim) { dimRow(dim); divider }
                if let dir = field(pair.direction), inlineEditable(dir) { directionRow(dir) }
                Spacer().frame(height: 6)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(theme.border.opacity(0.6)).frame(height: 0.5).padding(.leading, 16)
    }

    private func sectionTitle(_ title: Text, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.caption.weight(.bold)).foregroundStyle(color)
            title.font(.footnote.weight(.semibold)).foregroundStyle(theme.muted)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
    }

    private var changedBadge: some View {
        Text("Değişti").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3).background(theme.amber, in: Capsule())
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
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: title).font(.caption).foregroundStyle(theme.muted)
                        if isChanged(field) { changedBadge }
                    }
                    Text(verbatim: label(field, value(field)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(value(field) == 0 && field.kind == "function" ? theme.muted : theme.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    diffLine(field)
                }
                Spacer(minLength: 8)
                if editable { Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(theme.muted) }
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isChanged(field) ? theme.amber.opacity(0.07) : .clear)
    }

    private func dimRow(_ field: LeuchteCatalog.Field) -> some View {
        let ceiling = max(field.max ?? 100, 1)
        let percent = Int((Double(value(field)) / Double(ceiling) * 100).rounded())
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Parlaklık").font(.caption).foregroundStyle(theme.muted)
                if isChanged(field) { changedBadge }
                Spacer()
                Text(verbatim: "%\(percent)").font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(isChanged(field) ? theme.amber : theme.text)
            }
            Slider(value: Binding(get: { Double(min(value(field), ceiling)) }, set: { values[field.key] = Int($0.rounded()) }),
                   in: 0...Double(ceiling), step: 1)
                .tint(theme.amber)
                .disabled(!editable)
            diffLine(field)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(isChanged(field) ? theme.amber.opacity(0.07) : .clear)
    }

    private func directionRow(_ field: LeuchteCatalog.Field) -> some View {
        let options = catalog.options(for: field)
        return VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Text("Karartma yönü").font(.caption).foregroundStyle(theme.muted)
            if isChanged(field) { changedBadge }
            Spacer(minLength: 12)
            Picker(selection: Binding(get: { value(field) }, set: { values[field.key] = $0 })) {
                ForEach(options, id: \.value) { option in
                    Text(verbatim: shortDirection(option)).tag(Int(option.value, radix: 16) ?? -1)
                }
            } label: { EmptyView() }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190)
            .disabled(!editable)
          }
          diffLine(field)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(isChanged(field) ? theme.amber.opacity(0.07) : .clear)
    }

    private func shortDirection(_ option: CodingOption) -> String {
        let text = option.label ?? option.value
        return text.components(separatedBy: " (").first ?? text
    }

    /// Login code prefilled from the server, folded away under "Gelişmiş" (opened by hand or after a refused access).
    private var loginCard: some View {
        card {
            Button { withAnimation(.easeOut(duration: 0.2)) { showLogin.toggle() } } label: {
                HStack {
                    Label("Gelişmiş", systemImage: "gearshape").font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                        .rotationEffect(.degrees(showLogin ? 180 : 0))
                }
                .padding(16).contentShape(Rectangle())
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
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
    }

    // MARK: write bar + progress

    /// Always visible above the home indicator: the pending changes and the write button.
    private var writeBar: some View {
        VStack(spacing: 8) {
            if let result, changes.isEmpty {
                Label(result.text, systemImage: result.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(result.ok ? theme.green : theme.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showSummary && !changes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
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
                    Text(verbatim: "Leuchte \(channel.index) · \(channel.hint)").font(.caption2).foregroundStyle(theme.muted)
                }
                .padding(12)
                .background(theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                if changes.isEmpty {
                    Text("Bir değeri değiştir, sonra yaz").font(.footnote).foregroundStyle(theme.muted)
                    Spacer()
                } else {
                    Button { withAnimation(.easeOut(duration: 0.2)) { showSummary.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text(String(format: String(localized: "%lld değişiklik"), changes.count)).font(.footnote.weight(.semibold))
                            Image(systemName: "chevron.up").font(.caption2.weight(.bold)).rotationEffect(.degrees(showSummary ? 180 : 0))
                        }
                        .foregroundStyle(theme.amber)
                        .padding(.horizontal, 12).frame(height: 46)
                        .background(theme.amber.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Değişiklik özeti"))
                    Button { withAnimation { values = [:] } } label: {
                        Image(systemName: "arrow.uturn.backward").font(.body.weight(.semibold))
                            .frame(width: 46, height: 46)
                            .background(theme.raised, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Değişiklikleri geri al"))
                }
                Button { Task { await write() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down.on.square.fill")
                        Text("Yaz")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: changes.isEmpty ? nil : .infinity)
                    .padding(.horizontal, 18).frame(height: 46)
                    .background(changes.isEmpty ? theme.muted.opacity(0.45) : theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(working || changes.isEmpty || (module.login != nil && loginValue == nil))
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(theme.border.opacity(0.6)).frame(height: 0.5) }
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
