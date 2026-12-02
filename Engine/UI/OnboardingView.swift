#if canImport(SwiftUI)
import SwiftUI
#if canImport(Photos)
import Photos
#endif

/// First-run onboarding flow introducing the Downloads folder, transfer notifications,
/// and optional Photo Library add-only access.
public struct OnboardingView: View {
    public let downloadsDirectoryURL: URL
    public let onComplete: () -> Void

    @State private var currentPage: Int = 0
    @State private var notificationsGranted: Bool = false
    @State private var photoAccessGranted: Bool = false

    public init(downloadsDirectoryURL: URL, onComplete: @escaping () -> Void) {
        self.downloadsDirectoryURL = downloadsDirectoryURL
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(L10n.tr("Skip")) {
                    onComplete()
                }
                .font(.subheadline.weight(.medium))
                .foregroundColor(.secondary)
                .padding()
            }

            TabView(selection: $currentPage) {
                onboardingPage(
                    icon: "folder.fill.badge.plus",
                    gradient: [.blue, .cyan],
                    title: L10n.tr("Your Downloads Folder"),
                    description: L10n.tr("All completed downloads, torrents, and media are stored inside the app's Downloads folder—accessible anytime in the Files tab or Apple's Files app."),
                    detailBadge: "Downloads/\(downloadsDirectoryURL.lastPathComponent == "Downloads" ? "" : downloadsDirectoryURL.lastPathComponent)"
                ) {
                    EmptyView()
                }
                .tag(0)

                onboardingPage(
                    icon: "bell.badge.fill",
                    gradient: [.orange, .pink],
                    title: L10n.tr("Transfer Notifications"),
                    description: L10n.tr("Get alerted when downloads finish, fail, or complete in the background. You can toggle individual categories anytime in Settings."),
                    detailBadge: nil
                ) {
                    Button {
                        Task { @MainActor in
                            let granted = await DownloadNotificationManager.requestPermissionBeforeFirstDownload()
                            notificationsGranted = granted
                        }
                    } label: {
                        Label(
                            notificationsGranted ? L10n.tr("Notifications Enabled") : L10n.tr("Allow Notifications"),
                            systemImage: notificationsGranted ? "checkmark.circle.fill" : "bell.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(notificationsGranted ? Color.green.opacity(0.15) : Color.accentColor.opacity(0.14))
                        .foregroundColor(notificationsGranted ? .green : .accentColor)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .tag(1)

                onboardingPage(
                    icon: "photo.on.rectangle.angled",
                    gradient: [.green, .mint],
                    title: L10n.tr("Save Photos & Videos"),
                    description: L10n.tr("Grant add-only Photo Library access so you can save downloaded images and videos directly to your Camera Roll."),
                    detailBadge: nil
                ) {
                    #if canImport(Photos)
                    Button {
                        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                            DispatchQueue.main.async {
                                photoAccessGranted = (status == .authorized || status == .limited)
                            }
                        }
                    } label: {
                        Label(
                            photoAccessGranted ? L10n.tr("Photo Access Granted") : L10n.tr("Allow Photo Access"),
                            systemImage: photoAccessGranted ? "checkmark.circle.fill" : "photo.badge.plus"
                        )
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(photoAccessGranted ? Color.green.opacity(0.15) : Color.green.opacity(0.14))
                        .foregroundColor(.green)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    #endif
                }
                .tag(2)
            }
            #if os(iOS)
            .tabViewStyle(.page(indexDisplayMode: .always))
            #endif

            Button {
                if currentPage < 2 {
                    withAnimation {
                        currentPage += 1
                    }
                } else {
                    onComplete()
                }
            } label: {
                Text(currentPage < 2 ? L10n.tr("Continue") : L10n.tr("Get Started"))
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.accentColor)
                    .cornerRadius(14)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        #if os(iOS)
        .interactiveDismissDisabled()
        #endif
    }

    @ViewBuilder
    private func onboardingPage<ActionContent: View>(
        icon: String,
        gradient: [Color],
        title: String,
        description: String,
        detailBadge: String?,
        @ViewBuilder action: () -> ActionContent
    ) -> some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 96, height: 96)
                Image(systemName: icon)
                    .scaledFont(size: 42, weight: .semibold)
                    .foregroundColor(.white)
            }

            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            Text(description)
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if let detailBadge {
                Text(detailBadge)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.12))
                    .cornerRadius(8)
            }

            action()

            Spacer()
        }
        .padding(.bottom, 24)
    }
}
#endif
