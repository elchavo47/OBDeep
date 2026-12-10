import Foundation
import CryptoKit

/// Offline fault descriptions. Two sources, both local (no network):
///
/// 1. VAGFaults.json: VAG fault texts keyed by the raw VAG fault number in decimal. The decoder emits a VCDS-style
///    code (letter P/C/B/U + 6 hex, e.g. "P004011"); this converts it back to the raw 3-byte number the modules
///    report (b0<<16 | b1<<8 | b2 = 16401 for P004011). Each entry carries the text and, when it exists, the generic
///    OBD-II P-code. Used for VAG cars (and when no brand is known).
/// 2. DTCPack.bin: an encrypted pack of per-make and generic OBD-II descriptions in several languages (built by
///    scripts/build_dtc_pack.py, opened with DTCPackKey). The make's sets are consulted first, then the generic set,
///    then engine-ECU families shared by several makes. A 7-character UDS code is looked up whole, then by its first
///    five characters (the 2-byte SAE code without the failure-type byte).
///
/// Everything is loaded once, lazily, and only the sets a lookup needs are decompressed.
actor DTCCatalog {
    static let shared = DTCCatalog()

    private struct Entry: Codable { let o: String?; let d: String }
    private var table: [String: Entry]?

    private struct PackIndex: Decodable {
        let brands: [String: [String]]
        let generic: [String]
        let fallback: [String]
        let sets: [String: [String: [Int]]]
    }
    private var packOpened = false
    private var packIndex: PackIndex?
    private var packChunks = Data()
    private var chunkCache: [String: [String: String]] = [:]

    private static let vagBrands = ["volkswagen", "vw", "audi", "seat", "cupra", "skoda", "škoda", "porsche", "bentley"]
    private static let aad = Data("obdeep-dtc-v1".utf8)

    private func load() -> [String: Entry] {
        if let table { return table }
        let map = Bundle.main.url(forResource: "VAGFaults", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        table = map
        return map
    }

    /// Fault text and OBD-II P-code (when present) for a DTC, or nil when no local source knows it.
    /// `brand` is the vehicle profile's brand; it picks the make's description sets.
    func describe(_ code: String, brand: String = "") -> (obd: String?, text: String)? {
        let b = brand.lowercased().trimmingCharacters(in: .whitespaces)
        let vag = b.isEmpty || Self.vagBrands.contains(where: { b.contains($0) })
        if vag, let number = Self.vagNumber(code), let entry = load()[String(number)] {
            return (entry.o, entry.d)
        }
        guard let text = packText(code, brand: b, vag: vag) else { return nil }
        return (nil, text)
    }

    // MARK: encrypted pack

    private func openPack() -> PackIndex? {
        if packOpened { return packIndex }
        packOpened = true
        guard let key = DTCPackKey.key,
              let url = Bundle.main.url(forResource: "DTCPack", withExtension: "bin"),
              let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let opened = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Self.aad) else { return nil }
        let plain = Data(opened)
        guard plain.count > 4 else { return nil }
        let length = plain.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, plain.count >= 4 + length,
              let index = try? JSONDecoder().decode(PackIndex.self, from: plain.subdata(in: 4..<(4 + length))) else { return nil }
        packIndex = index
        packChunks = plain.subdata(in: (4 + length)..<plain.count)
        return index
    }

    /// One set in one language, decompressed on first use.
    private func chunk(_ set: String, _ lang: String, in index: PackIndex) -> [String: String]? {
        let cacheKey = set + "/" + lang
        if let cached = chunkCache[cacheKey] { return cached }
        guard let range = index.sets[set]?[lang], range.count == 2, range[0] >= 0, range[1] > 0,
              range[0] + range[1] <= packChunks.count else { return nil }
        let blob = packChunks.subdata(in: range[0]..<(range[0] + range[1]))
        guard let raw = try? (blob as NSData).decompressed(using: .zlib) as Data,
              let map = try? JSONDecoder().decode([String: String].self, from: raw) else { return nil }
        chunkCache[cacheKey] = map
        return map
    }

    /// Languages to try for a set: the app's language, then English. Other languages in the pack are used only when the
    /// app itself runs in them, so a Turkish or English user never gets a text in a language they did not choose.
    private func languages(of set: String, in index: PackIndex) -> [String] {
        let available = index.sets[set].map { Array($0.keys) } ?? []
        let preferred = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
        return (preferred == "en" ? ["en"] : [preferred, "en"]).filter { available.contains($0) }
    }

    private func brandSets(_ brand: String, in index: PackIndex) -> [String] {
        guard !brand.isEmpty else { return [] }
        if let exact = index.brands[brand] { return exact }
        // A profile brand may carry more than the make ("Mercedes-Benz AG", "VW Golf"): take the longest make name in it.
        let match = index.brands.keys.filter { brand.contains($0) }.max(by: { $0.count < $1.count })
        return match.flatMap { index.brands[$0] } ?? []
    }

    private func packText(_ code: String, brand: String, vag: Bool) -> String? {
        guard let index = openPack() else { return nil }
        let upper = code.uppercased().trimmingCharacters(in: .whitespaces)
        var keys = [upper]
        // A 7-character UDS code also by its 2-byte SAE part, except for VAG: VAG modules number their faults
        // themselves, so the SAE reading of those bytes (P0022 for a fog lamp fault) would describe the wrong thing.
        if upper.count == 7, !vag, let first = upper.first, first.isLetter { keys.append(String(upper.prefix(5))) }
        if vag, let number = Self.vagNumber(upper), number <= 99_999 { keys.append(String(format: "%05d", number)) }
        let makeSets = brandSets(brand, in: index)
        // A VAG 3-byte code is not an SAE code: only the make's own sets may describe it.
        let sets = (vag && upper.count == 7) ? makeSets : makeSets + index.generic + index.fallback
        for set in sets {
            for lang in languages(of: set, in: index) {
                guard let map = chunk(set, lang, in: index) else { continue }
                for key in keys {
                    // Make-specific numeric keys (old VAG fault numbers) only make sense inside a make's own sets.
                    if key.first?.isNumber == true, !makeSets.contains(set) { continue }
                    if let text = map[key] { return text }
                }
            }
        }
        return nil
    }

    // MARK: VAG numbering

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
