#if canImport(SwiftUI)
import SwiftUI

/// About screen displaying application identity, native architecture details, and open-source licensing.
public struct AboutView: View {
    public init() {}

    public var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(LinearGradient(colors: [Color.blue, Color.indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 72, height: 72)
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
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }

            Section(header: Text(L10n.tr("Core Architecture"))) {
                LabeledRow(label: "Download Engine", value: "SwiftDownloadEngine (Native)")
                LabeledRow(label: "Playback Core", value: "MPVKit (libmpv) & AVFoundation")
                LabeledRow(label: "Media Decoding", value: LIDPlaybackEngine.isMPVAvailable ? "mpv (libmpv) & AVFoundation" : "AVFoundation (mpv not linked)")
                LabeledRow(label: "Settings Schema", value: "AppSettings v7 • LIDPlayer v1")
                LabeledRow(label: "Platform", value: "iOS 15.0+ / macOS 12.0+")
            }

            Section(header: Text(L10n.tr("Privacy & Legal"))) {
                NavigationLink {
                    AppPrivacyView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.shield.fill")
                            .foregroundColor(.green)
                            .scaledFont(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("App Privacy & Policy"))
                                .font(.body)
                            Text(L10n.tr("Nutrition label, zero tracking & Privacy Manifest"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                InAppBrowserLink(destination: AppPrivacyInfo.privacyPolicyURL) {
                    HStack(spacing: 12) {
                        Image(systemName: "safari.fill")
                            .foregroundColor(.blue)
                            .scaledFont(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Privacy Policy (Web)"))
                                .font(.body)
                            Text(L10n.tr("Official policy hosted on GitHub"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                    .padding(.vertical, 4)
                }

                NavigationLink {
                    OpenSourceLicensesView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .foregroundColor(.blue)
                            .scaledFont(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Open Source Licenses"))
                                .font(.body)
                            Text(L10n.tr("Third-party notices, attributions, and LGPL terms"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                NavigationLink {
                    TermsOfUseView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.plaintext.fill")
                            .foregroundColor(.indigo)
                            .scaledFont(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Terms of Use"))
                                .font(.body)
                            Text(L10n.tr("Acceptable use, content policy & liability"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                NavigationLink {
                    TakedownContactView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "envelope.badge.shield.half.filled")
                            .foregroundColor(.orange)
                            .scaledFont(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Takedown & Contact"))
                                .font(.body)
                            Text(L10n.tr("Content policy & legal contact address"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(header: Text(L10n.tr("Developer & Contact"))) {
                HStack {
                    Text(L10n.tr("App"))
                    Spacer()
                    Text("LID Download Manager")
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L10n.tr("Developer"))
                    Spacer()
                    Text("Muhammed Ramees")
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L10n.tr("Developer Type"))
                    Spacer()
                    Text(L10n.tr("Independent Developer"))
                        .foregroundColor(.secondary)
                }

                if let mailURL = URL(string: "mailto:lidbrowser@gmail.com") {
                    Link(destination: mailURL) {
                        HStack {
                            Text(L10n.tr("Contact"))
                                .foregroundColor(.primary)
                            Spacer()
                            Text("lidbrowser@gmail.com")
                                .foregroundColor(.accentColor)
                        }
                    }
                }
            }

            Section(header: Text(L10n.tr("Project Information"))) {
                HStack {
                    Text(L10n.tr("License"))
                    Spacer()
                    Text(L10n.tr("MIT License"))
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L10n.tr("Copyright"))
                    Spacer()
                    Text(L10n.tr("© 2026 Muhammed Ramees"))
                        .foregroundColor(.secondary)
                }
            }
        }
        #if os(iOS)
        .listStyle(InsetGroupedListStyle())
        #else
        .listStyle(PlainListStyle())
        #endif
        .navigationTitle(L10n.tr("About"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.subheadline)
        }
    }
}
#endif
