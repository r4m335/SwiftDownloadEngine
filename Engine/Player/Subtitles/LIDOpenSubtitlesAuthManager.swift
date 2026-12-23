import Foundation
#if canImport(Combine)
import Combine
#endif

/// Errors emitted by the optional subtitle account authentication manager and API client.
public enum SubtitleProviderError: LocalizedError, Equatable, Sendable {
    case missingAPIKey
    case invalidAPIKey
    case unauthorized
    case rateLimited(retryAfterSeconds: Int?)
    case expiredDownloadLink
    case badStatus(Int, String?)
    case invalidResponse
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Online subtitle service is not configured for this build."
        case .invalidAPIKey:
            return "Subtitle service configuration was rejected."
        case .unauthorized:
            return "Your subtitle account session has expired. Please sign in again or continue anonymously."
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter > 0 {
                return "Subtitle search rate limit reached. Try again in \(retryAfter)s."
            }
            return "Subtitle search rate limit reached. Please try again later."
        case .expiredDownloadLink:
            return "The subtitle download link expired. Please search again."
        case .badStatus(let code, let detail):
            if let detail, !detail.isEmpty {
                return "Subtitle request failed (HTTP \(code)): \(detail)"
            }
            return "Subtitle request failed (HTTP \(code))."
        case .invalidResponse:
            return "Received an invalid response from the subtitle service."
        case .networkFailure(let message):
            return "Subtitle network error: \(message)"
        }
    }
}

/// Optional Keychain-backed authentication manager for the official OpenSubtitles REST API v1.
/// Users can always search and download anonymously without signing in.
/// API keys and bearer tokens are never hardcoded or written to logs.
@MainActor
public final class LIDOpenSubtitlesAuthManager: ObservableObject {
    public static let shared = LIDOpenSubtitlesAuthManager()

    private static let keychainService = "com.r4m335.SwiftDownloadEngine.subtitles"
    private static let tokenKey = "opensubtitles.token"
    private static let usernameKey = "opensubtitles.username"
    private static let apiKeyInfoPlistKey = "OPENSUBTITLES_API_KEY"
    private static let apiKeyEnvName = "OPENSUBTITLES_API_KEY"

    @Published public private(set) var isSignedIn: Bool = false
    @Published public private(set) var accountUsername: String? = nil
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var lastErrorMessage: String? = nil

    private let baseURL: String
    private let userAgent: String
    private let urlSession: URLSession
    private let keychain: KeychainManager
    private var explicitAPIKey: String?

    public init(
        baseURL: String = "https://api.opensubtitles.com/api/v1",
        userAgent: String = "LIDDownloadManager v1.0",
        apiKey: String? = nil,
        urlSession: URLSession = .shared,
        keychain: KeychainManager = .shared
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.userAgent = userAgent
        self.explicitAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.urlSession = urlSession
        self.keychain = keychain
        restoreSessionFromKeychain()
    }

    /// Resolves the runtime API key from explicit injection, Info.plist, or environment.
    /// Never hardcoded in source control.
    public var resolvedAPIKey: String? {
        if let explicitAPIKey, !explicitAPIKey.isEmpty {
            return explicitAPIKey
        }
        if let env = ProcessInfo.processInfo.environment[Self.apiKeyEnvName]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let plist = (Bundle.main.infoDictionary?[Self.apiKeyInfoPlistKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plist.isEmpty,
           !plist.hasPrefix("$(") {
            return plist
        }
        return nil
    }

    public var isConfigured: Bool {
        resolvedAPIKey != nil
    }

    public func currentToken() -> String? {
        guard let data = keychain.getGenericSecret(key: Self.tokenKey, account: Self.keychainService),
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    public func setAPIKey(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        explicitAPIKey = (trimmed?.isEmpty == true) ? nil : trimmed
    }

    public func signIn(username: String, password: String) async throws {
        guard let apiKey = resolvedAPIKey else {
            lastErrorMessage = SubtitleProviderError.missingAPIKey.errorDescription
            throw SubtitleProviderError.missingAPIKey
        }
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !password.isEmpty else {
            throw SubtitleProviderError.invalidResponse
        }

        isBusy = true
        lastErrorMessage = nil
        defer { isBusy = false }

        guard let loginURL = URL(string: "\(baseURL)/login") else {
            throw SubtitleProviderError.invalidResponse
        }

        var request = URLRequest(url: loginURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12.0)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": cleanUser,
            "password": password
        ])

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SubtitleProviderError.invalidResponse
        }
        if http.statusCode == 401 {
            lastErrorMessage = "Invalid subtitle account credentials."
            throw SubtitleProviderError.unauthorized
        }
        if http.statusCode == 403 {
            lastErrorMessage = SubtitleProviderError.invalidAPIKey.errorDescription
            throw SubtitleProviderError.invalidAPIKey
        }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            let err = SubtitleProviderError.rateLimited(retryAfterSeconds: retry)
            lastErrorMessage = err.errorDescription
            throw err
        }
        guard (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String,
              !token.isEmpty else {
            let err = SubtitleProviderError.badStatus(http.statusCode, nil)
            lastErrorMessage = err.errorDescription
            throw err
        }

        _ = keychain.storeGenericSecret(key: Self.tokenKey, account: Self.keychainService, data: Data(token.utf8))
        _ = keychain.storeGenericSecret(key: Self.usernameKey, account: Self.keychainService, data: Data(cleanUser.utf8))
        self.accountUsername = cleanUser
        self.isSignedIn = true
    }

    public func signOut() async {
        let existingToken = currentToken()
        let apiKey = resolvedAPIKey
        clearStoredSession()

        guard let existingToken, let apiKey,
              let logoutURL = URL(string: "\(baseURL)/logout") else {
            return
        }
        var request = URLRequest(url: logoutURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        request.httpMethod = "DELETE"
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(existingToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try? await urlSession.data(for: request)
    }

    public func handleExpiredToken() {
        clearStoredSession()
        lastErrorMessage = SubtitleProviderError.unauthorized.errorDescription
    }

    private func restoreSessionFromKeychain() {
        let hasToken = currentToken() != nil
        self.isSignedIn = hasToken
        if hasToken,
           let userData = keychain.getGenericSecret(key: Self.usernameKey, account: Self.keychainService),
           let username = String(data: userData, encoding: .utf8),
           !username.isEmpty {
            self.accountUsername = username
        } else {
            self.accountUsername = nil
        }
    }

    private func clearStoredSession() {
        _ = keychain.deleteGenericSecret(key: Self.tokenKey, account: Self.keychainService)
        _ = keychain.deleteGenericSecret(key: Self.usernameKey, account: Self.keychainService)
        self.isSignedIn = false
        self.accountUsername = nil
    }
}
