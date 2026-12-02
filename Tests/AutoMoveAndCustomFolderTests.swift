import XCTest
@testable import SwiftDownloadEngine

final class AutoMoveAndCustomFolderTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoMoveTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testSanitizeFolderName() {
        XCTAssertEqual(DownloadsDirectoryManager.sanitizeFolderName("  Movies  "), "Movies")
        XCTAssertEqual(DownloadsDirectoryManager.sanitizeFolderName("Work/Docs"), "Work_Docs")
        XCTAssertNil(DownloadsDirectoryManager.sanitizeFolderName("   "))
        XCTAssertNil(DownloadsDirectoryManager.sanitizeFolderName("."))
        XCTAssertNil(DownloadsDirectoryManager.sanitizeFolderName(".."))
        XCTAssertNil(DownloadsDirectoryManager.sanitizeFolderName(".hidden"))
    }

    func testCreateCustomFolderAndListSubfolders() throws {
        let created = try DownloadsDirectoryManager.createCustomFolder(named: "My Movies", in: tempRoot)
        XCTAssertEqual(created.lastPathComponent, "My Movies")
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        _ = try DownloadsDirectoryManager.createCustomFolder(named: "Alpha", in: tempRoot)
        let folders = DownloadsDirectoryManager.listSubfolders(in: tempRoot)
        XCTAssertEqual(folders, ["Alpha", "My Movies"])

        XCTAssertThrowsError(try DownloadsDirectoryManager.createCustomFolder(named: "..", in: tempRoot))
    }

    func testMoveCompletedFileToUserFolder() throws {
        let source = tempRoot.appendingPathComponent("episode.mp4")
        try Data("video".utf8).write(to: source)

        let moved = try DownloadsDirectoryManager.moveCompletedFile(
            at: source,
            toSubfolder: "Series",
            in: tempRoot
        )
        XCTAssertEqual(moved.deletingLastPathComponent().lastPathComponent, "Series")
        XCTAssertEqual(moved.lastPathComponent, "episode.mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))

        // Idempotent when already inside the target folder
        let secondMove = try DownloadsDirectoryManager.moveCompletedFile(
            at: moved,
            toSubfolder: "Series",
            in: tempRoot
        )
        XCTAssertEqual(secondMove.standardizedFileURL, moved.standardizedFileURL)
    }

    func testAppSettingsCategoryFolderMappingsAndAutoMove() throws {
        var settings = AppSettings.default
        XCTAssertFalse(settings.autoMoveOnCompletion)
        XCTAssertEqual(settings.subfolderName(for: .videos), "Videos")

        settings.autoMoveOnCompletion = true
        settings.registerCustomFolder("Cinema")
        settings.registerCustomFolder("cinema") // case-insensitive deduplication
        XCTAssertEqual(settings.customFolders, ["Cinema"])

        settings.setSubfolderName("Cinema", for: .videos)
        XCTAssertEqual(settings.subfolderName(for: .videos), "Cinema")
        XCTAssertEqual(settings.autoMoveDestinationSubfolder(for: .videos), "Cinema")

        settings.defaultAutoMoveFolder = "Inbox"
        XCTAssertEqual(settings.autoMoveDestinationSubfolder(for: .documents), "Inbox")
        XCTAssertEqual(settings.autoMoveDestinationSubfolder(for: .videos), "Cinema")

        // Clearing custom mapping restores category default
        settings.setSubfolderName(nil, for: .videos)
        XCTAssertEqual(settings.subfolderName(for: .videos), "Videos")

        // Round-trip Codable persistence
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertTrue(decoded.autoMoveOnCompletion)
        XCTAssertEqual(decoded.customFolders, ["Cinema"])
        XCTAssertEqual(decoded.defaultAutoMoveFolder, "Inbox")
    }
}
