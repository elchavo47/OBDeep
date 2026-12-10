import SwiftUI

/// One full module backup: every block of the module's backup list that answered, as read at `date`. It is a snapshot
/// of that moment, not a factory state — the first snapshot of a module on a car is marked `first`. Values written with
/// OBDeep keep their pre-OBDeep original on the server as well (Settings → coding backups).
struct ModuleSnapshot: Codable, Identifiable, Hashable {
    let id: String
    let vin: String
    let moduleID: Int
    let moduleName: String
    let address: String?
    let response: String?
    let login: String?
    let part: String?
    let date: Date
    /// DID (4 hex) → block bytes as hex.
    let blocks: [String: String]
    let first: Bool
    /// Taken automatically just before a restore, so the restore itself can be undone.
    let beforeRestore: Bool
}

/// Snapshots live as JSON files in Application Support/ModuleBackups/<VIN>/<module id>/, protected until first unlock
/// at least (complete protection where the device allows it); they never leave the device unless the user shares one.
enum ModuleSnapshotStore {
    private static func folder(vin: String, moduleID: Int) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let safeVin = vin.uppercased().filter { $0.isLetter || $0.isNumber }
        return base.appendingPathComponent("ModuleBackups", isDirectory: true)
            .appendingPathComponent(safeVin.isEmpty ? "NOVIN" : safeVin, isDirectory: true)
            .appendingPathComponent(String(moduleID), isDirectory: true)
    }

    static func url(_ snapshot: ModuleSnapshot) -> URL {
        folder(vin: snapshot.vin, moduleID: snapshot.moduleID).appendingPathComponent(snapshot.id + ".json")
    }

    static func list(vin: String, moduleID: Int) -> [ModuleSnapshot] {
        let dir = folder(vin: vin, moduleID: moduleID)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ModuleSnapshot.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    static func save(_ snapshot: ModuleSnapshot) throws {
        let dir = folder(vin: snapshot.vin, moduleID: snapshot.moduleID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: url(snapshot), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // Read it back: a backup only counts once it is on disk and readable.
        guard list(vin: snapshot.vin, moduleID: snapshot.moduleID).contains(where: { $0.id == snapshot.id }) else {
            throw OBDError.rejected(String(localized: "Yedek kaydedilemedi."))
        }
    }

    static func delete(_ snapshot: ModuleSnapshot) {
        try? FileManager.default.removeItem(at: url(snapshot))
    }
}

extension Session {
    /// Reads many data identifiers of one module in a single coding session. Blocks the module does not have (negative
    /// answer, no data) are skipped; `progress` gets the index of the block being read.
    func codingReadMany(module: CodingModule, dids: [String], progress: @escaping (Int) -> Void) async throws -> [String: [UInt8]] {
        try await codingSession(module: module) {
            var out: [String: [UInt8]] = [:]
            for (index, did) in dids.enumerated() {
                try Task.checkCancellation()
                progress(index)
                guard let raw = try? await adapter.command(UDS.read(did: did), seconds: 4),
                      let data = try? UDS.payload(raw, service: 0x62, did: did), !data.isEmpty else { continue }
                out[did] = data
            }
            return out
        }
    }
}

/// Full module backup screen: take a snapshot of every block in the module's list, see earlier snapshots.
struct ModuleBackupView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let list: ModuleBackupList
    @State private var snapshots: [ModuleSnapshot] = []
    @State private var reading: Int?
    @State private var message: String?
    @State private var task: Task<Void, Never>?

    private var vin: String { app.vehicle?.vin ?? "" }

    var body: some View {
        List {
            Section {
                Text("Modülün bütün ayar bloklarını okuyup bu cihaza kaydeder. Yedek, alındığı anın görüntüsüdür; fabrika ayarı değildir. Bir modülün ilk yedeği ayrıca işaretlenir.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("OBDeep ile değiştirdiğin ayarların OBDeep öncesi hali ayrıca sunucuda saklanır ve Ayarlar → Kod yedekleri bölümünden geri yüklenebilir.")
                    .font(.caption).foregroundStyle(.secondary)
                if vin.isEmpty {
                    Label("Önce araçtan VIN oku (Ayarlar → Araç Profili).", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let reading {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(reading), total: Double(max(list.dids.count, 1)))
                        HStack {
                            Text(verbatim: "\(reading) / \(list.dids.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                            Button("Durdur") { task?.cancel() }.font(.caption)
                        }
                    }
                } else {
                    Button { start() } label: {
                        Label("Şimdi yedek al", systemImage: "externaldrive.badge.plus")
                    }
                    .disabled(!app.connected || app.working || vin.isEmpty)
                }
                if let message {
                    Text(verbatim: message).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                if snapshots.isEmpty {
                    Text("Bu modül için henüz yedek yok.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(snapshots) { snapshot in
                    NavigationLink {
                        ModuleSnapshotView(app: app, account: account, module: module, list: list, snapshot: snapshot,
                                           onChange: { snapshots = ModuleSnapshotStore.list(vin: vin, moduleID: module.id) })
                    } label: {
                        SnapshotRow(snapshot: snapshot)
                    }
                }
            } header: { Text("Yedekler") }
        }
        .navigationTitle("Tam modül yedeği")
        .toolbar(.visible, for: .navigationBar)
        .onAppear { snapshots = ModuleSnapshotStore.list(vin: vin, moduleID: module.id) }
        .onDisappear { task?.cancel() }
    }

    private func start() {
        guard reading == nil else { return }
        message = nil
        reading = 0
        let dids = list.dids
        task = Task {
            defer { reading = nil; task = nil }
            do {
                let read = try await app.codingReadMany(module: module, dids: dids) { index in reading = index }
                guard !read.isEmpty else { message = String(localized: "Modül hiçbir bloğu vermedi; yedek alınmadı."); return }
                let existing = ModuleSnapshotStore.list(vin: vin, moduleID: module.id)
                let identity = await app.codingIdentity(module: module)
                let snapshot = ModuleSnapshot(id: UUID().uuidString, vin: vin.uppercased(), moduleID: module.id, moduleName: module.name,
                                              address: module.address, response: module.response, login: module.login,
                                              part: identity?.part, date: Date(), blocks: read.mapValues { UDS.hex($0) },
                                              first: existing.isEmpty, beforeRestore: false)
                try ModuleSnapshotStore.save(snapshot)
                snapshots = ModuleSnapshotStore.list(vin: vin, moduleID: module.id)
                message = String(format: String(localized: "%lld blok yedeklendi (%lld blok modülde yok)."), read.count, dids.count - read.count)
            } catch is CancellationError {
                message = String(localized: "Yedekleme durduruldu; yedek kaydedilmedi.")
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct SnapshotRow: View {
    let snapshot: ModuleSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(snapshot.date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.weight(.semibold))
                if snapshot.first {
                    Text("İlk yedek").font(.caption2.weight(.bold)).foregroundStyle(.green)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Color.green.opacity(0.14), in: Capsule())
                }
                if snapshot.beforeRestore {
                    Text("Geri yükleme öncesi").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Color.orange.opacity(0.14), in: Capsule())
                }
            }
            Text(String(format: String(localized: "%lld blok"), snapshot.blocks.count)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The outcome of putting back one block.
struct RestoreResult: Identifiable {
    let did: String
    let ok: Bool
    let note: String
    var id: String { did }
}

/// One snapshot: compare it with the car, put back the blocks that differ (each through the server's guarded write
/// path with read-back verification), share or delete it.
struct ModuleSnapshotView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let list: ModuleBackupList
    let snapshot: ModuleSnapshot
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var current: [String: [UInt8]]?
    @State private var busy = false
    @State private var progress: (done: Int, total: Int)?
    @State private var message: String?
    @State private var results: [RestoreResult] = []
    @State private var confirmRestore = false
    @State private var confirmDelete = false
    /// Differing blocks the user chose to put back (all of them after a compare, until changed).
    @State private var selected: Set<String> = []

    private var targets: [String] { changed.filter(selected.contains) }

    private var vin: String { (app.vehicle?.vin ?? "").uppercased() }
    private var sameCar: Bool { !snapshot.vin.isEmpty && snapshot.vin.uppercased() == vin }

    /// Blocks that differ from the car now and may be put back (same length, not an identification record).
    private var changed: [String] {
        guard let current else { return [] }
        return snapshot.blocks.keys.sorted().filter { did in
            guard !did.hasPrefix("F1"), let saved = ELM.hex(snapshot.blocks[did] ?? ""), let now = current[did] else { return false }
            return saved.count == now.count && saved != now
        }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Tarih") { Text(snapshot.date.formatted(date: .abbreviated, time: .shortened)) }
                LabeledContent("Blok") { Text(verbatim: "\(snapshot.blocks.count)") }
                if let part = snapshot.part { LabeledContent("Parça no") { Text(verbatim: part) } }
                LabeledContent("VIN") { Text(verbatim: snapshot.vin).font(.caption.monospaced()) }
                if !sameCar {
                    Label("Bu yedek başka bir araca ait; yalnızca karşılaştırılabilir, geri yüklenemez.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                ShareLink(item: ModuleSnapshotStore.url(snapshot)) { Label("Yedeği paylaş", systemImage: "square.and.arrow.up") }
            }
            Section {
                if let progress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    Text(verbatim: "\(progress.done) / \(progress.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Button { Task { await compare() } } label: { Label("Araçla karşılaştır", systemImage: "arrow.left.arrow.right") }
                        .disabled(busy || !app.connected)
                }
                if current != nil {
                    if changed.isEmpty {
                        Label("Araçtaki değerler bu yedekle aynı.", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline)
                    } else {
                        HStack {
                            Text(String(format: String(localized: "%lld blok bu yedekten farklı."), changed.count)).font(.subheadline.weight(.semibold))
                            Spacer()
                            if list.restorable && sameCar {
                                Button(targets.count == changed.count ? LocalizedStringKey("Hiçbirini seçme") : LocalizedStringKey("Tümünü seç")) {
                                    selected = targets.count == changed.count ? [] : Set(changed)
                                }
                                .font(.caption.weight(.semibold)).buttonStyle(.borderless)
                            }
                        }
                        ForEach(changed, id: \.self) { did in
                            Button {
                                if selected.contains(did) { selected.remove(did) } else { selected.insert(did) }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    if list.restorable && sameCar {
                                        Image(systemName: selected.contains(did) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3).foregroundStyle(selected.contains(did) ? Color.accentColor : Color.secondary)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: Self.blockName(did)).font(.caption.weight(.semibold))
                                        Text(verbatim: "Yedek: \(snapshot.blocks[did] ?? "")").font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                                        Text(verbatim: "Araç: \(current?[did].map { UDS.hex($0) } ?? "")").font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(busy || !(list.restorable && sameCar))
                        }
                        if list.restorable && sameCar {
                            Button { confirmRestore = true } label: {
                                Label(String(format: String(localized: "Seçilen blokları geri yükle (%lld)"), targets.count), systemImage: "arrow.uturn.backward.circle.fill")
                            }
                            .disabled(busy || targets.isEmpty)
                        } else if !list.restorable {
                            Text("Bu modüle yazılamaz (güvenlik modülü ya da yazma kapalı); yedek yalnızca karşılaştırma içindir.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let message { Text(verbatim: message).font(.caption).foregroundStyle(.secondary) }
                ForEach(results) { result in
                    Label {
                        Text(verbatim: "DID \(result.did): \(result.note)").font(.caption)
                    } icon: {
                        Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(result.ok ? .green : .red)
                    }
                }
            }
            Section {
                Button(role: .destructive) { confirmDelete = true } label: { Label("Yedeği sil", systemImage: "trash") }
                    .disabled(busy)
            }
        }
        .navigationTitle("Yedek")
        .toolbar(.visible, for: .navigationBar)
        .overlay {
            if confirmRestore {
                ConfirmDialog(icon: "arrow.uturn.backward.circle.fill",
                              title: "Seçilen bloklar geri yüklensin mi?",
                              message: String(format: String(localized: "%lld blok bu yedekteki haline döndürülecek. Önce aracın şu anki hali otomatik yedeklenir. Araç dursun, motor kapalı, kontak açık olsun."), targets.count),
                              confirmTitle: "Geri yükle", confirmColor: .blue,
                              onConfirm: { confirmRestore = false; Task { await restore() } },
                              onCancel: { confirmRestore = false })
            } else if confirmDelete {
                ConfirmDialog(icon: "trash",
                              title: snapshot.first ? "İlk yedek silinsin mi?" : "Yedek silinsin mi?",
                              message: snapshot.first
                                ? String(localized: "Bu, bu modülün ilk yedeği; OBDeep ile yapılan değişikliklerden önceki en eski hal olabilir. Silinirse geri alınamaz.")
                                : String(localized: "Bu yedek cihazdan kalıcı olarak silinir, geri alınamaz."),
                              confirmTitle: "Sil",
                              onConfirm: { confirmDelete = false; ModuleSnapshotStore.delete(snapshot); onChange(); dismiss() },
                              onCancel: { confirmDelete = false })
            }
        }
    }

    private func compare() async {
        guard !busy else { return }
        busy = true
        message = nil
        results = []
        defer { busy = false; progress = nil }
        let dids = snapshot.blocks.keys.sorted()
        progress = (0, dids.count)
        do {
            current = try await app.codingReadMany(module: module, dids: dids) { index in progress = (index, dids.count) }
            selected = Set(changed)
        } catch {
            message = error.localizedDescription
        }
    }

    /// A readable name for a block: light channels by number, the rest by DID.
    static func blockName(_ did: String) -> String {
        if let value = Int(did, radix: 16), (0x0550...0x0572).contains(value) {
            return String(format: String(localized: "Leuchte %lld (DID %@)"), value - 0x0550, did)
        }
        return "DID \(did)"
    }

    private func restore() async {
        guard !busy, sameCar, list.restorable else { return }
        let readiness = app.codingReadiness()
        guard case .ok(let c) = readiness else {
            if case .blocked(let reason) = readiness { message = reason }
            return
        }
        busy = true
        message = nil
        results = []
        defer { busy = false; progress = nil }
        do {
            // Re-read right before writing, and keep that state as its own snapshot so this restore can be undone.
            let dids = snapshot.blocks.keys.sorted()
            progress = (0, dids.count)
            let now = try await app.codingReadMany(module: module, dids: dids) { index in progress = (index, dids.count) }
            current = now
            let targets = self.targets
            guard !targets.isEmpty else { message = String(localized: "Seçilen bloklar araçtakiyle aynı."); return }
            let identity = await app.codingIdentity(module: module)
            try ModuleSnapshotStore.save(ModuleSnapshot(id: UUID().uuidString, vin: vin, moduleID: module.id, moduleName: module.name,
                                                        address: module.address, response: module.response, login: module.login,
                                                        part: identity?.part, date: Date(), blocks: now.mapValues { UDS.hex($0) },
                                                        first: false, beforeRestore: true))
            onChange()
            let login = module.login.flatMap { UInt32($0) }
            progress = (0, targets.count)
            for (index, did) in targets.enumerated() {
                progress = (index, targets.count)
                guard let before = now[did], let saved = snapshot.blocks[did] else { continue }
                var operation: String?
                do {
                    let plan = try await account.prepareWrite(module: module.id, feature: "backup:\(did)", value: saved, current: UDS.hex(before),
                                                              vin: vin, speed: c.speed, rpm: c.rpm, millivolts: c.millivolts,
                                                              part: identity?.part, dataset: identity?.dataset)
                    operation = plan.operation
                    let observed = try await app.codingWrite(module: module, command: plan.command, did: did, login: login, profile: plan.profile)
                    let state = try await account.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
                    results.append(RestoreResult(did: did, ok: state == "verified", note: state == "verified" ? String(localized: "geri yüklendi ve doğrulandı") : state))
                } catch ClientError.unchanged {
                    results.append(RestoreResult(did: did, ok: true, note: String(localized: "zaten yedekteki değerde")))
                } catch {
                    if let operation { _ = try? await account.confirmWrite(operation: operation, observed: nil) }
                    results.append(RestoreResult(did: did, ok: false, note: error.localizedDescription))
                }
            }
            let failed = results.filter { !$0.ok }.count
            message = failed == 0 ? String(localized: "Seçilen bloklar geri yüklendi.")
                                  : String(format: String(localized: "%lld blok geri yüklenemedi; ayrıntılar aşağıda."), failed)
            current = try? await app.codingReadMany(module: module, dids: snapshot.blocks.keys.sorted()) { _ in }
        } catch {
            message = error.localizedDescription
        }
    }
}
