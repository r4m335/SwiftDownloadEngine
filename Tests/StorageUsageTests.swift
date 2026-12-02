import XCTest
@testable import DownloadEngineKit

final class StorageUsageTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("StorageUsageTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testAnalyzeCategoryAndPartialFilesAndClear() throws {
        let videosDir = tempRoot.appendingPathComponent("Videos", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: videosDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let videoFile = videosDir.appendingPathComponent("clip.mp4")
        let docFile = docsDir.appendingPathComponent("guide.pdf")
        let orphanedPart = tempRoot.appendingPathComponent("aborted.zip.part")
        let activePart = tempRoot.appendingPathComponent("active.iso.part")
        let orphanedTmp = videosDir.appendingPathComponent("segment_0.tmp")

        try Data(repeating: 0x01, count: 1000).write(to: videoFile)
        try Data(repeating: 0x02, count: 500).write(to: docFile)
        try Data(repeating: 0x03, count: 250).write(to: orphanedPart)
        try Data(repeating: 0x04, count: 300).write(to: activePart)
        try Data(repeating: 0x05, count: 150).write(to: orphanedTmp)

        let report = StorageUsageAnalyzer.analyze(
            in: tempRoot,
            activeDestinationPaths: [activePart.path]
        )

        XCTAssertEqual(report.totalDownloadsBytes, 1500)
        XCTAssertEqual(report.totalDownloadsCount, 2)
        XCTAssertEqual(report.partialFiles.count, 2)
        XCTAssertEqual(report.partialFilesBytes, 400)
        XCTAssertNotNil(report.freeSpaceBytes)

        let videoUsage = report.categoryUsages.first { $0.category == .videos }
        let docUsage = report.categoryUsages.first { $0.category == .documents }
        XCTAssertEqual(videoUsage?.bytes, 1000)
        XCTAssertEqual(videoUsage?.fileCount, 1)
        XCTAssertEqual(docUsage?.bytes, 500)
        XCTAssertEqual(docUsage?.fileCount, 1)

        // Clear leftover partial files (must preserve activePart)
        let cleanup = StorageUsageAnalyzer.clearPartialFiles(
            in: tempRoot,
            activeDestinationPaths: [activePart.path]
        )
        XCTAssertEqual(cleanup.deletedFileCount, 2)
        XCTAssertEqual(cleanup.freedBytes, 400)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanedPart.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanedTmp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activePart.path))

        // Clear a specific category
        let catCleanup = StorageUsageAnalyzer.clearCategoryFiles(.documents, in: tempRoot)
        XCTAssertEqual(catCleanup.deletedFileCount, 1)
        XCTAssertEqual(catCleanup.freedBytes, 500)
        XCTAssertFalse(FileManager.default.fileExists(atPath: docFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoFile.path))
    }

    func testListDirectoryEntriesFoldersFirst() throws {
        let subDir = tempRoot.appendingPathComponent("ZetaFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let fileA = tempRoot.appendingPathComponent("alpha.pdf")
        try Data("pdf".utf8).write(to: fileA)

        let entries = DownloadsDirectoryManager.listDirectoryEntries(in: tempRoot)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[0].name, "ZetaFolder")
        XCTAssertFalse(entries[1].isDirectory)
        XCTAssertEqual(entries[1].name, "alpha.pdf")
        XCTAssertEqual(entries[1].category, .documents)
    }
}
