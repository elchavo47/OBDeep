import Foundation
import SwiftUI

/// One make with its models. The bundled `VehicleCatalog.json` makes the picker work offline;
/// when online, vPIC models for the chosen make are merged in and cached on disk.
struct CatalogEntry: Codable, Identifiable, Hashable {
    let name: String
    let models: [String]
    var id: String { name }
}

private struct CatalogFile: Codable {
    let version: Int
    let makes: [CatalogEntry]
}

private struct CatalogModel: Decodable {
    let Model_Name: String
}

private struct CatalogResponse<Item: Decodable>: Decodable {
    let Results: [Item]
}

actor VehicleCatalog {
    static let shared = VehicleCatalog()
    private var bundled: [CatalogEntry]?

    /// Bundled makes, A–Z. Never touches the network.
    func makes() -> [CatalogEntry] {
        if let bundled { return bundled }
        let file = Bundle.main.url(forResource: "VehicleCatalog", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(CatalogFile.self, from: $0) }
        let sorted = (file?.makes ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        bundled = sorted
        return sorted
    }

    /// Bundled models plus anything fetched from vPIC earlier. Never touches the network.
    func offlineModels(_ make: CatalogEntry) -> [String] {
        merge(make.models, cached(make))
    }

    /// Fetches vPIC models for the make, caches them and returns the merged list. Throws when offline.
    func refreshModels(_ make: CatalogEntry, year: Int?) async throws -> [String] {
        var path = ["api", "vehicles"]
        if let year { path += ["GetModelsForMakeYear", "make", make.name, "modelyear", String(year)] }
        else { path += ["GetModelsForMake", make.name] }
        let online: [CatalogModel] = try await fetch(path)
        let names = online.map(\.Model_Name)
        let combined = merge(cached(make), names)
        if let url = cacheURL(make), let data = try? JSONEncoder().encode(combined) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        return merge(make.models, combined)
    }

    private func merge(_ first: [String], _ second: [String]) -> [String] {
        var seen = Set<String>()
        return (first + second)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func cacheURL(_ make: CatalogEntry) -> URL? {
        let safe = make.name.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OBDeep/vpic/\(safe).json")
    }

    private func cached(_ make: CatalogEntry) -> [String] {
        cacheURL(make).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    private func fetch<T: Decodable>(_ path: [String]) async throws -> [T] {
        guard let base = URL(string: "https://vpic.nhtsa.dot.gov"),
              var url = URLComponents(url: path.reduce(base) { $0.appendingPathComponent($1) }, resolvingAgainstBaseURL: false)
        else { throw OBDError.invalid }
        url.queryItems = [URLQueryItem(name: "format", value: "json")]
        guard let requestURL = url.url else { throw OBDError.invalid }
        let request = URLRequest(url: requestURL, timeoutInterval: 8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == base.host,
              http.url?.scheme == "https", data.count <= 2_000_000 else { throw OBDError.noData }
        return try JSONDecoder().decode(CatalogResponse<T>.self, from: data).Results
    }
}

struct CatalogPicker: View {
    let year: Int?
    let select: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var makes: [CatalogEntry] = []
    @State private var models: [String] = []
    @State private var selected: CatalogEntry?
    @State private var query = ""
    @State private var refreshing = false
    @State private var offline = false

    var body: some View {
        NavigationStack {
            Group {
                if let make = selected {
                    let filtered = models.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
                    List {
                        if offline {
                            Label("Çevrimdışı liste gösteriliyor", systemImage: "wifi.slash").font(.caption).foregroundStyle(.secondary)
                        }
                        if filtered.isEmpty {
                            Text("Eşleşen model bulunamadı").foregroundStyle(.secondary)
                        }
                        ForEach(filtered, id: \.self) { model in
                            Button {
                                select(make.name, model)
                                dismiss()
                            } label: { Text(verbatim: model) }
                        }
                    }
                } else {
                    List(makes.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { make in
                        Button { selected = make; query = "" } label: {
                            HStack {
                                Text(verbatim: make.name)
                                Spacer()
                                Text(verbatim: "\(make.models.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(selected == nil ? "Marka seç" : "Model seç")
            .searchable(text: $query, prompt: selected == nil ? "Marka ara" : "Model ara")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selected == nil { Button("Kapat") { dismiss() } }
                    else { Button("Markalara dön") { selected = nil; query = "" } }
                }
                ToolbarItem(placement: .primaryAction) { if refreshing { ProgressView() } }
            }
        }
        .task { makes = await VehicleCatalog.shared.makes() }
        .task(id: selected?.id ?? "") {
            guard let make = selected else { return }
            models = await VehicleCatalog.shared.offlineModels(make)
            offline = false
            refreshing = true
            defer { refreshing = false }
            do {
                let fresh = try await VehicleCatalog.shared.refreshModels(make, year: year)
                if !Task.isCancelled, selected?.id == make.id { models = fresh }
            } catch {
                if !Task.isCancelled { offline = true }
            }
        }
    }
}
