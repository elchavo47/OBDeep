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

    var body: some View {
        List {
            Section {
                Label {
                    Text("Her kanal bir çıkışı yönetir: lamba tipi, hangi durumda yanacağı (A–H fonksiyonları) ve parlaklığı. Değişiklikten önce yedek alınır, yazılan değer araçtan geri okunarak doğrulanır.")
                        .font(.caption).foregroundStyle(.secondary)
                } icon: { Image(systemName: "lightbulb.fill").foregroundStyle(.tint) }
                Label("Leuchte ayarları motor çalışırken de yazılabilir; araç hareketsiz olmalı. Bazı kodlamalar ise yalnızca motor kapalıyken (kontak açık) uygulanır.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                if !catalog.writable {
                    Label("Bu modül şu an yalnızca görüntülenebilir.", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(groups) { group in
                let channels = catalog.channels.filter { group.range.contains($0.index) && matches($0) }
                if !channels.isEmpty {
                    Section {
                        ForEach(channels) { channel in
                            NavigationLink {
                                LeuchteChannelView(app: app, account: account, module: module, catalog: catalog, channel: channel)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(verbatim: "\(channel.index)")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(Color.accentColor.opacity(0.15)))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: channel.hint).font(.subheadline.weight(.semibold))
                                        Text(verbatim: channel.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: { Text(group.title) }
                }
            }
        }
        .searchable(text: $query, prompt: "Kanal ara")
        .navigationTitle("Leuchte editörü")
        .toolbar(.visible, for: .navigationBar)
    }
}

/// One channel: reads its data block once, shows every field's current value, and opens the write sheet for a field.
struct LeuchteChannelView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    let channel: LeuchteCatalog.Channel
    @State private var block: [UInt8] = []
    @State private var reading = false
    @State private var problem: String?
    @State private var editing: CodingFeature?
    /// Changed values per field key, edited in place and written together in one step.
    @State private var values: [String: Int] = [:]
    @State private var loginCode = ""
    @State private var working = false
    @State private var steps: [FeatureWriteSheet.ProgressStep] = []
    @State private var progressStep = 0
    @State private var result: (ok: Bool, text: String)?

    /// The channel is always editable in place once its block is read (and the server allows writes).
    private var editMode: Bool { catalog.writable && !block.isEmpty }

    private struct FieldGroup: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let keys: [String]
    }

    private let sections = [
        FieldGroup(id: "main", title: "Temel", keys: ["type", "fa", "fb", "dab", "rab"]),
        FieldGroup(id: "cd", title: "Fonksiyon C / D", keys: ["fc", "fd", "dcd", "rcd"]),
        FieldGroup(id: "ef", title: "Fonksiyon E / F", keys: ["fe", "ff", "def", "ref"]),
        FieldGroup(id: "gh", title: "Fonksiyon G / H", keys: ["fg", "fh", "dgh", "rgh"]),
        FieldGroup(id: "raw", title: "Gelişmiş (ham baytlar)", keys: ["ca", "cb", "cc"]),
    ]

    /// Fields the in-place editor changes (the raw control bytes stay in the per-field editor).
    private func inlineEditable(_ field: LeuchteCatalog.Field) -> Bool {
        field.kind != "raw" && field.byte < block.count && !(field.kind == "dir" && catalog.options(for: field).isEmpty)
    }

    private func original(_ field: LeuchteCatalog.Field) -> Int { Int(block[field.byte] & field.mask) }
    private func value(_ field: LeuchteCatalog.Field) -> Int { values[field.key] ?? original(field) }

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

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: channel.hint).font(.title3.weight(.semibold))
                    Text(verbatim: "\(channel.name) · DID \(channel.did)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                if reading {
                    HStack(spacing: 10) { ProgressView(); Text("Kanal araçtan okunuyor…").font(.subheadline).foregroundStyle(.secondary) }
                } else if let problem {
                    Text(verbatim: problem).font(.caption).foregroundStyle(.orange)
                    Button("Tekrar oku") { Task { await read() } }
                } else if block.isEmpty {
                    Text("Araca bağlanınca kanalın mevcut ayarları burada görünür.").font(.caption).foregroundStyle(.secondary)
                }
                if editMode {
                    Text("Değiştirdiğin tüm alanlar tek yazmayla araca gönderilir; önce yedek alınır, sonra araçtan geri okunarak doğrulanır.")
                        .font(.caption).foregroundStyle(.secondary)
                    Label("Motor çalışırken de yazılabilir; araç hareketsiz olmalı. Bazı kodlamalar yalnızca motor kapalıyken uygulanır.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(sections) { section in
                let fields = section.keys.compactMap { key in catalog.fields.first(where: { $0.key == key }) }
                if !fields.isEmpty {
                    Section {
                        ForEach(fields) { field in
                            if editMode && inlineEditable(field) {
                                inlineRow(field)
                            } else {
                                displayRow(field)
                            }
                        }
                    } header: { Text(section.title) } footer: {
                        if section.id == "raw" {
                            Text("Işık kontrolü baytları ham değer olarak yazılır. Ne yaptığından emin değilsen değiştirme.")
                        }
                    }
                }
            }
            if editMode {
                if module.login != nil {
                    Section {
                        TextField("Login kodu", text: $loginCode).keyboardType(.numberPad)
                    } header: { Text("Login kodu") }
                }
                Section {
                    Button {
                        Task { await write() }
                    } label: {
                        Text(String(format: String(localized: "Yaz (%lld değişiklik)"), changes.count))
                            .fontWeight(.semibold).frame(maxWidth: .infinity)
                    }
                    .disabled(working || changes.isEmpty || (module.login != nil && loginValue == nil))
                    if let result, !working {
                        Label(result.text, systemImage: result.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundStyle(result.ok ? Color.green : Color.orange)
                    }
                    if !changes.isEmpty {
                        Button("Değişiklikleri geri al", role: .cancel) { withAnimation { values = [:] } }
                            .frame(maxWidth: .infinity)
                            .disabled(working)
                    }
                }
            }
        }
        .blur(radius: working ? 3 : 0)
        .overlay {
            // The write progress as a popup over the dimmed, blurred channel, wherever the list is scrolled.
            if working {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    CodingProgressCard(subtitle: "Leuchte \(channel.index) · \(channel.hint)", steps: steps,
                                       progressStep: progressStep, inList: false)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: 460)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .navigationTitle(Text(verbatim: "Leuchte \(channel.index)"))
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(working)
        .refreshable { if changes.isEmpty && !working { await read() } }
        .task {
            if loginCode.isEmpty { loginCode = module.login ?? "" }
            if block.isEmpty { await read() }
        }
        .sheet(item: $editing, onDismiss: { Task { await read() } }) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
    }

    /// A field as read from the car; tapping opens the single-field write sheet.
    private func displayRow(_ field: LeuchteCatalog.Field) -> some View {
        Button { editing = catalog.feature(channel: channel, field: field) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: field.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(verbatim: block.isEmpty ? "—" : catalog.valueText(field, in: block))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: catalog.writable ? "slider.horizontal.3" : "eye").foregroundStyle(.tint)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(working)
    }

    /// A field edited in place: a menu for lists, a slider for brightness, with a "changed" marker.
    private func inlineRow(_ field: LeuchteCatalog.Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: field.label).font(.subheadline.weight(.semibold))
                if values[field.key].map({ $0 != original(field) }) == true {
                    Spacer()
                    Text("Değişti").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
            }
            if field.kind == "dim" {
                let ceiling = max(field.max ?? 100, 1)
                HStack {
                    Slider(value: Binding(get: { Double(min(value(field), ceiling)) }, set: { values[field.key] = Int($0.rounded()) }),
                           in: 0...Double(ceiling), step: 1)
                    Text(verbatim: "%\(Int((Double(value(field)) / Double(ceiling) * 100).rounded()))")
                        .font(.callout.monospacedDigit()).frame(width: 52, alignment: .trailing)
                }
            } else {
                Picker(selection: Binding(get: { value(field) }, set: { values[field.key] = $0 })) {
                    let options = catalog.options(for: field)
                    if !options.contains(where: { Int($0.value, radix: 16) == original(field) }) {
                        Text(verbatim: String(format: String(localized: "Bilinmeyen değer (0x%@)"), String(format: "%02X", original(field))))
                            .tag(original(field))
                    }
                    ForEach(options, id: \.value) { option in
                        Text(verbatim: option.label ?? option.value).tag(Int(option.value, radix: 16) ?? -1)
                    }
                } label: { EmptyView() }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
        .disabled(working)
        .padding(.vertical, 2)
    }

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
        let vin = app.vehicle?.vin ?? ""
        let spec = changes.map { "\($0.field.key)=\(String(format: "%02X", $0.value))" }.joined(separator: ";")
        var operation: String?
        do {
            let current = try await app.codingRead(module: module, read: "22 \(channel.did.prefix(2)) \(channel.did.suffix(2))", did: channel.did)
            guard current == block else {
                throw OBDError.rejected(String(localized: "Kanal okunduktan sonra değişmiş. Değişiklikleri geri alıp yeniden dene."))
            }
            // The backup must be stored before any physical write; a failure here aborts.
            try CodingBackupStore.saveVerified(CodingBackupEntry(vin: vin, moduleID: module.id, moduleName: module.name,
                address: module.address, response: module.response, login: module.login, did: channel.did.uppercased(),
                featureName: "Leuchte \(channel.index) · \(channel.hint)", value: current, stateLabel: nil, date: Date()))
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
            block = observed
            if state == "verified" {
                values = [:]
                result = (true, String(localized: "Tüm değişiklikler tek seferde yazıldı ve doğrulandı."))
            } else {
                result = (false, String(format: String(localized: "Yazma doğrulanamadı (durum: %@). Değer beklenen gibi değil."), state))
            }
        } catch {
            if let operation { _ = try? await account.confirmWrite(operation: operation, observed: nil) }
            result = (false, error.localizedDescription)
        }
    }
}
