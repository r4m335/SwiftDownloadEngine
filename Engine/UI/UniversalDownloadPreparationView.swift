#if canImport(SwiftUI)
import SwiftUI
#if canImport(PDFKit)
import PDFKit
#endif

/// Universal single-item download preparation screen used across Browser, Downloader,
/// Media, HLS, DASH, and expired-link recovery entry points.
/// Routes preview via `DownloadPreviewRouter` and execution via the caller's coordinator
/// without rewriting underlying HTTP or streaming engines.
public struct UniversalDownloadPreparationView: View {
    @State private var request: DownloadPreparationRequest
    @State private var editableURLText: String
    @State private var editableExtension: String
    @State private var speedLimitText: String
    @State private var isAdvancedExpanded: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var isShowingPreviewSheet: Bool = false
    @State private var isPreviewFullScreen: Bool = false
    @State private var urlClassification: DownloadURLClassification = .checking
    @State private var classificationTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss

    public var existingTransfers: [UnifiedTransfer]
    public var onPreview: ((DownloadPreviewRoute, DownloadPreparationRequest) -> Void)?
    public var onOpenInBrowser: ((URL, DownloadPreparationRequest) -> Void)?
    public var onConfirmDownload: ((DownloadPreparationRequest) async throws -> Void)?
    public var onViewExistingDownload: ((String) -> Void)?
    public var onOpenExistingFile: ((String) -> Void)?
    public var onRetryExistingDownload: ((String) async throws -> Void)?

    public init(
        request: DownloadPreparationRequest,
        existingTransfers: [UnifiedTransfer] = [],
        onPreview: ((DownloadPreviewRoute, DownloadPreparationRequest) -> Void)? = nil,
        onOpenInBrowser: ((URL, DownloadPreparationRequest) -> Void)? = nil,
        onConfirmDownload: ((DownloadPreparationRequest) async throws -> Void)? = nil,
        onViewExistingDownload: ((String) -> Void)? = nil,
        onOpenExistingFile: ((String) -> Void)? = nil,
        onRetryExistingDownload: ((String) async throws -> Void)? = nil
    ) {
        _request = State(initialValue: request)
        _editableURLText = State(initialValue: request.effectiveURL?.absoluteString ?? "")
        _editableExtension = State(initialValue: request.detectedExtension)
        _speedLimitText = State(initialValue: request.speedLimitKBps.map { String($0) } ?? "")
        self.existingTransfers = existingTransfers
        self.onPreview = onPreview
        self.onOpenInBrowser = onOpenInBrowser
        self.onConfirmDownload = onConfirmDownload
        self.onViewExistingDownload = onViewExistingDownload
        self.onOpenExistingFile = onOpenExistingFile
        self.onRetryExistingDownload = onRetryExistingDownload
    }

    private var isUpdateLinkMode: Bool {
        if case .updateLink = request.mode { return true }
        return false
    }

    private var isRetryMode: Bool {
        if case .retryFailed = request.mode { return true }
        return false
    }

    private var navigationTitleText: String {
        if isUpdateLinkMode { return L10n.tr("Update Download") }
        if isRetryMode { return L10n.tr("Retry Download") }
        return L10n.tr("Prepare Download")
    }

    private var primaryButtonTitle: String {
        if isUpdateLinkMode { return L10n.tr("Update Link & Retry") }
        if isRetryMode { return L10n.tr("Retry Download") }
        return L10n.tr("Download")
    }

    private var currentPreviewRoute: DownloadPreviewRoute {
        var copy = request
        if let parsed = URL(string: editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            copy.finalURL = parsed
        }
        return DownloadPreviewRouter.route(for: copy)
    }

    private var currentMatch: DownloadPreparationMatch? {
        let trimmed = editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        if let liveMatch = DownloadPreparationMatcher.match(url: url, existingTransfers: existingTransfers) {
            return liveMatch
        }
        if let originalURL = request.effectiveURL,
           DownloadPreparationMatcher.canonicalComparisonKey(for: originalURL) == DownloadPreparationMatcher.canonicalComparisonKey(for: url) {
            return request.existingMatch
        }
        return nil
    }

    private var selectedQuality: DownloadPreparationQualityOption? {
        guard let id = request.selectedQualityID else { return request.qualityOptions.first }
        return request.qualityOptions.first(where: { $0.id == id }) ?? request.qualityOptions.first
    }

    private var displayFilename: String {
        let trimmed = request.suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let url = URL(string: editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)),
           !url.lastPathComponent.isEmpty && url.lastPathComponent != "/" {
            return url.lastPathComponent
        }
        return L10n.tr("New Download")
    }

    private var fileTypeSummary: String {
        switch request.mode {
        case .hls: return "HLS Stream"
        case .dash: return "DASH Stream"
        default:
            let ext = request.detectedExtension.uppercased()
            if !ext.isEmpty { return ext }
            if let mime = request.mimeType, !mime.isEmpty { return mime }
            return "File"
        }
    }

    private var metadataSubtitle: String {
        var parts: [String] = [fileTypeSummary]
        if let quality = selectedQuality?.resolution ?? selectedQuality?.label, !quality.isEmpty, request.showsQualitySelector {
            parts.append(quality)
        }
        if request.sizeEstimate.bytes != nil {
            parts.append(request.sizeEstimate.displayText)
        }
        return parts.joined(separator: " · ")
    }

    private var canSubmit: Bool {
        let trimmedURL = editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            return false
        }
        return !isSubmitting
    }

    private var headerIconName: String {
        switch currentPreviewRoute {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .audio: return "waveform"
        case .video, .hls, .dash: return "film"
        case .archive: return "doc.zipper"
        case .document: return "doc.text"
        case .unavailable: return "doc"
        }
    }

    private var groupedBackgroundColor: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    private var cardBackgroundColor: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        fileHeaderCard

                        if isUpdateLinkMode || request.mode == .newHTTP {
                            downloadLinkSection
                        }

                        saveAsSection

                        if request.showsQualitySelector {
                            qualitySection
                        }

                        downloadInfoSection

                        advancedSection

                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color.red.opacity(0.24), lineWidth: 0.75)
                                )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                .onAppear {
                    runURLClassification()
                }
                .onDisappear {
                    classificationTask?.cancel()
                }
                .onChange(of: editableURLText) { _ in
                    // Invalidate any open preview when the user changes the URL.
                    if isShowingPreviewSheet {
                        isShowingPreviewSheet = false
                        isPreviewFullScreen = false
                    }
                    runURLClassification()
                }
                .sheet(isPresented: $isShowingPreviewSheet) {
                    DownloadPreparationPreviewSheet(
                        route: currentPreviewRoute,
                        request: preparedRequestSnapshot(),
                        isFullScreen: $isPreviewFullScreen,
                        onPlayOnline: {
                            isShowingPreviewSheet = false
                            onPreview?(currentPreviewRoute, preparedRequestSnapshot())
                        },
                        onOpenInBrowser: makeOpenInBrowserHandler(),
                        onDownload: {
                            isShowingPreviewSheet = false
                            Task { await submit() }
                        }
                    )
                }
                #if os(iOS)
                .fullScreenCover(isPresented: $isPreviewFullScreen) {
                    DownloadPreparationPreviewSheet(
                        route: currentPreviewRoute,
                        request: preparedRequestSnapshot(),
                        isFullScreen: $isPreviewFullScreen,
                        onPlayOnline: {
                            isPreviewFullScreen = false
                            onPreview?(currentPreviewRoute, preparedRequestSnapshot())
                        },
                        onOpenInBrowser: makeOpenInBrowserHandler(),
                        onDownload: {
                            isPreviewFullScreen = false
                            Task { await submit() }
                        }
                    )
                }
                #endif
                bottomActionBar
            }
            .navigationTitle(navigationTitleText)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        dismiss()
                    }
                }
            }
        }
    }

    // MARK: - File Identity Card & Single Contextual Preview Button

    private var fileHeaderCard: some View {
        let previewRoute = currentPreviewRoute
        return VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 68, height: 68)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.24), lineWidth: 0.75)
                    )
                Image(systemName: headerIconName)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(.accentColor)
            }

            VStack(spacing: 5) {
                Text(displayFilename)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    Text(fileTypeSummary)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())

                    if let mime = request.mimeType, !mime.isEmpty, mime.lowercased() != fileTypeSummary.lowercased() {
                        Text(mime)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 8) {
                    if let domain = request.sourceDomain, !domain.isEmpty {
                        Label(domain, systemImage: "globe")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    if request.sizeEstimate.bytes != nil {
                        Text("·")
                            .foregroundColor(.secondary.opacity(0.6))
                        Text(request.sizeEstimate.displayText)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.primary.opacity(0.85))
                    }
                }
            }

            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Button {
                        isShowingPreviewSheet = true
                    } label: {
                        Label(previewRoute.buttonTitle, systemImage: "eye")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)

                    if previewRoute.isPlayableMedia {
                        Button {
                            onPreview?(previewRoute, preparedRequestSnapshot())
                        } label: {
                            Label(L10n.tr("Play Online"), systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Color.green.opacity(0.9), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if let browserHandler = makeOpenInBrowserHandler() {
                        Button(action: browserHandler) {
                            Label(L10n.tr("Open in Browser"), systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let reason = previewRoute.unavailableReason {
                    Text(reason)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Download Link & Browser Credentials Indicator

    private var downloadLinkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardEyebrow(isUpdateLinkMode ? "New Download Link" : "Download Link", systemImage: "link")

            TextField("https://example.com/file", text: $editableURLText)
                .font(.subheadline)
                #if os(iOS)
                .keyboardType(.URL)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                #endif
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
                )

            if request.hasBrowserCredentials {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                    Text(L10n.tr("Website credentials: Available"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(16)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Download Destination Card

    private var saveAsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardEyebrow("Download Destination", systemImage: "folder")

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.tr("Filename"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField(L10n.tr("Enter filename"), text: $request.suggestedFilename)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
            }

            Divider().opacity(0.5)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Folder"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("Downloads / \(request.category.rawValue)")
                        .font(.subheadline.weight(.medium))
                }
                Spacer()
                Menu {
                    ForEach(DownloadCategory.allCases) { category in
                        Button {
                            request.category = category
                        } label: {
                            Label(category.rawValue, systemImage: request.category == category ? "checkmark" : "folder")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr("Change"))
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }

            Divider().opacity(0.5)

            HStack {
                Text(L10n.tr("File Extension"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Text(editableExtension.isEmpty ? fileTypeSummary : ".\(editableExtension.lowercased())")
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(16)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Quality Selector (Shown Only for Multi-Representation Sources)

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardEyebrow("Download Quality", systemImage: "sparkles.tv")

            VStack(spacing: 8) {
                ForEach(request.qualityOptions) { option in
                    let isSelected = option.id == selectedQuality?.id
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            request.selectedQualityID = option.id
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(isSelected ? .accentColor : .secondary)
                            Text(option.label)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundColor(.primary)
                            Spacer()
                            if let est = option.estimatedBytes, est > 0 {
                                Text("~\(ByteCountFormatter.string(fromByteCount: est, countStyle: .file))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.2 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Download Information & Status Card

    private var downloadInfoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardEyebrow("Download Information", systemImage: "info.circle")

            if !editableURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Source URL"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(editableURLText)
                        .font(.caption)
                        .foregroundColor(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Divider().opacity(0.5)
            }

            infoRow("File Size", value: request.sizeEstimate.displayText)
            if let duration = request.durationSeconds, duration > 0 {
                infoRow("Duration", value: formatDuration(duration))
            }
            infoRow(
                "Website Credentials",
                value: request.hasBrowserCredentials ? L10n.tr("Available") : L10n.tr("None")
            )

            Divider().opacity(0.5)

            if let match = currentMatch {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor(for: match.status))
                            .frame(width: 9, height: 9)
                        Text(match.status.displayLabel)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if case .downloading = match.status {
                            Text("\(match.progressPercent)%")
                                .font(.caption.weight(.medium))
                                .foregroundColor(.secondary)
                        }
                    }

                    Text(match.name)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    switch match.status {
                    case .downloading, .paused:
                        ProgressView(value: match.progressFraction)
                            .tint(statusColor(for: match.status))
                        Button(L10n.tr("View Download")) {
                            onViewExistingDownload?(match.transferID)
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    case .queued:
                        Button(L10n.tr("View Download")) {
                            onViewExistingDownload?(match.transferID)
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    case .completed:
                        HStack(spacing: 10) {
                            Button(L10n.tr("Open File")) {
                                onOpenExistingFile?(match.transferID)
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                            Button(L10n.tr("Download Again")) {
                                Task { await submit() }
                            }
                            .buttonStyle(.bordered)
                        }
                    case .failed(let reason):
                        Text(reason.isEmpty ? "The download link may have expired." : reason)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 10) {
                            Button(L10n.tr("Retry")) {
                                Task {
                                    do {
                                        try await onRetryExistingDownload?(match.transferID)
                                        dismiss()
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            Button(L10n.tr("Update Link")) {
                                request.mode = .updateLink(transferID: match.transferID)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text(L10n.tr("Existing Transfer"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(L10n.tr("None"))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(16)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Advanced Options (Collapsed by Default)

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $isAdvancedExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                if request.executionEngine == .http {
                    Stepper(value: $request.workerCount, in: 1...16) {
                        HStack {
                            Text(L10n.tr("Connections"))
                                .font(.subheadline)
                            Spacer()
                            Text("\(request.workerCount)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Speed Limit (KB/s, optional)"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("Unlimited", text: $speedLimitText)
                            .font(.subheadline)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Toggle(L10n.tr("Start Immediately"), isOn: $request.autoStart)
                        .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("File Extension Override"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("e.g. mp4", text: $editableExtension)
                        .font(.subheadline)
                        #if os(iOS)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        #endif
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Text(L10n.tr("Changing the file extension does not convert the file format."))
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
            }
            .padding(.top, 12)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.secondary)
                Text(L10n.tr("Advanced Settings"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
            }
        }
        .padding(16)
        .modifier(PreparationGlassCardModifier())
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        let previewRoute = currentPreviewRoute
        return HStack(spacing: 10) {
            // Secondary: In-sheet Preview (never leaves Add Download page)
            Button {
                isShowingPreviewSheet = true
            } label: {
                Label(L10n.tr("Preview"), systemImage: "eye")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundColor(.primary)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)

            // Contextual: Play Online (only for playable video/audio/HLS/DASH resources)
            if previewRoute.isPlayableMedia {
                Button {
                    onPreview?(previewRoute, preparedRequestSnapshot())
                } label: {
                    Label(L10n.tr("Play Online"), systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundColor(.white)
                        .background(Color.green.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            }

            if case .regularWebpage = urlClassification,
               let parsedURL = URL(string: editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)),
               let onOpenInBrowser {
                Button {
                    onOpenInBrowser(parsedURL, preparedRequestSnapshot())
                } label: {
                    Label(L10n.tr("Open in Browser"), systemImage: "safari")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundColor(.white)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            } else if case .unverified = urlClassification {
                if let parsedURL = URL(string: editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let onOpenInBrowser {
                    Button {
                        onOpenInBrowser(parsedURL, preparedRequestSnapshot())
                    } label: {
                        Label(L10n.tr("Open in Browser"), systemImage: "safari")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .foregroundColor(.accentColor)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    runURLClassification()
                } label: {
                    Label(L10n.tr("Retry"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundColor(.primary)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                // Primary: Download / Existing / Update Link
                if let match = currentMatch, case .downloading = match.status, !isUpdateLinkMode {
                    Button {
                        onViewExistingDownload?(match.transferID)
                        dismiss()
                    } label: {
                        Text(L10n.tr("View Existing"))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .foregroundColor(.white)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task { await submit() }
                    } label: {
                        Group {
                            if isSubmitting {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Text(primaryButtonTitle)
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundColor(.white)
                        .background(canSubmit ? Color.accentColor : Color.accentColor.opacity(0.45), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCapsule()
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }

    // MARK: - Helpers

    private func cardEyebrow(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)
            Text(L10n.tr(title).uppercased())
                .font(.caption2.weight(.bold))
                .foregroundColor(.secondary)
        }
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(L10n.tr(label))
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
        }
    }

    private func statusColor(for status: DownloadPreparationMatchStatus) -> Color {
        switch status {
        case .completed: return .green
        case .downloading: return .blue
        case .paused: return .orange
        case .failed: return .red
        case .queued: return .gray
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func preparedRequestSnapshot() -> DownloadPreparationRequest {
        var copy = request
        let trimmedURL = editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = URL(string: trimmedURL) {
            copy.finalURL = parsed
            if copy.sourceURL == nil {
                copy.sourceURL = parsed
            }
        }
        copy.detectedExtension = editableExtension
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let limit = Int64(speedLimitText.trimmingCharacters(in: .whitespacesAndNewlines))
        copy.speedLimitKBps = (limit ?? 0) > 0 ? limit : nil
        return copy
    }

    private func runURLClassification() {
        classificationTask?.cancel()
        let trimmed = editableURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            urlClassification = .invalid
            return
        }

        // Fast initial classification using already-known MIME type / extension.
        let initial = DownloadURLClassifier.classify(
            url: url,
            mimeType: request.mimeType,
            fileExtension: editableExtension.isEmpty ? nil : editableExtension
        )
        if case .unverified = initial {
            urlClassification = .checking
        } else {
            urlClassification = initial
        }

        // Probe headers via lightweight HEAD (never downloads body, cancels on URL change/dismiss).
        let headers = request.requestContext?.customHeaders ?? [:]
        classificationTask = Task {
            var headReq = URLRequest(url: url, timeoutInterval: 8)
            headReq.httpMethod = "HEAD"
            for (k, v) in headers {
                headReq.setValue(v, forHTTPHeaderField: k)
            }
            do {
                let (_, response) = try await URLSession.shared.data(for: headReq)
                guard !Task.isCancelled else { return }
                let http = response as? HTTPURLResponse
                let mime = http?.mimeType ?? response.mimeType
                let disp = http?.value(forHTTPHeaderField: "Content-Disposition")
                urlClassification = DownloadURLClassifier.classify(
                    url: url,
                    mimeType: mime,
                    contentDisposition: disp,
                    fileExtension: editableExtension.isEmpty ? nil : editableExtension
                )
            } catch {
                guard !Task.isCancelled else { return }
                if case .checking = urlClassification {
                    urlClassification = .unverified(reason: error.localizedDescription)
                }
            }
        }
    }

    private func makeOpenInBrowserHandler() -> (() -> Void)? {
        guard let onOpenInBrowser,
              let url = currentPreviewRoute.directURL,
              currentPreviewRoute.canOpenInBrowser(fileExtension: editableExtension) else {
            return nil
        }
        return { [onOpenInBrowser] in
            onOpenInBrowser(url, preparedRequestSnapshot())
        }
    }

    private func submit() async {
        guard canSubmit else { return }
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            try await onConfirmDownload?(preparedRequestSnapshot())
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PreparationGlassCardModifier: ViewModifier {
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

// MARK: - In-Sheet Context-Aware File Preview

private struct DownloadPreparationPreviewSheet: View {
    let route: DownloadPreviewRoute
    let request: DownloadPreparationRequest
    @Binding var isFullScreen: Bool
    let onPlayOnline: () -> Void
    let onOpenInBrowser: (() -> Void)?
    let onDownload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var textSnippet: String?
    @State private var pdfTempURL: URL?
    @State private var isLoadingPreview: Bool = false
    @State private var previewError: String?
    @State private var imageScale: CGFloat = 1.0
    @State private var loadTask: Task<Void, Never>?

    private var canExpandFullScreen: Bool {
        switch route {
        case .image, .pdf, .document:
            return true
        case .audio, .video, .hls, .dash, .archive, .unavailable:
            return false
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    previewBody
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    actionBar
                }
                .padding(16)
            }
            .navigationTitle(request.resolvedFilename)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Close")) {
                        isFullScreen = false
                        dismiss()
                    }
                }
                #if os(iOS)
                if canExpandFullScreen {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            let next = !isFullScreen
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                isFullScreen = next
                            }
                        } label: {
                            Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        }
                        .accessibilityLabel(isFullScreen ? "Exit Full Screen" : "Expand Preview")
                    }
                }
                #endif
            }
        }
        .onAppear { startPartialPreviewIfNeeded() }
        .onDisappear { cleanup() }
    }

    @ViewBuilder
    private var previewBody: some View {
        switch route {
        case .image(let url):
            imagePreview(url: url)

        case .pdf:
            if isLoadingPreview {
                loadingCard(label: L10n.tr("Loading PDF preview…"))
            } else if let pdfTempURL {
                #if canImport(PDFKit)
                PreparationPDFKitPreview(url: pdfTempURL)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .modifier(PreparationGlassCardModifier())
                #else
                metadataCard(icon: "doc.richtext", subtitle: L10n.tr("PDF preview is unavailable on this platform."))
                #endif
            } else {
                metadataCard(icon: "doc.richtext", subtitle: previewError ?? L10n.tr("PDF preview unavailable. You can still download this file."))
            }

        case .document:
            if isLoadingPreview {
                loadingCard(label: L10n.tr("Loading text preview…"))
            } else if let textSnippet {
                ScrollView {
                    Text(textSnippet)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .textSelection(.enabled)
                }
                .modifier(PreparationGlassCardModifier())
            } else {
                metadataCard(icon: "doc.text", subtitle: previewError ?? L10n.tr("Document preview unavailable. Download to open the full file."))
            }

        case .video, .hls, .dash:
            metadataCard(
                icon: "play.rectangle.fill",
                subtitle: L10n.tr("Tap Play Online to stream with your browser cookies and headers, without downloading the file first.")
            )

        case .audio:
            metadataCard(
                icon: "waveform",
                subtitle: L10n.tr("Tap Play Online to listen immediately without downloading the file first.")
            )

        case .archive:
            metadataCard(
                icon: "doc.zipper",
                subtitle: L10n.tr("Archive contents preview is unavailable before download. Download to inspect inside Files.")
            )

        case .unavailable(let reason):
            metadataCard(icon: "doc", subtitle: reason)
        }
    }

    private func imagePreview(url: URL) -> some View {
        ScrollView([.horizontal, .vertical]) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .empty:
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 240)
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(imageScale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    imageScale = max(1.0, min(4.0, value))
                                }
                        )
                case .failure:
                    metadataCard(icon: "photo", subtitle: L10n.tr("Unable to load image preview."))
                @unknown default:
                    EmptyView()
                }
            }
            .padding(8)
        }
        .modifier(PreparationGlassCardModifier())
    }

    private func loadingCard(label: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PreparationGlassCardModifier())
    }

    private func metadataCard(icon: String, subtitle: String) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundColor(.accentColor)
            }
            Text(request.resolvedFilename)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            HStack(spacing: 8) {
                Text(request.detectedExtension.isEmpty ? L10n.tr("File") : request.detectedExtension.uppercased())
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                if let host = request.effectiveURL?.host {
                    Text(host)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if request.sizeEstimate.bytes != nil {
                    Text("·")
                        .foregroundColor(.secondary)
                    Text(request.sizeEstimate.displayText)
                        .font(.caption.weight(.medium))
                }
            }
            if let mime = request.mimeType, !mime.isEmpty {
                Text(mime)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text(subtitle)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PreparationGlassCardModifier())
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if route.isPlayableMedia {
                Button(action: onPlayOnline) {
                    Label(L10n.tr("Play Online"), systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.green.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if let onOpenInBrowser {
                Button(action: onOpenInBrowser) {
                    Label(L10n.tr("Open in Browser"), systemImage: "safari")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button(action: onDownload) {
                Label(L10n.tr("Download"), systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCapsule()
    }

    private func startPartialPreviewIfNeeded() {
        loadTask?.cancel()
        let previewableTextExts: Set<String> = ["txt", "md", "csv", "json", "xml", "html", "htm", "log", "swift", "js", "ts", "py", "css", "yml", "yaml"]
        let ext = request.detectedExtension.lowercased()

        switch route {
        case .document(let url) where previewableTextExts.contains(ext):
            isLoadingPreview = true
            previewError = nil
            loadTask = Task {
                defer { isLoadingPreview = false }
                var req = URLRequest(url: url, timeoutInterval: 12)
                req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
                applyRequestHeaders(to: &req)
                do {
                    let (data, _) = try await URLSession.shared.data(for: req)
                    guard !Task.isCancelled else { return }
                    let capped = data.prefix(65536)
                    if let decoded = String(data: capped, encoding: .utf8) ?? String(data: capped, encoding: .isoLatin1) {
                        textSnippet = decoded
                    } else {
                        previewError = L10n.tr("This document cannot be displayed as text.")
                    }
                } catch {
                    if !Task.isCancelled {
                        previewError = error.localizedDescription
                    }
                }
            }

        case .pdf(let url):
            let maxPreviewBytes: Int64 = 15 * 1024 * 1024
            if let knownBytes = request.sizeEstimate.bytes, knownBytes > maxPreviewBytes {
                previewError = L10n.tr("PDF is larger than 15 MB. Download it to view the complete document.")
                return
            }
            isLoadingPreview = true
            previewError = nil
            loadTask = Task {
                defer { isLoadingPreview = false }
                var req = URLRequest(url: url, timeoutInterval: 15)
                applyRequestHeaders(to: &req)
                do {
                    let (data, _) = try await URLSession.shared.data(for: req)
                    guard !Task.isCancelled else { return }
                    if Int64(data.count) > maxPreviewBytes {
                        previewError = L10n.tr("PDF is larger than 15 MB. Download it to view the complete document.")
                        return
                    }
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("lid_preview_\(UUID().uuidString).pdf")
                    try data.write(to: tempURL, options: .atomic)
                    pdfTempURL = tempURL
                } catch {
                    if !Task.isCancelled {
                        previewError = error.localizedDescription
                    }
                }
            }

        default:
            break
        }
    }

    private func applyRequestHeaders(to urlRequest: inout URLRequest) {
        if let ctx = request.requestContext {
            for (k, v) in ctx.customHeaders {
                urlRequest.setValue(v, forHTTPHeaderField: k)
            }
        }
    }

    private func cleanup() {
        loadTask?.cancel()
        loadTask = nil
        if let pdfTempURL {
            try? FileManager.default.removeItem(at: pdfTempURL)
            self.pdfTempURL = nil
        }
    }
}

#if canImport(PDFKit)
#if canImport(UIKit)
private struct PreparationPDFKitPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
#elseif canImport(AppKit)
private struct PreparationPDFKitPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
#endif
#endif
#endif
