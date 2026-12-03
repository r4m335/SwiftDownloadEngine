import Foundation

/// Commands dispatched by Siri Shortcuts / App Intents to the download manager.
public enum AppIntentCommand: Codable, Equatable, Sendable {
    case addDownload(urlString: String)
    case pauseAll
    case resumeAll
}

/// Protocol adopted by the active `@MainActor` UI/ViewModel coordinator to execute App Intent commands immediately.
@MainActor
public protocol AppIntentCommandHandling: AnyObject {
    func handleIntentCommand(_ command: AppIntentCommand) async
}

/// Bridges `AppIntents` actions to the active `DownloadManagerViewModel`, queuing commands in `UserDefaults`
/// when the UI is not yet active.
public enum AppIntentCommandBridge {
    public static let pendingCommandsDefaultsKey = "SwiftDownloadEngine.AppIntents.PendingCommands"

    @MainActor
    public static weak var activeHandler: (any AppIntentCommandHandling)?

    /// Dispatches a command immediately if an active handler is attached, or persists it for next foreground activation.
    @MainActor
    @discardableResult
    public static func dispatch(
        _ command: AppIntentCommand,
        defaults: UserDefaults = .standard
    ) async -> Bool {
        if let handler = activeHandler {
            await handler.handleIntentCommand(command)
            return true
        }
        enqueuePendingCommand(command, defaults: defaults)
        return false
    }

    public static func enqueuePendingCommand(
        _ command: AppIntentCommand,
        defaults: UserDefaults = .standard
    ) {
        var existing = readPendingCommands(defaults: defaults)
        existing.append(command)
        if let data = tryLogged({ try JSONEncoder().encode(existing) }) {
            defaults.set(data, forKey: pendingCommandsDefaultsKey)
        }
    }

    public static func consumePendingCommands(defaults: UserDefaults = .standard) -> [AppIntentCommand] {
        let commands = readPendingCommands(defaults: defaults)
        if !commands.isEmpty {
            defaults.removeObject(forKey: pendingCommandsDefaultsKey)
        }
        return commands
    }

    private static func readPendingCommands(defaults: UserDefaults) -> [AppIntentCommand] {
        guard let data = defaults.data(forKey: pendingCommandsDefaultsKey),
              let decoded = tryLogged({ try JSONDecoder().decode([AppIntentCommand].self, from: data) }) else {
            return []
        }
        return decoded
    }
}
