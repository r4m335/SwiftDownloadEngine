import Foundation

public enum AddDownloadType: String, CaseIterable, Identifiable, Sendable {
    case http = "HTTP"
    case torrent = "BitTorrent"

    public var id: String { rawValue }
}

public enum HTTPInputMode: String, CaseIterable, Identifiable, Sendable {
    case single = "Single URL"
    case batch = "Multiple URLs / Text Import"
    case pattern = "URL Pattern"

    public var id: String { rawValue }
}

/// Backwards compatibility alias
public typealias BatchInputMode = HTTPInputMode

public enum TorrentInputMode: String, CaseIterable, Identifiable, Sendable {
    case magnet = "Magnet Link"
    case file = ".torrent File"

    public var id: String { rawValue }
}

#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Screen 2: Add Download Screen enabling users to input HTTP URLs (Single URL, Batch Multi-Link, URL Pattern)
/// or BitTorrent transfers (Magnet URIs and .torrent files).
public struct AddDownloadView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    @Environment(\.presentationMode) private var presentationMode
    public var onDownloadAdded: (() -> Void)? = nil
    public var onOpenInBrowser: ((URL) -> Void)? = nil
    /// A URL supplied by the browser's direct-file handoff.
    public var prefilledURL: String?

    // Common State
    @State private var downloadType: AddDownloadType = .http
    @State private var httpInputMode: HTTPInputMode = .single
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var successMessage: String? = nil

    // HTTP Single URL State
    @State private var urlString = ""
    @State private var baseFilename = ""
    @State private var fileExtension = ""
    @State private var selectedCategory: DownloadCategory = .others
    @State private var workerCount = 6
    @State private var autoStart = true
    @State private var speedLimitKBps = ""
    @State private var isInspectingURL = false
    @State private var inspectionResult: URLInspectionResult? = nil
    @State private var previewPlayURL: URL? = nil

    // Batch Download State (Text Import & Pattern Expansion)
    @State private var patternString = ""
    @State private var multiLineText = ""
    @State private var batchItems: [BatchDownloadItem] = []
    @State private var batchRejectedEntries: [BatchRejectedEntry] = []
    @State private var batchDuplicateCount = 0
    @State private var isParsingBatch = false
    @State private var isShowingTextFileImporter = false
    @State private var showRejectedEntriesModal = false

    // Torrent Download State
    @State private var torrentInputMode: TorrentInputMode = .magnet
    @State private var magnetURI = ""
    @State private var selectedTorrentURL: URL? = nil
    @State private var selectedTorrentFilename = ""
    @State private var torrentBaseFilename = ""
    @State private var torrentFileExtension = ""
    @State private var torrentRootFolderName = ""
    @State private var isMultiFileTorrent = false
    @State private var torrentPriority: TorrentPriority = .normal
    @State private var isSequentialDownload = false
    @State private var isShowingFileImporter = false

    private let urlInspector: URLInspector

    public init(
        viewModel: DownloadManagerViewModel,
        onDownloadAdded: (() -> Void)? = nil,
        onOpenInBrowser: ((URL) -> Void)? = nil,
        prefilledURL: String? = nil,
        urlInspector: URLInspector = .shared
    ) {
        self.viewModel = viewModel
        self.onDownloadAdded = onDownloadAdded
        self.onOpenInBrowser = onOpenInBrowser
        self.prefilledURL = prefilledURL
        self.urlInspector = urlInspector
        _torrentPriority = State(initialValue: viewModel.defaultTorrentPriority)
    }

    private var navigationTitle: String {
        let effectiveType: AddDownloadType = viewModel.appSettings.enableTorrentDownloads ? downloadType : .http
        switch effectiveType {
        case .http:
            guard viewModel.appSettings.enableBatchAndPatternDownloads else {
                return L10n.tr("Add HTTP Download")
            }
            switch httpInputMode {
            case .single: return L10n.tr("Add HTTP Download")
            case .batch: return L10n.tr("Batch / Multi-Link Import")
            case .pattern: return L10n.tr("URL Pattern Expansion")
            }
        case .torrent:
            return L10n.tr("Add BitTorrent Transfer")
        }
    }

    public var body: some View {
        NavigationView {
            Form {
                if viewModel.appSettings.enableTorrentDownloads {
                    // Section 0: Top-Level Transfer Type Selector (HTTP vs BitTorrent)
                    Section {
                        Picker(L10n.tr("Transfer Type"), selection: $downloadType) {
                            ForEach(AddDownloadType.allCases) { type in
                                Text(type.rawValue).tag(type)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                    }

                    if downloadType == .http {
                        httpFormContent
                    } else {
                        torrentFormSections
                    }
                } else {
                    httpFormContent
                }
            }
            .navigationTitle(navigationTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                workerCount = viewModel.appSettings.defaultDownloadThreadCount
                applyPrefilledURL()
            }
            .onChange(of: prefilledURL) { _ in applyPrefilledURL() }
            .sheet(isPresented: Binding(
                get: { previewPlayURL != nil },
                set: { if !$0 { previewPlayURL = nil } }
            )) {
                if let pURL = previewPlayURL {
                    LIDPlayerView(
                        url: pURL,
                        title: baseFilename.isEmpty ? (inspectionResult?.suggestedBaseFilename ?? "Media Preview") : baseFilename
                    ) {
                        previewPlayURL = nil
                    }
                }
            }
            #if canImport(UniformTypeIdentifiers)
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data, .data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        selectedTorrentURL = url
                        selectedTorrentFilename = url.lastPathComponent
                        errorMessage = nil
                        processSelectedTorrentFile(url: url)
                    }
                case .failure(let error):
                    errorMessage = "File import failed: \(error.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $isShowingTextFileImporter,
                allowedContentTypes: [UTType.plainText, UTType.text, UTType(filenameExtension: "txt") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        guard url.startAccessingSecurityScopedResource() else {
                            errorMessage = "Permission denied to read selected file."
                            return
                        }
                        defer { url.stopAccessingSecurityScopedResource() }
                        do {
                            let content = try String(contentsOf: url, encoding: .utf8)
                            multiLineText = content
                            parseBatchText()
                        } catch {
                            errorMessage = "Failed to read text file: \(error.localizedDescription)"
                        }
                    }
                case .failure(let error):
                    errorMessage = "Text file import failed: \(error.localizedDescription)"
                }
            }
            #endif
            .sheet(isPresented: $showRejectedEntriesModal) {
                NavigationView {
                    List(batchRejectedEntries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.rawText)
                                .font(.subheadline)
                                .bold()
                                .lineLimit(2)
                            Text(entry.reason)
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                        .padding(.vertical, 2)
                    }
                    .navigationTitle(L10n.tr("Invalid Entries"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.tr("Done")) {
                                showRejectedEntriesModal = false
                            }
                        }
                    }
                }
                .modernStackNavigation()
            }
        }
        .modernStackNavigation()
    }

    private func applyPrefilledURL() {
        guard let prefilledURL,
              !prefilledURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if prefilledURL.contains("[") && prefilledURL.contains("]") {
            downloadType = .http
            httpInputMode = .pattern
            patternString = prefilledURL
            previewPatternExpansion()
        } else if prefilledURL.lowercased().hasPrefix("magnet:?") {
            downloadType = .torrent
            torrentInputMode = .magnet
            magnetURI = prefilledURL
            processMagnetURI(prefilledURL)
        } else if let fileURL = URL(string: prefilledURL),
                  fileURL.isFileURL,
                  fileURL.pathExtension.lowercased() == "torrent" {
            downloadType = .torrent
            torrentInputMode = .file
            selectedTorrentURL = fileURL
            selectedTorrentFilename = fileURL.lastPathComponent
            processSelectedTorrentFile(url: fileURL)
        } else {
            downloadType = .http
            httpInputMode = .single
            urlString = prefilledURL
            inspectURL(prefilledURL)
        }
        errorMessage = nil
    }

    // MARK: - HTTP Form Content (Merged Single URL & Batch Modes)

    @ViewBuilder
    private var httpFormContent: some View {
        let batchEnabled = viewModel.appSettings.enableBatchAndPatternDownloads
        if batchEnabled {
            Section(header: Text(L10n.tr("HTTP Input Mode"))) {
                Picker(L10n.tr("Mode"), selection: $httpInputMode) {
                    ForEach(HTTPInputMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
            }

            switch httpInputMode {
            case .single:
                httpSingleURLSections
            case .batch:
                httpBatchTextSections
            case .pattern:
                httpPatternExpansionSections
            }
        } else {
            httpSingleURLSections
        }
    }

    // MARK: - Single URL Form Sections

    @ViewBuilder
    private var httpSingleURLSections: some View {
        // Section 1: URL Entry & Inspection Trigger
        Section(header: Text(L10n.tr("Source URL"))) {
            HStack(spacing: 8) {
                TextField("https://example.com/file.zip", text: $urlString)
                #if canImport(UIKit)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                #endif
                    .disableAutocorrection(true)
                    .onChange(of: urlString) { newURL in
                        inspectURL(newURL)
                    }

                PasteClearAccessory(text: $urlString) { pasted in
                    inspectURL(pasted)
                } onClear: {
                    inspectionResult = nil
                    errorMessage = nil
                    successMessage = nil
                }
            }

            if isInspectingURL {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text(L10n.tr("Inspecting URL..."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let error = errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if let success = successMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(success)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }

        // Section 2: URL Inspection Result & Contextual Actions
        if let inspection = inspectionResult {
            inspectionResultSection(inspection)
        }

        // Section 3: Separated Filename & Extension
        Section(
            header: Text(L10n.tr("Destination Filename")),
            footer: Text(L10n.tr("Result: %@", String(describing: FilenameExtensionHelper.combine(base: baseFilename, ext: fileExtension))))
        ) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Filename"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Filename"), text: $baseFilename)
                    #if canImport(UIKit)
                        .autocapitalization(.none)
                    #endif
                        .disableAutocorrection(true)
                        .onChange(of: baseFilename) { newBase in
                            updateCategoryAfterNameChange()
                        }
                }

                Text(".")
                    .font(.title3)
                    .bold()
                    .foregroundColor(.secondary)
                    .padding(.top, 14)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Extension"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("ext", text: $fileExtension)
                    #if canImport(UIKit)
                        .autocapitalization(.none)
                    #endif
                        .disableAutocorrection(true)
                        .frame(width: 70)
                        .onChange(of: fileExtension) { _ in
                            updateCategoryAfterNameChange()
                        }
                }
            }

            Picker(L10n.tr("Category"), selection: $selectedCategory) {
                ForEach(DownloadCategory.allCases) { cat in
                    HStack {
                        Image(systemName: cat.iconName)
                        Text(cat.displayName)
                    }
                    .tag(cat)
                }
            }

            HStack {
                Text(L10n.tr("Subfolder"))
                    .foregroundColor(.secondary)
                Spacer()
                Text(L10n.tr("Downloads/%@", String(describing: viewModel.appSettings.subfolderName(for: selectedCategory))))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
        }

        // Section 4: Performance & Worker Configuration
        Section(header: Text(L10n.tr("Download Acceleration")), footer: Text(L10n.tr("Parallel workers divide the file into multi-segment HTTP range chunks."))) {
            Stepper("Worker Threads: \(workerCount)", value: $workerCount, in: 1...32)

            Toggle(L10n.tr("Start Download Immediately"), isOn: $autoStart)

            HStack {
                Text(L10n.tr("Speed Limit (KB/s)"))
                Spacer()
                TextField(L10n.tr("Unlimited"), text: $speedLimitKBps)
                #if canImport(UIKit)
                    .keyboardType(.numberPad)
                #endif
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 120)
            }
        }

        // Section 5: Action Button
        Section {
            Button {
                submitSingleHTTPDownload()
            } label: {
                HStack {
                    Spacer()
                    if isSubmitting {
                        ProgressView()
                            .padding(.trailing, 8)
                    }
                    Text(L10n.tr("Start Download"))
                        .bold()
                    Spacer()
                }
            }
            .disabled(isSubmitDisabled)
        }
    }

    private var isSubmitDisabled: Bool {
        if urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting {
            return true
        }
        if let inspection = inspectionResult {
            if case .ordinaryWebpage = inspection.kind {
                return true
            }
        }
        return false
    }

    @ViewBuilder
    private func inspectionResultSection(_ inspection: URLInspectionResult) -> some View {
        switch inspection.kind {
        case .ordinaryWebpage(let pageURL, _):
            Section(header: Text(L10n.tr("Webpage Detected"))) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "safari.fill")
                            .font(.title2)
                            .foregroundColor(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("HTML Webpage"))
                                .font(.subheadline.bold())
                                .foregroundColor(.primary)
                            Text(L10n.tr("This URL points to an HTML webpage rather than a direct downloadable file."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Button {
                        if let cb = onOpenInBrowser {
                            cb(pageURL)
                        }
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        HStack {
                            Spacer()
                            Label(L10n.tr("Open in LID Browser"), systemImage: "globe")
                                .font(.subheadline.bold())
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)

                    Text(L10n.tr("To download media from this page, open it in LID Browser and inspect resources using the Grabber tool."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

        case .playableMedia(let mediaURL, _, let ext, _, let size):
            Section(header: Text(L10n.tr("Media Inspection"))) {
                HStack {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundColor(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Playable Media (%@)", String(describing: ext.uppercased())))
                            .font(.subheadline.bold())
                        if let s = size {
                            Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        previewPlayURL = mediaURL
                    } label: {
                        Label(L10n.tr("Play"), systemImage: "play.fill")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                }
            }

        case .streamingManifest(let kind, let manifestURL, _, let summary):
            Section(header: Text(L10n.tr("Stream Manifest"))) {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title2)
                        .foregroundColor(.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind == .hls ? "HLS Master Playlist" : "MPEG-DASH Manifest")
                            .font(.subheadline.bold())
                        if let sum = summary {
                            Text(sum)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        previewPlayURL = manifestURL
                    } label: {
                        Label(L10n.tr("Play"), systemImage: "play.fill")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                }
            }

        case .directDownload(_, let ext, let mime, let size):
            Section(header: Text(L10n.tr("Direct Download File"))) {
                HStack {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.title2)
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Downloadable File (%@)", String(describing: ext.uppercased())))
                            .font(.subheadline.bold())
                        HStack(spacing: 6) {
                            if let s = size {
                                Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            if let m = mime {
                                Text("• \(m)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

        case .unknown(let url, let reason):
            Section(header: Text(L10n.tr("URL Notice"))) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(reason)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button {
                        if let cb = onOpenInBrowser {
                            cb(url)
                        }
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Label(L10n.tr("Open in Browser"), systemImage: "globe")
                            .font(.caption.bold())
                    }
                }
            }
        }
    }

    private func updateCategoryAfterNameChange() {
        let combined = FilenameExtensionHelper.combine(base: baseFilename, ext: fileExtension)
        if !combined.isEmpty {
            selectedCategory = DownloadCategoryClassifier.classify(
                mimeType: inspectionResult?.mimeType,
                filename: combined
            )
        }
    }

    private func inspectURL(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            inspectionResult = nil
            return
        }
        isInspectingURL = true
        Task { @MainActor in
            let result = await urlInspector.inspect(url: url)
            if self.urlString.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines) {
                self.inspectionResult = result
                if self.baseFilename.isEmpty || self.baseFilename == "download" {
                    self.baseFilename = result.suggestedBaseFilename
                    self.fileExtension = result.suggestedExtension
                }
                updateCategoryAfterNameChange()
            }
            self.isInspectingURL = false
        }
    }

    private func submitSingleHTTPDownload() {
        errorMessage = nil
        isSubmitting = true

        let limit: Int64?
        if let kb = Int64(speedLimitKBps), kb > 0 {
            limit = kb * 1024
        } else {
            limit = nil
        }

        let finalFilename = FilenameExtensionHelper.combine(base: baseFilename, ext: fileExtension)

        Task { @MainActor in
            do {
                _ = try await viewModel.addDownload(
                    urlText: urlString,
                    filename: finalFilename.isEmpty ? nil : finalFilename,
                    threadCount: workerCount,
                    speedLimitBytesPerSecond: limit,
                    autoStart: autoStart,
                    category: selectedCategory
                )

                isSubmitting = false
                let addedMsg = L10n.tr("Download added successfully.")
                successMessage = addedMsg
                viewModel.showNotification(addedMsg)
                urlString = ""
                baseFilename = ""
                fileExtension = ""
                speedLimitKBps = ""

                onDownloadAdded?()
                presentationMode.wrappedValue.dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }

    // MARK: - Batch Form Sections (Text Import & Pattern Expansion)

    @ViewBuilder
    private var httpBatchTextSections: some View {
        let nonEmptyLineCount = multiLineText
            .split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count

        Section(
            header: HStack {
                Text(L10n.tr("Multi-Link Text Import"))
                Spacer()
                if nonEmptyLineCount > 0 {
                    Text("\(nonEmptyLineCount)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15))
                        .foregroundColor(.accentColor)
                        .clipShape(Capsule())
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $multiLineText)
                        .frame(minHeight: 130, maxHeight: 200)
                        .font(.system(.caption, design: .monospaced))
                        .padding(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )

                    if multiLineText.isEmpty {
                        Text(L10n.tr("Paste one URL per line (https://...)"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.7))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }

                HStack(spacing: 8) {
                    #if canImport(UIKit)
                    Button {
                        if let pasteboard = UIPasteboard.general.string {
                            multiLineText = pasteboard
                            parseBatchText()
                        }
                    } label: {
                        Label(L10n.tr("Paste"), systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    #elseif canImport(AppKit)
                    Button {
                        if let pasteboard = NSPasteboard.general.string(forType: .string) {
                            multiLineText = pasteboard
                            parseBatchText()
                        }
                    } label: {
                        Label(L10n.tr("Paste"), systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    #endif

                    #if canImport(UniformTypeIdentifiers)
                    Button {
                        isShowingTextFileImporter = true
                    } label: {
                        Label(L10n.tr("Import .txt"), systemImage: "folder")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    #endif

                    Spacer()

                    if !multiLineText.isEmpty {
                        Button(role: .destructive) {
                            multiLineText = ""
                            batchItems = []
                            batchRejectedEntries = []
                            batchDuplicateCount = 0
                            errorMessage = nil
                            successMessage = nil
                        } label: {
                            Label(L10n.tr("Clear"), systemImage: "trash")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Button {
                    parseBatchText()
                } label: {
                    HStack {
                        Spacer()
                        if isParsingBatch {
                            ProgressView()
                                .padding(.trailing, 4)
                        }
                        Label(L10n.tr("Parse Links"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(multiLineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isParsingBatch)
            }
            .padding(.vertical, 4)

            batchStatusMessages
        }

        batchItemsPreviewAndConfiguration
    }

    @ViewBuilder
    private var httpPatternExpansionSections: some View {
        Section(header: Text(L10n.tr("URL Pattern Expansion"))) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("https://example.com/file[001-050].zip", text: $patternString)
                    #if canImport(UIKit)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                    #endif
                        .disableAutocorrection(true)

                    #if canImport(UIKit)
                    Button {
                        if let pasteboard = UIPasteboard.general.string {
                            patternString = pasteboard
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .foregroundColor(.blue)
                    }
                    #elseif canImport(AppKit)
                    Button {
                        if let pasteboard = NSPasteboard.general.string(forType: .string) {
                            patternString = pasteboard
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .foregroundColor(.blue)
                    }
                    #endif
                }

                Text(L10n.tr("Example: https://example.com/file[001-050].zip or [1-20] or [a-z]"))
                    .font(.caption2)
                    .foregroundColor(.secondary)

                Button {
                    previewPatternExpansion()
                } label: {
                    HStack {
                        if isParsingBatch {
                            ProgressView()
                                .padding(.trailing, 4)
                        }
                        Image(systemName: "wand.and.stars")
                        Text(L10n.tr("Preview Pattern"))
                    }
                    .font(.subheadline.bold())
                }
                .padding(.top, 4)
                .disabled(patternString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isParsingBatch)
            }

            batchStatusMessages
        }

        batchItemsPreviewAndConfiguration
    }

    @ViewBuilder
    private var batchStatusMessages: some View {
        if let error = errorMessage {
            Text(error)
                .font(.caption)
                .foregroundColor(.red)
        }

        if let success = successMessage {
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text(success)
                    .font(.caption)
                    .foregroundColor(.green)
            }
        }
    }

    @ViewBuilder
    private var batchItemsPreviewAndConfiguration: some View {
        if !batchItems.isEmpty {
            Section(header: HStack {
                Text(L10n.tr("Batch Preview (%@ links)", String(describing: batchItems.count)))
                Spacer()
                if batchItems.allSatisfy(\.isSelected) {
                    Button(L10n.tr("Deselect All")) {
                        for i in 0..<batchItems.count { batchItems[i].isSelected = false }
                    }
                    .font(.caption2)
                } else {
                    Button(L10n.tr("Select All")) {
                        for i in 0..<batchItems.count { batchItems[i].isSelected = true }
                    }
                    .font(.caption2)
                }
            }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("%@ of %@ selected", String(describing: batchItems.filter(\.isSelected).count), String(describing: batchItems.count)))
                            .font(.caption.bold())
                            .foregroundColor(.primary)

                        if batchDuplicateCount > 0 {
                            Text(L10n.tr("• %@ duplicates omitted", String(describing: batchDuplicateCount)))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    if !batchRejectedEntries.isEmpty {
                        Button {
                            showRejectedEntriesModal = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text(L10n.tr("%@ invalid entries skipped (View details)", String(describing: batchRejectedEntries.count)))
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)

                ForEach(batchItems) { item in
                    HStack(spacing: 10) {
                        Button {
                            if let idx = batchItems.firstIndex(where: { $0.id == item.id }) {
                                batchItems[idx].isSelected.toggle()
                            }
                        } label: {
                            Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(item.isSelected ? .blue : .secondary)
                                .font(.title3)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.filename)
                                    .font(.subheadline)
                                    .bold()
                                    .lineLimit(1)

                                Spacer()

                                Image(systemName: item.category.iconName)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Text(item.category.displayName)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }

                            Text(item.url.absoluteString)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }

                        Button {
                            batchItems.removeAll(where: { $0.id == item.id })
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundColor(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }

                Button(role: .destructive) {
                    batchItems.removeAll()
                    batchRejectedEntries.removeAll()
                    batchDuplicateCount = 0
                } label: {
                    HStack {
                        Spacer()
                        Label(L10n.tr("Clear All Links"), systemImage: "trash")
                            .font(.caption)
                        Spacer()
                    }
                }
            }

            // Batch Download Settings
            Section(header: Text(L10n.tr("Batch Download Settings"))) {
                Picker(L10n.tr("Category Override"), selection: $selectedCategory) {
                    Text(L10n.tr("Auto Detect")).tag(DownloadCategory.others)
                    ForEach(DownloadCategory.allCases) { cat in
                        HStack {
                            Image(systemName: cat.iconName)
                            Text(cat.displayName)
                        }
                        .tag(cat)
                    }
                }

                Stepper("Worker Threads: \(workerCount)", value: $workerCount, in: 1...32)

                Toggle(L10n.tr("Start Immediately"), isOn: $autoStart)

                HStack {
                    Text(L10n.tr("Speed Limit (KB/s)"))
                    Spacer()
                    TextField(L10n.tr("Unlimited"), text: $speedLimitKBps)
                    #if canImport(UIKit)
                        .keyboardType(.numberPad)
                    #endif
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 120)
                }
            }

            // Start All Action
            Section {
                Button {
                    submitBatchDownloads()
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting {
                            ProgressView()
                                .padding(.trailing, 8)
                        }
                        Text(L10n.tr("Start All Downloads (%@)", String(describing: batchItems.filter(\.isSelected).count)))
                            .bold()
                        Spacer()
                    }
                }
                .disabled(batchItems.filter(\.isSelected).isEmpty || isSubmitting)
            }
        }
    }

    private func previewPatternExpansion() {
        errorMessage = nil
        successMessage = nil
        isParsingBatch = true

        do {
            let urls = try BatchURLExpander.expandPattern(patternString)
            let result = BatchExpansionResult(validURLs: urls, rejectedEntries: [], duplicateCount: 0)
            self.batchItems = result.toDownloadItems()
            self.batchRejectedEntries = []
            self.batchDuplicateCount = 0
            self.isParsingBatch = false
            self.successMessage = "Expanded \(urls.count) URLs from pattern."
        } catch {
            self.errorMessage = error.localizedDescription
            self.isParsingBatch = false
        }
    }

    private func parseBatchText() {
        errorMessage = nil
        successMessage = nil
        isParsingBatch = true

        let result = BatchURLExpander.parseMultiLineText(multiLineText, expandPatterns: true)
        self.batchItems = result.toDownloadItems()
        self.batchRejectedEntries = result.rejectedEntries
        self.batchDuplicateCount = result.duplicateCount
        self.isParsingBatch = false

        if result.validURLs.isEmpty {
            self.errorMessage = "No valid HTTP/HTTPS URLs were detected in input."
        } else {
            self.successMessage = "Found \(result.validURLs.count) valid URLs."
        }
    }

    private func submitBatchDownloads() {
        errorMessage = nil
        isSubmitting = true

        let limit: Int64?
        if let kb = Int64(speedLimitKBps), kb > 0 {
            limit = kb * 1024
        } else {
            limit = nil
        }

        let itemsToDownload = batchItems.filter(\.isSelected)

        Task { @MainActor in
            do {
                _ = try await viewModel.addBatchDownloads(
                    items: itemsToDownload,
                    threadCount: workerCount,
                    speedLimitBytesPerSecond: limit,
                    autoStart: autoStart,
                    categoryOverride: selectedCategory == .others ? nil : selectedCategory
                )

                isSubmitting = false
                viewModel.showNotification(L10n.tr("Started %lld batch downloads.", Int64(itemsToDownload.count)))
                batchItems.removeAll()
                patternString = ""
                multiLineText = ""

                onDownloadAdded?()
                presentationMode.wrappedValue.dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }

    // MARK: - Torrent Form Sections

    @ViewBuilder
    private var torrentFormSections: some View {
        Section(header: Text(L10n.tr("Torrent Source"))) {
            Picker(L10n.tr("Input Mode"), selection: $torrentInputMode) {
                ForEach(TorrentInputMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(SegmentedPickerStyle())

            if torrentInputMode == .magnet {
                HStack(spacing: 8) {
                    TextField("magnet:?xt=urn:btih:...", text: $magnetURI)
                    #if canImport(UIKit)
                        .autocapitalization(.none)
                    #endif
                        .disableAutocorrection(true)
                        .onChange(of: magnetURI) { newURI in
                            processMagnetURI(newURI)
                        }

                    PasteClearAccessory(text: $magnetURI) { pasted in
                        processMagnetURI(pasted)
                    }
                }

                if isMagnetValid {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(L10n.tr("Valid Magnet URI format"))
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                } else if !magnetURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr("Magnet URI must begin with 'magnet:?' and contain an 'xt=urn:btih:' info-hash."))
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selectedTorrentFilename.isEmpty ? "No file selected" : selectedTorrentFilename)
                            .font(.body)
                            .foregroundColor(selectedTorrentFilename.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                        if let url = selectedTorrentURL {
                            Text(url.path)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button(L10n.tr("Browse...")) {
                        isShowingFileImporter = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let error = errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if let success = successMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(success)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }

        // Section 2: Destination & Naming Structure
        Section(
            header: Text(L10n.tr("Destination & Structure")),
            footer: Text(isMultiFileTorrent ? "Multi-file torrent will extract contents into this folder." : "Single-file torrent will download with this filename.")
        ) {
            Picker(L10n.tr("Structure"), selection: $isMultiFileTorrent) {
                Text(L10n.tr("Single File")).tag(false)
                Text(L10n.tr("Multi-File Folder")).tag(true)
            }
            .pickerStyle(SegmentedPickerStyle())

            if isMultiFileTorrent {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Root Destination Folder"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Folder name"), text: $torrentRootFolderName)
                    #if canImport(UIKit)
                        .autocapitalization(.none)
                    #endif
                        .disableAutocorrection(true)
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Filename"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextField(L10n.tr("Filename"), text: $torrentBaseFilename)
                        #if canImport(UIKit)
                            .autocapitalization(.none)
                        #endif
                            .disableAutocorrection(true)
                    }

                    Text(".")
                        .font(.title3)
                        .bold()
                        .foregroundColor(.secondary)
                        .padding(.top, 14)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Extension"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextField("ext", text: $torrentFileExtension)
                        #if canImport(UIKit)
                            .autocapitalization(.none)
                        #endif
                            .disableAutocorrection(true)
                            .frame(width: 70)
                    }
                }
            }
        }

        // Section 3: Torrent Settings & Priority
        Section(header: Text(L10n.tr("Torrent Options")), footer: Text(L10n.tr("Higher priority torrents receive bandwidth preference. Sequential download requests pieces in chronological order."))) {
            Picker(L10n.tr("Priority"), selection: $torrentPriority) {
                Text(L10n.tr("Low")).tag(TorrentPriority.low)
                Text(L10n.tr("Normal")).tag(TorrentPriority.normal)
                Text(L10n.tr("High")).tag(TorrentPriority.high)
            }

            Toggle(L10n.tr("Sequential Piece Download"), isOn: $isSequentialDownload)

            HStack {
                Text(L10n.tr("Destination"))
                    .foregroundColor(.secondary)
                Spacer()
                Text(L10n.tr("Downloads/%@", String(describing: viewModel.appSettings.subfolderName(for: .torrents))))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
        }

        // Section 4: Action Button
        Section {
            Button {
                submitTorrentDownload()
            } label: {
                HStack {
                    Spacer()
                    if isSubmitting {
                        ProgressView()
                            .padding(.trailing, 8)
                    }
                    Text(L10n.tr("Start Torrent Transfer"))
                        .bold()
                    Spacer()
                }
            }
            .disabled(!canSubmitTorrent || isSubmitting)
        }
    }

    private var isMagnetValid: Bool {
        let trimmed = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("magnet:?") && (trimmed.contains("xt=urn:btih:") || trimmed.contains("xt=urn:btmh:"))
    }

    private var canSubmitTorrent: Bool {
        if torrentInputMode == .magnet {
            return isMagnetValid
        } else {
            return selectedTorrentURL != nil
        }
    }

    private func processMagnetURI(_ uri: String) {
        if let name = TorrentMetadataParser.extractDisplayName(from: uri) {
            if name.contains(".") {
                isMultiFileTorrent = false
                let (base, ext) = FilenameExtensionHelper.split(filename: name)
                torrentBaseFilename = base
                torrentFileExtension = ext
            } else {
                isMultiFileTorrent = true
                torrentRootFolderName = name
            }
        }
    }

    private func processSelectedTorrentFile(url: URL) {
        if let size = FileManager.default.fileSize(atPath: url.path), size > 20 * 1024 * 1024 { return }
        guard let data = tryLogged({ try Data(contentsOf: url, options: .alwaysMapped) }) else { return }
        if let parsed = TorrentMetadataParser.extractBencodedInfo(from: data) {
            let candidateName = parsed.name ?? url.deletingPathExtension().lastPathComponent
            isMultiFileTorrent = parsed.isMultiFile
            if parsed.isMultiFile {
                torrentRootFolderName = candidateName
            } else {
                let (base, ext) = FilenameExtensionHelper.split(filename: candidateName)
                torrentBaseFilename = base
                torrentFileExtension = ext
            }
        }
    }

    private func submitTorrentDownload() {
        errorMessage = nil
        isSubmitting = true

        let customName: String? = {
            if isMultiFileTorrent {
                let trimmed = torrentRootFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : FilenameExtensionHelper.sanitizeFilename(trimmed)
            } else {
                let combined = FilenameExtensionHelper.combine(base: torrentBaseFilename, ext: torrentFileExtension)
                let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }()

        Task { @MainActor in
            do {
                if torrentInputMode == .magnet {
                    _ = try await viewModel.addTorrent(
                        magnetURI: magnetURI,
                        name: customName,
                        priority: torrentPriority,
                        isSequential: isSequentialDownload
                    )
                } else if let fileURL = selectedTorrentURL {
                    _ = try await viewModel.addTorrent(
                        fileURL: fileURL,
                        name: customName,
                        priority: torrentPriority,
                        isSequential: isSequentialDownload
                    )
                }

                isSubmitting = false
                let torrentMsg = L10n.tr("Torrent added successfully.")
                successMessage = torrentMsg
                viewModel.showNotification(torrentMsg)
                magnetURI = ""
                selectedTorrentURL = nil
                selectedTorrentFilename = ""
                torrentBaseFilename = ""
                torrentFileExtension = ""
                torrentRootFolderName = ""

                onDownloadAdded?()
                presentationMode.wrappedValue.dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

private struct PasteClearAccessory: View {
    @Binding var text: String
    var onPaste: (String) -> Void
    var onClear: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear input")
            }

            #if canImport(UIKit)
            Button {
                if let pasteboard = UIPasteboard.general.string {
                    text = pasteboard
                    onPaste(pasteboard)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .foregroundColor(.blue)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Paste from clipboard")
            #elseif canImport(AppKit)
            Button {
                if let pasteboard = NSPasteboard.general.string(forType: .string) {
                    text = pasteboard
                    onPaste(pasteboard)
                }
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .foregroundColor(.blue)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Paste from clipboard")
            #endif
        }
    }
}
#endif
