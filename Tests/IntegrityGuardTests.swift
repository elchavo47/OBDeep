import XCTest
#if SWIFT_PACKAGE
@testable import OBDeepCore
#else
@testable import OBDeep
#endif

final class IntegrityGuardTests: XCTestCase {
    func testAppleCryptexSystemRootsAreTrusted() {
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/OS/usr/lib/libobjc-trampolines.dylib"))
        XCTAssertTrue(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/OS/System/Library/Frameworks/Test.framework/Test"))
    }

    func testJailbreakAndUnrelatedDylibsRemainForeign() {
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/var/jb/usr/lib/TweakInject/Test.dylib"))
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/tmp/random.dylib"))
        XCTAssertFalse(IntegrityGuard.trustedImagePath("/private/preboot/Cryptexes/Other/random.dylib"))
    }
}
