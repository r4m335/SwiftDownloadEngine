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


extension LIDPlayerView {
    // MARK: - Track Selection Sheet

    var trackSelectionSheetView: some View {
        let hasQuality = !engine.trackManager.availableQualityOptions.isEmpty
        return NavigationView {
            VStack(spacing: 0) {
                Picker(L10n.tr("Track Category"), selection: $selectedTrackTab) {
                    Text(L10n.tr("Audio (%d)", engine.trackManager.availableAudioTracks.count)).tag(0)
                    Text(L10n.tr("Subtitles (%d)", max(0, engine.trackManager.availableSubtitleTracks.count - 1))).tag(1)
                    if hasQuality {
                        Text(L10n.tr("Quality")).tag(2)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                List {
                    if selectedTrackTab == 0 {
                        audioTrackTabContent
                    } else if selectedTrackTab == 1 {
                        subtitleTrackTabContent
                    } else if hasQuality {
                        qualityTrackTabContent
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
            }
            .navigationTitle(hasQuality ? L10n.tr("Quality, Audio & Subtitles") : L10n.tr("Audio & Subtitles"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) {
                        showTrackSelectionSheet = false
                    }
                }
            }
            #if canImport(UniformTypeIdentifiers)
            .fileImporter(
                isPresented: $showSubtitleFileImporter,
                allowedContentTypes: [.plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    let tempCopy = FileManager.default.temporaryDirectory
                        .appendingPathComponent("sub_\(UUID().uuidString)_\(url.lastPathComponent)")
                    do {
                        if FileManager.default.fileExists(atPath: tempCopy.path) {
                            try FileManager.default.removeItem(at: tempCopy)
                        }
                        try FileManager.default.copyItem(at: url, to: tempCopy)
                        engine.addExternalSubtitle(url: tempCopy, displayName: url.lastPathComponent, autoSelect: true)
                    } catch {
                        engine.addExternalSubtitle(url: url, displayName: url.lastPathComponent, autoSelect: true)
                    }
                }
            }
            #endif
            .alert(L10n.tr("Add External Subtitle"), isPresented: $showExternalSubtitlePrompt) {
                TextField(L10n.tr("File path or URL (e.g. /path/to/sub.srt)"), text: $externalSubtitlePathInput)
                Button(L10n.tr("Add")) {
                    let trimmed = externalSubtitlePathInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        let fileURL = trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : URL(string: trimmed)
                        if let targetURL = fileURL {
                            engine.addExternalSubtitle(url: targetURL)
                        }
                    }
                    externalSubtitlePathInput = ""
                }
                Button(L10n.tr("Cancel"), role: .cancel) {
                    externalSubtitlePathInput = ""
                }
            } message: {
                Text(L10n.tr("Enter the local file path or URL for an external SRT or WebVTT subtitle file."))
            }
        }
        .modernStackNavigation()
    }

    @ViewBuilder
    var audioTrackTabContent: some View {
        Section(header: Text(L10n.tr("Audio Output"))) {
            Toggle(isOn: Binding(
                get: { engine.isMuted },
                set: { newValue in
                    if newValue != engine.isMuted {
                        engine.toggleMute()
                    }
                }
            )) {
                Label(L10n.tr("Mute Audio"), systemImage: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
        }

        Section(header: Text(L10n.tr("Available Audio Tracks"))) {
            if engine.trackManager.availableAudioTracks.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .foregroundColor(.secondary)
                    Text(L10n.tr("Default Audio Track"))
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(engine.trackManager.availableAudioTracks) { track in
                    let isSelected = engine.trackManager.selectedAudioTrack?.id == track.id
                    Button {
                        engine.selectAudioTrack(track)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "speaker.wave.2.circle.fill" : "speaker.wave.2")
                                .foregroundColor(isSelected ? .blue : .secondary)
                                .font(.title3)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.displayName)
                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                    .foregroundColor(.primary)

                                HStack(spacing: 6) {
                                    if let lang = track.languageCode, !lang.isEmpty {
                                        Text(lang.uppercased())
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.14))
                                            .foregroundColor(.blue)
                                            .cornerRadius(4)
                                    }
                                    if track.isDefault {
                                        Text(L10n.tr("Default"))
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.14))
                                            .foregroundColor(.secondary)
                                            .cornerRadius(4)
                                    }
                                }
                            }

                            Spacer()

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.blue)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    @ViewBuilder
    var subtitleTrackTabContent: some View {
        Section(header: Text(L10n.tr("Available Subtitles"))) {
            ForEach(engine.trackManager.availableSubtitleTracks) { track in
                let isSelected = engine.trackManager.selectedSubtitleTrack.id == track.id
                let isOff = track.id == LIDSubtitleTrack.off.id
                Button {
                    engine.selectSubtitleTrack(track)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isOff ? "xmark.circle" : (isSelected ? "captions.bubble.fill" : "captions.bubble"))
                            .foregroundColor(isSelected ? .blue : .secondary)
                            .font(.title3)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.displayName)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundColor(.primary)

                            if !isOff {
                                HStack(spacing: 6) {
                                    if let lang = track.languageCode, !lang.isEmpty {
                                        Text(lang.uppercased())
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.14))
                                            .foregroundColor(.blue)
                                            .cornerRadius(4)
                                    }
                                    Text(track.isExternal ? L10n.tr("External") : L10n.tr("Embedded"))
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((track.isExternal ? Color.purple : Color.secondary).opacity(0.14))
                                        .foregroundColor(track.isExternal ? .purple : .secondary)
                                        .cornerRadius(4)
                                }
                            }
                        }

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.blue)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }

        Section(header: Text(L10n.tr("Add Subtitles"))) {
            #if canImport(UniformTypeIdentifiers)
            Button {
                showSubtitleFileImporter = true
            } label: {
                Label(L10n.tr("Browse Subtitle File (.srt / .vtt / .ass)"), systemImage: "folder.badge.plus")
                    .foregroundColor(.blue)
            }
            #endif

            Button {
                showTrackSelectionSheet = false
                showSubtitleSearchSheet = true
            } label: {
                Label(L10n.tr("Download Subtitles Online..."), systemImage: "arrow.down.circle")
                    .foregroundColor(.blue)
            }

            Button {
                showExternalSubtitlePrompt = true
            } label: {
                Label(L10n.tr("Enter Subtitle URL / Path..."), systemImage: "link.badge.plus")
                    .foregroundColor(.blue)
            }
        }

        Section(header: Text(L10n.tr("Subtitle Sync"))) {
            HStack {
                Text(L10n.tr("Delay"))
                Spacer()
                HStack(spacing: 10) {
                    Button(L10n.tr("-100ms")) {
                        engine.setSubtitleDelay(seconds: engine.trackManager.subtitleDelay - 0.1)
                    }
                    .buttonStyle(.bordered)
                    .font(.caption.monospacedDigit())

                    Text(formatDelayMilliseconds(engine.trackManager.subtitleDelay))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 56)

                    Button(L10n.tr("+100ms")) {
                        engine.setSubtitleDelay(seconds: engine.trackManager.subtitleDelay + 0.1)
                    }
                    .buttonStyle(.bordered)
                    .font(.caption.monospacedDigit())
                }
            }

            if abs(engine.trackManager.subtitleDelay) > 0.001 {
                Button(L10n.tr("Reset Subtitle Sync")) {
                    handleResetSubtitleDelay()
                }
                .foregroundColor(.orange)
            }

            Button {
                showTrackSelectionSheet = false
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSubtitleDelayPanel = true
                    showSpeedPanel = false
                }
            } label: {
                Label(L10n.tr("Open Floating Sync Bar"), systemImage: "timer")
            }
        }
    }

    @ViewBuilder
    var qualityTrackTabContent: some View {
        Section(header: Text(L10n.tr("Video Quality"))) {
            Button {
                engine.selectQualityOption(nil)
            } label: {
                HStack {
                    Text(L10n.tr("Auto"))
                        .foregroundColor(.primary)
                    Spacer()
                    if engine.trackManager.selectedQualityOption == nil {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.blue)
                    }
                }
            }
            ForEach(engine.trackManager.availableQualityOptions) { option in
                Button {
                    engine.selectQualityOption(option)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .foregroundColor(.primary)
                            if !option.bitrateText.isEmpty {
                                Text(option.bitrateText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if engine.trackManager.selectedQualityOption?.id == option.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.blue)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Draggable Floating Panel Helpers

    func clampedFloatingPanelOffset(
        savedX: Double,
        savedY: Double,
        drag: CGSize,
        containerSize: CGSize
    ) -> CGSize {
        let halfPanelWidth: CGFloat = 170
        let maxX = max(0, (containerSize.width / 2) - halfPanelWidth - 12)
        let maxUpY = max(0, containerSize.height - 240)
        let maxDownY: CGFloat = showControls ? 90 : 20
        let rawX = CGFloat(savedX) + drag.width
        let rawY = CGFloat(savedY) + drag.height
        return CGSize(
            width: min(maxX, max(-maxX, rawX)),
            height: min(maxDownY, max(-maxUpY, rawY))
        )
    }

    func floatingPanelHeader(
        title: String,
        containerSize: CGSize,
        dragOffset: Binding<CGSize>,
        savedOffsetX: Binding<Double>,
        savedOffsetY: Binding<Double>,
        onClose: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            // Draggable dot handle
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 24, height: 24)
                Circle()
                    .fill(Color.orange)
                    .frame(width: 10, height: 10)
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        dragOffset.wrappedValue = value.translation
                    }
                    .onEnded { value in
                        let clamped = clampedFloatingPanelOffset(
                            savedX: savedOffsetX.wrappedValue,
                            savedY: savedOffsetY.wrappedValue,
                            drag: value.translation,
                            containerSize: containerSize
                        )
                        savedOffsetX.wrappedValue = Double(clamped.width)
                        savedOffsetY.wrappedValue = Double(clamped.height)
                        dragOffset.wrappedValue = .zero
                    }
            )

            Spacer()

            Text(title)
                .scaledFont(size: 15, weight: .bold)
                .foregroundColor(Color.orange)

            Spacer()

            // Close button
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: 340)
        .frame(height: 36)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Compact Floating Subtitle Delay Controller

    func floatingSubtitleDelayPanel(containerSize: CGSize) -> some View {
        VStack(spacing: 8) {
            // Row 1: Draggable dot + Title + Close button
            floatingPanelHeader(
                title: L10n.tr("Subtitle delay"),
                containerSize: containerSize,
                dragOffset: $subtitleDelayPanelDragOffset,
                savedOffsetX: $subtitleDelayPanelOffsetX,
                savedOffsetY: $subtitleDelayPanelOffsetY
            ) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSubtitleDelayPanel = false
                }
            }

            // Row 2: Stepper pill: <  0 ms  >
            HStack {
                Button {
                    adjustDelayByMilliseconds(-playerSettings.subtitleDelayStepMs)
                } label: {
                    Image(systemName: "chevron.left")
                        .scaledFont(size: 18, weight: .bold)
                        .foregroundColor(.white)
                        .frame(width: 50, height: 44)
                        .contentShape(Rectangle())
                }

                Spacer()

                Text(formatDelayMilliseconds(engine.trackManager.subtitleDelay))
                    .scaledFont(size: 17, weight: .bold, design: .monospaced)
                    .foregroundColor(.white)

                Spacer()

                Button {
                    adjustDelayByMilliseconds(playerSettings.subtitleDelayStepMs)
                } label: {
                    Image(systemName: "chevron.right")
                        .scaledFont(size: 18, weight: .bold)
                        .foregroundColor(.white)
                        .frame(width: 50, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .frame(maxWidth: 340)
            .frame(height: 44)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Row 3: Reset Button
            Button {
                handleResetSubtitleDelay()
            } label: {
                Text(L10n.tr("RESET"))
                    .scaledFont(size: 12, weight: .bold)
                    .foregroundColor(.white)
                    .frame(maxWidth: 340, minHeight: 38)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.horizontal, 20)
        .shadow(color: Color.black.opacity(0.45), radius: 8, x: 0, y: 3)
    }

    func adjustDelayByMilliseconds(_ deltaMs: Int) {
        let deltaSec = Double(deltaMs) / 1000.0
        let current = engine.trackManager.subtitleDelay
        guard current.isFinite && !current.isNaN else {
            engine.setSubtitleDelay(seconds: deltaSec)
            return
        }
        engine.setSubtitleDelay(seconds: current + deltaSec)
    }

    func formatDelayMilliseconds(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN else { return "0 ms" }
        let ms = Int(round(seconds * 1000.0))
        if ms == 0 {
            return "0 ms"
        } else if ms > 0 {
            return "+\(ms) ms"
        } else {
            return "\(ms) ms"
        }
    }

    func handleResetSubtitleDelay() {
        engine.setSubtitleDelay(seconds: 0.0)
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "SubtitleSync",
            message: "Subtitle delay reset to 0ms"
        )
    }

    // MARK: - Compact Floating Playback Speed Controller

    func floatingSpeedPanel(containerSize: CGSize) -> some View {
        VStack(spacing: 8) {
            // Row 1: Draggable dot + Title + Close button
            floatingPanelHeader(
                title: L10n.tr("Playback speed"),
                containerSize: containerSize,
                dragOffset: $speedPanelDragOffset,
                savedOffsetX: $speedPanelOffsetX,
                savedOffsetY: $speedPanelOffsetY
            ) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSpeedPanel = false
                }
            }

            // Row 2: Six-checkpoint continuous Slider pill: 0.25× ───●─── 2.0×
            PlaybackSpeedSliderControl(
                currentRate: engine.playbackRate,
                onSelectRate: { newRate in
                    engine.setPlaybackRate(newRate)
                    if playerSettings.rememberPlaybackSpeed {
                        playerSettingsStore.settings.lastSelectedPlaybackSpeed = newRate
                        playerSettingsStore.save()
                    }
                }
            )
            .padding(.horizontal, 16)
            .frame(maxWidth: 340)
            .frame(height: 48)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Row 3: Action Buttons [ Rate & Status ] [ RESET (1.0×) ]
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text(String(format: "%.2f×", engine.playbackRate))
                        .scaledFont(size: 14, weight: .bold, design: .monospaced)
                        .foregroundColor(abs(engine.playbackRate - 1.0) < 0.01 ? .white : Color.orange)

                    Text(abs(engine.playbackRate - 1.0) < 0.01 ? "Normal" : (engine.playbackRate > 1.0 ? "Faster" : "Slower"))
                        .scaledFont(size: 11, weight: .semibold)
                        .foregroundColor(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button {
                    engine.setPlaybackRate(1.0)
                    if playerSettings.rememberPlaybackSpeed {
                        playerSettingsStore.settings.lastSelectedPlaybackSpeed = 1.0
                        playerSettingsStore.save()
                    }
                } label: {
                    Text(L10n.tr("RESET"))
                        .scaledFont(size: 11, weight: .bold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 38)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(maxWidth: 340)
        }
        .padding(.horizontal, 20)
        .shadow(color: Color.black.opacity(0.45), radius: 8, x: 0, y: 3)
    }

    // MARK: - Helper Views & Methods

    var fallbackView: some View {
        VStack(spacing: 16) {
            Image(systemName: "film")
                .scaledFont(size: 48)
                .foregroundColor(.white)
            Text(title)
                .font(.headline)
                .foregroundColor(.white)
            Text(url.lastPathComponent)
                .font(.caption)
                .foregroundColor(.gray)
        }
    }

    func dismiss() {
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
        controlsTimer?.invalidate()
        if let onDismiss = onDismiss {
            onDismiss()
        }
        presentationMode.wrappedValue.dismiss()
    }

    func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.25)) {
            showControls.toggle()
        }
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "PlayerControls",
            message: "toggleControlsVisibility -> showControls = \(showControls)"
        )
        if showControls {
            resetControlsTimer()
        } else {
            controlsTimer?.invalidate()
        }
    }

    func autoDiscoverSiblingSubtitles(for mediaURL: URL) {
        guard playerSettings.autoLoadSubtitles else { return }
        let baseName = mediaURL.deletingPathExtension().lastPathComponent
        let dir = mediaURL.deletingLastPathComponent()
        guard let files = tryLogged({ try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) }) else { return }
        for f in files {
            let ext = f.pathExtension.lowercased()
            if (ext == "srt" || ext == "vtt") && f.lastPathComponent.lowercased().contains(baseName.lowercased()) {
                let shouldSelect = engine.trackManager.selectedSubtitleTrack == .off
                engine.addExternalSubtitle(url: f, displayName: f.lastPathComponent, autoSelect: shouldSelect)
            }
        }
    }

    func seekIconName(seconds: Int, isForward: Bool) -> String {
        let prefix = isForward ? "goforward" : "gobackward"
        switch seconds {
        case 5, 10, 15, 30:
            return "\(prefix).\(seconds)"
        default:
            return prefix
        }
    }

    func showTemporaryHUD(_ text: String) {
        seekHUDText = text
        showSeekHUD = true
        Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { /* Task cancelled */ }
            showSeekHUD = false
        }
    }

    func resetControlsTimer() {
        controlsTimer?.invalidate()
        guard !isDraggingBrightness && !isDraggingVolume else { return }
        let hideDelay = playerSettings.autoHideControlsSeconds
        guard hideDelay > 0 else { return }
        controlsTimer = Timer.scheduledTimer(withTimeInterval: Double(hideDelay), repeats: false) { _ in
            Task { @MainActor in
                withAnimation(.easeInOut(duration: 0.3)) {
                    if engine.playbackState.isPlaying && !isControlsLocked && !isDraggingBrightness && !isDraggingVolume {
                        showControls = false
                        PipelineLogger.shared.logPlayer(
                            session: sessionId,
                            category: "PlayerControls",
                            message: "Controls auto-hidden after timeout"
                        )
                    }
                }
            }
        }
    }

    func toggleInterfaceOrientation() {
        #if canImport(UIKit)
        orientationManager.toggleOrientation(session: sessionId)
        #endif
    }

    func cycleAspectRatio() {
        let all = LIDAspectRatio.allCases
        if let idx = all.firstIndex(of: aspectRatio) {
            let next = all[(idx + 1) % all.count]
            aspectRatio = next
            engine.setAspectRatio(next)
            zoomScale = 1.0
            showTemporaryHUD(next.rawValue)
        }
    }

    func cyclePlaybackSpeed() {
        let speeds = LIDPlaybackSpeed.allCases
        if let idx = speeds.firstIndex(of: engine.playbackSpeed) {
            let next = speeds[(idx + 1) % speeds.count]
            engine.setPlaybackSpeed(next)
        }
    }

    func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }

    func formatSwarmSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "0 B/s" }
        if bytesPerSecond >= 1024 * 1024 {
            return String(format: "%.1f MB/s", bytesPerSecond / (1024 * 1024))
        } else if bytesPerSecond >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1024)
        } else {
            return String(format: "%.0f B/s", bytesPerSecond)
        }
    }
}

/// Six-checkpoint continuous playback speed slider (0.25× – 2.0×) with prominent 1.0× marker.
/// Dragging remains smooth; releasing or tapping snaps to the nearest checkpoint.
private struct PlaybackSpeedSliderControl: View {
    static let checkpoints: [Double] = [0.25, 0.5, 1.0, 1.25, 1.5, 2.0]
    static let minRate: Double = 0.25
    static let maxRate: Double = 2.0

    let currentRate: Double
    let onSelectRate: (Double) -> Void

    @State private var draftRate: Double = 1.0
    @State private var isDragging: Bool = false

    private static func positionFraction(for speed: Double) -> CGFloat {
        CGFloat((speed - minRate) / (maxRate - minRate))
    }

    static func nearestCheckpoint(for rate: Double) -> Double {
        let clamped = max(minRate, min(maxRate, rate))
        return checkpoints.min(by: { abs($0 - clamped) < abs($1 - clamped) }) ?? 1.0
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("0.25×")
                .scaledFont(size: 11, weight: .bold, design: .monospaced)
                .foregroundColor(.white.opacity(0.7))

            GeometryReader { geometry in
                let trackWidth = max(1, geometry.size.width - 20)
                ZStack(alignment: .leading) {
                    // Checkpoint tick markers positioned proportionally along the slider track
                    ZStack(alignment: .leading) {
                        ForEach(Self.checkpoints, id: \.self) { speed in
                            let isNormal = abs(speed - 1.0) < 0.01
                            let isSelected = abs((isDragging ? draftRate : currentRate) - speed) < 0.01
                            let size: CGFloat = isNormal ? 10 : 6
                            Circle()
                                .fill(isSelected ? Color.orange : (isNormal ? Color.white : Color.white.opacity(0.55)))
                                .frame(width: size, height: size)
                                .offset(x: 10 + trackWidth * Self.positionFraction(for: speed) - size / 2)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    draftRate = speed
                                    onSelectRate(speed)
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { isDragging ? draftRate : max(Self.minRate, min(Self.maxRate, currentRate)) },
                            set: { newValue in
                                draftRate = newValue
                            }
                        ),
                        in: Self.minRate...Self.maxRate,
                        onEditingChanged: { editing in
                            isDragging = editing
                            if !editing {
                                let snapped = Self.nearestCheckpoint(for: draftRate)
                                draftRate = snapped
                                onSelectRate(snapped)
                            }
                        }
                    )
                    .accentColor(Color.orange)
                }
                .contentShape(Rectangle())
                .applySpeedTrackTap(trackWidth: trackWidth) { tappedRate in
                    guard !isDragging else { return }
                    let snapped = Self.nearestCheckpoint(for: tappedRate)
                    draftRate = snapped
                    onSelectRate(snapped)
                }
            }
            .frame(height: 36)

            Text("2.0×")
                .scaledFont(size: 11, weight: .bold, design: .monospaced)
                .foregroundColor(.white.opacity(0.7))
        }
        .onAppear {
            draftRate = Self.nearestCheckpoint(for: currentRate)
        }
        .onChange(of: currentRate) { updated in
            if !isDragging {
                draftRate = max(Self.minRate, min(Self.maxRate, updated))
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func applySpeedTrackTap(trackWidth: CGFloat, onTapRate: @escaping (Double) -> Void) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            self.simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    let fraction = min(1, max(0, (value.location.x - 10) / max(1, trackWidth)))
                    let tappedRate = PlaybackSpeedSliderControl.minRate
                        + Double(fraction) * (PlaybackSpeedSliderControl.maxRate - PlaybackSpeedSliderControl.minRate)
                    onTapRate(tappedRate)
                }
            )
        } else {
            self
        }
    }
}
#endif
