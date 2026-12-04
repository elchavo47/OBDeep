import XCTest
@testable import OBDeep

final class ELMTests: XCTestCase {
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

    func testNoDataAndMalformed() {
        XCTAssertThrowsError(try ELM.payloads("NO DATA\r>", request: "04", prefix: [0x44])) { error in
            guard let error = error as? OBDError, case .noData = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertThrowsError(try ELM.payloads("41 0D 0Q>", request: "010D", prefix: [0x41, 0x0D]))
        XCTAssertThrowsError(try ELM.payloads("7F 04 11>", request: "04", prefix: [0x44]))
    }
}
