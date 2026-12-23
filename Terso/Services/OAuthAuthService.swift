import AuthenticationServices
import CryptoKit
import Foundation
import Network
import UIKit

enum OAuthError: LocalizedError, Equatable, Sendable {
    case userCancelled
    case chatGPTRegistrationRestricted
    case chatGPTRegionUnavailable
    case networkOrExpired(String?)

    var errorDescription: String? {
        switch self {
        case .userCancelled:
            nil
        case .chatGPTRegistrationRestricted:
            "OpenAI 当前未开放此应用的直接登录，可改用 OpenRouter 网页登录或手动配置密钥。"
        case .chatGPTRegionUnavailable:
            "当前地区或账号暂不支持此方式，可改用 OpenRouter 或手动配置密钥。"
        case .networkOrExpired:
            "网络异常或授权已过期，请重试。"
        }
    }

    var alertTitle: String {
        switch self {
        case .userCancelled: ""
        case .chatGPTRegistrationRestricted: "暂不支持直连 ChatGPT"
        case .chatGPTRegionUnavailable: "ChatGPT 登录不可用"
        case .networkOrExpired: "登录未完成"
        }
    }
}

struct ChatGPTModelOption: Identifiable, Codable, Hashable, Sendable {
    let slug: String
    let displayName: String
    let supportedReasoningLevels: [ReasoningEffort]
    let defaultReasoningLevel: ReasoningEffort?

    var id: String { slug }

    init(
        slug: String,
        displayName: String,
        supportedReasoningLevels: [ReasoningEffort] = [],
        defaultReasoningLevel: ReasoningEffort? = nil
    ) {
        self.slug = slug
        self.displayName = displayName
        self.supportedReasoningLevels = supportedReasoningLevels
        self.defaultReasoningLevel = defaultReasoningLevel
    }
}

nonisolated enum ChatGPTModelParser {
    static func parseModels(from json: [String: Any]) -> [ChatGPTModelOption] {
        if let models = json["models"] as? [[String: Any]] {
            let listed = models.compactMap { item -> ChatGPTModelOption? in
                guard let slug = item["slug"] as? String, !slug.isEmpty else { return nil }
                let visibility = (item["visibility"] as? String) ?? "list"
                guard visibility == "list" else { return nil }
                let display = (item["display_name"] as? String) ?? slug
                let levels = parseReasoningLevels(from: item["supported_reasoning_levels"])
                let defaultLevel = (item["default_reasoning_level"] as? String)
                    .map { ReasoningEffort(rawValue: $0) }
                    .flatMap { $0.rawValue.isEmpty ? nil : $0 }
                return ChatGPTModelOption(
                    slug: slug,
                    displayName: display,
                    supportedReasoningLevels: levels,
                    defaultReasoningLevel: defaultLevel
                )
            }
            if !listed.isEmpty { return listed }
        }

        if let dataList = json["data"] as? [[String: Any]] {
            return dataList.compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let levels = parseReasoningLevels(from: item["supported_reasoning_levels"])
                let defaultLevel = (item["default_reasoning_level"] as? String)
                    .map { ReasoningEffort(rawValue: $0) }
                    .flatMap { $0.rawValue.isEmpty ? nil : $0 }
                return ChatGPTModelOption(
                    slug: id,
                    displayName: id,
                    supportedReasoningLevels: levels,
                    defaultReasoningLevel: defaultLevel
                )
            }
        }
        return []
    }

    static func parseReasoningLevels(from raw: Any?) -> [ReasoningEffort] {
        var result: [ReasoningEffort] = []
        if let objects = raw as? [[String: Any]] {
            for obj in objects {
                if let effortStr = (obj["effort"] as? String) ?? (obj["level"] as? String),
                   !effortStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let effort = ReasoningEffort(rawValue: effortStr)
                    if !result.contains(effort) {
                        result.append(effort)
                    }
                }
            }
        } else if let strings = raw as? [String] {
            for effortStr in strings where !effortStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let effort = ReasoningEffort(rawValue: effortStr)
                if !result.contains(effort) {
                    result.append(effort)
                }
            }
        }
        return result
    }
}

nonisolated struct OAuthPKCE: Sendable {
    let verifier: String
    let challenge: String
    let state: String
    let nonce: String

    static func generate() -> OAuthPKCE {
        let verifier = randomURLSafeString(byteCount: 32)
        let challenge = sha256Base64URL(verifier)
        let state = randomURLSafeString(byteCount: 16)
        let nonce = randomURLSafeString(byteCount: 16)
        return OAuthPKCE(verifier: verifier, challenge: challenge, state: state, nonce: nonce)
    }

    static func sha256Base64URL(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return base64URLEncode(Data(digest))
    }

    static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Ensures `ext_agent_host_id` strictly complies with OpenAI's URN requirement (`urn:uuid:<uuidv4>`).
    static func normalizeHostID(_ existing: String?) -> String {
        if let raw = existing?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if raw.hasPrefix("urn:uuid:") || raw.hasPrefix("urn:ietf:params:oauth:jwk-thumbprint:") {
                return raw
            }
            if UUID(uuidString: raw) != nil {
                return "urn:uuid:\(raw.lowercased())"
            }
        }
        return "urn:uuid:\(UUID().uuidString.lowercased())"
    }

    static func queryItems(from url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems
        else { return [:] }
        var map: [String: String] = [:]
        for item in items {
            if let value = item.value {
                map[item.name] = value
            }
        }
        return map
    }

    /// Best-effort extraction of display email/name from an OIDC JWT id_token payload (display only).
    static func extractEmailFromJWT(_ jwt: String?) -> String? {
        guard let jwt else { return nil }
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 {
            payload += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return (json["email"] as? String) ?? (json["name"] as? String)
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var acquired = false

    func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !acquired else { return false }
        acquired = true
        return true
    }
}

/// Ephemeral local loopback server on `127.0.0.1` that bridges RFC 8252 loopback OAuth redirects
/// into the app's custom URL scheme so `ASWebAuthenticationSession` closes automatically on iOS.
private final class LoopbackOAuthRedirector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "terso.oauth.loopback")
    private var listener: NWListener?
    private let targetScheme: String

    init(targetScheme: String = "terso") {
        self.targetScheme = targetScheme
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard once.tryAcquire() else { return }
                    if let port = listener.port?.rawValue {
                        continuation.resume(returning: port)
                    } else {
                        continuation.resume(throwing: OAuthError.networkOrExpired("无法启动本地回调"))
                    }
                case .failed(let error):
                    guard once.tryAcquire() else { return }
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection: connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let queryString: String
            if let data, let requestText = String(data: data, encoding: .utf8),
               let firstLine = requestText.components(separatedBy: "\r\n").first {
                let parts = firstLine.split(separator: " ")
                if parts.count >= 2 {
                    let path = String(parts[1])
                    if let qIdx = path.firstIndex(of: "?") {
                        queryString = String(path[qIdx...])
                    } else {
                        queryString = ""
                    }
                } else {
                    queryString = ""
                }
            } else {
                queryString = ""
            }

            let redirectLocation = "\(self.targetScheme)://oauth-callback\(queryString)"
            let response = "HTTP/1.1 302 Found\r\nLocation: \(redirectLocation)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}

struct ChatGPTOAuthTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date?
    var clientID: String
    var email: String?
    var grantedScopes: String?

    var hasPlanUsageScope: Bool {
        guard let grantedScopes else { return true }
        return grantedScopes.contains("chatgpt.tokens.use.direct")
    }
}

@MainActor
final class OAuthAuthService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let callbackScheme = "terso"
    static let openAIResource = "https://api.openai.com/v1"

    private let keychain: KeychainStore
    private let defaults: UserDefaults
    private let session: URLSession
    private var activeWebSession: ASWebAuthenticationSession?
    private weak var anchorWindow: UIWindow?

    private enum KeychainAccounts {
        static let openRouterKey = "oauth.openrouter.apiKey"
        static let chatGPTTokens = "oauth.chatgpt.tokens.v1"
    }

    private enum DefaultsKeys {
        static let chatGPTHostID = "terso.oauth.chatgpt.hostID"
        static let chatGPTClientID = "terso.oauth.chatgpt.clientID"
    }

    init(
        keychain: KeychainStore = KeychainStore(),
        defaults: UserDefaults = .standard,
        session: URLSession = .shared
    ) {
        self.keychain = keychain
        self.defaults = defaults
        self.session = session
        super.init()
    }

    // MARK: - Stored Credentials

    func loadOpenRouterKey() -> String? {
        keychain.loadSecret(forAccount: KeychainAccounts.openRouterKey)
    }

    func signOutOpenRouter() {
        keychain.deleteSecret(forAccount: KeychainAccounts.openRouterKey)
    }

    func loadChatGPTTokens() -> ChatGPTOAuthTokens? {
        guard let raw = keychain.loadSecret(forAccount: KeychainAccounts.chatGPTTokens),
              let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(ChatGPTOAuthTokens.self, from: data)
    }

    private func saveChatGPTTokens(_ tokens: ChatGPTOAuthTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        guard let encoded = String(data: data, encoding: .utf8) else { return }
        try keychain.saveSecret(encoded, forAccount: KeychainAccounts.chatGPTTokens)
        defaults.set(tokens.clientID, forKey: DefaultsKeys.chatGPTClientID)
    }

    func signOutChatGPT() {
        keychain.deleteSecret(forAccount: KeychainAccounts.chatGPTTokens)
    }

    private var persistentHostID: String {
        let existing = defaults.string(forKey: DefaultsKeys.chatGPTHostID)
        let normalized = OAuthPKCE.normalizeHostID(existing)
        if existing != normalized {
            defaults.set(normalized, forKey: DefaultsKeys.chatGPTHostID)
        }
        return normalized
    }

    // MARK: - OpenRouter OAuth PKCE

    func signInWithOpenRouter(anchor: UIWindow?) async throws -> String {
        self.anchorWindow = anchor
        let pkce = OAuthPKCE.generate()
        let loopback = LoopbackOAuthRedirector(targetScheme: Self.callbackScheme)
        let port = try await loopback.start()
        defer { loopback.stop() }

        let callbackURLString = "http://127.0.0.1:\(port)/auth/callback"
        var components = URLComponents(string: "https://openrouter.ai/auth")!
        components.queryItems = [
            URLQueryItem(name: "callback_url", value: callbackURLString),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let authURL = components.url else {
            throw OAuthError.networkOrExpired(nil)
        }

        let returnedURL = try await runWebAuthSession(url: authURL)
        let params = OAuthPKCE.queryItems(from: returnedURL)
        guard let code = params["code"], !code.isEmpty else {
            throw OAuthError.networkOrExpired("缺少授权码")
        }

        let key = try await exchangeOpenRouterCode(code: code, verifier: pkce.verifier)
        try keychain.saveSecret(key, forAccount: KeychainAccounts.openRouterKey)
        return key
    }

    private func exchangeOpenRouterCode(code: String, verifier: String) async throws -> String {
        guard let url = URL(string: "https://openrouter.ai/api/v1/auth/keys") else {
            throw OAuthError.networkOrExpired(nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "code": code,
            "code_verifier": verifier,
            "code_challenge_method": "S256",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = json["key"] as? String,
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw OAuthError.networkOrExpired("OpenRouter 换取凭据失败")
        }
        return key
    }

    // MARK: - Sign in with ChatGPT (OpenAI OAuth 2.0 + PKCE + Dynamic Registration)

    func signInWithChatGPT(anchor: UIWindow?, forceConsent: Bool = false) async throws -> ChatGPTOAuthTokens {
        self.anchorWindow = anchor
        let pkce = OAuthPKCE.generate()
        let loopback = LoopbackOAuthRedirector(targetScheme: Self.callbackScheme)
        let port = try await loopback.start()
        defer { loopback.stop() }

        let redirectURI = "http://127.0.0.1:\(port)/auth/callback"
        let savedClientID = defaults.string(forKey: DefaultsKeys.chatGPTClientID)
        let isDynamicBootstrap = (savedClientID == nil || savedClientID?.isEmpty == true || savedClientID == "dynamic_agent_client")
        let requestClientID = isDynamicBootstrap ? "dynamic_agent_client" : savedClientID!

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: requestClientID),
            URLQueryItem(name: "ext_agent_host_id", value: persistentHostID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
            URLQueryItem(name: "resource", value: Self.openAIResource),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "nonce", value: pkce.nonce),
        ]
        if isDynamicBootstrap {
            queryItems.append(URLQueryItem(name: "agent_name_hint", value: "Terso"))
        } else if !forceConsent, let existing = loadChatGPTTokens(), let idToken = existing.idToken, !idToken.isEmpty {
            queryItems.append(URLQueryItem(name: "id_token_hint", value: idToken))
        }
        if forceConsent {
            queryItems.append(URLQueryItem(name: "prompt", value: "consent"))
        }

        var components = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        components.queryItems = queryItems
        guard let authURL = components.url else {
            throw OAuthError.networkOrExpired(nil)
        }

        let returnedURL = try await runWebAuthSession(url: authURL)
        let params = OAuthPKCE.queryItems(from: returnedURL)

        if let errorCode = params["error"]?.lowercased() {
            let description = (params["error_description"] ?? "").lowercased()
            if errorCode == "access_denied" {
                throw OAuthError.userCancelled
            }
            if errorCode == "unauthorized_client" || errorCode == "invalid_client" || description.contains("client") {
                defaults.removeObject(forKey: DefaultsKeys.chatGPTClientID)
                throw OAuthError.chatGPTRegistrationRestricted
            }
            if description.contains("region") || description.contains("country") || description.contains("unsupported") || description.contains("eligible") {
                throw OAuthError.chatGPTRegionUnavailable
            }
            throw OAuthError.networkOrExpired(params["error_description"] ?? errorCode)
        }

        guard params["state"] == pkce.state, let code = params["code"], !code.isEmpty else {
            throw OAuthError.networkOrExpired("授权回调校验失败")
        }

        let issuedClientID = params["client_id"] ?? requestClientID
        guard issuedClientID != "dynamic_agent_client", !issuedClientID.isEmpty else {
            throw OAuthError.chatGPTRegistrationRestricted
        }
        // Persist issued client_id before exchanging the code so a failed exchange can reuse it.
        defaults.set(issuedClientID, forKey: DefaultsKeys.chatGPTClientID)

        let tokens = try await exchangeChatGPTCode(
            code: code,
            verifier: pkce.verifier,
            redirectURI: redirectURI,
            clientID: issuedClientID
        )
        try saveChatGPTTokens(tokens)
        return tokens
    }

    private func exchangeChatGPTCode(
        code: String,
        verifier: String,
        redirectURI: String,
        clientID: String
    ) async throws -> ChatGPTOAuthTokens {
        guard let url = URL(string: "https://auth.openai.com/api/accounts/oauth/token") else {
            throw OAuthError.networkOrExpired(nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "resource", value: Self.openAIResource),
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthError.networkOrExpired(nil)
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8)?.lowercased() ?? ""
            if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
                if bodyText.contains("invalid_client") || bodyText.contains("unauthorized_client") {
                    defaults.removeObject(forKey: DefaultsKeys.chatGPTClientID)
                    throw OAuthError.chatGPTRegistrationRestricted
                }
                if bodyText.contains("region") || bodyText.contains("eligible") || bodyText.contains("plan") {
                    throw OAuthError.chatGPTRegionUnavailable
                }
            }
            throw OAuthError.networkOrExpired("HTTP \(http.statusCode)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty
        else {
            throw OAuthError.networkOrExpired("响应缺少 access_token")
        }

        let refreshToken = json["refresh_token"] as? String
        let idToken = json["id_token"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue
        let expiresAt = expiresIn.map { Date().addingTimeInterval($0) }
        let email = OAuthPKCE.extractEmailFromJWT(idToken)
        let scopes = json["scope"] as? String

        return ChatGPTOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            expiresAt: expiresAt,
            clientID: clientID,
            email: email,
            grantedScopes: scopes
        )
    }

    /// Returns a fresh ChatGPT access token, refreshing automatically if within 120s of expiry.
    func validChatGPTAccessToken() async -> String? {
        guard let tokens = loadChatGPTTokens(), tokens.hasPlanUsageScope else { return nil }
        if let expiresAt = tokens.expiresAt, expiresAt.timeIntervalSinceNow > 120 {
            return tokens.accessToken
        }
        if tokens.expiresAt == nil {
            return tokens.accessToken
        }
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty,
              let url = URL(string: "https://auth.openai.com/api/accounts/oauth/token")
        else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: tokens.clientID),
            URLQueryItem(name: "resource", value: Self.openAIResource),
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccess = json["access_token"] as? String, !newAccess.isEmpty
            else { return nil }

            let newRefresh = (json["refresh_token"] as? String) ?? refreshToken
            let newIDToken = (json["id_token"] as? String) ?? tokens.idToken
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
            let updated = ChatGPTOAuthTokens(
                accessToken: newAccess,
                refreshToken: newRefresh,
                idToken: newIDToken,
                expiresAt: Date().addingTimeInterval(expiresIn),
                clientID: tokens.clientID,
                email: OAuthPKCE.extractEmailFromJWT(newIDToken) ?? tokens.email,
                grantedScopes: (json["scope"] as? String) ?? tokens.grantedScopes
            )
            try? saveChatGPTTokens(updated)
            return newAccess
        } catch {
            return nil
        }
    }

    /// Lists models available to the signed-in ChatGPT account per OpenAI SIWC documentation.
    func fetchChatGPTModels(accessToken: String) async -> [ChatGPTModelOption] {
        guard let url = URL(string: "https://api.openai.com/v1/models") else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [] }

            return ChatGPTModelParser.parseModels(from: json)
        } catch {
            return []
        }
    }

    // MARK: - ASWebAuthenticationSession

    private func runWebAuthSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let webSession = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Self.callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeWebSession = nil
                }
                if let authError = error as? ASWebAuthenticationSessionError,
                   authError.code == .canceledLogin {
                    continuation.resume(throwing: OAuthError.userCancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: OAuthError.networkOrExpired(error.localizedDescription))
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: OAuthError.networkOrExpired(nil))
                    return
                }
                continuation.resume(returning: callbackURL)
            }
            webSession.presentationContextProvider = self
            webSession.prefersEphemeralWebBrowserSession = false
            self.activeWebSession = webSession
            if !webSession.start() {
                self.activeWebSession = nil
                continuation.resume(throwing: OAuthError.networkOrExpired("无法打开系统登录页"))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let anchorWindow {
            return anchorWindow
        }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
