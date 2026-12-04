import Combine
import CryptoKit
import Foundation
import Security

private enum ClientError: LocalizedError {
    case address, pin, response, credentials, storage
    var errorDescription: String? {
        switch self {
        case .address: return "Geçerli bir HTTPS adresi gir."
        case .pin: return "Hesap için sunucunun SHA-256 sertifika parmak izi gerekli."
        case .response: return "Sunucu yanıtı doğrulanamadı."
        case .credentials: return "Hesap veya oturum doğrulanamadı."
        case .storage: return "Oturum Keychain’e kaydedilemedi."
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

    init(address: String, fingerprints: String, authenticated: Bool = false) throws {
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let url = components.url else { throw ClientError.address }
        let values = fingerprints.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        let decoded = values.compactMap { Data(base64Encoded: String($0)) }.filter { $0.count == 32 }
        guard values.count == decoded.count, decoded.count <= 2, !authenticated || !decoded.isEmpty else { throw ClientError.pin }
        base = url
        pins = Set(decoded)
    }

    fileprivate func request<T: Decodable>(_ path: String, method: String = "GET", body: [String: String]? = nil,
                                           token: String? = nil) async throws -> T {
        guard let host = base.host else { throw ClientError.address }
        let url = path.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1), isDirectory: false) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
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
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.response }
        if http.statusCode == 401 { throw ClientError.credentials }
        guard http.statusCode == 200, data.count <= 16_384 else { throw ClientError.response }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func health() async throws -> Bool {
        let health: Health = try await request("api/v1/status")
        return health.service == "obdeep" && ["enabled", "disabled"].contains(health.coding)
    }

    func codingEnvelope(token: String, signingKey: String) async throws -> CodingEnvelope {
        guard !pins.isEmpty else { throw ClientError.pin }
        let keys: CodingKeysResponse = try await request("api/v1/coding/keys", token: token)
        return try CodingEnvelope(server: keys, knownSigningKey: signingKey)
    }

    func codingRequest<Message: Encodable, Result: Decodable>(
        _ message: Message, stage: CodingOperationStage, crypto: CodingEnvelope, token: String, as type: Result.Type
    ) async throws -> Result {
        guard !pins.isEmpty else { throw ClientError.pin }
        let outgoing = try crypto.request(message, stage: stage)
        let incoming: CodingBox = try await request("api/v1/coding/" + stage.rawValue, method: "POST",
                                                    body: outgoing.body, token: token)
        return try crypto.response(incoming, stage: stage, stamp: outgoing.stamp, as: type)
    }

    fileprivate var storageKey: String {
        let trust = pins.map { $0.base64EncodedString() }.sorted().joined(separator: ",")
        return base.absoluteString + "|" + trust
    }

    private struct Health: Codable { let service: String; let coding: String }
}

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
    @Published var error: String?

    func load(_ address: String, fingerprints: String) {
        guard let api = try? CodingAPI(address: address, fingerprints: fingerprints, authenticated: true) else {
            signedIn = false
            return
        }
        let tokens: Tokens? = SecureStore.read(api.storageKey)
        signedIn = tokens != nil
    }

    func login(_ address: String, fingerprints: String, name: String, password: String) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let api = try CodingAPI(address: address, fingerprints: fingerprints, authenticated: true)
            let device: String
            if let existing: String = SecureStore.read("device") { device = existing }
            else {
                device = UUID().uuidString
                try SecureStore.write(device, key: "device")
            }
            let tokens: Tokens = try await api.request("api/v1/auth/session", method: "POST", body: [
                "name": name, "password": password, "device": device
            ])
            try SecureStore.write(tokens, key: api.storageKey)
            signedIn = true
        } catch { self.error = error.localizedDescription }
    }

    func validate(_ address: String, fingerprints: String, logout: Bool = false) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let api = try CodingAPI(address: address, fingerprints: fingerprints, authenticated: true)
            guard var tokens: Tokens = SecureStore.read(api.storageKey) else {
                signedIn = false
                return
            }
            func verify(_ tokens: Tokens) async throws {
                if logout {
                    let receipt: Logout = try await api.request("api/v1/auth/logout", method: "POST", token: tokens.access)
                    guard receipt.revoked else { throw ClientError.response }
                } else {
                    let _: Catalog = try await api.request("api/v1/coding/features", token: tokens.access)
                }
            }
            do { try await verify(tokens) }
            catch ClientError.credentials {
                do {
                    tokens = try await api.request("api/v1/auth/refresh", method: "POST", body: ["refresh_token": tokens.refresh])
                    try SecureStore.write(tokens, key: api.storageKey)
                    try await verify(tokens)
                } catch ClientError.credentials {
                    SecureStore.delete(api.storageKey)
                    signedIn = false
                    throw ClientError.credentials
                }
            }
            if logout {
                SecureStore.delete(api.storageKey)
                signedIn = false
            }
        } catch { self.error = error.localizedDescription }
    }

    private struct Logout: Decodable { let revoked: Bool }
    private struct Catalog: Decodable { let enabled: Bool }
}
