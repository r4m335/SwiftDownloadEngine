import XCTest
import CoreGraphics
@testable import DownloadEngineKit

final class PDFiumEngineTests: XCTestCase {
    func testCoordinateConverterRoundTrip() {
        let viewSize = CGSize(width: 300, height: 600)
        let pageSize = CGSize(width: 612, height: 792)
        let original = CGPoint(x: 75, y: 150)

        let pdfPoint = PDFiumCoordinateConverter.viewerPointToPDF(original, viewSize: viewSize, pageSize: pageSize)
        let back = PDFiumCoordinateConverter.pdfPointToViewer(pdfPoint, pageSize: pageSize, viewSize: viewSize)

        XCTAssertEqual(back.x, original.x, accuracy: 0.01)
        XCTAssertEqual(back.y, original.y, accuracy: 0.01)

        // Top-left viewer origin maps to top-left PDF corner (0, pageHeight)
        let topLeft = PDFiumCoordinateConverter.viewerPointToPDF(.zero, viewSize: viewSize, pageSize: pageSize)
        XCTAssertEqual(topLeft.x, 0, accuracy: 0.01)
        XCTAssertEqual(topLeft.y, 792, accuracy: 0.01)
    }

    func testEditHistoryUndoRedoAndTrimming() {
        var history = PDFEditHistory(maxEntries: 2, maxTotalBytes: 1024 * 1024)
        let d0 = Data("v0".utf8)
        let d1 = Data("v1".utf8)
        let d2 = Data("v2".utf8)
        let d3 = Data("v3".utf8)

        history.recordBeforeEdit(label: "Edit 1", previousData: d0)
        history.recordBeforeEdit(label: "Edit 2", previousData: d1)
        history.recordBeforeEdit(label: "Edit 3", previousData: d2)

        // Trimmed to maxEntries = 2
        XCTAssertEqual(history.undoCount, 2)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)

        let undone = history.undo(currentData: d3)
        XCTAssertEqual(undone?.data, d2)
        XCTAssertTrue(history.canRedo)

        let redone = history.redo(currentData: d2)
        XCTAssertEqual(redone?.data, d3)
        XCTAssertFalse(history.canRedo)
    }

    func testSaveManagerRejectsInvalidData() {
        XCTAssertThrowsError(try PDFiumSaveManager.validatePDFData(Data("not a pdf".utf8)))
        XCTAssertThrowsError(try PDFiumSaveManager.validatePDFData(Data()))
    }

    #if canImport(PDFium)
    func testCreateBlankAddEditFindReplaceWatermarkAndSmokeTest() throws {
        // 1. Create a 2-page blank PDF
        let blank = try PDFiumDocument.createBlankPDF(pageCount: 2, width: 612, height: 792)
        XCTAssertEqual(try PDFiumDocument.pageCount(in: blank), 2)

        // 2. Add text on page 0
        let withText = try PDFiumTextEditor.addText(
            in: blank,
            pageIndex: 0,
            text: "Hello World",
            x: 72,
            y: 700,
            fontName: "Helvetica",
            fontSize: 16,
            color: .black
        )
        let extracted = try PDFiumPage.extractText(in: withText, pageIndex: 0)
        XCTAssertTrue(extracted.contains("Hello"))

        // 3. Run Phase 1 smoke test (init -> open -> read -> edit text obj -> generate -> save -> reopen)
        let smoke = try PDFiumSmokeTest.run(on: withText, replacementText: "SmokeVerified")
        XCTAssertEqual(smoke.pageCount, 2)
        XCTAssertEqual(smoke.modifiedObjectCount, 1)
        XCTAssertTrue(smoke.verifiedAfterReload)

        // 4. Find & replace (case-insensitive whole word)
        let replaced = try PDFiumTextEditor.findAndReplace(
            in: withText,
            searchQuery: "world",
            replacement: "PDFium",
            options: PDFFindReplaceOptions(caseSensitive: false, wholeWord: true)
        )
        XCTAssertEqual(replaced.replacedCount, 1)
        XCTAssertTrue(try PDFiumPage.extractText(in: replaced.updatedData, pageIndex: 0).contains("PDFium"))

        // 5. Add shape (rectangle & line)
        let withRect = try PDFiumObjectEditor.addShape(
            in: replaced.updatedData,
            pageIndex: 0,
            spec: PDFShapeSpec(
                kind: .rectangle,
                rect: PDFRect(left: 50, bottom: 500, right: 200, top: 600),
                strokeColor: .blue,
                fillColor: PDFRGBAColor(red: 0, green: 122, blue: 255, alpha: 40)
            )
        )
        let objects = try PDFiumPage.objects(in: withRect, pageIndex: 0)
        XCTAssertTrue(objects.contains { $0.kind == .path })

        // 6. Watermark & headers/footers/page numbers
        let watermarked = try PDFiumObjectEditor.applyWatermark(
            in: withRect,
            spec: PDFWatermarkSpec(text: "DRAFT")
        )
        let stamped = try PDFiumObjectEditor.applyHeadersFooters(
            in: watermarked,
            spec: PDFHeaderFooterSpec(headerText: "LID Header", footerText: "LID Footer", includePageNumbers: true)
        )
        let page2Text = try PDFiumPage.extractText(in: stamped, pageIndex: 1)
        XCTAssertTrue(page2Text.contains("Page 2 of 2"))
        XCTAssertTrue(page2Text.contains("DRAFT"))

        // 7. Safe validated save & reopen
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdfium-test-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let saved = try PDFiumSaveManager.saveValidated(data: stamped, to: tmpURL)
        XCTAssertEqual(saved.pageCount, 2)
        XCTAssertGreaterThan(saved.byteCount, 0)
    }

    @MainActor
    func testIsolatedEditSessionsDoNotLeakState() throws {
        let docA = try PDFiumDocument.createBlankPDF(pageCount: 1)
        let docB = try PDFiumDocument.createBlankPDF(pageCount: 1)
        let urlA = FileManager.default.temporaryDirectory.appendingPathComponent("a-\(UUID().uuidString).pdf")
        let urlB = FileManager.default.temporaryDirectory.appendingPathComponent("b-\(UUID().uuidString).pdf")

        let sessionA = PDFEditSession(originalURL: urlA, initialData: docA)
        let sessionB = PDFEditSession(originalURL: urlB, initialData: docB)

        let editedA = try PDFiumTextEditor.addText(in: docA, pageIndex: 0, text: "OnlyA", x: 50, y: 700)
        sessionA.applyEditedData(editedA, label: "Add Text A")

        XCTAssertTrue(sessionA.isDirty)
        XCTAssertTrue(sessionA.canUndo)
        XCTAssertFalse(sessionB.isDirty)
        XCTAssertFalse(sessionB.canUndo)

        sessionA.undo(currentPageIndex: 0)
        XCTAssertFalse(sessionA.canUndo)
        XCTAssertTrue(sessionA.canRedo)

        sessionA.discardRecoveryCopy()
        sessionB.discardRecoveryCopy()
    }
    #endif
}
