import XCTest
@testable import DownloadEngineKit

final class SettingsSearchTests: XCTestCase {
    func testEmptyQueryReturnsAllGroups() {
        let groups = SettingsSearchIndex.groupedResults(for: "   ")
        XCTAssertFalse(groups.isEmpty)
        let total = groups.reduce(0) { $0 + $1.items.count }
        XCTAssertEqual(total, SettingsSearchIndex.allItems.count)
    }

    func testKeywordAndSectionFiltering() {
        let youtube = SettingsSearchIndex.groupedResults(for: "youtube")
        XCTAssertEqual(youtube.count, 1)
        XCTAssertEqual(youtube.first?.sectionTitle, "Browser")
        XCTAssertTrue(youtube.first?.items.contains { $0.id == "br.shields" } ?? false)

        let none = SettingsSearchIndex.groupedResults(for: "nonexistent_xyz_setting")
        XCTAssertTrue(none.isEmpty)
    }
}
