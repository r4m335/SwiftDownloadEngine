import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

@available(iOS 16.1, *)
public struct DownloadLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var activeCount: Int
        public var primaryTitle: String
        public var progressFraction: Double
        public var speedBytesPerSecond: Double
        public var isCompleted: Bool

        public init(
            activeCount: Int,
            primaryTitle: String,
            progressFraction: Double,
            speedBytesPerSecond: Double,
            isCompleted: Bool = false
        ) {
            self.activeCount = activeCount
            self.primaryTitle = primaryTitle
            self.progressFraction = progressFraction
            self.speedBytesPerSecond = speedBytesPerSecond
            self.isCompleted = isCompleted
        }
    }

    public let startedAt: Date

    public init(startedAt: Date = Date()) {
        self.startedAt = startedAt
    }
}
#endif
