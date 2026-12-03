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

    // MARK: - Compact Floating Subtitle Delay Controller (VLC-Style Sync)

    var floatingSubtitleDelayPanel: some View {
        VStack(spacing: 8) {
            // Row 1: Title pill
            Text(L10n.tr("Subtitle delay"))
                .scaledFont(size: 15, weight: .bold)
                .foregroundColor(Color.orange)
                .frame(maxWidth: 340)
                .frame(height: 36)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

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

            // Row 3: Action Buttons [ ✓ VOICE HEARD ] [ ✓ TEXT SEEN ] [ RESET ]
            HStack(spacing: 8) {
                // Voice Heard Button
                Button {
                    handleVoiceHeardTapped()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .scaledFont(size: 11, weight: .black)
                        Text(L10n.tr("VOICE HEARD"))
                            .scaledFont(size: 11, weight: .bold)
                    }
                    .foregroundColor(voiceHeardTime != nil ? Color.orange : .white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Text Seen Button
                Button {
                    handleTextSeenTapped()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .scaledFont(size: 11, weight: .black)
                        Text(L10n.tr("TEXT SEEN"))
                            .scaledFont(size: 11, weight: .bold)
                    }
                    .foregroundColor(textSeenTime != nil ? Color.orange : .white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Reset Button
                Button {
                    handleResetSubtitleDelay()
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

    func handleVoiceHeardTapped() {
        let now = engine.currentPositionSeconds
        voiceHeardTime = now
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "SubtitleSync",
            message: "Voice heard recorded at \(String(format: "%.3f", now))s"
        )
        if let textTime = textSeenTime {
            applyCalculatedSubtitleDelay(voiceTime: now, textTime: textTime)
        }
    }

    func handleTextSeenTapped() {
        let now = engine.currentPositionSeconds
        textSeenTime = now
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "SubtitleSync",
            message: "Text seen recorded at \(String(format: "%.3f", now))s"
        )
        if let voiceTime = voiceHeardTime {
            applyCalculatedSubtitleDelay(voiceTime: voiceTime, textTime: now)
        }
    }

    func applyCalculatedSubtitleDelay(voiceTime: Double, textTime: Double) {
        let rawDiff = voiceTime - textTime
        // Round to nearest 50ms for clean integer-friendly offset
        let roundedDiff = (round(rawDiff * 20.0) / 20.0)
        let current = engine.trackManager.subtitleDelay
        let base = (current.isFinite && !current.isNaN) ? current : 0.0
        let newDelay = base + roundedDiff
        engine.setSubtitleDelay(seconds: newDelay)
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "SubtitleSync",
            message: "Calculated sync delay: diff=\(String(format: "%.3f", roundedDiff))s, newDelay=\(String(format: "%.3f", newDelay))s"
        )
        voiceHeardTime = nil
        textSeenTime = nil
    }

    func handleResetSubtitleDelay() {
        engine.setSubtitleDelay(seconds: 0.0)
        voiceHeardTime = nil
        textSeenTime = nil
        PipelineLogger.shared.logPlayer(
            session: sessionId,
            category: "SubtitleSync",
            message: "Subtitle delay reset to 0ms"
        )
    }

    // MARK: - Compact Floating Playback Speed Controller

    var floatingSpeedPanel: some View {
        VStack(spacing: 8) {
            // Row 1: Title pill
            Text(L10n.tr("Playback speed"))
                .scaledFont(size: 15, weight: .bold)
                .foregroundColor(Color.orange)
                .frame(maxWidth: 340)
                .frame(height: 36)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Row 2: Continuous Slider pill: 0.0× ───●─── 2.0×
            HStack(spacing: 12) {
                Text("0.0×")
                    .scaledFont(size: 12, weight: .bold, design: .monospaced)
                    .foregroundColor(.white.opacity(0.7))

                Slider(
                    value: Binding(
                        get: { engine.playbackRate },
                        set: { newRate in
                            engine.setPlaybackRate(newRate)
                            if playerSettings.rememberPlaybackSpeed {
                                playerSettingsStore.settings.lastSelectedPlaybackSpeed = newRate
                                playerSettingsStore.save()
                            }
                        }
                    ),
                    in: 0.0...2.0
                )
                .accentColor(Color.orange)

                Text("2.0×")
                    .scaledFont(size: 12, weight: .bold, design: .monospaced)
                    .foregroundColor(.white.opacity(0.7))
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: 340)
            .frame(height: 44)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Row 3: Action Buttons [ Rate & Status ] [ RESET (1.0×) ]
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text(String(format: "%.2f×", engine.playbackRate))
                        .scaledFont(size: 14, weight: .bold, design: .monospaced)
                        .foregroundColor(abs(engine.playbackRate - 1.0) < 0.01 ? .white : Color.orange)

                    Text(engine.playbackRate == 0 ? "Paused" : (abs(engine.playbackRate - 1.0) < 0.01 ? "Normal" : (engine.playbackRate > 1.0 ? "Faster" : "Slower")))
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
        voiceHeardTime = nil
        textSeenTime = nil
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
#endif
