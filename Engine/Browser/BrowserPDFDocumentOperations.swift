import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum BrowserPDFOperationError: Error, Equatable {
    case invalidDocument
    case invalidPageIndex
    case cannotRemoveLastPage
    case invalidPageOrder
    case cannotOverwriteOriginal
    case destinationAlreadyExists
    case writeFailed
}

#if canImport(PDFKit)
/// PDFKit-based transformations operate on in-memory documents; callers export to a new URL by default.
public enum BrowserPDFDocumentOperations {
    public static func open(_ url: URL, password: String? = nil) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else {
            throw BrowserPDFOperationError.invalidDocument
        }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else {
                throw BrowserPDFOperationError.invalidDocument
            }
        }
        guard document.pageCount > 0 else { throw BrowserPDFOperationError.invalidDocument }
        return document
    }

    public static func rotatePage(in document: PDFDocument, at index: Int, by degrees: Int) throws {
        guard let page = document.page(at: index), (0..<document.pageCount).contains(index) else {
            throw BrowserPDFOperationError.invalidPageIndex
        }
        let normalized = ((degrees % 360) + 360) % 360
        guard normalized % 90 == 0 else { throw BrowserPDFOperationError.invalidPageIndex }
        page.rotation = (page.rotation + normalized) % 360
    }

    public static func deletePages(in document: PDFDocument, at indexes: IndexSet) throws {
        guard indexes.allSatisfy({ (0..<document.pageCount).contains($0) }) else {
            throw BrowserPDFOperationError.invalidPageIndex
        }
        guard indexes.count < document.pageCount else {
            throw BrowserPDFOperationError.cannotRemoveLastPage
        }
        for index in indexes.reversed() {
            document.removePage(at: index)
        }
    }

    public static func reorderPages(in document: PDFDocument, using pageOrder: [Int]) throws {
        guard pageOrder.count == document.pageCount,
              Set(pageOrder).count == document.pageCount,
              Set(pageOrder) == Set(0..<document.pageCount) else {
            throw BrowserPDFOperationError.invalidPageOrder
        }
        let pages = pageOrder.compactMap { document.page(at: $0)?.copy() as? PDFPage }
        guard pages.count == document.pageCount else { throw BrowserPDFOperationError.invalidDocument }
        while document.pageCount > 0 { document.removePage(at: document.pageCount - 1) }
        for (index, page) in pages.enumerated() {
            document.insert(page, at: index)
        }
    }

    public static func movePage(in document: PDFDocument, from sourceIndex: Int, to destinationIndex: Int) throws {
        guard (0..<document.pageCount).contains(sourceIndex),
              (0..<document.pageCount).contains(destinationIndex) else {
            throw BrowserPDFOperationError.invalidPageIndex
        }
        var order = Array(0..<document.pageCount)
        let page = order.remove(at: sourceIndex)
        order.insert(page, at: destinationIndex)
        try reorderPages(in: document, using: order)
    }

    public static func extractPages(from document: PDFDocument, at indexes: IndexSet) throws -> PDFDocument {
        guard !indexes.isEmpty, indexes.allSatisfy({ (0..<document.pageCount).contains($0) }) else {
            throw BrowserPDFOperationError.invalidPageIndex
        }
        let result = PDFDocument()
        for (destinationIndex, sourceIndex) in indexes.sorted().enumerated() {
            guard let page = document.page(at: sourceIndex)?.copy() as? PDFPage else {
                throw BrowserPDFOperationError.invalidDocument
            }
            result.insert(page, at: destinationIndex)
        }
        return result
    }

    public static func merge(_ documents: [PDFDocument]) throws -> PDFDocument {
        guard !documents.isEmpty, documents.allSatisfy({ $0.pageCount > 0 }) else {
            throw BrowserPDFOperationError.invalidDocument
        }
        let merged = PDFDocument()
        for document in documents {
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.copy() as? PDFPage else {
                    throw BrowserPDFOperationError.invalidDocument
                }
                merged.insert(page, at: merged.pageCount)
            }
        }
        return merged
    }

    /// Converts one or more image files into a single multi-page PDF document.
    /// Skips unreadable files and throws `invalidDocument` if no valid images remain.
    public static func createPDFFromImages(_ imageURLs: [URL]) throws -> PDFDocument {
        guard !imageURLs.isEmpty else {
            throw BrowserPDFOperationError.invalidDocument
        }
        let result = PDFDocument()
        for url in imageURLs {
            let needsStop = url.startAccessingSecurityScopedResource()
            defer { if needsStop { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            #if canImport(UIKit)
            guard let image = UIImage(data: data), let page = PDFPage(image: image) else { continue }
            result.insert(page, at: result.pageCount)
            #elseif canImport(AppKit)
            guard let image = NSImage(data: data), let page = PDFPage(image: image) else { continue }
            result.insert(page, at: result.pageCount)
            #endif
        }
        guard result.pageCount > 0 else {
            throw BrowserPDFOperationError.invalidDocument
        }
        return result
    }

    public static func addAnnotation(
        to page: PDFPage,
        type: PDFAnnotationSubtype,
        bounds: CGRect,
        text: String? = nil
    ) {
        let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        annotation.contents = text
        page.addAnnotation(annotation)
    }

    public static func addInkAnnotation(
        to page: PDFPage,
        points: [CGPoint],
        lineWidth: CGFloat = 2
    ) {
        guard points.count > 1 else { return }
        let annotation = PDFAnnotation(
            bounds: page.bounds(for: .mediaBox),
            forType: .ink,
            withProperties: nil
        )
        let border = PDFBorder()
        border.lineWidth = max(0.5, lineWidth)
        annotation.border = border
        #if canImport(UIKit)
        annotation.color = .systemBlue
        let path = UIBezierPath()
        path.move(to: points[0])
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        annotation.add(path)
        #elseif canImport(AppKit)
        annotation.color = .systemBlue
        let path = NSBezierPath()
        path.move(to: points[0])
        for point in points.dropFirst() {
            path.line(to: point)
        }
        annotation.add(path)
        #endif
        page.addAnnotation(annotation)
    }

    /// Writes a new PDF atomically and refuses to replace the source unless explicitly authorized.
    public static func export(
        _ document: PDFDocument,
        to destinationURL: URL,
        overwriting: Bool = false
    ) throws {
        guard document.pageCount > 0,
              let data = document.dataRepresentation() else {
            throw BrowserPDFOperationError.invalidDocument
        }
        if let sourceURL = document.documentURL,
           sourceURL.standardizedFileURL == destinationURL.standardizedFileURL,
           !overwriting {
            throw BrowserPDFOperationError.cannotOverwriteOriginal
        }
        if FileManager.default.fileExists(atPath: destinationURL.path), !overwriting {
            throw BrowserPDFOperationError.destinationAlreadyExists
        }
        do {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw BrowserPDFOperationError.writeFailed
        }
    }

    public static func exportCompressedCopy(
        _ document: PDFDocument,
        to destinationURL: URL,
        overwriting: Bool = false
    ) throws {
        try ensureSafeDestination(document, destinationURL: destinationURL, overwriting: overwriting)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var options: [PDFDocumentWriteOption: Any] = [:]
        if #available(iOS 16.4, macOS 13.4, *) {
            options[.optimizeImagesForScreenOption] = true
            options[.saveImagesAsJPEGOption] = true
        }
        guard document.write(to: destinationURL, withOptions: options) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw BrowserPDFOperationError.writeFailed
        }
    }

    public static func exportPasswordProtectedCopy(
        _ document: PDFDocument,
        to destinationURL: URL,
        userPassword: String,
        ownerPassword: String? = nil,
        overwriting: Bool = false
    ) throws {
        guard !userPassword.isEmpty else { throw BrowserPDFOperationError.invalidDocument }
        try ensureSafeDestination(document, destinationURL: destinationURL, overwriting: overwriting)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let effectiveOwner = (ownerPassword?.isEmpty == false) ? ownerPassword! : userPassword
        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: userPassword,
            .ownerPasswordOption: effectiveOwner
        ]
        guard document.write(to: destinationURL, withOptions: options) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw BrowserPDFOperationError.writeFailed
        }
    }

    private static func ensureSafeDestination(
        _ document: PDFDocument,
        destinationURL: URL,
        overwriting: Bool
    ) throws {
        if document.documentURL?.standardizedFileURL == destinationURL.standardizedFileURL {
            throw BrowserPDFOperationError.cannotOverwriteOriginal
        }
        if FileManager.default.fileExists(atPath: destinationURL.path), !overwriting {
            throw BrowserPDFOperationError.destinationAlreadyExists
        }
    }
}
#endif
