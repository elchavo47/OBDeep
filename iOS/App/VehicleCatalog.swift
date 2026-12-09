import Foundation
import SwiftUI

/// The bundled VehicleCatalog.json is generated from the coding database (scripts/build_vehicle_catalog.py),
/// so every selectable vehicle has a matching generation on the server. No network access.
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
}

/// Make → model → generation. A model without generations is chosen directly.
struct CatalogPicker: View {
    let initialMake: String?
    let select: (String, String, CatalogGeneration?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var makes: [CatalogEntry] = []
    @State private var make: CatalogEntry?
    @State private var model: CatalogModel?
    @State private var query = ""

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
                    let filtered = make.models.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                    List {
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
                        Button { make = item; query = "" } label: {
                            HStack(spacing: 12) {
                                BrandBadge(make: item.name, size: 34)
                                Text(verbatim: item.name).font(.body.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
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
            }
        }
        .task {
            makes = await VehicleCatalog.shared.makes()
            if let initialMake, make == nil { make = makes.first { $0.name == initialMake } }
        }
    }
}
