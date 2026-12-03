import Foundation

/// Action parsed from an incoming URL scheme or Share Extension handoff.
public enum ShareExtensionIncomingAction: Equatable, Sendable {
    case httpDownload(URL)
    case magnet(String)
    case torrentFile(URL)
}

/// Codable payload written by the iOS Share Extension into the shared App Group container.
public struct ShareExtensionPayload: Codable, Equatable, Sendable {
    public let id: String
    public let urlString: String
    public let title: String?
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        urlString: String,
        title: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.urlString = urlString
        self.title = title
        self.createdAt = createdAt
    }
}

/// Shared URL-scheme and App Group handoff utilities between the iOS Share Extension and the host app.
public enum ShareExtensionHandoff {
    public static let defaultAppGroupIdentifier = "group.com.r4m335.SwiftDownloadEngine"
    public static let customURLScheme = "swiftdownloadengine"
    public static let pendingPayloadsDefaultsKey = "SwiftDownloadEngine.ShareExtension.PendingPayloads"

    /// Builds a deep-link URL (`swiftdownloadengine://download?url=...` or `swiftdownloadengine://magnet?uri=...`)
    /// for handing a shared link or magnet URI to the host app.
    public static func makeHandoffURL(for targetURL: URL) -> URL? {
        let scheme = targetURL.scheme?.lowercased() ?? ""
        if scheme == "magnet" {
            var components = URLComponents()
            components.scheme = customURLScheme
            components.host = "magnet"
            components.queryItems = [URLQueryItem(name: "uri", value: targetURL.absoluteString)]
            return components.url
        }
        guard scheme == "http" || scheme == "https" else { return nil }
        var components = URLComponents()
        components.scheme = customURLScheme
        components.host = "download"
        components.queryItems = [URLQueryItem(name: "url", value: targetURL.absoluteString)]
        return components.url
    }

    /// Parses an incoming URL from `.onOpenURL` (`swiftdownloadengine://...`, `magnet:?...`, `http(s)://...`, or `.torrent` file URL).
    public static func parseIncomingURL(_ incomingURL: URL) -> ShareExtensionIncomingAction? {
        if incomingURL.isFileURL, incomingURL.pathExtension.lowercased() == "torrent" {
            return .torrentFile(incomingURL)
        }
        let scheme = incomingURL.scheme?.lowercased() ?? ""
        if scheme == "magnet" {
            return .magnet(incomingURL.absoluteString)
        }
        if scheme == "http" || scheme == "https" {
            return .httpDownload(incomingURL)
        }
        guard scheme == customURLScheme,
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = components.host?.lowercased() ?? ""
        if host == "magnet",
           let rawMagnet = components.queryItems?.first(where: { $0.name == "uri" })?.value,
           rawMagnet.lowercased().hasPrefix("magnet:?") {
            return .magnet(rawMagnet)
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

    /// Returns the shared App Group `UserDefaults` when available, falling back to `.standard`.
    public static func sharedDefaults(appGroupIdentifier: String = defaultAppGroupIdentifier) -> UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    /// Appends a shared payload to the pending queue in `UserDefaults`.
    public static func enqueuePendingPayload(
        _ payload: ShareExtensionPayload,
        defaults: UserDefaults = sharedDefaults()
    ) {
        var current = readPendingPayloads(defaults: defaults)
        current.append(payload)
        if let data = tryLogged({ try JSONEncoder().encode(current) }) {
            defaults.set(data, forKey: pendingPayloadsDefaultsKey)
        }
    }

    /// Reads and clears all pending payloads queued by the Share Extension.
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
