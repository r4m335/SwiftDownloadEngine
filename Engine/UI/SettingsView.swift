#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Root Settings Screen: Category-based navigation hub organizing preferences into
/// Downloader, Browser, and Media Player sub-pages.
public struct SettingsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    @AppStorage("downloadsCompactMode") private var downloadsCompactMode: Bool = false
    @AppStorage("mediaLibraryGridView") private var mediaLibraryGridView: Bool = false
    @State private var notificationStatus: NotificationPermissionStatus = .notDetermined

    public init(viewModel: DownloadManagerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationView {
            List {
                Section(header: Text(L10n.tr("Preferences Categories"))) {
                    // Category 1: Downloader
                    NavigationLink {
                        DownloaderSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            title: L10n.tr("Downloader"),
                            subtitle: L10n.tr("Concurrency, network, bandwidth limits, storage, BitTorrent & scheduler"),
                            icon: "arrow.down.circle.fill",
                            gradient: [.blue, .cyan]
                        )
                    }
                    .accessibilityLabel(L10n.tr("Downloader Settings"))

                    // Category 2: Browser
                    NavigationLink {
                        BrowserSettingsView(viewModel: viewModel)
                    } label: {
                        SettingsCategoryRow(
                            title: L10n.tr("Browser"),
                            subtitle: L10n.tr("Search engine, homepage, privacy shields, ad blocking & reader mode"),
                            icon: "globe",
                            gradient: [.indigo, .purple]
                        )
                    }
                    .accessibilityLabel(L10n.tr("Browser Settings"))

                    // Category 3: Media Player
                    NavigationLink {
                        MediaPlayerSettingsView()
                    } label: {
                        SettingsCategoryRow(
                            title: L10n.tr("Media Player"),
                            subtitle: L10n.tr("Playback speed, aspect ratio, subtitles, audio, gestures & orientation"),
                            icon: "play.tv.fill",
                            gradient: [.orange, .pink]
                        )
                    }
                    .accessibilityLabel(L10n.tr("Media Player Settings"))
                }

                Section(header: Text(L10n.tr("Interface & Notifications"))) {
                    Toggle(isOn: $downloadsCompactMode) {
                        Label(L10n.tr("Compact Download Cards"), systemImage: "rectangle.grid.1x2")
                    }

                    Toggle(isOn: $mediaLibraryGridView) {
                        Label(L10n.tr("Media Library Grid Layout"), systemImage: "square.grid.2x2")
                    }

                    HStack {
                        Label(L10n.tr("Transfer Notifications"), systemImage: "bell.badge")
                        Spacer()
                        Text(notificationStatusLabel)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(notificationStatusColor.opacity(0.15))
                            .foregroundColor(notificationStatusColor)
                            .clipShape(Capsule())
                    }

                    if notificationStatus == .notDetermined {
                        Button {
                            Task { @MainActor in
                                _ = await DownloadNotificationManager.requestPermissionBeforeFirstDownload()
                                notificationStatus = await DownloadNotificationManager.checkPermissionStatus()
                            }
                        } label: {
                            Label("Enable Notifications", systemImage: "bell.fill")
                        }
                    } else {
                        #if canImport(UIKit)
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Open System Notification Settings", systemImage: "gear")
                        }
                        #endif
                    }

                    Toggle(L10n.tr("Completed Downloads"), isOn: notificationPolicyBinding(\.notifyOnCompleted))
                    Toggle(L10n.tr("Failed Downloads"), isOn: notificationPolicyBinding(\.notifyOnFailed))
                    Toggle(L10n.tr("BitTorrent Transfers"), isOn: notificationPolicyBinding(\.notifyOnTorrentTransfers))
                    Toggle(L10n.tr("Lifecycle Transitions"), isOn: notificationPolicyBinding(\.postUserBannerForLifecycleTransitions))
                }

                Section(header: Text(L10n.tr("About & System"))) {
                    NavigationLink {
                        AboutView()
                    } label: {
                        SettingsCategoryRow(
                            title: "About",
                            subtitle: "Application version, engine details & open source licenses",
                            icon: "info.circle.fill",
                            gradient: [.gray, .secondary]
                        )
                    }

                    NavigationLink {
                        AppPrivacyView()
                    } label: {
                        SettingsCategoryRow(
                            title: "App Privacy & Policy",
                            subtitle: "Nutrition label, zero tracking & Privacy Manifest",
                            icon: "hand.raised.shield.fill",
                            gradient: [.green, .mint]
                        )
                    }

                    NavigationLink {
                        OpenSourceLicensesView()
                    } label: {
                        SettingsCategoryRow(
                            title: "Open Source Licenses",
                            subtitle: "Third-party attributions, BSD, Boost, and LGPL notices",
                            icon: "doc.text.fill",
                            gradient: [.teal, .blue]
                        )
                    }

                    HStack {
                        Text(L10n.tr("Application"))
                        Spacer()
                        Text(L10n.tr("LID Download Manager"))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L10n.tr("Download Engine"))
                        Spacer()
                        Text(L10n.tr("SwiftDownloadEngine (Native)"))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L10n.tr("Settings Schema"))
                        Spacer()
                        Text(L10n.tr("AppSettings v8 • LIDPlayer v1"))
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                    }
                }
            }
            .task {
                notificationStatus = await DownloadNotificationManager.checkPermissionStatus()
            }
            #if os(iOS)
            .listStyle(InsetGroupedListStyle())
            #else
            .listStyle(PlainListStyle())
            #endif
            .navigationTitle("Settings")
        }
        .modernStackNavigation()
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Denied"
        case .notDetermined: return "Not Requested"
        }
    }

    private var notificationStatusColor: Color {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .red
        case .notDetermined: return .orange
        }
    }

    private func notificationPolicyBinding(_ keyPath: WritableKeyPath<DownloadNotificationPolicy, Bool>) -> Binding<Bool> {
        Binding(
            get: { viewModel.appSettings.notificationPolicy[keyPath: keyPath] },
            set: { newValue in
                var policy = viewModel.appSettings.notificationPolicy
                policy[keyPath: keyPath] = newValue
                viewModel.updateNotificationPolicy(policy)
            }
        )
    }
}

private struct SettingsCategoryRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let gradient: [Color]

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .scaledFont(size: 18, weight: .semibold)
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            .padding(.vertical, 4)
        }
    }
}
#endif
