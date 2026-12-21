import Foundation

public enum BrowserWebsiteDisplayMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case mobile
    case desktop

    public var id: String { rawValue }
}

public struct WebsiteDisplayPreference: Codable, Equatable, Identifiable, Sendable {
    public let domain: String
    public let displayMode: BrowserWebsiteDisplayMode
    public let createdAt: Date
    public let updatedAt: Date

    public var id: String { domain }

    public init(
        domain: String,
        displayMode: BrowserWebsiteDisplayMode,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.domain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        self.displayMode = displayMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum WebsiteDisplayPreferenceStore {
    public static func domainKey(for url: URL) -> String? {
        guard let host = url.host else { return nil }
        return domainKey(forHost: host)
    }

    public static func domainKey(forHost host: String) -> String? {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !normalizedHost.isEmpty else { return nil }
        return PublicSuffixList.registrableDomain(for: normalizedHost)
    }

    public static func preference(
        for url: URL,
        in preferences: [WebsiteDisplayPreference]
    ) -> WebsiteDisplayPreference? {
        guard let domain = domainKey(for: url) else { return nil }
        return normalized(preferences).first(where: { $0.domain == domain })
    }

    @discardableResult
    public static func setPreference(
        for url: URL,
        mode: BrowserWebsiteDisplayMode,
        in preferences: inout [WebsiteDisplayPreference]
    ) -> String? {
        guard let domain = domainKey(for: url) else { return nil }
        let existing = normalized(preferences).first(where: { $0.domain == domain })
        let now = Date()
        let preference = WebsiteDisplayPreference(
            domain: domain,
            displayMode: mode,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        preferences = normalized(preferences.filter { $0.domain != domain } + [preference])
        return domain
    }

    @discardableResult
    public static func clearPreference(
        for url: URL,
        in preferences: inout [WebsiteDisplayPreference]
    ) -> String? {
        guard let domain = domainKey(for: url) else { return nil }
        preferences.removeAll { $0.domain == domain }
        return domain
    }

    public static func normalized(_ preferences: [WebsiteDisplayPreference]) -> [WebsiteDisplayPreference] {
        var byDomain: [String: WebsiteDisplayPreference] = [:]
        for preference in preferences {
            guard let domain = domainKey(forHost: preference.domain) else { continue }
            let normalizedPreference = WebsiteDisplayPreference(
                domain: domain,
                displayMode: preference.displayMode,
                createdAt: preference.createdAt,
                updatedAt: preference.updatedAt
            )
            if let current = byDomain[domain], current.updatedAt > normalizedPreference.updatedAt {
                continue
            }
            byDomain[domain] = normalizedPreference
        }
        return byDomain.values.sorted { $0.domain < $1.domain }
    }
}

public enum BrowserDisplayModeManager {
    public static func effectiveMode(
        for url: URL,
        settings: AppSettings,
        temporaryOverride: BrowserWebsiteDisplayMode? = nil
    ) -> BrowserWebsiteDisplayMode {
        temporaryOverride
            ?? WebsiteDisplayPreferenceStore.preference(for: url, in: settings.websiteDisplayPreferences)?.displayMode
            ?? settings.defaultWebsiteDisplayMode
    }
}

public extension Notification.Name {
    static let sdeBrowserWebsiteDisplaySettingsChanged = Notification.Name(
        "SDEBrowserWebsiteDisplaySettingsChanged"
    )
}
