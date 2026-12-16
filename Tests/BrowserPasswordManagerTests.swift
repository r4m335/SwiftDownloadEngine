import Foundation
import XCTest
@testable import DownloadEngineKit

final class BrowserPasswordManagerTests: XCTestCase {

    // MARK: - Password Generator

    func testPasswordGeneratorRespectsBoundsAndCharacterClasses() {
        let options = BrowserPasswordGeneratorOptions(
            length: 24,
            includeUppercase: true,
            includeLowercase: true,
            includeNumbers: true,
            includeSpecialCharacters: true,
            excludeAmbiguousCharacters: true
        )

        let password = BrowserPasswordGenerator.generate(options: options)
        XCTAssertEqual(password.count, 24)
        XCTAssertTrue(password.contains(where: { $0.isUppercase }))
        XCTAssertTrue(password.contains(where: { $0.isLowercase }))
        XCTAssertTrue(password.contains(where: { $0.isNumber }))
        XCTAssertTrue(password.contains(where: { !$0.isLetter && !$0.isNumber }))

        let ambiguous: Set<Character> = ["0", "O", "o", "1", "l", "I", "|"]
        XCTAssertFalse(password.contains(where: { ambiguous.contains($0) }))

        let clampedLow = BrowserPasswordGenerator.generate(options: BrowserPasswordGeneratorOptions(length: 2))
        XCTAssertEqual(clampedLow.count, BrowserPasswordGeneratorOptions.minimumLength)

        let clampedHigh = BrowserPasswordGenerator.generate(options: BrowserPasswordGeneratorOptions(length: 200))
        XCTAssertEqual(clampedHigh.count, BrowserPasswordGeneratorOptions.maximumLength)

        let passphrase = BrowserPasswordGenerator.generatePassphrase(wordCount: 5)
        XCTAssertEqual(passphrase.split(separator: "-").count, 5)

        let weakReport = BrowserPasswordGenerator.estimateStrength("123456")
        let strongReport = BrowserPasswordGenerator.estimateStrength(password)
        XCTAssertLessThan(weakReport.strength, strongReport.strength)
    }

    // MARK: - Vault CRUD, Filtering, Redaction & Background Lock

    @MainActor
    func testPasswordManagerCRUDFiltersAndPrivacy() {
        let store = BrowserCredentialStore(inMemoryOnly: true)
        let manager = BrowserPasswordManager(store: store, isBiometricLockEnabled: true)

        XCTAssertFalse(manager.isUnlocked)

        let siteA = URL(string: "https://example.com/login")!
        let siteB = URL(string: "https://media.org/signin")!

        let c1 = manager.saveCredential(websiteName: "Example", url: siteA, username: "alice@example.com", password: "SecretPassword1!")
        let c2 = manager.saveCredential(websiteName: "Example Work", url: siteA, username: "work@example.com", password: "SecretPassword2!")
        let c3 = manager.saveCredential(websiteName: "MediaOrg", url: siteB, username: "bob", password: "SecretPassword3!")

        XCTAssertNotNil(c1)
        XCTAssertNotNil(c2)
        XCTAssertNotNil(c3)
        XCTAssertEqual(manager.credentials.count, 3)

        // Redacted debugDescription never exposes secrets
        if let c1 {
            let desc = c1.debugDescription
            XCTAssertFalse(desc.contains("SecretPassword1!"))
            XCTAssertFalse(desc.contains("alice@example.com"))
            XCTAssertTrue(desc.contains("REDACTED"))
        }

        // Multiple accounts for the same site + search + usage ranking
        if let c2 {
            manager.recordUsage(id: c2.id)
            manager.recordUsage(id: c2.id)
        }
        let frequent = manager.filteredCredentials(searchText: "", filter: .frequentlyUsed)
        XCTAssertEqual(frequent.first?.username, "work@example.com")

        let searchResults = manager.filteredCredentials(searchText: "alice", filter: .all)
        XCTAssertEqual(searchResults.count, 1)
        XCTAssertEqual(searchResults.first?.websiteName, "Example")

        // Backgrounding locks vault and masks sensitive content
        manager.handleSceneBackgrounded()
        XCTAssertTrue(manager.isAppInBackground)
        XCTAssertFalse(manager.isUnlocked)
        manager.handleSceneForegrounded()
        XCTAssertFalse(manager.isAppInBackground)

        // Delete single and delete all
        if let c1 {
            XCTAssertTrue(manager.deleteCredential(id: c1.id))
            XCTAssertEqual(manager.credentials.count, 2)
        }
        XCTAssertTrue(manager.deleteAllCredentials())
        XCTAssertTrue(manager.credentials.isEmpty)
    }

    // MARK: - Credential Matching & Public Suffix Isolation

    func testCredentialMatcherRespectsOriginsPSLAndHTTPSDowngrade() {
        let githubUser = BrowserSavedCredential(
            websiteName: "User GitHub Page",
            origin: "https://user.github.io",
            host: "user.github.io",
            username: "user1",
            password: "pw1"
        )
        let exampleLogin = BrowserSavedCredential(
            websiteName: "Example Login",
            origin: "https://login.example.com",
            host: "login.example.com",
            username: "user2",
            password: "pw2"
        )

        let all = [githubUser, exampleLogin]

        // Exact origin matches
        let exact = BrowserCredentialMatcher.matchingCredentials(
            for: URL(string: "https://user.github.io/signin")!,
            in: all
        )
        XCTAssertEqual(exact.map(\.username), ["user1"])

        // Sibling on public suffix (attacker.github.io) MUST NOT match user.github.io
        let attackerGithub = BrowserCredentialMatcher.matchingCredentials(
            for: URL(string: "https://attacker.github.io/phish")!,
            in: all
        )
        XCTAssertTrue(attackerGithub.isEmpty)

        // HTTP downgrade MUST NOT match HTTPS credential
        let insecureExample = BrowserCredentialMatcher.matchingCredentials(
            for: URL(string: "http://login.example.com/login")!,
            in: all
        )
        XCTAssertTrue(insecureExample.isEmpty)

        // Validated same registrable domain over HTTPS matches when enabled
        let siblingExample = BrowserCredentialMatcher.matchingCredentials(
            for: URL(string: "https://app.example.com/login")!,
            in: all
        )
        XCTAssertEqual(siblingExample.map(\.username), ["user2"])
    }

    // MARK: - AutoFill Coordinator & Bridge

    @MainActor
    func testAutoFillCoordinatorFlowAndSafeBridgeScripts() async {
        let store = BrowserCredentialStore(inMemoryOnly: true)
        let manager = BrowserPasswordManager(store: store, isBiometricLockEnabled: false)
        let coordinator = BrowserAutoFillCoordinator(passwordManager: manager)

        let loginURL = URL(string: "https://portal.example.com/login")!
        coordinator.handleBridgeMessage([
            "type": "formSubmitted",
            "origin": "https://portal.example.com",
            "pageTitle": "Portal Login",
            "username": "alice",
            "password": "P@ss\"word\\123",
            "isRegistration": false
        ], currentURL: loginURL)

        XCTAssertNotNil(coordinator.pendingSavePrompt)
        XCTAssertEqual(coordinator.pendingSavePrompt?.username, "alice")
        XCTAssertEqual(coordinator.pendingSavePrompt?.isUpdate, false)

        let saved = coordinator.confirmPendingSave()
        XCTAssertNotNil(saved)
        XCTAssertNil(coordinator.pendingSavePrompt)
        XCTAssertEqual(coordinator.matchingCredentials.count, 1)

        if let saved {
            let script = await coordinator.authenticateAndBuildFillScript(for: saved, targetURL: loginURL)
            XCTAssertNotNil(script)
            XCTAssertFalse(script?.contains(".submit(") ?? true, "AutoFill must never auto-submit forms")
        }

        let genScript = BrowserCredentialBridge.fillGeneratedPasswordScript("Generated!123")
        XCTAssertFalse(genScript.isEmpty)
        XCTAssertFalse(genScript.contains(".submit("))
    }
}
