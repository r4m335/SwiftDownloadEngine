#if canImport(AppIntents)
import AppIntents
import Foundation

@available(iOS 16.0, macOS 13.0, *)
public struct AddDownloadIntent: AppIntent {
    public static var title: LocalizedStringResource = "Add Download"
    public static var description = IntentDescription("Opens LID Download Manager with a URL or magnet link ready to download.")
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "URL")
    public var url: URL

    public init() {}

    public init(url: URL) {
        self.url = url
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = await AppIntentCommandBridge.dispatch(.addDownload(urlString: url.absoluteString))
        return .result(dialog: "Added \(url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent) to LID Download Manager.")
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct PauseAllDownloadsIntent: AppIntent {
    public static var title: LocalizedStringResource = "Pause All Downloads"
    public static var description = IntentDescription("Pauses all active HTTP and BitTorrent downloads.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = await AppIntentCommandBridge.dispatch(.pauseAll)
        return .result(dialog: "Paused all active downloads.")
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct ResumeAllDownloadsIntent: AppIntent {
    public static var title: LocalizedStringResource = "Resume All Downloads"
    public static var description = IntentDescription("Resumes all paused HTTP and BitTorrent downloads.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = await AppIntentCommandBridge.dispatch(.resumeAll)
        return .result(dialog: "Resumed paused downloads.")
    }
}

@available(iOS 16.0, macOS 13.0, *)
public struct DownloadManagerShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddDownloadIntent(),
            phrases: [
                "Add download in \(.applicationName)",
                "Download link with \(.applicationName)"
            ],
            shortTitle: "Add Download",
            systemImageName: "arrow.down.circle"
        )
        AppShortcut(
            intent: PauseAllDownloadsIntent(),
            phrases: [
                "Pause all downloads in \(.applicationName)",
                "Pause downloads in \(.applicationName)"
            ],
            shortTitle: "Pause All",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeAllDownloadsIntent(),
            phrases: [
                "Resume all downloads in \(.applicationName)",
                "Resume downloads in \(.applicationName)"
            ],
            shortTitle: "Resume All",
            systemImageName: "play.circle"
        )
    }
}
#endif
