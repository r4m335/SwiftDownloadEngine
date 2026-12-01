#if canImport(WidgetKit) && canImport(SwiftUI)
import SwiftUI
import WidgetKit
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import DownloadLiveActivityKit
#endif

struct WidgetTransferItem: Codable, Identifiable {
    let id: String
    let name: String
    let progressFraction: Double
    let speedBytesPerSecond: Double
    let stateLabel: String
    let isTorrent: Bool
}

struct WidgetDownloadsSnapshot: Codable {
    let updatedAt: Date
    let activeCount: Int
    let totalDownloadSpeedBytesPerSecond: Double
    let items: [WidgetTransferItem]

    static let empty = WidgetDownloadsSnapshot(
        updatedAt: Date(),
        activeCount: 0,
        totalDownloadSpeedBytesPerSecond: 0,
        items: []
    )

    static let sample = WidgetDownloadsSnapshot(
        updatedAt: Date(),
        activeCount: 2,
        totalDownloadSpeedBytesPerSecond: 4_250_000,
        items: [
            WidgetTransferItem(
                id: "sample-1",
                name: "ubuntu-24.04-desktop.iso",
                progressFraction: 0.64,
                speedBytesPerSecond: 3_100_000,
                stateLabel: "Downloading",
                isTorrent: true
            ),
            WidgetTransferItem(
                id: "sample-2",
                name: "lecture-recording.mp4",
                progressFraction: 0.28,
                speedBytesPerSecond: 1_150_000,
                stateLabel: "Downloading",
                isTorrent: false
            )
        ]
    )
}

struct ActiveDownloadsEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetDownloadsSnapshot
}

struct ActiveDownloadsProvider: TimelineProvider {
    private static let appGroupIdentifier = "group.com.r4m335.SwiftDownloadEngine"
    private static let snapshotKey = "SwiftDownloadEngine.Widget.ActiveDownloadsSnapshot"

    func placeholder(in context: Context) -> ActiveDownloadsEntry {
        ActiveDownloadsEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (ActiveDownloadsEntry) -> Void) {
        let snapshot = context.isPreview ? .sample : loadSnapshot()
        completion(ActiveDownloadsEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ActiveDownloadsEntry>) -> Void) {
        let snapshot = loadSnapshot()
        let entry = ActiveDownloadsEntry(date: Date(), snapshot: snapshot)
        let refreshMinutes = snapshot.activeCount > 0 ? 5 : 30
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: refreshMinutes, to: Date()) ?? Date().addingTimeInterval(300)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadSnapshot() -> WidgetDownloadsSnapshot {
        let defaults = UserDefaults(suiteName: Self.appGroupIdentifier) ?? .standard
        guard let data = defaults.data(forKey: Self.snapshotKey),
              let decoded = try? JSONDecoder().decode(WidgetDownloadsSnapshot.self, from: data) else {
            return .empty
        }
        return decoded
    }
}

struct ActiveDownloadsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ActiveDownloadsEntry

    var body: some View {
        Group {
            if family == .systemSmall {
                smallView
            } else {
                mediumView
            }
        }
        .padding(12)
        .widgetURL(URL(string: "swiftdownloadengine://downloads"))
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundColor(.blue)
                Text("Downloads")
                    .font(.caption.weight(.semibold))
                Spacer()
            }

            if let first = entry.snapshot.items.first {
                Text("\(entry.snapshot.activeCount) active")
                    .font(.headline)
                Text(first.name)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundColor(.secondary)
                ProgressView(value: first.progressFraction)
                    .tint(.blue)
                Text(formatSpeed(entry.snapshot.totalDownloadSpeedBytesPerSecond))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.blue)
            } else {
                Spacer()
                Text("No active downloads")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
        }
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("\(entry.snapshot.activeCount) Active", systemImage: "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.blue)
                Spacer()
                Text(formatSpeed(entry.snapshot.totalDownloadSpeedBytesPerSecond))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            if entry.snapshot.items.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("No active downloads")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                ForEach(entry.snapshot.items.prefix(3)) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Image(systemName: item.isTorrent ? "arrow.triangle.branch" : "doc.fill")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(item.name)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((item.progressFraction * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: item.progressFraction)
                            .tint(item.isTorrent ? .purple : .blue)
                    }
                }
            }
        }
    }

    private func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "0 B/s" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return "\(formatter.string(fromByteCount: Int64(bytesPerSecond)))/s"
    }
}

@main
struct ActiveDownloadsWidgetBundle: WidgetBundle {
    var body: some Widget {
        ActiveDownloadsWidget()
        #if canImport(ActivityKit) && os(iOS)
        if #available(iOSApplicationExtension 16.1, *) {
            DownloadLiveActivityWidget()
        }
        #endif
    }
}

#if canImport(ActivityKit) && os(iOS)
@available(iOSApplicationExtension 16.1, *)
struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadLiveActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: context.state.isCompleted ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .foregroundColor(context.state.isCompleted ? .green : .blue)
                    Text(context.state.isCompleted ? "Download Complete" : "\(context.state.activeCount) Active Download(s)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(formatSpeed(context.state.speedBytesPerSecond))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                Text(context.state.primaryTitle)
                    .font(.caption)
                    .lineLimit(1)
                ProgressView(value: context.state.progressFraction)
                    .tint(context.state.isCompleted ? .green : .blue)
            }
            .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("\(context.state.activeCount)", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.blue)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(formatSpeed(context.state.speedBytesPerSecond))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.primaryTitle)
                            .font(.caption2)
                            .lineLimit(1)
                        ProgressView(value: context.state.progressFraction)
                            .tint(.blue)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isCompleted ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .foregroundColor(context.state.isCompleted ? .green : .blue)
            } compactTrailing: {
                Text("\(Int((context.state.progressFraction * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundColor(.blue)
            }
            .widgetURL(URL(string: "swiftdownloadengine://downloads"))
        }
    }

    private func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "0 B/s" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return "\(formatter.string(fromByteCount: Int64(bytesPerSecond)))/s"
    }
}
#endif

struct ActiveDownloadsWidget: Widget {
    let kind: String = "ActiveDownloadsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ActiveDownloadsProvider()) { entry in
            if #available(iOS 17.0, *) {
                ActiveDownloadsWidgetView(entry: entry)
                    .containerBackground(.fill.tertiary, for: .widget)
            } else {
                ActiveDownloadsWidgetView(entry: entry)
            }
        }
        .configurationDisplayName("Active Downloads")
        .description("Monitor active HTTP and BitTorrent downloads from your Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
#endif
