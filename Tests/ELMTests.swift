import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

final class ELMTests: XCTestCase {
    func testFuelKind() {
        XCTAssertEqual(ELM.fuelKind(4), "diesel")
        XCTAssertEqual(ELM.fuelKind(19), "diesel")
        XCTAssertEqual(ELM.fuelKind(23), "diesel")
        XCTAssertEqual(ELM.fuelKind(1), "petrol")
        XCTAssertEqual(ELM.fuelKind(5), "petrol")
        XCTAssertEqual(ELM.fuelKind(17), "petrol")
        XCTAssertNil(ELM.fuelKind(0))
        XCTAssertNil(ELM.fuelKind(8))
        XCTAssertNil(ELM.fuelKind(200))
    }

    func testDiscoveryMaskAndMeasurements() throws {
        let blocks = try ELM.payloads("0100\rSEARCHING...\r41 00 BE 3E B8 13\r>", request: "0100", prefix: [0x41, 0])
        let available = try ELM.supported(XCTUnwrap(blocks.first), base: 0)
        XCTAssertTrue(available.contains(12))
        XCTAssertTrue(available.contains(13))
        XCTAssertTrue(available.contains(32))
        let rpm = try XCTUnwrap(PID.registry.first { $0.id == 12 })
        XCTAssertEqual(try rpm.value([0x1F, 0x40]), 2000)
        XCTAssertThrowsError(try rpm.value([0x1F]))
    }

    func testLegacyAndCanCodes() throws {
        XCTAssertEqual(try ELM.codes([0x01, 0x33, 0, 0, 0, 0], can: false), ["P0133"])
        XCTAssertEqual(try ELM.codes([2, 3, 0, 0xD0, 0x16], can: true), ["P0300", "U1016"])
        XCTAssertEqual(try ELM.codes([0], can: true), [])
        XCTAssertThrowsError(try ELM.codes([2, 3, 0], can: true))
    }

    func testNumberedMultiFrame() throws {
        let raw = "009\r0: 43 03 03 00 01 33\r1: D0 16 00 00 00 00 00\r>"
        let frames = try ELM.payloads(raw, request: "03", prefix: [0x43])
        XCTAssertEqual(try ELM.codes(XCTUnwrap(frames.first), can: true), ["P0300", "P0133", "U1016"])
        XCTAssertThrowsError(try ELM.payloads(raw.replacingOccurrences(of: "1:", with: "2:"), request: "03", prefix: [0x43]))
    }

    func testReadinessOnlyShowsSupportedMonitors() {
        let monitors = ELM.readiness([0x80, 0x11, 0x21, 0x01])
        XCTAssertEqual(monitors, ["Tekleme izleme": false, "Katalizör": false, "Oksijen sensörü": true])
        XCTAssertEqual(ELM.readiness([0, 8, 0x40, 0]), ["Partikül filtresi": true])
        XCTAssertEqual(ELM.readiness([0, 8]), [:])
    }

    func testVINParsingAndConflictingECUs() throws {
        let expected = "WP0AA299XVS320451"
        let can = [UInt8(1)] + Array(expected.utf8)
        XCTAssertEqual(try ELM.vin([can]), expected)
        let legacy = [UInt8(0), 0, 0] + Array(expected.utf8)
        let rows = stride(from: 0, to: 20, by: 4).enumerated().map { index, offset in
            [UInt8(index + 1)] + Array(legacy[offset..<(offset + 4)])
        }
        XCTAssertEqual(try ELM.vin(rows.reversed().map { $0 }), expected)
        XCTAssertThrowsError(try ELM.vin([can, [1] + Array("WP0AA299XVS320452".utf8)]))
        XCTAssertFalse(ELM.isVIN("WP0AA299IVS320451"))
    }

    func testNoDataAndMalformed() {
        XCTAssertThrowsError(try ELM.payloads("NO DATA\r>", request: "04", prefix: [0x44])) { error in
            guard let error = error as? OBDError, case .noData = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertThrowsError(try ELM.payloads("41 0D 0Q>", request: "010D", prefix: [0x41, 0x0D]))
        XCTAssertThrowsError(try ELM.payloads("7F 04 11>", request: "04", prefix: [0x44]))
    }

    func testISOtpLongWriteFramingAndFlowControl() throws {
        let payload: [UInt8] = [0x2E, 0x06, 0x00, 0x0B, 0xB5, 0x1A, 0x00, 0x23, 0x80, 0x00,
                                0x08, 0x00, 0x0A, 0x5E, 0x00, 0x14, 0x00, 0x00, 0x00, 0x00,
                                0x00, 0x00, 0x00]
        XCTAssertEqual(UDS.isotpFrames(payload), [
            "10 17 2E 06 00 0B B5 1A",
            "21 00 23 80 00 08 00 0A",
            "22 5E 00 14 00 00 00 00",
            "23 00 00 00 00 00 00 00"
        ])

        let controls = UDS.flowControls("31 00 05 AA AA AA AA AA\r30 0F 05 AA AA AA AA AA\r>")
        XCTAssertEqual(controls.count, 2)
        XCTAssertEqual(controls.last?.flag, 0)
        XCTAssertEqual(controls.last?.blockSize, 15)
        XCTAssertEqual(controls.last?.stMin, 5)
        XCTAssertEqual(UDS.flowControl("31 00 05\r30 0F 05\r>")?.flag, 0)
    }

    func testISOtpSeparationTimeRules() {
        XCTAssertEqual(UDS.stMinNanos(0x05), 5_000_000)
        XCTAssertEqual(UDS.stMinNanos(0xF1), 100_000)
        XCTAssertEqual(UDS.stMinNanos(0xF9), 900_000)
        XCTAssertEqual(UDS.stMinNanos(0x80), 127_000_000)
        XCTAssertEqual(UDS.stMinNanos(0xFA), 127_000_000)
    }

    func testManualSingleFramePendingThenPositiveWrite() throws {
        let raw = "037F2E78AAAAAAAA\r036E0564AAAAAAAA\r>"
        XCTAssertEqual(UDS.messages(raw), [[0x7F, 0x2E, 0x78], [0x6E, 0x05, 0x64]])
        XCTAssertEqual(try UDS.payload(raw, service: 0x6E, did: "0564"), [])
        XCTAssertNil(UDS.negative(raw, service: 0x2E))
    }

#if !SWIFT_PACKAGE
    // LeuchteCatalog lives in the app target (not OBDeepCore), so this runs under Xcode/CI only.
    /// Real Golf 7 BCM block (DID 0564 "20 BR L A71"), validated field-by-field against Car Scanner. Locks the
    /// catalogue offsets: a wrong layout read the stop lamp as "Selektör" and brightness 100 as an unknown function.
    func testLeuchteCatalogDecodesRealBlock() throws {
        let json = """
        {"writable":true,
         "channels":[{"index":20,"did":"0564","name":"BR L A71","hint":"Sol stop"}],
         "fields":[{"key":"type","byte":0,"kind":"type","label":"Tip"},
                   {"key":"fa","byte":4,"kind":"function","label":"A"},
                   {"key":"fc","byte":7,"kind":"function","label":"C"},
                   {"key":"dab","byte":6,"kind":"dim","label":"AB","max":100},
                   {"key":"dcd","byte":9,"kind":"dim","label":"CD","max":100}],
         "types":[{"value":"0D","label":"Stop lambası"}],
         "functions":[{"value":"18","label":"Fren (stop)"},{"value":"08","label":"Park (genel)"}]}
        """
        let cat = try JSONDecoder().decode(LeuchteCatalog.self, from: Data(json.utf8))
        let block: [UInt8] = [0x0D, 0x10, 0x00, 0x39, 0x18, 0x00, 0x64, 0x08, 0x09, 0x1C, 0, 0, 0, 0, 0, 0]
        func text(_ key: String) -> String { cat.valueText(cat.fields.first { $0.key == key }!, in: block) }
        XCTAssertEqual(text("type"), "Stop lambası")
        XCTAssertEqual(text("fa"), "Fren (stop)")        // byte 4 = 0x18, not "Selektör"
        XCTAssertEqual(text("fc"), "Park (genel)")       // byte 7 = 0x08
        XCTAssertEqual(text("dab"), "%100 · 100/100")    // byte 6 = 0x64 = 100%, not an unknown function
        XCTAssertEqual(text("dcd"), "%28 · 28/100")      // byte 9 = 0x1C = 28%
    }
#endif
}
