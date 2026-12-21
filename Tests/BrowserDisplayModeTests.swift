import XCTest
@testable import DownloadEngineKit

final class BrowserDisplayModeTests: XCTestCase {
    func testDomainKeyUsesRegistrableDomainAndSeparatesUnrelatedSites() {
        XCTAssertEqual(
            WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://m.youtube.com/watch?v=1")!),
            "youtube.com"
        )
        XCTAssertEqual(
            WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://docs.example.co.uk/page")!),
            "example.co.uk"
        )
        XCTAssertEqual(
            WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://user.github.io/project")!),
            "user.github.io"
        )
        XCTAssertNotEqual(
            WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://example.com")!),
            WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://example.net")!)
        )
        XCTAssertNil(WebsiteDisplayPreferenceStore.domainKey(for: URL(string: "https://co.uk")!))
    }

    func testWebsitePreferenceOverridesGlobalDefaultAndCanBeCleared() {
        var settings = AppSettings(defaultWebsiteDisplayMode: .desktop)
        let youtubeURL = URL(string: "https://youtube.com/watch?v=1")!
        let subdomainURL = URL(string: "https://music.youtube.com/")!
        let unrelatedURL = URL(string: "https://example.net/")!

        XCTAssertEqual(BrowserDisplayModeManager.effectiveMode(for: unrelatedURL, settings: settings), .desktop)
        XCTAssertEqual(
            WebsiteDisplayPreferenceStore.setPreference(for: youtubeURL, mode: .mobile, in: &settings.websiteDisplayPreferences),
            "youtube.com"
        )
        XCTAssertEqual(BrowserDisplayModeManager.effectiveMode(for: subdomainURL, settings: settings), .mobile)
        XCTAssertEqual(BrowserDisplayModeManager.effectiveMode(for: unrelatedURL, settings: settings), .desktop)

        XCTAssertEqual(
            WebsiteDisplayPreferenceStore.clearPreference(for: youtubeURL, in: &settings.websiteDisplayPreferences),
            "youtube.com"
        )
        XCTAssertEqual(BrowserDisplayModeManager.effectiveMode(for: subdomainURL, settings: settings), .desktop)
    }

    func testTemporaryOverrideTakesPrecedenceWithoutChangingSavedPreferences() {
        var settings = AppSettings(defaultWebsiteDisplayMode: .desktop)
        let url = URL(string: "https://github.com/user/repo")!
        _ = WebsiteDisplayPreferenceStore.setPreference(
            for: url,
            mode: .desktop,
            in: &settings.websiteDisplayPreferences
        )
        let savedPreferences = settings.websiteDisplayPreferences

        XCTAssertEqual(
            BrowserDisplayModeManager.effectiveMode(for: url, settings: settings, temporaryOverride: .mobile),
            .mobile
        )
        XCTAssertEqual(settings.websiteDisplayPreferences, savedPreferences)
    }

    func testWebsiteDisplayPreferencesPersistThroughAppSettings() {
        let suiteName = "test_website_display_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        let url = URL(string: "https://github.com/user/repo")!
        _ = WebsiteDisplayPreferenceStore.setPreference(
            for: url,
            mode: .desktop,
            in: &settings.websiteDisplayPreferences
        )
        settings.save(to: defaults)

        let restored = AppSettings.load(from: defaults)
        XCTAssertEqual(restored.websiteDisplayPreferences.first?.domain, "github.com")
        XCTAssertEqual(restored.websiteDisplayPreferences.first?.displayMode, .desktop)
        XCTAssertEqual(restored.defaultWebsiteDisplayMode, .mobile)
    }
}
