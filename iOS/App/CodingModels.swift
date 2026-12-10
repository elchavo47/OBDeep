import Foundation

struct ServiceStatus: Decodable, Equatable {
    let service: String
    let coding: String
    let maintenance: Bool?
    let message: String?
    let registration: Bool?
    let support: String?
    let minAppVersion: String?
    enum CodingKeys: String, CodingKey {
        case service, coding, maintenance, message, registration, support
        case minAppVersion = "min_app_version"
    }
}

struct CodingCategory: Decodable, Hashable {
    let icon: String?
    let label: String
}

struct CodingModule: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let address: String?
    let response: String?
    let features: Int
    let categories: [String: CodingCategory]
    /// False for airbag / steering assist, for brakes / ABS / ESP unless the panel opened them, and for admin-locked modules.
    let writable: Bool
    /// VAG login code offered before a write (panel value or the known default); nil when the make has no login.
    let login: String?

    /// Minimal module for a central restore (Settings backups), where only addressing and login matter, not the
    /// catalogue of features/categories.
    init(id: Int, name: String, address: String?, response: String?, login: String?) {
        self.id = id; self.name = name; self.address = address; self.response = response
        self.features = 0; self.categories = [:]; self.writable = true; self.login = login
    }

    enum CodingKeys: String, CodingKey { case id, name, address, response, features, categories, writable, login }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        response = try c.decodeIfPresent(String.self, forKey: .response)
        features = try c.decode(Int.self, forKey: .features)
        categories = (try? c.decode([String: CodingCategory].self, forKey: .categories)) ?? [:]
        writable = (try? c.decodeIfPresent(Bool.self, forKey: .writable)) ?? false // fail closed: no flag, no writes
        login = try? c.decodeIfPresent(String.self, forKey: .login)
    }

    /// Memberwise init so a module carrying CAN addresses + login (which now arrive only from module(), on open)
    /// can be built from a fetched page before the write sheet is shown.
    init(id: Int, name: String, address: String?, response: String?, features: Int, categories: [String: CodingCategory], writable: Bool, login: String?) {
        self.id = id; self.name = name; self.address = address; self.response = response
        self.features = features; self.categories = categories; self.writable = writable; self.login = login
    }
}

struct CodingOption: Decodable, Hashable {
    let value: String
    let label: String?
}

/// One data block of a multi-block feature: the DID to write and the command to read it back (e.g. "22 05 52").
struct CodingWriteBlock: Decodable, Hashable {
    let did: String
    let read: String
}

/// Server-signed execution recipe for one ECU/DID family.  UDS defines the wire services, but the active
/// diagnostic session, SecurityAccess level, seed/key algorithm and prerequisite routines are OEM/ECU specific.
/// Every field is optional/defaulted so older servers continue to use the legacy VAG-compatible path unchanged.
struct CodingWriteProfile: Decodable, Hashable {
    enum Transport: String, Decodable, Hashable {
        case automatic
        case manualISOtp = "manual_isotp"
        case nativeELM = "native_elm"
        case stpx
    }

    struct Security: Decodable, Hashable {
        /// `none` or `vag_additive`. More algorithms can be added without changing the transport engine.
        let algorithm: String
        /// Odd requestSeed sub-function (1, 3, 5...). sendKey is level + 1.
        let level: UInt8?
        /// Optional per-profile code. When absent, the module/login field entered by the user is used.
        let code: UInt32?

        private enum CodingKeys: String, CodingKey { case algorithm, level, code }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            algorithm = (try? c.decode(String.self, forKey: .algorithm)) ?? "none"
            if let value = try? c.decode(UInt8.self, forKey: .level) { level = value }
            else if let text = try? c.decode(String.self, forKey: .level) {
                level = UInt8(text.replacingOccurrences(of: "0x", with: ""), radix: 16) ?? UInt8(text)
            } else { level = nil }
            if let value = try? c.decode(UInt32.self, forKey: .code) { code = value }
            else if let text = try? c.decode(String.self, forKey: .code) { code = UInt32(text) }
            else { code = nil }
        }
    }

    struct Step: Decodable, Hashable {
        let command: String
        /// Optional expected positive-response prefix, e.g. `71 01 FF 00`; otherwise it is derived from request SID.
        let expect: String?
        let optional: Bool
        let timeoutMs: Int
        let delayAfterMs: Int

        private enum CodingKeys: String, CodingKey { case command, expect, optional, timeoutMs = "timeout_ms", delayAfterMs = "delay_after_ms" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            command = try c.decode(String.self, forKey: .command)
            expect = try? c.decodeIfPresent(String.self, forKey: .expect)
            optional = (try? c.decode(Bool.self, forKey: .optional)) ?? false
            timeoutMs = min(max((try? c.decode(Int.self, forKey: .timeoutMs)) ?? 5_000, 250), 60_000)
            delayAfterMs = min(max((try? c.decode(Int.self, forKey: .delayAfterMs)) ?? 0, 0), 10_000)
        }
    }

    let name: String?
    /// Full DiagnosticSessionControl request, normally `10 03`; `nil` keeps the session opened by codingSession.
    let sessionCommand: String?
    let readBeforeSecurity: Bool
    let security: Security?
    let preWrite: [Step]
    let postWrite: [Step]
    let transport: Transport
    let expectedDataLength: Int?
    let retries: Int

    private enum CodingKeys: String, CodingKey {
        case name, security, transport, retries
        case sessionCommand = "session_command"
        case readBeforeSecurity = "read_before_security"
        case preWrite = "pre_write"
        case postWrite = "post_write"
        case expectedDataLength = "expected_data_length"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Strict (OB-11): a write_profile that is PRESENT but malformed must be rejected — using `try` (not `try?`)
        // makes a bad field throw, which propagates up through WritePlan's `profile` and aborts the whole prepare,
        // so no physical write starts with an empty/default recipe. An ABSENT key still defaults as before (a server
        // may legitimately omit transport/steps), so valid profiles are unaffected.
        name = try c.decodeIfPresent(String.self, forKey: .name)
        sessionCommand = try c.decodeIfPresent(String.self, forKey: .sessionCommand)
        readBeforeSecurity = try c.decodeIfPresent(Bool.self, forKey: .readBeforeSecurity) ?? true
        security = try c.decodeIfPresent(Security.self, forKey: .security)
        preWrite = try c.decodeIfPresent([Step].self, forKey: .preWrite) ?? []
        postWrite = try c.decodeIfPresent([Step].self, forKey: .postWrite) ?? []
        transport = try c.decodeIfPresent(Transport.self, forKey: .transport) ?? .automatic
        expectedDataLength = try c.decodeIfPresent(Int.self, forKey: .expectedDataLength)
        retries = min(max(try c.decodeIfPresent(Int.self, forKey: .retries) ?? 0, 0), 2)
    }
}

struct CodingFeature: Decodable, Identifiable, Hashable {
    let id: String
    let category: String?
    let label: String
    let detail: String?
    let kind: String
    let writable: Bool
    // From conditions[0]: the DID OBDeep reads from the ECU and the values it may set.
    let did: String?
    let readCommand: String?
    let byteIndex: Int?
    let bitMask: String?
    /// For a numeric field with a ceiling below its bit-mask range (e.g. a 0..100 Dimmwert). Nil = use the mask.
    let valueMax: Int?
    let valueOn: String?
    let valueOff: String?
    let options: [CodingOption]
    /// How the feature fits the module in the car (server, from the part number and ASAM dataset read from it):
    /// match, verified, unknown, other. Nil when no identity was sent.
    let fit: String?
    /// For a feature spread over several data blocks (e.g. a left/right pair), the DIDs to write and how to read each.
    /// Present only when there is more than one; the app writes each block in turn, backing up and rolling back on
    /// failure. Empty for an ordinary single-block feature (written via `did`/`readCommand` the normal way).
    let writeBlocks: [CodingWriteBlock]
    var isMultiBlock: Bool { writeBlocks.count > 1 }

    enum CodingKeys: String, CodingKey { case id, category, label, description, value_kind, writable, conditions, fit, write_dids }
    private enum Cond: String, CodingKey { case did, command_read, byte_index, bit_mask, value_max, value_on, value_off, values }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? c.decode(String.self, forKey: .id), !text.isEmpty { id = text }
        else if let number = try? c.decode(Int.self, forKey: .id) { id = String(number) }
        else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "feature without id") }
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? "—"
        detail = try? c.decodeIfPresent(String.self, forKey: .description)
        kind = (try? c.decodeIfPresent(String.self, forKey: .value_kind)) ?? ""
        writable = (try? c.decodeIfPresent(Bool.self, forKey: .writable)) ?? false
        fit = try? c.decodeIfPresent(String.self, forKey: .fit)
        writeBlocks = (try? c.decodeIfPresent([CodingWriteBlock].self, forKey: .write_dids)) ?? []
        var conditions = try? c.nestedUnkeyedContainer(forKey: .conditions)
        if var conditions, !conditions.isAtEnd, let first = try? conditions.nestedContainer(keyedBy: Cond.self) {
            did = try? first.decodeIfPresent(String.self, forKey: .did)
            readCommand = try? first.decodeIfPresent(String.self, forKey: .command_read)
            byteIndex = try? first.decodeIfPresent(Int.self, forKey: .byte_index)
            bitMask = try? first.decodeIfPresent(String.self, forKey: .bit_mask)
            valueMax = try? first.decodeIfPresent(Int.self, forKey: .value_max)
            valueOn = try? first.decodeIfPresent(String.self, forKey: .value_on)
            valueOff = try? first.decodeIfPresent(String.self, forKey: .value_off)
            options = (try? first.decodeIfPresent([CodingOption].self, forKey: .values)) ?? []
        } else {
            did = nil; readCommand = nil; byteIndex = nil; bitMask = nil; valueMax = nil; valueOn = nil; valueOff = nil; options = []
        }
    }

    /// Current on/off from the data block the app read (byte at byteIndex masked equals valueOn).
    func isOn(in data: [UInt8]) -> Bool? {
        guard let byteIndex, byteIndex < data.count, let onHex = valueOn, let on = UInt8(onHex, radix: 16) else { return nil }
        let mask = bitMask.flatMap { UInt8($0, radix: 16) } ?? 0xFF
        return (data[byteIndex] & mask) == (on & mask)
    }

    /// A short, user-facing state for a data block: "Açık"/"Kapalı" for a toggle, the matching option label for an
    /// enum, or nil when it can't be determined. Used so a saved backup shows what state it holds (open/closed or the
    /// chosen option) instead of raw hex, which means nothing to a normal user.
    func stateLabel(for data: [UInt8]) -> String? {
        if let on = isOn(in: data) { return on ? "Açık" : "Kapalı" }
        if !options.isEmpty, let byteIndex, byteIndex < data.count {
            let mask = bitMask.flatMap { UInt8($0, radix: 16) } ?? 0xFF
            let current = data[byteIndex] & mask
            for option in options {
                guard let raw = UInt8(option.value, radix: 16) else { continue }
                if (raw & mask) == current { return option.label ?? option.value }
            }
        }
        return nil
    }
}

struct CodingModulePage: Decodable {
    let module: Int
    let name: String
    let page: Int
    let pages: Int
    let categories: [String: CodingCategory]
    let features: [CodingFeature]
    // CAN addresses + login arrive here, on open — the list and search no longer carry them.
    let address: String?
    let response: String?
    let writable: Bool
    let login: String?
    /// Light channel editor (MQB BCM); only on the first page of a module it applies to.
    let leuchte: LeuchteCatalog?
    /// Full module backup list (VAG); only on the first page.
    let backup: ModuleBackupList?

    enum CodingKeys: String, CodingKey { case module, name, page, pages, categories, features, address, response, writable, login, leuchte, backup }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        module = try c.decode(Int.self, forKey: .module)
        name = try c.decode(String.self, forKey: .name)
        page = try c.decode(Int.self, forKey: .page)
        pages = try c.decode(Int.self, forKey: .pages)
        categories = (try? c.decode([String: CodingCategory].self, forKey: .categories)) ?? [:]
        // One malformed feature must not hide the whole page: it is dropped, the others stay.
        features = try c.decode([Lossy<CodingFeature>].self, forKey: .features).compactMap(\.value)
        address = try? c.decodeIfPresent(String.self, forKey: .address)
        response = try? c.decodeIfPresent(String.self, forKey: .response)
        writable = (try? c.decodeIfPresent(Bool.self, forKey: .writable)) ?? false // fail closed: no flag, no writes
        login = try? c.decodeIfPresent(String.self, forKey: .login)
        leuchte = try? c.decodeIfPresent(LeuchteCatalog.self, forKey: .leuchte)
        backup = try? c.decodeIfPresent(ModuleBackupList.self, forKey: .backup)
    }

    /// The module (with CAN addresses + login) this page describes, for handing to the write sheet.
    func moduleInfo(features featureCount: Int) -> CodingModule {
        CodingModule(id: module, name: name, address: address, response: response, features: featureCount, categories: categories, writable: writable, login: login)
    }
}

/// One global-search match: a feature and the module it lives in, enough to open the write sheet directly.
struct CodingSearchHit: Decodable, Identifiable, Hashable {
    let module: CodingModule
    let feature: CodingFeature
    var id: String { "\(module.id)-\(feature.id)" }
}

struct AccountDevice: Decodable, Equatable, Identifiable {
    let name: String
    let created_at: Int
    let last_seen: Int
    let current: Bool
    var id: String { "\(created_at)-\(name)" }
}

/// The data identifiers a full module backup saves, and whether changed blocks may be put back (false for safety-critical
/// or admin-locked modules: those are backed up for reference only).
struct ModuleBackupList: Decodable, Hashable {
    let dids: [String]
    let restorable: Bool
    /// DID → plain names of what the block holds (every feature of the module, light channel, coding, identification).
    var names: [String: [String]] = [:]

    init(dids: [String], restorable: Bool, names: [String: [String]] = [:]) {
        self.dids = dids; self.restorable = restorable; self.names = names
    }

    enum CodingKeys: String, CodingKey { case dids, restorable, names }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dids = try c.decode([String].self, forKey: .dids)
        restorable = try c.decode(Bool.self, forKey: .restorable)
        names = (try? c.decodeIfPresent([String: [String]].self, forKey: .names)) ?? [:]
    }
}

/// The light channel ("Leuchte") editor of an MQB central electronics module: 35 channels (one data block each),
/// the 17 fields of a block and the two value lists. Every field is written as the server feature
/// "leuchte:<channel>:<field>", through the normal coding flow (backup, verify, rollback).
struct LeuchteCatalog: Decodable, Hashable {
    struct Channel: Decodable, Hashable, Identifiable {
        let index: Int
        let did: String
        let name: String
        let hint: String
        var id: Int { index }
    }

    struct Field: Decodable, Hashable, Identifiable {
        let key: String
        let byte: Int
        /// type (load type list), function (light function list), dim (0...max percentage, bits 0-6),
        /// dir (dimming direction, bit 7 of the pair's dim byte), raw (a plain byte)
        let kind: String
        let label: String
        /// For a dim field: the brightness ceiling (Dimmwert is 0..100). Absent for other kinds.
        let max: Int?
        var id: String { key }

        /// The bits of its byte this field owns.
        var mask: UInt8 {
            switch kind {
            case "dim": return 0x7F
            case "dir": return 0x80
            default: return 0xFF
            }
        }
    }

    let writable: Bool
    let channels: [Channel]
    let fields: [Field]
    let types: [CodingOption]
    let functions: [CodingOption]
    /// Dimming direction choices (00 = maximize, 80 = minimize); absent on servers before 3.7.6.
    let directions: [CodingOption]?

    func options(for field: Field) -> [CodingOption] {
        switch field.kind {
        case "type": return types
        case "function": return functions
        case "dir": return directions ?? []
        default: return []
        }
    }

    /// The plain-words value of one field in a block read from the car.
    func valueText(_ field: Field, in block: [UInt8]) -> String {
        guard field.byte < block.count else { return "—" }
        let byte = block[field.byte]
        switch field.kind {
        case "type", "function", "dir":
            let hex = String(format: "%02X", byte & field.mask)
            if let label = options(for: field).first(where: { $0.value.uppercased() == hex })?.label { return label }
            return String(format: String(localized: "Bilinmeyen değer (0x%@)"), hex)
        case "dim":
            let ceiling = max(field.max ?? 100, 1)
            let raw = Int(byte & 0x7F)
            return "%\(Int((Double(raw) / Double(ceiling) * 100).rounded())) · \(raw)/\(ceiling)"
        default:
            return String(format: "0x%02X", byte)
        }
    }

    /// The field as a coding feature, so the existing write sheet can read, write and verify it.
    func feature(channel: Channel, field: Field) -> CodingFeature {
        CodingFeature(leuchteID: "leuchte:\(channel.index):\(field.key)",
                      label: "Leuchte \(channel.index) · \(field.label)",
                      detail: "\(channel.hint) (\(channel.name))",
                      kind: ["type", "function", "dir"].contains(field.kind) ? "enum" : "numeric",
                      writable: writable,
                      did: channel.did,
                      byteIndex: field.byte,
                      bitMask: field.mask == 0xFF ? nil : String(format: "%02X", field.mask),
                      valueMax: field.kind == "dim" ? field.max : nil,
                      options: options(for: field))
    }
}

extension CodingFeature {
    /// A light channel editor field built from the module's Leuchte catalogue (not from the feature list).
    init(leuchteID: String, label: String, detail: String, kind: String, writable: Bool, did: String, byteIndex: Int,
         bitMask: String?, valueMax: Int?, options: [CodingOption]) {
        self.id = leuchteID
        self.category = "leuchte"
        self.label = label
        self.detail = detail
        self.kind = kind
        self.writable = writable
        self.did = did
        self.readCommand = "22 \(did.prefix(2)) \(did.suffix(2))"
        self.byteIndex = byteIndex
        self.bitMask = bitMask
        self.valueMax = valueMax
        self.valueOn = nil
        self.valueOff = nil
        self.options = options
        self.fit = "verified"
        self.writeBlocks = []
    }

    var isLeuchte: Bool { category == "leuchte" && id.hasPrefix("leuchte:") }
}

/// Decodes an element of an array, keeping nil instead of failing the whole array when that one element is malformed.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
