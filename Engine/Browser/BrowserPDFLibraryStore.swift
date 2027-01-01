import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

public enum BrowserPDFLibrarySource: String, Codable, CaseIterable, Sendable {
    case downloaded
    case imported
    case created
}

public enum BrowserPDFLibrarySection: String, CaseIterable, Identifiable, Sendable {
    case all
    case recent
    case favorites
    case downloaded
    case imported
    case created

    public var id: String { rawValue }
}

public struct BrowserPDFLibraryFolder: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

/// A library item is a reference to a PDF, never a second copy of its contents.
public struct BrowserPDFLibraryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public let fileURL: URL
    public let bookmarkData: Data?
    public let source: BrowserPDFLibrarySource
    public let addedAt: Date
    public var lastOpenedAt: Date?
    public var lastPage: Int
    public var lastZoomScale: Double?
    public var isFavorite: Bool
    public var folderID: UUID?
    public let pageCount: Int
    public let fileSizeBytes: Int64
    public let author: String?
    public let subject: String?

    public init(
        id: UUID = UUID(),
        title: String,
        fileURL: URL,
        bookmarkData: Data? = nil,
        source: BrowserPDFLibrarySource,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        lastPage: Int = 1,
        lastZoomScale: Double? = nil,
        isFavorite: Bool = false,
        folderID: UUID? = nil,
        pageCount: Int,
        fileSizeBytes: Int64,
        author: String? = nil,
        subject: String? = nil
    ) {
        self.id = id
        self.title = title
        self.fileURL = fileURL
        self.bookmarkData = bookmarkData
        self.source = source
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.lastPage = lastPage
        self.lastZoomScale = lastZoomScale
        self.isFavorite = isFavorite
        self.folderID = folderID
        self.pageCount = pageCount
        self.fileSizeBytes = fileSizeBytes
        self.author = author
        self.subject = subject
    }
}

public enum BrowserPDFLibraryError: Error, Equatable {
    case invalidPDF
    case cannotRetainExternalAccess
    case unavailable
    case missingEntry
    case missingFolder
    case invalidFolderName
}

/// Retains a security-scoped file-provider URL for the lifetime of an opened document.
public final class BrowserPDFAccess {
    public let url: URL
    private let didStartSecurityScope: Bool

    fileprivate init(url: URL, didStartSecurityScope: Bool) {
        self.url = url
        self.didStartSecurityScope = didStartSecurityScope
    }

    deinit {
        if didStartSecurityScope {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Persistent metadata for the PDF library. It stores URLs/bookmarks only; it never copies or deletes source PDFs.
public final class BrowserPDFLibraryStore {
    private struct Envelope: Codable {
        var schemaVersion = 1
        var entries: [BrowserPDFLibraryEntry]
        var folders: [BrowserPDFLibraryFolder]
    }

    public let directoryURL: URL
    private let indexURL: URL
    private let fileManager: FileManager

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let base = directoryURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let libraryDirectory = base.appendingPathComponent("PDFLibrary", isDirectory: true)
        self.directoryURL = libraryDirectory
        self.indexURL = libraryDirectory.appendingPathComponent("library_index.json")
    }

    public func loadEntries() -> [BrowserPDFLibraryEntry] {
        loadEnvelope().entries
    }

    public func loadFolders() -> [BrowserPDFLibraryFolder] {
        loadEnvelope().folders
    }

    public func entries(in section: BrowserPDFLibrarySection) -> [BrowserPDFLibraryEntry] {
        let entries = loadEntries()
        switch section {
        case .all:
            return entries.sorted { $0.addedAt > $1.addedAt }
        case .recent:
            return entries.filter { $0.lastOpenedAt != nil }.sorted {
                ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast)
            }
        case .favorites:
            return entries.filter(\.isFavorite).sorted { $0.addedAt > $1.addedAt }
        case .downloaded, .imported, .created:
            return entries.filter { $0.source.rawValue == section.rawValue }.sorted { $0.addedAt > $1.addedAt }
        }
    }

    /// Synchronizes the PDF Library as a smart collection over App Storage directories.
    /// Never copies or moves PDF files; prevents duplicates; excludes hidden/temp/cache/recycle-bin
    /// folders and incomplete downloads; preserves existing reading progress, bookmarks, and favorites.
    @discardableResult
    public func syncAppStoragePDFs(
        appFilesDirectory: URL?,
        createdPDFDirectory: URL?
    ) -> (added: Int, removed: Int) {
        let excludedDirNames: Set<String> = [
            "recyclebin", "recycle bin", ".trash", "trash",
            "tmp", "temp", "caches", "cache", "partial", "partials",
            "lid_diagnostics", "thumbnails", "blobexports", "mseexports"
        ]
        let fm = FileManager.default
        let existingEntries = loadEntries()
        var existingByPath: [String: BrowserPDFLibraryEntry] = [:]
        for entry in existingEntries {
            existingByPath[entry.fileURL.standardizedFileURL.path] = entry
        }

        let roots: [(URL, BrowserPDFLibrarySource)] = [
            (appFilesDirectory, .downloaded),
            (createdPDFDirectory, .created)
        ].compactMap { pair in
            guard let url = pair.0 else { return nil }
            return (url, pair.1)
        }

        var discoveredPaths = Set<String>()
        var addedCount = 0

        for (root, source) in roots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(
                      at: root,
                      includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isHiddenKey],
                      options: [.skipsHiddenFiles, .skipsPackageDescendants]
                  ) else {
                continue
            }

            while let next = enumerator.nextObject() as? URL {
                let lowerName = next.lastPathComponent.lowercased()
                let vals = try? next.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isHiddenKey])
                if vals?.isHidden == true {
                    if vals?.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                if vals?.isDirectory == true {
                    if excludedDirNames.contains(lowerName) || lowerName.hasPrefix(".") {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard vals?.isRegularFile == true else { continue }
                guard next.pathExtension.lowercased() == "pdf" else { continue }
                // Exclude incomplete downloads
                if lowerName.hasSuffix(".part.pdf") || lowerName.contains(".download") || lowerName.contains(".tmp") {
                    continue
                }

                let stdPath = next.standardizedFileURL.path
                guard discoveredPaths.insert(stdPath).inserted else { continue }
                if existingByPath[stdPath] != nil {
                    continue // Preserve existing reading progress, bookmarks, folder, and favorites
                }
                if (try? addReference(to: next, source: source, requiresPersistentAccess: false)) != nil {
                    addedCount += 1
                }
            }
        }

        // Remove stale references for deleted/moved App Storage PDFs (only non-security-scoped managed entries)
        let staleIDs = Set(existingEntries.compactMap { entry -> UUID? in
            guard entry.bookmarkData == nil else { return nil }
            let path = entry.fileURL.standardizedFileURL.path
            return fm.fileExists(atPath: path) ? nil : entry.id
        })
        if !staleIDs.isEmpty {
            try? removeFromLibrary(entryIDs: staleIDs)
        }

        return (addedCount, staleIDs.count)
    }

    @discardableResult
    public func addReference(
        to url: URL,
        source: BrowserPDFLibrarySource,
        title: String? = nil,
        requiresPersistentAccess: Bool = false
    ) throws -> BrowserPDFLibraryEntry {
        let mustRetainAccess = requiresPersistentAccess || source == .imported
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        guard let metadata = Self.pdfMetadata(at: url) else { throw BrowserPDFLibraryError.invalidPDF }
        let bookmark: Data?
        if mustRetainAccess {
            do {
                #if os(macOS)
                bookmark = try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                #else
                bookmark = try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                #endif
            } catch {
                throw BrowserPDFLibraryError.cannotRetainExternalAccess
            }
            guard let bookmark, !bookmark.isEmpty else {
                throw BrowserPDFLibraryError.cannotRetainExternalAccess
            }
        } else {
            bookmark = nil
        }

        var envelope = loadEnvelope()
        if let existingIndex = envelope.entries.firstIndex(where: { $0.fileURL == url }) {
            guard mustRetainAccess else { return envelope.entries[existingIndex] }
            let existing = envelope.entries[existingIndex]
            envelope.entries[existingIndex] = BrowserPDFLibraryEntry(
                id: existing.id,
                title: Self.normalizedTitle(title ?? existing.title),
                fileURL: url,
                bookmarkData: bookmark,
                source: source,
                addedAt: existing.addedAt,
                lastOpenedAt: existing.lastOpenedAt,
                lastPage: existing.lastPage,
                lastZoomScale: existing.lastZoomScale,
                isFavorite: existing.isFavorite,
                folderID: existing.folderID,
                pageCount: metadata.pageCount,
                fileSizeBytes: metadata.fileSizeBytes,
                author: metadata.author,
                subject: metadata.subject
            )
            try persist(envelope)
            return envelope.entries[existingIndex]
        }
        let entry = BrowserPDFLibraryEntry(
            title: Self.normalizedTitle(title ?? url.deletingPathExtension().lastPathComponent),
            fileURL: url,
            bookmarkData: bookmark,
            source: source,
            pageCount: metadata.pageCount,
            fileSizeBytes: metadata.fileSizeBytes,
            author: metadata.author,
            subject: metadata.subject
        )
        envelope.entries.insert(entry, at: 0)
        try persist(envelope)
        return entry
    }

    public func openAccess(for entryID: UUID) throws -> BrowserPDFAccess {
        guard let entry = loadEntries().first(where: { $0.id == entryID }) else {
            throw BrowserPDFLibraryError.missingEntry
        }
        if entry.source == .imported, entry.bookmarkData == nil {
            throw BrowserPDFLibraryError.cannotRetainExternalAccess
        }
        let resolvedURL: URL
        var isStale = false
        if let bookmark = entry.bookmarkData {
            do {
                #if os(macOS)
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                #else
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmark,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                #endif
            } catch {
                throw BrowserPDFLibraryError.unavailable
            }
        } else {
            resolvedURL = entry.fileURL
        }

        let didStart = resolvedURL.startAccessingSecurityScopedResource()
        guard fileManager.fileExists(atPath: resolvedURL.path),
              Self.pdfMetadata(at: resolvedURL) != nil else {
            if didStart { resolvedURL.stopAccessingSecurityScopedResource() }
            throw BrowserPDFLibraryError.unavailable
        }

        if isStale, entry.bookmarkData != nil {
            do {
                #if os(macOS)
                let refreshed = try resolvedURL.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                #else
                let refreshed = try resolvedURL.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                #endif
                var envelope = loadEnvelope()
                if let index = envelope.entries.firstIndex(where: { $0.id == entryID }) {
                    envelope.entries[index] = BrowserPDFLibraryEntry(
                        id: entry.id,
                        title: entry.title,
                        fileURL: resolvedURL,
                        bookmarkData: refreshed,
                        source: entry.source,
                        addedAt: entry.addedAt,
                        lastOpenedAt: entry.lastOpenedAt,
                        lastPage: entry.lastPage,
                        lastZoomScale: entry.lastZoomScale,
                        isFavorite: entry.isFavorite,
                        folderID: entry.folderID,
                        pageCount: entry.pageCount,
                        fileSizeBytes: entry.fileSizeBytes,
                        author: entry.author,
                        subject: entry.subject
                    )
                    try persist(envelope)
                }
            } catch {
                if didStart { resolvedURL.stopAccessingSecurityScopedResource() }
                throw BrowserPDFLibraryError.cannotRetainExternalAccess
            }
        }
        return BrowserPDFAccess(url: resolvedURL, didStartSecurityScope: didStart)
    }

    public func updateReadingPosition(entryID: UUID, page: Int, zoomScale: Double?) throws {
        try updateEntry(entryID) {
            $0.lastPage = max(1, min(page, $0.pageCount))
            $0.lastZoomScale = zoomScale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            $0.lastOpenedAt = Date()
        }
    }

    public func rename(entryID: UUID, to title: String) throws {
        let normalized = Self.normalizedTitle(title)
        guard !normalized.isEmpty else { throw BrowserPDFLibraryError.invalidFolderName }
        try updateEntry(entryID) { $0.title = normalized }
    }

    public func setFavorite(entryID: UUID, isFavorite: Bool) throws {
        try updateEntry(entryID) { $0.isFavorite = isFavorite }
    }

    public func move(entryID: UUID, to folderID: UUID?) throws {
        var envelope = loadEnvelope()
        if let folderID, !envelope.folders.contains(where: { $0.id == folderID }) {
            throw BrowserPDFLibraryError.missingFolder
        }
        guard let index = envelope.entries.firstIndex(where: { $0.id == entryID }) else {
            throw BrowserPDFLibraryError.missingEntry
        }
        envelope.entries[index].folderID = folderID
        try persist(envelope)
    }

    public func createFolder(named name: String) throws -> BrowserPDFLibraryFolder {
        let normalized = Self.normalizedTitle(name)
        guard !normalized.isEmpty else { throw BrowserPDFLibraryError.invalidFolderName }
        var envelope = loadEnvelope()
        let folder = BrowserPDFLibraryFolder(name: normalized)
        envelope.folders.append(folder)
        try persist(envelope)
        return folder
    }

    public func renameFolder(id: UUID, to name: String) throws {
        let normalized = Self.normalizedTitle(name)
        guard !normalized.isEmpty else { throw BrowserPDFLibraryError.invalidFolderName }
        var envelope = loadEnvelope()
        guard let index = envelope.folders.firstIndex(where: { $0.id == id }) else {
            throw BrowserPDFLibraryError.missingFolder
        }
        envelope.folders[index].name = normalized
        try persist(envelope)
    }

    public func deleteFolder(id: UUID) throws {
        var envelope = loadEnvelope()
        guard envelope.folders.contains(where: { $0.id == id }) else {
            throw BrowserPDFLibraryError.missingFolder
        }
        envelope.folders.removeAll { $0.id == id }
        for index in envelope.entries.indices where envelope.entries[index].folderID == id {
            envelope.entries[index].folderID = nil
        }
        try persist(envelope)
    }

    public func removeFromLibrary(entryID: UUID) throws {
        var envelope = loadEnvelope()
        guard envelope.entries.contains(where: { $0.id == entryID }) else {
            throw BrowserPDFLibraryError.missingEntry
        }
        envelope.entries.removeAll { $0.id == entryID }
        try persist(envelope)
    }

    public func removeFromLibrary(entryIDs: Set<UUID>) throws {
        var envelope = loadEnvelope()
        envelope.entries.removeAll { entryIDs.contains($0.id) }
        try persist(envelope)
    }

    private func updateEntry(_ id: UUID, mutate: (inout BrowserPDFLibraryEntry) -> Void) throws {
        var envelope = loadEnvelope()
        guard let index = envelope.entries.firstIndex(where: { $0.id == id }) else {
            throw BrowserPDFLibraryError.missingEntry
        }
        mutate(&envelope.entries[index])
        try persist(envelope)
    }

    private func loadEnvelope() -> Envelope {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: indexURL),
              let envelope = try? decoder.decode(Envelope.self, from: data) else {
            return Envelope(entries: [], folders: [])
        }
        return envelope
    }

    private func persist(_ envelope: Envelope) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(envelope)
        #if os(iOS)
        try data.write(to: indexURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        #else
        try data.write(to: indexURL, options: .atomic)
        #endif
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func pdfMetadata(at url: URL) -> (pageCount: Int, fileSizeBytes: Int64, author: String?, subject: String?)? {
        #if canImport(PDFKit)
        guard let document = PDFDocument(url: url),
              document.pageCount > 0 || document.isLocked else { return nil }
        let attributes = document.documentAttributes ?? [:]
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return (
            document.pageCount,
            size,
            attributes[PDFDocumentAttribute.authorAttribute] as? String,
            attributes[PDFDocumentAttribute.subjectAttribute] as? String
        )
        #else
        return nil
        #endif
    }
}
