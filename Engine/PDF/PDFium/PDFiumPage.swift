import Foundation
#if canImport(PDFium)
import PDFium
#endif

/// Page-level inspection and extraction helpers executing on `PDFiumEngine.shared`.
public enum PDFiumPage {
    #if canImport(PDFium)
    static func objectKind(for type: Int32) -> PDFPageObjectKind {
        switch type {
        case FPDF_PAGEOBJ_TEXT: return .text
        case FPDF_PAGEOBJ_PATH: return .path
        case FPDF_PAGEOBJ_IMAGE: return .image
        case FPDF_PAGEOBJ_SHADING: return .shading
        case FPDF_PAGEOBJ_FORM: return .form
        default: return .unknown
        }
    }

    static func bounds(of object: FPDF_PAGEOBJECT) -> PDFRect {
        var left: Float = 0
        var bottom: Float = 0
        var right: Float = 0
        var top: Float = 0
        FPDFPageObj_GetBounds(object, &left, &bottom, &right, &top)
        return PDFRect(
            left: Double(left),
            bottom: Double(bottom),
            right: Double(right),
            top: Double(top)
        )
    }

    static func extractText(from page: FPDF_PAGE) -> String {
        guard let textPage = FPDFText_LoadPage(page) else { return "" }
        defer { FPDFText_ClosePage(textPage) }

        let count = Int(FPDFText_CountChars(textPage))
        guard count > 0 else { return "" }

        var buffer = [UInt16](repeating: 0, count: count + 1)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            FPDFText_GetText(textPage, 0, Int32(count), ptr.baseAddress)
        }
        guard written > 1 else { return "" }
        return String(utf16CodeUnits: buffer, count: Int(written) - 1)
    }

    static func extractText(from object: FPDF_PAGEOBJECT, textPage: FPDF_TEXTPAGE) -> String {
        let byteLen = FPDFTextObj_GetText(object, textPage, nil, 0)
        guard byteLen > 2 else { return "" }
        let unitCount = Int(byteLen) / MemoryLayout<UInt16>.size
        var buffer = [UInt16](repeating: 0, count: unitCount)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            FPDFTextObj_GetText(object, textPage, ptr.baseAddress, byteLen)
        }
        guard written > 2 else { return "" }
        let chars = Int(written) / MemoryLayout<UInt16>.size
        return String(utf16CodeUnits: buffer, count: max(0, chars - 1))
    }

    static func fontSize(of object: FPDF_PAGEOBJECT) -> Double {
        var size: Float = 12
        FPDFTextObj_GetFontSize(object, &size)
        return Double(size)
    }

    static func fontName(of object: FPDF_PAGEOBJECT) -> String? {
        guard let font = FPDFTextObj_GetFont(object) else { return nil }
        let needed = FPDFFont_GetBaseFontName(font, nil, 0)
        guard needed > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(needed))
        let written = buf.withUnsafeMutableBufferPointer { ptr in
            FPDFFont_GetBaseFontName(font, ptr.baseAddress, needed)
        }
        guard written > 1 else { return nil }
        return String(cString: buf)
    }

    static func loadPage(in doc: FPDF_DOCUMENT, at index: Int) throws -> FPDF_PAGE {
        let count = Int(FPDF_GetPageCount(doc))
        guard index >= 0, index < count else {
            throw PDFiumError.invalidPageIndex(index)
        }
        guard let page = FPDF_LoadPage(doc, Int32(index)) else {
            throw PDFiumError.invalidPageIndex(index)
        }
        return page
    }
    #endif

    // MARK: - High-Level Public API

    /// Lists all page objects (with bounds, type, and short text preview) on the given page.
    public static func objects(
        in data: Data,
        pageIndex: Int,
        password: String? = nil
    ) throws -> [PDFPageObjectSummary] {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                let textPage = FPDFText_LoadPage(page)
                defer { if let textPage { FPDFText_ClosePage(textPage) } }

                let count = Int(FPDFPage_CountObjects(page))
                var items: [PDFPageObjectSummary] = []
                items.reserveCapacity(count)

                for idx in 0..<count {
                    guard let obj = FPDFPage_GetObject(page, Int32(idx)) else { continue }
                    let kind = objectKind(for: FPDFPageObj_GetType(obj))
                    let rect = bounds(of: obj)
                    let preview: String?
                    if kind == .text, let textPage {
                        let raw = extractText(from: obj, textPage: textPage)
                        preview = raw.isEmpty ? nil : String(raw.prefix(120))
                    } else {
                        preview = nil
                    }
                    items.append(PDFPageObjectSummary(
                        id: idx,
                        pageIndex: pageIndex,
                        kind: kind,
                        bounds: rect,
                        textPreview: preview
                    ))
                }
                return items
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Extracts all text from a single page using PDFium's text engine.
    public static func extractText(
        in data: Data,
        pageIndex: Int,
        password: String? = nil
    ) throws -> String {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }
                return extractText(from: page)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }
}
