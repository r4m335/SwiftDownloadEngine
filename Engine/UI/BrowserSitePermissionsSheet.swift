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
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        if hasCurrentSite {
                            siteHeaderCard
                            permissionsCard
                            if let umbrella = umbrellaEntry {
                                umbrellaPermissionCard(umbrella)
                            }
                            resetButton
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "globe")
                                    .font(.system(size: 32))
                                    .foregroundColor(.secondary)
                                Text(L10n.tr("Open a website to view and manage its permissions."))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(24)
                            .modifier(SitePermissionsGlassCardModifier())
                        }

                        Button {
                            presentationMode.wrappedValue.dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                viewModel.isShowingShieldSheet = true
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "shield.checkered")
                                    .foregroundColor(.accentColor)
                                Text(L10n.tr("Content Shields & Privacy..."))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary.opacity(0.6))
                            }
                            .padding(16)
                            .modifier(SitePermissionsGlassCardModifier())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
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

    private var siteHeaderCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill((isHTTPS ? Color.green : Color.orange).opacity(0.16))
                    .frame(width: 46, height: 46)
                Image(systemName: isHTTPS ? "lock.fill" : "lock.slash.fill")
                    .font(.headline)
                    .foregroundColor(isHTTPS ? .green : .orange)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(currentDomain)
                    .font(.headline)
                    .lineLimit(1)
                Text(isHTTPS ? L10n.tr("Secure connection (HTTPS)") : L10n.tr("Connection is not secure (HTTP)"))
                    .font(.caption)
                    .foregroundColor(isHTTPS ? .secondary : .orange)
            }

            Spacer()
        }
        .padding(16)
        .modifier(SitePermissionsGlassCardModifier())
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.accentColor)
                Text(L10n.tr("WEBSITE ACCESS"))
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.accentColor)
            }

            VStack(spacing: 12) {
                ForEach(Array(manageablePermissions.enumerated()), id: \.element.rawValue) { index, type in
                    permissionRow(for: type)
                    if index < manageablePermissions.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }

            Text(L10n.tr("Changes apply to future permission requests from %@. Reload the page if needed.", currentDomain))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .modifier(SitePermissionsGlassCardModifier())
    }

    private func permissionRow(for type: BrowserPermissionType) -> some View {
        _ = refreshToken
        let currentDecision = viewModel.sitePermissionsStore.permission(for: currentDomain, type: type) ?? .prompt

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor(for: currentDecision).opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: iconName(for: type))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(statusColor(for: currentDecision))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName(for: type))
                    .font(.subheadline.weight(.medium))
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

    private func umbrellaPermissionCard(_ entry: BrowserSitePermissionEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("COMBINED MEDIA PERMISSION"))
                .font(.caption2.weight(.bold))
                .foregroundColor(.orange)

            HStack {
                Label(displayName(for: entry.permissionType), systemImage: iconName(for: entry.permissionType))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(statusDescription(for: entry.decision))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(statusColor(for: entry.decision))
                Button(role: .destructive) {
                    viewModel.sitePermissionsStore.removePermission(for: currentDomain, type: entry.permissionType)
                    refreshToken &+= 1
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.red)
                        .frame(width: 28, height: 28)
                        .background(Color.red.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
            }

            Text(L10n.tr("This site previously stored a combined Camera & Microphone rule. Reset it to configure each separately."))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .modifier(SitePermissionsGlassCardModifier())
    }

    private var resetButton: some View {
        Button(role: .destructive) {
            viewModel.sitePermissionsStore.removeAllPermissions(for: currentDomain)
            refreshToken &+= 1
        } label: {
            Label(L10n.tr("Reset Permissions for This Site"), systemImage: "arrow.counterclockwise")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(savedEntries.isEmpty ? .secondary.opacity(0.5) : .red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.red.opacity(savedEntries.isEmpty ? 0.04 : 0.10), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(savedEntries.isEmpty)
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

private struct SitePermissionsGlassCardModifier: ViewModifier {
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
