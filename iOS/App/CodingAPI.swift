import Combine
import CryptoKit
import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

/// The OBDeep coding server. The app talks to this host only.
enum Server {
    static let address = "https://obdeep.aydworks.com.tr"
    /// Ed25519 public key of the server (KURULUM.md). Every coding reply must be signed with it.
    static let signingKey = "tL2gJaXeUZ3qyqY9hC3h5lhrgHZNLlgDOPkZQXMn0Ks="
}

enum ClientError: LocalizedError {
    case address, response, credentials, storage, premium, quota, suspended, deviceLimit, offline, maintenance
    var errorDescription: String? {
        switch self {
        case .address: return String(localized: "Sunucu adresi geçersiz.")
        case .response: return String(localized: "Sunucu yanıtı doğrulanamadı.")
        case .credentials: return String(localized: "Hesap veya oturum doğrulanamadı.")
        case .storage: return String(localized: "Oturum Keychain’e kaydedilemedi.")
        case .premium: return String(localized: "Kodlama için premium üyelik gerekli.")
        case .quota: return String(localized: "Günlük kodlama sınırına ulaşıldı. Yarın tekrar dene.")
        case .suspended: return String(localized: "Hesap askıya alındı.")
        case .deviceLimit: return String(localized: "Bu hesap en fazla cihaz sayısına ulaştı.")
        case .offline: return String(localized: "Sunucuya ulaşılamadı. İnternet bağlantını kontrol et.")
        case .maintenance: return String(localized: "Sunucu bakımda. Lütfen biraz sonra tekrar dene.")
        }
    }
}

private struct Tokens: Codable {
    let access: String
    let refresh: String

    enum CodingKeys: String, CodingKey {
        case access = "access_token"
        case refresh = "refresh_token"
    }
}

private struct ServerError: Decodable { let error: String }

private final class TLSDelegate: NSObject, URLSessionTaskDelegate {
    let host: String
    let pins: Set<Data>
    init(host: String, pins: Set<Data>) {
        self.host = host
        self.pins = pins
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard challenge.protectionSpace.host.lowercased() == host.lowercased(),
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        guard !pins.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard SecTrustEvaluateWithError(trust, nil),
              let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = certificates.first, pins.contains(Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

struct CodingAPI {
    let base: URL
    let pins: Set<Data>

    /// System TLS validation; optional leaf pins. Coding replies are additionally verified with Server.signingKey.
    init(address: String = Server.address, pins: Set<Data> = []) throws {
        guard let components = URLComponents(string: address), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.query == nil,
              let url = components.url else { throw ClientError.address }
        base = url
        self.pins = pins
    }

    fileprivate func request<T: Decodable>(_ path: String, method: String = "GET", body: [String: String]? = nil,
                                           query: [URLQueryItem] = [], token: String? = nil) async throws -> T {
        guard let host = base.host else { throw ClientError.address }
        var url = path.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1), isDirectory: false) }
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: TLSDelegate(host: host, pins: pins), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw ClientError.offline }
        guard let http = response as? HTTPURLResponse, data.count <= 4_000_000 else { throw ClientError.response }
        guard http.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(ServerError.self, from: data))?.error
            switch (http.statusCode, code) {
            case (401, _): throw ClientError.credentials
            case (402, _): throw ClientError.premium
            case (429, "daily_quota"): throw ClientError.quota
            case (403, "account_suspended"): throw ClientError.suspended
            case (403, "device_limit"): throw ClientError.deviceLimit
            case (503, "maintenance"): throw ClientError.maintenance
            default: throw ClientError.response
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func health() async throws -> Bool {
        let health: Health = try await request("api/v1/status")
        return health.service == "obdeep" && ["enabled", "disabled"].contains(health.coding)
    }

    func codingEnvelope(token: String) async throws -> CodingEnvelope {
        let keys: CodingKeysResponse = try await request("api/v1/coding/keys", token: token)
        return try CodingEnvelope(server: keys, knownSigningKey: Server.signingKey)
    }

    func codingRequest<Message: Encodable, Result: Decodable>(
        _ message: Message, stage: CodingOperationStage, crypto: CodingEnvelope, token: String, as type: Result.Type
    ) async throws -> Result {
        let outgoing = try crypto.request(message, stage: stage)
        let incoming: CodingBox = try await request("api/v1/coding/" + stage.rawValue, method: "POST",
                                                    body: outgoing.body, token: token)
        return try crypto.response(incoming, stage: stage, stamp: outgoing.stamp, as: type)
    }

    fileprivate var storageKey: String { base.absoluteString }

    private struct Health: Codable { let service: String; let coding: String }
}

// MARK: - Coding catalogue (read-only)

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

    enum CodingKeys: String, CodingKey { case id, name, address, response, features, categories }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        response = try c.decodeIfPresent(String.self, forKey: .response)
        features = try c.decode(Int.self, forKey: .features)
        categories = (try? c.decode([String: CodingCategory].self, forKey: .categories)) ?? [:]
    }
}

struct CodingOption: Decodable, Hashable {
    let value: String
    let label: String?
}

struct CodingFeature: Decodable, Identifiable, Hashable {
    let id: String
    let category: String?
    let label: String
    let detail: String?
    let kind: String
    let writable: Bool
    // From conditions[0]: what the app reads from the ECU and the values it may set.
    let did: String?
    let readCommand: String?
    let byteIndex: Int?
    let bitMask: String?
    let valueOn: String?
    let valueOff: String?
    let options: [CodingOption]

    enum CodingKeys: String, CodingKey { case id, category, label, description, value_kind, writable, conditions }
    private enum Cond: String, CodingKey { case did, command_read, byte_index, bit_mask, value_on, value_off, values }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let text = try? c.decode(String.self, forKey: .id) { id = text }
        else { id = String((try? c.decode(Int.self, forKey: .id)) ?? Int.random(in: 0...Int.max)) }
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? "—"
        detail = try? c.decodeIfPresent(String.self, forKey: .description)
        kind = (try? c.decodeIfPresent(String.self, forKey: .value_kind)) ?? ""
        writable = (try? c.decodeIfPresent(Bool.self, forKey: .writable)) ?? false
        var conditions = try? c.nestedUnkeyedContainer(forKey: .conditions)
        if var conditions, !conditions.isAtEnd, let first = try? conditions.nestedContainer(keyedBy: Cond.self) {
            did = try? first.decodeIfPresent(String.self, forKey: .did)
            readCommand = try? first.decodeIfPresent(String.self, forKey: .command_read)
            byteIndex = try? first.decodeIfPresent(Int.self, forKey: .byte_index)
            bitMask = try? first.decodeIfPresent(String.self, forKey: .bit_mask)
            valueOn = try? first.decodeIfPresent(String.self, forKey: .value_on)
            valueOff = try? first.decodeIfPresent(String.self, forKey: .value_off)
            options = (try? first.decodeIfPresent([CodingOption].self, forKey: .values)) ?? []
        } else {
            did = nil; readCommand = nil; byteIndex = nil; bitMask = nil; valueOn = nil; valueOff = nil; options = []
        }
    }

    /// Current on/off from the data block the app read (byte at byteIndex masked equals valueOn).
    func isOn(in data: [UInt8]) -> Bool? {
        guard let byteIndex, byteIndex < data.count, let onHex = valueOn, let on = UInt8(onHex, radix: 16) else { return nil }
        let mask = bitMask.flatMap { UInt8($0, radix: 16) } ?? 0xFF
        return (data[byteIndex] & mask) == (on & mask)
    }
}

struct CodingModulePage: Decodable {
    let module: Int
    let name: String
    let page: Int
    let pages: Int
    let categories: [String: CodingCategory]
    let features: [CodingFeature]

    enum CodingKeys: String, CodingKey { case module, name, page, pages, categories, features }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        module = try c.decode(Int.self, forKey: .module)
        name = try c.decode(String.self, forKey: .name)
        page = try c.decode(Int.self, forKey: .page)
        pages = try c.decode(Int.self, forKey: .pages)
        categories = (try? c.decode([String: CodingCategory].self, forKey: .categories)) ?? [:]
        features = try c.decode([CodingFeature].self, forKey: .features)
    }
}

private struct ModuleList: Decodable { let modules: [CodingModule] }
private struct ModuleRequest: Encodable { let module: Int; let page: Int }
private struct ModulesRequest: Encodable { let generation: String }

private enum SecureStore {
    static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.aydworks.obdeep.backend",
         kSecAttrAccount as String: key]
    }

    static func read<T: Decodable>(_ key: String) -> T? {
        var query = base(key)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: bytes)
    }

    static func write<T: Encodable>(_ value: T, key: String) throws {
        let data = try JSONEncoder().encode(value)
        let query = base(key)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ClientError.storage }
    }

    static func delete(_ key: String) { SecItemDelete(base(key) as CFDictionary) }
}

@MainActor
final class CodingAccount: ObservableObject {
    @Published private(set) var signedIn = false
    @Published private(set) var busy = false
    @Published private(set) var name = ""
    @Published private(set) var premiumUntil: Date?
    @Published var error: String?

    var premium: Bool { (premiumUntil ?? .distantPast) > Date() }
    private var api: CodingAPI? { try? CodingAPI() }

    func load() {
        guard let api else { return }
        let tokens: Tokens? = SecureStore.read(api.storageKey)
        signedIn = tokens != nil
    }

    func login(name: String, password: String) async {
        guard !busy, let api else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let device: String
            if let existing: String = SecureStore.read("device") { device = existing }
            else {
                device = UUID().uuidString
                try SecureStore.write(device, key: "device")
            }
            let tokens: Tokens = try await api.request("api/v1/auth/session", method: "POST", body: [
                "name": name, "password": password, "device": device.lowercased(), "device_name": deviceName
            ])
            try SecureStore.write(tokens, key: api.storageKey)
            signedIn = true
            await refreshAccount()
        } catch { self.error = error.localizedDescription }
    }

    func logout() async {
        guard let api else { return }
        if let tokens: Tokens = SecureStore.read(api.storageKey) {
            let _: Logout? = try? await api.request("api/v1/auth/logout", method: "POST", token: tokens.access)
        }
        SecureStore.delete(api.storageKey)
        signedIn = false
        premiumUntil = nil
        name = ""
    }

    func refreshAccount() async {
        do {
            let account: Account = try await authorized { api, token in try await api.request("api/v1/account", token: token) }
            name = account.name
            premiumUntil = account.premium_until > 0 ? Date(timeIntervalSince1970: TimeInterval(account.premium_until)) : nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    /// Module list of a generation, inside the same encrypted, signed envelope as the features.
    func modules(generation: String) async throws -> [CodingModule] {
        let list: ModuleList = try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(ModulesRequest(generation: generation), stage: .modules, crypto: crypto, token: token, as: ModuleList.self)
        }
        return list.modules
    }

    /// One page of a module, inside an encrypted envelope signed by Server.signingKey.
    func features(module: Int, page: Int) async throws -> CodingModulePage {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(ModuleRequest(module: module, page: page), stage: .module, crypto: crypto, token: token, as: CodingModulePage.self)
        }
    }

    /// Runs a call with the access token, refreshing it once when it has expired.
    private func authorized<T>(_ call: (CodingAPI, String) async throws -> T) async throws -> T {
        guard let api, var tokens: Tokens = SecureStore.read(api.storageKey) else {
            signedIn = false
            throw ClientError.credentials
        }
        do { return try await call(api, tokens.access) }
        catch ClientError.credentials {
            do {
                tokens = try await api.request("api/v1/auth/refresh", method: "POST", body: ["refresh_token": tokens.refresh])
                try SecureStore.write(tokens, key: api.storageKey)
            } catch {
                SecureStore.delete(api.storageKey)
                signedIn = false
                throw ClientError.credentials
            }
            return try await call(api, tokens.access)
        } catch ClientError.suspended {
            SecureStore.delete(api.storageKey)
            signedIn = false
            throw ClientError.suspended
        }
    }

    private var deviceName: String {
        #if canImport(UIKit)
        return String(UIDevice.current.name.prefix(60))
        #else
        return ""
        #endif
    }


    // MARK: coding write (server side)

    struct WritePlan: Decodable {
        let operation: String
        let did: String
        let command: String
        let expected: String
        let read: String
        let label: String
        let restore: Bool
    }
    private struct WriteResult: Decodable { let operation: String; let state: String }
    private struct PrepareMsg: Encodable { let module: Int; let feature: String; let value: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int }
    private struct RestoreMsg: Encodable { let operation: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int }
    private struct ResultMsg: Encodable { let operation: String; let observed: String?; let result: String }

    func prepareWrite(module: Int, feature: String, value: String, current: String, vin: String, speed: Int, rpm: Int, millivolts: Int) async throws -> WritePlan {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(PrepareMsg(module: module, feature: feature, value: value, current: current, vin: vin, speed: speed, rpm: rpm, millivolts: millivolts),
                                               stage: .prepare, crypto: crypto, token: token, as: WritePlan.self)
        }
    }

    func prepareRestore(operation: String, current: String, vin: String, speed: Int, rpm: Int, millivolts: Int) async throws -> WritePlan {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(RestoreMsg(operation: operation, current: current, vin: vin, speed: speed, rpm: rpm, millivolts: millivolts),
                                               stage: .restore, crypto: crypto, token: token, as: WritePlan.self)
        }
    }

    @discardableResult
    func confirmWrite(operation: String, observed: String?) async throws -> String {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            let reply = try await api.codingRequest(ResultMsg(operation: operation, observed: observed, result: observed == nil ? "unknown" : "received"),
                                                    stage: .result, crypto: crypto, token: token, as: WriteResult.self)
            return reply.state
        }
    }

    private struct Logout: Decodable { let revoked: Bool }
    private struct Account: Decodable { let name: String; let premium_until: Int }
}
