#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
#if canImport(WebKit)
import WebKit
#endif

public struct BrowserPDFExportSheet: View {
    @ObservedObject var manager: BrowserPDFExportManager
    public let pageTitle: String
    public let sourceURL: URL?
    public let readerArticle: BrowserReaderArticle?
    public let readerSettings: BrowserReaderSettings
    #if canImport(WebKit)
    public let webViewProvider: () -> WKWebView?
    #endif
    public var onImportToDownloads: ((URL, String) async throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var isShowingPreview: Bool = false
    @State private var previewTarget: IdentifiablePDFURL?
    @State private var isShowingShareSheet: Bool = false
    @State private var shareTargetURL: URL?
    @State private var isShowingFileExporter: Bool = false
    @State private var exportDocument: BrowserPDFFileDocument?
    @State private var exportDefaultFilename: String = "Webpage.pdf"
    @State private var isShowingSavedLibrary: Bool = false
    @State private var isShowingPDFLibrary: Bool = false
    @State private var importedMessage: String?
    @State private var importError: String?
    @State private var isImportingToDownloads = false

    #if canImport(WebKit)
    public init(
        manager: BrowserPDFExportManager,
        pageTitle: String,
        sourceURL: URL?,
        readerArticle: BrowserReaderArticle?,
        readerSettings: BrowserReaderSettings,
        webViewProvider: @escaping () -> WKWebView?,
        onImportToDownloads: ((URL, String) async throws -> Void)? = nil
    ) {
        self.manager = manager
        self.pageTitle = pageTitle
        self.sourceURL = sourceURL
        self.readerArticle = readerArticle
        self.readerSettings = readerSettings
        self.webViewProvider = webViewProvider
        self.onImportToDownloads = onImportToDownloads
    }
    #else
    public init(
        manager: BrowserPDFExportManager,
        pageTitle: String,
        sourceURL: URL?,
        readerArticle: BrowserReaderArticle?,
        readerSettings: BrowserReaderSettings,
        onImportToDownloads: ((URL, String) async throws -> Void)? = nil
    ) {
        self.manager = manager
        self.pageTitle = pageTitle
        self.sourceURL = sourceURL
        self.readerArticle = readerArticle
        self.readerSettings = readerSettings
        self.onImportToDownloads = onImportToDownloads
    }
    #endif

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Webpage Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text("WEBPAGE")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.accentColor)
                            Text(pageTitle.isEmpty ? "Untitled Webpage" : pageTitle)
                                .font(.headline)
                                .lineLimit(2)
                            if let sourceURL {
                                Text(sourceURL.absoluteString)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                            }
                            TextField("Filename", text: $manager.desiredFilename)
                                .font(.subheadline)
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(PDFExportGlassCardModifier())

                        // Export Format & Layout Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text("EXPORT FORMAT & LAYOUT")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.blue)

                            if readerArticle != nil {
                                HStack {
                                    Text("Export Mode").font(.subheadline.weight(.medium))
                                    Spacer()
                                    Picker("Export Mode", selection: $manager.configuration.exportMode) {
                                        ForEach(BrowserPDFExportMode.allCases) { mode in
                                            Text(mode.rawValue).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.menu).labelsHidden()
                                }
                                Divider().opacity(0.5)
                            }

                            HStack {
                                Text("Page Size").font(.subheadline.weight(.medium))
                                Spacer()
                                Picker("Page Size", selection: $manager.configuration.pageSize) {
                                    ForEach(BrowserPDFPageSize.allCases) { size in
                                        Text(size.rawValue).tag(size)
                                    }
                                }
                                .pickerStyle(.menu).labelsHidden()
                            }
                            Divider().opacity(0.5)

                            HStack {
                                Text("Orientation").font(.subheadline.weight(.medium))
                                Spacer()
                                Picker("Orientation", selection: $manager.configuration.orientation) {
                                    ForEach(BrowserPDFOrientation.allCases) { orientation in
                                        Text(orientation.rawValue).tag(orientation)
                                    }
                                }
                                .pickerStyle(.menu).labelsHidden()
                            }
                            Divider().opacity(0.5)

                            HStack {
                                Text("Margins").font(.subheadline.weight(.medium))
                                Spacer()
                                Picker("Margins", selection: $manager.configuration.margins) {
                                    ForEach(BrowserPDFMarginPreset.allCases) { margin in
                                        Text(margin.rawValue).tag(margin)
                                    }
                                }
                                .pickerStyle(.menu).labelsHidden()
                            }
                        }
                        .padding(16)
                        .modifier(PDFExportGlassCardModifier())

                        // Content Options Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text("CONTENT OPTIONS")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.purple)

                            Toggle("Include Background Graphics", isOn: $manager.configuration.includeBackgroundGraphics)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle("Include Images", isOn: $manager.configuration.includeImages)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle("Include Hyperlinks", isOn: $manager.configuration.includeHyperlinks)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle("Include Title & Source URL Header", isOn: $manager.configuration.includeTitleAndURLHeader)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle("Include Capture Date", isOn: $manager.configuration.includeCaptureDate)
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(16)
                        .modifier(PDFExportGlassCardModifier())

                        statusAndActionSection

                        // Documents Card
                        VStack(spacing: 12) {
                            if !manager.savedRecords.isEmpty {
                                Button {
                                    isShowingSavedLibrary = true
                                } label: {
                                    HStack {
                                        Label("Saved PDFs", systemImage: "doc.on.doc")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        Text("\(manager.savedRecords.count)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.secondary.opacity(0.6))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider().opacity(0.5)
                            }

                            Button {
                                isShowingPDFLibrary = true
                            } label: {
                                HStack {
                                    Label("Open PDF Library", systemImage: "books.vertical")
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
                        .padding(16)
                        .modifier(PDFExportGlassCardModifier())
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Save Webpage as PDF")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(item: $previewTarget) { target in
            BrowserPDFPreviewView(pdfURL: target.url, title: target.title)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let shareTargetURL {
                BrowserShareSheet(items: [shareTargetURL])
            }
        }
        .sheet(isPresented: $isShowingSavedLibrary) {
            BrowserPDFSavedListView(
                manager: manager,
                onPreview: { record in
                    let url = manager.storage.fileURL(for: record)
                    isShowingSavedLibrary = false
                    previewTarget = IdentifiablePDFURL(url: url, title: record.filename)
                }
            )
        }
        .sheet(isPresented: $isShowingPDFLibrary) {
            BrowserPDFLibraryView(
                store: manager.libraryStore,
                createdPDFDirectory: manager.storage.directoryURL
            )
        }
        .fileExporter(
            isPresented: $isShowingFileExporter,
            document: exportDocument,
            contentType: .pdf,
            defaultFilename: exportDefaultFilename
        ) { _ in }
        .alert("Import Failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "The PDF could not be added to Downloads.")
        }
    }

    @ViewBuilder
    private var statusAndActionSection: some View {
        switch manager.state {
        case .idle:
            Button {
                startGeneration()
            } label: {
                HStack {
                    Spacer()
                    Label("Generate PDF", systemImage: "doc.richtext")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .foregroundColor(.white)
                .padding(.vertical, 13)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)

        case .preparing, .rendering, .saving:
            HStack(spacing: 12) {
                ProgressView()
                Text(manager.state.statusMessage ?? "Generating PDF...")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(16)
            .modifier(PDFExportGlassCardModifier())

        case .ready(let record, let fileURL):
            VStack(alignment: .leading, spacing: 12) {
                Text("PDF READY")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.green)

                HStack {
                    Text(record.filename)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: record.fileSizeBytes, countStyle: .file))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let importedMessage {
                    Text(importedMessage)
                        .font(.caption)
                        .foregroundColor(.green)
                }

                Button {
                    previewTarget = IdentifiablePDFURL(url: fileURL, title: record.filename)
                } label: {
                    Label("Preview", systemImage: "eye")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)

                HStack(spacing: 10) {
                    Button {
                        shareTargetURL = fileURL
                        isShowingShareSheet = true
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if let data = try? Data(contentsOf: fileURL) {
                            exportDocument = BrowserPDFFileDocument(data: data)
                            exportDefaultFilename = record.filename
                            isShowingFileExporter = true
                        }
                    } label: {
                        Label("Save to Files", systemImage: "folder.badge.plus")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if let onImportToDownloads {
                    Button {
                        isImportingToDownloads = true
                        Task { @MainActor in
                            defer { isImportingToDownloads = false }
                            do {
                                try await onImportToDownloads(fileURL, record.filename)
                                importedMessage = "Added to Downloads"
                            } catch {
                                importError = error.localizedDescription
                            }
                        }
                    } label: {
                        Label(isImportingToDownloads ? "Importing to Downloads…" : "Import to Downloads", systemImage: "arrow.down.circle")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isImportingToDownloads)
                }

                Button("Generate Again") {
                    startGeneration()
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(.accentColor)
                .frame(maxWidth: .infinity)
                .buttonStyle(.plain)
            }
            .padding(16)
            .modifier(PDFExportGlassCardModifier())

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text("GENERATION FAILED")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.red)
                Text(message)
                    .font(.caption)
                    .foregroundColor(.red)
                Button("Retry") {
                    startGeneration()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(Color.accentColor, in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.red.opacity(0.24), lineWidth: 0.75)
            )
        }
    }

    private func startGeneration() {
        importedMessage = nil
        #if canImport(WebKit)
        Task {
            await manager.exportPDF(
                webView: webViewProvider(),
                pageTitle: pageTitle,
                sourceURL: sourceURL,
                readerArticle: readerArticle,
                readerSettings: readerSettings
            )
        }
        #endif
    }
}

private struct IdentifiablePDFURL: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

public struct BrowserPDFSavedListView: View {
    @ObservedObject var manager: BrowserPDFExportManager
    public let onPreview: (BrowserSavedPDFRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var renamingRecord: BrowserSavedPDFRecord?
    @State private var renameText: String = ""
    @State private var shareURL: URL?

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    if manager.savedRecords.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.richtext")
                                .font(.system(size: 30))
                                .foregroundColor(.secondary)
                            Text("No saved PDFs yet.")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(28)
                        .modifier(PDFExportGlassCardModifier())
                        .padding(16)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(manager.savedRecords.enumerated()), id: \.element.id) { index, record in
                                Button {
                                    onPreview(record)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(record.filename)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.primary)
                                        HStack {
                                            Text(record.exportMode.rawValue)
                                            Text("•")
                                            Text(ByteCountFormatter.string(fromByteCount: record.fileSizeBytes, countStyle: .file))
                                            Spacer()
                                            Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        }
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Preview") { onPreview(record) }
                                    Button("Share") {
                                        shareURL = manager.storage.fileURL(for: record)
                                    }
                                    Button("Rename") {
                                        renamingRecord = record
                                        renameText = record.filename
                                    }
                                    Button("Delete", role: .destructive) {
                                        manager.deleteSavedRecord(id: record.id)
                                    }
                                }
                                if index < manager.savedRecords.count - 1 {
                                    Divider().opacity(0.5).padding(.leading, 14)
                                }
                            }
                        }
                        .modifier(PDFExportGlassCardModifier())
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Saved PDFs")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Rename PDF", isPresented: Binding(
                get: { renamingRecord != nil },
                set: { if !$0 { renamingRecord = nil } }
            )) {
                TextField("Filename", text: $renameText)
                Button("Save") {
                    if let rec = renamingRecord {
                        manager.renameSavedRecord(id: rec.id, to: renameText)
                    }
                    renamingRecord = nil
                }
                Button("Cancel", role: .cancel) {
                    renamingRecord = nil
                }
            }
            .sheet(isPresented: Binding(
                get: { shareURL != nil },
                set: { if !$0 { shareURL = nil } }
            )) {
                if let shareURL {
                    BrowserShareSheet(items: [shareURL])
                }
            }
        }
    }
}

private struct PDFExportGlassCardModifier: ViewModifier {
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
