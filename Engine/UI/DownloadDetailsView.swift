#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(QuickLook)
import QuickLook
#endif

/// Screen 3: Download Details Screen displaying URL/Info-hash, swarm metrics, progress, speed, status, and error details.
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
                VStack(spacing: 12) {
                    Text(L10n.tr("Transfer Not Found"))
                        .font(.headline)
                        .foregroundColor(.secondary)
                    Text(L10n.tr("This transfer may have been removed."))
                        .font(.caption)
                        .foregroundColor(.secondary)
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

    // MARK: - HTTP Details View

    @ViewBuilder
    private func httpDetailsView(_ transfer: UnifiedTransfer, snapshot: DownloadSnapshot?) -> some View {
        List {
            // Header Status & Progress
            Section {
                HStack(spacing: 14) {
                    TransferDetailsProgressRing(
                        progress: transfer.progressFraction,
                        color: detailAccentColor(for: transfer.state)
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text(transfer.name)
                            .font(.headline.bold())
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            TypeBadge(type: transfer.type)
                            if let snap = snapshot {
                                StatusBadge(state: snap.state)
                            } else {
                                UnifiedStatusBadge(state: transfer.state)
                            }
                        }

                        Text(L10n.tr("%@ of %@", String(describing: UIFormatters.formatBytes(transfer.completedBytes)), String(describing: transfer.totalBytes.map(UIFormatters.formatBytes) ?? "Unknown")))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
            }

            // Failure Diagnostics
            if let reason = transfer.failureReason {
                Section(header: Text(L10n.tr("Error Information"))) {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(reason)
                            .font(.body)
                            .foregroundColor(.red)
                    }

                    // Recovery Actions for failed transfers
                    Button {
                        Task { @MainActor in
                            await viewModel.retryTransfer(transfer)
                        }
                    } label: {
                        Label(L10n.tr("Retry Download"), systemImage: "arrow.clockwise")
                            .font(.headline)
                            .foregroundColor(.blue)
                    }

                    Button {
                        showingRefreshSheet = true
                    } label: {
                        Label(L10n.tr("Update Download Link"), systemImage: "link")
                            .font(.headline)
                    }

                    Button {
                        presentationMode.wrappedValue.dismiss()
                        viewModel.startBrowserLinkRefresh(for: transfer)
                    } label: {
                        Label(L10n.tr("Refresh Link from Browser"), systemImage: "safari")
                            .font(.headline)
                    }
                }
            }

            // Transfer Metrics
            Section(header: Text(L10n.tr("Transfer Metrics"))) {
                DetailRow(label: "Current Speed", value: UIFormatters.formatSpeed(transfer.downloadSpeedBytesPerSecond))
                if let snap = snapshot {
                    DetailRow(label: "Average Speed", value: UIFormatters.formatSpeed(snap.averageBytesPerSecond))
                    DetailRow(label: "Time Remaining", value: UIFormatters.formatTimeInterval(snap.estimatedTimeRemaining))
                    DetailRow(label: "Elapsed Time", value: UIFormatters.formatTimeInterval(snap.elapsedTime))
                    DetailRow(label: "Priority", value: priorityLabel(for: snap.priority))
                }
            }

            if transfer.type == .hls {
                hlsSegmentsSection
            }

            // Integrity & Checksums
            if let snap = snapshot {
                Section(header: Text(L10n.tr("Integrity Verification"))) {
                    DetailRow(label: "Verification Status", value: checksumString(snap.checksumOutcome))

                    if let hash = calculatedHash {
                        DetailRow(label: "Calculated SHA-256", value: hash)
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
                                .progressViewStyle(LinearProgressViewStyle())
                        }
                        .padding(.vertical, 4)
                    } else if FileManager.default.fileExists(atPath: snap.destinationURL.path) {
                        Button {
                            runChecksumVerification(for: snap)
                        } label: {
                            Label(calculatedHash == nil ? "Verify File Integrity (SHA-256)" : "Recalculate SHA-256", systemImage: "checkmark.shield")
                        }
                    }
                }
            }

            // Network Rules
            Section(
                header: Text(L10n.tr("Network Rules")),
                footer: Text(L10n.tr("When 'Wi-Fi Only' is enabled, this download will not use cellular data or expensive metered networks."))
            ) {
                Toggle(L10n.tr("Wi-Fi Only (Disable Cellular)"), isOn: Binding(
                    get: { currentSnapshot?.networkPolicy == .wifiOnly || transfer.networkPolicy == .wifiOnly },
                    set: { isWifiOnly in
                        let policy: DownloadNetworkPolicy = isWifiOnly ? .wifiOnly : .anyNetwork
                        Task { @MainActor in
                            await viewModel.updateNetworkPolicy(for: transfer.id, policy: policy)
                        }
                    }
                ))
            }

            // File & Location Details
            Section(header: Text(L10n.tr("File Details"))) {
                DetailRow(label: "Destination", value: transfer.destinationURL.path)
                DetailRow(label: "Source URL", value: transfer.source)
                DetailRow(label: "Download ID", value: transfer.id)
                DetailRow(label: "Enqueued At", value: transfer.createdAt.formatted())
            }

            // Control Operations
            Section {
                if transfer.state == .downloading {
                    Button {
                        Task { @MainActor in await tryLoggedAsync({ try await viewModel.pauseTransfer(id: transfer.id) }) }
                    } label: {
                        Label(L10n.tr("Pause Download"), systemImage: "pause.fill")
                            .foregroundColor(.orange)
                    }
                } else if transfer.state == .paused {
                    Button {
                        Task { @MainActor in await tryLoggedAsync({ try await viewModel.resumeTransfer(id: transfer.id) }) }
                    } label: {
                        Label(L10n.tr("Resume Download"), systemImage: "play.fill")
                            .foregroundColor(.green)
                    }
                    Button {
                        showingRefreshSheet = true
                    } label: {
                        Label(L10n.tr("Update Download Link"), systemImage: "link")
                    }
                } else if transfer.canRetry {
                    Button {
                        Task { @MainActor in await viewModel.retryTransfer(transfer) }
                    } label: {
                        Label(L10n.tr("Retry Download"), systemImage: "arrow.clockwise")
                            .foregroundColor(.blue)
                    }
                    Button {
                        showingRefreshSheet = true
                    } label: {
                        Label(L10n.tr("Update Download Link"), systemImage: "link")
                    }
                    Button {
                        presentationMode.wrappedValue.dismiss()
                        viewModel.startBrowserLinkRefresh(for: transfer)
                    } label: {
                        Label(L10n.tr("Refresh Link from Browser"), systemImage: "safari")
                    }
                } else if transfer.state == .completed {
                    if transfer.destinationURL.isPlayableMedia {
                        Button {
                            playerMediaTitle = transfer.name
                            playerMediaURL = transfer.destinationURL
                        } label: {
                            Label(L10n.tr("Play in LID Player"), systemImage: "play.circle.fill")
                                .font(.body.weight(.semibold))
                                .foregroundColor(.green)
                        }
                    } else {
                        Button {
                            quickLookURL = transfer.destinationURL
                        } label: {
                            Label(L10n.tr("Open File"), systemImage: "doc.text")
                                .foregroundColor(.blue)
                        }
                    }
                }

                Button(role: .destructive) {
                    showingDeleteAlert = true
                } label: {
                    Label(L10n.tr("Remove from Queue"), systemImage: "trash")
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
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
            #if canImport(SwiftUI)
            UpdateDownloadLinkSheet(
                viewModel: viewModel,
                transfer: transfer,
                onDismiss: { showingRefreshSheet = false }
            )
            #endif
        }
    }

    // MARK: - HLS Segment Details

    @ViewBuilder
    private var hlsSegmentsSection: some View {
        Section(header: Text(L10n.tr("HLS Download"))) {
            if isLoadingHLSSegments && hlsRecord == nil {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.tr("Loading HLS details..."))
                        .foregroundColor(.secondary)
                }
            } else if let record = hlsRecord {
                let downloaded = record.completedSegmentCount
                let total = max(0, record.totalSegments)
                let remaining = max(0, total - downloaded)
                let progressPercent: String = total > 0
                    ? String(format: "%.1f%%", record.downloadFraction * 100.0)
                    : "0.0%"
                let assemblyStatusText: String = {
                    switch record.assemblyState {
                    case .notStarted:
                        return "Waiting"
                    case .inProgress:
                        return "Assembling"
                    case .completed:
                        return "Completed"
                    case .failed:
                        return "Failed"
                    }
                }()

                DetailRow(label: "Segments Downloaded", value: "\(downloaded) / \(total)")
                DetailRow(label: "Remaining Segments", value: "\(remaining)")
                DetailRow(label: "Download Progress", value: progressPercent)
                DetailRow(label: "Assembly Status", value: assemblyStatusText)
            } else {
                Text(L10n.tr("HLS segment checkpoints are unavailable for this transfer."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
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
        case .low:
            return "Low"
        case .normal:
            return "Normal"
        case .high:
            return "High"
        }
    }

    private func checksumString(_ outcome: ChecksumOutcome) -> String {
        switch outcome {
        case .notChecked:
            return "Not Verified"
        case .verified(let sha):
            return "Verified (\(sha.prefix(8))...)"
        case .mismatch(let expected, _):
            return "Mismatch (Expected \(expected.prefix(8))...)"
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

    private func loadFiles(for infoHash: String) {
        isLoadingFiles = true
        Task { @MainActor in
            let fetched = await viewModel.fetchTorrentFiles(for: infoHash)
            self.torrentFiles = fetched
            self.isLoadingFiles = false
        }
    }

    private func loadTrackers(for infoHash: String) {
        isLoadingTrackers = true
        Task { @MainActor in
            let fetched = await viewModel.fetchTrackers(for: infoHash)
            self.torrentTrackers = fetched
            self.isLoadingTrackers = false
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

private struct TransferDetailsProgressRing: View {
    let progress: Double
    let color: Color

    var body: some View {
        let clamped = max(0.0, min(progress, 1.0))
        ZStack {
            Circle()
                .stroke(color.opacity(0.18), lineWidth: 5)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: clamped)

            Text("\(Int(clamped * 100))%")
                .scaledFont(size: 13, weight: .bold, relativeTo: .caption)
                .monospacedDigit()
                .foregroundColor(.primary)
        }
        .frame(width: 54, height: 54)
    }
}

private struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
#endif
