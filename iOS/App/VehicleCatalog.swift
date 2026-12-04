import Foundation
import SwiftUI

private struct VPICModel: Decodable {
    let Model_Name: String
}

private struct VPICResponse<Item: Decodable>: Decodable {
    let Results: [Item]
}

/// Bundled VehicleCatalog.json (make → model → generation) works offline. When online, vPIC model names
/// for the chosen make are merged in as models without generations and cached on disk.
actor VehicleCatalog {
    static let shared = VehicleCatalog()
    private var bundled: [CatalogEntry]?

    func makes() -> [CatalogEntry] {
        if let bundled { return bundled }
        let file = Bundle.main.url(forResource: "VehicleCatalog", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(CatalogFile.self, from: $0) }
        let sorted = (file?.makes ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        bundled = sorted
        return sorted
    }

    func offlineModels(_ make: CatalogEntry) -> [CatalogModel] {
        merge(make.models, cached(make))
    }

    func refreshModels(_ make: CatalogEntry, year: Int?) async throws -> [CatalogModel] {
        var path = ["api", "vehicles"]
        if let year { path += ["GetModelsForMakeYear", "make", make.name, "modelyear", String(year)] }
        else { path += ["GetModelsForMake", make.name] }
        let online: [VPICModel] = try await fetch(path)
        var names = cached(make)
        names.append(contentsOf: online.map(\.Model_Name))
        if let url = cacheURL(make), let data = try? JSONEncoder().encode(names) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        return merge(make.models, names)
    }

    /// Catalogue models first (they carry generations); extra names become generation-less models.
    private func merge(_ models: [CatalogModel], _ extra: [String]) -> [CatalogModel] {
        var seen = Set(models.map { $0.name.lowercased() })
        var output = models
        for name in extra.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty && seen.insert(name.lowercased()).inserted {
            output.append(CatalogModel(name: name, generations: []))
        }
        return output.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
        return try JSONDecoder().decode(VPICResponse<T>.self, from: data).Results
    }
}

/// Make → model → generation. A model without generations is chosen directly.
struct CatalogPicker: View {
    let year: Int?
    let initialMake: String?
    let select: (String, String, CatalogGeneration?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var makes: [CatalogEntry] = []
    @State private var models: [CatalogModel] = []
    @State private var make: CatalogEntry?
    @State private var model: CatalogModel?
    @State private var query = ""
    @State private var refreshing = false
    @State private var offline = false

    var body: some View {
        NavigationStack {
            Group {
                if let make, let model {
                    List {
                        ForEach(model.generations) { generation in
                            Button {
                                select(make.name, model.name, generation)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: generation.name)
                                    if !generation.years.isEmpty {
                                        Text(verbatim: generation.years).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Button("Kasayı bilmiyorum") {
                            select(make.name, model.name, nil)
                            dismiss()
                        }.foregroundStyle(.secondary)
                    }
                } else if let make {
                    let filtered = models.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                    List {
                        if offline {
                            Label("Çevrimdışı liste gösteriliyor", systemImage: "wifi.slash").font(.caption).foregroundStyle(.secondary)
                        }
                        if filtered.isEmpty {
                            Text("Eşleşen model bulunamadı").foregroundStyle(.secondary)
                        }
                        ForEach(filtered) { item in
                            Button {
                                if item.generations.isEmpty {
                                    select(make.name, item.name, nil)
                                    dismiss()
                                } else {
                                    model = item
                                    query = ""
                                }
                            } label: {
                                HStack {
                                    Text(verbatim: item.name)
                                    Spacer()
                                    if !item.generations.isEmpty {
                                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    List(makes.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                        Button { make = item; query = "" } label: { Text(verbatim: item.name) }
                    }
                }
            }
            .navigationTitle(model != nil ? "Kasa seç" : (make == nil ? "Marka seç" : "Model seç"))
            .searchable(text: $query, prompt: make == nil ? "Marka ara" : "Model ara")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model != nil { Button("Modellere dön") { model = nil; query = "" } }
                    else if make != nil { Button("Markalara dön") { make = nil; query = "" } }
                    else { Button("Kapat") { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) { if refreshing { ProgressView() } }
            }
        }
        .task {
            makes = await VehicleCatalog.shared.makes()
            if let initialMake, make == nil { make = makes.first { $0.name == initialMake } }
        }
        .task(id: make?.id ?? "") {
            guard let current = make else { return }
            models = await VehicleCatalog.shared.offlineModels(current)
            offline = false
            refreshing = true
            defer { refreshing = false }
            do {
                let fresh = try await VehicleCatalog.shared.refreshModels(current, year: year)
                if !Task.isCancelled, make?.id == current.id { models = fresh }
            } catch {
                if !Task.isCancelled { offline = true }
            }
        }
    }
}
