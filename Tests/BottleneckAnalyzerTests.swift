import XCTest
@testable import DownloadEngineKit

final class BottleneckAnalyzerTests: XCTestCase {
    func testHostCapabilitiesStorePersistsAndClearsHostLimits() {
        let suiteName = "BottleneckTests_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostCapabilitiesStore(userDefaults: defaults, storageKey: "host_limits")
        store.recordHostCapabilities(
            host: "CDN.Example.com",
            supportsByteRanges: false,
            observedConnectionCap: 1,
            rateLimited: true
        )

        let reloaded = HostCapabilitiesStore(userDefaults: defaults, storageKey: "host_limits")
        let rec = reloaded.record(forHost: "cdn.example.com")
        XCTAssertNotNil(rec)
        XCTAssertEqual(rec?.supportsByteRanges, false)
        XCTAssertEqual(rec?.observedConnectionCap, 1)
        XCTAssertNotNil(rec?.lastRateLimitedAt)

        reloaded.clearHost("cdn.example.com")
        XCTAssertNil(reloaded.record(forHost: "cdn.example.com"))
    }

    func testTransferBottleneckAnalyzerDetectsAllLimitingFactors() {
        let suiteName = "BottleneckTests_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostCapabilitiesStore(userDefaults: defaults, storageKey: "host_limits")
        store.recordHostCapabilities(
            host: "slow.example.com",
            supportsByteRanges: false,
            observedConnectionCap: 1,
            rateLimited: true
        )

        var settings = AppSettings.default
        settings.allowCellular = false
        settings.enableGlobalSpeedLimit = true
        settings.globalSpeedLimitKBps = 512
        settings.throttleOnLowPowerMode = true

        let report = TransferBottleneckAnalyzer.analyze(
            transferName: "archive.zip",
            sourceURL: URL(string: "https://slow.example.com/archive.zip"),
            isTorrent: false,
            canResume: false,
            transferSpeedLimitBps: nil,
            networkPolicy: DownloadNetworkPolicy(),
            appSettings: settings,
            isLowPowerMode: true,
            batteryLevel: 0.15,
            isChargingOrFull: false,
            isOnCellularOrExpensive: true,
            hostStore: store
        )

        let ids = Set(report.factors.map(\.id))
        XCTAssertTrue(ids.contains("server_rate_limit"))
        XCTAssertTrue(ids.contains("host_connection_cap"))
        XCTAssertTrue(ids.contains("missing_resume"))
        XCTAssertTrue(ids.contains("wifi_only"))
        XCTAssertTrue(ids.contains("global_speed_limit"))
        XCTAssertTrue(ids.contains("power_state"))
        XCTAssertNotNil(report.rememberedHostLimits)
        XCTAssertGreaterThanOrEqual(report.limitingCount, 5)
    }
}
