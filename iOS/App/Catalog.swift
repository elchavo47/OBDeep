import Foundation

/// Offline vehicle catalogue (VehicleCatalog.json, version 2): make → model → generation.
/// Generation ids are the coding server's ids; `vin` lists the VIN model codes of that generation.
struct CatalogGeneration: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let years: String
    let vin: [String]?

    /// Inclusive year range parsed from "2012–2020" or "2019–"; nil when unknown.
    var range: ClosedRange<Int>? {
        let parts = years.split(whereSeparator: { $0 == "–" || $0 == "-" }).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first ?? nil else { return nil }
        let last = parts.count > 1 ? (parts[1] ?? first) : 9999
        return first...max(first, last)
    }
}

struct CatalogModel: Codable, Identifiable, Hashable {
    let name: String
    var generations: [CatalogGeneration]
    var id: String { name }
}

struct CatalogEntry: Codable, Identifiable, Hashable {
    let name: String
    var models: [CatalogModel]
    /// VIN characters 1–3 owned by this make.
    let wmi: [String]?
    /// [start, length] of the model code inside the VIN, for makes that encode it plainly.
    let vinModel: [Int]?
    /// Coding generation id for the make-wide profiles.
    let generic: String?
    var id: String { name }
}

struct CatalogFile: Codable {
    let version: Int
    let makes: [CatalogEntry]
}

struct VehicleMatch: Hashable, Identifiable {
    let make: String
    let model: String
    let generation: CatalogGeneration
    var id: String { make + "/" + generation.id }
}

enum VINResolver {
    /// Makes that own the VIN's manufacturer code, plus exact generations where the VIN encodes the model.
    static func resolve(_ raw: String, in catalog: [CatalogEntry], currentYear: Int) -> (makes: [String], matches: [VehicleMatch]) {
        let vin = Array(raw.uppercased())
        guard vin.count == 17 else { return ([], []) }
        let owners = catalog.filter { $0.wmi?.contains(String(vin[0..<3])) == true }
        var matches: [VehicleMatch] = []
        for make in owners {
            guard let rule = make.vinModel, rule.count == 2, rule[0] >= 3, rule[1] > 0, rule[0] + rule[1] <= 17 else { continue }
            let code = String(vin[rule[0]..<(rule[0] + rule[1])])
            for model in make.models {
                for generation in model.generations where generation.vin?.contains(code) == true {
                    matches.append(VehicleMatch(make: make.name, model: model.name, generation: generation))
                }
            }
        }
        // European VAG VINs carry the model year in character 10; use it to split shared codes (Passat B6/B7: 3C).
        if matches.count > 1, owners.contains(where: { $0.vinModel?.first == 6 }), let year = modelYear(vin[9], currentYear: currentYear) {
            let dated = matches.filter { $0.generation.range?.contains(year) ?? true }
            if !dated.isEmpty { matches = dated }
        }
        return (owners.map(\.name), matches)
    }

    /// SAE model-year code; of the two 30-year cycles, picks the latest that is not in the future.
    static func modelYear(_ code: Character, currentYear: Int) -> Int? {
        let codes = Array("ABCDEFGHJKLMNPRSTVWXY123456789")
        guard let index = codes.firstIndex(of: code) else { return nil }
        let recent = 2010 + index
        return recent <= currentYear + 1 ? recent : recent - 30
    }
}
