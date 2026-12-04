import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

final class CatalogTests: XCTestCase {
    private func bundled(source: String = #filePath) throws -> [CatalogEntry] {
        let url = URL(fileURLWithPath: source).deletingLastPathComponent()
            .appendingPathComponent("../iOS/App/VehicleCatalog.json").standardizedFileURL
        let file = try JSONDecoder().decode(CatalogFile.self, from: Data(contentsOf: url))
        XCTAssertEqual(file.version, 2)
        return file.makes
    }

    func testCatalogIsWellFormed() throws {
        let makes = try bundled()
        let ids = makes.flatMap { $0.models.flatMap { $0.generations.map(\.id) } }
        XCTAssertEqual(ids.count, Set(ids).count, "generation ids are unique")
        XCTAssertFalse(makes.contains { $0.name == "Togg" }, "only vehicles from the coding database are offered")
        XCTAssertTrue(makes.allSatisfy { $0.wmi?.isEmpty == false }, "every make can be recognised from a VIN")
        let fiat = try XCTUnwrap(makes.first { $0.name == "Fiat" })
        XCTAssertEqual(fiat.models.last?.generations.first?.id, fiat.generic, "make-wide profiles are offered as other models")
    }

    func testVolkswagenVINFindsGeneration() throws {
        let makes = try bundled()
        // WVW ZZZ 1K Z 8 ... : Golf 5, model year 2008
        let golf = VINResolver.resolve("WVWZZZ1KZ8W123456", in: makes, currentYear: 2026)
        XCTAssertEqual(golf.makes, ["Volkswagen"])
        XCTAssertEqual(golf.matches.map(\.generation.id), ["volkswagen-golf-5"])
        // 3C is shared by Passat B6 and B7; the model year (C = 2012) picks B7.
        let passat = VINResolver.resolve("WVWZZZ3CZCE123456", in: makes, currentYear: 2026)
        XCTAssertEqual(passat.matches.map(\.generation.id), ["volkswagen-passat-b7"])
    }

    func testSeatCodeSharedByTwoModelsAsksTheUser() throws {
        let both = VINResolver.resolve("VSSZZZKJZLR123456", in: try bundled(), currentYear: 2026)
        XCTAssertEqual(Set(both.matches.map(\.model)), ["Ibiza", "Arona"])
    }

    func testMercedesVINAndUnknownCodes() throws {
        let makes = try bundled()
        let c = VINResolver.resolve("WDD2040081A123456", in: makes, currentYear: 2026)
        XCTAssertEqual(Set(c.matches.map(\.model)), ["C-Serisi", "GLK"], "body type is asked when the series is shared")
        let bmw = VINResolver.resolve("WBA8E31090K123456", in: makes, currentYear: 2026)
        XCTAssertEqual(bmw.makes, ["BMW"])
        XCTAssertTrue(bmw.matches.isEmpty, "BMW VINs give the make only")
        XCTAssertTrue(VINResolver.resolve("SHORT", in: makes, currentYear: 2026).makes.isEmpty)
    }

    func testModelYearAndRanges() {
        XCTAssertEqual(VINResolver.modelYear("A", currentYear: 2026), 2010)
        XCTAssertEqual(VINResolver.modelYear("T", currentYear: 2026), 2026)
        XCTAssertEqual(VINResolver.modelYear("X", currentYear: 2026), 1999)
        XCTAssertEqual(VINResolver.modelYear("8", currentYear: 2026), 2008)
        XCTAssertNil(VINResolver.modelYear("I", currentYear: 2026))
        XCTAssertEqual(CatalogGeneration(id: "a", name: "a", years: "2012–2020", vin: nil).range, 2012...2020)
        XCTAssertEqual(CatalogGeneration(id: "a", name: "a", years: "2019–", vin: nil).range, 2019...9999)
        XCTAssertNil(CatalogGeneration(id: "a", name: "a", years: "", vin: nil).range)
    }
}
