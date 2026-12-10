import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

/// Replays recorded ELM327 sessions from `Tests/Fixtures/elm` through the decoder.
/// `android/tests/ObdTest.java` replays the same files through `Obd.java`.
struct Transcript {
    private var exchanges: [(command: String, reply: String)] = []

    init(_ name: String, source: String = #filePath) throws {
        let url = URL(fileURLWithPath: source).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/elm/\(name).txt")
        var command: String?
        var lines: [String] = []
        for line in try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines) {
            if line.hasPrefix("TX ") {
                command = String(line.dropFirst(3))
                lines = []
            } else if line.hasPrefix("RX"), command != nil {
                lines.append(line.dropFirst(2).trimmingCharacters(in: .whitespaces))
            } else if line == ">", let current = command {
                exchanges.append((current, (lines + [">"]).joined(separator: "\r")))
                command = nil
            }
        }
    }

    func reply(_ command: String, _ occurrence: Int = 0) throws -> String {
        let matches = exchanges.filter { $0.command == command }
        guard occurrence < matches.count else { throw OBDError.noData }
        return matches[occurrence].reply
    }
}

final class TranscriptTests: XCTestCase {
    func testPIDDiscoveryAcrossTwoECUs() throws {
        let session = try Transcript("can11_pid_discovery")
        let first = try ELM.payloads(session.reply("0100"), request: "0100", prefix: [0x41, 0x00])
        XCTAssertEqual(first.count, 2)
        var pids = Set<Int>()
        for block in first { pids.formUnion(try ELM.supported(block, base: 0)) }
        XCTAssertTrue(pids.isSuperset(of: [1, 4, 5, 12, 13, 32]))
        XCTAssertFalse(pids.contains(2))
        let next = try ELM.payloads(session.reply("0120"), request: "0120", prefix: [0x41, 0x20])
        XCTAssertEqual(try ELM.supported(XCTUnwrap(next.first), base: 0x20),
                       Set([1, 3, 14, 15, 16, 17, 18, 19, 20, 24, 28, 29, 32].map { $0 + 0x20 }))
    }

    func testReadinessMeasurementsAndNoData() throws {
        let session = try Transcript("can11_pid_discovery")
        let status = try XCTUnwrap(ELM.payloads(session.reply("0101"), request: "0101", prefix: [0x41, 0x01]).first)
        XCTAssertEqual(status[0] & 0x80, 0x80, "MIL on")
        XCTAssertEqual(status[0] & 0x7F, 2, "two stored codes")
        let monitors = ELM.readiness(status)
        XCTAssertEqual(monitors["Tekleme izleme"], true)
        XCTAssertEqual(monitors["Katalizör"], true)
        XCTAssertEqual(monitors["Buhar emisyon sistemi"], false)
        XCTAssertEqual(monitors["Oksijen sensörü ısıtıcısı"], true)
        XCTAssertNil(monitors["EGR veya VVT"])

        let load = try XCTUnwrap(PID.registry.first { $0.id == 0x04 })
        let loadBytes = try XCTUnwrap(ELM.payloads(session.reply("0104"), request: "0104", prefix: [0x41, 0x04]).first)
        XCTAssertEqual(try load.value(loadBytes), 128 * 100 / 255, accuracy: 0.01)
        let coolant = try XCTUnwrap(PID.registry.first { $0.id == 0x05 })
        let coolantBytes = try XCTUnwrap(ELM.payloads(session.reply("0105"), request: "0105", prefix: [0x41, 0x05]).first)
        XCTAssertEqual(try coolant.value(coolantBytes), 95)

        XCTAssertThrowsError(try ELM.payloads(session.reply("0103"), request: "0103", prefix: [0x41, 0x03])) { error in
            guard case OBDError.noData = error else { return XCTFail("expected noData, got \(error)") }
        }
    }

    func testStoredPendingPermanentCodes() throws {
        let session = try Transcript("can11_dtcs")
        func codes(_ mode: String, _ response: UInt8) throws -> [String] {
            try ELM.codes(XCTUnwrap(ELM.payloads(session.reply(mode), request: mode, prefix: [response]).first), can: true)
        }
        XCTAssertEqual(try codes("03", 0x43), ["P0301", "U0123"])
        XCTAssertEqual(try codes("07", 0x47), ["P0420"])
        XCTAssertEqual(try codes("0A", 0x4A), [])
    }

    func testVINOverCANAndISO9141() throws {
        for name in ["can11_vin", "iso9141_vin"] {
            let session = try Transcript(name)
            let frames = try ELM.payloads(session.reply("0902"), request: "0902", prefix: [0x49, 0x02])
            XCTAssertEqual(try ELM.vin(frames), "1HGBH41JXMN109186", name)
        }
    }

    /// iso9141_vin.txt detection reply as it arrives with ATH0 (no header and checksum bytes).
    func testKLineBusInitLineIsIgnored() throws {
        let raw = "0100\rSEARCHING...\rBUS INIT: ...OK\r41 00 BE 3E B8 11\r>"
        let blocks = try ELM.payloads(raw, request: "0100", prefix: [0x41, 0x00])
        XCTAssertTrue(try ELM.supported(XCTUnwrap(blocks.first), base: 0).contains(12))
    }

    func testBusAndAdapterErrorsAreRejected() throws {
        let bus = try Transcript("can11_bus_errors")
        for index in 0..<3 {
            XCTAssertThrowsError(try ELM.payloads(bus.reply("0100", index), request: "0100", prefix: [0x41, 0x00]), "reply \(index)")
        }
        let adapter = try Transcript("can11_adapter_errors")
        XCTAssertThrowsError(try ELM.payloads(adapter.reply("0100"), request: "0100", prefix: [0x41, 0x00]))
    }
}

final class UDSTests: XCTestCase {
    func testReadRequest() {
        XCTAssertEqual(UDS.read(did: "3001"), "22 30 01")
        XCTAssertEqual(UDS.read(did: "1194"), "22 11 94")
    }

    func testReadReplyPayload() throws {
        // 62 30 01 <data>: the coding block the app shows and sends to the server as `current`.
        let data = try UDS.payload("62 30 01 00 05\r>", service: 0x62, did: "3001")
        XCTAssertEqual(UDS.hex(data), "0005")
    }

    func testWritePositiveReply() throws {
        XCTAssertEqual(try UDS.payload("6E 30 01\r>", service: 0x6E, did: "3001").count, 0)
    }

    func testNegativeResponseThrowsReason() {
        // 7F 2E 33: WriteDataByIdentifier refused, security access denied.
        XCTAssertThrowsError(try UDS.payload("7F 2E 33\r>", service: 0x6E, did: "3001")) { error in
            guard case OBDError.rejected(let reason) = error else { return XCTFail("expected rejected") }
            XCTAssertTrue(reason.contains("güvenlik"))
        }
    }

    func testWrongIdentifierIsNotData() {
        XCTAssertThrowsError(try UDS.payload("62 40 02 11\r>", service: 0x62, did: "3001"))
    }

    func testResponsePendingIsSkipped() throws {
        // 7F 2E 78 = "busy, answer follows"; the positive reply on the next line counts.
        XCTAssertEqual(try UDS.payload("7F 2E 78\r6E 30 01\r>", service: 0x6E, did: "3001").count, 0)
        XCTAssertNil(UDS.negative("7F 27 78\r67 03 00 00 00 01\r>", service: 0x27))
    }

    func testMultiFrameReadIsReassembled() throws {
        // 22 06 00 on a VAG BCM: 27 bytes of long coding arrive as ISO-TP frames (CAF on, headers off).
        let raw = "01E\r0:620600010203\r1:0405060708090A\r2:0B0C0D0E0F1011\r3:12131415161718\r4:191A1BAAAAAAAA\r\r>"
        let data = try UDS.payload(raw, service: 0x62, did: "0600")
        XCTAssertEqual(data.count, 27)
        XCTAssertEqual(data.first, 0x01)
        XCTAssertEqual(data.last, 0x1B)
        XCTAssertEqual(UDS.messages("7F 22 78\r01E\r0:620600010203\r>").first, [0x7F, 0x22, 0x78])
    }

    func testUDSTroubleCodes() throws {
        // 59 02 FF, then B109C15 (confirmed+failed 0x09), C123400 (pending 0x04) and 001107 with status 0x10
        // (testNotCompletedSinceLastClear) — the last is not a fault, just a monitored DTC, and must be dropped.
        let codes = try XCTUnwrap(UDS.troubleCodes("00F\r0:5902FF909C1509\r1:52340004001107\r2:10AAAAAAAAAAAA\r\r>"))
        XCTAssertEqual(codes.map(\.code), ["B109C15", "C123400"], "status 0x10 (not a fault) is filtered out")
        XCTAssertTrue(codes[0].confirmed && codes[0].active)
        XCTAssertTrue(codes[1].pending && !codes[1].confirmed)
        // Display forms: the SAE code + failure-type byte with a separator, and the raw three-byte hex reference.
        XCTAssertEqual(codes.map(\.display), ["B109C-15", "C1234-00"])
        XCTAssertEqual(codes.map(\.raw), ["0x909C15", "0x523400"])
        XCTAssertEqual(UDSTroubleCode(code: "P0301", status: 0).display, "P0301", "a five-character code is shown unchanged")
        XCTAssertEqual(UDS.troubleCodes("5902FF\r>")?.count, 0, "module answered, no codes")
        XCTAssertNil(UDS.troubleCodes("NO DATA\r>"))
        XCTAssertNil(UDS.troubleCodes("7F 19 11\r>"))
        // Same reply as raw ISO-TP multi-frame (auto-formatting OFF): First Frame "10 0F" (len 15) + two Consecutive
        // Frames padded with 0xFF/0xAA. The declared length must trim the padding, or it decodes as phantom DTCs.
        let raw = UDS.troubleCodes("10 0F 59 02 FF 90 9C 15\r21 09 52 34 00 04 00 11\r22 07 10 FF FF FF FF FF\r>")
        XCTAssertEqual(raw?.map(\.code), ["B109C15", "C123400"], "raw multi-frame reassembles and drops padding, no phantom codes")
        // Real Golf 7 BCM (09) reply to 19 02 AE, as the adapter returns it reassembled (ATCAF1): a First Frame plus
        // two Consecutive Frames carrying five DTCs. Status mask 0x19 after 59 02, then 4-byte DTC+status records.
        // This needs CAN flow control on (ATCFC1) to arrive at all; here we lock that it parses to all five codes.
        let bcm = UDS.troubleCodes("017\r0:590219001B0A\r1:0900220A090023\r2:0A09002C0A0803\r3:040C09AAAAAA\r>")
        XCTAssertEqual(bcm?.map(\.raw), ["0x001B0A", "0x00220A", "0x00230A", "0x002C0A", "0x03040C"],
                       "multi-frame BCM reply yields all five DTCs, not an empty module")
    }

    func testModulesPerBrand() throws {
        let vag = DiagModule.forBrand("Volkswagen")
        XCTAssertTrue(vag.contains { $0.code == "09" && $0.request == "70E" && $0.response == "778" })
        let bmw = DiagModule.forBrand("BMW")
        XCTAssertTrue(bmw.contains { $0.request == "6F1" && $0.extended != nil }, "BMW goes through the 6F1 gateway")
        XCTAssertTrue(DiagModule.forBrand("Mercedes-Benz").count > 8)
        let unknown = DiagModule.forBrand("Lada")
        XCTAssertEqual(unknown.map(\.request), (0..<8).map { String(format: "7E%X", $0) }, "any make gets the OBD-II IDs")
        // A BMW reply carries the tester address F1 before the UDS bytes.
        XCTAssertEqual(UDS.troubleCodes("F1 59 02 FF 90 9C 15 09\r>")?.map(\.code), ["B109C15"])
        XCTAssertTrue(UDS.refused("F1 7F 19 11\r>", service: 0x19))
    }

    func testLoginKeyIsSeedPlusCode() {
        // Seed 3E F2 6B 40 with login 70000 (0x11170): key 3E F3 7C B0, as VCDS accepts it.
        XCTAssertEqual(UDS.loginKey(seed: [0x3E, 0xF2, 0x6B, 0x40], code: 70000), [0x3E, 0xF3, 0x7C, 0xB0])
        XCTAssertEqual(UDS.loginKey(seed: [0x00, 0x00, 0x00, 0x00], code: 20103), [0x00, 0x00, 0x4E, 0x87])
        XCTAssertEqual(UDS.loginKey(seed: [0xFF, 0xFF, 0xFF, 0xFF], code: 1), [0x00, 0x00, 0x00, 0x00], "wraps at the seed width")
        XCTAssertEqual(UDS.loginKey(seed: [0xFF, 0xF0], code: 31347), [0x7A, 0x63])
    }

    func testSecurityAccessReplies() {
        XCTAssertEqual(UDS.security("67 03 12 34 56 78\r>", level: 0x03), [0x12, 0x34, 0x56, 0x78])
        XCTAssertEqual(UDS.security("67 04\r>", level: 0x04), [])
        XCTAssertNil(UDS.security("7F 27 35\r>", level: 0x04))
        XCTAssertEqual(UDS.negative("7F 27 35\r>", service: 0x27), 0x35)
        XCTAssertEqual(UDS.negative("7F 2E 33\r>", service: 0x2E), 0x33)
        XCTAssertNil(UDS.negative("7F 2E 33\r>", service: 0x27))
        XCTAssertEqual(UDS.request([0x27, 0x04, 0x00, 0x0A]), "27 04 00 0A")
    }

    func testShortWriteNeedsNoIsoTpFrames() {
        // ≤7 payload bytes fit one classic-CAN frame: send as-is with the ELM's auto-formatting (nil).
        XCTAssertNil(UDS.isotpFrames([0x2E, 0x30, 0x01, 0x05]))
        XCTAssertNil(UDS.isotpFrames([0x2E, 0x30, 0x01, 0x01, 0x02, 0x03, 0x04])) // exactly 7
    }

    func testLongWriteSplitsIntoIsoTpFrames() {
        // The 23-byte 2E write that drew ERR75 on the Vgate: First Frame (10 17 + 6 bytes) then three CFs, each an
        // 8-byte frame zero-padded. 6 + 7 + 7 + 3 = 23 data bytes.
        let payload: [UInt8] = [0x2E, 0x06, 0x00, 0x0B, 0xB5, 0x1A, 0x00, 0x23, 0x80, 0x00, 0x08, 0x00, 0x0A,
                                0x5E, 0x00, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(payload.count, 23)
        XCTAssertEqual(UDS.isotpFrames(payload), [
            "10 17 2E 06 00 0B B5 1A",
            "21 00 23 80 00 08 00 0A",
            "22 5E 00 14 00 00 00 00",
            "23 00 00 00 00 00 00 00",
        ])
    }

    func testNrcReasons() {
        XCTAssertEqual(UDS.reason(0x24), "istek sırası hatalı — modül yazmayı bu adımda kabul etmedi")
        XCTAssertEqual(UDS.reason(0x31), "istek aralık dışında (bu değer ya da veri bu modülde yok)")
        XCTAssertEqual(UDS.reason(0x93), "besleme gerilimi çok düşük (akü zayıf olabilir)")
        XCTAssertEqual(UDS.reason(0x42), "güvenli veri aktarımı reddedildi (SFD)") // 0x38...0x4F range
        XCTAssertEqual(UDS.reason(0xAB), "0xAB") // unknown codes fall back to hex
    }

    func testFlowControlParsing() {
        XCTAssertEqual(UDS.flowControl("30 00 00\r>")?.flag, 0x0)       // clear to send
        XCTAssertEqual(UDS.flowControl("30 08 0A\r>")?.blockSize, 8)
        XCTAssertEqual(UDS.flowControl("31 00 00\r>")?.flag, 0x1)       // wait (busy, retry)
        XCTAssertEqual(UDS.flowControl("32 00 00\r>")?.flag, 0x2)       // overflow / abort
        XCTAssertNil(UDS.flowControl("6E 06 00\r>"))                     // not a flow-control frame
    }

    // The three write transports (STPX / native ELM / by-hand ISO-TP) all hand back a raw reply that the write
    // logic classifies the same way: a positive 6E, a negative 7F 2E xx, or neither. These are the building blocks
    // of that decision (the transport selection itself lives in Session, which the Linux core target can't load).
    func testWriteReplyClassification() {
        XCTAssertEqual(UDS.negative("7F 2E 24\r>", service: 0x2E), 0x24)  // sequence error (auto-formatting on: no PCI)
        XCTAssertEqual(UDS.negative("7F 2E 33\r>", service: 0x2E), 0x33)  // security denied
        XCTAssertNil(UDS.negative("6E 05 69\r>", service: 0x2E))           // positive write is not negative
        XCTAssertEqual(UDS.singleFrame("03 6E 05 69 AA AA AA AA\r>"), [0x6E, 0x05, 0x69]) // raw frame: PCI stripped
    }

    func testStMinNanos() {
        XCTAssertEqual(UDS.stMinNanos(0x00), 0)                 // no separation
        XCTAssertEqual(UDS.stMinNanos(0x05), 5_000_000)        // 5 ms
        XCTAssertEqual(UDS.stMinNanos(0x7F), 127_000_000)      // 127 ms (max ms)
        XCTAssertEqual(UDS.stMinNanos(0xF1), 100_000)          // 100 µs
        XCTAssertEqual(UDS.stMinNanos(0xF9), 900_000)          // 900 µs
        XCTAssertEqual(UDS.stMinNanos(0x80), 127_000_000)      // reserved → conservative ISO-TP fallback
    }

    func testResponsePending() {
        XCTAssertTrue(UDS.pending("7F 2E 78\r>", service: 0x2E))   // RCR-RP: ECU still applying the write
        XCTAssertFalse(UDS.pending("7F 2E 24\r>", service: 0x2E))  // a real NRC is not pending
        XCTAssertFalse(UDS.pending("6E 05 66\r>", service: 0x2E))  // positive is not pending
        XCTAssertNil(UDS.negative("7F 2E 78\r>", service: 0x2E))   // 0x78 is skipped as a negative
    }

    func testP2Star() {
        XCTAssertEqual(UDS.p2Star("5003003201F4\r\r>"), 5000)      // 01F4 (500) * 10 ms
        XCTAssertEqual(UDS.p2Star("5003003200C8\r\r>"), 2000)      // 00C8 (200) * 10 ms
        XCTAssertEqual(UDS.p2Star("7F 10 11\r>"), 5000)           // no positive session reply → fallback
    }

    func testSingleFrameStripsPciAndPadding() {
        // The write reply arrives raw with auto-formatting off: "03 6E 06 00" + padding -> [6E,06,00].
        XCTAssertEqual(UDS.singleFrame("03 6E 06 00 AA AA AA AA\r>"), [0x6E, 0x06, 0x00])
        XCTAssertEqual(UDS.singleFrame("03 7F 2E 31 00 00 00 00\r>"), [0x7F, 0x2E, 0x31]) // negative passes through
        XCTAssertNil(UDS.singleFrame("30 00 00\r>"))                     // flow control is not a single frame
    }
}
