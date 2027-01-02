import Foundation
#if canImport(PDFium)
import PDFium
#endif

public struct PDFFindReplaceOptions: Sendable, Equatable {
    public var caseSensitive: Bool
    public var wholeWord: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
    }
}

public struct PDFFindReplaceResult: Sendable, Equatable {
    public let updatedData: Data
    public let replacedCount: Int
    public let skippedCount: Int
    public let affectedPages: [Int]
}

/// PDFium text inspection, editing, insertion, deletion, formatting, and find-and-replace.
public enum PDFiumTextEditor {
    public static let supportedStandardFonts: [String] = [
        "Helvetica",
        "Helvetica-Bold",
        "Helvetica-Oblique",
        "Times-Roman",
        "Times-Bold",
        "Times-Italic",
        "Courier",
        "Courier-Bold"
    ]

    /// Lists all text objects on a page with bounds, font metadata, and editability status.
    public static func textObjects(
        in data: Data,
        pageIndex: Int,
        password: String? = nil
    ) throws -> [PDFTextObjectInfo] {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }
                guard let textPage = FPDFText_LoadPage(page) else { return [] }
                defer { FPDFText_ClosePage(textPage) }

                let count = Int(FPDFPage_CountObjects(page))
                var results: [PDFTextObjectInfo] = []
                for idx in 0..<count {
                    guard let obj = FPDFPage_GetObject(page, Int32(idx)),
                          FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_TEXT else {
                        continue
                    }
                    let text = PDFiumPage.extractText(from: obj, textPage: textPage)
                    let rect = PDFiumPage.bounds(of: obj)
                    let size = PDFiumPage.fontSize(of: obj)
                    let font = PDFiumPage.fontName(of: obj)
                    results.append(PDFTextObjectInfo(
                        id: idx,
                        pageIndex: pageIndex,
                        text: text,
                        bounds: rect,
                        fontSize: size,
                        fontName: font,
                        isEditable: !text.isEmpty
                    ))
                }
                return results
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Replaces the text content (and optional fill color) of an existing text object.
    public static func updateTextObject(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        newText: String,
        color: PDFRGBAColor? = nil,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                guard let obj = FPDFPage_GetObject(page, Int32(objectIndex)) else {
                    throw PDFiumError.objectNotFound(objectIndex)
                }
                guard FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_TEXT else {
                    throw PDFiumError.unsupportedObjectType("non-text")
                }

                let utf16 = Array(newText.utf16) + [0]
                let ok = utf16.withUnsafeBufferPointer { ptr in
                    FPDFText_SetText(obj, ptr.baseAddress)
                }
                guard ok != 0 else {
                    throw PDFiumError.textEditFailed("PDFium rejected the replacement text (glyphs may not be supported by the original font).")
                }

                if let color {
                    FPDFPageObj_SetFillColor(
                        obj,
                        UInt32(color.red),
                        UInt32(color.green),
                        UInt32(color.blue),
                        UInt32(color.alpha)
                    )
                }

                guard FPDFPage_GenerateContent(page) != 0 else {
                    throw PDFiumError.contentGenerationFailed
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Adds a new text object at the specified PDF user-space coordinates `(x, y)`.
    public static func addText(
        in data: Data,
        pageIndex: Int,
        text: String,
        x: Double,
        y: Double,
        fontName: String = "Helvetica",
        fontSize: Double = 14,
        color: PDFRGBAColor = .black,
        password: String? = nil
    ) throws -> Data {
        guard !text.isEmpty else {
            throw PDFiumError.textEditFailed("Text cannot be empty.")
        }
        return try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                let font = fontName.withCString { FPDFText_LoadStandardFont(doc, $0) }
                let clampedSize = Float(max(4, min(288, fontSize)))
                let textObj: FPDF_PAGEOBJECT?
                if let font {
                    textObj = FPDFPageObj_CreateTextObj(doc, font, clampedSize)
                } else {
                    textObj = "Helvetica".withCString { FPDFPageObj_NewTextObj(doc, $0, clampedSize) }
                }
                guard let textObj else {
                    throw PDFiumError.textEditFailed("Could not allocate text object.")
                }

                let utf16 = Array(text.utf16) + [0]
                let ok = utf16.withUnsafeBufferPointer { ptr in
                    FPDFText_SetText(textObj, ptr.baseAddress)
                }
                guard ok != 0 else {
                    FPDFPageObj_Destroy(textObj)
                    throw PDFiumError.textEditFailed("Failed to assign text content.")
                }

                FPDFPageObj_SetFillColor(
                    textObj,
                    UInt32(color.red),
                    UInt32(color.green),
                    UInt32(color.blue),
                    UInt32(color.alpha)
                )
                FPDFPageObj_Transform(textObj, 1, 0, 0, 1, x, y)
                FPDFPage_InsertObject(page, textObj)

                guard FPDFPage_GenerateContent(page) != 0 else {
                    throw PDFiumError.contentGenerationFailed
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Deletes a text object by index from the page.
    public static func deleteTextObject(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        password: String? = nil
    ) throws -> Data {
        try PDFiumObjectEditor.deleteObject(
            in: data,
            pageIndex: pageIndex,
            objectIndex: objectIndex,
            password: password
        )
    }

    /// Performs find-and-replace across all pages as a single atomic document update.
    /// Reports how many occurrences were replaced and how many were skipped.
    public static func findAndReplace(
        in data: Data,
        searchQuery: String,
        replacement: String,
        options: PDFFindReplaceOptions = PDFFindReplaceOptions(),
        password: String? = nil
    ) throws -> PDFFindReplaceResult {
        guard !searchQuery.isEmpty else {
            return PDFFindReplaceResult(updatedData: data, replacedCount: 0, skippedCount: 0, affectedPages: [])
        }
        return try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let pageCount = Int(FPDF_GetPageCount(doc))
                var totalReplaced = 0
                var totalSkipped = 0
                var affected: [Int] = []

                let regexOptions: NSRegularExpression.Options = options.caseSensitive ? [] : [.caseInsensitive]
                let escaped = NSRegularExpression.escapedPattern(for: searchQuery)
                let pattern = options.wholeWord ? "\\b\(escaped)\\b" : escaped
                let regex = try? NSRegularExpression(pattern: pattern, options: regexOptions)

                for pageIndex in 0..<pageCount {
                    guard let page = FPDF_LoadPage(doc, Int32(pageIndex)) else { continue }
                    defer { FPDF_ClosePage(page) }
                    guard let textPage = FPDFText_LoadPage(page) else { continue }
                    defer { FPDFText_ClosePage(textPage) }

                    let objCount = Int(FPDFPage_CountObjects(page))
                    var pageModified = false

                    for idx in 0..<objCount {
                        guard let obj = FPDFPage_GetObject(page, Int32(idx)),
                              FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_TEXT else {
                            continue
                        }
                        let original = PDFiumPage.extractText(from: obj, textPage: textPage)
                        guard !original.isEmpty else { continue }

                        let range = NSRange(original.startIndex..<original.endIndex, in: original)
                        guard let regex else { continue }
                        let matchCount = regex.numberOfMatches(in: original, range: range)
                        guard matchCount > 0 else { continue }

                        let updated = regex.stringByReplacingMatches(
                            in: original,
                            range: range,
                            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
                        )
                        let utf16 = Array(updated.utf16) + [0]
                        let ok = utf16.withUnsafeBufferPointer { ptr in
                            FPDFText_SetText(obj, ptr.baseAddress)
                        }
                        if ok != 0 {
                            totalReplaced += matchCount
                            pageModified = true
                        } else {
                            totalSkipped += matchCount
                        }
                    }

                    if pageModified {
                        guard FPDFPage_GenerateContent(page) != 0 else {
                            throw PDFiumError.contentGenerationFailed
                        }
                        affected.append(pageIndex)
                    }
                }

                let output = totalReplaced > 0 ? try PDFiumDocument.saveDocumentToData(doc) : data
                return PDFFindReplaceResult(
                    updatedData: output,
                    replacedCount: totalReplaced,
                    skippedCount: totalSkipped,
                    affectedPages: affected
                )
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }
}
