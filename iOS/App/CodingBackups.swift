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
    let date: Date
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

    /// Drops the backup with this id (built as "vin.moduleID.DID").
    static func remove(id: String) {
        var list: [CodingBackupEntry] = SecureStore.read(indexKey) ?? []
        list.removeAll { $0.id == id }
        try? SecureStore.write(list, key: indexKey)
    }
}
