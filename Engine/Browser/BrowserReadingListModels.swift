import Foundation

public enum ReadingListStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case unread = "Unread"
    case reading = "Reading"
    case completed = "Completed"

    public var id: String { rawValue }
}

public enum ReadingListOfflineStatus: String, Codable, Sendable, Equatable {
    case notSaved
    case downloading
    case available
    case failed
}

public enum ReadingListFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case unread = "Unread"
    case reading = "Reading"
    case completed = "Completed"
    case offlineAvailable = "Offline Available"
    case notDownloaded = "Not Downloaded"
    case recentlyAdded = "Recently Added"
    case recentlyOpened = "Recently Opened"

    public var id: String { rawValue }
}

public enum ReadingListSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyAdded = "Recently Added"
    case recentlyOpened = "Recently Opened"
    case alphabetical = "Alphabetical"
    case readingProgress = "Reading Progress"
    case website = "Website"

    public var id: String { rawValue }
}

public struct ReadingListCollection: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var isDefault: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        isDefault: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
        self.createdAt = createdAt
    }

    public static func makeDefaults() -> [ReadingListCollection] {
        ["General", "Technology", "Education", "News", "Entertainment"].map {
            ReadingListCollection(name: $0, isDefault: true)
        }
    }
}

public struct ReadingListOfflineContent: Codable, Sendable, Equatable {
    public let contentID: UUID
    public var title: String
    public var author: String?
    public var siteName: String?
    public var sourceURL: URL
    public var sanitizedHTML: String
    public var plainText: String
    public var wordCount: Int
    public var estimatedReadingMinutes: Int
    public var localImageFilenames: [String: String]
    public var savedAt: Date

    public init(
        contentID: UUID = UUID(),
        title: String,
        author: String? = nil,
        siteName: String? = nil,
        sourceURL: URL,
        sanitizedHTML: String,
        plainText: String,
        wordCount: Int,
        estimatedReadingMinutes: Int,
        localImageFilenames: [String: String] = [:],
        savedAt: Date = Date()
    ) {
        self.contentID = contentID
        self.title = title
        self.author = author
        self.siteName = siteName
        self.sourceURL = sourceURL
        self.sanitizedHTML = sanitizedHTML
        self.plainText = plainText
        self.wordCount = wordCount
        self.estimatedReadingMinutes = max(1, estimatedReadingMinutes)
        self.localImageFilenames = localImageFilenames
        self.savedAt = savedAt
    }
}

public struct ReadingListPreferences: Codable, Sendable, Equatable {
    public var autoSaveOfflineOnAdd: Bool
    public var suggestCompletionNearEnd: Bool
    public var completionSuggestionThreshold: Double

    public init(
        autoSaveOfflineOnAdd: Bool = false,
        suggestCompletionNearEnd: Bool = true,
        completionSuggestionThreshold: Double = 0.90
    ) {
        self.autoSaveOfflineOnAdd = autoSaveOfflineOnAdd
        self.suggestCompletionNearEnd = suggestCompletionNearEnd
        self.completionSuggestionThreshold = min(0.99, max(0.5, completionSuggestionThreshold))
    }
}

public struct ReadingListItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var url: URL
    public var title: String
    public var domain: String
    public var faviconURL: URL?
    public var thumbnailURL: URL?
    public var description: String?
    public var dateAdded: Date
    public var lastOpened: Date?
    public var readingProgress: Double
    public var readingPosition: Double
    public var status: ReadingListStatus
    public var estimatedReadingTime: Int?
    public var collectionIDs: [UUID]
    public var offlineStatus: ReadingListOfflineStatus
    public var offlineContentID: UUID?

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        domain: String? = nil,
        faviconURL: URL? = nil,
        thumbnailURL: URL? = nil,
        description: String? = nil,
        dateAdded: Date = Date(),
        lastOpened: Date? = nil,
        readingProgress: Double = 0.0,
        readingPosition: Double = 0.0,
        status: ReadingListStatus = .unread,
        estimatedReadingTime: Int? = nil,
        collectionIDs: [UUID] = [],
        offlineStatus: ReadingListOfflineStatus = .notSaved,
        offlineContentID: UUID? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.domain = domain ?? (url.host?.lowercased() ?? "unknown")
        self.faviconURL = faviconURL
        self.thumbnailURL = thumbnailURL
        self.description = description
        self.dateAdded = dateAdded
        self.lastOpened = lastOpened
        self.readingProgress = min(1.0, max(0.0, readingProgress))
        self.readingPosition = max(0.0, readingPosition)
        self.status = status
        self.estimatedReadingTime = estimatedReadingTime
        self.collectionIDs = collectionIDs
        self.offlineStatus = offlineStatus
        self.offlineContentID = offlineContentID
    }

    public var progressPercent: Int {
        Int((readingProgress * 100.0).rounded())
    }
}
