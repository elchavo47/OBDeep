import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

final class ReportTests: XCTestCase {
    func testUnknownGroupCannotRemoveOrAddCodes() {
        var old = Report()
        old.codes = [.init(code: "P0171", status: "Kayıtlı"), .init(code: "P0300", status: "Bekleyen")]
        var new = Report()
        new.codes = [.init(code: "P0101", status: "Bekleyen")]
        new.unavailable = ["Kayıtlı"]
        let changes = new.changes(since: old)
        XCTAssertEqual(changes.added.map(\.code), ["P0101"])
        XCTAssertEqual(changes.absent.map(\.code), ["P0300"])
        old.unavailable = ["Bekleyen"]
        XCTAssertTrue(new.changes(since: old).added.isEmpty)
    }

    func testUnavailableScanAndOldHistory() throws {
        var report = Report()
        report.unavailable = Report.groups
        XCTAssertFalse(report.hasResponse)
        let old = try JSONEncoder().encode(report)
        let loaded = try JSONDecoder().decode(Report.self, from: old)
        XCTAssertNil(loaded.clearID)
        XCTAssertNil(loaded.phase)
        XCTAssertEqual(loaded.id, report.id)
    }
}
