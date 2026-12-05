import Foundation

enum OBDError: LocalizedError {
    case disconnected, timeout, invalid, busy, noData, unsupported, rejected(String), unsafe
    var errorDescription: String? {
        switch self {
        case .disconnected: return "Adaptör bağlantısı kesildi."
        case .timeout: return "Adaptör zamanında yanıt vermedi."
        case .invalid: return "Adaptör veya ECU yanıtı geçersiz."
        case .busy: return "Adaptörde başka bir işlem sürüyor."
        case .noData: return "ECU veri döndürmedi."
        case .unsupported: return "Bu adaptör veya bağlantı profili desteklenmiyor."
        case .rejected(let value): return value
        case .unsafe: return "Silmek için araç durmalı ve motor kapalı, kontak açık olmalı."
        }
    }
}

enum ELM {
    static func rows(_ raw: String, request: String) -> [String] {
        raw.uppercased().replacingOccurrences(of: "SEARCHING...", with: "")
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: ">", with: "").filter { !$0.isWhitespace } }
            .filter { !$0.isEmpty && $0 != request.uppercased().filter { !$0.isWhitespace } }
            // K-line (ISO 9141 / KWP) adapters print "BUS INIT: ...OK" before the first reply.
            .filter { $0.range(of: "^BUSINIT:\\.*OK$", options: .regularExpression) == nil }
    }

    static func hex(_ text: String) -> [UInt8]? {
        guard text.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: 2)
            guard let byte = UInt8(text[start..<end], radix: 16) else { return nil }
            bytes.append(byte)
            start = end
        }
        return bytes
    }

    static func payloads(_ raw: String, request: String, prefix: [UInt8]) throws -> [[UInt8]] {
        let lines = rows(raw, request: request)
        if lines == ["NODATA"] { throw OBDError.noData }
        var output: [[UInt8]] = []
        var assembled: [UInt8] = []
        var announcedLength: Int?
        var nextRow = 0
        for line in lines {
            let pieces = line.split(separator: ":", omittingEmptySubsequences: false)
            if pieces.count == 2 {
                guard let length = announcedLength, let number = Int(pieces[0], radix: 16),
                      number == nextRow % 16, let values = hex(String(pieces[1])) else { throw OBDError.invalid }
                assembled += values
                nextRow += 1
                if assembled.count >= length {
                    let message = Array(assembled.prefix(length))
                    guard message.starts(with: prefix) else { throw OBDError.invalid }
                    output.append(Array(message.dropFirst(prefix.count)))
                    announcedLength = nil
                    assembled = []
                    nextRow = 0
                }
                continue
            }
            guard announcedLength == nil else { throw OBDError.invalid }
            if line.count == 3, let length = Int(line, radix: 16), length >= prefix.count, length <= 4095 {
                announcedLength = length
                continue
            }
            guard let message = hex(line), message.starts(with: prefix) else { throw OBDError.invalid }
            output.append(Array(message.dropFirst(prefix.count)))
        }
        guard announcedLength == nil, !output.isEmpty else { throw OBDError.invalid }
        return output
    }

    static func supported(_ bytes: [UInt8], base: Int) throws -> Set<Int> {
        guard bytes.count == 4 else { throw OBDError.invalid }
        var result = Set<Int>()
        for bit in 0..<32 {
            let mask = UInt8(0x80) >> (bit % 8)
            if bytes[bit / 8] & mask != 0 {
                result.insert(base + bit + 1)
            }
        }
        return result
    }

    static func vin(_ payloads: [[UInt8]]) throws -> String {
        let direct = payloads.compactMap { $0.first == 1 && $0.count == 18 ? String(bytes: $0.dropFirst(), encoding: .ascii) : nil }
        if let first = direct.first, direct.allSatisfy({ $0 == first }), payloads.count == direct.count,
           isVIN(first) { return first }
        let ordered = payloads.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
        guard ordered.count == 5, ordered.enumerated().allSatisfy({ $0.element.count == 5 && $0.element.first == UInt8($0.offset + 1) }) else {
            throw OBDError.invalid
        }
        let data = ordered.flatMap { $0.dropFirst() }.drop(while: { $0 == 0 })
        guard let text = String(bytes: data, encoding: .ascii), isVIN(text) else { throw OBDError.invalid }
        return text
    }

    static func isVIN(_ text: String) -> Bool {
        text.range(of: "^[A-HJ-NPR-Z0-9]{17}$", options: .regularExpression) != nil &&
        text.utf8.count == 17
    }

    static func readiness(_ data: [UInt8]) -> [String: Bool] {
        guard data.count == 4 else { return [:] }
        let continuous = ["Tekleme izleme", "Yakıt sistemi", "Sürekli bileşenler"]
        let spark = ["Katalizör", "Isıtmalı katalizör", "Buhar emisyon sistemi", "İkincil hava", "",
                     "Oksijen sensörü", "Oksijen sensörü ısıtıcısı", "EGR veya VVT"]
        let diesel = ["NMHC katalizörü", "NOx veya SCR", "", "Takviye basıncı", "",
                      "Egzoz gazı sensörü", "Partikül filtresi", "EGR veya VVT"]
        var output: [String: Bool] = [:]
        for (bit, name) in continuous.enumerated() where data[1] & UInt8(1 << bit) != 0 {
            output[name] = data[1] & UInt8(1 << (bit + 4)) == 0
        }
        let monitors = data[1] & 8 == 0 ? spark : diesel
        for (bit, name) in monitors.enumerated() where !name.isEmpty && data[2] & UInt8(1 << bit) != 0 {
            output[name] = data[3] & UInt8(1 << bit) == 0
        }
        return output
    }

    static func codes(_ payload: [UInt8], can: Bool) throws -> [String] {
        let data: [UInt8]
        if can {
            guard let count = payload.first, payload.count >= 1 + Int(count) * 2,
                  payload.dropFirst(1 + Int(count) * 2).allSatisfy({ $0 == 0 }) else { throw OBDError.invalid }
            data = Array(payload.dropFirst().prefix(Int(count) * 2))
        } else {
            guard payload.count.isMultiple(of: 2) else { throw OBDError.invalid }
            data = payload
        }
        let prefixes = ["P", "C", "B", "U"]
        return stride(from: 0, to: data.count, by: 2).compactMap { index in
            let a = data[index], b = data[index + 1]
            guard a != 0 || b != 0 else { return nil }
            return String(format: "%@%d%X%02X", prefixes[Int(a >> 6)], Int((a >> 4) & 3), Int(a & 15), Int(b))
        }
    }
}

struct PID: Identifiable {
    let id: Int
    let title: String
    let unit: String
    let length: Int
    let decode: ([Double]) -> Double
    var request: String { String(format: "01%02X", id) }
    func value(_ bytes: [UInt8]) throws -> Double {
        guard bytes.count == length else { throw OBDError.invalid }
        return decode(bytes.map(Double.init))
    }
    static let registry: [PID] = [
        .init(id: 0x0D, title: "Hız", unit: "km/h", length: 1) { $0[0] },
        .init(id: 0x0C, title: "Motor devri", unit: "rpm", length: 2) { ($0[0] * 256 + $0[1]) / 4 },
        .init(id: 0x05, title: "Soğutma suyu", unit: "°C", length: 1) { $0[0] - 40 },
        .init(id: 0x04, title: "Motor yükü", unit: "%", length: 1) { $0[0] * 100 / 255 },
        .init(id: 0x11, title: "Gaz kelebeği", unit: "%", length: 1) { $0[0] * 100 / 255 },
        .init(id: 0x0F, title: "Emme havası", unit: "°C", length: 1) { $0[0] - 40 },
        .init(id: 0x0B, title: "Manifold basıncı", unit: "kPa", length: 1) { $0[0] },
        .init(id: 0x10, title: "Hava akışı", unit: "g/s", length: 2) { ($0[0] * 256 + $0[1]) / 100 },
        .init(id: 0x2F, title: "Yakıt seviyesi", unit: "%", length: 1) { $0[0] * 100 / 255 },
        .init(id: 0x1F, title: "Motor çalışma süresi", unit: "s", length: 2) { $0[0] * 256 + $0[1] },
        .init(id: 0x42, title: "ECU voltajı", unit: "V", length: 2) { ($0[0] * 256 + $0[1]) / 1000 },
        .init(id: 0x33, title: "Atmosfer basıncı", unit: "kPa", length: 1) { $0[0] },
        .init(id: 0x46, title: "Ortam sıcaklığı", unit: "°C", length: 1) { $0[0] - 40 },
        .init(id: 0x5C, title: "Motor yağı", unit: "°C", length: 1) { $0[0] - 40 },
        .init(id: 0x0A, title: "Yakıt basıncı", unit: "kPa", length: 1) { $0[0] * 3 },
        .init(id: 0x06, title: "Kısa dönem yakıt düzeltmesi B1", unit: "%", length: 1) { ($0[0] - 128) * 100 / 128 },
        .init(id: 0x07, title: "Uzun dönem yakıt düzeltmesi B1", unit: "%", length: 1) { ($0[0] - 128) * 100 / 128 },
        .init(id: 0x5E, title: "Yakıt debisi", unit: "L/h", length: 2) { ($0[0] * 256 + $0[1]) / 20 },
        .init(id: 0x14, title: "Oksijen sensörü 1", unit: "V", length: 2) { $0[0] / 200 }
    ]
}

/// UDS (ISO 14229) ReadDataByIdentifier (0x22) and WriteDataByIdentifier (0x2E) for ECU coding.
/// The server computes every write command; these helpers only build the read request and parse
/// the ECU's reply. A negative response (0x7F) throws `.rejected` with the reason code.
enum UDS {
    /// Human text for the common negative-response codes, so a refused write is understandable.
    static func reason(_ code: UInt8) -> String {
        switch code {
        case 0x10: return "genel ret"
        case 0x13: return "mesaj uzunluğu/biçimi hatalı"
        case 0x22: return "koşullar uygun değil"
        case 0x31: return "istek aralık dışında"
        case 0x33: return "güvenlik erişimi reddedildi"
        case 0x35: return "geçersiz anahtar"
        case 0x36: return "deneme sınırı aşıldı"
        case 0x37: return "bekleme süresi dolmadı"
        case 0x7E, 0x7F: return "hizmet bu oturumda desteklenmiyor"
        default: return String(format: "0x%02X", code)
        }
    }

    /// The hex request that reads a data identifier, e.g. did "3001" -> "22 30 01".
    static func read(did: String) -> String {
        "22 " + stride(from: 0, to: did.count, by: 2).map { i in
            String(Array(did)[i..<min(i + 2, did.count)])
        }.joined(separator: " ")
    }

    /// Parses the ECU reply to a read/write and returns the data bytes after the echoed service+DID.
    /// `service` is 0x62 for a read reply, 0x6E for a write reply; `did` is the 2-byte identifier.
    static func payload(_ raw: String, service: UInt8, did: String) throws -> [UInt8] {
        guard let identifier = ELM.hex(did), identifier.count == 2 else { throw OBDError.invalid }
        for bytes in messages(raw) {
            if bytes.count >= 3 && bytes[0] == 0x7F {
                if bytes[2] == 0x78 { continue } // response pending: the real answer follows
                throw OBDError.rejected(reason(bytes[2]))
            }
            if bytes.count >= 3 && bytes[0] == service && bytes[1] == identifier[0] && bytes[2] == identifier[1] {
                return Array(bytes.dropFirst(3))
            }
        }
        throw OBDError.noData
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    /// Every UDS message in an ELM reply, with multi-frame ISO-TP answers reassembled. With CAN auto-formatting
    /// and headers off, a long answer (e.g. 62 06 00 + long coding) arrives as a length line ("01B") followed by
    /// numbered frames ("0:620600…", "1:…"); single-frame answers are plain hex lines.
    static func messages(_ raw: String) -> [[UInt8]] {
        var output: [[UInt8]] = []
        var assembled: [UInt8] = []
        var announced: Int?
        for line in ELM.rows(raw, request: "") {
            let pieces = line.split(separator: ":", omittingEmptySubsequences: false)
            if pieces.count == 2, let length = announced, let values = ELM.hex(String(pieces[1])) {
                assembled += values
                if assembled.count >= length {
                    output.append(Array(assembled.prefix(length)))
                    assembled = []
                    announced = nil
                }
                continue
            }
            if line.count == 3, let length = Int(line, radix: 16), length > 7 {
                if !assembled.isEmpty { output.append(assembled) }
                announced = length
                assembled = []
                continue
            }
            if let bytes = ELM.hex(line) { output.append(bytes) }
        }
        if !assembled.isEmpty { output.append(assembled) } // truncated answer: keep what arrived
        return output
    }

    /// Bytes as an ELM request, e.g. [0x27, 0x04, 0xAB] -> "27 04 AB".
    static func request(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// The negative response code for `service` (7F <service> <code>) in a reply, skipping "response pending" (0x78).
    static func negative(_ raw: String, service: UInt8) -> UInt8? {
        for bytes in messages(raw) where bytes.count >= 3 && bytes[0] == 0x7F && bytes[1] == service && bytes[2] != 0x78 {
            return bytes[2]
        }
        return nil
    }

    /// Data of a positive SecurityAccess (0x27) reply for `level`: the seed after "67 <level>", empty for a send-key reply.
    static func security(_ raw: String, level: UInt8) -> [UInt8]? {
        for bytes in messages(raw) where bytes.count >= 2 && bytes[0] == 0x67 && bytes[1] == level {
            return Array(bytes.dropFirst(2))
        }
        return nil
    }

    /// VAG login (SecurityAccess level 0x03): the key is the seed plus the login code, same width, wrapping around.
    static func loginKey(seed: [UInt8], code: UInt32) -> [UInt8] {
        let width = seed.count
        guard (1...8).contains(width) else { return [] }
        var value = seed.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } &+ UInt64(code)
        if width < 8 { value &= (UInt64(1) << UInt64(8 * width)) - 1 }
        return (0..<width).map { UInt8((value >> UInt64(8 * (width - 1 - $0))) & 0xFF) }
    }
}
