import XCTest
@testable import DownloadEngineKit

final class BrowserPDFExportTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserPDFExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testConfigurationPageSizesAndOrientations() {
        var config = BrowserPDFConfiguration()
        XCTAssertEqual(config.pageSize, .a4)
        XCTAssertEqual(config.orientation, .portrait)
        XCTAssertEqual(config.margins, .normal)

        let portraitA4 = config.resolvedPageSize()
        XCTAssertEqual(portraitA4.width, 595.2, accuracy: 0.1)
        XCTAssertEqual(portraitA4.height, 841.8, accuracy: 0.1)

        config.orientation = .landscape
        let landscapeA4 = config.resolvedPageSize()
        XCTAssertEqual(landscapeA4.width, 841.8, accuracy: 0.1)
        XCTAssertEqual(landscapeA4.height, 595.2, accuracy: 0.1)

        config.orientation = .automatic
        let autoLandscape = config.resolvedPageSize(contentWidth: 1400, contentHeight: 800)
        XCTAssertGreaterThan(autoLandscape.width, autoLandscape.height)

        let autoPortrait = config.resolvedPageSize(contentWidth: 390, contentHeight: 3000)
        XCTAssertGreaterThan(autoPortrait.height, autoPortrait.width)
    }

    func testFilenameBuilderSanitizationAndDeduplication() {
        let normal = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: "Understanding Artificial Intelligence",
            sourceURL: URL(string: "https://example.com")
        )
        XCTAssertEqual(normal, "Understanding_Artificial_Intelligence.pdf")

        let invalidChars = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: "Report: Q4 / 2026 * <Draft>?",
            sourceURL: nil
        )
        XCTAssertFalse(invalidChars.contains("/"))
        XCTAssertFalse(invalidChars.contains(":"))
        XCTAssertFalse(invalidChars.contains("<"))
        XCTAssertTrue(invalidChars.hasSuffix(".pdf"))

        let emptyWithURL = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: "   ",
            sourceURL: URL(string: "https://developer.apple.com/docs")
        )
        XCTAssertEqual(emptyWithURL, "developer.apple.com.pdf")

        let emptyNoURL = BrowserPDFFilenameBuilder.makeFilename(fromTitle: "", sourceURL: nil)
        XCTAssertEqual(emptyNoURL, "Webpage.pdf")

        let longTitle = String(repeating: "a", count: 150)
        let truncated = BrowserPDFFilenameBuilder.makeFilename(fromTitle: longTitle, sourceURL: nil)
        XCTAssertLessThanOrEqual(truncated.count, BrowserPDFFilenameBuilder.maxBaseLength + 4)

        let existing: Set<String> = ["article.pdf", "article_2.pdf"]
        let deduped = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: "Article",
            sourceURL: nil,
            existingFilenames: existing
        )
        XCTAssertEqual(deduped, "Article_3.pdf")
    }

    func testPDFStorageSaveRenameAndDelete() throws {
        let storage = BrowserPDFStorage(directoryURL: tempDir)
        let sampleData = Data("%PDF-1.4\n%Sample".utf8)
        let sourceURL = URL(string: "https://example.com/article")

        let first = try storage.savePDF(
            data: sampleData,
            desiredFilename: "My_Article.pdf",
            sourceURL: sourceURL,
            pageTitle: "My Article",
            exportMode: .originalWebpage
        )
        XCTAssertEqual(first.filename, "My_Article.pdf")
        XCTAssertEqual(first.fileSizeBytes, Int64(sampleData.count))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.fileURL(for: first).path))

        let duplicate = try storage.savePDF(
            data: sampleData,
            desiredFilename: "My_Article.pdf",
            sourceURL: sourceURL,
            pageTitle: "My Article",
            exportMode: .readerMode
        )
        XCTAssertEqual(duplicate.filename, "My_Article_2.pdf")
        XCTAssertEqual(storage.loadRecords().count, 2)

        let renamed = try storage.renameRecord(id: first.id, to: "Renamed Report")
        XCTAssertEqual(renamed?.filename, "Renamed_Report.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Renamed_Report.pdf").path))

        storage.deleteRecord(id: first.id)
        XCTAssertEqual(storage.loadRecords().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Renamed_Report.pdf").path))
    }

    func testPDFStorageDoesNotReportSuccessOrLeavePDFWhenIndexPersistenceFails() throws {
        let indexURL = tempDir.appendingPathComponent("pdf_index.json")
        let fileManager = FailingPDFIndexFileManager(indexURL: indexURL)
        let storage = BrowserPDFStorage(directoryURL: tempDir, fileManager: fileManager)

        XCTAssertThrowsError(try storage.savePDF(
            data: Data("%PDF-1.4\n%Sample".utf8),
            desiredFilename: "Unindexed.pdf",
            sourceURL: nil,
            pageTitle: "Unindexed",
            exportMode: .originalWebpage
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Unindexed.pdf").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexURL.path))
    }

    private final class FailingPDFIndexFileManager: FileManager {
        private let indexURL: URL

        init(indexURL: URL) {
            self.indexURL = indexURL.standardizedFileURL
            super.init()
        }

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            if dstURL.standardizedFileURL == indexURL {
                throw CocoaError(.fileWriteUnknown)
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    func testEphemeralPDFStorageDoesNotCreatePersistentLibraryRecord() throws {
        let cacheDir = tempDir.appendingPathComponent("cache", isDirectory: true)
        let storage = BrowserPDFStorage(directoryURL: tempDir, cacheDirectoryURL: cacheDir)
        let data = Data("private export".utf8)

        let saved = try storage.saveEphemeralPDF(
            data: data,
            desiredFilename: "Private.pdf",
            sourceURL: URL(string: "https://example.com"),
            pageTitle: "Private",
            exportMode: .originalWebpage
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), data)
        XCTAssertTrue(storage.loadRecords().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("pdf_index.json").path))
    }

    func testPreparationScriptReflectsConfiguration() {
        var config = BrowserPDFConfiguration()
        config.margins = .wide
        config.includeImages = false
        config.includeBackgroundGraphics = false
        config.includeHyperlinks = false
        config.includeTitleAndURLHeader = true
        config.includeCaptureDate = true

        let script = BrowserPDFPreparationService.preparationScript(
            configuration: config,
            pageTitle: "Test's Page",
            sourceURL: URL(string: "https://example.com")
        )
        XCTAssertTrue(script.contains("margin: 54pt"))
        XCTAssertTrue(script.contains("display: none !important"))
        XCTAssertTrue(script.contains("background-image: none !important"))
        XCTAssertTrue(script.contains("text-decoration: none !important"))
        XCTAssertTrue(script.contains("Captured:"))
        XCTAssertTrue(BrowserPDFPreparationService.cleanupScript.contains("__lid_pdf_export_style__"))
    }

    @MainActor
    func testExportManagerSessionAndValidationErrors() async {
        let storage = BrowserPDFStorage(directoryURL: tempDir)
        let manager = BrowserPDFExportManager(storage: storage)

        manager.prepareSession(
            title: "Swift Concurrency Guide",
            url: URL(string: "https://swift.org/guide"),
            preferReaderMode: true
        )
        XCTAssertEqual(manager.desiredFilename, "Swift_Concurrency_Guide.pdf")
        XCTAssertEqual(manager.configuration.exportMode, .readerMode)

        #if canImport(WebKit)
        await manager.exportPDF(
            webView: nil,
            pageTitle: "Swift Concurrency Guide",
            sourceURL: URL(string: "https://swift.org/guide"),
            readerArticle: nil
        )
        XCTAssertEqual(manager.state, .failed(BrowserPDFGenerationError.readerContentUnavailable.localizedDescription))

        manager.configuration.exportMode = .originalWebpage
        await manager.exportPDF(
            webView: nil,
            pageTitle: "Swift Concurrency Guide",
            sourceURL: URL(string: "https://swift.org/guide"),
            readerArticle: nil
        )
        XCTAssertEqual(manager.state, .failed(BrowserPDFGenerationError.unavailableWebView.localizedDescription))
        #endif
    }
}
