import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Combine)
import Combine
#endif

#if canImport(VLCKit)
import VLCKit

final class LIDVLCLoggingBridge: NSObject, VLCLogging {
    static let shared = LIDVLCLoggingBridge()
    private static let sessionLock = NSLock()
    private static var _activeSessionId: String = "IDLE"
    private static var lastDemuxGetTimeSessionId: String?
    private static var lastMessageKey: String?
    private static var lastMessageTimestamp: CFAbsoluteTime = 0
    static var activeSessionId: String {
        get {
            sessionLock.lock()
            defer { sessionLock.unlock() }
            return _activeSessionId
        }
        set {
            sessionLock.lock()
            defer { sessionLock.unlock() }
            _activeSessionId = newValue
        }
    }
    var level: VLCLogLevel = .debug

    func handleMessage(_ message: String, logLevel level: VLCLogLevel, context: VLCLogContext?) {
        let module = context?.module ?? "core"
        let modLower = module.lowercased()

        let category: String
        if modLower.contains("video") || modLower.contains("vout") || modLower.contains("gl") || modLower.contains("metal") || modLower.contains("display") {
            category = "VideoRenderer"
        } else if modLower.contains("codec") || modLower.contains("vt") || modLower.contains("avcodec") || modLower.contains("decoder") {
            category = "VideoDecoder"
        } else if modLower.contains("ts") || modLower.contains("demux") || modLower.contains("es") {
            category = "PlayerEngine"
        } else if level == .error {
            category = "PlayerError"
        } else {
            return
        }

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let effectiveCategory: String
        let sessionId: String
        let now = CFAbsoluteTimeGetCurrent()
        LIDVLCLoggingBridge.sessionLock.lock()
        sessionId = LIDVLCLoggingBridge._activeSessionId
        if trimmed.contains("DEMUX_GET_TIME") {
            if LIDVLCLoggingBridge.lastDemuxGetTimeSessionId == sessionId {
                LIDVLCLoggingBridge.sessionLock.unlock()
                return
            }
            LIDVLCLoggingBridge.lastDemuxGetTimeSessionId = sessionId
            effectiveCategory = "PlayerEngine"
        } else {
            effectiveCategory = category
            let key = "\(effectiveCategory)|\(module)|\(trimmed)"
            if LIDVLCLoggingBridge.lastMessageKey == key && (now - LIDVLCLoggingBridge.lastMessageTimestamp) < 1.0 {
                LIDVLCLoggingBridge.sessionLock.unlock()
                return
            }
            LIDVLCLoggingBridge.lastMessageKey = key
            LIDVLCLoggingBridge.lastMessageTimestamp = now
        }
        LIDVLCLoggingBridge.sessionLock.unlock()

        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: effectiveCategory,
            message: "[libVLC:\(module)] \(trimmed)"
        )
    }
}

/// Concrete VLCKit (libVLC 4.x) playback backend implementing `LIDMediaEngineProtocol`.
/// Delivers universal container and codec demuxing (MPEG-TS, MKV, AVI, WebM, FLV, WMV, etc.)
/// without reliance on Apple AVFoundation container limitations.
@MainActor
public final class LIDVLCKitBackend: NSObject, LIDMediaEngineProtocol, VLCMediaPlayerDelegate {

    public let backendType: LIDMediaEngineBackendType = .vlcKit
    public weak var delegate: LIDMediaEngineDelegate?
    public var activeSessionId: String = "IDLE"
    public var activeSessionGeneration: UInt64 = 0
    private var currentMediaIsTS: Bool = false

    public var videoTrackCount: Int {
        player.videoTracks.count
    }

    public var hasAttachedDrawable: Bool {
        #if canImport(UIKit)
        return currentRenderingView != nil && player.drawable != nil
        #else
        return true
        #endif
    }

    public private(set) var playbackState: LIDPlaybackState = .idle
    public private(set) var currentPositionSeconds: Double = 0.0
    public private(set) var durationSeconds: Double = 0.0
    public private(set) var bufferedDurationSeconds: Double = 0.0

    public var playbackRate: Double = 1.0 {
        didSet {
            player.rate = Float(playbackRate)
        }
    }

    public var playbackSpeed: LIDPlaybackSpeed {
        get {
            LIDPlaybackSpeed.fromRate(playbackRate)
        }
        set {
            self.playbackRate = newValue.rawValue
        }
    }

    public private(set) var subtitleDelaySeconds: Double = 0.0

    public var volume: Float {
        get {
            guard let audio = player.audio else { return 1.0 }
            return Float(audio.volume) / 100.0
        }
        set {
            let clamped = max(0.0, min(1.0, newValue))
            player.audio?.volume = Int32(clamped * 100.0)
        }
    }

    public var isMuted: Bool {
        get {
            player.audio?.isMuted ?? false
        }
        set {
            player.audio?.isMuted = newValue
        }
    }

    public var supportsPictureInPicture: Bool {
        // VLCKit on iOS renders to a drawable UIView and does not use AVPictureInPictureController
        return false
    }

    public func setAspectRatio(_ ratio: LIDAspectRatio) {
        #if canImport(VLCKit)
        switch ratio {
        case .original:
            player.videoAspectRatio = nil
            player.videoFitMode = .smaller
        case .fit16x9:
            player.videoAspectRatio = "16:9"
            player.videoFitMode = .smaller
        case .fit4x3:
            player.videoAspectRatio = "4:3"
            player.videoFitMode = .smaller
        case .fill:
            player.videoAspectRatio = nil
            player.videoFitMode = .larger
        case .stretch:
            player.videoAspectRatio = nil
            player.videoFitMode = .width
        }
        #endif
    }

    private var player: VLCMediaPlayer
    private var currentLoadedSource: LIDPlayerSource?
    private weak var currentRenderingView: UIView?
    private var pendingResumePositionSeconds: Double? = nil
    private var hasLoggedFirstFramePresentation: Bool = false
    private var lastNativeSeekTimestamp: CFAbsoluteTime = 0
    private var pendingCoalescedSeekSeconds: Double? = nil
    private var coalescedSeekTask: Task<Void, Never>? = nil

    public override init() {
        self.player = VLCMediaPlayer()
        super.init()
        self.player.delegate = self
        VLCLibrary.shared().loggers = [LIDVLCLoggingBridge.shared]
    }

    // MARK: - Playback Control APIs

    public func load(source: LIDPlayerSource, autoPlay: Bool) {
        // 1. Decouple and terminate any previous player instance to prevent async teardown interference
        self.player.delegate = nil
        self.player.stop()
        self.player.drawable = nil
        self.player.media = nil

        // 2. Instantiate a fresh VLCMediaPlayer instance for this session
        self.player = VLCMediaPlayer()
        self.player.delegate = self
        self.player.rate = Float(playbackRate)
        self.player.audio?.volume = Int32(volume * 100.0)
        if self.subtitleDelaySeconds != 0 {
            self.player.currentVideoSubTitleDelay = Int(self.subtitleDelaySeconds * 1_000_000)
        }

        LIDVLCLoggingBridge.activeSessionId = activeSessionId
        self.currentLoadedSource = source
        self.hasLoggedFirstFramePresentation = false
        self.playbackState = .loading
        delegate?.engineDidUpdateState(self, state: self.playbackState)

        guard let targetURL = source.url else {
            let error = "Media source provides no valid URL"
            self.playbackState = .failed(error: error)
            delegate?.engineDidFail(self, error: error)
            return
        }

        guard let media = VLCMedia(url: targetURL) else {
            let error = "Failed to create VLCMedia for \(targetURL.lastPathComponent)"
            self.playbackState = .failed(error: error)
            delegate?.engineDidFail(self, error: error)
            return
        }

        // Permit hardware decoding and normal frame dropping so rapid seeks do not stall ES buffers
        let ext = targetURL.pathExtension.lowercased()
        let isTransportStream = (ext == "ts" || ext == "m2ts" || ext == "mts")
        self.currentMediaIsTS = isTransportStream

        var mediaOptions: [String: Any] = [
            ":avcodec-hw": "any",
            ":drop-late-frames": true,
            ":skip-frames": true,
            ":file-caching": isTransportStream ? 500 : 300,
            ":network-caching": 1000
        ]
        if isTransportStream {
            mediaOptions[":ts-trust-pcr"] = false
            mediaOptions[":ts-seek-percent"] = true
            mediaOptions[":ts-es-id-pid"] = true
        }
        media.addOptions(mediaOptions)

        // Inject request headers if present (from networkStream headers or source requestContext)
        var effectiveHeaders: [String: String] = [:]
        if case .networkStream(_, let headers, _) = source {
            effectiveHeaders = headers
        } else if let reqContext = source.requestContext {
            effectiveHeaders = reqContext.effectiveHeaders(for: targetURL)
        }

        if !effectiveHeaders.isEmpty {
            if let ua = effectiveHeaders["User-Agent"] ?? source.requestContext?.userAgent {
                media.addOptions(["--http-user-agent": ua])
            }
            if let ref = effectiveHeaders["Referer"] ?? source.requestContext?.referer {
                media.addOptions(["--http-referrer": ref])
            }
            if let cookie = effectiveHeaders["Cookie"], !cookie.isEmpty {
                media.addOptions(["--http-header": "Cookie: \(cookie)"])
            }
            if let origin = effectiveHeaders["Origin"], !origin.isEmpty {
                media.addOptions(["--http-header": "Origin: \(origin)"])
            }
            for (k, v) in effectiveHeaders where k.caseInsensitiveCompare("Cookie") != .orderedSame &&
                                                 k.caseInsensitiveCompare("Origin") != .orderedSame &&
                                                 k.caseInsensitiveCompare("Referer") != .orderedSame &&
                                                 k.caseInsensitiveCompare("User-Agent") != .orderedSame {
                media.addOptions(["--http-header": "\(k): \(v)"])
            }
        }

        #if canImport(UIKit)
        if let view = currentRenderingView {
            // Remove any orphaned subviews left over from previous sessions
            for subview in view.subviews {
                subview.removeFromSuperview()
            }
            self.player.drawable = view
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "VideoRenderer",
                message: "Fresh VLCMediaPlayer created; drawable assigned before media [\(Unmanaged.passUnretained(view).toOpaque())], viewBounds=\(view.bounds)"
            )
        }
        #endif

        self.player.media = media
        if isTransportStream && targetURL.isFileURL {
            let estimatedTSDuration = MPEGTSRemuxer.estimateMPEGTSDurationSync(fileURL: targetURL)
            if estimatedTSDuration > 0 {
                self.durationSeconds = estimatedTSDuration
                delegate?.engineDidUpdateTime(self, currentSeconds: 0.0, durationSeconds: estimatedTSDuration)
            }
        }

        if autoPlay {
            self.play()
        }
    }

    public func play() {
        guard currentLoadedSource != nil else { return }
        #if canImport(UIKit)
        if let view = currentRenderingView, self.player.drawable == nil {
            self.player.drawable = view
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "VideoRenderer",
                message: "VLCKit drawable re-attached before play() with view [\(Unmanaged.passUnretained(view).toOpaque())]"
            )
        }
        #endif
        player.play()
        self.playbackState = .playing
        delegate?.engineDidUpdateState(self, state: self.playbackState)
    }

    public func pause() {
        guard currentLoadedSource != nil else { return }
        player.pause()
        self.playbackState = .paused
        delegate?.engineDidUpdateState(self, state: self.playbackState)
    }

    public func stop() {
        coalescedSeekTask?.cancel()
        coalescedSeekTask = nil
        pendingCoalescedSeekSeconds = nil
        player.stop()
        player.media = nil
        self.currentLoadedSource = nil
        self.activeSessionGeneration = 0
        self.currentPositionSeconds = 0.0
        self.durationSeconds = 0.0
        self.bufferedDurationSeconds = 0.0
        self.hasLoggedFirstFramePresentation = false
        self.playbackState = .idle
        delegate?.engineDidUpdateState(self, state: .idle)
    }

    public func seek(to seconds: Double) {
        if durationSeconds <= 0 {
            if !currentMediaIsTS && player.isSeekable && playbackState != .loading {
                let targetSeconds = max(0.0, seconds)
                let targetMillis = Int64((targetSeconds * 1000.0).rounded())
                player.time = VLCTime(number: NSNumber(value: targetMillis))
                if playbackState == .playing && !player.isPlaying {
                    player.play()
                }
                self.currentPositionSeconds = targetSeconds
                delegate?.engineDidUpdateTime(self, currentSeconds: targetSeconds, durationSeconds: durationSeconds)
                return
            }
            self.pendingResumePositionSeconds = seconds
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "PlayerEngine",
                message: "seek(to: \(String(format: "%.1f", seconds))s) queued (duration not yet known, avoiding position 0.0 reset)"
            )
            return
        }
        let maxSeek = durationSeconds > 1.0 ? (durationSeconds - 0.5) : durationSeconds
        let clampedSeconds = max(0.0, min(maxSeek, seconds))
        self.currentPositionSeconds = clampedSeconds
        delegate?.engineDidUpdateTime(self, currentSeconds: clampedSeconds, durationSeconds: durationSeconds)

        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastNativeSeekTimestamp
        if elapsed >= 0.08 {
            coalescedSeekTask?.cancel()
            coalescedSeekTask = nil
            pendingCoalescedSeekSeconds = nil
            performNativeSeek(to: clampedSeconds)
        } else {
            pendingCoalescedSeekSeconds = clampedSeconds
            if coalescedSeekTask == nil {
                let delayNs = UInt64(max(10_000_000, (0.08 - elapsed) * 1_000_000_000))
                let targetGen = activeSessionGeneration
                coalescedSeekTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard let self = self,
                          !Task.isCancelled,
                          self.activeSessionGeneration == targetGen,
                          let finalSeconds = self.pendingCoalescedSeekSeconds else {
                        self?.coalescedSeekTask = nil
                        return
                    }
                    self.pendingCoalescedSeekSeconds = nil
                    self.coalescedSeekTask = nil
                    self.performNativeSeek(to: finalSeconds)
                }
            }
        }
    }

    private func performNativeSeek(to clampedSeconds: Double) {
        lastNativeSeekTimestamp = CFAbsoluteTimeGetCurrent()
        if currentMediaIsTS || !player.isSeekable {
            let fraction = clampedSeconds / max(0.001, durationSeconds)
            player.position = max(0.0, min(0.995, fraction))
        } else {
            let targetMillis = Int64((clampedSeconds * 1000.0).rounded())
            player.time = VLCTime(number: NSNumber(value: targetMillis))
        }
        if playbackState == .playing && !player.isPlaying {
            player.play()
        }

        if currentMediaIsTS {
            let targetSession = activeSessionGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self = self,
                      self.activeSessionGeneration == targetSession else { return }
                let tracks = self.player.audioTracks
                if !tracks.isEmpty, !tracks.contains(where: { $0.isSelected }) {
                    tracks.first?.isSelected = true
                }
            }
        }
    }

    // MARK: - Track Management

    public func getAudioTracks() -> [LIDAudioTrack] {
        let tracks = player.audioTracks
        return tracks.enumerated().map { (index, track) in
            LIDAudioTrack(
                id: track.trackId,
                displayName: track.trackName.isEmpty ? "Audio Track \(index + 1)" : track.trackName,
                languageCode: track.language,
                isDefault: track.isSelected
            )
        }
    }

    public func selectAudioTrack(id: String) {
        let tracks = player.audioTracks
        for track in tracks {
            if track.trackId == id {
                track.isSelectedExclusively = true
                break
            }
        }
    }

    public func getSubtitleTracks() -> [LIDSubtitleTrack] {
        var result: [LIDSubtitleTrack] = [.off]
        let tracks = player.textTracks
        for (index, track) in tracks.enumerated() {
            result.append(
                LIDSubtitleTrack(
                    id: track.trackId,
                    displayName: track.trackName.isEmpty ? "Subtitle \(index + 1)" : track.trackName,
                    languageCode: track.language,
                    isExternal: false
                )
            )
        }
        return result
    }

    public func selectSubtitleTrack(id: String) {
        if id == "off" || id == LIDSubtitleTrack.off.id {
            player.deselectAllTextTracks()
            return
        }
        let tracks = player.textTracks
        for track in tracks {
            if track.trackId == id {
                player.selectTextTracks([track])
                break
            }
        }
    }

    public func setSubtitleDelay(seconds: Double) {
        self.subtitleDelaySeconds = seconds
        // VLCKit delay is expressed in microseconds
        let microSeconds = Int(seconds * 1_000_000)
        player.currentVideoSubTitleDelay = microSeconds
        PipelineLogger.shared.logPlayer(
            session: activeSessionId,
            category: "SubtitleSync",
            message: "VLCKit subtitle delay set to \(String(format: "%+.2f", seconds))s (\(microSeconds) µs)"
        )
    }

    public func addExternalSubtitle(url: URL) {
        #if canImport(VLCKit)
        let slave = VLCMediaSlave(url: url, type: .subtitle, priority: 1)
        player.media?.addSlave(slave)
        #endif
    }

    // MARK: - Rendering Presentation

    #if canImport(UIKit)
    public func attachRenderingView(_ view: UIView) {
        if self.currentRenderingView === view && self.player.drawable != nil {
            return
        }
        self.currentRenderingView = view
        self.player.drawable = view
        PipelineLogger.shared.logPlayer(
            session: activeSessionId,
            category: "VideoRenderer",
            message: "VLCKit drawable attached to view [\(Unmanaged.passUnretained(view).toOpaque())]"
        )
    }

    public func detachRenderingView() {
        PipelineLogger.shared.logPlayer(
            session: activeSessionId,
            category: "VideoRenderer",
            message: "VLCKit drawable detached"
        )
        self.currentRenderingView = nil
        self.player.drawable = nil
    }

    public func updateRenderingViewBounds(_ view: UIView) {
        guard view.bounds.width > 0 && view.bounds.height > 0 else { return }
        if (self.player.drawable as? UIView) !== view {
            self.player.drawable = view
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "VideoRenderer",
                message: "Re-bound VLCKit drawable to view with real bounds: \(view.bounds)"
            )
        }
    }
    #endif

    // MARK: - VLCMediaPlayerDelegate Callbacks

    nonisolated public func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            PipelineLogger.shared.logPlayer(
                session: self.activeSessionId,
                category: "PlayerBackend",
                message: "VLCKit state changed -> \(newState.rawValue)"
            )
            switch newState {
            case .opening:
                self.playbackState = .loading
            case .playing:
                self.playbackState = .playing
                #if canImport(UIKit)
                if self.player.drawable == nil, let view = self.currentRenderingView {
                    self.player.drawable = view
                    PipelineLogger.shared.logPlayer(
                        session: self.activeSessionId,
                        category: "VideoRenderer",
                        message: "VLCKit drawable restored on state .playing with view [\(Unmanaged.passUnretained(view).toOpaque())]"
                    )
                }
                #endif
                let vTracks = self.player.videoTracks.count
                let vSize = self.player.videoSize
                let hasVOut = self.player.hasVideoOut
                #if canImport(UIKit)
                let subviewsCount = self.currentRenderingView?.subviews.count ?? 0
                let containerBounds = self.currentRenderingView?.bounds ?? .zero
                #else
                let subviewsCount = 1
                let containerBounds = CGRect(x: 0, y: 0, width: 848, height: 480)
                #endif
                PipelineLogger.shared.logPlayer(
                    session: self.activeSessionId,
                    category: "VideoRenderer",
                    message: "VLCKit rendering active: videoTracks=\(vTracks), size=\(Int(vSize.width))x\(Int(vSize.height)), hasVideoOut=\(hasVOut), drawableAttached=\(self.hasAttachedDrawable), subviews=\(subviewsCount), bounds=\(containerBounds)"
                )
                self.logVideoTrackDetails()
                self.testSnapshotCapture()

                if vTracks <= 0 {
                    PipelineLogger.shared.logPlayer(
                        session: self.activeSessionId,
                        category: "VideoRenderer",
                        message: "Notice: VLCKit playing before video track metadata was parsed; scheduling delayed track check..."
                    )
                    Task { @MainActor [weak self] in
                        do { try await Task.sleep(nanoseconds: 500_000_000) } catch { /* Task cancelled */ }
                        guard let self = self, self.playbackState.isPlaying else { return }
                        self.logVideoTrackDetails()
                    }
                }
                if let resume = self.pendingResumePositionSeconds, resume > 0 {
                    self.pendingResumePositionSeconds = nil
                    self.seek(to: resume)
                }
            case .paused:
                self.playbackState = .paused
            case .stopped, .stopping:
                self.playbackState = .ended
            case .error:
                let error = "libVLC reported playback error"
                self.playbackState = .failed(error: error)
                PipelineLogger.shared.logPlayer(
                    session: self.activeSessionId,
                    category: "PlayerError",
                    message: "libVLC reported playback error: \(error)"
                )
                self.delegate?.engineDidFail(self, error: error)
            case .nothingSpecial:
                break
            @unknown default:
                break
            }
            self.delegate?.engineDidUpdateState(self, state: self.playbackState)
        }
    }

    private func logVideoTrackDetails() {
        let tracks = player.videoTracks
        let hasVOut = player.hasVideoOut
        let vSize = player.videoSize
        PipelineLogger.shared.logPlayer(
            session: activeSessionId,
            category: "VideoDecoder",
            message: "Video track details: count=\(tracks.count), hasVideoOut=\(hasVOut), videoSize=\(Int(vSize.width))x\(Int(vSize.height))"
        )
        for (idx, track) in tracks.enumerated() {
            let codecName = track.codecName()
            let c = track.codec
            let c0 = Character(UnicodeScalar((c >> 24) & 0xFF) ?? " ")
            let c1 = Character(UnicodeScalar((c >> 16) & 0xFF) ?? " ")
            let c2 = Character(UnicodeScalar((c >> 8) & 0xFF) ?? " ")
            let c3 = Character(UnicodeScalar(c & 0xFF) ?? " ")
            let fourCC = "\(c0)\(c1)\(c2)\(c3)"
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "VideoDecoder",
                message: "Video track [\(idx)]: id='\(track.trackId)', codec='\(codecName)' [\(fourCC)], name='\(track.trackName)', desc='\(track.trackDescription ?? "")', isSelected=\(track.isSelected)"
            )
        }
    }

    private func testSnapshotCapture() {
        #if canImport(UIKit)
        let tempDir = NSTemporaryDirectory()
        let snapPath = (tempDir as NSString).appendingPathComponent("lid_vlc_test_snap.png")
        do {
            if FileManager.default.fileExists(atPath: snapPath) {
                try FileManager.default.removeItem(atPath: snapPath)
            }
        } catch {
            PipelineLogger.shared.logPlayer(session: self.activeSessionId, category: "VideoRenderer", message: "Failed to remove test snapshot at \(snapPath): \(error)")
        }
        player.saveVideoSnapshot(at: snapPath, withWidth: 0, andHeight: 0)
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { /* Task cancelled */ }
            guard let self = self else { return }
            let exists = FileManager.default.fileExists(atPath: snapPath)
            let bytes: Int64 = exists
                ? ((tryLogged({ try FileManager.default.attributesOfItem(atPath: snapPath)[.size] }) as? Int64) ?? 0)
                : 0
            PipelineLogger.shared.logPlayer(
                session: self.activeSessionId,
                category: "VideoRenderer",
                message: "VLC snapshot test: fileGenerated=\(exists), bytes=\(bytes), hasVideoOut=\(self.player.hasVideoOut)"
            )
        }
        #endif
    }

    nonisolated public func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            PipelineLogger.shared.logPlayer(
                session: self.activeSessionId,
                category: "PlayerBackend",
                message: "mediaPlayerTrackAdded: id=\(trackId), type=\(trackType.rawValue)"
            )
            if trackType == .video {
                self.logVideoTrackDetails()
            }
        }
    }

    nonisolated public func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            PipelineLogger.shared.logPlayer(
                session: self.activeSessionId,
                category: "PlayerBackend",
                message: "mediaPlayerTrackSelected: type=\(trackType.rawValue), selected=\(selectedId), unselected=\(unselectedId)"
            )
            if trackType == .video {
                self.logVideoTrackDetails()
            }
        }
    }

    nonisolated public func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let resolvedTime: Double?
            if self.currentMediaIsTS && self.durationSeconds > 0 {
                resolvedTime = Double(max(0.0, min(1.0, self.player.position))) * self.durationSeconds
            } else {
                let rawTimeSeconds: Double? = self.player.time.value.map { $0.doubleValue / 1000.0 }
                if self.durationSeconds <= 0 {
                    if let mediaLen = self.player.media?.length.value?.doubleValue, mediaLen > 0 {
                        self.durationSeconds = mediaLen / 1000.0
                    } else if let t = rawTimeSeconds, t > 2.0, self.player.position > 0.005 {
                        self.durationSeconds = t / Double(self.player.position)
                    }
                }
                if let t = rawTimeSeconds, t >= 0 {
                    resolvedTime = t
                } else if self.durationSeconds > 0 {
                    resolvedTime = Double(max(0.0, min(1.0, self.player.position))) * self.durationSeconds
                } else {
                    resolvedTime = nil
                }
            }
            if let resolvedTime {
                self.currentPositionSeconds = resolvedTime
                self.delegate?.engineDidUpdateTime(self, currentSeconds: self.currentPositionSeconds, durationSeconds: self.durationSeconds)

                if !self.hasLoggedFirstFramePresentation && self.currentPositionSeconds > 0.3 {
                    self.hasLoggedFirstFramePresentation = true
                    #if canImport(UIKit)
                    let subviewsCount = self.currentRenderingView?.subviews.count ?? 0
                    let containerBounds = self.currentRenderingView?.bounds ?? .zero
                    let hasVOut = self.player.hasVideoOut
                    PipelineLogger.shared.logPlayer(
                        session: self.activeSessionId,
                        category: "VideoRenderer",
                        message: "First frame presentation check (pos=\(String(format: "%.2f", self.currentPositionSeconds))s): hasVideoOut=\(hasVOut), containerBounds=\(containerBounds), subviewsCount=\(subviewsCount)"
                    )
                    #endif
                }
            }
        }
    }

    nonisolated public func mediaPlayerLengthChanged(_ length: Int64) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            guard length > 0 else { return }
            self.durationSeconds = Double(length) / 1000.0
            self.delegate?.engineDidUpdateTime(self, currentSeconds: self.currentPositionSeconds, durationSeconds: self.durationSeconds)

            if let pending = self.pendingResumePositionSeconds, pending > 0, self.durationSeconds > 0 {
                self.pendingResumePositionSeconds = nil
                PipelineLogger.shared.logPlayer(
                    session: self.activeSessionId,
                    category: "PlayerEngine",
                    message: "Executing queued seek to \(String(format: "%.1f", pending))s now that duration is resolved (\(String(format: "%.1f", self.durationSeconds))s)"
                )
                self.seek(to: pending)
            }
        }
    }

    nonisolated public func mediaPlayerBufferingChanged(_ progress: Float) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.bufferedDurationSeconds = self.durationSeconds * Double(progress)
            self.delegate?.engineDidUpdateBuffering(self, bufferedSeconds: self.bufferedDurationSeconds)
            if progress < 1.0 && self.playbackState != .playing {
                self.playbackState = .buffering(progress: Double(progress))
                self.delegate?.engineDidUpdateState(self, state: self.playbackState)
            }
        }
    }
}

#else

/// Stub implementation of `LIDVLCKitBackend` active when `VLCKit` framework is not linked.
/// Ensures compilation and test execution on macOS, Linux, and development environments
/// while preserving the exact `LIDMediaEngineProtocol` contract.
@MainActor
public final class LIDVLCKitBackend: NSObject, LIDMediaEngineProtocol {

    public let backendType: LIDMediaEngineBackendType = .vlcKit
    public weak var delegate: LIDMediaEngineDelegate?
    public var activeSessionId: String = "IDLE"
    public var activeSessionGeneration: UInt64 = 0
    private var currentMediaIsTS: Bool = false
    public var videoTrackCount: Int { 1 }
    public var hasAttachedDrawable: Bool { true }

    public private(set) var playbackState: LIDPlaybackState = .idle
    public private(set) var currentPositionSeconds: Double = 0.0
    public private(set) var durationSeconds: Double = 0.0
    public private(set) var bufferedDurationSeconds: Double = 0.0
    public var playbackRate: Double = 1.0
    public var playbackSpeed: LIDPlaybackSpeed = .speed1_00
    public private(set) var subtitleDelaySeconds: Double = 0.0
    public var volume: Float = 1.0
    public var isMuted: Bool = false
    public var supportsPictureInPicture: Bool { false }
    public func setAspectRatio(_ ratio: LIDAspectRatio) {}

    private var currentLoadedSource: LIDPlayerSource?
    public static let unavailableMessage = "VLCKit playback engine is not available in this build."

    public override init() {
        super.init()
    }

    public func load(source: LIDPlayerSource, autoPlay: Bool) {
        self.currentLoadedSource = source
        failWithUnavailableError()
    }

    public func play() {
        failWithUnavailableError()
    }

    private func failWithUnavailableError() {
        PipelineLogger.shared.log("[LIDVLCKitBackend] \(Self.unavailableMessage)")
        self.playbackState = .failed(error: Self.unavailableMessage)
        delegate?.engineDidUpdateState(self, state: self.playbackState)
        delegate?.engineDidFail(self, error: Self.unavailableMessage)
    }

    public func pause() {
        guard currentLoadedSource != nil else { return }
        self.playbackState = .paused
        delegate?.engineDidUpdateState(self, state: self.playbackState)
    }

    public func stop() {
        self.currentLoadedSource = nil
        self.activeSessionGeneration = 0
        self.playbackState = .idle
        delegate?.engineDidUpdateState(self, state: .idle)
    }

    public func seek(to seconds: Double) {
        self.currentPositionSeconds = seconds
        delegate?.engineDidUpdateTime(self, currentSeconds: seconds, durationSeconds: durationSeconds)
    }

    public func getAudioTracks() -> [LIDAudioTrack] { [] }
    public func selectAudioTrack(id: String) {}
    public func getSubtitleTracks() -> [LIDSubtitleTrack] { [.off] }
    public func selectSubtitleTrack(id: String) {}
    public func setSubtitleDelay(seconds: Double) {}
    public func addExternalSubtitle(url: URL) {}

    #if canImport(UIKit)
    public func attachRenderingView(_ view: UIView) {}
    public func detachRenderingView() {}
    public func updateRenderingViewBounds(_ view: UIView) {}
    #endif
}

#endif
