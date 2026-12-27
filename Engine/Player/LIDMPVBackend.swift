import Foundation
#if canImport(UIKit)
import UIKit
import QuartzCore
#endif
#if canImport(Metal)
import Metal
#endif
#if canImport(Combine)
import Combine
#endif

#if canImport(Libmpv)
import Libmpv

#if canImport(UIKit)
/// CAMetalLayer-backed UIView used as the native MoltenVK/Metal drawable surface for libmpv.
public final class LIDMPVMetalView: UIView {
    public override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    public var metalLayer: CAMetalLayer {
        return self.layer as! CAMetalLayer
    }

    public private(set) var isMetalDeviceAvailable: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let ml = metalLayer
        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            ml.device = device
            isMetalDeviceAvailable = true
        } else {
            isMetalDeviceAvailable = false
            PipelineLogger.shared.logPlayer(
                session: LIDPlaybackEngine.activeSessionIdForLogging,
                category: "VideoRenderer",
                message: "MTLCreateSystemDefaultDevice() returned nil; Metal rendering surface unavailable."
            )
        }
        ml.pixelFormat = .bgra8Unorm
        #endif
        ml.framebufferOnly = true
        ml.isOpaque = true
        ml.contentsGravity = .resize
        ml.needsDisplayOnBoundsChange = true
        ml.contentsScale = UIScreen.main.scale
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        if bounds.width > 0 && bounds.height > 0 {
            let target = CGSize(
                width: (bounds.width * scale).rounded(),
                height: (bounds.height * scale).rounded()
            )
            if metalLayer.drawableSize != target {
                metalLayer.drawableSize = target
            }
        }
        CATransaction.commit()
    }
}
#endif

/// Concrete libmpv (MPVKit) playback backend implementing `LIDMediaEngineProtocol`.
/// Delivers universal container/codec demuxing, deadlock-free seeking, and VideoToolbox hardware decoding.
@MainActor
public final class LIDMPVBackend: NSObject, LIDMediaEngineProtocol {

    public let backendType: LIDMediaEngineBackendType = .mpv
    public weak var delegate: LIDMediaEngineDelegate?
    public var activeSessionId: String = "IDLE"
    public var activeSessionGeneration: UInt64 = 0

    public private(set) var playbackState: LIDPlaybackState = .idle
    public private(set) var currentPositionSeconds: Double = 0.0
    public private(set) var durationSeconds: Double = 0.0
    public private(set) var bufferedDurationSeconds: Double = 0.0
    public private(set) var activeHardwareDecoder: String = "unknown"

    public var playbackRate: Double = 1.0 {
        didSet {
            setDoubleProperty("speed", value: playbackRate)
        }
    }

    public var playbackSpeed: LIDPlaybackSpeed {
        get { LIDPlaybackSpeed.fromRate(playbackRate) }
        set { self.playbackRate = newValue.rawValue }
    }

    public var volume: Float = 1.0 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            setDoubleProperty("volume", value: Double(clamped * 100.0))
        }
    }

    public var isMuted: Bool = false {
        didSet {
            setFlagProperty("mute", value: isMuted)
        }
    }

    public var supportsPictureInPicture: Bool { false }
    public var supportsEmbeddedSubtitleDelay: Bool { true }

    public var videoTrackCount: Int {
        readTracks(matchingType: "video").count
    }

    public var hasAttachedDrawable: Bool {
        #if canImport(UIKit)
        return currentRenderingView != nil && metalView != nil
        #else
        return true
        #endif
    }

    private var mpvHandle: OpaquePointer?
    private let handleLock = NSLock()
    private var eventLoopActive: Bool = false
    private let eventQueue = DispatchQueue(label: "com.swiftdownloadengine.mpv.events", qos: .userInitiated)
    private var lastNotifiedDrawableSize: CGSize = .zero
    private var resizeResyncWorkItem: DispatchWorkItem?
    private var pausedSafetyResyncWorkItem: DispatchWorkItem?
    private var resyncRestoreWorkItem: DispatchWorkItem?

    private var currentLoadedSource: LIDPlayerSource?
    private var pendingResumePositionSeconds: Double?
    private var subtitleDelaySeconds: Double = 0.0
    private var currentAspectRatio: LIDAspectRatio = .original
    private var initializedWithNullVO: Bool = false
    private var isPausedByEngine: Bool = false

    #if canImport(UIKit)
    private weak var currentRenderingView: UIView?
    private var metalView: LIDMPVMetalView?
    #endif

    public override init() {
        super.init()
    }

    deinit {
        handleLock.lock()
        eventLoopActive = false
        let handle = mpvHandle
        mpvHandle = nil
        handleLock.unlock()
        if let handle {
            mpv_wakeup(handle)
            eventQueue.async {
                mpv_terminate_destroy(handle)
            }
        }
    }

    // MARK: - Playback Control APIs

    public func load(source: LIDPlayerSource, autoPlay: Bool) {
        teardownHandle()

        self.currentLoadedSource = source
        self.currentPositionSeconds = 0.0
        self.durationSeconds = 0.0
        self.bufferedDurationSeconds = 0.0
        self.isPausedByEngine = !autoPlay
        self.playbackState = .loading
        delegate?.engineDidUpdateState(self, state: .loading)

        guard let targetURL = source.url else {
            let error = "Media source provides no valid URL"
            self.playbackState = .failed(error: error)
            delegate?.engineDidFail(self, error: error)
            return
        }

        self.pendingResumePositionSeconds = nil

        guard let mpv = mpv_create() else {
            let error = "Failed to allocate libmpv instance"
            self.playbackState = .failed(error: error)
            delegate?.engineDidFail(self, error: error)
            return
        }

        // Core decoding, rendering & deadlock-free seeking options
        #if canImport(UIKit)
        if let container = currentRenderingView {
            let mv = ensureMetalView(in: container)
            guard mv.isMetalDeviceAvailable else {
                mpv_destroy(mpv)
                let error = "Metal device is unavailable on this device for MPV rendering"
                self.playbackState = .failed(error: error)
                delegate?.engineDidFail(self, error: error)
                return
            }
            var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(mv.metalLayer).toOpaque()))
            _ = checkMPVStatus(mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid), context: "option wid")
            _ = checkMPVStatus(mpv_set_option_string(mpv, "vo", "gpu-next"), context: "option vo=gpu-next")
            _ = checkMPVStatus(mpv_set_option_string(mpv, "gpu-api", "vulkan"), context: "option gpu-api=vulkan")
            _ = checkMPVStatus(mpv_set_option_string(mpv, "gpu-context", "moltenvk"), context: "option gpu-context=moltenvk")
            self.initializedWithNullVO = false
        } else {
            _ = checkMPVStatus(mpv_set_option_string(mpv, "vo", "null"), context: "option vo=null")
            self.initializedWithNullVO = true
        }
        #else
        _ = checkMPVStatus(mpv_set_option_string(mpv, "vo", "null"), context: "option vo=null")
        self.initializedWithNullVO = true
        #endif
        _ = checkMPVStatus(mpv_set_option_string(mpv, "hwdec", "videotoolbox,auto-safe"), context: "option hwdec")
        _ = checkMPVStatus(mpv_set_option_string(mpv, "keep-open", "yes"), context: "option keep-open")
        _ = checkMPVStatus(mpv_set_option_string(mpv, "hr-seek", "yes"), context: "option hr-seek")
        _ = checkMPVStatus(mpv_set_option_string(mpv, "cache", "yes"), context: "option cache")
        _ = checkMPVStatus(mpv_set_option_string(mpv, "demuxer-max-bytes", "50MiB"), context: "option demuxer-max-bytes")
        _ = checkMPVStatus(mpv_set_option_string(mpv, "demuxer-max-back-bytes", "25MiB"), context: "option demuxer-max-back-bytes")
        if !targetURL.isFileURL {
            _ = checkMPVStatus(mpv_set_option_string(mpv, "network-timeout", "15"), context: "option network-timeout")
            _ = checkMPVStatus(mpv_set_option_string(mpv, "stream-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_delay_max=5"), context: "option stream-lavf-o")
        }
        mpv_set_option_string(mpv, "audio-display", "no")
        mpv_set_option_string(mpv, "sub-auto", "fuzzy")
        mpv_set_option_string(mpv, "ytdl", "no")
        mpv_set_option_string(mpv, "pause", autoPlay ? "no" : "yes")

        // Request headers if present
        var effectiveHeaders: [String: String] = [:]
        if case .networkStream(_, let headers, _) = source {
            effectiveHeaders = headers
        } else if let reqContext = source.requestContext {
            effectiveHeaders = reqContext.effectiveHeaders(for: targetURL)
        }
        if !effectiveHeaders.isEmpty {
            if let ua = effectiveHeaders["User-Agent"] ?? source.requestContext?.userAgent {
                mpv_set_option_string(mpv, "user-agent", ua)
            }
            if let ref = effectiveHeaders["Referer"] ?? source.requestContext?.referer {
                mpv_set_option_string(mpv, "referrer", ref)
            }
            let extraFields = effectiveHeaders.compactMap { k, v -> String? in
                if k.caseInsensitiveCompare("User-Agent") == .orderedSame ||
                    k.caseInsensitiveCompare("Referer") == .orderedSame {
                    return nil
                }
                return "\(k): \(v)"
            }
            if !extraFields.isEmpty {
                setStringArrayOption(mpv, name: "http-header-fields", values: extraFields)
            }
        }

        let initResult = mpv_initialize(mpv)
        guard initResult >= 0 else {
            mpv_terminate_destroy(mpv)
            let errStr = String(cString: mpv_error_string(initResult))
            let error = "libmpv initialization failed: \(errStr)"
            self.playbackState = .failed(error: error)
            delegate?.engineDidFail(self, error: error)
            return
        }

        mpv_request_log_messages(mpv, "warn")
        mpv_observe_property(mpv, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 3, "demuxer-cache-duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 4, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, 5, "paused-for-cache", MPV_FORMAT_FLAG)

        handleLock.lock()
        self.mpvHandle = mpv
        self.eventLoopActive = true
        handleLock.unlock()

        applyInitialPlaybackProperties()
        startEventLoop(for: mpv, generation: activeSessionGeneration, sessionId: activeSessionId)

        let pathOrURL = targetURL.isFileURL ? targetURL.path : targetURL.absoluteString
        sendCommand(["loadfile", pathOrURL, "replace"])
    }

    public func play() {
        guard currentLoadedSource != nil else { return }
        isPausedByEngine = false
        setFlagProperty("pause", value: false)
        self.playbackState = .playing
        delegate?.engineDidUpdateState(self, state: .playing)
    }

    public func pause() {
        guard currentLoadedSource != nil else { return }
        isPausedByEngine = true
        setFlagProperty("pause", value: true)
        self.playbackState = .paused
        delegate?.engineDidUpdateState(self, state: .paused)
    }

    public func stop() {
        teardownHandle()
        self.currentLoadedSource = nil
        self.activeSessionGeneration = 0
        self.currentPositionSeconds = 0.0
        self.durationSeconds = 0.0
        self.bufferedDurationSeconds = 0.0
        self.pendingResumePositionSeconds = nil
        self.playbackState = .idle
        delegate?.engineDidUpdateState(self, state: .idle)
    }

    public func seek(to seconds: Double) {
        if durationSeconds <= 0 && playbackState == .loading {
            self.pendingResumePositionSeconds = seconds
            return
        }
        let maxSeek = durationSeconds > 1.0 ? (durationSeconds - 0.3) : max(0.0, durationSeconds)
        let clamped = durationSeconds > 0 ? max(0.0, min(maxSeek, seconds)) : max(0.0, seconds)
        self.currentPositionSeconds = clamped
        delegate?.engineDidUpdateTime(self, currentSeconds: clamped, durationSeconds: durationSeconds)
        sendCommand(["seek", String(format: "%.3f", clamped), "absolute"])
    }

    public func setAspectRatio(_ ratio: LIDAspectRatio) {
        self.currentAspectRatio = ratio
        switch ratio {
        case .original:
            setStringProperty("video-aspect-override", value: "no")
            setDoubleProperty("panscan", value: 0.0)
            setStringProperty("keepaspect", value: "yes")
        case .fit16x9:
            setStringProperty("video-aspect-override", value: "16:9")
            setDoubleProperty("panscan", value: 0.0)
            setStringProperty("keepaspect", value: "yes")
        case .fit4x3:
            setStringProperty("video-aspect-override", value: "4:3")
            setDoubleProperty("panscan", value: 0.0)
            setStringProperty("keepaspect", value: "yes")
        case .fill:
            setStringProperty("video-aspect-override", value: "no")
            setDoubleProperty("panscan", value: 1.0)
            setStringProperty("keepaspect", value: "yes")
        case .stretch:
            setStringProperty("video-aspect-override", value: "no")
            setDoubleProperty("panscan", value: 0.0)
            setStringProperty("keepaspect", value: "no")
        }
    }

    // MARK: - Track Management

    public func getAudioTracks() -> [LIDAudioTrack] {
        readTracks(matchingType: "audio").enumerated().map { idx, info in
            LIDAudioTrack(
                id: info.id,
                displayName: info.title.isEmpty ? "Audio Track \(idx + 1)" : info.title,
                languageCode: info.lang,
                isDefault: info.selected
            )
        }
    }

    public func selectAudioTrack(id: String) {
        if let numeric = Int64(id) {
            setInt64Property("aid", value: numeric)
        } else {
            setStringProperty("aid", value: id)
        }
    }

    public func getSubtitleTracks() -> [LIDSubtitleTrack] {
        readTracks(matchingType: "sub").enumerated().map { idx, info in
            LIDSubtitleTrack(
                id: info.id,
                displayName: info.title.isEmpty ? "Subtitle Track \(idx + 1)" : info.title,
                languageCode: info.lang,
                isExternal: info.external
            )
        }
    }

    public func selectSubtitleTrack(id: String) {
        if id == "none" || id.isEmpty {
            setStringProperty("sid", value: "no")
        } else if let numeric = Int64(id) {
            setInt64Property("sid", value: numeric)
        } else {
            setStringProperty("sid", value: id)
        }
    }

    public func setSubtitleDelay(seconds: Double) {
        self.subtitleDelaySeconds = seconds
        setDoubleProperty("sub-delay", value: seconds)
    }

    public func addExternalSubtitle(url: URL) {
        sendCommand(["sub-add", url.path, "select"])
    }

    // MARK: - Rendering Presentation

    #if canImport(UIKit)
    public func attachRenderingView(_ view: UIView) {
        if currentRenderingView === view, let existing = metalView, existing.superview === view {
            if view.bounds.width > 0 && view.bounds.height > 0 {
                updateRenderingViewBounds(view)
            }
            return
        }
        self.currentRenderingView = view
        let mv = ensureMetalView(in: view)
        guard mv.isMetalDeviceAvailable else { return }

        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(mv.metalLayer).toOpaque()))
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        if let mpv {
            if initializedWithNullVO {
                // Re-initialize MPV cleanly with the rendering surface bound pre-init so
                // GPU options (wid, vo, gpu-api, gpu-context) take effect reliably.
                reinitializeWithCurrentRenderingView()
                return
            }

            let okAPI = checkMPVStatus(mpv_set_property_string(mpv, "gpu-api", "vulkan"), context: "runtime gpu-api")
            let okCtx = checkMPVStatus(mpv_set_property_string(mpv, "gpu-context", "moltenvk"), context: "runtime gpu-context")
            let okWid = checkMPVStatus(mpv_set_property(mpv, "wid", MPV_FORMAT_INT64, &wid), context: "runtime wid")
            let okVO = checkMPVStatus(mpv_set_property_string(mpv, "vo", "gpu-next"), context: "runtime vo")
            if !(okAPI && okCtx && okWid && okVO) {
                reinitializeWithCurrentRenderingView()
            }
        }
    }

    private func reinitializeWithCurrentRenderingView() {
        guard let source = currentLoadedSource else { return }
        let resumeAt = currentPositionSeconds
        let shouldAutoPlay = !isPausedByEngine
        let gen = activeSessionGeneration
        load(source: source, autoPlay: shouldAutoPlay)
        self.activeSessionGeneration = gen
        if resumeAt > 0 {
            self.pendingResumePositionSeconds = resumeAt
        }
    }

    public func detachRenderingView() {
        self.resizeResyncWorkItem?.cancel()
        self.resizeResyncWorkItem = nil
        self.pausedSafetyResyncWorkItem?.cancel()
        self.pausedSafetyResyncWorkItem = nil
        self.resyncRestoreWorkItem?.cancel()
        self.resyncRestoreWorkItem = nil
        self.lastNotifiedDrawableSize = .zero
        self.currentRenderingView = nil
        self.metalView?.removeFromSuperview()
        self.metalView = nil
    }

    @discardableResult
    private func applyMetalGeometry(to view: UIView) -> CGSize? {
        guard view.bounds.width > 0 && view.bounds.height > 0, let mv = metalView else { return nil }
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        let targetDrawableSize = CGSize(
            width: (view.bounds.width * scale).rounded(),
            height: (view.bounds.height * scale).rounded()
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if mv.frame != view.bounds {
            mv.frame = view.bounds
        }
        mv.metalLayer.contentsGravity = .resize
        mv.metalLayer.contentsScale = scale
        if targetDrawableSize.width > 0 && targetDrawableSize.height > 0 && mv.metalLayer.drawableSize != targetDrawableSize {
            mv.metalLayer.drawableSize = targetDrawableSize
        }
        mv.metalLayer.setNeedsDisplay()
        CATransaction.commit()
        // Flush Core Animation so MoltenVK observes the updated CAMetalLayer drawableSize immediately.
        CATransaction.flush()
        return targetDrawableSize
    }

    private func forceRenderResync() {
        // Nudge panscan (imperceptible 0.2%) and video-aspect-override to values guaranteed distinct
        // from the current aspect mode so libmpv/MoltenVK recreates the Vulkan swapchain and redraws
        // even when playback is paused. Use a 0.12s restore delay so libmpv consumes the change before
        // reverting (a shorter delay can coalesce back to the old values mid-rotation).
        let nudgedAspect = (currentAspectRatio == .fit4x3) ? "16:9" : "4:3"
        let nudgedPanscan = (currentAspectRatio == .fill) ? 0.998 : 0.002
        setStringProperty("video-aspect-override", value: nudgedAspect)
        setDoubleProperty("panscan", value: nudgedPanscan)

        resyncRestoreWorkItem?.cancel()
        let restore = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setAspectRatio(self.currentAspectRatio)
        }
        resyncRestoreWorkItem = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: restore)
    }

    public func updateRenderingViewBounds(_ view: UIView) {
        guard view.bounds.width > 0 && view.bounds.height > 0 else { return }
        if metalView != nil {
            guard let targetDrawableSize = applyMetalGeometry(to: view) else { return }
            let widthDelta = abs(targetDrawableSize.width - lastNotifiedDrawableSize.width)
            let heightDelta = abs(targetDrawableSize.height - lastNotifiedDrawableSize.height)
            if widthDelta >= 1 || heightDelta >= 1 {
                lastNotifiedDrawableSize = targetDrawableSize
                notifyRenderingSurfaceResized(for: view)
            }
        } else {
            attachRenderingView(view)
        }
    }

    private func notifyRenderingSurfaceResized(for view: UIView) {
        forceRenderResync()

        resizeResyncWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, view.window != nil else { return }
            view.setNeedsLayout()
            view.layoutIfNeeded()
            if let drawable = self.applyMetalGeometry(to: view) {
                self.lastNotifiedDrawableSize = drawable
                let mvFrame = self.metalView?.frame ?? .zero
                PipelineLogger.shared.logPlayer(
                    session: LIDPlaybackEngine.activeSessionIdForLogging,
                    category: "VideoRenderer",
                    message: "Delayed rotation resync: containerBounds=\(Int(view.bounds.width))x\(Int(view.bounds.height)), metalFrame=\(Int(mvFrame.width))x\(Int(mvFrame.height)), drawable=\(Int(drawable.width))x\(Int(drawable.height)), aspect=\(self.currentAspectRatio), paused=\(self.isPausedByEngine)"
                )
            }
            self.forceRenderResync()
        }
        resizeResyncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)

        // When paused, libmpv stops presenting frames so MoltenVK won't organically hit
        // VK_ERROR_OUT_OF_DATE_KHR. Run one final safety pass after rotation settles completely.
        pausedSafetyResyncWorkItem?.cancel()
        let safetyWork = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, view.window != nil, self.isPausedByEngine else { return }
            view.setNeedsLayout()
            view.layoutIfNeeded()
            if let drawable = self.applyMetalGeometry(to: view) {
                self.lastNotifiedDrawableSize = drawable
            }
            self.forceRenderResync()
        }
        pausedSafetyResyncWorkItem = safetyWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: safetyWork)
    }

    private func ensureMetalView(in container: UIView) -> LIDMPVMetalView {
        if let existing = metalView, existing.superview === container {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            existing.frame = container.bounds
            CATransaction.commit()
            return existing
        }
        // Remove only previous MPV metal views so unrelated overlay/subtitle subviews are preserved.
        metalView?.removeFromSuperview()
        for subview in container.subviews where subview is LIDMPVMetalView {
            subview.removeFromSuperview()
        }
        let mv = LIDMPVMetalView(frame: container.bounds)
        container.insertSubview(mv, at: 0)
        self.metalView = mv
        return mv
    }
    #endif

    // MARK: - Private libmpv Helpers & Event Loop

    private func applyInitialPlaybackProperties() {
        setDoubleProperty("speed", value: playbackRate)
        setDoubleProperty("volume", value: Double(max(0.0, min(1.0, volume)) * 100.0))
        setFlagProperty("mute", value: isMuted)
        if subtitleDelaySeconds != 0 {
            setDoubleProperty("sub-delay", value: subtitleDelaySeconds)
        }
        setAspectRatio(currentAspectRatio)
    }

    private func teardownHandle() {
        handleLock.lock()
        eventLoopActive = false
        let old = mpvHandle
        mpvHandle = nil
        handleLock.unlock()

        if let old {
            mpv_wakeup(old)
            eventQueue.async {
                mpv_terminate_destroy(old)
            }
        }
    }

    private func startEventLoop(for mpv: OpaquePointer, generation: UInt64, sessionId: String) {
        eventQueue.async { [weak self] in
            while true {
                guard let self else { break }
                self.handleLock.lock()
                let stillActive = self.eventLoopActive && (self.mpvHandle == mpv)
                self.handleLock.unlock()
                if !stillActive { break }

                guard let eventPtr = mpv_wait_event(mpv, 0.2) else { continue }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_NONE { continue }
                if event.event_id == MPV_EVENT_SHUTDOWN { break }

                self.handleMPVEvent(event, generation: generation, sessionId: sessionId)
            }
        }
    }

    private nonisolated func handleMPVEvent(_ event: mpv_event, generation: UInt64, sessionId: String) {
        switch event.event_id {
        case MPV_EVENT_FILE_LOADED:
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionGeneration == generation else { return }
                self.refreshTimeAndDurationFromHandle()
                let targetState: LIDPlaybackState = self.isPausedByEngine ? .paused : .playing
                self.playbackState = targetState
                self.delegate?.engineDidUpdateState(self, state: targetState)
                if let resume = self.pendingResumePositionSeconds, resume > 0 {
                    self.pendingResumePositionSeconds = nil
                    self.seek(to: resume)
                }
            }

        case MPV_EVENT_PLAYBACK_RESTART:
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionGeneration == generation else { return }
                self.refreshTimeAndDurationFromHandle()
                self.refreshHardwareDecoderStatus()
                if self.playbackState.isLoading || self.playbackState.isBuffering {
                    let targetState: LIDPlaybackState = self.isPausedByEngine ? .paused : .playing
                    self.playbackState = targetState
                    self.delegate?.engineDidUpdateState(self, state: targetState)
                }
            }

        case MPV_EVENT_END_FILE:
            let reason = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason
            let errorCode = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee.error ?? 0
            let errorString = errorCode != 0 ? String(cString: mpv_error_string(errorCode)) : "unknown error"
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionGeneration == generation else { return }
                if reason == MPV_END_FILE_REASON_ERROR {
                    let msg = "libmpv playback error: \(errorString) (\(errorCode))"
                    self.playbackState = .failed(error: msg)
                    self.delegate?.engineDidFail(self, error: msg)
                } else if reason == MPV_END_FILE_REASON_EOF {
                    self.playbackState = .ended
                    self.delegate?.engineDidUpdateState(self, state: .ended)
                }
            }

        case MPV_EVENT_PROPERTY_CHANGE:
            guard let prop = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return }
            let userdata = event.reply_userdata
            switch userdata {
            case 1 where prop.format == MPV_FORMAT_DOUBLE:
                let pos = prop.data.assumingMemoryBound(to: Double.self).pointee
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionGeneration == generation else { return }
                    self.currentPositionSeconds = max(0.0, pos)
                    self.delegate?.engineDidUpdateTime(self, currentSeconds: self.currentPositionSeconds, durationSeconds: self.durationSeconds)
                }
            case 2 where prop.format == MPV_FORMAT_DOUBLE:
                let dur = prop.data.assumingMemoryBound(to: Double.self).pointee
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionGeneration == generation else { return }
                    self.durationSeconds = max(0.0, dur)
                    self.delegate?.engineDidUpdateTime(self, currentSeconds: self.currentPositionSeconds, durationSeconds: self.durationSeconds)
                }
            case 3 where prop.format == MPV_FORMAT_DOUBLE:
                let buf = prop.data.assumingMemoryBound(to: Double.self).pointee
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionGeneration == generation else { return }
                    self.bufferedDurationSeconds = max(0.0, buf)
                    self.delegate?.engineDidUpdateBuffering(self, bufferedSeconds: self.bufferedDurationSeconds)
                }
            case 4 where prop.format == MPV_FORMAT_FLAG:
                let paused = prop.data.assumingMemoryBound(to: Int32.self).pointee != 0
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionGeneration == generation else { return }
                    if self.playbackState != .loading && !self.playbackState.isFailed {
                        let newState: LIDPlaybackState = paused ? .paused : .playing
                        self.playbackState = newState
                        self.delegate?.engineDidUpdateState(self, state: newState)
                    }
                }
            case 5 where prop.format == MPV_FORMAT_FLAG:
                let buffering = prop.data.assumingMemoryBound(to: Int32.self).pointee != 0
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionGeneration == generation else { return }
                    if buffering && !self.isPausedByEngine {
                        self.playbackState = .buffering(progress: nil)
                        self.delegate?.engineDidUpdateState(self, state: .buffering(progress: nil))
                    } else if !buffering && self.playbackState.isBuffering {
                        let next: LIDPlaybackState = self.isPausedByEngine ? .paused : .playing
                        self.playbackState = next
                        self.delegate?.engineDidUpdateState(self, state: next)
                    }
                }
            default:
                break
            }

        case MPV_EVENT_LOG_MESSAGE:
            guard let msgPtr = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) else { return }
            let prefix = msgPtr.pointee.prefix.map { String(cString: $0) } ?? "mpv"
            let text = msgPtr.pointee.text.map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if !text.isEmpty {
                PipelineLogger.shared.logPlayer(
                    session: sessionId,
                    category: "PlayerEngine",
                    message: "[libmpv:\(prefix)] \(text)"
                )
            }

        default:
            break
        }
    }

    private func refreshTimeAndDurationFromHandle() {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }

        var dur: Double = 0
        if mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &dur) >= 0, dur > 0 {
            self.durationSeconds = dur
        }
        var pos: Double = 0
        if mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &pos) >= 0, pos >= 0 {
            self.currentPositionSeconds = pos
        }
        if self.durationSeconds > 0 || self.currentPositionSeconds > 0 {
            self.delegate?.engineDidUpdateTime(
                self,
                currentSeconds: self.currentPositionSeconds,
                durationSeconds: self.durationSeconds
            )
        }
    }

    private func setStringArrayOption(_ mpv: OpaquePointer, name: String, values: [String]) {
        guard !values.isEmpty else { return }
        var cStrings: [UnsafeMutablePointer<CChar>?] = values.map { strdup($0) }
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        var nodes: [mpv_node] = cStrings.map { ptr in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = ptr
            return node
        }
        nodes.withUnsafeMutableBufferPointer { buf in
            var list = mpv_node_list()
            list.num = Int32(buf.count)
            list.values = buf.baseAddress
            withUnsafeMutablePointer(to: &list) { listPtr in
                var root = mpv_node()
                root.format = MPV_FORMAT_NODE_ARRAY
                root.u.list = listPtr
                mpv_set_option(mpv, name, MPV_FORMAT_NODE, &root)
            }
        }
    }

    @discardableResult
    private func checkMPVStatus(_ status: Int32, context: String) -> Bool {
        if status < 0 {
            let errStr = String(cString: mpv_error_string(status))
            PipelineLogger.shared.logPlayer(
                session: activeSessionId,
                category: "VideoRenderer",
                message: "libmpv \(context) failed (\(status)): \(errStr)"
            )
            return false
        }
        return true
    }

    private func refreshHardwareDecoderStatus() {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }

        if let ptr = mpv_get_property_string(mpv, "hwdec-current") {
            let decoder = String(cString: ptr)
            mpv_free(ptr)
            let normalized = decoder.isEmpty ? "software" : decoder
            if normalized != activeHardwareDecoder {
                activeHardwareDecoder = normalized
                PipelineLogger.shared.logPlayer(
                    session: activeSessionId,
                    category: "VideoDecoder",
                    message: "Active decoder: \(normalized)"
                )
            }
        } else if activeHardwareDecoder == "unknown" {
            activeHardwareDecoder = "software"
        }
    }

    private func sendCommand(_ args: [String]) {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }

        var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }
        cArgs.withUnsafeMutableBufferPointer { buf in
            var constPtrs: [UnsafePointer<CChar>?] = buf.map { UnsafePointer($0) }
            _ = constPtrs.withUnsafeMutableBufferPointer { cBuf in
                mpv_command(mpv, cBuf.baseAddress)
            }
        }
    }

    private func setDoubleProperty(_ name: String, value: Double) {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }
        var v = value
        mpv_set_property(mpv, name, MPV_FORMAT_DOUBLE, &v)
    }

    private func setInt64Property(_ name: String, value: Int64) {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }
        var v = value
        mpv_set_property(mpv, name, MPV_FORMAT_INT64, &v)
    }

    private func setFlagProperty(_ name: String, value: Bool) {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }
        var v: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &v)
    }

    private func setStringProperty(_ name: String, value: String) {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }

    private func readTracks(matchingType targetType: String) -> [(id: String, title: String, lang: String?, external: Bool, selected: Bool)] {
        handleLock.lock()
        let mpv = mpvHandle
        handleLock.unlock()
        guard let mpv else { return [] }

        var count: Int64 = 0
        guard mpv_get_property(mpv, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else {
            return []
        }

        var results: [(id: String, title: String, lang: String?, external: Bool, selected: Bool)] = []
        for i in 0..<count {
            guard let typePtr = mpv_get_property_string(mpv, "track-list/\(i)/type") else { continue }
            let typeStr = String(cString: typePtr)
            mpv_free(typePtr)
            guard typeStr == targetType else { continue }

            var trackId: Int64 = 0
            mpv_get_property(mpv, "track-list/\(i)/id", MPV_FORMAT_INT64, &trackId)

            var title = ""
            if let tPtr = mpv_get_property_string(mpv, "track-list/\(i)/title") {
                title = String(cString: tPtr)
                mpv_free(tPtr)
            }

            var lang: String? = nil
            if let lPtr = mpv_get_property_string(mpv, "track-list/\(i)/lang") {
                let s = String(cString: lPtr)
                lang = s.isEmpty ? nil : s
                mpv_free(lPtr)
            }

            var isExt: Int32 = 0
            mpv_get_property(mpv, "track-list/\(i)/external", MPV_FORMAT_FLAG, &isExt)

            var isSel: Int32 = 0
            mpv_get_property(mpv, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &isSel)

            results.append((id: String(trackId), title: title, lang: lang, external: isExt != 0, selected: isSel != 0))
        }
        return results
    }
}

#else

/// Stub implementation of `LIDMPVBackend` active when `Libmpv` framework is not linked.
@MainActor
public final class LIDMPVBackend: NSObject, LIDMediaEngineProtocol {
    public let backendType: LIDMediaEngineBackendType = .mpv
    public weak var delegate: LIDMediaEngineDelegate?
    public var activeSessionId: String = "IDLE"
    public var activeSessionGeneration: UInt64 = 0
    public private(set) var playbackState: LIDPlaybackState = .idle
    public private(set) var currentPositionSeconds: Double = 0.0
    public private(set) var durationSeconds: Double = 0.0
    public private(set) var bufferedDurationSeconds: Double = 0.0
    public private(set) var activeHardwareDecoder: String = "unknown"
    public var playbackRate: Double = 1.0
    public var playbackSpeed: LIDPlaybackSpeed = .speed1_00
    public var volume: Float = 1.0
    public var isMuted: Bool = false
    public var supportsPictureInPicture: Bool { false }
    public var supportsEmbeddedSubtitleDelay: Bool { true }
    public var videoTrackCount: Int { 0 }
    public var hasAttachedDrawable: Bool { true }

    public static let unavailableMessage = "mpv playback engine is not available in this build."

    public override init() {
        super.init()
    }

    public func setAspectRatio(_ ratio: LIDAspectRatio) {}

    public func load(source: LIDPlayerSource, autoPlay: Bool) {
        self.playbackState = .failed(error: Self.unavailableMessage)
        delegate?.engineDidFail(self, error: Self.unavailableMessage)
    }

    public func play() {
        self.playbackState = .failed(error: Self.unavailableMessage)
        delegate?.engineDidFail(self, error: Self.unavailableMessage)
    }

    public func pause() {}
    public func stop() {
        self.activeSessionGeneration = 0
        self.playbackState = .idle
    }
    public func seek(to seconds: Double) {}
    public func getAudioTracks() -> [LIDAudioTrack] { [] }
    public func selectAudioTrack(id: String) {}
    public func getSubtitleTracks() -> [LIDSubtitleTrack] { [] }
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
