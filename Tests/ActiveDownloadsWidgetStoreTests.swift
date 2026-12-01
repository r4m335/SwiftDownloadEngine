import XCTest
@testable import DownloadEngineKit

final class ActiveDownloadsWidgetStoreTests: XCTestCase {
    func testBuildSnapshotFiltersAndSortsActiveTransfers() {
        let now = Date()
        let downloadingFast = UnifiedTransfer(from: DownloadSnapshot(
            id: "fast",
            url: URL(string: "https://example.com/fast.iso")!,
            destinationURL: URL(fileURLWithPath: "/tmp/fast.iso"),
            totalSize: 1_000,
            completedBytes: 500,
            state: .downloading,
            currentBytesPerSecond: 2_000_000,
            enqueuedAt: now
        ))
        let downloadingSlow = UnifiedTransfer(from: DownloadSnapshot(
            id: "slow",
            url: URL(string: "https://example.com/slow.zip")!,
            destinationURL: URL(fileURLWithPath: "/tmp/slow.zip"),
            totalSize: 1_000,
            completedBytes: 250,
            state: .downloading,
            currentBytesPerSecond: 500_000,
            enqueuedAt: now
        ))
        let completed = UnifiedTransfer(from: DownloadSnapshot(
            id: "done",
            url: URL(string: "https://example.com/done.zip")!,
            destinationURL: URL(fileURLWithPath: "/tmp/done.zip"),
            totalSize: 1_000,
            completedBytes: 1_000,
            state: .completed,
            currentBytesPerSecond: 0,
            enqueuedAt: now
        ))
        let queued = UnifiedTransfer(from: DownloadSnapshot(
            id: "queued",
            url: URL(string: "https://example.com/queued.mp4")!,
            destinationURL: URL(fileURLWithPath: "/tmp/queued.mp4"),
            totalSize: 1_000,
            completedBytes: 0,
            state: .pending,
            currentBytesPerSecond: 0,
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
