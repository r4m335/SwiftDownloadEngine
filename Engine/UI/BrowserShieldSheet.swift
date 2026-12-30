#if canImport(SwiftUI)
import SwiftUI

/// Privacy shield sheet presented when tapping the shield icon or selecting Content Shields from the overflow menu.
/// Provides instant per-site protection toggles, multi-list rules (EasyList, EasyPrivacy, Fanboy), cookie policy, and site permissions.
public struct BrowserShieldSheet: View {
    @ObservedObject public var viewModel: BrowserViewModel
    @Environment(\.presentationMode) private var presentationMode
    @State private var isShowingClearData: Bool = false

    public init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        statusBanner

                        // Current Website Card
                        ShieldGlassCard(
                            eyebrow: L10n.tr("Current Website"),
                            title: viewModel.currentDomainDisplayName,
                            systemImage: "globe",
                            tint: !viewModel.hasAnyGlobalShieldEnabled ? .secondary : (viewModel.isCurrentSiteWhitelisted ? .orange : .blue)
                        ) {
                            HStack {
                                Text(currentWebsiteStatusText)
                                    .font(.subheadline)
                                    .foregroundColor(viewModel.hasAnyGlobalShieldEnabled && viewModel.isCurrentSiteWhitelisted ? .orange : .secondary)
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { viewModel.isCurrentSiteShieldActive },
                                    set: { _ in
                                        guard viewModel.hasAnyGlobalShieldEnabled else { return }
                                        viewModel.toggleShieldForCurrentSite()
                                    }
                                ))
                                .labelsHidden()
                                .disabled(!viewModel.hasAnyGlobalShieldEnabled)
                            }
                            Text(L10n.tr("Whitelisting a website pauses content shields if layout or video streams break."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        // Content Blocker Rule Lists Card
                        ShieldGlassCard(
                            eyebrow: L10n.tr("Shields"),
                            title: L10n.tr("Content Blocker Rule Lists"),
                            systemImage: "shield.checkered",
                            tint: .green
                        ) {
                            Toggle(L10n.tr("Block Invasive Ads (EasyList)"), isOn: Binding(
                                get: { viewModel.isAdBlockerEnabled },
                                set: { viewModel.setAdBlockerEnabled($0) }
                            ))
                            .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Block Trackers & Telemetry (EasyPrivacy)"), isOn: Binding(
                                get: { viewModel.isTrackerBlockerEnabled },
                                set: { viewModel.setTrackerBlockerEnabled($0) }
                            ))
                            .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Block Annoyances & Cookie Notices"), isOn: Binding(
                                get: { viewModel.isAnnoyanceBlockerEnabled },
                                set: { viewModel.setAnnoyanceBlockerEnabled($0) }
                            ))
                            .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Block Popups & Redirects"), isOn: Binding(
                                get: { viewModel.isPopupBlockerEnabled },
                                set: { viewModel.setPopupBlockerEnabled($0) }
                            ))
                            .font(.subheadline.weight(.medium))
                            Text(L10n.tr("Runs inside Apple's WebKit engine with hardware-accelerated zero JavaScript overhead."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        // Cookie Policy Card
                        ShieldGlassCard(
                            eyebrow: L10n.tr("Privacy"),
                            title: L10n.tr("Cookie Policy"),
                            systemImage: "lock.shield.fill",
                            tint: .purple
                        ) {
                            Menu {
                                ForEach(BrowserCookiePolicy.allCases) { policy in
                                    Button {
                                        viewModel.setCookiePolicy(policy)
                                    } label: {
                                        if viewModel.cookiePolicy == policy {
                                            Label(policy.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(policy.displayName)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(viewModel.cookiePolicy.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(.primary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.accentColor)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        // Current Site Hardware Permissions Card
                        let sitePermissions = viewModel.sitePermissionsStore.entries(for: viewModel.currentDomainDisplayName)
                        if !sitePermissions.isEmpty {
                            ShieldGlassCard(
                                eyebrow: L10n.tr("Permissions"),
                                title: L10n.tr("Site Permissions for %@", String(describing: viewModel.currentDomainDisplayName)),
                                systemImage: "slider.horizontal.3",
                                tint: .teal
                            ) {
                                ForEach(Array(sitePermissions.enumerated()), id: \.element.id) { index, perm in
                                    HStack {
                                        Label(perm.permissionType.rawValue.capitalized, systemImage: iconForPermission(perm.permissionType))
                                            .font(.subheadline)
                                        Spacer()
                                        Text(perm.decision.rawValue.capitalized)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(perm.decision == .grant ? .green : .red)
                                        Button {
                                            viewModel.sitePermissionsStore.removePermission(for: viewModel.currentDomainDisplayName, type: perm.permissionType)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.red)
                                                .frame(width: 28, height: 28)
                                                .background(Color.red.opacity(0.10), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if index < sitePermissions.count - 1 {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }

                        // Whitelisted Domains Card
                        if !viewModel.adBlockerWhitelistedDomains.isEmpty {
                            let sortedDomains = Array(viewModel.adBlockerWhitelistedDomains).sorted()
                            ShieldGlassCard(
                                eyebrow: L10n.tr("Exceptions"),
                                title: L10n.tr("Whitelisted Domains (%@)", String(describing: sortedDomains.count)),
                                systemImage: "shield.slash",
                                tint: .orange
                            ) {
                                ForEach(Array(sortedDomains.enumerated()), id: \.element) { index, domain in
                                    HStack {
                                        Image(systemName: "shield.slash")
                                            .foregroundColor(.orange)
                                            .font(.caption)
                                        Text(domain)
                                            .font(.subheadline)
                                        Spacer()
                                        Button {
                                            viewModel.adBlockerWhitelistedDomains.remove(domain)
                                            viewModel.persistShieldSettings()
                                            viewModel.updateActiveTabBlocker()
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.red)
                                                .frame(width: 28, height: 28)
                                                .background(Color.red.opacity(0.10), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if index < sortedDomains.count - 1 {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }

                        // Actions Card
                        VStack(spacing: 10) {
                            Button {
                                viewModel.reload()
                                presentationMode.wrappedValue.dismiss()
                            } label: {
                                Label(L10n.tr("Reload Page"), systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                isShowingClearData = true
                            } label: {
                                Label(L10n.tr("Clear Browsing Data..."), systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(Color.red.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .modifier(ShieldGlassCardModifier())
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.tr("Content Shields"))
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
            .sheet(isPresented: $isShowingClearData) {
                BrowserClearDataSheet(viewModel: viewModel)
            }
        }
        .modernStackNavigation()
    }

    private func iconForPermission(_ type: BrowserPermissionType) -> String {
        switch type {
        case .camera: return "camera"
        case .microphone: return "mic"
        case .cameraAndMicrophone: return "video"
        case .geolocation: return "location"
        case .deviceMotion: return "gyroscope"
        }
    }

    private var currentWebsiteStatusText: String {
        if !viewModel.hasAnyGlobalShieldEnabled {
            return L10n.tr("Global shields are turned off")
        }
        if viewModel.isCurrentSiteWhitelisted {
            return L10n.tr("Shields paused for this site")
        }
        if viewModel.areAllGlobalShieldsEnabled {
            return L10n.tr("Full shield protection enabled")
        }
        return L10n.tr("Partial shield protection enabled")
    }

    private var statusBanner: some View {
        VStack(spacing: 12) {
            if !viewModel.hasAnyGlobalShieldEnabled {
                ZStack {
                    Circle()
                        .fill(Color.secondary.opacity(0.14))
                        .frame(width: 68, height: 68)
                    Image(systemName: "shield.slash")
                        .scaledFont(size: 32)
                        .foregroundColor(.secondary)
                }
                Text(L10n.tr("Shields Disabled"))
                    .font(.headline)
                Text(L10n.tr("Content rules are currently inactive."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else if viewModel.isCurrentSiteWhitelisted {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.16))
                        .frame(width: 68, height: 68)
                    Image(systemName: "shield.slash.fill")
                        .scaledFont(size: 32)
                        .foregroundColor(.orange)
                }
                Text(L10n.tr("Shields Paused for This Site"))
                    .font(.headline)
                Text(L10n.tr("Content rules are paused on %@.", String(describing: viewModel.currentDomainDisplayName)))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.16))
                        .frame(width: 68, height: 68)
                    Image(systemName: viewModel.areAllGlobalShieldsEnabled ? "shield.checkered" : "shield.lefthalf.filled")
                        .scaledFont(size: 32)
                        .foregroundColor(.blue)
                }
                Text(L10n.tr(viewModel.areAllGlobalShieldsEnabled ? "Shields Active" : "Partial Shields Active"))
                    .font(.headline)
                Text(L10n.tr("Blocking intrusive ads, trackers, and annoyance overlays on %@.", String(describing: viewModel.currentDomainDisplayName)))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .modifier(ShieldGlassCardModifier())
    }
}

private struct ShieldGlassCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                }
                Text(title)
                    .font(.headline)
                    .foregroundColor(.primary)
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ShieldGlassCardModifier())
    }
}

private struct ShieldGlassCardModifier: ViewModifier {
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
