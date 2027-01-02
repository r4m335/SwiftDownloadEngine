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
    @State private var isShowingSignaturePad = false
    @State private var isShowingImageImporter = false
    @State private var isShowingOCR = false
    @State private var editHistory = PDFEditHistory()
    @State private var currentWorkingData: Data?
    @StateObject private var editorState = PDFCanvasEditorState()
    @State private var documentError: String?
    @State private var remotePDFData: Data?
    @State private var isLoadingRemotePDF = false
    @State private var isShowingPasswordPrompt = false
    @State private var passwordInput = ""
    @State private var passwordError: String?
    @State private var hasSelectedText = false
    @State private var isShowingSearchBar = false
    @State private var isFloatingControlsVisible = true
    @State private var isShowingTranslatedView = false
    #if canImport(PDFKit)
    @StateObject private var pdfTranslator = BrowserPDFTranslator()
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
        ZStack {
            pdfContentLayer
                .ignoresSafeArea()

            // Top floating chrome: small close button + single compact page indicator + optional Find in PDF bar
            VStack(spacing: 8) {
                topFloatingControls
                #if canImport(PDFKit)
                translationStatusBanner
                #endif
                if isShowingSearchBar {
                    floatingSearchBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let exportMessage {
                    Text(exportMessage)
                        .font(.caption.weight(.medium))
                        .foregroundColor(isShareError ? .red : .green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule()
                }
                if let err = editorState.errorBanner {
                    Text(err)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule()
                } else if let msg = editorState.statusBanner {
                    Text(msg)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule()
                }
                Spacer()
                #if canImport(PDFKit) && canImport(UIKit)
                if editorState.activeNewTextPlacement != nil {
                    inlineAddTextCard
                } else if editorState.activeTextEdit != nil {
                    inlineEditTextCard
                }
                if editorState.mode.isEditing {
                    floatingEditorToolbar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if isFloatingControlsVisible || isShowingSearchBar || hasSelectedText {
                    bottomFloatingToolbar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                #else
                if isFloatingControlsVisible || isShowingSearchBar || hasSelectedText {
                    bottomFloatingToolbar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                #endif
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        #if os(iOS)
        .statusBarHidden(!isFloatingControlsVisible && !isShowingSearchBar)
        #endif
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
        .sheet(isPresented: $isShowingSignaturePad) {
            BrowserPDFSignaturePadSheet { strokes in
                editorState.pendingSignatureStrokes = strokes
                editorState.mode = .placeSignature
                editorState.showStatus("Tap anywhere on the PDF to place your signature.")
            }
        }
        .fileImporter(
            isPresented: $isShowingImageImporter,
            allowedContentTypes: [.png, .jpeg],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                editorState.showError("Could not read selected image.")
                return
            }
            editorState.pendingImageData = data
            editorState.mode = .placeImage
            editorState.showStatus("Tap anywhere on the PDF to place the image.")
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
        #if canImport(PDFKit)
        .onChange(of: pdfTranslator.phase) { newPhase in
            if case .translating = newPhase {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isShowingTranslatedView = true
                }
            }
        }
        #endif
        .task(id: pdfURL.absoluteString) {
            await loadRemotePDFIfNeeded()
        }
        .onDisappear {
            cleanupTemporaryShareFile()
            #if canImport(PDFKit)
            pdfTranslator.cancel()
            pdfTranslator.unloadModel()
            #endif
        }
    }

    @ViewBuilder
    private var pdfContentLayer: some View {
        ZStack {
            #if canImport(PDFKit) && canImport(UIKit)
            if isShowingTranslatedView {
                translatedPageLayer
            } else if isLoadingRemotePDF {
                ProgressView("Loading PDF...")
                    .padding(16)
                    .liquidGlassCapsule()
            } else if let documentError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundColor(.orange)
                    Text(documentError)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            } else {
                BrowserPDFKitRepresentable(
                    url: pdfURL,
                    documentData: currentWorkingData ?? remotePDFData,
                    initialPage: initialPage,
                    initialZoomScale: initialZoomScale,
                    searchText: searchText,
                    currentMatchIndex: currentMatchIndex,
                    editorState: editorState,
                    onSelectionChanged: { hasSelection in
                        hasSelectedText = hasSelection
                        if hasSelection {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFloatingControlsVisible = true
                            }
                        }
                    },
                    onReady: { doc, view in
                        pdfDocument = doc
                        pdfView = view
                        if let doc {
                            totalPages = doc.pageCount
                            if currentWorkingData == nil {
                                currentWorkingData = remotePDFData ?? doc.dataRepresentation()
                            }
                            if doc.isLocked {
                                isShowingPasswordPrompt = true
                            } else if doc.pageCount == 0 {
                                documentError = "This PDF contains no readable pages."
                            }
                        } else if !isLoadingRemotePDF {
                            documentError = "Unable to open this PDF."
                        }
                    },
                    onPageChanged: { page, total, zoom in
                        currentPageNumber = page
                        totalPages = total
                        onReadingPositionChanged?(page, zoom)
                    },
                    onSearchMatchesUpdated: { count in
                        searchMatchesCount = count
                    },
                    onInkCommitted: { page, points, color, width, opacity in
                        captureUndoSnapshot(label: "Draw")
                        _ = PDFMarkupSelectionApplier.addInkAnnotation(
                            to: page,
                            points: points,
                            color: color,
                            lineWidth: width,
                            opacity: opacity
                        )
                        syncWorkingDataFromPDFView()
                    },
                    onAnnotationErased: { _, _ in
                        captureUndoSnapshot(label: "Erase")
                        syncWorkingDataFromPDFView()
                    },
                    onTapAddText: { pageIndex, pdfPoint in
                        editorState.activeTextEdit = nil
                        editorState.activeNewTextPlacement = PDFCanvasEditorState.NewTextPlacementRequest(
                            pageIndex: pageIndex,
                            pdfPoint: pdfPoint
                        )
                    },
                    onTapEditText: { pageIndex, pdfPoint in
                        handleDirectTapEditText(pageIndex: pageIndex, pdfPoint: pdfPoint)
                    },
                    onTapPlaceSignature: { page, pdfPoint in
                        guard let strokes = editorState.pendingSignatureStrokes else { return }
                        captureUndoSnapshot(label: "Place Signature")
                        _ = PDFMarkupSelectionApplier.placeSignatureAnnotation(
                            on: page,
                            centeredAt: pdfPoint,
                            normalizedStrokes: strokes
                        )
                        editorState.pendingSignatureStrokes = nil
                        editorState.mode = .reading
                        editorState.showStatus("Signature placed")
                        syncWorkingDataFromPDFView()
                    },
                    onTapPlaceImage: { pageIndex, pdfPoint in
                        handleDirectTapPlaceImage(pageIndex: pageIndex, pdfPoint: pdfPoint)
                    },
                    onDrawShapeFinished: { pageIndex, kind, rect in
                        handleDirectDrawShape(pageIndex: pageIndex, kind: kind, rect: rect)
                    }
                )
            }
            #elseif canImport(PDFKit) && canImport(AppKit)
            if isShowingTranslatedView {
                translatedPageLayer
            } else if isLoadingRemotePDF {
                ProgressView("Loading PDF...")
            } else if let documentError {
                Text(documentError)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding()
            } else {
                BrowserPDFKitAppKitRepresentable(
                    url: pdfURL,
                    documentData: remotePDFData,
                    initialPage: initialPage,
                    initialZoomScale: initialZoomScale,
                    searchText: searchText,
                    currentMatchIndex: currentMatchIndex,
                    onSelectionChanged: { hasSelection in
                        hasSelectedText = hasSelection
                    },
                    onReady: { doc, view in
                        pdfDocument = doc
                        pdfView = view
                        if let doc {
                            totalPages = doc.pageCount
                            if doc.isLocked {
                                isShowingPasswordPrompt = true
                            } else if doc.pageCount == 0 {
                                documentError = "This PDF contains no readable pages."
                            }
                        }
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
            Text("PDF preview is not supported on this platform.")
                .foregroundColor(.secondary)
                .padding()
            #endif
        }
    }

    private var topFloatingControls: some View {
        HStack {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 36, height: 36)
                    .liquidGlassCapsule()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close PDF")

            Spacer()

            if totalPages > 0 {
                Button(action: {
                    pageJumpText = "\(currentPageNumber)"
                    isShowingPageJump = true
                }) {
                    Text("Page \(currentPageNumber) of \(totalPages)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .liquidGlassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page \(currentPageNumber) of \(totalPages). Tap to jump to a page.")
            }
        }
    }

    private var floatingSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)

            TextField("Search in PDF", text: $searchText)
                .font(.subheadline)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                #endif

            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(searchMatchesCount > 0 ? "\((currentMatchIndex % searchMatchesCount) + 1)/\(searchMatchesCount)" : "0")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .monospacedDigit()

                Button(action: {
                    guard searchMatchesCount > 0 else { return }
                    currentMatchIndex = (currentMatchIndex - 1 + searchMatchesCount) % searchMatchesCount
                }) {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(searchMatchesCount == 0)
                .accessibilityLabel("Previous match")

                Button(action: {
                    guard searchMatchesCount > 0 else { return }
                    currentMatchIndex = (currentMatchIndex + 1) % searchMatchesCount
                }) {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(searchMatchesCount == 0)
                .accessibilityLabel("Next match")
            }

            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    searchText = ""
                    searchMatchesCount = 0
                    currentMatchIndex = 0
                    isShowingSearchBar = false
                }
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCapsule()
    }

    private var bottomFloatingToolbar: some View {
        HStack(spacing: 22) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isShowingSearchBar.toggle()
                    if !isShowingSearchBar {
                        searchText = ""
                        searchMatchesCount = 0
                        currentMatchIndex = 0
                    }
                }
            }) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search in PDF")

            Button(action: prepareShareTarget) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share PDF")

            Button(action: {
                #if canImport(PDFKit)
                if let data = currentWorkingData ?? remotePDFData ?? pdfDocument?.dataRepresentation() {
                    exportDocument = BrowserPDFFileDocument(data: data)
                    isShowingFileExporter = true
                }
                #else
                if let data = remotePDFData {
                    exportDocument = BrowserPDFFileDocument(data: data)
                    isShowingFileExporter = true
                }
                #endif
            }) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Save to Files")

            #if canImport(PDFKit)
            Button(action: {
                #if canImport(UIKit)
                withAnimation(.easeInOut(duration: 0.2)) {
                    editorState.clearBanners()
                    editorState.mode = .draw
                }
                #else
                isShowingPageTools = true
                #endif
            }) {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)
            .accessibilityLabel("Draw and annotate PDF")

            Menu {
                #if canImport(UIKit)
                Section("Edit Directly on PDF") {
                    if PDFiumEngine.isAvailable {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                editorState.mode = .editText
                                editorState.showStatus("Tap existing text on any page to edit it.")
                            }
                        }) {
                            Label("Edit PDF", systemImage: "square.and.pencil")
                        }
                        .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                editorState.mode = .addText
                                editorState.showStatus("Tap anywhere on any page to add text.")
                            }
                        }) {
                            Label("Add Text", systemImage: "textformat")
                        }
                        .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)

                        Button(action: { isShowingImageImporter = true }) {
                            Label("Insert Image", systemImage: "photo.badge.plus")
                        }
                        .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                editorState.mode = .insertShapeRect
                                editorState.showStatus("Drag on any page to draw a rectangle.")
                            }
                        }) {
                            Label("Insert Rectangle", systemImage: "rectangle")
                        }
                        .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                editorState.mode = .insertShapeLine
                                editorState.showStatus("Drag on any page to draw a line.")
                            }
                        }) {
                            Label("Insert Line", systemImage: "line.diagonal")
                        }
                        .disabled(pdfDocument == nil || pdfDocument?.isLocked == true)
                    }

                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            editorState.clearBanners()
                            editorState.mode = .highlight
                            editorState.showStatus("Drag across text to highlight, then tap Apply.")
                        }
                    }) {
                        Label("Annotate", systemImage: "highlighter")
                    }
                    .disabled(pdfDocument == nil)

                    Button(action: { isShowingSignaturePad = true }) {
                        Label("Add Signature", systemImage: "signature")
                    }
                    .disabled(pdfDocument == nil)
                }
                #endif

                Section("Edit & View") {
                    Button(action: {
                        guard let pdfDocument else { return }
                        if pdfTranslator.hasTranslations {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isShowingTranslatedView.toggle()
                            }
                        } else {
                            pdfTranslator.startTranslation(for: pdfDocument, currentPage: currentPageNumber)
                        }
                    }) {
                        Label(
                            isShowingTranslatedView ? "Show Original PDF" : (pdfTranslator.hasTranslations ? "Show Translation" : "Translate PDF"),
                            systemImage: isShowingTranslatedView ? "doc.text" : "globe"
                        )
                    }
                    .disabled(pdfDocument == nil)

                    if pdfTranslator.hasTranslations {
                        Button(role: .destructive, action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isShowingTranslatedView = false
                                pdfTranslator.reset()
                            }
                        }) {
                            Label("Clear Translation", systemImage: "xmark.circle")
                        }
                    }

                    Button(action: { isShowingPageTools = true }) {
                        Label("Add Signature & Page Tools", systemImage: "signature")
                    }
                    .disabled(pdfDocument == nil)

                    Button(action: { isShowingThumbnails = true }) {
                        Label("Thumbnails", systemImage: "square.grid.2x2")
                    }
                    .disabled(pdfDocument == nil)

                    Button(action: { isShowingOutline = true }) {
                        Label("Document Outline", systemImage: "list.bullet.indent")
                    }
                    .disabled(pdfDocument == nil)

                    Button(action: { isShowingDocumentInfo = true }) {
                        Label("Document Info", systemImage: "info.circle")
                    }
                    .disabled(pdfDocument == nil)

                    #if canImport(Vision) && canImport(UIKit)
                    Button(action: { isShowingOCR = true }) {
                        Label("Recognize Scanned Text", systemImage: "doc.text.viewfinder")
                    }
                    .disabled(pdfDocument == nil)
                    #endif
                }

                Section("Display") {
                    #if canImport(UIKit)
                    Button(action: {
                        guard let pdfView else { return }
                        pdfView.usePageViewController(true, withViewOptions: nil)
                        pdfView.displayMode = .singlePage
                        pdfView.displayDirection = .horizontal
                    }) {
                        Label("Single Page Mode", systemImage: "book")
                    }
                    Button(action: {
                        guard let pdfView else { return }
                        pdfView.usePageViewController(false, withViewOptions: nil)
                        pdfView.displayMode = .singlePageContinuous
                        pdfView.displayDirection = .vertical
                    }) {
                        Label("Continuous Pages", systemImage: "doc.richtext")
                    }
                    #else
                    Button(action: {
                        pdfView?.displayMode = .singlePage
                        pdfView?.displayDirection = .horizontal
                    }) {
                        Label("Single Page Mode", systemImage: "book")
                    }
                    Button(action: {
                        pdfView?.displayMode = .singlePageContinuous
                        pdfView?.displayDirection = .vertical
                    }) {
                        Label("Continuous Pages", systemImage: "doc.richtext")
                    }
                    #endif
                    Button(action: {
                        pdfView?.autoScales = true
                    }) {
                        Label("Fit to Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }

                if pdfDocument?.isLocked == true {
                    Section {
                        Button(action: { isShowingPasswordPrompt = true }) {
                            Label("Unlock PDF", systemImage: "lock.open")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("More PDF options")
            #endif
        }
        .foregroundColor(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .liquidGlassCapsule()
    }

    #if canImport(PDFKit) && canImport(UIKit)
    private var floatingEditorToolbar: some View {
        VStack(spacing: 8) {
            if editorState.mode == .draw {
                HStack(spacing: 12) {
                    ForEach([Color.blue, .red, .black, .green, .orange], id: \.self) { color in
                        Button {
                            editorState.strokeColor = color
                        } label: {
                            Circle()
                                .fill(color)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: editorState.strokeColor == color ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Slider(value: $editorState.strokeWidth, in: 1...14, step: 0.5)
                        .frame(width: 84)
                    Text("\(Int(editorState.strokeWidth))pt")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .liquidGlassCapsule()
            } else if editorState.mode.isMarkupSelection {
                HStack(spacing: 10) {
                    ForEach([Color.yellow, .green, .blue, .pink, .orange], id: \.self) { color in
                        Button {
                            editorState.highlightColor = color
                        } label: {
                            Circle()
                                .fill(color)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: editorState.highlightColor == color ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    if hasSelectedText {
                        Button {
                            applyLineMarkupFromCurrentSelection()
                        } label: {
                            Text("Apply \(editorState.mode.displayTitle)")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .liquidGlassCapsule()
            }

            HStack(spacing: 14) {
                Button("Done") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        editorState.activeNewTextPlacement = nil
                        editorState.activeTextEdit = nil
                        editorState.pendingSignatureStrokes = nil
                        editorState.pendingImageData = nil
                        editorState.clearBanners()
                        editorState.mode = .reading
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.accentColor)

                editorToolButton(.pan, icon: "hand.draw", label: "Pan")
                editorToolButton(.highlight, icon: "highlighter", label: "Highlight")
                editorToolButton(.draw, icon: "pencil.tip", label: "Draw")
                editorToolButton(.underline, icon: "underline", label: "Underline")
                editorToolButton(.strikeout, icon: "strikethrough", label: "Strikeout")
                editorToolButton(.erase, icon: "eraser", label: "Erase")

                Divider().frame(height: 20)

                Button { performUndo() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(.plain)
                .disabled(!editHistory.canUndo)
                .accessibilityLabel("Undo")

                Button { performRedo() } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(.plain)
                .disabled(!editHistory.canRedo)
                .accessibilityLabel("Redo")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .liquidGlassCapsule()
        }
    }

    private func editorToolButton(_ tool: PDFCanvasMode, icon: String, label: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                editorState.mode = tool
                editorState.clearBanners()
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(editorState.mode == tool ? .white : .primary)
                .frame(width: 30, height: 30)
                .background(
                    editorState.mode == tool ? Color.accentColor : Color.clear,
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var inlineAddTextCard: some View {
        let placement = editorState.activeNewTextPlacement
        return VStack(spacing: 8) {
            HStack {
                Text("Add Text on Page \((placement?.pageIndex ?? 0) + 1)")
                    .font(.caption.weight(.bold))
                Spacer()
                ColorPicker("", selection: $editorState.textColor).labelsHidden()
                Button("Cancel") { editorState.activeNewTextPlacement = nil }
                    .font(.caption)
            }
            TextField(
                "Type text…",
                text: Binding(
                    get: { editorState.activeNewTextPlacement?.text ?? "" },
                    set: { editorState.activeNewTextPlacement?.text = $0 }
                )
            )
            .font(.subheadline)
            .padding(8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Picker("Font", selection: $editorState.textFontName) {
                    ForEach(PDFiumTextEditor.supportedStandardFonts, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                Spacer()
                Stepper("\(Int(editorState.textFontSize))pt", value: $editorState.textFontSize, in: 8...72, step: 2)
                    .font(.caption)
                Button("Place") {
                    commitInlineAddText()
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor, in: Capsule())
                .disabled((editorState.activeNewTextPlacement?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty)
            }
        }
        .padding(12)
        .modifier(PDFToolsGlassCardModifier())
    }

    private var inlineEditTextCard: some View {
        let req = editorState.activeTextEdit
        return VStack(spacing: 8) {
            HStack {
                Text("Edit Text (Page \((req?.pageIndex ?? 0) + 1))")
                    .font(.caption.weight(.bold))
                Spacer()
                Button("Cancel") { editorState.activeTextEdit = nil }
                    .font(.caption)
            }
            TextField(
                "Updated text",
                text: Binding(
                    get: { editorState.activeTextEdit?.text ?? "" },
                    set: { editorState.activeTextEdit?.text = $0 }
                )
            )
            .font(.subheadline)
            .padding(8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(req?.fontName ?? "Original font preserved")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Apply") {
                    commitInlineEditText()
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor, in: Capsule())
            }
        }
        .padding(12)
        .modifier(PDFToolsGlassCardModifier())
    }

    private func applyLineMarkupFromCurrentSelection() {
        guard let pdfView, let selection = pdfView.currentSelection else { return }
        captureUndoSnapshot(label: editorState.mode.displayTitle)
        let count = PDFMarkupSelectionApplier.apply(
            selection: selection,
            mode: editorState.mode,
            color: UIColor(editorState.highlightColor)
        )
        pdfView.clearSelection()
        hasSelectedText = false
        if count > 0 {
            editorState.showStatus("\(editorState.mode.displayTitle) applied")
            syncWorkingDataFromPDFView()
        }
    }

    private func captureUndoSnapshot(label: String) {
        if let data = currentWorkingData ?? pdfDocument?.dataRepresentation() {
            editHistory.recordBeforeEdit(label: label, previousData: data)
        }
    }

    private func syncWorkingDataFromPDFView() {
        if let data = pdfView?.document?.dataRepresentation() {
            currentWorkingData = data
            remotePDFData = data
        }
    }

    private func reloadPDFViewPreservingPosition(with data: Data) {
        currentWorkingData = data
        remotePDFData = data
        guard let reloaded = PDFDocument(data: data) else { return }
        let zoom = pdfView?.scaleFactor
        let targetIdx = min(max(currentPageNumber - 1, 0), max(0, reloaded.pageCount - 1))
        pdfDocument = reloaded
        pdfView?.document = reloaded
        totalPages = reloaded.pageCount
        if let page = reloaded.page(at: targetIdx) {
            pdfView?.go(to: page)
        }
        if let zoom, zoom.isFinite, zoom > 0 {
            pdfView?.scaleFactor = zoom
        }
    }

    private func performUndo() {
        guard let current = currentWorkingData ?? pdfDocument?.dataRepresentation(),
              let previous = editHistory.undo(currentData: current) else { return }
        reloadPDFViewPreservingPosition(with: previous.data)
        editorState.showStatus("Undid \(previous.label)")
    }

    private func performRedo() {
        guard let current = currentWorkingData ?? pdfDocument?.dataRepresentation(),
              let next = editHistory.redo(currentData: current) else { return }
        reloadPDFViewPreservingPosition(with: next.data)
        editorState.showStatus("Redid \(next.label)")
    }

    private func handleDirectTapEditText(pageIndex: Int, pdfPoint: CGPoint) {
        guard PDFiumEngine.isAvailable,
              let data = currentWorkingData ?? pdfDocument?.dataRepresentation() else { return }
        do {
            let objects = try PDFiumTextEditor.textObjects(in: data, pageIndex: pageIndex)
            guard !objects.isEmpty else {
                editorState.showError("No editable text objects on page \(pageIndex + 1).")
                return
            }
            let x = Double(pdfPoint.x)
            let y = Double(pdfPoint.y)
            let hit = objects.first { obj in
                x >= obj.bounds.left - 8 && x <= obj.bounds.right + 8 &&
                y >= obj.bounds.bottom - 8 && y <= obj.bounds.top + 8
            }
            guard let target = hit, target.isEditable else {
                editorState.showError("Tap directly on an editable text line.")
                return
            }
            editorState.activeNewTextPlacement = nil
            editorState.activeTextEdit = PDFCanvasEditorState.InlineTextEditRequest(
                pageIndex: pageIndex,
                objectIndex: target.id,
                text: target.text,
                fontName: target.fontName,
                fontSize: target.fontSize
            )
        } catch {
            editorState.showError(error.localizedDescription)
        }
    }

    private func commitInlineEditText() {
        guard let req = editorState.activeTextEdit,
              let data = currentWorkingData ?? pdfDocument?.dataRepresentation() else { return }
        do {
            let updated = try PDFiumTextEditor.updateTextObject(
                in: data,
                pageIndex: req.pageIndex,
                objectIndex: req.objectIndex,
                newText: req.text
            )
            editHistory.recordBeforeEdit(label: "Edit Text", previousData: data)
            reloadPDFViewPreservingPosition(with: updated)
            editorState.activeTextEdit = nil
            editorState.showStatus("Text updated")
        } catch {
            editorState.showError(error.localizedDescription)
        }
    }

    private func commitInlineAddText() {
        guard let req = editorState.activeNewTextPlacement,
              let data = currentWorkingData ?? pdfDocument?.dataRepresentation() else { return }
        let uiColor = UIColor(editorState.textColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let color = PDFRGBAColor(
            red: UInt8(max(0, min(255, Int(r * 255)))),
            green: UInt8(max(0, min(255, Int(g * 255)))),
            blue: UInt8(max(0, min(255, Int(b * 255)))),
            alpha: UInt8(max(0, min(255, Int(a * 255))))
        )
        do {
            let updated = try PDFiumTextEditor.addText(
                in: data,
                pageIndex: req.pageIndex,
                text: req.text,
                x: Double(req.pdfPoint.x),
                y: Double(req.pdfPoint.y),
                fontName: editorState.textFontName,
                fontSize: editorState.textFontSize,
                color: color
            )
            editHistory.recordBeforeEdit(label: "Add Text", previousData: data)
            reloadPDFViewPreservingPosition(with: updated)
            editorState.activeNewTextPlacement = nil
            editorState.showStatus("Text added on page \(req.pageIndex + 1)")
        } catch {
            editorState.showError(error.localizedDescription)
        }
    }

    private func handleDirectTapPlaceImage(pageIndex: Int, pdfPoint: CGPoint) {
        guard let imageData = editorState.pendingImageData,
              let data = currentWorkingData ?? pdfDocument?.dataRepresentation() else { return }
        let halfW: Double = 90
        let halfH: Double = 68
        let rect = PDFRect(
            left: Double(pdfPoint.x) - halfW,
            bottom: Double(pdfPoint.y) - halfH,
            right: Double(pdfPoint.x) + halfW,
            top: Double(pdfPoint.y) + halfH
        )
        do {
            let updated = try PDFiumImageEditor.insertImage(
                in: data,
                pageIndex: pageIndex,
                imageData: imageData,
                targetRect: rect
            )
            editHistory.recordBeforeEdit(label: "Insert Image", previousData: data)
            reloadPDFViewPreservingPosition(with: updated)
            editorState.pendingImageData = nil
            editorState.mode = .reading
            editorState.showStatus("Image inserted on page \(pageIndex + 1)")
        } catch {
            editorState.showError(error.localizedDescription)
        }
    }

    private func handleDirectDrawShape(pageIndex: Int, kind: PDFShapeKind, rect: PDFRect) {
        guard let data = currentWorkingData ?? pdfDocument?.dataRepresentation() else { return }
        let uiColor = UIColor(editorState.strokeColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let color = PDFRGBAColor(
            red: UInt8(max(0, min(255, Int(r * 255)))),
            green: UInt8(max(0, min(255, Int(g * 255)))),
            blue: UInt8(max(0, min(255, Int(b * 255)))),
            alpha: UInt8(max(0, min(255, Int(a * 255))))
        )
        do {
            let updated = try PDFiumObjectEditor.addShape(
                in: data,
                pageIndex: pageIndex,
                spec: PDFShapeSpec(kind: kind, rect: rect, strokeColor: color, strokeWidth: editorState.strokeWidth)
            )
            editHistory.recordBeforeEdit(label: kind == .rectangle ? "Add Rectangle" : "Add Line", previousData: data)
            reloadPDFViewPreservingPosition(with: updated)
            editorState.showStatus(kind == .rectangle ? "Rectangle added" : "Line added")
        } catch {
            editorState.showError(error.localizedDescription)
        }
    }
    #endif

    #if canImport(PDFKit)
    @ViewBuilder
    private var translationStatusBanner: some View {
        switch pdfTranslator.phase {
        case .idle:
            EmptyView()

        case .detectingLanguage:
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.8)
                Text("Detecting language…")
                    .font(.caption.weight(.medium))
                Button("Cancel") {
                    pdfTranslator.cancel()
                    isShowingTranslatedView = false
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liquidGlassCapsule()

        case .needsModelDownload(_, let displayName, let formattedSize):
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                    .font(.subheadline)
                    .foregroundColor(.accentColor)
                Text("\(displayName) model (\(formattedSize))")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Button("Download") {
                    if let pdfDocument {
                        pdfTranslator.downloadModelAndTranslate(document: pdfDocument, currentPage: currentPageNumber)
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundColor(.accentColor)
                Button {
                    pdfTranslator.reset()
                    isShowingTranslatedView = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liquidGlassCapsule()

        case .downloadingModel(_, let displayName):
            HStack(spacing: 10) {
                ProgressView(value: pdfTranslator.downloadProgress)
                    .frame(width: 72)
                Text("Downloading \(displayName)…")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Button("Cancel") {
                    pdfTranslator.cancel()
                    isShowingTranslatedView = false
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .liquidGlassCapsule()

        case .translating:
            HStack(spacing: 10) {
                translationModeTogglePill
                Text("\(pdfTranslator.completedPageCount)/\(max(1, pdfTranslator.totalPageCount))")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                ProgressView()
                    .scaleEffect(0.75)
                Button("Cancel") {
                    pdfTranslator.cancel()
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .liquidGlassCapsule()

        case .completed:
            HStack(spacing: 10) {
                translationModeTogglePill
                if let lang = pdfTranslator.detectedLanguage?.displayName {
                    Text("\(lang) → EN")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isShowingTranslatedView = false
                        pdfTranslator.reset()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss translation")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .liquidGlassCapsule()

        case .alreadyEnglish, .unsupportedLanguage, .lockedDocument, .noTextFound, .failed:
            if let message = pdfTranslator.statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text(message)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                    Button {
                        pdfTranslator.reset()
                        isShowingTranslatedView = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .liquidGlassCapsule()
            }
        }
    }

    private var translationModeTogglePill: some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isShowingTranslatedView = false
                }
            } label: {
                Text("Original")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(!isShowingTranslatedView ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        !isShowingTranslatedView ? Color.primary.opacity(0.14) : Color.clear,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isShowingTranslatedView = true
                }
            } label: {
                Text("Translated")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(isShowingTranslatedView ? .primary : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        isShowingTranslatedView ? Color.accentColor.opacity(0.22) : Color.clear,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var translatedPageLayer: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Page \(currentPageNumber) of \(max(1, totalPages))")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.secondary)
                        if pdfTranslator.ocrUsedPages.contains(currentPageNumber) {
                            Text("OCR")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        if let lang = pdfTranslator.detectedLanguage?.displayName {
                            Text("Translated from \(lang)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let text = pdfTranslator.translatedPages[currentPageNumber] {
                        if text.isEmpty {
                            Text("No readable text was found on this page.")
                                .font(.body)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 24)
                        } else {
                            Text(text)
                                .font(.body)
                                .foregroundColor(.primary)
                                .lineSpacing(6)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if pdfTranslator.isBusy {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Translating page \(currentPageNumber)…")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        Text("Switch back to Original or start translation to read this page in English.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 24)
                    }

                    if totalPages > 1 {
                        HStack {
                            Button {
                                navigateTranslatedPage(to: currentPageNumber - 1)
                            } label: {
                                Label("Previous", systemImage: "chevron.left")
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .liquidGlassCapsule()
                            }
                            .buttonStyle(.plain)
                            .disabled(currentPageNumber <= 1)

                            Spacer()

                            Button {
                                navigateTranslatedPage(to: currentPageNumber + 1)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("Next")
                                    Image(systemName: "chevron.right")
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule()
                            }
                            .buttonStyle(.plain)
                            .disabled(currentPageNumber >= totalPages)
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 110)
                .padding(.bottom, 100)
            }
        }
        .onChange(of: currentPageNumber) { newPage in
            if isShowingTranslatedView, let pdfDocument {
                pdfTranslator.translatePageIfNeeded(newPage, in: pdfDocument)
            }
        }
    }

    private func navigateTranslatedPage(to targetPage: Int) {
        let clamped = min(max(targetPage, 1), max(1, totalPages))
        currentPageNumber = clamped
        if let pdfDocument, let page = pdfDocument.page(at: clamped - 1) {
            pdfView?.go(to: page)
            onReadingPositionChanged?(clamped, pdfView.map { Double($0.scaleFactor) })
            pdfTranslator.translatePageIfNeeded(clamped, in: pdfDocument)
        }
    }
    #endif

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
private final class PDFCanvasHostView: UIView {
    let pdfView = PDFView()
    let canvasOverlay = BrowserPDFInteractiveCanvasView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        canvasOverlay.translatesAutoresizingMaskIntoConstraints = false
        canvasOverlay.pdfView = pdfView
        addSubview(pdfView)
        addSubview(canvasOverlay)
        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvasOverlay.topAnchor.constraint(equalTo: topAnchor),
            canvasOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            canvasOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvasOverlay.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct BrowserPDFKitRepresentable: UIViewRepresentable {
    let url: URL
    let documentData: Data?
    let initialPage: Int
    let initialZoomScale: Double?
    let searchText: String
    let currentMatchIndex: Int
    @ObservedObject var editorState: PDFCanvasEditorState
    let onSelectionChanged: (Bool) -> Void
    let onReady: (PDFDocument?, PDFView) -> Void
    let onPageChanged: (Int, Int, Double?) -> Void
    let onSearchMatchesUpdated: (Int) -> Void
    let onInkCommitted: (PDFPage, [CGPoint], UIColor, CGFloat, CGFloat) -> Void
    let onAnnotationErased: (PDFPage, PDFAnnotation) -> Void
    let onTapAddText: (Int, CGPoint) -> Void
    let onTapEditText: (Int, CGPoint) -> Void
    let onTapPlaceSignature: (PDFPage, CGPoint) -> Void
    let onTapPlaceImage: (Int, CGPoint) -> Void
    let onDrawShapeFinished: (Int, PDFShapeKind, PDFRect) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady, onPageChanged: onPageChanged, onSelectionChanged: onSelectionChanged)
    }

    func makeUIView(context: Context) -> PDFCanvasHostView {
        let host = PDFCanvasHostView()
        let pdfView = host.pdfView
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.document = documentData.flatMap { PDFDocument(data: $0) } ?? PDFDocument(url: url)
        context.coordinator.pdfView = pdfView
        context.coordinator.loadedURL = url
        context.coordinator.loadedRemoteDocument = documentData != nil
        context.coordinator.onSearchMatchesUpdated = onSearchMatchesUpdated
        configureCanvas(host.canvasOverlay)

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
        return host
    }

    func updateUIView(_ host: PDFCanvasHostView, context: Context) {
        let pdfView = host.pdfView
        configureCanvas(host.canvasOverlay)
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

    private func configureCanvas(_ canvas: BrowserPDFInteractiveCanvasView) {
        canvas.mode = editorState.mode
        canvas.strokeColor = UIColor(editorState.strokeColor)
        canvas.strokeWidth = CGFloat(editorState.strokeWidth)
        canvas.strokeOpacity = CGFloat(editorState.strokeOpacity)
        canvas.onInkCommitted = onInkCommitted
        canvas.onAnnotationErased = onAnnotationErased
        canvas.onTapAddText = onTapAddText
        canvas.onTapEditText = onTapEditText
        canvas.onTapPlaceSignature = onTapPlaceSignature
        canvas.onTapPlaceImage = onTapPlaceImage
        canvas.onDrawShapeFinished = onDrawShapeFinished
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
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let root = document?.outlineRoot {
                            ForEach(0..<root.numberOfChildren, id: \.self) { index in
                                if let child = root.child(at: index) {
                                    outlineRow(child, depth: 0)
                                }
                            }
                        } else {
                            Text("This document has no outline.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 20)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(PDFToolsGlassCardModifier())
                    .padding(16)
                }
            }
            .navigationTitle("Document Outline")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func outlineRow(_ node: PDFOutline, depth: Int) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 6) {
                if let destination = node.destination {
                    Button { onSelect(destination) } label: {
                        Text(node.label ?? "Section")
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .padding(.leading, CGFloat(depth) * 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(node.label ?? "Section")
                        .font(.subheadline.weight(.semibold))
                        .padding(.leading, CGFloat(depth) * 14)
                }
                ForEach(0..<node.numberOfChildren, id: \.self) { index in
                    if let child = node.child(at: index) { outlineRow(child, depth: depth + 1) }
                }
            }
        )
    }
}

private struct BrowserPDFDocumentInfoView: View {
    let document: PDFDocument?
    let url: URL

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 12) {
                        infoRow("Pages", "\(document?.pageCount ?? 0)")
                        if let attributes = document?.documentAttributes {
                            if let title = attributes[PDFDocumentAttribute.titleAttribute] as? String {
                                Divider().opacity(0.5)
                                infoRow("Title", title)
                            }
                            if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String {
                                Divider().opacity(0.5)
                                infoRow("Author", author)
                            }
                            if let subject = attributes[PDFDocumentAttribute.subjectAttribute] as? String {
                                Divider().opacity(0.5)
                                infoRow("Subject", subject)
                            }
                            if let creator = attributes[PDFDocumentAttribute.creatorAttribute] as? String {
                                Divider().opacity(0.5)
                                infoRow("Creator", creator)
                            }
                        }
                        Divider().opacity(0.5)
                        infoRow("File", url.lastPathComponent)
                        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                            Divider().opacity(0.5)
                            infoRow("Size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        }
                    }
                    .padding(16)
                    .modifier(PDFToolsGlassCardModifier())
                    .padding(16)
                }
            }
            .navigationTitle("Document Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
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

    private var pageOperationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PAGE OPERATIONS")
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)

            Stepper("Page \(pageNumber) of \(document.pageCount)", value: $pageNumber, in: 1...max(1, document.pageCount))
                .font(.subheadline.weight(.medium))

            HStack(spacing: 10) {
                Button { rotate(-90) } label: {
                    Label("Rotate Left", systemImage: "rotate.left")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)

                Button { rotate(90) } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button { move(by: -1) } label: {
                    Text("Move Earlier")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(pageNumber <= 1)

                Button { move(by: 1) } label: {
                    Text("Move Later")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(pageNumber >= document.pageCount)
            }

            Button(role: .destructive) {
                isShowingDeleteConfirmation = true
            } label: {
                Label("Delete Page", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.red.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(document.pageCount <= 1)
        }
        .padding(16)
        .modifier(PDFToolsGlassCardModifier())
    }

    private var addNoteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ADD NOTE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.orange)

            TextField("Note text", text: $noteText)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button { addNote() } label: {
                Text("Add Note to This Page")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? Color.accentColor.opacity(0.45)
                            : Color.accentColor,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
        .modifier(PDFToolsGlassCardModifier())
    }

    private var drawingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FREEHAND OR SIGNATURE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.purple)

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
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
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

            HStack(spacing: 10) {
                Button {
                    drawingStrokes = []
                    activeStrokeIndex = nil
                } label: {
                    Text("Clear")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)

                Button { addDrawing() } label: {
                    Text("Add Drawing to Page")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            drawingStrokes.allSatisfy { $0.count < 2 }
                                ? Color.accentColor.opacity(0.45)
                                : Color.accentColor,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(drawingStrokes.allSatisfy { $0.count < 2 })
            }
        }
        .padding(16)
        .modifier(PDFToolsGlassCardModifier())
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("EXPORT")
                .font(.caption2.weight(.bold))
                .foregroundColor(.green)

            exportActionButton("Save Edited Copy to Files", systemImage: "folder.badge.plus") {
                exportCopy(document)
                exportName = Self.editedFilename(suggestedName)
            }
            Divider().opacity(0.5)
            exportActionButton("Export This Page", systemImage: "doc.on.doc") {
                guard let extracted = try? BrowserPDFDocumentOperations.extractPages(
                    from: document,
                    at: IndexSet(integer: pageNumber - 1)
                ) else { return }
                exportCopy(extracted)
                exportName = "Page_\(pageNumber).pdf"
            }
            Divider().opacity(0.5)
            exportActionButton("Merge Another PDF", systemImage: "plus.rectangle.on.rectangle") {
                isSelectingMergePDF = true
            }
            Divider().opacity(0.5)
            exportActionButton("Compress PDF Copy", systemImage: "arrow.down.right.and.arrow.up.left") {
                beginExport(transform: .compress)
            }
            Divider().opacity(0.5)
            exportActionButton("Password-Protect Copy", systemImage: "lock.fill") {
                isShowingPasswordPrompt = true
            }
        }
        .padding(16)
        .modifier(PDFToolsGlassCardModifier())
    }

    private func exportActionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        pageOperationsSection
                        addNoteSection
                        drawingSection
                        exportSection
                    }
                    .padding(16)
                }
            }
            .navigationTitle("PDF Page Tools")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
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
                    guard case .success(let urls) = result, let url = urls.first else { return }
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

private struct PDFToolsGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
