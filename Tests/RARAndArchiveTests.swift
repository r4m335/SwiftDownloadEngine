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

    func testZIPExtractionReportsFilesSavedBeforeALaterFailure() throws {
        let first = tempRoot.appendingPathComponent("first.txt")
        let second = tempRoot.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        var archiveData = try ArchiveExtractor.makeZIPData(from: [
            ArchiveExtractor.SourceArchiveEntry(url: first, relativePath: "first.txt", isDirectory: false),
            ArchiveExtractor.SourceArchiveEntry(url: second, relativePath: "second.txt", isDirectory: false)
        ])

        let eocdOffset = archiveData.count - 22
        var centralOffset = Int(readUInt32(archiveData, at: eocdOffset + 16))
        let entryCount = Int(readUInt16(archiveData, at: eocdOffset + 10))
        XCTAssertEqual(entryCount, 2)
        for entryIndex in 0..<entryCount {
            let nameLength = Int(readUInt16(archiveData, at: centralOffset + 28))
            let extraLength = Int(readUInt16(archiveData, at: centralOffset + 30))
            let commentLength = Int(readUInt16(archiveData, at: centralOffset + 32))
            if entryIndex == 1 {
                let expectedCRC = readUInt32(archiveData, at: centralOffset + 16)
                let corruptedCRC = expectedCRC ^ 0x1
                for byteIndex in 0..<4 {
                    archiveData[centralOffset + 16 + byteIndex] = UInt8((corruptedCRC >> (byteIndex * 8)) & 0xFF)
                }
            }
            centralOffset += 46 + nameLength + extraLength + commentLength
        }

        let archiveURL = tempRoot.appendingPathComponent("partial.zip")
        try archiveData.write(to: archiveURL)
        let destination = tempRoot.appendingPathComponent("Partial", isDirectory: true)
        XCTAssertThrowsError(try ArchiveExtractor.extract(
            archiveURL: archiveURL,
            to: destination,
            overwritePolicy: .overwrite
        )) { error in
            guard let extractionError = error as? ArchiveExtractorError,
                  case let .partialFailure(extractedURLs, _) = extractionError else {
                return XCTFail("Expected partial extraction error, got \(error)")
            }
            XCTAssertEqual(extractedURLs.map(\.lastPathComponent), ["first.txt"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: extractedURLs[0].path))
        }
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

    func testZIPWriterUsesZIP64EndRecordsForLargeEntryCount() throws {
        let entries = (0..<Int(UInt16.max)).map { index in
            ArchiveExtractor.SourceArchiveEntry(
                url: tempRoot,
                relativePath: "folder-\(index)/",
                isDirectory: true
            )
        }

        let zipData = try ArchiveExtractor.makeZIPData(from: entries)
        let eocdOffset = zipData.count - 22
        let zip64LocatorOffset = eocdOffset - 20
        let zip64EOCDOffset = Int(readUInt64(zipData, at: zip64LocatorOffset + 8))

        XCTAssertEqual(readUInt32(zipData, at: eocdOffset), 0x06054B50)
        XCTAssertEqual(readUInt16(zipData, at: eocdOffset + 8), UInt16.max)
        XCTAssertEqual(readUInt16(zipData, at: eocdOffset + 10), UInt16.max)
        XCTAssertEqual(readUInt32(zipData, at: zip64LocatorOffset), 0x07064B50)
        XCTAssertEqual(readUInt32(zipData, at: zip64EOCDOffset), 0x06064B50)
        XCTAssertEqual(readUInt64(zipData, at: zip64EOCDOffset + 32), UInt64(entries.count))
    }

    func testTarWriterUsesUstarPrefixForLongPaths() throws {
        let path = String(repeating: "folder/", count: 25) + "file.txt"
        let entry = ArchiveExtractor.SourceArchiveEntry(
            url: tempRoot,
            relativePath: path,
            isDirectory: true
        )

        let tarData = try ArchiveExtractor.makeTarData(from: [entry])
        let name = readNullTerminatedString(tarData, range: 0..<100)
        let prefix = readNullTerminatedString(tarData, range: 345..<500)

        XCTAssertEqual(tarData[156], UInt8(ascii: "5"))
        XCTAssertFalse(prefix.isEmpty)
        XCTAssertEqual("\(prefix)/\(name)", path)
    }

    func testTarWriterUsesPAXForPathsThatExceedUstarLimits() throws {
        let path = String(repeating: "long-folder/", count: 30) + "file.txt"
        let sourceFile = tempRoot.appendingPathComponent("payload.txt")
        try Data("payload".utf8).write(to: sourceFile)
        let entry = ArchiveExtractor.SourceArchiveEntry(
            url: sourceFile,
            relativePath: path,
            isDirectory: false
        )

        let tarData = try ArchiveExtractor.makeTarData(from: [entry])
        let paxSize = readOctalField(tarData, range: 124..<136)
        let paxPayload = try XCTUnwrap(String(
            data: tarData[512..<(512 + paxSize)],
            encoding: .utf8
        ))
        let separator = try XCTUnwrap(paxPayload.firstIndex(of: " "))
        let declaredLength = try XCTUnwrap(Int(String(paxPayload[..<separator])))

        XCTAssertEqual(tarData[156], UInt8(ascii: "x"))
        XCTAssertEqual(declaredLength, paxPayload.utf8.count)
        XCTAssertEqual(String(paxPayload[paxPayload.index(after: separator)...]), "path=\(path)\n")
        XCTAssertEqual(
            readNullTerminatedString(tarData, range: 1024..<(1024 + 100)),
            "PaxFiles/0"
        )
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

    private func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for byteIndex in 0..<8 {
            value |= UInt64(data[offset + byteIndex]) << (byteIndex * 8)
        }
        return value
    }

    private func readOctalField(_ data: Data, range: Range<Int>) -> Int {
        let digits = data[range]
            .filter { $0 != 0 && $0 != 0x20 }
        return Int(String(decoding: digits, as: UTF8.self), radix: 8) ?? 0
    }

    private func readNullTerminatedString(_ data: Data, range: Range<Int>) -> String {
        let bytes = data[range].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    func testCreateAndExtractTarGzRoundTrip() throws {
        let sourceDir = tempRoot.appendingPathComponent("tar_src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let nestedDir = sourceDir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let payload = Data("Hello TAR.GZ extraction!".utf8)
        try payload.write(to: nestedDir.appendingPathComponent("hello.txt"))

        let tarGzURL = tempRoot.appendingPathComponent("bundle.tar.gz")
        try ArchiveExtractor.createTarGz(from: sourceDir, to: tarGzURL)
        XCTAssertTrue(ArchiveExtractor.canExtract(url: tarGzURL))

        let extractDir = tempRoot.appendingPathComponent("tar_out", isDirectory: true)
        let extracted = try ArchiveExtractor.extract(archiveURL: tarGzURL, to: extractDir)
        XCTAssertFalse(extracted.isEmpty)

        let extractedFile = extractDir.appendingPathComponent("tar_src/nested/hello.txt")
        XCTAssertEqual(try Data(contentsOf: extractedFile), payload)
    }
}
