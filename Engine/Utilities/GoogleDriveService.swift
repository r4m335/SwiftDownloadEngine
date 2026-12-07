import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(AuthenticationServices) && canImport(UIKit)
import AuthenticationServices
import UIKit
#endif

/// Metadata for a file or folder in Google Drive.
public struct GoogleDriveFile: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let mimeType: String
    public let sizeBytes: Int64?
    public let modifiedTime: Date?

    public var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    public var formattedSize: String {
        guard !isFolder, let sizeBytes, sizeBytes > 0 else { return isFolder ? "Folder" : "" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public var iconName: String {
        if isFolder { return "folder.fill" }
        if mimeType.hasPrefix("video/") { return "film.fill" }
        if mimeType.hasPrefix("audio/") { return "music.note" }
        if mimeType.hasPrefix("image/") { return "photo.fill" }
        if mimeType == "application/pdf" || mimeType.contains("document") || mimeType.hasPrefix("text/") {
            return "doc.text.fill"
        }
        if mimeType.contains("zip") || mimeType.contains("archive") || mimeType.contains("rar") {
            return "archivebox.fill"
        }
        return "doc.fill"
    }
}

/// Google Drive OAuth 2.0 (PKCE) & Drive REST API v3 client.
@MainActor
public final class GoogleDriveService: NSObject, ObservableObject {
    public static let shared = GoogleDriveService()

    @Published public var isSignedIn: Bool = false
    @Published public var isBusy: Bool = false
    @Published public var userEmail: String? = nil
    @Published public var userDisplayName: String? = nil
    @Published public var storageUsedBytes: Int64? = nil
    @Published public var storageLimitBytes: Int64? = nil
    @Published public var clientID: String = ""
    @Published public var errorMessage: String? = nil
    @Published public var files: [GoogleDriveFile] = []
    @Published public var folderStack: [(id: String, name: String)] = [("root", "My Drive")]

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let clientID = "GoogleDriveService.clientID"
        static let accessToken = "GoogleDriveService.accessToken"
        static let refreshToken = "GoogleDriveService.refreshToken"
        static let tokenExpiry = "GoogleDriveService.tokenExpiry"
        static let userEmail = "GoogleDriveService.userEmail"
        static let userDisplayName = "GoogleDriveService.userDisplayName"
        static let storageUsed = "GoogleDriveService.storageUsed"
        static let storageLimit = "GoogleDriveService.storageLimit"
    }

    private var accessToken: String? {
        get { defaults.string(forKey: Keys.accessToken) }
        set { defaults.set(newValue, forKey: Keys.accessToken) }
    }

    private var refreshToken: String? {
        get { defaults.string(forKey: Keys.refreshToken) }
        set { defaults.set(newValue, forKey: Keys.refreshToken) }
    }

    private var tokenExpiry: Date? {
        get { defaults.object(forKey: Keys.tokenExpiry) as? Date }
        set { defaults.set(newValue, forKey: Keys.tokenExpiry) }
    }

    #if canImport(AuthenticationServices) && canImport(UIKit)
    private var authSession: ASWebAuthenticationSession?
    #endif

    override private init() {
        super.init()
        let infoClientID = (Bundle.main.infoDictionary?["GIDClientID"] as? String)
            ?? (Bundle.main.infoDictionary?["GOOGLE_DRIVE_CLIENT_ID"] as? String)
            ?? ""
        let savedClientID = defaults.string(forKey: Keys.clientID) ?? ""
        self.clientID = !savedClientID.isEmpty ? savedClientID : infoClientID
        self.userEmail = defaults.string(forKey: Keys.userEmail)
        self.userDisplayName = defaults.string(forKey: Keys.userDisplayName)
        if let used = defaults.object(forKey: Keys.storageUsed) as? Int64 {
            self.storageUsedBytes = used
        }
        if let limit = defaults.object(forKey: Keys.storageLimit) as? Int64 {
            self.storageLimitBytes = limit
        }
        self.isSignedIn = !(accessToken?.isEmpty ?? true)
    }

    public func updateClientID(_ newClientID: String) {
        let trimmed = newClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        clientID = trimmed
        defaults.set(trimmed, forKey: Keys.clientID)
    }

    /// Connects using a manually pasted OAuth 2.0 access token (useful for quick testing or custom auth).
    public func connectWithAccessToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Please enter a valid access token."
            return
        }
        errorMessage = nil
        accessToken = trimmed
        refreshToken = nil
        tokenExpiry = Date().addingTimeInterval(3600)
        isSignedIn = true
        await refreshAccountAndFiles()
    }

    /// Starts Google OAuth 2.0 + PKCE authentication using `ASWebAuthenticationSession`.
    public func signInWithGoogle() async {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            errorMessage = "Enter your Google OAuth iOS Client ID first to sign in via Google."
            return
        }
        defaults.set(trimmedClientID, forKey: Keys.clientID)
        errorMessage = nil

        #if canImport(AuthenticationServices) && canImport(UIKit)
        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let redirectScheme = Self.reversedClientIDScheme(from: trimmedClientID)
        let redirectURI = "\(redirectScheme):/oauth2redirect"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.readonly email profile"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            errorMessage = "Could not build Google sign-in URL."
            return
        }

        isBusy = true
        defer { isBusy = false }

        do {
            let callbackURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let session = ASWebAuthenticationSession(
                    url: authURL,
                    callbackURLScheme: redirectScheme
                ) { url, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: NSError(
                            domain: "GoogleDriveService",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Google sign-in cancelled."]
                        ))
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                self.authSession = session
                session.start()
            }

            guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "code" })?
                .value else {
                errorMessage = "Authorization code missing from Google callback."
                return
            }

            try await exchangeAuthorizationCode(
                code,
                clientID: trimmedClientID,
                redirectURI: redirectURI,
                codeVerifier: verifier
            )
            isSignedIn = true
            await refreshAccountAndFiles()
        } catch {
            if (error as NSError).code != ASWebAuthenticationSessionError.canceledLogin.rawValue {
                errorMessage = error.localizedDescription
            }
        }
        #else
        errorMessage = "Google sign-in is only supported on iOS."
        #endif
    }

    public func signOut() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        userEmail = nil
        userDisplayName = nil
        storageUsedBytes = nil
        storageLimitBytes = nil
        files = []
        folderStack = [("root", "My Drive")]
        isSignedIn = false
        errorMessage = nil
        defaults.removeObject(forKey: Keys.userEmail)
        defaults.removeObject(forKey: Keys.userDisplayName)
        defaults.removeObject(forKey: Keys.storageUsed)
        defaults.removeObject(forKey: Keys.storageLimit)
    }

    public func refreshAccountAndFiles() async {
        guard isSignedIn else { return }
        isBusy = true
        defer { isBusy = false }
        await fetchAbout()
        await loadFolder(id: folderStack.last?.id ?? "root")
    }

    public func openFolder(_ folder: GoogleDriveFile) async {
        guard folder.isFolder else { return }
        folderStack.append((folder.id, folder.name))
        await loadFolder(id: folder.id)
    }

    public func navigateUp() async {
        guard folderStack.count > 1 else { return }
        folderStack.removeLast()
        await loadFolder(id: folderStack.last?.id ?? "root")
    }

    public func loadFolder(id folderId: String, searchQuery: String? = nil) async {
        guard isSignedIn else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil

        do {
            let token = try await validAccessToken()
            var q = "'\(folderId)' in parents and trashed = false"
            if let searchQuery = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !searchQuery.isEmpty {
                let escaped = searchQuery.replacingOccurrences(of: "'", with: "\\'")
                q = "name contains '\(escaped)' and trashed = false"
            }

            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            components.queryItems = [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "pageSize", value: "100"),
                URLQueryItem(name: "orderBy", value: "folder,modifiedTime desc"),
                URLQueryItem(name: "fields", value: "files(id,name,mimeType,size,modifiedTime)")
            ]

            var request = URLRequest(url: components.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (data, response) = try await URLSession.shared.data(for: request)
            try validateHTTPResponse(response, data: data)

            let decoded = try JSONDecoder().decode(DriveFileListResponse.self, from: data)
            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fallbackFormatter = ISO8601DateFormatter()

            files = decoded.files.map { item in
                let parsedDate = item.modifiedTime.flatMap {
                    isoFormatter.date(from: $0) ?? fallbackFormatter.date(from: $0)
                }
                return GoogleDriveFile(
                    id: item.id,
                    name: item.name,
                    mimeType: item.mimeType,
                    sizeBytes: item.size.flatMap(Int64.init),
                    modifiedTime: parsedDate
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Downloads a Google Drive file directly into the app's `destinationDirectory`.
    public func downloadFile(_ file: GoogleDriveFile, to destinationDirectory: URL) async throws -> URL {
        let token = try await validAccessToken()
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (tempURL, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "GoogleDriveService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Google Drive download failed (HTTP \(http.statusCode))."]
            )
        }

        if !FileManager.default.fileExists(atPath: destinationDirectory.path) {
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        }
        var targetURL = destinationDirectory.appendingPathComponent(file.name, isDirectory: false)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            let stem = (file.name as NSString).deletingPathExtension
            let ext = (file.name as NSString).pathExtension
            let unique = ext.isEmpty ? "\(stem)-\(UUID().uuidString.prefix(4))" : "\(stem)-\(UUID().uuidString.prefix(4)).\(ext)"
            targetURL = destinationDirectory.appendingPathComponent(unique, isDirectory: false)
        }
        try FileManager.default.moveItem(at: tempURL, to: targetURL)
        return targetURL
    }

    public var storageSummaryText: String {
        if !isSignedIn {
            return "Not signed in"
        }
        if let used = storageUsedBytes, let limit = storageLimitBytes, limit > 0 {
            let usedText = ByteCountFormatter.string(fromByteCount: used, countStyle: .file)
            let limitText = ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)
            if let email = userEmail, !email.isEmpty {
                return "\(email) • \(usedText) / \(limitText)"
            }
            return "\(usedText) / \(limitText)"
        }
        return userEmail ?? "Connected"
    }

    // MARK: - Private OAuth & HTTP Helpers

    private func fetchAbout() async {
        do {
            let token = try await validAccessToken()
            let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName),storageQuota(usage,limit)")!
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            try validateHTTPResponse(response, data: data)

            let decoded = try JSONDecoder().decode(DriveAboutResponse.self, from: data)
            userEmail = decoded.user?.emailAddress
            userDisplayName = decoded.user?.displayName
            storageUsedBytes = decoded.storageQuota?.usage.flatMap(Int64.init)
            storageLimitBytes = decoded.storageQuota?.limit.flatMap(Int64.init)
            defaults.set(userEmail, forKey: Keys.userEmail)
            defaults.set(userDisplayName, forKey: Keys.userDisplayName)
            if let used = storageUsedBytes { defaults.set(used, forKey: Keys.storageUsed) }
            if let limit = storageLimitBytes { defaults.set(limit, forKey: Keys.storageLimit) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exchangeAuthorizationCode(
        _ code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws {
        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let bodyItems = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code_verifier", value: codeVerifier)
        ]
        var comps = URLComponents()
        comps.queryItems = bodyItems
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        let tokenResponse = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        accessToken = tokenResponse.access_token
        if let rt = tokenResponse.refresh_token {
            refreshToken = rt
        }
        tokenExpiry = Date().addingTimeInterval(TimeInterval(tokenResponse.expires_in ?? 3600))
    }

    private func validAccessToken() async throws -> String {
        if let token = accessToken, !token.isEmpty {
            if let expiry = tokenExpiry, expiry.timeIntervalSinceNow > 60 {
                return token
            }
            if let rt = refreshToken, !rt.isEmpty, !clientID.isEmpty {
                return try await refreshAccessToken(refreshToken: rt, clientID: clientID)
            }
            return token
        }
        throw NSError(
            domain: "GoogleDriveService",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: "Not signed in to Google Drive."]
        )
    }

    private func refreshAccessToken(refreshToken: String, clientID: String) async throws -> String {
        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateHTTPResponse(response, data: data)

        let tokenResponse = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        accessToken = tokenResponse.access_token
        tokenExpiry = Date().addingTimeInterval(TimeInterval(tokenResponse.expires_in ?? 3600))
        return tokenResponse.access_token
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 401 {
            isSignedIn = false
            accessToken = nil
        }
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        throw NSError(
            domain: "GoogleDriveService",
            code: http.statusCode,
            userInfo: [NSLocalizedDescriptionKey: "Google Drive API error (HTTP \(http.statusCode)): \(bodyText.prefix(200))"]
        )
    }

    private static func reversedClientIDScheme(from clientID: String) -> String {
        let suffix = ".apps.googleusercontent.com"
        if clientID.hasSuffix(suffix) {
            let prefix = String(clientID.dropLast(suffix.count))
            return "com.googleusercontent.apps.\(prefix)"
        }
        return clientID
    }

    private static func generateCodeVerifier() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<64).compactMap { _ in chars.randomElement() })
    }

    private static func codeChallenge(for verifier: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #else
        return verifier
        #endif
    }

    private struct OAuthTokenResponse: Decodable {
        let access_token: String
        let expires_in: Int?
        let refresh_token: String?
    }

    private struct DriveAboutResponse: Decodable {
        struct UserInfo: Decodable {
            let emailAddress: String?
            let displayName: String?
        }
        struct StorageQuota: Decodable {
            let usage: String?
            let limit: String?
        }
        let user: UserInfo?
        let storageQuota: StorageQuota?
    }

    private struct DriveFileListResponse: Decodable {
        struct RawFile: Decodable {
            let id: String
            let name: String
            let mimeType: String
            let size: String?
            let modifiedTime: String?
        }
        let files: [RawFile]
    }
}

#if canImport(AuthenticationServices) && canImport(UIKit)
extension GoogleDriveService: ASWebAuthenticationPresentationContextProviding {
    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
        return scene?.windows.first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
    }
}
#endif
