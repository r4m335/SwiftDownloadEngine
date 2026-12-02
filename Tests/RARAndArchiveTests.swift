import XCTest
@testable import DownloadEngineKit

final class RARAndArchiveTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("RARAndArchiveTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testCanExtractSupportsZipAndRar() {
        XCTAssertTrue(ArchiveExtractor.canExtract(url: URL(fileURLWithPath: "/tmp/archive.zip")))
        XCTAssertTrue(ArchiveExtractor.canExtract(url: URL(fileURLWithPath: "/tmp/archive.RAR")))
        XCTAssertFalse(ArchiveExtractor.canExtract(url: URL(fileURLWithPath: "/tmp/readme.txt")))
    }

    func testCreateAndExtractZIPDirectoryRoundTrip() throws {
        let sourceDir = tempRoot.appendingPathComponent("SampleFolder", isDirectory: true)
        let nestedDir = sourceDir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let file1 = sourceDir.appendingPathComponent("hello.txt")
        let file2 = nestedDir.appendingPathComponent("data.bin")
        try Data("Hello ZIP world! Hello ZIP world!".utf8).write(to: file1)
        try Data([0xAA, 0xBB, 0xCC, 0xDD]).write(to: file2)

        let zipURL = tempRoot.appendingPathComponent("SampleFolder.zip")
        try ArchiveExtractor.createArchive(from: sourceDir, to: zipURL, format: .zip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipURL.path))

        let extractDir = tempRoot.appendingPathComponent("Extracted", isDirectory: true)
        let extracted = try ArchiveExtractor.extract(archiveURL: zipURL, to: extractDir, overwritePolicy: .overwrite)
        XCTAssertEqual(extracted.count, 2)

        let restored1 = try Data(contentsOf: extractDir.appendingPathComponent("SampleFolder/hello.txt"))
        let restored2 = try Data(contentsOf: extractDir.appendingPathComponent("SampleFolder/Sub/data.bin"))
        XCTAssertEqual(String(data: restored1, encoding: .utf8), "Hello ZIP world! Hello ZIP world!")
        XCTAssertEqual(restored2, Data([0xAA, 0xBB, 0xCC, 0xDD]))
    }

    func testCreateTarGzSingleFile() throws {
        let sourceFile = tempRoot.appendingPathComponent("notes.txt")
        try Data("Some tar.gz content".utf8).write(to: sourceFile)

        let tarGzURL = tempRoot.appendingPathComponent("notes.tar.gz")
        try ArchiveExtractor.createArchive(from: sourceFile, to: tarGzURL, format: .tarGz)
        let bytes = try Data(contentsOf: tarGzURL)
        XCTAssertGreaterThan(bytes.count, 10)
        XCTAssertEqual(bytes[0], 0x1F)
        XCTAssertEqual(bytes[1], 0x8B)
    }

    func testInvalidRarArchiveThrowsError() throws {
        let invalidRar = tempRoot.appendingPathComponent("corrupt.rar")
        try Data("not a valid rar".utf8).write(to: invalidRar)
        let outDir = tempRoot.appendingPathComponent("RarOut", isDirectory: true)
        XCTAssertThrowsError(try ArchiveExtractor.extract(archiveURL: invalidRar, to: outDir))
    }

    func testUnrarLicenseRegistered() {
        let unrarLicense = OpenSourceLicensesRegistry.allLicenses.first { $0.id == "unrar-swift" }
        XCTAssertNotNil(unrarLicense)
        XCTAssertTrue(unrarLicense?.isLinked ?? false)
        XCTAssertTrue(unrarLicense?.licenseName.contains("UnRAR") ?? false)
    }
}
