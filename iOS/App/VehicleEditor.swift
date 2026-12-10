import SwiftUI

// MARK: - Vehicle profile editor (catalog only, no free-text form)

struct VehicleEditor: View {
    @State var vehicle: Vehicle
    @ObservedObject var app: Session
    @State private var vinConsent = false
    @State private var finding = false
    @State private var showingCatalog = false
    @State private var pickerMake: String?
    @State private var candidates: [VehicleMatch] = []
    @State private var status: String?
    let save: (Vehicle) -> Void
    @Environment(\.dismiss) private var dismiss

    private var years: [String] {
        let current = Calendar.current.component(.year, from: Date())
        var list = (1996...(current + 1)).reversed().map(String.init)
        if !vehicle.year.isEmpty && !list.contains(vehicle.year) { list.insert(vehicle.year, at: 0) }
        return list
    }
    private var redlines: [String] {
        var list = stride(from: 4000, through: 9500, by: 250).map(String.init)
        if !vehicle.redline.isEmpty && !list.contains(vehicle.redline) { list.append(vehicle.redline) }
        return list.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }
    private var chosen: Bool { !vehicle.brand.isEmpty && !vehicle.model.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { vinConsent = true } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "barcode.viewfinder", color: .green, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Aracı VIN ile otomatik tanı").font(.headline)
                                Text(app.connected ? "Adaptör üzerinden VIN okunur" : "Önce adaptöre bağlan")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if finding { ProgressView() }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!app.connected || app.working || finding)
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                } footer: {
                    Text("Tanınmazsa aşağıdan marka, model ve kasayı seç.")
                }
                Section {
                    Button { pickerMake = nil; showingCatalog = true } label: {
                        HStack(spacing: 12) {
                            if chosen {
                                BrandBadge(make: vehicle.brand, size: 38)
                            } else {
                                IconTile(symbol: "car.side.fill", color: .blue, size: 38)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                if chosen {
                                    Text(verbatim: "\(vehicle.brand) \(vehicle.catalogName ?? vehicle.model)").font(.headline)
                                } else {
                                    Text("Marka, model ve kasa seç").font(.headline)
                                }
                                if chosen && vehicle.catalogID == nil {
                                    Text("Kodlama için kasa seçilmedi").font(.caption).foregroundStyle(.orange)
                                } else {
                                    Text("Liste kodlama veritabanıyla aynıdır").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Picker("Model yılı", selection: $vehicle.year) {
                        Text("Belirtilmedi").tag("")
                        ForEach(years, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                } header: { Text("Araç") }
                Section("VIN") {
                    if let vin = vehicle.vin {
                        Text(vin).font(.system(.body, design: .monospaced)).privacySensitive()
                        Button("VIN’i kaldır", role: .destructive) { vehicle.vin = nil }.disabled(finding)
                    }
                    if vehicle.vin == nil {
                        Text("VIN henüz okunmadı").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Yakıt tipi", selection: $vehicle.fuel) {
                        Text("Benzin").tag("")
                        Text("Dizel").tag("diesel")
                    }
                    Picker("Kırmızı bölge başlangıcı", selection: $vehicle.redline) {
                        Text("Otomatik").tag("")
                        ForEach(redlines, id: \.self) { Text(verbatim: "\($0) rpm").tag($0) }
                    }
                    Toggle("Favori araç", isOn: $vehicle.favorite)
                } header: { Text("Gösterge") }
            }
            .sheet(isPresented: $showingCatalog) {
                CatalogPicker(initialMake: pickerMake) { make, model, generation in
                    vehicle.brand = make
                    vehicle.model = model
                    vehicle.catalogID = generation?.id
                    vehicle.catalogName = generation?.name
                }
            }
            .confirmationDialog("VIN kaydedilsin mi?", isPresented: $vinConsent, titleVisibility: .visible) {
                Button("VIN’i oku") {
                    Task {
                        finding = true
                        defer { finding = false }
                        do {
                            let vin = try await app.readVIN()
                            vehicle.vin = vin
                            await identify(vin)
                        } catch { status = error.localizedDescription }
                    }
                }
            } message: {
                Text("VIN bu araç profilinde cihazda saklanır. Kodlama yaparken, yedeğin aynı araca geri yüklenmesini sağlamak için şifreli olarak sunucuya da gönderilir.")
            }
            .confirmationDialog("Hangisi senin aracın?", isPresented: Binding(get: { !candidates.isEmpty }, set: { if !$0 { candidates = [] } }),
                                titleVisibility: .visible, presenting: candidates) { list in
                ForEach(list) { match in
                    Button(match.make + " " + match.generation.name + " · " + match.generation.years) { apply(match) }
                }
            } message: { _ in Text("VIN birden fazla kasayla eşleşti.") }
            .navigationTitle("Araç Profili")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") {
                        vehicle.brand = vehicle.brand.trimmingCharacters(in: .whitespacesAndNewlines)
                        vehicle.model = vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(vehicle); dismiss()
                    }.disabled(!chosen)
                }
            }
        }
    }

    private func apply(_ match: VehicleMatch) {
        vehicle.brand = match.make
        vehicle.model = match.model
        vehicle.catalogID = match.generation.id
        vehicle.catalogName = match.generation.name
        if vehicle.year.isEmpty, let range = match.generation.range, range.lowerBound == range.upperBound {
            vehicle.year = String(range.lowerBound)
        }
        status = String(localized: "Araç VIN ile tanındı.")
        candidates = []
    }

    /// Offline: manufacturer from VIN characters 1–3, generation from the model code where the make encodes it.
    private func identify(_ vin: String) async {
        let result = VINResolver.resolve(vin, in: await VehicleCatalog.shared.makes(),
                                         currentYear: Calendar.current.component(.year, from: Date()))
        switch result.matches.count {
        case 1: apply(result.matches[0])
        case 2...: candidates = Array(result.matches.prefix(8))
        default:
            if let make = result.makes.first {
                status = String(localized: "Marka bulundu, modeli ve kasayı seç.")
                pickerMake = make
                showingCatalog = true
            } else {
                status = String(localized: "VIN ile araç bulunamadı, listeden seç.")
            }
        }
    }
}
