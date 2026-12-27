#if canImport(SwiftUI)
import SwiftUI

/// Screen presenting the App Privacy Nutrition Label, privacy policy URL, and Apple Privacy Manifest details.
public struct AppPrivacyView: View {
    public init() {}

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    headerCard
                    policyLinksCard
                    nutritionLabelCard
                    privacyManifestCard
                }
                .padding(16)
            }
        }
        .navigationTitle(L10n.tr("App Privacy"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var headerCard: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.16))
                    .frame(width: 66, height: 66)
                Image(systemName: "lock.shield.fill")
                    .scaledFont(size: 32)
                    .foregroundColor(.green)
            }

            VStack(spacing: 4) {
                Text(L10n.tr("Privacy by Design"))
                    .font(.headline)
                Text(AppPrivacyInfo.dataCollectionSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .modifier(AppPrivacyGlassCardModifier())
    }

    private var policyLinksCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppPrivacySectionHeader(icon: "doc.text.fill", title: L10n.tr("Privacy Policy"), color: .blue)
                .padding(.bottom, 8)

            InAppBrowserLink(destination: AppPrivacyInfo.privacyPolicyURL) {
                AppPrivacyLinkRow(
                    icon: "safari.fill",
                    iconColor: .blue,
                    title: L10n.tr("Read Official Privacy Policy")
                )
            }
            .buttonStyle(.plain)

            Divider()
                .opacity(0.45)
                .padding(.vertical, 2)

            InAppBrowserLink(destination: AppPrivacyInfo.repositoryURL) {
                AppPrivacyLinkRow(
                    icon: "chevron.left.forwardslash.chevron.right",
                    iconColor: .indigo,
                    title: L10n.tr("Open Source Codebase (GitHub)")
                )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(AppPrivacyGlassCardModifier())
    }

    private var nutritionLabelCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppPrivacySectionHeader(icon: "checklist", title: L10n.tr("App Privacy Nutrition Label"), color: .green)
                .padding(.bottom, 10)

            ForEach(Array(AppPrivacyInfo.appStoreAnswers.enumerated()), id: \.element.id) { index, answer in
                if index > 0 {
                    Divider()
                        .opacity(0.45)
                        .padding(.vertical, 6)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.caption)
                        Text(answer.category)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(answer.isCollected ? "Collected" : "Not Collected")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                            .foregroundColor(.green)
                    }

                    Text(answer.explanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .modifier(AppPrivacyGlassCardModifier())
    }

    private var privacyManifestCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppPrivacySectionHeader(
                icon: "cpu.fill",
                title: L10n.tr("Apple Privacy Manifest APIs (PrivacyInfo.xcprivacy)"),
                color: .blue
            )
            .padding(.bottom, 10)

            ForEach(Array(AppPrivacyInfo.accessedAPIs.enumerated()), id: \.element.id) { index, api in
                if index > 0 {
                    Divider()
                        .opacity(0.45)
                        .padding(.vertical, 6)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(api.category.replacingOccurrences(of: "NSPrivacyAccessedAPICategory", with: ""))
                            .font(.subheadline.bold())
                            .foregroundColor(.primary)
                        Spacer()
                        Text(api.reasons.joined(separator: ", "))
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.blue.opacity(0.13)))
                            .foregroundColor(.blue)
                    }

                    Text(api.purpose)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .modifier(AppPrivacyGlassCardModifier())
    }
}

private struct AppPrivacySectionHeader: View {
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

private struct AppPrivacyLinkRow: View {
    let icon: String
    let iconColor: Color
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .foregroundColor(iconColor)
                    .scaledFont(size: 15)
            }
            Text(title)
                .font(.body)
                .foregroundColor(.primary)
            Spacer()
            Image(systemName: "arrow.up.right.square")
                .foregroundColor(.secondary.opacity(0.7))
                .font(.caption.weight(.semibold))
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

private struct AppPrivacyGlassCardModifier: ViewModifier {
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
