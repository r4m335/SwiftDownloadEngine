#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(QuickLook)
import QuickLook
#endif

/// Screen 3: Download Details Screen displaying file identity, progress, transfer metadata,
/// integrity verification, network rules, and state-appropriate actions in the app's glass UI.
public struct DownloadDetailsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    public let transferID: String

    @Environment(\.presentationMode) private var presentationMode
    @State private var showingDeleteAlert = false
    @State private var isCalculatingHash = false
    @State private var hashProgress: Double = 0.0
    @State private var calculatedHash: String? = nil
    @State private var hashError: String? = nil
    @State private var quickLookURL: URL? = nil
    @State private var playerMediaURL: URL? = nil
    @State private var playerMediaTitle: String = ""
    @State private var showingRefreshSheet: Bool = false
    @State private var hlsRecord: HLSTransferRecord? = nil
    @State private var isLoadingHLSSegments = false
    @State private var lastKnownTransfer: UnifiedTransfer? = nil
    public let libraryStore: LIDLibraryStore

    public init(viewModel: DownloadManagerViewModel, transferID: String, libraryStore: LIDLibraryStore = .shared) {
        self.viewModel = viewModel
        self.transferID = transferID
        self.libraryStore = libraryStore
        let initial = viewModel.unifiedTransfers.first(where: { $0.id == transferID })
            ?? viewModel.downloads.first(where: { $0.id == transferID }).map { UnifiedTransfer(from: $0) }
        self._lastKnownTransfer = State(initialValue: initial)
    }

    public init(viewModel: DownloadManagerViewModel, transfer: UnifiedTransfer, libraryStore: LIDLibraryStore = .shared) {
        self.viewModel = viewModel
        self.transferID = transfer.id
        self.libraryStore = libraryStore
        self._lastKnownTransfer = State(initialValue: transfer)
    }

    public init(viewModel: DownloadManagerViewModel, download: DownloadSnapshot, libraryStore: LIDLibraryStore = .shared) {
        self.viewModel = viewModel
        self.transferID = download.id
        self.libraryStore = libraryStore
        self._lastKnownTransfer = State(initialValue: UnifiedTransfer(from: download))
    }

    private var liveTransfer: UnifiedTransfer? {
        if let found = viewModel.unifiedTransfers.first(where: { $0.id == transferID }) {
            return found
        }
        if let snap = viewModel.downloads.first(where: { $0.id == transferID }) {
            return UnifiedTransfer(from: snap)
        }
        return nil
    }

    private var currentTransfer: UnifiedTransfer? {
        liveTransfer ?? lastKnownTransfer
    }

    private var currentSnapshot: DownloadSnapshot? {
        viewModel.downloads.first { $0.id == transferID }
    }

    public var body: some View {
        Group {
            if let transfer = currentTransfer {
                httpDetailsView(transfer, snapshot: currentSnapshot)
            } else {
                ZStack {
                    FilesGlassBackdrop()
                        .ignoresSafeArea()
                    VStack(spacing: 12) {
                        Image(systemName: "questionmark.folder")
                            .font(.system(size: 38))
                            .foregroundColor(.secondary)
                        Text(L10n.tr("Transfer Not Found"))
                            .font(.headline)
                            .foregroundColor(.secondary)
                        Text(L10n.tr("This transfer may have been removed."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .modifier(DownloadDetailsGlassCardModifier())
                    .padding(24)
                }
                .navigationTitle(L10n.tr("Details"))
            }
        }
        .onAppear {
            if let live = liveTransfer {
                lastKnownTransfer = live
            }
        }
        .onChange(of: liveTransfer) { updated in
            if let updated {
                lastKnownTransfer = updated
            }
        }
    }

    // MARK: - Main Glass Details Layout

    @ViewBuilder
    private func httpDetailsView(_ transfer: UnifiedTransfer, snapshot: DownloadSnapshot?) -> some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    fileIdentityCard(transfer, snapshot: snapshot)

                    progressCard(transfer, snapshot: snapshot)

                    if let reason = transfer.failureReason {
                        failureCard(reason, transfer: transfer)
                    }

                    if transfer.type == .hls {
                        hlsSegmentsCard
                    }

                    transferInfoCard(transfer, snapshot: snapshot)

                    networkRulesCard(transfer)

                    if let snap = snapshot {
                        integrityCard(snap)
                    }

                    actionsCard(transfer)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(L10n.tr("Details"))
        .task(id: transfer.id) {
            await monitorHLSTransferRecord(for: transfer.id)
        }
        .filePreviewSheet(item: $quickLookURL)
        .lidPlayerPresentation(url: $playerMediaURL, title: playerMediaTitle)
        .alert(L10n.tr("Remove Download"), isPresented: $showingDeleteAlert) {
            Button(L10n.tr("Remove Entry Only"), role: .none) {
                Task { @MainActor in
                    do {
                        try await viewModel.removeTransfer(id: transfer.id, deleteFiles: false)
                    } catch {
                        PipelineLogger.shared.log(stage: .ui, message: "Failed to remove transfer \(transfer.id): \(error)")
                    }
                    presentationMode.wrappedValue.dismiss()
                }
            }
            Button(L10n.tr("Delete File from Disk"), role: .destructive) {
                Task { @MainActor in
                    do {
                        try await viewModel.removeTransfer(id: transfer.id, deleteFiles: true)
                    } catch {
                        PipelineLogger.shared.log(stage: .ui, message: "Failed to remove transfer \(transfer.id): \(error)")
                    }
                    do {
                        try libraryStore.deleteMediaFile(url: transfer.destinationURL)
                    } catch {
                        PipelineLogger.shared.log(stage: .ui, message: "Failed to delete media file from library: \(error)")
                    }
                    presentationMode.wrappedValue.dismiss()
                }
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Do you want to keep or delete the downloaded file from disk?"))
        }
        .sheet(isPresented: $showingRefreshSheet) {
            UniversalDownloadPreparationView(
                request: viewModel.makeUpdateLinkPreparationRequest(for: transfer),
                existingTransfers: viewModel.unifiedTransfers,
                onConfirmDownload: { req in
                    try await viewModel.executePreparedDownload(req)
                },
                onRetryExistingDownload: { id in
                    try await viewModel.recoveryManager.retry(transferID: id)
                    await viewModel.refreshSnapshots()
                }
            )
        }
    }

    // MARK: - 1. File Information Card

    private func fileIdentityCard(_ transfer: UnifiedTransfer, snapshot: DownloadSnapshot?) -> some View {
        let ext = transfer.destinationURL.pathExtension.uppercased()
        let mime = preferredMIMEType(for: transfer.destinationURL)
        let sourceHost = URL(string: transfer.source)?.host

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(detailAccentColor(for: transfer.state).opacity(0.14))
                        .frame(width: 56, height: 56)
                    Image(systemName: fileIconName(for: transfer))
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(detailAccentColor(for: transfer.state))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Text(transfer.name)
                            .font(.headline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button {
                            copyToClipboard(transfer.name, message: L10n.tr("Filename copied"))
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("Copy filename"))
                    }

                    HStack(spacing: 6) {
                        TypeBadge(type: transfer.type)
                        if let snap = snapshot {
                            StatusBadge(state: snap.state)
                        } else {
                            UnifiedStatusBadge(state: transfer.state)
                        }
                    }
                }
            }

            Divider().opacity(0.5)

            HStack(spacing: 12) {
                if !ext.isEmpty {
                    metadataPill(ext, icon: "doc")
                }
                if let mime {
                    Text(mime)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let total = transfer.totalBytes {
                    Text(UIFormatters.formatBytes(total))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundColor(.primary)
                }
            }

            if let sourceHost, !sourceHost.isEmpty {
                Label(sourceHost, systemImage: "globe")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - 2. Progress Card

    private func progressCard(_ transfer: UnifiedTransfer, snapshot: DownloadSnapshot?) -> some View {
        let accent = detailAccentColor(for: transfer.state)
        return VStack(alignment: .leading, spacing: 14) {
            cardEyebrow(transfer.state == .completed ? "Completed" : "Transfer Progress", systemImage: transfer.state == .completed ? "checkmark.circle.fill" : "chart.bar.fill", tint: accent)

            if transfer.state == .completed {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("Download Complete"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Text(UIFormatters.formatBytes(transfer.totalBytes ?? transfer.completedBytes))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if let snap = snapshot {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(L10n.tr("Avg Speed"))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(UIFormatters.formatSpeed(snap.averageBytesPerSecond))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(.primary)
                        }
                    }
                }
            } else {
                HStack(spacing: 16) {
                    TransferDetailsProgressRing(
                        progress: transfer.progressFraction,
                        color: accent
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text(
                            L10n.tr(
                                "%@ of %@",
                                String(describing: UIFormatters.formatBytes(transfer.completedBytes)),
                                String(describing: transfer.totalBytes.map(UIFormatters.formatBytes) ?? "Unknown")
                            )
                        )
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundColor(.primary)

                        ProgressView(value: max(0.0, min(transfer.progressFraction, 1.0)))
                            .tint(accent)

                        HStack(spacing: 12) {
                            Label(UIFormatters.formatSpeed(transfer.downloadSpeedBytesPerSecond), systemImage: "speedometer")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)

                            if let snap = snapshot {
                                Label(UIFormatters.formatTimeInterval(snap.estimatedTimeRemaining), systemImage: "clock")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                if let snap = snapshot {
                    Divider().opacity(0.5)
                    HStack {
                        metricCell(title: "Avg Speed", value: UIFormatters.formatSpeed(snap.averageBytesPerSecond))
                        Spacer()
                        metricCell(title: "Elapsed", value: UIFormatters.formatTimeInterval(snap.elapsedTime))
                        Spacer()
                        metricCell(title: "Priority", value: priorityLabel(for: snap.priority))
                    }
                }
            }
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - Failure Diagnostics Card

    private func failureCard(_ reason: String, transfer: UnifiedTransfer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardEyebrow("Error Information", systemImage: "exclamationmark.triangle.fill", tint: .red)

            Text(reason)
                .font(.subheadline)
                .foregroundColor(.red)

            HStack(spacing: 10) {
                Button {
                    Task { @MainActor in
                        await viewModel.retryTransfer(transfer)
                    }
                } label: {
                    Label(L10n.tr("Retry"), systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showingRefreshSheet = true
                } label: {
                    Label(L10n.tr("Update Link"), systemImage: "link")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.red.opacity(0.24), lineWidth: 0.75)
        )
    }

    // MARK: - HLS Segment Details Card

    private var hlsSegmentsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardEyebrow("HLS Download", systemImage: "film.stack", tint: .purple)

            if isLoadingHLSSegments && hlsRecord == nil {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.tr("Loading HLS details..."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let record = hlsRecord {
                let downloaded = record.completedSegmentCount
                let total = max(0, record.totalSegments)
                let remaining = max(0, total - downloaded)
                let progressPercent = total > 0
                    ? String(format: "%.1f%%", record.downloadFraction * 100.0)
                    : "0.0%"
                let assemblyStatusText: String = {
                    switch record.assemblyState {
                    case .notStarted: return "Waiting"
                    case .inProgress: return "Assembling"
                    case .completed: return "Completed"
                    case .failed: return "Failed"
                    }
                }()

                infoPair("Segments Downloaded", value: "\(downloaded) / \(total)")
                infoPair("Remaining Segments", value: "\(remaining)")
                infoPair("Download Progress", value: progressPercent)
                infoPair("Assembly Status", value: assemblyStatusText)
            } else {
                Text(L10n.tr("HLS segment checkpoints are unavailable for this transfer."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - 3. Transfer Information Card

    private func transferInfoCard(_ transfer: UnifiedTransfer, snapshot: DownloadSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardEyebrow("Transfer Information", systemImage: "info.circle", tint: .blue)

            copyableRow(
                label: L10n.tr("Source URL"),
                value: transfer.source,
                toastMessage: L10n.tr("Source URL copied")
            )

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.tr("Destination"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(transfer.destinationURL.deletingLastPathComponent().lastPathComponent + " / " + transfer.destinationURL.lastPathComponent)
                    .font(.subheadline)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            Divider().opacity(0.5)

            infoPair("Enqueued At", value: transfer.createdAt.formatted(date: .abbreviated, time: .shortened))

            if let modDate = fileModificationDate(for: transfer.destinationURL) {
                infoPair("Last Modified", value: modDate.formatted(date: .abbreviated, time: .shortened))
            }

            if let snap = snapshot {
                infoPair("Priority", value: priorityLabel(for: snap.priority))
            }

            Divider().opacity(0.5)

            copyableRow(
                label: L10n.tr("Download ID"),
                value: transfer.id,
                toastMessage: L10n.tr("Download ID copied")
            )
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - Network Rules Card

    private func networkRulesCard(_ transfer: UnifiedTransfer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            cardEyebrow("Network Rules", systemImage: "wifi", tint: .teal)

            Toggle(L10n.tr("Wi-Fi Only (Disable Cellular)"), isOn: Binding(
                get: { currentSnapshot?.networkPolicy == .wifiOnly || transfer.networkPolicy == .wifiOnly },
                set: { isWifiOnly in
                    let policy: DownloadNetworkPolicy = isWifiOnly ? .wifiOnly : .anyNetwork
                    Task { @MainActor in
                        await viewModel.updateNetworkPolicy(for: transfer.id, policy: policy)
                    }
                }
            ))
            .font(.subheadline.weight(.medium))

            Text(L10n.tr("When enabled, this download will not use cellular data or metered networks."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - Integrity Verification Card

    private func integrityCard(_ snap: DownloadSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            cardEyebrow("Integrity Verification", systemImage: "checkmark.shield", tint: .green)

            infoPair("Verification Status", value: checksumString(snap.checksumOutcome))

            if let hash = calculatedHash {
                copyableRow(
                    label: L10n.tr("Calculated SHA-256"),
                    value: hash,
                    toastMessage: L10n.tr("SHA-256 copied")
                )
            }

            if let err = hashError {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if isCalculatingHash {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Calculating SHA-256... %@%%", String(describing: Int(hashProgress * 100))))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ProgressView(value: hashProgress)
                }
            } else if FileManager.default.fileExists(atPath: snap.destinationURL.path) {
                Button {
                    runChecksumVerification(for: snap)
                } label: {
                    Label(calculatedHash == nil ? "Verify File Integrity (SHA-256)" : "Recalculate SHA-256", systemImage: "checkmark.shield")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - 4. Actions Card

    private func actionsCard(_ transfer: UnifiedTransfer) -> some View {
        VStack(spacing: 10) {
            if transfer.state == .completed {
                if transfer.destinationURL.isPlayableMedia {
                    Button {
                        playerMediaTitle = transfer.name
                        playerMediaURL = transfer.destinationURL
                    } label: {
                        Label(L10n.tr("Play in LID Player"), systemImage: "play.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.green, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        quickLookURL = transfer.destinationURL
                    } label: {
                        Label(L10n.tr("Open File"), systemImage: "doc.text")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if transfer.state == .downloading {
                Button {
                    Task { @MainActor in await tryLoggedAsync({ try await viewModel.pauseTransfer(id: transfer.id) }) }
                } label: {
                    Label(L10n.tr("Pause Download"), systemImage: "pause.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.orange)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if transfer.state == .paused {
                Button {
                    Task { @MainActor in await tryLoggedAsync({ try await viewModel.resumeTransfer(id: transfer.id) }) }
                } label: {
                    Label(L10n.tr("Resume Download"), systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.green, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showingRefreshSheet = true
                } label: {
                    Label(L10n.tr("Update Download Link"), systemImage: "link")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if transfer.canRetry {
                Button {
                    Task { @MainActor in await viewModel.retryTransfer(transfer) }
                } label: {
                    Label(L10n.tr("Retry Download"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showingRefreshSheet = true
                } label: {
                    Label(L10n.tr("Update Download Link"), systemImage: "link")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    presentationMode.wrappedValue.dismiss()
                    viewModel.startBrowserLinkRefresh(for: transfer)
                } label: {
                    Label(L10n.tr("Refresh Link from Browser"), systemImage: "safari")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button(role: .destructive) {
                showingDeleteAlert = true
            } label: {
                Label(L10n.tr("Remove from Queue"), systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.red.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(DownloadDetailsGlassCardModifier())
    }

    // MARK: - Helpers

    private func cardEyebrow(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.bold))
                .foregroundColor(tint)
            Text(L10n.tr(title).uppercased())
                .font(.caption2.weight(.bold))
                .foregroundColor(.secondary)
        }
    }

    private func metadataPill(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.semibold))
            .foregroundColor(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.tr(title))
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundColor(.primary)
        }
    }

    private func infoPair(_ label: String, value: String) -> some View {
        HStack {
            Text(L10n.tr(label))
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
    }

    private func copyableRow(label: String, value: String, toastMessage: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.caption)
                    .foregroundColor(.primary.opacity(0.85))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 4)
            Button {
                copyToClipboard(value, message: toastMessage)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(label)")
        }
    }

    private func fileIconName(for transfer: UnifiedTransfer) -> String {
        if transfer.type == .hls || transfer.type == .dash { return "film.stack" }
        if transfer.destinationURL.isPlayableMedia { return "film" }
        let ext = transfer.destinationURL.pathExtension.lowercased()
        switch ext {
        case "pdf": return "doc.richtext"
        case "zip", "rar", "tar", "gz", "7z": return "doc.zipper"
        case "jpg", "jpeg", "png", "webp", "heic", "gif": return "photo"
        case "mp3", "m4a", "aac", "wav", "flac", "ogg": return "waveform"
        default: return "doc.fill"
        }
    }

    private func preferredMIMEType(for url: URL) -> String? {
        let ext = url.pathExtension
        guard !ext.isEmpty else { return nil }
        return UTType(filenameExtension: ext)?.preferredMIMEType
    }

    private func fileModificationDate(for url: URL) -> Date? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    private func loadHLSTransferRecord(for id: String) async {
        guard currentTransfer?.type == .hls else { return }
        if hlsRecord == nil {
            isLoadingHLSSegments = true
        }
        let record = await viewModel.hlsTransferRecord(for: id)
        guard !Task.isCancelled else { return }
        if record != hlsRecord {
            hlsRecord = record
        }
        isLoadingHLSSegments = false
    }

    private func monitorHLSTransferRecord(for id: String) async {
        guard currentTransfer?.type == .hls else { return }
        await loadHLSTransferRecord(for: id)

        while !Task.isCancelled {
            if let transfer = currentTransfer, transfer.isTerminal {
                break
            }
            if let record = hlsRecord, record.isTerminal {
                break
            }

            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { /* Task cancelled */ }
            if Task.isCancelled { break }

            if let updatedRecord = await viewModel.hlsTransferRecord(for: id) {
                if updatedRecord != hlsRecord {
                    hlsRecord = updatedRecord
                }
                if updatedRecord.isTerminal {
                    break
                }
            }
        }
    }

    private func copyToClipboard(_ text: String, message: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        viewModel.showNotification(message)
    }

    private func priorityLabel(for priority: DownloadPriority) -> String {
        switch priority {
        case .low: return "Low"
        case .normal: return "Normal"
        case .high: return "High"
        }
    }

    private func checksumString(_ outcome: ChecksumOutcome) -> String {
        switch outcome {
        case .notChecked: return "Not Verified"
        case .verified(let sha): return "Verified (\(sha.prefix(8))...)"
        case .mismatch(let expected, _): return "Mismatch (Expected \(expected.prefix(8))...)"
        }
    }

    private func runChecksumVerification(for download: DownloadSnapshot) {
        guard !isCalculatingHash else { return }
        isCalculatingHash = true
        hashProgress = 0.0
        hashError = nil
        let url = download.destinationURL

        Task(priority: .userInitiated) {
            do {
                let hash = try await FileHasher.computeSHA256(for: url) { progress in
                    Task { @MainActor in
                        self.hashProgress = progress
                    }
                }
                self.calculatedHash = hash
                self.isCalculatingHash = false
            } catch {
                self.hashError = "Verification error: \(error.localizedDescription)"
                self.isCalculatingHash = false
            }
        }
    }

    private func detailAccentColor(for state: UnifiedTransferState) -> Color {
        switch state {
        case .downloading: return .blue
        case .completed: return .green
        case .paused: return .orange
        case .failed: return .red
        case .preparing: return .indigo
        case .queued: return .gray
        case .seeding: return .purple
        }
    }
}

private struct DownloadDetailsGlassCardModifier: ViewModifier {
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

private struct TransferDetailsProgressRing: View {
    let progress: Double
    let color: Color

    var body: some View {
        let clamped = max(0.0, min(progress, 1.0))
        ZStack {
            Circle()
                .stroke(color.opacity(0.18), lineWidth: 6)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: clamped)

            Text("\(Int(clamped * 100))%")
                .scaledFont(size: 14, weight: .bold, relativeTo: .caption)
                .monospacedDigit()
                .foregroundColor(.primary)
        }
        .frame(width: 68, height: 68)
    }
}
#endif
