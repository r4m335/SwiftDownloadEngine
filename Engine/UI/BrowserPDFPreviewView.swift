#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#endif

public struct BrowserPDFFileDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.pdf] }
    public var data: Data

    public init(data: Data) {
        self.data = data
    }

    public init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Native PDFKit preview supporting page navigation, zoom, search, Share Sheet, and Save to Files.
public struct BrowserPDFPreviewView: View {
    public let pdfURL: URL
    public let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var searchMatchesCount: Int = 0
    @State private var currentMatchIndex: Int = 0
    @State private var currentPageNumber: Int = 1
    @State private var totalPages: Int = 1
    @State private var isShowingShareSheet: Bool = false
    @State private var isShowingFileExporter: Bool = false
    @State private var exportDocument: BrowserPDFFileDocument?
    @State private var exportMessage: String?

    public init(pdfURL: URL, title: String) {
        self.pdfURL = pdfURL
        self.title = title
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let exportMessage {
                    Text(exportMessage)
                        .font(.caption)
                        .foregroundColor(.green)
                        .padding(.vertical, 6)
                }

                #if canImport(PDFKit) && canImport(UIKit)
                BrowserPDFKitRepresentable(
                    url: pdfURL,
                    searchText: searchText,
                    currentMatchIndex: currentMatchIndex,
                    onPageChanged: { page, total in
                        currentPageNumber = page
                        totalPages = max(1, total)
                    },
                    onSearchMatchesUpdated: { count in
                        searchMatchesCount = count
                    }
                )
                .ignoresSafeArea(edges: .bottom)
                #else
                VStack(spacing: 12) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text(title)
                        .font(.headline)
                    Text(pdfURL.lastPathComponent)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif

                HStack {
                    Text("Page \(currentPageNumber) of \(totalPages)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    if !searchText.isEmpty {
                        Text("\(searchMatchesCount) match\(searchMatchesCount == 1 ? "" : "es")")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if searchMatchesCount > 1 {
                            Button {
                                currentMatchIndex = (currentMatchIndex + 1) % searchMatchesCount
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }
            .navigationTitle(title)
            .searchable(text: $searchText, prompt: "Search in PDF")
            .onChange(of: searchText) { _ in
                currentMatchIndex = 0
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        if let data = try? Data(contentsOf: pdfURL) {
                            exportDocument = BrowserPDFFileDocument(data: data)
                            isShowingFileExporter = true
                        }
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("Save to Files")

                    Button {
                        isShowingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share PDF")
                }
            }
        }
        .sheet(isPresented: $isShowingShareSheet) {
            BrowserShareSheet(items: [pdfURL])
        }
        .fileExporter(
            isPresented: $isShowingFileExporter,
            document: exportDocument,
            contentType: .pdf,
            defaultFilename: pdfURL.lastPathComponent
        ) { result in
            if case .success = result {
                exportMessage = "Saved to Files"
            }
        }
    }
}

#if canImport(PDFKit) && canImport(UIKit)
private struct BrowserPDFKitRepresentable: UIViewRepresentable {
    let url: URL
    let searchText: String
    let currentMatchIndex: Int
    let onPageChanged: (Int, Int) -> Void
    let onSearchMatchesUpdated: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChanged: onPageChanged)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.document = PDFDocument(url: url)

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageDidChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        DispatchQueue.main.async {
            if let doc = pdfView.document {
                onPageChanged(1, doc.pageCount)
            }
        }
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        if pdfView.document?.documentURL != url {
            pdfView.document = PDFDocument(url: url)
        }
        guard let doc = pdfView.document else { return }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            pdfView.highlightedSelections = nil
            if context.coordinator.lastSearchQuery != "" {
                context.coordinator.lastSearchQuery = ""
                DispatchQueue.main.async { onSearchMatchesUpdated(0) }
            }
            return
        }

        if context.coordinator.lastSearchQuery != trimmed {
            context.coordinator.lastSearchQuery = trimmed
            context.coordinator.cachedMatches = doc.findString(trimmed, withOptions: [.caseInsensitive])
            let count = context.coordinator.cachedMatches.count
            DispatchQueue.main.async { onSearchMatchesUpdated(count) }
        }

        let matches = context.coordinator.cachedMatches
        pdfView.highlightedSelections = matches
        if !matches.isEmpty {
            let safeIndex = currentMatchIndex % matches.count
            pdfView.go(to: matches[safeIndex])
        }
    }

    final class Coordinator: NSObject {
        let onPageChanged: (Int, Int) -> Void
        var lastSearchQuery: String = ""
        var cachedMatches: [PDFSelection] = []

        init(onPageChanged: @escaping (Int, Int) -> Void) {
            self.onPageChanged = onPageChanged
        }

        @objc func pageDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else { return }
            let idx = doc.index(for: page)
            DispatchQueue.main.async {
                self.onPageChanged(idx + 1, doc.pageCount)
            }
        }
    }
}
#endif
#endif
