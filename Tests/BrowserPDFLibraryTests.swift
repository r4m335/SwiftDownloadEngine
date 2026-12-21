#if canImport(PDFKit)
import XCTest
import PDFKit
@testable import DownloadEngineKit

final class BrowserPDFLibraryTests: XCTestCase {
    private var directoryURL: URL!

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserPDFLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directoryURL {
            try? FileManager.default.removeItem(at: directoryURL)
        }
    }

    func testLibraryReferencesExistingPDFAndRemovesOnlyItsMetadata() throws {
        let fileURL = directoryURL.appendingPathComponent("original.pdf")
        let pdfData = Self.onePagePDF()
        try pdfData.write(to: fileURL)
        let store = BrowserPDFLibraryStore(directoryURL: directoryURL)

        let entry = try store.addReference(to: fileURL, source: .downloaded)
        XCTAssertEqual(entry.pageCount, 1)
        XCTAssertEqual(try Data(contentsOf: fileURL), pdfData)

        let folder = try store.createFolder(named: "Research")
        try store.move(entryID: entry.id, to: folder.id)
        try store.setFavorite(entryID: entry.id, isFavorite: true)
        try store.updateReadingPosition(entryID: entry.id, page: 1, zoomScale: 1.25)
        try store.rename(entryID: entry.id, to: "Notes")

        let saved = try XCTUnwrap(store.loadEntries().first)
        XCTAssertEqual(saved.title, "Notes")
        XCTAssertEqual(saved.folderID, folder.id)
        XCTAssertTrue(saved.isFavorite)
        XCTAssertEqual(saved.lastPage, 1)
        XCTAssertEqual(saved.lastZoomScale, 1.25)
        XCTAssertEqual(store.entries(in: .favorites).map(\.id), [entry.id])
        XCTAssertEqual(try Data(contentsOf: fileURL), pdfData)

        try store.removeFromLibrary(entryID: entry.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(store.loadEntries().isEmpty)
    }

    func testLibraryRejectsPDFHeaderWithoutValidPDFStructure() throws {
        let fileURL = directoryURL.appendingPathComponent("invalid.pdf")
        try Data("%PDF-1.7\nnot a document".utf8).write(to: fileURL)
        let store = BrowserPDFLibraryStore(directoryURL: directoryURL)

        XCTAssertThrowsError(try store.addReference(to: fileURL, source: .imported))
        XCTAssertTrue(store.loadEntries().isEmpty)
    }

    func testPageOperationsPreserveAtLeastOnePageAndRequireValidOrder() throws {
        let document = try BrowserPDFDocumentOperations.open(writePDF(named: "operations.pdf"))
        XCTAssertThrowsError(try BrowserPDFDocumentOperations.deletePages(in: document, at: IndexSet(integer: 0))) {
            XCTAssertEqual($0 as? BrowserPDFOperationError, .cannotRemoveLastPage)
        }
        XCTAssertThrowsError(try BrowserPDFDocumentOperations.reorderPages(in: document, using: [1]))
        XCTAssertEqual(document.pageCount, 1)
    }

    func testExportCreatesSeparateCopyAndNeverOverwritesSourceByDefault() throws {
        let sourceURL = try writePDF(named: "source.pdf")
        let originalData = try Data(contentsOf: sourceURL)
        let document = try BrowserPDFDocumentOperations.open(sourceURL)
        try BrowserPDFDocumentOperations.rotatePage(in: document, at: 0, by: 90)

        XCTAssertThrowsError(try BrowserPDFDocumentOperations.export(document, to: sourceURL)) {
            XCTAssertEqual($0 as? BrowserPDFOperationError, .cannotOverwriteOriginal)
        }

        let copyURL = directoryURL.appendingPathComponent("source-edited.pdf")
        try BrowserPDFDocumentOperations.export(document, to: copyURL)
        XCTAssertEqual(try Data(contentsOf: sourceURL), originalData)
        XCTAssertEqual(PDFDocument(url: copyURL)?.pageCount, 1)
        XCTAssertThrowsError(try BrowserPDFDocumentOperations.export(document, to: copyURL)) {
            XCTAssertEqual($0 as? BrowserPDFOperationError, .destinationAlreadyExists)
        }
    }

    func testPasswordProtectedExportRequiresTheSuppliedPassword() throws {
        let document = try BrowserPDFDocumentOperations.open(writePDF(named: "plain.pdf"))
        let protectedURL = directoryURL.appendingPathComponent("protected.pdf")
        try BrowserPDFDocumentOperations.exportPasswordProtectedCopy(
            document,
            to: protectedURL,
            userPassword: "reader-password"
        )

        XCTAssertThrowsError(try BrowserPDFDocumentOperations.open(protectedURL))
        XCTAssertEqual(
            try BrowserPDFDocumentOperations.open(protectedURL, password: "reader-password").pageCount,
            1
        )
    }

    private func writePDF(named name: String) throws -> URL {
        let url = directoryURL.appendingPathComponent(name)
        try Self.onePagePDF().write(to: url)
        return url
    }

    private static func onePagePDF() -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> /Contents 4 0 R >>",
            "<< /Length 0 >>\nstream\n\nendstream"
        ]
        var data = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let crossReferenceOffset = data.count
        data.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets {
            data.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        data.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(crossReferenceOffset)\n%%EOF\n".utf8))
        return data
    }

    func testPDFBrowserTabStateAndShareExtensionHandoff() throws {
        let pdfURL = try writePDF(named: "EdgeStyle.pdf")
        let tab = BrowserTabState(
            pdfDocumentURL: pdfURL,
            pdfTitle: "Edge Style Guide",
            pdfCurrentPage: 3,
            pdfZoomScale: 1.5
        )
        XCTAssertTrue(tab.isPDFTab)
        XCTAssertEqual(tab.displayName, "Edge Style Guide")
        XCTAssertEqual(tab.pdfCurrentPage, 3)
        XCTAssertEqual(tab.pdfZoomScale, 1.5)

        let encoded = try JSONEncoder().encode(tab)
        let decoded = try JSONDecoder().decode(BrowserTabState.self, from: encoded)
        XCTAssertTrue(decoded.isPDFTab)
        XCTAssertEqual(decoded.pdfDocumentURL, pdfURL)
        XCTAssertEqual(decoded.pdfCurrentPage, 3)

        let handoffURL = try XCTUnwrap(ShareExtensionHandoff.makePDFHandoffURL(for: pdfURL, title: "Edge Style Guide"))
        let parsed = ShareExtensionHandoff.parseIncomingURL(handoffURL)
        XCTAssertEqual(parsed, .pdfFile(pdfURL, title: "Edge Style Guide"))

        let directParsed = ShareExtensionHandoff.parseIncomingURL(pdfURL)
        XCTAssertEqual(directParsed, .pdfFile(pdfURL, title: "EdgeStyle.pdf"))
    }
}
#endif
