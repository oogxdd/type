import Foundation
import Security

/// Checks the ID token as OpenAI requires: RS256 signature against the
/// published keys, issuer, audience, expiry and the attempt's nonce.
enum IDToken {
    struct Claims {
        let subject: String
        let email: String?
    }

    static func verify(_ token: String, clientID: String, nonce: String) async throws -> Claims {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]), let payloadData = Data(base64URL: parts[1]),
              let signature = Data(base64URL: parts[2]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else { throw ChatGPTAccount.Failure(message: "The ID token is malformed.") }
        guard header["alg"] as? String == "RS256" else {
            throw ChatGPTAccount.Failure(message: "The ID token uses an unexpected algorithm.")
        }
        let key = try await publicKey(id: header["kid"] as? String)
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData,
                                    signature as CFData, &error) else {
            throw ChatGPTAccount.Failure(message: "The ID token's signature is not valid.")
        }
        let audience = (payload["aud"] as? String).map { [$0] } ?? (payload["aud"] as? [String]) ?? []
        guard payload["iss"] as? String == ChatGPTAccount.issuer, audience.contains(clientID),
              let expiry = payload["exp"] as? Double, Date(timeIntervalSince1970: expiry) > .now,
              payload["nonce"] as? String == nonce, let subject = payload["sub"] as? String
        else { throw ChatGPTAccount.Failure(message: "The ID token did not check out (issuer, audience, expiry or nonce).") }
        return Claims(subject: subject, email: payload["email"] as? String)
    }

    private static func publicKey(id: String?) async throws -> SecKey {
        let configuration = try await ChatGPTAccount.configuration()
        guard let url = URL(string: configuration.jwks_uri) else { throw ChatGPTAccount.Failure(message: "No JWKS.") }
        struct Keys: Decodable {
            struct Key: Decodable { let kid: String?; let kty: String; let n: String?; let e: String? }
            let keys: [Key]
        }
        let keys = try JSONDecoder().decode(Keys.self, from: try await URLSession.shared.data(from: url).0).keys
        guard let jwk = keys.first(where: { $0.kty == "RSA" && (id == nil || $0.kid == id) }),
              let modulus = jwk.n.flatMap({ Data(base64URL: $0) }), let exponent = jwk.e.flatMap({ Data(base64URL: $0) })
        else { throw ChatGPTAccount.Failure(message: "No signing key for the ID token.") }
        // PKCS#1 RSAPublicKey: SEQUENCE { INTEGER modulus, INTEGER exponent }.
        let der = DER.sequence(DER.integer(modulus) + DER.integer(exponent))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(Data(der) as CFData, attributes as CFDictionary, nil) else {
            throw ChatGPTAccount.Failure(message: "Could not read the signing key.")
        }
        return key
    }

    private enum DER {
        static func length(_ count: Int) -> [UInt8] {
            if count < 0x80 { return [UInt8(count)] }
            var bytes: [UInt8] = []
            var value = count
            while value > 0 {
                bytes.insert(UInt8(value & 0xFF), at: 0)
                value >>= 8
            }
            return [0x80 | UInt8(bytes.count)] + bytes
        }

        static func integer(_ data: Data) -> [UInt8] {
            var bytes = Array(data.drop { $0 == 0 })
            if bytes.isEmpty { bytes = [0] }
            if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
            return [0x02] + length(bytes.count) + bytes
        }

        static func sequence(_ content: [UInt8]) -> [UInt8] { [0x30] + length(content.count) + content }
    }
}

/// The URL-safe, unpadded base64 of tokens and PKCE values.
extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
