import XCTest
@testable import DownloadEngineKit

final class ActiveDownloadsWidgetStoreTests: XCTestCase {
    func testBuildSnapshotFiltersAndSortsActiveTransfers() {
        let now = Date()
        let downloadingFast = UnifiedTransfer(from: DownloadSnapshot(
            id: "fast",
            url: URL(string: "https://example.com/fast.iso")!,
            destinationURL: URL(fileURLWithPath: "/tmp/fast.iso"),
            state: .downloading,
            priority: .normal,
            completedBytes: 500,
            totalBytes: 1_000,
            progressFraction: 0.5,
            currentBytesPerSecond: 2_000_000,
            averageBytesPerSecond: 2_000_000,
            elapsedTime: 1,
            estimatedTimeRemaining: 1,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))
        let downloadingSlow = UnifiedTransfer(from: DownloadSnapshot(
            id: "slow",
            url: URL(string: "https://example.com/slow.zip")!,
            destinationURL: URL(fileURLWithPath: "/tmp/slow.zip"),
            state: .downloading,
            priority: .normal,
            completedBytes: 250,
            totalBytes: 1_000,
            progressFraction: 0.25,
            currentBytesPerSecond: 500_000,
            averageBytesPerSecond: 500_000,
            elapsedTime: 1,
            estimatedTimeRemaining: 2,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))
        let completed = UnifiedTransfer(from: DownloadSnapshot(
            id: "done",
            url: URL(string: "https://example.com/done.zip")!,
            destinationURL: URL(fileURLWithPath: "/tmp/done.zip"),
            state: .completed,
            priority: .normal,
            completedBytes: 1_000,
            totalBytes: 1_000,
            progressFraction: 1.0,
            currentBytesPerSecond: 0,
            averageBytesPerSecond: 1_000_000,
            elapsedTime: 1,
            estimatedTimeRemaining: 0,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))
        let queued = UnifiedTransfer(from: DownloadSnapshot(
            id: "queued",
            url: URL(string: "https://example.com/queued.mp4")!,
            destinationURL: URL(fileURLWithPath: "/tmp/queued.mp4"),
            state: .pending,
            priority: .normal,
            completedBytes: 0,
            totalBytes: 1_000,
            progressFraction: 0.0,
            currentBytesPerSecond: 0,
            averageBytesPerSecond: 0,
            elapsedTime: 0,
            estimatedTimeRemaining: nil,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))

        let snapshot = ActiveDownloadsWidgetStore.buildSnapshot(
            from: [completed, downloadingSlow, queued, downloadingFast],
            maxItems: 2,
            now: now
        )
        XCTAssertEqual(snapshot.activeCount, 3)
        XCTAssertEqual(snapshot.totalDownloadSpeedBytesPerSecond, 2_500_000, accuracy: 0.1)
        XCTAssertEqual(snapshot.items.map(\.id), ["fast", "slow"])
    }

    func testSaveAndLoadSnapshotRoundTrip() {
        let suiteName = "ActiveDownloadsWidgetStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let snapshot = ActiveDownloadsWidgetSnapshot(
            activeCount: 1,
            totalDownloadSpeedBytesPerSecond: 1_024_000,
            items: [
                ActiveDownloadWidgetItem(
                    id: "w-1",
                    name: "archive.zip",
                    progressFraction: 0.5,
                    speedBytesPerSecond: 1_024_000,
                    stateLabel: "Downloading",
                    isTorrent: false
                )
            ]
        )
        ActiveDownloadsWidgetStore.saveSnapshot(snapshot, defaults: defaults, reloadTimelines: false)
        let loaded = ActiveDownloadsWidgetStore.loadSnapshot(defaults: defaults)
        XCTAssertEqual(loaded.activeCount, 1)
        XCTAssertEqual(loaded.items, snapshot.items)
    }
}
