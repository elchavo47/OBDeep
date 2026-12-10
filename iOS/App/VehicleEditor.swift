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

    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    hero
                    vinCard
                    vehicleCard
                    dialCard
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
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

    // MARK: cards

    private var hero: some View {
        HStack(spacing: 14) {
            Group {
                if chosen { BrandBadge(make: vehicle.brand, size: 58) }
                else {
                    Image(systemName: "car.side.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Araç profili").font(.caption2.weight(.heavy)).tracking(1.1).textCase(.uppercase).opacity(0.78)
                Text(verbatim: chosen ? "\(vehicle.brand) \(vehicle.catalogName ?? vehicle.model)" : String(localized: "Yeni araç"))
                    .font(.title3.weight(.bold)).lineLimit(2)
                Text(verbatim: [vehicle.year, vehicle.vin ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption.monospacedDigit()).opacity(0.8).lineLimit(1).privacySensitive()
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        .background { HeroArtwork(name: "CodingHero", anchor: .trailing, shade: 0.8) }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.15), radius: 14, y: 6)
    }

    private func card<Content: View>(_ title: LocalizedStringKey, symbol: String, color: Color, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, color: color, size: 32)
                Text(title).font(.headline)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftedCard(radius: 22)
    }

    /// A tappable row inside a card: title, value and a trailing chevron.
    private func row(_ title: LocalizedStringKey, value: String, muted: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.subheadline).foregroundStyle(theme.text)
            Spacer(minLength: 8)
            Text(verbatim: value).font(.subheadline.weight(.semibold)).foregroundStyle(muted ? theme.muted : theme.accent).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)).foregroundStyle(theme.muted)
        }
        .padding(.horizontal, 14).frame(height: 48)
        .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    private var vinCard: some View {
        card("VIN ile otomatik tanı", symbol: "barcode.viewfinder", color: theme.green) {
            Text(app.connected ? "Adaptör üzerinden VIN okunur" : "Önce adaptöre bağlan").font(.caption).foregroundStyle(theme.muted)
            if let vin = vehicle.vin {
                HStack {
                    Text(vin).font(.system(.subheadline, design: .monospaced).weight(.semibold)).privacySensitive()
                    Spacer()
                    Button("VIN’i kaldır", role: .destructive) { vehicle.vin = nil }
                        .font(.caption.weight(.semibold)).disabled(finding)
                }
                .padding(12)
                .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            Button { vinConsent = true } label: {
                HStack(spacing: 8) {
                    if finding { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "barcode.viewfinder") }
                    Text(vehicle.vin == nil ? "VIN’i oku" : "VIN’i tekrar oku")
                }
                .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(LinearGradient(colors: [theme.green, theme.cyan], startPoint: .leading, endPoint: .trailing), in: Capsule())
                .opacity(!app.connected || app.working || finding ? 0.5 : 1)
            }
            .buttonStyle(PressScale())
            .disabled(!app.connected || app.working || finding)
            if let status { Text(status).font(.caption).foregroundStyle(theme.muted) }
            Text("Tanınmazsa aşağıdan marka, model ve kasayı seç.").font(.caption2).foregroundStyle(theme.muted)
        }
    }

    private var vehicleCard: some View {
        card("Araç", symbol: "car.side.fill", color: theme.accent) {
            Button { pickerMake = nil; showingCatalog = true } label: {
                HStack(spacing: 12) {
                    if chosen { BrandBadge(make: vehicle.brand, size: 40) }
                    else { IconTile(symbol: "magnifyingglass", color: theme.accent, size: 40) }
                    VStack(alignment: .leading, spacing: 2) {
                        if chosen {
                            Text(verbatim: "\(vehicle.brand) \(vehicle.catalogName ?? vehicle.model)").font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
                        } else {
                            Text("Marka, model ve kasa seç").font(.subheadline.weight(.bold)).foregroundStyle(theme.text)
                        }
                        if chosen && vehicle.catalogID == nil {
                            Text("Kodlama için kasa seçilmedi").font(.caption).foregroundStyle(theme.amber)
                        } else {
                            Text("Liste kodlama veritabanıyla aynıdır").font(.caption).foregroundStyle(theme.muted)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.heavy)).foregroundStyle(theme.accent)
                        .frame(width: 28, height: 28).background(theme.accent.opacity(0.12), in: Circle())
                }
                .padding(12)
                .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            Menu {
                Picker("Model yılı", selection: $vehicle.year) {
                    Text("Belirtilmedi").tag("")
                    ForEach(years, id: \.self) { Text(verbatim: $0).tag($0) }
                }
            } label: {
                row("Model yılı", value: vehicle.year.isEmpty ? String(localized: "Belirtilmedi") : vehicle.year, muted: vehicle.year.isEmpty)
            }
            Toggle(isOn: $vehicle.favorite) {
                Label("Favori araç", systemImage: "star.fill").font(.subheadline)
            }
            .tint(theme.amber)
            .padding(.horizontal, 14).frame(height: 48)
            .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func fuelName(_ value: String?) -> String {
        switch value {
        case "diesel": return String(localized: "Dizel")
        case "petrol": return String(localized: "Benzin")
        default: return String(localized: "Bilinmiyor")
        }
    }

    private var dialCard: some View {
        card("Gösterge", symbol: "gauge.with.dots.needle.67percent", color: theme.violet) {
            Text("Yakıt tipi").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
            HStack(spacing: 4) {
                fuelSegment("Otomatik", value: "")
                fuelSegment("Benzin", value: "petrol")
                fuelSegment("Dizel", value: "diesel")
            }
            .padding(3)
            .background(theme.raised.opacity(0.7), in: Capsule())
            Text(vehicle.fuel.isEmpty
                 ? (vehicle.fuelDetected == nil
                    ? String(localized: "Araç bağlanınca yakıt tipi araçtan okunur; okunamazsa senden seçmen istenir.")
                    : String(format: String(localized: "Araçtan okunan: %@"), fuelName(vehicle.fuelDetected)))
                 : String(localized: "Elle seçildi; araçtan okunan değer kullanılmaz."))
                .font(.caption).foregroundStyle(theme.muted)
            Menu {
                Picker("Kırmızı bölge başlangıcı", selection: $vehicle.redline) {
                    Text("Otomatik").tag("")
                    ForEach(redlines, id: \.self) { Text(verbatim: "\($0) rpm").tag($0) }
                }
            } label: {
                row("Kırmızı bölge başlangıcı",
                    value: vehicle.redline.isEmpty
                        ? String(format: String(localized: "Otomatik (%@ rpm)"), vehicle.fuelType == "diesel" ? "4500" : "6500")
                        : "\(vehicle.redline) rpm")
            }
        }
    }

    private func fuelSegment(_ title: LocalizedStringKey, value: String) -> some View {
        let selected = vehicle.fuel == value
        return Button { withAnimation(.easeOut(duration: 0.15)) { vehicle.fuel = value } } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .white : theme.text)
                .frame(maxWidth: .infinity).frame(height: 38)
                .background {
                    if selected {
                        Capsule().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
