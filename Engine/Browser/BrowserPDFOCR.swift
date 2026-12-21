#if canImport(PDFKit) && canImport(UIKit) && canImport(Vision)
import Foundation
import PDFKit
import UIKit
import Vision

public enum BrowserPDFOCRError: Error {
    case unavailableImage
    case recognitionFailed
}

/// Performs on-device OCR without transmitting or persisting document contents.
public enum BrowserPDFOCR {
    public static func recognizeText(on page: PDFPage) async throws -> String {
        guard let image = page.thumbnail(of: CGSize(width: 1600, height: 2200), for: .cropBox).cgImage else {
            throw BrowserPDFOCRError.unavailableImage
        }
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                throw BrowserPDFOCRError.recognitionFailed
            }
            return (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
        }.value
    }
}
#endif
