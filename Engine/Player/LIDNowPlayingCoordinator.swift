import Foundation

#if canImport(MediaPlayer)
import MediaPlayer
#endif

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Coordinates lock-screen and Control Center Now Playing information and remote media controls.
@MainActor
public final class LIDNowPlayingCoordinator {

    public static let shared = LIDNowPlayingCoordinator()

    private var isConfigured = false
    private var onPlayHandler: (@MainActor () -> Void)?
    private var onPauseHandler: (@MainActor () -> Void)?
    private var onTogglePlayPauseHandler: (@MainActor () -> Void)?
    private var onSeekToHandler: (@MainActor (Double) -> Void)?
    private var onSkipHandler: (@MainActor (Double) -> Void)?

    public init() {}

    /// Configure or update remote command center handlers.
    /// Safe to call across multiple `LIDPlaybackEngine` lifetimes without leaving stale handlers.
    public func setupRemoteCommands(
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onTogglePlayPause: @escaping @MainActor () -> Void,
        onSeekTo: @escaping @MainActor (Double) -> Void,
        onSkip: @escaping @MainActor (Double) -> Void
    ) {
        self.onPlayHandler = onPlay
        self.onPauseHandler = onPause
        self.onTogglePlayPauseHandler = onTogglePlayPause
        self.onSeekToHandler = onSeekTo
        self.onSkipHandler = onSkip

        #if canImport(MediaPlayer)
        guard !isConfigured else { return }
        isConfigured = true

        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPlayHandler?() }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPauseHandler?() }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onTogglePlayPauseHandler?() }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let posEvent = event as? MPChangePlaybackPositionCommandEvent {
                Task { @MainActor [weak self] in self?.onSeekToHandler?(posEvent.positionTime) }
                return .success
            }
            return .commandFailed
        }

        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [10.0]
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onSkipHandler?(10.0) }
            return .success
        }

        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [10.0]
        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onSkipHandler?(-10.0) }
            return .success
        }
        #endif
    }

    /// Update lock screen now playing metadata.
    public func updateNowPlaying(
        title: String,
        duration: Double,
        currentTime: Double,
        playbackRate: Float
    ) {
        #if canImport(MediaPlayer)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: Double(playbackRate)
        ]

        if duration.isFinite && !duration.isNaN && duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        if currentTime.isFinite && !currentTime.isNaN && currentTime >= 0 {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }

    /// Clear now playing info when player stops.
    public func clearNowPlaying() {
        #if canImport(MediaPlayer)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #endif
    }
}
