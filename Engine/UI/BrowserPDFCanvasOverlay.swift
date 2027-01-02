#if canImport(SwiftUI) && canImport(PDFKit) && canImport(UIKit)
import Foundation
import SwiftUI
import PDFKit
import UIKit

/// Transparent direct-manipulation overlay aligned directly over `PDFView`.
///
/// - In `.reading`, `.pan`, and markup selection modes (`.highlight`, `.underline`, `.strikeout`),
///   `point(inside:with:)` returns `false` so all native scrolling, zooming, and text selection pass through.
/// - In `.draw`, `.erase`, `.addText`, `.editText`, `.insertShapeRect`, `.insertShapeLine`,
///   `.placeSignature`, and `.placeImage`, single-finger gestures resolve the exact target `PDFPage`
///   and PDF user-space coordinates via `pdfView.page(for:nearest:)` and `pdfView.convert(_:to:)`.
public final class BrowserPDFInteractiveCanvasView: UIView {
    weak var pdfView: PDFView?
    var mode: PDFCanvasMode = .reading {
        didSet {
            if oldValue != mode {
                clearLivePreview()
            }
        }
    }
    var strokeColor: UIColor = .systemBlue
    var strokeWidth: CGFloat = 3.0
    var strokeOpacity: CGFloat = 1.0

    var onInkCommitted: ((PDFPage, [CGPoint], UIColor, CGFloat, CGFloat) -> Void)?
    var onAnnotationErased: ((PDFPage, PDFAnnotation) -> Void)?
    var onTapAddText: ((Int, CGPoint) -> Void)?
    var onTapEditText: ((Int, CGPoint) -> Void)?
    var onTapPlaceSignature: ((PDFPage, CGPoint) -> Void)?
    var onTapPlaceImage: ((Int, CGPoint) -> Void)?
    var onDrawShapeFinished: ((Int, PDFShapeKind, PDFRect) -> Void)?

    private let previewLayer = CAShapeLayer()
    private var activeStrokeScreenPoints: [CGPoint] = []
    private var shapeStartScreenPoint: CGPoint?
    private weak var activeTargetPage: PDFPage?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        previewLayer.fillColor = UIColor.clear.cgColor
        previewLayer.lineCap = .round
        previewLayer.lineJoin = .round
        layer.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        isOpaque = false
        layer.addSublayer(previewLayer)
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        switch mode {
        case .reading, .pan, .highlight, .underline, .strikeout:
            // Pass all touches straight through to PDFView for native scroll, zoom & selection.
            return false
        case .draw, .erase, .addText, .editText, .insertShapeRect, .insertShapeLine, .placeSignature, .placeImage:
            // Allow two-finger scroll/zoom gestures to pass through when active.
            if let touchCount = event?.allTouches?.count, touchCount > 1 {
                return false
            }
            return super.point(inside: point, with: event)
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, (event?.allTouches?.count ?? 1) == 1, let pdfView else {
            clearLivePreview()
            return
        }
        let viewPoint = touch.location(in: pdfView)
        guard let page = pdfView.page(for: viewPoint, nearest: true) else { return }

        switch mode {
        case .draw:
            activeTargetPage = page
            activeStrokeScreenPoints = [touch.location(in: self)]
            updateInkPreview()

        case .erase:
            eraseAnnotation(at: viewPoint, on: page, in: pdfView)

        case .insertShapeRect, .insertShapeLine:
            activeTargetPage = page
            shapeStartScreenPoint = touch.location(in: self)
            updateShapePreview(to: touch.location(in: self))

        case .addText:
            guard let doc = pdfView.document else { return }
            let pageIndex = doc.index(for: page)
            let pdfPoint = pdfView.convert(viewPoint, to: page)
            onTapAddText?(pageIndex, pdfPoint)

        case .editText:
            guard let doc = pdfView.document else { return }
            let pageIndex = doc.index(for: page)
            let pdfPoint = pdfView.convert(viewPoint, to: page)
            onTapEditText?(pageIndex, pdfPoint)

        case .placeSignature:
            let pdfPoint = pdfView.convert(viewPoint, to: page)
            onTapPlaceSignature?(page, pdfPoint)

        case .placeImage:
            guard let doc = pdfView.document else { return }
            let pageIndex = doc.index(for: page)
            let pdfPoint = pdfView.convert(viewPoint, to: page)
            onTapPlaceImage?(pageIndex, pdfPoint)

        case .reading, .pan, .highlight, .underline, .strikeout:
            break
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, (event?.allTouches?.count ?? 1) == 1, let pdfView else {
            clearLivePreview()
            return
        }
        let current = touch.location(in: self)

        switch mode {
        case .draw:
            activeStrokeScreenPoints.append(current)
            updateInkPreview()

        case .erase:
            let viewPoint = touch.location(in: pdfView)
            if let page = pdfView.page(for: viewPoint, nearest: true) {
                eraseAnnotation(at: viewPoint, on: page, in: pdfView)
            }

        case .insertShapeRect, .insertShapeLine:
            updateShapePreview(to: current)

        default:
            break
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pdfView, let page = activeTargetPage else {
            clearLivePreview()
            return
        }

        switch mode {
        case .draw:
            guard activeStrokeScreenPoints.count >= 2 else {
                clearLivePreview()
                return
            }
            let pdfPoints = activeStrokeScreenPoints.map { pt -> CGPoint in
                let inPDFView = convert(pt, to: pdfView)
                return pdfView.convert(inPDFView, to: page)
            }
            onInkCommitted?(page, pdfPoints, strokeColor, strokeWidth, strokeOpacity)
            clearLivePreview()

        case .insertShapeRect, .insertShapeLine:
            guard let start = shapeStartScreenPoint, let touch = touches.first, let doc = pdfView.document else {
                clearLivePreview()
                return
            }
            let end = touch.location(in: self)
            let startPDF = pdfView.convert(convert(start, to: pdfView), to: page)
            let endPDF = pdfView.convert(convert(end, to: pdfView), to: page)
            let rect = PDFRect(
                left: Double(mode == .insertShapeRect ? min(startPDF.x, endPDF.x) : startPDF.x),
                bottom: Double(mode == .insertShapeRect ? min(startPDF.y, endPDF.y) : startPDF.y),
                right: Double(mode == .insertShapeRect ? max(startPDF.x, endPDF.x) : endPDF.x),
                top: Double(mode == .insertShapeRect ? max(startPDF.y, endPDF.y) : endPDF.y)
            )
            let kind: PDFShapeKind = (mode == .insertShapeRect) ? .rectangle : .line
            if abs(end.x - start.x) > 4 || abs(end.y - start.y) > 4 {
                onDrawShapeFinished?(doc.index(for: page), kind, rect)
            }
            clearLivePreview()

        default:
            clearLivePreview()
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        clearLivePreview()
    }

    private func eraseAnnotation(at viewPoint: CGPoint, on page: PDFPage, in pdfView: PDFView) {
        let pdfPoint = pdfView.convert(viewPoint, to: page)
        if let annot = page.annotation(at: pdfPoint) {
            page.removeAnnotation(annot)
            onAnnotationErased?(page, annot)
        }
    }

    private func updateInkPreview() {
        guard let first = activeStrokeScreenPoints.first else {
            previewLayer.path = nil
            return
        }
        let path = UIBezierPath()
        path.move(to: first)
        for pt in activeStrokeScreenPoints.dropFirst() {
            path.addLine(to: pt)
        }
        previewLayer.strokeColor = strokeColor.withAlphaComponent(strokeOpacity).cgColor
        previewLayer.fillColor = UIColor.clear.cgColor
        previewLayer.lineWidth = strokeWidth
        previewLayer.path = path.cgPath
    }

    private func updateShapePreview(to endPoint: CGPoint) {
        guard let start = shapeStartScreenPoint else { return }
        let path: UIBezierPath
        if mode == .insertShapeRect {
            let rect = CGRect(
                x: min(start.x, endPoint.x),
                y: min(start.y, endPoint.y),
                width: abs(endPoint.x - start.x),
                height: abs(endPoint.y - start.y)
            )
            path = UIBezierPath(rect: rect)
        } else {
            path = UIBezierPath()
            path.move(to: start)
            path.addLine(to: endPoint)
        }
        previewLayer.strokeColor = strokeColor.withAlphaComponent(strokeOpacity).cgColor
        previewLayer.fillColor = UIColor.clear.cgColor
        previewLayer.lineWidth = max(1.5, strokeWidth)
        previewLayer.path = path.cgPath
    }

    private func clearLivePreview() {
        previewLayer.path = nil
        activeStrokeScreenPoints = []
        shapeStartScreenPoint = nil
        activeTargetPage = nil
    }
}

/// Applies line-by-line PDFKit text markup annotations (`.highlight`, `.underline`, `.strikeOut`)
/// matching the exact selected characters across multiple lines without affecting surrounding content.
public enum PDFMarkupSelectionApplier {
    @discardableResult
    public static func apply(
        selection: PDFSelection,
        mode: PDFCanvasMode,
        color: UIColor
    ) -> Int {
        let subtype: PDFAnnotationSubtype
        switch mode {
        case .highlight: subtype = .highlight
        case .underline: subtype = .underline
        case .strikeout: subtype = .strikeOut
        default: return 0
        }

        let lines = selection.selectionsByLine()
        var addedCount = 0
        for line in lines {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard !bounds.isEmpty, bounds.width > 0.5, bounds.height > 0.5 else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: subtype, withProperties: nil)
                annotation.color = (subtype == .highlight) ? color.withAlphaComponent(0.45) : color
                page.addAnnotation(annotation)
                addedCount += 1
            }
        }
        return addedCount
    }

    /// Adds a freehand ink annotation attached directly to the given PDF page.
    public static func addInkAnnotation(
        to page: PDFPage,
        points: [CGPoint],
        color: UIColor,
        lineWidth: CGFloat,
        opacity: CGFloat
    ) -> PDFAnnotation? {
        guard points.count >= 2 else { return nil }
        let minX = points.map(\.x).min() ?? 0
        let maxX = points.map(\.x).max() ?? 0
        let minY = points.map(\.y).min() ?? 0
        let maxY = points.map(\.y).max() ?? 0
        let pad = max(4, lineWidth * 2)
        let bounds = CGRect(
            x: minX - pad,
            y: minY - pad,
            width: max(8, (maxX - minX) + pad * 2),
            height: max(8, (maxY - minY) + pad * 2)
        )

        let path = UIBezierPath()
        path.move(to: CGPoint(x: points[0].x - bounds.origin.x, y: points[0].y - bounds.origin.y))
        for pt in points.dropFirst() {
            path.addLine(to: CGPoint(x: pt.x - bounds.origin.x, y: pt.y - bounds.origin.y))
        }

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color.withAlphaComponent(opacity)
        let border = PDFBorder()
        border.lineWidth = max(1, lineWidth)
        annotation.border = border
        annotation.add(path)
        page.addAnnotation(annotation)
        return annotation
    }

    /// Places a normalized signature (`0...1` points) centered on the tapped PDF page coordinate.
    public static func placeSignatureAnnotation(
        on page: PDFPage,
        centeredAt pdfPoint: CGPoint,
        normalizedStrokes: [[CGPoint]],
        width: CGFloat = 180,
        height: CGFloat = 68,
        color: UIColor = .label
    ) -> PDFAnnotation? {
        let validStrokes = normalizedStrokes.filter { $0.count >= 2 }
        guard !validStrokes.isEmpty else { return nil }

        let bounds = CGRect(
            x: pdfPoint.x - width / 2,
            y: pdfPoint.y - height / 2,
            width: width,
            height: height
        )
        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = 2.0
        annotation.border = border

        for stroke in validStrokes {
            let path = UIBezierPath()
            let p0 = stroke[0]
            path.move(to: CGPoint(x: p0.x * width, y: (1 - p0.y) * height))
            for pt in stroke.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x * width, y: (1 - pt.y) * height))
            }
            annotation.add(path)
        }
        page.addAnnotation(annotation)
        return annotation
    }
}
#endif
