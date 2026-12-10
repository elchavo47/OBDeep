import Foundation

/// Key of the encrypted DTC pack (DTCPack.bin). Empty in the repository: the CI build fills both halves from a secret
/// with scripts/write_dtc_key.py. With empty halves the pack stays closed and only the built-in VAG table is used.
enum DTCPackKey {
    static let a: [UInt8] = []
    static let b: [UInt8] = []

    static var key: [UInt8]? {
        guard a.count == 32, b.count == 32 else { return nil }
        return zip(a, b).map { $0 ^ $1 }
    }
}
