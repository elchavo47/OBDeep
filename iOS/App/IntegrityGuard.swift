import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(MachO)
import MachO
#endif

/// Client-side integrity checks run in-process. None of this is tamper-proof on its own: a determined attacker on a
/// compromised device can defeat any single in-process check. It is therefore one layer, backed by the server — a
/// positive result is reported (`CodingAccount.reportIntegrity`) and the server bans the device, so the next request
/// ends the session even if the check itself is later patched out. The checks are cheap and layered: an attached
/// debugger, a sandbox escape / known compromise artefacts, an open injection control port, and injected or hooking
/// Mach-O images loaded into the process.
///
/// The names of the known compromise tools and system paths are not written as plain text here — they are stored
/// XOR-obfuscated and decoded only at the moment of comparison. That keeps them out of the static binary (where they
/// would be obvious giveaways to anyone fingerprinting the detector) and out of this public repository's source.
enum IntegrityGuard {
    enum Threat: String { case debugger, jailbreak, frida, hook, tamper }

    /// Scans once and returns the first threat found, or nil when the environment looks clean. Returns nil on the
    /// simulator so development builds are never flagged.
    static func scan() -> (threat: Threat, detail: String)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        if isTraced() { return (.debugger, "traced") }
        if let image = injectedImage() { return (.hook, "img:" + image) }
        if controlPortOpen() { return (.frida, "ipc") }
        if let path = compromiseArtefact() { return (.jailbreak, path) }
        if sandboxEscaped() { return (.jailbreak, "sandbox") }
        return nil
        #endif
    }

    // MARK: obfuscated needles (decoded at compare time only)

    private static let xk: UInt8 = 0x5A
    private static func dx(_ bytes: [UInt8]) -> String { String(bytes: bytes.map { $0 ^ xk }, encoding: .utf8) ?? "" }

    // Loaded-image name fragments for injection / hooking frameworks (matched lowercased, as a substring).
    private static let imageNeedles: [[UInt8]] = [
        [0x3c,0x28,0x33,0x3e,0x3b],
        [0x3d,0x3b,0x3e,0x3d,0x3f,0x2e],
        [0x29,0x2f,0x38,0x29,0x2e,0x28,0x3b,0x2e,0x3f],
        [0x29,0x2f,0x38,0x29,0x2e,0x33,0x2e,0x2f,0x2e,0x3f],
        [0x39,0x23,0x39,0x28,0x33,0x2a,0x2e],
        [0x39,0x23,0x34,0x30,0x3f,0x39,0x2e],
        [0x36,0x33,0x38,0x32,0x35,0x35,0x31,0x3f,0x28],
        [0x28,0x35,0x39,0x31,0x3f,0x2e,0x38,0x35,0x35,0x2e,0x29,0x2e,0x28,0x3b,0x2a],
        [0x29,0x32,0x3b,0x3e,0x35,0x2d],
        [0x36,0x33,0x38,0x29,0x2f,0x38,0x36,0x35,0x3b,0x3e],
    ]

    // Filesystem artefacts that only exist on a compromised device.
    private static let artefactPaths: [[UInt8]] = [
        [0x75,0x1b,0x2a,0x2a,0x36,0x33,0x39,0x3b,0x2e,0x33,0x35,0x34,0x29,0x75,0x19,0x23,0x3e,0x33,0x3b,0x74,0x3b,0x2a,0x2a],
        [0x75,0x2f,0x29,0x28,0x75,0x29,0x38,0x33,0x34,0x75,0x29,0x29,0x32,0x3e],
        [0x75,0x38,0x33,0x34,0x75,0x38,0x3b,0x29,0x32],
        [0x75,0x3f,0x2e,0x39,0x75,0x3b,0x2a,0x2e],
        [0x75,0x16,0x33,0x38,0x28,0x3b,0x28,0x23,0x75,0x17,0x35,0x38,0x33,0x36,0x3f,0x09,0x2f,0x38,0x29,0x2e,0x28,0x3b,0x2e,0x3f,0x75,0x17,0x35,0x38,0x33,0x36,0x3f,0x09,0x2f,0x38,0x29,0x2e,0x28,0x3b,0x2e,0x3f,0x74,0x3e,0x23,0x36,0x33,0x38],
        [0x75,0x2f,0x29,0x28,0x75,0x36,0x33,0x38,0x75,0x29,0x2f,0x38,0x29,0x2e,0x28,0x3b,0x2e,0x3f],
        [0x75,0x2f,0x29,0x28,0x75,0x38,0x33,0x34,0x75,0x29,0x29,0x32],
        [0x75,0x1b,0x2a,0x2a,0x36,0x33,0x39,0x3b,0x2e,0x33,0x35,0x34,0x29,0x75,0x09,0x33,0x36,0x3f,0x35,0x74,0x3b,0x2a,0x2a],
    ]

    // A path outside the app container, used only as a write probe.
    private static let probePath: [UInt8] = [0x75,0x2a,0x28,0x33,0x2c,0x3b,0x2e,0x3f,0x75,0x74,0x35,0x38,0x3e,0x3f,0x3f,0x2a,0x05,0x2a,0x28,0x35,0x38,0x3f]

    // MARK: checks

    /// An attached debugger sets P_TRACED on the process; read it via sysctl. No ptrace symbol is needed and there are
    /// no false positives in a shipped build.
    private static func isTraced() -> Bool {
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0 {
            return (info.kp_proc.p_flag & P_TRACED) != 0
        }
        #endif
        return false
    }

    /// Walks the loaded Mach-O images and returns the matched fragment when an injection/hooking framework is present.
    private static func injectedImage() -> String? {
        #if canImport(MachO)
        let needles = imageNeedles.map { dx($0) }
        for index in 0..<_dyld_image_count() {
            guard let raw = _dyld_get_image_name(index) else { continue }
            let name = String(cString: raw).lowercased()
            for needle in needles where !needle.isEmpty && name.contains(needle) {
                return needle
            }
        }
        #endif
        return nil
    }

    /// The common injection runtime listens on a fixed loopback control port; a successful connect means it is running.
    private static func controlPortOpen() -> Bool {
        #if canImport(Darwin)
        for port: UInt16 in [27042, 27043] {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd < 0 { continue }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            close(fd)
            if connected { return true }
        }
        #endif
        return false
    }

    /// Known compromise artefacts, probed with stat so a hooked FileManager cannot lie about their absence.
    private static func compromiseArtefact() -> String? {
        #if canImport(Darwin)
        var st = stat()
        for bytes in artefactPaths {
            let path = dx(bytes)
            if !path.isEmpty && stat(path, &st) == 0 { return path }
        }
        #endif
        return nil
    }

    /// A stock sandboxed app cannot create a file outside its container; a successful write means the sandbox is gone.
    private static func sandboxEscaped() -> Bool {
        let path = dx(probePath)
        guard !path.isEmpty else { return false }
        do {
            try "x".write(toFile: path, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: path)
            return true
        } catch {
            return false
        }
    }
}
