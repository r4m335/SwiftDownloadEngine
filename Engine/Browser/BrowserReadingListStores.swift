import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class BrowserReadingListStore {
    private struct Envelope: Codable {
        var schemaVersion: Int = 1
        var items: [ReadingListItem]
        var collections: [ReadingListCollection]
        var preferences: ReadingListPreferences
    }

    private let fileURL: URL

    public init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserReadingList", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserReadingList", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("reading_list.json")
    }

    public func load() -> (
        items: [ReadingListItem],
        collections: [ReadingListCollection],
        preferences: ReadingListPreferences
    ) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let envelope = try? DurableStorage.load(from: fileURL, decoder: decoder) as Envelope? {
            let collections = envelope.collections.isEmpty
                ? ReadingListCollection.makeDefaults()
                : envelope.collections
            // Recover interrupted offline downloads from a previous app termination
            let reconciledItems = envelope.items.map { item -> ReadingListItem in
                var copy = item
                if copy.offlineStatus == .downloading {
                    copy.offlineStatus = .failed
                }
                return copy
            }
            return (reconciledItems, collections, envelope.preferences)
        }
        return ([], ReadingListCollection.makeDefaults(), ReadingListPreferences())
    }

    public func save(
        items: [ReadingListItem],
        collections: [ReadingListCollection],
        preferences: ReadingListPreferences
    ) {
        let envelope = Envelope(items: items, collections: collections, preferences: preferences)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(envelope) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }
}

/// Manages locally stored sanitized offline article documents and downloaded article images.
public final class BrowserReadingListOfflineStore {
    private let rootDirectoryURL: URL
    private let session: URLSession
    private let fileManager = FileManager.default

    public static let maxImagesPerArticle = 25
    public static let maxImageBytes = 5 * 1024 * 1024

    public init(
        directoryURL: URL? = nil,
        session: URLSession = .shared
    ) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserReadingList", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserReadingList", isDirectory: true)
        self.rootDirectoryURL = baseDir.appendingPathComponent("Offline", isDirectory: true)
        self.session = session
        tryLogged({ try fileManager.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true) })
    }

    private func contentFileURL(for contentID: UUID) -> URL {
        rootDirectoryURL.appendingPathComponent("\(contentID.uuidString).json")
    }

    private func imagesDirectoryURL(for contentID: UUID) -> URL {
        rootDirectoryURL.appendingPathComponent("\(contentID.uuidString)_images", isDirectory: true)
    }

    public func saveOfflineArticle(
        from article: BrowserReaderArticle,
        contentID: UUID = UUID(),
        downloadImages: Bool = true
    ) async throws -> ReadingListOfflineContent {
        let sanitizedHTML = BrowserReaderExtractor.sanitizeArticleHTML(article.contentHTML)
        var rewrittenHTML = sanitizedHTML
        var localImageFilenames: [String: String] = [:]

        if downloadImages {
            let imageURLs = extractImageURLs(from: sanitizedHTML, baseURL: article.sourceURL)
            if !imageURLs.isEmpty {
                let imgDir = imagesDirectoryURL(for: contentID)
                try fileManager.createDirectory(at: imgDir, withIntermediateDirectories: true)

                for (index, imgURL) in imageURLs.prefix(Self.maxImagesPerArticle).enumerated() {
                    guard let scheme = imgURL.scheme?.lowercased(),
                          (scheme == "http" || scheme == "https") else { continue }
                    if let (data, response) = try? await session.data(from: imgURL),
                       !data.isEmpty,
                       data.count <= Self.maxImageBytes {
                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            continue
                        }
                        let ext = sanitizedImageExtension(from: imgURL, mimeType: response.mimeType)
                        let filename = "img_\(index).\(ext)"
                        let localURL = imgDir.appendingPathComponent(filename)
                        try? DurableStorage.writeAtomically(data, to: localURL)
                        localImageFilenames[imgURL.absoluteString] = filename
                        rewrittenHTML = rewrittenHTML.replacingOccurrences(
                            of: imgURL.absoluteString,
                            with: localURL.absoluteString
                        )
                    }
                }
            }
        }

        let words = article.plainText.split(whereSeparator: \.isWhitespace).count
        let offline = ReadingListOfflineContent(
            contentID: contentID,
            title: article.title,
            author: article.byline,
            siteName: article.siteName,
            sourceURL: article.sourceURL ?? URL(string: "about:blank")!,
            sanitizedHTML: rewrittenHTML,
            plainText: article.plainText,
            wordCount: words,
            estimatedReadingMinutes: article.readingTimeMinutes,
            localImageFilenames: localImageFilenames,
            savedAt: Date()
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(offline)
        try DurableStorage.writeAtomically(data, to: contentFileURL(for: contentID))
        return offline
    }

    public func loadOfflineContent(contentID: UUID) -> ReadingListOfflineContent? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? DurableStorage.load(from: contentFileURL(for: contentID), decoder: decoder) as ReadingListOfflineContent?
    }

    public func deleteOfflineContent(contentID: UUID) {
        let fileURL = contentFileURL(for: contentID)
        if fileManager.fileExists(atPath: fileURL.path) {
            tryLogged({ try fileManager.removeItem(at: fileURL) })
        }
        let imgDir = imagesDirectoryURL(for: contentID)
        if fileManager.fileExists(atPath: imgDir.path) {
            tryLogged({ try fileManager.removeItem(at: imgDir) })
        }
    }

    public func clearAllOfflineContent() {
        if fileManager.fileExists(atPath: rootDirectoryURL.path) {
            tryLogged({ try fileManager.removeItem(at: rootDirectoryURL) })
        }
        tryLogged({ try fileManager.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true) })
    }

    public func totalOfflineStorageBytes() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: rootDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    private func extractImageURLs(from html: String, baseURL: URL?) -> [URL] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var seen = Set<String>()
        var urls: [URL] = []
        for match in regex.matches(in: html, options: [], range: range) {
            guard match.numberOfRanges >= 2,
                  let srcRange = Range(match.range(at: 1), in: html) else { continue }
            let raw = String(html[srcRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
               seen.insert(resolved.absoluteString).inserted {
                urls.append(resolved)
            }
        }
        return urls
    }

    private func sanitizedImageExtension(from url: URL, mimeType: String?) -> String {
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif", "webp"].contains(ext) {
            return ext
        }
        switch mimeType?.lowercased() {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        default: return "jpg"
        }
    }
}
