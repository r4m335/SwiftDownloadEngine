import XCTest
@testable import DownloadEngineKit

final class DownloadLiveActivityTests: XCTestCase {
    @MainActor
    func testBuildStateAggregatesActiveDownloadsAndReturnsNilWhenIdle() {
        let now = Date()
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
            averageBytesPerSecond: 1_000,
            elapsedTime: 1,
            estimatedTimeRemaining: 0,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))

        XCTAssertNil(DownloadLiveActivityCoordinator.buildState(from: [completed]))

        let active1 = UnifiedTransfer(from: DownloadSnapshot(
            id: "a1",
            url: URL(string: "https://example.com/movie.mp4")!,
            destinationURL: URL(fileURLWithPath: "/tmp/movie.mp4"),
            state: .downloading,
            priority: .normal,
            completedBytes: 600,
            totalBytes: 1_000,
            progressFraction: 0.6,
            currentBytesPerSecond: 3_000_000,
            averageBytesPerSecond: 2_500_000,
            elapsedTime: 2,
            estimatedTimeRemaining: 1,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))
        let active2 = UnifiedTransfer(from: DownloadSnapshot(
            id: "a2",
            url: URL(string: "https://example.com/notes.pdf")!,
            destinationURL: URL(fileURLWithPath: "/tmp/notes.pdf"),
            state: .downloading,
            priority: .normal,
            completedBytes: 200,
            totalBytes: 1_000,
            progressFraction: 0.2,
            currentBytesPerSecond: 1_000_000,
            averageBytesPerSecond: 1_000_000,
            elapsedTime: 2,
            estimatedTimeRemaining: 2,
            failureReason: nil,
            checksumOutcome: .notChecked,
            enqueuedAt: now
        ))

        let state = DownloadLiveActivityCoordinator.buildState(from: [completed, active2, active1])
        XCTAssertEqual(state?.activeCount, 2)
        XCTAssertEqual(state?.primaryTitle, "movie.mp4")
        XCTAssertEqual(state?.progressFraction ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(state?.speedBytesPerSecond ?? 0, 4_000_000, accuracy: 0.1)
        XCTAssertEqual(state?.isCompleted, false)

        let coordinator = DownloadLiveActivityCoordinator()
        coordinator.sync(transfers: [active1, active2])
        coordinator.sync(transfers: [completed])
    }
}
