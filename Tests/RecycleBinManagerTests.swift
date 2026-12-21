import XCTest
@testable import DownloadEngineKit

private final class FailingManifestFileManager: FileManager {
    private let failingDirectoryPath: String
    private var createDirectoryCount = 0

    init(failingDirectory: URL) {
        failingDirectoryPath = failingDirectory.standardizedFileURL.path
        super.init()
    }

    override func createDirectory(
        at url: URL,
        withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        if url.standardizedFileURL.path == failingDirectoryPath {
            createDirectoryCount += 1
            if createDirectoryCount == 2 {
                throw NSError(domain: "RecycleBinManagerTests", code: 1)
            }
        }
        try super.createDirectory(
            at: url,
            withIntermediateDirectories: createIntermediates,
            attributes: attributes
        )
    }
}

private final class FailingRemovalFileManager: FileManager {
    private let failingFilePath: String

    init(failingFile: URL) {
        failingFilePath = failingFile.standardizedFileURL.path
        super.init()
    }

    override func removeItem(at URL: URL) throws {
        if URL.standardizedFileURL.path == failingFilePath {
            throw NSError(domain: "RecycleBinManagerTests", code: 2)
        }
        try super.removeItem(at: URL)
    }
}

final class RecycleBinManagerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecycleBinManagerTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testMoveAndRestoreResolvesOriginalNameConflict() throws {
        let nestedDirectory = tempRoot.appendingPathComponent("Videos", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        let source = nestedDirectory.appendingPathComponent("episode.mp4")
        try Data("trashed content".utf8).write(to: source)

        let item = try RecycleBinManager.moveToRecycleBin(url: source, baseDirectory: tempRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(RecycleBinManager.listItems(in: tempRoot).map(\.id), [item.id])

        try Data("existing content".utf8).write(to: source)
        let restoredURL = try RecycleBinManager.restore(item, in: tempRoot)

        XCTAssertEqual(restoredURL.lastPathComponent, "episode-restored.mp4")
        XCTAssertEqual(try Data(contentsOf: restoredURL), Data("trashed content".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("existing content".utf8))
        XCTAssertTrue(RecycleBinManager.listItems(in: tempRoot).isEmpty)
    }

    func testMoveToRecycleBinRejectsSiblingWithSharedPathPrefix() throws {
        let siblingRoot = URL(fileURLWithPath: tempRoot.path + "-outside", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: siblingRoot) }
        let outsideFile = siblingRoot.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outsideFile)

        XCTAssertThrowsError(
            try RecycleBinManager.moveToRecycleBin(url: outsideFile, baseDirectory: tempRoot)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    func testMalformedManifestPreventsMoveAndPreservesSource() throws {
        let source = tempRoot.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: source)
        let binDirectory = RecycleBinManager.recycleBinDirectory(in: tempRoot)
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: binDirectory.appendingPathComponent("manifest.json"))

        XCTAssertThrowsError(
            try RecycleBinManager.moveToRecycleBin(url: source, baseDirectory: tempRoot)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testManifestPersistenceFailureRollsBackRecycleMove() throws {
        let source = tempRoot.appendingPathComponent("rollback.txt")
        try Data("recover me".utf8).write(to: source)
        let failingFileManager = FailingManifestFileManager(
            failingDirectory: RecycleBinManager.recycleBinDirectory(in: tempRoot)
        )

        XCTAssertThrowsError(
            try RecycleBinManager.moveToRecycleBin(
                url: source,
                baseDirectory: tempRoot,
                fileManager: failingFileManager
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(RecycleBinManager.listItems(in: tempRoot).isEmpty)
    }

    func testPermanentDeleteFailureRestoresManifestEntry() throws {
        let source = tempRoot.appendingPathComponent("preserve.txt")
        try Data("preserve me".utf8).write(to: source)
        let item = try RecycleBinManager.moveToRecycleBin(url: source, baseDirectory: tempRoot)
        let failingFileManager = FailingRemovalFileManager(
            failingFile: RecycleBinManager.trashedURL(for: item, in: tempRoot)
        )

        XCTAssertThrowsError(
            try RecycleBinManager.permanentlyDelete(item, in: tempRoot, fileManager: failingFileManager)
        )
        XCTAssertEqual(RecycleBinManager.listItems(in: tempRoot).map(\.id), [item.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: RecycleBinManager.trashedURL(for: item, in: tempRoot).path))
    }

    func testInvalidManifestPathCannotRestoreOutsideDownloadsRoot() throws {
        let source = tempRoot.appendingPathComponent("restore.txt")
        try Data("safe".utf8).write(to: source)
        let item = try RecycleBinManager.moveToRecycleBin(url: source, baseDirectory: tempRoot)
        let forgedItem = RecycleBinItem(
            id: item.id,
            originalName: item.originalName,
            originalRelativePath: "../outside.txt",
            trashedFilename: item.trashedFilename,
            sizeBytes: item.sizeBytes,
            isDirectory: item.isDirectory,
            deletedAt: item.deletedAt,
            category: item.category
        )
        let manifestURL = RecycleBinManager.recycleBinDirectory(in: tempRoot)
            .appendingPathComponent("manifest.json")
        try JSONEncoder().encode([forgedItem]).write(to: manifestURL, options: .atomic)

        XCTAssertThrowsError(try RecycleBinManager.restore(item, in: tempRoot))
        XCTAssertTrue(FileManager.default.fileExists(atPath: RecycleBinManager.trashedURL(for: item, in: tempRoot).path))
    }

    func testEmptyRecycleBinRemovesItemsAndManifestEntries() throws {
        let first = tempRoot.appendingPathComponent("first.txt")
        let second = tempRoot.appendingPathComponent("second.txt")
        try Data(repeating: 0x01, count: 10).write(to: first)
        try Data(repeating: 0x02, count: 20).write(to: second)
        _ = try RecycleBinManager.moveToRecycleBin(url: first, baseDirectory: tempRoot)
        _ = try RecycleBinManager.moveToRecycleBin(url: second, baseDirectory: tempRoot)

        let result = try RecycleBinManager.emptyRecycleBin(in: tempRoot)

        XCTAssertEqual(result.deletedFileCount, 2)
        XCTAssertEqual(result.freedBytes, 30)
        XCTAssertTrue(RecycleBinManager.listItems(in: tempRoot).isEmpty)
    }

    func testRenameSanitizesNameAndResolvesCollision() throws {
        let source = tempRoot.appendingPathComponent("original.txt")
        let existing = tempRoot.appendingPathComponent("new_name.txt")
        try Data("source".utf8).write(to: source)
        try Data("existing".utf8).write(to: existing)

        let renamed = try DownloadsDirectoryManager.renameEntry(
            at: source,
            to: "new/name.txt",
            within: tempRoot
        )

        XCTAssertEqual(renamed.lastPathComponent, "new_name (1).txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: renamed), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing".utf8))
    }
}
