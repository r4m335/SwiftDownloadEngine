#if canImport(SwiftUI)
import SwiftUI
#if canImport(WebKit)
import WebKit
#endif

/// Identifies an image, PDF, or document preview presented modally over
/// `UniversalDownloadPreparationView` without dismissing the preparation page.
public struct DownloadWebPreviewItem: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let url: URL
    public let title: String
    public let headers: [String: String]

    public init(url: URL, title: String, headers: [String: String] = [:]) {
        self.url = url
        self.title = title
        self.headers = headers
    }
}

/// Modal in-app preview sheet for images, PDFs, and documents that preserves
/// browser request headers and keeps the underlying preparation page intact.
public struct DownloadWebPreviewSheet: View {
    public let item: DownloadWebPreviewItem
    public var onDismiss: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(item: DownloadWebPreviewItem, onDismiss: @escaping () -> Void = {}) {
        self.item = item
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationView {
            Group {
                #if canImport(WebKit)
                DownloadPreviewWebViewRepresentable(url: item.url, headers: item.headers)
                    .ignoresSafeArea(edges: .bottom)
                #else
                VStack(spacing: 12) {
                    Image(systemName: "doc")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(item.title)
                        .font(.headline)
                    Text(item.url.absoluteString)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
                #endif
            }
            .navigationTitle(item.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) {
                        onDismiss()
                        dismiss()
                    }
                }
            }
        }
    }
}

#if canImport(WebKit)
#if os(iOS)
private struct DownloadPreviewWebViewRepresentable: UIViewRepresentable {
    let url: URL
    let headers: [String: String]

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        webView.load(request)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#elseif os(macOS)
private struct DownloadPreviewWebViewRepresentable: NSViewRepresentable {
    let url: URL
    let headers: [String: String]

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        webView.load(request)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
#endif
#endif
