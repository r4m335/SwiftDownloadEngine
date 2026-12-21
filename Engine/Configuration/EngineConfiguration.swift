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

/// Scheduling priority for queued downloads.
///
/// Deterministic ordering: Higher priority downloads are scheduled ahead of lower priority downloads.
/// Within identical priority levels, deterministic FIFO (First-In, First-Out) scheduling applies.
public enum DownloadPriority: Int, Codable, Comparable, CaseIterable, Sendable {
    case low = 1
    case normal = 2
    case high = 3

    public static func < (lhs: DownloadPriority, rhs: DownloadPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Explicit transport execution policy for HTTP transfers.
public enum HTTPTransportPolicy: String, Codable, Sendable, CaseIterable {
    /// Foreground / in-process streaming transport via concurrent SegmentDownloader.
    /// Default for interactive, direct-seek, or unsegmented downloads.
    case foreground

    /// System-managed out-of-process background URLSession transport.
    /// Uses BackgroundDownloadSessionManager with partFiles mode.
    case background
}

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
    public var proxyProtocol: ProxyProtocol
    public var defaultHTTPTransportPolicy: HTTPTransportPolicy
    public var pauseOnLowBattery: Bool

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
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !host.isEmpty, port > 0, port <= 65535 else {
            return nil
        }
        #if canImport(CFNetwork)
        var dict: [AnyHashable: Any] = [:]
        switch protocolType {
        case .http:
            dict[kCFNetworkProxiesHTTPEnable as AnyHashable] = 1
            dict[kCFNetworkProxiesHTTPProxy as AnyHashable] = host
            dict[kCFNetworkProxiesHTTPPort as AnyHashable] = port
            #if os(macOS)
            dict[kCFNetworkProxiesHTTPSEnable as AnyHashable] = 1
            dict[kCFNetworkProxiesHTTPSProxy as AnyHashable] = host
            dict[kCFNetworkProxiesHTTPSPort as AnyHashable] = port
            #endif
        case .https:
            #if os(macOS)
            dict[kCFNetworkProxiesHTTPSEnable as AnyHashable] = 1
            dict[kCFNetworkProxiesHTTPSProxy as AnyHashable] = host
            dict[kCFNetworkProxiesHTTPSPort as AnyHashable] = port
            #else
            dict["HTTPSEnable" as AnyHashable] = 1
            dict["HTTPSProxy" as AnyHashable] = host
            dict["HTTPSPort" as AnyHashable] = port
            #endif
            dict[kCFNetworkProxiesHTTPEnable as AnyHashable] = 1
            dict[kCFNetworkProxiesHTTPProxy as AnyHashable] = host
            dict[kCFNetworkProxiesHTTPPort as AnyHashable] = port
        case .socks5:
            #if os(macOS)
            dict[kCFNetworkProxiesSOCKSEnable as AnyHashable] = 1
            dict[kCFNetworkProxiesSOCKSProxy as AnyHashable] = host
            dict[kCFNetworkProxiesSOCKSPort as AnyHashable] = port
            #else
            dict["SOCKSEnable" as AnyHashable] = 1
            dict["SOCKSProxy" as AnyHashable] = host
            dict["SOCKSPort" as AnyHashable] = port
            #endif
        }
        if let user = username?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty {
            dict[kCFProxyUsernameKey as AnyHashable] = user
        }
        if let pass = password, !pass.isEmpty {
            dict[kCFProxyPasswordKey as AnyHashable] = pass
        }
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
        proxyPort: Int = 8080,
        proxyProtocol: ProxyProtocol = .http,
        defaultHTTPTransportPolicy: HTTPTransportPolicy = .foreground,
        pauseOnLowBattery: Bool = false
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
        self.proxyProtocol = proxyProtocol
        self.defaultHTTPTransportPolicy = defaultHTTPTransportPolicy
        self.pauseOnLowBattery = pauseOnLowBattery
    }
}

public enum ProxyProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case http = "HTTP"
    case https = "HTTPS"
    case socks5 = "SOCKS5"

    public var id: String { rawValue }
}

/// Stores proxy credentials exclusively in Keychain (never in UserDefaults/AppSettings JSON).
public enum ProxyCredentialStore {
    private static let account = "proxy:global"
    private static let usernameKey = "username"
    private static let passwordKey = "password"

    public static func save(username: String, password: String) {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUser.isEmpty {
            _ = KeychainManager.shared.deleteGenericSecret(key: usernameKey, account: account)
        } else {
            _ = KeychainManager.shared.storeGenericSecret(key: usernameKey, account: account, data: Data(trimmedUser.utf8))
        }
        if password.isEmpty {
            _ = KeychainManager.shared.deleteGenericSecret(key: passwordKey, account: account)
        } else {
            _ = KeychainManager.shared.storeGenericSecret(key: passwordKey, account: account, data: Data(password.utf8))
        }
    }

    public static func load() -> (username: String?, password: String?) {
        let user = KeychainManager.shared.getGenericSecret(key: usernameKey, account: account)
            .flatMap { String(data: $0, encoding: .utf8) }
        let pass = KeychainManager.shared.getGenericSecret(key: passwordKey, account: account)
            .flatMap { String(data: $0, encoding: .utf8) }
        return (user, pass)
    }

    public static func clear() {
        _ = KeychainManager.shared.deleteGenericSecret(key: usernameKey, account: account)
        _ = KeychainManager.shared.deleteGenericSecret(key: passwordKey, account: account)
    }
}
