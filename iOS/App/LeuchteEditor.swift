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
    @State private var editingBlock = false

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
                if !block.isEmpty, catalog.writable {
                    Button { editingBlock = true } label: {
                        Label("Kanalı tek seferde düzenle", systemImage: "square.and.pencil")
                    }
                    .sheet(isPresented: $editingBlock, onDismiss: { Task { await read() } }) {
                        LeuchteBlockSheet(app: app, account: account, module: module, catalog: catalog, channel: channel, block: block)
                    }
                }
            }
            ForEach(sections) { section in
                let fields = section.keys.compactMap { key in catalog.fields.first(where: { $0.key == key }) }
                if !fields.isEmpty {
                    Section {
                        ForEach(fields) { field in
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
                            }.buttonStyle(.plain)
                        }
                    } header: { Text(section.title) } footer: {
                        if section.id == "raw" {
                            Text("Işık kontrolü baytları ham değer olarak yazılır. Ne yaptığından emin değilsen değiştirme.")
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: "Leuchte \(channel.index)"))
        .toolbar(.visible, for: .navigationBar)
        .refreshable { await read() }
        .task { if block.isEmpty { await read() } }
        .sheet(item: $editing, onDismiss: { Task { await read() } }) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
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
}

/// Edits the lamp type, the light functions and the brightness values of one channel together and writes them in a
/// single step: one read, one backup, one 2E, one read-back verification (server feature "leuchte:<channel>:block").
/// The raw control bytes stay in the per-field editor.
struct LeuchteBlockSheet: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    let channel: LeuchteCatalog.Channel
    /// The block as read when the sheet opened; the write starts from it only if the car still holds it.
    let block: [UInt8]
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: Int] = [:]
    @State private var loginCode = ""
    @State private var working = false
    @State private var finished = false
    @State private var message: String?

    private var editable: [LeuchteCatalog.Field] {
        catalog.fields.filter { $0.kind != "raw" && $0.byte < block.count && !($0.kind == "dir" && catalog.options(for: $0).isEmpty) }
    }

    private func original(_ field: LeuchteCatalog.Field) -> Int {
        Int(block[field.byte] & field.mask)
    }

    private func value(_ field: LeuchteCatalog.Field) -> Int { values[field.key] ?? original(field) }

    private var changes: [(field: LeuchteCatalog.Field, value: Int)] {
        editable.compactMap { field in
            guard let v = values[field.key], v != original(field) else { return nil }
            return (field, v)
        }
    }

    private var loginValue: UInt32? {
        guard module.login != nil else { return nil }
        let digits = loginCode.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isNumber) else { return nil }
        return UInt32(digits)
    }

    private func binding(_ field: LeuchteCatalog.Field) -> Binding<Int> {
        Binding(get: { value(field) }, set: { values[field.key] = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: channel.hint).font(.headline)
                        Text(verbatim: "\(channel.name) · DID \(channel.did)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text("Değiştirdiğin tüm alanlar tek yazmayla araca gönderilir; önce yedek alınır, sonra araçtan geri okunarak doğrulanır.")
                        .font(.caption).foregroundStyle(.secondary)
                    Label("Motor çalışırken de yazılabilir; araç hareketsiz olmalı. Bazı kodlamalar yalnızca motor kapalıyken uygulanır.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(editable) { field in
                    Section {
                        if field.kind == "dim" {
                            let ceiling = max(field.max ?? 100, 1)
                            HStack {
                                Slider(value: Binding(get: { Double(min(value(field), ceiling)) }, set: { values[field.key] = Int($0.rounded()) }),
                                       in: 0...Double(ceiling), step: 1)
                                Text(verbatim: "%\(Int((Double(value(field)) / Double(ceiling) * 100).rounded()))")
                                    .font(.callout.monospacedDigit()).frame(width: 52, alignment: .trailing)
                            }
                        } else {
                            Picker(selection: binding(field)) {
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
                        }
                    } header: {
                        HStack {
                            Text(verbatim: field.label)
                            if values[field.key].map({ $0 != original(field) }) == true {
                                Spacer()
                                Text("Değişti").foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if module.login != nil {
                    Section {
                        TextField("Login kodu", text: $loginCode).keyboardType(.numberPad)
                    } header: { Text("Login kodu") }
                }
                Section {
                    Button {
                        Task { await write() }
                    } label: {
                        HStack {
                            if working { ProgressView() }
                            Text(String(format: String(localized: "Yaz (%lld değişiklik)"), changes.count)).fontWeight(.semibold)
                        }
                    }
                    .disabled(working || finished || changes.isEmpty || (module.login != nil && loginValue == nil))
                    if let message {
                        Text(verbatim: message).font(.caption).foregroundStyle(finished ? Color.green : Color.orange)
                    }
                }
            }
            .navigationTitle(Text(verbatim: "Leuchte \(channel.index)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { finished ? Text("Bitti") : Text("Kapat") }.disabled(working)
                }
            }
            .interactiveDismissDisabled(working)
            .onAppear { if loginCode.isEmpty { loginCode = module.login ?? "" } }
        }
    }

    private func write() async {
        guard !working, !changes.isEmpty else { return }
        let readiness = app.codingReadiness(engineMayRun: true)
        guard case .ok(let c) = readiness else {
            if case .blocked(let reason) = readiness { message = reason }
            return
        }
        working = true
        message = nil
        defer { working = false }
        let vin = app.vehicle?.vin ?? ""
        let spec = changes.map { "\($0.field.key)=\(String(format: "%02X", $0.value))" }.joined(separator: ";")
        var operation: String?
        do {
            let current = try await app.codingRead(module: module, read: "22 \(channel.did.prefix(2)) \(channel.did.suffix(2))", did: channel.did)
            guard current == block else {
                throw OBDError.rejected(String(localized: "Kanal bu ekran açıldıktan sonra değişmiş. Kapatıp yeniden aç."))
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
            let observed = try await app.codingWrite(module: module, command: plan.command, did: channel.did,
                                                     login: loginValue, profile: plan.profile)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            if state == "verified" {
                finished = true
                message = String(localized: "Tüm değişiklikler tek seferde yazıldı ve doğrulandı.")
            } else {
                message = String(format: String(localized: "Yazma doğrulanamadı (durum: %@). Değer beklenen gibi değil."), state)
            }
        } catch {
            if let operation { _ = try? await account.confirmWrite(operation: operation, observed: nil) }
            message = error.localizedDescription
        }
    }
}
