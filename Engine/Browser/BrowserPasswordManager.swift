import Foundation
import Combine
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum BrowserVaultFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Passwords"
    case recentlyAdded = "Recently Added"
    case frequentlyUsed = "Frequently Used"

    public var id: String { rawValue }
}

/// Manages browser-saved credentials backed by `BrowserCredentialStore` (iOS Keychain),
/// biometric authentication, background privacy masking, and timed clipboard clearing.
@MainActor
public final class BrowserPasswordManager: ObservableObject {
    @Published public private(set) var credentials: [BrowserSavedCredential] = []
    @Published public private(set) var isUnlocked: Bool = false
    @Published public var isBiometricLockEnabled: Bool
    @Published public var clipboardClearDelaySeconds: TimeInterval
    @Published public private(set) var isAppInBackground: Bool = false
    @Published public private(set) var lastAuthError: String?

    private let store: BrowserCredentialStore
    private var clipboardClearTask: Task<Void, Never>?

    public init(
        store: BrowserCredentialStore = BrowserCredentialStore(),
        isBiometricLockEnabled: Bool = true,
        clipboardClearDelaySeconds: TimeInterval = 30
    ) {
        self.store = store
        self.isBiometricLockEnabled = isBiometricLockEnabled
        self.clipboardClearDelaySeconds = max(5, clipboardClearDelaySeconds)
        self.isUnlocked = !isBiometricLockEnabled
        reload()
    }

    public func reload() {
        credentials = store.loadAll().sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - CRUD

    @discardableResult
    public func saveCredential(
        websiteName: String,
        url: URL,
        username: String,
        password: String,
        notes: String? = nil
    ) -> BrowserSavedCredential? {
        guard let origin = BrowserCredentialMatcher.normalizedOrigin(for: url),
              let host = url.host, !host.isEmpty,
              !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty else {
            return nil
        }

        let cleanHost = BrowserSavedCredential.normalizedHost(host)
        let cleanTitle = websiteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanTitle.isEmpty ? cleanHost : cleanTitle
        let now = Date()

        // Update existing credential if same origin + username already exists
        if var existing = credentials.first(where: {
            $0.origin == origin && $0.username == username
        }) {
            existing.websiteName = resolvedName
            existing.password = password
            existing.notes = notes
            existing.updatedAt = now
            guard store.save(existing) else { return nil }
            reload()
            return existing
        }

        let created = BrowserSavedCredential(
            websiteName: resolvedName,
            origin: origin,
            host: cleanHost,
            username: username,
            password: password,
            notes: notes,
            createdAt: now,
            updatedAt: now
        )
        guard store.save(created) else { return nil }
        reload()
        return created
    }

    @discardableResult
    public func updateCredential(_ credential: BrowserSavedCredential) -> Bool {
        var updated = credential
        updated.updatedAt = Date()
        guard store.save(updated) else { return false }
        reload()
        return true
    }

    @discardableResult
    public func deleteCredential(id: UUID) -> Bool {
        guard store.delete(id: id) else { return false }
        reload()
        return true
    }

    @discardableResult
    public func deleteAllCredentials() -> Bool {
        guard store.deleteAll() else { return false }
        reload()
        return true
    }

    public func recordUsage(id: UUID) {
        guard var cred = credentials.first(where: { $0.id == id }) else { return }
        cred.useCount += 1
        cred.lastUsedAt = Date()
        _ = store.save(cred)
        reload()
    }

    // MARK: - Queries

    public func filteredCredentials(
        searchText: String,
        filter: BrowserVaultFilter
    ) -> [BrowserSavedCredential] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [BrowserSavedCredential]
        if query.isEmpty {
            base = credentials
        } else {
            base = credentials.filter {
                $0.websiteName.lowercased().contains(query) ||
                $0.host.lowercased().contains(query) ||
                $0.username.lowercased().contains(query)
            }
        }

        switch filter {
        case .all:
            return base.sorted { $0.websiteName.localizedCaseInsensitiveCompare($1.websiteName) == .orderedAscending }
        case .recentlyAdded:
            return base.sorted { $0.createdAt > $1.createdAt }
        case .frequentlyUsed:
            return base.sorted {
                if $0.useCount != $1.useCount { return $0.useCount > $1.useCount }
                return ($0.lastUsedAt ?? $0.updatedAt) > ($1.lastUsedAt ?? $1.updatedAt)
            }
        }
    }

    // MARK: - Biometric & Background Protection

    public func handleSceneBackgrounded() {
        isAppInBackground = true
        if isBiometricLockEnabled {
            isUnlocked = false
        }
    }

    public func handleSceneForegrounded() {
        isAppInBackground = false
    }

    public func lockVault() {
        if isBiometricLockEnabled {
            isUnlocked = false
        }
    }

    /// Authenticates the user with Face ID / Touch ID (or device passcode fallback).
    public func authenticate(reason: String = "Authenticate to access saved passwords") async -> Bool {
        lastAuthError = nil
        guard isBiometricLockEnabled else {
            isUnlocked = true
            return true
        }

        #if canImport(LocalAuthentication) && !os(Linux)
        let context = LAContext()
        var authError: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
            do {
                let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                isUnlocked = success
                return success
            } catch {
                lastAuthError = error.localizedDescription
                isUnlocked = false
                return false
            }
        } else {
            // Fail closed when neither biometrics nor a device passcode is configured/available.
            lastAuthError = authError?.localizedDescription ?? "Biometric or passcode authentication is unavailable on this device."
            isUnlocked = false
            return false
        }
        #else
        lastAuthError = "Authentication is unavailable on this platform."
        isUnlocked = false
        return false
        #endif
    }

    // MARK: - Secure Clipboard Copy

    public func copyToClipboard(_ value: String, isSensitive: Bool) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        let copiedChangeCount = UIPasteboard.general.changeCount
        guard isSensitive else { return }
        scheduleClipboardClear(expectedChangeCount: copiedChangeCount)
        #elseif canImport(AppKit)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        let copiedChangeCount = pasteboard.changeCount
        guard isSensitive else { return }
        scheduleClipboardClear(expectedChangeCount: copiedChangeCount)
        #else
        _ = (value, isSensitive)
        #endif
    }

    private func scheduleClipboardClear(expectedChangeCount: Int) {
        clipboardClearTask?.cancel()
        let delay = clipboardClearDelaySeconds
        clipboardClearTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(1.0, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, self != nil else { return }
            #if canImport(UIKit)
            if UIPasteboard.general.changeCount == expectedChangeCount {
                UIPasteboard.general.string = ""
            }
            #elseif canImport(AppKit)
            let pasteboard = NSPasteboard.general
            if pasteboard.changeCount == expectedChangeCount {
                pasteboard.clearContents()
            }
            #endif
        }
    }
}
