import Foundation
import DownloadLiveActivityKit
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// Platform-independent state snapshot used to drive the ActivityKit Live Activity.
public struct DownloadLiveActivityState: Equatable, Sendable {
    public let activeCount: Int
    public let primaryTitle: String
    public let progressFraction: Double
    public let speedBytesPerSecond: Double
    public let isCompleted: Bool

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

/// Manages the lifecycle of the iOS Lock Screen / Dynamic Island Live Activity for active downloads.
@MainActor
public final class DownloadLiveActivityCoordinator {
    private var lastSyncedState: DownloadLiveActivityState?
    private var hadActiveDownloads = false

    #if canImport(ActivityKit) && os(iOS)
    private var activeActivityID: String?
    private var hasLoggedLiveActivityUnavailable = false
    #endif

    public init() {}

    /// Builds an aggregate Live Activity state from the current transfer list.
    /// Returns `nil` when no downloads are active.
    public static func buildState(from transfers: [UnifiedTransfer]) -> DownloadLiveActivityState? {
        let active = transfers.filter { $0.state == .downloading || $0.state == .queued }
        guard !active.isEmpty else { return nil }

        let downloading = active.filter { $0.state == .downloading }
        let primary = downloading.max(by: { $0.downloadSpeedBytesPerSecond < $1.downloadSpeedBytesPerSecond }) ?? active[0]
        let totalSpeed = downloading.reduce(0.0) { $0 + max(0.0, $1.downloadSpeedBytesPerSecond) }
        let avgProgress = active.reduce(0.0) { $0 + min(1.0, max(0.0, $1.progressFraction)) } / Double(active.count)

        return DownloadLiveActivityState(
            activeCount: active.count,
            primaryTitle: primary.name,
            progressFraction: avgProgress,
            speedBytesPerSecond: totalSpeed,
            isCompleted: false
        )
    }

    public func sync(transfers: [UnifiedTransfer]) {
        let nextState = Self.buildState(from: transfers)
        guard nextState != lastSyncedState else { return }

        if let nextState {
            hadActiveDownloads = true
            lastSyncedState = nextState
            startOrUpdateActivity(with: nextState)
        } else if hadActiveDownloads {
            hadActiveDownloads = false
            lastSyncedState = nil
            let finalTitle = transfers.first(where: { $0.state == .completed })?.name ?? "Downloads"
            endActivity(finalTitle: finalTitle)
        }
    }

    private func startOrUpdateActivity(with state: DownloadLiveActivityState) {
        #if canImport(ActivityKit) && os(iOS)
        guard #available(iOS 16.1, *),
              !hasLoggedLiveActivityUnavailable,
              Bundle.main.bundleIdentifier != nil,
              NSClassFromString("XCTest") == nil,
              (Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool) == true,
              ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let contentState = DownloadLiveActivityAttributes.ContentState(
            activeCount: state.activeCount,
            primaryTitle: state.primaryTitle,
            progressFraction: state.progressFraction,
            speedBytesPerSecond: state.speedBytesPerSecond,
            isCompleted: state.isCompleted
        )

        if let activityID = activeActivityID,
           let existing = Activity<DownloadLiveActivityAttributes>.activities.first(where: { $0.id == activityID }) {
            Task {
                if #available(iOS 16.2, *) {
                    await existing.update(ActivityContent(state: contentState, staleDate: nil))
                } else {
                    await existing.update(using: contentState)
                }
            }
            return
        }

        do {
            let attributes = DownloadLiveActivityAttributes(startedAt: Date())
            let activity: Activity<DownloadLiveActivityAttributes>
            if #available(iOS 16.2, *) {
                activity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: contentState, staleDate: nil),
                    pushType: nil
                )
            } else {
                activity = try Activity.request(
                    attributes: attributes,
                    contentState: contentState,
                    pushType: nil
                )
            }
            activeActivityID = activity.id
        } catch {
            if !hasLoggedLiveActivityUnavailable {
                hasLoggedLiveActivityUnavailable = true
                PipelineLogger.shared.log(
                    stage: .ui,
                    message: "[DownloadLiveActivityCoordinator] Live Activity unavailable: \(error.localizedDescription)"
                )
            }
        }
        #endif
    }

    private func endActivity(finalTitle: String) {
        #if canImport(ActivityKit) && os(iOS)
        guard #available(iOS 16.1, *),
              let activityID = activeActivityID,
              let existing = Activity<DownloadLiveActivityAttributes>.activities.first(where: { $0.id == activityID }) else {
            activeActivityID = nil
            return
        }
        activeActivityID = nil
        let finalState = DownloadLiveActivityAttributes.ContentState(
            activeCount: 0,
            primaryTitle: finalTitle,
            progressFraction: 1.0,
            speedBytesPerSecond: 0,
            isCompleted: true
        )
        Task {
            if #available(iOS 16.2, *) {
                await existing.end(ActivityContent(state: finalState, staleDate: nil), dismissalPolicy: .default)
            } else {
                await existing.end(using: finalState, dismissalPolicy: .default)
            }
        }
        #endif
    }
}
