import Foundation

/// A self-contained virtual VAG-style control module that answers ELM327 command strings the way a real adapter
/// plus module would, so the whole coding read / write / restore flow (services 0x10, 0x22, 0x2E, 0x27, 0x19,
/// 0x14, 0x3E) can be exercised with no adapter and no car in reach.
///
/// It is an offline test aid, not a real ECU: it keeps DID state in memory, accepts any security key, and answers
/// only the auto-formatting (ATCAF1) path — it reports no STN firmware, so callers use the plain native ELM write
/// and never need by-hand ISO-TP here. The one piece of real behaviour it models on purpose is F198's
/// module-specific length: a tester-ID write of the wrong width is refused with 7F 2E 13, so the fingerprint's
/// candidate loop is genuinely tested. Replies are ELM-style (uppercase hex, no trailing prompt); `OBDeepCore`'s
/// `UDS.messages` reassembles them exactly as it does a real reply.
final class ECUEmulator {
    private var session: UInt8 = 0x01
    private var securityUnlocked = false
    private var dids: [String: [UInt8]]

    init(dids: [String: [UInt8]]? = nil) {
        self.dids = dids ?? ECUEmulator.defaultDids()
    }

    /// Current stored value of a DID (e.g. "0600"), for assertions and read-back checks in tests.
    func value(did: String) -> [UInt8]? { dids[did.uppercased()] }

    /// Answers one ELM/OBD command. AT/ST setup commands return "OK" (or "?" for STN features this ECU lacks);
    /// a hex UDS request returns the module's reply. Unknown input returns "?" like a real adapter.
    func respond(to raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        if upper.hasPrefix("AT") || upper.hasPrefix("ST") { return atReply(upper) }
        // UDS requests arrive space-separated ("22 06 00"); ELM.hex needs a contiguous even-length string, so strip
        // whitespace before parsing — otherwise every hex command falls through to "?".
        let compact = trimmed.filter { !$0.isWhitespace }
        guard let bytes = ELM.hex(compact), !bytes.isEmpty else { return "?" }
        return udsReply(bytes)
    }

    // MARK: - ELM/ST setup

    private func atReply(_ cmd: String) -> String {
        let c = cmd.replacingOccurrences(of: " ", with: "")
        if c == "ATZ" || c == "ATWS" || c == "ATI" || c == "AT@1" { return "ELM327 v1.5" }
        if c == "ATRV" { return "12.4V" }
        if c.hasPrefix("ATDPN") { return "6" }
        if c.hasPrefix("ATDP") { return "ISO 15765-4 (CAN 11/500)" }
        // No STN firmware: STPX / STI / STCSEGT etc. are rejected so callers fall back to the native ELM write path.
        if c.hasPrefix("ST") { return "?" }
        return "OK"
    }

    // MARK: - UDS services

    private func udsReply(_ bytes: [UInt8]) -> String {
        let sid = bytes[0]
        switch sid {
        case 0x10: // diagnostic session control
            session = bytes.count > 1 ? bytes[1] : 0x01
            return Self.hex([0x50, session, 0x00, 0x32, 0x01, 0xF4])
        case 0x3E: // tester present
            return Self.hex([0x7E, bytes.count > 1 ? bytes[1] : 0x00])
        case 0x27: // security access
            return securityReply(bytes)
        case 0x22: // read data by identifier
            return readReply(bytes)
        case 0x2E: // write data by identifier
            return writeReply(bytes)
        case 0x19: // read DTC information
            return dtcReply(bytes)
        case 0x14: // clear diagnostic information
            return Self.hex([0x54])
        case 0x01, 0x09: // generic OBD mode — answer PID 00 support so a basic probe sees life
            return Self.hex([sid + 0x40, bytes.count > 1 ? bytes[1] : 0x00, 0x00, 0x08, 0x00, 0x00])
        default:
            return Self.hex([0x7F, sid, 0x11]) // serviceNotSupported
        }
    }

    private func securityReply(_ bytes: [UInt8]) -> String {
        let sub = bytes.count > 1 ? bytes[1] : 0
        if sub == 0x03 { // request seed (odd sub-function)
            return Self.hex([0x67, 0x03, 0x3B, 0xAC, 0xF4, 0xCA])
        }
        if sub == 0x04 { // send key (even sub-function) — any key is accepted in the emulator
            securityUnlocked = true
            return Self.hex([0x67, 0x04])
        }
        return Self.hex([0x7F, 0x27, 0x12]) // subFunctionNotSupported
    }

    private func readReply(_ bytes: [UInt8]) -> String {
        guard bytes.count >= 3 else { return Self.hex([0x7F, 0x22, 0x13]) }
        let did = Self.didKey(bytes[1], bytes[2])
        // Any coding DID the test touches that we have no seed for gets a 32-byte zero block on first read, so every
        // feature (not just 0600) can be read, written and read back in the emulator.
        if dids[did] == nil { dids[did] = [UInt8](repeating: 0, count: 32) }
        return Self.hex([0x62, bytes[1], bytes[2]] + (dids[did] ?? []))
    }

    private func writeReply(_ bytes: [UInt8]) -> String {
        guard bytes.count >= 3 else { return Self.hex([0x7F, 0x2E, 0x13]) }
        guard securityUnlocked else { return Self.hex([0x7F, 0x2E, 0x33]) } // securityAccessDenied
        let did = Self.didKey(bytes[1], bytes[2])
        let data = Array(bytes.dropFirst(3))
        // F198 (tester identity) has a module-specific length: a wrong width is refused, exactly as the car does.
        if did == "F198", let existing = dids["F198"], existing.count != data.count {
            return Self.hex([0x7F, 0x2E, 0x13]) // incorrectLengthOrInvalidFormat
        }
        dids[did] = data
        return Self.hex([0x6E, bytes[1], bytes[2]])
    }

    private func dtcReply(_ bytes: [UInt8]) -> String {
        // 19 02 <mask>: report DTCs by status. Records are [B1,B2,B3,status]. Real VAG fault numbers, so the scan
        // shows their texts: 00532 supply voltage (active, 0x2F), 01044 incorrectly coded control unit (stored, 0x08),
        // and one monitored-but-not-failed record (0x10, which the scan must drop).
        return Self.hex([0x59, 0x02, 0xFF,
                         0x00, 0x02, 0x14, 0x2F,
                         0x00, 0x04, 0x14, 0x08,
                         0xC1, 0x0A, 0x00, 0x10])
    }

    // MARK: - Helpers

    private static func didKey(_ hi: UInt8, _ lo: UInt8) -> String {
        String(format: "%02X%02X", hi, lo)
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    /// Plausible starting state for a VAG MQB central-electronics module (addr 09). F198 is seeded at ten bytes so
    /// the fingerprint's ten-byte tester-ID candidate matches on width; 0600 is a long-coding block.
    static func defaultDids() -> [String: [UInt8]] {
        [
            "0600": ELM.hex("00000842C241005B4BE44010010403081000000000000000000000000000") ?? [],
            "F187": Array("5Q0937087M".utf8),
            "F189": Array("0070".utf8),
            "F190": Array("WVWZZZAUZJW000000".utf8),
            "F197": Array("E-CENTRAL-ELECTRONICS".utf8),
            "F198": Array("OBDTESTER0".utf8),
            "F199": [0x26, 0x01, 0x01],
            "0100": [0x00, 0x08, 0x00, 0x00]
        ]
    }
}
