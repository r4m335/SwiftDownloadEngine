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

    func testAnalyzeAsyncMatchesSynchronousReport() async throws {
        let file = tempRoot.appendingPathComponent("async.pdf")
        try Data(repeating: 0x07, count: 128).write(to: file)

        let synchronous = StorageUsageAnalyzer.analyze(in: tempRoot)
        let asynchronous = await StorageUsageAnalyzer.analyzeAsync(in: tempRoot)

        XCTAssertEqual(asynchronous.categoryUsages, synchronous.categoryUsages)
        XCTAssertEqual(asynchronous.totalDownloadsBytes, synchronous.totalDownloadsBytes)
        XCTAssertEqual(asynchronous.totalDownloadsCount, synchronous.totalDownloadsCount)
        XCTAssertEqual(asynchronous.partialFiles, synchronous.partialFiles)
        XCTAssertEqual(asynchronous.partialFilesBytes, synchronous.partialFilesBytes)
        XCTAssertEqual(asynchronous.warnings, synchronous.warnings)
    }

    func testAnalyzeReportsWhenBaseDirectoryCannotBeScanned() {
        let missingDirectory = tempRoot.appendingPathComponent("missing", isDirectory: true)
        let report = StorageUsageAnalyzer.analyze(in: missingDirectory)

        XCTAssertFalse(report.warnings.isEmpty)
    }

    func testClearPartialFilesAsyncDeletesOrphans() async throws {
        let orphan = tempRoot.appendingPathComponent("orphan.tmp")
        try Data(repeating: 0x08, count: 64).write(to: orphan)

        let result = await StorageUsageAnalyzer.clearPartialFilesAsync(in: tempRoot)

        XCTAssertEqual(result.deletedFileCount, 1)
        XCTAssertEqual(result.freedBytes, 64)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testListDirectoryEntriesFoldersFirst() async throws {
        let subDir = tempRoot.appendingPathComponent("ZetaFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let fileA = tempRoot.appendingPathComponent("alpha.pdf")
        try Data("pdf".utf8).write(to: fileA)

        let entries = try await DownloadsDirectoryManager.listDirectoryEntriesAsync(in: tempRoot)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[0].name, "ZetaFolder")
        XCTAssertFalse(entries[1].isDirectory)
        XCTAssertEqual(entries[1].name, "alpha.pdf")
        XCTAssertEqual(entries[1].category, .documents)
    }

    func testListDirectoryEntriesThrowsWhenDirectoryCannotBeRead() {
        let missingDirectory = tempRoot.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(
            try DownloadsDirectoryManager.listDirectoryEntries(in: missingDirectory, within: tempRoot)
        )
    }

    func testListDirectoryEntriesRejectsSymlinkOutsideRoot() throws {
        let outsideDirectory = tempRoot.deletingLastPathComponent()
            .appendingPathComponent("StorageUsageTests_Outside_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDirectory) }

        let link = tempRoot.appendingPathComponent("OutsideLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideDirectory)

        XCTAssertFalse(DownloadsDirectoryManager.isWithinDirectory(link, baseDirectory: tempRoot))
        XCTAssertThrowsError(
            try DownloadsDirectoryManager.listDirectoryEntries(in: link, within: tempRoot)
        )
    }

    func testIsWithinDirectoryRejectsSiblingWithSharedPathPrefix() {
        let sibling = URL(fileURLWithPath: tempRoot.path + "-sibling", isDirectory: true)
        XCTAssertFalse(DownloadsDirectoryManager.isWithinDirectory(sibling, baseDirectory: tempRoot))
    }
}
