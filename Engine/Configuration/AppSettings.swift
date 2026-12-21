import Foundation
#if canImport(CFNetwork)
import CFNetwork
#endif

/// User-selectable sort order for download listings (HTTP and BitTorrent transfers).
public enum DownloadSortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case dateAddedDesc = "dateAddedDesc"
    case dateAddedAsc = "dateAddedAsc"
    case nameAsc = "nameAsc"
    case sizeDesc = "sizeDesc"
    case progressDesc = "progressDesc"
    case speedDesc = "speedDesc"
    case durationDesc = "durationDesc"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dateAddedDesc:
            return "Date Added — Newest First"
        case .dateAddedAsc:
            return "Date Added — Oldest First"
        case .nameAsc:
            return "Name — A to Z"
        case .sizeDesc:
            return "Size — Largest First"
        case .progressDesc:
            return "Progress — Highest First"
        case .speedDesc:
            return "Speed — Fastest First"
        case .durationDesc:
            return "Duration / ETA — Longest First"
        }
    }
}

/// User-selectable grouping option for download listings.
public enum DownloadGroupingOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "none"
    case type = "type"
    case status = "status"
    case dateAdded = "dateAdded"
    case fileSize = "fileSize"
    case domain = "domain"
    case format = "format"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "No Grouping"
        case .type: return "Type"
        case .status: return "Status"
        case .dateAdded: return "Date Added"
        case .fileSize: return "File Size"
        case .domain: return "Domain"
        case .format: return "Format"
        }
    }
}

/// User-configurable cookie blocking policy (Milestone B.2).
public enum BrowserCookiePolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case allowAll = "allowAll"
    case blockThirdParty = "blockThirdParty"
    case blockAll = "blockAll"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allowAll:
            return "Allow All Cookies"
        case .blockThirdParty:
            return "Block Third-Party Cookies (Recommended)"
        case .blockAll:
            return "Block All Cookies"
        }
    }
}

/// Color themes available for Safari-style Reader Mode (Milestone B.3).
public enum BrowserReaderTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case light = "light"
    case sepia = "sepia"
    case gray = "gray"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .sepia: return "Sepia"
        case .gray: return "Gray"
        case .dark: return "Dark"
        }
    }
}

/// Font families available for Safari-style Reader Mode (Milestone B.3).
public enum BrowserReaderFontFamily: String, CaseIterable, Identifiable, Codable, Sendable {
    case serif = "serif"
    case sansSerif = "sansSerif"
    case monospace = "monospace"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .serif: return "Serif (Georgia / New York)"
        case .sansSerif: return "Sans-Serif (System / SF)"
        case .monospace: return "Monospace (SF Mono / Menlo)"
        }
    }
}

/// Codable user-facing preferences stored in UserDefaults (@AppStorage).
/// Features a `version` field for seamless migrations across app updates.
public struct AppSettings: Codable, Sendable, Equatable, SchemaVersioned {
    public static let currentVersion: Int = 12
    public static var currentSchemaVersion: Int { currentVersion }
    public static let userDefaultsKey = "com.r4m335.DownloadEngineKit.AppSettings"

    public var version: Int
    public var schemaVersion: Int { version }
    public var maxConcurrentDownloads: Int
    public var maxGlobalRequests: Int
    public var maxRequestsPerHost: Int
    public var defaultDownloadThreadCount: Int
    public var defaultHTTPDownloadPriority: DownloadPriority
    public var timeoutSeconds: Int
    public var customUserAgent: String?
    public var maxRetryAttempts: Int
    public var duplicateNamingRule: DuplicateNamingRule
    public var enableRenameTemplate: Bool
    public var renameTemplate: String
    public var allowCellular: Bool
    public var allowExpensiveNetwork: Bool
    public var allowConstrainedNetwork: Bool
    public var throttleOnLowPowerMode: Bool
    public var enableGlobalSpeedLimit: Bool
    public var globalSpeedLimitKBps: Int
    public var globalBandwidthLimitBytes: Int64?
    public var maxConcurrentTorrents: Int
    public var defaultTorrentPriority: TorrentPriority
    public var enableTorrentUploadLimit: Bool
    public var torrentUploadLimitKBps: Int
    public var torrentEncryptionPolicy: TorrentEncryptionPolicy
    public var ipFilterEnabled: Bool
    public var ipFilterURL: String
    public var seedingMode: SeedingMode
    public var targetRatio: Double
    public var targetDurationMinutes: Int

    // Browser Shields & Content Blocking (Phase 3 Milestone 3.2 & Workstream B Milestone B.2)
    public var isAdBlockerEnabled: Bool
    public var isTrackerBlockerEnabled: Bool
    public var isAnnoyanceBlockerEnabled: Bool
    public var cookiePolicy: BrowserCookiePolicy
    public var isPopupBlockerEnabled: Bool
    public var adBlockerWhitelistedDomains: [String]
    public var redirectBlockedDomains: [String]
    public var redirectAllowedDomains: [String]
    public var hasCompletedOnboarding: Bool

    // Download File Categorization & Routing (Phase 3 Milestone 3.3)
    public var isAutomaticCategorizationEnabled: Bool
    public var autoMoveOnCompletion: Bool
    public var categoryFolderMappings: [String: String]
    public var customFolders: [String]
    public var defaultAutoMoveFolder: String?
    public var defaultDownloadDirectoryBookmark: Data?

    // Interactive Download Sorting & Grouping (Phase 4 Milestone 4.4)
    public var downloadSortOrder: DownloadSortOrder
    public var downloadGroupingOption: DownloadGroupingOption
    public var notificationPolicy: DownloadNotificationPolicy

    // Browser Search Engine & Navigation (Workstream B Milestone B.1 & Custom Search Engines)
    public var browserSearchEngine: BrowserSearchEngine
    public var customSearchEngines: [CustomSearchEngine]
    public var activeSearchEngineID: String

    // Browser Navigation & Reader Experience (Workstream B Milestone B.3)
    public var browserHomepage: String
    public var restoreTabsOnLaunch: Bool
    public var defaultWebsiteDisplayMode: BrowserWebsiteDisplayMode
    public var websiteDisplayPreferences: [WebsiteDisplayPreference]
    public var readerTheme: BrowserReaderTheme
    public var readerFontFamily: BrowserReaderFontFamily
    public var readerFontSize: Double

    // Per-host concurrency & HTTP/HTTPS Proxy
    public var maxConcurrentDownloadsPerHost: Int
    public var proxyEnabled: Bool
    public var proxyHost: String
    public var proxyPort: Int
    public var proxyProtocol: ProxyProtocol
    public var defaultHTTPTransportPolicy: HTTPTransportPolicy
    public var pauseOnLowBattery: Bool
    public var enableBatchAndPatternDownloads: Bool
    public var enableTorrentDownloads: Bool
    public var enableResourceGrabber: Bool
    public var customTorrentTrackers: [String]

    public static let `default` = AppSettings(
        version: currentVersion,
        maxConcurrentDownloads: 3,
        maxGlobalRequests: 12,
        maxRequestsPerHost: 8,
        defaultDownloadThreadCount: 6,
        defaultHTTPDownloadPriority: .normal,
        timeoutSeconds: 30,
        customUserAgent: nil,
        maxRetryAttempts: 3,
        duplicateNamingRule: .autoRename,
        enableRenameTemplate: false,
        renameTemplate: DownloadRenameTemplate.defaultTemplate,
        allowCellular: true,
        allowExpensiveNetwork: true,
        allowConstrainedNetwork: false,
        throttleOnLowPowerMode: true,
        enableGlobalSpeedLimit: false,
        globalSpeedLimitKBps: 2048,
        globalBandwidthLimitBytes: nil,
        maxConcurrentTorrents: 3,
        defaultTorrentPriority: .normal,
        enableTorrentUploadLimit: false,
        torrentUploadLimitKBps: 512,
        torrentEncryptionPolicy: .enabled,
        ipFilterEnabled: false,
        ipFilterURL: "",
        seedingMode: .ratio,
        targetRatio: 1.0,
        targetDurationMinutes: 60,
        isAdBlockerEnabled: true,
        isTrackerBlockerEnabled: true,
        isAnnoyanceBlockerEnabled: true,
        cookiePolicy: .blockThirdParty,
        isPopupBlockerEnabled: true,
        adBlockerWhitelistedDomains: [],
        redirectBlockedDomains: [],
        redirectAllowedDomains: [],
        hasCompletedOnboarding: false,
        isAutomaticCategorizationEnabled: true,
        autoMoveOnCompletion: false,
        categoryFolderMappings: [:],
        customFolders: [],
        defaultAutoMoveFolder: nil,
        defaultDownloadDirectoryBookmark: nil,
        downloadSortOrder: .dateAddedDesc,
        downloadGroupingOption: .none,
        notificationPolicy: DownloadNotificationPolicy(),
        browserSearchEngine: .duckDuckGo,
        customSearchEngines: [],
        activeSearchEngineID: BrowserSearchEngine.duckDuckGo.rawValue,
        browserHomepage: "https://duckduckgo.com",
        restoreTabsOnLaunch: true,
        defaultWebsiteDisplayMode: .mobile,
        websiteDisplayPreferences: [],
        readerTheme: .light,
        readerFontFamily: .serif,
        readerFontSize: 18.0,
        maxConcurrentDownloadsPerHost: 2,
        proxyEnabled: false,
        proxyHost: "",
        proxyPort: 8080,
        proxyProtocol: .http,
        defaultHTTPTransportPolicy: .foreground,
        pauseOnLowBattery: false,
        enableBatchAndPatternDownloads: false,
        enableTorrentDownloads: true,
        enableResourceGrabber: true,
        customTorrentTrackers: []
    )

    public init(
        version: Int = currentVersion,
        maxConcurrentDownloads: Int = 3,
        maxGlobalRequests: Int = 12,
        maxRequestsPerHost: Int = 8,
        defaultDownloadThreadCount: Int = 6,
        defaultHTTPDownloadPriority: DownloadPriority = .normal,
        timeoutSeconds: Int = 30,
        customUserAgent: String? = nil,
        maxRetryAttempts: Int = 3,
        duplicateNamingRule: DuplicateNamingRule = .autoRename,
        enableRenameTemplate: Bool = false,
        renameTemplate: String = DownloadRenameTemplate.defaultTemplate,
        allowCellular: Bool = true,
        allowExpensiveNetwork: Bool = true,
        allowConstrainedNetwork: Bool = false,
        throttleOnLowPowerMode: Bool = true,
        enableGlobalSpeedLimit: Bool = false,
        globalSpeedLimitKBps: Int = 2048,
        globalBandwidthLimitBytes: Int64? = nil,
        maxConcurrentTorrents: Int = 3,
        defaultTorrentPriority: TorrentPriority = .normal,
        enableTorrentUploadLimit: Bool = false,
        torrentUploadLimitKBps: Int = 512,
        torrentEncryptionPolicy: TorrentEncryptionPolicy = .enabled,
        ipFilterEnabled: Bool = false,
        ipFilterURL: String = "",
        seedingMode: SeedingMode = .ratio,
        targetRatio: Double = 1.0,
        targetDurationMinutes: Int = 60,
        isAdBlockerEnabled: Bool = true,
        isTrackerBlockerEnabled: Bool = true,
        isAnnoyanceBlockerEnabled: Bool = true,
        cookiePolicy: BrowserCookiePolicy = .blockThirdParty,
        isPopupBlockerEnabled: Bool = true,
        adBlockerWhitelistedDomains: [String] = [],
        redirectBlockedDomains: [String] = [],
        redirectAllowedDomains: [String] = [],
        hasCompletedOnboarding: Bool = false,
        isAutomaticCategorizationEnabled: Bool = true,
        autoMoveOnCompletion: Bool = false,
        categoryFolderMappings: [String: String] = [:],
        customFolders: [String] = [],
        defaultAutoMoveFolder: String? = nil,
        defaultDownloadDirectoryBookmark: Data? = nil,
        downloadSortOrder: DownloadSortOrder = .dateAddedDesc,
        downloadGroupingOption: DownloadGroupingOption = .none,
        notificationPolicy: DownloadNotificationPolicy = DownloadNotificationPolicy(),
        browserSearchEngine: BrowserSearchEngine = .duckDuckGo,
        customSearchEngines: [CustomSearchEngine] = [],
        activeSearchEngineID: String? = nil,
        browserHomepage: String = "https://duckduckgo.com",
        restoreTabsOnLaunch: Bool = true,
        defaultWebsiteDisplayMode: BrowserWebsiteDisplayMode = .mobile,
        websiteDisplayPreferences: [WebsiteDisplayPreference] = [],
        readerTheme: BrowserReaderTheme = .light,
        readerFontFamily: BrowserReaderFontFamily = .serif,
        readerFontSize: Double = 18.0,
        maxConcurrentDownloadsPerHost: Int = 2,
        proxyEnabled: Bool = false,
        proxyHost: String = "",
        proxyPort: Int = 8080,
        proxyProtocol: ProxyProtocol = .http,
        defaultHTTPTransportPolicy: HTTPTransportPolicy = .foreground,
        pauseOnLowBattery: Bool = false,
        enableBatchAndPatternDownloads: Bool = false,
        enableTorrentDownloads: Bool = true,
        enableResourceGrabber: Bool = true,
        customTorrentTrackers: [String] = []
    ) {
        self.version = version
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maxGlobalRequests = max(1, maxGlobalRequests)
        self.maxRequestsPerHost = max(1, maxRequestsPerHost)
        self.defaultDownloadThreadCount = max(1, min(32, defaultDownloadThreadCount))
        self.defaultHTTPDownloadPriority = defaultHTTPDownloadPriority
        self.timeoutSeconds = max(5, timeoutSeconds)
        self.customUserAgent = customUserAgent
        self.maxRetryAttempts = max(0, maxRetryAttempts)
        self.duplicateNamingRule = duplicateNamingRule
        self.enableRenameTemplate = enableRenameTemplate
        self.renameTemplate = renameTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? DownloadRenameTemplate.defaultTemplate
            : renameTemplate
        self.allowCellular = allowCellular
        self.allowExpensiveNetwork = allowExpensiveNetwork
        self.allowConstrainedNetwork = allowConstrainedNetwork
        self.throttleOnLowPowerMode = throttleOnLowPowerMode
        self.enableGlobalSpeedLimit = enableGlobalSpeedLimit
        self.globalSpeedLimitKBps = max(64, globalSpeedLimitKBps)
        self.globalBandwidthLimitBytes = globalBandwidthLimitBytes
        self.maxConcurrentTorrents = max(1, maxConcurrentTorrents)
        self.defaultTorrentPriority = defaultTorrentPriority
        self.enableTorrentUploadLimit = enableTorrentUploadLimit
        self.torrentUploadLimitKBps = max(16, torrentUploadLimitKBps)
        self.torrentEncryptionPolicy = torrentEncryptionPolicy
        self.ipFilterEnabled = ipFilterEnabled
        self.ipFilterURL = ipFilterURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.seedingMode = seedingMode
        self.targetRatio = targetRatio
        self.targetDurationMinutes = targetDurationMinutes
        self.isAdBlockerEnabled = isAdBlockerEnabled
        self.isTrackerBlockerEnabled = isTrackerBlockerEnabled
        self.isAnnoyanceBlockerEnabled = isAnnoyanceBlockerEnabled
        self.cookiePolicy = cookiePolicy
        self.isPopupBlockerEnabled = isPopupBlockerEnabled
        self.adBlockerWhitelistedDomains = adBlockerWhitelistedDomains
        self.redirectBlockedDomains = redirectBlockedDomains
        self.redirectAllowedDomains = redirectAllowedDomains
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.isAutomaticCategorizationEnabled = isAutomaticCategorizationEnabled
        self.autoMoveOnCompletion = autoMoveOnCompletion
        self.categoryFolderMappings = categoryFolderMappings
        self.customFolders = customFolders
        self.defaultAutoMoveFolder = defaultAutoMoveFolder
        self.defaultDownloadDirectoryBookmark = defaultDownloadDirectoryBookmark
        self.downloadSortOrder = downloadSortOrder
        self.downloadGroupingOption = downloadGroupingOption
        self.notificationPolicy = notificationPolicy
        self.browserSearchEngine = browserSearchEngine
        self.customSearchEngines = customSearchEngines
        self.activeSearchEngineID = activeSearchEngineID ?? browserSearchEngine.rawValue
        self.browserHomepage = browserHomepage
        self.restoreTabsOnLaunch = restoreTabsOnLaunch
        self.defaultWebsiteDisplayMode = defaultWebsiteDisplayMode
        self.websiteDisplayPreferences = WebsiteDisplayPreferenceStore.normalized(websiteDisplayPreferences)
        self.readerTheme = readerTheme
        self.readerFontFamily = readerFontFamily
        self.readerFontSize = readerFontSize
        self.maxConcurrentDownloadsPerHost = max(1, maxConcurrentDownloadsPerHost)
        self.proxyEnabled = proxyEnabled
        self.proxyHost = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.proxyPort = max(1, min(65535, proxyPort))
        self.proxyProtocol = proxyProtocol
        self.defaultHTTPTransportPolicy = defaultHTTPTransportPolicy
        self.pauseOnLowBattery = pauseOnLowBattery
        self.enableBatchAndPatternDownloads = enableBatchAndPatternDownloads
        self.enableTorrentDownloads = enableTorrentDownloads
        self.enableResourceGrabber = enableResourceGrabber
        self.customTorrentTrackers = customTorrentTrackers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        self.maxConcurrentDownloads = try container.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloads) ?? 3
        self.maxGlobalRequests = try container.decodeIfPresent(Int.self, forKey: .maxGlobalRequests) ?? 12
        self.maxRequestsPerHost = max(1, try container.decodeIfPresent(Int.self, forKey: .maxRequestsPerHost) ?? 8)
        self.defaultDownloadThreadCount = max(
            1,
            min(32, try container.decodeIfPresent(Int.self, forKey: .defaultDownloadThreadCount) ?? 6)
        )
        self.defaultHTTPDownloadPriority = try container.decodeIfPresent(
            DownloadPriority.self,
            forKey: .defaultHTTPDownloadPriority
        ) ?? .normal
        self.timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 30
        self.customUserAgent = try container.decodeIfPresent(String.self, forKey: .customUserAgent)
        self.maxRetryAttempts = try container.decodeIfPresent(Int.self, forKey: .maxRetryAttempts) ?? 3
        self.duplicateNamingRule = try container.decodeIfPresent(DuplicateNamingRule.self, forKey: .duplicateNamingRule) ?? .autoRename
        self.enableRenameTemplate = try container.decodeIfPresent(Bool.self, forKey: .enableRenameTemplate) ?? false
        let decodedTemplate = try container.decodeIfPresent(String.self, forKey: .renameTemplate) ?? DownloadRenameTemplate.defaultTemplate
        self.renameTemplate = decodedTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? DownloadRenameTemplate.defaultTemplate
            : decodedTemplate
        self.allowCellular = try container.decodeIfPresent(Bool.self, forKey: .allowCellular) ?? true
        self.allowExpensiveNetwork = try container.decodeIfPresent(Bool.self, forKey: .allowExpensiveNetwork) ?? true
        self.allowConstrainedNetwork = try container.decodeIfPresent(Bool.self, forKey: .allowConstrainedNetwork) ?? false
        self.throttleOnLowPowerMode = try container.decodeIfPresent(Bool.self, forKey: .throttleOnLowPowerMode) ?? true
        self.enableGlobalSpeedLimit = try container.decodeIfPresent(Bool.self, forKey: .enableGlobalSpeedLimit) ?? false
        self.globalSpeedLimitKBps = try container.decodeIfPresent(Int.self, forKey: .globalSpeedLimitKBps) ?? 2048
        self.globalBandwidthLimitBytes = try container.decodeIfPresent(Int64.self, forKey: .globalBandwidthLimitBytes)
        self.maxConcurrentTorrents = try container.decodeIfPresent(Int.self, forKey: .maxConcurrentTorrents) ?? 3
        self.defaultTorrentPriority = try container.decodeIfPresent(TorrentPriority.self, forKey: .defaultTorrentPriority) ?? .normal
        self.enableTorrentUploadLimit = try container.decodeIfPresent(Bool.self, forKey: .enableTorrentUploadLimit) ?? false
        self.torrentUploadLimitKBps = max(16, try container.decodeIfPresent(Int.self, forKey: .torrentUploadLimitKBps) ?? 512)
        self.torrentEncryptionPolicy = try container.decodeIfPresent(TorrentEncryptionPolicy.self, forKey: .torrentEncryptionPolicy) ?? .enabled
        self.ipFilterEnabled = try container.decodeIfPresent(Bool.self, forKey: .ipFilterEnabled) ?? false
        self.ipFilterURL = try container.decodeIfPresent(String.self, forKey: .ipFilterURL) ?? ""
        self.seedingMode = try container.decodeIfPresent(SeedingMode.self, forKey: .seedingMode) ?? .ratio
        self.targetRatio = try container.decodeIfPresent(Double.self, forKey: .targetRatio) ?? 1.0
        self.targetDurationMinutes = try container.decodeIfPresent(Int.self, forKey: .targetDurationMinutes) ?? 60
        self.isAdBlockerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isAdBlockerEnabled) ?? true
        self.isTrackerBlockerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isTrackerBlockerEnabled) ?? true
        self.isAnnoyanceBlockerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isAnnoyanceBlockerEnabled) ?? true
        self.cookiePolicy = try container.decodeIfPresent(BrowserCookiePolicy.self, forKey: .cookiePolicy) ?? .blockThirdParty
        self.isPopupBlockerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isPopupBlockerEnabled) ?? true
        self.adBlockerWhitelistedDomains = try container.decodeIfPresent([String].self, forKey: .adBlockerWhitelistedDomains) ?? []
        self.redirectBlockedDomains = try container.decodeIfPresent([String].self, forKey: .redirectBlockedDomains) ?? []
        self.redirectAllowedDomains = try container.decodeIfPresent([String].self, forKey: .redirectAllowedDomains) ?? []
        self.hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        self.isAutomaticCategorizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .isAutomaticCategorizationEnabled) ?? true
        self.autoMoveOnCompletion = try container.decodeIfPresent(Bool.self, forKey: .autoMoveOnCompletion) ?? false
        self.categoryFolderMappings = try container.decodeIfPresent([String: String].self, forKey: .categoryFolderMappings) ?? [:]
        self.customFolders = try container.decodeIfPresent([String].self, forKey: .customFolders) ?? []
        self.defaultAutoMoveFolder = try container.decodeIfPresent(String.self, forKey: .defaultAutoMoveFolder)
        self.defaultDownloadDirectoryBookmark = try container.decodeIfPresent(Data.self, forKey: .defaultDownloadDirectoryBookmark)
        self.downloadSortOrder = try container.decodeIfPresent(DownloadSortOrder.self, forKey: .downloadSortOrder) ?? .dateAddedDesc
        self.downloadGroupingOption = try container.decodeIfPresent(DownloadGroupingOption.self, forKey: .downloadGroupingOption) ?? .none
        self.notificationPolicy = try container.decodeIfPresent(DownloadNotificationPolicy.self, forKey: .notificationPolicy) ?? DownloadNotificationPolicy()
        self.customSearchEngines = try container.decodeIfPresent([CustomSearchEngine].self, forKey: .customSearchEngines) ?? []
        let legacySearchEngine = try container.decodeIfPresent(BrowserSearchEngine.self, forKey: .browserSearchEngine) ?? .duckDuckGo
        self.browserSearchEngine = legacySearchEngine
        self.activeSearchEngineID = try container.decodeIfPresent(String.self, forKey: .activeSearchEngineID) ?? legacySearchEngine.rawValue
        self.browserHomepage = try container.decodeIfPresent(String.self, forKey: .browserHomepage) ?? "https://duckduckgo.com"
        self.restoreTabsOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .restoreTabsOnLaunch) ?? true
        self.defaultWebsiteDisplayMode = try container.decodeIfPresent(
            BrowserWebsiteDisplayMode.self,
            forKey: .defaultWebsiteDisplayMode
        ) ?? .mobile
        self.websiteDisplayPreferences = WebsiteDisplayPreferenceStore.normalized(
            try container.decodeIfPresent([WebsiteDisplayPreference].self, forKey: .websiteDisplayPreferences) ?? []
        )
        self.readerTheme = try container.decodeIfPresent(BrowserReaderTheme.self, forKey: .readerTheme) ?? .light
        self.readerFontFamily = try container.decodeIfPresent(BrowserReaderFontFamily.self, forKey: .readerFontFamily) ?? .serif
        self.readerFontSize = try container.decodeIfPresent(Double.self, forKey: .readerFontSize) ?? 18.0
        self.maxConcurrentDownloadsPerHost = max(1, try container.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloadsPerHost) ?? 2)
        self.proxyEnabled = try container.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? false
        self.proxyHost = try container.decodeIfPresent(String.self, forKey: .proxyHost) ?? ""
        self.proxyPort = max(1, min(65535, try container.decodeIfPresent(Int.self, forKey: .proxyPort) ?? 8080))
        self.proxyProtocol = try container.decodeIfPresent(ProxyProtocol.self, forKey: .proxyProtocol) ?? .http
        self.defaultHTTPTransportPolicy = try container.decodeIfPresent(HTTPTransportPolicy.self, forKey: .defaultHTTPTransportPolicy) ?? .foreground
        self.pauseOnLowBattery = try container.decodeIfPresent(Bool.self, forKey: .pauseOnLowBattery) ?? false
        self.enableBatchAndPatternDownloads = try container.decodeIfPresent(Bool.self, forKey: .enableBatchAndPatternDownloads) ?? false
        self.enableTorrentDownloads = try container.decodeIfPresent(Bool.self, forKey: .enableTorrentDownloads) ?? true
        self.enableResourceGrabber = try container.decodeIfPresent(Bool.self, forKey: .enableResourceGrabber) ?? true
        self.customTorrentTrackers = (try container.decodeIfPresent([String].self, forKey: .customTorrentTrackers) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Resolves the URL template of the currently active search engine (built-in or custom).
    public var effectiveActiveSearchTemplate: String {
        if let custom = customSearchEngines.first(where: { $0.id == activeSearchEngineID }) {
            return custom.urlTemplate
        }
        if let builtIn = BrowserSearchEngine(rawValue: activeSearchEngineID) {
            return builtIn.urlTemplate
        }
        return browserSearchEngine.urlTemplate
    }

    /// Resolves the human-readable display name of the currently active search engine.
    public var effectiveActiveSearchEngineName: String {
        if let custom = customSearchEngines.first(where: { $0.id == activeSearchEngineID }) {
            return custom.name
        }
        if let builtIn = BrowserSearchEngine(rawValue: activeSearchEngineID) {
            return builtIn.displayName
        }
        return browserSearchEngine.displayName
    }

    /// Resolves the effective subfolder name for a category, honoring any user-configured custom folder mapping.
    public func subfolderName(for category: DownloadCategory) -> String {
        if let mapped = categoryFolderMappings[category.rawValue],
           let sanitized = DownloadsDirectoryManager.sanitizeFolderName(mapped) {
            return sanitized
        }
        return category.defaultSubfolderName
    }

    /// Assigns a custom subfolder name for a category, or clears the override when `name` is nil/empty or matches the default.
    public mutating func setSubfolderName(_ name: String?, for category: DownloadCategory) {
        guard let raw = name, let sanitized = DownloadsDirectoryManager.sanitizeFolderName(raw) else {
            categoryFolderMappings.removeValue(forKey: category.rawValue)
            return
        }
        if sanitized == category.defaultSubfolderName {
            categoryFolderMappings.removeValue(forKey: category.rawValue)
        } else {
            categoryFolderMappings[category.rawValue] = sanitized
        }
    }

    /// Resolves the destination subfolder name used when auto-moving a completed download for a given category.
    public func autoMoveDestinationSubfolder(for category: DownloadCategory) -> String {
        if let mapped = categoryFolderMappings[category.rawValue],
           let sanitized = DownloadsDirectoryManager.sanitizeFolderName(mapped) {
            return sanitized
        }
        if let defaultFolder = defaultAutoMoveFolder,
           let sanitizedDefault = DownloadsDirectoryManager.sanitizeFolderName(defaultFolder) {
            return sanitizedDefault
        }
        return category.defaultSubfolderName
    }

    /// Registers a user-created custom folder name in settings if valid and not already present.
    public mutating func registerCustomFolder(_ name: String) {
        guard let sanitized = DownloadsDirectoryManager.sanitizeFolderName(name) else { return }
        if !customFolders.contains(where: { $0.caseInsensitiveCompare(sanitized) == .orderedSame }) {
            customFolders.append(sanitized)
        }
    }

    /// Maps UI AppSettings into the engine layer's decoupled EngineConfiguration.
    public func makeEngineConfiguration() -> EngineConfiguration {
        let ua: String
        if let trimmed = customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            ua = trimmed
        } else {
            ua = "SwiftDownloadEngine/1.0 (iOS; iPadOS)"
        }

        return EngineConfiguration(
            maxConcurrentDownloads: maxConcurrentDownloads,
            maxGlobalRequests: maxGlobalRequests,
            maxRequestsPerHost: maxRequestsPerHost,
            defaultHTTPDownloadPriority: defaultHTTPDownloadPriority,
            requestTimeoutSeconds: TimeInterval(timeoutSeconds),
            resourceTimeoutSeconds: TimeInterval(timeoutSeconds * 10),
            userAgent: ua,
            maxRetryAttempts: maxRetryAttempts,
            globalBandwidthLimitBytesPerSecond: enableGlobalSpeedLimit
                ? (globalBandwidthLimitBytes ?? Int64(globalSpeedLimitKBps) * 1024)
                : nil,
            duplicateNamingRule: duplicateNamingRule,
            allowCellular: allowCellular,
            allowExpensiveNetwork: allowExpensiveNetwork,
            allowConstrainedNetwork: allowConstrainedNetwork,
            maxConcurrentTorrents: maxConcurrentTorrents,
            defaultTorrentPriority: defaultTorrentPriority,
            defaultSeedingPreference: SeedingPreference(
                mode: seedingMode,
                targetRatio: targetRatio,
                targetDurationSeconds: TimeInterval(targetDurationMinutes * 60)
            ),
            torrentUploadRateLimit: enableTorrentUploadLimit ? max(16, torrentUploadLimitKBps) * 1024 : nil,
            torrentEncryptionPolicy: torrentEncryptionPolicy,
            ipFilterEnabled: ipFilterEnabled,
            proxyEnabled: proxyEnabled,
            proxyHost: proxyHost,
            proxyPort: proxyPort,
            proxyProtocol: proxyProtocol,
            defaultHTTPTransportPolicy: defaultHTTPTransportPolicy,
            pauseOnLowBattery: pauseOnLowBattery
        )
    }

    /// Resolves `defaultDownloadDirectoryBookmark` into a writable directory URL if present and valid.
    public func resolvedDefaultDownloadDirectory() -> (url: URL, refreshedBookmark: Data?)? {
        guard let bookmarkData = defaultDownloadDirectoryBookmark else { return nil }
        var isStale = false
        do {
            #if os(macOS)
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
            _ = url.startAccessingSecurityScopedResource()
            var refreshed: Data? = nil
            if isStale {
                #if os(macOS)
                refreshed = tryLogged({ try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) })
                #else
                refreshed = tryLogged({ try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) })
                #endif
            }
            return (url, refreshed)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "[AppSettings] Failed to resolve defaultDownloadDirectoryBookmark: \(error.localizedDescription)")
            return nil
        }
    }

    /// Builds a `URLSessionConfiguration.connectionProxyDictionary` when proxy is enabled and valid.
    public var connectionProxyDictionary: [AnyHashable: Any]? {
        let creds = ProxyCredentialStore.load()
        return Self.makeProxyDictionary(
            enabled: proxyEnabled,
            host: proxyHost,
            port: proxyPort,
            protocolType: proxyProtocol,
            username: creds.username,
            password: creds.password
        )
    }

    public static func makeProxyDictionary(
        enabled: Bool,
        host rawHost: String,
        port: Int,
        protocolType: ProxyProtocol = .http,
        username: String? = nil,
        password: String? = nil
    ) -> [AnyHashable: Any]? {
        EngineConfiguration.makeProxyDictionary(
            enabled: enabled,
            host: rawHost,
            port: port,
            protocolType: protocolType,
            username: username,
            password: password
        )
    }

    /// Loads settings from standard UserDefaults with schema version check, migration, and corruption preservation.
    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        return DurableStorage.loadFromUserDefaults(
            AppSettings.self,
            forKey: userDefaultsKey,
            defaults: defaults,
            migrate: { settings in
                var migrated = settings
                migrated.version = currentVersion
                return migrated
            }
        ) ?? .default
    }

    /// Persists settings to standard UserDefaults.
    public func save(to defaults: UserDefaults = .standard) {
        DurableStorage.saveToUserDefaults(self, forKey: Self.userDefaultsKey, defaults: defaults)
    }
}
