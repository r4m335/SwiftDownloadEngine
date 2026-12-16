import Foundation
import Combine
#if canImport(WebKit)
import WebKit
#endif

public struct BrowserPendingCredentialSave: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let url: URL
    public let websiteName: String
    public let username: String
    public let password: String
    public let isUpdate: Bool
}

/// Coordinates custom vault autofill, registration password generation, and
/// explicit save-password prompts for `BrowserViewModel`.
@MainActor
public final class BrowserAutoFillCoordinator: ObservableObject {
    public let passwordManager: BrowserPasswordManager

    @Published public private(set) var matchingCredentials: [BrowserSavedCredential] = []
    @Published public private(set) var detectedFormKind: BrowserDetectedFormKind?
    @Published public private(set) var detectedPageURL: URL?
    @Published public var pendingSavePrompt: BrowserPendingCredentialSave?

    public init(passwordManager: BrowserPasswordManager? = nil) {
        self.passwordManager = passwordManager ?? BrowserPasswordManager()
    }

    public func updatePageContext(url: URL?, formKind: BrowserDetectedFormKind? = nil) {
        detectedPageURL = url
        if let formKind {
            detectedFormKind = formKind
        }
        guard let url else {
            matchingCredentials = []
            detectedFormKind = nil
            return
        }
        matchingCredentials = BrowserCredentialMatcher.matchingCredentials(
            for: url,
            in: passwordManager.credentials
        )
    }

    public func handleBridgeMessage(_ body: Any, currentURL: URL?) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String else {
            return
        }

        switch type {
        case "formDetected":
            let kindRaw = dict["formKind"] as? String ?? "login"
            let kind = BrowserDetectedFormKind(rawValue: kindRaw) ?? .login
            let originStr = dict["origin"] as? String
            let targetURL = currentURL ?? originStr.flatMap { URL(string: $0) }
            updatePageContext(url: targetURL, formKind: kind)

        case "formCleared":
            detectedFormKind = nil

        case "formSubmitted":
            guard let username = dict["username"] as? String,
                  let password = dict["password"] as? String,
                  !username.isEmpty,
                  !password.isEmpty else {
                return
            }
            let originStr = dict["origin"] as? String
            guard let pageURL = currentURL ?? originStr.flatMap({ URL(string: $0) }),
                  let origin = BrowserCredentialMatcher.normalizedOrigin(for: pageURL) else {
                return
            }
            let title = (dict["pageTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let host = pageURL.host ?? origin
            let websiteName = title.isEmpty ? host : title

            // Do not prompt if identical username + password is already saved for this origin
            if let existing = passwordManager.credentials.first(where: {
                $0.origin == origin && $0.username == username
            }) {
                if existing.password == password {
                    return
                }
                pendingSavePrompt = BrowserPendingCredentialSave(
                    url: pageURL,
                    websiteName: websiteName,
                    username: username,
                    password: password,
                    isUpdate: true
                )
            } else {
                pendingSavePrompt = BrowserPendingCredentialSave(
                    url: pageURL,
                    websiteName: websiteName,
                    username: username,
                    password: password,
                    isUpdate: false
                )
            }

        default:
            break
        }
    }

    /// Authenticates via Face ID / Touch ID if enabled and returns the fill script.
    public func authenticateAndBuildFillScript(
        for credential: BrowserSavedCredential,
        targetURL: URL?
    ) async -> String? {
        if let targetURL {
            let validMatches = BrowserCredentialMatcher.matchingCredentials(
                for: targetURL,
                in: [credential]
            )
            guard !validMatches.isEmpty else { return nil }
        }

        let authenticated = await passwordManager.authenticate(
            reason: "Fill password for \(credential.websiteName)"
        )
        guard authenticated else { return nil }

        passwordManager.recordUsage(id: credential.id)
        return BrowserCredentialBridge.fillLoginScript(
            username: credential.username,
            password: credential.password
        )
    }

    @discardableResult
    public func confirmPendingSave() -> BrowserSavedCredential? {
        guard let pending = pendingSavePrompt else { return nil }
        let saved = passwordManager.saveCredential(
            websiteName: pending.websiteName,
            url: pending.url,
            username: pending.username,
            password: pending.password
        )
        pendingSavePrompt = nil
        updatePageContext(url: detectedPageURL ?? pending.url)
        return saved
    }

    public func dismissPendingSave() {
        pendingSavePrompt = nil
    }

    #if canImport(WebKit)
    public func fillCredential(_ credential: BrowserSavedCredential, in webView: WKWebView) async -> Bool {
        guard let script = await authenticateAndBuildFillScript(for: credential, targetURL: webView.url) else {
            return false
        }
        _ = try? await webView.evaluateJavaScript(script)
        return true
    }

    public func fillGeneratedPassword(_ password: String, in webView: WKWebView) async -> Bool {
        let script = BrowserCredentialBridge.fillGeneratedPasswordScript(password)
        guard !script.isEmpty else { return false }
        _ = try? await webView.evaluateJavaScript(script)
        return true
    }
    #endif
}
