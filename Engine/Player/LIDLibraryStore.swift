import Foundation

#if canImport(Combine)
import Combine
#endif

/// Central store managing the unified media library, playlists, favorites, and filesystem synchronization.
@MainActor
public final class LIDLibraryStore: ObservableObject {

    public static let shared = LIDLibraryStore()

    @Published public private(set) var mediaItems: [LIDMediaItem] = []
    @Published public private(set) var playlists: [LIDPlaylist] = []
    @Published public private(set) var favorites: Set<String> = []
    @Published public private(set) var folders: [LIDFolder] = []
    @Published public private(set) var trashItems: [LIDTrashItem] = []

    private let favoritesStorageURL: URL
    private let playlistsStorageURL: URL
    private let foldersStorageURL: URL
    private let trashStorageURL: URL
    private let metadataStorageURL: URL
    private let trashDirectoryURL: URL
    private let historyStore: LIDPlaybackHistoryStore
    private var isLoaded: Bool = false
    private var itemMetadata: [String: LIDItemMetadataRecord] = [:]

    public init(
        storageDirectory: URL? = nil,
        historyStore: LIDPlaybackHistoryStore = LIDPlaybackHistoryStore()
    ) {
        self.historyStore = historyStore

        let baseDir: URL
        if let dir = storageDirectory {
            baseDir = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("SwiftDownloadEngine/Library", isDirectory: true)
        }

        tryLogged({ try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true) })
        self.favoritesStorageURL = baseDir.appendingPathComponent("library_favorites.json")
        self.playlistsStorageURL = baseDir.appendingPathComponent("library_playlists.json")
        self.foldersStorageURL = baseDir.appendingPathComponent("library_folders.json")
        self.trashStorageURL = baseDir.appendingPathComponent("library_trash.json")
        self.metadataStorageURL = baseDir.appendingPathComponent("library_metadata.json")
        self.trashDirectoryURL = baseDir.appendingPathComponent(".Trash", isDirectory: true)
        tryLogged({ try FileManager.default.createDirectory(at: self.trashDirectoryURL, withIntermediateDirectories: true) })

        loadState()
    }

    // MARK: - Library Scanning & Sync

    /// Scans the provided directory (and category subdirectories) for media files, merging with known transfers.
    public func scanLibrary(
        in baseDirectory: URL,
        knownTransfers: [UnifiedTransfer] = []
    ) async -> [LIDMediaItem] {
        loadState()

        var discoveredURLs: Set<URL> = []

        // 1. Scan filesystem directory and immediate subdirectories (Videos, Music, etc.)
        let fm = FileManager.default
        if let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                if fileURL.isPlayableMedia {
                    discoveredURLs.insert(fileURL.resolvingSymlinksInPath().standardizedFileURL)
                }
            }
        }

        // 2. Add completed transfers pointing to existent media files
        for transfer in knownTransfers {
            if transfer.state == .completed || transfer.state == .seeding {
                let dest = transfer.destinationURL.resolvingSymlinksInPath().standardizedFileURL
                if dest.isPlayableMedia && fm.fileExists(atPath: dest.path) {
                    discoveredURLs.insert(dest)
                }
            }
        }

        let historyRecords = await historyStore.historyRecords()
        var historyByCanonicalPath: [String: LIDPlaybackRecord] = [:]
        for record in historyRecords {
            guard let canonicalPath = LIDMediaIdentifier.canonicalFilePath(for: record.mediaIdentifier),
                  historyByCanonicalPath[canonicalPath] == nil else { continue }
            historyByCanonicalPath[canonicalPath] = record
        }

        // 3. Transform to LIDMediaItem with history and metadata
        var items: [LIDMediaItem] = []
        for rawURL in discoveredURLs {
            let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
            // Guard against deleted files
            guard fm.fileExists(atPath: url.path) else { continue }

            let pathID = url.path
            let absID = url.absoluteString

            var size: Int64 = 0
            var date = Date()
            if let attrs = tryLogged({ try fm.attributesOfItem(atPath: url.path) }) {
                size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                date = (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date) ?? Date()
            }

            let type: LIDMediaType = url.isVideoMedia ? .video : (url.isAudioMedia ? .audio : .all)
            let canonicalFavoritePath = canonicalPath(for: absID) ?? pathID
            let isFav = favorites.contains(canonicalFavoritePath)

            let historyRecord = historyByCanonicalPath[pathID]
            let lastPos = historyRecord.flatMap {
                !$0.isCompleted && $0.lastPositionSeconds > 3 ? $0.lastPositionSeconds : nil
            } ?? 0
            let progress = historyRecord?.progressFraction ?? 0
            let completed = historyRecord?.isCompleted ?? false

            let item = LIDMediaItem(
                url: url,
                title: itemMetadata[canonicalFavoritePath]?.customTitle
                    ?? url.deletingPathExtension().lastPathComponent,
                fileSize: size,
                mediaType: type,
                dateAdded: date,
                isFavorite: isFav,
                lastPositionSeconds: lastPos,
                progressFraction: progress,
                isCompleted: completed,
                tags: itemMetadata[canonicalFavoritePath]?.tags ?? [],
                notes: itemMetadata[canonicalFavoritePath]?.notes
            )
            items.append(item)
        }

        // Sort: newest first
        let sorted = items.sorted { $0.dateAdded > $1.dateAdded }
        self.mediaItems = sorted
        return sorted
    }

    /// Items actively in-progress (watched between 2% and 97%).
    public func continueWatchingItems() -> [LIDMediaItem] {
        mediaItems.filter { item in
            !item.isCompleted && item.progressFraction > 0.02 && item.progressFraction < 0.97
        }
    }

    /// Items marked as favorite.
    public func favoriteItems() -> [LIDMediaItem] {
        let favoritePaths = Set(favorites.compactMap(canonicalPath(for:)))
        var result = mediaItems.filter { item in
            guard let path = canonicalPath(for: item.url.absoluteString) else { return false }
            return favoritePaths.contains(path)
        }
        let knownPaths = Set(result.compactMap { canonicalPath(for: $0.url.absoluteString) })
        let fileManager = FileManager.default

        for path in favoritePaths.subtracting(knownPaths).sorted() {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.isVideoMedia || url.isAudioMedia else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  let attributes = tryLogged({ try fileManager.attributesOfItem(atPath: path) }),
                  let fileType = attributes[.type] as? FileAttributeType,
                  fileType == .typeRegular else { continue }

            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let dateAdded = (attributes[.creationDate] as? Date)
                ?? (attributes[.modificationDate] as? Date)
                ?? .distantPast
            result.append(
                LIDMediaItem(
                    url: url,
                    title: itemMetadata[path]?.customTitle,
                    fileSize: size,
                    mediaType: url.isVideoMedia ? .video : .audio,
                    dateAdded: dateAdded,
                    isFavorite: true,
                    tags: itemMetadata[path]?.tags ?? [],
                    notes: itemMetadata[path]?.notes
                )
            )
        }

        return result.sorted {
            if $0.dateAdded != $1.dateAdded { return $0.dateAdded > $1.dateAdded }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    /// Recently played items matching existing library entries, sorted by watch date.
    public func recentlyPlayedItems() async -> [LIDMediaItem] {
        let records = await historyStore.historyRecords()
        var results: [LIDMediaItem] = []
        var itemsByCanonicalPath: [String: LIDMediaItem] = [:]
        for item in mediaItems {
            guard let path = LIDMediaIdentifier.canonicalFilePath(for: item.url.absoluteString) else { continue }
            itemsByCanonicalPath[path] = item
        }
        var includedPaths = Set<String>()

        for record in records {
            guard let path = LIDMediaIdentifier.canonicalFilePath(for: record.mediaIdentifier),
                  let item = itemsByCanonicalPath[path],
                  includedPaths.insert(path).inserted else { continue }
            results.append(item)
        }
        return results
    }

    // MARK: - Favorites Management

    public func toggleFavorite(for item: LIDMediaItem) {
        toggleFavorite(for: item.url)
    }

    /// Toggles favorite status for any file URL (videos, audio, documents, archives, or other files)
    /// without moving, copying, or duplicating the underlying file on disk.
    public func toggleFavorite(for url: URL) {
        let key = canonicalPath(for: url.absoluteString)
            ?? url.resolvingSymlinksInPath().standardizedFileURL.path
        let identifiers = favoriteIdentifiers(for: url)
        if !favorites.isDisjoint(with: identifiers) {
            favorites.subtract(identifiers)
        } else {
            favorites.insert(key)
        }
        persistFavorites()
        updateItemFavoriteState(path: key, isFavorite: favorites.contains(key))
    }

    public func isFavorite(url: URL) -> Bool {
        !favorites.isDisjoint(with: favoriteIdentifiers(for: url))
    }

    public func isFavorite(mediaIdentifier: String) -> Bool {
        guard let canonical = canonicalPath(for: mediaIdentifier) else {
            return favorites.contains(mediaIdentifier)
        }
        return favorites.contains(canonical)
    }

    // MARK: - Folders & Smart Folders Management

    public func createFolder(name: String, parentID: UUID? = nil) -> LIDFolder {
        let validParentID: UUID?
        if let parentID,
           let parent = folders.first(where: { $0.id == parentID && !$0.isSmartFolder }) {
            validParentID = parent.id
        } else {
            if parentID != nil {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[LIDLibraryStore] Ignored invalid parent when creating a folder."
                )
            }
            validParentID = nil
        }
        let folder = LIDFolder(name: uniqueFolderName(name), parentID: validParentID)
        folders.append(folder)
        persistFolders()
        return folder
    }

    @discardableResult
    public func renameFolder(id: UUID, newName: String) -> Bool {
        guard let idx = folders.firstIndex(where: { $0.id == id }),
              !folders[idx].isSmartFolder else { return false }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isFolderNameAvailable(trimmed, excluding: id) else { return false }
        guard folders[idx].name != trimmed else { return true }
        var updatedFolders = folders
        updatedFolders[idx].name = trimmed
        updatedFolders[idx].updatedAt = Date()
        guard persistFolders(updatedFolders) else { return false }
        folders = updatedFolders
        return true
    }

    @discardableResult
    public func deleteFolder(id: UUID) -> Bool {
        guard let folder = folders.first(where: { $0.id == id }),
              !folder.isSmartFolder else { return false }
        let parentID = folder.parentID.flatMap { parentID in
            folders.first(where: { $0.id == parentID && !$0.isSmartFolder })?.id
        }
        var updatedFolders = folders.filter { $0.id != id }
        for index in updatedFolders.indices where updatedFolders[index].parentID == id {
            updatedFolders[index].parentID = parentID
            updatedFolders[index].updatedAt = Date()
        }
        guard persistFolders(updatedFolders) else { return false }
        folders = updatedFolders
        for index in mediaItems.indices where mediaItems[index].folderID == id {
            mediaItems[index].folderID = nil
        }
        return true
    }

    @discardableResult
    public func moveFolder(id: UUID, toParentID: UUID?) -> Bool {
        guard let idx = folders.firstIndex(where: { $0.id == id }),
              !folders[idx].isSmartFolder else { return false }
        if let toParentID {
            guard folders.contains(where: { $0.id == toParentID && !$0.isSmartFolder }) else { return false }
        }
        guard !wouldCreateFolderCycle(folderID: id, parentID: toParentID) else { return false }
        guard folders[idx].parentID != toParentID else { return true }
        var updatedFolders = folders
        updatedFolders[idx].parentID = toParentID
        updatedFolders[idx].updatedAt = Date()
        guard persistFolders(updatedFolders) else { return false }
        folders = updatedFolders
        return true
    }

    public func addItemToFolder(folderID: UUID, itemPath: String) {
        _ = moveItem(itemPath: itemPath, fromFolderID: nil, toFolderID: folderID)
    }

    public func removeItemFromFolder(folderID: UUID, itemPath: String) {
        _ = moveItem(itemPath: itemPath, fromFolderID: folderID, toFolderID: nil)
    }

    @discardableResult
    public func moveItem(itemPath: String, fromFolderID: UUID?, toFolderID: UUID?) -> Bool {
        guard !itemPath.isEmpty else { return false }
        if let fromFolderID {
            guard let source = folders.first(where: { $0.id == fromFolderID }),
                  !source.isSmartFolder,
                  source.itemPaths.contains(itemPath) else { return false }
        }
        if let toFolderID {
            guard folders.contains(where: { $0.id == toFolderID && !$0.isSmartFolder }) else { return false }
        }
        if fromFolderID == toFolderID { return true }

        var updatedFolders = folders
        for index in updatedFolders.indices where !updatedFolders[index].isSmartFolder {
            let shouldContainItem = updatedFolders[index].id == toFolderID
            let containsItem = updatedFolders[index].itemPaths.contains(itemPath)
            if shouldContainItem {
                if !containsItem {
                    updatedFolders[index].itemPaths.append(itemPath)
                    updatedFolders[index].updatedAt = Date()
                }
            } else if containsItem {
                updatedFolders[index].itemPaths.removeAll { $0 == itemPath }
                updatedFolders[index].updatedAt = Date()
            }
        }
        if updatedFolders != folders {
            guard persistFolders(updatedFolders) else { return false }
            folders = updatedFolders
        }
        for index in mediaItems.indices where mediaItems[index].url.path == itemPath {
            mediaItems[index].folderID = toFolderID
        }
        return true
    }

    private func uniqueFolderName(_ proposedName: String, excluding excludedID: UUID? = nil) -> String {
        let trimmed = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.isEmpty ? "New Folder" : trimmed
        var candidate = baseName
        var suffix = 2
        while !isFolderNameAvailable(candidate, excluding: excludedID) {
            candidate = "\(baseName) (\(suffix))"
            suffix += 1
        }
        return candidate
    }

    private func isFolderNameAvailable(_ name: String, excluding excludedID: UUID? = nil) -> Bool {
        !folders.contains {
            !$0.isSmartFolder
                && $0.id != excludedID
                && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func wouldCreateFolderCycle(folderID: UUID, parentID: UUID?) -> Bool {
        var ancestorID = parentID
        var visited = Set<UUID>()
        while let currentID = ancestorID {
            guard visited.insert(currentID).inserted,
                  let ancestor = folders.first(where: { $0.id == currentID }),
                  !ancestor.isSmartFolder else {
                return true
            }
            if currentID == folderID { return true }
            ancestorID = ancestor.parentID
        }
        return false
    }

    private func normalizeFolderHierarchy() -> Bool {
        let originalFolders = folders
        var seenIDs = Set<UUID>()
        folders = folders.filter { seenIDs.insert($0.id).inserted }

        for index in folders.indices {
            if folders[index].isSmartFolder {
                folders[index].parentID = nil
                continue
            }
            let trimmed = folders[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            folders[index].name = trimmed.isEmpty ? "New Folder" : trimmed
            if let parentID = folders[index].parentID,
               !folders.contains(where: { $0.id == parentID && !$0.isSmartFolder }) {
                folders[index].parentID = nil
            }
        }

        var usedNames = Set<String>()
        for index in folders.indices where !folders[index].isSmartFolder {
            let baseName = folders[index].name
            var candidate = baseName
            var suffix = 2
            while !usedNames.insert(candidate.lowercased()).inserted {
                candidate = "\(baseName) (\(suffix))"
                suffix += 1
            }
            folders[index].name = candidate
        }

        for index in folders.indices where !folders[index].isSmartFolder {
            var visited: Set<UUID> = [folders[index].id]
            var ancestorID = folders[index].parentID
            while let currentID = ancestorID {
                guard visited.insert(currentID).inserted else {
                    folders[index].parentID = nil
                    break
                }
                ancestorID = folders.first(where: { $0.id == currentID })?.parentID
            }
        }

        return folders != originalFolders
    }

    public func items(in folder: LIDFolder) -> [LIDMediaItem] {
        if folder.isSmartFolder, let criteria = folder.smartCriteria {
            return smartFolderItems(for: criteria)
        }
        let set = Set(folder.itemPaths)
        return mediaItems.filter { set.contains($0.url.path) || set.contains($0.url.resolvingSymlinksInPath().path) }
    }

    public func smartFolderItems(for criteria: LIDSmartFolderCriteria) -> [LIDMediaItem] {
        switch criteria {
        case .videosOver1GB:
            return mediaItems.filter { $0.mediaType == .video && $0.fileSize >= 1_000_000_000 }
        case .liveRecordings:
            return mediaItems.filter { $0.url.pathExtension.lowercased() == "ts" || $0.title.lowercased().contains("live") }
        case .recentDownloads:
            let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date.distantPast
            return mediaItems.filter { $0.dateAdded >= weekAgo }
        }
    }

    // MARK: - Playlists Management

    public func createPlaylist(name: String) -> LIDPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = LIDPlaylist(
            name: trimmed.isEmpty ? "New Playlist" : trimmed,
            itemPaths: []
        )
        playlists.append(playlist)
        persistPlaylists()
        return playlist
    }

    @discardableResult
    public func renamePlaylist(id: UUID, newName: String) -> Bool {
        guard let idx = playlists.firstIndex(where: { $0.id == id }) else { return false }
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        guard playlists[idx].name != trimmedName else { return true }
        playlists[idx].name = trimmedName
        playlists[idx].updatedAt = Date()
        persistPlaylists()
        return true
    }

    public func deletePlaylist(id: UUID) {
        playlists.removeAll { $0.id == id }
        persistPlaylists()
    }

    public func addItemToPlaylist(playlistID: UUID, item: LIDMediaItem) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let path = item.url.resolvingSymlinksInPath().standardizedFileURL.path
        if !playlists[idx].itemPaths.contains(path) {
            playlists[idx].itemPaths.append(path)
            playlists[idx].updatedAt = Date()
            persistPlaylists()
        }
    }

    public func removeItemFromPlaylist(playlistID: UUID, itemPath: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].itemPaths.removeAll { $0 == itemPath }
        playlists[idx].updatedAt = Date()
        persistPlaylists()
    }

    public func reorderPlaylist(playlistID: UUID, fromIndices: IndexSet, toOffset: Int) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var list = playlists[idx].itemPaths
        let validIndices = fromIndices.filter { list.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return }

        let destination = min(max(toOffset, 0), list.count)
        let adjustedDestination = max(0, destination - validIndices.filter { $0 < destination }.count)
        let moving = validIndices.map { list[$0] }
        for index in validIndices.reversed() {
            list.remove(at: index)
        }
        let insertIndex = min(adjustedDestination, list.count)
        list.insert(contentsOf: moving, at: insertIndex)
        playlists[idx].itemPaths = list
        playlists[idx].updatedAt = Date()
        persistPlaylists()
    }

    // MARK: - File Management Operations

    /// Renames a media file on disk and updates library, playlists, and history stores.
    @discardableResult
    public func renameMediaFile(url: URL, newFileName: String) throws -> URL {
        let oldPath = url.path
        let ext = url.pathExtension
        var sanitized = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sanitized.hasSuffix(".\(ext)") && !ext.isEmpty {
            sanitized = "\(sanitized).\(ext)"
        }

        let newURL = url.deletingLastPathComponent().appendingPathComponent(sanitized)
        guard newURL != url else { return url }

        try FileManager.default.moveItem(at: url, to: newURL)

        let newPath = newURL.path
        let newFavoritePath = canonicalPath(for: newURL.absoluteString) ?? newPath
        let oldAbs = url.absoluteString
        let oldMetadataKey = canonicalPath(for: url.absoluteString)
        let newMetadataKey = canonicalPath(for: newURL.absoluteString)

        if let oldMetadataKey,
           let newMetadataKey,
           oldMetadataKey != newMetadataKey,
           let metadata = itemMetadata.removeValue(forKey: oldMetadataKey) {
            itemMetadata[newMetadataKey] = metadata
            persistMetadata()
        }

        // 1. Update Favorites
        let oldFavoriteIdentifiers = favoriteIdentifiers(for: url)
        if !favorites.isDisjoint(with: oldFavoriteIdentifiers) {
            favorites.subtract(oldFavoriteIdentifiers)
            favorites.insert(newFavoritePath)
            persistFavorites()
        }

        // 2. Update Playlists
        for i in 0..<playlists.count {
            if let pIdx = playlists[i].itemPaths.firstIndex(of: oldPath) {
                playlists[i].itemPaths[pIdx] = newPath
                playlists[i].updatedAt = Date()
            }
        }
        persistPlaylists()

        // 3. Update History
        Task {
            await historyStore.deleteRecord(mediaIdentifier: oldAbs)
            await historyStore.deleteRecord(mediaIdentifier: oldPath)
        }

        // 4. Update in-memory items
        if let idx = mediaItems.firstIndex(where: {
            canonicalPath(for: $0.url.absoluteString) == canonicalPath(for: url.absoluteString)
        }) {
            let previousItem = mediaItems[idx]
            let metadata = newMetadataKey.flatMap { itemMetadata[$0] }
            mediaItems[idx] = LIDMediaItem(
                url: newURL,
                title: metadata?.customTitle ?? newURL.deletingPathExtension().lastPathComponent,
                fileSize: previousItem.fileSize,
                mediaType: previousItem.mediaType,
                dateAdded: previousItem.dateAdded,
                durationSeconds: previousItem.durationSeconds,
                resolution: previousItem.resolution,
                videoCodec: previousItem.videoCodec,
                audioCodec: previousItem.audioCodec,
                isFavorite: favorites.contains(newFavoritePath),
                lastPositionSeconds: previousItem.lastPositionSeconds,
                progressFraction: previousItem.progressFraction,
                isCompleted: previousItem.isCompleted,
                tags: metadata?.tags ?? previousItem.tags,
                notes: metadata?.notes ?? previousItem.notes,
                folderID: previousItem.folderID
            )
        }

        return newURL
    }

    /// Deletes a media file from disk or moves it safely to the trash, pruning from library, playlists, favorites, and history.
    public func deleteMediaFile(url: URL, moveToTrash: Bool = true) throws {
        let path = url.path
        let abs = url.absoluteString
        let fm = FileManager.default
        let identifiers = favoriteIdentifiers(for: url)

        if fm.fileExists(atPath: path) {
            if moveToTrash {
                tryLogged({ try fm.createDirectory(at: trashDirectoryURL, withIntermediateDirectories: true) })
                let trashDest = FileConflictResolver.uniqueDestinationURL(desiredFilename: url.lastPathComponent, directory: trashDirectoryURL)
                let size = (tryLogged({ try fm.attributesOfItem(atPath: path)[.size] }) as? NSNumber)?.int64Value ?? 0
                let playlistIDs = playlists
                    .filter { playlist in
                        playlist.itemPaths.contains { identifiers.contains($0) }
                    }
                    .map(\.id)
                let folderIDs = folders
                    .filter { folder in
                        !folder.isSmartFolder && folder.itemPaths.contains { identifiers.contains($0) }
                    }
                    .map(\.id)
                try fm.moveItem(at: url, to: trashDest)
                let trashRecord = LIDTrashItem(
                    originalURL: url,
                    trashURL: trashDest,
                    dateDeleted: Date(),
                    fileSize: size,
                    wasFavorite: !favorites.isDisjoint(with: identifiers),
                    playlistIDs: playlistIDs,
                    folderIDs: folderIDs
                )
                trashItems.append(trashRecord)
                persistTrash()
            } else {
                try fm.removeItem(at: url)
            }
        }
        if !moveToTrash,
           let metadataKey = canonicalPath(for: url.absoluteString),
           itemMetadata.removeValue(forKey: metadataKey) != nil {
            persistMetadata()
        }

        // Prune Favorites
        favorites.subtract(identifiers)
        persistFavorites()

        // Prune Playlists
        for i in 0..<playlists.count {
            playlists[i].itemPaths.removeAll { identifiers.contains($0) }
        }
        persistPlaylists()

        // Prune Folders
        for i in 0..<folders.count {
            folders[i].itemPaths.removeAll { identifiers.contains($0) }
        }
        persistFolders()

        // Prune History
        Task {
            await historyStore.deleteRecord(mediaIdentifier: abs)
            await historyStore.deleteRecord(mediaIdentifier: path)
        }

        // Prune in-memory items
        mediaItems.removeAll { $0.url.path == path || $0.url.absoluteString == abs }
    }

    /// Restores a deleted item from trash back to its original location (or safe sibling if occupied).
    public func restoreFromTrash(item: LIDTrashItem) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: item.trashURL.path) else {
            trashItems.removeAll { $0.id == item.id }
            persistTrash()
            if !fm.fileExists(atPath: item.originalURL.path),
               let metadataKey = canonicalPath(for: item.originalURL.absoluteString),
               itemMetadata.removeValue(forKey: metadataKey) != nil {
                persistMetadata()
            }
            return
        }

        let originalDir = item.originalURL.deletingLastPathComponent()
        tryLogged({ try fm.createDirectory(at: originalDir, withIntermediateDirectories: true) })
        let restoreURL = FileConflictResolver.uniqueDestinationURL(desiredFilename: item.originalURL.lastPathComponent, directory: originalDir)
        try fm.moveItem(at: item.trashURL, to: restoreURL)
        let restoredPath = canonicalPath(for: restoreURL.absoluteString) ?? restoreURL.path
        let originalMetadataKey = canonicalPath(for: item.originalURL.absoluteString)
        if let originalMetadataKey,
           originalMetadataKey != restoredPath,
           let metadata = itemMetadata.removeValue(forKey: originalMetadataKey) {
            itemMetadata[restoredPath] = metadata
            persistMetadata()
        }

        if item.wasFavorite, favorites.insert(restoredPath).inserted {
            persistFavorites()
        }

        var playlistsChanged = false
        for playlistID in item.playlistIDs {
            guard let index = playlists.firstIndex(where: { $0.id == playlistID }),
                  !playlists[index].itemPaths.contains(restoredPath) else { continue }
            playlists[index].itemPaths.append(restoredPath)
            playlists[index].updatedAt = Date()
            playlistsChanged = true
        }
        if playlistsChanged {
            persistPlaylists()
        }

        var foldersChanged = false
        for folderID in item.folderIDs {
            guard let index = folders.firstIndex(where: { $0.id == folderID }),
                  !folders[index].isSmartFolder,
                  !folders[index].itemPaths.contains(restoredPath) else { continue }
            folders[index].itemPaths.append(restoredPath)
            folders[index].updatedAt = Date()
            foldersChanged = true
        }
        if foldersChanged {
            persistFolders()
        }

        if restoreURL.isVideoMedia || restoreURL.isAudioMedia,
           let attributes = tryLogged({ try fm.attributesOfItem(atPath: restoreURL.path) }),
           let fileType = attributes[.type] as? FileAttributeType,
           fileType == .typeRegular {
            let metadata = itemMetadata[restoredPath]
            let folderID = item.folderIDs.first { folderID in
                folders.contains(where: { $0.id == folderID && !$0.isSmartFolder })
            }
            let mediaItem = LIDMediaItem(
                url: restoreURL,
                title: metadata?.customTitle,
                fileSize: (attributes[.size] as? NSNumber)?.int64Value ?? item.fileSize,
                mediaType: restoreURL.isVideoMedia ? .video : .audio,
                dateAdded: (attributes[.creationDate] as? Date)
                    ?? (attributes[.modificationDate] as? Date)
                    ?? Date(),
                isFavorite: favorites.contains(restoredPath),
                tags: metadata?.tags ?? [],
                notes: metadata?.notes,
                folderID: folderID
            )
            mediaItems.removeAll {
                canonicalPath(for: $0.url.absoluteString) == restoredPath
            }
            mediaItems.append(mediaItem)
            mediaItems.sort { $0.dateAdded > $1.dateAdded }
        }

        trashItems.removeAll { $0.id == item.id }
        persistTrash()
    }

    /// Empties all items permanently from the application trash.
    public func emptyTrash() throws {
        let fm = FileManager.default
        var metadataChanged = false
        var remainingItems: [LIDTrashItem] = []
        for item in trashItems {
            do {
                try fm.removeItem(at: item.trashURL)
                if let metadataKey = canonicalPath(for: item.originalURL.absoluteString),
                   itemMetadata.removeValue(forKey: metadataKey) != nil {
                    metadataChanged = true
                }
            } catch {
                remainingItems.append(item)
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[LIDLibraryStore] Failed to remove trashed item \(item.trashURL.path): \(error.localizedDescription)"
                )
            }
        }
        trashItems = remainingItems
        if metadataChanged {
            persistMetadata()
        }
        persistTrash()
        try fm.createDirectory(at: trashDirectoryURL, withIntermediateDirectories: true)
        if !remainingItems.isEmpty {
            throw LIDTrashOperationError.failedToDelete(count: remainingItems.count)
        }
    }

    // MARK: - Metadata Enrichment & Editing

    /// Updates custom metadata (title, tags, notes) for a media item.
    public func updateItemMetadata(
        url: URL,
        tags: [String]? = nil,
        notes: String? = nil,
        customTitle: String? = nil,
        clearNotes: Bool = false,
        clearCustomTitle: Bool = false
    ) {
        guard let metadataKey = canonicalPath(for: url.absoluteString),
              let idx = mediaItems.firstIndex(where: {
                  canonicalPath(for: $0.url.absoluteString) == metadataKey
              }) else { return }

        var metadata = itemMetadata[metadataKey]
            ?? LIDItemMetadataRecord(createdAt: Date())
        if let tags {
            metadata.tags = tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if clearNotes {
            metadata.notes = nil
        } else if let notes {
            metadata.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notes
        }
        if clearCustomTitle {
            metadata.customTitle = nil
        } else if let customTitle {
            let trimmedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            metadata.customTitle = trimmedTitle.isEmpty ? nil : trimmedTitle
        }
        metadata.modifiedAt = Date()

        if metadata.isEmpty {
            itemMetadata.removeValue(forKey: metadataKey)
        } else {
            itemMetadata[metadataKey] = metadata
        }
        persistMetadata()

        let currentMetadata = itemMetadata[metadataKey]
        mediaItems[idx].title = currentMetadata?.customTitle
            ?? mediaItems[idx].url.deletingPathExtension().lastPathComponent
        mediaItems[idx].tags = currentMetadata?.tags ?? []
        mediaItems[idx].notes = currentMetadata?.notes
    }

    /// Moves metadata records for a file or directory tree to their new filesystem paths.
    public func moveMetadata(from sourceURL: URL, to destinationURL: URL) {
        guard let sourcePath = canonicalPath(for: sourceURL.absoluteString),
              let destinationPath = canonicalPath(for: destinationURL.absoluteString),
              sourcePath != destinationPath else { return }
        let movingRecords = itemMetadata.filter {
            $0.key == sourcePath || $0.key.hasPrefix(sourcePath + "/")
        }
        guard !movingRecords.isEmpty else { return }

        for key in movingRecords.keys {
            itemMetadata.removeValue(forKey: key)
        }
        for (key, value) in movingRecords {
            let suffix = String(key.dropFirst(sourcePath.count))
            itemMetadata[destinationPath + suffix] = value
        }
        persistMetadata()
    }

    /// Removes metadata records for a file or directory tree after permanent deletion.
    public func removeMetadata(for url: URL) {
        guard let path = canonicalPath(for: url.absoluteString) else { return }
        let keys = itemMetadata.keys.filter {
            $0 == path || $0.hasPrefix(path + "/")
        }
        guard !keys.isEmpty else { return }
        for key in keys {
            itemMetadata.removeValue(forKey: key)
        }
        persistMetadata()
    }

    // MARK: - Storage Breakdown & Diagnostics

    /// Computes the precise storage breakdown (video, audio, torrent, scratch, other) across the directory.
    public func calculateStorageBreakdown(in baseDirectory: URL) async -> StorageBreakdown {
        var videoBytes: Int64 = 0
        var audioBytes: Int64 = 0
        var torrentBytes: Int64 = 0
        var scratchBytes: Int64 = 0
        var otherBytes: Int64 = 0

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: []
        ) else {
            return StorageBreakdown()
        }

        for case let fileURL as URL in enumerator {
            guard let attrs = tryLogged({ try fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) }),
                  !(attrs.isDirectory ?? false),
                  let size = attrs.fileSize.map(Int64.init) else { continue }

            let ext = fileURL.pathExtension.lowercased()
            let path = fileURL.path.lowercased()

            if path.contains(".trash") || path.contains(".tmp") || ext == "part" || ext == "tmp" {
                scratchBytes += size
            } else if ext == "torrent" || path.contains("torrent") {
                torrentBytes += size
            } else if fileURL.isVideoMedia || ["mp4", "m4v", "mov", "mkv", "avi", "webm", "ts"].contains(ext) {
                videoBytes += size
            } else if fileURL.isAudioMedia || ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus"].contains(ext) {
                audioBytes += size
            } else {
                otherBytes += size
            }
        }

        return StorageBreakdown(
            videoBytes: videoBytes,
            audioBytes: audioBytes,
            torrentBytes: torrentBytes,
            scratchBytes: scratchBytes,
            otherBytes: otherBytes
        )
    }

    // MARK: - Orphan File Detection & Cleanup

    /// Identifies files present in the base directory that do not belong to active/known transfers, media library, or trash.
    public func detectOrphanFiles(
        in baseDirectory: URL,
        knownTransfers: [UnifiedTransfer] = []
    ) async -> [URL] {
        var knownPaths: Set<String> = []
        for transfer in knownTransfers {
            knownPaths.insert(transfer.destinationURL.resolvingSymlinksInPath().path)
        }
        for item in mediaItems {
            knownPaths.insert(item.url.resolvingSymlinksInPath().path)
        }
        for trash in trashItems {
            knownPaths.insert(trash.trashURL.resolvingSymlinksInPath().path)
        }

        var orphans: [URL] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        for case let fileURL as URL in enumerator {
            guard let isRegular = (tryLogged({ try fileURL.resourceValues(forKeys: [.isRegularFileKey]) }))?.isRegularFile, isRegular else {
                continue
            }
            let canonical = fileURL.resolvingSymlinksInPath().path
            if !knownPaths.contains(canonical) && !canonical.contains(".Trash") {
                orphans.append(fileURL)
            }
        }

        return orphans
    }

    /// Deletes the specified orphan files and returns total bytes recovered.
    public func cleanupOrphanFiles(urls: [URL]) throws -> Int64 {
        let fm = FileManager.default
        var totalFreed: Int64 = 0
        for url in urls {
            if let attrs = tryLogged({ try fm.attributesOfItem(atPath: url.path) }),
               let size = (attrs[.size] as? NSNumber)?.int64Value {
                totalFreed += size
            }
            do {
                try fm.removeItem(at: url)
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[LIDLibraryStore] Failed to remove orphan file \(url.path): \(error.localizedDescription)"
                )
            }
        }
        return totalFreed
    }

    // MARK: - Bulk Operations

    /// Bulk moves multiple media items to a destination folder.
    public func bulkMoveToFolder(itemPaths: [String], toFolderID: UUID) {
        for path in itemPaths {
            addItemToFolder(folderID: toFolderID, itemPath: path)
        }
    }

    /// Bulk assigns a tag to multiple media items.
    public func bulkAddTag(itemPaths: [String], tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var metadataChanged = false
        for path in itemPaths {
            guard let targetPath = canonicalPath(for: path) else { continue }
            guard let index = mediaItems.firstIndex(where: {
                canonicalPath(for: $0.url.absoluteString) == targetPath
            }) else { continue }
            var metadata = itemMetadata[targetPath] ?? LIDItemMetadataRecord(
                tags: mediaItems[index].tags,
                createdAt: Date()
            )
            var tags = metadata.tags
            guard !tags.contains(trimmed) else { continue }
            tags.append(trimmed)
            metadata.tags = tags
            metadata.modifiedAt = Date()
            itemMetadata[targetPath] = metadata
            mediaItems[index].tags = tags
            metadataChanged = true
        }
        if metadataChanged {
            persistMetadata()
        }
    }

    /// Bulk deletes multiple media items.
    public func bulkDelete(itemPaths: [String], moveToTrash: Bool = true) throws {
        for path in itemPaths {
            try deleteMediaFile(url: URL(fileURLWithPath: path), moveToTrash: moveToTrash)
        }
    }

    // MARK: - Persistence Internals

    private struct LIDItemMetadataRecord: Codable, Equatable {
        var customTitle: String?
        var tags: [String]
        var notes: String?
        var createdAt: Date?
        var modifiedAt: Date?

        init(
            customTitle: String? = nil,
            tags: [String] = [],
            notes: String? = nil,
            createdAt: Date? = nil,
            modifiedAt: Date? = nil
        ) {
            self.customTitle = customTitle
            self.tags = tags
            self.notes = notes
            self.createdAt = createdAt
            self.modifiedAt = modifiedAt
        }

        var isEmpty: Bool {
            customTitle == nil && tags.isEmpty && notes == nil
        }
    }

    private struct LIDMetadataPayload: Codable, SchemaVersioned {
        static let currentSchemaVersion = 1
        var schemaVersion: Int
        var items: [String: LIDItemMetadataRecord]

        init(
            schemaVersion: Int = Self.currentSchemaVersion,
            items: [String: LIDItemMetadataRecord]
        ) {
            self.schemaVersion = schemaVersion
            self.items = items
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, items
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            items = try container.decode([String: LIDItemMetadataRecord].self, forKey: .items)
        }
    }

    public struct LIDFavoritesPayload: Codable, SchemaVersioned {
        public static let currentSchemaVersion: Int = 1
        public var schemaVersion: Int
        public var favorites: [String]

        public init(schemaVersion: Int = Self.currentSchemaVersion, favorites: [String]) {
            self.schemaVersion = schemaVersion
            self.favorites = favorites
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, favorites
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            self.favorites = try container.decode([String].self, forKey: .favorites)
        }
    }

    public struct LIDPlaylistsPayload: Codable, SchemaVersioned {
        public static let currentSchemaVersion: Int = 1
        public var schemaVersion: Int
        public var playlists: [LIDPlaylist]

        public init(schemaVersion: Int = Self.currentSchemaVersion, playlists: [LIDPlaylist]) {
            self.schemaVersion = schemaVersion
            self.playlists = playlists
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, playlists
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            self.playlists = try container.decode([LIDPlaylist].self, forKey: .playlists)
        }
    }

    public struct LIDFoldersPayload: Codable, SchemaVersioned {
        public static let currentSchemaVersion: Int = 1
        public var schemaVersion: Int
        public var folders: [LIDFolder]

        public init(schemaVersion: Int = Self.currentSchemaVersion, folders: [LIDFolder]) {
            self.schemaVersion = schemaVersion
            self.folders = folders
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, folders
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            self.folders = try container.decode([LIDFolder].self, forKey: .folders)
        }
    }

    public struct LIDTrashPayload: Codable, SchemaVersioned {
        public static let currentSchemaVersion: Int = 1
        public var schemaVersion: Int
        public var items: [LIDTrashItem]

        public init(schemaVersion: Int = Self.currentSchemaVersion, items: [LIDTrashItem]) {
            self.schemaVersion = schemaVersion
            self.items = items
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, items
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            self.items = try container.decode([LIDTrashItem].self, forKey: .items)
        }
    }

    private func loadState() {
        guard !isLoaded else { return }
        isLoaded = true

        if FileManager.default.fileExists(atPath: metadataStorageURL.path) {
            do {
                if let payload = try DurableStorage.load(from: metadataStorageURL) as LIDMetadataPayload? {
                    itemMetadata = payload.items
                }
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[LIDLibraryStore] Corrupt metadata file at \(metadataStorageURL.path) was quarantined: \(error)"
                )
            }
        }

        // Load Favorites
        if FileManager.default.fileExists(atPath: favoritesStorageURL.path) {
            do {
                if let payload = try DurableStorage.load(
                    from: favoritesStorageURL,
                    legacyFallback: { data in
                        let list = try JSONDecoder().decode([String].self, from: data)
                        return LIDFavoritesPayload(schemaVersion: 0, favorites: list)
                    }
                ) as LIDFavoritesPayload? {
                    self.favorites = Set(payload.favorites)
                }
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LIDLibraryStore] Corrupt favorites file at \(favoritesStorageURL.path) was quarantined: \(error)")
            }
        }
        let canonicalFavorites = Set(favorites.compactMap(canonicalPath(for:)))
        if canonicalFavorites != favorites {
            favorites = canonicalFavorites
            persistFavorites()
        }

        // Load Playlists
        if FileManager.default.fileExists(atPath: playlistsStorageURL.path) {
            do {
                if let payload = try DurableStorage.load(
                    from: playlistsStorageURL,
                    legacyFallback: { data in
                        let list = try JSONDecoder().decode([LIDPlaylist].self, from: data)
                        return LIDPlaylistsPayload(schemaVersion: 0, playlists: list)
                    }
                ) as LIDPlaylistsPayload? {
                    self.playlists = payload.playlists
                }
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LIDLibraryStore] Corrupt playlists file at \(playlistsStorageURL.path) was quarantined: \(error)")
            }
        }

        // Load Folders
        if FileManager.default.fileExists(atPath: foldersStorageURL.path) {
            do {
                if let payload = try DurableStorage.load(
                    from: foldersStorageURL,
                    legacyFallback: { data in
                        let list = try JSONDecoder().decode([LIDFolder].self, from: data)
                        return LIDFoldersPayload(schemaVersion: 0, folders: list)
                    }
                ) as LIDFoldersPayload? {
                    self.folders = payload.folders
                }
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LIDLibraryStore] Corrupt folders file at \(foldersStorageURL.path) was quarantined: \(error)")
            }
        }

        var foldersNeedPersistence = normalizeFolderHierarchy()

        // Initialize default Smart Folders if not present
        if !self.folders.contains(where: { $0.isSmartFolder }) {
            let smartFolders: [LIDFolder] = [
                LIDFolder(name: "Videos > 1GB", isSmartFolder: true, smartCriteria: .videosOver1GB),
                LIDFolder(name: "Live Recordings", isSmartFolder: true, smartCriteria: .liveRecordings),
                LIDFolder(name: "Recent Downloads", isSmartFolder: true, smartCriteria: .recentDownloads)
            ]
            self.folders.append(contentsOf: smartFolders)
            foldersNeedPersistence = true
        }
        if foldersNeedPersistence {
            persistFolders()
        }

        // Load Trash
        if FileManager.default.fileExists(atPath: trashStorageURL.path) {
            do {
                if let payload = try DurableStorage.load(
                    from: trashStorageURL,
                    legacyFallback: { data in
                        let list = try JSONDecoder().decode([LIDTrashItem].self, from: data)
                        return LIDTrashPayload(schemaVersion: 0, items: list)
                    }
                ) as LIDTrashPayload? {
                    self.trashItems = payload.items
                }
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LIDLibraryStore] Corrupt trash file at \(trashStorageURL.path) was quarantined: \(error)")
            }
        }
    }

    private func persistFavorites() {
        let payload = LIDFavoritesPayload(favorites: Array(favorites))
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableStorage.writeAtomically(data, to: favoritesStorageURL)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to persist favorites: \(error)")
        }
    }

    private func persistMetadata() {
        let payload = LIDMetadataPayload(items: itemMetadata)
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableStorage.writeAtomically(data, to: metadataStorageURL)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to persist media metadata: \(error)")
        }
    }

    private func persistPlaylists() {
        let payload = LIDPlaylistsPayload(playlists: playlists)
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableStorage.writeAtomically(data, to: playlistsStorageURL)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to persist playlists: \(error)")
        }
    }

    @discardableResult
    private func persistFolders(_ foldersToPersist: [LIDFolder]? = nil) -> Bool {
        let payload = LIDFoldersPayload(folders: foldersToPersist ?? folders)
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableStorage.writeAtomically(data, to: foldersStorageURL)
            return true
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to persist folders: \(error)")
            return false
        }
    }

    private func persistTrash() {
        let payload = LIDTrashPayload(items: trashItems)
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableStorage.writeAtomically(data, to: trashStorageURL)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to persist trash: \(error)")
        }
    }

    private func updateItemFavoriteState(path: String, isFavorite: Bool) {
        if let idx = mediaItems.firstIndex(where: {
            canonicalPath(for: $0.url.absoluteString) == path
        }) {
            mediaItems[idx].isFavorite = isFavorite
        }
    }

    private func canonicalPath(for identifier: String) -> String? {
        LIDMediaIdentifier.canonicalFilePath(for: identifier)
    }

    private func favoriteIdentifiers(for url: URL) -> Set<String> {
        let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return Set([
            url.path,
            url.standardizedFileURL.path,
            url.absoluteString,
            url.standardizedFileURL.absoluteString,
            resolvedPath
        ])
    }
}
