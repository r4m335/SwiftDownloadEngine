#if canImport(SwiftUI)
import SwiftUI

/// About screen displaying application identity, native architecture details, and open-source licensing.
public struct AboutView: View {
    public init() {}

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    headerCard
                    architectureCard
                    privacyAndLegalCard
                    developerCard
                    projectInfoCard
                }
                .padding(16)
            }
        }
        .navigationTitle(L10n.tr("About"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var headerCard: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Color.blue, Color.indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 74, height: 74)
                    .shadow(color: Color.blue.opacity(0.28), radius: 10, x: 0, y: 4)
                Image(systemName: "arrow.down.circle.fill")
                    .scaledFont(size: 40)
                    .foregroundColor(.white)
            }

            VStack(spacing: 4) {
                Text(L10n.tr("LID Download Manager"))
                    .font(.title2.bold())
                Text(L10n.tr("Version 1.0.0 (Build 2026)"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .modifier(AboutGlassCardModifier())
    }

    private var architectureCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AboutSectionHeader(icon: "cpu.fill", title: L10n.tr("Core Architecture"), color: .blue)
                .padding(.bottom, 10)

            LabeledRow(label: "Download Engine", value: "SwiftDownloadEngine (Native)")
            AboutCardDivider()
            LabeledRow(label: "Playback Core", value: "MPVKit (libmpv) & AVFoundation")
            AboutCardDivider()
            LabeledRow(label: "Media Decoding", value: LIDPlaybackEngine.isMPVAvailable ? "mpv (libmpv) & AVFoundation" : "AVFoundation (mpv not linked)")
            AboutCardDivider()
            LabeledRow(label: "Settings Schema", value: "AppSettings v7 • LIDPlayer v1")
            AboutCardDivider()
            LabeledRow(label: "Platform", value: "iOS 15.0+ / macOS 12.0+")
        }
        .padding(16)
        .modifier(AboutGlassCardModifier())
    }

    private var privacyAndLegalCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AboutSectionHeader(icon: "hand.raised.shield.fill", title: L10n.tr("Privacy & Legal"), color: .green)
                .padding(.bottom, 8)

            NavigationLink {
                AppPrivacyView()
            } label: {
                AboutLinkRow(
                    icon: "hand.raised.shield.fill",
                    iconColor: .green,
                    title: L10n.tr("App Privacy & Policy"),
                    subtitle: L10n.tr("Nutrition label, zero tracking & Privacy Manifest"),
                    trailingIcon: "chevron.right"
                )
            }
            .buttonStyle(.plain)

            AboutCardDivider()

            InAppBrowserLink(destination: AppPrivacyInfo.privacyPolicyURL) {
                AboutLinkRow(
                    icon: "safari.fill",
                    iconColor: .blue,
                    title: L10n.tr("Privacy Policy (Web)"),
                    subtitle: L10n.tr("Official policy hosted on GitHub"),
                    trailingIcon: "arrow.up.right.square"
                )
            }
            .buttonStyle(.plain)

            AboutCardDivider()

            NavigationLink {
                OpenSourceLicensesView()
            } label: {
                AboutLinkRow(
                    icon: "doc.text.magnifyingglass",
                    iconColor: .blue,
                    title: L10n.tr("Open Source Licenses"),
                    subtitle: L10n.tr("Third-party notices, attributions, and LGPL terms"),
                    trailingIcon: "chevron.right"
                )
            }
            .buttonStyle(.plain)

            AboutCardDivider()

            NavigationLink {
                TermsOfUseView()
            } label: {
                AboutLinkRow(
                    icon: "doc.plaintext.fill",
                    iconColor: .indigo,
                    title: L10n.tr("Terms of Use"),
                    subtitle: L10n.tr("Acceptable use, content policy & liability"),
                    trailingIcon: "chevron.right"
                )
            }
            .buttonStyle(.plain)

            AboutCardDivider()

            NavigationLink {
                TakedownContactView()
            } label: {
                AboutLinkRow(
                    icon: "envelope.badge.shield.half.filled",
                    iconColor: .orange,
                    title: L10n.tr("Takedown & Contact"),
                    subtitle: L10n.tr("Content policy & legal contact address"),
                    trailingIcon: "chevron.right"
                )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(AboutGlassCardModifier())
    }

    private var developerCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AboutSectionHeader(icon: "person.crop.circle.fill", title: L10n.tr("Developer & Contact"), color: .indigo)
                .padding(.bottom, 10)

            LabeledRow(label: L10n.tr("App"), value: "LID Download Manager")
            AboutCardDivider()
            LabeledRow(label: L10n.tr("Developer"), value: "Muhammed Ramees")
            AboutCardDivider()
            LabeledRow(label: L10n.tr("Developer Type"), value: L10n.tr("Independent Developer"))

            if let mailURL = URL(string: "mailto:lidbrowser@gmail.com") {
                AboutCardDivider()
                Link(destination: mailURL) {
                    HStack {
                        Text(L10n.tr("Contact"))
                            .foregroundColor(.primary)
                        Spacer()
                        Text("lidbrowser@gmail.com")
                            .foregroundColor(.accentColor)
                            .font(.subheadline)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(16)
        .modifier(AboutGlassCardModifier())
    }

    private var projectInfoCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AboutSectionHeader(icon: "info.circle.fill", title: L10n.tr("Project Information"), color: .secondary)
                .padding(.bottom, 10)

            LabeledRow(label: L10n.tr("License"), value: L10n.tr("MIT License"))
            AboutCardDivider()
            LabeledRow(label: L10n.tr("Copyright"), value: L10n.tr("© 2026 Muhammed Ramees"))
        }
        .padding(16)
        .modifier(AboutGlassCardModifier())
    }
}

private struct AboutSectionHeader: View {
    let icon: String
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(color)
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .tracking(0.5)
        }
    }
}

private struct AboutCardDivider: View {
    var body: some View {
        Divider()
            .opacity(0.45)
            .padding(.vertical, 2)
    }
}

private struct AboutLinkRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String
    let trailingIcon: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .foregroundColor(iconColor)
                    .scaledFont(size: 16)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: trailingIcon)
                .foregroundColor(.secondary.opacity(0.7))
                .font(.caption.weight(.semibold))
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .foregroundColor(.primary)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.subheadline)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 6)
    }
}

private struct AboutGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
