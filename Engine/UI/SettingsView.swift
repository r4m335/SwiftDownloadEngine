#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Root Settings Screen: Category-based navigation hub organizing preferences into
/// Downloader, Browser, and Media Player sub-pages.
public struct SettingsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    @Binding public var isTabBarCollapsed: Bool
    public var bottomMenuClearance: CGFloat = 0
    @AppStorage("downloadsCompactMode") private var downloadsCompactMode: Bool = false
    @AppStorage("mediaLibraryGridView") private var mediaLibraryGridView: Bool = false
    @State private var notificationStatus: NotificationPermissionStatus = .notDetermined
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isKeyboardVisible: Bool = false

    public init(
        viewModel: DownloadManagerViewModel,
        isTabBarCollapsed: Binding<Bool> = .constant(false),
        bottomMenuClearance: CGFloat = 0
    ) {
        self.viewModel = viewModel
        self._isTabBarCollapsed = isTabBarCollapsed
        self.bottomMenuClearance = bottomMenuClearance
    }

    public var body: some View {
        NavigationView {
            List {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let groups = SettingsSearchIndex.groupedResults(for: searchText)
                    if groups.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundColor(.secondary)
                            Text(L10n.tr("No Matching Settings"))
                                .font(.headline)
                            Text(L10n.tr("Try searching for proxy, encryption, ad blocker, notifications, or folders."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(groups) { group in
                            Section(header: Text(L10n.tr(group.sectionTitle))) {
                                ForEach(group.items) { item in
                                    searchResultRow(for: item)
                                }
                            }
                        }
                    }
                } else {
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
                            Label(L10n.tr("Enable Notifications"), systemImage: "bell.fill")
                        }
                    } else {
                        #if canImport(UIKit)
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label(L10n.tr("Open System Notification Settings"), systemImage: "gear")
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

                    NavigationLink {
                        TermsOfUseView()
                    } label: {
                        SettingsCategoryRow(
                            title: "Terms of Use",
                            subtitle: "Acceptable use, content policy & disclaimers",
                            icon: "doc.plaintext.fill",
                            gradient: [.indigo, .blue]
                        )
                    }

                    NavigationLink {
                        TakedownContactView()
                    } label: {
                        SettingsCategoryRow(
                            title: "Takedown & Contact",
                            subtitle: "Content policy & legal contact address",
                            icon: "envelope.badge.shield.half.filled",
                            gradient: [.orange, .red]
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

                Section {
                    Color.clear
                        .frame(height: bottomMenuClearance > 0 ? 130 : 64)
                        .listRowBackground(Color.clear)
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
            .navigationTitle(L10n.tr("Settings"))
        }
        .modernStackNavigation()
        .overlay(alignment: .bottom) {
            if (!isTabBarCollapsed && !isKeyboardVisible) || isSearchFocused || !searchText.isEmpty {
                floatingSettingsSearchBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, isSearchFocused ? 8 : (bottomMenuClearance > 0 ? bottomMenuClearance : 12))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isTabBarCollapsed)
        .animation(.easeOut(duration: 0.18), value: isKeyboardVisible)
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        #endif
    }

    private var floatingSettingsSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(size: 14, weight: .medium)
                    .foregroundColor(.secondary)

                TextField(L10n.tr("Search settings..."), text: $searchText)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .autocorrectionDisabled(true)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .scaledFont(size: 14)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
        }
        .padding(.horizontal, 16)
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

    @ViewBuilder
    private func searchResultRow(for item: SettingsSearchItem) -> some View {
        switch item.destination {
        case .downloader:
            NavigationLink {
                DownloaderSettingsView(viewModel: viewModel)
            } label: {
                searchRowLabel(item)
            }
        case .torrent:
            NavigationLink {
                TorrentSettingsView(viewModel: viewModel)
            } label: {
                searchRowLabel(item)
            }
        case .browser:
            NavigationLink {
                BrowserSettingsView(viewModel: viewModel)
            } label: {
                searchRowLabel(item)
            }
        case .mediaPlayer:
            NavigationLink {
                MediaPlayerSettingsView()
            } label: {
                searchRowLabel(item)
            }
        case .about:
            NavigationLink {
                AboutView()
            } label: {
                searchRowLabel(item)
            }
        case .privacy:
            NavigationLink {
                AppPrivacyView()
            } label: {
                searchRowLabel(item)
            }
        case .licenses:
            NavigationLink {
                OpenSourceLicensesView()
            } label: {
                searchRowLabel(item)
            }
        case .terms:
            NavigationLink {
                TermsOfUseView()
            } label: {
                searchRowLabel(item)
            }
        case .takedown:
            NavigationLink {
                TakedownContactView()
            } label: {
                searchRowLabel(item)
            }
        case .interfaceAndNotifications:
            if item.id == "ui.compact" {
                Toggle(isOn: $downloadsCompactMode) {
                    Label(L10n.tr(item.title), systemImage: item.icon)
                }
            } else if item.id == "ui.grid" {
                Toggle(isOn: $mediaLibraryGridView) {
                    Label(L10n.tr(item.title), systemImage: item.icon)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L10n.tr("Completed Downloads"), isOn: notificationPolicyBinding(\.notifyOnCompleted))
                    Toggle(L10n.tr("Failed Downloads"), isOn: notificationPolicyBinding(\.notifyOnFailed))
                    Toggle(L10n.tr("BitTorrent Transfers"), isOn: notificationPolicyBinding(\.notifyOnTorrentTransfers))
                }
            }
        }
    }

    private func searchRowLabel(_ item: SettingsSearchItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon)
                .foregroundColor(.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr(item.title))
                    .font(.subheadline.weight(.medium))
                Text(L10n.tr(item.subtitle))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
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
