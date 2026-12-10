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
/// the one the Settings backups screen lists and restores from. One entry per vin+module+DID (newest wins).
enum CodingBackupStore {
    private static let indexKey = "coding.backups.index"

    /// Every stored backup, newest first.
    static func all() -> [CodingBackupEntry] {
        let list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        return list.sorted { $0.date > $1.date }
    }

    /// Records (or refreshes) the backup for its module+DID.
    static func save(_ entry: CodingBackupEntry) {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        list.removeAll { $0.id == entry.id }
        list.append(entry)
        try? SecureStore.write(list, key: indexKey)
    }

    /// Like `save`, but throws if the keychain write fails AND confirms the entry is readable back afterwards. The
    /// write flow calls this before any physical 2E so a silently-dropped backup can never be reported as taken
    /// (OB: "yedek alınamazsa bile yazma yapılabiliyor").
    static func saveVerified(_ entry: CodingBackupEntry) throws {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        list.removeAll { $0.id == entry.id }
        list.append(entry)
        try SecureStore.write(list, key: indexKey)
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
