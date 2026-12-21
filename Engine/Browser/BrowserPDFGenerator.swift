import Foundation
#if canImport(WebKit)
import WebKit
#endif
#if canImport(PDFKit)
import PDFKit
#endif

public enum BrowserPDFGenerationError: LocalizedError, Equatable {
    case unavailableWebView
    case invalidPDFData
    case readerContentUnavailable
    case renderingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableWebView:
            return "No active webpage is loaded to export as PDF."
        case .invalidPDFData:
            return "The generated PDF document was empty or invalid."
        case .readerContentUnavailable:
            return "Reader Mode content is not available for this webpage."
        case .renderingFailed(let message):
            return "PDF rendering failed: \(message)"
        }
    }
}

/// Generates full-page PDFs from a live WKWebView or Reader Mode HTML using Apple's native WebKit PDF API.
public final class BrowserPDFGenerator {
    public init() {}

    #if canImport(WebKit)
    @MainActor
    public func generatePDF(
        from webView: WKWebView,
        configuration: BrowserPDFConfiguration,
        metrics: BrowserPDFDocumentMetrics? = nil
    ) async throws -> Data {
        let pdfConfig = WKPDFConfiguration()
        let pageRect = configuration.resolvedRect(
            contentWidth: metrics.map { CGFloat($0.scrollWidth) },
            contentHeight: metrics.map { CGFloat($0.scrollHeight) }
        )
        // Setting rect to the full scrollable document bounds when width/height are known
        // ensures WebKit captures the entire webpage rather than only the visible viewport;
        // leaving rect nil captures full document bounds natively on WebKit.
        if configuration.orientation == .automatic, let m = metrics, m.scrollWidth > 0, m.scrollHeight > 0 {
            pdfConfig.rect = CGRect(origin: .zero, size: CGSize(width: m.scrollWidth, height: m.scrollHeight))
        } else if pageRect.width > 0 && pageRect.height > 0 {
            // Use nil rect so WKWebView captures the full scrollable page height rather than clipping to 1 page,
            // while @page CSS size/margins guide pagination.
            pdfConfig.rect = nil
        }

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            webView.createPDF(configuration: pdfConfig) { result in
                switch result {
                case .success(let pdfData):
                    continuation.resume(returning: pdfData)
                case .failure(let error):
                    continuation.resume(throwing: BrowserPDFGenerationError.renderingFailed(error.localizedDescription))
                }
            }
        }

        guard !data.isEmpty else {
            throw BrowserPDFGenerationError.invalidPDFData
        }
        #if canImport(PDFKit)
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw BrowserPDFGenerationError.invalidPDFData
        }
        #endif
        return data
    }

    @MainActor
    public func generateReaderModePDF(
        article: BrowserReaderArticle,
        readerSettings: BrowserReaderSettings,
        configuration: BrowserPDFConfiguration
    ) async throws -> Data {
        let html = BrowserReaderExtractor.generateReaderHTML(article: article, settings: readerSettings)
        let pageSize = configuration.resolvedPageSize()

        let webConfig = WKWebViewConfiguration()
        let offscreenWebView = WKWebView(
            frame: CGRect(origin: .zero, size: CGSize(width: max(390, pageSize.width), height: 844)),
            configuration: webConfig
        )

        let loader = OffscreenHTMLNavigationDelegate()
        offscreenWebView.navigationDelegate = loader
        try await loader.load(html: html, baseURL: article.sourceURL, in: offscreenWebView)

        let metrics = await BrowserPDFPreparationService.prepare(
            webView: offscreenWebView,
            configuration: configuration,
            pageTitle: article.title,
            sourceURL: article.sourceURL
        )
        defer {
            Task { @MainActor in
                await BrowserPDFPreparationService.cleanup(webView: offscreenWebView)
            }
        }
        return try await generatePDF(from: offscreenWebView, configuration: configuration, metrics: metrics)
    }
    #endif
}

#if canImport(WebKit)
@MainActor
private final class OffscreenHTMLNavigationDelegate: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(html: String, baseURL: URL?, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: BrowserPDFGenerationError.renderingFailed(error.localizedDescription))
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: BrowserPDFGenerationError.renderingFailed(error.localizedDescription))
        continuation = nil
    }
}
#endif
