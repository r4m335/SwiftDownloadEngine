#if canImport(SwiftUI)
import SwiftUI

/// Dedicated sub-settings screen for LID Media Player playback behavior, aspect ratio,
/// subtitles styling, audio track defaults, VLC-style gesture controls, and display orientation.
public struct MediaPlayerSettingsView: View {
    @ObservedObject public var settingsStore: LIDPlayerSettingsStore = LIDPlayerSettingsStore()
    @AppStorage("mediaLibraryGridView") private var mediaLibraryGridView: Bool = false

    private let availableSpeeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    private let availableSeekIntervals: [Int] = [5, 10, 15, 30]
    private let availableAutoHideIntervals: [(label: String, seconds: Int)] = [
        ("2 seconds", 2),
        ("3 seconds", 3),
        ("4 seconds (Default)", 4),
        ("5 seconds", 5),
        ("8 seconds", 8),
        ("Never", 0)
    ]
    private let commonLanguages: [String] = [
        "Any", "English", "Spanish", "French", "German", "Japanese", "Chinese", "Arabic", "Portuguese", "Russian"
    ]
    private let availableDelaySteps: [Int] = [50, 100, 250, 500]

    public init() {}

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Media Player & Files"))
                            .font(.title2.weight(.bold))
                            .foregroundColor(.primary)
                        Text(L10n.tr("Customize playback, subtitles, audio, gestures, and library layout."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)

                    if !LIDPlaybackEngine.isMPVAvailable {
                        Label(
                            L10n.tr("mpv (libmpv) is not linked in this build. Only native AVFoundation playback is available."),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundColor(.orange)
                        .font(.subheadline)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
                        )
                    }

                    playbackCard
                    subtitlesCard
                    audioCard
                    gesturesCard
                    orientationCard
                    filesLibraryCard

                    // Reset Action
                    Button(role: .destructive) {
                        settingsStore.resetToDefaults()
                    } label: {
                        Label(L10n.tr("Reset Player Settings to Defaults"), systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.red.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .navigationTitle(L10n.tr("Media Player & Files"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - Playback Behavior Card

    private var playbackCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Playback"),
            title: L10n.tr("Playback Behavior"),
            systemImage: "play.circle.fill",
            tint: .blue
        ) {
            menuPickerRow(L10n.tr("Default Playback Speed")) {
                Picker(L10n.tr("Default Playback Speed"), selection: $settingsStore.settings.defaultPlaybackSpeed) {
                    ForEach(availableSpeeds, id: \.self) { speed in
                        Text(String(format: "%.2f×", speed)).tag(speed)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            Toggle(L10n.tr("Remember Last Playback Speed"), isOn: $settingsStore.settings.rememberPlaybackSpeed)
                .font(.subheadline.weight(.medium))

            settingsDivider

            menuPickerRow(L10n.tr("Default Aspect Ratio")) {
                Picker(L10n.tr("Default Aspect Ratio"), selection: $settingsStore.settings.defaultAspectRatio) {
                    ForEach(LIDAspectRatio.allCases, id: \.self) { ratio in
                        Text(ratio.displayName).tag(ratio)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            Toggle(L10n.tr("Resume Playback Position"), isOn: $settingsStore.settings.resumePlaybackPosition)
                .font(.subheadline.weight(.medium))

            settingsDivider

            menuPickerRow(L10n.tr("Seek Interval")) {
                Picker(L10n.tr("Seek Interval"), selection: $settingsStore.settings.seekIntervalSeconds) {
                    ForEach(availableSeekIntervals, id: \.self) { interval in
                        Text(L10n.tr("%@ seconds", String(describing: interval))).tag(interval)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            menuPickerRow(L10n.tr("Auto-Hide Controls")) {
                Picker(L10n.tr("Auto-Hide Controls"), selection: $settingsStore.settings.autoHideControlsSeconds) {
                    ForEach(availableAutoHideIntervals, id: \.seconds) { item in
                        Text(item.label).tag(item.seconds)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
    }

    // MARK: - Subtitles & Captions Card

    private var subtitlesCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Subtitles"),
            title: L10n.tr("Subtitles & Captions"),
            systemImage: "captions.bubble.fill",
            tint: .orange
        ) {
            Toggle(L10n.tr("Auto-Load Sibling Subtitles"), isOn: $settingsStore.settings.autoLoadSubtitles)
                .font(.subheadline.weight(.medium))

            settingsDivider

            Toggle(L10n.tr("Remember Subtitle Selection"), isOn: $settingsStore.settings.rememberSubtitleTrack)
                .font(.subheadline.weight(.medium))

            settingsDivider

            menuPickerRow(L10n.tr("Preferred Subtitle Language")) {
                Picker(L10n.tr("Preferred Subtitle Language"), selection: $settingsStore.settings.defaultSubtitleLanguage) {
                    ForEach(commonLanguages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            Stepper(value: $settingsStore.settings.subtitleFontSize, in: 12...32, step: 1) {
                HStack {
                    Text(L10n.tr("Subtitle Font Size"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(settingsStore.settings.subtitleFontSize)) pt")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }
            }

            settingsDivider

            menuPickerRow(L10n.tr("Subtitle Text Color")) {
                Picker(L10n.tr("Subtitle Text Color"), selection: $settingsStore.settings.subtitleTextColor) {
                    ForEach(LIDPlayerSubtitleColor.allCases) { color in
                        Text(color.rawValue).tag(color)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("Background Opacity"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(settingsStore.settings.subtitleBackgroundOpacity * 100))%")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }
                Slider(value: $settingsStore.settings.subtitleBackgroundOpacity, in: 0.0...1.0, step: 0.05)
            }

            settingsDivider

            menuPickerRow(L10n.tr("Subtitle Delay Step")) {
                Picker(L10n.tr("Subtitle Delay Step"), selection: $settingsStore.settings.subtitleDelayStepMs) {
                    ForEach(availableDelaySteps, id: \.self) { step in
                        Text(L10n.tr("%@ ms", String(describing: step))).tag(step)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            // Live Subtitle Preview
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Live Subtitle Preview"))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 74)

                    Text(L10n.tr("The quick brown fox jumps over the lazy dog."))
                        .scaledFont(size: CGFloat(settingsStore.settings.subtitleFontSize), weight: .bold, relativeTo: .title3)
                        .foregroundColor(settingsStore.settings.subtitleTextColor.swiftUIColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(settingsStore.settings.subtitleBackgroundOpacity))
                        .cornerRadius(6)
                        .padding(.horizontal, 8)
                }
            }
        }
    }

    // MARK: - Audio Tracks Card

    private var audioCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Audio"),
            title: L10n.tr("Audio Tracks"),
            systemImage: "waveform",
            tint: .purple
        ) {
            menuPickerRow(L10n.tr("Preferred Audio Language")) {
                Picker(L10n.tr("Preferred Audio Language"), selection: $settingsStore.settings.defaultAudioLanguage) {
                    ForEach(commonLanguages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            Toggle(L10n.tr("Remember Audio Track Selection"), isOn: $settingsStore.settings.rememberAudioTrack)
                .font(.subheadline.weight(.medium))

            settingsDivider

            Toggle(L10n.tr("Background Audio Playback"), isOn: $settingsStore.settings.enableBackgroundAudio)
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Gesture Controls Card

    private var gesturesCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Gestures"),
            title: L10n.tr("Gestures & Controls"),
            systemImage: "hand.tap.fill",
            tint: .green
        ) {
            Toggle(L10n.tr("Brightness Swipe (Left Edge)"), isOn: $settingsStore.settings.enableBrightnessGesture)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Volume Swipe (Right Edge)"), isOn: $settingsStore.settings.enableVolumeGesture)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Seek Swipe (Horizontal Drag)"), isOn: $settingsStore.settings.enableSeekGesture)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Double-Tap to Seek"), isOn: $settingsStore.settings.enableDoubleTapSeek)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Pinch to Zoom Video"), isOn: $settingsStore.settings.enablePinchToZoom)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("2× Speed Boost on Long-Press"), isOn: $settingsStore.settings.enableTwoXSpeedBoostGesture)
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Display & Orientation Card

    private var orientationCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Display"),
            title: L10n.tr("Display & Orientation"),
            systemImage: "rotate.right.fill",
            tint: .teal
        ) {
            menuPickerRow(L10n.tr("Default Screen Orientation")) {
                Picker(L10n.tr("Default Screen Orientation"), selection: $settingsStore.settings.defaultOrientation) {
                    ForEach(LIDPlayerOrientationPreference.allCases) { pref in
                        Text(pref.rawValue).tag(pref)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
    }

    // MARK: - Files & Library Card

    private var filesLibraryCard: some View {
        MediaPlayerSettingsGlassCard(
            eyebrow: L10n.tr("Library"),
            title: L10n.tr("Files & Library"),
            systemImage: "square.grid.2x2.fill",
            tint: .indigo
        ) {
            Toggle(L10n.tr("Media Library Grid Layout"), isOn: $mediaLibraryGridView)
                .font(.subheadline.weight(.medium))
            Text(L10n.tr("Display media library items in a grid instead of a list."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Helpers

    private var settingsDivider: some View {
        Divider().opacity(0.5)
    }

    private func menuPickerRow<Content: View>(_ title: String, @ViewBuilder picker: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
            picker()
        }
    }
}

private struct MediaPlayerSettingsGlassCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                }
                Text(title)
                    .font(.headline)
                    .foregroundColor(.primary)
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: shape)
        .overlay(
            shape
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
