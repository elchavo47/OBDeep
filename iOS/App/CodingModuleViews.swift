import SwiftUI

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
    @State private var identity: (part: String?, dataset: String?)?
    @State private var identifying = false

    var body: some View {
        List {
            identitySection
            if let problem { Text(problem).foregroundStyle(.orange) }
            ForEach(features.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || ($0.detail ?? "").localizedCaseInsensitiveContains(query) }) { feature in
                Button { if feature.writable { editing = feature } } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: feature.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            if let detail = feature.detail, !detail.isEmpty {
                                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                FitBadge(fit: feature.fit)
                                if let category = feature.category, let label = categories[category]?.label {
                                    Text(verbatim: label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                }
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
        .task {
            guard features.isEmpty else { return }
            identifying = true
            identity = await app.codingIdentity(module: module)
            identifying = false
            await load(0)
        }
        .sheet(item: $editing) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
    }

    /// Which module variant is in the car; with it the server puts matching settings first and leaves out the rest.
    @ViewBuilder private var identitySection: some View {
        Section {
            if identifying {
                HStack(spacing: 10) { ProgressView(); Text("Modül sürümü araçtan okunuyor…").font(.subheadline).foregroundStyle(.secondary) }
            } else if let part = identity?.part {
                VStack(alignment: .leading, spacing: 4) {
                    Label { Text(verbatim: part + (identity?.dataset.map { " · " + $0 } ?? "")).font(.subheadline.monospaced().weight(.semibold)) }
                        icon: { Image(systemName: "cpu").foregroundStyle(.green) }
                    Text("Aracındaki modüle uygun ayarlar en üstte. Başka modül sürümleri için yazılmış ayarlar gösterilmez.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Label {
                    Text(app.connected ? "Modül sürümü okunamadı; ayarların hepsi gösteriliyor." : "Araca bağlanınca uygulama modül sürümünü okur ve aracına uygun ayarları ayırır.")
                        .font(.caption).foregroundStyle(.secondary)
                } icon: { Image(systemName: "info.circle").foregroundStyle(.secondary) }
            }
        }
    }

    private func load(_ next: Int) async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let result = try await account.features(module: module.id, page: next, part: identity?.part, dataset: identity?.dataset)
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
    @State private var lastOperation: String?
    @State private var message: String?
    @State private var loginCode = ""
    @State private var logStart: Int?
    var theme: Palette { Palette(night: scheme == .dark) }

    enum Phase { case reading, ready, working, done, failed }

    /// The module asks for a VAG login code before writing; it comes prefilled with the known code.
    private var needsLogin: Bool { module.login != nil }
    private var loginValue: UInt32? {
        guard needsLogin else { return nil }
        let digits = loginCode.trimmingCharacters(in: .whitespaces)
        guard (1...6).contains(digits.count), digits.allSatisfy(\.isNumber) else { return nil }
        return UInt32(digits)
    }
    private var loginValid: Bool { !needsLogin || loginValue != nil }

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
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: feature.label).font(.title3.weight(.semibold))
                        if let detail = feature.detail, !detail.isEmpty {
                            Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
                        }
                        FitBadge(fit: feature.fit)
                    }
                    .padding(.vertical, 4)
                }
                switch phase {
                case .reading:
                    statusRow("Araçtan mevcut değer okunuyor…", spinning: true)
                case .ready:
                    Section {
                        valueCompareRow
                        if options.isEmpty {
                            Text("Bu özellik için seçenek yok.").foregroundStyle(.secondary)
                        } else if options.count <= 3 {
                            Picker("", selection: $choice) {
                                ForEach(options, id: \.value) { Text(verbatim: $0.label ?? $0.value).tag($0.value) }
                            }.pickerStyle(.segmented).labelsHidden()
                        } else {
                            Picker("Yeni", selection: $choice) {
                                ForEach(options, id: \.value) { Text(verbatim: $0.label ?? $0.value).tag($0.value) }
                            }.pickerStyle(.menu)
                        }
                    } header: { Text("Değer") }
                    if needsLogin {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "key.fill").foregroundStyle(.tint)
                                TextField("Login kodu", text: $loginCode)
                                    .keyboardType(.numberPad)
                                    .font(.body.monospacedDigit())
                                    .onChange(of: loginCode) { value in
                                        let digits = String(value.filter(\.isNumber).prefix(6))
                                        if digits != value { loginCode = digits }
                                    }
                            }
                        } header: { Text("Login kodu") } footer: {
                            Text("Modülün güvenlik erişimi bu kodla açılır. Bilinen kod hazır geldi; araç farklı bir kod istiyorsa değiştir.")
                        }
                    }
                    Section {
                        Button { Task { await write() } } label: {
                            Label("Araca yaz", systemImage: "square.and.arrow.down.on.square.fill")
                                .fontWeight(.semibold).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(choice.isEmpty || !loginValid)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Yazmadan önce yedek alınır. Yazılamazsa ya da araç reddederse değer değişmez.", systemImage: "arrow.uturn.backward")
                            if feature.fit == "unknown" || feature.fit == nil {
                                Label("Bu ayar senin modül sürümünde doğrulanmadı. Yazdıktan sonra aracı kontrol et; gerekirse geri al.", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }.font(.caption)
                    }
                    Section {
                        Button { Task { await writeTest(.nativeReadFirst) } } label: {
                            Label("Native ELM ile yaz", systemImage: "cpu")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { Task { await writeTest(.manualReadFirst) } } label: {
                            Label("Manuel ISO-TP · Okuma önce", systemImage: "point.3.connected.trianglepath.dotted")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button { Task { await writeTest(.manualDirect) } } label: {
                            Label("Manuel ISO-TP · Temiz direkt", systemImage: "bolt.horizontal.fill")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } header: {
                        Text("Test yazma modları")
                    } footer: {
                        Text("Bunlar otomatik yöntemi değiştirmez. Her düğme sabit bir oturum ve taşıma sırası dener; sonucu Kodlama günlüğünden karşılaştırabilirsin.")
                    }
                    .disabled(choice.isEmpty || !loginValid)
                case .working:
                    statusRow("Yazılıyor ve doğrulanıyor…", spinning: true)
                case .done:
                    resultRow(message ?? "Yazıldı ve doğrulandı.", icon: "checkmark.seal.fill", tint: .green)
                    if lastOperation != nil {
                        Section { Button("Eski değere geri dön") { Task { await restore() } } }
                    }
                case .failed:
                    resultRow(message ?? "İşlem başarısız.", icon: "exclamationmark.triangle.fill", tint: .orange)
                    Section {
                        Button { Task { await start() } } label: {
                            Label("Tekrar dene", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered).controlSize(.large)
                    }
                }
                if let logStart { CodingLogSection(adapter: app.adapter, from: logStart) }
            }
            .navigationTitle("Kodlama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } } }
            .task { await start() }
        }
    }

    /// A premium "now → new" comparison: the current setting on the left, the selected new one on the right, updating
    /// live as the picker changes.
    private var valueCompareRow: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Şu an").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: currentText).font(.headline)
            }
            Spacer(minLength: 12)
            Image(systemName: "arrow.right").font(.subheadline.weight(.bold)).foregroundStyle(.tertiary)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Yeni").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: newLabel).font(.headline).foregroundStyle(.tint)
            }
        }.padding(.vertical, 2)
    }

    private var newLabel: String {
        guard !choice.isEmpty else { return "—" }
        return options.first(where: { $0.value == choice })?.label ?? choice
    }

    private func statusRow(_ text: LocalizedStringKey, spinning: Bool) -> some View {
        Section {
            HStack(spacing: 12) {
                if spinning { ProgressView() }
                Text(text).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 10)
        }
    }

    private func resultRow(_ text: String, icon: String, tint: Color) -> some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 46)).foregroundStyle(tint)
                Text(verbatim: text).multilineTextAlignment(.center).font(.callout)
            }.frame(maxWidth: .infinity).padding(.vertical, 10)
        }
    }

    /// The current setting in plain words (the matching option's label), never the raw data block — the hex stays in
    /// the coding log for anyone who wants it.
    private var currentText: String {
        guard !current.isEmpty else { return "—" }
        // Only an on/off toggle can be mapped from the data block the app holds; a multi-value enum can't be (the
        // byte index lives on the server), so show "—" rather than a label that contradicts the options.
        guard feature.options.isEmpty, let on = feature.isOn(in: current) else { return "—" }
        let value = on ? feature.valueOn : feature.valueOff
        return options.first(where: { $0.value == value })?.label ?? (on ? "Açık" : "Kapalı")
    }

    private func start() async {
        if logStart == nil { logStart = app.adapter.log.count }
        phase = .reading
        message = nil
        if loginCode.isEmpty, let known = module.login { loginCode = known }
        if case .blocked(let reason) = app.codingReadiness() { fail(reason); return }
        guard let did = feature.did, let read = feature.readCommand else { fail("Bu özellik için okuma tanımı yok."); return }
        guard !vin.isEmpty else { fail("Önce araçtan VIN oku (Ayarlar → Araç Profili)."); return }
        do {
            current = try await app.codingRead(module: module, read: read, did: did)
            if choice.isEmpty {
                // Default to a value that is actually one of the offered options, so the picker shows a real
                // selection and the server never rejects it. Only an on/off toggle can be seeded from the reading.
                let toggle = feature.options.isEmpty ? (feature.isOn(in: current) == true ? feature.valueOff : feature.valueOn) : nil
                choice = toggle ?? options.first?.value ?? ""
            }
            phase = .ready
        } catch { fail(error.localizedDescription) }
    }

    private func write() async {
        guard case .ok(let c) = app.codingReadiness() else { if case .blocked(let r) = app.codingReadiness() { fail(r) }; return }
        guard let did = feature.did else { fail("Tanım eksik."); return }
        phase = .working
        do {
            let id = await app.codingIdentity(module: module)
            let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                      part: id?.part, dataset: id?.dataset)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did, login: loginValue)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            lastOperation = plan.operation
            current = observed
            if state == "verified" { phase = .done; message = "Yazıldı ve doğrulandı." }
            else { phase = .failed; message = "Yazma doğrulanamadı (durum: \(state)). Değer beklenen gibi değil." }
        } catch { fail(error.localizedDescription) }
    }

    /// Diagnostic buttons use their own fixed route. The normal `write()` method above remains the production
    /// automatic path; keeping the two separate makes the on-car comparison honest and easy to remove later.
    private func writeTest(_ mode: Session.CodingWriteTestMode) async {
        guard case .ok(let c) = app.codingReadiness() else { if case .blocked(let r) = app.codingReadiness() { fail(r) }; return }
        guard let did = feature.did else { fail("Tanım eksik."); return }
        phase = .working
        app.adapter.note("SEÇİLEN TEST: \(mode.logName)")
        do {
            let id = await app.codingIdentity(module: module)
            let plan = try await account.prepareWrite(module: module.id, feature: feature.id, value: choice,
                                                      current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                      part: id?.part, dataset: id?.dataset)
            let observed = try await app.codingWriteTest(module: module, command: plan.command, did: did,
                                                         login: loginValue, mode: mode)
            let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            lastOperation = plan.operation
            current = observed
            if state == "verified" {
                phase = .done
                message = "\(mode.logName) ile yazıldı ve doğrulandı."
            } else {
                phase = .failed
                message = "\(mode.logName) sonucu doğrulanamadı (durum: \(state))."
            }
        } catch {
            app.adapter.note("TEST SONUCU: başarısız · \(error.localizedDescription)")
            fail(error.localizedDescription)
        }
    }

    private func restore() async {
        guard case .ok(let c) = app.codingReadiness(), let operation = lastOperation, let did = feature.did else { return }
        phase = .working
        do {
            let plan = try await account.prepareRestore(operation: operation, current: UDS.hex(current), vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
            let observed = try await app.codingWrite(module: module, command: plan.command, did: did, login: loginValue)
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

/// What the app and the module said during this coding sheet (every command, reply and refusal), shareable,
/// so a failing feature can be diagnosed.
private struct CodingLogSection: View {
    @ObservedObject var adapter: Adapter
    let from: Int

    private var lines: [String] { from < adapter.log.count ? Array(adapter.log[from...]) : [] }

    var body: some View {
        if !lines.isEmpty {
            Section {
                Text(verbatim: lines.suffix(120).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                HStack {
                    Text("Kodlama günlüğü")
                    Spacer()
                    ShareLink(item: lines.joined(separator: "\n")) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(Text("Paylaş"))
                }
            }
        }
    }
}
