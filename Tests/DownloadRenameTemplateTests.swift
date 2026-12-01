import XCTest
@testable import DownloadEngineKit

final class DownloadRenameTemplateTests: XCTestCase {
    func testRendersDefaultTitleResolutionDomainTemplate() {
        let result = DownloadRenameTemplate.render(
            template: "{title}-{resolution}-{domain}",
            context: DownloadRenameContext(
                title: "Keynote Stream",
                resolution: "1080p",
                domain: "www.example.com",
                originalFilename: "master_playlist.mp4"
            )
        )
        XCTAssertEqual(result, "Keynote Stream-1080p-example.com.mp4")
    }

    func testCollapsesEmptyResolutionAndSanitizesUnsafeCharacters() {
        let result = DownloadRenameTemplate.render(
            template: "{title}-{resolution}-{domain}",
            context: DownloadRenameContext(
                title: "My: Video / Part 1",
                resolution: nil,
                domain: "cdn.example.org",
                originalFilename: "blob.ts"
            )
        )
        XCTAssertEqual(result, "My_ Video _ Part 1-cdn.example.org.ts")
    }

    func testSupportsDateAndFilenamePlaceholdersWithFallbackExtension() {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 UTC
        let result = DownloadRenameTemplate.render(
            template: "{date}_{filename}_{resolution}",
            context: DownloadRenameContext(
                title: "Ignored",
                resolution: "720p",
                domain: "example.com",
                originalFilename: "clip",
                date: fixedDate
            ),
            fallbackExtension: "mp4"
        )
        XCTAssertTrue(result.hasSuffix("_clip_720p.mp4"))
    }

    func testAppSettingsPersistsRenameTemplate() {
        let suiteName = "RenameTemplateSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        settings.enableRenameTemplate = true
        settings.renameTemplate = "{domain}-{title}-{resolution}"
        settings.save(to: defaults)

        let loaded = AppSettings.load(from: defaults)
        XCTAssertTrue(loaded.enableRenameTemplate)
        XCTAssertEqual(loaded.renameTemplate, "{domain}-{title}-{resolution}")
    }
}
