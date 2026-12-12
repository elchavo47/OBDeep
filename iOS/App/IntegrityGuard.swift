import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif

/// Lightweight client-side signals only.
///
/// Authorization, coding plans, device risk and bans are server responsibilities. These checks are deliberately
/// limited to inexpensive environment hints and never claim to prove that the process is uncompromised.
enum IntegrityGuard {
    enum Threat: String {
        case debugger, jailbreak, frida, hook, tamper
        // Kept for wire compatibility with older reports. The simplified client does not generate these signals.
        case foreignImage, objcImpHook, inlinePatch, symbolRebind, anonymousExecMemory, wxViolation
        case systemProvenanceUnknown

        var hardBlock: Bool {
            switch self {
            case .tamper, .foreignImage, .objcImpHook, .inlinePatch, .symbolRebind, .anonymousExecMemory, .wxViolation:
                return true
            case .debugger, .jailbreak, .frida, .hook, .systemProvenanceUnknown:
                return false
            }
        }
    }

    enum WriteGateDecision {
        case allow
        case blockWriteWeak(threat: Threat, detail: String)
        case blockWriteStrong(threat: Threat, detail: String)

        var blocksWrite: Bool {
            if case .allow = self { return false }
            return true
        }

        var report: (threat: Threat, detail: String)? {
            switch self {
            case .allow: return nil
            case let .blockWriteWeak(threat, detail), let .blockWriteStrong(threat, detail):
                return (threat, detail)
            }
        }
    }

    // Resolve once. Unavailability is not itself a compromise and is not reported to the server.
    private static let antiDebugInitialized: Bool = disable_attach() != 0

    private static let jailbreakPaths = [
        "/var/jb",
        "/Applications/Cydia.app",
        "/Library/MobileSubstrate",
        "/Library/TweakInject",
        "/usr/lib/TweakInject",
        "/usr/sbin/sshd",
    ]

    /// Cheap periodic signal. It intentionally does not inspect Mach-O images, VM regions, IMPs or code hashes.
    static func scan() -> (threat: Threat, detail: String)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        _ = antiDebugInitialized
        if isTraced() { return (.debugger, "traced") }
        if let key = injectedEnvironmentKey() { return (.hook, "environment=\(key)") }
        if let path = jailbreakArtefact() { return (.jailbreak, path) }
        return nil
        #endif
    }

    /// Low-cost physical-write check. It can stop a write while the server remains the authority for account/device
    /// policy; weak results never become a ban or a strong integrity strike.
    static func quickWriteGate() -> WriteGateDecision {
        #if targetEnvironment(simulator)
        return .allow
        #else
        guard let signal = scan() else { return .allow }
        return .blockWriteWeak(threat: signal.threat, detail: signal.detail)
        #endif
    }

    static func independentWriteGate() -> WriteGateDecision { quickWriteGate() }

    /// Compatibility helper retained for existing tests/callers. This is only an OS path hint, not a signature claim.
    static func trustedImagePath(_ path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return [
            "/System/Library/",
            "/usr/lib/",
            "/private/preboot/Cryptexes/OS/System/Library/",
            "/private/preboot/Cryptexes/OS/usr/lib/",
        ].contains { normalized.hasPrefix($0) }
    }

    // MARK: install/device telemetry

    static func installID() -> String {
        if let existing: String = SecureStore.read("integrity.install_id"), UUID(uuidString: existing) != nil {
            return existing.lowercased()
        }
        let value = UUID().uuidString.lowercased()
        try? SecureStore.write(value, key: "integrity.install_id")
        return value
    }

    static func deviceReport() -> String {
        var fields: [String] = []
        let model = sysctlString("hw.machine")
        if !model.isEmpty { fields.append("m=" + model) }
        #if canImport(UIKit)
        fields.append("os=" + UIDevice.current.systemVersion)
        if let idfv = UIDevice.current.identifierForVendor?.uuidString {
            fields.append("idfv=" + idfv)
        }
        #endif
        return fields.joined(separator: "·")
    }

    private static func isTraced() -> Bool {
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
        #else
        return false
        #endif
    }

    private static func injectedEnvironmentKey() -> String? {
        #if canImport(Darwin)
        let keys = [
            "DYLD_INSERT_LIBRARIES",
            "DYLD_FORCE_FLAT_NAMESPACE",
            "DYLD_IMAGE_SUFFIX",
            "DYLD_AMFI_FAKE_HASHES",
            "DYLD_SHARED_REGION",
            "DYLD_VERSIONED_LIBRARY_PATH",
        ]
        for key in keys where getenv(key) != nil { return key }
        #endif
        return nil
    }

    private static func jailbreakArtefact() -> String? {
        for path in jailbreakPaths where FileManager.default.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    private static func sysctlString(_ name: String) -> String {
        #if canImport(Darwin)
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
        #else
        return ""
        #endif
    }
}
