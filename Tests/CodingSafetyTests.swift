import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

/// The client-side allowlist for the steps of a signed coding write profile (second boundary next to the server).
final class CodingSafetyTests: XCTestCase {
    private func allowed(_ hex: String, post: Bool) -> Bool {
        UDS.profileStepAllowed(ELM.hex(hex.replacingOccurrences(of: " ", with: "")) ?? [], postWrite: post)
    }

    func testPreWriteAllowsOnlySessionReadSecurityTesterPresent() {
        XCTAssertTrue(allowed("10 03", post: false))
        XCTAssertTrue(allowed("10 81", post: false))        // suppress-positive-response bit
        XCTAssertTrue(allowed("22 F1 87", post: false))
        XCTAssertTrue(allowed("22 F1 87 F1 89", post: false))
        XCTAssertTrue(allowed("27 03", post: false))
        XCTAssertTrue(allowed("27 04 12 34 56 78", post: false))
        XCTAssertTrue(allowed("3E 00", post: false))
        XCTAssertFalse(allowed("10 02", post: false))       // programming session
        XCTAssertFalse(allowed("2E F1 98 00 00", post: false))
        XCTAssertFalse(allowed("31 01 FF 00", post: false))
        XCTAssertFalse(allowed("11 01", post: false))       // reset only after the write
        XCTAssertFalse(allowed("14 FF FF FF", post: false))
        XCTAssertFalse(allowed("22 F1", post: false))
        XCTAssertFalse(allowed("", post: false))
    }

    func testPostWriteAllowsResetButNoWritesOrSecurity() {
        XCTAssertTrue(allowed("11 01", post: true))
        XCTAssertTrue(allowed("11 03", post: true))
        XCTAssertTrue(allowed("10 01", post: true))
        XCTAssertTrue(allowed("22 06 00", post: true))
        XCTAssertFalse(allowed("11 04", post: true))        // rapid power shutdown
        XCTAssertFalse(allowed("27 03", post: true))
        XCTAssertFalse(allowed("2E 06 00 01", post: true))
        XCTAssertFalse(allowed("31 01 02 03", post: true))
        XCTAssertFalse(allowed("85 02", post: true))
    }

    func testStMinEncoding() {
        XCTAssertEqual(UDS.stMinNanos(0x00), 0)
        XCTAssertEqual(UDS.stMinNanos(0x0A), 10_000_000)
        XCTAssertEqual(UDS.stMinNanos(0xF5), 500_000)
        XCTAssertEqual(UDS.stMinNanos(0x80), 127_000_000)   // reserved → safest maximum
    }
}
