import Foundation
import CoreGraphics

public enum BrowserPDFPageSize: String, CaseIterable, Codable, Identifiable, Sendable {
    case a4 = "A4"
    case a3 = "A3"
    case letter = "Letter"
    case legal = "Legal"

    public var id: String { rawValue }

    /// Portrait page dimensions in points (72 points = 1 inch).
    public var portraitSizePoints: CGSize {
        switch self {
        case .a4: return CGSize(width: 595.2, height: 841.8)
        case .a3: return CGSize(width: 841.8, height: 1190.5)
        case .letter: return CGSize(width: 612.0, height: 792.0)
        case .legal: return CGSize(width: 612.0, height: 1008.0)
        }
    }
}

public enum BrowserPDFOrientation: String, CaseIterable, Codable, Identifiable, Sendable {
    case portrait = "Portrait"
    case landscape = "Landscape"
    case automatic = "Automatic"

    public var id: String { rawValue }
}

public enum BrowserPDFMarginPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "None"
    case narrow = "Narrow"
    case normal = "Normal"
    case wide = "Wide"

    public var id: String { rawValue }

    /// Uniform margin in points.
    public var points: CGFloat {
        switch self {
        case .none: return 0
        case .narrow: return 18
        case .normal: return 36
        case .wide: return 54
        }
    }
}

public enum BrowserPDFExportMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case originalWebpage = "Original Webpage PDF"
    case readerMode = "Reader Mode PDF"

    public var id: String { rawValue }
}

public struct BrowserPDFConfiguration: Codable, Equatable, Sendable {
    public var pageSize: BrowserPDFPageSize
    public var orientation: BrowserPDFOrientation
    public var margins: BrowserPDFMarginPreset
    public var includeBackgroundGraphics: Bool
    public var includeImages: Bool
    public var includeHyperlinks: Bool
    public var includeTitleAndURLHeader: Bool
    public var includeCaptureDate: Bool
    public var exportMode: BrowserPDFExportMode

    public init(
        pageSize: BrowserPDFPageSize = .a4,
        orientation: BrowserPDFOrientation = .portrait,
        margins: BrowserPDFMarginPreset = .normal,
        includeBackgroundGraphics: Bool = true,
        includeImages: Bool = true,
        includeHyperlinks: Bool = true,
        includeTitleAndURLHeader: Bool = false,
        includeCaptureDate: Bool = false,
        exportMode: BrowserPDFExportMode = .originalWebpage
    ) {
        self.pageSize = pageSize
        self.orientation = orientation
        self.margins = margins
        self.includeBackgroundGraphics = includeBackgroundGraphics
        self.includeImages = includeImages
        self.includeHyperlinks = includeHyperlinks
        self.includeTitleAndURLHeader = includeTitleAndURLHeader
        self.includeCaptureDate = includeCaptureDate
        self.exportMode = exportMode
    }

    public func resolvedPageSize(contentWidth: CGFloat? = nil, contentHeight: CGFloat? = nil) -> CGSize {
        let base = pageSize.portraitSizePoints
        switch orientation {
        case .portrait:
            return base
        case .landscape:
            return CGSize(width: base.height, height: base.width)
        case .automatic:
            if let w = contentWidth, let h = contentHeight, w > h * 1.15 {
                return CGSize(width: base.height, height: base.width)
            }
            return base
        }
    }

    public func resolvedRect(contentWidth: CGFloat? = nil, contentHeight: CGFloat? = nil) -> CGRect {
        let size = resolvedPageSize(contentWidth: contentWidth, contentHeight: contentHeight)
        return CGRect(origin: .zero, size: size)
    }
}

public enum BrowserPDFFilenameBuilder {
    public static let maxBaseLength = 80

    /// Generates a safe `.pdf` filename from a webpage title, falling back cleanly when empty.
    public static func makeFilename(
        fromTitle title: String?,
        sourceURL: URL? = nil,
        existingFilenames: Set<String> = []
    ) -> String {
        let rawTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackHost = sourceURL?.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidate = rawTitle.isEmpty ? (fallbackHost.isEmpty ? "Webpage" : fallbackHost) : rawTitle

        let invalidCharacters = CharacterSet(charactersIn: "/\\:?%*|\"<>")
            .union(.newlines)
            .union(.controlCharacters)

        let cleanedPieces = candidate
            .components(separatedBy: invalidCharacters)
            .joined(separator: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        var base = cleanedPieces.joined(separator: "_")
        if base.isEmpty {
            base = "Webpage"
        }
        if base.lowercased().hasSuffix(".pdf") {
            base = String(base.dropLast(4))
        }
        if base.count > maxBaseLength {
            base = String(base.prefix(maxBaseLength))
        }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if base.isEmpty {
            base = "Webpage"
        }

        let initial = "\(base).pdf"
        if !existingFilenames.contains(initial.lowercased()) && !existingFilenames.contains(initial) {
            return initial
        }

        var counter = 2
        while counter < 10_000 {
            let suffixed = "\(base)_\(counter).pdf"
            if !existingFilenames.contains(suffixed.lowercased()) && !existingFilenames.contains(suffixed) {
                return suffixed
            }
            counter += 1
        }
        return "\(base)_\(UUID().uuidString.prefix(6)).pdf"
    }
}
