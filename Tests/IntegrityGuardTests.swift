import XCTest
#if !SWIFT_PACKAGE
@testable import OBDeep

final class IntegrityGuardTests: XCTestCase {
    func testAppleCryptexSystemRootsAreTrusted() {
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/OS/usr/lib/libobjc-trampolines.dylib"))
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/OS/System/Library/Frameworks/Test.framework/Test"))
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/System/Library/PrivateFrameworks/SpaceAttribution.framework/SpaceAttribution"))
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/System/Library/Frameworks/Foundation.framework/Foundation"))
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/usr/lib/libobjc.A.dylib"))
    }

    func testJailbreakAndUnrelatedDylibsRemainForeign() {
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/var/jb/usr/lib/TweakInject/Test.dylib"))
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/Library/MobileSubstrate/DynamicLibraries/Test.dylib"))
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/tmp/random.dylib"))
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/Other/random.dylib"))
    }

    func testUnknownSystemProvenanceIsWeak() {
        XCTAssertFalse(IntegrityGuard.Threat.systemProvenanceUnknown.hardBlock)
        XCTAssertTrue(IntegrityGuard.Threat.foreignImage.hardBlock)
    }
}
#endif
