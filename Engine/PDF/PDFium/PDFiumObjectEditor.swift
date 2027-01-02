import Foundation
#if canImport(PDFium)
import PDFium
#endif

public enum PDFShapeKind: String, CaseIterable, Sendable {
    case rectangle
    case line
}

public struct PDFShapeSpec: Sendable, Equatable {
    public var kind: PDFShapeKind
    public var rect: PDFRect
    public var strokeColor: PDFRGBAColor
    public var fillColor: PDFRGBAColor?
    public var strokeWidth: Double

    public init(
        kind: PDFShapeKind,
        rect: PDFRect,
        strokeColor: PDFRGBAColor = .blue,
        fillColor: PDFRGBAColor? = nil,
        strokeWidth: Double = 2.0
    ) {
        self.kind = kind
        self.rect = rect
        self.strokeColor = strokeColor
        self.fillColor = fillColor
        self.strokeWidth = strokeWidth
    }
}

public struct PDFWatermarkSpec: Sendable, Equatable {
    public var text: String
    public var fontSize: Double
    public var color: PDFRGBAColor
    public var rotationDegrees: Double

    public init(
        text: String,
        fontSize: Double = 42,
        color: PDFRGBAColor = PDFRGBAColor(red: 142, green: 142, blue: 147, alpha: 95),
        rotationDegrees: Double = 45
    ) {
        self.text = text
        self.fontSize = fontSize
        self.color = color
        self.rotationDegrees = rotationDegrees
    }
}

public struct PDFHeaderFooterSpec: Sendable, Equatable {
    public var headerText: String?
    public var footerText: String?
    public var includePageNumbers: Bool
    public var fontSize: Double
    public var color: PDFRGBAColor

    public init(
        headerText: String? = nil,
        footerText: String? = nil,
        includePageNumbers: Bool = false,
        fontSize: Double = 10,
        color: PDFRGBAColor = .gray
    ) {
        self.headerText = headerText
        self.footerText = footerText
        self.includePageNumbers = includePageNumbers
        self.fontSize = fontSize
        self.color = color
    }
}

/// PDFium graphics, object deletion, watermarks, headers/footers, and page numbering.
public enum PDFiumObjectEditor {
    /// Removes a supported object from a page and regenerates content.
    public static func deleteObject(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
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
                guard FPDFPage_RemoveObject(page, obj) != 0 else {
                    throw PDFiumError.unsupportedObjectType("locked or nested")
                }
                FPDFPageObj_Destroy(obj)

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

    /// Inserts a rectangle or line shape onto the specified page.
    public static func addShape(
        in data: Data,
        pageIndex: Int,
        spec: PDFShapeSpec,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                let pathObj: FPDF_PAGEOBJECT?
                switch spec.kind {
                case .rectangle:
                    pathObj = FPDFPageObj_CreateNewRect(
                        Float(spec.rect.left),
                        Float(spec.rect.bottom),
                        Float(max(1, spec.rect.width)),
                        Float(max(1, spec.rect.height))
                    )
                case .line:
                    pathObj = FPDFPageObj_CreateNewPath(Float(spec.rect.left), Float(spec.rect.bottom))
                    if let pathObj {
                        FPDFPath_LineTo(pathObj, Float(spec.rect.right), Float(spec.rect.top))
                    }
                }

                guard let pathObj else {
                    throw PDFiumError.shapeEditFailed("Failed to allocate shape object.")
                }

                FPDFPageObj_SetStrokeColor(
                    pathObj,
                    UInt32(spec.strokeColor.red),
                    UInt32(spec.strokeColor.green),
                    UInt32(spec.strokeColor.blue),
                    UInt32(spec.strokeColor.alpha)
                )
                FPDFPageObj_SetStrokeWidth(pathObj, Float(max(0.5, spec.strokeWidth)))

                let hasFill = spec.kind == .rectangle && spec.fillColor != nil
                if let fill = spec.fillColor, hasFill {
                    FPDFPageObj_SetFillColor(
                        pathObj,
                        UInt32(fill.red),
                        UInt32(fill.green),
                        UInt32(fill.blue),
                        UInt32(fill.alpha)
                    )
                }

                FPDFPath_SetDrawMode(
                    pathObj,
                    hasFill ? FPDF_FILLMODE_WINDING : FPDF_FILLMODE_NONE,
                    1
                )
                FPDFPage_InsertObject(page, pathObj)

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

    /// Applies a diagonal text watermark across all pages in the document.
    public static func applyWatermark(
        in data: Data,
        spec: PDFWatermarkSpec,
        password: String? = nil
    ) throws -> Data {
        let trimmed = spec.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PDFiumError.textEditFailed("Watermark text cannot be empty.")
        }
        return try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let pageCount = Int(FPDF_GetPageCount(doc))
                let font = "Helvetica-Bold".withCString { FPDFText_LoadStandardFont(doc, $0) }
                let radians = spec.rotationDegrees * .pi / 180.0
                let cosR = cos(radians)
                let sinR = sin(radians)

                for index in 0..<pageCount {
                    guard let page = FPDF_LoadPage(doc, Int32(index)) else { continue }
                    defer { FPDF_ClosePage(page) }

                    let width = Double(FPDF_GetPageWidthF(page))
                    let height = Double(FPDF_GetPageHeightF(page))

                    let textObj: FPDF_PAGEOBJECT?
                    if let font {
                        textObj = FPDFPageObj_CreateTextObj(doc, font, Float(spec.fontSize))
                    } else {
                        textObj = "Helvetica-Bold".withCString { FPDFPageObj_NewTextObj(doc, $0, Float(spec.fontSize)) }
                    }
                    guard let textObj else { continue }

                    let utf16 = Array(trimmed.utf16) + [0]
                    let ok = utf16.withUnsafeBufferPointer { FPDFText_SetText(textObj, $0.baseAddress) }
                    guard ok != 0 else {
                        FPDFPageObj_Destroy(textObj)
                        continue
                    }

                    FPDFPageObj_SetFillColor(
                        textObj,
                        UInt32(spec.color.red),
                        UInt32(spec.color.green),
                        UInt32(spec.color.blue),
                        UInt32(spec.color.alpha)
                    )

                    let centerX = width * 0.22
                    let centerY = height * 0.42
                    FPDFPageObj_Transform(textObj, cosR, sinR, -sinR, cosR, centerX, centerY)
                    FPDFPage_InsertObject(page, textObj)

                    guard FPDFPage_GenerateContent(page) != 0 else {
                        throw PDFiumError.contentGenerationFailed
                    }
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Adds headers, footers, and/or `"Page X of Y"` page numbers across all pages.
    public static func applyHeadersFooters(
        in data: Data,
        spec: PDFHeaderFooterSpec,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let pageCount = Int(FPDF_GetPageCount(doc))
                let font = "Helvetica".withCString { FPDFText_LoadStandardFont(doc, $0) }

                func insertStamp(_ text: String, x: Double, y: Double, into page: FPDF_PAGE) {
                    let obj: FPDF_PAGEOBJECT?
                    if let font {
                        obj = FPDFPageObj_CreateTextObj(doc, font, Float(spec.fontSize))
                    } else {
                        obj = "Helvetica".withCString { FPDFPageObj_NewTextObj(doc, $0, Float(spec.fontSize)) }
                    }
                    guard let obj else { return }
                    let utf16 = Array(text.utf16) + [0]
                    guard utf16.withUnsafeBufferPointer({ FPDFText_SetText(obj, $0.baseAddress) }) != 0 else {
                        FPDFPageObj_Destroy(obj)
                        return
                    }
                    FPDFPageObj_SetFillColor(
                        obj,
                        UInt32(spec.color.red),
                        UInt32(spec.color.green),
                        UInt32(spec.color.blue),
                        UInt32(spec.color.alpha)
                    )
                    FPDFPageObj_Transform(obj, 1, 0, 0, 1, x, y)
                    FPDFPage_InsertObject(page, obj)
                }

                for index in 0..<pageCount {
                    guard let page = FPDF_LoadPage(doc, Int32(index)) else { continue }
                    defer { FPDF_ClosePage(page) }

                    let width = Double(FPDF_GetPageWidthF(page))
                    let height = Double(FPDF_GetPageHeightF(page))
                    var modified = false

                    if let header = spec.headerText?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !header.isEmpty {
                        insertStamp(header, x: 36, y: height - 28, into: page)
                        modified = true
                    }
                    if let footer = spec.footerText?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !footer.isEmpty {
                        insertStamp(footer, x: 36, y: 18, into: page)
                        modified = true
                    }
                    if spec.includePageNumbers {
                        let label = "Page \(index + 1) of \(pageCount)"
                        insertStamp(label, x: max(36, width - 108), y: 18, into: page)
                        modified = true
                    }

                    if modified {
                        guard FPDFPage_GenerateContent(page) != 0 else {
                            throw PDFiumError.contentGenerationFailed
                        }
                    }
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }
}
