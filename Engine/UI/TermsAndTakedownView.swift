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
        List {
            Section(header: Text(L10n.tr("1. Acceptance of Terms"))) {
                Text(L10n.tr("By using LID Download Manager (SwiftDownloadEngine), you agree to these Terms of Use. If you do not agree, please discontinue use of the application."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("2. Permitted & Lawful Use"))) {
                Text(L10n.tr("LID Download Manager is a general-purpose, client-side file transfer, browser, and media playback utility. You are solely responsible for ensuring that you have the legal right, license, or permission to access, download, store, or share any content processed through the app."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("3. Content Policy"))) {
                Text(L10n.tr("The application operates locally on your device and does not host, index, curate, or distribute third-party media or torrent files. Using the software to infringe intellectual property rights or violate applicable law is strictly prohibited."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("4. Disclaimer & Liability"))) {
                Text(L10n.tr("This software is provided \"as is\" without warranties of any kind, express or implied. In no event shall the authors or contributors be liable for any direct, indirect, or consequential damages arising from your use of the application."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("Related"))) {
                NavigationLink {
                    TakedownContactView()
                } label: {
                    Label(L10n.tr("Content Policy & Takedown Contact"), systemImage: "envelope.badge.shield.half.filled")
                }
            }
        }
        #if os(iOS)
        .listStyle(InsetGroupedListStyle())
        #else
        .listStyle(PlainListStyle())
        #endif
        .navigationTitle(L10n.tr("Terms of Use"))
    }
}

/// Static Content Policy and Copyright / Abuse Takedown Contact screen.
public struct TakedownContactView: View {
    public static let contactEmail = "legal@swiftdownloadengine.org"
    @State private var copiedAddress: Bool = false

    public init() {}

    public var body: some View {
        List {
            Section(header: Text(L10n.tr("Content Policy"))) {
                Text(L10n.tr("LID Download Manager is a client-only utility. It does not operate servers, host user files, or maintain a public catalog of links or torrents. All network requests are initiated directly by the user."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("Takedown & Abuse Notices"))) {
                Text(L10n.tr("If you believe that a bundled resource, repository asset, or application metadata infringes your copyright or violates applicable law, please send a written notice including:\n• Identification of the copyrighted work or right claimed to be infringed\n• The specific URL, file, or identifier in question\n• Your name, organization, and return contact details\n• A good-faith statement of accuracy and authorization"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section(header: Text(L10n.tr("Contact Address"))) {
                if let mailURL = URL(string: "mailto:\(Self.contactEmail)?subject=Takedown%20%2F%20Legal%20Notice") {
                    Link(destination: mailURL) {
                        HStack {
                            Label(Self.contactEmail, systemImage: "envelope.fill")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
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
                    Label(
                        copiedAddress ? L10n.tr("Address Copied") : L10n.tr("Copy Contact Address"),
                        systemImage: copiedAddress ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .foregroundColor(copiedAddress ? .green : .accentColor)
                }

                if let repoURL = URL(string: "https://github.com/r4m335/SwiftDownloadEngine/issues") {
                    Link(destination: repoURL) {
                        HStack {
                            Label(L10n.tr("GitHub Project Issues"), systemImage: "link")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(InsetGroupedListStyle())
        #else
        .listStyle(PlainListStyle())
        #endif
        .navigationTitle(L10n.tr("Takedown & Contact"))
    }
}
#endif
