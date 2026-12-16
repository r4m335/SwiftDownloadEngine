import Foundation
import Combine

@MainActor
public final class BrowserReadingListManager: ObservableObject {
    @Published public private(set) var items: [ReadingListItem] = []
    @Published public private(set) var collections: [ReadingListCollection] = []
    @Published public var preferences: ReadingListPreferences
    @Published public var duplicatePromptItem: ReadingListItem?
    @Published public var continueReadingBanner: ReadingListItem?
    @Published public var completionSuggestionItem: ReadingListItem?
    @Published public var confirmationToast: String?

    private let store: BrowserReadingListStore
    public let offlineStore: BrowserReadingListOfflineStore

    public init(
        store: BrowserReadingListStore = BrowserReadingListStore(),
        offlineStore: BrowserReadingListOfflineStore = BrowserReadingListOfflineStore()
    ) {
        self.store = store
        self.offlineStore = offlineStore
        let loaded = store.load()
        self.items = loaded.items
        self.collections = loaded.collections
        self.preferences = loaded.preferences
    }

    private func persist() {
        store.save(items: items, collections: collections, preferences: preferences)
    }

    // MARK: - Duplicate Detection & Add / Remove

    public static func normalizedURLKey(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path == "/" {
            components.path = ""
        }
        return components.string ?? url.absoluteString.lowercased()
    }

    public func existingItem(for url: URL) -> ReadingListItem? {
        let targetKey = Self.normalizedURLKey(url)
        return items.first { Self.normalizedURLKey($0.url) == targetKey }
    }

    @discardableResult
    public func addArticle(
        url: URL,
        title: String,
        description: String? = nil,
        faviconURL: URL? = nil,
        thumbnailURL: URL? = nil,
        readingPosition: Double = 0,
        readingProgress: Double = 0,
        estimatedReadingTime: Int? = nil,
        collectionIDs: [UUID] = [],
        isIncognito: Bool = false
    ) -> ReadingListItem? {
        guard !isIncognito else { return nil }
        guard let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") else {
            return nil
        }

        if let existing = existingItem(for: url) {
            duplicatePromptItem = existing
            return existing
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = cleanTitle.isEmpty ? (url.host ?? url.absoluteString) : cleanTitle
        let defaultCollectionIDs: [UUID]
        if collectionIDs.isEmpty, let general = collections.first(where: { $0.isDefault }) ?? collections.first {
            defaultCollectionIDs = [general.id]
        } else {
            defaultCollectionIDs = collectionIDs
        }

        let newItem = ReadingListItem(
            url: url,
            title: resolvedTitle,
            domain: url.host?.lowercased() ?? "unknown",
            faviconURL: faviconURL,
            thumbnailURL: thumbnailURL,
            description: description,
            dateAdded: Date(),
            readingProgress: readingProgress,
            readingPosition: readingPosition,
            status: readingProgress > 0 ? .reading : .unread,
            estimatedReadingTime: estimatedReadingTime,
            collectionIDs: defaultCollectionIDs
        )
        items.insert(newItem, at: 0)
        persist()
        confirmationToast = "Added to Reading List"
        return newItem
    }

    public func updateExistingArticle(
        id: UUID,
        title: String? = nil,
        description: String? = nil,
        thumbnailURL: URL? = nil
    ) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items[idx].title = title
        }
        if let description {
            items[idx].description = description
        }
        if let thumbnailURL {
            items[idx].thumbnailURL = thumbnailURL
        }
        persist()
        duplicatePromptItem = nil
        confirmationToast = "Updated Reading List item"
    }

    public func removeArticle(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        if let contentID = removed.offlineContentID {
            offlineStore.deleteOfflineContent(contentID: contentID)
        }
        persist()
    }

    // MARK: - Status & Reading Progress

    public func markAsRead(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .completed
        items[idx].readingProgress = 1.0
        if completionSuggestionItem?.id == id {
            completionSuggestionItem = nil
        }
        persist()
    }

    public func markAsUnread(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .unread
        items[idx].readingProgress = 0.0
        items[idx].readingPosition = 0.0
        persist()
    }

    public func markOpened(url: URL) {
        guard let existing = existingItem(for: url),
              let idx = items.firstIndex(where: { $0.id == existing.id }) else {
            return
        }
        items[idx].lastOpened = Date()
        if items[idx].status == .unread {
            items[idx].status = .reading
        }
        if items[idx].readingProgress > 0.02 && items[idx].status != .completed {
            continueReadingBanner = items[idx]
        }
        persist()
    }

    /// Updates scroll position and completion percentage without automatically forcing `.completed`.
    public func updateProgress(
        for url: URL,
        scrollY: Double,
        contentHeight: Double
    ) {
        guard contentHeight > 0,
              let existing = existingItem(for: url),
              let idx = items.firstIndex(where: { $0.id == existing.id }) else {
            return
        }
        let clampedProgress = min(1.0, max(0.0, scrollY / contentHeight))
        items[idx].readingPosition = max(0.0, scrollY)
        items[idx].readingProgress = max(items[idx].readingProgress, clampedProgress)
        items[idx].lastOpened = Date()
        if items[idx].status == .unread && clampedProgress > 0.01 {
            items[idx].status = .reading
        }
        if preferences.suggestCompletionNearEnd,
           items[idx].status != .completed,
           items[idx].readingProgress >= preferences.completionSuggestionThreshold {
            completionSuggestionItem = items[idx]
        }
        persist()
    }

    // MARK: - Offline Reading

    public func saveOfflineArticle(
        id: UUID,
        article: BrowserReaderArticle,
        downloadImages: Bool = true
    ) async -> Bool {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        let contentID = items[idx].offlineContentID ?? UUID()
        items[idx].offlineStatus = .downloading
        items[idx].offlineContentID = contentID
        persist()

        do {
            let offline = try await offlineStore.saveOfflineArticle(
                from: article,
                contentID: contentID,
                downloadImages: downloadImages
            )
            guard let currentIdx = items.firstIndex(where: { $0.id == id }) else { return false }
            items[currentIdx].offlineStatus = .available
            items[currentIdx].offlineContentID = offline.contentID
            items[currentIdx].estimatedReadingTime = offline.estimatedReadingMinutes
            persist()
            return true
        } catch {
            if let currentIdx = items.firstIndex(where: { $0.id == id }) {
                items[currentIdx].offlineStatus = .failed
                persist()
            }
            return false
        }
    }

    public func loadOfflineReaderArticle(for item: ReadingListItem) -> BrowserReaderArticle? {
        guard let contentID = item.offlineContentID,
              let offline = offlineStore.loadOfflineContent(contentID: contentID) else {
            return nil
        }
        return BrowserReaderArticle(
            title: offline.title,
            byline: offline.author,
            siteName: offline.siteName,
            publishDate: nil,
            readingTimeMinutes: offline.estimatedReadingMinutes,
            contentHTML: offline.sanitizedHTML,
            plainText: offline.plainText,
            sourceURL: offline.sourceURL
        )
    }

    public func removeOfflineCopy(for id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let contentID = items[idx].offlineContentID {
            offlineStore.deleteOfflineContent(contentID: contentID)
        }
        items[idx].offlineStatus = .notSaved
        items[idx].offlineContentID = nil
        persist()
    }

    public func clearAllOfflineCopies() {
        offlineStore.clearAllOfflineContent()
        for idx in items.indices {
            items[idx].offlineStatus = .notSaved
            items[idx].offlineContentID = nil
        }
        persist()
    }

    public func offlineStorageBytes() -> Int64 {
        offlineStore.totalOfflineStorageBytes()
    }

    // MARK: - Collections

    @discardableResult
    public func createCollection(name: String) -> ReadingListCollection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let collection = ReadingListCollection(name: trimmed, isDefault: false)
        collections.append(collection)
        persist()
        return collection
    }

    public func renameCollection(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[idx].name = trimmed
        persist()
    }

    public func deleteCollection(id: UUID, deleteArticles: Bool = false) {
        collections.removeAll { $0.id == id }
        if deleteArticles {
            let toRemove = items.filter { $0.collectionIDs == [id] }
            for item in toRemove {
                if let cid = item.offlineContentID {
                    offlineStore.deleteOfflineContent(contentID: cid)
                }
            }
            items.removeAll { $0.collectionIDs == [id] }
        }
        for idx in items.indices {
            items[idx].collectionIDs.removeAll { $0 == id }
        }
        persist()
    }

    public func assign(articleID: UUID, toCollection collectionID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == articleID }),
              !items[idx].collectionIDs.contains(collectionID) else { return }
        items[idx].collectionIDs.append(collectionID)
        persist()
    }

    public func remove(articleID: UUID, fromCollection collectionID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == articleID }) else { return }
        items[idx].collectionIDs.removeAll { $0 == collectionID }
        persist()
    }

    // MARK: - Search, Filter & Sort

    public func filteredItems(
        searchText: String,
        filter: ReadingListFilter = .all,
        collectionID: UUID? = nil,
        sortOrder: ReadingListSortOrder = .recentlyAdded
    ) -> [ReadingListItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = items.filter { item in
            if let collectionID, !item.collectionIDs.contains(collectionID) {
                return false
            }

            switch filter {
            case .all: break
            case .unread: guard item.status == .unread else { return false }
            case .reading: guard item.status == .reading else { return false }
            case .completed: guard item.status == .completed else { return false }
            case .offlineAvailable: guard item.offlineStatus == .available else { return false }
            case .notDownloaded: guard item.offlineStatus != .available else { return false }
            case .recentlyAdded: break
            case .recentlyOpened: guard item.lastOpened != nil else { return false }
            }

            guard !query.isEmpty else { return true }
            if item.title.lowercased().contains(query) ||
               item.domain.lowercased().contains(query) ||
               (item.description?.lowercased().contains(query) ?? false) {
                return true
            }
            let matchingCollection = item.collectionIDs.contains { cid in
                collections.first(where: { $0.id == cid })?.name.lowercased().contains(query) ?? false
            }
            if matchingCollection { return true }

            if let contentID = item.offlineContentID,
               let offline = offlineStore.loadOfflineContent(contentID: contentID),
               offline.plainText.lowercased().contains(query) {
                return true
            }
            return false
        }

        let effectiveSort: ReadingListSortOrder
        if filter == .recentlyOpened && sortOrder == .recentlyAdded {
            effectiveSort = .recentlyOpened
        } else {
            effectiveSort = sortOrder
        }

        return filtered.sorted { lhs, rhs in
            switch effectiveSort {
            case .recentlyAdded:
                return lhs.dateAdded > rhs.dateAdded
            case .recentlyOpened:
                return (lhs.lastOpened ?? .distantPast) > (rhs.lastOpened ?? .distantPast)
            case .alphabetical:
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .readingProgress:
                return lhs.readingProgress > rhs.readingProgress
            case .website:
                return lhs.domain.localizedCaseInsensitiveCompare(rhs.domain) == .orderedAscending
            }
        }
    }

    public func savePreferences(_ updated: ReadingListPreferences) {
        preferences = updated
        persist()
    }
}
