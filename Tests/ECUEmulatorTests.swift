import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

final class ECUEmulatorTests: XCTestCase {
    /// Full coding path against the virtual module: setup, read, security gate, VAG fingerprint (including the
    /// F198 width rule), and a coding write confirmed by read-back.
    func testCodingWriteFlow() {
        let ecu = ECUEmulator()

        XCTAssertEqual(ecu.respond(to: "ATZ"), "ELM327 v1.5")
        XCTAssertEqual(ecu.respond(to: "ATSH 70E"), "OK")
        XCTAssertEqual(ecu.respond(to: "STPX d:2E0600, t:500"), "?") // no STN firmware → native path

        // Read the current long-coding block.
        XCTAssertTrue(ecu.respond(to: "22 06 00").hasPrefix("620600"))

        // A write before unlocking is refused with securityAccessDenied.
        XCTAssertEqual(ecu.respond(to: "2E 06 00 01 02 03"), "7F2E33")

        // Security access: seed then key (any key accepted).
        XCTAssertTrue(ecu.respond(to: "27 03").hasPrefix("6703"))
        XCTAssertEqual(ecu.respond(to: "27 04 AA BB CC DD"), "6704")

        // Workshop fingerprint: F199 date, then F198 tester id. A wrong-width F198 is refused (7F 2E 13); the
        // ten-byte candidate matches the module's own width and is accepted.
        XCTAssertEqual(ecu.respond(to: "2E F1 99 26 12 08"), "6EF199")
        XCTAssertEqual(ecu.respond(to: "2E F1 98 4F 42 44"), "7F2E13")
        XCTAssertEqual(ecu.respond(to: "2E F1 98 4F 42 44 45 45 50 00 00 00 00"), "6EF198")

        // Coding write now lands and reads back.
        XCTAssertEqual(ecu.respond(to: "2E 06 00 AA BB"), "6E0600")
        XCTAssertEqual(ecu.value(did: "0600"), [0xAA, 0xBB])
    }

    func testLazyDidAndUnknownService() {
        let ecu = ECUEmulator()
        // An unseeded DID is lazily created as a 32-byte zero block so every feature is testable.
        let read = ecu.respond(to: "22 AB CD")
        XCTAssertEqual(read, "62ABCD" + String(repeating: "00", count: 32))
        XCTAssertEqual(ecu.respond(to: "2F 01"), "7F2F11") // serviceNotSupported
        XCTAssertTrue(ecu.respond(to: "19 02 FF").hasPrefix("5902FF"))
    }
}
