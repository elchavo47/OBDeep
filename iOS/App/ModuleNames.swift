import SwiftUI

/// Plain-language name and system group for a coding module, from the words in its technical name
/// (e.g. CENTRAL_ELECTRONICS_09 → "Merkezi elektronik", Aydınlatma ve gövde). Unknown names keep their technical
/// name in the "Diğer" group.
enum ModuleSystem: Int, CaseIterable, Identifiable {
    case body, display, assist, comfort, drive, safety, other

    var id: Int { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .body: return "Aydınlatma ve gövde"
        case .display: return "Gösterge ve multimedya"
        case .assist: return "Sürüş asistanları ve kameralar"
        case .comfort: return "Konfor ve klima"
        case .drive: return "Motor ve aktarma"
        case .safety: return "Fren, direksiyon ve airbag"
        case .other: return "Diğer modüller"
        }
    }

    var symbol: String {
        switch self {
        case .body: return "lightbulb.fill"
        case .display: return "gauge.with.dots.needle.67percent"
        case .assist: return "camera.fill"
        case .comfort: return "fan.fill"
        case .drive: return "gearshape.2.fill"
        case .safety: return "shield.lefthalf.filled"
        case .other: return "cpu"
        }
    }

    func color(_ theme: Palette) -> Color {
        switch self {
        case .body: return theme.amber
        case .display: return theme.accent
        case .assist: return theme.cyan
        case .comfort: return theme.green
        case .drive: return theme.violet
        case .safety: return theme.red
        case .other: return theme.muted
        }
    }
}

struct ModuleName {
    let title: String
    let system: ModuleSystem

    /// Rules in order, most specific first: any of the words (whole "_"-separated tokens) in the technical name.
    private static let rules: [(words: [String], title: String.LocalizationValue, system: ModuleSystem)] = [
        (["PARKING_BRAKE", "EPB", "EMF"], "Elektrikli el freni", .safety),
        (["PARKING_HEATER", "AUX_HEATER", "AUXILIARY_HEATER", "HEATER"], "Ek ısıtıcı", .comfort),
        (["STEERING_COLUMN", "SZL", "SCCM", "STEERING_WHEEL"], "Direksiyon kolonu elektroniği", .comfort),
        (["DOOR_DRIVER", "DRIVER_DOOR", "DDM"], "Sürücü kapısı", .body),
        (["DOOR_PASSENGER", "PASSENGER_DOOR", "PDM"], "Yolcu kapısı", .body),
        (["DOOR_REAR_LEFT", "DOOR_REAR_RIGHT", "REAR_DOOR"], "Arka kapı", .body),
        (["DOOR"], "Kapı modülü", .body),
        (["CENTRAL_ELECTRONICS", "BCM", "BODY_CONTROL", "BSI", "SAM", "FRM", "REM", "JBBFE", "JBE", "BDC", "FEM", "UCH"],
         "Merkezi elektronik", .body),
        (["FRONT_MODULE"], "Ön elektronik modülü", .body),
        (["IPDM", "PDU", "FUSE"], "Güç dağıtım modülü", .body),
        (["TRAILER"], "Römork", .body),
        (["HEADLIGHT", "HEADLAMP", "LIGHT", "LIGHTING", "LHM", "TMS", "AFS"], "Farlar", .body),
        (["REAR_LID", "TAILGATE", "TRUNK", "HKFM", "LIFTGATE"], "Bagaj kapağı", .body),
        (["WIPER"], "Silecek", .body),
        (["HEAD_UP", "HUD"], "Head-up ekran", .display),
        (["CLUSTER", "INSTRUMENT", "INSTRUMENTS", "DASHBOARD", "KOMBI", "IPC", "KI"], "Gösterge paneli", .display),
        (["AUDIO", "AMPLIFIER", "SOUND", "ASD", "ACM"], "Ses sistemi", .display),
        (["INFOTAINMENT", "MULTIMEDIA", "RADIO", "HEAD_UNIT", "HU", "NAVIGATION", "IVI", "MMC", "MIB", "APIM", "SYNC"],
         "Multimedya ve radyo", .display),
        (["TELEMATICS", "PHONE", "EMERGENCY_CALL", "ECALL", "TCU", "OCU"], "Telematik ve acil çağrı", .display),
        (["DISPLAY"], "Ekran", .display),
        (["ADAS_ACC", "ACC", "CRUISE", "DISTANCE", "RADAR"], "Adaptif hız sabitleyici (ACC)", .assist),
        (["CAMERA", "FRONT_CAMERA", "KAFAS", "TRSVC", "IPMA"], "Kamera", .assist),
        (["PARK", "PARKING", "PARKING_AID", "PARK_ASSIST", "PDC", "PMA", "PAM"], "Park sensörleri ve park asistanı", .assist),
        (["LANE", "LANE_ASSIST"], "Şerit takip asistanı", .assist),
        (["SIDE_ASSIST", "BLIND_SPOT", "BLIS", "SAS"], "Kör nokta asistanı", .assist),
        (["NIGHT_VISION", "NIVI"], "Gece görüş", .assist),
        (["ADAS"], "Sürüş asistanı", .assist),
        (["CLIMATE", "HVAC", "AIR_CONDITIONING", "IHKA", "IHKR", "CLIMATRONIC"], "Klima", .comfort),
        (["ACCESS_START", "KEYLESS", "KESSY", "PASSIVE_ENTRY", "CAS", "EZS", "IMMOBILIZER"], "Anahtarsız giriş ve çalıştırma", .comfort),
        (["SEAT", "CFAS", "CBFS"], "Koltuk", .comfort),
        (["SUNROOF", "ROOF", "FZD"], "Tavan ve sunroof", .comfort),
        (["MIRROR"], "Ayna", .comfort),
        (["ALL_WHEEL_DRIVE", "AWD", "HALDEX", "FOUR_WHEEL", "TRANSFER_CASE"], "Dört çeker", .drive),
        (["TRANSMISSION", "GEARBOX", "TCM", "DSG", "EGS"], "Şanzıman", .drive),
        (["ENGINE", "ECM", "PCM", "DME", "DDE"], "Motor", .drive),
        (["CHARGER", "CHARGING", "OBC"], "Şarj", .drive),
        (["HYBRID", "ELECTRIC_DRIVE", "HV_BATTERY", "BMS"], "Elektrikli sürüş", .drive),
        (["BATTERY", "ENERGY", "BATTERY_REGULATION"], "Akü ve enerji yönetimi", .drive),
        (["FUEL"], "Yakıt sistemi", .drive),
        (["BRAKES", "BRAKE", "ABS", "ESC", "ESP", "DSC"], "Fren, ABS ve ESP", .safety),
        (["AIRBAG", "SRS", "ACSM", "RCM"], "Airbag", .safety),
        (["STEERING", "EPS", "POWER_STEERING", "PSCM"], "Direksiyon", .safety),
        (["SUSPENSION", "LEVEL", "DAMPING", "AIR_SUSPENSION"], "Süspansiyon", .safety),
        (["TIRE", "TYRE", "TPMS", "RDC"], "Lastik basıncı", .safety),
        (["GATEWAY", "GWM", "ZGW"], "Ağ geçidi (gateway)", .other),
    ]

    init(_ technical: String) {
        let upper = technical.uppercased()
        let padded = "_" + upper.replacingOccurrences(of: " ", with: "_") + "_"
        for rule in Self.rules where rule.words.contains(where: { padded.contains("_" + $0 + "_") }) {
            title = String(localized: rule.title)
            system = rule.system
            return
        }
        title = technical.replacingOccurrences(of: "_", with: " ")
        system = .other
    }
}
