#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Static Terms of Use screen outlining acceptable use, user responsibility, and disclaimers.
public struct TermsOfUseView: View {
    public init() {}

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    LegalTextCard(
                        icon: "checkmark.seal.fill",
                        iconColor: .blue,
                        title: L10n.tr("1. Acceptance of Terms"),
                        bodyText: L10n.tr("By using LID Download Manager (SwiftDownloadEngine), you agree to these Terms of Use. If you do not agree, please discontinue use of the application.")
                    )

                    LegalTextCard(
                        icon: "hand.thumbsup.fill",
                        iconColor: .green,
                        title: L10n.tr("2. Permitted & Lawful Use"),
                        bodyText: L10n.tr("LID Download Manager is a general-purpose, client-side file transfer, browser, and media playback utility. You are solely responsible for ensuring that you have the legal right, license, or permission to access, download, store, or share any content processed through the app.")
                    )

                    LegalTextCard(
                        icon: "shield.lefthalf.filled",
                        iconColor: .indigo,
                        title: L10n.tr("3. Content Policy"),
                        bodyText: L10n.tr("The application operates locally on your device and does not host, index, curate, or distribute third-party media files. Using the software to infringe intellectual property rights or violate applicable law is strictly prohibited.")
                    )

                    LegalTextCard(
                        icon: "exclamationmark.triangle.fill",
                        iconColor: .orange,
                        title: L10n.tr("4. Disclaimer & Liability"),
                        bodyText: L10n.tr("This software is provided \"as is\" without warranties of any kind, express or implied. In no event shall the authors or contributors be liable for any direct, indirect, or consequential damages arising from your use of the application.")
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        LegalSectionHeader(icon: "link", title: L10n.tr("Related"), color: .secondary)
                            .padding(.bottom, 8)

                        NavigationLink {
                            TakedownContactView()
                        } label: {
                            LegalActionRow(
                                icon: "envelope.badge.shield.half.filled",
                                iconColor: .orange,
                                title: L10n.tr("Content Policy & Takedown Contact"),
                                trailingIcon: "chevron.right"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                    .modifier(LegalGlassCardModifier())
                }
                .padding(16)
            }
        }
        .navigationTitle(L10n.tr("Terms of Use"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Static Content Policy and Copyright / Abuse Takedown Contact screen.
public struct TakedownContactView: View {
    public static let contactEmail = "lidbrowser@gmail.com"
    @State private var copiedAddress: Bool = false

    public init() {}

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    LegalTextCard(
                        icon: "shield.lefthalf.filled",
                        iconColor: .indigo,
                        title: L10n.tr("Content Policy"),
                        bodyText: L10n.tr("LID Download Manager is a client-only utility. It does not operate servers, host user files, or maintain a public catalog of links. All network requests are initiated directly by the user.")
                    )

                    LegalTextCard(
                        icon: "exclamationmark.bubble.fill",
                        iconColor: .orange,
                        title: L10n.tr("Takedown & Abuse Notices"),
                        bodyText: L10n.tr("If you believe that a bundled resource, repository asset, or application metadata infringes your copyright or violates applicable law, please send a written notice including:\n• Identification of the copyrighted work or right claimed to be infringed\n• The specific URL, file, or identifier in question\n• Your name, organization, and return contact details\n• A good-faith statement of accuracy and authorization")
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        LegalSectionHeader(icon: "envelope.fill", title: L10n.tr("Contact Address"), color: .blue)
                            .padding(.bottom, 8)

                        if let mailURL = URL(string: "mailto:\(Self.contactEmail)?subject=Takedown%20%2F%20Legal%20Notice") {
                            Link(destination: mailURL) {
                                LegalActionRow(
                                    icon: "envelope.fill",
                                    iconColor: .blue,
                                    title: Self.contactEmail,
                                    trailingIcon: "arrow.up.right.square"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider()
                                .opacity(0.45)
                                .padding(.vertical, 2)
                        }

                        Button {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = Self.contactEmail
                            #elseif canImport(AppKit)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.contactEmail, forType: .string)
                            #endif
                            copiedAddress = true
                        } label: {
                            LegalActionRow(
                                icon: copiedAddress ? "checkmark.circle.fill" : "doc.on.doc",
                                iconColor: copiedAddress ? .green : .accentColor,
                                title: copiedAddress ? L10n.tr("Address Copied") : L10n.tr("Copy Contact Address"),
                                titleColor: copiedAddress ? .green : .accentColor,
                                trailingIcon: nil
                            )
                        }
                        .buttonStyle(.plain)

                        if let repoURL = URL(string: "https://github.com/r4m335/SwiftDownloadEngine/issues") {
                            Divider()
                                .opacity(0.45)
                                .padding(.vertical, 2)

                            InAppBrowserLink(destination: repoURL) {
                                LegalActionRow(
                                    icon: "link",
                                    iconColor: .indigo,
                                    title: L10n.tr("GitHub Project Issues"),
                                    trailingIcon: "arrow.up.right.square"
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .modifier(LegalGlassCardModifier())
                }
                .padding(16)
            }
        }
        .navigationTitle(L10n.tr("Takedown & Contact"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct LegalTextCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let bodyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LegalSectionHeader(icon: icon, title: title, color: iconColor)
            Text(bodyText)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .modifier(LegalGlassCardModifier())
    }
}

private struct LegalSectionHeader: View {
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

private struct LegalActionRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    var titleColor: Color = .primary
    let trailingIcon: String?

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
                .foregroundColor(titleColor)
            Spacer()
            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .foregroundColor(.secondary.opacity(0.7))
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

private struct LegalGlassCardModifier: ViewModifier {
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
