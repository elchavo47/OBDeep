import Foundation
import SwiftUI

struct CatalogMake: Decodable, Identifiable {
    let MakeId: Int
    let MakeName: String
    var id: Int { MakeId }
}

struct CatalogModel: Decodable, Identifiable {
    let Model_ID: Int
    let Model_Name: String
    var id: Int { Model_ID }
}

private struct CatalogResponse<Item: Decodable>: Decodable {
    let Results: [Item]
}

actor VehicleCatalog {
    static let shared = VehicleCatalog()
    private var cachedMakes: [CatalogMake]?

    func makes() async throws -> [CatalogMake] {
        if let cachedMakes { return cachedMakes }
        let output: [CatalogMake] = try await fetch(["api", "vehicles", "GetMakesForVehicleType", "car"])
        let vehicles = Dictionary(grouping: output, by: \.id).compactMap { $0.value.first }
            .sorted { $0.MakeName.localizedStandardCompare($1.MakeName) == .orderedAscending }
        cachedMakes = vehicles
        return vehicles
    }

    func models(make: CatalogMake, year: Int?) async throws -> [CatalogModel] {
        let expected: [CatalogModel]
        if let year {
            expected = try await fetch(["api", "vehicles", "GetModelsForMakeIdYear", "makeId", String(make.id), "modelyear", String(year)])
        } else {
            expected = try await fetch(["api", "vehicles", "GetModelsForMakeId", String(make.id)])
        }
        return Dictionary(grouping: expected, by: \.id).compactMap { $0.value.first }
            .sorted { $0.Model_Name.localizedStandardCompare($1.Model_Name) == .orderedAscending }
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
    @State private var makes: [CatalogMake] = []
    @State private var models: [CatalogModel] = []
    @State private var selected: CatalogMake?
    @State private var query = ""
    @State private var isLoading = true
    @State private var error: String?
    @State private var retry = UUID()

    var body: some View {
        NavigationStack {
            Group {
                if isLoading { ProgressView() }
                else if let error {
                    VStack(spacing: 12) {
                        Text(error).font(.subheadline)
                        Button("Tekrar dene") { retry = UUID() }.buttonStyle(.bordered)
                    }.padding()
                } else if let make = selected {
                    let filtered = models.filter { query.isEmpty || $0.Model_Name.localizedCaseInsensitiveContains(query) }
                    if filtered.isEmpty {
                        Text("Eşleşen model bulunamadı").foregroundStyle(.secondary)
                    } else {
                        List(filtered) { model in
                            Button(model.Model_Name) {
                                select(make.MakeName, model.Model_Name)
                                dismiss()
                            }
                        }
                    }
                } else {
                    List(makes.filter { query.isEmpty || $0.MakeName.localizedCaseInsensitiveContains(query) }) { make in
                        Button(make.MakeName) { selected = make; query = "" }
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
            }
        }
        .task(id: "\(selected?.id ?? 0)/\(retry)") {
            isLoading = true
            error = nil
            do {
                if let selected { models = try await VehicleCatalog.shared.models(make: selected, year: year) }
                else { makes = try await VehicleCatalog.shared.makes() }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { isLoading = false }
        }
    }
}
