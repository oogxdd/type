import CryptoKit
import Foundation
import Security

/// Sign in with ChatGPT for ChatGPT plan usage (OpenAI's flow for
/// open-source and locally hosted apps): the app registers itself as the
/// user's agent, and its access token pays for Responses API requests from
/// the user's Plus or Pro plan instead of an API key. Used as the brain of
/// a GPT-Live call (`AICallBrain`). docs/IOS_AI_CALL.md has the details.
///
/// OpenAI's flow redirects to an HTTP loopback callback on 127.0.0.1, so
/// while the system sign-in sheet is up the app listens there itself.
/// Credentials live in this phone's Keychain, readable on a locked phone.
enum ChatGPTAccount {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    private static let authorize = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    private static let token = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let planScope = "chatgpt.tokens.use.direct"
    static let appName = "Type Swift"

    /// One sign-in, as OpenAI's docs lay it out.
    struct Credentials: Codable, Sendable {
        var email: String?
        var subject: String
        var client_id: String
        var ext_agent_host_id: String
        var id_token: String
        var access_token: String
        var refresh_token: String
        var expires_at: Date
        var earliest_refresh_at: Date?
        var scopes: [String]

        var canUsePlan: Bool { scopes.contains(ChatGPTAccount.planScope) }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Storage

    private static let service = "com.digital.type.swift.chatgpt"

    static var saved: Credentials? {
        guard let data = KeychainItem.read(service: service, account: "credentials") else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    private static func save(_ credentials: Credentials) throws {
        guard KeychainItem.save(try JSONEncoder().encode(credentials), service: service, account: "credentials") else {
            throw Failure(message: "Could not save the ChatGPT sign-in in the Keychain.")
        }
    }

    /// This phone's stable `ext_agent_host_id`, kept across sign-ins.
    private static var hostID: String {
        if let data = KeychainItem.read(service: service, account: "host"), let id = String(data: data, encoding: .utf8) {
            return id
        }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        _ = KeychainItem.save(Data(id.utf8), service: service, account: "host")
        return id
    }

    /// The issued client ID of the last sign-in, kept after signing out so a
    /// later sign-in reuses the registration.
    private static var registeredClient: String? {
        get { KeychainItem.read(service: service, account: "client").flatMap { String(data: $0, encoding: .utf8) } }
        set {
            if let newValue { _ = KeychainItem.save(Data(newValue.utf8), service: service, account: "client") }
        }
    }

    // MARK: Sign in

    @MainActor static func signIn() async throws -> Credentials {
        let host = hostID
        let previous = saved
        let client = previous?.client_id ?? registeredClient
        let state = random(), nonce = random(), verifier = random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let loopback = try await LoopbackCallback.start()
        defer { loopback.stop() }
        let redirect = "http://127.0.0.1:\(loopback.port)/auth/callback"
        var query: [(String, String)] = [
            ("response_type", "code"), ("redirect_uri", redirect), ("scope", scopes), ("resource", resource),
            ("state", state), ("nonce", nonce), ("code_challenge_method", "S256"), ("code_challenge", challenge),
            ("ext_agent_host_id", host),
        ]
        if let client {
            query.append(("client_id", client))
            if let previous {
                query.append(("id_token_hint", previous.id_token))
                if let email = previous.email { query.append(("login_hint", email)) }
            }
        } else {
            query += [("client_id", "dynamic_agent_client"), ("agent_name_hint", appName)]
        }
        var url = URLComponents(url: authorize, resolvingAgainstBaseURL: false)!
        url.percentEncodedQuery = form(query)
        let sheet = SignInSheet()
        sheet.open(url.url!) { loopback.cancel() }
        defer { sheet.close() }
        let callback = try await loopback.callback()
        var items: [String: String] = [:]
        for item in callback.queryItems ?? [] where items[item.name] == nil {
            if let value = item.value { items[item.name] = value }
        }
        guard items["state"] == state else { throw Failure(message: "The sign-in answer did not match. Try again.") }
        if let error = items["error"] {
            throw Failure(message: error == "access_denied" ? "ChatGPT sign-in was declined."
                          : "ChatGPT sign-in failed: \(error).")
        }
        guard let code = items["code"] else { throw Failure(message: "ChatGPT sign-in returned no code.") }
        let issued: String
        if let client {
            if let returned = items["client_id"], returned != client {
                throw Failure(message: "ChatGPT returned another app registration. Try again.")
            }
            issued = client
        } else {
            guard let returned = items["client_id"], returned != "dynamic_agent_client" else {
                throw Failure(message: "ChatGPT did not finish registering Type Swift. Try again.")
            }
            issued = returned
        }
        let tokens = try await exchange([
            ("grant_type", "authorization_code"), ("client_id", issued), ("code", code),
            ("code_verifier", verifier), ("redirect_uri", redirect), ("resource", resource),
        ])
        guard let idToken = tokens.id_token else { throw Failure(message: "ChatGPT returned no ID token.") }
        let claims = try await IDToken.verify(idToken, clientID: issued, nonce: nonce)
        if let previous, previous.client_id == issued, previous.subject != claims.subject {
            throw Failure(message: "That is a different ChatGPT account than the saved one. Sign out first.")
        }
        guard let refresh = tokens.refresh_token else { throw Failure(message: "ChatGPT returned no refresh token.") }
        let credentials = Credentials(
            email: claims.email, subject: claims.subject, client_id: issued, ext_agent_host_id: host,
            id_token: idToken, access_token: tokens.access_token, refresh_token: refresh,
            expires_at: Date.now.addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600)),
            earliest_refresh_at: tokens.earliest_refresh_at.map { Date(timeIntervalSince1970: $0) },
            scopes: (tokens.scope ?? "").split(separator: " ").map(String.init))
        try save(credentials)
        registeredClient = issued
        return credentials
    }

    /// Ends the renewable session at OpenAI, then forgets the tokens (the
    /// registration and host ID stay for a later sign-in).
    static func signOut() async -> Bool {
        guard let credentials = saved else { return true }
        var revoked = false
        if let endpoint = try? await configuration().revocation_endpoint, let url = URL(string: endpoint) {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form([("token", credentials.refresh_token), ("token_type_hint", "refresh_token"),
                                          ("client_id", credentials.client_id)]).utf8)
            revoked = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
        }
        KeychainItem.delete(service: service, account: "credentials")
        return revoked
    }

    // MARK: Tokens

    /// A valid access token, refreshed when it is about to expire, or when
    /// `renew` (the API refused the current one). Refreshes are serialized:
    /// the refresh token rotates.
    static func accessToken(renew: Bool = false) async throws -> String {
        try await Refresher.shared.token(renew: renew)
    }

    private actor Refresher {
        static let shared = Refresher()
        private var running: Task<String, Error>?

        func token(renew: Bool) async throws -> String {
            if let running { return try await running.value }
            guard let credentials = ChatGPTAccount.saved else {
                throw Failure(message: "Sign in with ChatGPT in Type Swift → Settings → AI call.")
            }
            if !renew {
                guard credentials.expires_at < Date.now.addingTimeInterval(120) else { return credentials.access_token }
                if let earliest = credentials.earliest_refresh_at, earliest > .now, credentials.expires_at > .now {
                    return credentials.access_token
                }
            }
            let task = Task { try await ChatGPTAccount.refresh(credentials) }
            running = task
            defer { running = nil }
            return try await task.value
        }
    }

    private static func refresh(_ old: Credentials) async throws -> String {
        let tokens: TokenResponse
        do {
            tokens = try await exchange([("grant_type", "refresh_token"), ("client_id", old.client_id),
                                         ("refresh_token", old.refresh_token), ("resource", resource)])
        } catch let failure as TokenFailure {
            let unusable = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                            "refresh_token_invalidated", "refresh_token_reused"]
            if unusable.contains(failure.code) {
                KeychainItem.delete(service: service, account: "credentials")
                throw Failure(message: "The ChatGPT sign-in expired. Sign in again in Settings → AI call.")
            }
            throw Failure(message: "Could not renew the ChatGPT sign-in: \(failure.code).")
        }
        var credentials = old
        credentials.access_token = tokens.access_token
        if let refresh = tokens.refresh_token { credentials.refresh_token = refresh }
        if let id = tokens.id_token { credentials.id_token = id }
        if let scope = tokens.scope { credentials.scopes = scope.split(separator: " ").map(String.init) }
        credentials.expires_at = Date.now.addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600))
        credentials.earliest_refresh_at = tokens.earliest_refresh_at.map { Date(timeIntervalSince1970: $0) }
        try save(credentials)
        return credentials.access_token
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let expires_in: Int?
        let scope: String?
        let earliest_refresh_at: Double?
    }

    private struct TokenFailure: Error { let code: String }

    private static func exchange(_ fields: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = (body?["error"] as? String) ?? ((body?["error"] as? [String: Any])?["code"] as? String)
                ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw TokenFailure(code: code)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    // MARK: Models

    struct Model: Decodable, Identifiable, Sendable {
        let slug: String
        let display_name: String?
        let visibility: String?
        var id: String { slug }
    }

    /// The account's model catalog, in OpenAI's order.
    static func models() async throws -> [Model] {
        var request = URLRequest(url: URL(string: "\(resource)/models")!)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "Could not list models (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        struct Catalog: Decodable { let models: [Model] }
        return try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" }
    }

    // MARK: Helpers

    struct Configuration: Decodable {
        let jwks_uri: String
        let revocation_endpoint: String?
    }

    static func configuration() async throws -> Configuration {
        let url = URL(string: "\(issuer)/.well-known/openid-configuration")!
        return try JSONDecoder().decode(Configuration.self, from: try await URLSession.shared.data(from: url).0)
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URL
    }

    /// `application/x-www-form-urlencoded`, also for the authorize query.
    static func form(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }
}
