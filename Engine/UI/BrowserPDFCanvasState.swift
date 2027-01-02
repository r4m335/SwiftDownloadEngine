#if canImport(SwiftUI)
import Foundation
import SwiftUI
import CoreGraphics

/// Direct-manipulation editing mode active on the full-screen PDF viewer canvas.
public enum PDFCanvasMode: String, Equatable, Sendable, CaseIterable {
    case reading
    case pan
    case highlight
    case underline
    case strikeout
    case draw
    case erase
    case addText
    case editText
    case insertShapeRect
    case insertShapeLine
    case placeSignature
    case placeImage

    public var isEditing: Bool {
        self != .reading
    }

    public var isMarkupSelection: Bool {
        self == .highlight || self == .underline || self == .strikeout
    }

    public var isAnnotationMode: Bool {
        switch self {
        case .highlight, .underline, .strikeout, .draw, .erase:
            return true
        default:
            return false
        }
    }

    public var displayTitle: String {
        switch self {
        case .reading: return "Reading"
        case .pan: return "Pan"
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .strikeout: return "Strikeout"
        case .draw: return "Draw"
        case .erase: return "Erase"
        case .addText: return "Add Text"
        case .editText: return "Edit PDF"
        case .insertShapeRect: return "Rectangle"
        case .insertShapeLine: return "Line"
        case .placeSignature: return "Place Signature"
        case .placeImage: return "Place Image"
        }
    }
}

/// Interactive styling parameters shared across floating Liquid Glass toolbars and the canvas.
@MainActor
public final class PDFCanvasEditorState: ObservableObject {
    @Published public var mode: PDFCanvasMode = .reading
    @Published public var strokeColor: Color = .blue
    @Published public var strokeWidth: Double = 3.0
    @Published public var strokeOpacity: Double = 1.0
    @Published public var highlightColor: Color = .yellow
    @Published public var textColor: Color = .black
    @Published public var textFontName: String = "Helvetica"
    @Published public var textFontSize: Double = 16.0
    @Published public var statusBanner: String?
    @Published public var errorBanner: String?

    /// Pending signature strokes (normalized 0...1) waiting to be tapped onto any page.
    @Published public var pendingSignatureStrokes: [[CGPoint]]?
    /// Pending imported image data (PNG/JPEG) waiting to be tapped onto any page.
    @Published public var pendingImageData: Data?

    /// Active inline PDFium text edit target (resolved directly from tapping a page).
    @Published public var activeTextEdit: InlineTextEditRequest?
    /// Active inline Add Text box target (resolved directly from tapping a page).
    @Published public var activeNewTextPlacement: NewTextPlacementRequest?

    public struct InlineTextEditRequest: Identifiable, Equatable {
        public let id: UUID = UUID()
        public let pageIndex: Int
        public let objectIndex: Int
        public var text: String
        public let fontName: String?
        public let fontSize: Double
    }

    public struct NewTextPlacementRequest: Identifiable, Equatable {
        public let id: UUID = UUID()
        public let pageIndex: Int
        public let pdfPoint: CGPoint
        public var text: String = ""
    }

    public init() {}

    public func showStatus(_ message: String) {
        errorBanner = nil
        statusBanner = message
    }

    public func showError(_ message: String) {
        statusBanner = nil
        errorBanner = message
    }

    public func clearBanners() {
        statusBanner = nil
        errorBanner = nil
    }
}
#endif
