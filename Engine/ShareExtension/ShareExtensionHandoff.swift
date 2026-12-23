import Foundation

/// Action parsed from an incoming URL scheme or Share Extension handoff.
public enum ShareExtensionIncomingAction: Equatable, Sendable {
    case httpDownload(URL)
    case pdfFile(URL, title: String?)
}

/// Type of item queued by the iOS Share Extension.
public enum ShareExtensionPayloadKind: String, Codable, Equatable, Sendable {
    case url
    case pdf
}

/// Errors thrown when the shared App Group container is unavailable.
public enum ShareExtensionHandoffError: LocalizedError, Equatable, Sendable {
    case appGroupContainerUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .appGroupContainerUnavailable(let identifier):
            return "Shared App Group container '\(identifier)' is unavailable."
        }
    }
}

/// Codable payload written by the iOS Share Extension into the shared App Group container.
public struct ShareExtensionPayload: Codable, Equatable, Sendable {
    public let id: String
    public let kind: ShareExtensionPayloadKind
    public let urlString: String
    public let title: String?
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        kind: ShareExtensionPayloadKind? = nil,
        urlString: String,
        title: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind ?? (urlString.lowercased().hasSuffix(".pdf") ? .pdf : .url)
        self.urlString = urlString
        self.title = title
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, urlString, title, createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.urlString = try container.decode(String.self, forKey: .urlString)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        if let decodedKind = try container.decodeIfPresent(ShareExtensionPayloadKind.self, forKey: .kind) {
            self.kind = decodedKind
        } else {
            self.kind = urlString.lowercased().hasSuffix(".pdf") ? .pdf : .url
        }
    }
}

/// Shared App Group inbox/queue and URL-scheme parsing utilities between the iOS Share Extension and host app.
public enum ShareExtensionHandoff {
    public static let defaultAppGroupIdentifier = "group.com.r4m335.SwiftDownloadEngine"
    public static let customURLScheme = "swiftdownloadengine"
    public static let pendingPayloadsDefaultsKey = "SwiftDownloadEngine.ShareExtension.PendingPayloads"
    public static let queueDirectoryName = "SharedInbox"
    public static let pdfInboxDirectoryName = "SharedPDFInbox"
    public static let queueFileName = "ShareExtensionQueue.json"

    /// Builds a deep-link URL (`swiftdownloadengine://download?url=...`)
    /// for handing a shared link to the host app.
    public static func makeHandoffURL(for targetURL: URL) -> URL? {
        let scheme = targetURL.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return nil }
        var components = URLComponents()
        components.scheme = customURLScheme
        components.host = "download"
        components.queryItems = [URLQueryItem(name: "url", value: targetURL.absoluteString)]
        return components.url
    }

    /// Resolves the App Group container URL without falling back to `temporaryDirectory`.
    public static func appGroupContainerURL(
        appGroupIdentifier: String = defaultAppGroupIdentifier,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let containerURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            throw ShareExtensionHandoffError.appGroupContainerUnavailable(appGroupIdentifier)
        }
        return containerURL
    }

    /// Shared App Group directory for the coordinated Share Extension queue JSON file.
    public static func sharedQueueFileURL(
        appGroupIdentifier: String = defaultAppGroupIdentifier,
        fileManager: FileManager = .default
    ) throws -> URL {
        let base = try appGroupContainerURL(appGroupIdentifier: appGroupIdentifier, fileManager: fileManager)
        let queueDir = base.appendingPathComponent(queueDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: queueDir, withIntermediateDirectories: true)
        return queueDir.appendingPathComponent(queueFileName)
    }

    /// Shared App Group directory used by the Share Extension to persist copied PDF attachments
    /// so ownership survives after the extension terminates.
    public static func sharedPDFInboxDirectory(
        appGroupIdentifier: String = defaultAppGroupIdentifier,
        fileManager: FileManager = .default
    ) -> URL {
        let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
            ?? fileManager.temporaryDirectory
        let inbox = base.appendingPathComponent(pdfInboxDirectoryName, isDirectory: true)
        if !fileManager.fileExists(atPath: inbox.path) {
            try? fileManager.createDirectory(at: inbox, withIntermediateDirectories: true)
        }
        return inbox
    }

    /// Strict throwing variant that never silently falls back to `temporaryDirectory`.
    public static func requireSharedPDFInboxDirectory(
        appGroupIdentifier: String = defaultAppGroupIdentifier,
        fileManager: FileManager = .default
    ) throws -> URL {
        let base = try appGroupContainerURL(appGroupIdentifier: appGroupIdentifier, fileManager: fileManager)
        let inbox = base.appendingPathComponent(pdfInboxDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: inbox, withIntermediateDirectories: true)
        return inbox
    }

    /// Builds a deep-link URL (`swiftdownloadengine://open-pdf?path=...&title=...`) for a shared PDF file.
    public static func makePDFHandoffURL(for fileURL: URL, title: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = customURLScheme
        components.host = "open-pdf"
        var items = [URLQueryItem(name: "path", value: fileURL.path)]
        if let title, !title.isEmpty {
            items.append(URLQueryItem(name: "title", value: title))
        }
        components.queryItems = items
        return components.url
    }

    /// Parses an incoming URL from `.onOpenURL` (`swiftdownloadengine://...`, `http(s)://...`, or `.pdf` file URL).
    public static func parseIncomingURL(_ incomingURL: URL) -> ShareExtensionIncomingAction? {
        if incomingURL.isFileURL {
            let ext = incomingURL.pathExtension.lowercased()
            if ext == "pdf" {
                return .pdfFile(incomingURL, title: incomingURL.lastPathComponent)
            }
        }
        let scheme = incomingURL.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            return .httpDownload(incomingURL)
        }
        guard scheme == customURLScheme,
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = components.host?.lowercased() ?? ""
        if host == "open-pdf",
           let path = components.queryItems?.first(where: { $0.name == "path" })?.value,
           !path.isEmpty {
            let title = components.queryItems?.first(where: { $0.name == "title" })?.value
            return .pdfFile(URL(fileURLWithPath: path), title: title)
        }

        if host == "download",
           let rawTarget = components.queryItems?.first(where: { $0.name == "url" })?.value,
           let targetURL = URL(string: rawTarget),
           let targetScheme = targetURL.scheme?.lowercased(),
           targetScheme == "http" || targetScheme == "https" {
            return .httpDownload(targetURL)
        }

        return nil
    }

    // MARK: - Coordinated App Group File Queue (Safe for Simultaneous Extension & App Access)

    public static func enqueuePayload(
        _ payload: ShareExtensionPayload,
        in queueFileURL: URL
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: queueFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: queueFileURL, options: .forMerging, error: &coordinationError) { url in
            do {
                var current = decodeQueue(at: url)
                let isDuplicate = current.contains {
                    $0.kind == payload.kind &&
                    $0.urlString.caseInsensitiveCompare(payload.urlString) == .orderedSame
                }
                guard !isDuplicate else { return }
                current.append(payload)
                let data = try makeEncoder().encode(current)
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    public static func readQueuedPayloads(from queueFileURL: URL) -> [ShareExtensionPayload] {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: [ShareExtensionPayload] = []

        coordinator.coordinate(readingItemAt: queueFileURL, options: [], error: &coordinationError) { url in
            result = decodeQueue(at: url)
        }
        return result
    }

    /// Removes a single entry only after the host app has successfully imported it.
    public static func markPayloadProcessed(
        id: String,
        in queueFileURL: URL
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: queueFileURL, options: .forReplacing, error: &coordinationError) { url in
            do {
                let current = decodeQueue(at: url)
                let remaining = current.filter { $0.id != id }
                guard remaining.count != current.count else { return }
                let data = try makeEncoder().encode(remaining)
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decodeQueue(at url: URL) -> [ShareExtensionPayload] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([ShareExtensionPayload].self, from: data) {
            return decoded
        }
        return (try? JSONDecoder().decode([ShareExtensionPayload].self, from: data)) ?? []
    }

    // MARK: - Legacy UserDefaults Queue (Kept for Backward Compatibility)

    /// Returns the shared App Group `UserDefaults` when available, falling back to `.standard`.
    public static func sharedDefaults(appGroupIdentifier: String = defaultAppGroupIdentifier) -> UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    /// Appends a shared payload to the pending queue in `UserDefaults` (deduplicated).
    public static func enqueuePendingPayload(
        _ payload: ShareExtensionPayload,
        defaults: UserDefaults = sharedDefaults()
    ) {
        var current = readPendingPayloads(defaults: defaults)
        guard !current.contains(where: {
            $0.kind == payload.kind &&
            $0.urlString.caseInsensitiveCompare(payload.urlString) == .orderedSame
        }) else { return }
        current.append(payload)
        if let data = tryLogged({ try JSONEncoder().encode(current) }) {
            defaults.set(data, forKey: pendingPayloadsDefaultsKey)
        }
    }

    /// Reads and clears all pending payloads queued by the Share Extension in `UserDefaults`.
    public static func consumePendingPayloads(defaults: UserDefaults = sharedDefaults()) -> [ShareExtensionPayload] {
        let payloads = readPendingPayloads(defaults: defaults)
        if !payloads.isEmpty {
            defaults.removeObject(forKey: pendingPayloadsDefaultsKey)
        }
        return payloads
    }

    private static func readPendingPayloads(defaults: UserDefaults) -> [ShareExtensionPayload] {
        guard let data = defaults.data(forKey: pendingPayloadsDefaultsKey),
              let decoded = tryLogged({ try JSONDecoder().decode([ShareExtensionPayload].self, from: data) }) else {
            return []
        }
        return decoded
    }
}

public extension Notification.Name {
    static let sdeOpenPDFInBrowserTab = Notification.Name("SDEOpenPDFInBrowserTab")
}
