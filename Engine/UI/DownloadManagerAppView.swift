#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public extension Notification.Name {
    static let sdeBrowserTabRetapped = Notification.Name("SDEBrowserTabRetapped")
}

/// Main application entry container coordinating Downloads, Browser, Media, and Settings screens.
public struct DownloadManagerAppView: View {
    @StateObject public var viewModel: DownloadManagerViewModel
    @State private var visitedTabs: Set<Int> = [0]
    @Namespace private var tabPillNamespace
    @State private var tabBarWidth: CGFloat = 0
    @State private var isScrubbingTabBar: Bool = false
    @State private var scrubLocationX: CGFloat? = nil
    @State private var lastScrubbedIndex: Int? = nil
    @State private var isKeyboardVisible: Bool = false
    @State private var isBrowserToolbarCollapsed: Bool = false
    @State private var isNonBrowserTabBarCollapsed: Bool = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var splitSelectedTransferID: String? = nil
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding: Bool = false
    @State private var showingOnboarding: Bool = false

    public init(engine: DownloadEngine, downloadsDirectory: URL? = nil) {
        let hlsPersistenceStore: HLSPersistenceStore?
        do {
            hlsPersistenceStore = try HLSPersistenceStore(
                storageDirectoryURL: engine.persistenceStore.storageDirectoryURL
            )
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to create HLSPersistenceStore in DownloadManagerAppView: \(error)")
            hlsPersistenceStore = nil
        }
        let orchestrator = StreamingDownloadOrchestrator(
            downloadCoordinator: engine.coordinator,
            downloadEngine: engine,
            hlsPersistenceStore: hlsPersistenceStore
        )
        let vm = DownloadManagerViewModel(
            engine: engine,
            downloadsDirectory: downloadsDirectory,
            streamingOrchestrator: orchestrator
        )
        _viewModel = StateObject(wrappedValue: vm)
    }

    public init(viewModel: DownloadManagerViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    private var activeDownloadCount: Int {
        viewModel.unifiedTransfers.filter { $0.state == .downloading || $0.state == .queued }.count
    }

    private var failedDownloadCount: Int {
        viewModel.unifiedTransfers.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
    }

    private func markOnboardingCompleted() {
        hasCompletedOnboarding = true
        showingOnboarding = false
        if !viewModel.appSettings.hasCompletedOnboarding {
            var updated = viewModel.appSettings
            updated.hasCompletedOnboarding = true
            updated.save(to: viewModel.userDefaults)
            viewModel.appSettings = updated
        }
    }

    public var body: some View {
        Group {
            #if os(iOS) || os(macOS)
            if #available(iOS 16.0, macOS 13.0, *), horizontalSizeClass == .regular {
                iPadSplitLayoutBody
            } else {
                compactTabLayoutBody
            }
            #else
            compactTabLayoutBody
            #endif
        }
        .onAppear {
            visitedTabs.insert(viewModel.selectedTab)
            if hasCompletedOnboarding || viewModel.appSettings.hasCompletedOnboarding {
                if !hasCompletedOnboarding || !viewModel.appSettings.hasCompletedOnboarding {
                    markOnboardingCompleted()
                }
            } else {
                showingOnboarding = true
            }
        }
        .sheet(isPresented: $showingOnboarding, onDismiss: {
            markOnboardingCompleted()
        }) {
            OnboardingView(downloadsDirectoryURL: viewModel.downloadsDirectoryURL) {
                markOnboardingCompleted()
            }
        }
        .onChange(of: viewModel.selectedTab) { newTab in
            visitedTabs.insert(newTab)
            if newTab != 0 {
                isBrowserToolbarCollapsed = false
            }
        }
        .task {
            // Automatically begin observing real-time engine events
            await viewModel.startObserving()
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    @ViewBuilder
    private var iPadSplitLayoutBody: some View {
        if viewModel.selectedTab == 1 {
            NavigationSplitView {
                iPadSidebar
            } content: {
                DownloadsView(
                    viewModel: viewModel,
                    libraryStore: viewModel.libraryStore,
                    onSelectTransferForDetail: { transfer in
                        splitSelectedTransferID = transfer.id
                    }
                )
            } detail: {
                if let selectedID = splitSelectedTransferID {
                    DownloadDetailsView(viewModel: viewModel, transferID: selectedID, libraryStore: viewModel.libraryStore)
                        .id(selectedID)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc")
                            .scaledFont(size: 44, weight: .light)
                            .foregroundColor(.secondary)
                        Text(L10n.tr("Select a Download"))
                            .font(.headline)
                        Text(L10n.tr("Choose a transfer from the list to inspect progress, chunks, trackers, and file details."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }
                    .padding()
                }
            }
        } else {
            NavigationSplitView {
                iPadSidebar
            } detail: {
                switch viewModel.selectedTab {
                case 0:
                    BrowserView(viewModel: viewModel, onDownloadInitiated: {
                        viewModel.selectedTab = 1
                    }, onOpenAddDownload: { url in
                        viewModel.addDownloadPrefilledURL = url.absoluteString
                        viewModel.showAddDownloadSheet = true
                        viewModel.selectedTab = 1
                    }, onOpenDownloads: {
                        viewModel.selectedTab = 1
                    })
                case 2:
                    LIDPlayerLibraryView(
                        baseDirectory: viewModel.downloadsDirectoryURL,
                        knownTransfers: viewModel.unifiedTransfers
                    )
                default:
                    SettingsView(viewModel: viewModel)
                }
            }
        }
    }

    @available(iOS 16.0, macOS 13.0, *)
    private var iPadSidebar: some View {
        List {
            Section(header: Text(L10n.tr("Library & Tools"))) {
                ForEach(tabItems, id: \.index) { item in
                    Button {
                        viewModel.selectedTab = item.index
                    } label: {
                        HStack {
                            Label(item.title, systemImage: viewModel.selectedTab == item.index ? item.activeIcon : item.icon)
                                .fontWeight(viewModel.selectedTab == item.index ? .semibold : .regular)
                            Spacer()
                            if item.badgeCount > 0 {
                                Text("\(item.badgeCount)")
                                    .font(.caption2.bold())
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(item.badgeColor))
                            }
                        }
                    }
                    .listRowBackground(viewModel.selectedTab == item.index ? Color.accentColor.opacity(0.14) : Color.clear)
                }
            }

            Section(header: Text(L10n.tr("Download Filters"))) {
                let quickFilters: [(DownloadFilter, String)] = [
                    (.all, "tray.full"),
                    (.active, "arrow.down.circle"),
                    (.paused, "pause.circle"),
                    (.completed, "checkmark.circle"),
                    (.failed, "exclamationmark.triangle")
                ]
                ForEach(quickFilters, id: \.0) { filter, icon in
                    Button {
                        viewModel.selectedTab = 1
                        viewModel.selectedCategory = nil
                        viewModel.selectedFilter = filter
                    } label: {
                        Label(L10n.tr(filter.rawValue), systemImage: icon)
                    }
                    .listRowBackground(
                        viewModel.selectedTab == 1 && viewModel.selectedCategory == nil && viewModel.selectedFilter == filter
                            ? Color.accentColor.opacity(0.14)
                            : Color.clear
                    )
                }
            }

            Section(header: Text(L10n.tr("Categories"))) {
                ForEach(DownloadCategory.allCases) { category in
                    Button {
                        viewModel.selectedTab = 1
                        viewModel.selectedFilter = .all
                        viewModel.selectedCategory = category
                    } label: {
                        Label(category.displayName, systemImage: category.iconName)
                    }
                    .listRowBackground(
                        viewModel.selectedTab == 1 && viewModel.selectedCategory == category
                            ? Color.accentColor.opacity(0.14)
                            : Color.clear
                    )
                }
            }
        }
        .navigationTitle(L10n.tr("LID Manager"))
    }

    private var isCompactTabBarHidden: Bool {
        if isKeyboardVisible { return true }
        if viewModel.selectedTab == 0 { return isBrowserToolbarCollapsed }
        return isNonBrowserTabBarCollapsed
    }

    @ViewBuilder
    private func withCompactTabBarClearance<Content: View>(_ content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isKeyboardVisible && !isCompactTabBarHidden {
                    Color.clear.frame(height: 72)
                }
            }
    }

    private var compactTabLayoutBody: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                if visitedTabs.contains(0) || viewModel.selectedTab == 0 {
                    BrowserView(viewModel: viewModel, onDownloadInitiated: {
                        viewModel.selectedTab = 1
                    }, onOpenAddDownload: { url in
                        viewModel.addDownloadPrefilledURL = url.absoluteString
                        viewModel.showAddDownloadSheet = true
                        viewModel.selectedTab = 1
                    }, onOpenDownloads: {
                        viewModel.selectedTab = 1
                    }, onToolbarCollapsedChanged: { collapsed in
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            isBrowserToolbarCollapsed = collapsed
                        }
                    })
                    .opacity(viewModel.selectedTab == 0 ? 1 : 0)
                    .allowsHitTesting(viewModel.selectedTab == 0)
                    .zIndex(viewModel.selectedTab == 0 ? 1 : 0)
                }

                if visitedTabs.contains(1) || viewModel.selectedTab == 1 {
                    withCompactTabBarClearance(
                        DownloadsView(viewModel: viewModel, libraryStore: viewModel.libraryStore)
                    )
                    .opacity(viewModel.selectedTab == 1 ? 1 : 0)
                    .allowsHitTesting(viewModel.selectedTab == 1)
                    .zIndex(viewModel.selectedTab == 1 ? 1 : 0)
                }

                if visitedTabs.contains(2) || viewModel.selectedTab == 2 {
                    LIDPlayerLibraryView(
                        baseDirectory: viewModel.downloadsDirectoryURL,
                        knownTransfers: viewModel.unifiedTransfers,
                        isTabBarCollapsed: $isNonBrowserTabBarCollapsed,
                        bottomMenuClearance: 76
                    )
                    .opacity(viewModel.selectedTab == 2 ? 1 : 0)
                    .allowsHitTesting(viewModel.selectedTab == 2)
                    .zIndex(viewModel.selectedTab == 2 ? 1 : 0)
                }

                if visitedTabs.contains(3) || viewModel.selectedTab == 3 {
                    SettingsView(
                        viewModel: viewModel,
                        isTabBarCollapsed: $isNonBrowserTabBarCollapsed,
                        bottomMenuClearance: 76
                    )
                    .opacity(viewModel.selectedTab == 3 ? 1 : 0)
                    .allowsHitTesting(viewModel.selectedTab == 3)
                    .zIndex(viewModel.selectedTab == 3 ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simultaneousGesture(
                DragGesture(minimumDistance: 14, coordinateSpace: .local)
                    .onChanged { value in
                        guard viewModel.selectedTab != 0 else { return }
                        if let nextCollapsed = AppTabBarScrollPolicy.collapsedState(
                            deltaX: Double(value.translation.width),
                            deltaY: Double(value.translation.height),
                            currentlyCollapsed: isNonBrowserTabBarCollapsed
                        ) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isNonBrowserTabBarCollapsed = nextCollapsed
                            }
                        }
                    }
            )
            .onChange(of: viewModel.selectedTab) { _ in
                if isNonBrowserTabBarCollapsed {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isNonBrowserTabBarCollapsed = false
                    }
                }
            }

            if !isCompactTabBarHidden {
                modernBottomTabBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isCompactTabBarHidden)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("LIDNavigateBrowserToURL"))) { _ in
            if viewModel.selectedTab != 0 {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    viewModel.selectedTab = 0
                }
            }
        }
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.easeOut(duration: 0.18)) {
                isKeyboardVisible = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.18)) {
                isKeyboardVisible = false
            }
        }
        #endif
    }

    private struct AppTabDescriptor {
        let index: Int
        let title: String
        let icon: String
        let activeIcon: String
        let badgeCount: Int
        let badgeColor: Color
    }

    private var tabItems: [AppTabDescriptor] {
        let dlBadgeCount = activeDownloadCount > 0 ? activeDownloadCount : failedDownloadCount
        let dlBadgeColor: Color = activeDownloadCount > 0 ? .blue : .red
        return [
            AppTabDescriptor(
                index: 0,
                title: L10n.tr("Browser", comment: "Main tab title"),
                icon: "safari",
                activeIcon: "safari.fill",
                badgeCount: 0,
                badgeColor: .blue
            ),
            AppTabDescriptor(
                index: 1,
                title: L10n.tr("Downloads", comment: "Main tab title"),
                icon: "arrow.down.circle",
                activeIcon: "arrow.down.circle.fill",
                badgeCount: dlBadgeCount,
                badgeColor: dlBadgeColor
            ),
            AppTabDescriptor(
                index: 2,
                title: L10n.tr("Files", comment: "Main tab title"),
                icon: "folder",
                activeIcon: "folder.fill",
                badgeCount: 0,
                badgeColor: .blue
            ),
            AppTabDescriptor(
                index: 3,
                title: L10n.tr("Settings", comment: "Main tab title"),
                icon: "gearshape",
                activeIcon: "gearshape.fill",
                badgeCount: 0,
                badgeColor: .blue
            )
        ]
    }

    private var modernBottomTabBar: some View {
        let count = max(1, tabItems.count)
        let slotWidth = tabBarWidth > 0 ? (tabBarWidth / CGFloat(count)) : 0
        let activeHighlightIndex = lastScrubbedIndex ?? viewModel.selectedTab

        return HStack(spacing: 4) {
            ForEach(tabItems, id: \.index) { item in
                let isSelected = activeHighlightIndex == item.index
                let isLensFocused = isScrubbingTabBar && lastScrubbedIndex == item.index

                VStack(spacing: 3) {
                    Image(systemName: isSelected ? item.activeIcon : item.icon)
                        .scaledFont(size: 19, weight: isSelected ? .semibold : .medium)
                        .foregroundColor(isSelected ? .accentColor : .primary)
                        .frame(height: 22)
                        .overlay(alignment: .topTrailing) {
                            if item.badgeCount > 0 {
                                Text(item.badgeCount > 99 ? "99+" : "\(item.badgeCount)")
                                    .scaledFont(size: 9, weight: .bold)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, item.badgeCount > 9 ? 5 : 0)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .background(Capsule().fill(item.badgeColor))
                                    .offset(x: 11, y: -4)
                            }
                        }

                    Text(item.title)
                        .scaledFont(size: 10, weight: isSelected ? .bold : .semibold)
                        .foregroundColor(isSelected ? .accentColor : .primary)
                        .lineLimit(1)
                }
                .scaleEffect(isLensFocused ? 1.12 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isLensFocused)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background {
                    if !isScrubbingTabBar && isSelected {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                            .matchedGeometryEffect(id: "activeTabPill", in: tabPillNamespace)
                    }
                }
                .contentShape(Capsule())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(item.badgeCount > 0 ? "\(item.title), \(item.badgeCount)" : item.title)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { tabBarWidth = geo.size.width }
                    .onChange(of: geo.size.width) { newWidth in
                        tabBarWidth = newWidth
                    }
            }
        )
        .overlay(alignment: .leading) {
            if isScrubbingTabBar, let scrubX = scrubLocationX, slotWidth > 0 {
                let lensWidth = slotWidth + 10
                let clampedCenter = min(max(scrubX, lensWidth / 2 - 4), tabBarWidth - lensWidth / 2 + 4)
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.38), Color.white.opacity(0.06), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.45), lineWidth: 1)
                    )
                    .frame(width: lensWidth, height: 54)
                    .shadow(color: Color.black.opacity(0.25), radius: 12, x: 0, y: 4)
                    .offset(x: clampedCenter - lensWidth / 2)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard tabBarWidth > 0 else { return }
                    let x = min(max(value.location.x, 0), tabBarWidth - 1)
                    let idx = min(count - 1, max(0, Int(x / (tabBarWidth / CGFloat(count)))))
                    let moved = hypot(value.translation.width, value.translation.height) > 5

                    if moved || isScrubbingTabBar {
                        if !isScrubbingTabBar {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                isScrubbingTabBar = true
                            }
                            #if canImport(UIKit)
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            #endif
                        }
                        scrubLocationX = x
                        if lastScrubbedIndex != idx {
                            lastScrubbedIndex = idx
                            #if canImport(UIKit)
                            UISelectionFeedbackGenerator().selectionChanged()
                            #endif
                            if viewModel.selectedTab != idx {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    viewModel.selectedTab = idx
                                }
                            }
                        }
                    }
                }
                .onEnded { value in
                    let wasScrubbing = isScrubbingTabBar
                    let width = max(1, tabBarWidth)
                    let x = min(max(value.location.x, 0), width - 1)
                    let idx = min(count - 1, max(0, Int(x / (width / CGFloat(count)))))

                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        isScrubbingTabBar = false
                        scrubLocationX = nil
                        lastScrubbedIndex = nil
                    }

                    if !wasScrubbing {
                        handleTabTap(idx)
                    } else if viewModel.selectedTab != idx {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                            viewModel.selectedTab = idx
                        }
                    }
                }
        )
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func handleTabTap(_ index: Int) {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif

        if viewModel.selectedTab == index {
            // WhatsApp / Telegram / YouTube behavior when tapping the active tab:
            // Reset filter / expand collapsed browser bar
            switch index {
            case 0:
                NotificationCenter.default.post(name: .sdeBrowserTabRetapped, object: nil)
            case 1:
                viewModel.selectedFilter = .all
            default:
                break
            }
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                viewModel.selectedTab = index
            }
        }
    }
}

public extension View {
    /// Applies `.navigationViewStyle(.stack)` on iOS so sheets and root views never split unexpectedly.
    @ViewBuilder
    func modernStackNavigation() -> some View {
        #if os(iOS)
        self.navigationViewStyle(.stack)
        #else
        self
        #endif
    }

    /// Uses native iOS 16+ medium/large sheet detents with a visible drag indicator while preserving iOS 15 compatibility.
    @ViewBuilder
    func modernSheetDetents() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
#endif

public enum AppTabBarScrollPolicy {
    /// Returns the target collapsed state when a predominantly vertical drag crosses the hide/show threshold, or `nil` if unchanged.
    public static func collapsedState(
        deltaX: Double,
        deltaY: Double,
        currentlyCollapsed: Bool
    ) -> Bool? {
        guard abs(deltaY) > abs(deltaX) * 1.3 else { return nil }
        if deltaY < -24 && !currentlyCollapsed {
            return true
        }
        if deltaY > 20 && currentlyCollapsed {
            return false
        }
        return nil
    }
}
