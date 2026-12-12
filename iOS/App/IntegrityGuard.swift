import Foundation
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(MachO)
import MachO
#endif
#if canImport(ObjectiveC.runtime)
import ObjectiveC.runtime
#endif

/// Client-side integrity checks run in-process. None of this is tamper-proof on its own: a determined attacker on a
/// compromised device can defeat any single in-process check. It is therefore one layer, backed by the server — a
/// result is reported (`CodingAccount.reportIntegrity`) at install level, with strong findings blocking coding and
/// weak diagnostics remaining telemetry. The checks are cheap and layered: an attached
/// debugger, a sandbox escape / known compromise artefacts, an open injection control port, and injected or hooking
/// Mach-O images loaded into the process.
///
/// The names of the known compromise tools and system paths are not written as plain text here — they are stored
/// XOR-obfuscated and decoded only at the moment of comparison. That keeps them out of the static binary (where they
/// would be obvious giveaways to anyone fingerprinting the detector) and out of this public repository's source.
enum IntegrityGuard {
    enum Threat: String {
        case debugger, jailbreak, frida, hook, tamper
        case foreignImage, objcImpHook, inlinePatch, symbolRebind, anonymousExecMemory, wxViolation
        case systemProvenanceUnknown

        var hardBlock: Bool {
            switch self {
            case .foreignImage, .objcImpHook, .inlinePatch, .symbolRebind, .anonymousExecMemory, .wxViolation, .tamper:
                return true
            case .debugger, .jailbreak, .frida, .hook, .systemProvenanceUnknown:
                return false
            }
        }
    }

    /// Full forensic scan. Weak diagnostics are kept separate from confirmed compromise: a weak result is reported
    /// as telemetry, while the physical write gate below may still fail closed when verification is unavailable.
    static func scan() -> (threat: Threat, detail: String)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        armAntiDebug()
        var weak: (threat: Threat, detail: String)?
        if !antiDebugInitialized { weak = (.debugger, "anti-debug-api-unavailable") }
        if let image = foreignImage() {
            if image.threat.hardBlock { return image }
            weak = image
        }
        // An unresolved r-x/max-r-x Apple/runtime region is not an integrity event. It remains a write-gate
        // concern only when the caller explicitly performs the physical-write verification; normal scans must not
        // report every shared-cache page as system_provenance_unknown.
        if let executable = executableMemoryThreat(), executable.threat.hardBlock { return executable }
        if let text = textFingerprintThreat() { return text }
        if let hook = objcImpHook() { return (.objcImpHook, hook) }
        if let symbol = reboundSymbol() { return (.symbolRebind, symbol) }
        if inlineHooked() { return (.inlinePatch, "critical-symbol-prologue") }
        if let key = injectedEnvironmentKey() { weak = weak ?? (.hook, "environment=\(key)") }
        if let image = injectedImage() { weak = weak ?? (.hook, "image=\(image)") }
        if isTraced() { weak = weak ?? (.debugger, "traced") }
        if reparented() { weak = weak ?? (.debugger, "ppid") }
        if controlPortOpen() { weak = weak ?? (.frida, "ipc") }
        if let path = compromiseArtefact() { weak = weak ?? (.jailbreak, path) }
        if symlinkedSystemPath() { weak = weak ?? (.jailbreak, "symlink") }
        if sandboxEscaped() { weak = weak ?? (.jailbreak, "sandbox") }
        if cryptStripped() { return (.tamper, "crypt") }
        return weak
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
        [0x75,0x2c,0x3b,0x28,0x75,0x30,0x38],
        [0x75,0x2c,0x3b,0x28,0x75,0x38,0x33,0x34,0x2a,0x3b,0x39,0x31],
        [0x75,0x1b,0x2a,0x2a,0x36,0x33,0x39,0x3b,0x2e,0x33,0x35,0x34,0x29,0x75,0x00,0x3f,0x38,0x28,0x3b,0x74,0x3b,0x2a,0x2a],
        [0x75,0x16,0x33,0x38,0x28,0x3b,0x28,0x23,0x75,0x3e,0x2a,0x31,0x3d],
        [0x75,0x74,0x33,0x34,0x29,0x2e,0x3b,0x36,0x36,0x3f,0x3e,0x05,0x2f,0x34,0x39,0x6a,0x2c,0x3f,0x28],
        [0x75,0x74,0x38,0x35,0x35,0x2e,0x29,0x2e,0x28,0x3b,0x2a,0x2a,0x3f,0x3e,0x05,0x3f,0x36,0x3f,0x39,0x2e,0x28,0x3b],
        [0x75,0x2c,0x3b,0x28,0x75,0x39,0x32,0x3f,0x39,0x31,0x28,0x3b,0x6b,0x34,0x74,0x3e,0x37,0x3d],
        [0x75,0x2c,0x3b,0x28,0x75,0x37,0x35,0x38,0x33,0x36,0x3f,0x75,0x16,0x33,0x38,0x28,0x3b,0x28,0x23,0x75,0x74,0x30,0x38,0x35,0x35,0x2e],
    ]

    // DYLD_INSERT_LIBRARIES — an injected dylib's classic entry point.
    private static let envInsert: [UInt8] = [0x1e,0x03,0x16,0x1e,0x05,0x13,0x14,0x09,0x1f,0x08,0x0e,0x05,0x16,0x13,0x18,0x08,0x1b,0x08,0x13,0x1f,0x09]

    // Stock system directories a rootless jailbreak replaces with symlinks.
    private static let symlinkTargets: [[UInt8]] = [
        [0x75,0x1b,0x2a,0x2a,0x36,0x33,0x39,0x3b,0x2e,0x33,0x35,0x34,0x29],
        [0x75,0x16,0x33,0x38,0x28,0x3b,0x28,0x23,0x75,0x08,0x33,0x34,0x3d,0x2e,0x35,0x34,0x3f,0x29],
        [0x75,0x2f,0x29,0x28,0x75,0x36,0x33,0x38,0x3f,0x22,0x3f,0x39],
    ]

    // Bundled provisioning profile: present on development/ad-hoc builds (legitimately unencrypted), absent on App Store.
    private static let provName: [UInt8] = [0x3f,0x37,0x38,0x3f,0x3e,0x3e,0x3f,0x3e,0x74,0x37,0x35,0x38,0x33,0x36,0x3f,0x2a,0x28,0x35,0x2c,0x33,0x29,0x33,0x35,0x34]

    // A path outside the app container, used only as a write probe.
    private static let probePath: [UInt8] = [0x75,0x2a,0x28,0x33,0x2c,0x3b,0x2e,0x3f,0x75,0x74,0x35,0x38,0x3e,0x3f,0x3f,0x2a,0x05,0x2a,0x28,0x35,0x38,0x3f]

    // MARK: checks

    /// Denies future debugger attachment. The reactive sysctl check below remains authoritative for an already
    /// attached debugger; a failure to resolve ptrace is caught by the critical-symbol provenance check.
    private static let antiDebugInitialized: Bool = {
        // Swift static-let initialization is process-wide and synchronized. The C shim is resolved once instead of
        // performing dlopen/dlsym on every foreground sync or write gate.
        disable_attach() != 0
    }()

    private static func armAntiDebug() { _ = antiDebugInitialized }

    private struct LoadedImage: Hashable {
        let path: String
        let header: UInt
    }

    private static let imageLock = NSLock()
    private static var callbackImages = Set<LoadedImage>()
    private static var imageWatcherInstalled = false
    private static var impBaseline: [String: UInt] = [:]
    // Provenance is keyed by both path and Mach-O header. A new image gets a new key, while repeated scans of the
    // same loaded image avoid another proc_regionfilename/AMFI provenance lookup.
    private enum ImageTrust { case trusted, foreign, unknown }
    private struct Provenance { let result: ImageTrust; let backingPath: String }
    private static var systemProvenanceCache: [String: Provenance] = [:]

    /// Generated by the Xcode post-build script from the actual files copied into the app bundle. A bundle path is
    /// only a location; it is not an ownership proof. UUID/text identity is used instead of a whole-file hash so
    /// normal signing or Sideloadly re-signing does not make an otherwise unchanged build fail closed.
    private struct ExpectedImage: Decodable {
        let path: String
        let uuid: String
        let textSHA256: String
        let textSize: Int

        enum CodingKeys: String, CodingKey {
            case path
            case uuid
            case textSHA256 = "text_sha256"
            case textSize = "text_size"
        }
    }

    private struct ExpectedImageManifest: Decodable {
        let images: [ExpectedImage]
    }

    private struct ImageAssessment {
        let trust: ImageTrust
        let expected: Bool
        let manifestMatch: Bool
        let identityMatch: Bool
        let reason: String
    }

    private static let expectedImages: [String: ExpectedImage] = {
        guard let url = Bundle.main.url(forResource: "IntegrityManifest", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(ExpectedImageManifest.self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: manifest.images.map {
            ($0.path.replacingOccurrences(of: "\\", with: "/"), $0)
        })
    }()

    /// Evidence used by the executable-region policy. An unresolved VM filename is not evidence of compromise;
    /// only a confirmed foreign backing/image association is strong. This is internal so the policy can be tested
    /// without fabricating Mach VM mappings in an iOS simulator.
    enum ExecutableRegionEvidence: Equatable {
        case trusted
        case foreign
        case unknown
    }

    static func classifyExecutableRegion(currentProtection: Int32,
                                         maxProtection: Int32,
                                         backingPath: String?,
                                         relatedEvidence: [ExecutableRegionEvidence]) -> Threat? {
        let executable = (currentProtection & 4) != 0
        guard executable else { return nil }
        if (currentProtection & 2) != 0 {
            return .wxViolation
        }

        if let backingPath, !backingPath.isEmpty, backingPath != "anonymous/unresolved" {
            let normalized = backingPath.replacingOccurrences(of: "\\", with: "/")
            // A bundle path is intentionally not trusted here. Expected bundle images are accepted only when the
            // related dyld image range has already matched the build manifest; an unlisted bundle image is foreign.
            // If no image-range evidence is available, leave this as unknown rather than turning a path-only result
            // into a false positive on Apple's shared cache.
            if !trustedSystemPath(normalized) && !normalized.contains("dyld_shared_cache") && !isAppBundlePath(normalized) {
                return .anonymousExecMemory
            }
        }

        // Foreign wins over unknown/trusted. A trusted system/shared-cache association suppresses the old false
        // positive, while no usable association remains weak telemetry rather than anonymous executable code.
        if relatedEvidence.contains(.foreign) { return .anonymousExecMemory }
        if relatedEvidence.contains(.trusted) { return nil }
        _ = maxProtection // Retained in the policy signature for diagnostics and explicit r-x/max-r-x handling.
        return .systemProvenanceUnknown
    }

    private struct ImageSnapshot {
        let publicImages: Set<LoadedImage>
        let callbackImages: Set<LoadedImage>
        let kernelHeaders: Set<UInt>?
    }

    private struct LoadedImageRange {
        let image: LoadedImage
        let start: UInt64
        let end: UInt64
        let evidence: ExecutableRegionEvidence
    }

    private static let imageWatcherRegistration: Void = {
        #if canImport(MachO)
        _dyld_register_func_for_add_image(obdeepImageAdded)
        #endif
        // Do not mark the watcher installed until dyld registration has returned. Callback storage is independently
        // protected by imageLock, so callbacks fired during registration are safe as well.
        imageLock.lock()
        imageWatcherInstalled = true
        imageLock.unlock()
    }()

    /// Registers before the first comparison. dyld invokes this callback for images that were already loaded,
    /// then for every later dlopen/add-image event. The callback set is deliberately independent from the public
    /// enumeration used below, so a hook that filters `_dyld_get_image_name` cannot hide both views.
    private static func installImageWatcher() {
        _ = imageWatcherRegistration
    }

    private static func imageSnapshot() -> ImageSnapshot {
        installImageWatcher()
        let callback: Set<LoadedImage>
        imageLock.lock()
        callback = callbackImages
        imageLock.unlock()
        return ImageSnapshot(publicImages: publicImages(), callbackImages: callback, kernelHeaders: kernelImageHeaders())
    }

    static func recordAddedImage(_ header: UnsafePointer<mach_header>?) {
        guard let header else { return }
        var path = ""
        for index in 0..<_dyld_image_count() {
            if _dyld_get_image_header(index) == header, let raw = _dyld_get_image_name(index) {
                path = String(cString: raw)
                break
            }
        }
        guard !path.isEmpty else { return }
        imageLock.lock()
        callbackImages.insert(LoadedImage(path: path, header: UInt(bitPattern: header)))
        imageLock.unlock()
    }

    private static func publicImages() -> Set<LoadedImage> {
        #if canImport(MachO)
        var result = Set<LoadedImage>()
        for index in 0..<_dyld_image_count() {
            guard let raw = _dyld_get_image_name(index), let header = _dyld_get_image_header(index) else { continue }
            result.insert(LoadedImage(path: String(cString: raw), header: UInt(bitPattern: header)))
        }
        return result
        #else
        return []
        #endif
    }

    /// Reads dyld's image address array through the task port rather than through the public image-name API. This is
    /// still an in-process read, but it provides a third independent view for the cross-check.
    private static func kernelImageHeaders() -> Set<UInt>? {
        #if canImport(Darwin) && canImport(MachO)
        var dyldInfo = task_dyld_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_dyld_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &dyldInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_DYLD_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS,
              let all = UnsafePointer<dyld_all_image_infos>(bitPattern: UInt(dyldInfo.all_image_info_addr)),
              let array = all.pointee.infoArray else { return nil }
        let imageCount = Int(all.pointee.infoArrayCount)
        return Set((0..<imageCount).map { UInt(bitPattern: array[$0].imageLoadAddress) })
        #else
        return nil
        #endif
    }

    /// Path policy for Apple OS roots only. App-bundle paths are deliberately excluded: their trust comes from the
    /// build-generated expected image manifest, not from their location inside an attacker-modifiable IPA.
    static func trustedImagePath(_ path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return trustedSystemPath(normalized)
    }

    private static func trustedSystemPath(_ normalized: String) -> Bool {
        let trustedSystemRoots = [
            "/System/Library/",
            "/usr/lib/",
            "/private/preboot/Cryptexes/OS/System/Library/",
            "/private/preboot/Cryptexes/OS/usr/lib/",
        ]
        return trustedSystemRoots.contains { normalized.hasPrefix($0) }
    }

    private static func isAppBundlePath(_ path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let bundle = Bundle.main.bundlePath.replacingOccurrences(of: "\\", with: "/")
        return normalized == (Bundle.main.executablePath ?? "") || normalized.hasPrefix(bundle + "/")
    }

    private static func bundleRelativePath(_ path: String) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let bundle = Bundle.main.bundlePath.replacingOccurrences(of: "\\", with: "/")
        guard normalized.hasPrefix(bundle + "/") else { return nil }
        return String(normalized.dropFirst(bundle.count + 1))
    }

    private static func machOIdentity(header: UInt) -> (uuid: String?, textSHA256: String?, textSize: Int?) {
        #if canImport(MachO)
        guard let pointer = UnsafePointer<mach_header>(bitPattern: header) else { return (nil, nil, nil) }
        let raw = UnsafeRawPointer(pointer)
        guard raw.load(as: UInt32.self) == MH_MAGIC_64 else { return (nil, nil, nil) }
        let header64 = raw.assumingMemoryBound(to: mach_header_64.self).pointee
        let commandStart = MemoryLayout<mach_header_64>.stride
        let commandEnd = commandStart + Int(header64.sizeofcmds)
        guard commandEnd >= commandStart, commandEnd <= 16 * 1024 * 1024 else { return (nil, nil, nil) }
        var offset = commandStart
        var uuid: String?
        for _ in 0..<min(Int(header64.ncmds), 4096) {
            guard offset + MemoryLayout<load_command>.stride <= commandEnd else { break }
            let command = raw.advanced(by: offset).assumingMemoryBound(to: load_command.self).pointee
            let commandSize = Int(command.cmdsize)
            guard commandSize >= MemoryLayout<load_command>.stride, offset + commandSize <= commandEnd else { break }
            if command.cmd == UInt32(LC_UUID), commandSize >= 24 {
                let bytes = raw.advanced(by: offset + 8).assumingMemoryBound(to: UInt8.self)
                uuid = (0..<16).map { String(format: "%02x", bytes[$0]) }.joined()
            }
            offset += commandSize
        }
        var textSize: UInt = 0
        let section = UnsafeMutablePointer(mutating: pointer).withMemoryRebound(to: mach_header_64.self, capacity: 1) {
            getsectiondata($0, "__TEXT", "__text", &textSize)
        }
        let digest = section.map {
            SHA256.hash(data: Data(bytes: UnsafeRawPointer($0), count: Int(textSize)))
                .map { String(format: "%02x", $0) }.joined()
        }
        return (uuid, digest, Int(textSize))
        #else
        return (nil, nil, nil)
        #endif
    }

    private static func expectedImageAssessment(path: String, header: UInt) -> ImageAssessment? {
        guard let relative = bundleRelativePath(path) else { return nil }
        guard let expected = expectedImages[relative] else {
            return ImageAssessment(trust: .foreign, expected: false, manifestMatch: false, identityMatch: false,
                                   reason: "app-bundle Mach-O is absent from expected image manifest")
        }
        let actual = machOIdentity(header: header)
        if !expected.uuid.isEmpty {
            guard let uuid = actual.uuid else {
                return ImageAssessment(trust: .unknown, expected: true, manifestMatch: true, identityMatch: false,
                                       reason: "manifest path matched; runtime UUID unavailable")
            }
            guard uuid.caseInsensitiveCompare(expected.uuid) == .orderedSame else {
                return ImageAssessment(trust: .foreign, expected: true, manifestMatch: true, identityMatch: false,
                                       reason: "manifest UUID mismatch")
            }
        }
        if !expected.textSHA256.isEmpty {
            guard let digest = actual.textSHA256, let size = actual.textSize else {
                return ImageAssessment(trust: .unknown, expected: true, manifestMatch: true, identityMatch: false,
                                       reason: "manifest path matched; runtime __TEXT,__text unavailable")
            }
            guard digest.caseInsensitiveCompare(expected.textSHA256) == .orderedSame, size == expected.textSize else {
                return ImageAssessment(trust: .foreign, expected: true, manifestMatch: true, identityMatch: false,
                                       reason: "manifest __TEXT,__text identity mismatch")
            }
        }
        return ImageAssessment(trust: .trusted, expected: true, manifestMatch: true, identityMatch: true,
                               reason: "expected build image; UUID/text identity matched")
    }

    private static func systemImageTrust(_ path: String, header: UInt) -> Provenance {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let cacheKey = normalized + "#" + String(header)
        imageLock.lock()
        if let cached = systemProvenanceCache[cacheKey] {
            imageLock.unlock()
            return cached
        }
        imageLock.unlock()
        if let assessment = expectedImageAssessment(path: normalized, header: header) {
            let value = Provenance(result: assessment.trust, backingPath: normalized)
            imageLock.lock()
            systemProvenanceCache[cacheKey] = value
            imageLock.unlock()
            return value
        }
        guard trustedSystemPath(normalized) else {
            let value = Provenance(result: .foreign, backingPath: "")
            imageLock.lock()
            systemProvenanceCache[cacheKey] = value
            imageLock.unlock()
            return value
        }
        imageLock.lock()
        if let cached = systemProvenanceCache[cacheKey] {
            imageLock.unlock()
            return cached
        }
        var backing = [CChar](repeating: 0, count: Int(PATH_MAX))
        let result = backing.withUnsafeMutableBufferPointer { buffer -> Provenance in
            let state = obdeep_system_provenance(UInt64(header), buffer.baseAddress, UInt32(buffer.count))
            let path = buffer.baseAddress.map { String(cString: $0) } ?? ""
            switch state {
            case 1: return Provenance(result: .trusted, backingPath: path)
            case 2: return Provenance(result: .foreign, backingPath: path)
            default: return Provenance(result: .unknown, backingPath: path)
            }
        }
        systemProvenanceCache[cacheKey] = result
        imageLock.unlock()
        return result
    }

    /// Image provenance is evaluated in this order: confirmed foreign, then unknown, then trusted. An unknown system
    /// backing must never make us return before a later foreign image is examined.
    private static func foreignImage() -> (threat: Threat, detail: String)? {
        let snapshot = imageSnapshot()
        let api = snapshot.publicImages
        let callback = snapshot.callbackImages
        guard !api.isEmpty else {
            return (.systemProvenanceUnknown, "dyld_path=image-list·vm_backing_path=unavailable·provenance=unknown·source=dyld")
        }
        let apiKeys = Set(api.map { $0.path + "#" + String($0.header) })
        let callbackKeys = Set(callback.map { $0.path + "#" + String($0.header) })
        if apiKeys != callbackKeys {
            let missing = callback.first { !apiKeys.contains($0.path + "#" + String($0.header)) }
            return (.foreignImage, "source-disagreement:" + (missing?.path ?? "dyld-image-list"))
        }
        guard let kernelHeaders = snapshot.kernelHeaders else {
            return (.systemProvenanceUnknown, "dyld_path=image-list·vm_backing_path=unavailable·provenance=unknown·source=task_info")
        }
        if Set(api.map(\.header)) != kernelHeaders {
            return (.foreignImage, "source-disagreement:task-dyld-info")
        }
        var unknown: (LoadedImage, String)?
        for image in api {
            let trust = systemImageTrust(image.path, header: image.header)
            if trust.result == .foreign {
                let backing = trust.backingPath.isEmpty ? "unavailable" : trust.backingPath
                return (.foreignImage, "dyld_path=\(image.path)·vm_backing_path=\(backing)·provenance=foreign·header=\(image.header)")
            }
            if trust.result == .unknown && unknown == nil { unknown = (image, trust.backingPath) }
        }
        if let (image, backing) = unknown {
            return (.systemProvenanceUnknown, "dyld_path=\(image.path)·vm_backing_path=\(backing.isEmpty ? "unavailable" : backing)·provenance=unknown·header=\(image.header)")
        }
        return nil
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

    /// Low-latency gate used immediately before a physical ECU write. This is intentionally independent from the
    /// full scan: replacing scan() with a stub must not remove the final write boundary. Unknown verification blocks
    /// this write only; its Threat remains weak and cannot create server strikes or a device ban.
    static func quickWriteGate() -> WriteGateDecision {
        #if targetEnvironment(simulator)
        return .allow
        #else
        armAntiDebug()
        if !antiDebugInitialized {
            return .blockWriteWeak(threat: .debugger, detail: "anti-debug-api-unavailable")
        }
        let snapshot = imageSnapshot()
        guard !snapshot.publicImages.isEmpty else {
            return .blockWriteWeak(threat: .systemProvenanceUnknown,
                                   detail: "dyld_path=image-list·vm_backing_path=unavailable·provenance=unknown·source=dyld-empty")
        }
        guard let kernelHeaders = snapshot.kernelHeaders else {
            return .blockWriteWeak(threat: .systemProvenanceUnknown,
                                   detail: "dyld_path=image-list·vm_backing_path=unavailable·provenance=unknown·source=task_info")
        }
        if Set(snapshot.publicImages.map(\.header)) != kernelHeaders {
            return .blockWriteStrong(threat: .foreignImage, detail: "source-disagreement:task-dyld-info")
        }
        let callbackKeys = Set(snapshot.callbackImages.map { $0.path + "#" + String($0.header) })
        let publicKeys = Set(snapshot.publicImages.map { $0.path + "#" + String($0.header) })
        if callbackKeys != publicKeys {
            return .blockWriteStrong(threat: .foreignImage, detail: "source-disagreement:add-image")
        }
        if let env = injectedEnvironmentKey() {
            return .blockWriteWeak(threat: .hook, detail: "environment=\(env)")
        }
        let traced = isTraced()
        let abnormalParent = reparented()
        if traced || abnormalParent {
            return .blockWriteWeak(threat: .debugger, detail: traced ? "traced" : "ppid")
        }
        if let image = injectedImage() {
            return .blockWriteWeak(threat: .hook, detail: "image=\(image)")
        }
        var unknown: (path: String, backing: String, header: UInt)?
        for image in snapshot.publicImages {
            let trust = systemImageTrust(image.path, header: image.header)
            if trust.result == .foreign {
                return .blockWriteStrong(threat: .foreignImage,
                                         detail: "dyld_path=\(image.path)·vm_backing_path=\(trust.backingPath.isEmpty ? "unavailable" : trust.backingPath)·provenance=foreign·header=\(image.header)")
            }
            if trust.result == .unknown, unknown == nil {
                unknown = (image.path, trust.backingPath, image.header)
            }
        }
        if let unknown {
            return .blockWriteWeak(threat: .systemProvenanceUnknown,
                                   detail: "dyld_path=\(unknown.path)·vm_backing_path=\(unknown.backing.isEmpty ? "unavailable" : unknown.backing)·provenance=unknown·header=\(unknown.header)")
        }
        if let memory = executableMemoryThreat() {
            if memory.threat.hardBlock {
                return .blockWriteStrong(threat: memory.threat, detail: memory.detail)
            }
            return .blockWriteWeak(threat: memory.threat, detail: memory.detail)
        }
        if let hook = objcImpHook() {
            return .blockWriteStrong(threat: .objcImpHook, detail: hook)
        }
        if let symbol = reboundSymbol() {
            return .blockWriteStrong(threat: .symbolRebind, detail: symbol)
        }
        if inlineHooked() {
            return .blockWriteStrong(threat: .inlinePatch, detail: "critical-symbol-prologue")
        }
        return .allow
        #endif
    }

    /// Kept for existing callers; the decision model prevents weak write failures from being mistaken for a
    /// server-level hard block.
    static func independentWriteGate() -> WriteGateDecision { quickWriteGate() }

    /// W^X and confirmed foreign executable mappings are hard signals. A missing VM filename is common for Apple
    /// shared-cache/framework executable pages, so it is resolved against loaded-image ranges and representative
    /// dladdr samples before being classified. If all provenance sources are unavailable, return weak telemetry.
    private static func executableMemoryThreat() -> (threat: Threat, detail: String)? {
        #if canImport(Darwin)
        if let text = mainTextPermissionThreat() { return text }
        var address: UInt64 = 0
        var depth: UInt32 = 0
        var visited = false
        var unknownDetail: String?
        let images = publicImages()
        let imageRanges = loadedImageRanges(images)
        while true {
            var size: UInt64 = 0
            var protection: Int32 = 0
            var maxProtection: Int32 = 0
            var inheritance: Int32 = 0
            var behavior: Int32 = 0
            var userTag: Int32 = 0
            var shareMode: Int32 = 0
            var isSubmap: Int32 = 0
            let result = obdeep_vm_region_recurse_metadata(&address, &size, &depth, &protection, &maxProtection,
                                                           &inheritance, &behavior, &userTag, &shareMode, &isSubmap)
            guard result == 0, size > 0 else { break }
            visited = true
            if isSubmap != 0 {
                depth += 1
                continue
            }
            guard (protection & 4) != 0 else {
                let nextAddress = address.addingReportingOverflow(size)
                guard !nextAddress.overflow else { break }
                address = nextAddress.partialValue
                continue
            }

            var filename = [CChar](repeating: 0, count: Int(PATH_MAX))
            let length = filename.withUnsafeMutableBufferPointer { buffer in
                obdeep_proc_regionfilename(getpid(), address, buffer.baseAddress, UInt32(buffer.count))
            }
            let backingPath = length > 0 ? String(cString: filename) : nil
            var evidence: [ExecutableRegionEvidence] = []
            if let backingPath {
                let normalized = backingPath.replacingOccurrences(of: "\\", with: "/")
                if trustedSystemPath(normalized) || normalized.contains("dyld_shared_cache") {
                    evidence.append(.trusted)
                } else if !isAppBundlePath(normalized) {
                    evidence.append(.foreign)
                }
            }
            evidence.append(contentsOf: relatedImageEvidence(address: address, size: size, imageRanges: imageRanges))
            evidence.append(contentsOf: representativeImageEvidence(address: address, size: size, images: images))

            let classification = classifyExecutableRegion(currentProtection: protection,
                                                          maxProtection: maxProtection,
                                                          backingPath: backingPath,
                                                          relatedEvidence: evidence)
            let pathText = backingPath ?? "anonymous/unresolved"
            let detail = String(format: "0x%llx+0x%llx·protection=0x%x·max_protection=0x%x·backing=%@",
                                 address, size, protection, maxProtection, pathText)
            switch classification {
            case .some(.wxViolation):
                return (.wxViolation, detail)
            case .some(.anonymousExecMemory):
                return (.anonymousExecMemory, detail)
            case .some(.systemProvenanceUnknown):
                unknownDetail = unknownDetail ?? (detail + "·provenance=unknown")
            case .none:
                break
            case .some:
                // classifyExecutableRegion currently returns only the three region-policy threats above.
                break
            }
            let nextAddress = address.addingReportingOverflow(size)
            guard !nextAddress.overflow else { break }
            address = nextAddress.partialValue
        }
        if !visited { return (.systemProvenanceUnknown, "vm-map-unavailable·provenance=unknown") }
        // No strong evidence was found. In particular, executable && proc_regionfilename failed is common for
        // Apple shared-cache/runtime pages and must not create a server telemetry event on every sync.
        _ = unknownDetail
        #endif
        return nil
    }

    private static func loadedImageRanges(_ images: Set<LoadedImage>) -> [LoadedImageRange] {
        images.compactMap { image in
            guard let range = loadedImageRange(image) else { return nil }
            let trust = systemImageTrust(image.path, header: image.header).result
            let evidence: ExecutableRegionEvidence
            switch trust {
            case .trusted: evidence = .trusted
            case .foreign: evidence = .foreign
            case .unknown: evidence = .unknown
            }
            return LoadedImageRange(image: image, start: range.0, end: range.1, evidence: evidence)
        }
    }

    private static func relatedImageEvidence(address: UInt64, size: UInt64, imageRanges: [LoadedImageRange]) -> [ExecutableRegionEvidence] {
        let endResult = address.addingReportingOverflow(size)
        guard !endResult.overflow else { return [] }
        let end = endResult.partialValue
        var evidence: [ExecutableRegionEvidence] = []
        for imageRange in imageRanges where address < imageRange.end && end > imageRange.start {
            evidence.append(imageRange.evidence)
        }
        return evidence
    }

    private static func representativeImageEvidence(address: UInt64, size: UInt64, images: Set<LoadedImage>) -> [ExecutableRegionEvidence] {
        var samples = [address]
        if size > 1 { samples.append(address + min(size - 1, 0x1000)) }
        if size > 0x2000 { samples.append(address + size / 2) }
        var evidence: [ExecutableRegionEvidence] = []
        for sample in Set(samples) {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: UInt(sample)), &info) != 0,
                  let rawPath = info.dli_fname else { continue }
            let path = String(cString: rawPath).replacingOccurrences(of: "\\", with: "/")
            if let image = images.first(where: { $0.path.replacingOccurrences(of: "\\", with: "/") == path }) {
                switch systemImageTrust(image.path, header: image.header).result {
                case .trusted: evidence.append(.trusted)
                case .foreign: evidence.append(.foreign)
                case .unknown: evidence.append(.unknown)
                }
            } else {
                evidence.append(trustedSystemPath(path) || path.contains("dyld_shared_cache") ? .trusted : .foreign)
            }
        }
        return evidence
    }

    private static func imageRangeOwner(address: UInt64, ranges: [LoadedImageRange]) -> LoadedImageRange? {
        ranges.first { address >= $0.start && address < $0.end }
    }

    private static func loadedImageRange(_ image: LoadedImage) -> (UInt64, UInt64)? {
        #if canImport(MachO)
        for index in 0..<_dyld_image_count() {
            guard let header = _dyld_get_image_header(index), UInt(bitPattern: header) == image.header else { continue }
            let raw = UnsafeRawPointer(header)
            guard raw.load(as: UInt32.self) == MH_MAGIC_64 else { return nil }
            let header64 = raw.assumingMemoryBound(to: mach_header_64.self).pointee
            let commandsStart = MemoryLayout<mach_header_64>.stride
            let commandsEnd = commandsStart + Int(header64.sizeofcmds)
            guard commandsEnd >= commandsStart, commandsEnd <= 16 * 1024 * 1024 else { return nil }
            var offset = commandsStart
            var lower: UInt64?
            var upper: UInt64?
            for _ in 0..<min(Int(header64.ncmds), 4096) {
                guard offset + MemoryLayout<load_command>.stride <= commandsEnd else { break }
                let command = raw.advanced(by: offset).assumingMemoryBound(to: load_command.self).pointee
                let commandSize = Int(command.cmdsize)
                guard commandSize >= MemoryLayout<load_command>.stride, offset + commandSize <= commandsEnd else { break }
                if command.cmd == UInt32(LC_SEGMENT_64), commandSize >= MemoryLayout<segment_command_64>.stride {
                    let segment = raw.advanced(by: offset).assumingMemoryBound(to: segment_command_64.self).pointee
                    let slide = Int64(_dyld_get_image_vmaddr_slide(index))
                    let signedStart = Int64(bitPattern: segment.vmaddr)
                    let (adjustedStart, startOverflow) = signedStart.addingReportingOverflow(slide)
                    guard !startOverflow, adjustedStart >= 0 else { return nil }
                    let start = UInt64(adjustedStart)
                    let (end, endOverflow) = start.addingReportingOverflow(segment.vmsize)
                    guard !endOverflow else { return nil }
                    lower = min(lower ?? UInt64.max, start)
                    upper = max(upper ?? 0, end)
                }
                offset += commandSize
            }
            guard let lower, let upper, upper > lower else { return nil }
            return (lower, upper)
        }
        #endif
        return nil
    }

    /// The first page of the main image is part of its __TEXT mapping. It must remain executable and non-writable.
    /// This catches a permission flip even when a patch does not create an anonymous W+X region.
    private static func mainTextPermissionThreat() -> (threat: Threat, detail: String)? {
        #if canImport(MachO) && canImport(Darwin)
        guard let header = _dyld_get_image_header(0) else { return (.tamper, "main-header-unavailable") }
        var address = UInt64(UInt(bitPattern: header))
        var size: UInt64 = 0
        var depth: UInt32 = 0
        var protection: UInt32 = 0
        var isSubmap: Int32 = 0
        let result = obdeep_vm_region_recurse(&address, &size, &depth, &protection, &isSubmap)
        guard result == 0 else { return (.tamper, "main-text-map-unavailable") }
        if (protection & 4) == 0 || (protection & 2) != 0 {
            return (.inlinePatch, "main-text-permission")
        }
        #endif
        return nil
    }

    private struct TextManifest: Decodable {
        let algorithm: String
        let section: String
        let size: Int
        let sha256: String
    }

    /// Compares the linked __TEXT,__text bytes with the post-build manifest. Missing or malformed manifests fail
    /// closed on a real device; the simulator exits before reaching this function.
    private static func textFingerprintThreat() -> (threat: Threat, detail: String)? {
        #if canImport(MachO)
        guard let url = Bundle.main.url(forResource: "IntegrityManifest", withExtension: "json") else {
            return (.tamper, "text-manifest-missing")
        }
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(TextManifest.self, from: data),
              manifest.algorithm == "sha256", manifest.section == "__TEXT,__text", manifest.size > 0 else {
            return (.tamper, "text-manifest-invalid")
        }
        guard let header = _dyld_get_image_header(0) else { return (.tamper, "text-header-missing") }
        var size: UInt = 0
        let section = UnsafeMutablePointer(mutating: header).withMemoryRebound(to: mach_header_64.self, capacity: 1) {
            getsectiondata($0, "__TEXT", "__text", &size)
        }
        guard let section, Int(size) == manifest.size else { return (.tamper, "text-section-mismatch") }
        let digest = SHA256.hash(data: Data(bytes: UnsafeRawPointer(section), count: Int(size)))
            .map { String(format: "%02x", $0) }.joined()
        guard digest == manifest.sha256.lowercased() else { return (.inlinePatch, "text-hash-mismatch") }
        #endif
        return nil
    }

    private static func objcImpHook() -> String? {
        #if canImport(ObjectiveC.runtime) && canImport(Darwin)
        var count: UInt32 = 0
        guard let classes = objc_copyClassList(&count) else { return nil }
        defer { free(UnsafeMutableRawPointer(classes)) }
        // Take one immutable image snapshot for the whole method walk. Calling publicImages() inside every method
        // made this O(classes × methods × images), and also allowed a moving dyld view during one scan.
        let snapshot = imageSnapshot()
        let images = snapshot.publicImages
        let imageRanges = loadedImageRanges(images)
        let expectedOwnedImages = Set(images.filter { image in
            guard let assessment = expectedImageAssessment(path: image.path, header: image.header) else { return false }
            return assessment.expected && assessment.trust != .foreign
        }.map { $0.path.replacingOccurrences(of: "\\", with: "/") })
        for index in 0..<Int(count) {
            let cls = classes[index]
            guard let classImage = class_getImageName(cls) else { continue }
            let classImagePath = String(cString: classImage).replacingOccurrences(of: "\\", with: "/")
            guard expectedOwnedImages.contains(classImagePath) else { continue }
            var methodCount: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &methodCount) else { continue }
            defer { free(UnsafeMutableRawPointer(methods)) }
            for methodIndex in 0..<Int(methodCount) {
                let method = methods[methodIndex]
                let imp = method_getImplementation(method)
                let impAddress = UInt64(UInt(bitPattern: imp))
                let owner = imageRangeOwner(address: impAddress, ranges: imageRanges)
                var info = Dl_info()
                let resolved = dladdr(UnsafeRawPointer(imp), &info) != 0
                let dladdrPath = info.dli_fname.map { String(cString: $0).replacingOccurrences(of: "\\", with: "/") }
                let selector = NSStringFromSelector(method_getName(method))
                let className = String(cString: class_getName(cls))
                let ownerPath = owner?.image.path.replacingOccurrences(of: "\\", with: "/")
                let ownerExpected = ownerPath.map { expectedOwnedImages.contains($0) } ?? false
                let ownerTrust = owner.map { systemImageTrust($0.image.path, header: $0.image.header).result }
                // The runtime owner is authoritative for the IMP address. A method belonging to an OBDeep class but
                // executing from an unlisted bundle dylib, a foreign image, or an anonymous range is a strong hook.
                if owner == nil || !ownerExpected || ownerTrust == .foreign {
                    return className + ":" + selector + " -> " + (ownerPath ?? dladdrPath ?? "anonymous-imp")
                }
                if let dladdrPath, let ownerPath, dladdrPath != ownerPath {
                    return className + ":" + selector + " -> provenance-mismatch:" + dladdrPath
                }
                if !resolved && ownerPath == nil {
                    return className + ":" + selector + " -> anonymous-imp"
                }
                // A system path with unavailable backing provenance is not automatically foreign. The image-list and
                // write-gate checks still fail closed for a physical write, while full scan reports it as weak.
                // These are the actual ObjC runtime methods exported by the app's NSObject subclasses. We baseline
                // every owned method instead of guessing selectors from substrings that may not exist in this build.
                let key = className + ":" + selector
                let current = UInt(bitPattern: imp)
                imageLock.lock()
                let previous = impBaseline[key]
                if previous == nil { impBaseline[key] = current }
                imageLock.unlock()
                if let previous, previous != current {
                    return key + ":baseline-changed:" + (ownerPath ?? dladdrPath ?? "anonymous-imp")
                }
            }
        }
        #endif
        return nil
    }

    private static func reboundSymbol() -> String? {
        #if canImport(Darwin)
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        let snapshot = imageSnapshot()
        for symbol in ["stat", "lstat", "sysctl", "getenv", "connect", "dlsym"] {
            guard let address = dlsym(handle, symbol) else { continue }
            var info = Dl_info()
            guard dladdr(address, &info) != 0, let raw = info.dli_fname else { return symbol + ":anonymous" }
            let path = String(cString: raw).replacingOccurrences(of: "\\", with: "/")
            let header = snapshot.publicImages.first(where: { $0.path.replacingOccurrences(of: "\\", with: "/") == path })?.header
            guard let header else {
                // A system symbol whose image cannot be mapped is verification-unknown, not confirmed rebinding.
                if !trustedImagePath(path) { return symbol + " -> " + path }
                continue
            }
            let trust = systemImageTrust(path, header: header)
            if trust.result == .foreign {
                return symbol + " -> " + path
            }
        }
        #endif
        return nil
    }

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

    /// A shipped app is launched by and reparented to launchd (pid 1). A different parent means the process was
    /// spawned under a debugger/injector (debugserver, a Frida launcher).
    private static func reparented() -> Bool {
        #if canImport(Darwin)
        return getppid() != 1
        #else
        return false
        #endif
    }

    /// Returns an observed DYLD override. All values are kept as a weak client signal; the write gate blocks the
    /// physical operation, but a variable alone does not become a permanent server ban.
    private static func injectedEnvironmentKey() -> String? {
        #if canImport(Darwin)
        let keys: [[UInt8]] = [
            envInsert,
            [30,3,22,30,5,28,21,8,25,31,5,28,22,27,14,5,20,27,23,31,9,10,27,25,31],
            [30,3,22,30,5,19,23,27,29,31,5,9,15,28,28,19,2],
            [30,3,22,30,5,27,23,28,19,5,28,27,17,31,5,18,27,9,18,31,9],
            [30,3,22,30,5,9,18,27,8,31,30,5,8,31,29,19,21,20],
            [30,3,22,30,5,12,31,8,9,19,21,20,31,30,5,22,19,24,8,27,8,3,5,10,27,14,18],
        ]
        for bytes in keys {
            let key = dx(bytes)
            if getenv(key) != nil { return key }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Inline hook detection: a freshly-linked libc entry never begins with an unconditional branch or a
    /// load-register-then-branch trampoline — the two classic patterns a function-level hook writes over the prologue.
    private static func inlineHooked() -> Bool {
        #if canImport(Darwin) && arch(arm64)
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        for symbol in ["ptrace", "open", "stat"] {
            guard let address = dlsym(rtldDefault, symbol) else { continue }
            let first = address.assumingMemoryBound(to: UInt32.self).pointee
            if (first & 0xFC00_0000) == 0x1400_0000 { return true }      // B imm26
            if (first & 0xFF00_001F) == 0x5800_0010 { return true }      // LDR x16, #imm (trampoline lead-in)
        }
        #endif
        return false
    }

    /// A rootless jailbreak turns stock system directories into symlinks (into /var/jb). A symlink where iOS ships a
    /// real directory is a strong jailbreak signal; lstat does not follow the link.
    private static func symlinkedSystemPath() -> Bool {
        #if canImport(Darwin)
        var st = stat()
        for bytes in symlinkTargets {
            let path = dx(bytes)
            if !path.isEmpty && lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK { return true }
        }
        #endif
        return false
    }

    /// A cracked App Store binary has had its encryption stripped (cryptid 0). Development and ad-hoc builds ship a
    /// provisioning profile and are legitimately unencrypted, so they are skipped; only a no-profile (App Store) build
    /// with a cleared cryptid is treated as tampered.
    private static func cryptStripped() -> Bool {
        #if canImport(MachO)
        let profile = (Bundle.main.bundlePath as NSString).appendingPathComponent(dx(provName))
        var st = stat()
        if stat(profile, &st) == 0 { return false }
        guard let header = _dyld_get_image_header(0) else { return false }
        let base = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
        var cursor = UnsafeRawPointer(base).advanced(by: MemoryLayout<mach_header_64>.size)
        let lcEncryptionInfo64: UInt32 = 0x2C
        for _ in 0..<base.pointee.ncmds {
            let command = cursor.assumingMemoryBound(to: load_command.self).pointee
            if command.cmd == lcEncryptionInfo64 {
                return cursor.assumingMemoryBound(to: encryption_info_command_64.self).pointee.cryptid == 0
            }
            cursor = cursor.advanced(by: Int(command.cmdsize))
        }
        #endif
        return false
    }

    // MARK: forensic snapshot

    /// Stable, non-personal installation identifier used by the optional-auth integrity endpoint.
    static func installID() -> String {
        if let existing: String = SecureStore.read("integrity.install_id"), UUID(uuidString: existing) != nil {
            return existing.lowercased()
        }
        let value = UUID().uuidString.lowercased()
        try? SecureStore.write(value, key: "integrity.install_id")
        return value
    }

    /// A compact "key=value·…" snapshot of everything the device can report at the moment a threat fires, for the
    /// security event. `UIDevice.model`/`.name` only ever say "iPhone" (iOS 16+ withholds the real name without a
    /// special entitlement), so the real hardware model comes from sysctl. The server records the public IP it sees;
    /// this adds the on-device local IP (useful against a VPN/proxy), hardware model, OS, locale, battery and memory.
    static func deviceReport() -> String {
        var fields: [String] = []
        let model = sysctlString("hw.machine")
        if !model.isEmpty { fields.append("m=" + model) }
        #if canImport(UIKit)
        fields.append("os=" + UIDevice.current.systemVersion)
        if let idfv = UIDevice.current.identifierForVendor?.uuidString { fields.append("idfv=" + idfv) }
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        if device.batteryLevel >= 0 { fields.append("bat=" + String(Int(device.batteryLevel * 100)) + "%") }
        #endif
        let ip = localIP()
        if !ip.isEmpty { fields.append("ip=" + ip) }
        fields.append("loc=" + Locale.current.identifier)
        // Disk space and system uptime are deliberately not reported: both are fingerprinting signals Apple lists as
        // required-reason APIs, and neither helps judge a tampering event.
        fields.append("ram=" + String(ProcessInfo.processInfo.physicalMemory / 1_000_000_000) + "G")
        return fields.joined(separator: "·")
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

    /// The device's own IPv4 address, Wi-Fi (en0) preferred over cellular (pdp_ip0). The server still logs the public
    /// IP it receives; this surfaces the local one, which differs under a VPN/proxy or carrier NAT.
    private static func localIP() -> String {
        #if canImport(Darwin)
        var cellular = ""
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return "" }
        defer { freeifaddrs(ifaddr) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(pointer.pointee.ifa_flags)
            guard let addr = pointer.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING) else { continue }
            let name = String(cString: pointer.pointee.ifa_name)
            guard name == "en0" || name == "pdp_ip0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if name == "en0" { return ip }
            if cellular.isEmpty { cellular = ip }
        }
        return cellular
        #else
        return ""
        #endif
    }
}

#if canImport(MachO)
private func obdeepImageAdded(_ header: UnsafePointer<mach_header>?, _ slide: Int) {
    IntegrityGuard.recordAddedImage(header)
}
#endif

#if DEBUG
/// Debug-only, read-only evidence model for diagnosing a region that the production detector classified as
/// anonymous executable memory. These types are compiled out of Release/App Store builds together with the panel.
extension IntegrityGuard {
    struct DebugDLAddr: Sendable {
        let address: UInt64
        let resolved: Bool
        let file: String
        let base: String
        let symbol: String
        let symbolAddress: String
    }

    struct DebugImage: Identifiable, Sendable {
        let id: UInt64
        let path: String
        let header: UInt64
        let slide: Int64
        let rangeStart: UInt64?
        let rangeEnd: UInt64?
        let expected: Bool
        let manifestMatch: Bool
        let identityMatch: Bool
        let impOwnerCount: Int
        let trust: String
        let backingPath: String
        let reason: String

        var range: String {
            guard let rangeStart, let rangeEnd else { return "unavailable" }
            return "0x\(String(rangeStart, radix: 16))-0x\(String(rangeEnd, radix: 16))"
        }

        var manifestSummary: String {
            let expectedText = expected ? "yes" : "no"
            let manifestText = manifestMatch ? "yes" : "no"
            let identityText = identityMatch ? "yes" : "no"
            return "EXPECTED=" + expectedText + " MANIFEST_MATCH=" + manifestText +
                " IDENTITY_MATCH=" + identityText + " IMP_OWNER_COUNT=" + String(impOwnerCount)
        }
    }

    struct DebugRegion: Identifiable, Sendable {
        let id: UInt64
        let start: UInt64
        let end: UInt64
        let size: UInt64
        let protection: Int32
        let maxProtection: Int32
        let protectionText: String
        let maxProtectionText: String
        let readable: Bool
        let writable: Bool
        let executable: Bool
        let userTag: Int32
        let shareMode: Int32
        let inheritance: Int32
        let depth: UInt32
        let isSubmap: Bool
        let backingPath: String
        let dyldImage: String
        let dyldHeader: String
        let dyldRange: String
        let trust: String
        let reason: String
        let dladdr: [DebugDLAddr]

        var isSuspicious: Bool {
            // Unresolved r-x pages are common in Apple's shared cache. The panel must not label them suspicious merely
            // because proc_regionfilename returned no path; only W+X or confirmed foreign evidence is suspicious.
            executable && (writable || trust == "foreign")
        }

        var addressText: String { "0x\(String(start, radix: 16))" }
        var sizeText: String { "0x\(String(size, radix: 16))" }
    }

    struct DebugSigning: Sendable {
        let profilePresent: Bool
        let applicationIdentifier: String
        let teamIdentifier: String
        let getTaskAllow: String
        let debuggerEntitlement: String

        var lines: [String] {
            [
                "embedded.mobileprovision: \(profilePresent ? "present" : "absent")",
                "application-identifier: \(applicationIdentifier)",
                "team-identifier: \(teamIdentifier)",
                "get-task-allow: \(getTaskAllow)",
                "debugger entitlement: \(debuggerEntitlement)",
                "install method: not exposed by the app; provisioning data above is the only observed evidence",
            ]
        }
    }

    struct DebugSnapshot: Sendable {
        let createdAt: Date
        let deviceModel: String
        let operatingSystem: String
        let appVersion: String
        let build: String
        let signing: DebugSigning
        let regions: [DebugRegion]
        let images: [DebugImage]
        let detectorReasons: [String]

        var suspiciousRegions: [DebugRegion] { regions.filter(\.isSuspicious) }

        var fullDiagnostic: String {
            var lines: [String] = [
                "OBDeep Integrity Debug Diagnostic",
                "created_at=\(ISO8601DateFormatter().string(from: createdAt))",
                "device_model=\(deviceModel)",
                "ios=\(operatingSystem)",
                "app_version=\(appVersion)",
                "build=\(build)",
                "",
                "[signing/provisioning]",
            ]
            lines.append(contentsOf: signing.lines)
            lines.append("")
            lines.append("[detector reasons]")
            lines.append(contentsOf: detectorReasons.isEmpty ? ["none"] : detectorReasons)
            lines.append("")
            lines.append("[executable regions]")
            lines.append("ADDRESS | SIZE | R/W/X | PATH | DYLD IMAGE | TRUST | REASON")
            for region in regions {
                lines.append("\(region.addressText) | \(region.sizeText) | \(region.protectionText) | \(region.backingPath) | \(region.dyldImage) | \(region.trust) | \(region.reason)")
                lines.append(contentsOf: regionDetails(region))
            }
            lines.append("")
            lines.append("[dyld images]")
            for image in images {
                lines.append("path=\(image.path) header=0x\(String(image.header, radix: 16)) slide=\(image.slide) range=\(image.range) \(image.manifestSummary) TRUST=\(image.trust) reason=\(image.reason) backing=\(image.backingPath)")
            }
            return lines.joined(separator: "\n")
        }

        private func regionDetails(_ region: DebugRegion) -> [String] {
            var result = [
                "  range=0x\(String(region.start, radix: 16))-0x\(String(region.end, radix: 16)) size=\(region.size)",
                "  protection=\(region.protection) (\(region.protectionText)) max_protection=\(region.maxProtection) (\(region.maxProtectionText))",
                "  readable=\(region.readable) writable=\(region.writable) executable=\(region.executable)",
                "  user_tag=\(region.userTag) share_mode=\(region.shareMode) inheritance=\(region.inheritance) depth=\(region.depth) submap=\(region.isSubmap)",
                "  dyld_header=\(region.dyldHeader) dyld_range=\(region.dyldRange) backing=\(region.backingPath)",
            ]
            for item in region.dladdr {
                result.append("  dladdr address=0x\(String(item.address, radix: 16)) resolved=\(item.resolved) dli_fname=\(item.file) dli_fbase=\(item.base) dli_sname=\(item.symbol) dli_saddr=\(item.symbolAddress)")
            }
            return result
        }
    }

    /// Captures only diagnostic data. It never changes a Threat, allowlist, write-gate decision or report.
    static func debugSnapshot() -> DebugSnapshot {
        let images = debugImages()
        let regions = debugExecutableRegions(images: images)
        // Do not call scan() here: opening a diagnostic screen must not initialize a baseline, report an event, or
        // alter any production decision. Reconstruct only the already-visible region predicates for explanation.
        var detectorReasons = regions.filter(\.isSuspicious).map { "\($0.addressText): \($0.reason)" }
        if detectorReasons.isEmpty { detectorReasons = ["detector not rerun; this panel is read-only"] }
        return DebugSnapshot(
            createdAt: Date(),
            deviceModel: sysctlString("hw.machine").isEmpty ? "unavailable" : sysctlString("hw.machine"),
            operatingSystem: operatingSystemVersion(),
            appVersion: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unavailable",
            build: (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "unavailable",
            signing: debugSigning(),
            regions: regions,
            images: images,
            detectorReasons: detectorReasons
        )
    }

    private static func operatingSystemVersion() -> String {
        #if canImport(UIKit)
        return UIDevice.current.systemVersion
        #else
        return ProcessInfo.processInfo.operatingSystemVersionString
        #endif
    }

    private static func debugSigning() -> DebugSigning {
        let profilePath = (Bundle.main.bundlePath as NSString).appendingPathComponent("embedded.mobileprovision")
        return DebugSigning(
            profilePresent: FileManager.default.fileExists(atPath: profilePath),
            applicationIdentifier: debugEntitlement("application-identifier"),
            teamIdentifier: debugEntitlement("com.apple.developer.team-identifier"),
            getTaskAllow: debugEntitlement("get-task-allow"),
            debuggerEntitlement: debugEntitlement("com.apple.security.get-task-allow")
        )
    }

    private static func debugEntitlement(_ name: String) -> String {
        // The iOS app target does not expose SecTask entitlement APIs through the
        // supported SDK surface. Keep this explicitly unavailable instead of
        // using a private API or changing production behavior.
        _ = name
        return "unavailable (iOS SDK)"
    }

    private static func debugImages() -> [DebugImage] {
        #if canImport(MachO)
        var result: [DebugImage] = []
        let loadedImages = publicImages()
        let impOwnerCounts = debugIMPOwnerCounts(images: loadedImages)
        for loaded in loadedImages.sorted(by: { $0.path < $1.path }) {
            var slide: Int64 = 0
            var range: (UInt64, UInt64)?
            for index in 0..<_dyld_image_count() {
                guard let header = _dyld_get_image_header(index), UInt(bitPattern: header) == loaded.header else { continue }
                slide = Int64(_dyld_get_image_vmaddr_slide(index))
                range = debugImageRange(header: header, slide: slide)
                break
            }
            let provenance = systemImageTrust(loaded.path, header: loaded.header)
            let assessment = expectedImageAssessment(path: loaded.path, header: loaded.header)
            result.append(DebugImage(
                id: UInt64(loaded.header),
                path: loaded.path,
                header: UInt64(loaded.header),
                slide: slide,
                rangeStart: range?.0,
                rangeEnd: range?.1,
                expected: assessment?.expected ?? false,
                manifestMatch: assessment?.manifestMatch ?? false,
                identityMatch: assessment?.identityMatch ?? false,
                impOwnerCount: impOwnerCounts[loaded.path] ?? 0,
                trust: debugTrust(provenance.result),
                backingPath: provenance.backingPath.isEmpty ? "unavailable" : provenance.backingPath,
                reason: assessment?.reason ?? (trustedSystemPath(loaded.path) ? "Apple system root; kernel provenance checked" : "foreign provenance")
            ))
        }
        return result
        #else
        return []
        #endif
    }

    private static func debugIMPOwnerCounts(images: Set<LoadedImage>) -> [String: Int] {
        #if canImport(ObjectiveC.runtime) && canImport(Darwin)
        var counts: [String: Int] = [:]
        let ranges = loadedImageRanges(images)
        var classCount: UInt32 = 0
        guard let classes = objc_copyClassList(&classCount) else { return counts }
        defer { free(UnsafeMutableRawPointer(classes)) }
        for index in 0..<Int(classCount) {
            let cls = classes[index]
            var methodCount: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &methodCount) else { continue }
            defer { free(UnsafeMutableRawPointer(methods)) }
            for methodIndex in 0..<Int(methodCount) {
                let imp = method_getImplementation(methods[methodIndex])
                let address = UInt64(UInt(bitPattern: imp))
                if let owner = imageRangeOwner(address: address, ranges: ranges) {
                    counts[owner.image.path, default: 0] += 1
                }
            }
        }
        return counts
        #else
        _ = images
        return [:]
        #endif
    }

    private static func debugImageRange(header: UnsafePointer<mach_header>, slide: Int64) -> (UInt64, UInt64)? {
        #if canImport(MachO)
        let raw = UnsafeRawPointer(header)
        guard raw.load(as: UInt32.self) == MH_MAGIC_64 else { return nil }
        let header64 = raw.assumingMemoryBound(to: mach_header_64.self).pointee
        let commandsStart = MemoryLayout<mach_header_64>.stride
        let commandsEnd = commandsStart + Int(header64.sizeofcmds)
        guard commandsEnd >= commandsStart, commandsEnd < 16 * 1024 * 1024 else { return nil }
        var offset = commandsStart
        var lower: UInt64?
        var upper: UInt64?
        let commandCount = min(Int(header64.ncmds), 4096)
        for _ in 0..<commandCount {
            guard offset + MemoryLayout<load_command>.stride <= commandsEnd else { break }
            let command = raw.advanced(by: offset).assumingMemoryBound(to: load_command.self).pointee
            let commandSize = Int(command.cmdsize)
            guard commandSize >= MemoryLayout<load_command>.stride, offset + commandSize <= commandsEnd else { break }
            if command.cmd == UInt32(LC_SEGMENT_64), commandSize >= MemoryLayout<segment_command_64>.stride {
                let segment = raw.advanced(by: offset).assumingMemoryBound(to: segment_command_64.self).pointee
                let signedStart = Int64(bitPattern: segment.vmaddr) + slide
                let signedEnd = signedStart + Int64(segment.vmsize)
                if signedStart >= 0, signedEnd >= signedStart {
                    lower = min(lower ?? UInt64.max, UInt64(signedStart))
                    upper = max(upper ?? 0, UInt64(signedEnd))
                }
            }
            offset += commandSize
        }
        guard let lower, let upper, upper > lower else { return nil }
        return (lower, upper)
        #else
        return nil
        #endif
    }

    private static func debugExecutableRegions(images: [DebugImage]) -> [DebugRegion] {
        #if canImport(Darwin)
        var regions: [DebugRegion] = []
        var address: UInt64 = 0
        var depth: UInt32 = 0
        var iterations = 0
        // A corrupted/unsupported VM query must not spin forever or build an unbounded SwiftUI model.
        while iterations < 8_192 {
            iterations += 1
            var size: UInt64 = 0
            var current: Int32 = 0
            var maximum: Int32 = 0
            var inheritance: Int32 = 0
            var behavior: Int32 = 0
            var userTag: Int32 = 0
            var shareMode: Int32 = 0
            var isSubmap: Int32 = 0
            let result = obdeep_vm_region_recurse_metadata(&address, &size, &depth, &current, &maximum,
                                                           &inheritance, &behavior, &userTag, &shareMode, &isSubmap)
            guard result == 0, size > 0 else { break }
            if isSubmap != 0 {
                depth += 1
                continue
            }
            let end = address.addingReportingOverflow(size)
            guard !end.overflow else { break }
            if current & 4 != 0 {
                let path = debugBackingPath(address)
                let matched = images.first { image in
                    guard let start = image.rangeStart, let imageEnd = image.rangeEnd else { return false }
                    return address < imageEnd && end.partialValue > start
                }
                let provenance: (trust: String, backing: String) = {
                    guard let matched else {
                        return (path == "anonymous/unresolved" ? "unknown" : "unknown", path)
                    }
                    let header = UInt(matched.header)
                    let value = systemImageTrust(matched.path, header: header)
                    return (debugTrust(value.result), value.backingPath.isEmpty ? path : value.backingPath)
                }()
                let matchedName = matched?.path ?? "none"
                let reason: String
                if current & 2 != 0 {
                    reason = "executable=true + writable=true (W+X)"
                } else if path == "anonymous/unresolved" {
                    reason = matched == nil
                        ? "executable=true + proc_regionfilename failed + no dyld image association (provenance unknown)"
                        : "executable=true + proc_regionfilename failed; dyld image association=\(provenance.trust)"
                } else if provenance.trust == "foreign" {
                    reason = "executable=true + confirmed foreign image/backing provenance"
                } else {
                    reason = "executable=true + file-backed path"
                }
                // dladdr is only needed for a suspicious/unresolved row. Avoid calling it for every normal shared
                // cache page while the panel is opening; this also keeps the diagnostic path away from arbitrary
                // pointer probes on thousands of ordinary executable mappings.
                let samples: [DebugDLAddr] = (current & 2 != 0 || provenance.trust == "foreign" || matched == nil)
                    ? debugDLAddrSamples(start: address, size: size)
                    : []
                regions.append(DebugRegion(
                    id: address,
                    start: address,
                    end: end.partialValue,
                    size: size,
                    protection: current,
                    maxProtection: maximum,
                    protectionText: debugProtection(current),
                    maxProtectionText: debugProtection(maximum),
                    readable: current & 1 != 0,
                    writable: current & 2 != 0,
                    executable: current & 4 != 0,
                    userTag: userTag,
                    shareMode: shareMode,
                    inheritance: inheritance,
                    depth: depth,
                    isSubmap: false,
                    backingPath: provenance.backing.isEmpty ? path : provenance.backing,
                    dyldImage: matchedName,
                    dyldHeader: matched.map { "0x\(String($0.header, radix: 16))" } ?? "unavailable",
                    dyldRange: matched?.range ?? "unavailable",
                    trust: provenance.trust,
                    reason: reason,
                    dladdr: samples
                ))
            }
            address = end.partialValue
        }
        return regions
        #else
        return []
        #endif
    }

    private static func debugBackingPath(_ address: UInt64) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = buffer.withUnsafeMutableBufferPointer { pointer in
            obdeep_proc_regionfilename(getpid(), address, pointer.baseAddress, UInt32(pointer.count))
        }
        guard length > 0, let first = buffer.first, first != 0 else { return "anonymous/unresolved" }
        return String(cString: buffer)
    }

    private static func debugDLAddrSamples(start: UInt64, size: UInt64) -> [DebugDLAddr] {
        var addresses = [start]
        if size > 1 {
            let offset = min(size - 1, 0x1000)
            let sample = start.addingReportingOverflow(offset)
            if !sample.overflow { addresses.append(sample.partialValue) }
        }
        if size > 0x2000 {
            let sample = start.addingReportingOverflow(min(size - 1, size / 2))
            if !sample.overflow { addresses.append(sample.partialValue) }
        }
        return Array(Set(addresses)).sorted().map { debugDLAddr($0) }
    }

    private static func debugDLAddr(_ address: UInt64) -> DebugDLAddr {
        guard let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else {
            return DebugDLAddr(address: address, resolved: false, file: "unavailable", base: "unavailable", symbol: "unavailable", symbolAddress: "unavailable")
        }
        var info = Dl_info()
        guard dladdr(pointer, &info) != 0 else {
            return DebugDLAddr(address: address, resolved: false, file: "unresolved", base: "unresolved", symbol: "unresolved", symbolAddress: "unresolved")
        }
        let file = info.dli_fname.map { String(cString: $0) } ?? "unavailable"
        let base = info.dli_fbase.map { "0x\(String(UInt(bitPattern: $0), radix: 16))" } ?? "unavailable"
        let symbol = info.dli_sname.map { String(cString: $0) } ?? "unavailable"
        let symbolAddress = info.dli_saddr.map { "0x\(String(UInt(bitPattern: $0), radix: 16))" } ?? "unavailable"
        return DebugDLAddr(address: address, resolved: true, file: file, base: base, symbol: symbol, symbolAddress: symbolAddress)
    }

    private static func debugProtection(_ value: Int32) -> String {
        (value & 1 != 0 ? "r" : "-") + (value & 2 != 0 ? "w" : "-") + (value & 4 != 0 ? "x" : "-")
    }

    private static func debugTrust(_ value: ImageTrust) -> String {
        switch value {
        case .trusted: return "trusted"
        case .foreign: return "foreign"
        case .unknown: return "unknown"
        }
    }
}
#endif
