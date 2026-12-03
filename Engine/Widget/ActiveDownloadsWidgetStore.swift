import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Lightweight transfer item serialized for the Home-Screen Widget extension.
public struct ActiveDownloadWidgetItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let progressFraction: Double
    public let speedBytesPerSecond: Double
    public let stateLabel: String
    public let isTorrent: Bool

    public init(
        id: String,
        name: String,
        progressFraction: Double,
        speedBytesPerSecond: Double,
        stateLabel: String,
        isTorrent: Bool
    ) {
        self.id = id
        self.name = name
        self.progressFraction = progressFraction
        self.speedBytesPerSecond = speedBytesPerSecond
        self.stateLabel = stateLabel
        self.isTorrent = isTorrent
    }
}

/// Snapshot persisted to the shared App Group container for `ActiveDownloadsWidget`.
public struct ActiveDownloadsWidgetSnapshot: Codable, Equatable, Sendable {
    public let updatedAt: Date
    public let activeCount: Int
    public let totalDownloadSpeedBytesPerSecond: Double
    public let items: [ActiveDownloadWidgetItem]

    public static let empty = ActiveDownloadsWidgetSnapshot(
        updatedAt: Date(),
        activeCount: 0,
        totalDownloadSpeedBytesPerSecond: 0,
        items: []
    )

    public init(
        updatedAt: Date = Date(),
        activeCount: Int,
        totalDownloadSpeedBytesPerSecond: Double,
        items: [ActiveDownloadWidgetItem]
    ) {
        self.updatedAt = updatedAt
        self.activeCount = activeCount
        self.totalDownloadSpeedBytesPerSecond = totalDownloadSpeedBytesPerSecond
        self.items = items
    }
}

/// Persists active download summaries for the WidgetKit extension and triggers timeline reloads.
public enum ActiveDownloadsWidgetStore {
    public static let widgetKind = "ActiveDownloadsWidget"
    public static let snapshotDefaultsKey = "SwiftDownloadEngine.Widget.ActiveDownloadsSnapshot"

    public static func buildSnapshot(
        from transfers: [UnifiedTransfer],
        maxItems: Int = 5,
        now: Date = Date()
    ) -> ActiveDownloadsWidgetSnapshot {
        let activeTransfers = transfers.filter {
            $0.state == .downloading || $0.state == .queued || $0.state == .seeding
        }
        let ordered = activeTransfers.sorted { lhs, rhs in
            if (lhs.state == .downloading) != (rhs.state == .downloading) {
                return lhs.state == .downloading
            }
            return lhs.downloadSpeedBytesPerSecond > rhs.downloadSpeedBytesPerSecond
        }

        let items = ordered.prefix(max(1, maxItems)).map { transfer in
            ActiveDownloadWidgetItem(
                id: transfer.id,
                name: transfer.name,
                progressFraction: min(1.0, max(0.0, transfer.progressFraction)),
                speedBytesPerSecond: max(0.0, transfer.downloadSpeedBytesPerSecond),
                stateLabel: transfer.state.displayText,
                isTorrent: transfer.isTorrent
            )
        }

        let totalSpeed = activeTransfers
            .filter { $0.state == .downloading }
            .reduce(0.0) { $0 + max(0.0, $1.downloadSpeedBytesPerSecond) }

        return ActiveDownloadsWidgetSnapshot(
            updatedAt: now,
            activeCount: activeTransfers.count,
            totalDownloadSpeedBytesPerSecond: totalSpeed,
            items: items
        )
    }

    public static func saveSnapshot(
        _ snapshot: ActiveDownloadsWidgetSnapshot,
        defaults: UserDefaults = ShareExtensionHandoff.sharedDefaults(),
        reloadTimelines: Bool = true
    ) {
        if let data = tryLogged({ try JSONEncoder().encode(snapshot) }) {
            defaults.set(data, forKey: snapshotDefaultsKey)
        }
        #if canImport(WidgetKit)
        if reloadTimelines,
           Bundle.main.bundleIdentifier != nil,
           NSClassFromString("XCTest") == nil {
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
        #endif
    }

    public static func loadSnapshot(
        defaults: UserDefaults = ShareExtensionHandoff.sharedDefaults()
    ) -> ActiveDownloadsWidgetSnapshot {
        guard let data = defaults.data(forKey: snapshotDefaultsKey),
              let snapshot = tryLogged({ try JSONDecoder().decode(ActiveDownloadsWidgetSnapshot.self, from: data) }) else {
            return .empty
        }
        return snapshot
    }
}
