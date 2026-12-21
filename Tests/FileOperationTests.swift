import XCTest
@testable import DownloadEngineKit

final class FileOperationTests: XCTestCase {
    func testImportCopiesMultipleFilesAndResolvesNameConflicts() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileImportTests_\(UUID().uuidString)", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("Sources", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstSource = sourceDirectory.appendingPathComponent("movie.mp4")
        let secondSource = sourceDirectory.appendingPathComponent("notes.txt")
        let existingMovie = destinationDirectory.appendingPathComponent("movie.mp4")
        try Data(repeating: 0x11, count: 1024).write(to: firstSource)
        try Data([0x22, 0x23]).write(to: secondSource)
        try Data([0x33]).write(to: existingMovie)

        let result = DownloadsDirectoryManager.importFiles(
            [firstSource, secondSource],
            into: destinationDirectory,
            within: root
        )

        XCTAssertEqual(result.successfulItems.count, 2)
        XCTAssertEqual(result.failedItems.count, 0)
        XCTAssertEqual(result.skippedItems.count, 0)
        XCTAssertEqual(try Data(contentsOf: firstSource), Data(repeating: 0x11, count: 1024))
        XCTAssertEqual(try Data(contentsOf: existingMovie), Data([0x33]))
        XCTAssertEqual(
            try Data(contentsOf: destinationDirectory.appendingPathComponent("movie (1).mp4")),
            Data(repeating: 0x11, count: 1024)
        )
        XCTAssertEqual(
            try Data(contentsOf: destinationDirectory.appendingPathComponent("notes.txt")),
            Data([0x22, 0x23])
        )
    }

    func testImportReportsSkippedDirectoriesAndFailedSources() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileImportReportTests_\(UUID().uuidString)", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missingFile = root.appendingPathComponent("missing.txt")

        let result = DownloadsDirectoryManager.importFiles(
            [sourceDirectory, missingFile],
            into: destinationDirectory,
            within: root
        )

        XCTAssertEqual(result.successfulItems.count, 0)
        XCTAssertEqual(result.skippedItems.count, 1)
        XCTAssertEqual(result.failedItems.count, 1)
        XCTAssertEqual(result.skippedItems.first?.sourceURL, sourceDirectory)
        XCTAssertEqual(result.failedItems.first?.sourceURL, missingFile)
    }
}
