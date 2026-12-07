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
        Form {
            if !LIDPlaybackEngine.isMPVAvailable {
                Section {
                    Label(
                        L10n.tr("mpv (libmpv) is not linked in this build. Only native AVFoundation playback is available."),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundColor(.orange)
                    .font(.subheadline)
                }
            }

            // Section 1: Playback Behavior
            Section(
                header: Text(L10n.tr("Playback Behavior")),
                footer: Text(L10n.tr("Controls default playback rate, aspect ratio framing, seek increments, and HUD timer."))
            ) {
                Picker(L10n.tr("Default Playback Speed"), selection: $settingsStore.settings.defaultPlaybackSpeed) {
                    ForEach(availableSpeeds, id: \.self) { speed in
                        Text(String(format: "%.2f×", speed)).tag(speed)
                    }
                }

                Toggle(L10n.tr("Remember Last Playback Speed"), isOn: $settingsStore.settings.rememberPlaybackSpeed)

                Picker(L10n.tr("Default Aspect Ratio"), selection: $settingsStore.settings.defaultAspectRatio) {
                    ForEach(LIDAspectRatio.allCases, id: \.self) { ratio in
                        Text(ratio.displayName).tag(ratio)
                    }
                }

                Toggle(L10n.tr("Resume Playback Position"), isOn: $settingsStore.settings.resumePlaybackPosition)

                Picker(L10n.tr("Seek Interval"), selection: $settingsStore.settings.seekIntervalSeconds) {
                    ForEach(availableSeekIntervals, id: \.self) { interval in
                        Text(L10n.tr("%@ seconds", String(describing: interval))).tag(interval)
                    }
                }

                Picker(L10n.tr("Auto-Hide Controls"), selection: $settingsStore.settings.autoHideControlsSeconds) {
                    ForEach(availableAutoHideIntervals, id: \.seconds) { item in
                        Text(item.label).tag(item.seconds)
                    }
                }
            }

            // Section 2: Subtitles & Captions
            Section(
                header: Text(L10n.tr("Subtitles & Captions")),
                footer: Text(L10n.tr("Customize typography, colors, opacity, and auto-discovery for local and embedded subtitles."))
            ) {
                Toggle(L10n.tr("Auto-Load Sibling Subtitles"), isOn: $settingsStore.settings.autoLoadSubtitles)

                Toggle(L10n.tr("Remember Subtitle Selection"), isOn: $settingsStore.settings.rememberSubtitleTrack)

                Picker(L10n.tr("Preferred Subtitle Language"), selection: $settingsStore.settings.defaultSubtitleLanguage) {
                    ForEach(commonLanguages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }

                Stepper("Subtitle Font Size: \(Int(settingsStore.settings.subtitleFontSize)) pt", value: $settingsStore.settings.subtitleFontSize, in: 12...32, step: 1)

                Picker(L10n.tr("Subtitle Text Color"), selection: $settingsStore.settings.subtitleTextColor) {
                    ForEach(LIDPlayerSubtitleColor.allCases) { color in
                        Text(color.rawValue).tag(color)
                    }
                }

                HStack {
                    Text(L10n.tr("Background Opacity"))
                    Spacer()
                    Text("\(Int(settingsStore.settings.subtitleBackgroundOpacity * 100))%")
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }
                Slider(value: $settingsStore.settings.subtitleBackgroundOpacity, in: 0.0...1.0, step: 0.05)

                Picker(L10n.tr("Subtitle Delay Step"), selection: $settingsStore.settings.subtitleDelayStepMs) {
                    ForEach(availableDelaySteps, id: \.self) { step in
                        Text(L10n.tr("%@ ms", String(describing: step))).tag(step)
                    }
                }

                // Live Subtitle Preview
                VStack(alignment: .center, spacing: 6) {
                    Text(L10n.tr("Live Subtitle Preview"))
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ZStack {
                        Color.gray.opacity(0.2)
                            .frame(height: 70)
                            .cornerRadius(8)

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
                .padding(.vertical, 4)
            }

            // Section 3: Audio Tracks
            Section(
                header: Text(L10n.tr("Audio Tracks")),
                footer: Text(L10n.tr("Configure language selection preferences and background audio playback across iOS."))
            ) {
                Picker(L10n.tr("Preferred Audio Language"), selection: $settingsStore.settings.defaultAudioLanguage) {
                    ForEach(commonLanguages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }

                Toggle(L10n.tr("Remember Audio Track Selection"), isOn: $settingsStore.settings.rememberAudioTrack)

                Toggle(L10n.tr("Background Audio Playback"), isOn: $settingsStore.settings.enableBackgroundAudio)
            }

            // Section 4: Gesture Controls
            Section(
                header: Text(L10n.tr("Gestures & Controls")),
                footer: Text(L10n.tr("Toggle VLC-style swipe, double-tap, and pinch gestures active on the media viewport."))
            ) {
                Toggle(L10n.tr("Brightness Swipe (Left Edge)"), isOn: $settingsStore.settings.enableBrightnessGesture)

                Toggle(L10n.tr("Volume Swipe (Right Edge)"), isOn: $settingsStore.settings.enableVolumeGesture)

                Toggle(L10n.tr("Seek Swipe (Horizontal Drag)"), isOn: $settingsStore.settings.enableSeekGesture)

                Toggle(L10n.tr("Double-Tap to Seek"), isOn: $settingsStore.settings.enableDoubleTapSeek)

                Toggle(L10n.tr("Pinch to Zoom Video"), isOn: $settingsStore.settings.enablePinchToZoom)

                Toggle(L10n.tr("2× Speed Boost on Long-Press"), isOn: $settingsStore.settings.enableTwoXSpeedBoostGesture)
            }

            // Section 5: Orientation & Display
            Section(
                header: Text(L10n.tr("Display & Orientation")),
                footer: Text(L10n.tr("Choose the default interface orientation when launching full-screen playback."))
            ) {
                Picker(L10n.tr("Default Screen Orientation"), selection: $settingsStore.settings.defaultOrientation) {
                    ForEach(LIDPlayerOrientationPreference.allCases) { pref in
                        Text(pref.rawValue).tag(pref)
                    }
                }
            }

            // Section 6: Files & Library
            Section(
                header: Text(L10n.tr("Files & Library")),
                footer: Text(L10n.tr("Display media library items in a grid instead of a list."))
            ) {
                Toggle(isOn: $mediaLibraryGridView) {
                    Label(L10n.tr("Media Library Grid Layout"), systemImage: "square.grid.2x2")
                }
            }

            // Section 7: Reset Action
            Section {
                Button(role: .destructive) {
                    settingsStore.resetToDefaults()
                } label: {
                    HStack {
                        Spacer()
                        Text(L10n.tr("Reset Player Settings to Defaults"))
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle(L10n.tr("Media Player & Files"))
    }
}
#endif
