import Foundation

#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Tab sections in the unified files & media library.
public enum LIDLibrarySection: String, CaseIterable, Identifiable {
    case files = "Files"
    case storage = "Storage"
    case all = "All Media"
    case continueWatching = "Continue Watching"
    case folders = "Folders"
    case playlists = "Playlists"
    case favorites = "Favorites"
    case history = "History"
    case trash = "Library Trash"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .files: return "folder.fill"
        case .storage: return "internaldrive.fill"
        case .all: return "film.stack"
        case .continueWatching: return "play.circle"
        case .folders: return "folder.badge.gearshape"
        case .playlists: return "music.note.list"
        case .favorites: return "star.fill"
        case .history: return "clock.arrow.circlepath"
        case .trash: return "trash"
        }
    }
}

/// Unified media library interface supporting auto-scanning, continue watching,
/// favorites, playlists, technical media inspection, and file management.
public struct LIDPlayerLibraryView: View {
    public let baseDirectory: URL
    public var knownTransfers: [UnifiedTransfer] = []
    @Binding public var isTabBarCollapsed: Bool
    public var bottomMenuClearance: CGFloat = 0
    public var onDismiss: (() -> Void)? = nil

    @ObservedObject public var libraryStore: LIDLibraryStore
    public let historyStore: LIDPlaybackHistoryStore

    @State private var selectedSection: LIDLibrarySection = .files
    @State private var activeHomeSubpage: FilesHomeSubpage? = nil
    @State private var isShowingFilesSettings: Bool = false
    @State private var mediaFilter: LIDMediaType = .all
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isKeyboardVisible: Bool = false
    @AppStorage("mediaLibraryGridView") private var isGridView: Bool = false
    @AppStorage("showHiddenFilesInFileManager") private var showHiddenFiles = false

    // Files browser & Storage usage state
    @State private var currentBrowseDirectory: URL? = nil
    @State private var directoryEntries: [DownloadsDirectoryManager.DirectoryEntry] = []
    @State private var directoryListingError: String? = nil
    @State private var isLoadingDirectoryEntries: Bool = true
    @State private var isCalculatingFolderSizes: Bool = false
    @State private var directoryListingRequestID = UUID()
    @State private var directoryListingTask: Task<[DownloadsDirectoryManager.DirectoryEntry], Error>? = nil
    @State private var folderSizeTask: Task<[String: Int64], Never>? = nil
    @State private var storageRefreshRequestID = UUID()
    @State private var isLoadingStorageAnalysis = true
    @State private var allAppFiles: [DownloadsDirectoryManager.DirectoryEntry] = []
    @State private var recycleBinSummary: (count: Int, bytes: Int64) = (0, 0)
    @State private var thumbnailCacheSummary: (count: Int, bytes: Int64) = (0, 0)
    @State private var showPDFLibrary: Bool = false
    @State private var storageReport: StorageUsageReport? = nil
    @State private var shareURLs: [URL]? = nil
    @State private var exportURLs: [URL]? = nil
    @State private var fileActionErrorMessage: String? = nil
    @State private var showCreateDiskFolderAlert: Bool = false
    @State private var newDiskFolderName: String = ""
    @State private var showClearPartialAlert: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var isImportingFiles: Bool = false
    @State private var importTask: Task<DownloadsDirectoryManager.FileOperationResult, Never>? = nil
    @State private var importRequestID = UUID()
    @State private var categoryToClear: DownloadCategory? = nil
    @State private var storageFeedbackMessage: String? = nil
    @State private var operationReport: FileOperationReport? = nil
    @State private var operationReportMessage: String? = nil
    @State private var showOperationReport: Bool = false
    @State private var diskEntryToRename: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var diskRenameText: String = ""
    @State private var diskEntryToDelete: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var isFilesSelectionMode: Bool = false
    @State private var selectedFileIDs: Set<String> = []
    @State private var fileClipboardURLs: [URL] = []
    @State private var fileClipboardOperation: FileClipboardOperation = .copy
    @AppStorage("fileManagerSortOption") private var fileSortOption: FileSortOption = .name
    @AppStorage("fileManagerSortAscending") private var fileSortAscending: Bool = true
    @AppStorage("fileManagerCategoryFilter") private var fileCategoryFilter: FileCategoryFilter = .all
    @State private var showBulkDeleteFilesAlert: Bool = false
    @State private var inspectedDiskEntry: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var previewedPDFEntry: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var previewedImageEntry: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var previewedTextEntry: DownloadsDirectoryManager.DirectoryEntry? = nil

    // Playback presentation
    @State private var activePlaybackURL: URL? = nil
    @State private var activePlaybackTitle: String = ""

    // Modals
    @State private var inspectingMediaURL: URL? = nil
    @State private var itemToAddToPlaylist: LIDMediaItem? = nil
    @State private var itemToAddToFolder: LIDMediaItem? = nil
    @State private var showCreatePlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""
    @State private var showEmptyLibraryTrashConfirmation: Bool = false
    @State private var playlistToRename: LIDPlaylist? = nil
    @State private var playlistRenameText: String = ""
    @State private var showCreateFolderAlert: Bool = false
    @State private var newFolderName: String = ""
    @State private var itemToRename: LIDMediaItem? = nil
    @State private var renameText: String = ""
    @State private var itemToDelete: LIDMediaItem? = nil
    @State private var itemForMetadataEdit: LIDMediaItem? = nil
    @State private var editTitle: String = ""
    @State private var editTags: String = ""
    @State private var editNotes: String = ""
    @State private var showClearHistoryAlert: Bool = false

    // History state
    @State private var historyRecords: [LIDPlaybackRecord] = []

    @MainActor
    public init(
        baseDirectory: URL,
        knownTransfers: [UnifiedTransfer] = [],
        libraryStore: LIDLibraryStore = .shared,
        historyStore: LIDPlaybackHistoryStore = LIDPlaybackHistoryStore(),
        isTabBarCollapsed: Binding<Bool> = .constant(false),
        bottomMenuClearance: CGFloat = 0,
        onDismiss: (() -> Void)? = nil
    ) {
        self.baseDirectory = baseDirectory
        self.knownTransfers = knownTransfers
        self.libraryStore = libraryStore
        self.historyStore = historyStore
        self._isTabBarCollapsed = isTabBarCollapsed
        self.bottomMenuClearance = bottomMenuClearance
        self.onDismiss = onDismiss
    }

    public var body: some View {
        applyLibraryModals(
            NavigationView {
                VStack(spacing: 0) {
                    if let subpage = activeHomeSubpage {
                        subpageHeader(for: subpage)
                            .zIndex(10)
                        subpageContent(for: subpage)
                            .clipped()
                            .overlay(alignment: .leading) {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .frame(width: 34)
                                    .highPriorityGesture(
                                        DragGesture(minimumDistance: 12, coordinateSpace: .local)
                                            .onEnded { value in
                                                if value.translation.width > 55 && abs(value.translation.height) < 80 {
                                                    handleSubpageSwipeBack(for: subpage)
                                                }
                                            }
                                    )
                            }
                    } else if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        homeSearchResultsView
                    } else {
                        filesHomeRootView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(L10n.tr("Files"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarHidden(true)
                #endif
                .task {
                    await refreshLibrary()
                }
                .onChange(of: searchText) { _ in
                    if activeHomeSubpage == .appFolder {
                        refreshDirectoryListing()
                    }
                }
                .onChange(of: showHiddenFiles) { _ in
                    refreshFilesAndStorage()
                }
                .onChange(of: activeHomeSubpage) { newValue in
                    if newValue == .appFolder {
                        refreshFilesAndStorage()
                    } else {
                        directoryListingTask?.cancel()
                        folderSizeTask?.cancel()
                        isLoadingDirectoryEntries = false
                        isCalculatingFolderSizes = false
                    }
                }
            }
            #if os(iOS)
            .navigationViewStyle(.stack)
            #endif
            .overlay(alignment: .bottom) {
                if (!isTabBarCollapsed && !isKeyboardVisible) || isSearchFocused || !searchText.isEmpty {
                    floatingFilesSearchBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, isSearchFocused ? 8 : (bottomMenuClearance > 0 ? bottomMenuClearance : 12))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isTabBarCollapsed)
            .animation(.easeOut(duration: 0.18), value: isKeyboardVisible)
        )
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        #endif
    }

    @ViewBuilder
    private func applyLibraryModals<Content: View>(_ content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    importSelectedFiles(urls)
                case .failure(let error):
                    let nsError = error as NSError
                    if nsError.code != NSUserCancelledError {
                        storageFeedbackMessage = "Import failed: \(error.localizedDescription)"
                    }
                }
            }
            .lidPlayerPresentation(url: $activePlaybackURL, title: activePlaybackTitle)
            .sheet(item: Binding<IdentifiableURL?>(
                get: { inspectingMediaURL.map { IdentifiableURL(url: $0) } },
                set: { inspectingMediaURL = $0?.url }
            )) { item in
                LIDMediaInfoSheet(url: item.url)
            }
            .sheet(item: Binding<IdentifiableItemWrapper?>(
                get: { itemToAddToPlaylist.map { IdentifiableItemWrapper(item: $0) } },
                set: { itemToAddToPlaylist = $0?.item }
            )) { wrapper in
                addToPlaylistSheet(item: wrapper.item)
            }
            .sheet(item: Binding<IdentifiableItemWrapper?>(
                get: { itemToAddToFolder.map { IdentifiableItemWrapper(item: $0) } },
                set: { itemToAddToFolder = $0?.item }
            )) { wrapper in
                addToFolderSheet(item: wrapper.item)
            }
            .sheet(item: Binding<IdentifiableItemWrapper?>(
                get: { itemForMetadataEdit.map { IdentifiableItemWrapper(item: $0) } },
                set: { itemForMetadataEdit = $0?.item }
            )) { wrapper in
                metadataEditSheet(item: wrapper.item)
            }
            #if canImport(UIKit) && !os(watchOS)
            .sheet(isPresented: Binding(
                get: { shareURLs != nil },
                set: { if !$0 { shareURLs = nil } }
            )) {
                if let shareURLs {
                    ShareSheetView(items: shareURLs)
                }
            }
            .sheet(isPresented: Binding(
                get: { exportURLs != nil },
                set: { if !$0 { exportURLs = nil } }
            )) {
                if let exportURLs, let exporter = DocumentExporterSheet(urls: exportURLs) {
                    exporter
                }
            }
            .alert(L10n.tr("File Action Failed"), isPresented: Binding(
                get: { fileActionErrorMessage != nil },
                set: { if !$0 { fileActionErrorMessage = nil } }
            )) {
                Button(L10n.tr("OK"), role: .cancel) { fileActionErrorMessage = nil }
            } message: {
                Text(fileActionErrorMessage ?? "")
            }
            #endif
            .alert(L10n.tr("Create Folder"), isPresented: $showCreateFolderAlert) {
                TextField(L10n.tr("Folder Name"), text: $newFolderName)
                Button(L10n.tr("Cancel"), role: .cancel) { newFolderName = "" }
                Button(L10n.tr("Create")) {
                    if !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty {
                        _ = libraryStore.createFolder(name: newFolderName)
                        newFolderName = ""
                    }
                }
            }
            .alert(L10n.tr("Create Playlist"), isPresented: $showCreatePlaylistAlert) {
                TextField(L10n.tr("Playlist Name"), text: $newPlaylistName)
                Button(L10n.tr("Cancel"), role: .cancel) { newPlaylistName = "" }
                Button(L10n.tr("Create")) {
                    if !newPlaylistName.trimmingCharacters(in: .whitespaces).isEmpty {
                        _ = libraryStore.createPlaylist(name: newPlaylistName)
                        newPlaylistName = ""
                    }
                }
            }
            .alert(L10n.tr("Rename Playlist"), isPresented: Binding(
                get: { playlistToRename != nil },
                set: { if !$0 { playlistToRename = nil } }
            )) {
                TextField(L10n.tr("Playlist Name"), text: $playlistRenameText)
                Button(L10n.tr("Cancel"), role: .cancel) {
                    playlistToRename = nil
                    playlistRenameText = ""
                }
                Button(L10n.tr("Rename")) {
                    if let playlist = playlistToRename {
                        _ = libraryStore.renamePlaylist(id: playlist.id, newName: playlistRenameText)
                    }
                    playlistToRename = nil
                    playlistRenameText = ""
                }
                .disabled(playlistRenameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert(L10n.tr("Rename File"), isPresented: Binding(
                get: { itemToRename != nil },
                set: { if !$0 { itemToRename = nil } }
            )) {
                TextField(L10n.tr("New Name"), text: $renameText)
                Button(L10n.tr("Cancel"), role: .cancel) { itemToRename = nil }
                Button(L10n.tr("Rename")) {
                    if let item = itemToRename, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                        do {
                            try libraryStore.renameMediaFile(url: item.url, newFileName: renameText)
                        } catch {
                            PipelineLogger.shared.log(
                                stage: .ui,
                                message: "[LIDPlayerLibraryView] Failed to rename media file \(item.url.path): \(error.localizedDescription)"
                            )
                        }
                        itemToRename = nil
                    }
                }
            }
            .alert(L10n.tr("Delete File"), isPresented: Binding(
                get: { itemToDelete != nil },
                set: { if !$0 { itemToDelete = nil } }
            )) {
                Button(L10n.tr("Cancel"), role: .cancel) { itemToDelete = nil }
                Button(L10n.tr("Move to Trash"), role: .destructive) {
                    if let item = itemToDelete {
                        do {
                            try libraryStore.deleteMediaFile(url: item.url, moveToTrash: true)
                        } catch {
                            fileActionErrorMessage = error.localizedDescription
                            PipelineLogger.shared.log(
                                stage: .ui,
                                message: "[LIDPlayerLibraryView] Failed to move media file to trash \(item.url.path): \(error.localizedDescription)"
                            )
                        }
                        itemToDelete = nil
                    }
                }
                Button(L10n.tr("Delete Permanently"), role: .destructive) {
                    if let item = itemToDelete {
                        do {
                            try libraryStore.deleteMediaFile(url: item.url, moveToTrash: false)
                        } catch {
                            fileActionErrorMessage = error.localizedDescription
                            PipelineLogger.shared.log(
                                stage: .ui,
                                message: "[LIDPlayerLibraryView] Failed to delete media file \(item.url.path): \(error.localizedDescription)"
                            )
                        }
                        itemToDelete = nil
                    }
                }
            } message: {
                Text(L10n.tr("Choose whether to move '%@' to Trash for safe recovery or delete permanently.", String(describing: itemToDelete?.title ?? "")))
            }
            .alert(L10n.tr("Clear Playback History"), isPresented: $showClearHistoryAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) {}
                Button(L10n.tr("Clear All"), role: .destructive) {
                    Task {
                        await historyStore.clearAllHistory()
                        await refreshHistory()
                    }
                }
            } message: {
                Text(L10n.tr("Are you sure you want to clear your entire watch history?"))
            }
            .alert(L10n.tr("New Folder"), isPresented: $showCreateDiskFolderAlert) {
                TextField(L10n.tr("Folder Name"), text: $newDiskFolderName)
                Button(L10n.tr("Cancel"), role: .cancel) { newDiskFolderName = "" }
                Button(L10n.tr("Create")) {
                    let targetDir = currentBrowseDirectory ?? baseDirectory
                    _ = tryLogged({ try DownloadsDirectoryManager.createCustomFolder(named: newDiskFolderName, in: targetDir) })
                    newDiskFolderName = ""
                    refreshFilesAndStorage()
                }
            } message: {
                Text(L10n.tr("Enter a name for the new folder."))
            }
            .alert(L10n.tr("Rename Item"), isPresented: Binding(
                get: { diskEntryToRename != nil },
                set: { if !$0 { diskEntryToRename = nil } }
            )) {
                TextField(L10n.tr("New Name"), text: $diskRenameText)
                Button(L10n.tr("Cancel"), role: .cancel) { diskEntryToRename = nil }
                Button(L10n.tr("Rename")) {
                    if let entry = diskEntryToRename {
                        do {
                            let renamedURL = try DownloadsDirectoryManager.renameEntry(
                                at: entry.url,
                                to: diskRenameText,
                                within: baseDirectory
                            )
                            libraryStore.moveMetadata(from: entry.url, to: renamedURL)
                            if renamedURL != entry.url {
                                storageFeedbackMessage = operationFeedback(
                                    .init(items: [.init(
                                        sourceURL: entry.url,
                                        destinationURL: renamedURL,
                                        status: .succeeded
                                    )]),
                                    verb: "Renamed"
                                )
                            } else {
                                storageFeedbackMessage = "The name is unchanged."
                            }
                            refreshFilesAndStorage()
                            Task { await refreshLibrary() }
                        } catch {
                            PipelineLogger.shared.log("[LIDPlayerLibraryView] Failed to rename '\(entry.name)': \(error.localizedDescription)")
                            storageFeedbackMessage = operationFeedback(
                                .init(items: [.init(
                                    sourceURL: entry.url,
                                    status: .failed,
                                    message: error.localizedDescription
                                )]),
                                verb: "Renamed"
                            )
                        }
                        diskEntryToRename = nil
                    }
                }
            }
            .alert(L10n.tr("Delete Item"), isPresented: Binding(
                get: { diskEntryToDelete != nil },
                set: { if !$0 { diskEntryToDelete = nil } }
            )) {
                Button(L10n.tr("Cancel"), role: .cancel) { diskEntryToDelete = nil }
                Button(L10n.tr("Move to Recycle Bin"), role: .destructive) {
                    if let entry = diskEntryToDelete {
                        do {
                            let item = try RecycleBinManager.moveToRecycleBin(url: entry.url, baseDirectory: baseDirectory)
                            FileThumbnailManager.shared.removeThumbnails(for: entry.url)
                            storageFeedbackMessage = operationFeedback(
                                .init(items: [.init(
                                    sourceURL: entry.url,
                                    destinationURL: RecycleBinManager.trashedURL(for: item, in: baseDirectory),
                                    status: .succeeded
                                )]),
                                verb: "Moved to Recycle Bin"
                            )
                        } catch {
                            PipelineLogger.shared.log("[LIDPlayerLibraryView] Failed to move '\(entry.name)' to Recycle bin: \(error.localizedDescription)")
                            storageFeedbackMessage = operationFeedback(
                                .init(items: [.init(
                                    sourceURL: entry.url,
                                    status: .failed,
                                    message: error.localizedDescription
                                )]),
                                verb: "Moved to Recycle Bin"
                            )
                        }
                        diskEntryToDelete = nil
                        refreshFilesAndStorage()
                        Task { await refreshLibrary() }
                    }
                }
            } message: {
                Text(L10n.tr("Move '%@' to the app's Recycle bin?", diskEntryToDelete?.name ?? ""))
            }
            .alert(L10n.tr("Delete Selected Items"), isPresented: $showBulkDeleteFilesAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) {}
                Button(L10n.tr("Delete"), role: .destructive) {
                    deleteSelectedFiles()
                }
            } message: {
                Text(L10n.tr("Move %@ selected item(s) to the app's Recycle Bin?", String(describing: selectedFileIDs.count)))
            }
            .sheet(item: $inspectedDiskEntry) { entry in
                FileDetailsSheet(
                    entry: entry,
                    baseDirectory: baseDirectory,
                    includeHidden: showHiddenFiles
                )
            }
            .modifier(
                FileQuickLookSheetsModifier(
                    previewedPDFEntry: $previewedPDFEntry,
                    previewedImageEntry: $previewedImageEntry,
                    previewedTextEntry: $previewedTextEntry
                )
            )
            .sheet(isPresented: $showOperationReport) {
                if let operationReport {
                    FileOperationReportView(report: operationReport)
                }
            }
            .sheet(isPresented: $isShowingFilesSettings) {
                NavigationView {
                    MediaPlayerSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L10n.tr("Done")) {
                                    isShowingFilesSettings = false
                                }
                            }
                        }
                }
            }
            .alert(L10n.tr("Clear Leftover Partial Files"), isPresented: $showClearPartialAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) {}
                Button(L10n.tr("Clear"), role: .destructive) {
                    Task {
                        let result = await StorageUsageAnalyzer.clearPartialFilesAsync(
                            in: baseDirectory,
                            activeDestinationPaths: activeTransferDestinationPaths()
                        )
                        let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                        let summary = result.deletedFileCount > 0
                            ? "Cleared \(result.deletedFileCount) partial file\(result.deletedFileCount == 1 ? "" : "s") (\(freed))."
                            : "No leftover partial files were removed."
                        storageFeedbackMessage = storageCleanupFeedback(summary, result: result)
                        refreshFilesAndStorage()
                    }
                }
            } message: {
                Text(L10n.tr("Remove leftover .part and .tmp files that are not part of any active download?"))
            }
            .alert(L10n.tr("Clear Category Files"), isPresented: Binding(
                get: { categoryToClear != nil },
                set: { if !$0 { categoryToClear = nil } }
            )) {
                Button(L10n.tr("Cancel"), role: .cancel) { categoryToClear = nil }
                Button(L10n.tr("Clear"), role: .destructive) {
                    if let cat = categoryToClear {
                        categoryToClear = nil
                        Task {
                            let result = await StorageUsageAnalyzer.clearCategoryFilesAsync(
                                cat,
                                in: baseDirectory,
                                activeDestinationPaths: activeTransferDestinationPaths()
                            )
                            let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                            let summary = "Removed \(result.deletedFileCount) \(cat.displayName.lowercased()) file\(result.deletedFileCount == 1 ? "" : "s") (\(freed))."
                            storageFeedbackMessage = storageCleanupFeedback(summary, result: result)
                            refreshFilesAndStorage()
                            await refreshLibrary()
                        }
                    }
                }
            } message: {
                Text(L10n.tr("Permanently delete all completed files in %@?", categoryToClear?.displayName ?? ""))
            }
    }

    // MARK: - Sub-Filter Bar

    private var allMediaFilterBar: some View {
        HStack(spacing: 8) {
            ForEach([LIDMediaType.all, .video, .audio], id: \.self) { type in
                let isSelected = mediaFilter == type
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        mediaFilter = type
                    }
                } label: {
                    Text(type.rawValue)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.blue.opacity(0.16) : Color.secondary.opacity(0.1))
                        )
                        .foregroundColor(isSelected ? .blue : .secondary)
                        .overlay(
                            Capsule()
                                .stroke(isSelected ? Color.blue.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: - Sections

    private var allMediaListView: some View {
        let filtered = libraryStore.mediaItems.filter { item in
            let matchesFilter = (mediaFilter == .all) || (item.mediaType == mediaFilter)
            let matchesSearch = searchText.isEmpty || item.title.localizedCaseInsensitiveContains(searchText)
            return matchesFilter && matchesSearch
        }

        return Group {
            if filtered.isEmpty {
                emptyStateView(icon: "film", title: "No Media Found", message: "Completed video and audio downloads will appear here.")
            } else if isGridView {
                ScrollView {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 14),
                            GridItem(.flexible(), spacing: 14)
                        ],
                        spacing: 16
                    ) {
                        ForEach(filtered) { item in
                            mediaGridCard(for: item)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filtered) { item in
                            mediaRow(for: item)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .liquidGlassCard(cornerRadius: 18)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
    }

    private var continueWatchingListView: some View {
        let inProgress = libraryStore.continueWatchingItems()
        return Group {
            if inProgress.isEmpty {
                emptyStateView(icon: "play.circle", title: "No In-Progress Media", message: "Videos you start watching will appear here with saved progress.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(inProgress) { item in
                            mediaRow(for: item, showResumeBadge: true)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .liquidGlassCard(cornerRadius: 18)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
    }

    private var playlistsListView: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                Button {
                    showCreatePlaylistAlert = true
                } label: {
                    HStack {
                        Label(L10n.tr("Create New Playlist"), systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.accentColor)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .liquidGlassCard(cornerRadius: 18)
                }
                .buttonStyle(.plain)

                if libraryStore.playlists.isEmpty {
                    Text(L10n.tr("No playlists yet. Tap 'Create New Playlist' to create one."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(24)
                        .liquidGlassCard(cornerRadius: 18)
                } else {
                    ForEach(libraryStore.playlists) { playlist in
                        HStack(spacing: 12) {
                            NavigationLink(destination: playlistDetailView(playlist: playlist)) {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.accentColor.opacity(0.14))
                                            .frame(width: 40, height: 40)
                                        Image(systemName: "music.note.list")
                                            .foregroundColor(.accentColor)
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Text(L10n.tr("%@ item%@", String(describing: playlist.itemPaths.count), String(describing: playlist.itemPaths.count == 1 ? "" : "s")))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Menu {
                                Button {
                                    playlistRenameText = playlist.name
                                    playlistToRename = playlist
                                } label: {
                                    Label(L10n.tr("Rename"), systemImage: "pencil")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    libraryStore.deletePlaylist(id: playlist.id)
                                } label: {
                                    Label(L10n.tr("Delete"), systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .foregroundColor(.secondary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("Playlist Actions"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .liquidGlassCard(cornerRadius: 18)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
        }
    }

    private var favoritesListView: some View {
        let favs = libraryStore.favoriteItems()
        return Group {
            if favs.isEmpty {
                emptyStateView(icon: "star", title: "No Favorites", message: "Star videos or audio tracks to easily find them here.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(favs) { item in
                            mediaRow(for: item)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .liquidGlassCard(cornerRadius: 18)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
    }

    private var historyListView: some View {
        Group {
            if historyRecords.isEmpty {
                emptyStateView(icon: "clock.arrow.circlepath", title: "No History", message: "Your playback history will be tracked here.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        Button(role: .destructive) {
                            showClearHistoryAlert = true
                        } label: {
                            HStack {
                                Label(L10n.tr("Clear All History"), systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.red.opacity(0.10))
                            )
                        }
                        .buttonStyle(.plain)

                        ForEach(historyRecords) { record in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)

                                HStack {
                                    Text(record.isCompleted ? "Completed" : String(format: "Watched %d%%", Int(record.progressFraction * 100)))
                                        .font(.caption.bold())
                                        .foregroundColor(record.isCompleted ? .green : .blue)

                                    Spacer()

                                    Text(record.lastPlayedAt, style: .date)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                if !record.isCompleted && record.durationSeconds > 0 {
                                    ProgressView(value: record.progressFraction)
                                        .accentColor(.blue)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .liquidGlassCard(cornerRadius: 18)
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .onTapGesture {
                                if let item = libraryStore.mediaItems.first(where: {
                                    LIDMediaIdentifier.matches(
                                        $0.url.absoluteString,
                                        record.mediaIdentifier
                                    )
                                }) {
                                    playMedia(item)
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    Task {
                                        await historyStore.deleteRecord(mediaIdentifier: record.mediaIdentifier)
                                        await refreshHistory()
                                    }
                                } label: {
                                    Label(L10n.tr("Remove from History"), systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
    }

    private var libraryTrashView: some View {
        Group {
            if libraryStore.trashItems.isEmpty {
                emptyStateView(
                    icon: "trash",
                    title: "Library Trash is Empty",
                    message: "Media deleted from the library can be restored or permanently removed here."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        Button(role: .destructive) {
                            showEmptyLibraryTrashConfirmation = true
                        } label: {
                            HStack {
                                Label(L10n.tr("Empty Library Trash"), systemImage: "trash.slash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.red.opacity(0.10))
                            )
                        }
                        .buttonStyle(.plain)

                        ForEach(libraryStore.trashItems) { item in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.originalURL.lastPathComponent)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(item.originalURL.deletingLastPathComponent().path)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    HStack {
                                        Text(L10n.tr("Deleted"))
                                        Text(item.dateDeleted, style: .relative)
                                        Spacer()
                                        Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                                    }
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    do {
                                        try libraryStore.restoreFromTrash(item: item)
                                        Task { await refreshLibrary() }
                                    } catch {
                                        fileActionErrorMessage = error.localizedDescription
                                    }
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.accentColor)
                                        .frame(width: 34, height: 34)
                                        .background(Color.accentColor.opacity(0.14), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr("Restore %@",
                                                           String(describing: item.originalURL.lastPathComponent)))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .liquidGlassCard(cornerRadius: 18)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
        .confirmationDialog(
            L10n.tr("Permanently delete all items in Library Trash?"),
            isPresented: $showEmptyLibraryTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Empty Library Trash"), role: .destructive) {
                do {
                    try libraryStore.emptyTrash()
                } catch {
                    fileActionErrorMessage = error.localizedDescription
                }
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        }
    }

    // MARK: - Media Row & Grid Components

    @ViewBuilder
    private func mediaGridCard(for item: LIDMediaItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                LIDMediaThumbnailView(url: item.url, mediaType: item.mediaType)
                    .frame(height: 112)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 4) {
                    if libraryStore.isFavorite(url: item.url) {
                        Image(systemName: "star.fill")
                            .scaledFont(size: 10, weight: .bold)
                            .foregroundColor(.yellow)
                            .padding(4)
                            .background(.ultraThinMaterial, in: Circle())
                    }

                    Text(item.url.pathExtension.uppercased())
                        .scaledFont(size: 9, weight: .bold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.65))
                        .clipShape(Capsule())
                }
                .padding(6)

                if item.progressFraction > 0.02 && !item.isCompleted {
                    VStack {
                        Spacer()
                        ProgressView(value: item.progressFraction)
                            .frame(height: 3)
                            .tint(.blue)
                            .background(Color.black.opacity(0.4))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)

                Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            playMedia(item)
        }
        .contextMenu {
            mediaContextMenuItems(for: item)
        }
    }

    @ViewBuilder
    private func mediaContextMenuItems(for item: LIDMediaItem) -> some View {
        Button {
            playMedia(item)
        } label: {
            Label(L10n.tr("Play in LID Player"), systemImage: "play.fill")
        }

        Button {
            libraryStore.toggleFavorite(for: item)
        } label: {
            Label(item.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.isFavorite ? "star.slash" : "star.fill")
        }

        Button {
            itemToAddToPlaylist = item
        } label: {
            Label(L10n.tr("Add to Playlist"), systemImage: "text.badge.plus")
        }

        Button {
            itemToAddToFolder = item
        } label: {
            Label(L10n.tr("Add to Folder"), systemImage: "folder.badge.plus")
        }

        Button {
            itemForMetadataEdit = item
            editTitle = item.title
            editTags = item.tags.joined(separator: ", ")
            editNotes = item.notes ?? ""
        } label: {
            Label(L10n.tr("Edit Metadata"), systemImage: "tag")
        }

        Button {
            inspectingMediaURL = item.url
        } label: {
            Label(L10n.tr("Media Info"), systemImage: "info.circle")
        }

        #if canImport(UIKit)
        Button {
            shareMediaFiles(urls: [item.url])
        } label: {
            Label(L10n.tr("Share"), systemImage: "square.and.arrow.up")
        }
        #endif

        Button {
            itemToRename = item
            renameText = item.title
        } label: {
            Label(L10n.tr("Rename"), systemImage: "pencil")
        }

        Button(role: .destructive) {
            itemToDelete = item
        } label: {
            Label(L10n.tr("Delete File"), systemImage: "trash")
        }
    }

    private func mediaRow(for item: LIDMediaItem, showResumeBadge: Bool = false) -> some View {
        HStack(spacing: 12) {
            // Widescreen Media Thumbnail with progress overlay
            ZStack(alignment: .bottom) {
                LIDMediaThumbnailView(url: item.url, mediaType: item.mediaType)
                    .frame(width: 76, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                    )

                if item.progressFraction > 0.02 && !item.isCompleted {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.black.opacity(0.45))
                                    .frame(height: 3)
                                Rectangle()
                                    .fill(Color.blue)
                                    .frame(width: geo.size.width * min(1, max(0, item.progressFraction)), height: 3)
                            }
                        }
                    }
                    .frame(width: 76, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            // Title & Details
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if libraryStore.isFavorite(url: item.url) {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundColor(.yellow)
                            .accessibilityLabel(L10n.tr("Favorite"))
                    }
                }

                HStack(spacing: 6) {
                    Text(item.url.pathExtension.uppercased())
                        .scaledFont(size: 10, weight: .bold)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())

                    Text(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    if showResumeBadge && item.lastPositionSeconds > 0 {
                        Text(L10n.tr("Resume %@", String(describing: formatTime(item.lastPositionSeconds))))
                            .scaledFont(size: 10, weight: .semibold)
                            .foregroundColor(.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 4)

            // Context Menu Actions
            Menu {
                mediaContextMenuItems(for: item)
            } label: {
                Image(systemName: "ellipsis")
                    .scaledFont(size: 16, weight: .semibold)
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            playMedia(item)
        }
        .padding(.vertical, 5)
    }

    // MARK: - Playlist Detail View

    private func playlistDetailView(playlist: LIDPlaylist) -> some View {
        let items: [LIDMediaItem] = playlist.itemPaths.compactMap { path in
            libraryStore.mediaItems.first(where: { $0.url.path == path })
        }

        return List {
            Section {
                HStack(spacing: 16) {
                    Button {
                        if let first = items.first {
                            playMedia(first)
                        }
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(L10n.tr("Play First"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(items.isEmpty)

                    Button {
                        if let randomItem = items.randomElement() {
                            playMedia(randomItem)
                        }
                    } label: {
                        HStack {
                            Image(systemName: "shuffle")
                            Text(L10n.tr("Play Random"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(items.isEmpty)
                }
            }

            Section(header: Text(L10n.tr("Tracks (%@)", String(describing: items.count)))) {
                if items.isEmpty {
                    Text(playlist.itemPaths.isEmpty
                         ? L10n.tr("No media added to this playlist yet.")
                         : L10n.tr("Playlist items are not currently available in the library."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    if items.count < playlist.itemPaths.count {
                        Text(L10n.tr(
                            "%@ playlist item(s) are unavailable. Reordering is disabled until all items are available.",
                            String(describing: playlist.itemPaths.count - items.count)
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    ForEach(items) { item in
                        mediaRow(for: item)
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            libraryStore.removeItemFromPlaylist(playlistID: playlist.id, itemPath: items[idx].url.path)
                        }
                    }
                    .onMove { indices, newOffset in
                        guard items.count == playlist.itemPaths.count else { return }
                        libraryStore.reorderPlaylist(playlistID: playlist.id, fromIndices: indices, toOffset: newOffset)
                    }
                }
            }
        }
        .libraryListStyle()
        .navigationTitle(playlist.name)
        .toolbar {
            #if os(iOS)
            EditButton()
            #endif
        }
    }

    // MARK: - Add To Playlist Modal Sheet

    private func addToPlaylistSheet(item: LIDMediaItem) -> some View {
        NavigationView {
            List {
                if libraryStore.playlists.isEmpty {
                    Text(L10n.tr("No playlists yet. Create one in the Playlists tab."))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(libraryStore.playlists) { pl in
                        Button {
                            libraryStore.addItemToPlaylist(playlistID: pl.id, item: item)
                            itemToAddToPlaylist = nil
                        } label: {
                            HStack {
                                Text(pl.name)
                                Spacer()
                                if pl.itemPaths.contains(item.url.path) {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("Add to Playlist"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) { itemToAddToPlaylist = nil }
                }
            }
        }
    }

    // MARK: - Folders View Components

    private var foldersListView: some View {
        List {
            Section(L10n.tr("Smart Folders")) {
                ForEach(libraryStore.folders.filter(\.isSmartFolder)) { folder in
                    NavigationLink(destination: folderDetailView(folder: folder)) {
                        HStack(spacing: 12) {
                            Image(systemName: smartFolderIcon(for: folder.smartCriteria))
                                .foregroundColor(.purple)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.headline)
                                Text(L10n.tr("%@ items", String(describing: libraryStore.items(in: folder).count)))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section {
                Button {
                    showCreateFolderAlert = true
                } label: {
                    Label(L10n.tr("Create New Folder"), systemImage: "folder.badge.plus")
                        .foregroundColor(.blue)
                }
            } header: {
                Text(L10n.tr("Custom Folders"))
            }

            let userFolders = libraryStore.folders.filter { !$0.isSmartFolder }
            if userFolders.isEmpty {
                Text(L10n.tr("No custom folders yet."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(userFolders) { folder in
                    NavigationLink(destination: folderDetailView(folder: folder)) {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundColor(.blue)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.headline)
                                Text(L10n.tr("%@ items", String(describing: libraryStore.items(in: folder).count)))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        let id = userFolders[idx].id
                        libraryStore.deleteFolder(id: id)
                    }
                }
            }
        }
        .libraryListStyle()
    }

    private func smartFolderIcon(for criteria: LIDSmartFolderCriteria?) -> String {
        switch criteria {
        case .videosOver1GB: return "film.stack.fill"
        case .liveRecordings: return "record.circle.fill"
        case .recentDownloads: return "clock.fill"
        case .none: return "folder.fill"
        }
    }

    private func folderDetailView(folder: LIDFolder) -> some View {
        let items = libraryStore.items(in: folder)
        return Group {
            if items.isEmpty {
                emptyStateView(icon: "folder", title: "Folder Empty", message: "Items added to this folder will appear here.")
            } else {
                List {
                    ForEach(items) { item in
                        mediaRow(for: item)
                    }
                }
                .listStyle(PlainListStyle())
            }
        }
        .navigationTitle(folder.name)
    }

    // MARK: - Add To Folder Modal Sheet

    private func addToFolderSheet(item: LIDMediaItem) -> some View {
        NavigationView {
            List {
                let userFolders = libraryStore.folders.filter { !$0.isSmartFolder }
                if userFolders.isEmpty {
                    Text(L10n.tr("No custom folders yet. Create one in the Folders tab."))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(userFolders) { f in
                        Button {
                            libraryStore.addItemToFolder(folderID: f.id, itemPath: item.url.path)
                            itemToAddToFolder = nil
                        } label: {
                            HStack {
                                Text(f.name)
                                Spacer()
                                if f.itemPaths.contains(item.url.path) {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("Add to Folder"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) { itemToAddToFolder = nil }
                }
            }
        }
    }

    // MARK: - Metadata Edit Modal Sheet

    private func metadataEditSheet(item: LIDMediaItem) -> some View {
        NavigationView {
            Form {
                Section(L10n.tr("Title")) {
                    TextField(L10n.tr("Title"), text: $editTitle)
                }
                Section(L10n.tr("Tags")) {
                    TextField(L10n.tr("Tags (comma separated)"), text: $editTags)
                }
                Section(L10n.tr("Notes")) {
                    TextEditor(text: $editNotes)
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle(L10n.tr("Edit Metadata"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) { itemForMetadataEdit = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Save")) {
                        let parsedTags = editTags.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        libraryStore.updateItemMetadata(
                            url: item.url,
                            tags: parsedTags,
                            notes: editNotes.trimmingCharacters(in: .whitespaces).isEmpty ? nil : editNotes,
                            customTitle: editTitle.trimmingCharacters(in: .whitespaces).isEmpty ? nil : editTitle,
                            clearNotes: editNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            clearCustomTitle: editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        itemForMetadataEdit = nil
                    }
                }
            }
        }
    }

    // MARK: - Empty State View

    private func emptyStateView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.12))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .scaledFont(size: 30, weight: .semibold)
                    .foregroundColor(.blue)
            }
            Text(title)
                .font(.title3.bold())
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Helpers

    private func playMedia(_ item: LIDMediaItem) {
        activePlaybackTitle = item.title
        activePlaybackURL = item.url
    }

    private func refreshLibrary() async {
        _ = await libraryStore.scanLibrary(in: baseDirectory, knownTransfers: knownTransfers)
        await refreshHistory()
        refreshFilesAndStorage()
    }

    private func refreshFilesAndStorage() {
        refreshDirectoryListing()
        let storageRequestID = UUID()
        storageRefreshRequestID = storageRequestID
        isLoadingStorageAnalysis = true
        let activePaths = activeTransferDestinationPaths()
        let includesHiddenFiles = showHiddenFiles
        Task { @MainActor in
            async let report = StorageUsageAnalyzer.analyzeAsync(
                in: baseDirectory,
                activeDestinationPaths: activePaths
            )
            async let appFiles = Task.detached(priority: .utility) {
                Self.collectAppFiles(in: baseDirectory, includeHidden: includesHiddenFiles)
            }.value
            let (newReport, newAppFiles) = await (report, appFiles)
            guard storageRefreshRequestID == storageRequestID else { return }
            storageReport = newReport
            allAppFiles = newAppFiles
            recycleBinSummary = RecycleBinManager.usageSummary(in: baseDirectory)
            FileThumbnailManager.shared.enforceCacheBudget(keeping: newAppFiles.map(\.url))
            thumbnailCacheSummary = FileThumbnailManager.shared.cacheUsage()
            isLoadingStorageAnalysis = false
        }
    }

    private func importSelectedFiles(_ sourceURLs: [URL]) {
        guard !sourceURLs.isEmpty else { return }
        let destinationDirectory = currentBrowseDirectory ?? baseDirectory
        guard DownloadsDirectoryManager.isWithinDirectory(
            destinationDirectory,
            baseDirectory: baseDirectory
        ) else {
            storageFeedbackMessage = "Import failed: the selected folder is outside app storage."
            return
        }

        let requestID = UUID()
        importRequestID = requestID
        isImportingFiles = true
        let task = Task.detached(priority: .userInitiated) {
            DownloadsDirectoryManager.importFiles(
                sourceURLs,
                into: destinationDirectory,
                within: baseDirectory
            )
        }
        importTask = task
        Task { @MainActor in
            let result = await task.value
            guard importRequestID == requestID else { return }
            importTask = nil
            isImportingFiles = false
            storageFeedbackMessage = operationFeedback(result, verb: "Imported")
            if !result.successfulItems.isEmpty {
                refreshFilesAndStorage()
                await refreshLibrary()
            }
        }
    }

    private func operationFeedback(
        _ result: DownloadsDirectoryManager.FileOperationResult,
        verb: String
    ) -> String {
        var pieces = ["\(verb): \(result.successfulItems.count) successful"]
        if !result.failedItems.isEmpty {
            let failures = result.failedItems.prefix(3).map {
                "\($0.sourceURL.lastPathComponent): \($0.message ?? "Unknown error")"
            }
            pieces.append("\(result.failedItems.count) failed: \(failures.joined(separator: "; "))")
        }
        if !result.skippedItems.isEmpty {
            let skipped = result.skippedItems.prefix(3).map {
                "\($0.sourceURL.lastPathComponent): \($0.message ?? "Skipped")"
            }
            pieces.append("\(result.skippedItems.count) skipped: \(skipped.joined(separator: "; "))")
        }
        if result.wasCancelled {
            pieces.append("Cancelled; unprocessed files were left unchanged")
        }
        let message = pieces.joined(separator: ". ")
        operationReport = FileOperationReport(title: verb, result: result)
        operationReportMessage = message
        return message
    }

    private func refreshDirectoryListing() {
        let dir = currentBrowseDirectory ?? baseDirectory
        let requestID = UUID()
        directoryListingRequestID = requestID
        directoryListingTask?.cancel()
        folderSizeTask?.cancel()
        isCalculatingFolderSizes = false
        directoryListingError = nil
        isLoadingDirectoryEntries = true
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let includesHiddenFiles = showHiddenFiles
        let task = Task.detached(priority: .userInitiated) {
            if query.isEmpty {
                return try DownloadsDirectoryManager.listDirectoryEntries(
                    in: dir,
                    within: baseDirectory,
                    includeHidden: includesHiddenFiles
                )
            }
            return try DownloadsDirectoryManager.searchDirectoryEntries(
                in: dir,
                query: query,
                within: baseDirectory,
                includeHidden: includesHiddenFiles
            )
        }
        directoryListingTask = task
        Task { @MainActor in
            do {
                let entries = try await task.value
                guard directoryListingRequestID == requestID else { return }
                directoryEntries = entries
                directoryListingError = nil
                isLoadingDirectoryEntries = false
                guard query.isEmpty else { return }
                let folders = entries.filter(\.isDirectory).map(\.url)
                guard !folders.isEmpty else { return }
                isCalculatingFolderSizes = true
                let includesHiddenFiles = showHiddenFiles
                let sizeTask = Task.detached(priority: .utility) {
                    var sizes: [String: Int64] = [:]
                    for folder in folders {
                        if Task.isCancelled { break }
                        do {
                            let summary = try DownloadsDirectoryManager.directoryContentsSummary(
                                in: folder,
                                within: baseDirectory,
                                includeHidden: includesHiddenFiles
                            )
                            if summary.isComplete {
                                sizes[folder.standardizedFileURL.path] = summary.totalSizeBytes
                            }
                        } catch {
                            PipelineLogger.shared.log(
                                stage: .persistence,
                                message: "[LIDPlayerLibraryView] Could not calculate folder size for \(folder.path): \(error.localizedDescription)"
                            )
                        }
                    }
                    return sizes
                }
                folderSizeTask = sizeTask
                Task { @MainActor in
                    let sizes = await sizeTask.value
                    guard directoryListingRequestID == requestID else { return }
                    directoryEntries = directoryEntries.map { entry in
                        guard entry.isDirectory,
                              let size = sizes[entry.url.standardizedFileURL.path] else { return entry }
                        return DownloadsDirectoryManager.DirectoryEntry(
                            url: entry.url,
                            name: entry.name,
                            isDirectory: true,
                            sizeBytes: size,
                            modificationDate: entry.modificationDate,
                            category: entry.category,
                            isHidden: entry.isHidden,
                            relativePath: entry.relativePath,
                            isDirectorySizeAvailable: true
                        )
                    }
                    isCalculatingFolderSizes = false
                }
            } catch {
                guard directoryListingRequestID == requestID else { return }
                if error is CancellationError {
                    return
                }
                directoryEntries = []
                directoryListingError = error.localizedDescription
                isLoadingDirectoryEntries = false
            }
        }
    }

    private func storageCleanupFeedback(
        _ summary: String,
        result: StorageCleanupResult
    ) -> String {
        guard !result.failures.isEmpty else { return summary }
        let details = result.failures.prefix(3).map {
            "\($0.url.lastPathComponent): \($0.message)"
        }
        let remainingCount = result.failures.count - details.count
        let remaining = remainingCount > 0 ? " (\(remainingCount) more)" : ""
        return "\(summary) \(result.failures.count) item(s) could not be processed: \(details.joined(separator: "; "))\(remaining)"
    }

    private static func collectAppFiles(
        in baseDirectory: URL,
        includeHidden: Bool = false
    ) -> [DownloadsDirectoryManager.DirectoryEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isHiddenKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey
        ]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden {
            options.insert(.skipsHiddenFiles)
        }
        guard let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: options
        ) else {
            return []
        }
        var entries: [DownloadsDirectoryManager.DirectoryEntry] = []
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == ".RecycleBin" {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            if StorageUsageAnalyzer.isPartialOrTemporaryFile(fileURL) { continue }
            let ext = fileURL.pathExtension.lowercased()
            if ext == "json" || ext == "meta" { continue }
            let size = Int64(values.fileSize ?? 0)
            let modDate = values.contentModificationDate ?? values.creationDate
            let cat = DownloadCategoryClassifier.classify(url: fileURL, mimeType: nil)
            entries.append(
                DownloadsDirectoryManager.DirectoryEntry(
                    url: fileURL,
                    name: fileURL.lastPathComponent,
                    isDirectory: false,
                    sizeBytes: size,
                    modificationDate: modDate,
                    category: cat,
                    isHidden: values.isHidden ?? fileURL.lastPathComponent.hasPrefix(".")
                )
            )
        }
        return DownloadsDirectoryManager.sortDirectoryEntries(entries, mode: .date, ascending: false)
    }

    private func activeTransferDestinationPaths() -> Set<String> {
        var paths: Set<String> = []
        for transfer in knownTransfers {
            switch transfer.state {
            case .completed, .seeding, .failed:
                continue
            default:
                paths.insert(transfer.destinationURL.standardizedFileURL.path)
            }
        }
        return paths
    }

    private func compressDiskEntry(_ entry: DownloadsDirectoryManager.DirectoryEntry, format: ArchiveExtractor.CreationFormat) {
        let parent = entry.url.deletingLastPathComponent()
        let baseName = entry.isDirectory ? entry.name : entry.url.deletingPathExtension().lastPathComponent
        let desiredFilename = "\(baseName).\(format.fileExtension)"
        let targetURL = FileConflictResolver.uniqueDestinationURL(desiredFilename: desiredFilename, directory: parent)
        do {
            try ArchiveExtractor.createArchive(from: entry.url, to: targetURL, format: format)
            storageFeedbackMessage = operationFeedback(
                .init(items: [.init(sourceURL: entry.url, destinationURL: targetURL, status: .succeeded)]),
                verb: "Compressed"
            )
            refreshFilesAndStorage()
        } catch {
            storageFeedbackMessage = operationFeedback(
                .init(items: [.init(sourceURL: entry.url, status: .failed, message: error.localizedDescription)]),
                verb: "Compressed"
            )
        }
    }

    // MARK: - Files Browser & Storage Usage Views

    private func extractDiskArchive(_ entry: DownloadsDirectoryManager.DirectoryEntry) {
        let destDir = entry.url.deletingLastPathComponent()
            .appendingPathComponent(entry.url.deletingPathExtension().lastPathComponent, isDirectory: true)
        do {
            let extracted = try ArchiveExtractor.extract(
                archiveURL: entry.url,
                to: destDir,
                overwritePolicy: .overwrite
            )
            let results = extracted.map {
                DownloadsDirectoryManager.FileOperationItemResult(
                    sourceURL: entry.url,
                    destinationURL: $0,
                    status: .succeeded
                )
            }
            storageFeedbackMessage = operationFeedback(.init(items: results), verb: "Extracted")
            refreshFilesAndStorage()
            Task { await refreshLibrary() }
        } catch let error as ArchiveExtractorError {
            if case .partialFailure(let extractedURLs, let reason) = error {
                let successes = extractedURLs.map {
                    DownloadsDirectoryManager.FileOperationItemResult(
                        sourceURL: entry.url,
                        destinationURL: $0,
                        status: .succeeded
                    )
                }
                let results = successes + [
                    .init(sourceURL: entry.url, status: .failed, message: reason)
                ]
                storageFeedbackMessage = operationFeedback(.init(items: results), verb: "Extracted")
                refreshFilesAndStorage()
                Task { await refreshLibrary() }
            } else {
                storageFeedbackMessage = operationFeedback(
                    .init(items: [.init(sourceURL: entry.url, status: .failed, message: error.localizedDescription)]),
                    verb: "Extracted"
                )
            }
        } catch {
            storageFeedbackMessage = operationFeedback(
                .init(items: [.init(sourceURL: entry.url, status: .failed, message: error.localizedDescription)]),
                verb: "Extracted"
            )
        }
    }

    private func duplicateDiskEntry(_ entry: DownloadsDirectoryManager.DirectoryEntry) {
        let parent = entry.url.deletingLastPathComponent()
        let dest = FileConflictResolver.uniqueDestinationURL(desiredFilename: entry.name, directory: parent)
        do {
            try FileManager.default.copyItem(at: entry.url, to: dest)
            storageFeedbackMessage = operationFeedback(
                .init(items: [.init(sourceURL: entry.url, destinationURL: dest, status: .succeeded)]),
                verb: "Duplicated"
            )
            refreshFilesAndStorage()
            Task { await refreshLibrary() }
        } catch {
            storageFeedbackMessage = operationFeedback(
                .init(items: [.init(sourceURL: entry.url, status: .failed, message: error.localizedDescription)]),
                verb: "Duplicated"
            )
        }
    }

    private func pasteClipboardItems(into destinationDir: URL) {
        guard !fileClipboardURLs.isEmpty else { return }
        let fm = FileManager.default
        guard DownloadsDirectoryManager.isWithinDirectory(destinationDir, baseDirectory: baseDirectory) else {
            storageFeedbackMessage = "Cannot paste outside the downloads directory."
            return
        }
        let operation = fileClipboardOperation
        var results: [DownloadsDirectoryManager.FileOperationItemResult] = []

        for src in fileClipboardURLs {
            guard DownloadsDirectoryManager.isWithinDirectory(src, baseDirectory: baseDirectory) else {
                results.append(.init(
                    sourceURL: src,
                    status: .failed,
                    message: "Outside the downloads directory."
                ))
                continue
            }
            if operation == .move && DownloadsDirectoryManager.isWithinDirectory(destinationDir, baseDirectory: src) {
                results.append(.init(
                    sourceURL: src,
                    status: .failed,
                    message: "Cannot move a folder into itself."
                ))
                continue
            }
            let target = FileConflictResolver.uniqueDestinationURL(desiredFilename: src.lastPathComponent, directory: destinationDir)
            do {
                switch operation {
                case .copy:
                    try fm.copyItem(at: src, to: target)
                case .move:
                    try fm.moveItem(at: src, to: target)
                    libraryStore.moveMetadata(from: src, to: target)
                }
                results.append(.init(
                    sourceURL: src,
                    destinationURL: target,
                    status: .succeeded
                ))
            } catch {
                var failure = error.localizedDescription
                if fm.fileExists(atPath: target.path) {
                    do {
                        if operation == .move && !fm.fileExists(atPath: src.path) {
                            try fm.moveItem(at: target, to: src)
                        } else {
                            try fm.removeItem(at: target)
                        }
                    } catch {
                        failure += " Cleanup failed: \(error.localizedDescription)"
                    }
                }
                results.append(.init(
                    sourceURL: src,
                    status: .failed,
                    message: failure
                ))
            }
        }

        let failedURLs = results.filter { $0.status == .failed }.map(\.sourceURL)
        fileClipboardURLs = failedURLs
        let verb = operation == .copy ? "Copied" : "Moved"
        storageFeedbackMessage = operationFeedback(.init(items: results), verb: verb)
        if !failedURLs.isEmpty {
            storageFeedbackMessage = (storageFeedbackMessage ?? "")
                + ". Unresolved items remain in the clipboard."
            operationReportMessage = storageFeedbackMessage
        }
        refreshFilesAndStorage()
        Task { await refreshLibrary() }
    }

    private func selectedDiskEntries() -> [DownloadsDirectoryManager.DirectoryEntry] {
        var seen = Set<String>()
        var result: [DownloadsDirectoryManager.DirectoryEntry] = []
        for entry in directoryEntries + allAppFiles {
            if selectedFileIDs.contains(entry.id) && seen.insert(entry.id).inserted {
                result.append(entry)
            }
        }
        return result
    }

    private func enableSelectionMode(selecting entry: DownloadsDirectoryManager.DirectoryEntry) {
        #if canImport(UIKit) && !os(watchOS)
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        #endif
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            isFilesSelectionMode = true
            selectedFileIDs.insert(entry.id)
        }
    }

    private func compressSelectedFiles() {
        let selected = selectedDiskEntries()
        guard !selected.isEmpty else { return }
        if selected.count == 1, let single = selected.first {
            compressDiskEntry(single, format: .zip)
            isFilesSelectionMode = false
            selectedFileIDs.removeAll()
            return
        }
        let parent = currentBrowseDirectory ?? baseDirectory
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-stage-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            for entry in selected {
                let dest = tempDir.appendingPathComponent(entry.name)
                try FileManager.default.copyItem(at: entry.url, to: dest)
            }
            let targetURL = FileConflictResolver.uniqueDestinationURL(desiredFilename: "Archive.zip", directory: parent)
            try ArchiveExtractor.createArchive(from: tempDir, to: targetURL, format: .zip)
            let results = selected.map {
                DownloadsDirectoryManager.FileOperationItemResult(
                    sourceURL: $0.url,
                    destinationURL: targetURL,
                    status: .succeeded
                )
            }
            storageFeedbackMessage = operationFeedback(.init(items: results), verb: "Compressed")
            isFilesSelectionMode = false
            selectedFileIDs.removeAll()
            refreshFilesAndStorage()
        } catch {
            let results = selected.map {
                DownloadsDirectoryManager.FileOperationItemResult(
                    sourceURL: $0.url,
                    status: .failed,
                    message: error.localizedDescription
                )
            }
            storageFeedbackMessage = operationFeedback(.init(items: results), verb: "Compressed")
        }
    }

    private func deleteSelectedFiles() {
        let selected = selectedDiskEntries()
        guard !selected.isEmpty else { return }
        var results: [DownloadsDirectoryManager.FileOperationItemResult] = []
        for entry in selected {
            do {
                let item = try RecycleBinManager.moveToRecycleBin(url: entry.url, baseDirectory: baseDirectory)
                FileThumbnailManager.shared.removeThumbnails(for: entry.url)
                results.append(.init(
                    sourceURL: entry.url,
                    destinationURL: RecycleBinManager.trashedURL(for: item, in: baseDirectory),
                    status: .succeeded
                ))
            } catch {
                results.append(.init(
                    sourceURL: entry.url,
                    status: .failed,
                    message: error.localizedDescription
                ))
            }
        }
        let failedIDs = Set(results.filter { $0.status == .failed }.map { $0.sourceURL.standardizedFileURL.path })
        let failedEntries = selected.filter { failedIDs.contains($0.id) }
        isFilesSelectionMode = !failedEntries.isEmpty
        selectedFileIDs = Set(failedEntries.map(\.id))
        if failedEntries.isEmpty {
            selectedFileIDs.removeAll()
        }
        storageFeedbackMessage = operationFeedback(.init(items: results), verb: "Moved to Recycle Bin")
        refreshFilesAndStorage()
        Task { await refreshLibrary() }
    }

    private static let imageFileExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "svg"
    ]

    private func filteredAndSortedFiles() -> [DownloadsDirectoryManager.DirectoryEntry] {
        let cleanSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = directoryEntries.filter { entry in
            let matchesSearch = cleanSearch.isEmpty || entry.name.lowercased().contains(cleanSearch)
            let matchesCategory: Bool = {
                switch fileCategoryFilter {
                case .all: return true
                case .favorites: return !entry.isDirectory && libraryStore.isFavorite(url: entry.url)
                case .folders: return entry.isDirectory
                case .videos: return !entry.isDirectory && entry.category == .videos
                case .audio: return !entry.isDirectory && entry.category == .audio
                case .documents: return !entry.isDirectory && entry.category == .documents
                case .archives: return !entry.isDirectory && entry.category == .archives
                case .images: return !entry.isDirectory && Self.imageFileExtensions.contains(entry.url.pathExtension.lowercased())
                }
            }()
            return matchesSearch && matchesCategory
        }
        let sortMode: DownloadsDirectoryManager.DirectoryEntrySortMode
        switch fileSortOption {
        case .name: sortMode = .name
        case .date: sortMode = .date
        case .size: sortMode = .size
        case .type: sortMode = .type
        }
        return DownloadsDirectoryManager.sortDirectoryEntries(
            filtered,
            mode: sortMode,
            ascending: fileSortAscending
        )
    }

    private func navigateUpDirectory() {
        let activeDir = currentBrowseDirectory ?? baseDirectory
        let activeResolved = activeDir.resolvingSymlinksInPath().standardizedFileURL
        let baseResolved = baseDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard activeResolved != baseResolved else { return }
        let parent = activeDir.deletingLastPathComponent()
        guard DownloadsDirectoryManager.isWithinDirectory(parent, baseDirectory: baseDirectory) else {
            currentBrowseDirectory = nil
            refreshFilesAndStorage()
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            currentBrowseDirectory = parent.resolvingSymlinksInPath().standardizedFileURL == baseResolved ? nil : parent
            refreshFilesAndStorage()
        }
    }

    @ViewBuilder
    private var filesBrowserView: some View {
        let activeDir = currentBrowseDirectory ?? baseDirectory
        let isAtRoot = activeDir.resolvingSymlinksInPath().standardizedFileURL
            == baseDirectory.resolvingSymlinksInPath().standardizedFileURL
        let filteredEntries = filteredAndSortedFiles()

        ZStack {
            FilesGlassBackdrop()

            VStack(spacing: 0) {
                // Top Breadcrumb / Selection Bar
                if isFilesSelectionMode {
                    HStack(spacing: 12) {
                        Button {
                            if selectedFileIDs.count == filteredEntries.count && !filteredEntries.isEmpty {
                                selectedFileIDs.removeAll()
                            } else {
                                selectedFileIDs = Set(filteredEntries.map(\.id))
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: selectedFileIDs.count == filteredEntries.count && !filteredEntries.isEmpty ? "checkmark.circle.fill" : "circle")
                                    .scaledFont(size: 18, weight: .medium)
                                    .foregroundColor(selectedFileIDs.count == filteredEntries.count && !filteredEntries.isEmpty ? .accentColor : .secondary)
                                Text(L10n.tr("All"))
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(.plain)

                        Text(L10n.tr("%@ selected", String(describing: selectedFileIDs.count)))
                            .font(.headline.weight(.bold))
                            .foregroundColor(.primary)

                        Spacer()

                        Button(L10n.tr("Cancel")) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                isFilesSelectionMode = false
                                selectedFileIDs.removeAll()
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                } else {
                    HStack(spacing: 8) {
                        // Breadcrumb capsule (App Storage > Subfolder)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Button {
                                    currentBrowseDirectory = baseDirectory
                                    refreshFilesAndStorage()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "house.fill")
                                            .scaledFont(size: 11, weight: .semibold)
                                        Text(L10n.tr("App Storage"))
                                            .font(.caption.weight(isAtRoot ? .bold : .medium))
                                    }
                                    .foregroundColor(isAtRoot ? .accentColor : .primary)
                                }
                                .buttonStyle(.plain)

                                ForEach(breadcrumbTrail(for: activeDir), id: \.path) { crumb in
                                    Image(systemName: "chevron.right")
                                        .scaledFont(size: 9, weight: .semibold)
                                        .foregroundColor(.secondary)
                                    let isLast = crumb.standardizedFileURL == activeDir.standardizedFileURL
                                    Button {
                                        currentBrowseDirectory = crumb
                                        refreshFilesAndStorage()
                                    } label: {
                                        Text(crumb.lastPathComponent)
                                            .font(.caption.weight(isLast ? .bold : .medium))
                                            .foregroundColor(isLast ? .accentColor : .primary)
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .liquidGlassCapsule()

                        Menu {
                            ForEach(FileSortOption.allCases, id: \.self) { option in
                                Button {
                                    if fileSortOption == option {
                                        fileSortAscending.toggle()
                                    } else {
                                        fileSortOption = option
                                        fileSortAscending = (option == .name || option == .type)
                                    }
                                } label: {
                                    if fileSortOption == option {
                                        Label(option.displayName, systemImage: fileSortAscending ? "chevron.up" : "chevron.down")
                                    } else {
                                        Text(option.displayName)
                                    }
                                }
                            }
                            Divider()
                            Button {
                                showHiddenFiles.toggle()
                            } label: {
                                Label(
                                    showHiddenFiles ? L10n.tr("Hide Hidden Files") : L10n.tr("Show Hidden Files"),
                                    systemImage: showHiddenFiles ? "eye.slash" : "eye"
                                )
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .scaledFont(size: 13, weight: .semibold)
                                .foregroundColor(.primary)
                                .frame(width: 34, height: 34)
                                .liquidGlassCapsule()
                        }

                        if !filteredEntries.isEmpty {
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    isFilesSelectionMode = true
                                    selectedFileIDs.removeAll()
                                }
                            } label: {
                                Image(systemName: "checkmark.circle")
                                    .scaledFont(size: 14, weight: .semibold)
                                    .foregroundColor(.primary)
                                    .frame(width: 34, height: 34)
                                    .liquidGlassCapsule()
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            showFileImporter = true
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundColor(.primary)
                                .frame(width: 34, height: 34)
                                .liquidGlassCapsule()
                        }
                        .buttonStyle(.plain)
                        .disabled(isImportingFiles)

                        Button {
                            newDiskFolderName = ""
                            showCreateDiskFolderAlert = true
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundColor(.primary)
                                .frame(width: 34, height: 34)
                                .liquidGlassCapsule()
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                // Top Floating File Action Bar (Samsung My Files style positioned at top like Browser menu)
                if isFilesSelectionMode {
                    topFileSelectionMenuBar(hasSelection: !selectedFileIDs.isEmpty)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Liquid Glass Category Filter Pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(FileCategoryFilter.allCases, id: \.self) { filter in
                            let isActive = fileCategoryFilter == filter
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    fileCategoryFilter = filter
                                }
                            } label: {
                                Text(filter.displayName)
                                    .font(.caption.weight(isActive ? .bold : .medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Group {
                                            if isActive {
                                                Capsule().fill(Color.accentColor)
                                            } else {
                                                Capsule().fill(.ultraThinMaterial)
                                            }
                                        }
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            isActive ? Color.clear : Color.white.opacity(0.35),
                                            lineWidth: 0.8
                                        )
                                    )
                                    .foregroundColor(isActive ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }

                // Copy / Move Paste Banner
                if !fileClipboardURLs.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: fileClipboardOperation == .copy ? "doc.on.doc.fill" : "scissors")
                            .foregroundColor(.accentColor)
                        Text(fileClipboardOperation == .copy
                             ? L10n.tr("Copy %@ item(s)", String(describing: fileClipboardURLs.count))
                             : L10n.tr("Move %@ item(s)", String(describing: fileClipboardURLs.count)))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Button(L10n.tr("Cancel")) {
                            fileClipboardURLs.removeAll()
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                        Button(fileClipboardOperation == .copy ? L10n.tr("Copy Here") : L10n.tr("Move Here")) {
                            pasteClipboardItems(into: activeDir)
                        }
                        .font(.caption.weight(.bold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .liquidGlassCard(cornerRadius: 16)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }

                if isImportingFiles {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.tr("Importing selected files…"))
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button(L10n.tr("Cancel")) {
                            importTask?.cancel()
                        }
                        .font(.caption)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .liquidGlassCard(cornerRadius: 16)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }

                // Operation Feedback Banner
                if let feedback = storageFeedbackMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.accentColor)
                        Text(feedback)
                            .font(.caption)
                            .lineLimit(2)
                        if operationReport != nil,
                           operationReportMessage == storageFeedbackMessage {
                            Button(L10n.tr("Details")) {
                                showOperationReport = true
                            }
                            .font(.caption.weight(.semibold))
                        }
                        Spacer()
                        Button {
                            storageFeedbackMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassCard(cornerRadius: 14)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }

                if let directoryListingError {
                    emptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "Unable to Load Folder",
                        message: directoryListingError
                    )
                } else if isLoadingDirectoryEntries {
                    ProgressView(L10n.tr("Loading folder…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredEntries.isEmpty {
                    emptyStateView(
                        icon: "folder",
                        title: searchText.isEmpty ? "Folder is Empty" : "No Matching Files",
                        message: searchText.isEmpty
                            ? "Downloaded files and created folders will appear here."
                            : "Try a different search term."
                    )
                } else {
                    appStorageEntriesList(filteredEntries)
                }
            }
        }
        .coordinateSpace(name: "filesBrowserContent")
    }

    private func breadcrumbTrail(for directory: URL) -> [URL] {
        guard DownloadsDirectoryManager.isWithinDirectory(directory, baseDirectory: baseDirectory) else { return [] }
        let baseStd = baseDirectory.resolvingSymlinksInPath().standardizedFileURL
        var current = directory.resolvingSymlinksInPath().standardizedFileURL
        var trail: [URL] = []
        while current.path != baseStd.path {
            trail.append(current)
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
        return trail.reversed()
    }

    @ViewBuilder
    private func appStorageEntriesList(_ entries: [DownloadsDirectoryManager.DirectoryEntry]) -> some View {
        let listView = List {
            ForEach(entries) { entry in
                let isSelected = selectedFileIDs.contains(entry.id)
                HStack(spacing: 12) {
                    if isFilesSelectionMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundColor(isSelected ? .accentColor : .secondary)
                    }

                    FileThumbnailView(
                        url: entry.url,
                        isDirectory: entry.isDirectory,
                        category: entry.category,
                        size: 44,
                        cornerRadius: 11
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(entry.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if !entry.isDirectory && libraryStore.isFavorite(url: entry.url) {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundColor(.yellow)
                                    .accessibilityLabel(L10n.tr("Favorite"))
                            }
                            if entry.isHidden {
                                Image(systemName: "eye.slash")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .accessibilityLabel(L10n.tr("Hidden"))
                            }
                        }

                        HStack(spacing: 6) {
                            if entry.isDirectory {
                                if entry.isDirectorySizeAvailable {
                                    Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                } else if isCalculatingFolderSizes {
                                    Text(L10n.tr("Calculating size…"))
                                } else {
                                    Text(L10n.tr("Size unavailable"))
                                }
                                Text("•")
                                Text(L10n.tr("Folder"))
                            } else {
                                Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                Text("•")
                                Text(entry.category.displayName)
                            }
                            if let relativePath = entry.relativePath {
                                Text("•")
                                Text(relativePath)
                                    .lineLimit(1)
                            }
                            if let modDate = entry.modificationDate {
                                Text("•")
                                Text(modDate, style: .date)
                            }
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }

                    Spacer()

                    if entry.isDirectory && !isFilesSelectionMode {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .listRowBackground(
                    Group {
                        if isSelected {
                            Color.accentColor.opacity(0.14)
                        } else {
                            Color.clear
                                .background(.ultraThinMaterial)
                        }
                    }
                )
                .onTapGesture {
                    if isFilesSelectionMode {
                        if isSelected {
                            selectedFileIDs.remove(entry.id)
                        } else {
                            selectedFileIDs.insert(entry.id)
                        }
                    } else if entry.isDirectory {
                        guard DownloadsDirectoryManager.isWithinDirectory(entry.url, baseDirectory: baseDirectory) else {
                            directoryListingRequestID = UUID()
                            directoryEntries = []
                            isLoadingDirectoryEntries = false
                            directoryListingError = DownloadsDirectoryManager.Error.directoryOutsideRoot(
                                path: entry.url.path,
                                root: baseDirectory.path
                            ).localizedDescription
                            return
                        }
                        currentBrowseDirectory = entry.url
                        searchText = ""
                        refreshFilesAndStorage()
                    } else {
                        handleQuickOpenEntry(entry)
                    }
                }
                .onLongPressGesture(minimumDuration: 0.4) {
                    enableSelectionMode(selecting: entry)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        diskEntryToDelete = entry
                    } label: {
                        Label(L10n.tr("Delete"), systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button {
                        let containingDirectory = entry.url.deletingLastPathComponent()
                        guard DownloadsDirectoryManager.isWithinDirectory(
                            containingDirectory,
                            baseDirectory: baseDirectory
                        ) else { return }
                        currentBrowseDirectory = containingDirectory
                        searchText = ""
                        refreshFilesAndStorage()
                    } label: {
                        Label(L10n.tr("Open Containing Folder"), systemImage: "folder")
                    }
                }
            }

            Color.clear
                .frame(height: bottomMenuClearance > 0 ? 120 : 60)
                .listRowBackground(Color.clear)
                #if os(iOS)
                .listRowSeparator(.hidden)
                #endif
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif

        #if os(iOS)
        if #available(iOS 16.0, *) {
            listView.scrollContentBackground(.hidden)
        } else {
            listView
        }
        #else
        listView
        #endif
    }

    @ViewBuilder
    private func topFileSelectionMenuBar(hasSelection: Bool) -> some View {
        let selected = selectedDiskEntries()
        let singleEntry = selected.count == 1 ? selected.first : nil

        HStack(spacing: 0) {
            Button {
                fileClipboardURLs = selected.map(\.url)
                fileClipboardOperation = .move
                isFilesSelectionMode = false
                selectedFileIDs.removeAll()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "folder.badge.minus")
                        .scaledFont(size: 16, weight: .medium)
                    Text(L10n.tr("Move"))
                        .scaledFont(size: 11, weight: .medium)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)

            Button {
                fileClipboardURLs = selected.map(\.url)
                fileClipboardOperation = .copy
                isFilesSelectionMode = false
                selectedFileIDs.removeAll()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "doc.on.doc")
                        .scaledFont(size: 16, weight: .medium)
                    Text(L10n.tr("Copy"))
                        .scaledFont(size: 11, weight: .medium)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)

            #if canImport(UIKit) && !os(watchOS)
            Button {
                let urls = selected.filter { !$0.isDirectory }.map(\.url)
                if !urls.isEmpty {
                    shareMediaFiles(urls: urls)
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "square.and.arrow.up")
                        .scaledFont(size: 16, weight: .medium)
                    Text(L10n.tr("Share"))
                        .scaledFont(size: 11, weight: .medium)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(selected.filter { !$0.isDirectory }.isEmpty)
            #endif

            Button(role: .destructive) {
                showBulkDeleteFilesAlert = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "trash")
                        .scaledFont(size: 16, weight: .medium)
                    Text(L10n.tr("Delete"))
                        .scaledFont(size: 11, weight: .medium)
                }
                .foregroundColor(hasSelection ? .red : .secondary)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)

            Menu {
                Button {
                    #if canImport(UIKit) && !os(watchOS)
                    UIPasteboard.general.string = selected.map(\.name).joined(separator: "\n")
                    #endif
                    fileClipboardURLs = selected.map(\.url)
                    fileClipboardOperation = .copy
                    storageFeedbackMessage = "Copied \(selected.count) item(s) to clipboard."
                    isFilesSelectionMode = false
                    selectedFileIDs.removeAll()
                } label: {
                    Label(L10n.tr("Copy to clipboard"), systemImage: "doc.on.clipboard")
                }

                #if canImport(UIKit) && !os(watchOS)
                Button {
                    let urls = selected.filter { !$0.isDirectory }.map(\.url)
                    if let missingURL = urls.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
                        fileActionErrorMessage = "Could not export '\(missingURL.lastPathComponent)' because it no longer exists."
                    } else if !urls.isEmpty {
                        exportURLs = urls
                    }
                } label: {
                    Label(L10n.tr("Save to Files"), systemImage: "folder.badge.plus")
                }
                .disabled(selected.filter { !$0.isDirectory }.isEmpty)
                #endif

                if let entry = singleEntry {
                    Button {
                        inspectedDiskEntry = entry
                    } label: {
                        Label(L10n.tr("Details"), systemImage: "info.circle")
                    }

                    Button {
                        diskRenameText = entry.name
                        diskEntryToRename = entry
                    } label: {
                        Label(L10n.tr("Rename"), systemImage: "pencil")
                    }

                    if !entry.isDirectory && ArchiveExtractor.canExtract(url: entry.url) {
                        Button {
                            extractDiskArchive(entry)
                            isFilesSelectionMode = false
                            selectedFileIDs.removeAll()
                        } label: {
                            Label(L10n.tr("Unzip"), systemImage: "archivebox")
                        }
                    }
                }

                Button {
                    compressSelectedFiles()
                } label: {
                    Label(L10n.tr("Compress"), systemImage: "doc.zipper")
                }

                let selectedFiles = selected.filter { !$0.isDirectory }
                let nonFavorited = selectedFiles.filter { !libraryStore.isFavorite(url: $0.url) }
                let favorited = selectedFiles.filter { libraryStore.isFavorite(url: $0.url) }
                if !nonFavorited.isEmpty {
                    Button {
                        for entry in nonFavorited {
                            libraryStore.toggleFavorite(for: entry.url)
                        }
                        storageFeedbackMessage = "Added \(nonFavorited.count) item(s) to Favorites."
                    } label: {
                        Label(L10n.tr("Add to Favorites"), systemImage: "star.fill")
                    }
                }
                if !favorited.isEmpty {
                    Button {
                        for entry in favorited {
                            libraryStore.toggleFavorite(for: entry.url)
                        }
                        storageFeedbackMessage = "Removed \(favorited.count) item(s) from Favorites."
                    } label: {
                        Label(L10n.tr("Remove from Favorites"), systemImage: "star.slash")
                    }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "ellipsis")
                        .scaledFont(size: 16, weight: .medium)
                    Text(L10n.tr("More"))
                        .scaledFont(size: 11, weight: .medium)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(!hasSelection)
        }
        .foregroundColor(hasSelection ? .primary : .secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .liquidGlassCapsule()
    }

    // MARK: - My Files Home Screen & Floating Search Bar

    private var cardBackgroundColor: Color {
        #if canImport(UIKit)
        return Color(UIColor.secondarySystemGroupedBackground)
        #else
        return Color.secondary.opacity(0.08)
        #endif
    }

    private var groupedBackgroundColor: Color {
        #if canImport(UIKit)
        return Color(UIColor.systemGroupedBackground)
        #else
        return Color.clear
        #endif
    }

    private var recentAddedCount24h: Int {
        let cutoff = Date().addingTimeInterval(-86_400)
        return allAppFiles.filter { ($0.modificationDate ?? .distantPast) >= cutoff }.count
    }

    private var recentAppFiles: [DownloadsDirectoryManager.DirectoryEntry] {
        DownloadsDirectoryManager.recentDirectoryEntries(
            allAppFiles,
            since: Date().addingTimeInterval(-30 * 86_400)
        )
    }

    private var filesHomeRootView: some View {
        let report = storageReport ?? .empty
        let appTotalBytes = report.totalDownloadsBytes
            + report.partialFilesBytes
            + recycleBinSummary.bytes
            + thumbnailCacheSummary.bytes
        let recentSlice = Array(allAppFiles.prefix(10))

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                // Header: "My Files" + overflow menu
                HStack(alignment: .center) {
                    if let dismiss = onDismiss {
                        Button(L10n.tr("Done")) { dismiss() }
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(L10n.tr("Files"))
                        .font(.system(size: 28, weight: .bold))
                        .foregroundColor(.primary)
                    Spacer()
                    Menu {
                        Button {
                            Task { await refreshLibrary() }
                        } label: {
                            Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise")
                        }
                        Button {
                            currentBrowseDirectory = baseDirectory
                            activeHomeSubpage = .appFolder
                        } label: {
                            Label(L10n.tr("Browse App Folder"), systemImage: "folder")
                        }
                        Button {
                            showPDFLibrary = true
                        } label: {
                            Label(L10n.tr("PDF Library"), systemImage: "doc.richtext")
                        }
                        Button {
                            activeHomeSubpage = .manageStorage
                        } label: {
                            Label(L10n.tr("Manage Storage"), systemImage: "chart.pie")
                        }
                        Button {
                            activeHomeSubpage = .recycleBin
                        } label: {
                            Label(L10n.tr("Recycle Bin"), systemImage: "trash")
                        }
                        Divider()
                        Button {
                            isShowingFilesSettings = true
                        } label: {
                            Label(L10n.tr("Files Settings"), systemImage: "gearshape")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .scaledFont(size: 16, weight: .semibold)
                            .foregroundColor(.primary)
                            .frame(width: 38, height: 38)
                            .liquidGlassCapsule()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)

                // Categories Card (2-column grid matching screenshot UI model with our app's categories)
                let categoryCounts = Dictionary(grouping: allAppFiles, by: \.category).mapValues(\.count)
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 14
                ) {
                    ForEach(DownloadCategory.allCases) { category in
                        let count = categoryCounts[category] ?? 0
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                activeHomeSubpage = .category(category)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(.ultraThinMaterial)
                                        .frame(width: 42, height: 42)
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: [category.tintColor.opacity(0.26), category.tintColor.opacity(0.09)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 42, height: 42)
                                    Circle()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.55), category.tintColor.opacity(0.25)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1
                                        )
                                        .frame(width: 42, height: 42)
                                    Image(systemName: category.iconName)
                                        .scaledFont(size: 16, weight: .semibold)
                                        .foregroundColor(category.tintColor)
                                }
                                .shadow(color: category.tintColor.opacity(0.18), radius: 6, x: 0, y: 3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(L10n.tr(category.displayName))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    if count > 0 {
                                        Text("\(count)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    // Favorites category tile (unified across all file types)
                    let favoriteCount = favoriteAppFiles.count
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            activeHomeSubpage = .favorites
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .frame(width: 42, height: 42)
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.yellow.opacity(0.28), Color.orange.opacity(0.10)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 42, height: 42)
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.55), Color.yellow.opacity(0.30)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1
                                    )
                                    .frame(width: 42, height: 42)
                                Image(systemName: "star.fill")
                                    .scaledFont(size: 16, weight: .semibold)
                                    .foregroundColor(.yellow)
                            }
                            .shadow(color: Color.yellow.opacity(0.20), radius: 6, x: 0, y: 3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L10n.tr("Favorites"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                if favoriteCount > 0 {
                                    Text("\(favoriteCount)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .liquidGlassCard(cornerRadius: 24)
                .padding(.horizontal, 16)

                // Recent Files Card
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            activeHomeSubpage = .recentFiles
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if recentAddedCount24h > 0 {
                                Text(L10n.tr("%@ new added recently", "\(recentAddedCount24h)"))
                                    .font(.headline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .offset(y: -4)
                            } else {
                                Text(L10n.tr("Recent files"))
                                    .font(.headline.weight(.semibold))
                                    .foregroundColor(.primary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .scaledFont(size: 13, weight: .semibold)
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    if recentSlice.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "clock")
                                .foregroundColor(.secondary)
                            Text(L10n.tr("Downloaded and saved files in your app folder will appear here."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 10)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(recentSlice) { entry in
                                    FilesRecentThumbnailTile(entry: entry) {
                                        handleQuickOpenEntry(entry)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 24)
                .padding(.horizontal, 16)

                // Storage Section (App Storage)
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("Storage"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 22)

                    VStack(spacing: 0) {
                        // Managed app storage, including downloads, recycle bin, and thumbnail cache.
                        Button {
                            currentBrowseDirectory = baseDirectory
                            refreshFilesAndStorage()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                activeHomeSubpage = .appFolder
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "internaldrive")
                                    .scaledFont(size: 20, weight: .medium)
                                    .foregroundColor(.primary)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr("App Storage"))
                                        .font(.body.weight(.medium))
                                        .foregroundColor(.primary)
                                    Text(storageReport == nil && isLoadingStorageAnalysis
                                         ? L10n.tr("Analyzing storage...")
                                         : "\(ByteCountFormatter.string(fromByteCount: appTotalBytes, countStyle: .file)) used • \(report.totalDownloadsCount) files")
                                        .font(.caption)
                                        .foregroundColor(.blue)
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 5) {
                                    if storageReport == nil && isLoadingStorageAnalysis {
                                        ProgressView()
                                    } else {
                                        Text(ByteCountFormatter.string(fromByteCount: appTotalBytes, countStyle: .file))
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                        appStorageMiniBar(report: report, totalAppBytes: appTotalBytes)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .liquidGlassCard(cornerRadius: 24)
                    .padding(.horizontal, 16)
                }

                // Utilities Section (Manage storage + Recycle bin)
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("Utilities"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 22)

                    VStack(spacing: 0) {
                        Button {
                            refreshFilesAndStorage()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                activeHomeSubpage = .manageStorage
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "chart.pie")
                                    .scaledFont(size: 20, weight: .medium)
                                    .foregroundColor(.primary)
                                    .frame(width: 28)
                                Text(L10n.tr("Manage storage"))
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                                if storageReport == nil && isLoadingStorageAnalysis {
                                    ProgressView()
                                } else if report.partialFilesBytes > 0 || appTotalBytes > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: appTotalBytes, countStyle: .file))
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .scaledFont(size: 12, weight: .semibold)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 58)

                        Button {
                            recycleBinSummary = RecycleBinManager.usageSummary(in: baseDirectory)
                            withAnimation(.easeInOut(duration: 0.2)) {
                                activeHomeSubpage = .recycleBin
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "trash")
                                    .scaledFont(size: 20, weight: .medium)
                                    .foregroundColor(.primary)
                                    .frame(width: 28)
                                Text(L10n.tr("Recycle bin"))
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                                if recycleBinSummary.count > 0 {
                                    Text("\(recycleBinSummary.count) • \(ByteCountFormatter.string(fromByteCount: recycleBinSummary.bytes, countStyle: .file))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .scaledFont(size: 12, weight: .semibold)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 58)

                        Button {
                            showPDFLibrary = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "doc.richtext")
                                    .scaledFont(size: 20, weight: .medium)
                                    .foregroundColor(.primary)
                                    .frame(width: 28)
                                Text(L10n.tr("PDF Library"))
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .scaledFont(size: 12, weight: .semibold)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 58)

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                activeHomeSubpage = .mediaLibraryHome
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "play.rectangle.on.rectangle")
                                    .scaledFont(size: 20, weight: .medium)
                                    .foregroundColor(.primary)
                                    .frame(width: 28)
                                Text(L10n.tr("Media Library"))
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .scaledFont(size: 12, weight: .semibold)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .liquidGlassCard(cornerRadius: 24)
                    .padding(.horizontal, 16)
                }

                Spacer(minLength: bottomMenuClearance > 0 ? 140 : 78)
            }
            .padding(.bottom, 16)
        }
        .background(FilesGlassBackdrop())
        .sheet(isPresented: $showPDFLibrary) {
            BrowserPDFLibraryView(appFilesDirectory: baseDirectory)
        }
    }

    @ViewBuilder
    private func appStorageMiniBar(report: StorageUsageReport, totalAppBytes: Int64) -> some View {
        let nonZero = report.categoryUsages.filter { $0.bytes > 0 }
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                if totalAppBytes > 0 && !nonZero.isEmpty {
                    HStack(spacing: 1) {
                        ForEach(nonZero) { usage in
                            let fraction = max(0.04, CGFloat(usage.bytes) / CGFloat(totalAppBytes))
                            Rectangle()
                                .fill(usage.category.tintColor)
                                .frame(width: geo.size.width * fraction)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(width: 68, height: 6)
    }

    private var floatingFilesSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(size: 14, weight: .medium)
                    .foregroundColor(.secondary)

                TextField(L10n.tr("Search files..."), text: $searchText)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .autocorrectionDisabled(true)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .scaledFont(size: 14)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .liquidGlassCapsule()
        }
        .padding(.horizontal, 16)
    }

    private func subpageTitle(for subpage: FilesHomeSubpage) -> String {
        switch subpage {
        case .appFolder: return L10n.tr("App Storage")
        case .category(let cat): return L10n.tr(cat.displayName)
        case .favorites: return L10n.tr("Favorites")
        case .recentFiles: return L10n.tr("Recent files")
        case .manageStorage: return L10n.tr("Manage storage")
        case .recycleBin: return L10n.tr("Recycle bin")
        case .mediaLibraryHome: return L10n.tr("Media Library")
        case .mediaLibrary(let sec): return sec.rawValue
        }
    }

    private func handleSubpageSwipeBack(for subpage: FilesHomeSubpage) {
        if case .appFolder = subpage {
            let activeDir = currentBrowseDirectory ?? baseDirectory
            if activeDir.standardizedFileURL != baseDirectory.standardizedFileURL {
                navigateUpDirectory()
                return
            }
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            activeHomeSubpage = nil
            isFilesSelectionMode = false
            selectedFileIDs.removeAll()
        }
    }

    private func subpageHeader(for subpage: FilesHomeSubpage) -> some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    activeHomeSubpage = nil
                    isFilesSelectionMode = false
                    selectedFileIDs.removeAll()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .scaledFont(size: 15, weight: .semibold)
                    Text(L10n.tr("Files"))
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundColor(.accentColor)
                .padding(.vertical, 6)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text(subpageTitle(for: subpage))
                .font(.headline)
                .lineLimit(1)

            Spacer()

            Button {
                Task { await refreshLibrary() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .scaledFont(size: 15, weight: .medium)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func subpageContent(for subpage: FilesHomeSubpage) -> some View {
        switch subpage {
        case .appFolder:
            filesBrowserView
        case .category(let category):
            filteredEntriesListView(
                entries: allAppFiles.filter { $0.category == category },
                emptyTitle: "No \(category.displayName.lowercased()) in app storage"
            )
        case .favorites:
            filteredEntriesListView(
                entries: favoriteAppFiles,
                emptyTitle: "No favorite files yet"
            )
        case .recentFiles:
            filteredEntriesListView(
                entries: recentAppFiles,
                emptyTitle: "No files modified in the last 30 days"
            )
        case .manageStorage:
            storageUsageView
        case .recycleBin:
            RecycleBinView(
                baseDirectory: baseDirectory,
                searchText: searchText,
                libraryStore: libraryStore
            ) {
                refreshFilesAndStorage()
                Task { await refreshLibrary() }
            }
        case .mediaLibraryHome:
            mediaLibraryLandingView
        case .mediaLibrary(let sec):
            switch sec {
            case .all:
                VStack(spacing: 0) {
                    allMediaFilterBar
                    allMediaListView
                }
            case .continueWatching:
                continueWatchingListView
            case .folders:
                foldersListView
            case .playlists:
                playlistsListView
            case .favorites:
                favoritesListView
            case .history:
                historyListView
            case .trash:
                RecycleBinView(
                    baseDirectory: baseDirectory,
                    searchText: searchText,
                    libraryStore: libraryStore
                ) {
                    refreshFilesAndStorage()
                    Task { await refreshLibrary() }
                }
            default:
                filesBrowserView
            }
        }
    }

    private var homeSearchResultsView: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = allAppFiles.filter { $0.name.lowercased().contains(q) }
        return VStack(spacing: 0) {
            HStack {
                Text(L10n.tr("Search Results (%@)", "\(matches.count)"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            filteredEntriesListView(entries: matches, emptyTitle: "No files matching '\(searchText)'")
        }
    }

    private var mediaLibraryLandingView: some View {
        let items: [(title: String, icon: String, tint: Color, badge: String?, action: () -> Void)] = [
            (
                L10n.tr("All Media"),
                "play.rectangle.on.rectangle.fill",
                .blue,
                libraryStore.mediaItems.isEmpty ? nil : "\(libraryStore.mediaItems.count)",
                { activeHomeSubpage = .mediaLibrary(.all) }
            ),
            (
                L10n.tr("Videos"),
                DownloadCategory.videos.iconName,
                DownloadCategory.videos.tintColor,
                nil,
                { activeHomeSubpage = .category(.videos) }
            ),
            (
                L10n.tr("Audio"),
                DownloadCategory.audio.iconName,
                DownloadCategory.audio.tintColor,
                nil,
                { activeHomeSubpage = .category(.audio) }
            ),
            (
                L10n.tr("Continue Watching"),
                "play.circle.fill",
                .indigo,
                nil,
                { activeHomeSubpage = .mediaLibrary(.continueWatching) }
            ),
            (
                L10n.tr("Playlists"),
                "music.note.list",
                .purple,
                libraryStore.playlists.isEmpty ? nil : "\(libraryStore.playlists.count)",
                { activeHomeSubpage = .mediaLibrary(.playlists) }
            ),
            (
                L10n.tr("Favorites"),
                "star.fill",
                .yellow,
                libraryStore.favorites.isEmpty ? nil : "\(libraryStore.favorites.count)",
                { activeHomeSubpage = .mediaLibrary(.favorites) }
            ),
            (
                L10n.tr("History"),
                "clock.arrow.circlepath",
                .teal,
                nil,
                { activeHomeSubpage = .mediaLibrary(.history) }
            )
        ]

        return ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Divider().padding(.leading, 66)
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            item.action()
                        }
                    } label: {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(item.tint.opacity(0.15))
                                    .frame(width: 36, height: 36)
                                Image(systemName: item.icon)
                                    .scaledFont(size: 16, weight: .semibold)
                                    .foregroundColor(item.tint)
                            }
                            Text(item.title)
                                .font(.body.weight(.medium))
                                .foregroundColor(.primary)
                            Spacer()
                            if let badge = item.badge {
                                Text(badge)
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .scaledFont(size: 12, weight: .semibold)
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .liquidGlassCard(cornerRadius: 24)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
        }
    }

    private var favoriteAppFiles: [DownloadsDirectoryManager.DirectoryEntry] {
        allAppFiles.filter { libraryStore.isFavorite(url: $0.url) }
    }

    @ViewBuilder
    private func filteredEntriesListView(entries: [DownloadsDirectoryManager.DirectoryEntry], emptyTitle: String) -> some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visible = q.isEmpty ? entries : entries.filter { $0.name.lowercased().contains(q) }
        if visible.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "doc.text.magnifyingglass")
                    .scaledFont(size: 38, weight: .light)
                    .foregroundColor(.secondary)
                Text(L10n.tr(emptyTitle))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)
            }
            .padding(24)
            .liquidGlassCard(cornerRadius: 20)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                if isFilesSelectionMode {
                    HStack(spacing: 10) {
                        Button(L10n.tr("Done")) {
                            isFilesSelectionMode = false
                            selectedFileIDs.removeAll()
                        }
                        .font(.subheadline.weight(.semibold))

                        Text(L10n.tr("%@ selected", String(describing: selectedFileIDs.count)))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)

                        Spacer()

                        Button(selectedFileIDs.count == visible.count && !visible.isEmpty ? L10n.tr("Deselect All") : L10n.tr("Select All")) {
                            if selectedFileIDs.count == visible.count {
                                selectedFileIDs.removeAll()
                            } else {
                                selectedFileIDs = Set(visible.map(\.id))
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidGlassCapsule()
                    .padding(.horizontal, 12)
                    .padding(.top, 6)

                    topFileSelectionMenuBar(hasSelection: !selectedFileIDs.isEmpty)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(visible) { entry in
                            let isSelected = selectedFileIDs.contains(entry.id)
                            let isFav = libraryStore.isFavorite(url: entry.url)
                            HStack(spacing: 12) {
                                if isFilesSelectionMode {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundColor(isSelected ? .accentColor : .secondary)
                                }
                                FileThumbnailView(
                                    url: entry.url,
                                    isDirectory: false,
                                    category: entry.category,
                                    size: 46,
                                    cornerRadius: 12
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text(entry.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        if isFav {
                                            Image(systemName: "star.fill")
                                                .font(.caption2)
                                                .foregroundColor(.yellow)
                                                .accessibilityLabel(L10n.tr("Favorite"))
                                        }
                                        if entry.isHidden {
                                            Image(systemName: "eye.slash")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                                .accessibilityLabel(L10n.tr("Hidden"))
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                        if let date = entry.modificationDate {
                                            Text("•")
                                            Text(date, style: .date)
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                }
                                Spacer()
                                if !isFilesSelectionMode {
                                    Menu {
                                        Button {
                                            inspectedDiskEntry = entry
                                        } label: {
                                            Label(L10n.tr("File Details"), systemImage: "info.circle")
                                        }
                                        Button {
                                            libraryStore.toggleFavorite(for: entry.url)
                                            storageFeedbackMessage = isFav ? "Removed from Favorites." : "Added to Favorites."
                                        } label: {
                                            Label(
                                                isFav ? L10n.tr("Remove from Favorites") : L10n.tr("Add to Favorites"),
                                                systemImage: isFav ? "star.slash" : "star.fill"
                                            )
                                        }
                                        Divider()
                                        Button(role: .destructive) {
                                            diskEntryToDelete = entry
                                        } label: {
                                            Label(L10n.tr("Delete"), systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.secondary)
                                            .frame(width: 32, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background {
                                let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                                if isFilesSelectionMode && isSelected {
                                    cardShape.fill(Color.accentColor.opacity(0.14))
                                        .background(.ultraThinMaterial, in: cardShape)
                                } else {
                                    cardShape.fill(.ultraThinMaterial)
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(
                                        isFilesSelectionMode && isSelected
                                            ? Color.accentColor.opacity(0.55)
                                            : Color.primary.opacity(0.10),
                                        lineWidth: isFilesSelectionMode && isSelected ? 1.25 : 0.75
                                    )
                            )
                            .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .onTapGesture {
                                if isFilesSelectionMode {
                                    if isSelected {
                                        selectedFileIDs.remove(entry.id)
                                    } else {
                                        selectedFileIDs.insert(entry.id)
                                    }
                                } else {
                                    handleQuickOpenEntry(entry)
                                }
                            }
                            .onLongPressGesture(minimumDuration: 0.4) {
                                enableSelectionMode(selecting: entry)
                            }
                            .contextMenu {
                                Button {
                                    inspectedDiskEntry = entry
                                } label: {
                                    Label(L10n.tr("File Details"), systemImage: "info.circle")
                                }
                                Button {
                                    libraryStore.toggleFavorite(for: entry.url)
                                    storageFeedbackMessage = isFav ? "Removed from Favorites." : "Added to Favorites."
                                } label: {
                                    Label(
                                        isFav ? L10n.tr("Remove from Favorites") : L10n.tr("Add to Favorites"),
                                        systemImage: isFav ? "star.slash" : "star.fill"
                                    )
                                }
                                Button {
                                    enableSelectionMode(selecting: entry)
                                } label: {
                                    Label(L10n.tr("Select"), systemImage: "checkmark.circle")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    diskEntryToDelete = entry
                                } label: {
                                    Label(L10n.tr("Delete"), systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
                }
            }
        }
    }

    private func handleQuickOpenEntry(_ entry: DownloadsDirectoryManager.DirectoryEntry) {
        guard FileManager.default.fileExists(atPath: entry.url.path) else {
            fileActionErrorMessage = L10n.tr("This file no longer exists or was moved.")
            return
        }
        let ext = entry.url.pathExtension.lowercased()
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "svg"]
        let textExts: Set<String> = ["txt", "md", "csv", "json", "xml", "html", "htm", "log", "swift", "js", "ts", "py", "css", "yml", "yaml", "vtt", "srt"]

        if entry.category == .videos || entry.category == .audio || entry.url.isPlayableMedia {
            activePlaybackTitle = entry.name
            activePlaybackURL = entry.url
        } else if ext == "pdf" {
            #if canImport(PDFKit)
            previewedPDFEntry = entry
            #else
            inspectedDiskEntry = entry
            #endif
        } else if imageExts.contains(ext) {
            previewedImageEntry = entry
        } else if textExts.contains(ext) {
            previewedTextEntry = entry
        } else {
            inspectedDiskEntry = entry
        }
    }

    private var storageUsageView: some View {
        let report = storageReport ?? .empty
        let totalAppUsed = report.totalDownloadsBytes
            + report.partialFilesBytes
            + recycleBinSummary.bytes
            + thumbnailCacheSummary.bytes
        let largestFiles = Array(allAppFiles.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(10))

        return ScrollView {
            VStack(spacing: 14) {
                if isLoadingStorageAnalysis && storageReport == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.tr("Analyzing storage..."))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .liquidGlassCard(cornerRadius: 20)
                }

                if !report.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.tr("Incomplete Storage Analysis"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.orange)
                        Text(L10n.tr("Some locations could not be inspected. Reported totals may be lower than actual usage."))
                            .font(.subheadline)
                            .foregroundColor(.orange)
                        ForEach(Array(report.warnings.prefix(3).enumerated()), id: \.offset) { _, warning in
                            Text(warning)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if report.warnings.count > 3 {
                            Text(L10n.tr("%d additional scan warning(s)", report.warnings.count - 3))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .liquidGlassCard(cornerRadius: 20)
                }

                // App Storage Overview Card
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("App Storage Overview"), systemImage: "internaldrive.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    storageOverviewRow(
                        label: L10n.tr("Total App Storage Used"),
                        icon: "internaldrive.fill",
                        value: ByteCountFormatter.string(fromByteCount: totalAppUsed, countStyle: .file),
                        valueColor: .blue,
                        emphasize: true
                    )
                    Divider().opacity(0.45)
                    storageOverviewRow(
                        label: L10n.tr("App Files"),
                        icon: "doc.on.doc.fill",
                        value: "\(ByteCountFormatter.string(fromByteCount: report.totalDownloadsBytes, countStyle: .file)) (\(report.totalDownloadsCount))",
                        valueColor: .secondary
                    )
                    Divider().opacity(0.45)
                    storageOverviewRow(
                        label: L10n.tr("Leftover Partial Files"),
                        icon: "doc.badge.clock",
                        value: "\(ByteCountFormatter.string(fromByteCount: report.partialFilesBytes, countStyle: .file)) (\(report.partialFiles.count))",
                        valueColor: report.partialFilesBytes > 0 ? .orange : .secondary
                    )
                    Divider().opacity(0.45)
                    storageOverviewRow(
                        label: L10n.tr("Recycle Bin"),
                        icon: "trash",
                        value: "\(ByteCountFormatter.string(fromByteCount: recycleBinSummary.bytes, countStyle: .file)) (\(recycleBinSummary.count))",
                        valueColor: recycleBinSummary.count > 0 ? .red : .secondary
                    )
                    Divider().opacity(0.45)
                    storageOverviewRow(
                        label: L10n.tr("Thumbnail Cache"),
                        icon: "photo.on.rectangle.angled",
                        value: "\(ByteCountFormatter.string(fromByteCount: thumbnailCacheSummary.bytes, countStyle: .file)) (\(thumbnailCacheSummary.count))",
                        valueColor: .secondary
                    )

                    Text(L10n.tr("Includes downloads, the Recycle Bin, and thumbnail cache; other app-container data may be excluded."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.top, 2)
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 20)

                // Space by Category Card
                VStack(alignment: .leading, spacing: 12) {
                    Label(L10n.tr("Space by Category"), systemImage: "chart.pie.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    ForEach(Array(report.categoryUsages.enumerated()), id: \.element.id) { index, usage in
                        if index > 0 {
                            Divider().opacity(0.45)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Label(usage.category.displayName, systemImage: usage.category.iconName)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)) • \(usage.fileCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                                if usage.bytes > 0 {
                                    Button(L10n.tr("Clear")) {
                                        categoryToClear = usage.category
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.red)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.red.opacity(0.12)))
                                    .buttonStyle(.plain)
                                }
                            }

                            if report.totalDownloadsBytes > 0 {
                                ProgressView(value: Double(usage.bytes), total: Double(report.totalDownloadsBytes))
                                    .tint(usage.category.tintColor)
                            }
                        }
                    }

                    Text(L10n.tr("Storage used by files inside your app folder in each category."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 20)

                // Large Files Card
                if !largestFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(L10n.tr("Large Files in App"), systemImage: "externaldrive.badge.timemachine")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)

                        ForEach(Array(largestFiles.enumerated()), id: \.element.id) { index, file in
                            if index > 0 {
                                Divider().opacity(0.45)
                            }
                            HStack(spacing: 10) {
                                Image(systemName: file.category.iconName)
                                    .foregroundColor(file.category.tintColor)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button(L10n.tr("Remove")) {
                                    diskEntryToDelete = file
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.red)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.red.opacity(0.12)))
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .liquidGlassCard(cornerRadius: 20)
                }

                // Cleanup Card
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Cleanup"), systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    storageCleanupButton(
                        title: L10n.tr("Clear Leftover Partial Files"),
                        icon: "sparkles",
                        sizeText: ByteCountFormatter.string(fromByteCount: report.partialFilesBytes, countStyle: .file),
                        isDisabled: report.partialFiles.isEmpty
                    ) {
                        showClearPartialAlert = true
                    }

                    storageCleanupButton(
                        title: L10n.tr("Empty Recycle Bin"),
                        icon: "trash.slash",
                        sizeText: ByteCountFormatter.string(fromByteCount: recycleBinSummary.bytes, countStyle: .file),
                        isDisabled: recycleBinSummary.count == 0
                    ) {
                        do {
                            let res = try RecycleBinManager.emptyRecycleBin(in: baseDirectory)
                            storageFeedbackMessage = "Emptied Recycle bin (\(res.deletedFileCount) items, \(ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)))."
                        } catch {
                            storageFeedbackMessage = "Could not empty Recycle bin: \(error.localizedDescription)"
                        }
                        refreshFilesAndStorage()
                        Task { await refreshLibrary() }
                    }

                    storageCleanupButton(
                        title: L10n.tr("Clear Thumbnail Cache"),
                        icon: "photo.stack",
                        sizeText: ByteCountFormatter.string(fromByteCount: thumbnailCacheSummary.bytes, countStyle: .file),
                        isDisabled: thumbnailCacheSummary.count == 0
                    ) {
                        let res = FileThumbnailManager.shared.clearAllThumbnails()
                        storageFeedbackMessage = "Cleared \(res.deletedFileCount) cached thumbnails (\(ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)))."
                        refreshFilesAndStorage()
                    }

                    if let msg = storageFeedbackMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(.blue)
                    }

                    Text(L10n.tr("Removes orphaned .part and .tmp files without affecting active or paused transfers."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 20)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, bottomMenuClearance > 0 ? 120 : 28)
        }
    }

    private func storageOverviewRow(
        label: String,
        icon: String,
        value: String,
        valueColor: Color,
        emphasize: Bool = false
    ) -> some View {
        HStack {
            Label(label, systemImage: icon)
                .font(.subheadline.weight(emphasize ? .semibold : .regular))
                .foregroundColor(.primary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(emphasize ? .semibold : .regular).monospacedDigit())
                .foregroundColor(valueColor)
        }
    }

    private func storageCleanupButton(
        title: String,
        icon: String,
        sizeText: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: .destructive, action: action) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(sizeText)
                    .font(.caption.monospacedDigit())
            }
            .foregroundColor(isDisabled ? .secondary : .red)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDisabled ? Color.primary.opacity(0.05) : Color.red.opacity(0.11))
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func refreshHistory() async {
        let recs = await historyStore.historyRecords()
        self.historyRecords = recs
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }

    #if canImport(UIKit) && !os(watchOS)
    @MainActor
    private func shareMediaFiles(urls: [URL]) {
        guard !urls.isEmpty else {
            fileActionErrorMessage = "Select at least one file to share."
            return
        }
        if let missingURL = urls.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            fileActionErrorMessage = "Could not share '\(missingURL.lastPathComponent)' because it no longer exists."
            return
        }
        shareURLs = urls
    }
    #endif
}

private enum FileClipboardOperation {
    case copy
    case move
}

private enum FileSortOption: String, CaseIterable {
    case name
    case date
    case size
    case type

    var displayName: String {
        switch self {
        case .name: return L10n.tr("Name")
        case .date: return L10n.tr("Date")
        case .size: return L10n.tr("Size")
        case .type: return L10n.tr("Type")
        }
    }
}

private enum FileCategoryFilter: String, CaseIterable {
    case all
    case favorites
    case folders
    case videos
    case audio
    case archives
    case documents
    case images

    var displayName: String {
        switch self {
        case .all: return L10n.tr("All")
        case .favorites: return L10n.tr("Favorites")
        case .folders: return L10n.tr("Folders")
        case .videos: return L10n.tr("Videos")
        case .audio: return L10n.tr("Audio")
        case .archives: return L10n.tr("Archives")
        case .documents: return L10n.tr("Documents")
        case .images: return L10n.tr("Images")
        }
    }
}

private struct FileOperationReport: Identifiable {
    let id = UUID()
    let title: String
    let result: DownloadsDirectoryManager.FileOperationResult
}

private struct FileOperationReportView: View {
    let report: FileOperationReport
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        Label(L10n.tr("Successful"), systemImage: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Spacer()
                        Text(String(report.result.successfulItems.count))
                    }
                    HStack {
                        Label(L10n.tr("Failed"), systemImage: "xmark.circle.fill")
                            .foregroundColor(.red)
                        Spacer()
                        Text(String(report.result.failedItems.count))
                    }
                    HStack {
                        Label(L10n.tr("Skipped"), systemImage: "minus.circle.fill")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(String(report.result.skippedItems.count))
                    }
                    if report.result.wasCancelled {
                        Label(L10n.tr("Cancelled; unprocessed files were left unchanged."), systemImage: "xmark")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text(L10n.tr("Items"))) {
                    if report.result.items.isEmpty {
                        Text(L10n.tr("No files were processed."))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(report.result.items.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.sourceURL.lastPathComponent)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(statusTitle(item.status))
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(statusColor(item.status))
                                }
                                if let destinationURL = item.destinationURL {
                                    Text(destinationURL.path)
                                        .font(.caption.monospaced())
                                        .foregroundColor(.secondary)
                                        .textSelection(.enabled)
                                }
                                if let message = item.message {
                                    Text(message)
                                        .font(.caption)
                                        .foregroundColor(item.status == .failed ? .red : .secondary)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("%@ Results", report.title))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .modernStackNavigation()
    }

    private func statusTitle(_ status: DownloadsDirectoryManager.FileOperationStatus) -> String {
        switch status {
        case .succeeded: return L10n.tr("Successful")
        case .failed: return L10n.tr("Failed")
        case .skipped: return L10n.tr("Skipped")
        }
    }

    private func statusColor(_ status: DownloadsDirectoryManager.FileOperationStatus) -> Color {
        switch status {
        case .succeeded: return .green
        case .failed: return .red
        case .skipped: return .secondary
        }
    }
}

private struct FileDetailsSheet: View {
    let entry: DownloadsDirectoryManager.DirectoryEntry
    let baseDirectory: URL
    let includeHidden: Bool
    @Environment(\.presentationMode) private var presentationMode
    @State private var directorySummary: DownloadsDirectoryManager.DirectoryContentsSummary? = nil
    @State private var directorySummaryError: String? = nil
    @State private var isLoadingDirectorySummary: Bool = true

    var body: some View {
        NavigationView {
            List {
                Section(header: Text(L10n.tr("General"))) {
                    detailRow(label: L10n.tr("Name"), value: entry.name)
                    detailRow(label: L10n.tr("Type"), value: entry.isDirectory ? L10n.tr("Folder") : entry.category.displayName)
                    if entry.isHidden {
                        detailRow(label: L10n.tr("Visibility"), value: L10n.tr("Hidden"))
                    }
                    if !entry.isDirectory {
                        detailRow(
                            label: L10n.tr("Size"),
                            value: "\(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)) (\(entry.sizeBytes) B)"
                        )
                    }
                    if let modDate = entry.modificationDate {
                        HStack {
                            Text(L10n.tr("Modified"))
                            Spacer()
                            Text(modDate, style: .date)
                            Text(modDate, style: .time)
                        }
                        .foregroundColor(.secondary)
                    }
                }
                if entry.isDirectory {
                    Section(header: Text(L10n.tr("Folder Contents"))) {
                        if isLoadingDirectorySummary {
                            ProgressView(L10n.tr("Calculating folder contents…"))
                        } else if let directorySummary {
                            detailRow(
                                label: L10n.tr(directorySummary.isComplete ? "Total Size" : "Partial Total Size"),
                                value: "\(ByteCountFormatter.string(fromByteCount: directorySummary.totalSizeBytes, countStyle: .file)) (\(directorySummary.totalSizeBytes) B)"
                            )
                            detailRow(
                                label: L10n.tr("Direct Items"),
                                value: String(directorySummary.directItemCount)
                            )
                            detailRow(
                                label: L10n.tr("Files (including nested)"),
                                value: String(directorySummary.recursiveFileCount)
                            )
                            detailRow(
                                label: L10n.tr("Folders (nested)"),
                                value: String(directorySummary.recursiveFolderCount)
                            )
                            if !directorySummary.isComplete {
                                Text(L10n.tr(
                                    "Some contents could not be read (%@ path(s)).",
                                    String(directorySummary.inaccessiblePaths.count)
                                ))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                        } else if let directorySummaryError {
                            Text(L10n.tr("Unable to calculate folder contents: %@", directorySummaryError))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Section(header: Text(L10n.tr("Location"))) {
                    Text(entry.url.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle(L10n.tr("File Details"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .task(id: entry.id) {
            guard entry.isDirectory else { return }
            isLoadingDirectorySummary = true
            directorySummary = nil
            directorySummaryError = nil
            do {
                let summary = try await DownloadsDirectoryManager.directoryContentsSummaryAsync(
                    in: entry.url,
                    within: baseDirectory,
                    includeHidden: includeHidden
                )
                guard !Task.isCancelled else { return }
                directorySummary = summary
            } catch {
                guard !Task.isCancelled else { return }
                directorySummaryError = error.localizedDescription
            }
            isLoadingDirectorySummary = false
        }
        .modernStackNavigation()
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Helper wrapper for Identifiable sheet presentation.
public struct IdentifiableItemWrapper: Identifiable {
    public var id: String { item.id }
    public let item: LIDMediaItem
}

/// Detailed technical media inspector sheet displaying container, codecs, resolution, bitrate, etc.
public struct LIDMediaInfoSheet: View {
    public let url: URL
    @Environment(\.presentationMode) private var presentationMode
    @State private var detail: LIDMediaDetailInfo? = nil
    @State private var isLoading: Bool = true

    public init(url: URL) {
        self.url = url
    }

    public var body: some View {
        NavigationView {
            Group {
                if isLoading {
                    ProgressView("Inspecting media metadata...")
                } else if let info = detail {
                    List {
                        Section(header: Text(L10n.tr("File Properties"))) {
                            detailRow(title: "Filename", value: info.fileName)
                            detailRow(title: "Container", value: info.containerFormat)
                            detailRow(title: "File Size", value: info.formattedFileSize)
                            if let dur = info.durationSeconds, dur > 0 {
                                detailRow(title: "Duration", value: info.formattedDuration)
                            }
                            if let bitrate = info.bitrateBps, bitrate > 0 {
                                detailRow(title: "Bitrate", value: info.formattedBitrate)
                            }
                            detailRow(title: "Path", value: info.fileURL.path)
                        }

                        if info.videoResolution != nil || info.videoCodec != nil {
                            Section(header: Text(L10n.tr("Video Stream"))) {
                                if let res = info.videoResolution {
                                    detailRow(title: "Resolution", value: res)
                                }
                                if let codec = info.videoCodec {
                                    detailRow(title: "Codec", value: codec)
                                }
                                if let fps = info.frameRateFps {
                                    detailRow(title: "Frame Rate", value: String(format: "%.2f fps", fps))
                                }
                            }
                        }

                        if info.audioCodec != nil || info.audioChannels != nil {
                            Section(header: Text(L10n.tr("Audio Stream"))) {
                                if let codec = info.audioCodec {
                                    detailRow(title: "Codec", value: codec)
                                }
                                if let ch = info.audioChannels {
                                    detailRow(title: "Channels", value: "\(ch) (\(ch == 2 ? "Stereo" : (ch > 2 ? "\(ch).1 Surround" : "Mono")))")
                                }
                                if let rate = info.audioSampleRateHz {
                                    detailRow(title: "Sample Rate", value: String(format: "%.1f kHz", rate / 1000.0))
                                }
                                if !info.audioLanguages.isEmpty {
                                    detailRow(title: "Languages", value: info.audioLanguages.joined(separator: ", "))
                                }
                            }
                        }

                        if !info.subtitleLanguages.isEmpty {
                            Section(header: Text(L10n.tr("Subtitles"))) {
                                detailRow(title: "Tracks", value: info.subtitleLanguages.joined(separator: ", "))
                            }
                        }
                    }
                    .libraryListStyle()
                } else {
                    Text(L10n.tr("Unable to read media properties."))
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle(L10n.tr("Media Information"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .task {
                let inspector = LIDMediaInspector()
                self.detail = await inspector.inspect(url: url)
                self.isLoading = false
            }
        }
    }

    private func detailRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

extension View {
    @ViewBuilder
    fileprivate func libraryListStyle() -> some View {
        #if os(iOS)
        self.listStyle(InsetGroupedListStyle())
        #else
        self.listStyle(PlainListStyle())
        #endif
    }
}

// MARK: - Asynchronous Media Thumbnail Loader & View

#if canImport(UIKit)
private final class LIDThumbnailCache {
    private let cache = NSCache<NSURL, UIImage>()

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func setImage(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }
}
#endif

private struct LIDMediaThumbnailView: View {
    let url: URL
    let mediaType: LIDMediaType
    #if canImport(UIKit)
    let thumbnailCache: LIDThumbnailCache
    @State private var thumbnail: UIImage? = nil

    init(url: URL, mediaType: LIDMediaType, thumbnailCache: LIDThumbnailCache = LIDThumbnailCache()) {
        self.url = url
        self.mediaType = mediaType
        self.thumbnailCache = thumbnailCache
    }
    #endif

    var body: some View {
        ZStack {
            LinearGradient(
                colors: mediaType == .video
                    ? [Color.blue.opacity(0.24), Color.indigo.opacity(0.18)]
                    : [Color.orange.opacity(0.24), Color.pink.opacity(0.18)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            #if canImport(UIKit)
            if let image = thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                fallbackIcon
            }
            #else
            fallbackIcon
            #endif
        }
        .task(id: url) {
            await loadThumbnailIfNeeded()
        }
    }

    private var fallbackIcon: some View {
        Image(systemName: mediaType == .video ? "film.fill" : "music.note")
            .scaledFont(size: 20, weight: .semibold)
            .foregroundColor(mediaType == .video ? .blue : .orange)
    }

    private func loadThumbnailIfNeeded() async {
        guard mediaType == .video else { return }
        #if canImport(UIKit) && canImport(AVFoundation)
        if let cached = thumbnailCache.image(for: url) {
            self.thumbnail = cached
            return
        }
        let targetURL = url
        let image: UIImage? = await Self.generateVideoThumbnail(for: targetURL)

        if let generated = image {
            thumbnailCache.setImage(generated, for: url)
            await MainActor.run {
                self.thumbnail = generated
            }
        }
        #endif
    }

    #if canImport(UIKit) && canImport(AVFoundation)
    nonisolated private static func generateVideoThumbnail(for targetURL: URL) async -> UIImage? {
        let asset = AVURLAsset(url: targetURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        let time = CMTime(seconds: 1.5, preferredTimescale: 600)
        if let cgImage = tryLogged({ try generator.copyCGImage(at: time, actualTime: nil) }) {
            return UIImage(cgImage: cgImage)
        }
        let zeroTime = CMTime.zero
        if let cgImage = tryLogged({ try generator.copyCGImage(at: zeroTime, actualTime: nil) }) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }
    #endif
}

private struct FileQuickLookSheetsModifier: ViewModifier {
    @Binding var previewedPDFEntry: DownloadsDirectoryManager.DirectoryEntry?
    @Binding var previewedImageEntry: DownloadsDirectoryManager.DirectoryEntry?
    @Binding var previewedTextEntry: DownloadsDirectoryManager.DirectoryEntry?

    func body(content: Content) -> some View {
        content
            #if canImport(PDFKit)
            .sheet(item: $previewedPDFEntry) { entry in
                BrowserPDFPreviewView(pdfURL: entry.url, title: entry.name)
            }
            #endif
            .sheet(item: $previewedImageEntry) { entry in
                LocalFileImageViewerSheet(url: entry.url, title: entry.name)
            }
            .sheet(item: $previewedTextEntry) { entry in
                LocalFileTextViewerSheet(url: entry.url, title: entry.name)
            }
    }
}

private struct LocalFileImageViewerSheet: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()
                ScrollView([.horizontal, .vertical]) {
                    #if canImport(UIKit)
                    if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(scale)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        scale = max(1.0, min(5.0, value))
                                    }
                            )
                            .padding(12)
                    } else {
                        Text(L10n.tr("Unable to open image."))
                            .foregroundColor(.secondary)
                            .padding(24)
                    }
                    #elseif canImport(AppKit)
                    if let data = try? Data(contentsOf: url), let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(scale)
                            .padding(12)
                    } else {
                        Text(L10n.tr("Unable to open image."))
                            .foregroundColor(.secondary)
                            .padding(24)
                    }
                    #endif
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) { dismiss() }
                }
            }
        }
    }
}

private struct LocalFileTextViewerSheet: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var content: String = ""
    @State private var loadError: String?

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()
                if let loadError {
                    Text(loadError)
                        .foregroundColor(.secondary)
                        .padding(24)
                } else {
                    ScrollView {
                        Text(content)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) { dismiss() }
                }
            }
            .onAppear {
                do {
                    let data = try Data(contentsOf: url)
                    let capped = data.prefix(512 * 1024)
                    content = String(data: capped, encoding: .utf8)
                        ?? String(data: capped, encoding: .isoLatin1)
                        ?? ""
                } catch {
                    loadError = error.localizedDescription
                }
            }
        }
    }
}
#endif
