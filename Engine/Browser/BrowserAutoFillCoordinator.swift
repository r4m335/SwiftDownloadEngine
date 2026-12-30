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
    public let tabID: UUID?
    public let navigationGeneration: UInt64?

    public init(
        url: URL,
        websiteName: String,
        username: String,
        password: String,
        isUpdate: Bool,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil
    ) {
        self.url = url
        self.websiteName = websiteName
        self.username = username
        self.password = password
        self.isUpdate = isUpdate
        self.tabID = tabID
        self.navigationGeneration = navigationGeneration
    }
}

/// Webpage-specific autofill and form-detection state isolated strictly per tab ID
/// and navigation generation.
public struct BrowserTabAutoFillState: Equatable, Sendable {
    public var navigationGeneration: UInt64 = 0
    public var matchingCredentials: [BrowserSavedCredential] = []
    public var detectedFormKind: BrowserDetectedFormKind?
    public var detectedPageURL: URL?
    public var pendingSavePrompt: BrowserPendingCredentialSave?

    public init() {}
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

    public private(set) var activeTabID: UUID?
    private var tabStates: [UUID: BrowserTabAutoFillState] = [:]
    private let fallbackTabID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public init(passwordManager: BrowserPasswordManager? = nil) {
        self.passwordManager = passwordManager ?? BrowserPasswordManager()
    }

    // MARK: - Per-Tab State Management

    private func effectiveTabID(_ tabID: UUID?) -> UUID {
        tabID ?? activeTabID ?? fallbackTabID
    }

    private func state(for tabID: UUID) -> BrowserTabAutoFillState {
        tabStates[tabID] ?? BrowserTabAutoFillState()
    }

    private func projectToPublished(_ state: BrowserTabAutoFillState) {
        matchingCredentials = state.matchingCredentials
        detectedFormKind = state.detectedFormKind
        detectedPageURL = state.detectedPageURL
        pendingSavePrompt = state.pendingSavePrompt
    }

    private func clearPublished() {
        matchingCredentials = []
        detectedFormKind = nil
        detectedPageURL = nil
        pendingSavePrompt = nil
    }

    private func updateState(for tabID: UUID, _ mutate: (inout BrowserTabAutoFillState) -> Void) {
        var current = state(for: tabID)
        mutate(&current)
        tabStates[tabID] = current
        if activeTabID == tabID || (activeTabID == nil && tabID == fallbackTabID) {
            projectToPublished(current)
        }
    }

    /// Switches the active tab context and projects only that tab's autofill state.
    public func activateTab(_ tabID: UUID?) {
        activeTabID = tabID
        guard let tabID else {
            clearPublished()
            return
        }
        projectToPublished(state(for: tabID))
    }

    /// Removes all transient autofill state for a closed tab.
    public func removeTab(_ tabID: UUID) {
        tabStates.removeValue(forKey: tabID)
        if activeTabID == tabID {
            clearPublished()
        }
    }

    /// Clears document-specific form detection, matched credentials, and pending save prompts
    /// when a tab navigates, reloads, or returns home.
    public func resetForNavigation(tabID: UUID? = nil, generation: UInt64? = nil) {
        let target = effectiveTabID(tabID)
        let nextGen = generation ?? (state(for: target).navigationGeneration &+ 1)
        var fresh = BrowserTabAutoFillState()
        fresh.navigationGeneration = nextGen
        tabStates[target] = fresh
        if activeTabID == target || (activeTabID == nil && target == fallbackTabID) {
            projectToPublished(fresh)
        }
    }

    /// Dismisses the active or specified tab's detected form banner without removing other tabs' state.
    public func dismissDetectedForm(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.detectedFormKind = nil }
    }

    public func isStateCurrent(tabID: UUID, generation: UInt64, expectedOrigin: String?) -> Bool {
        let current = state(for: tabID)
        guard current.navigationGeneration == generation else { return false }
        if let expectedOrigin {
            guard let activeOrigin = current.detectedPageURL.flatMap({ BrowserCredentialMatcher.normalizedOrigin(for: $0) }) else {
                return false
            }
            return activeOrigin == expectedOrigin
        }
        return true
    }

    public func updatePageContext(
        url: URL?,
        formKind: BrowserDetectedFormKind? = nil,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil
    ) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { st in
            if let navigationGeneration {
                st.navigationGeneration = navigationGeneration
            }
            st.detectedPageURL = url
            if let formKind {
                st.detectedFormKind = formKind
            }
            guard let url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                st.matchingCredentials = []
                st.detectedFormKind = nil
                st.detectedPageURL = nil
                return
            }
            st.matchingCredentials = BrowserCredentialMatcher.matchingCredentials(
                for: url,
                in: passwordManager.credentials
            )
        }
    }

    public func handleBridgeMessage(
        _ body: Any,
        currentURL: URL?,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil,
        isIncognito: Bool = false
    ) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String else {
            return
        }

        let target = effectiveTabID(tabID)
        if let navigationGeneration {
            let currentGen = state(for: target).navigationGeneration
            if navigationGeneration < currentGen {
                return // Drop stale callback from superseded navigation
            }
        }

        switch type {
        case "formDetected":
            let kindRaw = dict["formKind"] as? String ?? "login"
            let kind = BrowserDetectedFormKind(rawValue: kindRaw) ?? .login
            let originStr = dict["origin"] as? String
            let targetURL = currentURL ?? originStr.flatMap { URL(string: $0) }
            if let originStr,
               let expectedOrigin = BrowserCredentialMatcher.normalizedOrigin(for: targetURL ?? URL(string: originStr)!),
               let reportedURL = URL(string: originStr),
               let reportedOrigin = BrowserCredentialMatcher.normalizedOrigin(for: reportedURL),
               reportedOrigin != expectedOrigin {
                return // Ignore cross-origin form detection mismatch
            }
            updatePageContext(
                url: targetURL,
                formKind: kind,
                tabID: target,
                navigationGeneration: navigationGeneration
            )

        case "formCleared":
            updateState(for: target) { $0.detectedFormKind = nil }

        case "formSubmitted":
            guard !isIncognito else {
                updateState(for: target) { $0.pendingSavePrompt = nil }
                return
            }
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
                updateState(for: target) {
                    $0.pendingSavePrompt = BrowserPendingCredentialSave(
                        url: pageURL,
                        websiteName: websiteName,
                        username: username,
                        password: password,
                        isUpdate: true,
                        tabID: target,
                        navigationGeneration: navigationGeneration ?? $0.navigationGeneration
                    )
                }
            } else {
                updateState(for: target) {
                    $0.pendingSavePrompt = BrowserPendingCredentialSave(
                        url: pageURL,
                        websiteName: websiteName,
                        username: username,
                        password: password,
                        isUpdate: false,
                        tabID: target,
                        navigationGeneration: navigationGeneration ?? $0.navigationGeneration
                    )
                }
            }

        default:
            break
        }
    }

    /// Authenticates via Face ID / Touch ID (with passcode fallback) and returns the fill script.
    /// Revalidates `currentURLProvider()` **after** authentication completes so page changes
    /// during Face ID immediately cancel credential injection.
    public func authenticateAndBuildFillScript(
        for credential: BrowserSavedCredential,
        targetURL: URL?,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil,
        currentURLProvider: (() -> URL?)? = nil,
        isStillCurrent: (() -> Bool)? = nil
    ) async -> String? {
        let initialOrigin = targetURL.flatMap { BrowserCredentialMatcher.normalizedOrigin(for: $0) }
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

        // Post-authentication revalidation: cancel if tab/document/origin changed during Face ID.
        if let isStillCurrent, !isStillCurrent() {
            return nil
        }
        if let tabID, let navigationGeneration,
           !isStateCurrent(tabID: tabID, generation: navigationGeneration, expectedOrigin: initialOrigin) {
            return nil
        }
        if let postAuthURL = currentURLProvider?() {
            let validAfterAuth = BrowserCredentialMatcher.matchingCredentials(
                for: postAuthURL,
                in: [credential]
            )
            guard !validAfterAuth.isEmpty else { return nil }
            if let initialOrigin,
               BrowserCredentialMatcher.normalizedOrigin(for: postAuthURL) != initialOrigin {
                return nil
            }
        }

        passwordManager.recordUsage(id: credential.id)
        return BrowserCredentialBridge.fillLoginScript(
            username: credential.username,
            password: credential.password
        )
    }

    @discardableResult
    public func confirmPendingSave(tabID: UUID? = nil) -> BrowserSavedCredential? {
        let target = effectiveTabID(tabID)
        guard let pending = state(for: target).pendingSavePrompt else { return nil }
        let saved = passwordManager.saveCredential(
            websiteName: pending.websiteName,
            url: pending.url,
            username: pending.username,
            password: pending.password
        )
        updateState(for: target) { $0.pendingSavePrompt = nil }
        updatePageContext(url: state(for: target).detectedPageURL ?? pending.url, tabID: target)
        return saved
    }

    public func dismissPendingSave(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.pendingSavePrompt = nil }
    }

    #if canImport(WebKit)
    public func fillCredential(
        _ credential: BrowserSavedCredential,
        in webView: WKWebView,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil,
        isStillCurrent: (() -> Bool)? = nil
    ) async -> Bool {
        let capturedURL = webView.url
        guard let script = await authenticateAndBuildFillScript(
            for: credential,
            targetURL: capturedURL,
            tabID: tabID,
            navigationGeneration: navigationGeneration,
            currentURLProvider: { [weak webView] in webView?.url },
            isStillCurrent: isStillCurrent
        ) else {
            return false
        }
        guard webView.url == capturedURL else { return false }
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
