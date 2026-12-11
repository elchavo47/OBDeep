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

    /// Scans once and returns the first threat found, or nil when the environment looks clean. Returns nil on the
    /// simulator so development builds are never flagged.
    static func scan() -> (threat: Threat, detail: String)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        armAntiDebug()
        if isTraced() { return (.debugger, "traced") }
        if reparented() { return (.debugger, "ppid") }
        if injectedEnv() { return (.hook, "env") }
        if let image = foreignImage() { return image }
        if let executable = executableMemoryThreat() { return executable }
        if let text = textFingerprintThreat() { return text }
        if let hook = objcImpHook() { return (.objcImpHook, hook) }
        if let symbol = reboundSymbol() { return (.symbolRebind, symbol) }
        if inlineHooked() { return (.inlinePatch, "critical-symbol-prologue") }
        if controlPortOpen() { return (.frida, "ipc") }
        if let path = compromiseArtefact() { return (.jailbreak, path) }
        if symlinkedSystemPath() { return (.jailbreak, "symlink") }
        if sandboxEscaped() { return (.jailbreak, "sandbox") }
        if cryptStripped() { return (.tamper, "crypt") }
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
    private static func armAntiDebug() {
        disable_attach()
    }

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

    /// Registers before the first comparison. dyld invokes this callback for images that were already loaded,
    /// then for every later dlopen/add-image event. The callback set is deliberately independent from the public
    /// enumeration used below, so a hook that filters `_dyld_get_image_name` cannot hide both views.
    private static func installImageWatcher() {
        imageLock.lock()
        if imageWatcherInstalled { imageLock.unlock(); return }
        imageWatcherInstalled = true
        imageLock.unlock()
        #if canImport(MachO)
        _dyld_register_func_for_add_image(obdeepImageAdded)
        #endif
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

    /// Trust only the app itself and exact Apple OS roots. iOS 27 places a small set of Apple system
    /// dylibs in the OS Cryptex, including libobjc-trampolines.dylib. We intentionally allow only the two
    /// Cryptex system roots below; the broader /private/preboot or /private/preboot/Cryptexes trees remain foreign.
    /// Path policy only: production scans also call systemImageTrust(), which compares this dyld path with the
    /// kernel-reported backing file. The exact roots intentionally do not include all of /private/preboot.
    static func trustedImagePath(_ path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let bundle = Bundle.main.bundlePath.replacingOccurrences(of: "\\", with: "/")
        if normalized == (Bundle.main.executablePath ?? "") || normalized.hasPrefix(bundle + "/") { return true }
        let trustedSystemRoots = [
            "/System/Library/",
            "/usr/lib/",
            "/private/preboot/Cryptexes/OS/System/Library/",
            "/private/preboot/Cryptexes/OS/usr/lib/",
        ]
        return trustedSystemRoots.contains { normalized.hasPrefix($0) }
    }

    private static func systemImageTrust(_ path: String, header: UInt) -> Provenance {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let bundle = Bundle.main.bundlePath.replacingOccurrences(of: "\\", with: "/")
        if normalized == (Bundle.main.executablePath ?? "") || normalized.hasPrefix(bundle + "/") {
            return Provenance(result: .trusted, backingPath: normalized)
        }
        guard trustedImagePath(normalized) else { return Provenance(result: .foreign, backingPath: "") }
        let cacheKey = normalized + "#" + String(header)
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

    /// Strong signal: an image outside the app bundle and Apple system locations, or disagreement between the
    /// dyld public enumeration and the add-image callback registry.
    private static func foreignImage() -> (threat: Threat, detail: String)? {
        installImageWatcher()
        let api = publicImages()
        imageLock.lock(); let callback = callbackImages; imageLock.unlock()
        let apiKeys = Set(api.map { $0.path + "#" + String($0.header) })
        let callbackKeys = Set(callback.map { $0.path + "#" + String($0.header) })
        if apiKeys != callbackKeys {
            let missing = callback.first { !apiKeys.contains($0.path + "#" + String($0.header)) }
            return (.foreignImage, "source-disagreement:" + (missing?.path ?? "dyld-image-list"))
        }
        guard let kernelHeaders = kernelImageHeaders() else {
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

    /// Independent minimal gate used at the physical write call-site as well as by scan(). It intentionally does
    /// not call scan(), so replacing scan() with a stub does not remove this last foreign-image check.
    static func independentWriteGate() -> (threat: Threat, detail: String)? {
        #if targetEnvironment(simulator)
        return nil
        #else
        installImageWatcher()
        let images = publicImages()
        for image in images {
            let trust = systemImageTrust(image.path, header: image.header)
            if trust.result == .foreign { return (.foreignImage, "dyld_path=\(image.path)·vm_backing_path=\(trust.backingPath.isEmpty ? "unavailable" : trust.backingPath)·provenance=foreign") }
        }
        return executableMemoryThreat()
        #endif
    }

    /// W^X and anonymous executable memory are hard signals. The app does not use JavaScriptCore/WebKit JIT, so there
    /// is no anonymous-executable allowlist here. File-backed executable regions are accepted and still pass through
    /// the image provenance checks above.
    private static func executableMemoryThreat() -> (threat: Threat, detail: String)? {
        #if canImport(Darwin)
        if let text = mainTextPermissionThreat() { return text }
        var address: UInt64 = 0
        var depth: UInt32 = 0
        var visited = false
        while true {
            var size: UInt64 = 0
            var protection: UInt32 = 0
            var isSubmap: Int32 = 0
            let result = obdeep_vm_region_recurse(&address, &size, &depth, &protection, &isSubmap)
            guard result == 0, size > 0 else { break }
            visited = true
            if isSubmap != 0 {
                depth += 1
                continue
            }
            if (protection & 4) != 0 {
                if (protection & 2) != 0 {
                    return (.wxViolation, String(format: "0x%llx+0x%llx", address, size))
                }
                var filename = [CChar](repeating: 0, count: Int(PATH_MAX))
                let length = filename.withUnsafeMutableBufferPointer { buffer in
                    obdeep_proc_regionfilename(getpid(), address, buffer.baseAddress, UInt32(buffer.count))
                }
                if length <= 0 {
                    return (.anonymousExecMemory, String(format: "0x%llx+0x%llx", address, size))
                }
            }
            address += size
        }
        if !visited { return (.tamper, "vm-map-unavailable") }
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
        let main = Bundle.main.executablePath ?? ""
        for index in 0..<Int(count) {
            let cls = classes[index]
            guard let classImage = class_getImageName(cls), String(cString: classImage) == main else { continue }
            var methodCount: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &methodCount) else { continue }
            defer { free(methods) }
            for methodIndex in 0..<Int(methodCount) {
                let method = methods[methodIndex]
                let imp = method_getImplementation(method)
                var info = Dl_info()
                guard dladdr(UnsafeRawPointer(imp), &info) != 0, let actual = info.dli_fname else {
                    return String(cString: class_getName(cls)) + ":anonymous-imp"
                }
                let actualPath = String(cString: actual)
                let actualHeader = publicImages().first(where: { $0.path == actualPath })?.header
                let actualTrust = actualHeader.map { systemImageTrust(actualPath, header: $0).result }
                if actualTrust == .foreign || (actualTrust == nil && !trustedImagePath(actualPath)) {
                    let selector = NSStringFromSelector(method_getName(method))
                    return String(cString: class_getName(cls)) + ":" + selector + " -> " + actualPath
                }
                let selector = NSStringFromSelector(method_getName(method))
                let className = String(cString: class_getName(cls))
                let critical = selector.localizedCaseInsensitiveContains("prepare")
                    || selector.localizedCaseInsensitiveContains("coding")
                    || selector.localizedCaseInsensitiveContains("restore")
                    || selector.localizedCaseInsensitiveContains("verify")
                    || className.localizedCaseInsensitiveContains("secure")
                    || className.localizedCaseInsensitiveContains("coding")
                if critical {
                    let key = className + ":" + selector
                    let current = UInt(bitPattern: imp)
                    imageLock.lock()
                    let previous = impBaseline[key]
                    if previous == nil { impBaseline[key] = current }
                    imageLock.unlock()
                    if let previous, previous != current {
                        return key + ":baseline-changed"
                    }
                }
            }
        }
        #endif
        return nil
    }

    private static func reboundSymbol() -> String? {
        #if canImport(Darwin)
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        for symbol in ["open", "stat", "ptrace", "sysctl", "dlopen", "dlsym"] {
            guard let address = dlsym(handle, symbol) else { continue }
            var info = Dl_info()
            guard dladdr(address, &info) != 0, let raw = info.dli_fname else { return symbol + ":anonymous" }
            let path = String(cString: raw)
            if !path.hasPrefix("/System/Library/") && !path.hasPrefix("/usr/lib/") {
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

    /// A dylib forced in through DYLD_INSERT_LIBRARIES — the usual way a tweak loads itself into the process.
    private static func injectedEnv() -> Bool {
        #if canImport(Darwin)
        return getenv(dx(envInsert)) != nil
        #else
        return false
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
