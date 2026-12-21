import Foundation
#if canImport(CFNetwork)
import CFNetwork
#endif

/// Defines how duplicate file downloads are handled when a file with the destination name already exists.
public enum DuplicateNamingRule: String, Codable, Sendable, CaseIterable {
    case autoRename = "Auto-rename with index"
    case overwrite = "Overwrite existing file"
    case skip = "Skip if file exists"

    public static let renameWithNumber = DuplicateNamingRule.autoRename
    public static let overwritePrompt = DuplicateNamingRule.overwrite
}

public typealias DuplicateConflictPolicy = DuplicateNamingRule

/// Plain immutable configuration model used strictly within the core engine layer.
/// In accordance with clean iOS architecture, the engine NEVER reads directly from UI preferences (UserDefaults / AppSettings).
/// Protocol encryption policy for BitTorrent peer connections (libtorrent MSE/PE).
public enum TorrentEncryptionPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case disabled = "disabled"
    case enabled = "enabled"
    case forced = "forced"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return "Disabled"
        case .enabled: return "Enabled (Prefer Encrypted)"
        case .forced: return "Forced (Encrypted Only)"
        }
    }
}

public struct EngineConfiguration: Sendable, Equatable {
    public var maxConcurrentDownloads: Int
    public var maxGlobalRequests: Int
    public var maxRequestsPerHost: Int
    public var defaultHTTPDownloadPriority: DownloadPriority
    public var requestTimeoutSeconds: TimeInterval
    public var resourceTimeoutSeconds: TimeInterval
    public var userAgent: String
    public var maxRetryAttempts: Int
    public var globalBandwidthLimitBytesPerSecond: Int64?
    public var duplicateNamingRule: DuplicateNamingRule
    public var allowCellular: Bool
    public var allowExpensiveNetwork: Bool
    public var allowConstrainedNetwork: Bool
    public var maxConcurrentTorrents: Int
    public var defaultTorrentPriority: TorrentPriority
    public var defaultSeedingPreference: SeedingPreference
    public var torrentDownloadRateLimit: Int?
    public var torrentUploadRateLimit: Int?
    public var torrentEncryptionPolicy: TorrentEncryptionPolicy
    public var ipFilterEnabled: Bool
    public var proxyEnabled: Bool
    public var proxyHost: String
    public var proxyPort: Int

    /// Builds a `URLSessionConfiguration.connectionProxyDictionary` when proxy is enabled and valid.
    public var connectionProxyDictionary: [AnyHashable: Any]? {
        Self.makeProxyDictionary(enabled: proxyEnabled, host: proxyHost, port: proxyPort)
    }

    public static func makeProxyDictionary(enabled: Bool, host rawHost: String, port: Int) -> [AnyHashable: Any]? {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !host.isEmpty, port > 0, port <= 65535 else {
            return nil
        }
        #if canImport(CFNetwork)
        var dict: [AnyHashable: Any] = [
            kCFNetworkProxiesHTTPEnable as AnyHashable: 1,
            kCFNetworkProxiesHTTPProxy as AnyHashable: host,
            kCFNetworkProxiesHTTPPort as AnyHashable: port
        ]
        #if os(macOS)
        dict[kCFNetworkProxiesHTTPSEnable as AnyHashable] = 1
        dict[kCFNetworkProxiesHTTPSProxy as AnyHashable] = host
        dict[kCFNetworkProxiesHTTPSPort as AnyHashable] = port
        #endif
        return dict
        #else
        return nil
        #endif
    }

    public static let `default` = EngineConfiguration(
        maxConcurrentDownloads: 3,
        maxGlobalRequests: 12,
        maxRequestsPerHost: 8,
        defaultHTTPDownloadPriority: .normal,
        requestTimeoutSeconds: 30.0,
        resourceTimeoutSeconds: 300.0,
        userAgent: "SwiftDownloadEngine/1.0 (iOS; iPadOS)",
        maxRetryAttempts: 3,
        globalBandwidthLimitBytesPerSecond: nil,
        duplicateNamingRule: .autoRename,
        allowCellular: true,
        allowExpensiveNetwork: true,
        allowConstrainedNetwork: false,
        maxConcurrentTorrents: 3,
        defaultTorrentPriority: .normal,
        defaultSeedingPreference: SeedingPreference(mode: .ratio, targetRatio: 1.0, targetDurationSeconds: 3600),
        torrentDownloadRateLimit: nil,
        torrentUploadRateLimit: nil
    )

    public init(
        maxConcurrentDownloads: Int = 3,
        maxGlobalRequests: Int = 12,
        maxRequestsPerHost: Int = 8,
        defaultHTTPDownloadPriority: DownloadPriority = .normal,
        requestTimeoutSeconds: TimeInterval = 30.0,
        resourceTimeoutSeconds: TimeInterval = 300.0,
        userAgent: String = "SwiftDownloadEngine/1.0 (iOS; iPadOS)",
        maxRetryAttempts: Int = 3,
        globalBandwidthLimitBytesPerSecond: Int64? = nil,
        duplicateNamingRule: DuplicateNamingRule = .autoRename,
        allowCellular: Bool = true,
        allowExpensiveNetwork: Bool = true,
        allowConstrainedNetwork: Bool = false,
        maxConcurrentTorrents: Int = 3,
        defaultTorrentPriority: TorrentPriority = .normal,
        defaultSeedingPreference: SeedingPreference = SeedingPreference(mode: .ratio, targetRatio: 1.0, targetDurationSeconds: 3600),
        torrentDownloadRateLimit: Int? = nil,
        torrentUploadRateLimit: Int? = nil,
        torrentEncryptionPolicy: TorrentEncryptionPolicy = .enabled,
        ipFilterEnabled: Bool = false,
        proxyEnabled: Bool = false,
        proxyHost: String = "",
        proxyPort: Int = 8080
    ) {
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maxGlobalRequests = max(1, maxGlobalRequests)
        self.maxRequestsPerHost = max(1, maxRequestsPerHost)
        self.defaultHTTPDownloadPriority = defaultHTTPDownloadPriority
        self.requestTimeoutSeconds = max(5.0, requestTimeoutSeconds)
        self.resourceTimeoutSeconds = max(15.0, resourceTimeoutSeconds)
        self.userAgent = userAgent
        self.maxRetryAttempts = max(0, maxRetryAttempts)
        self.globalBandwidthLimitBytesPerSecond = globalBandwidthLimitBytesPerSecond
        self.duplicateNamingRule = duplicateNamingRule
        self.allowCellular = allowCellular
        self.allowExpensiveNetwork = allowExpensiveNetwork
        self.allowConstrainedNetwork = allowConstrainedNetwork
        self.maxConcurrentTorrents = max(1, maxConcurrentTorrents)
        self.defaultTorrentPriority = defaultTorrentPriority
        self.defaultSeedingPreference = defaultSeedingPreference
        self.torrentDownloadRateLimit = torrentDownloadRateLimit
        self.torrentUploadRateLimit = torrentUploadRateLimit
        self.torrentEncryptionPolicy = torrentEncryptionPolicy
        self.ipFilterEnabled = ipFilterEnabled
        self.proxyEnabled = proxyEnabled
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
    }
}
