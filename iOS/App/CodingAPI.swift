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
    case maintenance(String), codingDisabled, invalidCredentials, sessionEnded, securityLogout, deviceRevoked, deviceBanned, deviceMismatch
    case registrationClosed, nameTaken, weakPassword, invalidName, rateLimited, upgradeRequired
    case invalidValue, unchanged, lengthMismatch, unverifiedProfile, notWritable, definitionInvalid, integrityBlocked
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
        case .securityLogout: return String(localized: "Güvenlik nedeniyle hesabınızdan çıkış yapıldı. Lütfen tekrar giriş yapın.")
        case .deviceRevoked: return String(localized: "Bu cihazın hesaba erişimi kaldırıldı.")
        case .deviceBanned: return String(localized: "Bu cihaz güvenlik nedeniyle engellendi.")
        case .deviceMismatch: return String(localized: "Oturumun başka bir cihazda kullanıldığı için güvenlik amacıyla kapatıldı.")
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
        case .integrityBlocked: return String(localized: "Güvenlik kontrolü başarısız. Kodlama bu cihazda kilitlendi.")
        case .safetyModule: return String(localized: "Güvenlik modülü; bu modüle yazma kapalıdır.")
        case .preconditions: return String(localized: "Kodlama koşulları uygun değil: araç dursun, kontak açık, motor kapalı olsun.")
        case .codingConflict: return String(localized: "İstek işlenemedi. Değeri yeniden oku ve tekrar dene.")
        }
    }

    /// Errors that change what the whole coding screen shows rather than one request.
    var isServiceState: Bool {
        switch self {
        case .maintenance, .codingDisabled, .offline, .quota: return true
        default: return false
        }
    }

    /// Errors after which this device is no longer signed in.
    var endsSession: Bool {
        switch self {
        case .credentials, .sessionEnded, .securityLogout, .suspended, .deviceLimit, .deviceRevoked, .deviceBanned, .deviceMismatch: return true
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

/// Redacted information about the last server exchange. It deliberately never stores bearer tokens, request bodies,
/// or encrypted coding payloads. The temporary panel is useful in the shipped diagnostic IPA as well as Debug builds.
struct ServerResponseDebug: Equatable {
    let timestamp: Date
    let method: String
    let path: String
    let statusCode: Int?
    let responseBytes: Int
    let stage: String?
    let outcome: String
    let detail: String
    let responsePreview: String?
}

private enum CodingDebugStore {
    private static let lock = NSLock()
    private static var value: ServerResponseDebug?

    static func record(method: String, path: String, statusCode: Int?, responseBytes: Int, stage: String? = nil,
                       outcome: String, detail: String = "", responsePreview: String? = nil) {
        let item = ServerResponseDebug(timestamp: Date(), method: method, path: path, statusCode: statusCode,
                                       responseBytes: responseBytes, stage: stage, outcome: outcome,
                                       detail: String(detail.prefix(500)),
                                       responsePreview: responsePreview.map { String($0.prefix(1200)) })
        lock.lock(); value = item; lock.unlock()
    }

    static func annotate(stage: String, outcome: String, detail: String) {
        lock.lock()
        if let old = value {
            value = ServerResponseDebug(timestamp: old.timestamp, method: old.method, path: old.path,
                                        statusCode: old.statusCode, responseBytes: old.responseBytes, stage: stage,
                                        outcome: outcome, detail: String(detail.prefix(500)),
                                        responsePreview: old.responsePreview)
        } else {
            value = ServerResponseDebug(timestamp: Date(), method: "", path: "", statusCode: nil, responseBytes: 0,
                                        stage: stage, outcome: outcome, detail: String(detail.prefix(500)),
                                        responsePreview: nil)
        }
        lock.unlock()
    }

    static func snapshot() -> ServerResponseDebug? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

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

/// One ephemeral URLSession per server host (and pin set) for the app's lifetime, so TLS connections are reused
/// instead of a fresh handshake for every request. Ephemeral: no cookies, cache or credential storage on disk.
private enum SharedSession {
    private static let lock = NSLock()
    private static var cache: [String: URLSession] = [:]

    static func session(host: String, pins: Set<Data>) -> URLSession {
        let key = host.lowercased() + "|" + pins.map { $0.base64EncodedString() }.sorted().joined(separator: ",")
        lock.lock()
        defer { lock.unlock() }
        if let existing = cache[key] { return existing }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: TLSDelegate(host: host, pins: pins), delegateQueue: nil)
        cache[key] = session
        return session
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
            // Device binding: present this device's identifier so the server can reject a token replayed elsewhere.
            if let device: String = SecureStore.read("device") {
                request.setValue(device, forHTTPHeaderField: "X-Device")
            }
        }
        if let installID: String = SecureStore.read("integrity.install_id") {
            request.setValue(installID, forHTTPHeaderField: "X-Integrity-Install-ID")
        }
        let session = SharedSession.session(host: host, pins: pins)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            CodingDebugStore.record(method: method, path: path, statusCode: nil, responseBytes: 0,
                                    outcome: "network_error", detail: String(describing: error))
            throw ClientError.offline
        }
        guard let http = response as? HTTPURLResponse else {
            CodingDebugStore.record(method: method, path: path, statusCode: nil, responseBytes: data.count,
                                    outcome: "invalid_http_response")
            throw ClientError.response
        }
        guard data.count <= 4_000_000 else {
            CodingDebugStore.record(method: method, path: path, statusCode: http.statusCode, responseBytes: data.count,
                                    outcome: "response_too_large")
            throw ClientError.response
        }
        guard http.statusCode == 200 else {
            let reply = try? JSONDecoder().decode(ServerError.self, from: data)
            let errorCode = reply?.error.lowercased() ?? ""
            let serverMessage = reply?.message?.lowercased() ?? ""
            CodingDebugStore.record(method: method, path: path, statusCode: http.statusCode, responseBytes: data.count,
                                    outcome: "http_error", detail: reply?.error ?? "unrecognised_server_error",
                                    responsePreview: Self.safeErrorPreview(data))
            let refreshReuseCodes: Set<String> = ["refresh_reuse", "refresh_token_reused", "refresh_reused", "token_reuse"]
            if http.statusCode == 401,
               refreshReuseCodes.contains(errorCode) || serverMessage.contains("ikinci kez kullan") ||
               (serverMessage.contains("refresh") && serverMessage.contains("reuse")) {
                throw ClientError.securityLogout
            }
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
            case (403, "device_banned"): throw ClientError.deviceBanned
            // The server blocklist (IP / device) refuses this client; show the coding-paused screen, not an error.
            case (403, "blocked"): throw ClientError.codingDisabled
            case (403, "device_mismatch"): throw ClientError.deviceMismatch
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
        CodingDebugStore.record(method: method, path: path, statusCode: http.statusCode, responseBytes: data.count,
                                outcome: "http_ok")
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            CodingDebugStore.annotate(stage: "http", outcome: "json_decode_failed", detail: String(describing: error))
            throw ClientError.response
        }
    }

    private static func safeErrorPreview(_ data: Data) -> String? {
        if var object = try? JSONSerialization.jsonObject(with: data), var dictionary = object as? [String: Any] {
            for key in ["access_token", "refresh_token", "token", "password", "authorization"] {
                dictionary.removeValue(forKey: key)
            }
            if let safe = try? JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys]),
               let text = String(data: safe, encoding: .utf8) {
                return text
            }
        }
        return String(data: data.prefix(1200), encoding: .utf8)
    }

    /// Public service state: maintenance with the panel's note, coding switch, registration switch.
    func status() async throws -> ServiceStatus {
        let status: ServiceStatus = try await request("api/v1/status")
        guard status.service == "obdeep" else { throw ClientError.response }
        return status
    }

    func codingEnvelope(token: String) async throws -> CodingEnvelope {
        let keys: CodingKeysResponse = try await request("api/v1/coding/keys", token: token)
        do {
            return try CodingEnvelope(server: keys, knownSigningKey: Server.signingKey)
        } catch {
            CodingDebugStore.annotate(stage: "keys", outcome: "key_validation_failed", detail: String(describing: error))
            throw ClientError.response
        }
    }

    func codingRequest<Message: Encodable, Result: Decodable>(
        _ message: Message, stage: CodingOperationStage, crypto: CodingEnvelope, token: String, as type: Result.Type
    ) async throws -> Result {
        let outgoing = try crypto.request(message, stage: stage)
        let path = "api/v1/coding/" + stage.rawValue
        let incoming: CodingBox
        do {
            incoming = try await request(path, method: "POST", body: outgoing.body, token: token)
        } catch {
            CodingDebugStore.annotate(stage: stage.rawValue, outcome: "http_request_failed", detail: String(describing: error))
            throw error
        }
        do {
            return try crypto.response(incoming, stage: stage, stamp: outgoing.stamp, as: type)
        } catch {
            CodingDebugStore.annotate(stage: stage.rawValue, outcome: "coding_response_verification_failed", detail: String(describing: error))
            throw ClientError.response
        }
    }

    fileprivate var storageKey: String { base.absoluteString }

}


// MARK: - Coding catalogue (read-only)






private struct ModuleList: Decodable { let modules: [CodingModule] }
private struct ModuleRequest: Encodable { let module: Int; let page: Int; let part: String?; let dataset: String?; let open: Bool }
private struct ModulesRequest: Encodable { let generation: String }

private struct SearchRequest: Encodable { let generation: String; let query: String }
private struct SearchResponse: Decodable {
    let results: [CodingSearchHit]
    private enum CodingKeys: String, CodingKey { case results }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decode([Lossy<CodingSearchHit>].self, forKey: .results).compactMap(\.value) // drop malformed hits
    }
}

enum SecureStore {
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
    /// The user's daily coding allowance is used up; resets tomorrow.
    case quotaReached
    case maintenance(String)
    /// The server requires a newer app than this one; carries the minimum version for the message.
    case updateRequired(String)
    /// A client-integrity threat was detected on this device; coding is locked and the server has been notified.
    case integrityBlocked

    /// States that replace the whole coding screen with a notice (so a pushed module view should step aside).
    var takesOver: Bool {
        switch self {
        case .maintenance, .codingOff, .quotaReached, .integrityBlocked, .updateRequired: return true
        default: return false
        }
    }
}

/// Why the app signed this device out; shown once on the sign-in card.
enum AccountNotice: Equatable {
    case deviceLimit, deviceRevoked, deviceBanned, suspended, sessionEnded, securityLogout

    var title: LocalizedStringKey {
        switch self {
        case .deviceLimit: return "Cihaz sınırına ulaşıldı"
        case .deviceRevoked: return "Cihaz erişimi kaldırıldı"
        case .deviceBanned: return "Cihaz engellendi"
        case .suspended: return "Hesap askıya alındı"
        case .sessionEnded: return "Oturum sonlandırıldı"
        case .securityLogout: return "Güvenlik uyarısı"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .deviceLimit: return "Bu hesap izin verilen cihaz sayısına ulaştı. Başka bir cihazdaki erişimin kaldırılması ya da sınırın artırılması gerekiyor."
        case .deviceRevoked: return "Bu cihazın hesaba erişimi yönetici tarafından kaldırıldı."
        case .deviceBanned: return "Bu cihaz güvenlik nedeniyle engellendi ve hesaba erişemiyor. Hata olduğunu düşünüyorsan destekle iletişime geç."
        case .suspended: return "Hesabın şu an kullanılamıyor. Ayrıntılar için destekle iletişime geç."
        case .sessionEnded: return "Güvenliğin için oturumun kapatıldı. Devam etmek için tekrar giriş yap."
        case .securityLogout: return "Güvenlik nedeniyle hesabınızdan çıkış yapıldı. Lütfen tekrar giriş yapın."
        }
    }

    var symbol: String {
        switch self {
        case .deviceLimit: return "iphone.slash"
        case .deviceRevoked: return "iphone.slash"
        case .deviceBanned: return "exclamationmark.shield.fill"
        case .suspended: return "hand.raised.fill"
        case .sessionEnded: return "lock.rotation"
        case .securityLogout: return "exclamationmark.shield.fill"
        }
    }

    init?(_ error: ClientError) {
        switch error {
        case .deviceLimit: self = .deviceLimit
        case .deviceRevoked: self = .deviceRevoked
        case .deviceBanned: self = .deviceBanned
        case .deviceMismatch: self = .securityLogout
        case .suspended: self = .suspended
        case .sessionEnded: self = .sessionEnded
        case .securityLogout: self = .securityLogout
        default: return nil
        }
    }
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
    @Published private(set) var lastServerDebug: ServerResponseDebug?

    var premium: Bool { (premiumUntil ?? .distantPast) > Date() }
    var devicesUsed: Int { devices.count }
    private var api: CodingAPI? { try? CodingAPI() }
    private var lastSync: Date?
    private var syncing: Task<Void, Never>?

    func refreshServerDebug() { lastServerDebug = CodingDebugStore.snapshot() }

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
        refreshServerDebug()
    }

    private func performSync() async {
        guard let api else { return }
        // Client-integrity telemetry runs before anything else and does not depend on account authentication. Strong
        // threats lock coding; weak diagnostics are reported but do not block normal service. Runs on every status
        // sync — launch, foreground and the periodic timer — so a threat that appears mid-session is caught too.
        if let threat = IntegrityGuard.scan() {
            await reportIntegrity(kind: threat.threat.rawValue, detail: threat.detail)
            if threat.threat.hardBlock {
                update(\.service, .integrityBlocked)
                return
            }
        }
        do {
            let status = try await api.status()
            update(\.registrationOpen, status.registration ?? true)
            update(\.support, status.support ?? "")
            if status.maintenance == true {
                update(\.service, .maintenance((status.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
                return
            }
            // The server can require a minimum app version; an older build must update before it can be used.
            if let min = status.minAppVersion, Self.appIsOlder(than: min) {
                update(\.service, .updateRequired(min))
                return
            }
            update(\.service, status.coding == "enabled" ? .ready : .codingOff)
        } catch {
            // A blocklisted client gets 403 blocked on every endpoint, status included: show the coding-paused screen.
            if let client = error as? ClientError, case .codingDisabled = client { update(\.service, .codingOff); return }
            // Keep a known maintenance state through a network blip; otherwise say we are offline.
            if case .maintenance = service { return }
            update(\.service, .offline)
            return
        }
        if signedIn { await refreshAccount() }
    }

    /// True when this build's short version is older than `minimum`, compared as dotted numeric components
    /// ("1.3.4" vs "1.4" -> older). Missing/non-numeric parts count as 0.
    static func appIsOlder(than minimum: String) -> Bool {
        let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let a = parts(current), b = parts(minimum)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    /// Central handling of server answers that change what the screen should show.
    func absorb(_ error: Error) {
        guard let client = error as? ClientError else { self.error = error.localizedDescription; return }
        switch client {
        case .maintenance(let note): update(\.service, .maintenance(note))
        case .codingDisabled: update(\.service, .codingOff)
        case .quota: update(\.service, .quotaReached)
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
            case .codingDisabled: absorb(client)  // blocklisted: show the paused screen, not a login error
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
    func features(module: Int, page: Int, part: String? = nil, dataset: String? = nil, open: Bool = false) async throws -> CodingModulePage {
        return try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(ModuleRequest(module: module, page: page, part: part, dataset: dataset, open: open), stage: .module, crypto: crypto, token: token, as: CodingModulePage.self)
        }
    }

    /// Reports a device/install integrity event. Authentication is opportunistic: a valid access token links the
    /// event to the account/device, while an expired or missing token falls back to anonymous reporting.
    @discardableResult
    func reportIntegrity(kind: String, detail: String = "") async -> Bool {
        guard let api else { return false }
        var meta = detail
        let snapshot = IntegrityGuard.deviceReport()
        if !snapshot.isEmpty { meta += (meta.isEmpty ? "" : " · ") + snapshot }
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        let body = ["kind": kind, "detail": String(meta.prefix(460)), "install_id": IntegrityGuard.installID(),
                    "app_version": version, "build": build]
        struct Ack: Decodable { let banned: Bool? }
        if let tokens: Tokens = SecureStore.read(api.storageKey) {
            if let ack: Ack = try? await api.request("api/v1/security/integrity-report", method: "POST", body: body, token: tokens.access) {
                return ack.banned ?? false
            }
        }
        // Expired credentials must not make a security event disappear.
        let ack: Ack? = try? await api.request("api/v1/security/integrity-report", method: "POST", body: body)
        return ack?.banned ?? false
    }

    /// The in-flight token refresh. Concurrent 401s coalesce onto this one /auth/refresh instead of each rotating the
    /// refresh token at once — which the server answers by revoking the session ("ended for your security"). @MainActor
    /// serialises access, so the check-and-set below needs no extra lock.
    private var refreshTask: Task<Tokens, Error>?

    /// Single-flight refresh: the first caller runs the rotation, any caller that arrives while it is in flight awaits
    /// the same result. The task is cleared once it finishes so a later expiry can refresh again.
    private func refreshTokens(_ api: CodingAPI, _ current: Tokens) async throws -> Tokens {
        if let existing = refreshTask { return try await existing.value }
        let task = Task { () throws -> Tokens in
            let fresh: Tokens = try await api.request("api/v1/auth/refresh", method: "POST", body: ["refresh_token": current.refresh])
            try SecureStore.write(fresh, key: api.storageKey)
            return fresh
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// Runs a call with the access token, refreshing it once when it has expired. Server-side account decisions
    /// (limit, revocation, suspension, ended session) sign this device out with a notice; maintenance and network
    /// errors never do.
    private func authorized<T>(_ call: (CodingAPI, String) async throws -> T) async throws -> T {
        guard let api, let tokens: Tokens = SecureStore.read(api.storageKey) else {
            update(\.signedIn, false)
            throw ClientError.credentials
        }
        do { return try await call(api, tokens.access) }
        catch ClientError.credentials {
            let fresh: Tokens
            do {
                fresh = try await refreshTokens(api, tokens)
            } catch let client as ClientError {
                if client.endsSession { endSession(notice: AccountNotice(client) ?? .sessionEnded) }
                throw client
            }
            do { return try await call(api, fresh.access) }
            catch let client as ClientError where client.endsSession {
                endSession(notice: AccountNotice(client) ?? .sessionEnded)
                throw client
            }
        } catch let client as ClientError where client.endsSession {
            endSession(notice: AccountNotice(client))
            throw client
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
        /// Optional OEM/ECU-specific execution recipe returned inside the encrypted, signed write plan.
        /// Absent on legacy servers, in which case the app keeps its existing compatible route.
        let profile: CodingWriteProfile?
    }
    private struct WriteResult: Decodable { let operation: String; let state: String }
    private struct PrepareMsg: Encodable { let module: Int; let feature: String; let value: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int; let part: String?; let dataset: String?; let did: String? }
    private struct RestoreMsg: Encodable { let operation: String; let current: String; let vin: String; let speed: Int; let rpm: Int; let millivolts: Int }
    private struct ResultMsg: Encodable { let operation: String; let observed: String?; let result: String }

    private func enforceIntegrityBeforeCoding() throws {
        if let threat = IntegrityGuard.scan() {
            Task { _ = await reportIntegrity(kind: threat.threat.rawValue, detail: threat.detail) }
            if threat.threat.hardBlock { throw ClientError.integrityBlocked }
        }
        let gate = IntegrityGuard.quickWriteGate()
        if let report = gate.report {
            // Verification-unavailable findings are weak telemetry, but a physical ECU write still fails closed.
            Task { _ = await reportIntegrity(kind: report.threat.rawValue, detail: report.detail) }
        }
        if gate.blocksWrite { throw ClientError.integrityBlocked }
    }

    func prepareWrite(module: Int, feature: String, value: String, current: String, vin: String, speed: Int, rpm: Int, millivolts: Int, part: String? = nil, dataset: String? = nil, did: String? = nil) async throws -> WritePlan {
        try enforceIntegrityBeforeCoding()
        return try await authorized { api, token in
            let crypto = try await api.codingEnvelope(token: token)
            return try await api.codingRequest(PrepareMsg(module: module, feature: feature, value: value, current: current, vin: vin, speed: speed, rpm: rpm, millivolts: millivolts, part: part, dataset: dataset, did: did),
                                               stage: .prepare, crypto: crypto, token: token, as: WritePlan.self)
        }
    }

    func prepareRestore(operation: String, current: String, vin: String, speed: Int, rpm: Int, millivolts: Int) async throws -> WritePlan {
        try enforceIntegrityBeforeCoding()
        return try await authorized { api, token in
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
