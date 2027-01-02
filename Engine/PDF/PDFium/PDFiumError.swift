import Foundation

/// Errors emitted by LID's PDFium editing engine and document coordinator.
public enum PDFiumError: Error, LocalizedError, Sendable, Equatable {
    case libraryUnavailable
    case documentLoadFailed(reason: String)
    case passwordRequired
    case permissionDenied(String)
    case invalidPageIndex(Int)
    case objectNotFound(Int)
    case unsupportedObjectType(String)
    case textEditFailed(String)
    case imageEditFailed(String)
    case shapeEditFailed(String)
    case contentGenerationFailed
    case saveFailed(String)
    case validationFailed(String)
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)
    case externalModificationDetected

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            return "The PDFium editing engine is not available in this build."
        case .documentLoadFailed(let reason):
            return "PDFium could not open this document: \(reason)"
        case .passwordRequired:
            return "This PDF is password-protected. Unlock it before editing."
        case .permissionDenied(let detail):
            return "Editing is restricted by document permissions: \(detail)"
        case .invalidPageIndex(let index):
            return "Page index \(index) is out of range."
        case .objectNotFound(let index):
            return "PDF object \(index) could not be found."
        case .unsupportedObjectType(let type):
            return "This \(type) object cannot be edited safely."
        case .textEditFailed(let reason):
            return "Could not edit text: \(reason)"
        case .imageEditFailed(let reason):
            return "Could not edit image: \(reason)"
        case .shapeEditFailed(let reason):
            return "Could not add or modify shape: \(reason)"
        case .contentGenerationFailed:
            return "PDFium failed to regenerate the modified page content."
        case .saveFailed(let reason):
            return "Failed to save edited PDF: \(reason)"
        case .validationFailed(let reason):
            return "The exported PDF failed validation: \(reason)"
        case .insufficientStorage(let required, let available):
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            return "Not enough storage space to save (need \(fmt.string(fromByteCount: required)), \(fmt.string(fromByteCount: available)) available)."
        case .externalModificationDetected:
            return "This PDF was modified outside the editor. Save a copy to avoid overwriting external changes."
        }
    }
}

/// Core PDFium editing engine metadata models shared between PDFium and UI layers.
public struct PDFRect: Codable, Sendable, Equatable {
    public var left: Double
    public var bottom: Double
    public var right: Double
    public var top: Double

    public init(left: Double, bottom: Double, right: Double, top: Double) {
        self.left = left
        self.bottom = bottom
        self.right = right
        self.top = top
    }

    public var width: Double { max(0, right - left) }
    public var height: Double { max(0, top - bottom) }
}

public struct PDFRGBAColor: Codable, Sendable, Equatable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let black = PDFRGBAColor(red: 0, green: 0, blue: 0, alpha: 255)
    public static let white = PDFRGBAColor(red: 255, green: 255, blue: 255, alpha: 255)
    public static let blue = PDFRGBAColor(red: 0, green: 122, blue: 255, alpha: 255)
    public static let red = PDFRGBAColor(red: 255, green: 59, blue: 48, alpha: 255)
    public static let gray = PDFRGBAColor(red: 142, green: 142, blue: 147, alpha: 255)
}

public enum PDFPageObjectKind: String, Codable, Sendable, Equatable {
    case text
    case path
    case image
    case shading
    case form
    case unknown
}

public struct PDFTextObjectInfo: Identifiable, Codable, Sendable, Equatable {
    public let id: Int
    public let pageIndex: Int
    public let text: String
    public let bounds: PDFRect
    public let fontSize: Double
    public let fontName: String?
    public let isEditable: Bool
    public let nonEditableReason: String?

    public init(
        id: Int,
        pageIndex: Int,
        text: String,
        bounds: PDFRect,
        fontSize: Double,
        fontName: String? = nil,
        isEditable: Bool = true,
        nonEditableReason: String? = nil
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.text = text
        self.bounds = bounds
        self.fontSize = fontSize
        self.fontName = fontName
        self.isEditable = isEditable
        self.nonEditableReason = nonEditableReason
    }
}

public struct PDFImageObjectInfo: Identifiable, Codable, Sendable, Equatable {
    public let id: Int
    public let pageIndex: Int
    public let bounds: PDFRect
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(
        id: Int,
        pageIndex: Int,
        bounds: PDFRect,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct PDFPageObjectSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: Int
    public let pageIndex: Int
    public let kind: PDFPageObjectKind
    public let bounds: PDFRect
    public let textPreview: String?

    public init(
        id: Int,
        pageIndex: Int,
        kind: PDFPageObjectKind,
        bounds: PDFRect,
        textPreview: String? = nil
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.kind = kind
        self.bounds = bounds
        self.textPreview = textPreview
    }
}
