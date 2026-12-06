import Foundation

/// Destination category for deep-linking from Settings search results.
public enum SettingsSearchDestination: String, CaseIterable, Sendable {
    case downloader
    case torrent
    case browser
    case mediaPlayer
    case interfaceAndNotifications
    case about
    case privacy
    case licenses
    case terms
    case takedown
}

/// Searchable entry representing a settings section or row across root and sub-settings screens.
public struct SettingsSearchItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let section: String
    public let title: String
    public let subtitle: String
    public let icon: String
    public let keywords: [String]
    public let destination: SettingsSearchDestination

    public init(
        id: String,
        section: String,
        title: String,
        subtitle: String,
        icon: String,
        keywords: [String] = [],
        destination: SettingsSearchDestination
    ) {
        self.id = id
        self.section = section
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.keywords = keywords
        self.destination = destination
    }

    public func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let q = trimmed.lowercased()
        if title.lowercased().contains(q) ||
           subtitle.lowercased().contains(q) ||
           section.lowercased().contains(q) {
            return true
        }
        return keywords.contains { $0.lowercased().contains(q) }
    }
}

/// Grouped search results for a settings section.
public struct SettingsSearchSectionGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let sectionTitle: String
    public let items: [SettingsSearchItem]

    public init(sectionTitle: String, items: [SettingsSearchItem]) {
        self.id = sectionTitle
        self.sectionTitle = sectionTitle
        self.items = items
    }
}

/// Central catalog and filter engine for searching settings sections and rows.
public enum SettingsSearchIndex: Sendable {
    public static let allItems: [SettingsSearchItem] = [
        // Downloader Settings
        SettingsSearchItem(
            id: "dl.concurrency",
            section: "Downloader",
            title: "HTTP Queue Concurrency",
            subtitle: "Max concurrent HTTP downloads, per-host limits & retries",
            icon: "arrow.down.circle.fill",
            keywords: ["concurrent", "threads", "timeout", "user agent", "retry"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.network",
            section: "Downloader",
            title: "Network Rules & Proxy",
            subtitle: "Cellular data, metered networks, low power mode & HTTP proxy",
            icon: "network",
            keywords: ["cellular", "wifi", "proxy", "host", "port", "low power"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.rename",
            section: "Downloader",
            title: "Rename Templates & Duplicate Naming",
            subtitle: "Pattern-based filenames ({title}-{resolution}-{domain}) & conflict rules",
            icon: "textformat",
            keywords: ["rename", "template", "pattern", "title", "resolution", "domain", "duplicate"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.bandwidth",
            section: "Downloader",
            title: "Global Speed Limit",
            subtitle: "Bandwidth throttling in KB/s for HTTP downloads",
            icon: "speedometer",
            keywords: ["speed", "limit", "bandwidth", "throttle"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.torrent",
            section: "Downloader",
            title: "BitTorrent Queueing, Ports & Encryption",
            subtitle: "Max active torrents, priority, upload limit & protocol encryption policy",
            icon: "lock.shield",
            keywords: ["torrent", "encryption", "disabled", "enabled", "forced", "ports", "seeding", "ratio"],
            destination: .torrent
        ),
        SettingsSearchItem(
            id: "dl.ipfilter",
            section: "Downloader",
            title: "IP Blocklist (.dat / .p2p)",
            subtitle: "Refuse listed BitTorrent peer addresses and refresh from URL",
            icon: "hand.raised.fill",
            keywords: ["ip", "filter", "blocklist", "dat", "p2p", "peers"],
            destination: .torrent
        ),
        SettingsSearchItem(
            id: "torrent.trackers",
            section: "Downloader",
            title: "Custom Trackers",
            subtitle: "Automatically add custom tracker URLs to every new torrent download",
            icon: "antenna.radiowaves.left.and.right",
            keywords: ["tracker", "trackers", "announce", "udp", "torrent", "custom"],
            destination: .torrent
        ),
        SettingsSearchItem(
            id: "dl.storage",
            section: "Downloader",
            title: "Storage, Categories & Auto-Move",
            subtitle: "Automatic categorization, custom folders & auto-move on completion",
            icon: "folder.badge.gearshape",
            keywords: ["folder", "category", "auto-move", "organize", "directory"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.scheduler",
            section: "Downloader",
            title: "Download Scheduler",
            subtitle: "Quiet hours, weekdays & Wi-Fi-only scheduled downloads",
            icon: "calendar.badge.clock",
            keywords: ["schedule", "timer", "hours", "weekdays"],
            destination: .downloader
        ),
        SettingsSearchItem(
            id: "dl.keychain",
            section: "Downloader",
            title: "Keychain Credentials & Queue Backup",
            subtitle: "Saved server authentication, export/import queue & diagnostics",
            icon: "key.fill",
            keywords: ["keychain", "password", "auth", "backup", "export", "import", "diagnostics"],
            destination: .downloader
        ),

        // Browser Settings
        SettingsSearchItem(
            id: "br.search",
            section: "Browser",
            title: "Search Engine & Homepage",
            subtitle: "Default search provider, custom search engines & tab restoration",
            icon: "magnifyingglass",
            keywords: ["search", "duckduckgo", "google", "homepage", "tabs"],
            destination: .browser
        ),
        SettingsSearchItem(
            id: "br.shields",
            section: "Browser",
            title: "Privacy Shields & Ad Blocker",
            subtitle: "YouTube & web ad blocking, tracker protection, cookies, popup & redirect rules",
            icon: "shield.lefthalf.filled",
            keywords: ["adblock", "youtube", "tracker", "cookie", "popup", "whitelist", "redirect", "blocklist", "allowlist"],
            destination: .browser
        ),
        SettingsSearchItem(
            id: "br.reader",
            section: "Browser",
            title: "Reader Mode & Media Sniffer",
            subtitle: "Reader theme, font size & sniffed media extensions",
            icon: "doc.plaintext",
            keywords: ["reader", "theme", "font", "sniffer", "grabber"],
            destination: .browser
        ),

        // Media Player Settings
        SettingsSearchItem(
            id: "mp.playback",
            section: "Media Player",
            title: "Media Player Controls",
            subtitle: "Playback speed, aspect ratio, subtitles, audio, gestures & orientation",
            icon: "play.tv.fill",
            keywords: ["vlc", "playback", "speed", "subtitle", "gesture", "aspect", "orientation"],
            destination: .mediaPlayer
        ),

        // Interface & Notifications
        SettingsSearchItem(
            id: "ui.compact",
            section: "Interface & Notifications",
            title: "Compact Download Cards",
            subtitle: "Use compact row density in the Downloads list",
            icon: "rectangle.grid.1x2",
            keywords: ["compact", "cards", "layout"],
            destination: .interfaceAndNotifications
        ),
        SettingsSearchItem(
            id: "ui.grid",
            section: "Interface & Notifications",
            title: "Media Library Grid Layout",
            subtitle: "Display Files & Media items in a grid instead of a list",
            icon: "square.grid.2x2",
            keywords: ["grid", "files", "media", "layout"],
            destination: .interfaceAndNotifications
        ),
        SettingsSearchItem(
            id: "ui.notifications",
            section: "Interface & Notifications",
            title: "Transfer Notifications",
            subtitle: "Completed, failed, BitTorrent & lifecycle transition alerts",
            icon: "bell.badge",
            keywords: ["notification", "alert", "banner", "completed", "failed"],
            destination: .interfaceAndNotifications
        ),

        // About & System
        SettingsSearchItem(
            id: "sys.about",
            section: "About & System",
            title: "About",
            subtitle: "Application version, engine details & build info",
            icon: "info.circle.fill",
            keywords: ["version", "about", "engine", "schema"],
            destination: .about
        ),
        SettingsSearchItem(
            id: "sys.privacy",
            section: "About & System",
            title: "App Privacy & Policy",
            subtitle: "Nutrition label, zero tracking & Privacy Manifest",
            icon: "hand.raised.shield.fill",
            keywords: ["privacy", "manifest", "tracking"],
            destination: .privacy
        ),
        SettingsSearchItem(
            id: "sys.licenses",
            section: "About & System",
            title: "Open Source Licenses",
            subtitle: "Third-party attributions, MIT, BSD, Boost, UnRAR & LGPL notices",
            icon: "doc.text.fill",
            keywords: ["license", "mit", "bsd", "lgpl", "unrar", "vlckit", "libtorrent"],
            destination: .licenses
        ),
        SettingsSearchItem(
            id: "sys.terms",
            section: "About & System",
            title: "Terms of Use",
            subtitle: "Acceptable use, content policy & disclaimers",
            icon: "doc.plaintext.fill",
            keywords: ["terms", "legal", "policy", "disclaimer"],
            destination: .terms
        ),
        SettingsSearchItem(
            id: "sys.takedown",
            section: "About & System",
            title: "Takedown & Contact",
            subtitle: "Content policy, DMCA notices & legal contact address",
            icon: "envelope.badge.shield.half.filled",
            keywords: ["takedown", "dmca", "abuse", "contact", "email", "legal"],
            destination: .takedown
        )
    ]

    /// Filters `allItems` by `query` and groups matching items by section.
    public static func groupedResults(for query: String) -> [SettingsSearchSectionGroup] {
        let filtered = allItems.filter { $0.matches(query) }
        var order: [String] = []
        var bySection: [String: [SettingsSearchItem]] = [:]
        for item in filtered {
            if bySection[item.section] == nil {
                order.append(item.section)
                bySection[item.section] = []
            }
            bySection[item.section]?.append(item)
        }
        return order.map { SettingsSearchSectionGroup(sectionTitle: $0, items: bySection[$0] ?? []) }
    }
}
