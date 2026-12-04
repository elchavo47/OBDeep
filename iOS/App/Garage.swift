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
    var fuel = ""
    var transmission = ""
    var platform = ""
    var redline = ""
    var favorite = false
    var vin: String?
    var title: String { name.isEmpty ? "\(brand) \(model)" : name }
    var subtitle: String { [brand, model, year, platform].filter { !$0.isEmpty }.joined(separator: " · ") }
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
        default: return "Yerel açıklama bulunamadı"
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
}

struct Preferences: Codable {
    var theme = "system"
    var language: String?
    var protocolOverride: String?
    var autoConnect: Bool?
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
}

struct Garage: Codable {
    var vehicles: [Vehicle] = []
    var active: UUID?
    var preferences = Preferences()
    var reports: [String: [Report]] = [:]
}
