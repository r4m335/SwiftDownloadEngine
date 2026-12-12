import Foundation

#if canImport(SwiftUI)
import SwiftUI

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
    @StateObject private var driveService = GoogleDriveService.shared

    @State private var selectedSection: LIDLibrarySection = .files
    @State private var selectedRootTab: FilesRootTab = .all
    @State private var selectedHomeCategory: DownloadCategory? = nil
    @State private var activeHomeSubpage: FilesHomeSubpage? = nil
    @State private var mediaFilter: LIDMediaType = .all
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isKeyboardVisible: Bool = false
    @AppStorage("mediaLibraryGridView") private var isGridView: Bool = false

    // Files browser & Storage usage state
    @State private var currentBrowseDirectory: URL? = nil
    @State private var directoryEntries: [DownloadsDirectoryManager.DirectoryEntry] = []
    @State private var allAppFiles: [DownloadsDirectoryManager.DirectoryEntry] = []
    @State private var recycleBinSummary: (count: Int, bytes: Int64) = (0, 0)
    @State private var thumbnailCacheSummary: (count: Int, bytes: Int64) = (0, 0)
    @State private var showGoogleDriveConnectSheet: Bool = false
    @State private var storageReport: StorageUsageReport? = nil
    @State private var showCreateDiskFolderAlert: Bool = false
    @State private var newDiskFolderName: String = ""
    @State private var showClearPartialAlert: Bool = false
    @State private var categoryToClear: DownloadCategory? = nil
    @State private var storageFeedbackMessage: String? = nil
    @State private var diskEntryToRename: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var diskRenameText: String = ""
    @State private var diskEntryToDelete: DownloadsDirectoryManager.DirectoryEntry? = nil
    @State private var isFilesSelectionMode: Bool = false
    @State private var selectedFileIDs: Set<String> = []
    @State private var fileClipboardURLs: [URL] = []
    @State private var fileClipboardOperation: FileClipboardOperation = .copy
    @State private var fileSortOption: FileSortOption = .name
    @State private var fileSortAscending: Bool = true
    @State private var fileCategoryFilter: FileCategoryFilter = .all
    @State private var showBulkDeleteFilesAlert: Bool = false
    @State private var inspectedDiskEntry: DownloadsDirectoryManager.DirectoryEntry? = nil

    // Playback presentation
    @State private var activePlaybackURL: URL? = nil
    @State private var activePlaybackTitle: String = ""

    // Modals
    @State private var inspectingMediaURL: URL? = nil
    @State private var itemToAddToPlaylist: LIDMediaItem? = nil
    @State private var itemToAddToFolder: LIDMediaItem? = nil
    @State private var showCreatePlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""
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

    private var trailingToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
        return .navigationBarTrailing
        #else
        return .primaryAction
        #endif
    }

    public var body: some View {
        applyLibraryModals(
            NavigationView {
                VStack(spacing: 0) {
                    if let subpage = activeHomeSubpage {
                        subpageHeader(for: subpage)
                        subpageContent(for: subpage)
                    } else {
                        filesHomeRootView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(
                    isFilesSelectionMode
                        ? (selectedFileIDs.isEmpty ? L10n.tr("Select Items") : L10n.tr("%@ Selected", "\(selectedFileIDs.count)"))
                        : L10n.tr("Files")
                )
                .toolbar {
                    ToolbarItemGroup(placement: trailingToolbarPlacement) {
                        if activeHomeSubpage == nil {
                            filesRootToolbarContent
                        }
                    }
                }
                #if os(iOS)
                .navigationBarHidden(activeHomeSubpage != nil)
                #endif
                .task {
                    await refreshLibrary()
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
            .sheet(isPresented: $showGoogleDriveConnectSheet) {
                GoogleDriveConnectSheet(driveService: driveService)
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
                        let trimmed = diskRenameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            let dest = entry.url.deletingLastPathComponent().appendingPathComponent(trimmed)
                            do {
                                try FileManager.default.moveItem(at: entry.url, to: dest)
                            } catch {
                                PipelineLogger.shared.log("[LIDPlayerLibraryView] Failed to rename '\(entry.name)': \(error.localizedDescription)")
                                storageFeedbackMessage = "Failed to rename '\(entry.name)': \(error.localizedDescription)"
                            }
                            refreshFilesAndStorage()
                            Task { await refreshLibrary() }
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
                            try RecycleBinManager.moveToRecycleBin(url: entry.url, baseDirectory: baseDirectory)
                            FileThumbnailManager.shared.removeThumbnails(for: entry.url)
                            storageFeedbackMessage = "Moved '\(entry.name)' to Recycle bin."
                        } catch {
                            PipelineLogger.shared.log("[LIDPlayerLibraryView] Failed to move '\(entry.name)' to Recycle bin: \(error.localizedDescription)")
                            storageFeedbackMessage = "Failed to delete '\(entry.name)': \(error.localizedDescription)"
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
                Text(L10n.tr("Are you sure you want to permanently delete %@ selected item(s)?", String(describing: selectedFileIDs.count)))
            }
            .sheet(item: $inspectedDiskEntry) { entry in
                FileDetailsSheet(entry: entry)
            }
            .alert(L10n.tr("Clear Leftover Partial Files"), isPresented: $showClearPartialAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) {}
                Button(L10n.tr("Clear"), role: .destructive) {
                    let result = StorageUsageAnalyzer.clearPartialFiles(
                        in: baseDirectory,
                        activeDestinationPaths: activeTransferDestinationPaths()
                    )
                    let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                    storageFeedbackMessage = result.deletedFileCount > 0
                        ? "Cleared \(result.deletedFileCount) partial file\(result.deletedFileCount == 1 ? "" : "s") (\(freed))."
                        : "No leftover partial files to clear."
                    refreshFilesAndStorage()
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
                        let result = StorageUsageAnalyzer.clearCategoryFiles(
                            cat,
                            in: baseDirectory,
                            activeDestinationPaths: activeTransferDestinationPaths()
                        )
                        let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                        storageFeedbackMessage = "Removed \(result.deletedFileCount) \(cat.displayName.lowercased()) file\(result.deletedFileCount == 1 ? "" : "s") (\(freed))."
                        categoryToClear = nil
                        refreshFilesAndStorage()
                        Task { await refreshLibrary() }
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
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            } else {
                List {
                    ForEach(filtered) { item in
                        mediaRow(for: item)
                    }
                }
                .listStyle(PlainListStyle())
            }
        }
    }

    private var continueWatchingListView: some View {
        let inProgress = libraryStore.continueWatchingItems()
        return Group {
            if inProgress.isEmpty {
                emptyStateView(icon: "play.circle", title: "No In-Progress Media", message: "Videos you start watching will appear here with saved progress.")
            } else {
                List {
                    ForEach(inProgress) { item in
                        mediaRow(for: item, showResumeBadge: true)
                    }
                }
                .listStyle(PlainListStyle())
            }
        }
    }

    private var playlistsListView: some View {
        List {
            Section {
                Button {
                    showCreatePlaylistAlert = true
                } label: {
                    Label(L10n.tr("Create New Playlist"), systemImage: "plus.circle.fill")
                        .foregroundColor(.blue)
                }
            }

            if libraryStore.playlists.isEmpty {
                Text(L10n.tr("No playlists yet. Tap 'Create New Playlist' to create one."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(libraryStore.playlists) { playlist in
                    NavigationLink(destination: playlistDetailView(playlist: playlist)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name)
                                .font(.headline)
                            Text(L10n.tr("%@ item%@", String(describing: playlist.itemPaths.count), String(describing: playlist.itemPaths.count == 1 ? "" : "s")))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        let id = libraryStore.playlists[idx].id
                        libraryStore.deletePlaylist(id: id)
                    }
                }
            }
        }
        .libraryListStyle()
    }

    private var favoritesListView: some View {
        let favs = libraryStore.favoriteItems()
        return Group {
            if favs.isEmpty {
                emptyStateView(icon: "star", title: "No Favorites", message: "Star videos or audio tracks to easily find them here.")
            } else {
                List {
                    ForEach(favs) { item in
                        mediaRow(for: item)
                    }
                }
                .listStyle(PlainListStyle())
            }
        }
    }

    private var historyListView: some View {
        Group {
            if historyRecords.isEmpty {
                emptyStateView(icon: "clock.arrow.circlepath", title: "No History", message: "Your playback history will be tracked here.")
            } else {
                List {
                    Section {
                        Button(role: .destructive) {
                            showClearHistoryAlert = true
                        } label: {
                            Label(L10n.tr("Clear All History"), systemImage: "trash")
                        }
                    }

                    ForEach(historyRecords) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.title)
                                .font(.headline)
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
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let item = libraryStore.mediaItems.first(where: {
                                $0.url.absoluteString == record.mediaIdentifier || $0.url.path == record.mediaIdentifier
                            }) {
                                playMedia(item)
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            let rec = historyRecords[idx]
                            Task {
                                await historyStore.deleteRecord(mediaIdentifier: rec.mediaIdentifier)
                                await refreshHistory()
                            }
                        }
                    }
                }
                .libraryListStyle()
            }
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
                    if item.isFavorite {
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
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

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

            // Favorite Button
            Button {
                libraryStore.toggleFavorite(for: item)
            } label: {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .scaledFont(size: 15)
                    .foregroundColor(item.isFavorite ? .yellow : .secondary.opacity(0.45))
            }
            .buttonStyle(BorderlessButtonStyle())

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
                            Text(L10n.tr("Play All"))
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
                            Text(L10n.tr("Shuffle"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(items.isEmpty)
                }
            }

            Section(header: Text(L10n.tr("Tracks (%@)", String(describing: items.count)))) {
                if items.isEmpty {
                    Text(L10n.tr("No media added to this playlist yet."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(items) { item in
                        mediaRow(for: item)
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            libraryStore.removeItemFromPlaylist(playlistID: playlist.id, itemPath: items[idx].url.path)
                        }
                    }
                    .onMove { indices, newOffset in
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
        case .torrents: return "arrow.down.circle.fill"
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
                            customTitle: editTitle.trimmingCharacters(in: .whitespaces).isEmpty ? nil : editTitle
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
        let dir = currentBrowseDirectory ?? baseDirectory
        directoryEntries = DownloadsDirectoryManager.listDirectoryEntries(in: dir)
        allAppFiles = Self.collectAppFiles(in: baseDirectory)
        recycleBinSummary = RecycleBinManager.usageSummary(in: baseDirectory)
        FileThumbnailManager.shared.enforceCacheBudget(keeping: allAppFiles.map(\.url))
        thumbnailCacheSummary = FileThumbnailManager.shared.cacheUsage()
        storageReport = StorageUsageAnalyzer.analyze(
            in: baseDirectory,
            activeDestinationPaths: activeTransferDestinationPaths()
        )
    }

    private static func collectAppFiles(in baseDirectory: URL) -> [DownloadsDirectoryManager.DirectoryEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        guard let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var entries: [DownloadsDirectoryManager.DirectoryEntry] = []
        for case let fileURL as URL in enumerator {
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
                    category: cat
                )
            )
        }
        return entries.sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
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
            storageFeedbackMessage = "Saved '\(targetURL.lastPathComponent)'."
            refreshFilesAndStorage()
        } catch {
            storageFeedbackMessage = "Compression failed: \(error.localizedDescription)"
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
            storageFeedbackMessage = "Extracted \(extracted.count) file\(extracted.count == 1 ? "" : "s") to '\(destDir.lastPathComponent)/'."
            refreshFilesAndStorage()
            Task { await refreshLibrary() }
        } catch {
            storageFeedbackMessage = "Extraction failed: \(error.localizedDescription)"
        }
    }

    private func duplicateDiskEntry(_ entry: DownloadsDirectoryManager.DirectoryEntry) {
        let parent = entry.url.deletingLastPathComponent()
        let dest = FileConflictResolver.uniqueDestinationURL(desiredFilename: entry.name, directory: parent)
        do {
            try FileManager.default.copyItem(at: entry.url, to: dest)
            storageFeedbackMessage = "Duplicated as '\(dest.lastPathComponent)'."
            refreshFilesAndStorage()
            Task { await refreshLibrary() }
        } catch {
            storageFeedbackMessage = "Duplicate failed: \(error.localizedDescription)"
        }
    }

    private func pasteClipboardItems(into destinationDir: URL) {
        guard !fileClipboardURLs.isEmpty else { return }
        let fm = FileManager.default
        let stdDestPath = destinationDir.standardizedFileURL.path
        var succeeded = 0
        var lastError: String? = nil

        for src in fileClipboardURLs {
            let stdSrcPath = src.standardizedFileURL.path
            if fileClipboardOperation == .move && (stdDestPath == stdSrcPath || stdDestPath.hasPrefix(stdSrcPath + "/")) {
                lastError = "Cannot move a folder into itself."
                continue
            }
            let target = FileConflictResolver.uniqueDestinationURL(desiredFilename: src.lastPathComponent, directory: destinationDir)
            do {
                switch fileClipboardOperation {
                case .copy:
                    try fm.copyItem(at: src, to: target)
                case .move:
                    try fm.moveItem(at: src, to: target)
                }
                succeeded += 1
            } catch {
                lastError = error.localizedDescription
            }
        }

        fileClipboardURLs.removeAll()
        if succeeded > 0 {
            let verb = fileClipboardOperation == .copy ? "Copied" : "Moved"
            storageFeedbackMessage = "\(verb) \(succeeded) item\(succeeded == 1 ? "" : "s")."
        } else if let lastError {
            storageFeedbackMessage = lastError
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
            storageFeedbackMessage = "Saved '\(targetURL.lastPathComponent)'."
            isFilesSelectionMode = false
            selectedFileIDs.removeAll()
            refreshFilesAndStorage()
        } catch {
            storageFeedbackMessage = "Compression failed: \(error.localizedDescription)"
        }
    }

    private func deleteSelectedFiles() {
        let selected = selectedDiskEntries()
        guard !selected.isEmpty else { return }
        var deleted = 0
        for entry in selected {
            do {
                try RecycleBinManager.moveToRecycleBin(url: entry.url, baseDirectory: baseDirectory)
                FileThumbnailManager.shared.removeThumbnails(for: entry.url)
                deleted += 1
            } catch {
                storageFeedbackMessage = "Failed to delete '\(entry.name)': \(error.localizedDescription)"
            }
        }
        isFilesSelectionMode = false
        selectedFileIDs.removeAll()
        if deleted > 0 {
            storageFeedbackMessage = "Moved \(deleted) item\(deleted == 1 ? "" : "s") to Recycle bin."
        }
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
        return filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let ordered: Bool
            switch fileSortOption {
            case .name:
                ordered = lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .date:
                ordered = (lhs.modificationDate ?? .distantPast) < (rhs.modificationDate ?? .distantPast)
            case .size:
                ordered = lhs.sizeBytes < rhs.sizeBytes
            case .type:
                if lhs.category != rhs.category {
                    ordered = lhs.category.displayName.localizedCaseInsensitiveCompare(rhs.category.displayName) == .orderedAscending
                } else {
                    ordered = lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
            }
            return fileSortAscending ? ordered : !ordered
        }
    }

    private func navigateUpDirectory() {
        let activeDir = currentBrowseDirectory ?? baseDirectory
        guard activeDir.standardizedFileURL != baseDirectory.standardizedFileURL else { return }
        let parent = activeDir.deletingLastPathComponent()
        withAnimation(.easeInOut(duration: 0.2)) {
            currentBrowseDirectory = parent.standardizedFileURL == baseDirectory.standardizedFileURL ? nil : parent
            refreshFilesAndStorage()
        }
    }

    @ViewBuilder
    private var filesBrowserView: some View {
        let activeDir = currentBrowseDirectory ?? baseDirectory
        let isAtRoot = activeDir.standardizedFileURL == baseDirectory.standardizedFileURL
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

                // Operation Feedback Banner
                if let feedback = storageFeedbackMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.accentColor)
                        Text(feedback)
                            .font(.caption)
                            .lineLimit(2)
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

                if filteredEntries.isEmpty {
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
        .overlay(alignment: .leading) {
            if !isAtRoot {
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: 32)
                    .highPriorityGesture(
                        DragGesture(
                            minimumDistance: 12,
                            coordinateSpace: .named("filesBrowserContent")
                        )
                        .onEnded { value in
                            if value.translation.width > 60 && abs(value.translation.height) < 80 {
                                navigateUpDirectory()
                            }
                        }
                    )
            }
        }
    }

    private func breadcrumbTrail(for directory: URL) -> [URL] {
        let baseStd = baseDirectory.standardizedFileURL
        var current = directory.standardizedFileURL
        var trail: [URL] = []
        while current.path != baseStd.path && current.path.hasPrefix(baseStd.path) {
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
                        Text(entry.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if entry.isDirectory {
                                Text(L10n.tr("Folder"))
                            } else {
                                Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                Text("•")
                                Text(entry.category.displayName)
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
                        currentBrowseDirectory = entry.url
                        refreshFilesAndStorage()
                    } else if entry.url.isPlayableMedia {
                        activePlaybackTitle = entry.name
                        activePlaybackURL = entry.url
                    } else {
                        #if canImport(UIKit) && !os(watchOS)
                        shareMediaFiles(urls: [entry.url])
                        #endif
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

                if let entry = singleEntry,
                   let mediaItem = libraryStore.mediaItems.first(where: { $0.url.standardizedFileURL == entry.url.standardizedFileURL }) {
                    let isFav = mediaItem.isFavorite
                    Button {
                        libraryStore.toggleFavorite(for: mediaItem)
                        storageFeedbackMessage = isFav ? "Removed from favourites." : "Added to favourites."
                    } label: {
                        Label(
                            isFav ? L10n.tr("Remove from favourites") : L10n.tr("Add to favourites"),
                            systemImage: isFav ? "star.slash" : "star"
                        )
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

    @ViewBuilder
    private var filesRootToolbarContent: some View {
        if isFilesSelectionMode {
            Button(L10n.tr("Done")) {
                withAnimation {
                    isFilesSelectionMode = false
                    selectedFileIDs.removeAll()
                }
            }
            .font(.subheadline.weight(.semibold))

            let currentEntries = filesEntriesForTab(selectedRootTab)
            let allSelected = !currentEntries.isEmpty && Set(currentEntries.map(\.id)).isSubset(of: selectedFileIDs)
            Button(allSelected ? L10n.tr("Deselect All") : L10n.tr("Select All")) {
                withAnimation {
                    let ids = Set(currentEntries.map(\.id))
                    if allSelected {
                        selectedFileIDs.subtract(ids)
                    } else {
                        selectedFileIDs.formUnion(ids)
                    }
                }
            }

            Button(role: .destructive) {
                if !selectedFileIDs.isEmpty {
                    showBulkDeleteFilesAlert = true
                }
            } label: {
                Label(L10n.tr("Delete"), systemImage: "trash")
            }
            .disabled(selectedFileIDs.isEmpty)
        } else {
            if let dismiss = onDismiss {
                Button(L10n.tr("Done")) { dismiss() }
                    .font(.subheadline.weight(.semibold))
            }

            Menu {
                Section(L10n.tr("Sort By")) {
                    ForEach(FileSortOption.allCases, id: \.self) { option in
                        Button {
                            if fileSortOption == option {
                                fileSortAscending.toggle()
                            } else {
                                fileSortOption = option
                                fileSortAscending = true
                            }
                        } label: {
                            HStack {
                                Text(option.displayName)
                                if fileSortOption == option {
                                    Image(systemName: fileSortAscending ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }

            Menu {
                Button {
                    withAnimation {
                        isFilesSelectionMode = true
                        selectedFileIDs.removeAll()
                    }
                } label: {
                    Label(L10n.tr("Select Items"), systemImage: "checkmark.circle")
                }

                Button {
                    showCreateDiskFolderAlert = true
                } label: {
                    Label(L10n.tr("New Folder"), systemImage: "folder.badge.plus")
                }

                Button {
                    Task { await refreshLibrary() }
                } label: {
                    Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise")
                }

                Divider()

                Button {
                    if driveService.isSignedIn {
                        activeHomeSubpage = .googleDrive
                    } else {
                        showGoogleDriveConnectSheet = true
                    }
                } label: {
                    Label(L10n.tr("Google Drive"), systemImage: "externaldrive.badge.icloud")
                }

                Button {
                    refreshFilesAndStorage()
                    activeHomeSubpage = .manageStorage
                } label: {
                    Label(L10n.tr("Manage Storage"), systemImage: "chart.pie")
                }

                Button {
                    recycleBinSummary = RecycleBinManager.usageSummary(in: baseDirectory)
                    activeHomeSubpage = .recycleBin
                } label: {
                    Label(L10n.tr("Recycle Bin"), systemImage: "trash")
                }

                Divider()

                ForEach([LIDLibrarySection.all, .continueWatching, .playlists, .favorites, .history], id: \.self) { sec in
                    Button {
                        activeHomeSubpage = .mediaLibrary(sec)
                    } label: {
                        Label(sec.rawValue, systemImage: sec.icon)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }

            Button {
                showCreateDiskFolderAlert = true
            } label: {
                Image(systemName: "folder.badge.plus")
            }
        }
    }

    private var filesHomeRootView: some View {
        VStack(spacing: 0) {
            if isFilesSelectionMode {
                topFileSelectionMenuBar(hasSelection: !selectedFileIDs.isEmpty)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            filesSummaryHeader
                .padding(.top, 6)
                .padding(.bottom, 2)
                .gesture(
                    DragGesture(minimumDistance: 20, coordinateSpace: .local)
                        .onEnded { value in
                            if value.translation.width < -30, let next = selectedRootTab.nextTab {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    selectedRootTab = next
                                }
                            } else if value.translation.width > 30, let prev = selectedRootTab.previousTab {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    selectedRootTab = prev
                                }
                            }
                        }
                )

            if selectedRootTab == .all || selectedRootTab == .recent {
                CategoryFilterBar(selectedCategory: $selectedHomeCategory)
                    .padding(.bottom, 6)
            }

            #if os(iOS)
            TabView(selection: $selectedRootTab) {
                filesEntriesList(for: .all)
                    .tag(FilesRootTab.all)
                filesEntriesList(for: .recent)
                    .tag(FilesRootTab.recent)
                filesBrowserView
                    .tag(FilesRootTab.folders)
                filesStorageHubView
                    .tag(FilesRootTab.storage)
            }
            .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
            #else
            Group {
                switch selectedRootTab {
                case .all:
                    filesEntriesList(for: .all)
                case .recent:
                    filesEntriesList(for: .recent)
                case .folders:
                    filesBrowserView
                case .storage:
                    filesStorageHubView
                }
            }
            #endif
        }
    }

    private var filesSummaryHeader: some View {
        HStack(spacing: 4) {
            HeaderStat(
                label: L10n.tr("All"),
                count: allAppFiles.count,
                color: .blue,
                isSelected: selectedRootTab == .all
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedRootTab = .all
                }
            }

            HeaderStat(
                label: L10n.tr("Recent"),
                count: recentAddedCount24h > 0 ? recentAddedCount24h : min(allAppFiles.count, 20),
                color: .green,
                isSelected: selectedRootTab == .recent
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedRootTab = .recent
                }
            }

            HeaderStat(
                label: L10n.tr("Folders"),
                count: directoryEntries.count,
                color: .orange,
                isSelected: selectedRootTab == .folders
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedRootTab = .folders
                }
            }

            HeaderStat(
                label: L10n.tr("Storage"),
                count: recycleBinSummary.count,
                color: .purple,
                isSelected: selectedRootTab == .storage
            ) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    selectedRootTab = .storage
                }
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
        .padding(.horizontal, 14)
    }

    private func filesEntriesForTab(_ tab: FilesRootTab) -> [DownloadsDirectoryManager.DirectoryEntry] {
        let base: [DownloadsDirectoryManager.DirectoryEntry]
        switch tab {
        case .all:
            base = allAppFiles
        case .recent:
            base = Array(allAppFiles.sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }.prefix(30))
        case .folders:
            base = directoryEntries
        case .storage:
            base = []
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let categoryFiltered = selectedHomeCategory == nil
            ? base
            : base.filter { $0.category == selectedHomeCategory }
        let searchFiltered = q.isEmpty
            ? categoryFiltered
            : categoryFiltered.filter { $0.name.lowercased().contains(q) }

        guard tab != .recent else { return searchFiltered }

        return searchFiltered.sorted { lhs, rhs in
            let asc: Bool
            switch fileSortOption {
            case .name:
                asc = lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .date:
                asc = (lhs.modificationDate ?? .distantPast) < (rhs.modificationDate ?? .distantPast)
            case .size:
                asc = lhs.sizeBytes < rhs.sizeBytes
            case .type:
                asc = lhs.category.displayName.localizedCaseInsensitiveCompare(rhs.category.displayName) == .orderedAscending
            }
            return fileSortAscending ? asc : !asc
        }
    }

    @ViewBuilder
    private func filesEntriesList(for tab: FilesRootTab) -> some View {
        let entries = filesEntriesForTab(tab)
        if entries.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: selectedHomeCategory?.iconName ?? "folder.badge.questionmark")
                    .scaledFont(size: 46, weight: .light)
                    .foregroundColor(.secondary.opacity(0.7))
                Text(searchText.isEmpty ? L10n.tr("No Files Yet") : L10n.tr("No Matching Files"))
                    .font(.headline)
                    .foregroundColor(.primary)
                Text(
                    searchText.isEmpty
                        ? L10n.tr("Downloaded and saved files in your app folder will appear here.")
                        : L10n.tr("Try a different search term or category filter.")
                )
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                Button {
                    Task { await refreshLibrary() }
                } label: {
                    Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.blue.opacity(0.12))
                        .foregroundColor(.blue)
                        .clipShape(Capsule())
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, bottomMenuClearance > 0 ? 100 : 40)
        } else {
            List {
                ForEach(entries) { entry in
                    fileTransferStyleRow(for: entry)
                }

                Color.clear
                    .frame(height: bottomMenuClearance > 0 ? 120 : 60)
                    .listRowBackground(Color.clear)
                    #if os(iOS)
                    .listRowSeparator(.hidden)
                    #endif
            }
            .listStyle(.plain)
            .refreshable {
                await refreshLibrary()
            }
        }
    }

    @ViewBuilder
    private func fileTransferStyleRow(for entry: DownloadsDirectoryManager.DirectoryEntry) -> some View {
        let isSelected = selectedFileIDs.contains(entry.id)
        let extLabel = entry.isDirectory ? "FOLDER" : entry.url.pathExtension.uppercased()

        HStack(spacing: 12) {
            if isFilesSelectionMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? .blue : .secondary)
                    .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isSelected)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    FileThumbnailView(
                        url: entry.url,
                        isDirectory: entry.isDirectory,
                        category: entry.category,
                        size: 44,
                        cornerRadius: 11
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name)
                            .font(.headline)
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(L10n.tr(entry.category.displayName))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(entry.category.tintColor.opacity(0.14))
                                .foregroundColor(entry.category.tintColor)
                                .clipShape(Capsule())

                            if !extLabel.isEmpty {
                                Text(extLabel)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14))
                                    .foregroundColor(.secondary)
                                    .clipShape(Capsule())
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if !isFilesSelectionMode {
                        Button {
                            handleQuickOpenEntry(entry)
                        } label: {
                            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.url.isPlayableMedia ? "play.fill" : (ArchiveExtractor.canExtract(url: entry.url) ? "doc.zipper" : "eye.fill")))
                                .font(.caption.weight(.bold))
                                .foregroundColor(entry.category.tintColor)
                                .frame(width: 28, height: 28)
                                .background(entry.category.tintColor.opacity(0.14))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Button {
                                handleQuickOpenEntry(entry)
                            } label: {
                                Label(entry.url.isPlayableMedia ? L10n.tr("Play") : L10n.tr("Open"), systemImage: entry.url.isPlayableMedia ? "play.fill" : "eye")
                            }

                            if !entry.isDirectory && ArchiveExtractor.canExtract(url: entry.url) {
                                Button {
                                    extractDiskArchive(entry)
                                } label: {
                                    Label(L10n.tr("Unzip"), systemImage: "archivebox")
                                }
                            }

                            #if canImport(UIKit) && !os(watchOS)
                            Button {
                                shareMediaFiles(urls: [entry.url])
                            } label: {
                                Label(L10n.tr("Share"), systemImage: "square.and.arrow.up")
                            }
                            #endif

                            Divider()

                            Button {
                                fileClipboardURLs = [entry.url]
                                fileClipboardOperation = .copy
                            } label: {
                                Label(L10n.tr("Copy"), systemImage: "doc.on.doc")
                            }

                            Button {
                                fileClipboardURLs = [entry.url]
                                fileClipboardOperation = .move
                            } label: {
                                Label(L10n.tr("Move"), systemImage: "folder.badge.minus")
                            }

                            Button {
                                diskRenameText = entry.name
                                diskEntryToRename = entry
                            } label: {
                                Label(L10n.tr("Rename"), systemImage: "pencil")
                            }

                            Button {
                                duplicateDiskEntry(entry)
                            } label: {
                                Label(L10n.tr("Duplicate"), systemImage: "plus.square.on.square")
                            }

                            Button {
                                inspectedDiskEntry = entry
                            } label: {
                                Label(L10n.tr("Details"), systemImage: "info.circle")
                            }

                            Divider()

                            Button(role: .destructive) {
                                diskEntryToDelete = entry
                            } label: {
                                Label(L10n.tr("Move to Recycle Bin"), systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                                .foregroundColor(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack {
                    if entry.isDirectory {
                        Text(L10n.tr("Folder"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if let modDate = entry.modificationDate {
                        Text(modDate, style: .date)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .listRowBackground(isSelected ? Color.blue.opacity(0.10) : Color.clear)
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
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                diskEntryToDelete = entry
            } label: {
                Label(L10n.tr("Delete"), systemImage: "trash")
            }
        }
    }

    private var filesStorageHubView: some View {
        let report = storageReport ?? StorageUsageAnalyzer.analyze(
            in: baseDirectory,
            activeDestinationPaths: activeTransferDestinationPaths()
        )
        let appTotalBytes = report.totalDownloadsBytes + report.partialFilesBytes + recycleBinSummary.bytes

        return List {
            Section(header: Text(L10n.tr("Storage"))) {
                Button {
                    currentBrowseDirectory = baseDirectory
                    refreshFilesAndStorage()
                    selectedRootTab = .folders
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "internaldrive")
                            .scaledFont(size: 20, weight: .medium)
                            .foregroundColor(.blue)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("App Storage"))
                                .font(.body.weight(.medium))
                                .foregroundColor(.primary)
                            Text("\(ByteCountFormatter.string(fromByteCount: appTotalBytes, countStyle: .file)) used • \(report.totalDownloadsCount) files")
                                .font(.caption)
                                .foregroundColor(.blue)
                        }
                        Spacer()
                        appStorageMiniBar(report: report, totalAppBytes: appTotalBytes)
                    }
                    .padding(.vertical, 4)
                }

                Button {
                    if driveService.isSignedIn {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            activeHomeSubpage = .googleDrive
                        }
                    } else {
                        showGoogleDriveConnectSheet = true
                    }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "externaldrive.badge.icloud")
                            .scaledFont(size: 20, weight: .medium)
                            .foregroundColor(.blue)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Google Drive"))
                                .font(.body.weight(.medium))
                                .foregroundColor(.primary)
                            Text(driveService.storageSummaryText)
                                .font(.caption)
                                .foregroundColor(driveService.isSignedIn ? .blue : .secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(header: Text(L10n.tr("Utilities"))) {
                Button {
                    refreshFilesAndStorage()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        activeHomeSubpage = .manageStorage
                    }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "chart.pie")
                            .scaledFont(size: 20, weight: .medium)
                            .foregroundColor(.purple)
                            .frame(width: 28)
                        Text(L10n.tr("Manage storage"))
                            .font(.body.weight(.medium))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: appTotalBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Button {
                    recycleBinSummary = RecycleBinManager.usageSummary(in: baseDirectory)
                    withAnimation(.easeInOut(duration: 0.2)) {
                        activeHomeSubpage = .recycleBin
                    }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "trash")
                            .scaledFont(size: 20, weight: .medium)
                            .foregroundColor(.red)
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
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            Color.clear
                .frame(height: bottomMenuClearance > 0 ? 120 : 60)
                .listRowBackground(Color.clear)
                #if os(iOS)
                .listRowSeparator(.hidden)
                #endif
        }
        .listStyle(.plain)
        .refreshable {
            await refreshLibrary()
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
        case .recentFiles: return L10n.tr("Recent files")
        case .googleDrive: return L10n.tr("Google Drive")
        case .manageStorage: return L10n.tr("Manage storage")
        case .recycleBin: return L10n.tr("Recycle bin")
        case .mediaLibrary(let sec): return sec.rawValue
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
            }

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
        case .recentFiles:
            filteredEntriesListView(
                entries: allAppFiles,
                emptyTitle: "No recent files yet"
            )
        case .googleDrive:
            GoogleDriveBrowserView(
                driveService: driveService,
                destinationDirectory: baseDirectory,
                searchText: searchText
            ) { _ in
                refreshFilesAndStorage()
                Task { await refreshLibrary() }
            }
        case .manageStorage:
            storageUsageView
        case .recycleBin:
            RecycleBinView(
                baseDirectory: baseDirectory,
                searchText: searchText
            ) {
                refreshFilesAndStorage()
                Task { await refreshLibrary() }
            }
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
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.08))

                    topFileSelectionMenuBar(hasSelection: !selectedFileIDs.isEmpty)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                List {
                    ForEach(visible) { entry in
                        let isSelected = selectedFileIDs.contains(entry.id)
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
                                size: 40,
                                cornerRadius: 10
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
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
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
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
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                diskEntryToDelete = entry
                            } label: {
                                Label(L10n.tr("Delete"), systemImage: "trash")
                            }
                        }
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
            }
        }
    }

    private func handleQuickOpenEntry(_ entry: DownloadsDirectoryManager.DirectoryEntry) {
        if entry.category == .videos || entry.category == .audio {
            activePlaybackTitle = entry.name
            activePlaybackURL = entry.url
        } else {
            inspectedDiskEntry = entry
        }
    }

    private var storageUsageView: some View {
        let report = storageReport ?? StorageUsageAnalyzer.analyze(
            in: baseDirectory,
            activeDestinationPaths: activeTransferDestinationPaths()
        )
        let totalAppUsed = report.totalDownloadsBytes + report.partialFilesBytes + recycleBinSummary.bytes
        let largestFiles = Array(allAppFiles.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(10))

        return List {
            Section(
                header: Text(L10n.tr("App Storage Overview")),
                footer: Text(L10n.tr("Tracks storage strictly inside this app's folder."))
            ) {
                HStack {
                    Label(L10n.tr("Total App Storage Used"), systemImage: "internaldrive.fill")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: totalAppUsed, countStyle: .file))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundColor(.blue)
                }

                HStack {
                    Label(L10n.tr("App Files"), systemImage: "doc.on.doc.fill")
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: report.totalDownloadsBytes, countStyle: .file)) (\(report.totalDownloadsCount))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                }

                HStack {
                    Label(L10n.tr("Leftover Partial Files"), systemImage: "doc.badge.clock")
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: report.partialFilesBytes, countStyle: .file)) (\(report.partialFiles.count))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(report.partialFilesBytes > 0 ? .orange : .secondary)
                }

                HStack {
                    Label(L10n.tr("Recycle Bin"), systemImage: "trash")
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: recycleBinSummary.bytes, countStyle: .file)) (\(recycleBinSummary.count))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(recycleBinSummary.count > 0 ? .red : .secondary)
                }

                HStack {
                    Label(L10n.tr("Thumbnail Cache"), systemImage: "photo.on.rectangle.angled")
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: thumbnailCacheSummary.bytes, countStyle: .file)) (\(thumbnailCacheSummary.count))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }

            Section(
                header: Text(L10n.tr("Space by Category")),
                footer: Text(L10n.tr("Storage used by files inside your app folder in each category."))
            ) {
                ForEach(report.categoryUsages) { usage in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(usage.category.displayName, systemImage: usage.category.iconName)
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
                                .buttonStyle(.borderless)
                            }
                        }

                        if report.totalDownloadsBytes > 0 {
                            ProgressView(value: Double(usage.bytes), total: Double(report.totalDownloadsBytes))
                                .tint(usage.category.tintColor)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if !largestFiles.isEmpty {
                Section(header: Text(L10n.tr("Large Files in App"))) {
                    ForEach(largestFiles) { file in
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
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            Section(
                header: Text(L10n.tr("Cleanup")),
                footer: Text(L10n.tr("Removes orphaned .part and .tmp files without affecting active or paused transfers."))
            ) {
                Button(role: .destructive) {
                    showClearPartialAlert = true
                } label: {
                    HStack {
                        Label(L10n.tr("Clear Leftover Partial Files"), systemImage: "sparkles")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: report.partialFilesBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                    }
                }
                .disabled(report.partialFiles.isEmpty)

                Button(role: .destructive) {
                    let res = RecycleBinManager.emptyRecycleBin(in: baseDirectory)
                    storageFeedbackMessage = "Emptied Recycle bin (\(res.deletedFileCount) items, \(ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)))."
                    refreshFilesAndStorage()
                    Task { await refreshLibrary() }
                } label: {
                    HStack {
                        Label(L10n.tr("Empty Recycle Bin"), systemImage: "trash.slash")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: recycleBinSummary.bytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                    }
                }
                .disabled(recycleBinSummary.count == 0)

                Button(role: .destructive) {
                    let res = FileThumbnailManager.shared.clearAllThumbnails()
                    storageFeedbackMessage = "Cleared \(res.deletedFileCount) cached thumbnails (\(ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)))."
                    refreshFilesAndStorage()
                } label: {
                    HStack {
                        Label(L10n.tr("Clear Thumbnail Cache"), systemImage: "photo.stack")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: thumbnailCacheSummary.bytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                    }
                }
                .disabled(thumbnailCacheSummary.count == 0)

                if let msg = storageFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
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
        guard !urls.isEmpty,
              let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else { return }
        let activityVC = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        rootVC.present(activityVC, animated: true)
    }
    #endif
}

private enum FileClipboardOperation {
    case copy
    case move
}

private enum FilesRootTab: Int, CaseIterable, Hashable {
    case all
    case recent
    case folders
    case storage

    var nextTab: FilesRootTab? {
        switch self {
        case .all: return .recent
        case .recent: return .folders
        case .folders: return .storage
        case .storage: return nil
        }
    }

    var previousTab: FilesRootTab? {
        switch self {
        case .all: return nil
        case .recent: return .all
        case .folders: return .recent
        case .storage: return .folders
        }
    }
}

private enum FileSortOption: CaseIterable {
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

private enum FileCategoryFilter: CaseIterable {
    case all
    case folders
    case videos
    case audio
    case archives
    case documents
    case images

    var displayName: String {
        switch self {
        case .all: return L10n.tr("All")
        case .folders: return L10n.tr("Folders")
        case .videos: return L10n.tr("Videos")
        case .audio: return L10n.tr("Audio")
        case .archives: return L10n.tr("Archives")
        case .documents: return L10n.tr("Documents")
        case .images: return L10n.tr("Images")
        }
    }
}

private struct FileDetailsSheet: View {
    let entry: DownloadsDirectoryManager.DirectoryEntry
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            List {
                Section(header: Text(L10n.tr("General"))) {
                    detailRow(label: L10n.tr("Name"), value: entry.name)
                    detailRow(label: L10n.tr("Type"), value: entry.isDirectory ? L10n.tr("Folder") : entry.category.displayName)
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
#endif
