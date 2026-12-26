#if canImport(SwiftUI)
import SwiftUI

/// Per-site permissions sheet presented from the browser search bar's customization button.
/// Displays and manages Camera, Microphone, Location, and Motion & Orientation permissions
/// stored in `BrowserSitePermissionsStore` for the currently open website.
public struct BrowserSitePermissionsSheet: View {
    @ObservedObject public var viewModel: BrowserViewModel
    @Environment(\.presentationMode) private var presentationMode
    @State private var refreshToken: Int = 0

    public init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    private var currentDomain: String {
        viewModel.currentDomainDisplayName
    }

    private var isHTTPS: Bool {
        viewModel.currentURL?.scheme?.lowercased() == "https"
    }

    private var hasCurrentSite: Bool {
        viewModel.currentURL != nil && !BrowserDomainMatcher.normalizeDomain(currentDomain).isEmpty
    }

    private var manageablePermissions: [BrowserPermissionType] {
        [.camera, .microphone, .geolocation, .deviceMotion]
    }

    private var savedEntries: [BrowserSitePermissionEntry] {
        _ = refreshToken
        guard hasCurrentSite else { return [] }
        return viewModel.sitePermissionsStore.entries(for: currentDomain)
    }

    private var umbrellaEntry: BrowserSitePermissionEntry? {
        savedEntries.first { $0.permissionType == .cameraAndMicrophone }
    }

    public var body: some View {
        NavigationView {
            Form {
                if hasCurrentSite {
                    siteHeaderSection
                    permissionsSection
                    if let umbrella = umbrellaEntry {
                        umbrellaPermissionSection(umbrella)
                    }
                    resetSection
                } else {
                    Section {
                        Text(L10n.tr("Open a website to view and manage its permissions."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            viewModel.isShowingShieldSheet = true
                        }
                    } label: {
                        Label(L10n.tr("Content Shields & Privacy..."), systemImage: "shield.checkered")
                    }
                }
            }
            .navigationTitle(L10n.tr("Site Permissions"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        #if os(iOS)
        .navigationViewStyle(.stack)
        #endif
    }

    private var siteHeaderSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: isHTTPS ? "lock.fill" : "lock.slash.fill")
                    .font(.title3)
                    .foregroundColor(isHTTPS ? .green : .orange)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(currentDomain)
                        .font(.headline)
                        .lineLimit(1)
                    Text(isHTTPS ? L10n.tr("Secure connection (HTTPS)") : L10n.tr("Connection is not secure (HTTP)"))
                        .font(.caption)
                        .foregroundColor(isHTTPS ? .secondary : .orange)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var permissionsSection: some View {
        Section(
            header: Text(L10n.tr("Website Access")),
            footer: Text(L10n.tr("Changes apply to future permission requests from %@. Reload the page if needed.", currentDomain))
        ) {
            ForEach(manageablePermissions, id: \.rawValue) { type in
                permissionRow(for: type)
            }
        }
    }

    private func permissionRow(for type: BrowserPermissionType) -> some View {
        _ = refreshToken
        let currentDecision = viewModel.sitePermissionsStore.permission(for: currentDomain, type: type) ?? .prompt

        return HStack(spacing: 12) {
            Image(systemName: iconName(for: type))
                .font(.body)
                .foregroundColor(statusColor(for: currentDecision))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName(for: type))
                    .font(.body)
                Text(statusDescription(for: currentDecision))
                    .font(.caption2)
                    .foregroundColor(statusColor(for: currentDecision))
            }

            Spacer()

            Picker(displayName(for: type), selection: Binding<BrowserPermissionDecisionResult>(
                get: {
                    _ = refreshToken
                    return viewModel.sitePermissionsStore.permission(for: currentDomain, type: type) ?? .prompt
                },
                set: { newValue in
                    if newValue == .prompt {
                        viewModel.sitePermissionsStore.removePermission(for: currentDomain, type: type)
                    } else {
                        viewModel.sitePermissionsStore.setPermission(newValue, for: currentDomain, type: type)
                    }
                    refreshToken &+= 1
                }
            )) {
                Text(L10n.tr("Ask")).tag(BrowserPermissionDecisionResult.prompt)
                Text(L10n.tr("Allow")).tag(BrowserPermissionDecisionResult.grant)
                Text(L10n.tr("Deny")).tag(BrowserPermissionDecisionResult.deny)
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private func umbrellaPermissionSection(_ entry: BrowserSitePermissionEntry) -> some View {
        Section(
            header: Text(L10n.tr("Combined Media Permission")),
            footer: Text(L10n.tr("This site previously stored a combined Camera & Microphone rule. Reset it to configure each separately."))
        ) {
            HStack {
                Label(displayName(for: entry.permissionType), systemImage: iconName(for: entry.permissionType))
                Spacer()
                Text(statusDescription(for: entry.decision))
                    .font(.caption)
                    .foregroundColor(statusColor(for: entry.decision))
                Button(role: .destructive) {
                    viewModel.sitePermissionsStore.removePermission(for: currentDomain, type: entry.permissionType)
                    refreshToken &+= 1
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                viewModel.sitePermissionsStore.removeAllPermissions(for: currentDomain)
                refreshToken &+= 1
            } label: {
                Label(L10n.tr("Reset Permissions for This Site"), systemImage: "arrow.counterclockwise")
            }
            .disabled(savedEntries.isEmpty)
        }
    }

    private func displayName(for type: BrowserPermissionType) -> String {
        switch type {
        case .camera:
            return L10n.tr("Camera")
        case .microphone:
            return L10n.tr("Microphone")
        case .cameraAndMicrophone:
            return L10n.tr("Camera & Microphone")
        case .geolocation:
            return L10n.tr("Location")
        case .deviceMotion:
            return L10n.tr("Motion & Orientation")
        }
    }

    private func iconName(for type: BrowserPermissionType) -> String {
        switch type {
        case .camera:
            return "camera.fill"
        case .microphone:
            return "mic.fill"
        case .cameraAndMicrophone:
            return "video.fill"
        case .geolocation:
            return "location.fill"
        case .deviceMotion:
            return "gyroscope"
        }
    }

    private func statusDescription(for decision: BrowserPermissionDecisionResult) -> String {
        switch decision {
        case .grant:
            return L10n.tr("Allowed")
        case .deny:
            return L10n.tr("Denied")
        case .prompt:
            return L10n.tr("Ask")
        }
    }

    private func statusColor(for decision: BrowserPermissionDecisionResult) -> Color {
        switch decision {
        case .grant:
            return .green
        case .deny:
            return .red
        case .prompt:
            return .secondary
        }
    }
}
#endif
