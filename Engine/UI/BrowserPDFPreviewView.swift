#if canImport(SwiftUI)
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(Vision)
import Vision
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
    public let initialPage: Int
    public let initialZoomScale: Double?
    public let securityScopedAccess: BrowserPDFAccess?
    public let onReadingPositionChanged: ((Int, Double?) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var searchMatchesCount: Int = 0
    @State private var currentMatchIndex: Int = 0
    @State private var currentPageNumber: Int = 1
    @State private var totalPages: Int = 0
    @State private var isShowingShareSheet: Bool = false
    @State private var shareTargetURL: URL?
    @State private var temporaryShareURL: URL?
    @State private var isShowingFileExporter: Bool = false
    @State private var exportDocument: BrowserPDFFileDocument?
    @State private var exportMessage: String?
    @State private var isShareError = false
    @State private var pageJumpText = ""
    @State private var isShowingPageJump = false
    @State private var isShowingThumbnails = false
    @State private var isShowingOutline = false
    @State private var isShowingDocumentInfo = false
    @State private var isShowingPageTools = false
    @State private var isShowingOCR = false
    @State private var documentError: String?
    @State private var remotePDFData: Data?
    @State private var isLoadingRemotePDF = false
    @State private var isShowingPasswordPrompt = false
    @State private var passwordInput = ""
    @State private var passwordError: String?
    @State private var hasSelectedText = false
    #if canImport(PDFKit)
    @State private var pdfDocument: PDFDocument?
    @State private var pdfView: PDFView?
    #endif

    public init(
        pdfURL: URL,
        title: String,
        initialPage: Int = 1,
        initialZoomScale: Double? = nil,
        securityScopedAccess: BrowserPDFAccess? = nil,
        onReadingPositionChanged: ((Int, Double?) -> Void)? = nil
    ) {
        self.pdfURL = pdfURL
        self.title = title
        self.initialPage = initialPage
        self.initialZoomScale = initialZoomScale
        self.securityScopedAccess = securityScopedAccess
        self.onReadingPositionChanged = onReadingPositionChanged
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let exportMessage {
                    Text(exportMessage)
                        .font(.caption)
                        .foregroundColor(isShareError ? .red : .green)
                        .padding(.vertical, 6)
                }

                #if canImport(PDFKit) && canImport(UIKit)
                if !pdfURL.isFileURL && remotePDFData == nil {
                    if let documentError {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                            Text("Unable to Open PDF").font(.headline)
                            Text(documentError).font(.caption).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView(isLoadingRemotePDF ? "Loading PDF…" : "Preparing PDF…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let documentError {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                        Text("Unable to Open PDF").font(.headline)
                        Text(documentError).font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    BrowserPDFKitRepresentable(
                        url: pdfURL,
                        documentData: remotePDFData,
                        initialPage: initialPage,
                        initialZoomScale: initialZoomScale,
                        searchText: searchText,
                        currentMatchIndex: currentMatchIndex,
                        onSelectionChanged: { hasSelectedText = $0 },
                        onReady: { document, view in
                            pdfDocument = document
                            pdfView = view
                            if document == nil { documentError = "This file is not a readable PDF." }
                            if document?.isLocked == true { isShowingPasswordPrompt = true }
                            totalPages = document?.pageCount ?? 0
                        },
                        onPageChanged: { page, total, zoom in
                            currentPageNumber = page
                            totalPages = total
                            onReadingPositionChanged?(page, zoom)
                        },
                        onSearchMatchesUpdated: { count in
                            searchMatchesCount = count
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
                #elseif canImport(PDFKit) && canImport(AppKit)
                if !pdfURL.isFileURL && remotePDFData == nil {
                    if let documentError {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                            Text("Unable to Open PDF").font(.headline)
                            Text(documentError).font(.caption).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView(isLoadingRemotePDF ? "Loading PDF…" : "Preparing PDF…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let documentError {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                        Text("Unable to Open PDF").font(.headline)
                        Text(documentError).font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    BrowserPDFKitAppKitRepresentable(
                        url: pdfURL,
                        documentData: remotePDFData,
                        initialPage: initialPage,
                        initialZoomScale: initialZoomScale,
                        searchText: searchText,
                        currentMatchIndex: currentMatchIndex,
                        onSelectionChanged: { hasSelectedText = $0 },
                        onReady: { document, view in
                            pdfDocument = document
                            pdfView = view
                            if document == nil { documentError = "This file is not a readable PDF." }
                            if document?.isLocked == true { isShowingPasswordPrompt = true }
                            totalPages = document?.pageCount ?? 0
                        },
                        onPageChanged: { page, total, zoom in
                            currentPageNumber = page
                            totalPages = total
                            onReadingPositionChanged?(page, zoom)
                        },
                        onSearchMatchesUpdated: { count in
                            searchMatchesCount = count
                        }
                    )
                }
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
                    Button {
                        pageJumpText = "\(currentPageNumber)"
                        isShowingPageJump = true
                    } label: {
                        Text(totalPages > 0 ? "Page \(currentPageNumber) of \(totalPages)" : "PDF unavailable")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .disabled(totalPages == 0)
                    Spacer()
                    if !searchText.isEmpty {
                        Text("\(searchMatchesCount) match\(searchMatchesCount == 1 ? "" : "es")")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if searchMatchesCount > 0 {
                            Button {
                                currentMatchIndex = (currentMatchIndex - 1 + searchMatchesCount) % searchMatchesCount
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.borderless)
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    #if canImport(PDFKit)
                    Menu {
                        Button("Thumbnails") { isShowingThumbnails = true }
                        Button("Document Outline") { isShowingOutline = true }
                            .disabled(pdfDocument?.outlineRoot == nil)
                        Button("Document Info") { isShowingDocumentInfo = true }
                        Button("Page Tools") { isShowingPageTools = true }
                            .disabled(pdfDocument == nil)
                        Button("Unlock PDF") {
                            passwordError = nil
                            isShowingPasswordPrompt = true
                        }
                        .disabled(pdfDocument?.isLocked != true)
                        #if canImport(Vision) && canImport(UIKit)
                        Button("Recognize Scanned Text") { isShowingOCR = true }
                            .disabled(pdfDocument == nil)
                        #endif
                        Divider()
                        Button("Fit to Page") {
                            pdfView?.autoScales = true
                        }
                        Button("Zoom In") {
                            guard let pdfView else { return }
                            pdfView.autoScales = false
                            pdfView.scaleFactor = min(pdfView.scaleFactor * 1.2, pdfView.maxScaleFactor)
                        }
                        Button("Zoom Out") {
                            guard let pdfView else { return }
                            pdfView.autoScales = false
                            pdfView.scaleFactor = max(pdfView.scaleFactor / 1.2, pdfView.minScaleFactor)
                        }
                        Button(pdfView?.displayMode == .singlePage ? "Continuous Pages" : "Single Page") {
                            guard let pdfView else { return }
                            pdfView.displayMode = pdfView.displayMode == .singlePage ? .singlePageContinuous : .singlePage
                            pdfView.autoScales = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("PDF options")
                    #endif

                    #if canImport(PDFKit) && canImport(UIKit)
                    Menu {
                        Button("Highlight Selection") {
                            annotateSelection(type: .highlight, color: UIColor.yellow.withAlphaComponent(0.35))
                        }
                        Button("Underline Selection") {
                            annotateSelection(type: .underline, color: UIColor.systemBlue)
                        }
                        Button("Strike Through Selection") {
                            annotateSelection(type: .strikeOut, color: UIColor.systemRed)
                        }
                    } label: {
                        Image(systemName: "pencil.tip.crop.circle")
                    }
                    .disabled(!hasSelectedText)
                    .accessibilityLabel("Annotate selected text")
                    #endif

                    Button {
                        #if canImport(PDFKit)
                        let data = pdfDocument?.dataRepresentation() ?? (try? Data(contentsOf: pdfURL))
                        #else
                        let data = try? Data(contentsOf: pdfURL)
                        #endif
                        if let data {
                            exportDocument = BrowserPDFFileDocument(data: data)
                            isShowingFileExporter = true
                        }
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("Save to Files")

                    Button {
                        prepareShareTarget()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share PDF")
                }
            }
        }
        .sheet(isPresented: $isShowingShareSheet, onDismiss: cleanupTemporaryShareFile) {
            if let shareTargetURL {
                BrowserShareSheet(items: [shareTargetURL])
            }
        }
        .fileExporter(
            isPresented: $isShowingFileExporter,
            document: exportDocument,
            contentType: .pdf,
            defaultFilename: pdfURL.lastPathComponent
        ) { result in
            if case .success = result {
                isShareError = false
                exportMessage = "Saved to Files"
            }
        }
        .alert("Go to Page", isPresented: $isShowingPageJump) {
            TextField("Page", text: $pageJumpText)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Button("Go") {
                if let page = Int(pageJumpText), page > 0, page <= totalPages {
                    #if canImport(PDFKit)
                    pdfDocument?.page(at: page - 1).map { pdfView?.go(to: $0) }
                    #endif
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a page from 1 to \(totalPages).")
        }
        #if canImport(PDFKit)
        .alert("Password-Protected PDF", isPresented: $isShowingPasswordPrompt) {
            SecureField("Password", text: $passwordInput)
            Button("Unlock", action: unlockDocument)
            Button("Cancel", role: .cancel) { dismiss() }
        } message: {
            Text(passwordError ?? "Enter the document password to continue.")
        }
        #endif
        #if canImport(PDFKit)
        .sheet(isPresented: $isShowingThumbnails) {
            BrowserPDFThumbnailPicker(document: pdfDocument) { page in
                pdfView?.go(to: page)
                isShowingThumbnails = false
            }
        }
        .sheet(isPresented: $isShowingOutline) {
            BrowserPDFOutlineView(document: pdfDocument) { destination in
                pdfView?.go(to: destination)
                isShowingOutline = false
            }
        }
        .sheet(isPresented: $isShowingDocumentInfo) {
            BrowserPDFDocumentInfoView(document: pdfDocument, url: pdfURL)
        }
        .sheet(isPresented: $isShowingPageTools) {
            if let pdfDocument {
                BrowserPDFPageToolsView(document: pdfDocument, suggestedName: title) {
                    if let page = pdfView?.currentPage {
                        pdfView?.document = pdfDocument
                        pdfView?.go(to: page)
                    }
                }
            }
        }
        #if canImport(Vision) && canImport(UIKit)
        .sheet(isPresented: $isShowingOCR) {
            if let pdfDocument {
                BrowserPDFOCRView(document: pdfDocument)
            }
        }
        #endif
        #endif
        .onChange(of: searchText) { _ in
            currentMatchIndex = 0
        }
        .task(id: pdfURL.absoluteString) {
            await loadRemotePDFIfNeeded()
        }
        .onDisappear(perform: cleanupTemporaryShareFile)
    }

    private func loadRemotePDFIfNeeded() async {
        guard !pdfURL.isFileURL else { return }
        guard pdfURL.scheme?.lowercased() == "https" || pdfURL.scheme?.lowercased() == "http" else {
            documentError = "Only HTTP and HTTPS PDF links can be opened."
            return
        }

        isLoadingRemotePDF = true
        documentError = nil
        defer { isLoadingRemotePDF = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: pdfURL)
            if let response = response as? HTTPURLResponse,
               !(200..<300).contains(response.statusCode) {
                throw BrowserPDFLibraryError.unavailable
            }
            #if canImport(PDFKit)
            guard let document = PDFDocument(data: data),
                  document.pageCount > 0 || document.isLocked else {
                documentError = "The response is not a readable PDF."
                return
            }
            remotePDFData = data
            pdfDocument = document
            totalPages = document.pageCount
            if document.isLocked { isShowingPasswordPrompt = true }
            #endif
        } catch {
            documentError = "The PDF could not be downloaded."
        }
    }

    private func prepareShareTarget() {
        if pdfURL.isFileURL {
            shareTargetURL = pdfURL
            isShowingShareSheet = true
            return
        }

        #if canImport(PDFKit)
        guard let data = remotePDFData ?? pdfDocument?.dataRepresentation() else {
            isShareError = true
            exportMessage = "The PDF is not ready to share."
            return
        }
        #else
        guard let data = remotePDFData else {
            isShareError = true
            exportMessage = "The PDF is not ready to share."
            return
        }
        #endif

        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserPDF-\(UUID().uuidString).pdf")
        do {
            try data.write(to: localURL, options: .atomic)
            temporaryShareURL = localURL
            shareTargetURL = localURL
            isShareError = false
            isShowingShareSheet = true
        } catch {
            isShareError = true
            exportMessage = "The downloaded PDF could not be prepared for sharing."
        }
    }

    private func cleanupTemporaryShareFile() {
        if let temporaryShareURL {
            try? FileManager.default.removeItem(at: temporaryShareURL)
            self.temporaryShareURL = nil
        }
        shareTargetURL = nil
    }

    #if canImport(PDFKit) && canImport(UIKit)
    private func annotateSelection(type: PDFAnnotationSubtype, color: UIColor) {
        guard let pdfView, let document = pdfView.document,
              let selection = pdfView.currentSelection else { return }
        let currentPage = pdfView.currentPage
        for page in selection.pages {
            let bounds = selection.bounds(for: page)
            guard !bounds.isEmpty else { continue }
            let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            annotation.color = color
            page.addAnnotation(annotation)
        }
        pdfView.document = document
        if let currentPage { pdfView.go(to: currentPage) }
    }
    #endif

    #if canImport(PDFKit)
    private func unlockDocument() {
        guard let pdfDocument else { return }
        guard pdfDocument.unlock(withPassword: passwordInput) else {
            passwordInput = ""
            passwordError = "That password did not unlock this document."
            isShowingPasswordPrompt = true
            return
        }
        passwordInput = ""
        passwordError = nil
        guard pdfDocument.pageCount > 0 else {
            documentError = "This PDF contains no readable pages."
            return
        }
        pdfView?.document = pdfDocument
        totalPages = pdfDocument.pageCount
        if let page = pdfDocument.page(at: min(max(initialPage - 1, 0), pdfDocument.pageCount - 1)) {
            pdfView?.go(to: page)
        }
        isShowingPasswordPrompt = false
    }
    #endif
}

#if canImport(PDFKit) && canImport(UIKit)
private struct BrowserPDFKitRepresentable: UIViewRepresentable {
    let url: URL
    let documentData: Data?
    let initialPage: Int
    let initialZoomScale: Double?
    let searchText: String
    let currentMatchIndex: Int
    let onSelectionChanged: (Bool) -> Void
    let onReady: (PDFDocument?, PDFView) -> Void
    let onPageChanged: (Int, Int, Double?) -> Void
    let onSearchMatchesUpdated: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady, onPageChanged: onPageChanged, onSelectionChanged: onSelectionChanged)
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.document = documentData.flatMap { PDFDocument(data: $0) } ?? PDFDocument(url: url)
        context.coordinator.pdfView = pdfView
        context.coordinator.loadedURL = url
        context.coordinator.loadedRemoteDocument = documentData != nil
        context.coordinator.onSearchMatchesUpdated = onSearchMatchesUpdated

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageDidChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.selectionDidChange(_:)),
            name: .PDFViewSelectionChanged,
            object: pdfView
        )
        DispatchQueue.main.async {
            if let doc = pdfView.document {
                let pageIndex = min(max(initialPage - 1, 0), max(0, doc.pageCount - 1))
                if let page = doc.page(at: pageIndex) { pdfView.go(to: page) }
                if let initialZoomScale, initialZoomScale.isFinite, initialZoomScale > 0 {
                    pdfView.autoScales = false
                    pdfView.scaleFactor = CGFloat(initialZoomScale)
                }
                onReady(doc, pdfView)
                onPageChanged(pageIndex + 1, doc.pageCount, Double(pdfView.scaleFactor))
            } else {
                onReady(nil, pdfView)
            }
        }
        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let changedSource = context.coordinator.loadedURL != url
            || (documentData != nil && !context.coordinator.loadedRemoteDocument)
        if changedSource {
            pdfView.document = documentData.flatMap { PDFDocument(data: $0) } ?? PDFDocument(url: url)
            context.coordinator.loadedURL = url
            context.coordinator.loadedRemoteDocument = documentData != nil
            context.coordinator.lastSearchQuery = ""
            context.coordinator.cachedMatches = []
        }
        context.coordinator.pdfView = pdfView
        context.coordinator.onReady = onReady
        context.coordinator.onPageChanged = onPageChanged
        context.coordinator.onSelectionChanged = onSelectionChanged
        context.coordinator.onSearchMatchesUpdated = onSearchMatchesUpdated
        guard let doc = pdfView.document else {
            DispatchQueue.main.async { onReady(nil, pdfView) }
            return
        }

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
            context.coordinator.lastNavigatedMatchIndex = -1
            let count = context.coordinator.cachedMatches.count
            DispatchQueue.main.async { onSearchMatchesUpdated(count) }
        }

        let matches = context.coordinator.cachedMatches
        pdfView.highlightedSelections = matches
        if !matches.isEmpty, context.coordinator.lastNavigatedMatchIndex != currentMatchIndex {
            let safeIndex = currentMatchIndex % matches.count
            pdfView.go(to: matches[safeIndex])
            context.coordinator.lastNavigatedMatchIndex = currentMatchIndex
        }
    }

    final class Coordinator: NSObject {
        var onReady: (PDFDocument?, PDFView) -> Void
        var onPageChanged: (Int, Int, Double?) -> Void
        var onSelectionChanged: (Bool) -> Void
        var onSearchMatchesUpdated: (Int) -> Void = { _ in }
        weak var pdfView: PDFView?
        var loadedURL: URL?
        var loadedRemoteDocument = false
        var lastSearchQuery: String = ""
        var lastNavigatedMatchIndex: Int = -1
        var cachedMatches: [PDFSelection] = []

        init(
            onReady: @escaping (PDFDocument?, PDFView) -> Void,
            onPageChanged: @escaping (Int, Int, Double?) -> Void,
            onSelectionChanged: @escaping (Bool) -> Void
        ) {
            self.onReady = onReady
            self.onPageChanged = onPageChanged
            self.onSelectionChanged = onSelectionChanged
        }

        @objc func selectionDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView else { return }
            let hasSelection = pdfView.currentSelection != nil
            DispatchQueue.main.async {
                self.onSelectionChanged(hasSelection)
            }
        }

        @objc func pageDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else { return }
            let idx = doc.index(for: page)
            DispatchQueue.main.async {
                self.onPageChanged(idx + 1, doc.pageCount, Double(pdfView.scaleFactor))
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
#endif

#if canImport(PDFKit) && canImport(AppKit)
private struct BrowserPDFKitAppKitRepresentable: NSViewRepresentable {
    let url: URL
    let documentData: Data?
    let initialPage: Int
    let initialZoomScale: Double?
    let searchText: String
    let currentMatchIndex: Int
    let onSelectionChanged: (Bool) -> Void
    let onReady: (PDFDocument?, PDFView) -> Void
    let onPageChanged: (Int, Int, Double?) -> Void
    let onSearchMatchesUpdated: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady, onPageChanged: onPageChanged, onSelectionChanged: onSelectionChanged)
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.document = documentData.flatMap { PDFDocument(data: $0) } ?? PDFDocument(url: url)
        context.coordinator.pdfView = pdfView
        context.coordinator.loadedURL = url
        context.coordinator.loadedRemoteDocument = documentData != nil
        context.coordinator.onSearchMatchesUpdated = onSearchMatchesUpdated

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageDidChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.selectionDidChange(_:)),
            name: .PDFViewSelectionChanged,
            object: pdfView
        )
        DispatchQueue.main.async {
            if let document = pdfView.document {
                let pageIndex = min(max(initialPage - 1, 0), max(0, document.pageCount - 1))
                if let page = document.page(at: pageIndex) { pdfView.go(to: page) }
                if let initialZoomScale, initialZoomScale.isFinite, initialZoomScale > 0 {
                    pdfView.autoScales = false
                    pdfView.scaleFactor = CGFloat(initialZoomScale)
                }
                onReady(document, pdfView)
                onPageChanged(pageIndex + 1, document.pageCount, Double(pdfView.scaleFactor))
            } else {
                onReady(nil, pdfView)
            }
        }
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        let changedSource = context.coordinator.loadedURL != url
            || (documentData != nil && !context.coordinator.loadedRemoteDocument)
        if changedSource {
            pdfView.document = documentData.flatMap { PDFDocument(data: $0) } ?? PDFDocument(url: url)
            context.coordinator.loadedURL = url
            context.coordinator.loadedRemoteDocument = documentData != nil
            context.coordinator.lastSearchQuery = ""
            context.coordinator.cachedMatches = []
        }
        context.coordinator.pdfView = pdfView
        context.coordinator.onReady = onReady
        context.coordinator.onPageChanged = onPageChanged
        context.coordinator.onSelectionChanged = onSelectionChanged
        context.coordinator.onSearchMatchesUpdated = onSearchMatchesUpdated
        guard let document = pdfView.document else {
            DispatchQueue.main.async { onReady(nil, pdfView) }
            return
        }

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
            context.coordinator.cachedMatches = document.findString(trimmed, withOptions: [.caseInsensitive])
            context.coordinator.lastNavigatedMatchIndex = -1
            let count = context.coordinator.cachedMatches.count
            DispatchQueue.main.async { onSearchMatchesUpdated(count) }
        }

        let matches = context.coordinator.cachedMatches
        pdfView.highlightedSelections = matches
        if !matches.isEmpty, context.coordinator.lastNavigatedMatchIndex != currentMatchIndex {
            pdfView.go(to: matches[currentMatchIndex % matches.count])
            context.coordinator.lastNavigatedMatchIndex = currentMatchIndex
        }
    }

    final class Coordinator: NSObject {
        var onReady: (PDFDocument?, PDFView) -> Void
        var onPageChanged: (Int, Int, Double?) -> Void
        var onSelectionChanged: (Bool) -> Void
        var onSearchMatchesUpdated: (Int) -> Void = { _ in }
        weak var pdfView: PDFView?
        var loadedURL: URL?
        var loadedRemoteDocument = false
        var lastSearchQuery = ""
        var lastNavigatedMatchIndex = -1
        var cachedMatches: [PDFSelection] = []

        init(
            onReady: @escaping (PDFDocument?, PDFView) -> Void,
            onPageChanged: @escaping (Int, Int, Double?) -> Void,
            onSelectionChanged: @escaping (Bool) -> Void
        ) {
            self.onReady = onReady
            self.onPageChanged = onPageChanged
            self.onSelectionChanged = onSelectionChanged
        }

        @objc func selectionDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView else { return }
            let hasSelection = pdfView.currentSelection != nil
            DispatchQueue.main.async { self.onSelectionChanged(hasSelection) }
        }

        @objc func pageDidChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let document = pdfView.document,
                  let page = pdfView.currentPage else { return }
            let index = document.index(for: page)
            DispatchQueue.main.async {
                self.onPageChanged(index + 1, document.pageCount, Double(pdfView.scaleFactor))
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
#endif

#if canImport(PDFKit)
private struct BrowserPDFThumbnailPicker: View {
    let document: PDFDocument?
    let onSelect: (PDFPage) -> Void

    var body: some View {
        NavigationView {
            List(0..<(document?.pageCount ?? 0), id: \.self) { index in
                if let page = document?.page(at: index) {
                    Button { onSelect(page) } label: {
                        HStack(spacing: 14) {
                            #if canImport(UIKit)
                            if let image = page.thumbnail(of: CGSize(width: 84, height: 112), for: .cropBox).cgImage {
                                Image(uiImage: UIImage(cgImage: image))
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 56, height: 74)
                            } else {
                                Image(systemName: "doc.richtext").frame(width: 56, height: 74)
                            }
                            #else
                            Image(systemName: "doc.richtext").frame(width: 56, height: 74)
                            #endif
                            Text("Page \(index + 1)")
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("Pages")
        }
    }
}

private struct BrowserPDFOutlineView: View {
    let document: PDFDocument?
    let onSelect: (PDFDestination) -> Void

    var body: some View {
        NavigationView {
            List {
                if let root = document?.outlineRoot {
                    ForEach(0..<root.numberOfChildren, id: \.self) { index in
                        if let child = root.child(at: index) {
                            outlineRow(child, depth: 0)
                        }
                    }
                } else {
                    Text("This document has no outline.")
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Document Outline")
        }
    }

    @ViewBuilder
    private func outlineRow(_ node: PDFOutline, depth: Int) -> some View {
        if let destination = node.destination {
            Button { onSelect(destination) } label: {
                Text(node.label ?? "Section")
                    .padding(.leading, CGFloat(depth) * 14)
            }
        } else {
            Text(node.label ?? "Section")
                .font(.subheadline.weight(.semibold))
                .padding(.leading, CGFloat(depth) * 14)
        }
        ForEach(0..<node.numberOfChildren, id: \.self) { index in
            if let child = node.child(at: index) { outlineRow(child, depth: depth + 1) }
        }
    }
}

private struct BrowserPDFDocumentInfoView: View {
    let document: PDFDocument?
    let url: URL

    var body: some View {
        NavigationView {
            List {
                infoRow("Pages", "\(document?.pageCount ?? 0)")
                if let attributes = document?.documentAttributes {
                    if let title = attributes[PDFDocumentAttribute.titleAttribute] as? String { infoRow("Title", title) }
                    if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String { infoRow("Author", author) }
                    if let subject = attributes[PDFDocumentAttribute.subjectAttribute] as? String { infoRow("Subject", subject) }
                    if let creator = attributes[PDFDocumentAttribute.creatorAttribute] as? String { infoRow("Creator", creator) }
                }
                infoRow("File", url.lastPathComponent)
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    infoRow("Size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }
            .navigationTitle("Document Info")
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

private struct BrowserPDFPageToolsView: View {
    let document: PDFDocument
    let suggestedName: String
    let onMutation: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pageNumber = 1
    @State private var noteText = ""
    @State private var drawingStrokes: [[CGPoint]] = []
    @State private var activeStrokeIndex: Int?
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingExporter = false
    @State private var isShowingPasswordPrompt = false
    @State private var passwordInput = ""
    @State private var ownerPasswordInput = ""
    @State private var pendingTransform: ExportTransform = .none
    @State private var isSelectingMergePDF = false
    @State private var exportDocument: BrowserPDFFileDocument?
    @State private var exportName = "Edited.pdf"
    @State private var exportError: String?

    var body: some View {
        NavigationView {
            Form {
                Section("Page Operations") {
                    Stepper("Page \(pageNumber) of \(document.pageCount)", value: $pageNumber, in: 1...max(1, document.pageCount))
                    Button("Rotate Left") { rotate(-90) }
                    Button("Rotate Right") { rotate(90) }
                    HStack {
                        Button("Move Earlier") { move(by: -1) }
                            .disabled(pageNumber <= 1)
                        Spacer()
                        Button("Move Later") { move(by: 1) }
                            .disabled(pageNumber >= document.pageCount)
                    }
                    Button("Delete Page", role: .destructive) {
                        isShowingDeleteConfirmation = true
                    }
                    .disabled(document.pageCount <= 1)
                }

                Section("Add Note") {
                    TextField("Note text", text: $noteText)
                    Button("Add Note to This Page") { addNote() }
                        .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("Freehand or Signature") {
                    GeometryReader { geometry in
                        Canvas { context, size in
                            for stroke in drawingStrokes {
                                guard let first = stroke.first else { continue }
                                var path = Path()
                                path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                                for point in stroke.dropFirst() {
                                    path.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height))
                                }
                                context.stroke(path, with: .color(.blue), lineWidth: 2)
                            }
                        }
                        .background(Color.secondary.opacity(0.08))
                        .overlay(Rectangle().stroke(Color.secondary.opacity(0.4)))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let point = CGPoint(
                                        x: min(max(value.location.x / max(geometry.size.width, 1), 0), 1),
                                        y: min(max(value.location.y / max(geometry.size.height, 1), 0), 1)
                                    )
                                    if let activeStrokeIndex,
                                       drawingStrokes.indices.contains(activeStrokeIndex) {
                                        drawingStrokes[activeStrokeIndex].append(point)
                                    } else {
                                        drawingStrokes.append([point])
                                        activeStrokeIndex = drawingStrokes.count - 1
                                    }
                                }
                                .onEnded { _ in activeStrokeIndex = nil }
                        )
                    }
                    .frame(height: 150)
                    HStack {
                        Button("Clear") { drawingStrokes = []; activeStrokeIndex = nil }
                        Spacer()
                        Button("Add Drawing to Page") { addDrawing() }
                            .disabled(drawingStrokes.allSatisfy { $0.count < 2 })
                    }
                }

                Section("Export") {
                    Button("Save Edited Copy to Files") {
                        exportCopy(document)
                        exportName = Self.editedFilename(suggestedName)
                    }
                    Button("Export This Page") {
                        guard let extracted = try? BrowserPDFDocumentOperations.extractPages(
                            from: document,
                            at: IndexSet(integer: pageNumber - 1)
                        ) else { return }
                        exportCopy(extracted)
                        exportName = "Page_\(pageNumber).pdf"
                    }
                    Button("Merge Another PDF") {
                        isSelectingMergePDF = true
                    }
                    Button("Compress PDF Copy") {
                        beginExport(transform: .compress)
                    }
                    Button("Password-Protect Copy") {
                        isShowingPasswordPrompt = true
                    }
                }
            }
            .navigationTitle("PDF Page Tools")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete this page?", isPresented: $isShowingDeleteConfirmation) {
                Button("Delete Page", role: .destructive) {
                    do {
                        try BrowserPDFDocumentOperations.deletePages(in: document, at: IndexSet(integer: pageNumber - 1))
                        pageNumber = min(pageNumber, document.pageCount)
                        onMutation()
                    } catch {
                        exportError = "The page could not be removed."
                    }
                }
            }
            .alert("PDF Tools", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("OK", role: .cancel) { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
            .alert("Password-Protect PDF", isPresented: $isShowingPasswordPrompt) {
                SecureField("User password", text: $passwordInput)
                SecureField("Owner password (optional)", text: $ownerPasswordInput)
                Button("Export Protected Copy") {
                    guard !passwordInput.isEmpty else {
                        exportError = "Enter a password before exporting."
                        return
                    }
                    beginExport(transform: .password(user: passwordInput, owner: ownerPasswordInput))
                }
                .disabled(passwordInput.isEmpty)
                Button("Cancel", role: .cancel) {
                    passwordInput = ""
                    ownerPasswordInput = ""
                }
            } message: {
                Text("The password is used only for this export and is not saved.")
            }
            .fileExporter(
                isPresented: $isShowingExporter,
                document: exportDocument,
                contentType: .pdf,
                defaultFilename: exportName
            ) { result in
                guard case .success(let destinationURL) = result else {
                    pendingTransform = .none
                    passwordInput = ""
                    ownerPasswordInput = ""
                    return
                }
                let didStartAccess = destinationURL.startAccessingSecurityScopedResource()
                defer {
                    if didStartAccess { destinationURL.stopAccessingSecurityScopedResource() }
                }
                do {
                    switch pendingTransform {
                    case .none:
                        break
                    case .compress:
                        try BrowserPDFDocumentOperations.exportCompressedCopy(
                            document,
                            to: destinationURL,
                            overwriting: true
                        )
                    case .password(let user, let owner):
                        try BrowserPDFDocumentOperations.exportPasswordProtectedCopy(
                            document,
                            to: destinationURL,
                            userPassword: user,
                            ownerPassword: owner.isEmpty ? nil : owner,
                            overwriting: true
                        )
                    }
                } catch {
                    exportError = "The requested PDF export operation failed. Check the selected destination and try again."
                }
                pendingTransform = .none
                passwordInput = ""
                ownerPasswordInput = ""
            }
            .fileImporter(
                isPresented: $isSelectingMergePDF,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                do {
                        guard case .success(let url) = result else { return }
                    let didStartAccess = url.startAccessingSecurityScopedResource()
                    defer {
                        if didStartAccess { url.stopAccessingSecurityScopedResource() }
                    }
                    guard let additional = PDFDocument(url: url), !additional.isLocked,
                          additional.pageCount > 0 else {
                        exportError = "The selected PDF is invalid or password-protected."
                        return
                    }
                    let merged = try BrowserPDFDocumentOperations.merge([document, additional])
                    exportCopy(merged)
                    exportName = Self.editedFilename(suggestedName)
                } catch {
                    exportError = "The selected PDF could not be merged."
                }
            }
        }
    }

    private func rotate(_ degrees: Int) {
        do {
            try BrowserPDFDocumentOperations.rotatePage(in: document, at: pageNumber - 1, by: degrees)
            onMutation()
        } catch {
            exportError = "The page could not be rotated."
        }
    }

    private func move(by offset: Int) {
        let target = pageNumber - 1 + offset
        do {
            try BrowserPDFDocumentOperations.movePage(in: document, from: pageNumber - 1, to: target)
            pageNumber = target + 1
            onMutation()
        } catch {
            exportError = "The page could not be moved."
        }
    }

    private func addNote() {
        guard let page = document.page(at: pageNumber - 1) else { return }
        let bounds = page.bounds(for: .mediaBox).insetBy(dx: 24, dy: 24)
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = noteText
        #if canImport(UIKit)
        annotation.font = UIFont.systemFont(ofSize: 12)
        annotation.fontColor = .black
        #elseif canImport(AppKit)
        annotation.font = NSFont.systemFont(ofSize: 12)
        annotation.fontColor = .black
        #endif
        page.addAnnotation(annotation)
        noteText = ""
        onMutation()
    }

    private func addDrawing() {
        guard let page = document.page(at: pageNumber - 1) else { return }
        let bounds = page.bounds(for: .mediaBox)
        for stroke in drawingStrokes where stroke.count > 1 {
            let points = stroke.map {
                CGPoint(
                    x: bounds.minX + $0.x * bounds.width,
                    y: bounds.maxY - $0.y * bounds.height
                )
            }
            BrowserPDFDocumentOperations.addInkAnnotation(to: page, points: points)
        }
        drawingStrokes = []
        onMutation()
    }

    private func exportCopy(_ document: PDFDocument) {
        guard let data = document.dataRepresentation() else {
            exportError = "The edited PDF could not be exported."
            return
        }
        exportDocument = BrowserPDFFileDocument(data: data)
        pendingTransform = .none
        isShowingExporter = true
    }

    private func beginExport(transform: ExportTransform) {
        guard let data = document.dataRepresentation() else {
            exportError = "The edited PDF could not be exported."
            return
        }
        exportDocument = BrowserPDFFileDocument(data: data)
        pendingTransform = transform
        switch transform {
        case .none:
            exportName = Self.editedFilename(suggestedName)
        case .compress:
            exportName = Self.compressedFilename(suggestedName)
        case .password:
            exportName = Self.protectedFilename(suggestedName)
        }
        isShowingExporter = true
    }

    private static func editedFilename(_ title: String) -> String {
        let base = title.lowercased().hasSuffix(".pdf") ? String(title.dropLast(4)) : title
        return "\(base)_edited.pdf"
    }

    private static func protectedFilename(_ title: String) -> String {
        let base = title.lowercased().hasSuffix(".pdf") ? String(title.dropLast(4)) : title
        return "\(base)_protected.pdf"
    }

    private static func compressedFilename(_ title: String) -> String {
        let base = title.lowercased().hasSuffix(".pdf") ? String(title.dropLast(4)) : title
        return "\(base)_compressed.pdf"
    }

    private enum ExportTransform: Equatable {
        case none
        case compress
        case password(user: String, owner: String)
    }
}
#if canImport(UIKit) && canImport(Vision)
private struct BrowserPDFOCRView: View {
    let document: PDFDocument

    @State private var pageNumber = 1
    @State private var recognizedText = ""
    @State private var isRecognizing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Stepper(
                    "Page \(pageNumber) of \(max(1, document.pageCount))",
                    value: $pageNumber,
                    in: 1...max(1, document.pageCount)
                )
                .padding(.horizontal)
                if isRecognizing {
                    ProgressView("Recognizing text on device…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundColor(.secondary)
                }
                ScrollView {
                    Text(recognizedText.isEmpty ? "Recognized text will appear here." : recognizedText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                HStack {
                    Button("Recognize Page") { recognize() }
                        .disabled(isRecognizing)
                    Button("Copy Text") { UIPasteboard.general.string = recognizedText }
                        .disabled(recognizedText.isEmpty)
                }
                .padding(.bottom)
            }
            .navigationTitle("Scan OCR")
        }
        .onChange(of: pageNumber) { _ in recognizedText = "" }
    }

    private func recognize() {
        guard let page = document.page(at: pageNumber - 1) else { return }
        isRecognizing = true
        errorMessage = nil
        Task {
            do {
                recognizedText = try await BrowserPDFOCR.recognizeText(on: page)
                if recognizedText.isEmpty { errorMessage = "No text was recognized on this page." }
            } catch {
                errorMessage = "Text recognition failed on this page."
            }
            isRecognizing = false
        }
    }
}
#endif
#endif
#endif
