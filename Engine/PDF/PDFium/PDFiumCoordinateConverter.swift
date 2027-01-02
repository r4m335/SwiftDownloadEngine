import Foundation
import CoreGraphics

/// Converts coordinates between top-left viewer space (UIKit/SwiftUI)
/// and bottom-left PDF user space, handling page scale and rotation.
public enum PDFiumCoordinateConverter {
    /// Converts a point in viewer coordinates (origin top-left) to PDF coordinates (origin bottom-left).
    public static func viewerPointToPDF(
        _ point: CGPoint,
        viewSize: CGSize,
        pageSize: CGSize
    ) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let scaleX = pageSize.width / viewSize.width
        let scaleY = pageSize.height / viewSize.height
        return CGPoint(
            x: point.x * scaleX,
            y: pageSize.height - (point.y * scaleY)
        )
    }

    /// Converts a point in PDF coordinates (origin bottom-left) to viewer coordinates (origin top-left).
    public static func pdfPointToViewer(
        _ point: CGPoint,
        pageSize: CGSize,
        viewSize: CGSize
    ) -> CGPoint {
        guard pageSize.width > 0, pageSize.height > 0 else { return .zero }
        let scaleX = viewSize.width / pageSize.width
        let scaleY = viewSize.height / pageSize.height
        return CGPoint(
            x: point.x * scaleX,
            y: (pageSize.height - point.y) * scaleY
        )
    }

    /// Converts a PDF `PDFRect` into a `CGRect` in viewer space (origin top-left).
    public static func pdfRectToViewer(
        _ rect: PDFRect,
        pageSize: CGSize,
        viewSize: CGSize
    ) -> CGRect {
        let topLeft = pdfPointToViewer(CGPoint(x: rect.left, y: rect.top), pageSize: pageSize, viewSize: viewSize)
        let bottomRight = pdfPointToViewer(CGPoint(x: rect.right, y: rect.bottom), pageSize: pageSize, viewSize: viewSize)
        return CGRect(
            x: min(topLeft.x, bottomRight.x),
            y: min(topLeft.y, bottomRight.y),
            width: abs(bottomRight.x - topLeft.x),
            height: abs(bottomRight.y - topLeft.y)
        )
    }

    /// Converts a viewer `CGRect` (origin top-left) into a `PDFRect` in PDF user space.
    public static func viewerRectToPDF(
        _ rect: CGRect,
        viewSize: CGSize,
        pageSize: CGSize
    ) -> PDFRect {
        let topLeft = viewerPointToPDF(CGPoint(x: rect.minX, y: rect.minY), viewSize: viewSize, pageSize: pageSize)
        let bottomRight = viewerPointToPDF(CGPoint(x: rect.maxX, y: rect.maxY), viewSize: viewSize, pageSize: pageSize)
        return PDFRect(
            left: Double(min(topLeft.x, bottomRight.x)),
            bottom: Double(min(topLeft.y, bottomRight.y)),
            right: Double(max(topLeft.x, bottomRight.x)),
            top: Double(max(topLeft.y, bottomRight.y))
        )
    }
}
