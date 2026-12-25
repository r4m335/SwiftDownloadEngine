import Foundation

#if canImport(SwiftUI)
import SwiftUI

#if canImport(AVFoundation)
import AVFoundation
#endif

#if canImport(AVKit)
import AVKit
#endif

#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit)
import UIKit
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

#if canImport(AVFoundation) && canImport(UIKit) && canImport(AVKit)
/// Custom UIView whose backing CoreAnimation layer is an AVPlayerLayer with PiP support.
public final class LIDPlayerLayerView: UIView, AVPictureInPictureControllerDelegate {
    override public class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    public var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    public private(set) var pipController: AVPictureInPictureController?

    public func setupPiP() {
        guard playerLayer.player != nil else {
            teardownPiP()
            return
        }
        guard pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(playerLayer: playerLayer)
        controller?.delegate = self
        if #available(iOS 14.2, *) {
            controller?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        pipController = controller
    }

    public func teardownPiP() {
        if let pip = pipController, pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        }
        pipController?.delegate = nil
        pipController = nil
    }

    public func togglePiP() {
        setupPiP()
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        PipelineLogger.shared.logPlayer(
            session: LIDPlaybackEngine.activeSessionIdForLogging,
            category: "PictureInPicture",
            message: "PiP failed to start: \(error.localizedDescription)"
        )
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

/// Hardware-accelerated native AVPlayerLayer representable with PiP handle.
public struct LIDNativePlayerLayerView: UIViewRepresentable {
    public let player: AVPlayer?
    public let videoGravity: AVLayerVideoGravity
    public let sessionId: String
    public let onLayerReady: ((LIDPlayerLayerView) -> Void)?

    public init(
        player: AVPlayer?,
        videoGravity: AVLayerVideoGravity = .resizeAspect,
        sessionId: String = "IDLE",
        onLayerReady: ((LIDPlayerLayerView) -> Void)? = nil
    ) {
        self.player = player
        self.videoGravity = videoGravity
        self.sessionId = sessionId
        self.onLayerReady = onLayerReady
    }

    public func makeUIView(context: Context) -> LIDPlayerLayerView {
        let view = LIDPlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        view.setupPiP()
        onLayerReady?(view)
        return view
    }

    public func updateUIView(_ uiView: LIDPlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            if player == nil {
                uiView.teardownPiP()
            }
            uiView.playerLayer.player = player
            PipelineLogger.shared.logPlayer(
                session: sessionId,
                category: "VideoRenderer",
                message: "AVPlayerLayer attached to active player"
            )
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        uiView.setupPiP()
    }
}

public final class LIDMPVRenderingContainerView: UIView {
    public var onLayoutChange: ((CGRect, Int) -> Void)? = nil

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        clipsToBounds = true
    }

    public override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        subview.frame = self.bounds
        subview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        PipelineLogger.shared.logPlayer(
            session: LIDPlaybackEngine.activeSessionIdForLogging,
            category: "VideoRenderer",
            message: "LIDMPVRenderingContainerView didAddSubview: class=\(type(of: subview)), subviewFrame=\(subview.frame), containerBounds=\(self.bounds)"
        )
    }

    public override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        PipelineLogger.shared.logPlayer(
            session: LIDPlaybackEngine.activeSessionIdForLogging,
            category: "VideoRenderer",
            message: "LIDMPVRenderingContainerView willRemoveSubview: class=\(type(of: subview)), subviewFrame=\(subview.frame)"
        )
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews {
            if subview.frame != self.bounds && self.bounds.width > 0 && self.bounds.height > 0 {
                subview.frame = self.bounds
            }
        }
        onLayoutChange?(self.bounds, subviews.count)
    }
}

/// Native libmpv rendering view representable bridging `LIDMPVBackend` Metal layer
public struct LIDMPVPlayerLayerView: UIViewRepresentable {
    public let backend: LIDMPVBackend

    public init(backend: LIDMPVBackend) {
        self.backend = backend
    }

    public func makeUIView(context: Context) -> LIDMPVRenderingContainerView {
        let view = LIDMPVRenderingContainerView(frame: .zero)
        view.onLayoutChange = { [weak backend] bounds, count in
            PipelineLogger.shared.logPlayer(
                session: LIDPlaybackEngine.activeSessionIdForLogging,
                category: "VideoRenderer",
                message: "ContainerView layoutSubviews: bounds=\(Int(bounds.width))x\(Int(bounds.height)), subviews=\(count)"
            )
            if bounds.width > 0 && bounds.height > 0 {
                backend?.updateRenderingViewBounds(view)
            }
        }
        backend.attachRenderingView(view)
        return view
    }

    public func updateUIView(_ uiView: LIDMPVRenderingContainerView, context: Context) {
        backend.attachRenderingView(uiView)
    }
}
#endif

/// Dedicated native VLC-style media player with gesture controls, PiP, audio track selection,
/// external/embedded subtitles, synchronization delay adjustment, and interactive lock mode.
public struct LIDPlayerView: View {
    public let source: LIDPlayerSource
    public var onDismiss: (() -> Void)? = nil

    public var url: URL {
        if let existing = source.url {
            return existing
        }
        let encodedTitle = source.title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "stream"
        return URL(string: "lidtorrent://torrent/\(encodedTitle)") ?? URL(fileURLWithPath: "/")
    }

    public var title: String {
        source.title
    }

    @StateObject var engine: LIDPlaybackEngine
    @ObservedObject var playerSettingsStore: LIDPlayerSettingsStore
    public let orientationManager: LIDOrientationManager
    @Environment(\.presentationMode) var presentationMode
    @Environment(\.scenePhase) private var scenePhase

    var playerSettings: LIDPlayerSettings {
        playerSettingsStore.settings
    }

    // Controls state
    @State var showControls: Bool = true
    @State var controlsTimer: Timer? = nil
    @State var isControlsLocked: Bool = false
    @State var aspectRatio: LIDAspectRatio = .original
    @State var isDraggingScrubber: Bool = false
    @State var scrubPosition: Double = 0.0
    @State var showRemainingTime: Bool = false
    @State var zoomScale: CGFloat = 1.0

    // Presentations and Floating Panels
    @State var showSpeedPanel: Bool = false
    @State var showTrackSelectionSheet: Bool = false
    @State var showSubtitleDelayPanel: Bool = false
    @State var showSubtitleSearchSheet: Bool = false
    @State var showDiagnosticsSheet: Bool = false
    @State var showPlayerSettingsSheet: Bool = false
    @State var externalSubtitlePathInput: String = ""
    @State var showExternalSubtitlePrompt: Bool = false
    @State var selectedTrackTab: Int = 0
    @State var showSubtitleFileImporter: Bool = false
    @State var sessionId: String = String(UUID().uuidString.prefix(8).uppercased())
    @State var isHoldingSpeedBoost: Bool = false

    @AppStorage("lid_subtitle_delay_panel_offset_x") var subtitleDelayPanelOffsetX: Double = 0
    @AppStorage("lid_subtitle_delay_panel_offset_y") var subtitleDelayPanelOffsetY: Double = 0
    @AppStorage("lid_speed_panel_offset_x") var speedPanelOffsetX: Double = 0
    @AppStorage("lid_speed_panel_offset_y") var speedPanelOffsetY: Double = 0
    @State var subtitleDelayPanelDragOffset: CGSize = .zero
    @State var speedPanelDragOffset: CGSize = .zero

    // Gesture state HUD overlays
    @State var brightnessLevel: Double = 0.5
    @State var showBrightnessHUD: Bool = false
    @State var volumeLevel: Double = 1.0
    @State var showVolumeHUD: Bool = false
    @State var gestureStartBrightness: Double = 0.5
    @State var gestureStartVolume: Double = 1.0
    @State var isDraggingBrightness: Bool = false
    @State var isDraggingVolume: Bool = false
    @State var isDraggingSeek: Bool = false
    @State var seekGestureStartPosition: Double = 0.0
    @State var seekGestureOffset: Double = 0.0
    @State var showSeekHUD: Bool = false
    @State var seekHUDText: String = ""

    #if canImport(AVFoundation) && canImport(UIKit) && canImport(AVKit)
    @State var layerViewRef: LIDPlayerLayerView? = nil
    #endif

    @MainActor
    public init(
        source: LIDPlayerSource,
        engine: LIDPlaybackEngine = .shared,
        playerSettingsStore: LIDPlayerSettingsStore? = nil,
        orientationManager: LIDOrientationManager = .shared,
        onDismiss: (() -> Void)? = nil
    ) {
        self.source = source
        self._engine = StateObject(wrappedValue: engine)
        self.playerSettingsStore = playerSettingsStore ?? LIDPlayerSettingsStore()
        self.orientationManager = orientationManager
        self.onDismiss = onDismiss
    }

    @MainActor
    public init(
        url: URL,
        title: String? = nil,
        engine: LIDPlaybackEngine = .shared,
        playerSettingsStore: LIDPlayerSettingsStore? = nil,
        orientationManager: LIDOrientationManager = .shared,
        onDismiss: (() -> Void)? = nil
    ) {
        let rawTitle: String
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            rawTitle = title
        } else {
            let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            rawTitle = last.isEmpty ? (url.host ?? "LID Media Player") : last
        }

        let s: LIDPlayerSource
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" {
            s = .hlsStream(url: url, variantPreferences: nil, title: rawTitle)
        } else if ext == "mpd" {
            s = .dashStream(manifestURL: url, selectedRepresentationID: nil, title: rawTitle)
        } else if url.isFileURL {
            s = .localFile(url: url, title: rawTitle)
        } else {
            s = .networkStream(url: url, headers: [:], title: rawTitle)
        }
        self.init(
            source: s,
            engine: engine,
            playerSettingsStore: playerSettingsStore,
            orientationManager: orientationManager,
            onDismiss: onDismiss
        )
    }

    private var videoGravity: AVLayerVideoGravity {
        #if canImport(AVFoundation)
        switch aspectRatio {
        case .original, .fit16x9, .fit4x3:
            return .resizeAspect
        case .fill:
            return .resizeAspectFill
        case .stretch:
            return .resize
        }
        #else
        return .resizeAspect
        #endif
    }

    private var forcedAspectRatio: CGFloat? {
        switch aspectRatio {
        case .fit16x9:
            return 16.0 / 9.0
        case .fit4x3:
            return 4.0 / 3.0
        case .original, .fill, .stretch:
            return nil
        }
    }

    public var body: some View {
        ZStack {
            Color.black
                .edgesIgnoringSafeArea(.all)

            #if canImport(AVFoundation) && canImport(UIKit) && canImport(AVKit)
            // Multi-Backend Hardware-Accelerated Video Layer (VLCKit / AVFoundation)
            Group {
                if engine.activeBackendType == .avFoundation {
                    Group {
                        if let ratio = forcedAspectRatio {
                            LIDNativePlayerLayerView(player: engine.player, videoGravity: .resize, sessionId: engine.currentSessionId) { layer in
                                self.layerViewRef = layer
                            }
                            .aspectRatio(ratio, contentMode: .fit)
                        } else {
                            LIDNativePlayerLayerView(player: engine.player, videoGravity: videoGravity, sessionId: engine.currentSessionId) { layer in
                                self.layerViewRef = layer
                            }
                        }
                    }
                } else {
                    LIDMPVPlayerLayerView(backend: engine.mpvBackend)
                        .transaction { $0.animation = nil }
                }
            }
            .scaleEffect(zoomScale)
            .edgesIgnoringSafeArea(.all)
            .gesture(
                MagnificationGesture()
                    .onChanged { scale in
                        guard playerSettings.enablePinchToZoom else { return }
                        zoomScale = max(0.8, min(3.0, scale))
                    }
                    .onEnded { _ in
                        if zoomScale < 1.05 && zoomScale > 0.95 {
                            zoomScale = 1.0
                        }
                    }
            )
            #else
            fallbackView
            #endif

            // Loading / Buffering Spinner
            if engine.playbackState.isLoading || engine.playbackState.isBuffering {
                loadingOverlayView
            }

            // Error Overlay View (Displays real errors with prominent Close button)
            if case .failed(let error) = engine.playbackState {
                errorOverlayView(error: error)
            } else if !LIDPlaybackEngine.isMPVAvailable && engine.activeBackendType == .mpv {
                errorOverlayView(error: L10n.tr("mpv playback engine is not available in this build."))
            }

            // Subtitle Display Overlay
            if let cueText = engine.trackManager.activeCueText, !cueText.isEmpty {
                VStack {
                    Spacer()
                    Text(cueText)
                        .scaledFont(size: CGFloat(playerSettings.subtitleFontSize), weight: .bold, relativeTo: .title3)
                        .foregroundColor(playerSettings.subtitleTextColor.swiftUIColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(playerSettings.subtitleBackgroundOpacity))
                        .cornerRadius(8)
                        .padding(.horizontal, 24)
                        .padding(.bottom, showControls && !isControlsLocked ? 95 : 32)
                }
                .allowsHitTesting(false)
            }

            // Gesture Detection Layer (Disabled when locked or in error state)
            if !isControlsLocked && !engine.playbackState.isFailed {
                gestureOverlayView
            }

            // HUD Feedback Overlays (Brightness, Volume, Seek, 2x Boost)
            hudOverlayView

            // Controls Overlay
            if showControls && !isControlsLocked && !engine.playbackState.isFailed {
                controlsOverlayView
                    .transition(.opacity)
            }

            // Compact Floating Subtitle Delay Controller Overlay
            if showSubtitleDelayPanel && !isControlsLocked && !engine.playbackState.isFailed {
                Color.black.opacity(0.01)
                    .edgesIgnoringSafeArea(.all)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showSubtitleDelayPanel = false
                        }
                    }

                GeometryReader { proxy in
                    VStack {
                        Spacer()
                        floatingSubtitleDelayPanel(containerSize: proxy.size)
                            .padding(.bottom, showControls ? 140 : 50)
                            .offset(clampedFloatingPanelOffset(
                                savedX: subtitleDelayPanelOffsetX,
                                savedY: subtitleDelayPanelOffsetY,
                                drag: subtitleDelayPanelDragOffset,
                                containerSize: proxy.size
                            ))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Compact Floating Playback Speed Controller Overlay
            if showSpeedPanel && !isControlsLocked && !engine.playbackState.isFailed {
                Color.black.opacity(0.01)
                    .edgesIgnoringSafeArea(.all)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showSpeedPanel = false
                        }
                    }

                GeometryReader { proxy in
                    VStack {
                        Spacer()
                        floatingSpeedPanel(containerSize: proxy.size)
                            .padding(.bottom, showControls ? 140 : 50)
                            .offset(clampedFloatingPanelOffset(
                                savedX: speedPanelOffsetX,
                                savedY: speedPanelOffsetY,
                                drag: speedPanelDragOffset,
                                containerSize: proxy.size
                            ))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Subtle fallback close button when controls are auto-hidden (so the user is never trapped)
            if !showControls && !isControlsLocked && !engine.playbackState.isFailed {
                VStack {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .scaledFont(size: 13, weight: .bold)
                                .foregroundColor(.white.opacity(0.85))
                                .padding(9)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                        }
                        .padding(.leading, 18)
                        .padding(.top, 18)
                        Spacer()
                    }
                    Spacer()
                }
            }

            // Floating Lock / Unlock Button when locked
            if isControlsLocked {
                VStack {
                    HStack {
                        Button {
                            withAnimation {
                                isControlsLocked = false
                                showControls = true
                                resetControlsTimer()
                            }
                            PipelineLogger.shared.logPlayer(
                                session: sessionId,
                                category: "PlayerGesture",
                                message: "Controls unlocked by user"
                            )
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                Text(L10n.tr("Locked (Tap to Unlock)"))
                                    .font(.caption.bold())
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.8))
                            .foregroundColor(.yellow)
                            .cornerRadius(20)
                        }
                        .padding(.leading, 20)
                        .padding(.top, 24)

                        Spacer()
                    }
                    Spacer()
                }
            }
        }
        .onAppear {
            #if canImport(UIKit)
            brightnessLevel = Double(UIScreen.main.brightness)
            orientationManager.isPlayerActive = true
            orientationManager.applyOrientationPreference(playerSettings.defaultOrientation, session: sessionId)
            #endif
            volumeLevel = Double(engine.volume)
            PipelineLogger.shared.logPlayer(
                session: sessionId,
                category: "PlayerLifecycle",
                message: "LIDPlayerView appeared for media '\(title)', url: \(url.lastPathComponent)"
            )
            aspectRatio = playerSettings.defaultAspectRatio
            engine.setAspectRatio(playerSettings.defaultAspectRatio)
            engine.setPlaybackRate(playerSettings.effectivePlaybackSpeed)
            engine.load(source: source, autoPlay: true, resumeFromHistory: playerSettings.resumePlaybackPosition, sessionId: sessionId)
            if case .localFile(let localURL, _) = source {
                if playerSettings.autoLoadSubtitles {
                    autoDiscoverSiblingSubtitles(for: localURL)
                }
            }
            resetControlsTimer()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background {
                if !playerSettings.enableBackgroundAudio {
                    if engine.playbackState.isPlaying {
                        engine.pause()
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerLifecycle",
                            message: "Paused playback because background audio is disabled"
                        )
                    }
                }
            }
        }
        .onDisappear {
            PipelineLogger.shared.logPlayer(
                session: sessionId,
                category: "PlayerLifecycle",
                message: "LIDPlayerView disappeared, stopping engine"
            )
            if isHoldingSpeedBoost {
                isHoldingSpeedBoost = false
                engine.cancelTemporarySpeedBoost()
            }
            showSubtitleDelayPanel = false
            showSpeedPanel = false
            #if canImport(UIKit)
            orientationManager.restorePortrait(session: sessionId)
            #endif
            engine.stop()
            #if canImport(UIKit)
            engine.mpvBackend.detachRenderingView()
            #endif
            controlsTimer?.invalidate()
        }
        .sheet(isPresented: $showTrackSelectionSheet) {
            trackSelectionSheetView
        }
        .sheet(isPresented: $showSubtitleSearchSheet) {
            LIDSubtitleSearchView(
                mediaTitle: engine.currentSource?.title ?? "",
                mediaFilename: engine.currentSource?.url?.lastPathComponent,
                engine: engine
            )
        }
        .sheet(isPresented: $showDiagnosticsSheet) {
            DiagnosticLogView()
        }
        .sheet(isPresented: $showPlayerSettingsSheet) {
            NavigationView {
                MediaPlayerSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.tr("Done")) {
                                showPlayerSettingsSheet = false
                            }
                        }
                    }
            }
        }
    }

    // MARK: - Loading & Error Overlays

    private var loadingOverlayView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.3)
            Text(engine.playbackState.isBuffering ? "Buffering..." : "Loading media...")
                .font(.caption)
                .foregroundColor(.white.opacity(0.8))
        }
        .padding(20)
        .background(Color.black.opacity(0.6))
        .cornerRadius(12)
        .allowsHitTesting(false)
    }

    private func errorOverlayView(error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(size: 42)
                .foregroundColor(.yellow)
            Text(L10n.tr("Playback Error"))
                .font(.headline)
                .foregroundColor(.white)
            Text(error)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            HStack(spacing: 16) {
                Button {
                    engine.load(source: source, autoPlay: true, resumeFromHistory: false)
                } label: {
                    Label(L10n.tr("Retry"), systemImage: "arrow.clockwise")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.2))
                        .cornerRadius(8)
                }
                Button {
                    dismiss()
                } label: {
                    Label(L10n.tr("Close Player"), systemImage: "xmark")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.red.opacity(0.8))
                        .cornerRadius(8)
                }
            }
        }
        .padding(24)
        .background(Color.black.opacity(0.88))
        .cornerRadius(16)
        .padding(32)
    }

    // MARK: - Gesture Overlay Layer

    private var gestureOverlayView: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                // Left 35%: Brightness Drag + Double-tap Rewind (-10s) + Single-tap Controls
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: proxy.size.width * 0.35)
                    .gesture(
                        DragGesture(minimumDistance: 20)
                            .onChanged { value in
                                guard !isControlsLocked && playerSettings.enableBrightnessGesture else { return }
                                if !isDraggingBrightness {
                                    isDraggingBrightness = true
                                    controlsTimer?.invalidate()
                                    #if canImport(UIKit)
                                    gestureStartBrightness = Double(UIScreen.main.brightness)
                                    #else
                                    gestureStartBrightness = brightnessLevel
                                    #endif
                                    PipelineLogger.shared.logPlayer(
                                        session: sessionId,
                                        category: "PlayerGesture",
                                        message: "Brightness drag started at \(Int(gestureStartBrightness * 100))%"
                                    )
                                }
                                showControls = false
                                showBrightnessHUD = true
                                let delta = -Double(value.translation.height) / Double(proxy.size.height * 0.7)
                                let newLevel = max(0.0, min(1.0, gestureStartBrightness + delta))
                                brightnessLevel = newLevel
                                #if canImport(UIKit)
                                UIScreen.main.brightness = CGFloat(newLevel)
                                #endif
                            }
                            .onEnded { _ in
                                isDraggingBrightness = false
                                PipelineLogger.shared.logPlayer(
                                    session: sessionId,
                                    category: "PlayerGesture",
                                    message: "Brightness drag ended -> \(Int(brightnessLevel * 100))%"
                                )
                                Task { @MainActor in
                                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ }
                                    showBrightnessHUD = false
                                }
                                resetControlsTimer()
                            }
                    )
                    .onTapGesture(count: 2) {
                        guard !isControlsLocked && !isDraggingBrightness else { return }
                        guard playerSettings.enableDoubleTapSeek else { return }
                        let seekStep = Double(playerSettings.seekIntervalSeconds)
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerGesture",
                            message: "Double-tap left zone -> rewind -\(seekStep)s"
                        )
                        engine.seekBy(offsetSeconds: -seekStep)
                        showTemporaryHUD("⏪ \(Int(seekStep))s")
                        resetControlsTimer()
                    }
                    .onTapGesture(count: 1) {
                        guard !isControlsLocked && !isDraggingBrightness else { return }
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerGesture",
                            message: "Single-tap left zone -> toggle controls (was \(showControls))"
                        )
                        toggleControlsVisibility()
                    }

                // Centre 30%: Dedicated YouTube-style Hold-for-2x Zone (Active only when controls hidden) + Horizontal Seek Drag + Single-tap Controls
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: proxy.size.width * 0.30)
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.45)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                guard !isControlsLocked && !showControls && engine.playbackState.isPlaying && playerSettings.enableTwoXSpeedBoostGesture else { return }
                                switch value {
                                case .second(true, _):
                                    if !isHoldingSpeedBoost {
                                        isHoldingSpeedBoost = true
                                        engine.startTemporarySpeedBoost(rate: 2.0)
                                        PipelineLogger.shared.logPlayer(
                                            session: sessionId,
                                            category: "PlayerGesture",
                                            message: "Hold-for-2x activated in center zone"
                                        )
                                    }
                                default:
                                    break
                                }
                            }
                            .onEnded { _ in
                                if isHoldingSpeedBoost {
                                    isHoldingSpeedBoost = false
                                    engine.cancelTemporarySpeedBoost()
                                    PipelineLogger.shared.logPlayer(
                                        session: sessionId,
                                        category: "PlayerGesture",
                                        message: "Hold-for-2x released -> restored speed"
                                    )
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 25)
                            .onChanged { value in
                                guard !isControlsLocked && !isHoldingSpeedBoost && playerSettings.enableSeekGesture else { return }
                                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                                if !isDraggingSeek {
                                    isDraggingSeek = true
                                    controlsTimer?.invalidate()
                                    seekGestureStartPosition = engine.currentPositionSeconds
                                }
                                let duration = engine.durationSeconds > 0 ? engine.durationSeconds : 600.0
                                let sensitivity: Double = min(120.0, max(30.0, duration * 0.2))
                                let fraction = Double(value.translation.width) / Double(proxy.size.width * 0.3)
                                let offsetSeconds = fraction * sensitivity
                                let target = max(0.0, min(duration, seekGestureStartPosition + offsetSeconds))
                                seekGestureOffset = offsetSeconds
                                seekHUDText = String(format: "%@ (%+.0fs)", formatTime(target), offsetSeconds)
                                showSeekHUD = true
                            }
                            .onEnded { _ in
                                guard isDraggingSeek else { return }
                                isDraggingSeek = false
                                let duration = engine.durationSeconds > 0 ? engine.durationSeconds : 600.0
                                let target = max(0.0, min(duration, seekGestureStartPosition + seekGestureOffset))
                                engine.seek(to: target)
                                Task { @MainActor in
                                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ }
                                    showSeekHUD = false
                                }
                                resetControlsTimer()
                            }
                    )
                    .highPriorityGesture(
                        TapGesture(count: 1)
                            .onEnded {
                                guard !isControlsLocked && !isHoldingSpeedBoost && !isDraggingSeek else { return }
                                PipelineLogger.shared.logPlayer(
                                    session: sessionId,
                                    category: "PlayerGesture",
                                    message: "Single-tap centre zone -> toggle controls (was \(showControls))"
                                )
                                toggleControlsVisibility()
                            }
                    )

                // Right 35%: Volume Drag + Double-tap Forward (+10s) + Single-tap Controls
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: proxy.size.width * 0.35)
                    .gesture(
                        DragGesture(minimumDistance: 20)
                            .onChanged { value in
                                guard !isControlsLocked && playerSettings.enableVolumeGesture else { return }
                                if !isDraggingVolume {
                                    isDraggingVolume = true
                                    controlsTimer?.invalidate()
                                    gestureStartVolume = Double(engine.volume)
                                    PipelineLogger.shared.logPlayer(
                                        session: sessionId,
                                        category: "PlayerGesture",
                                        message: "Volume drag started at \(Int(gestureStartVolume * 100))%"
                                    )
                                }
                                showControls = false
                                showVolumeHUD = true
                                let delta = -Double(value.translation.height) / Double(proxy.size.height * 0.7)
                                let newLevel = max(0.0, min(1.0, gestureStartVolume + delta))
                                volumeLevel = newLevel
                                engine.setVolume(Float(newLevel))
                            }
                            .onEnded { _ in
                                isDraggingVolume = false
                                PipelineLogger.shared.logPlayer(
                                    session: sessionId,
                                    category: "PlayerGesture",
                                    message: "Volume drag ended -> \(Int(volumeLevel * 100))%"
                                )
                                Task { @MainActor in
                                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ }
                                    showVolumeHUD = false
                                }
                                resetControlsTimer()
                            }
                    )
                    .onTapGesture(count: 2) {
                        guard !isControlsLocked && !isDraggingVolume else { return }
                        guard playerSettings.enableDoubleTapSeek else { return }
                        let seekStep = Double(playerSettings.seekIntervalSeconds)
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerGesture",
                            message: "Double-tap right zone -> forward +\(seekStep)s"
                        )
                        engine.seekBy(offsetSeconds: seekStep)
                        showTemporaryHUD("⏩ \(Int(seekStep))s")
                        resetControlsTimer()
                    }
                    .onTapGesture(count: 1) {
                        guard !isControlsLocked && !isDraggingVolume else { return }
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerGesture",
                            message: "Single-tap right zone -> toggle controls (was \(showControls))"
                        )
                        toggleControlsVisibility()
                    }
            }
        }
    }

    // MARK: - HUD Feedback Overlays

    private var hudOverlayView: some View {
        VStack {
            if isHoldingSpeedBoost {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .foregroundColor(.yellow)
                    Text(L10n.tr("2× Speed"))
                        .scaledFont(size: 14, weight: .bold)
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.yellow.opacity(0.4), lineWidth: 1))
                .preferredColorScheme(.dark)
                .shadow(color: .black.opacity(0.3), radius: 8)
                .padding(.top, 50)
                .transition(.scale.combined(with: .opacity))
            }

            if showBrightnessHUD {
                hudPill(icon: "sun.max.fill", label: "Brightness", value: brightnessLevel, accent: .yellow)
                    .transition(.scale.combined(with: .opacity))
            }

            if showVolumeHUD {
                hudPill(icon: volumeLevel > 0 ? "speaker.wave.3.fill" : "speaker.slash.fill", label: "Volume", value: volumeLevel, accent: .cyan)
                    .transition(.scale.combined(with: .opacity))
            }

            if showSeekHUD {
                HStack(spacing: 8) {
                    if seekHUDText.hasPrefix("-") {
                        Image(systemName: seekIconName(seconds: playerSettings.seekIntervalSeconds, isForward: false))
                            .scaledFont(size: 18, weight: .bold)
                            .foregroundColor(.white)
                    } else if seekHUDText.hasPrefix("+") {
                        Image(systemName: seekIconName(seconds: playerSettings.seekIntervalSeconds, isForward: true))
                            .scaledFont(size: 18, weight: .bold)
                            .foregroundColor(.white)
                    }
                    Text(seekHUDText)
                        .font(.headline.bold())
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                .preferredColorScheme(.dark)
                .shadow(color: .black.opacity(0.3), radius: 8)
                .padding(.top, 60)
                .transition(.scale.combined(with: .opacity))
            }

            Spacer()
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: showSeekHUD)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isHoldingSpeedBoost)
        .allowsHitTesting(false)
    }

    private func hudPill(icon: String, label: String, value: Double, accent: Color = .white) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .scaledFont(size: 18, weight: .semibold)
                    .foregroundColor(accent)
                Text(label)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                Spacer()
                Text("\(Int(max(0, min(value, 1)) * 100))%")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundColor(.white.opacity(0.8))
            }
            GeometryReader { p in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: 6)
                    Capsule()
                        .fill(LinearGradient(colors: [accent, .white], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, min(CGFloat(value) * p.size.width, p.size.width)), height: 6)
                }
            }
            .frame(width: 150, height: 6)
        }
        .frame(width: 150)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .preferredColorScheme(.dark)
        .shadow(color: .black.opacity(0.35), radius: 10)
        .padding(.top, 60)
    }

    // MARK: - VLC-Style Controls Overlay

    private var controlsOverlayView: some View {
        VStack {
            // Header Bar: Video title and close button only
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .scaledFont(size: 14, weight: .bold)
                        .foregroundColor(.white)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                        .preferredColorScheme(.dark)
                }
                .accessibilityLabel(L10n.tr("Close Player"))

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                if engine.streamContext.isLive {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                        Text(engine.streamContext.isDVRSeekable ? "LIVE DVR" : "LIVE")
                            .scaledFont(size: 10, weight: .black)
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.85))
                    .cornerRadius(4)
                }

                if let speed = engine.streamContext.swarmDownloadSpeed, speed > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .scaledFont(size: 11)
                            .foregroundColor(.green)
                        Text(formatSwarmSpeed(speed))
                            .scaledFont(size: 10, weight: .bold, design: .monospaced)
                            .foregroundColor(.white)
                        if let peers = engine.streamContext.swarmConnectedPeers, peers > 0 {
                            Text(L10n.tr("· %@p", String(describing: peers)))
                                .scaledFont(size: 10, weight: .medium)
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.5))
                    .cornerRadius(4)
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0.7), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Spacer()

            // Center Play / Pause & Dynamic Interval Skip
            HStack(spacing: 40) {
                Button {
                    let interval = Double(playerSettings.seekIntervalSeconds)
                    engine.seekBy(offsetSeconds: -interval)
                    resetControlsTimer()
                } label: {
                    Image(systemName: seekIconName(seconds: playerSettings.seekIntervalSeconds, isForward: false))
                        .scaledFont(size: 32)
                        .foregroundColor(.white)
                }
                .accessibilityLabel(L10n.tr("Skip Backward %d Seconds", playerSettings.seekIntervalSeconds))

                if engine.playbackState.isBuffering {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.6)
                        .accessibilityLabel(L10n.tr("Buffering"))
                } else {
                    Button {
                        if engine.playbackState.isEnded {
                            engine.replay()
                        } else {
                            engine.togglePlayPause()
                        }
                        resetControlsTimer()
                    } label: {
                        Image(systemName: engine.playbackState.isEnded ? "arrow.counterclockwise.circle.fill" : (engine.playbackState.isPlaying ? "pause.circle.fill" : "play.circle.fill"))
                            .scaledFont(size: 64)
                            .foregroundColor(.white)
                    }
                    .accessibilityLabel(engine.playbackState.isEnded ? L10n.tr("Replay") : (engine.playbackState.isPlaying ? L10n.tr("Pause") : L10n.tr("Play")))
                }

                Button {
                    let interval = Double(playerSettings.seekIntervalSeconds)
                    engine.seekBy(offsetSeconds: interval)
                    resetControlsTimer()
                } label: {
                    Image(systemName: seekIconName(seconds: playerSettings.seekIntervalSeconds, isForward: true))
                        .scaledFont(size: 32)
                        .foregroundColor(.white)
                }
                .accessibilityLabel(L10n.tr("Skip Forward %d Seconds", playerSettings.seekIntervalSeconds))
            }

            Spacer()

            // Bottom Control Area (Row 1: Timeline, Row 2: Horizontally Scrollable Toolbar)
            VStack(spacing: 10) {
                // Bottom row 1: Timeline, current time, duration
                HStack(spacing: 12) {
                    Text(formatTime(isDraggingScrubber ? scrubPosition : engine.currentPositionSeconds))
                        .scaledFont(size: 12, weight: .medium, design: .monospaced)
                        .foregroundColor(.white)

                    Slider(
                        value: Binding(
                            get: { isDraggingScrubber ? scrubPosition : engine.currentPositionSeconds },
                            set: { newValue in
                                isDraggingScrubber = true
                                scrubPosition = newValue
                            }
                        ),
                        in: 0...max(1.0, engine.durationSeconds),
                        onEditingChanged: { editing in
                            if !editing {
                                engine.seek(to: scrubPosition)
                                isDraggingScrubber = false
                                resetControlsTimer()
                            }
                        }
                    )
                    .accentColor(.blue)
                    .accessibilityLabel(L10n.tr("Playback Timeline"))

                    // Toggle duration between total time and remaining time
                    Button {
                        showRemainingTime.toggle()
                    } label: {
                        if showRemainingTime {
                            let rem = max(0.0, engine.durationSeconds - (isDraggingScrubber ? scrubPosition : engine.currentPositionSeconds))
                            Text("-" + formatTime(rem))
                                .scaledFont(size: 12, weight: .medium, design: .monospaced)
                                .foregroundColor(.white.opacity(0.8))
                        } else {
                            Text(formatTime(engine.durationSeconds))
                                .scaledFont(size: 12, weight: .medium, design: .monospaced)
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                }

                // Bottom row 2: Speed, subtitles, subtitle delay, orientation, aspect ratio, mute, PiP, lock, diagnostics
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        // 1. Continuous Speed Floating Panel Trigger
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showSpeedPanel.toggle()
                                if showSpeedPanel {
                                    showSubtitleDelayPanel = false
                                }
                            }
                            resetControlsTimer()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "gauge.with.needle")
                                    .scaledFont(size: 12)
                                Text(String(format: "%.2f×", engine.playbackRate))
                                    .scaledFont(size: 12, weight: .bold, design: .monospaced)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(showSpeedPanel ? Color.white.opacity(0.25) : Color.black.opacity(0.4))
                            .foregroundColor(showSpeedPanel ? Color.orange : .white)
                            .cornerRadius(6)
                        }

                        // 2. Subtitles & Audio Track Selector
                        Button {
                            showTrackSelectionSheet = true
                            resetControlsTimer()
                        } label: {
                            Image(systemName: "captions.bubble.fill")
                                .scaledFont(size: 15, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }

                        // 3. Subtitle Delay / Sync Adjuster (Floating Panel Trigger)
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showSubtitleDelayPanel.toggle()
                                if showSubtitleDelayPanel {
                                    showSpeedPanel = false
                                }
                            }
                            resetControlsTimer()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "timer")
                                    .scaledFont(size: 14, weight: .semibold)
                                if abs(engine.trackManager.subtitleDelay) > 0.001 {
                                    Text(formatDelayMilliseconds(engine.trackManager.subtitleDelay))
                                        .scaledFont(size: 11, weight: .bold, design: .monospaced)
                                }
                            }
                            .foregroundColor(showSubtitleDelayPanel ? Color.orange : .white)
                            .padding(6)
                            .background(showSubtitleDelayPanel ? Color.white.opacity(0.25) : Color.black.opacity(0.4))
                            .cornerRadius(12)
                        }

                        // 4. Interface Orientation Toggle Button
                        Button {
                            toggleInterfaceOrientation()
                            resetControlsTimer()
                        } label: {
                            Image(systemName: "rotate.right")
                                .scaledFont(size: 15, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }

                        // 5. Aspect Ratio Selector Button
                        Button {
                            cycleAspectRatio()
                            resetControlsTimer()
                        } label: {
                            Text(aspectRatio.rawValue)
                                .scaledFont(size: 12, weight: .bold)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.2))
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }

                        // 6. Mute / Unmute Button
                        Button {
                            engine.toggleMute()
                            resetControlsTimer()
                        } label: {
                            Image(systemName: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .scaledFont(size: 15, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }

                        // 7. Picture-in-Picture Button
                        #if canImport(AVFoundation) && canImport(UIKit) && canImport(AVKit)
                        if engine.supportsPictureInPicture {
                            Button {
                                layerViewRef?.togglePiP()
                                resetControlsTimer()
                            } label: {
                                Image(systemName: "pip.enter")
                                    .scaledFont(size: 15, weight: .semibold)
                                    .foregroundColor(.white)
                                    .padding(6)
                                    .background(Color.black.opacity(0.4))
                                    .clipShape(Circle())
                            }
                        }
                        #endif

                        // 8. Lock Controls Button
                        Button {
                            withAnimation {
                                isControlsLocked = true
                                showControls = false
                                showSubtitleDelayPanel = false
                                showSpeedPanel = false
                            }
                            PipelineLogger.shared.logPlayer(
                                session: sessionId,
                                category: "PlayerGesture",
                                message: "Controls locked by user"
                            )
                        } label: {
                            Image(systemName: "lock")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }

                        // 9. Diagnostics Log Viewer Button
                        Button {
                            showDiagnosticsSheet = true
                            resetControlsTimer()
                        } label: {
                            Image(systemName: "stethoscope")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }

                        // 10. More / Player Settings Menu
                        Menu {
                            Button {
                                showPlayerSettingsSheet = true
                                resetControlsTimer()
                            } label: {
                                Label(L10n.tr("Player Settings"), systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .scaledFont(size: 14, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.4))
                                .clipShape(Circle())
                        }
                        .accessibilityLabel(L10n.tr("More Options"))

                        if let res = engine.metadata.naturalWidth, let h = engine.metadata.naturalHeight {
                            Text("\(Int(res))×\(Int(h))")
                                .scaledFont(size: 11, weight: .medium)
                                .foregroundColor(.white.opacity(0.7))
                                .padding(.leading, 4)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .background(
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.85)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

}

public struct IdentifiablePlayerSource: Identifiable, Sendable {
    public var id: String { source.mediaIdentifier }
    public let source: LIDPlayerSource

    public init(source: LIDPlayerSource) {
        self.source = source
    }
}

extension View {
    /// Presents the full-screen LID Player on iOS, falling back to sheet presentation on macOS.
    @ViewBuilder
    public func lidPlayerPresentation(url: Binding<URL?>, title: String) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: Binding<IdentifiableURL?>(
            get: { url.wrappedValue.map { IdentifiableURL(url: $0) } },
            set: { url.wrappedValue = $0?.url }
        )) { item in
            LIDPlayerView(url: item.url, title: title) {
                url.wrappedValue = nil
            }
        }
        #else
        self.sheet(item: Binding<IdentifiableURL?>(
            get: { url.wrappedValue.map { IdentifiableURL(url: $0) } },
            set: { url.wrappedValue = $0?.url }
        )) { item in
            LIDPlayerView(url: item.url, title: title) {
                url.wrappedValue = nil
            }
        }
        #endif
    }

    /// Presents the full-screen LID Player configured with any `LIDPlayerSource` (file, HLS, DASH, or torrent).
    @ViewBuilder
    public func lidPlayerPresentation(source: Binding<LIDPlayerSource?>) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: Binding<IdentifiablePlayerSource?>(
            get: { source.wrappedValue.map { IdentifiablePlayerSource(source: $0) } },
            set: { source.wrappedValue = $0?.source }
        )) { item in
            LIDPlayerView(source: item.source) {
                source.wrappedValue = nil
            }
        }
        #else
        self.sheet(item: Binding<IdentifiablePlayerSource?>(
            get: { source.wrappedValue.map { IdentifiablePlayerSource(source: $0) } },
            set: { source.wrappedValue = $0?.source }
        )) { item in
            LIDPlayerView(source: item.source) {
                source.wrappedValue = nil
            }
        }
        #endif
    }
}
#endif
