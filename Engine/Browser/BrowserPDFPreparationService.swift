import Foundation
#if canImport(WebKit)
import WebKit
#endif

public struct BrowserPDFDocumentMetrics: Sendable, Equatable {
    public let readyState: String
    public let scrollWidth: Double
    public let scrollHeight: Double
    public let pendingImagesCount: Int

    public init(readyState: String, scrollWidth: Double, scrollHeight: Double, pendingImagesCount: Int) {
        self.readyState = readyState
        self.scrollWidth = scrollWidth
        self.scrollHeight = scrollHeight
        self.pendingImagesCount = pendingImagesCount
    }
}

/// Prepares a live WKWebView DOM for full-page PDF capture (lazy images, fonts, print styles)
/// and restores temporary overrides after capture finishes.
public enum BrowserPDFPreparationService {
    private static let injectedStyleElementID = "__lid_pdf_export_style__"
    private static let injectedHeaderElementID = "__lid_pdf_export_header__"

    public static func preparationScript(
        configuration: BrowserPDFConfiguration,
        pageTitle: String,
        sourceURL: URL?
    ) -> String {
        let marginPt = Int(configuration.margins.points)
        let pageSize = configuration.resolvedPageSize()
        let pageW = Int(pageSize.width.rounded())
        let pageH = Int(pageSize.height.rounded())
        let hideImagesRule = configuration.includeImages ? "" : "img, picture, svg { display: none !important; }"
        let backgroundRule = configuration.includeBackgroundGraphics
            ? "* { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }"
            : "* { background-image: none !important; background-color: transparent !important; }"
        let linksRule = configuration.includeHyperlinks ? "" : "a { text-decoration: none !important; color: inherit !important; }"

        let escapedTitle = jsEscape(pageTitle)
        let escapedURL = jsEscape(sourceURL?.absoluteString ?? "")
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let escapedDate = jsEscape(formatter.string(from: Date()))

        let includeHeader = configuration.includeTitleAndURLHeader || configuration.includeCaptureDate

        return """
        (function() {
            try {
                // 1. Trigger lazy-loaded images
                var imgs = document.querySelectorAll('img');
                for (var i = 0; i < imgs.length; i++) {
                    var img = imgs[i];
                    if (img.loading === 'lazy') { img.loading = 'eager'; }
                    var candidate = img.getAttribute('data-src') || img.getAttribute('data-original') || img.getAttribute('data-lazy-src');
                    if (candidate && (!img.getAttribute('src') || img.getAttribute('src').indexOf('data:') === 0)) {
                        img.setAttribute('src', candidate);
                    }
                    var srcsetCandidate = img.getAttribute('data-srcset');
                    if (srcsetCandidate && !img.getAttribute('srcset')) {
                        img.setAttribute('srcset', srcsetCandidate);
                    }
                }

                // 2. Inject temporary print/PDF stylesheet
                var existing = document.getElementById('\(injectedStyleElementID)');
                if (existing) { existing.remove(); }
                var style = document.createElement('style');
                style.id = '\(injectedStyleElementID)';
                style.textContent = `
                    @page { size: \(pageW)pt \(pageH)pt; margin: \(marginPt)pt; }
                    @media print {
                        header, nav, .navbar, .sticky, [style*="position: fixed"], [style*="position:fixed"] {
                            position: static !important;
                        }
                    }
                    \(backgroundRule)
                    \(hideImagesRule)
                    \(linksRule)
                `;
                (document.head || document.documentElement).appendChild(style);

                // 3. Optional metadata header
                var oldHeader = document.getElementById('\(injectedHeaderElementID)');
                if (oldHeader) { oldHeader.remove(); }
                if (\(includeHeader ? "true" : "false") && document.body) {
                    var banner = document.createElement('div');
                    banner.id = '\(injectedHeaderElementID)';
                    banner.style.cssText = 'font-family:-apple-system,sans-serif;font-size:11px;color:#555;border-bottom:1px solid #ddd;padding:8px 12px;margin-bottom:12px;background:#fafafa;';
                    var lines = [];
                    if (\(configuration.includeTitleAndURLHeader ? "true" : "false")) {
                        if ('\(escapedTitle)'.length > 0) { lines.push('<div style="font-weight:600;color:#111;margin-bottom:2px;">\(escapedTitle)</div>'); }
                        if ('\(escapedURL)'.length > 0) { lines.push('<div style="word-break:break-all;">\(escapedURL)</div>'); }
                    }
                    if (\(configuration.includeCaptureDate ? "true" : "false")) {
                        lines.push('<div>Captured: \(escapedDate)</div>');
                    }
                    banner.innerHTML = lines.join('');
                    document.body.insertBefore(banner, document.body.firstChild);
                }

                var pending = 0;
                for (var j = 0; j < imgs.length; j++) {
                    if (!imgs[j].complete) { pending++; }
                }
                return {
                    readyState: document.readyState || 'complete',
                    scrollWidth: document.documentElement ? document.documentElement.scrollWidth : 0,
                    scrollHeight: document.documentElement ? document.documentElement.scrollHeight : 0,
                    pendingImagesCount: pending
                };
            } catch (e) {
                return { readyState: 'complete', scrollWidth: 0, scrollHeight: 0, pendingImagesCount: 0 };
            }
        })();
        """
    }

    public static var cleanupScript: String {
        """
        (function() {
            var s = document.getElementById('\(injectedStyleElementID)');
            if (s) { s.remove(); }
            var h = document.getElementById('\(injectedHeaderElementID)');
            if (h) { h.remove(); }
        })();
        """
    }

    #if canImport(WebKit)
    @MainActor
    public static func prepare(
        webView: WKWebView,
        configuration: BrowserPDFConfiguration,
        pageTitle: String,
        sourceURL: URL?
    ) async -> BrowserPDFDocumentMetrics {
        let script = preparationScript(configuration: configuration, pageTitle: pageTitle, sourceURL: sourceURL)
        let raw = try? await webView.evaluateJavaScript(script) as? [String: Any]
        let readyState = raw?["readyState"] as? String ?? "complete"
        let scrollWidth = (raw?["scrollWidth"] as? NSNumber)?.doubleValue ?? 0
        let scrollHeight = (raw?["scrollHeight"] as? NSNumber)?.doubleValue ?? 0
        let pending = (raw?["pendingImagesCount"] as? NSNumber)?.intValue ?? 0

        // Allow fonts and newly promoted lazy images a brief window to settle
        let waitNanos: UInt64 = pending > 0 ? 450_000_000 : 120_000_000
        try? await Task.sleep(nanoseconds: waitNanos)

        return BrowserPDFDocumentMetrics(
            readyState: readyState,
            scrollWidth: scrollWidth,
            scrollHeight: scrollHeight,
            pendingImagesCount: pending
        )
    }

    @MainActor
    public static func cleanup(webView: WKWebView) async {
        _ = try? await webView.evaluateJavaScript(cleanupScript)
    }
    #endif

    private static func jsEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
