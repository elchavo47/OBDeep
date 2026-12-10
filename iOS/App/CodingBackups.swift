import Foundation

/// One pre-write coding backup: the value a module held just before the user changed a code, with enough context
/// to list it centrally (Settings → "Kod yedekleri") and to restore it later. Stored device-only in the keychain.
struct CodingBackupEntry: Codable, Identifiable, Hashable {
    var id: String { "\(vin).\(moduleID).\(did.uppercased())" }
    let vin: String
    let moduleID: Int
    let moduleName: String
    let address: String?
    let response: String?
    let login: String?
    let did: String
    let featureName: String
    let value: [UInt8]
    /// Human-readable pre-write state for this backup — "Açık"/"Kapalı" for a toggle, the option label for an enum,
    /// or nil when it can't be determined. Shown in the list instead of the raw hex bytes. Optional so backups saved
    /// by older builds (which have no label) still decode: a missing key becomes nil.
    var stateLabel: String?
    let date: Date
    /// The car it was taken on ("VW Golf · Golf 7 (5G) · 2016") and its platform; nil in backups from older builds.
    var vehicle: String? = nil
    var platform: String? = nil
    /// The verified server operation of the first write that replaced `value`. Restoring goes through the server with
    /// it (`prepareRestore`), so the ECU-specific write recipe is used; nil in backups from older builds.
    var operation: String? = nil
}

extension CodingBackupEntry {
    /// Car description for a backup taken on `vehicle` (the garage's active car at write time).
    static func describe(_ vehicle: Vehicle?) -> (vehicle: String?, platform: String?) {
        guard let vehicle else { return (nil, nil) }
        let parts = [vehicle.title, vehicle.catalogName ?? vehicle.generation, vehicle.year].filter { !$0.isEmpty }
        return (parts.isEmpty ? nil : parts.joined(separator: " · "), vehicle.platform.isEmpty ? nil : vehicle.platform)
    }
}

/// Central index of coding backups, kept on top of SecureStore (keychain, this device only). The per-module write
/// sheet also keeps its own `coding.backup.<vin>.<module>.<did>` entry for its inline restore button; this index is
/// the one the Settings backups screen lists and restores from. One entry per vin+module+DID, and it is the ORIGINAL:
/// the value before the first OBDeep write. Later writes never replace it and restoring never removes it; only the
/// user's explicit delete does.
enum CodingBackupStore {
    private static let indexKey = "coding.backups.index"

    /// Every stored backup, newest first.
    static func all() -> [CodingBackupEntry] {
        let list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        return list.sorted { $0.date > $1.date }
    }

    /// Records the backup for its module+DID unless an original is already kept for it.
    static func save(_ entry: CodingBackupEntry) {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        guard !list.contains(where: { $0.id == entry.id }) else { return }
        list.append(entry)
        try? SecureStore.write(list, key: indexKey)
    }

    /// Links the first verified write's server operation to the original it replaced (only when the original has
    /// none yet and holds exactly the bytes that write started from).
    static func attach(operation: String, id: String, before: [UInt8]) {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        guard let index = list.firstIndex(where: { $0.id == id }), list[index].operation == nil, list[index].value == before else { return }
        list[index].operation = operation
        try? SecureStore.write(list, key: indexKey)
    }

    /// Like `save`, but throws if the keychain write fails AND confirms the entry is readable back afterwards. The
    /// write flow calls this before any physical 2E so a silently-dropped backup can never be reported as taken
    /// (OB: "yedek alınamazsa bile yazma yapılabiliyor").
    static func saveVerified(_ entry: CodingBackupEntry) throws {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        // The original stays: a later write of the same block only checks that it is still readable.
        if !list.contains(where: { $0.id == entry.id }) {
            list.append(entry)
            try SecureStore.write(list, key: indexKey)
        }
        let readBack: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        guard readBack.contains(where: { $0.id == entry.id }) else {
            throw OBDError.rejected("Yedek kaydı doğrulanamadı")
        }
    }

    /// Drops the backup with this id (built as "vin.moduleID.DID").
    static func remove(id: String) {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        list.removeAll { $0.id == id }
        try? SecureStore.write(list, key: indexKey)
    }
}

/// A multi-block write in progress, persisted (keychain, this device) BEFORE each block's physical write and removed
/// once the write completes or is fully rolled back. If the app dies halfway, the journal survives and Settings →
/// Yedekler offers to put the written blocks back, each through the server's signed restore plan.
struct CodingJournal: Codable, Equatable {
    struct Block: Codable, Equatable {
        let did: String
        let read: String
        let before: [UInt8]
        /// The prepared server operation of this block's write.
        let operation: String
    }
    let vin: String
    let moduleID: Int
    let moduleName: String
    let address: String?
    let response: String?
    let login: String?
    let feature: String
    let date: Date
    var blocks: [Block]

    var module: CodingModule { CodingModule(id: moduleID, name: moduleName, address: address, response: response, login: login) }
}

enum CodingJournalStore {
    private static let key = "coding.journal"

    static func load() -> CodingJournal? { SecureStore.read(key) }

    /// Persists the journal and confirms it reads back; a write must not start when this throws.
    static func save(_ journal: CodingJournal) throws {
        try SecureStore.write(journal, key: key)
        guard let back: CodingJournal = SecureStore.read(key), back == journal else {
            throw OBDError.rejected("Yazma kaydı doğrulanamadı")
        }
    }

    static func clear() { SecureStore.delete(key) }
}

extension Session {
    /// Puts one journalled block back to its pre-write bytes through the server (`prepareRestore` on the block's
    /// operation): signed plan with the ECU's own write recipe and server-side verification. An operation whose result
    /// never reached the server (the app died right after writing) is reported first, so the server can restore it.
    /// Returns true when the block holds its old bytes afterwards.
    func rollbackJournalBlock(_ block: CodingJournal.Block, module: CodingModule, login: UInt32?, conditions c: CodingConditions) async -> Bool {
        guard let current = try? await codingRead(module: module, read: block.read, did: block.did) else { return false }
        if current == block.before { return true }
        let vin = codingVIN.uppercased()
        adapter.note("GERİ ALMA (sunucu planı): DID \(block.did) · hedef=\(UDS.hex(block.before))")
        var plan = try? await codingAccount.prepareRestore(operation: block.operation, current: UDS.hex(current), vin: vin,
                                                           speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
        if plan == nil {
            _ = try? await codingAccount.confirmWrite(operation: block.operation, observed: UDS.hex(current))
            plan = try? await codingAccount.prepareRestore(operation: block.operation, current: UDS.hex(current), vin: vin,
                                                           speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
        }
        guard let plan else { return false }
        do {
            let observed = try await codingWrite(module: module, command: plan.command, did: block.did, login: login, profile: plan.profile)
            let state = try await codingAccount.confirmWrite(operation: plan.operation, observed: UDS.hex(observed))
            return state == "verified" && observed == block.before
        } catch {
            _ = try? await codingAccount.confirmWrite(operation: plan.operation, observed: nil)
            return false
        }
    }

    /// Rolls back every block of an unfinished multi-block write (newest first). Clears the journal only when all
    /// blocks are back; otherwise it stays for another try.
    func recoverJournal(_ journal: CodingJournal) async throws -> Bool {
        guard connected else { throw OBDError.disconnected }
        guard codingVIN.uppercased() == journal.vin.uppercased(), !journal.vin.isEmpty else {
            throw OBDError.rejected("Bu yarım yazma başka bir araca ait. Yalnızca o araçta geri alınabilir.")
        }
        guard case .ok(let c) = codingReadiness() else { throw OBDError.rejected("Araç kodlamaya hazır değil") }
        var ok = true
        for block in journal.blocks.reversed() {
            if !(await rollbackJournalBlock(block, module: journal.module, login: journal.login.flatMap { UInt32($0) }, conditions: c)) { ok = false }
        }
        if ok { CodingJournalStore.clear() }
        return ok
    }
}
