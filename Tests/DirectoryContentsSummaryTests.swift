import XCTest
@testable import DownloadEngineKit

final class DirectoryContentsSummaryTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DirectoryContentsSummaryTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testSummaryRecursivelyCountsVisibleItemsAndFileBytes() async throws {
        let folder = tempRoot.appendingPathComponent("Folder", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        let hiddenDirectory = folder.appendingPathComponent(".Hidden", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 10).write(to: folder.appendingPathComponent("visible.txt"))
        try Data(repeating: 0x02, count: 20).write(to: nested.appendingPathComponent("deep.bin"))
        try Data(repeating: 0x03, count: 30).write(to: folder.appendingPathComponent(".hidden.txt"))
        try Data(repeating: 0x04, count: 40).write(to: hiddenDirectory.appendingPathComponent("secret.txt"))

        let summary = try await DownloadsDirectoryManager.directoryContentsSummaryAsync(
            in: folder,
            within: tempRoot
        )

        XCTAssertEqual(summary.itemCount, 3)
        XCTAssertEqual(summary.directItemCount, 2)
        XCTAssertEqual(summary.recursiveFileCount, 2)
        XCTAssertEqual(summary.recursiveFolderCount, 1)
        XCTAssertEqual(summary.totalSizeBytes, 30)
        XCTAssertTrue(summary.isComplete)
    }

    func testSummaryCountsButDoesNotFollowSymlinksOutsideRoot() async throws {
        let folder = tempRoot.appendingPathComponent("Folder", isDirectory: true)
        let outsideFolder = tempRoot.deletingLastPathComponent()
            .appendingPathComponent("DirectoryContentsSummaryOutside_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideFolder) }
        try Data(repeating: 0x01, count: 50).write(to: outsideFolder.appendingPathComponent("outside.txt"))
        let link = folder.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFolder)

        let summary = try await DownloadsDirectoryManager.directoryContentsSummaryAsync(
            in: folder,
            within: tempRoot
        )

        XCTAssertEqual(summary.itemCount, 1)
        XCTAssertEqual(summary.directItemCount, 1)
        XCTAssertEqual(summary.recursiveFileCount, 0)
        XCTAssertEqual(summary.recursiveFolderCount, 0)
        XCTAssertEqual(summary.totalSizeBytes, 0)
        XCTAssertTrue(summary.isComplete)
    }

    func testHiddenEntriesAreOptInAndInternalRecycleBinIsExcluded() throws {
        let hiddenFile = tempRoot.appendingPathComponent(".hidden.txt")
        let hiddenFolder = tempRoot.appendingPathComponent(".hidden-folder", isDirectory: true)
        let recycleBin = tempRoot.appendingPathComponent(".RecycleBin", isDirectory: true)
        try Data([0x01]).write(to: hiddenFile)
        try FileManager.default.createDirectory(at: hiddenFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recycleBin, withIntermediateDirectories: true)

        let defaultEntries = try DownloadsDirectoryManager.listDirectoryEntries(
            in: tempRoot,
            within: tempRoot
        )
        let hiddenEntries = try DownloadsDirectoryManager.listDirectoryEntries(
            in: tempRoot,
            within: tempRoot,
            includeHidden: true
        )

        XCTAssertFalse(defaultEntries.contains { $0.name == ".hidden.txt" })
        XCTAssertTrue(hiddenEntries.contains { $0.name == ".hidden.txt" && $0.isHidden })
        XCTAssertTrue(hiddenEntries.contains { $0.name == ".hidden-folder" && $0.isDirectory })
        XCTAssertFalse(hiddenEntries.contains { $0.name == ".RecycleBin" })

        let visibleSearch = try DownloadsDirectoryManager.searchDirectoryEntries(
            in: tempRoot,
            query: "hidden",
            within: tempRoot
        )
        let hiddenSearch = try DownloadsDirectoryManager.searchDirectoryEntries(
            in: tempRoot,
            query: "hidden",
            within: tempRoot,
            includeHidden: true
        )
        XCTAssertTrue(visibleSearch.isEmpty)
        XCTAssertTrue(hiddenSearch.contains { $0.name == ".hidden.txt" })
    }

    func testRecursiveSearchReturnsRelativeParentPath() throws {
        let nested = tempRoot
            .appendingPathComponent("Videos", isDirectory: true)
            .appendingPathComponent("Series", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let target = nested.appendingPathComponent("episode.mp4")
        try Data([0x01]).write(to: target)

        let results = try DownloadsDirectoryManager.searchDirectoryEntries(
            in: tempRoot,
            query: "episode",
            within: tempRoot
        )

        XCTAssertEqual(
            results.map { $0.url.resolvingSymlinksInPath().path },
            [target.resolvingSymlinksInPath().path]
        )
        XCTAssertEqual(results.first?.relativePath, "Videos/Series")
    }
}
