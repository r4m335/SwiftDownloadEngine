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

/// Formatter helpers for UI representation of byte counts, speeds, and times.
public enum UIFormatters {
    public static func formatBytes(_ bytes: Int64) -> String {
        let bcf = ByteCountFormatter()
        bcf.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        bcf.countStyle = .file
        return bcf.string(fromByteCount: bytes)
    }

    public static func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "0 B/s" }
        let formatted = formatBytes(Int64(bytesPerSecond))
        return "\(formatted)/s"
    }

    public static func formatTimeInterval(_ seconds: TimeInterval?) -> String {
        guard let s = seconds, s > 0, !s.isInfinite, !s.isNaN else { return "--:--" }
        let total = Int(s)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%02d:%02d", minutes, secs)
        }
    }
}

// MARK: - Navigation & Modal State Enums

public enum ActiveSheet: Identifiable {
    case addDownload
    case addBatchDownload
    case saveToFiles(URL)
    case shareFile(URL)
    case diagnostics
    case settings
    case mediaLibrary
    case updateDownloadLink(UnifiedTransfer)
    case whyIsItSlow(UnifiedTransfer)

    public var id: String {
        switch self {
        case .addDownload:
            return "addDownload"
        case .addBatchDownload:
            return "addBatchDownload"
        case .saveToFiles(let url):
            return "saveToFiles_\(url.path)"
        case .shareFile(let url):
            return "shareFile_\(url.path)"
        case .diagnostics:
            return "diagnostics"
        case .settings:
            return "settings"
        case .mediaLibrary:
            return "mediaLibrary"
        case .updateDownloadLink(let transfer):
            return "updateDownloadLink_\(transfer.id)"
        case .whyIsItSlow(let transfer):
            return "whyIsItSlow_\(transfer.id)"
        }
    }
}

public enum ActiveAlert: Identifiable {
    case integrity(IntegrityReport)
    case deleteConfirmation(DownloadSnapshot)
    case deleteTransferConfirmation(UnifiedTransfer)

    public var id: String {
        switch self {
        case .integrity(let report):
            return "integrity_\(report.id.uuidString)"
        case .deleteConfirmation(let snap):
            return "delete_\(snap.id)"
        case .deleteTransferConfirmation(let transfer):
            return "delete_transfer_\(transfer.id)"
        }
    }
}

public struct IntegrityReport: Identifiable {
    public let id = UUID()
    public let filename: String
    public let fileSize: Int64
    public let sha256: String
    public let outcome: ChecksumOutcome

    public var statusDescription: String {
        switch outcome {
        case .verified(let expected):
            if expected.caseInsensitiveCompare(sha256) == .orderedSame {
                return "Matches expected SHA-256."
            } else {
                return "Verified by engine."
            }
        case .mismatch(let expected, _):
            return "Mismatch with expected hash (\(expected.prefix(8))...)."
        case .notChecked:
            return "Calculated directly from file contents."
        }
    }
}

/// Screen 1: Displays all managed downloads with progress, speeds, and lifecycle controls.
public struct DownloadsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    @State private var activeSheet: ActiveSheet? = nil
    @State private var activeAlert: ActiveAlert? = nil
    @State private var quickLookURL: URL? = nil
    @State private var playerMediaURL: URL? = nil
    @State private var playerMediaTitle: String = ""
    @State private var playerSource: LIDPlayerSource? = nil
    @State private var selectedDownloadForDetails: DownloadSnapshot? = nil
    @State private var selectedTransferForDetails: UnifiedTransfer? = nil

    // MARK: Multi-Select State
    /// Whether the list is currently in multi-select mode (activated by long-press).
    @State private var isSelectingMultiple: Bool = false
    /// IDs of currently selected transfers.
    @State private var selectedIDs: Set<String> = []
    /// Controls the bulk-delete confirmation alert.
    @State private var showBulkDeleteAlert: Bool = false
    /// Toggles between rich card layout and high-density compact rows.
    @AppStorage("downloadsCompactMode") private var isCompactMode: Bool = false

    private var trailingToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
        return .navigationBarTrailing
        #else
        return .primaryAction
        #endif
    }

    public var onSelectTransferForDetail: ((UnifiedTransfer) -> Void)?
    public let libraryStore: LIDLibraryStore

    public init(
        viewModel: DownloadManagerViewModel,
        libraryStore: LIDLibraryStore = .shared,
        onSelectTransferForDetail: ((UnifiedTransfer) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.libraryStore = libraryStore
        self.onSelectTransferForDetail = onSelectTransferForDetail
    }

    public var body: some View {
        NavigationView {
            applyDownloadsToolbar(
                VStack(spacing: 0) {
                // Programmatic Navigation Link for "Show Details"
                NavigationLink(
                    destination: Group {
                        if let transfer = selectedTransferForDetails {
                            DownloadDetailsView(viewModel: viewModel, transfer: transfer, libraryStore: libraryStore)
                                .id(transfer.id)
                        } else if let target = selectedDownloadForDetails {
                            DownloadDetailsView(viewModel: viewModel, download: target, libraryStore: libraryStore)
                                .id(target.id)
                        }
                    },
                    isActive: Binding(
                        get: { selectedTransferForDetails != nil || selectedDownloadForDetails != nil },
                        set: { if !$0 { selectedTransferForDetails = nil; selectedDownloadForDetails = nil } }
                    )
                ) {
                    EmptyView()
                }
                .hidden()

                // Compact Top Bar: Search Bar (left) + Sort/Group/Menu/Add Controls (right)
                if !isSelectingMultiple {
                    downloadsCompactTopBar
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                }

                // Bandwidth Dashboard (Milestone 4.3)
                BandwidthDashboardSection(viewModel: viewModel)

                // Live Stream Recording Status & Recovery Banners
                LiveRecordingRecoverySection()

                // Row 1: Clickable Download Status Counters (Merged Statistics & Status Filters)
                QueueSummaryHeader(viewModel: viewModel)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    .gesture(
                        DragGesture(minimumDistance: 20, coordinateSpace: .local)
                            .onEnded { value in
                                if value.translation.width < -30 {
                                    if let next = viewModel.selectedFilter.nextPrimaryPager {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            viewModel.selectedFilter = next
                                        }
                                    }
                                } else if value.translation.width > 30 {
                                    if let prev = viewModel.selectedFilter.previousPrimaryPager {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            viewModel.selectedFilter = prev
                                        }
                                    }
                                }
                            }
                    )

                // Secondary Category Filter Chips (Phase 3 Milestone 3.3)
                CategoryFilterBar(selectedCategory: $viewModel.selectedCategory)
                    .padding(.bottom, 6)

                // Horizontally Swipeable Category Pager for Downloads
                #if os(iOS)
                if DownloadFilter.primaryPagerCases.contains(viewModel.selectedFilter) {
                    TabView(selection: $viewModel.selectedFilter) {
                        ForEach(DownloadFilter.primaryPagerCases) { filter in
                            transferListView(for: filter)
                                .tag(filter)
                        }
                    }
                    .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                } else {
                    transferListView(for: viewModel.selectedFilter)
                }
                #else
                transferListView(for: viewModel.selectedFilter)
                    .gesture(
                        DragGesture(minimumDistance: 30)
                            .onEnded { value in
                                if value.translation.width < -40 {
                                    if let next = viewModel.selectedFilter.nextPrimaryPager {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            viewModel.selectedFilter = next
                                        }
                                    }
                                } else if value.translation.width > 40 {
                                    if let prev = viewModel.selectedFilter.previousPrimaryPager {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            viewModel.selectedFilter = prev
                                        }
                                    }
                                }
                            }
                    )
                #endif
            }
            .navigationTitle(isSelectingMultiple
                ? (selectedIDs.isEmpty ? "Select Items" : "\(selectedIDs.count) Selected")
                : "")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarHidden(!isSelectingMultiple)
            #endif
            .overlay(alignment: .top) {
                VStack(spacing: 6) {
                    if let error = viewModel.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.red)
                                .font(.caption)
                            Text(error)
                                .font(.caption.weight(.medium))
                                .foregroundColor(.primary)
                                .lineLimit(2)
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                    viewModel.clearError()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.red.opacity(0.3), lineWidth: 1))
                        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let notification = viewModel.userNotificationMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                            Text(notification)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.green.opacity(0.3), lineWidth: 1))
                        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onAppear {
                            Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 3000000000) } catch { return }
                                withAnimation(.easeOut(duration: 0.2)) {
                                    viewModel.clearNotification()
                                }
                            }
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 16)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: viewModel.errorMessage)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: viewModel.userNotificationMessage)
            }
            )
            .sheet(item: $activeSheet, onDismiss: {
                viewModel.showAddDownloadSheet = false
                viewModel.addDownloadPrefilledURL = nil
            }) { sheet in
                switch sheet {
                case .addDownload:
                    UniversalDownloadPreparationView(
                        request: viewModel.makeNewDownloadPreparationRequest(prefilledURL: viewModel.addDownloadPrefilledURL),
                        existingTransfers: viewModel.unifiedTransfers,
                        onPreview: { route, req in
                            handlePreparationPreview(route: route, request: req)
                        },
                        onConfirmDownload: { req in
                            try await viewModel.executePreparedDownload(req)
                            viewModel.showAddDownloadSheet = false
                            viewModel.addDownloadPrefilledURL = nil
                        },
                        onViewExistingDownload: { id in
                            if let found = viewModel.unifiedTransfers.first(where: { $0.id == id }) {
                                showTransferDetails(found)
                            }
                        },
                        onOpenExistingFile: { id in
                            if let found = viewModel.unifiedTransfers.first(where: { $0.id == id }) {
                                openTransferFile(found)
                            }
                        },
                        onRetryExistingDownload: { id in
                            try await viewModel.recoveryManager.retry(transferID: id)
                            await viewModel.refreshSnapshots()
                        }
                    )
                case .addBatchDownload:
                    AddDownloadView(
                        viewModel: viewModel,
                        onDownloadAdded: {
                            activeSheet = nil
                            viewModel.showAddDownloadSheet = false
                            viewModel.addDownloadPrefilledURL = nil
                        },
                        prefilledURL: viewModel.addDownloadPrefilledURL
                    )
                case .saveToFiles(let url):
                    #if canImport(UIKit)
                    DocumentExporterSheet(url: url)
                    #else
                    VStack(spacing: 12) {
                        Text(L10n.tr("Save to Files")).font(.headline)
                        Text(url.path).font(.caption).foregroundColor(.secondary)
                    }
                    .padding()
                    #endif
                case .shareFile(let url):
                    #if canImport(UIKit)
                    ShareSheetView(items: [url])
                    #else
                    VStack(spacing: 12) {
                        Text(L10n.tr("Share File")).font(.headline)
                        Text(url.path).font(.caption).foregroundColor(.secondary)
                    }
                    .padding()
                    #endif
                case .diagnostics:
                    DiagnosticLogView(configuration: viewModel.activeEngineConfiguration)
                case .settings:
                    NavigationView {
                        DownloaderSettingsView(viewModel: viewModel)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(L10n.tr("Done")) {
                                        activeSheet = nil
                                    }
                                }
                            }
                    }
                case .mediaLibrary:
                    LIDPlayerLibraryView(
                        baseDirectory: viewModel.downloadsDirectoryURL,
                        knownTransfers: viewModel.unifiedTransfers,
                        onDismiss: {
                            activeSheet = nil
                        }
                    )
                case .updateDownloadLink(let transfer):
                    UniversalDownloadPreparationView(
                        request: viewModel.makeUpdateLinkPreparationRequest(for: transfer),
                        existingTransfers: viewModel.unifiedTransfers,
                        onPreview: { route, req in
                            handlePreparationPreview(route: route, request: req)
                        },
                        onConfirmDownload: { req in
                            try await viewModel.executePreparedDownload(req)
                        },
                        onViewExistingDownload: { id in
                            if let found = viewModel.unifiedTransfers.first(where: { $0.id == id }) {
                                showTransferDetails(found)
                            }
                        },
                        onOpenExistingFile: { id in
                            if let found = viewModel.unifiedTransfers.first(where: { $0.id == id }) {
                                openTransferFile(found)
                            }
                        },
                        onRetryExistingDownload: { id in
                            try await viewModel.recoveryManager.retry(transferID: id)
                            await viewModel.refreshSnapshots()
                        }
                    )
                case .whyIsItSlow(let transfer):
                    WhyIsItSlowSheet(
                        viewModel: viewModel,
                        transfer: transfer,
                        hostStore: viewModel.hostCapabilitiesStore,
                        onDismiss: {
                            activeSheet = nil
                        }
                    )
                }
            }
            .onChange(of: viewModel.showAddDownloadSheet) { show in
                if show {
                    activeSheet = .addDownload
                }
            }
            .alert(item: $activeAlert) { alert in
                switch alert {
                case .integrity(let report):
                    return Alert(
                        title: Text(L10n.tr("Integrity Verification")),
                        message: Text(
                            """
                            File: \(report.filename)
                            Size: \(UIFormatters.formatBytes(report.fileSize))
                            
                            SHA-256:
                            \(report.sha256)
                            
                            Status: \(report.statusDescription)
                            """
                        ),
                        primaryButton: .default(Text(L10n.tr("Copy SHA-256"))) {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = report.sha256
                            #elseif canImport(AppKit)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(report.sha256, forType: .string)
                            #endif
                            viewModel.showNotification(L10n.tr("SHA-256 hash copied to clipboard"))
                        },
                        secondaryButton: .cancel(Text(L10n.tr("Done")))
                    )
                case .deleteConfirmation(let snap):
                    return Alert(
                        title: Text(L10n.tr("Delete %@?", String(describing: snap.destinationURL.lastPathComponent))),
                        message: Text(L10n.tr("This will permanently delete the downloaded file from disk. This action cannot be undone.")),
                        primaryButton: .destructive(Text(L10n.tr("Delete File"))) {
                            Task { @MainActor in
                                let name = snap.destinationURL.lastPathComponent
                                if !snap.isTerminal {
                                    do {
                                        try await viewModel.cancelDownload(id: snap.id, deleteFile: false)
                                    } catch {
                                        PipelineLogger.shared.log(stage: .ui, message: "Failed to cancel download \(snap.id): \(error)")
                                    }
                                }
                                do {
                                    try await viewModel.removeDownload(id: snap.id, deleteFile: true)
                                } catch {
                                    PipelineLogger.shared.log(stage: .ui, message: "Failed to remove download \(snap.id): \(error)")
                                }
                                do {
                                    try FileManager.default.removeItem(at: snap.destinationURL)
                                } catch {
                                    PipelineLogger.shared.log(stage: .ui, message: "Failed to remove destination file \(snap.destinationURL.path): \(error)")
                                }
                                viewModel.showNotification(L10n.tr("Permanently deleted '%@' from disk", name))
                            }
                        },
                        secondaryButton: .cancel()
                    )
                case .deleteTransferConfirmation(let transfer):
                    return Alert(
                        title: Text(L10n.tr("Remove %@?", String(describing: transfer.name))),
                        message: Text(L10n.tr("Do you want to delete the downloaded file from disk as well?")),
                        primaryButton: .destructive(Text(L10n.tr("Delete File & Remove"))) {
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
                                viewModel.showNotification(L10n.tr("Removed '%@' and deleted file", transfer.name))
                            }
                        },
                        secondaryButton: .default(Text(L10n.tr("Keep File & Remove"))) {
                            Task { @MainActor in
                                do {
                                    try await viewModel.removeTransfer(id: transfer.id, deleteFiles: false)
                                } catch {
                                    PipelineLogger.shared.log(stage: .ui, message: "Failed to remove transfer \(transfer.id): \(error)")
                                }
                                viewModel.showNotification(L10n.tr("Removed '%@' (file kept)", transfer.name))
                            }
                        }
                    )
                }
            }
            .filePreviewSheet(item: $quickLookURL)
            .lidPlayerPresentation(url: $playerMediaURL, title: playerMediaTitle)
            .lidPlayerPresentation(source: $playerSource)
            // MARK: Bulk Delete Confirmation Alert
            .alert("Delete \(selectedIDs.count) Item\(selectedIDs.count == 1 ? "" : "s")?",
                   isPresented: $showBulkDeleteAlert) {
                Button(L10n.tr("Remove from Queue"), role: .none) {
                    deleteSelectedTransfers(deleteFiles: false)
                }
                Button(L10n.tr("Delete Files from Disk"), role: .destructive) {
                    deleteSelectedTransfers(deleteFiles: true)
                }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("Remove %@ selected item%@ from the queue. Choose whether to also delete the downloaded files from disk.", String(describing: selectedIDs.count), String(describing: selectedIDs.count == 1 ? "" : "s")))
            }
        }
        .modernStackNavigation()
    }

    // MARK: - Toolbar Construction (macOS 12 / iOS 15 Compatibility)

    @ViewBuilder
    private func applyDownloadsToolbar<Content: View>(_ content: Content) -> some View {
        if isSelectingMultiple {
            #if os(iOS)
            content.toolbar {
                ToolbarItem(placement: trailingToolbarPlacement) {
                    cancelToolbarButton
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    iOSSelectionBottomBar
                }
            }
            #else
            content.toolbar {
                ToolbarItem(placement: trailingToolbarPlacement) {
                    cancelToolbarButton
                }
                ToolbarItemGroup(placement: .navigation) {
                    macOSSelectionLeadingBar
                }
            }
            #endif
        } else {
            content
        }
    }

    private var downloadsCompactTopBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                TextField(L10n.tr("Search downloads..."), text: $viewModel.filterText)
                    .font(.subheadline)
                    .disableAutocorrection(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    #endif

                if !viewModel.filterText.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            viewModel.filterText = ""
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .liquidGlassCapsule()

            HStack(spacing: 10) {
                normalToolbarContent
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .liquidGlassCapsule()
        }
    }

    private var cancelToolbarButton: some View {
        Button(L10n.tr("Cancel")) {
            withAnimation(.easeInOut(duration: 0.2)) {
                exitSelectionMode()
            }
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var iOSSelectionBottomBar: some View {
        // Select All / Deselect All
        Button {
            let filteredIDs = Set(viewModel.filteredTransfers.map(\.id))
            withAnimation {
                if filteredIDs.isSubset(of: selectedIDs) {
                    selectedIDs.subtract(filteredIDs)
                } else {
                    selectedIDs.formUnion(filteredIDs)
                }
            }
        } label: {
            let allSelected = !viewModel.filteredTransfers.isEmpty && Set(viewModel.filteredTransfers.map(\.id)).isSubset(of: selectedIDs)
            Text(allSelected ? "Deselect All" : "Select All")
        }

        Spacer()

        // Delete selected
        Button(role: .destructive) {
            if !selectedIDs.isEmpty {
                showBulkDeleteAlert = true
            }
        } label: {
            Label(L10n.tr("Delete"), systemImage: "trash")
                .foregroundColor(selectedIDs.isEmpty ? .secondary : .red)
        }
        .disabled(selectedIDs.isEmpty)
    }
    #endif

    #if !os(iOS)
    @ViewBuilder
    private var macOSSelectionLeadingBar: some View {
        // macOS: show Select All and Delete in the leading navigation area
        Button {
            let filteredIDs = Set(viewModel.filteredTransfers.map(\.id))
            withAnimation {
                if filteredIDs.isSubset(of: selectedIDs) {
                    selectedIDs.subtract(filteredIDs)
                } else {
                    selectedIDs.formUnion(filteredIDs)
                }
            }
        } label: {
            let allSelected = !viewModel.filteredTransfers.isEmpty && Set(viewModel.filteredTransfers.map(\.id)).isSubset(of: selectedIDs)
            Text(allSelected ? "Deselect All" : "Select All")
        }

        Button(role: .destructive) {
            if !selectedIDs.isEmpty {
                showBulkDeleteAlert = true
            }
        } label: {
            Label(L10n.tr("Delete"), systemImage: "trash")
        }
        .disabled(selectedIDs.isEmpty)
    }
    #endif

    @ViewBuilder
    private var normalToolbarContent: some View {
        sortOrderMenu
        groupingOptionMenu

        DownloadsToolbarOverflowMenu(
            isCompactMode: isCompactMode,
            onToggleCompact: {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    isCompactMode.toggle()
                }
                triggerHaptic(.light)
            },
            onPauseAll: {
                triggerHaptic(.medium)
                Task { @MainActor in await viewModel.pauseAll() }
            },
            onResumeAll: {
                triggerHaptic(.medium)
                Task { @MainActor in await viewModel.resumeAll() }
            },
            onShowDiagnostics: {
                activeSheet = .diagnostics
            },
            onShowSettings: {
                activeSheet = .settings
            },
            onShowBatchImport: viewModel.appSettings.enableBatchAndPatternDownloads ? {
                viewModel.addDownloadPrefilledURL = nil
                activeSheet = .addBatchDownload
            } : nil,
            onCancelAll: {
                triggerHaptic(.heavy)
                Task { @MainActor in await viewModel.cancelAll(deleteFiles: false) }
            }
        )
        .equatable()

        Button {
            triggerHaptic(.light)
            viewModel.addDownloadPrefilledURL = nil
            viewModel.showAddDownloadSheet = true
            activeSheet = .addDownload
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.title3)
        }
    }

    private func handlePreparationPreview(route: DownloadPreviewRoute, request: DownloadPreparationRequest) {
        let title = request.suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (request.effectiveURL?.lastPathComponent ?? "Preview")
            : request.suggestedFilename
        switch route {
        case .video(let url, let ctx), .audio(let url, let ctx):
            let headers = ctx?.effectiveHeaders(for: url) ?? [:]
            playerSource = .networkStream(url: url, headers: headers, title: title)
        case .hls(let url, let ctx):
            playerSource = .hlsStream(url: url, variantPreferences: nil, title: title, requestContext: ctx)
        case .dash(let url, let ctx):
            playerSource = .dashStream(manifestURL: url, selectedRepresentationID: request.selectedQualityID, title: title, requestContext: ctx)
        case .image(let url), .pdf(let url), .document(let url):
            activeSheet = nil
            viewModel.selectedTab = 0
            NotificationCenter.default.post(
                name: NSNotification.Name("LIDNavigateBrowserToURL"),
                object: nil,
                userInfo: ["url": url]
            )
        case .archive, .unavailable:
            break
        }
    }

    private struct DownloadsToolbarOverflowMenu: View, Equatable {
        let isCompactMode: Bool
        let onToggleCompact: () -> Void
        let onPauseAll: () -> Void
        let onResumeAll: () -> Void
        let onShowDiagnostics: () -> Void
        let onShowSettings: () -> Void
        var onShowBatchImport: (() -> Void)? = nil
        let onCancelAll: () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.isCompactMode == rhs.isCompactMode
        }

        var body: some View {
            Menu {
                Button(action: onToggleCompact) {
                    Label(
                        isCompactMode ? "Switch to Card View" : "Switch to Compact Rows",
                        systemImage: isCompactMode ? "rectangle.grid.1x2" : "list.bullet"
                    )
                }

                Divider()

                Button(action: onPauseAll) {
                    Label(L10n.tr("Pause All"), systemImage: "pause.circle")
                }

                Button(action: onResumeAll) {
                    Label(L10n.tr("Resume All"), systemImage: "play.circle")
                }

                Divider()

                Button(action: onShowDiagnostics) {
                    Label(L10n.tr("Pipeline Diagnostics"), systemImage: "doc.text.magnifyingglass")
                }

                if let onShowBatchImport {
                    Button(action: onShowBatchImport) {
                        Label(L10n.tr("Batch / Pattern Import"), systemImage: "list.bullet.rectangle")
                    }
                }

                Button(action: onShowSettings) {
                    Label(L10n.tr("Downloader Settings"), systemImage: "gearshape")
                }

                Divider()

                Button(role: .destructive, action: onCancelAll) {
                    Label(L10n.tr("Cancel All"), systemImage: "stop.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private var sortOrderMenu: some View {
        Menu {
            Section(L10n.tr("Sort By")) {
                ForEach(DownloadSortOrder.allCases) { order in
                    Button {
                        viewModel.updateSortOrder(order)
                    } label: {
                        if viewModel.selectedSortOrder == order {
                            Label(order.displayName, systemImage: "checkmark")
                        } else {
                            Text(order.displayName)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .accessibilityLabel("Sort Transfers")
        }
    }

    private var groupingOptionMenu: some View {
        Menu {
            Section(L10n.tr("Group By")) {
                ForEach(DownloadGroupingOption.allCases) { opt in
                    Button {
                        viewModel.updateGroupingOption(opt)
                    } label: {
                        if viewModel.selectedGroupingOption == opt {
                            Label(opt.displayName, systemImage: "checkmark")
                        } else {
                            Text(opt.displayName)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.3.group")
                .accessibilityLabel("Group Transfers")
        }
    }

    // MARK: - Category Pager Transfer List

    @ViewBuilder
    private func transferListView(for filter: DownloadFilter) -> some View {
        let transfers = viewModel.filteredTransfers(for: filter)
        if transfers.isEmpty {
            EmptyDownloadsState(
                filter: filter,
                category: viewModel.selectedCategory,
                onAddDownload: {
                    triggerHaptic(.light)
                    viewModel.addDownloadPrefilledURL = nil
                    viewModel.showAddDownloadSheet = true
                    activeSheet = .addDownload
                },
                onOpenBrowser: {
                    triggerHaptic(.light)
                    viewModel.selectedTab = 0
                }
            )
        } else if viewModel.selectedGroupingOption == .none {
            List {
                ForEach(transfers) { transfer in
                    transferRow(transfer)
                }
            }
            .listStyle(.plain)
            .refreshable {
                await viewModel.refreshSnapshots()
            }
            .onChange(of: viewModel.unifiedTransfers.map(\.id)) { currentIDs in
                guard isSelectingMultiple else { return }
                let currentSet = Set(currentIDs)
                let remaining = selectedIDs.intersection(currentSet)
                if !selectedIDs.isEmpty && remaining.isEmpty {
                    withAnimation { exitSelectionMode() }
                } else {
                    selectedIDs = remaining
                }
            }
        } else {
            let groups = DownloadManagerViewModel.groupTransfers(transfers, by: viewModel.selectedGroupingOption)
            List {
                ForEach(groups, id: \.key) { group in
                    Section(header: Text(group.key).font(.subheadline).bold().foregroundColor(.secondary)) {
                        ForEach(group.transfers) { transfer in
                            transferRow(transfer)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await viewModel.refreshSnapshots()
            }
            .onChange(of: viewModel.unifiedTransfers.map(\.id)) { currentIDs in
                guard isSelectingMultiple else { return }
                let currentSet = Set(currentIDs)
                let remaining = selectedIDs.intersection(currentSet)
                if !selectedIDs.isEmpty && remaining.isEmpty {
                    withAnimation { exitSelectionMode() }
                } else {
                    selectedIDs = remaining
                }
            }
        }
    }

    @ViewBuilder
    private func transferRow(_ transfer: UnifiedTransfer) -> some View {
        HStack(spacing: 12) {
            if isSelectingMultiple {
                Image(systemName: selectedIDs.contains(transfer.id)
                      ? "checkmark.circle.fill"
                      : "circle")
                    .font(.title3)
                    .foregroundColor(selectedIDs.contains(transfer.id) ? .blue : .secondary)
                    .animation(.spring(response: 0.25, dampingFraction: 0.75), value: selectedIDs.contains(transfer.id))
                    .transition(.scale.combined(with: .opacity))
                    .onTapGesture {
                        toggleSelection(for: transfer.id)
                    }
            }

            UnifiedTransferRowView(
                viewModel: viewModel,
                transfer: transfer,
                isSelectingMultiple: isSelectingMultiple,
                isCompact: isCompactMode,
                onTapContent: {
                    if isSelectingMultiple {
                        toggleSelection(for: transfer.id)
                    } else {
                        showTransferDetails(transfer)
                    }
                },
                onOpen: { triggerHaptic(.light); openTransferFile(transfer) },
                onStreamOnline: { triggerHaptic(.light); streamTransferOnline(transfer) },
                onOpenInPlayer: { triggerHaptic(.light); openTransferInPlayer(transfer) },
                onExtractArchive: { triggerHaptic(.medium); Task { await viewModel.extractArchive(for: transfer) } },
                onSaveToFiles: { triggerHaptic(.light); saveTransferToFiles(transfer) },
                onShare: { triggerHaptic(.light); shareTransferFile(transfer) },
                onCopyLink: { triggerHaptic(.light); copyTransferLink(transfer) },
                onShowDetails: { showTransferDetails(transfer) },
                onWhyIsItSlow: { activeSheet = .whyIsItSlow(transfer) },
                onPause: { triggerHaptic(.medium); pauseTransfer(transfer) },
                onResume: { triggerHaptic(.medium); resumeTransfer(transfer) },
                onRetry: {
                    triggerHaptic(.medium)
                    Task { await viewModel.retryTransfer(transfer) }
                },
                onUpdateLink: { activeSheet = .updateDownloadLink(transfer) },
                onRefreshFromBrowser: { viewModel.startBrowserLinkRefresh(for: transfer) },
                onRemoveQueue: { triggerHaptic(.medium); removeTransferFromQueue(transfer) },
                onDeleteFile: { triggerHaptic(.heavy); promptDeleteTransferFile(transfer) }
            )
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            guard !isSelectingMultiple else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                isSelectingMultiple = true
                selectedIDs = [transfer.id]
            }
            triggerHaptic(.medium)
        }
        #if os(iOS)
        .listRowSeparator(isCompactMode ? .visible : .hidden)
        #endif
        .listRowInsets(EdgeInsets(
            top: isCompactMode ? 6 : 6,
            leading: isCompactMode ? 16 : 14,
            bottom: isCompactMode ? 6 : 6,
            trailing: isCompactMode ? 16 : 14
        ))
        .listRowBackground(
            isSelectingMultiple && selectedIDs.contains(transfer.id)
                ? Color.blue.opacity(0.08)
                : Color.clear
        )
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isSelectingMultiple {
                if transfer.state == .completed {
                    Button {
                        triggerHaptic(.light)
                        shareTransferFile(transfer)
                    } label: {
                        Label(L10n.tr("Share"), systemImage: "square.and.arrow.up")
                    }
                    .tint(.blue)
                } else {
                    Button {
                        triggerHaptic(.light)
                        showTransferDetails(transfer)
                    } label: {
                        Label(L10n.tr("Details"), systemImage: "info.circle")
                    }
                    .tint(.indigo)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelectingMultiple {
                Button(role: .destructive) {
                    triggerHaptic(.medium)
                    removeTransferFromQueue(transfer)
                } label: {
                    Label(L10n.tr("Remove"), systemImage: "trash")
                }

                if transfer.canResume {
                    Button {
                        triggerHaptic(.medium)
                        resumeTransfer(transfer)
                    } label: {
                        Label(L10n.tr("Resume"), systemImage: "play.fill")
                    }
                    .tint(.green)
                } else if transfer.canPause {
                    Button {
                        triggerHaptic(.medium)
                        pauseTransfer(transfer)
                    } label: {
                        Label(L10n.tr("Pause"), systemImage: "pause.fill")
                    }
                    .tint(.orange)
                }
            }
        }
    }

    private enum HapticStyle {
        case light, medium, heavy
    }

    private func triggerHaptic(_ style: HapticStyle) {
        #if canImport(UIKit)
        let uiStyle: UIImpactFeedbackGenerator.FeedbackStyle
        switch style {
        case .light: uiStyle = .light
        case .medium: uiStyle = .medium
        case .heavy: uiStyle = .heavy
        }
        UIImpactFeedbackGenerator(style: uiStyle).impactOccurred()
        #endif
    }

    // MARK: - Multi-Select Helpers

    private func toggleSelection(for id: String) {
        triggerHaptic(.light)
        withAnimation(.easeInOut(duration: 0.1)) {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
            } else {
                selectedIDs.insert(id)
            }
        }
    }

    private func exitSelectionMode() {
        isSelectingMultiple = false
        selectedIDs.removeAll()
    }

    private func deleteSelectedTransfers(deleteFiles: Bool) {
        let ids = selectedIDs
        withAnimation(.easeInOut(duration: 0.2)) {
            exitSelectionMode()
        }
        Task { @MainActor in
            var deletedCount = 0
            for id in ids {
                do {
                    try await viewModel.removeTransfer(id: id, deleteFiles: deleteFiles)
                    deletedCount += 1
                } catch {
                    // Skip failed deletions so deletedCount accurately reflects successful removals
                }
            }
            if deletedCount > 0 {
                let message: String
                if deletedCount == 1 {
                    message = deleteFiles ? L10n.tr("1 item deleted.") : L10n.tr("1 item removed.")
                } else {
                    message = deleteFiles
                        ? L10n.tr("%lld items deleted.", Int64(deletedCount))
                        : L10n.tr("%lld items removed.", Int64(deletedCount))
                }
                viewModel.showNotification(message)
            }
        }
    }

    // MARK: - Actions

    private func openFile(_ download: DownloadSnapshot) {
        guard FileManager.default.fileExists(atPath: download.destinationURL.path) else {
            viewModel.errorMessage = "File not found at '\(download.destinationURL.lastPathComponent)'."
            return
        }
        if download.destinationURL.isPlayableMedia {
            playerMediaTitle = download.destinationURL.lastPathComponent
            playerMediaURL = download.destinationURL
        } else {
            quickLookURL = download.destinationURL
        }
    }

    private func saveToFiles(_ download: DownloadSnapshot) {
        guard FileManager.default.fileExists(atPath: download.destinationURL.path) else {
            viewModel.errorMessage = "File not found at '\(download.destinationURL.lastPathComponent)'."
            return
        }
        activeSheet = .saveToFiles(download.destinationURL)
    }

    private func shareFile(_ download: DownloadSnapshot) {
        guard FileManager.default.fileExists(atPath: download.destinationURL.path) else {
            viewModel.errorMessage = "File not found at '\(download.destinationURL.lastPathComponent)'."
            return
        }
        activeSheet = .shareFile(download.destinationURL)
    }

    private func copyDownloadLink(_ download: DownloadSnapshot) {
        #if canImport(UIKit)
        UIPasteboard.general.string = download.url.absoluteString
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(download.url.absoluteString, forType: .string)
        #endif
        viewModel.showNotification(L10n.tr("Download link copied to clipboard"))
    }

    private func verifyIntegrity(_ download: DownloadSnapshot) {
        guard FileManager.default.fileExists(atPath: download.destinationURL.path) else {
            viewModel.errorMessage = "Cannot verify integrity: file not found on disk."
            return
        }
        let url = download.destinationURL
        let outcome = download.checksumOutcome
        viewModel.showNotification(L10n.tr("Calculating SHA-256 for %@...", url.lastPathComponent))

        Task(priority: .userInitiated) {
            do {
                let sha = try await FileHasher.computeSHA256(for: url)
                let attr = tryLogged({ try FileManager.default.attributesOfItem(atPath: url.path) })
                let size = (attr?[.size] as? NSNumber)?.int64Value ?? 0
                self.activeAlert = .integrity(
                    IntegrityReport(
                        filename: url.lastPathComponent,
                        fileSize: size,
                        sha256: sha,
                        outcome: outcome
                    )
                )
            } catch {
                self.viewModel.errorMessage = "Checksum verification failed: \(error.localizedDescription)"
            }
        }
    }

    private func showDetails(_ download: DownloadSnapshot) {
        selectedDownloadForDetails = download
    }

    private func pauseDownload(_ download: DownloadSnapshot) {
        Task { @MainActor in
            do {
                try await viewModel.pauseDownload(id: download.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func resumeDownload(_ download: DownloadSnapshot) {
        Task { @MainActor in
            do {
                try await viewModel.resumeDownload(id: download.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func retryDownload(_ download: DownloadSnapshot) {
        Task { @MainActor in
            do {
                try await viewModel.retryDownload(id: download.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func restartDownload(_ download: DownloadSnapshot) {
        Task { @MainActor in
            do {
                try await viewModel.restartDownload(id: download.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func cancelDownload(_ download: DownloadSnapshot) {
        Task { @MainActor in
            do {
                try await viewModel.cancelDownload(id: download.id, deleteFile: false)
            } catch {
                PipelineLogger.shared.log(stage: .ui, message: "Failed to cancel download \(download.id): \(error)")
            }
        }
    }

    private func removeFromQueue(_ download: DownloadSnapshot) {
        Task { @MainActor in
            let name = download.destinationURL.lastPathComponent
            if !download.isTerminal {
                do {
                    try await viewModel.cancelDownload(id: download.id, deleteFile: false)
                } catch {
                    PipelineLogger.shared.log(stage: .ui, message: "Failed to cancel download \(download.id): \(error)")
                }
            }
            do {
                try await viewModel.removeDownload(id: download.id, deleteFile: false)
            } catch {
                PipelineLogger.shared.log(stage: .ui, message: "Failed to remove download \(download.id): \(error)")
            }
            viewModel.showNotification(L10n.tr("Removed '%@' from queue (file preserved)", name))
        }
    }

    private func promptDeleteFile(_ download: DownloadSnapshot) {
        activeAlert = .deleteConfirmation(download)
    }

    // MARK: - Unified Transfer Actions

    private func openTransferFile(_ transfer: UnifiedTransfer) {
        if transfer.destinationURL.isPlayableMedia {
            playerMediaTitle = transfer.name
            playerMediaURL = transfer.destinationURL
        } else {
            #if canImport(QuickLook)
            quickLookURL = transfer.destinationURL
            #endif
        }
    }

    private func streamTransferOnline(_ transfer: UnifiedTransfer) {
        guard let url = URL(string: transfer.source) else {
            viewModel.showNotification(L10n.tr("Invalid stream URL"))
            return
        }
        Task { @MainActor in
            let record = await tryLoggedAsync({ try await viewModel.engine.persistenceStore.fetch(tag: transfer.id) })
            let headers = record?.headers ?? [:]
            let context = BrowserRequestContext(
                url: url,
                userAgent: headers["User-Agent"],
                customHeaders: headers
            )
            if transfer.type == .hls || url.pathExtension.lowercased() == "m3u8" {
                playerSource = .hlsStream(
                    url: url,
                    variantPreferences: nil,
                    title: transfer.name,
                    requestContext: context
                )
            } else if transfer.type == .dash || url.pathExtension.lowercased() == "mpd" {
                playerSource = .dashStream(
                    manifestURL: url,
                    selectedRepresentationID: nil,
                    title: transfer.name,
                    requestContext: context
                )
            } else {
                playerSource = .networkStream(
                    url: url,
                    headers: headers,
                    title: transfer.name
                )
            }
        }
    }

    private func openTransferInPlayer(_ transfer: UnifiedTransfer) {
        if transfer.state == .completed && FileManager.default.fileExists(atPath: transfer.destinationURL.path) {
            playerSource = .localFile(url: transfer.destinationURL, title: transfer.name)
            return
        }

        Task { @MainActor in
            let fm = FileManager.default
            if fm.fileExists(atPath: transfer.destinationURL.path),
               (fm.fileSize(atPath: transfer.destinationURL.path) ?? 0) > 0 {
                playerSource = .partialDownload(
                    fileURL: transfer.destinationURL,
                    totalExpectedBytes: transfer.totalBytes,
                    title: transfer.name
                )
                return
            }

            // Check HLS persisted segment directory for downloaded segments
            if let hlsStore = tryLogged({ try HLSPersistenceStore(storageDirectoryURL: viewModel.engine.persistenceStore.storageDirectoryURL) }),
               let hlsRecord = await tryLoggedAsync({ try await hlsStore.load(id: transfer.id) }) {
                let segDir = hlsRecord.segmentDirectoryURL
                let partFiles = (tryLogged({ try fm.contentsOfDirectory(
                    at: segDir,
                    includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) }))?
                .filter { $0.pathExtension.lowercased() == "part" && (fm.fileSize(atPath: $0.path) ?? 0) > 0 }
                .sorted { lhs, rhs in
                    let lDate = (tryLogged({ try lhs.resourceValues(forKeys: [.creationDateKey]).creationDate })) ?? .distantPast
                    let rDate = (tryLogged({ try rhs.resourceValues(forKeys: [.creationDateKey]).creationDate })) ?? .distantPast
                    if lDate != rDate { return lDate < rDate }
                    return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
                } ?? []

                if !partFiles.isEmpty {
                    let previewTS = fm.temporaryDirectory.appendingPathComponent("partial_\(transfer.id).ts")
                    if let assembled = await Self.assemblePartialTS(parts: partFiles, to: previewTS) {
                        playerSource = .partialDownload(
                            fileURL: assembled,
                            totalExpectedBytes: transfer.totalBytes,
                            title: transfer.name
                        )
                        return
                    }
                }
            }

            // Check foreground segmented download `.tmp/segment-0.part`
            let seg0 = transfer.destinationURL.deletingLastPathComponent()
                .appendingPathComponent(".tmp_\(transfer.id)", isDirectory: true)
                .appendingPathComponent("segment-0.part")
            if fm.fileExists(atPath: seg0.path), (fm.fileSize(atPath: seg0.path) ?? 0) > 0 {
                playerSource = .partialDownload(
                    fileURL: seg0,
                    totalExpectedBytes: transfer.totalBytes,
                    title: transfer.name
                )
                return
            }

            viewModel.showNotification(L10n.tr("No downloaded media on disk yet. Try 'Stream Online'."))
        }
    }

    nonisolated private static func assemblePartialTS(parts: [URL], to outputURL: URL) async -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            do {
                try fm.removeItem(at: outputURL)
            } catch {
                PipelineLogger.shared.log(
                    stage: .assembler,
                    message: "[DownloadsView] Failed to remove existing partial output \(outputURL.path): \(error.localizedDescription)"
                )
            }
        }
        guard fm.createFile(atPath: outputURL.path, contents: nil) else {
            return nil
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: outputURL)
        } catch {
            PipelineLogger.shared.log(
                stage: .assembler,
                message: "[DownloadsView] Failed to open partial output for writing \(outputURL.path): \(error.localizedDescription)"
            )
            return nil
        }
        defer {
            do {
                try handle.close()
            } catch {
                PipelineLogger.shared.log(
                    stage: .assembler,
                    message: "[DownloadsView] Failed to close partial output handle \(outputURL.path): \(error.localizedDescription)"
                )
            }
        }
        var totalWritten: Int64 = 0
        let chunkSize = 256 * 1024
        for part in parts {
            let reader: FileHandle
            do {
                reader = try FileHandle(forReadingFrom: part)
            } catch {
                PipelineLogger.shared.log(
                    stage: .assembler,
                    message: "[DownloadsView] Failed to open partial TS segment \(part.path): \(error.localizedDescription)"
                )
                continue
            }
            defer {
                do {
                    try reader.close()
                } catch {
                    PipelineLogger.shared.log(
                        stage: .assembler,
                        message: "[DownloadsView] Failed to close partial TS segment handle \(part.path): \(error.localizedDescription)"
                    )
                }
            }
            while true {
                let chunk: Data?
                do {
                    chunk = try reader.read(upToCount: chunkSize)
                } catch {
                    PipelineLogger.shared.log(
                        stage: .assembler,
                        message: "[DownloadsView] Failed to read partial TS segment \(part.path): \(error.localizedDescription)"
                    )
                    break
                }
                guard let chunk, !chunk.isEmpty else { break }
                handle.write(chunk)
                totalWritten += Int64(chunk.count)
            }
        }
        return totalWritten > 0 ? outputURL : nil
    }

    private func saveTransferToFiles(_ transfer: UnifiedTransfer) {
        guard FileManager.default.fileExists(atPath: transfer.destinationURL.path) else {
            viewModel.errorMessage = "File not found at '\(transfer.destinationURL.lastPathComponent)'."
            return
        }
        activeSheet = .saveToFiles(transfer.destinationURL)
    }

    private func shareTransferFile(_ transfer: UnifiedTransfer) {
        guard FileManager.default.fileExists(atPath: transfer.destinationURL.path) else {
            viewModel.errorMessage = "File not found at '\(transfer.destinationURL.lastPathComponent)'."
            return
        }
        activeSheet = .shareFile(transfer.destinationURL)
    }

    private func copyTransferLink(_ transfer: UnifiedTransfer) {
        #if canImport(UIKit)
        UIPasteboard.general.string = transfer.source
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transfer.source, forType: .string)
        #endif
        viewModel.showNotification(L10n.tr("Link copied to clipboard"))
    }

    private func showTransferDetails(_ transfer: UnifiedTransfer) {
        if let onSelectTransferForDetail {
            onSelectTransferForDetail(transfer)
        } else {
            selectedTransferForDetails = transfer
        }
    }

    private func pauseTransfer(_ transfer: UnifiedTransfer) {
        Task { @MainActor in
            do {
                try await viewModel.pauseTransfer(id: transfer.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func resumeTransfer(_ transfer: UnifiedTransfer) {
        Task { @MainActor in
            do {
                try await viewModel.resumeTransfer(id: transfer.id)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadsView.swift] \(error.localizedDescription)")
            }
        }
    }

    private func removeTransferFromQueue(_ transfer: UnifiedTransfer) {
        Task { @MainActor in
            do {
                try await viewModel.removeTransfer(id: transfer.id, deleteFiles: false)
            } catch {
                PipelineLogger.shared.log(stage: .ui, message: "Failed to remove transfer \(transfer.id): \(error)")
            }
            viewModel.showNotification(L10n.tr("Removed '%@' from queue (file preserved)", transfer.name))
        }
    }

    private func promptDeleteTransferFile(_ transfer: UnifiedTransfer) {
        activeAlert = .deleteTransferConfirmation(transfer)
    }

    private func toggleTransferSchedule(_ transfer: UnifiedTransfer) {
        viewModel.toggleScheduled(transferID: transfer.id)
        let isNow = viewModel.isScheduled(transferID: transfer.id)
        viewModel.showNotification(isNow ? L10n.tr("Added '%@' to schedule", transfer.name) : L10n.tr("Removed '%@' from schedule", transfer.name))
    }
}

// MARK: - Download Menu Content (Shared for 3-Dot Menu and Long-Press Context Menu)

#endif
