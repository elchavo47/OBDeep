import Foundation

/// Offline VAG fault descriptions (VAGFaults.json), keyed by the raw VAG fault number in decimal. The decoder emits
/// a VCDS-style code (letter P/C/B/U + 6 hex, e.g. "P004011"); this converts it back to the raw 3-byte number the
/// modules actually report (b0<<16 | b1<<8 | b2 = 16401 for P004011) and looks it up. Each entry carries the fault
/// text and, when it exists, the generic OBD-II P-code. Loaded once, lazily, cached. No network.
///
/// The table covers 2-byte VAG fault numbers (0–65535), which is where most engine/ABS/transmission/cluster DTCs
/// fall. Some comfort modules report 3-byte UDS numbers above that range; those return nil (code shown raw) until a
/// wider fault table is available.
actor DTCCatalog {
    static let shared = DTCCatalog()

    private struct Entry: Codable { let o: String?; let d: String }
    private var table: [String: Entry]?

    private func load() -> [String: Entry] {
        if let table { return table }
        let map = Bundle.main.url(forResource: "VAGFaults", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        table = map
        return map
    }

    /// Fault text and OBD-II P-code (when present) for a decoded DTC, or nil if the number is not in the table.
    func describe(_ code: String) -> (obd: String?, text: String)? {
        guard let number = Self.vagNumber(code), let entry = load()[String(number)] else { return nil }
        return (entry.o, entry.d)
    }

    /// Raw 3-byte VAG fault number (b0<<16 | b1<<8 | b2) from a VCDS-style code (a letter plus six hex digits).
    static func vagNumber(_ code: String) -> Int? {
        let chars = Array(code.uppercased())
        guard chars.count == 7 else { return nil }
        let letterBits = ["P": 0, "C": 1, "B": 2, "U": 3][String(chars[0])] ?? 0
        guard let h1 = Int(String(chars[1]), radix: 16), let h2 = Int(String(chars[2]), radix: 16),
              let b1 = Int(String(chars[3...4]), radix: 16), let b2 = Int(String(chars[5...6]), radix: 16) else { return nil }
        let b0 = (letterBits << 6) | (h1 << 4) | h2
        return (b0 << 16) | (b1 << 8) | b2
    }
}
