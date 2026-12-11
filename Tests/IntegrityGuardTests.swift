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

    func testWriteFailureDoesNotChangeWeakServerSeverity() {
        let decision = IntegrityGuard.WriteGateDecision.blockWriteWeak(
            threat: .systemProvenanceUnknown,
            detail: "provenance=unknown")
        XCTAssertTrue(decision.blocksWrite)
        XCTAssertEqual(decision.report?.threat, .systemProvenanceUnknown)
        XCTAssertFalse(decision.report?.threat.hardBlock ?? true)
    }

    func testConfirmedCompromiseRemainsStrongAtWriteGate() {
        let decision = IntegrityGuard.WriteGateDecision.blockWriteStrong(
            threat: .foreignImage,
            detail: "provenance=foreign")
        XCTAssertTrue(decision.blocksWrite)
        XCTAssertTrue(decision.report?.threat.hardBlock ?? false)
    }

    func testUnresolvedRXRegionIsWeakNotAnonymousStrong() {
        let threat = IntegrityGuard.classifyExecutableRegion(
            currentProtection: 4,
            maxProtection: 4,
            backingPath: nil,
            relatedEvidence: [])
        XCTAssertEqual(threat, .systemProvenanceUnknown)
        XCTAssertFalse(threat?.hardBlock ?? true)
    }

    func testUnresolvedRegionWithTrustedAppleSampleIsNotStrong() {
        let threat = IntegrityGuard.classifyExecutableRegion(
            currentProtection: 4,
            maxProtection: 4,
            backingPath: nil,
            relatedEvidence: [.trusted])
        XCTAssertNil(threat)
    }

    func testWritableExecutableRegionIsStrongWXViolation() {
        let threat = IntegrityGuard.classifyExecutableRegion(
            currentProtection: 6,
            maxProtection: 6,
            backingPath: nil,
            relatedEvidence: [])
        XCTAssertEqual(threat, .wxViolation)
        XCTAssertTrue(threat?.hardBlock ?? false)
    }

    func testForeignBackingRemainsStrongAnonymousExecutable() {
        let threat = IntegrityGuard.classifyExecutableRegion(
            currentProtection: 4,
            maxProtection: 4,
            backingPath: "/var/jb/usr/lib/TweakInject/KingmodExtractor.dylib",
            relatedEvidence: [.unknown])
        XCTAssertEqual(threat, .anonymousExecMemory)
        XCTAssertTrue(threat?.hardBlock ?? false)
    }

    func testAppBundleExecutableIsTrusted() {
        let appDylib = Bundle.main.bundlePath + "/Frameworks/OBDeep.debug.dylib"
        XCTAssertTrue(IntegrityGuard.trustedImagePath(appDylib))
        let threat = IntegrityGuard.classifyExecutableRegion(
            currentProtection: 4,
            maxProtection: 4,
            backingPath: appDylib,
            relatedEvidence: [])
        XCTAssertNil(threat)
    }
}
#endif
