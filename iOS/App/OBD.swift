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

    /// Mode 01 PID 51 (fuel type, SAE J1979 table): "diesel" for diesel, diesel hybrid and bi-fuel diesel; "petrol" for
    /// the other combustion types (petrol, ethanol, methanol, LPG, CNG, propane and their hybrids); nil when the car
    /// gives no answer (0), is fully electric (8) or sends a value outside the table.
    static func fuelKind(_ code: UInt8) -> String? {
        switch code {
        case 4, 19, 23: return "diesel"
        case 1, 2, 3, 5, 6, 7, 9...14, 16, 17, 18, 21, 22: return "petrol"
        default: return nil
        }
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
        // UDS 22 F190: one 17-byte ASCII block (the 62 F1 90 prefix is already stripped by the caller).
        if payloads.count == 1, payloads[0].count == 17, let text = String(bytes: payloads[0], encoding: .ascii), isVIN(text) {
            return text
        }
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
        case 0x11: return "hizmet desteklenmiyor"
        case 0x12: return "alt işlev desteklenmiyor"
        case 0x13: return "mesaj uzunluğu/biçimi hatalı"
        case 0x14: return "yanıt çok uzun"
        case 0x21: return "modül meşgul, isteği tekrarla"
        case 0x22: return "koşullar uygun değil"
        case 0x24: return "istek sırası hatalı — modül yazmayı bu adımda kabul etmedi"
        case 0x25: return "alt ağ bileşeni yanıt vermedi"
        case 0x26: return "bir arıza bu işlemi engelliyor"
        case 0x31: return "istek aralık dışında (bu değer ya da veri bu modülde yok)"
        case 0x33: return "güvenlik erişimi reddedildi"
        case 0x34: return "kimlik doğrulama gerekli"
        case 0x35: return "geçersiz anahtar (login kodu yanlış)"
        case 0x36: return "deneme sınırı aşıldı"
        case 0x37: return "bekleme süresi dolmadı"
        case 0x38...0x4F: return "güvenli veri aktarımı reddedildi (SFD)"
        case 0x70: return "indirme/yükleme kabul edilmedi"
        case 0x71: return "veri aktarımı durduruldu"
        case 0x72: return "programlama hatası"
        case 0x73: return "blok sıra sayacı yanlış"
        case 0x78: return "istek alındı, yanıt bekleniyor"
        case 0x7E: return "alt işlev bu oturumda desteklenmiyor"
        case 0x7F: return "hizmet bu oturumda desteklenmiyor"
        case 0x81: return "motor devri çok yüksek"
        case 0x82: return "motor devri çok düşük"
        case 0x83: return "motor çalışıyor"
        case 0x84: return "motor çalışmıyor"
        case 0x85: return "motor çalışma süresi yetersiz"
        case 0x86: return "sıcaklık çok yüksek"
        case 0x87: return "sıcaklık çok düşük"
        case 0x88: return "araç hızı çok yüksek"
        case 0x89: return "araç hızı çok düşük"
        case 0x8A: return "gaz pedalı çok açık"
        case 0x8B: return "gaz pedalı çok kapalı"
        case 0x8C: return "vites boşta değil"
        case 0x8D: return "vites uygun konumda değil"
        case 0x92: return "besleme gerilimi çok yüksek"
        case 0x93: return "besleme gerilimi çok düşük (akü zayıf olabilir)"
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
    /// numbered frames ("0:620600…", "1:…"). With auto-formatting disabled a short answer retains its ISO-TP
    /// single-frame PCI (`03 6E 05 64 ...`), which is stripped here before UDS validation.
    static func messages(_ raw: String) -> [[UInt8]] {
        var output: [[UInt8]] = []
        var assembled: [UInt8] = []
        var announced: Int?
        // Raw ISO-TP reassembly (auto-formatting OFF): First Frame "1L LL" + Consecutive Frames "2N", each a full
        // 8-byte CAN frame padded with 0x00/0xFF. We must trim to the First Frame's declared length, or the padding
        // bytes get parsed as data — e.g. a long 19 02 DTC reply would grow phantom "FF FF .." trouble codes.
        var rawLen = 0
        var rawBuf: [UInt8] = []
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
            if let bytes = ELM.hex(line) {
                // Raw First Frame: high nibble 1, full CAN frame (PCI 2 bytes + 6 data). 12-bit length in 1L LL.
                if bytes.count >= 7, bytes[0] >> 4 == 1 {
                    rawLen = (Int(bytes[0] & 0x0F) << 8) | Int(bytes[1])
                    rawBuf = Array(bytes.dropFirst(2))
                    if rawLen > 0, rawBuf.count >= rawLen {
                        output.append(Array(rawBuf.prefix(rawLen))); rawLen = 0; rawBuf = []
                    }
                    continue
                }
                // Raw Consecutive Frame (high nibble 2) while a First Frame is open: append its 7 data bytes.
                if rawLen > 0, bytes.count >= 2, bytes[0] >> 4 == 2 {
                    rawBuf += bytes.dropFirst()
                    if rawBuf.count >= rawLen {
                        output.append(Array(rawBuf.prefix(rawLen))); rawLen = 0; rawBuf = []
                    }
                    continue
                }
                // Flow-control frame (high nibble 3) during assembly is control, not data: skip it.
                if rawLen > 0, bytes.count >= 1, bytes[0] >> 4 == 3 { continue }
                if bytes.count >= 2, bytes[0] >> 4 == 0 {
                    let length = Int(bytes[0] & 0x0F)
                    if length > 0, bytes.count >= length + 1 {
                        output.append(Array(bytes[1...length]))
                        continue
                    }
                }
                output.append(bytes)
            }
        }
        if rawLen > 0, !rawBuf.isEmpty { output.append(Array(rawBuf.prefix(rawLen))) } // truncated raw multi-frame
        if !assembled.isEmpty { output.append(assembled) } // truncated answer: keep what arrived
        return output
    }

    /// Bytes as an ELM request, e.g. [0x27, 0x04, 0xAB] -> "27 04 AB".
    static func request(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// ISO-TP transmit frames for a UDS payload sent with CAN auto-formatting OFF (manual PCI). Returns nil when the
    /// payload fits one classic-CAN frame (≤7 bytes) and should be sent as-is with auto-formatting on. Otherwise the
    /// First Frame ("1L LL" + 6 bytes) then the Consecutive Frames ("2N" + up to 7 bytes), each padded to 8 bytes with
    /// 0x00. Clones that choke on auto multi-frame TX (ERR75 on Vgate) accept these fixed 8-byte frames. 12-bit length.
    static func isotpFrames(_ payload: [UInt8]) -> [String]? {
        guard payload.count > 7, payload.count <= 4095 else { return nil }
        var frames = [frame([0x10 | UInt8((payload.count >> 8) & 0x0F), UInt8(payload.count & 0xFF)] + payload.prefix(6))]
        var index = 6
        var sequence: UInt8 = 1
        while index < payload.count {
            frames.append(frame([0x20 | (sequence & 0x0F)] + payload[index..<min(index + 7, payload.count)]))
            index += 7
            sequence &+= 1
        }
        return frames
    }

    /// One raw CAN frame as spaced hex, zero-padded to 8 bytes (classic CAN DLC 8, as ECUs expect for ISO-TP).
    private static func frame(_ bytes: [UInt8]) -> String {
        request(bytes + Array(repeating: 0, count: max(0, 8 - bytes.count)))
    }

    /// The flow-control frame in a raw CAN reply (auto-formatting off): flag (0 clear-to-send, 1 wait, 2 overflow),
    /// block size and separation time. Nil when no 0x3x frame is present.
    static func flowControls(_ raw: String) -> [(flag: UInt8, blockSize: Int, stMin: UInt8)] {
        var result: [(flag: UInt8, blockSize: Int, stMin: UInt8)] = []
        for line in ELM.rows(raw, request: "") {
            guard let bytes = ELM.hex(line), let first = bytes.first, first >> 4 == 0x3 else { continue }
            result.append((first & 0x0F, bytes.count > 1 ? Int(bytes[1]) : 0, bytes.count > 2 ? bytes[2] : 0))
        }
        return result
    }

    /// The last FC matters when an adapter buffered `WAIT` followed by `CTS` before returning its prompt.
    static func flowControl(_ raw: String) -> (flag: UInt8, blockSize: Int, stMin: UInt8)? {
        flowControls(raw).last
    }

    /// The module's requested separation time (STmin from a flow-control frame) as nanoseconds: 0x00–0x7F is
    /// milliseconds, 0xF1–0xF9 is 100–900 µs (ISO 15765-2). Reserved values use the standard's conservative
    /// 127 ms fallback rather than being treated as zero separation.
    /// Which UDS requests a signed coding write profile may run before (`postWrite` false) or after the main 2E.
    /// Before: session (default/extended only), read DID, SecurityAccess, TesterPresent. After: session, read DID,
    /// TesterPresent and ECU reset (hard/key-off-on/soft). Never another write (2E), a routine (31), a programming
    /// session (10 02) or anything else; the main 2E itself is pinned to the plan's DID elsewhere.
    static func profileStepAllowed(_ request: [UInt8], postWrite: Bool) -> Bool {
        guard let sid = request.first else { return false }
        switch sid {
        case 0x10: return request.count == 2 && (request[1] & 0x7F == 0x01 || request[1] & 0x7F == 0x03)
        case 0x22: return request.count >= 3 && (request.count - 1) % 2 == 0
        case 0x3E: return request.count == 2 && request[1] & 0x7F == 0x00
        case 0x27: return !postWrite && request.count >= 2
        case 0x11: return postWrite && request.count == 2 && (0x01...0x03).contains(request[1] & 0x7F)
        default: return false
        }
    }

    static func stMinNanos(_ st: UInt8) -> UInt64 {
        if st <= 0x7F { return UInt64(st) * 1_000_000 }
        if (0xF1...0xF9).contains(st) { return UInt64(st - 0xF0) * 100_000 }
        return 127_000_000
    }

    /// The UDS message in a raw single-frame CAN reply (auto-formatting off), stripping the "0L" PCI and any padding,
    /// e.g. "03 6E 06 00 AA AA AA AA" -> [0x6E, 0x06, 0x00]. Nil when no single frame is present.
    static func singleFrame(_ raw: String) -> [UInt8]? {
        for line in ELM.rows(raw, request: "") {
            guard let bytes = ELM.hex(line), let first = bytes.first, first >> 4 == 0 else { continue }
            let length = Int(first & 0x0F)
            if length >= 1, bytes.count >= 1 + length { return Array(bytes[1..<(1 + length)]) }
        }
        return nil
    }

    /// The negative response code for `service` (7F <service> <code>) in a reply, skipping "response pending" (0x78).
    static func negative(_ raw: String, service: UInt8) -> UInt8? {
        for bytes in messages(raw) where bytes.count >= 3 && bytes[0] == 0x7F && bytes[1] == service && bytes[2] != 0x78 {
            return bytes[2]
        }
        return nil
    }

    /// True when the reply holds a "response pending" frame (7F <service> 78): the ECU received the request and is
    /// still working on it, so the real answer (6E or a different 7F) is still to come.
    static func pending(_ raw: String, service: UInt8) -> Bool {
        messages(raw).contains { $0.count >= 3 && $0[0] == 0x7F && $0[1] == service && $0[2] == 0x78 }
    }

    /// P2*_server_max in milliseconds from a positive extended-session reply (50 03 P2hi P2lo P2*hi P2*lo); the last
    /// two bytes are in 10 ms units (e.g. 01 F4 → 500 → 5000 ms). Falls back to 5000 ms when the reply lacks it.
    static func p2Star(_ raw: String) -> Int {
        for bytes in messages(raw) where bytes.count >= 6 && bytes[0] == 0x50 {
            return (Int(bytes[4]) << 8 | Int(bytes[5])) * 10
        }
        return 5000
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

/// A control module reachable over UDS on CAN: a short code (VCDS address, BMW ECU address or CAN ID), its name,
/// request/response IDs and, for BMW, the extended address sent through the 6F1 gateway. VAG names are Turkish
/// Localizable keys; other makes keep the diagnostic names from the coding database (ModuleTable.swift).
struct DiagModule: Hashable, Identifiable {
    let code: String
    let name: String
    let request: String
    let response: String
    var extended: String? = nil
    var localized = false
    var id: String { request + response + (extended ?? "") }

    /// Modules to scan for a vehicle brand: the make's table plus the standard OBD-II IDs (7E0–7E7) for any make.
    static func forBrand(_ brand: String) -> [DiagModule] {
        let b = brand.lowercased()
        let groups: [(String, [String])] = [
            ("VAG", ["volkswagen", "vw", "audi", "seat", "cupra", "skoda", "škoda", "porsche"]),
            ("BMW", ["bmw", "mini"]), ("MERCEDES", ["mercedes", "smart"]),
            ("PSA", ["peugeot", "citro", "opel", "ds "]), ("RENAULT", ["renault", "dacia"]),
            ("TOYOTA", ["toyota", "lexus"]), ("HYUNDAI", ["hyundai", "kia"]), ("NISSAN", ["nissan"]), ("FORD", ["ford"]),
        ]
        let group = groups.first { entry in entry.1.contains { name in b.contains(name) } }?.0
        var list = group == "VAG" ? vag : (group.flatMap { table[$0] } ?? [])
        for module in obd where !list.contains(where: { $0.request == module.request && $0.response == module.response && $0.extended == nil }) {
            list.append(module)
        }
        return list
    }

    static let obd: [DiagModule] = (0..<8).map { index in
        DiagModule(code: String(format: "7E%X", index), name: String(format: "OBD-II ECU %X", index),
                   request: String(format: "7E%X", index), response: String(format: "7E%X", index + 8))
    }

    static let vag: [DiagModule] = [
        .init(code: "01", name: "Motor elektroniği", request: "7E0", response: "7E8", localized: true),
        .init(code: "02", name: "Şanzıman", request: "7E1", response: "7E9", localized: true),
        .init(code: "03", name: "ABS / ESP", request: "713", response: "77D", localized: true),
        .init(code: "04", name: "Direksiyon açısı sensörü", request: "751", response: "7BB", localized: true),
        .init(code: "06", name: "Yolcu koltuğu hafızası", request: "74D", response: "7B7", localized: true),
        .init(code: "07", name: "Ekran / kontrol ünitesi", request: "73C", response: "7A6", localized: true),
        .init(code: "08", name: "Klima", request: "746", response: "7B0", localized: true),
        .init(code: "09", name: "Merkezi elektronik", request: "70E", response: "778", localized: true),
        .init(code: "10", name: "Park yardımı", request: "70A", response: "774", localized: true),
        .init(code: "13", name: "Adaptif hız sabitleyici", request: "757", response: "7C1", localized: true),
        .init(code: "15", name: "Hava yastığı", request: "715", response: "77F", localized: true),
        .init(code: "16", name: "Direksiyon elektroniği", request: "70C", response: "776", localized: true),
        .init(code: "17", name: "Gösterge paneli", request: "714", response: "77E", localized: true),
        .init(code: "18", name: "Park ısıtıcısı", request: "76A", response: "7D4", localized: true),
        .init(code: "19", name: "CAN gateway", request: "710", response: "77A", localized: true),
        .init(code: "20", name: "Uzun far asistanı", request: "730", response: "79A", localized: true),
        .init(code: "22", name: "Dört çeker", request: "70F", response: "779", localized: true),
        .init(code: "23", name: "Fren hidroliği", request: "73B", response: "7A5", localized: true),
        .init(code: "25", name: "İmmobilizer", request: "711", response: "77B", localized: true),
        .init(code: "2B", name: "Direksiyon kilidi", request: "731", response: "79B", localized: true),
        .init(code: "34", name: "Seviye kontrolü", request: "755", response: "7BF", localized: true),
        .init(code: "36", name: "Sürücü koltuğu hafızası", request: "74C", response: "7B6", localized: true),
        .init(code: "37", name: "Navigasyon", request: "76C", response: "7D6", localized: true),
        .init(code: "3C", name: "Şerit değiştirme asistanı", request: "74E", response: "7B8", localized: true),
        .init(code: "42", name: "Sürücü kapısı", request: "74A", response: "7B4", localized: true),
        .init(code: "44", name: "Direksiyon yardımı", request: "712", response: "77C", localized: true),
        .init(code: "47", name: "Ses sistemi", request: "76F", response: "7D9", localized: true),
        .init(code: "52", name: "Yolcu kapısı", request: "74B", response: "7B5", localized: true),
        .init(code: "53", name: "Park freni", request: "752", response: "7BC", localized: true),
        .init(code: "55", name: "Far yükseklik ayarı", request: "754", response: "7BE", localized: true),
        .init(code: "5F", name: "Bilgi-eğlence", request: "773", response: "7DD", localized: true),
        .init(code: "65", name: "Lastik basıncı", request: "70B", response: "775", localized: true),
        .init(code: "69", name: "Römork", request: "747", response: "7B1", localized: true),
        .init(code: "6C", name: "Geri görüş kamerası", request: "769", response: "7D3", localized: true),
        .init(code: "6D", name: "Bagaj kapağı", request: "723", response: "78D", localized: true),
        .init(code: "75", name: "Acil çağrı / telematik", request: "767", response: "7D1", localized: true),
        .init(code: "77", name: "Telefon", request: "76B", response: "7D5", localized: true),
        .init(code: "82", name: "Head-up ekran", request: "71B", response: "785", localized: true),
        .init(code: "A5", name: "Ön kamera / sürüş asistanı", request: "74F", response: "7B9", localized: true),
        .init(code: "A9", name: "Yapı sesi", request: "71C", response: "786", localized: true),
        .init(code: "B7", name: "Erişim / çalıştırma (Kessy)", request: "732", response: "79C", localized: true),
        .init(code: "BB", name: "Sol arka kapı", request: "73E", response: "7A8", localized: true),
        .init(code: "BC", name: "Sağ arka kapı", request: "73F", response: "7A9", localized: true),
        .init(code: "C0", name: "Yaya uyarı sesi", request: "764", response: "7CE", localized: true),
        .init(code: "716", name: "Aktif direksiyon", request: "716", response: "780", localized: true),
        .init(code: "71A", name: "Arka klima kontrol ünitesi", request: "71A", response: "784", localized: true),
        .init(code: "71E", name: "Kilit elektroniği", request: "71E", response: "788", localized: true),
        .init(code: "71F", name: "Arka sol fren aktüatörü", request: "71F", response: "789", localized: true),
        .init(code: "720", name: "Arka sağ fren aktüatörü", request: "720", response: "78A", localized: true),
        .init(code: "721", name: "Sensör elektroniği", request: "721", response: "78B", localized: true),
        .init(code: "726", name: "Araç kamerası", request: "726", response: "790", localized: true),
        .init(code: "727", name: "Gece görüş", request: "727", response: "791", localized: true),
        .init(code: "728", name: "Akü regülatörü", request: "728", response: "792", localized: true),
        .init(code: "72A", name: "Redüktör dozaj kontrolü", request: "72A", response: "794", localized: true),
        .init(code: "72B", name: "Özel fonksiyonlar 2", request: "72B", response: "795", localized: true),
        .init(code: "72C", name: "Özel fonksiyonlar", request: "72C", response: "796", localized: true),
        .init(code: "72D", name: "Elektrikli tavan kontrolü", request: "72D", response: "797", localized: true),
        .init(code: "72E", name: "Aktif motor takozu", request: "72E", response: "798", localized: true),
        .init(code: "733", name: "Sol sürgülü kapı", request: "733", response: "79D", localized: true),
        .init(code: "734", name: "Sağ sürgülü kapı", request: "734", response: "79E", localized: true),
        .init(code: "735", name: "Çok fonksiyonlu koltuk - sürücü", request: "735", response: "79F", localized: true),
        .init(code: "736", name: "Çok fonksiyonlu koltuk - yolcu", request: "736", response: "7A0", localized: true),
        .init(code: "737", name: "Çok fonksiyonlu koltuk - arka sol", request: "737", response: "7A1", localized: true),
        .init(code: "738", name: "Çok fonksiyonlu koltuk - arka sağ", request: "738", response: "7A2", localized: true),
        .init(code: "739", name: "Kol dayama", request: "739", response: "7A3", localized: true),
        .init(code: "745", name: "Konfor merkez modülü 2", request: "745", response: "7AF", localized: true),
        .init(code: "749", name: "Infotainment arabirimi", request: "749", response: "7B3", localized: true),
        .init(code: "750", name: "Araç konum algılama", request: "750", response: "7BA", localized: true),
        .init(code: "753", name: "Vites değiştirme kontrolü", request: "753", response: "7BD", localized: true),
        .init(code: "756", name: "Adaptif hız sabitleyici 2", request: "756", response: "7C0", localized: true),
        .init(code: "758", name: "Görüntü işleme elektroniği", request: "758", response: "7C2", localized: true),
        .init(code: "75E", name: "Ön sol kemer gergisi", request: "75E", response: "7C8", localized: true),
        .init(code: "75F", name: "Ön sağ kemer gergisi", request: "75F", response: "7C9", localized: true),
        .init(code: "762", name: "Fren sistemi sensörü", request: "762", response: "7CC", localized: true),
        .init(code: "763", name: "Mikrofon kontrol ünitesi", request: "763", response: "7CD", localized: true),
        .init(code: "765", name: "Akü şarj ünitesi", request: "765", response: "7CF", localized: true),
        .init(code: "76D", name: "TV tuner", request: "76D", response: "7D7", localized: true),
        .init(code: "76E", name: "Medya oynatıcı 3", request: "76E", response: "7D8", localized: true),
        .init(code: "770", name: "Medya oynatıcı 1", request: "770", response: "7DA", localized: true),
        .init(code: "771", name: "Gösterge (Tacho)", request: "771", response: "7DB", localized: true),
        .init(code: "772", name: "Süspansiyon damper kontrolü", request: "772", response: "7DC", localized: true),
        .init(code: "718", name: "Radyo", request: "718", response: "782", localized: true),
        .init(code: "719", name: "Klima kompresörü", request: "719", response: "783", localized: true),
        .init(code: "70D", name: "Konfor merkez modülü", request: "70D", response: "777", localized: true),
        .init(code: "73D", name: "Elektrikli tavan kontrolü 2", request: "73D", response: "7A7", localized: true),
        .init(code: "7E2", name: "Motor elektroniği 2", request: "7E2", response: "7EA", localized: true),
        .init(code: "7E5", name: "Akü enerji kontrol modülü", request: "7E5", response: "7ED", localized: true),
        .init(code: "7E6", name: "Elektrikli tahrik motoru", request: "7E6", response: "7EE", localized: true),
    ]
}

/// One stored trouble code from UDS ReadDTCInformation (19 02): 3 DTC bytes and the status byte.
struct UDSTroubleCode: Hashable, Codable {
    let code: String
    let status: UInt8
    var active: Bool { status & 0x01 != 0 }
    var pending: Bool { status & 0x04 != 0 }
    var confirmed: Bool { status & 0x08 != 0 }
    /// SAE J2012 display form: the five-character code and its failure-type byte, e.g. "P0022-0A".
    /// `code` concatenates the two (it stays our catalogue lookup key); this only re-inserts the separator.
    var display: String { code.count == 7 ? String(code.prefix(5)) + "-" + String(code.suffix(2)) : code }
    /// VAG fault number: the three DTC bytes as one decimal number, at least five digits ("08714" for 0x00220A).
    /// VAG modules number their faults this way; reading the bytes as an SAE code (P0022-0A) gives a wrong meaning.
    var vagNumber: String {
        guard let value = Int(raw.dropFirst(2), radix: 16), raw.hasPrefix("0x") else { return code }
        return String(format: "%05d", value)
    }
    /// The raw three-byte DTC as hex, e.g. "0x00220A" — the neutral reference other scan tools print in brackets.
    /// Matching a maker's own re-labelled code (VW's "B121F15") needs that maker's proprietary table, which we lack.
    var raw: String {
        let c = Array(code.uppercased())
        guard c.count == 7, let h1 = Int(String(c[1]), radix: 16), let h2 = Int(String(c[2]), radix: 16),
              let b1 = Int(String(c[3...4]), radix: 16), let b2 = Int(String(c[5...6]), radix: 16) else { return code }
        let b0 = ((["P": 0, "C": 1, "B": 2, "U": 3][String(c[0])] ?? 0) << 6) | (h1 << 4) | h2
        return String(format: "0x%06X", (b0 << 16) | (b1 << 8) | b2)
    }
}

extension UDS {
    /// Codes in a 19 02 reply (59 02 <availability mask> then 4-byte records), formatted as VCDS shows them,
    /// e.g. 50 9C 15 -> "B109C15". Nil when the reply holds no positive 59 02 answer.
    static func troubleCodes(_ raw: String) -> [UDSTroubleCode]? {
        // Through BMW's gateway each frame starts with the tester address (F1): skip it.
        let all = messages(raw).map { $0.count >= 4 && $0[0] != 0x59 && $0[1] == 0x59 ? Array($0.dropFirst()) : $0 }
        guard let message = all.first(where: { $0.count >= 3 && $0[0] == 0x59 && $0[1] == 0x02 }) else { return nil }
        var codes: [UDSTroubleCode] = []
        var cursor = 3
        while cursor + 3 < message.count {
            let b0 = message[cursor], b1 = message[cursor + 1], b2 = message[cursor + 2], status = message[cursor + 3]
            cursor += 4
            if b0 == 0 && b1 == 0 && b2 == 0 { continue }
            // With status mask 0xFF a module returns every DTC it monitors, most of them with only bit 4 set
            // (testNotCompletedSinceLastClear) — not a fault, just "not tested". Keep only real faults: testFailed
            // (0x01/0x02), pending (0x04), confirmed (0x08) or failedSinceLastClear (0x20, history).
            if status & 0x2F == 0 { continue }
            let letter = ["P", "C", "B", "U"][Int(b0 >> 6)]
            let code = letter + String(format: "%01X%01X%02X%02X", (b0 >> 4) & 0x03, b0 & 0x0F, b1, b2)
            if !codes.contains(where: { $0.code == code }) { codes.append(UDSTroubleCode(code: code, status: status)) }
        }
        return codes
    }

    /// True when a module positively acknowledged a clear-DTC request (service 14 -> 54), with or without the
    /// extended-address (gateway/F1) byte in front.
    static func cleared(_ raw: String) -> Bool {
        messages(raw).contains { m in
            m.first == 0x54 || (m.count >= 2 && m[0] != 0x7F && m[1] == 0x54)
        }
    }

    /// True when a module answered a request for `service` negatively (7F <service> <code>), with or without the
    /// extended-address byte in front.
    static func refused(_ raw: String, service: UInt8) -> Bool {
        messages(raw).contains { m in
            (m.count >= 3 && m[0] == 0x7F && m[1] == service && m[2] != 0x78)
                || (m.count >= 4 && m[1] == 0x7F && m[2] == service && m[3] != 0x78)
        }
    }
}

