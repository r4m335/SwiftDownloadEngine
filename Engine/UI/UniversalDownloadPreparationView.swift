#if canImport(SwiftUI)
import SwiftUI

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

    @Environment(\.dismiss) private var dismiss

    public var existingTransfers: [UnifiedTransfer]
    public var onPreview: ((DownloadPreviewRoute, DownloadPreparationRequest) -> Void)?
    public var onConfirmDownload: ((DownloadPreparationRequest) async throws -> Void)?
    public var onViewExistingDownload: ((String) -> Void)?
    public var onOpenExistingFile: ((String) -> Void)?
    public var onRetryExistingDownload: ((String) async throws -> Void)?

    public init(
        request: DownloadPreparationRequest,
        existingTransfers: [UnifiedTransfer] = [],
        onPreview: ((DownloadPreviewRoute, DownloadPreparationRequest) -> Void)? = nil,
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
            ScrollView {
                VStack(spacing: 16) {
                    fileHeaderCard

                    if isUpdateLinkMode || request.mode == .newHTTP {
                        downloadLinkSection
                    }

                    statusSection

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
                            .padding(12)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(groupedBackgroundColor)
            .safeAreaInset(edge: .bottom, spacing: 0) {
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

    // MARK: - File Header & Single Contextual Preview Button

    private var fileHeaderCard: some View {
        let previewRoute = currentPreviewRoute
        return VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 60, height: 60)
                Image(systemName: headerIconName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(.accentColor)
            }

            VStack(spacing: 4) {
                Text(displayFilename)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(metadataSubtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            VStack(spacing: 6) {
                Button {
                    onPreview?(previewRoute, preparedRequestSnapshot())
                } label: {
                    Label(previewRoute.buttonTitle, systemImage: previewRoute.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(!previewRoute.isAvailable)

                if let reason = previewRoute.unavailableReason {
                    Text(reason)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Download Link & Browser Credentials Indicator

    private var downloadLinkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(isUpdateLinkMode ? "New Download Link" : "Download Link")

            VStack(alignment: .leading, spacing: 10) {
                TextField("https://example.com/file", text: $editableURLText)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    #endif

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
            .padding(14)
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Existing Download Status Detection

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Download Status")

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
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Text(L10n.tr("No existing download"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(14)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: - Save As Section

    private var saveAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Save As")

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Filename"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Enter filename"), text: $request.suggestedFilename)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Save Location"))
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
                        Text(L10n.tr("Change"))
                            .font(.subheadline.weight(.medium))
                    }
                }

                Divider()

                HStack {
                    Text(L10n.tr("File Type"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(fileTypeSummary)
                        .font(.subheadline.weight(.medium))
                }
            }
            .padding(14)
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Quality Selector (Shown Only for Multi-Representation Sources)

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Video Quality")

            VStack(spacing: 0) {
                ForEach(Array(request.qualityOptions.enumerated()), id: \.element.id) { index, option in
                    let isSelected = option.id == selectedQuality?.id
                    Button {
                        request.selectedQualityID = option.id
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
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
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                    .buttonStyle(.plain)

                    if index < request.qualityOptions.count - 1 {
                        Divider().padding(.leading, 42)
                    }
                }
            }
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Download Information

    private var downloadInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Download Information")

            VStack(spacing: 10) {
                infoRow("File Size", value: request.sizeEstimate.displayText)
                infoRow("File Type", value: fileTypeSummary)
                if let domain = request.sourceDomain {
                    infoRow("Source Website", value: domain)
                }
                if let duration = request.durationSeconds, duration > 0 {
                    infoRow("Duration", value: formatDuration(duration))
                }
                if request.hasBrowserCredentials {
                    infoRow("Website Credentials", value: "Available")
                }
            }
            .padding(14)
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Advanced Options (Collapsed by Default)

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(L10n.tr("Advanced"), isExpanded: $isAdvancedExpanded) {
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
                                .textFieldStyle(.roundedBorder)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                        }

                        Toggle(L10n.tr("Start Immediately"), isOn: $request.autoStart)
                            .font(.subheadline)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("File Extension Override"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. mp4", text: $editableExtension)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            #endif
                        Text(L10n.tr("Changing the file extension does not convert the file format."))
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                }
                .padding(.top, 10)
            }
            .font(.subheadline.weight(.semibold))
            .padding(14)
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if let match = currentMatch, case .downloading = match.status, !isUpdateLinkMode {
                    Button {
                        onViewExistingDownload?(match.transferID)
                        dismiss()
                    } label: {
                        Text(L10n.tr("View Existing Download"))
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task { await submit() }
                    } label: {
                        Group {
                            if isSubmitting {
                                ProgressView()
                            } else {
                                Text(primaryButtonTitle)
                                    .fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(L10n.tr(title))
            .font(.footnote.weight(.semibold))
            .foregroundColor(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 4)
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
#endif
