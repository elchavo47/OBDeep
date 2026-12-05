import Combine
import CryptoKit
import Foundation
import Security
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The OBDeep coding server. The app talks to this host only.
enum Server {
    static let address = "https://obdeep.aydworks.com.tr"
    /// Ed25519 public key of the server (KURULUM.md). Every coding reply must be signed with it.
    static let signingKey = "tL2gJaXeUZ3qyqY9hC3h5lhrgHZNLlgDOPkZQXMn0Ks="
}

enum ClientError: LocalizedError, Equatable {
    case address, response, credentials, storage, premium, quota, suspended, deviceLimit, offline
    case maintenance(String), codingDisabled, invalidCredentials, sessionEnded, deviceRevoked
    case registrationClosed, nameTaken, weakPassword, invalidName, rateLimited, upgradeRequired
    case invalidValue, unchanged, lengthMismatch, unverifiedProfile, notWritable, definitionInvalid
    case safetyModule, preconditions, codingConflict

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
        case .maintenance(let note): return note.isEmpty ? String(localized: "Sunucu bakımda. Lütfen biraz sonra tekrar dene.") : note
        case .codingDisabled: return String(localized: "Kodlama şu an geçici olarak kapalı.")
        case .invalidCredentials: return String(localized: "Kullanıcı adı veya parola hatalı.")
        case .sessionEnded: return String(localized: "Oturumun sonlandırıldı. Lütfen tekrar giriş yap.")
        case .deviceRevoked: return String(localized: "Bu cihazın hesaba erişimi kaldırıldı.")
        case .registrationClosed: return String(localized: "Yeni hesap oluşturma şu an kapalı.")
        case .nameTaken: return String(localized: "Bu kullanıcı adı alınmış. Başka bir ad dene.")
        case .weakPassword: return String(localized: "Parola en az 8 karakter olmalı, harf ve rakam içermeli.")
        case .invalidName: return String(localized: "Kullanıcı adı 3–32 karakter olmalı; harf, rakam, nokta, alt çizgi ve tire kullanılabilir.")
        case .rateLimited: return String(localized: "Çok fazla deneme yapıldı. Biraz bekleyip tekrar dene.")
        case .upgradeRequired: return String(localized: "Bu özellik için uygulamayı güncellemen gerekiyor.")
        case .invalidValue: return String(localized: "Bu değer bu ayar için geçerli değil.")
        case .unchanged: return String(localized: "Değer zaten bu; değişiklik yok.")
        case .lengthMismatch: return String(localized: "Modülden okunan veri beklenen uzunlukta değil. Bu araçta bu ayar farklı olabilir.")
        case .unverifiedProfile: return String(localized: "Bu ayar senin modül sürümünde doğrulanmadığı için güvenlik amacıyla yazma kapalı.")
        case .notWritable: return String(localized: "Bu özellik yazılabilir değil.")
        case .definitionInvalid: return String(localized: "Ayar tanımı eksik veya geçersiz.")
        case .safetyModule: return String(localized: "Güvenlik modülü; bu modüle yazma kapalıdır.")
        case .preconditions: return String(localized: "Kodlama koşulları uygun değil: araç dursun, kontak açık, motor kapalı olsun.")
        case .codingConflict: return String(localized: "İstek işlenemedi. Değeri yeniden oku ve tekrar dene.")
        }
    }

    /// Errors that change what the whole coding screen shows rather than one request.
    var isServiceState: Bool {
        switch self {
        case .maintenance, .codingDisabled, .offline: return true
        default: return false
        }
    }

    /// Errors after which this device is no longer signed in.
    var endsSession: Bool {
        switch self {
        case .credentials, .sessionEnded, .suspended, .deviceLimit, .deviceRevoked: return true
        default: return false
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

private struct ServerError: Decodable { let error: String; let message: String? }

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
            let reply = try? JSONDecoder().decode(ServerError.self, from: data)
            switch (http.statusCode, reply?.error) {
            case (401, "invalid_credentials"): throw ClientError.invalidCredentials
            case (401, "session_revoked"): throw ClientError.sessionEnded
            case (401, _): throw ClientError.credentials
            case (402, _): throw ClientError.premium
            case (429, "daily_quota"): throw ClientError.quota
            case (429, _): throw ClientError.rateLimited
            case (403, "account_suspended"): throw ClientError.suspended
            case (403, "device_limit"): throw ClientError.deviceLimit
            case (403, "device_revoked"): throw ClientError.deviceRevoked
            case (403, "registration_closed"): throw ClientError.registrationClosed
            case (409, "name_taken"): throw ClientError.nameTaken
            case (400, "weak_password"): throw ClientError.weakPassword
            case (400, "invalid_name"): throw ClientError.invalidName
            case (410, _): throw ClientError.upgradeRequired
            case (503, "maintenance"): throw ClientError.maintenance(reply?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            case (503, "coding_disabled"): throw ClientError.codingDisabled
            case (503, "invalid_feature_definition"): throw ClientError.definitionInvalid
            case (400, "invalid_coding_value"): throw ClientError.invalidValue
            case (409, "unverified_profile"): throw ClientError.unverifiedProfile
            case (409, "unchanged"): throw ClientError.unchanged
            case (409, "unexpected_ecu_length"): throw ClientError.lengthMismatch
            case (409, "feature_not_writable"), (404, "feature_not_found"): throw ClientError.notWritable
            case (409, "preconditions_failed"): throw ClientError.preconditions
            case (403, "safety_critical_module"): throw ClientError.safetyModule
            case (409, _): throw ClientError.codingConflict
            default: throw ClientError.response
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Public service state: maintenance with the panel's note, coding switch, registration switch.
    func status() async throws -> ServiceStatus {
        let status: ServiceStatus = try await request("api/v1/status")
        guard status.service == "obdeep" else { throw ClientError.response }
        return status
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

}

struct ServiceStatus: Decodable, Equatable {
    let service: String
    let coding: String
    let maintenance: Bool?
    let message: String?
    let registration: Bool?
    let support: String?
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
    /// False for safety-critical ECUs (airbag, ABS/ESP, steering): the server never plans a write for them.
    let writable: Bool
    /// VAG login code offered before a write (panel value or the known default); nil when the make has no login.
    let login: String?

    enum CodingKeys: String, CodingKey { case id, name, address, response, features, categories, writable, login }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        response = try c.decodeIfPresent(String.self, forKey: .response)
        features = try c.decode(Int.self, forKey: .features)
        categories = (try? c.decode([String: CodingCategory].self, forKey: .categories)) ?? [:]
        writable = (try? c.decodeIfPresent(Bool.self, forKey: .writable)) ?? true
        login = try? c.decodeIfPresent(String.self, forKey: .login)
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
    /// How the feature fits the module in the car (server, from the part number and ASAM dataset read from it):
    /// match, verified, unknown, other. Nil when no identity was sent.
    let fit: String?

    enum CodingKeys: String, CodingKey { case id, category, label, description, value_kind, writable, conditions, fit }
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
        fit = try? c.decodeIfPresent(String.self, forKey: .fit)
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
private struct ModuleRequest: Encodable { let module: Int; let page: Int; let part: String?; let dataset: String? }
private struct ModulesRequest: Encodable { let generation: String }

/// One global-search match: a feature and the module it lives in, enough to open the write sheet directly.
struct CodingSearchHit: Decodable, Identifiable, Hashable {
    let module: CodingModule
    let feature: CodingFeature
    var id: String { "\(module.id)-\(feature.id)" }
}
private struct SearchRequest: Encodable { let generation: String; let query: String }
private struct SearchResponse: Decodable { let results: [CodingSearchHit] }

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

/// What the coding screen shows, from the server's point of view.
enum CodingService: Equatable {
    case unknown, ready, offline, codingOff
    case maintenance(String)
}

/// Why the app signed this device out; shown once on the sign-in card.
enum AccountNotice: Equatable {
    case deviceLimit, deviceRevoked, suspended, sessionEnded

    var title: LocalizedStringKey {
        switch self {
        case .deviceLimit: return "Cihaz sınırına ulaşıldı"
        case .deviceRevoked: return "Cihaz erişimi kaldırıldı"
        case .suspended: return "Hesap askıya alındı"
        case .sessionEnded: return "Oturum sonlandırıldı"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .deviceLimit: return "Bu hesap izin verilen cihaz sayısına ulaştı. Başka bir cihazdaki erişimin kaldırılması ya da sınırın artırılması gerekiyor."
        case .deviceRevoked: return "Bu cihazın hesaba erişimi yönetici tarafından kaldırıldı."
        case .suspended: return "Hesabın şu an kullanılamıyor. Ayrıntılar için destekle iletişime geç."
        case .sessionEnded: return "Güvenliğin için oturumun kapatıldı. Devam etmek için tekrar giriş yap."
        }
    }

    var symbol: String {
        switch self {
        case .deviceLimit: return "iphone.slash"
        case .deviceRevoked: return "iphone.slash"
        case .suspended: return "hand.raised.fill"
        case .sessionEnded: return "lock.rotation"
        }
    }

    init?(_ error: ClientError) {
        switch error {
        case .deviceLimit: self = .deviceLimit
        case .deviceRevoked: self = .deviceRevoked
        case .suspended: self = .suspended
        case .sessionEnded: self = .sessionEnded
        default: return nil
        }
    }
}

struct AccountDevice: Decodable, Equatable, Identifiable {
    let name: String
    let created_at: Int
    let last_seen: Int
    let current: Bool
    var id: String { "\(created_at)-\(name)" }
}

@MainActor
final class CodingAccount: ObservableObject {
    @Published private(set) var signedIn = false
    @Published private(set) var busy = false
    @Published private(set) var name = ""
    @Published private(set) var premiumUntil: Date?
    @Published private(set) var maxDevices: Int?
    @Published private(set) var devices: [AccountDevice] = []
    @Published private(set) var service: CodingService = .unknown
    @Published private(set) var registrationOpen = true
    @Published private(set) var support = ""
    @Published var notice: AccountNotice?
    @Published var error: String?

    var premium: Bool { (premiumUntil ?? .distantPast) > Date() }
    var devicesUsed: Int { devices.count }
    private var api: CodingAPI? { try? CodingAPI() }
    private var lastSync: Date?
    /// One in-flight token refresh that concurrent callers share, so two requests never rotate the refresh token at once.
    private var refreshInFlight: Task<Tokens, Error>?
    private var syncing: Task<Void, Never>?

    func load() {
        guard let api else { return }
        let tokens: Tokens? = SecureStore.read(api.storageKey)
        update(\.signedIn, tokens != nil)
    }

    /// Assigns only real changes, so periodic checks never redraw (or flicker) an unchanged screen.
    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<CodingAccount, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: server state

    /// Status (maintenance, coding switch, registration) and, when signed in, the account. Concurrent callers share
    /// one round trip; without `force`, a check younger than `minimum` seconds is reused.
    func sync(force: Bool = false, minimum: TimeInterval = 8) async {
        if let running = syncing { await running.value; return }
        if !force, let lastSync, Date().timeIntervalSince(lastSync) < minimum { return }
        let task = Task { await self.performSync() }
        syncing = task
        await task.value
        syncing = nil
        lastSync = Date()
    }

    private func performSync() async {
        guard let api else { return }
        do {
            let status = try await api.status()
            update(\.registrationOpen, status.registration ?? true)
            update(\.support, status.support ?? "")
            if status.maintenance == true {
                update(\.service, .maintenance((status.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
                return
            }
            update(\.service, status.coding == "enabled" ? .ready : .codingOff)
        } catch {
            // Keep a known maintenance state through a network blip; otherwise say we are offline.
            if case .maintenance = service { return }
            update(\.service, .offline)
            return
        }
        if signedIn { await refreshAccount() }
    }

    /// Central handling of server answers that change what the screen should show.
    func absorb(_ error: Error) {
        guard let client = error as? ClientError else { self.error = error.localizedDescription; return }
        switch client {
        case .maintenance(let note): update(\.service, .maintenance(note))
        case .codingDisabled: update(\.service, .codingOff)
        case .offline: update(\.service, .offline)
        default:
            if client.endsSession { endSession(notice: AccountNotice(client)) }
            else { self.error = client.localizedDescription }
        }
    }

    private func endSession(notice: AccountNotice?) {
        if let api { SecureStore.delete(api.storageKey) }
        update(\.signedIn, false)
        update(\.premiumUntil, nil)
        update(\.maxDevices, nil)
        update(\.devices, [])
        update(\.name, "")
        update(\.notice, notice)
    }

    // MARK: sign in / sign up

    func login(name: String, password: String) async {
        await signIn(path: "api/v1/auth/session", name: name, password: password)
    }

    func register(name: String, password: String) async {
        await signIn(path: "api/v1/auth/register", name: name, password: password)
    }

    private func signIn(path: String, name: String, password: String) async {
        guard !busy, let api else { return }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            let tokens: Tokens = try await api.request(path, method: "POST", body: [
                "name": name.trimmingCharacters(in: .whitespaces), "password": password,
                "device": try deviceID(), "device_name": deviceName
            ])
            try SecureStore.write(tokens, key: api.storageKey)
            signedIn = true
            await refreshAccount()
        } catch let client as ClientError {
            switch client {
            case .maintenance, .offline: absorb(client); self.error = client.localizedDescription
            default:
                if let notice = AccountNotice(client) { self.notice = notice } else { self.error = client.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func deviceID() throws -> String {
        if let existing: String = SecureStore.read("device") { return existing.lowercased() }
        let device = UUID().uuidString
        try SecureStore.write(device, key: "device")
        return device.lowercased()
    }

    func logout() async {
        guard let api else { return }
        if let tokens: Tokens = SecureStore.read(api.storageKey) {
            let _: Logout? = try? await api.request("api/v1/auth/logout", method: "POST", token: tokens.access)
        }
        endSession(notice: nil)
        error = nil
    }

    func refreshAccount() async {
        do {
            let account: Account = try await authorized { api, token in try await api.request("api/v1/account", token: token) }
            update(\.name, account.name)
            update(\.premiumUntil, account.premium_until > 0 ? Date(timeIntervalSince1970: TimeInterval(account.premium_until)) : nil)
            update(\.maxDevices, account.max_devices)
            update(\.devices, account.devices ?? [])
            if error != nil { error = nil }
        } catch { absorb(error) }
    }

    /// Module list of a generation, inside the same encrypted, signed envelope as the features.
    func modules(generation: String) async throws -> [CodingModule] {
        let list: ModuleList = try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(ModulesRequest(generation: generation), stage: .modules, crypto: crypto, token: token, as: ModuleList.self)
        }
        return list.modules
    }

    /// Searches every module of a generation for features whose name (or category) matches, without opening a module.
    /// Turkish-folded on the server; each hit carries the feature and its module so the write sheet opens directly.
    func searchFeatures(generation: String, query: String) async throws -> [CodingSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return [] }
        let response: SearchResponse = try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(SearchRequest(generation: generation, query: trimmed), stage: .search, crypto: crypto, token: token, as: SearchResponse.self)
        }
        return response.results
    }

    /// One page of a module, inside an encrypted envelope signed by Server.signingKey.
    /// `part` / `dataset` (22 F187 / F19E from the car) let the server put matching features first and leave out
    /// those written for other module variants.
    func features(module: Int, page: Int, part: String? = nil, dataset: String? = nil) async throws -> CodingModulePage {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(ModuleRequest(module: module, page: page, part: part, dataset: dataset), stage: .module, crypto: crypto, token: token, as: CodingModulePage.self)
        }
    }

    /// Runs a call with the access token, refreshing it once when it has expired. Server-side account decisions
    /// (limit, revocation, suspension, ended session) sign this device out with a notice; maintenance and network
    /// errors never do.
    private func authorized<T>(_ call: (CodingAPI, String) async throws -> T) async throws -> T {
        guard let api, var tokens: Tokens = SecureStore.read(api.storageKey) else {
            update(\.signedIn, false)
            throw ClientError.credentials
        }
        do { return try await call(api, tokens.access) }
        catch ClientError.credentials {
            do {
                tokens = try await refreshTokens(api, current: tokens)
            } catch let client as ClientError {
                if client.endsSession { endSession(notice: AccountNotice(client) ?? .sessionEnded) }
                throw client
            }
            do { return try await call(api, tokens.access) }
            catch let client as ClientError where client.endsSession {
                endSession(notice: AccountNotice(client) ?? .sessionEnded)
                throw client
            }
        } catch let client as ClientError where client.endsSession {
            endSession(notice: AccountNotice(client))
            throw client
        }
    }

    /// Refreshes the access token, coalescing concurrent callers onto one request. The refresh token rotates on the
    /// server, so two requests refreshing at once with the same token look like token reuse and get the whole session
    /// revoked ("session ended for your security"); running a single refresh that everyone awaits avoids that.
    private func refreshTokens(_ api: CodingAPI, current: Tokens) async throws -> Tokens {
        if let refreshInFlight { return try await refreshInFlight.value }
        let task = Task { () throws -> Tokens in
            let fresh: Tokens = try await api.request("api/v1/auth/refresh", method: "POST", body: ["refresh_token": current.refresh])
            try? SecureStore.write(fresh, key: api.storageKey)
            return fresh
        }
        refreshInFlight = task
        defer { refreshInFlight = nil }
        return try await task.value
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
    private struct PrepareMsg: Encodable { let module: Int; let feature: String; let value: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int; let part: String?; let dataset: String? }
    private struct RestoreMsg: Encodable { let operation: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int }
    private struct ResultMsg: Encodable { let operation: String; let observed: String?; let result: String }

    func prepareWrite(module: Int, feature: String, value: String, current: String, vin: String, speed: Int, rpm: Int, millivolts: Int, part: String? = nil, dataset: String? = nil) async throws -> WritePlan {
        try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(PrepareMsg(module: module, feature: feature, value: value, current: current, vin: vin, speed: speed, rpm: rpm, millivolts: millivolts, part: part, dataset: dataset),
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
    private struct Account: Decodable { let name: String; let premium_until: Int; let max_devices: Int?; let devices: [AccountDevice]? }
}
