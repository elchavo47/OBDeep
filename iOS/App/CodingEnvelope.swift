import CryptoKit
import Foundation
import Security

struct CodingKeysResponse: Decodable {
    let exchange: String
    let signing: String
}

struct CodingBox: Decodable {
    let requestID: String
    let payload: String
    let signature: String

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case payload
        case signature
    }
}

enum CodingEnvelopeError: Error {
    case malformed, signature, expired
}

enum CodingOperationStage: String {
    case prepare, authorize, result, restore, module, modules, search
}

struct CodingEnvelope {
    private let exchange = Curve25519.KeyAgreement.PrivateKey()
    private let serverExchange: Curve25519.KeyAgreement.PublicKey
    private let serverSigning: Curve25519.Signing.PublicKey

    init(server: CodingKeysResponse, knownSigningKey: String) throws {
        guard let signing = Data(base64Encoded: server.signing),
              let pinned = Data(base64Encoded: knownSigningKey), signing == pinned,
              let peer = Data(base64Encoded: server.exchange) else { throw CodingEnvelopeError.signature }
        serverExchange = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        serverSigning = try Curve25519.Signing.PublicKey(rawRepresentation: signing)
    }

    private func derive(_ stamp: Data, direction: String) throws -> SymmetricKey {
        let secret = try exchange.sharedSecretFromKeyAgreement(with: serverExchange)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: stamp,
            sharedInfo: Data("obdeep/coding/v1/\(direction)".utf8), outputByteCount: 32)
    }

    func request<T: Encodable>(_ message: T, stage: CodingOperationStage) throws -> (body: [String: String], stamp: Data) {
        var random = [UInt8](repeating: 0, count: 16)
        let status = random.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let address = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, bytes.count, address)
        }
        guard status == errSecSuccess else { throw CodingEnvelopeError.malformed }
        let stamp = Data(random)
        let key = try derive(stamp, direction: "request")
        let binding = Data((stage.rawValue + ":").utf8) + stamp
        let wrapped = try JSONEncoder().encode(message)
        guard var dictionary = try JSONSerialization.jsonObject(with: wrapped) as? [String: Any] else {
            throw CodingEnvelopeError.malformed
        }
        dictionary["at"] = Int(Date().timeIntervalSince1970)
        let bytes = try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys])
        let sealed = try AES.GCM.seal(bytes, using: key, authenticating: binding)
        guard let combined = sealed.combined else { throw CodingEnvelopeError.malformed }
        return ([
            "request_id": stamp.base64EncodedString(),
            "client_key": exchange.publicKey.rawRepresentation.base64EncodedString(),
            "payload": combined.base64EncodedString()
        ], stamp)
    }

    func response<T: Decodable>(_ reply: CodingBox, stage: CodingOperationStage, stamp: Data, as type: T.Type) throws -> T {
        let binding = Data((stage.rawValue + ":").utf8) + stamp
        guard Data(base64Encoded: reply.requestID) == stamp, let signature = Data(base64Encoded: reply.signature),
              serverSigning.isValidSignature(signature, for: binding + Data((":" + reply.payload).utf8)),
              let combined = Data(base64Encoded: reply.payload) else { throw CodingEnvelopeError.signature }
        let key = try derive(stamp, direction: "response")
        let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key, authenticating: binding)
        return try JSONDecoder().decode(type, from: opened)
    }
}
