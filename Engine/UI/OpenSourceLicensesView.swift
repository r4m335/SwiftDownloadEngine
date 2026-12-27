#if canImport(SwiftUI)
import SwiftUI

/// Displays third-party open-source libraries, versions, copyright statements, and licensing details.
public struct OpenSourceLicensesView: View {
    @State private var searchText: String = ""
    @State private var showOnlyLinked: Bool = false

    public init() {}

    private var filteredLicenses: [OpenSourceLicense] {
        let base = showOnlyLinked ? OpenSourceLicensesRegistry.linkedLicenses : OpenSourceLicensesRegistry.allLicenses
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return base
        }
        let query = searchText.lowercased()
        return base.filter {
            $0.name.lowercased().contains(query) ||
            $0.licenseName.lowercased().contains(query) ||
            $0.spdxIdentifier.lowercased().contains(query) ||
            $0.copyright.lowercased().contains(query)
        }
    }

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            LicensesSectionHeader(icon: "doc.text.magnifyingglass", title: L10n.tr("Third-Party Software Notices"), color: .blue)
                            Text(L10n.tr("This application relies on open-source projects. In accordance with their respective licenses, copyright notices and licensing terms are provided below."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Divider()
                            .opacity(0.45)

                        Toggle(L10n.tr("Only Show Linked Components"), isOn: $showOnlyLinked)
                            .font(.subheadline)
                    }
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())

                    VStack(alignment: .leading, spacing: 0) {
                        LicensesSectionHeader(icon: "shippingbox.fill", title: L10n.tr("Libraries & Components"), color: .indigo)
                            .padding(.bottom, 10)

                        ForEach(Array(filteredLicenses.enumerated()), id: \.element.id) { index, license in
                            if index > 0 {
                                Divider()
                                    .opacity(0.45)
                                    .padding(.vertical, 6)
                            }

                            NavigationLink {
                                OpenSourceLicenseDetailView(license: license)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(license.name)
                                                .font(.headline)
                                                .foregroundColor(.primary)
                                            Spacer()
                                            Text(license.version)
                                                .font(.caption2.monospaced())
                                                .foregroundColor(.secondary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Capsule().fill(Color.secondary.opacity(0.14)))
                                        }

                                        HStack(spacing: 8) {
                                            Text(license.licenseName)
                                                .font(.caption.weight(.medium))
                                                .foregroundColor(.blue)

                                            if license.isDynamicallyLinked {
                                                Text(L10n.tr("Dynamic (LGPL)"))
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.green.opacity(0.18)))
                                                    .foregroundColor(.green)
                                            }

                                            if !license.isLinked {
                                                Text(L10n.tr("Not Linked"))
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.gray.opacity(0.18)))
                                                    .foregroundColor(.secondary)
                                            }
                                        }

                                        Text(license.copyright.components(separatedBy: "\n").first ?? license.copyright)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary.opacity(0.6))
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())

                    VStack(alignment: .leading, spacing: 8) {
                        LicensesSectionHeader(icon: "checkmark.shield.fill", title: L10n.tr("LGPL-2.1 Compliance Notice"), color: .green)
                        Text(L10n.tr("MPVKit (libmpv & FFmpeg) LGPL-2.1+"))
                            .font(.subheadline.weight(.semibold))
                        Text(L10n.tr("Media decoding is powered by the official LGPL distribution of MPVKit (libmpv and FFmpeg) without GPL-only modules, in compliance with LGPL-2.1+."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())
                }
                .padding(16)
            }
        }
        .navigationTitle(L10n.tr("Open Source Licenses"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Detailed view showing full metadata, compliance notices, and external references for a single library.
public struct OpenSourceLicenseDetailView: View {
    public let license: OpenSourceLicense

    public init(license: OpenSourceLicense) {
        self.license = license
    }

    public var body: some View {
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        LicensesSectionHeader(icon: "info.circle.fill", title: L10n.tr("Component Overview"), color: .blue)
                            .padding(.bottom, 10)

                        LabeledRow(label: "Library Name", value: license.name)
                        Divider().opacity(0.45).padding(.vertical, 2)
                        LabeledRow(label: "Version", value: license.version)
                        Divider().opacity(0.45).padding(.vertical, 2)
                        LabeledRow(label: "License", value: license.licenseName)
                        Divider().opacity(0.45).padding(.vertical, 2)
                        LabeledRow(label: "SPDX Identifier", value: license.spdxIdentifier)
                        Divider().opacity(0.45).padding(.vertical, 2)
                        LabeledRow(label: "Binary Linkage", value: license.isLinked ? (license.isDynamicallyLinked ? "Dynamic Framework" : "Static Library / Core") : "Disabled at Build")
                    }
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())

                    VStack(alignment: .leading, spacing: 8) {
                        LicensesSectionHeader(icon: "c.circle.fill", title: L10n.tr("Copyright Notice"), color: .secondary)
                        Text(license.copyright)
                            .font(.caption.monospaced())
                            .foregroundColor(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())

                    if let notes = license.complianceNotes {
                        VStack(alignment: .leading, spacing: 8) {
                            LicensesSectionHeader(icon: "checkmark.shield.fill", title: L10n.tr("Licensing & Compliance Notes"), color: .green)
                            Text(notes)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .modifier(LicensesGlassCardModifier())
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        LicensesSectionHeader(icon: "doc.plaintext.fill", title: L10n.tr("Terms & Permissions Summary"), color: .indigo)
                        Text(license.summary)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())

                    VStack(alignment: .leading, spacing: 0) {
                        LicensesSectionHeader(icon: "link", title: L10n.tr("Official References"), color: .blue)
                            .padding(.bottom, 8)

                        if let licenseURL = URL(string: license.licenseURL) ?? URL(string: "https://opensource.org") {
                            InAppBrowserLink(destination: licenseURL) {
                                LicenseLinkRow(icon: "doc.text.fill", iconColor: .blue, title: L10n.tr("View Standard License Text"))
                            }
                            .buttonStyle(.plain)
                        }

                        if let sourceStr = license.sourceURL, let url = URL(string: sourceStr) {
                            Divider()
                                .opacity(0.45)
                                .padding(.vertical, 2)

                            InAppBrowserLink(destination: url) {
                                LicenseLinkRow(icon: "safari.fill", iconColor: .indigo, title: L10n.tr("Upstream Source Repository"))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .modifier(LicensesGlassCardModifier())
                }
                .padding(16)
            }
        }
        .navigationTitle(license.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct LicensesSectionHeader: View {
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

private struct LicenseLinkRow: View {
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
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }
}

private struct LicensesGlassCardModifier: ViewModifier {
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
