import XCTest
@testable import DownloadEngineKit

final class AppSettingsTests: XCTestCase {

    func testAppSettings_DefaultValues() {
        let settings = AppSettings.default
        XCTAssertEqual(EngineConfiguration.default.maxRequestsPerHost, 8)
        XCTAssertEqual(EngineConfiguration.default.defaultHTTPDownloadPriority, .normal)
        XCTAssertEqual(settings.version, AppSettings.currentVersion)
        XCTAssertEqual(settings.maxConcurrentDownloads, 3)
        XCTAssertEqual(settings.maxGlobalRequests, 12)
        XCTAssertEqual(settings.maxRequestsPerHost, 8)
        XCTAssertEqual(settings.defaultDownloadThreadCount, 6)
        XCTAssertEqual(settings.defaultHTTPDownloadPriority, .normal)
        XCTAssertEqual(settings.timeoutSeconds, 30)
        XCTAssertNil(settings.customUserAgent)
        XCTAssertEqual(settings.maxRetryAttempts, 3)
        XCTAssertEqual(settings.duplicateNamingRule, .autoRename)
        XCTAssertTrue(settings.allowCellular)
        XCTAssertFalse(settings.enableGlobalSpeedLimit)
        XCTAssertEqual(settings.globalSpeedLimitKBps, 2048)
        XCTAssertEqual(settings.maxConcurrentTorrents, 3)
        XCTAssertEqual(settings.defaultTorrentPriority, .normal)
        XCTAssertEqual(settings.seedingMode, .ratio)
        XCTAssertEqual(settings.targetRatio, 1.0)
        XCTAssertEqual(settings.targetDurationMinutes, 60)
        XCTAssertTrue(settings.isAdBlockerEnabled)
        XCTAssertTrue(settings.isPopupBlockerEnabled)
        XCTAssertEqual(settings.adBlockerWhitelistedDomains, [])
        XCTAssertTrue(settings.isAutomaticCategorizationEnabled)
        XCTAssertNil(settings.defaultDownloadDirectoryBookmark)
        XCTAssertEqual(settings.downloadSortOrder, .dateAddedDesc)
        XCTAssertEqual(settings.browserSearchEngine, .duckDuckGo)
        XCTAssertEqual(settings.activeSearchEngineID, BrowserSearchEngine.duckDuckGo.rawValue)
        XCTAssertEqual(settings.customSearchEngines, [])
        XCTAssertEqual(settings.defaultWebsiteDisplayMode, .mobile)
        XCTAssertEqual(settings.websiteDisplayPreferences, [])
    }

    func testAppSettings_JSONRoundTrip() throws {
        var original = AppSettings.default
        original.maxConcurrentDownloads = 5
        original.maxGlobalRequests = 20
        original.maxRequestsPerHost = 7
        original.defaultDownloadThreadCount = 14
        original.defaultHTTPDownloadPriority = .high
        original.timeoutSeconds = 45
        original.customUserAgent = "MyCustomDownloader/2.0"
        original.maxRetryAttempts = 5
        original.duplicateNamingRule = .overwrite
        original.allowCellular = false
        original.enableGlobalSpeedLimit = true
        original.globalSpeedLimitKBps = 4096
        original.maxConcurrentTorrents = 4
        original.defaultTorrentPriority = .high
        original.seedingMode = .duration
        original.targetDurationMinutes = 120
        original.isAdBlockerEnabled = false
        original.isPopupBlockerEnabled = false
        original.adBlockerWhitelistedDomains = ["example.com", "trusted-stream.org"]
        original.downloadSortOrder = .sizeDesc
        let preferenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        original.defaultWebsiteDisplayMode = .desktop
        original.websiteDisplayPreferences = [
            WebsiteDisplayPreference(
                domain: "youtube.com",
                displayMode: .desktop,
                createdAt: preferenceDate,
                updatedAt: preferenceDate
            )
        ]

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.customUserAgent, "MyCustomDownloader/2.0")
        XCTAssertEqual(decoded.duplicateNamingRule, .overwrite)
        XCTAssertFalse(decoded.allowCellular)
        XCTAssertEqual(decoded.globalSpeedLimitKBps, 4096)
        XCTAssertFalse(decoded.isAdBlockerEnabled)
        XCTAssertFalse(decoded.isPopupBlockerEnabled)
        XCTAssertEqual(decoded.adBlockerWhitelistedDomains, ["example.com", "trusted-stream.org"])
        XCTAssertEqual(decoded.downloadSortOrder, .sizeDesc)
        XCTAssertEqual(decoded.maxRequestsPerHost, 7)
        XCTAssertEqual(decoded.defaultDownloadThreadCount, 14)
        XCTAssertEqual(decoded.defaultHTTPDownloadPriority, .high)
        XCTAssertEqual(decoded.defaultWebsiteDisplayMode, .desktop)
        XCTAssertEqual(decoded.websiteDisplayPreferences, original.websiteDisplayPreferences)
    }

    func testAppSettings_BackwardCompatibilityWithV1JSON() throws {
        // Legacy JSON without ad blocker keys or downloadSortOrder
        let v1JSON = """
        {
            "version": 1,
            "maxConcurrentDownloads": 4,
            "maxGlobalRequests": 16,
            "timeoutSeconds": 30,
            "maxRetryAttempts": 3,
            "duplicateNamingRule": "Auto-rename with index",
            "allowCellular": true,
            "enableGlobalSpeedLimit": false,
            "globalSpeedLimitKBps": 2048,
            "maxConcurrentTorrents": 3,
            "defaultTorrentPriority": 2,
            "seedingMode": "Stop at Ratio",
            "targetRatio": 1.0,
            "targetDurationMinutes": 60
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppSettings.self, from: v1JSON)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.maxConcurrentDownloads, 4)
        XCTAssertEqual(decoded.maxRequestsPerHost, 8)
        XCTAssertEqual(decoded.defaultDownloadThreadCount, 6)
        XCTAssertEqual(decoded.defaultHTTPDownloadPriority, .normal)
        XCTAssertTrue(decoded.isAdBlockerEnabled) // Safe fallback default
        XCTAssertTrue(decoded.isPopupBlockerEnabled) // Safe fallback default
        XCTAssertEqual(decoded.adBlockerWhitelistedDomains, []) // Safe fallback default
        XCTAssertTrue(decoded.isAutomaticCategorizationEnabled) // Safe fallback default
        XCTAssertNil(decoded.defaultDownloadDirectoryBookmark)
        XCTAssertEqual(decoded.downloadSortOrder, .dateAddedDesc) // Safe fallback default
        XCTAssertEqual(decoded.browserSearchEngine, .duckDuckGo)
        XCTAssertEqual(decoded.activeSearchEngineID, BrowserSearchEngine.duckDuckGo.rawValue)
        XCTAssertEqual(decoded.customSearchEngines, [])
        XCTAssertEqual(decoded.defaultWebsiteDisplayMode, .mobile)
        XCTAssertEqual(decoded.websiteDisplayPreferences, [])
    }

    func testAppSettings_ClampsDefaultDownloadThreadCount() throws {
        XCTAssertEqual(AppSettings(defaultDownloadThreadCount: 0).defaultDownloadThreadCount, 1)
        XCTAssertEqual(AppSettings(defaultDownloadThreadCount: 40).defaultDownloadThreadCount, 32)

        let encodedOutOfRange = """
        {"version": 8, "defaultDownloadThreadCount": 40}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encodedOutOfRange)
        XCTAssertEqual(decoded.defaultDownloadThreadCount, 32)
    }

    func testAppSettings_ClampsRequestsPerHost() throws {
        XCTAssertEqual(AppSettings(maxRequestsPerHost: 0).maxRequestsPerHost, 1)
        XCTAssertEqual(EngineConfiguration(maxRequestsPerHost: 0).maxRequestsPerHost, 1)

        let encodedInvalidValue = """
        {"version": 9, "maxRequestsPerHost": 0}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encodedInvalidValue)
        XCTAssertEqual(decoded.maxRequestsPerHost, 1)
    }

    func testAppSettings_PersistsDefaultDownloadThreadCount() {
        let suiteName = "test_download_threads_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        settings.defaultDownloadThreadCount = 11
        settings.maxRequestsPerHost = 5
        settings.defaultHTTPDownloadPriority = .low
        settings.save(to: defaults)

        XCTAssertEqual(AppSettings.load(from: defaults).defaultDownloadThreadCount, 11)
        XCTAssertEqual(AppSettings.load(from: defaults).maxRequestsPerHost, 5)
        XCTAssertEqual(AppSettings.load(from: defaults).defaultHTTPDownloadPriority, .low)
    }

    func testAppSettings_MappingToEngineConfiguration() {
        var settings = AppSettings.default
        settings.maxConcurrentDownloads = 4
        settings.maxGlobalRequests = 16
        settings.maxRequestsPerHost = 9
        settings.defaultHTTPDownloadPriority = .high
        settings.timeoutSeconds = 25
        settings.customUserAgent = "Safari/Test"
        settings.maxRetryAttempts = 2
        settings.duplicateNamingRule = .skip
        settings.allowCellular = false
        settings.allowExpensiveNetwork = false
        settings.allowConstrainedNetwork = true
        settings.enableGlobalSpeedLimit = true
        settings.globalSpeedLimitKBps = 1024
        settings.maxConcurrentTorrents = 2
        settings.defaultTorrentPriority = .low
        settings.seedingMode = .doNotSeed

        let engineConfig = settings.makeEngineConfiguration()

        XCTAssertEqual(engineConfig.maxConcurrentDownloads, 4)
        XCTAssertEqual(engineConfig.maxGlobalRequests, 16)
        XCTAssertEqual(engineConfig.maxRequestsPerHost, 9)
        XCTAssertEqual(engineConfig.defaultHTTPDownloadPriority, .high)
        XCTAssertEqual(engineConfig.requestTimeoutSeconds, 25.0)
        XCTAssertEqual(engineConfig.resourceTimeoutSeconds, 250.0)
        XCTAssertEqual(engineConfig.userAgent, "Safari/Test")
        XCTAssertEqual(engineConfig.maxRetryAttempts, 2)
        XCTAssertEqual(engineConfig.duplicateNamingRule, .skip)
        XCTAssertFalse(engineConfig.allowCellular)
        XCTAssertFalse(engineConfig.allowExpensiveNetwork)
        XCTAssertTrue(engineConfig.allowConstrainedNetwork)
        XCTAssertEqual(engineConfig.defaultNetworkPolicy.allowsCellularAccess, false)
        XCTAssertEqual(engineConfig.defaultNetworkPolicy.allowsExpensiveNetworkAccess, false)
        XCTAssertEqual(engineConfig.defaultNetworkPolicy.allowsConstrainedNetworkAccess, true)
        XCTAssertEqual(engineConfig.globalBandwidthLimitBytesPerSecond, 1024 * 1024)
        XCTAssertEqual(engineConfig.maxConcurrentTorrents, 2)
        XCTAssertEqual(engineConfig.defaultTorrentPriority, .low)
        XCTAssertEqual(engineConfig.defaultSeedingPreference.mode, .doNotSeed)
    }

    func testAppSettings_MappingDefaultsWhenCustomUANil() {
        var settings = AppSettings.default
        settings.customUserAgent = nil
        let config = settings.makeEngineConfiguration()
        XCTAssertEqual(config.userAgent, "SwiftDownloadEngine/1.0 (iOS; iPadOS)")

        settings.customUserAgent = "   "
        let config2 = settings.makeEngineConfiguration()
        XCTAssertEqual(config2.userAgent, "SwiftDownloadEngine/1.0 (iOS; iPadOS)")

        settings.customUserAgent = "   Mozilla/5.0 Custom   \n"
        let config3 = settings.makeEngineConfiguration()
        XCTAssertEqual(config3.userAgent, "Mozilla/5.0 Custom")
    }

    func testAppSettings_VersionMigration() throws {
        let legacyDefaults = UserDefaults(suiteName: "test_migration_\(UUID().uuidString)")!
        defer { legacyDefaults.removePersistentDomain(forName: legacyDefaults.description) }

        // Simulate an older schema version (version 0)
        let legacyJSON = """
        {
            "version": 0,
            "maxConcurrentDownloads": 2,
            "maxGlobalRequests": 8,
            "timeoutSeconds": 20,
            "maxRetryAttempts": 1,
            "duplicateNamingRule": "Auto-rename with index",
            "allowCellular": true,
            "enableGlobalSpeedLimit": false,
            "globalSpeedLimitKBps": 2048,
            "maxConcurrentTorrents": 2,
            "defaultTorrentPriority": 2,
            "seedingMode": "Stop upon Completion",
            "targetRatio": 1.0,
            "targetDurationMinutes": 60
        }
        """.data(using: .utf8)!

        legacyDefaults.set(legacyJSON, forKey: AppSettings.userDefaultsKey)

        let loaded = AppSettings.load(from: legacyDefaults)
        XCTAssertEqual(loaded.version, AppSettings.currentVersion, "Should migrate to currentVersion")
        XCTAssertEqual(loaded.maxConcurrentDownloads, 2)
        XCTAssertEqual(loaded.maxGlobalRequests, 8)
    }

    func testDownloadEngine_DecoupledConfigurationInit() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AppSettingsTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customConfig = EngineConfiguration(
            maxConcurrentDownloads: 5,
            maxGlobalRequests: 24,
            maxRequestsPerHost: 5,
            defaultHTTPDownloadPriority: .high,
            requestTimeoutSeconds: 40.0,
            resourceTimeoutSeconds: 400.0,
            userAgent: "TestAgent/1.0",
            maxRetryAttempts: 4,
            globalBandwidthLimitBytesPerSecond: 500_000,
            duplicateNamingRule: .overwrite,
            allowCellular: true,
            maxConcurrentTorrents: 4,
            defaultTorrentPriority: .high
        )

        let engine = try DownloadEngine(
            configuration: customConfig,
            storageDirectoryURL: tempDir
        )

        let activeConfig = await engine.configuration
        XCTAssertEqual(activeConfig.maxConcurrentDownloads, 5)
        XCTAssertEqual(activeConfig.maxGlobalRequests, 24)
        XCTAssertEqual(activeConfig.maxRequestsPerHost, 5)
        XCTAssertEqual(activeConfig.defaultHTTPDownloadPriority, .high)
        let initialBudget = await engine.coordinator.requestBudget
        let initialHostLimit = await initialBudget.maxRequestsPerHost
        XCTAssertEqual(initialHostLimit, 5)
        XCTAssertEqual(activeConfig.userAgent, "TestAgent/1.0")
        XCTAssertEqual(activeConfig.maxRetryAttempts, 4)
        XCTAssertEqual(activeConfig.duplicateNamingRule, .overwrite)

        let defaultPriorityRequest = DownloadRequest(
            url: URL(string: "https://example.com/default-priority.bin")!,
            destinationURL: tempDir.appendingPathComponent("default-priority.bin")
        )
        let defaultPrioritySnapshot = try await engine.addDownload(defaultPriorityRequest, autoStart: false)
        XCTAssertEqual(defaultPrioritySnapshot.priority, .high)

        let explicitPriorityRequest = DownloadRequest(
            url: URL(string: "https://example.com/explicit-priority.bin")!,
            destinationURL: tempDir.appendingPathComponent("explicit-priority.bin")
        )
        let explicitPrioritySnapshot = try await engine.addDownload(
            explicitPriorityRequest,
            priority: .low,
            autoStart: false
        )
        XCTAssertEqual(explicitPrioritySnapshot.priority, .low)

        // Test runtime configuration update
        var updatedConfig = customConfig
        updatedConfig.maxConcurrentDownloads = 2
        updatedConfig.maxGlobalRequests = 8
        updatedConfig.maxRequestsPerHost = 3
        updatedConfig.defaultHTTPDownloadPriority = .normal
        try await engine.updateConfiguration(updatedConfig)

        let updatedActive = await engine.configuration
        let updatedBudget = await engine.coordinator.requestBudget
        let updatedHostLimit = await updatedBudget.maxRequestsPerHost
        XCTAssertEqual(updatedActive.maxConcurrentDownloads, 2)
        XCTAssertEqual(updatedActive.maxGlobalRequests, 8)
        XCTAssertEqual(updatedHostLimit, 3)
        let retainedPrioritySnapshot = await engine.snapshot(for: defaultPriorityRequest.id)
        XCTAssertEqual(
            retainedPrioritySnapshot?.priority,
            .high,
            "Changing the default must not alter already queued priorities."
        )
        let nextDefaultPrioritySnapshot = try await engine.addDownload(
            DownloadRequest(
                url: URL(string: "https://example.com/updated-default-priority.bin")!,
                destinationURL: tempDir.appendingPathComponent("updated-default-priority.bin")
            ),
            autoStart: false
        )
        XCTAssertEqual(nextDefaultPrioritySnapshot.priority, .normal)
    }

    func testStreamingDownloadOrchestrator_DecoupledConfigurationInit() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("OrchestratorConfigTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customConfig = EngineConfiguration(
            maxConcurrentDownloads: 4,
            maxGlobalRequests: 16,
            userAgent: "CustomOrchestrator/1.0",
            maxRetryAttempts: 5
        )

        let engine = try DownloadEngine(configuration: customConfig, storageDirectoryURL: tempDir)
        let coordinator = await engine.coordinator
        let orchestrator = StreamingDownloadOrchestrator(
            configuration: customConfig,
            downloadCoordinator: coordinator,
            downloadEngine: engine
        )

        let config = await orchestrator.configuration
        XCTAssertEqual(config.maxConcurrentDownloads, 4)
        XCTAssertEqual(config.userAgent, "CustomOrchestrator/1.0")
        XCTAssertEqual(config.maxRetryAttempts, 5)
    }

    func testTorrentInfoHash_V1_V2_and_Hybrid() {
        let v1Hex = "da39a3ee5e6b4b0d3255bfef95601890afd80709" // 40 chars
        let v2Hex = "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592" // 64 chars

        let v1Hash = TorrentInfoHash(v1: v1Hex)
        XCTAssertTrue(v1Hash.isV1Only)
        XCTAssertFalse(v1Hash.isV2Only)
        XCTAssertFalse(v1Hash.isHybrid)
        XCTAssertEqual(v1Hash.bestIdentifier, v1Hex)

        let v2Hash = TorrentInfoHash(v2: v2Hex)
        XCTAssertTrue(v2Hash.isV2Only)
        XCTAssertFalse(v2Hash.isV1Only)
        XCTAssertFalse(v2Hash.isHybrid)
        XCTAssertEqual(v2Hash.bestIdentifier, v2Hex)

        let hybridHash = TorrentInfoHash(v1: v1Hex, v2: v2Hex)
        XCTAssertTrue(hybridHash.isHybrid)
        XCTAssertFalse(hybridHash.isV1Only)
        XCTAssertFalse(hybridHash.isV2Only)
        XCTAssertEqual(hybridHash.v1, v1Hex)
        XCTAssertEqual(hybridHash.v2, v2Hex)

        // Hex string constructor auto-detection
        let autoV1 = TorrentInfoHash(hexString: v1Hex)
        XCTAssertTrue(autoV1.isV1Only)

        let autoV2 = TorrentInfoHash(hexString: v2Hex)
        XCTAssertTrue(autoV2.isV2Only)
    }

    func testKeychainSecurity_CredentialsStoredSeparatelyFromAppSettings() {
        let manager = KeychainManager.shared
        let server = "auth.example.com"
        let username = "admin"
        let password = "SuperSecretPassword123!"

        let stored = manager.storeInternetPassword(
            username: username,
            password: password,
            server: server
        )
        XCTAssertTrue(stored)

        let retrieved = manager.getInternetPassword(server: server)
        XCTAssertNotNil(retrieved)
        XCTAssertEqual(retrieved?.username, username)
        XCTAssertEqual(retrieved?.password, password)

        // Verify AppSettings does not store any sensitive auth fields
        let settings = AppSettings.default
        let mirror = Mirror(reflecting: settings)
        for child in mirror.children {
            XCTAssertFalse(child.label?.lowercased().contains("password") == true, "AppSettings must never store passwords")
            XCTAssertFalse(child.label?.lowercased().contains("secret") == true, "AppSettings must never store secrets")
        }

        manager.deleteInternetPassword(server: server)
    }

    @MainActor
    func testAppSettings_ProxyBookmarkAndCustomCategoryFoldersConnectedToEngine() async throws {
        let suiteName = "AppSettingsConnectedTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ConnectedSettings_\(UUID().uuidString)", isDirectory: true)
        let customDownloadsDir = tempDir.appendingPathComponent("CustomDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: customDownloadsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #if os(macOS)
        let bookmarkData = try customDownloadsDir.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let bookmarkData = try customDownloadsDir.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif

        var settings = AppSettings.default
        settings.proxyEnabled = true
        settings.proxyHost = "127.0.0.1"
        settings.proxyPort = 8888
        settings.defaultDownloadDirectoryBookmark = bookmarkData
        settings.enableGlobalSpeedLimit = true
        settings.globalSpeedLimitKBps = 1024
        settings.enableTorrentUploadLimit = true
        settings.torrentUploadLimitKBps = 256
        settings.seedingMode = .ratio
        settings.targetRatio = 2.5
        settings.save(to: defaults)

        let engineConfig = settings.makeEngineConfiguration()
        XCTAssertTrue(engineConfig.proxyEnabled)
        XCTAssertEqual(engineConfig.proxyHost, "127.0.0.1")
        XCTAssertEqual(engineConfig.proxyPort, 8888)
        XCTAssertNotNil(engineConfig.connectionProxyDictionary)
        XCTAssertEqual(engineConfig.globalBandwidthLimitBytesPerSecond, 1024 * 1024)
        XCTAssertEqual(engineConfig.torrentUploadRateLimit, 256 * 1024)
        XCTAssertEqual(engineConfig.defaultSeedingPreference.targetRatio, 2.5)

        let engine = try DownloadEngine(configuration: engineConfig, storageDirectoryURL: tempDir)
        let vm = DownloadManagerViewModel(engine: engine, userDefaults: defaults)
        XCTAssertEqual(vm.downloadsDirectoryURL.standardizedFileURL.path, customDownloadsDir.standardizedFileURL.path)

        let videoDir = try vm.categoryDownloadsDirectory(for: .videos)
        XCTAssertEqual(videoDir.lastPathComponent, "Videos")

        try await vm.applySettings(settings)
        let updatedConfig = await engine.configuration
        XCTAssertTrue(updatedConfig.proxyEnabled)
        XCTAssertEqual(updatedConfig.proxyPort, 8888)
    }

    func testProxyProtocolAndAuthDictionary() {
        #if canImport(CFNetwork)
        let socksDict = EngineConfiguration.makeProxyDictionary(
            enabled: true,
            host: "127.0.0.1",
            port: 1080,
            protocolType: .socks5,
            username: "alice",
            password: "secret"
        )
        XCTAssertNotNil(socksDict)
        XCTAssertEqual(socksDict?[kCFProxyUsernameKey as AnyHashable] as? String, "alice")
        XCTAssertEqual(socksDict?[kCFProxyPasswordKey as AnyHashable] as? String, "secret")
        #if os(macOS)
        XCTAssertEqual(socksDict?[kCFNetworkProxiesSOCKSEnable as AnyHashable] as? Int, 1)
        XCTAssertEqual(socksDict?[kCFNetworkProxiesSOCKSProxy as AnyHashable] as? String, "127.0.0.1")
        XCTAssertEqual(socksDict?[kCFNetworkProxiesSOCKSPort as AnyHashable] as? Int, 1080)
        #else
        XCTAssertEqual(socksDict?["SOCKSEnable" as AnyHashable] as? Int, 1)
        #endif
        #endif
    }
}
