import Foundation

/// State that is safe to keep when a browser tab is not currently visible.
/// The WebKit view that owns the actual navigation history is managed by the
/// browser UI layer; this value carries the state needed by the tab overview
/// and by the active-tab presentation.
public struct BrowserTabState: Identifiable, Equatable, Sendable, Codable {
    public static var defaultDesktopUserAgent: String { BrowserUserAgentHelper.desktopSafariUserAgent }
    public static var defaultMobileUserAgent: String { BrowserUserAgentHelper.mobileSafariUserAgent }

    public let id: UUID
    public var url: URL?
    public var title: String
    public var isLoading: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var estimatedProgress: Double
    public var isDesktopMode: Bool
    public var isIncognito: Bool
    public var createdAt: Date
    public var previewUpdatedAt: Date?
    public var groupID: UUID?
    public var customTitle: String?
    public var interactionStateData: Data?
    public var pdfDocumentURL: URL?
    public var pdfTitle: String?
    public var pdfCurrentPage: Int?
    public var pdfZoomScale: Double?
    public var pdfLibraryEntryID: UUID?
    public var parentTabID: UUID?
    /// Per-tab, per-domain manual shield overrides (persisted with session for normal tabs,
    /// temporary for incognito tabs, and removed automatically when the tab is closed).
    public var shieldDisabledDomains: Set<String>

    public var isPDFTab: Bool { pdfDocumentURL != nil }
    public var resolvedPDFPage: Int { max(1, pdfCurrentPage ?? 1) }

    /// True when the tab has no webpage URL, no PDF document, no browsing history,
    /// and no saved interaction state — determined purely by content/navigation state,
    /// never by title (so a webpage manually renamed to "New Tab" is preserved).
    public var isEmptyTab: Bool {
        if isPDFTab { return false }
        if canGoBack || canGoForward { return false }
        if let data = interactionStateData, !data.isEmpty { return false }
        guard let url else { return true }
        let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw.isEmpty || raw == "about:blank"
    }

    public init(
        id: UUID = UUID(),
        url: URL? = nil,
        title: String? = nil,
        isLoading: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        estimatedProgress: Double = 0,
        isDesktopMode: Bool = false,
        isIncognito: Bool = false,
        createdAt: Date = Date(),
        previewUpdatedAt: Date? = nil,
        groupID: UUID? = nil,
        customTitle: String? = nil,
        interactionStateData: Data? = nil,
        pdfDocumentURL: URL? = nil,
        pdfTitle: String? = nil,
        pdfCurrentPage: Int? = nil,
        pdfZoomScale: Double? = nil,
        pdfLibraryEntryID: UUID? = nil,
        parentTabID: UUID? = nil,
        shieldDisabledDomains: Set<String> = []
    ) {
        self.id = id
        self.url = url
        self.title = title ?? (isIncognito ? "Private Tab" : "New Tab")
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.estimatedProgress = estimatedProgress
        self.isDesktopMode = isDesktopMode
        self.isIncognito = isIncognito
        self.createdAt = createdAt
        self.previewUpdatedAt = previewUpdatedAt
        self.groupID = groupID
        self.customTitle = customTitle
        self.interactionStateData = interactionStateData
        self.pdfDocumentURL = pdfDocumentURL
        self.pdfTitle = pdfTitle
        self.pdfCurrentPage = pdfCurrentPage.map { max(1, $0) }
        self.pdfZoomScale = pdfZoomScale
        self.pdfLibraryEntryID = pdfLibraryEntryID
        self.parentTabID = parentTabID
        self.shieldDisabledDomains = shieldDisabledDomains
    }

    private enum CodingKeys: String, CodingKey {
        case id, url, title, isLoading, canGoBack, canGoForward, estimatedProgress
        case isDesktopMode, isIncognito, createdAt, previewUpdatedAt, groupID
        case customTitle, interactionStateData, pdfDocumentURL, pdfTitle
        case pdfCurrentPage, pdfZoomScale, pdfLibraryEntryID, parentTabID
        case shieldDisabledDomains
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        url = try c.decodeIfPresent(URL.self, forKey: .url)
        title = try c.decode(String.self, forKey: .title)
        isLoading = try c.decode(Bool.self, forKey: .isLoading)
        canGoBack = try c.decode(Bool.self, forKey: .canGoBack)
        canGoForward = try c.decode(Bool.self, forKey: .canGoForward)
        estimatedProgress = try c.decode(Double.self, forKey: .estimatedProgress)
        isDesktopMode = try c.decode(Bool.self, forKey: .isDesktopMode)
        isIncognito = try c.decode(Bool.self, forKey: .isIncognito)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        previewUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .previewUpdatedAt)
        groupID = try c.decodeIfPresent(UUID.self, forKey: .groupID)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        interactionStateData = try c.decodeIfPresent(Data.self, forKey: .interactionStateData)
        pdfDocumentURL = try c.decodeIfPresent(URL.self, forKey: .pdfDocumentURL)
        pdfTitle = try c.decodeIfPresent(String.self, forKey: .pdfTitle)
        pdfCurrentPage = try c.decodeIfPresent(Int.self, forKey: .pdfCurrentPage)
        pdfZoomScale = try c.decodeIfPresent(Double.self, forKey: .pdfZoomScale)
        pdfLibraryEntryID = try c.decodeIfPresent(UUID.self, forKey: .pdfLibraryEntryID)
        parentTabID = try c.decodeIfPresent(UUID.self, forKey: .parentTabID)
        // Backward compatibility: existing saved tabs without overrides default to shields ON.
        shieldDisabledDomains = try c.decodeIfPresent(Set<String>.self, forKey: .shieldDisabledDomains) ?? []
    }

    public var displayName: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let pdfTitle = pdfTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pdfTitle.isEmpty {
            return pdfTitle
        }
        if let pdfURL = pdfDocumentURL {
            return pdfURL.lastPathComponent
        }
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           title != "New Tab", title != "Private Tab" {
            return title
        }
        if let host = url?.host, !host.isEmpty {
            return host
        }
        return isIncognito ? "Private Tab" : "New Tab"
    }
}

/// A logical group of browser tabs created by dragging tabs together or via the group menu.
public struct BrowserTabGroup: Identifiable, Equatable, Sendable, Codable {
    public let id: UUID
    public var title: String
    public var colorName: String
    public var isCollapsed: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        colorName: String = "blue",
        isCollapsed: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.colorName = colorName
        self.isCollapsed = isCollapsed
        self.createdAt = createdAt
    }
}

public struct BrowserClosedTabSnapshot: Equatable, Sendable, Identifiable {
    public var id: UUID { tab.id }
    public let tab: BrowserTabState
    public let originalPosition: Int
    public let group: BrowserTabGroup?
    public let wasActive: Bool

    public init(
        tab: BrowserTabState,
        originalPosition: Int,
        group: BrowserTabGroup?,
        wasActive: Bool
    ) {
        self.tab = tab
        self.originalPosition = originalPosition
        self.group = group
        self.wasActive = wasActive
    }
}

/// Retains tab-scoped resource discovery, variant stream items, and selections
/// so that switching tabs preserves each tab's individual resource inspector state.
public struct BrowserTabResourceState: Sendable, Equatable {
    public var discoveredResources: [WebpageResource]
    public var variantStreamItems: [String: HLSVariantStreamItem]
    public var selectedResourceIDs: Set<String>
    public var sortOption: ResourceSortOption
    public var sortDirection: SortDirection
    public var groupingOption: ResourceGroupingOption

    public init(
        discoveredResources: [WebpageResource] = [],
        variantStreamItems: [String: HLSVariantStreamItem] = [:],
        selectedResourceIDs: Set<String> = [],
        sortOption: ResourceSortOption = .newest,
        sortDirection: SortDirection = .descending,
        groupingOption: ResourceGroupingOption = .none
    ) {
        self.discoveredResources = discoveredResources
        self.variantStreamItems = variantStreamItems
        self.selectedResourceIDs = selectedResourceIDs
        self.sortOption = sortOption
        self.sortDirection = sortDirection
        self.groupingOption = groupingOption
    }
}

/// Pure tab-selection state. It deliberately has no download or WebKit
/// responsibilities, so closing a tab cannot cancel managed downloads.
public struct BrowserTabManager: Sendable, Equatable {
    public private(set) var tabs: [BrowserTabState]
    public private(set) var groups: [BrowserTabGroup]
    public private(set) var activeTabID: UUID?

    public init(initialTab: BrowserTabState = BrowserTabState()) {
        self.tabs = [initialTab]
        self.groups = []
        self.activeTabID = initialTab.id
    }

    public init(tabs: [BrowserTabState], groups: [BrowserTabGroup] = [], activeTabID: UUID? = nil) {
        self.tabs = tabs.isEmpty ? [BrowserTabState()] : tabs
        self.groups = groups
        if let activeTabID, self.tabs.contains(where: { $0.id == activeTabID }) {
            self.activeTabID = activeTabID
        } else {
            self.activeTabID = self.tabs.first?.id
        }
    }

    public var activeTab: BrowserTabState? {
        guard let activeTabID else { return nil }
        return tabs.first(where: { $0.id == activeTabID })
    }

    @discardableResult
    public mutating func createTab(
        select: Bool = true,
        isIncognito: Bool = false,
        isDesktopMode: Bool = false,
        groupID: UUID? = nil,
        afterTabID: UUID? = nil
    ) -> UUID {
        let tab = BrowserTabState(
            isDesktopMode: isDesktopMode,
            isIncognito: isIncognito,
            groupID: groupID
        )
        if let afterTabID,
           let sourceIndex = tabs.firstIndex(where: { $0.id == afterTabID }) {
            tabs.insert(tab, at: sourceIndex + 1)
        } else {
            tabs.append(tab)
        }
        if select || activeTabID == nil {
            activeTabID = tab.id
        }
        return tab.id
    }

    @discardableResult
    public mutating func selectTab(_ id: UUID) -> Bool {
        guard tabs.contains(where: { $0.id == id }) else { return false }
        activeTabID = id
        return true
    }

    public func tab(withID id: UUID) -> BrowserTabState? {
        tabs.first(where: { $0.id == id })
    }

    @discardableResult
    public mutating func restoreTab(_ snapshot: BrowserClosedTabSnapshot, select: Bool = false) -> Bool {
        guard !tabs.contains(where: { $0.id == snapshot.tab.id }) else { return false }
        if let group = snapshot.group, !groups.contains(where: { $0.id == group.id }) {
            groups.append(group)
        }

        let insertionIndex = min(max(snapshot.originalPosition, 0), tabs.count)
        tabs.insert(snapshot.tab, at: insertionIndex)
        if select || activeTabID == nil {
            activeTabID = snapshot.tab.id
        }
        return true
    }

    @discardableResult
    public mutating func updateTab(_ state: BrowserTabState) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == state.id }) else { return false }
        tabs[index] = state
        return true
    }

    // MARK: - Tab Renaming

    @discardableResult
    public mutating func renameTab(_ id: UUID, newTitle: String?) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[index].customTitle = (trimmed?.isEmpty == false) ? trimmed : nil
        return true
    }

    // MARK: - Tab Grouping

    @discardableResult
    public mutating func createGroup(
        title: String,
        colorName: String = "blue",
        tabIDs: [UUID] = []
    ) -> BrowserTabGroup {
        let group = BrowserTabGroup(title: title, colorName: colorName)
        groups.append(group)
        for tabID in tabIDs {
            if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
                let oldGroupID = tabs[idx].groupID
                tabs[idx].groupID = group.id
                if let oldGroupID, oldGroupID != group.id {
                    cleanEmptyGroupIfNecessary(oldGroupID)
                }
            }
        }
        return group
    }

    @discardableResult
    public mutating func renameGroup(_ id: UUID, newTitle: String) -> Bool {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            groups[index].title = trimmed
        }
        return true
    }

    public mutating func deleteGroup(_ id: UUID, closeContainedTabs: Bool = false) {
        if closeContainedTabs {
            let tabIDsToClose = tabs.filter { $0.groupID == id }.map(\.id)
            for tabID in tabIDsToClose {
                _ = closeTab(tabID)
            }
        } else {
            for i in tabs.indices where tabs[i].groupID == id {
                tabs[i].groupID = nil
            }
        }
        groups.removeAll { $0.id == id }
    }

    @discardableResult
    public mutating func addTabToGroup(tabID: UUID, groupID: UUID) -> Bool {
        guard groups.contains(where: { $0.id == groupID }),
              let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let oldGroupID = tabs[tabIndex].groupID
        tabs[tabIndex].groupID = groupID
        if let oldGroupID, oldGroupID != groupID {
            cleanEmptyGroupIfNecessary(oldGroupID)
        }
        return true
    }

    @discardableResult
    public mutating func removeTabFromGroup(tabID: UUID) -> Bool {
        guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let oldGroupID = tabs[tabIndex].groupID
        tabs[tabIndex].groupID = nil
        if let oldGroupID {
            cleanEmptyGroupIfNecessary(oldGroupID)
        }
        return true
    }

    /// Drag and drop tab to group tabs:
    /// - If targetTab is already in a group, adds sourceTab to that group.
    /// - If targetTab is not grouped but sourceTab is, adds targetTab to source's group.
    /// - If neither is grouped, creates a new group containing both tabs.
    @discardableResult
    public mutating func groupTabs(sourceTabID: UUID, targetTabID: UUID) -> UUID? {
        guard sourceTabID != targetTabID,
              let sourceIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              let targetIndex = tabs.firstIndex(where: { $0.id == targetTabID }) else { return nil }

        let targetTab = tabs[targetIndex]
        let sourceTab = tabs[sourceIndex]

        if let targetGroupID = targetTab.groupID {
            let oldGroupID = sourceTab.groupID
            tabs[sourceIndex].groupID = targetGroupID
            if let oldGroupID, oldGroupID != targetGroupID {
                cleanEmptyGroupIfNecessary(oldGroupID)
            }
            return targetGroupID
        } else if let sourceGroupID = sourceTab.groupID {
            tabs[targetIndex].groupID = sourceGroupID
            return sourceGroupID
        } else {
            let groupTitle = "\(targetTab.displayName) & \(sourceTab.displayName)"
            let group = createGroup(title: groupTitle, tabIDs: [targetTabID, sourceTabID])
            return group.id
        }
    }

    public mutating func toggleGroupCollapse(_ groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].isCollapsed.toggle()
    }

    public func tabsInGroup(_ groupID: UUID) -> [BrowserTabState] {
        tabs.filter { $0.groupID == groupID }
    }

    public func ungroupedTabs() -> [BrowserTabState] {
        tabs.filter { $0.groupID == nil }
    }

    private mutating func cleanEmptyGroupIfNecessary(_ groupID: UUID) {
        if !tabs.contains(where: { $0.groupID == groupID }) {
            groups.removeAll { $0.id == groupID }
        }
    }

    /// Closes a tab without automatically activating a neighboring tab.
    /// When the active tab is closed, `activeTabID` becomes `nil` so the browser
    /// shows its home screen behind the tab switcher until the user explicitly selects another tab.
    @discardableResult
    public mutating func closeTab(_ id: UUID) -> UUID? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return activeTabID }
        let wasActive = activeTabID == id
        let groupID = tabs[index].groupID
        tabs.remove(at: index)
        if let groupID {
            cleanEmptyGroupIfNecessary(groupID)
        }
        guard wasActive else { return activeTabID }

        activeTabID = nil
        return nil
    }
}

/// Evaluates tab card swipe gestures for dismiss / close actions.
public struct BrowserTabSwipePolicy: Sendable {
    public static let defaultThreshold: Double = 65.0

    public static func shouldClose(translationX: Double, translationY: Double, threshold: Double = defaultThreshold) -> Bool {
        return abs(translationX) > threshold && abs(translationX) > abs(translationY) * 1.75
    }
}

public enum BrowserEdgeGestureAction: Equatable, Sendable {
    case goBack
    case showTabSwitcher
}

/// Accepts only edge-originating horizontal gestures. Middle-of-page drags
/// are intentionally ignored so WebKit retains normal scrolling and controls.
public struct BrowserEdgeGesturePolicy: Sendable, Equatable {
    public var activationWidth: Double
    public var minimumTranslation: Double

    public init(activationWidth: Double = 32, minimumTranslation: Double = 60) {
        self.activationWidth = max(1, activationWidth)
        self.minimumTranslation = max(1, minimumTranslation)
    }

    public func action(
        startX: Double,
        translationX: Double,
        containerWidth: Double,
        canGoBack: Bool,
        modalPresented: Bool
    ) -> BrowserEdgeGestureAction? {
        guard !modalPresented,
              containerWidth > 0,
              startX >= 0,
              startX <= containerWidth else { return nil }

        let startedAtLeftEdge = startX <= activationWidth
        let startedAtRightEdge = startX >= containerWidth - activationWidth

        if startedAtLeftEdge,
           translationX >= minimumTranslation,
           canGoBack {
            return .goBack
        }
        if startedAtRightEdge,
           translationX <= -minimumTranslation {
            return .showTabSwitcher
        }
        return nil
    }
}
