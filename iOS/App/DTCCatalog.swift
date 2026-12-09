import Foundation

/// Offline Turkish descriptions for UDS trouble codes (DTCCatalog.json), keyed by the VCDS-style code the
/// decoder emits: a letter (P/C/B/U) plus six hex digits, e.g. "B109C15". Loaded once, lazily, and cached.
/// No network. The JSON holds only P/C/B/U codes because `UDS.troubleCodes` never produces any other prefix.
actor DTCCatalog {
    static let shared = DTCCatalog()
    private var table: [String: String]?

    private func load() -> [String: String] {
        if let table { return table }
        let map = Bundle.main.url(forResource: "DTCCatalog", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        table = map
        return map
    }

    /// Description for a code, or nil if unknown. The first line is the fault name, any following line the detail.
    func describe(_ code: String) -> String? {
        let value = load()[code.uppercased()]
        return (value?.isEmpty == false) ? value : nil
    }
}
