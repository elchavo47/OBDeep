import Foundation

struct Vehicle: Identifiable, Codable {
    var id = UUID()
    var name = ""
    var brand = ""
    var model = ""
    var generation = ""
    var year = ""
    var engine = ""
    var engineCode = ""
    /// Fuel the user chose: "petrol", "diesel", or "" to use what the car reports (`fuelDetected`).
    var fuel = ""
    /// Fuel type read from the car (mode 01 PID 51), "petrol" / "diesel"; nil until read.
    var fuelDetected: String?
    var transmission = ""
    var platform = ""
    var redline = ""
    var favorite = false
    var vin: String?
    /// Coding catalogue generation (VehicleCatalog.json / server generations.id) and its display name.
    var catalogID: String?
    var catalogName: String?
    /// The fuel the dials use: the user's choice, else what the car reported; nil when neither is known.
    var fuelType: String? { fuel.isEmpty ? fuelDetected : fuel }
    var title: String { name.isEmpty ? "\(brand) \(model)" : name }
    var subtitle: String { [brand, catalogName ?? model, year, platform].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct DiagnosticCode: Identifiable, Codable, Hashable {
    let code: String
    let status: String
    var id: String { code + status }
    var title: String {
        switch code {
        case "P0300": return "Rastgele veya birden fazla silindirde ateşleme düzensizliği"
        case "P0301": return "Silindir 1 ateşleme düzensizliği"
        case "P0171": return "Karışım fakir, sıra 1"
        case "P0420": return "Katalizör verimliliği eşik altında, sıra 1"
        case "P0101": return "Hava kütle ölçer aralık veya performans hatası"
        case "P0113": return "Emme havası sıcaklık sensörü yüksek sinyal"
        case "U0100": return "Motor kontrol ünitesiyle iletişim kaybı"
        case "C0035": return "Sol ön tekerlek hız sensörü arızası"
        case "B1000": return "Kontrol ünitesi arızası"
        default: return "Yerel açıklama bulunamadı"
        }
    }
    /// The built-in description, or nil when only the offline pack (or nothing) can describe the code.
    var knownTitle: String? {
        let text = title
        return text == "Yerel açıklama bulunamadı" ? nil : text
    }
    /// DTC family from the first letter (SAE J2012).
    var category: String {
        switch code.first {
        case "P": return "Motor / aktarma"
        case "C": return "Şasi"
        case "B": return "Gövde"
        case "U": return "Ağ / iletişim"
        default: return "Diğer"
        }
    }
}

struct FreezeReading: Identifiable, Codable {
    let id: Int
    let label: String
    let unit: String
    let value: Double
}

struct Report: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var mil: Bool?
    var codes: [DiagnosticCode] = []
    var unavailable: [String] = []
    var freezeCode: String?
    var readiness: String?
    var freezeReadings: [FreezeReading]?
    var monitors: [String: Bool]?
    enum Phase: String, Codable { case beforeClear, afterClear }
    var phase: Phase?
    var clearID: UUID?

    static let groups = ["Kayıtlı", "Bekleyen", "Kalıcı"]
    var hasResponse: Bool { Self.groups.contains { !unavailable.contains($0) } }
    var label: String {
        switch phase {
        case .beforeClear: return "Silme öncesi"
        case .afterClear: return "Silme sonrası"
        case nil: return "DTC taraması"
        }
    }

    func changes(since previous: Report) -> (added: [DiagnosticCode], absent: [DiagnosticCode]) {
        let comparable = Set(Self.groups).subtracting(unavailable).subtracting(previous.unavailable)
        let old = Set(previous.codes.filter { comparable.contains($0.status) })
        let new = Set(codes.filter { comparable.contains($0.status) })
        return (new.subtracting(old).sorted { $0.id < $1.id }, old.subtracting(new).sorted { $0.id < $1.id })
    }

    var exportText: String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
}

struct Preferences: Codable {
    var theme = "system"
    var language: String?
    var protocolOverride: String?
    var autoConnect: Bool?
    /// Last BLE adapter that reached the ECU; the app reconnects to it at launch unless turned off.
    var lastAdapter: String?
    var lastAdapterName: String?
    var autoConnectAdapter: Bool?
    var speed = "km/h"
    var temperature = "°C"
    var pressure = "kPa"
    var animations = true
    var haptics = true
    var reconnect = false
    var host = "192.168.0.10"
    var port = "35000"
    var backend = ""
    var fingerprints: String?
    var sensor = 13
    /// Dial needle colour (`NeedleStyle` raw value); nil = red.
    var needle: String?
}

struct Garage: Codable {
    var vehicles: [Vehicle] = []
    var active: UUID?
    var preferences = Preferences()
    var reports: [String: [Report]] = [:]
}
