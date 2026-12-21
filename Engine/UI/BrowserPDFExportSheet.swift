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
            Form {
                Section("Webpage") {
                    Text(pageTitle.isEmpty ? "Untitled Webpage" : pageTitle)
                        .font(.headline)
                        .lineLimit(2)
                    if let sourceURL {
                        Text(sourceURL.absoluteString)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    TextField("Filename", text: $manager.desiredFilename)
                        .disableAutocorrection(true)
                }

                Section("Export Format & Layout") {
                    if readerArticle != nil {
                        Picker("Export Mode", selection: $manager.configuration.exportMode) {
                            ForEach(BrowserPDFExportMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    }

                    Picker("Page Size", selection: $manager.configuration.pageSize) {
                        ForEach(BrowserPDFPageSize.allCases) { size in
                            Text(size.rawValue).tag(size)
                        }
                    }

                    Picker("Orientation", selection: $manager.configuration.orientation) {
                        ForEach(BrowserPDFOrientation.allCases) { orientation in
                            Text(orientation.rawValue).tag(orientation)
                        }
                    }

                    Picker("Margins", selection: $manager.configuration.margins) {
                        ForEach(BrowserPDFMarginPreset.allCases) { margin in
                            Text(margin.rawValue).tag(margin)
                        }
                    }
                }

                Section("Content Options") {
                    Toggle("Include Background Graphics", isOn: $manager.configuration.includeBackgroundGraphics)
                    Toggle("Include Images", isOn: $manager.configuration.includeImages)
                    Toggle("Include Hyperlinks", isOn: $manager.configuration.includeHyperlinks)
                    Toggle("Include Title & Source URL Header", isOn: $manager.configuration.includeTitleAndURLHeader)
                    Toggle("Include Capture Date", isOn: $manager.configuration.includeCaptureDate)
                }

                statusAndActionSection

                if !manager.savedRecords.isEmpty {
                    Section {
                        Button {
                            isShowingSavedLibrary = true
                        } label: {
                            HStack {
                                Label("Saved PDFs", systemImage: "doc.on.doc")
                                Spacer()
                                Text("\(manager.savedRecords.count)")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                Section("Your Documents") {
                    Button {
                        isShowingPDFLibrary = true
                    } label: {
                        Label("Open PDF Library", systemImage: "books.vertical")
                    }
                }
            }
            .navigationTitle("Save Webpage as PDF")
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
            Section {
                Button {
                    startGeneration()
                } label: {
                    HStack {
                        Spacer()
                        Label("Generate PDF", systemImage: "doc.richtext")
                            .font(.headline)
                        Spacer()
                    }
                }
            }

        case .preparing, .rendering, .saving:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(manager.state.statusMessage ?? "Generating PDF...")
                        .foregroundColor(.secondary)
                }
            }

        case .ready(let record, let fileURL):
            Section("PDF Ready") {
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
                }

                Button {
                    shareTargetURL = fileURL
                    isShowingShareSheet = true
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }

                Button {
                    if let data = try? Data(contentsOf: fileURL) {
                        exportDocument = BrowserPDFFileDocument(data: data)
                        exportDefaultFilename = record.filename
                        isShowingFileExporter = true
                    }
                } label: {
                    Label("Save to Files", systemImage: "folder.badge.plus")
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
                        if isImportingToDownloads {
                            Label("Importing to Downloads…", systemImage: "arrow.down.circle")
                        } else {
                            Label("Import to Downloads", systemImage: "arrow.down.circle")
                        }
                    }
                    .disabled(isImportingToDownloads)
                }

                Button("Generate Again") {
                    startGeneration()
                }
            }

        case .failed(let message):
            Section("Generation Failed") {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.red)
                Button("Retry") {
                    startGeneration()
                }
            }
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
            List {
                if manager.savedRecords.isEmpty {
                    Text("No saved PDFs yet.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(manager.savedRecords) { record in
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
                        }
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
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            manager.deleteSavedRecord(id: manager.savedRecords[idx].id)
                        }
                    }
                }
            }
            .navigationTitle("Saved PDFs")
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
#endif
