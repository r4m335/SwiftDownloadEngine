#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Dedicated sub-settings screen for web search, homepage navigation, content shields,
/// cookie policy, Safari-style Reader mode, and media sniffer candidate filters.
public struct BrowserSettingsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel

    // Content Shields & Ad Blocking
    @State private var isAdBlockerEnabled: Bool = true
    @State private var isTrackerBlockerEnabled: Bool = true
    @State private var isAnnoyanceBlockerEnabled: Bool = true
    @State private var cookiePolicy: BrowserCookiePolicy = .blockThirdParty
    @State private var isPopupBlockerEnabled: Bool = true
    @State private var selectedSearchEngine: BrowserSearchEngine = .duckDuckGo
    @State private var activeSearchEngineID: String = BrowserSearchEngine.duckDuckGo.rawValue
    @State private var customSearchEngines: [CustomSearchEngine] = []
    @State private var isShowingClearDataSheet: Bool = false

    // Browser Navigation & Reader Experience
    @State private var browserHomepage: String = "https://duckduckgo.com"
    @State private var restoreTabsOnLaunch: Bool = true
    @State private var defaultWebsiteDisplayMode: BrowserWebsiteDisplayMode = .mobile
    @State private var readerTheme: BrowserReaderTheme = .light
    @State private var readerFontFamily: BrowserReaderFontFamily = .serif
    @State private var readerFontSize: Double = 18.0

    // UI Feedback
    @State private var isEditingHomepage: Bool = false
    @State private var showSavedToast: Bool = false
    @State private var savedToastTask: Task<Void, Never>? = nil

    public init(viewModel: DownloadManagerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Compact Header
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Browser Settings"))
                            .font(.title2.weight(.bold))
                            .foregroundColor(.primary)
                        Text(L10n.tr("Customize your browsing experience."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)

                    browsingExperienceCard
                    privacyProtectionCard
                    readingExperienceCard
                    dataManagementCard

                    // Apply Settings Action
                    Button {
                        saveSettings()
                    } label: {
                        HStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                            Text(L10n.tr("Apply Browser Settings"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .foregroundColor(.white)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.accentColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }

            if showSavedToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(L10n.tr("Settings Saved"))
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .liquidGlassCapsule()
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle(L10n.tr("Browser Settings"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $isShowingClearDataSheet) {
            BrowserClearDataSheet(viewModel: BrowserViewModel(downloadDelegate: viewModel))
        }
        .onAppear {
            loadCurrentSettings()
        }
        .onDisappear {
            savedToastTask?.cancel()
        }
    }

    // MARK: - Browsing Experience Card

    private var browsingExperienceCard: some View {
        BrowserSettingsGlassCard(
            eyebrow: L10n.tr("Browsing"),
            title: L10n.tr("Browsing Experience"),
            systemImage: "globe",
            tint: .blue
        ) {
            // Homepage
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Homepage"))
                            .font(.subheadline.weight(.medium))
                        Text(browserHomepage.isEmpty ? "https://duckduckgo.com" : browserHomepage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(isEditingHomepage ? L10n.tr("Done") : L10n.tr("Edit")) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isEditingHomepage.toggle()
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .buttonStyle(.plain)
                }

                if isEditingHomepage {
                    TextField("https://...", text: $browserHomepage)
                        .font(.subheadline)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        #endif
                        .disableAutocorrection(true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )
                        .onSubmit {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isEditingHomepage = false
                            }
                        }
                }
            }

            settingsDivider

            // Search Engine
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.blue)
                    .frame(width: 22)

                Text(L10n.tr("Search Engine"))
                    .font(.subheadline.weight(.medium))

                Spacer()

                Picker(L10n.tr("Default Search Engine"), selection: $activeSearchEngineID) {
                    Section(L10n.tr("Built-in")) {
                        ForEach(BrowserSearchEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine.rawValue)
                        }
                    }
                    if !customSearchEngines.isEmpty {
                        Section(L10n.tr("Custom")) {
                            ForEach(customSearchEngines) { custom in
                                Text(custom.name).tag(custom.id)
                            }
                        }
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .onChange(of: activeSearchEngineID) { newID in
                    if let builtIn = BrowserSearchEngine(rawValue: newID) {
                        selectedSearchEngine = builtIn
                    }
                }
            }

            settingsDivider

            // Website Display
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Website Display"))
                    .font(.subheadline.weight(.medium))

                Picker(L10n.tr("Default Website Display Mode"), selection: $defaultWebsiteDisplayMode) {
                    Text(L10n.tr("Mobile")).tag(BrowserWebsiteDisplayMode.mobile)
                    Text(L10n.tr("Desktop")).tag(BrowserWebsiteDisplayMode.desktop)
                }
                .pickerStyle(.segmented)
            }

            settingsDivider

            // Restore Tabs
            Toggle(L10n.tr("Restore Tabs on Startup"), isOn: $restoreTabsOnLaunch)
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Privacy & Protection Card

    private var privacyProtectionCard: some View {
        BrowserSettingsGlassCard(
            eyebrow: L10n.tr("Shield"),
            title: L10n.tr("Privacy & Protection"),
            systemImage: "shield.checkered",
            tint: .green
        ) {
            Toggle(L10n.tr("Ad Blocker"), isOn: $isAdBlockerEnabled)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Tracker Blocker"), isOn: $isTrackerBlockerEnabled)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Annoyance Blocker"), isOn: $isAnnoyanceBlockerEnabled)
                .font(.subheadline.weight(.medium))
            settingsDivider
            Toggle(L10n.tr("Popup Blocker"), isOn: $isPopupBlockerEnabled)
                .font(.subheadline.weight(.medium))
            settingsDivider

            // Cookie Policy
            HStack(spacing: 10) {
                Text(L10n.tr("Third-party Cookies"))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker(L10n.tr("Cookie Policy"), selection: $cookiePolicy) {
                    ForEach(BrowserCookiePolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            settingsDivider

            // Redirect Rules Navigation Row
            NavigationLink {
                RedirectRulesSettingsView(viewModel: viewModel)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.green)
                        .frame(width: 22)
                    Text(L10n.tr("Redirect Blocklist & Allowlist"))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                    Spacer()
                    let blockedCount = viewModel.appSettings.redirectBlockedDomains.count
                    let allowedCount = viewModel.appSettings.redirectAllowedDomains.count
                    if blockedCount > 0 || allowedCount > 0 {
                        Text("\(blockedCount) / \(allowedCount)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !viewModel.appSettings.adBlockerWhitelistedDomains.isEmpty {
                settingsDivider
                HStack {
                    Text(L10n.tr("Whitelisted Domains"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(L10n.tr("%@ active", String(describing: viewModel.appSettings.adBlockerWhitelistedDomains.count)))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Reading Experience Card

    private var readingExperienceCard: some View {
        BrowserSettingsGlassCard(
            eyebrow: L10n.tr("Reader"),
            title: L10n.tr("Reading Experience"),
            systemImage: "book.closed",
            tint: .orange
        ) {
            // Visual Reader Theme Selector
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Reader Theme"))
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 10) {
                    ForEach(BrowserReaderTheme.allCases) { theme in
                        let isSelected = readerTheme == theme
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                readerTheme = theme
                            }
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(themeSwatchColor(theme))
                                    .frame(height: 34)
                                    .overlay(
                                        Text("Aa")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(themeTextColor(theme))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(
                                                isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                                                lineWidth: isSelected ? 2 : 0.75
                                            )
                                    )
                                Text(theme.displayName)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            settingsDivider

            // Font Family Preview Selector
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Font Family"))
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 10) {
                    ForEach(BrowserReaderFontFamily.allCases) { font in
                        let isSelected = readerFontFamily == font
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                readerFontFamily = font
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Text("Aa")
                                    .font(.system(size: 18, weight: .semibold, design: fontDesign(for: font)))
                                    .foregroundColor(isSelected ? .accentColor : .primary)
                                Text(shortFontLabel(for: font))
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(
                                        isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06),
                                        lineWidth: isSelected ? 1.25 : 0.75
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            settingsDivider

            // Font Size Slider
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("Font Size"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(readerFontSize)) pt")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }

                Slider(value: $readerFontSize, in: 12...32, step: 1)
            }
        }
    }

    // MARK: - Data Management Card

    private var dataManagementCard: some View {
        BrowserSettingsGlassCard(
            eyebrow: L10n.tr("Data"),
            title: L10n.tr("Data Management"),
            systemImage: "externaldrive",
            tint: .purple
        ) {
            NavigationLink {
                SearchEngineManagementView {
                    loadCurrentSettings()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.purple)
                        .frame(width: 22)
                    Text(L10n.tr("Custom Search Engines"))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                    Spacer()
                    if !customSearchEngines.isEmpty {
                        Text("\(customSearchEngines.count)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            settingsDivider

            Button(role: .destructive) {
                isShowingClearDataSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.red)
                        .frame(width: 22)
                    Text(L10n.tr("Clear Browsing Data"))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.red)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.red.opacity(0.55))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var settingsDivider: some View {
        Divider()
            .opacity(0.5)
    }

    private func themeSwatchColor(_ theme: BrowserReaderTheme) -> Color {
        switch theme {
        case .light: return Color(red: 0.99, green: 0.99, blue: 0.98)
        case .sepia: return Color(red: 0.95, green: 0.90, blue: 0.80)
        case .gray: return Color(red: 0.32, green: 0.33, blue: 0.35)
        case .dark: return Color(red: 0.11, green: 0.12, blue: 0.14)
        }
    }

    private func themeTextColor(_ theme: BrowserReaderTheme) -> Color {
        switch theme {
        case .light, .sepia: return Color(red: 0.15, green: 0.15, blue: 0.17)
        case .gray, .dark: return .white
        }
    }

    private func fontDesign(for family: BrowserReaderFontFamily) -> Font.Design {
        switch family {
        case .serif: return .serif
        case .sansSerif: return .default
        case .monospace: return .monospaced
        }
    }

    private func shortFontLabel(for family: BrowserReaderFontFamily) -> String {
        switch family {
        case .serif: return L10n.tr("Serif")
        case .sansSerif: return L10n.tr("Sans")
        case .monospace: return L10n.tr("Mono")
        }
    }

    private func loadCurrentSettings() {
        let settings = viewModel.appSettings

        self.isAdBlockerEnabled = settings.isAdBlockerEnabled
        self.isTrackerBlockerEnabled = settings.isTrackerBlockerEnabled
        self.isAnnoyanceBlockerEnabled = settings.isAnnoyanceBlockerEnabled
        self.cookiePolicy = settings.cookiePolicy
        self.isPopupBlockerEnabled = settings.isPopupBlockerEnabled
        self.selectedSearchEngine = settings.browserSearchEngine
        self.activeSearchEngineID = settings.activeSearchEngineID
        self.customSearchEngines = settings.customSearchEngines
        self.browserHomepage = settings.browserHomepage
        self.restoreTabsOnLaunch = settings.restoreTabsOnLaunch
        self.defaultWebsiteDisplayMode = settings.defaultWebsiteDisplayMode
        self.readerTheme = settings.readerTheme
        self.readerFontFamily = settings.readerFontFamily
        self.readerFontSize = settings.readerFontSize
    }

    private func saveSettings() {
        var updated = viewModel.appSettings
        updated.isAdBlockerEnabled = isAdBlockerEnabled
        updated.isTrackerBlockerEnabled = isTrackerBlockerEnabled
        updated.isAnnoyanceBlockerEnabled = isAnnoyanceBlockerEnabled
        updated.cookiePolicy = cookiePolicy
        updated.isPopupBlockerEnabled = isPopupBlockerEnabled
        updated.activeSearchEngineID = activeSearchEngineID
        if let builtIn = BrowserSearchEngine(rawValue: activeSearchEngineID) {
            updated.browserSearchEngine = builtIn
        } else {
            updated.browserSearchEngine = selectedSearchEngine
        }
        updated.customSearchEngines = customSearchEngines
        let cleanHomepage = browserHomepage.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.browserHomepage = cleanHomepage.isEmpty ? "https://duckduckgo.com" : cleanHomepage
        updated.restoreTabsOnLaunch = restoreTabsOnLaunch
        updated.defaultWebsiteDisplayMode = defaultWebsiteDisplayMode
        updated.readerTheme = readerTheme
        updated.readerFontFamily = readerFontFamily
        updated.readerFontSize = readerFontSize

        Task { @MainActor in
            do {
                try await viewModel.applySettings(updated)
                NotificationCenter.default.post(name: .sdeBrowserWebsiteDisplaySettingsChanged, object: nil)
                savedToastTask?.cancel()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showSavedToast = true
                }
                savedToastTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        showSavedToast = false
                    }
                }
            } catch {
                NotificationCenter.default.post(name: .sdeBrowserWebsiteDisplaySettingsChanged, object: nil)
                PipelineLogger.shared.log("[BrowserSettingsView] Failed to apply settings: \(error.localizedDescription)")
            }
        }
    }
}

/// Rounded glass card container used by `BrowserSettingsView` for each setting category.
private struct BrowserSettingsGlassCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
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
        .background(.ultraThinMaterial, in: shape)
        .overlay(
            shape
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}

/// Dedicated settings screen for managing permanent redirect blocklist and allowlist domains.
public struct RedirectRulesSettingsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel

    @State private var newBlockedDomain: String = ""
    @State private var newAllowedDomain: String = ""
    @State private var blockedDomains: [String] = []
    @State private var allowedDomains: [String] = []

    public init(viewModel: DownloadManagerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Form {
            Section(
                header: Text(L10n.tr("Always Block Redirects To")),
                footer: Text(L10n.tr("Automatic redirects and popups to these domains are blocked silently without prompting."))
            ) {
                HStack(spacing: 8) {
                    TextField("example.com", text: $newBlockedDomain)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        #endif
                        .disableAutocorrection(true)
                        .onSubmit {
                            addBlockedDomain()
                        }

                    Button(L10n.tr("Add")) {
                        addBlockedDomain()
                    }
                    .disabled(BrowserDomainMatcher.normalizeDomain(newBlockedDomain).isEmpty)
                }

                if blockedDomains.isEmpty {
                    Text(L10n.tr("No permanently blocked redirect domains."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(blockedDomains, id: \.self) { domain in
                        HStack {
                            Image(systemName: "hand.raised.fill")
                                .foregroundColor(.red)
                                .font(.caption)
                            Text(domain)
                                .font(.subheadline)
                            Spacer()
                            Button {
                                removeBlockedDomain(domain)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { offsets in
                        let toRemove = offsets.map { blockedDomains[$0] }
                        blockedDomains.removeAll { toRemove.contains($0) }
                        persistRules()
                    }
                }
            }

            Section(
                header: Text(L10n.tr("Always Allow Redirects To")),
                footer: Text(L10n.tr("Redirects and popups to these domains are allowed automatically without confirmation."))
            ) {
                HStack(spacing: 8) {
                    TextField("trusted-site.com", text: $newAllowedDomain)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        #endif
                        .disableAutocorrection(true)
                        .onSubmit {
                            addAllowedDomain()
                        }

                    Button(L10n.tr("Add")) {
                        addAllowedDomain()
                    }
                    .disabled(BrowserDomainMatcher.normalizeDomain(newAllowedDomain).isEmpty)
                }

                if allowedDomains.isEmpty {
                    Text(L10n.tr("No always-allowed redirect domains."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(allowedDomains, id: \.self) { domain in
                        HStack {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                            Text(domain)
                                .font(.subheadline)
                            Spacer()
                            Button {
                                removeAllowedDomain(domain)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { offsets in
                        let toRemove = offsets.map { allowedDomains[$0] }
                        allowedDomains.removeAll { toRemove.contains($0) }
                        persistRules()
                    }
                }
            }
        }
        .navigationTitle(L10n.tr("Redirect Rules"))
        .onAppear {
            loadRules()
        }
    }

    private func loadRules() {
        blockedDomains = viewModel.appSettings.redirectBlockedDomains.sorted()
        allowedDomains = viewModel.appSettings.redirectAllowedDomains.sorted()
    }

    private func addBlockedDomain() {
        let normalized = BrowserDomainMatcher.normalizeDomain(newBlockedDomain)
        guard !normalized.isEmpty else { return }
        if !blockedDomains.contains(normalized) {
            blockedDomains.append(normalized)
            blockedDomains.sort()
        }
        allowedDomains.removeAll { $0 == normalized }
        newBlockedDomain = ""
        persistRules()
    }

    private func removeBlockedDomain(_ domain: String) {
        blockedDomains.removeAll { $0 == domain }
        persistRules()
    }

    private func addAllowedDomain() {
        let normalized = BrowserDomainMatcher.normalizeDomain(newAllowedDomain)
        guard !normalized.isEmpty else { return }
        if !allowedDomains.contains(normalized) {
            allowedDomains.append(normalized)
            allowedDomains.sort()
        }
        blockedDomains.removeAll { $0 == normalized }
        newAllowedDomain = ""
        persistRules()
    }

    private func removeAllowedDomain(_ domain: String) {
        allowedDomains.removeAll { $0 == domain }
        persistRules()
    }

    private func persistRules() {
        var updated = viewModel.appSettings
        updated.redirectBlockedDomains = blockedDomains
        updated.redirectAllowedDomains = allowedDomains
        Task { @MainActor in
            do {
                try await viewModel.applySettings(updated)
            } catch {
                PipelineLogger.shared.log("[RedirectRulesSettingsView] Failed to persist redirect rules: \(error.localizedDescription)")
            }
        }
    }
}
#endif
