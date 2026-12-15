import Foundation

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A user-customizable Quick Access / Speed Dial shortcut displayed on the browser New Tab page.
public struct QuickAccessShortcut: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var url: URL
    public var faviconURL: URL?
    public var displayOrder: Int

    public init(
        id: String = UUID().uuidString,
        name: String,
        url: URL,
        faviconURL: URL? = nil,
        displayOrder: Int = 0
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.url = url
        self.faviconURL = faviconURL
        self.displayOrder = displayOrder
    }
}

/// Validation errors for user-supplied Quick Access URLs and names.
public enum QuickAccessValidationError: LocalizedError, Equatable, Sendable {
    case emptyName
    case emptyURL
    case invalidScheme
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Website name cannot be empty."
        case .emptyURL:
            return "Website URL cannot be empty."
        case .invalidScheme:
            return "Only HTTP and HTTPS URLs are permitted."
        case .invalidURL:
            return "Please enter a valid website address."
        }
    }
}

/// Validates and normalizes user input for Quick Access shortcuts.
public enum QuickAccessURLValidator {
    /// Normalizes a user-entered URL string, automatically adding https:// if missing.
    public static func normalizeURLString(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        // If it starts with another explicit scheme (e.g. ftp://, file://, javascript:, mailto:)
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIndex]).lowercased()
            let afterColon = trimmed[trimmed.index(after: colonIndex)...]
            if afterColon.hasPrefix("//") || prefix == "javascript" || prefix == "data" || prefix == "mailto" || prefix == "about" {
                return trimmed
            }
        }
        return "https://" + trimmed
    }

    /// Validates shortcut name and URL, ensuring valid scheme and host domain.
    public static func validate(name: String, urlString: String) -> Result<(name: String, url: URL), QuickAccessValidationError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return .failure(.emptyName)
        }

        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            return .failure(.emptyURL)
        }

        let normalized = normalizeURLString(trimmedURL)
        guard let url = URL(string: normalized) else {
            return .failure(.invalidURL)
        }

        guard let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") else {
            return .failure(.invalidScheme)
        }

        guard let host = url.host, !host.isEmpty else {
            return .failure(.invalidURL)
        }

        let lowerHost = host.lowercased()
        // Host must contain a period, or be localhost, or valid IP
        if lowerHost != "localhost" && !lowerHost.contains(".") {
            return .failure(.invalidURL)
        }

        return .success((name: trimmedName, url: url))
    }
}

/// Direction for reordering a shortcut relative to adjacent items.
public enum QuickAccessMoveDirection: Sendable {
    case left
    case right
}

/// Thread-safe persistent storage manager for Quick Access shortcuts.
///
/// Designed to be completely independent from BrowserBookmarkStore and BrowserHistoryStore.
@MainActor
public final class QuickAccessStore {
    public static let userDefaultsKey = "com.r4m335.DownloadEngineKit.QuickAccessShortcuts"

    private let defaults: UserDefaults
    private let storageURL: URL?

    public init(defaults: UserDefaults = .standard, customStorageURL: URL? = nil) {
        self.defaults = defaults
        self.storageURL = customStorageURL
    }

    /// Sensible default shortcuts provided to new users or when resetting shortcuts.
    public static let defaultShortcuts: [QuickAccessShortcut] = [
        ("default-duckduckgo", "DuckDuckGo", "https://duckduckgo.com", 0),
        ("default-wikipedia", "Wikipedia", "https://www.wikipedia.org", 1),
        ("default-github", "GitHub", "https://github.com", 2),
        ("default-archive", "Internet Archive", "https://archive.org", 3),
        ("default-cloudflare", "Cloudflare Speed", "https://speed.cloudflare.com", 4),
        ("default-apple", "Apple", "https://www.apple.com", 5)
    ].compactMap { id, name, urlString, order in
        guard let url = URL(string: urlString) else { return nil }
        return QuickAccessShortcut(id: id, name: name, url: url, displayOrder: order)
    }

    public struct QuickAccessPayload: Codable, SchemaVersioned {
        public static let currentSchemaVersion: Int = 1
        public var schemaVersion: Int
        public var shortcuts: [QuickAccessShortcut]

        public init(schemaVersion: Int = Self.currentSchemaVersion, shortcuts: [QuickAccessShortcut]) {
            self.schemaVersion = schemaVersion
            self.shortcuts = shortcuts
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, shortcuts
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
            self.shortcuts = try container.decode([QuickAccessShortcut].self, forKey: .shortcuts)
        }
    }

    /// Loads shortcuts sorted by their display order. If none exist, returns default shortcuts.
    public func load() -> [QuickAccessShortcut] {
        if let storageURL {
            do {
                if let payload = try DurableStorage.load(
                    from: storageURL,
                    legacyFallback: { data in
                        let list = try JSONDecoder().decode([QuickAccessShortcut].self, from: data)
                        return QuickAccessPayload(schemaVersion: 0, shortcuts: list)
                    }
                ) as QuickAccessPayload? {
                    return payload.shortcuts.sorted { $0.displayOrder < $1.displayOrder }
                }
            } catch {
                PipelineLogger.shared.log(stage: .browser, message: "[QuickAccessStore] Corrupted shortcuts at \(storageURL.path) was quarantined: \(error)")
            }
        }

        if let data = defaults.data(forKey: Self.userDefaultsKey) {
            if let payload = tryLogged({ try JSONDecoder().decode(QuickAccessPayload.self, from: data) }) {
                return payload.shortcuts.sorted { $0.displayOrder < $1.displayOrder }
            } else if let legacy = tryLogged({ try JSONDecoder().decode([QuickAccessShortcut].self, from: data) }) {
                return legacy.sorted { $0.displayOrder < $1.displayOrder }
            }
        }

        return Self.defaultShortcuts
    }

    /// Saves shortcuts atomically to persistent storage.
    public func save(_ shortcuts: [QuickAccessShortcut]) {
        // Normalize display orders sequentially
        var normalized: [QuickAccessShortcut] = []
        for (index, item) in shortcuts.enumerated() {
            var updated = item
            updated.displayOrder = index
            normalized.append(updated)
        }

        do {
            let payload = QuickAccessPayload(shortcuts: normalized)
            let data = try JSONEncoder().encode(payload)
            defaults.set(data, forKey: Self.userDefaultsKey)
            if let storageURL {
                try DurableStorage.writeAtomically(data, to: storageURL)
            }
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "Failed to persist quick access shortcuts: \(error)")
        }
    }

    /// Adds a new shortcut to the end of the collection.
    @discardableResult
    public func add(name: String, url: URL, faviconURL: URL? = nil) -> QuickAccessShortcut {
        var current = load()
        let newShortcut = QuickAccessShortcut(
            id: UUID().uuidString,
            name: name,
            url: url,
            faviconURL: faviconURL,
            displayOrder: current.count
        )
        current.append(newShortcut)
        save(current)
        return newShortcut
    }

    /// Updates an existing shortcut by its stable unique ID.
    public func update(_ shortcut: QuickAccessShortcut) {
        var current = load()
        if let index = current.firstIndex(where: { $0.id == shortcut.id }) {
            current[index] = shortcut
            save(current)
        }
    }

    /// Deletes a shortcut by its ID without touching bookmarks or history.
    public func delete(id: String) {
        var current = load()
        current.removeAll { $0.id == id }
        save(current)
    }

    /// Moves a shortcut by shifting it left or right in the display order.
    public func move(id: String, direction: QuickAccessMoveDirection) {
        var current = load()
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }

        switch direction {
        case .left:
            guard index > 0 else { return }
            current.swapAt(index, index - 1)
        case .right:
            guard index < current.count - 1 else { return }
            current.swapAt(index, index + 1)
        }

        save(current)
    }

    /// Moves shortcuts using index offsets.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var current = load()
        current.move(fromOffsets: source, toOffset: destination)
        save(current)
    }

    /// Resets shortcuts back to the factory defaults.
    public func resetToDefaults() {
        save(Self.defaultShortcuts)
    }
}

/// Lightweight, resilient service for fetching and caching website favicons.
@MainActor
public final class FaviconService {
    public static let shared = FaviconService()

    private let cache = NSCache<NSString, NSData>()
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public static func defaultFaviconURL(for host: String) -> URL? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanHost.isEmpty else { return nil }
        return URL(string: "https://icons.duckduckgo.com/ip3/\(cleanHost).ico")
    }

    public func cachedFaviconData(for host: String) -> Data? {
        let key = host.lowercased() as NSString
        return cache.object(forKey: key) as Data?
    }

    public func setCachedFaviconData(_ data: Data, for host: String) {
        let key = host.lowercased() as NSString
        cache.setObject(data as NSData, forKey: key)
    }

    public static let maxFaviconBytes: Int = 512 * 1024

    /// Validates that downloaded bytes match a supported image signature (PNG, JPEG, GIF, ICO, WebP, or SVG).
    public static func isLikelyValidImageData(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxFaviconBytes else { return false }
        let bytes = [UInt8](data.prefix(16))
        // PNG: 89 50 4E 47
        if bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return true }
        // JPEG: FF D8 FF
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true }
        // GIF: "GIF8"
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return true }
        // ICO: 00 00 01 00
        if bytes.count >= 4 && bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0x01 && bytes[3] == 0x00 { return true }
        // WebP: "RIFF....WEBP"
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return true }
        // SVG text
        if let prefix = String(data: data.prefix(256), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           prefix.hasPrefix("<svg") || prefix.contains("<svg") {
            return true
        }
        return false
    }

    public func fetchFaviconData(for url: URL) async -> Data? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if let cached = cachedFaviconData(for: host) {
            return cached
        }

        guard let faviconURL = Self.defaultFaviconURL(for: host) else { return nil }
        var request = URLRequest(url: faviconURL)
        request.timeoutInterval = 4.0
        request.cachePolicy = .returnCacheDataElseLoad

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               Self.isLikelyValidImageData(data) {
                setCachedFaviconData(data, for: host)
                return data
            }
        } catch {
            // Gracefully ignore fetch errors and fall back to monogram
        }
        return nil
    }
}
