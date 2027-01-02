#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif


public struct BrowserExternalAppLink: Identifiable, Equatable {
    public let id: String
    public let url: URL
    public let webURL: URL?
    public let serviceName: String

    public init(url: URL, webURL: URL? = nil, serviceName: String) {
        self.id = url.absoluteString
        self.url = url
        self.webURL = webURL
        self.serviceName = serviceName
    }
}

// MARK: - Browser View Model

/// Manages navigation state and coordinates actions between SwiftUI and WKWebView.
@MainActor
public final class BrowserViewModel: NSObject, ObservableObject {
    @Published public var urlInputText: String = ""
    @Published public var currentURL: URL? = nil
    @Published public var pageTitle: String = ""
    @Published public var canGoBack: Bool = false
    @Published public var canGoForward: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var estimatedProgress: Double = 0.0
    @Published public var errorMessage: String? = nil
    @Published public var selectedSearchEngine: BrowserSearchEngine = .duckDuckGo
    @Published public var activeSearchEngineID: String = BrowserSearchEngine.duckDuckGo.rawValue
    @Published public var customSearchEngines: [CustomSearchEngine] = []
    @Published public var isShowingSearchEngineManager: Bool = false
    @Published public var isResourceGrabberEnabled: Bool = true
    @Published public var quickAccessShortcuts: [QuickAccessShortcut] = []
    public let quickAccessStore: QuickAccessStore
    public let bookmarkStore: BrowserBookmarkStore
    public let historyStore: BrowserHistoryStore
    public let sitePermissionsStore: BrowserSitePermissionsStore
    public let faviconService: FaviconService
    public let tabPreviewCache: BrowserTabPreviewCache
    public let certificateDecisionStore: BrowserCertificateDecisionStore
    public let contentBlocker: BrowserContentBlocker
    public let permissionCoordinator: BrowserPermissionCoordinator
    public let promptHandler: BrowserPromptHandler
    public let authenticationHandler: BrowserAuthenticationHandler
    public let passwordManager: BrowserPasswordManager
    public let autoFillCoordinator: BrowserAutoFillCoordinator
    public let formAutofillManager: BrowserFormAutofillManager
    public let translationManager: BrowserTranslationManager
    public let readingListManager: BrowserReadingListManager
    public let qrScannerManager: BrowserQRScannerManager
    public let pdfExportManager: BrowserPDFExportManager
    public let diagnosticLogger: BrowserDiagnosticLogger
    public let liveStreamRecorder: LiveStreamRecorder
    public let streamManifestExpander: StreamManifestResourceExpander
    @Published public private(set) var tabs: [BrowserTabState] = []
    @Published public private(set) var groups: [BrowserTabGroup] = []
    @Published public private(set) var activeTabID: UUID?
    @Published public var isShowingTabSwitcher: Bool = false
    @Published public private(set) var pendingUndoTab: BrowserClosedTabSnapshot?
    @Published public private(set) var recoverableBulkClosedTabOperations: [[BrowserClosedTabSnapshot]] = []
    @Published public var isShowingBookmarksAndHistory: Bool = false
    @Published public var isShowingPasswordVault: Bool = false
    @Published public var isShowingPasswordGeneratorSheet: Bool = false
    @Published public var isShowingFormAutofillSheet: Bool = false
    @Published public var translationPrompt: BrowserTranslationPromptState? = nil
    @Published public var isPageTranslated: Bool = false
    @Published public var isTranslatingPage: Bool = false
    @Published public var translationErrorMessage: String? = nil
    @Published public var isShowingTranslationSettings: Bool = false
    @Published public var isShowingReadingList: Bool = false
    @Published public var readingListToastMessage: String? = nil
    @Published public var readingListDuplicateItem: ReadingListItem? = nil
    @Published public var readingListContinueBanner: ReadingListItem? = nil
    @Published public var isShowingQRScanner: Bool = false
    @Published public var isShowingPDFExportSheet: Bool = false
    @Published public var autoFillMatchedCredentials: [BrowserSavedCredential] = []
    @Published public var detectedFormKind: BrowserDetectedFormKind? = nil
    @Published public var pendingCredentialSave: BrowserPendingCredentialSave? = nil
    @Published public var isToolbarCollapsed: Bool = false
    @Published public var externalAppAlertMessage: String?

    private var pendingUndoExpirationTask: Task<Void, Never>?
    private var challengeActiveTabIDs: Set<UUID> = []
    private var lastSyncedActiveTabID: UUID?
    private var bypassDownloadInterceptionURLs: Set<String> = []

    private static func downloadBypassKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.fragment = nil
        return (components.url?.absoluteString ?? url.absoluteString).lowercased()
    }

    /// Opens a URL from the Universal Download Page inside a new in-app browser tab,
    /// bypassing download interception once so inline-renderable files don't trigger a prompt loop.
    @discardableResult
    public func openPreparedURLInNewTab(_ url: URL) -> UUID {
        bypassDownloadInterceptionURLs.insert(Self.downloadBypassKey(for: url))
        return createNewTab(with: url, isIncognito: isCurrentTabIncognito)
    }

    /// Consumes a one-shot download interception bypass for `url` if present.
    public func consumeDownloadInterceptionBypass(for url: URL) -> Bool {
        bypassDownloadInterceptionURLs.remove(Self.downloadBypassKey(for: url)) != nil
    }

    public func hasDownloadInterceptionBypass(for url: URL) -> Bool {
        bypassDownloadInterceptionURLs.contains(Self.downloadBypassKey(for: url))
    }

    public func markChallengeActive(_ tabID: UUID?) {
        guard let tabID else { return }
        challengeActiveTabIDs.insert(tabID)
    }

    public func clearChallenge(_ tabID: UUID?) {
        guard let tabID else { return }
        challengeActiveTabIDs.remove(tabID)
    }

    public func isChallengeActive(_ tabID: UUID?) -> Bool {
        guard let tabID else { return false }
        return challengeActiveTabIDs.contains(tabID)
    }

    public var hasRecoverableBulkClosedTabs: Bool {
        recoverableBulkClosedTabOperations.contains { !$0.isEmpty }
    }

    public func setToolbarCollapsed(_ collapsed: Bool) {
        let target = collapsed && currentURL != nil && !isShowingFindInPage
        guard isToolbarCollapsed != target else { return }
        isToolbarCollapsed = target
    }

    // Download modal state
    @Published public var isShowingDownloadSheet: Bool = false
    @Published public var previewPlayerSource: IdentifiablePlayerSource? = nil
    @Published public var previewWebItem: DownloadWebPreviewItem? = nil
    @Published public var downloadCandidateURL: URL? = nil
    @Published public var downloadCandidateFilename: String = ""
    @Published public var downloadCandidateRequestContext: BrowserRequestContext? = nil
    @Published public var useBrowserCredentials: Bool = true
    @Published public var downloadCandidateThreads: Int = AppSettings.load().defaultDownloadThreadCount
    @Published public var downloadCandidateSpeedLimitKBps: String = ""
    @Published public var downloadSuccessNotification: String? = nil
    @Published public var activeDownloadCandidate: BrowserMediaCandidate? = nil
    @Published public var activeDownloadResource: WebpageResource? = nil
    @Published public var activeStreamingFilename: String? = nil
    @Published public var resumeTargetTransferID: String? = nil
    @Published public var resumeTargetTransferName: String? = nil
    @Published public var existingTransferWarning: (transferID: String, statusDot: DownloadStatusDot, transferName: String)? = nil
    var activeMSECaptureSuggestedFilename: String? = nil

    /// Count of distinct downloadable media assets detected on the active webpage.
    public var detectedMediaCount: Int {
        var seenKeys = Set<String>()
        var count = 0
        for candidate in mediaCandidates {
            guard candidate.kind != .unknown, candidate.availability != .unsupported else { continue }
            let url = candidate.httpURL ?? URL(string: candidate.rawURL) ?? candidate.url
            let ext = url.pathExtension.lowercased()
            if ext == "ts" || ext == "m4s" { continue }
            if let mime = candidate.mimeType?.lowercased(), mime.contains("mp2t") || mime.contains("iso.segment") { continue }

            let key = url.absoluteString.lowercased()
            if !seenKeys.contains(key) {
                seenKeys.insert(key)
                count += 1
            }
        }
        return count
    }

    // Download detection & interception state (Milestone 7B / 7C)
    @Published public var detectedDownloadURL: URL? = nil
    @Published public var detectedDownloadFilename: String = ""
    @Published public var activeHandoff: BrowserDownloadHandoff? = nil
    public let interceptionManager = BrowserDownloadInterceptionManager()

    // Resource discovery state (Milestone 7D)
    @Published public var isShowingResourceInspector: Bool = false
    @Published public var isScanningResources: Bool = false
    @Published public var resourceSortOption: ResourceSortOption = .newest
    @Published public var resourceSortDirection: SortDirection = .descending
    @Published public var resourceGroupingOption: ResourceGroupingOption = .none
    @Published public var discoveredResources: [WebpageResource] = [] {
        didSet {
            #if !APP_STORE
            if discoveryCoordinator.discoveredResources != discoveredResources {
                discoveryCoordinator.discoveredResources = discoveredResources
            }
            #endif
        }
    }
    @Published public var variantStreamItems: [String: HLSVariantStreamItem] = [:] {
        didSet {
            #if !APP_STORE
            if discoveryCoordinator.variantStreamItems != variantStreamItems {
                discoveryCoordinator.variantStreamItems = variantStreamItems
            }
            #endif
        }
    }
    @Published public var selectedResourceIDs: Set<String> = [] {
        didSet {
            #if !APP_STORE
            if discoveryCoordinator.selectedResourceIDs != selectedResourceIDs {
                discoveryCoordinator.selectedResourceIDs = selectedResourceIDs
            }
            #endif
        }
    }
    @Published public var resourceScanError: String? = nil
    @Published public private(set) var mediaCandidates: [BrowserMediaCandidate] = []

    public func mediaCandidates(for tabID: UUID, documentID: String? = nil) -> [BrowserMediaCandidate] {
        #if !APP_STORE
        return discoveryCoordinator.mediaCandidates(for: tabID, documentID: documentID)
        #else
        return []
        #endif
    }
    public func setMediaCandidatesForTesting(_ candidates: [BrowserMediaCandidate]) {
        self.mediaCandidates = candidates
    }
    #if !APP_STORE
    public let mediaDiscoveryBridge = BrowserMediaDiscoveryBridge()
    public let discoveryCoordinator: BrowserResourceDiscoveryCoordinator
    #endif

    /// Returns discovered resources for the active tab sorted by the specified or active sort option.
    public func sortedDiscoveredResources(
        by sortOption: ResourceSortOption? = nil,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [WebpageResource] {
        #if !APP_STORE
        return BrowserResourceOrganizer.sortedDiscoveredResources(
            in: discoveredResources,
            sortOption: sortOption ?? resourceSortOption,
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText,
            variantMetadataMap: variantStreamItems
        )
        #else
        return []
        #endif
    }

    /// Returns media candidates for the active tab sorted by the specified or active sort option.
    public func sortedMediaCandidates(
        by sortOption: ResourceSortOption? = nil,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [BrowserMediaCandidate] {
        #if !APP_STORE
        return BrowserResourceOrganizer.sortedMediaCandidates(
            in: discoveredResources,
            fallbackCandidates: mediaCandidates,
            sortOption: sortOption ?? resourceSortOption,
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText,
            variantMetadataMap: variantStreamItems
        )
        #else
        return []
        #endif
    }

    /// Groups discovered resources by domain according to the specified or active sort/grouping criteria.
    public func groupedDiscoveredResourcesByDomain(
        by sortOption: ResourceSortOption? = nil,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [(domain: String, resources: [WebpageResource])] {
        let sorted = sortedDiscoveredResources(
            by: sortOption,
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText
        )
        return WebpageResource.groupedByDomain(sorted)
    }

    /// Groups discovered resources by category (WebpageResourceType).
    public func groupedDiscoveredResourcesByCategory(
        by sortOption: ResourceSortOption? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [(category: WebpageResourceType, resources: [WebpageResource])] {
        let sorted = sortedDiscoveredResources(
            by: sortOption,
            selectedCategory: nil,
            showsAllResources: showsAllResources,
            searchText: searchText
        )
        return WebpageResource.groupedByCategory(sorted)
    }

    /// Groups media candidates by domain according to the specified or active sort/grouping criteria.
    public func groupedMediaCandidatesByDomain(
        by sortOption: ResourceSortOption? = nil,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [(domain: String, candidates: [BrowserMediaCandidate])] {
        let sorted = sortedMediaCandidates(
            by: sortOption,
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText
        )
        return WebpageResource.groupedByDomain(sorted).map { (domain: $0.domain, candidates: $0.resources) }
    }

    /// Groups media candidates by category (WebpageResourceType).
    public func groupedMediaCandidatesByCategory(
        by sortOption: ResourceSortOption? = nil,
        showsAllResources: Bool = false,
        searchText: String = ""
    ) -> [(category: WebpageResourceType, candidates: [BrowserMediaCandidate])] {
        let sorted = sortedMediaCandidates(
            by: sortOption,
            selectedCategory: nil,
            showsAllResources: showsAllResources,
            searchText: searchText
        )
        return WebpageResource.groupedByCategory(sorted).map { (category: $0.category, candidates: $0.resources) }
    }

    // Tab-scoped media grabber candidate & variant caches (delegated to discoveryCoordinator)
    #if !APP_STORE
    public var tabResourceStates: [UUID: BrowserTabResourceState] {
        get { discoveryCoordinator.tabResourceStates }
        set { discoveryCoordinator.tabResourceStates = newValue }
    }
    public var tabDiscoveredResources: [UUID: [WebpageResource]] {
        get { discoveryCoordinator.tabDiscoveredResources }
        set {
            discoveryCoordinator.tabDiscoveredResources = newValue
            if let active = activeTabID, let current = newValue[active] {
                discoveredResources = current
                discoveryCoordinator.discoveredResources = current
            }
        }
    }
    public var tabVariantStreamItems: [UUID: [String: HLSVariantStreamItem]] {
        get { discoveryCoordinator.tabVariantStreamItems }
        set {
            discoveryCoordinator.tabVariantStreamItems = newValue
            if let active = activeTabID, let current = newValue[active] {
                variantStreamItems = current
                discoveryCoordinator.variantStreamItems = current
            }
        }
    }
    public var tabSelectedResourceIDs: [UUID: Set<String>] {
        get { discoveryCoordinator.tabSelectedResourceIDs }
        set {
            discoveryCoordinator.tabSelectedResourceIDs = newValue
            if let active = activeTabID, let current = newValue[active] {
                selectedResourceIDs = current
                discoveryCoordinator.selectedResourceIDs = current
            }
        }
    }
    #else
    public var tabResourceStates: [UUID: BrowserTabResourceState] {
        get { [:] }
        set {}
    }
    public var tabDiscoveredResources: [UUID: [WebpageResource]] {
        get { [:] }
        set {}
    }
    public var tabVariantStreamItems: [UUID: [String: HLSVariantStreamItem]] {
        get { [:] }
        set {}
    }
    public var tabSelectedResourceIDs: [UUID: Set<String>] {
        get { [:] }
        set {}
    }
    #endif

    /// Persists the active tab's resource inspector state into its tab-scoped caches.
    public func saveActiveTabResourceState() {
        #if !APP_STORE
        guard let current = activeTabID else { return }
        discoveryCoordinator.discoveredResources = discoveredResources
        discoveryCoordinator.variantStreamItems = variantStreamItems
        discoveryCoordinator.selectedResourceIDs = selectedResourceIDs
        discoveryCoordinator.saveTabState(
            for: current,
            sortOption: resourceSortOption,
            sortDirection: resourceSortDirection,
            groupingOption: resourceGroupingOption
        )
        #endif
    }

    /// Restores a given tab's resource inspector state into the published properties.
    public func restoreTabResourceState(for tabID: UUID?) {
        #if !APP_STORE
        let restored = discoveryCoordinator.restoreTabState(for: tabID)
        discoveredResources = restored.resources
        variantStreamItems = restored.variants
        selectedResourceIDs = restored.selections
        if tabID != nil {
            resourceSortOption = restored.sort
            resourceSortDirection = restored.sortDirection
            resourceGroupingOption = restored.group
        }
        #endif
    }

    /// Returns the comprehensive tab-scoped resource state for a given tab (or the active tab).
    public func resourceState(for tabID: UUID? = nil) -> BrowserTabResourceState {
        #if !APP_STORE
        return discoveryCoordinator.resourceState(
            for: tabID,
            activeTabID: activeTabID,
            sortOption: resourceSortOption,
            sortDirection: resourceSortDirection,
            groupingOption: resourceGroupingOption
        )
        #else
        return BrowserTabResourceState()
        #endif
    }

#if !APP_STORE
    /// Returns discovered resources for a specific tab without requiring a tab switch.
    public func discoveredResources(for tabID: UUID? = nil) -> [WebpageResource] {
        discoveryCoordinator.discoveredResources(for: tabID, activeTabID: activeTabID)
    }

    /// Returns variant stream items for a specific tab without requiring a tab switch.
    public func variantStreamItems(for tabID: UUID? = nil) -> [String: HLSVariantStreamItem] {
        discoveryCoordinator.variantStreamItems(for: tabID, activeTabID: activeTabID)
    }

    /// Returns selected resource IDs for a specific tab without requiring a tab switch.
    public func selectedResourceIDs(for tabID: UUID? = nil) -> Set<String> {
        discoveryCoordinator.selectedResourceIDs(for: tabID, activeTabID: activeTabID)
    }

    /// Checks if a resource ID is selected in the given tab (or active tab).
    public func isResourceSelected(_ id: String, tabID: UUID? = nil) -> Bool {
        discoveryCoordinator.isResourceSelected(id, tabID: tabID, activeTabID: activeTabID)
    }

    /// Toggles resource selection for the given tab (or active tab).
    public func toggleResourceSelection(_ id: String, tabID: UUID? = nil) {
        discoveryCoordinator.toggleResourceSelection(id, tabID: tabID, activeTabID: activeTabID)
        selectedResourceIDs = discoveryCoordinator.selectedResourceIDs
    }

    /// Selects a resource ID for the given tab (or active tab).
    public func selectResource(_ id: String, tabID: UUID? = nil) {
        discoveryCoordinator.selectResource(id, tabID: tabID, activeTabID: activeTabID)
        selectedResourceIDs = discoveryCoordinator.selectedResourceIDs
    }

    /// Explicitly updates discovered resources for a specific tab (or active tab).
    public func setDiscoveredResources(_ resources: [WebpageResource], for tabID: UUID? = nil) {
        discoveryCoordinator.setDiscoveredResources(resources, for: tabID, activeTabID: activeTabID)
        discoveredResources = discoveryCoordinator.discoveredResources
    }

    /// Explicitly updates variant stream items for a specific tab (or active tab).
    public func setVariantStreamItems(_ items: [HLSVariantStreamItem], for tabID: UUID? = nil) {
        discoveryCoordinator.setVariantStreamItems(items, for: tabID, activeTabID: activeTabID)
        variantStreamItems = discoveryCoordinator.variantStreamItems
    }

    /// Deselects a resource ID for the given tab (or active tab).
    public func deselectResource(_ id: String, tabID: UUID? = nil) {
        discoveryCoordinator.deselectResource(id, tabID: tabID, activeTabID: activeTabID)
        selectedResourceIDs = discoveryCoordinator.selectedResourceIDs
    }

    /// Selects all discovered resources for the given tab (or active tab).
    public func selectAllResources(tabID: UUID? = nil) {
        discoveryCoordinator.selectAllResources(tabID: tabID, activeTabID: activeTabID)
        selectedResourceIDs = discoveryCoordinator.selectedResourceIDs
    }

    /// Deselects all resources for the given tab (or active tab).
    public func deselectAllResources(tabID: UUID? = nil) {
        discoveryCoordinator.deselectAllResources(tabID: tabID, activeTabID: activeTabID)
        selectedResourceIDs = discoveryCoordinator.selectedResourceIDs
    }

    /// Cancels all in-flight media probe and manifest expansion tasks associated with a tab.
    public func cancelInFlightProbes(for tabID: UUID) {
        discoveryCoordinator.cancelInFlightProbes(for: tabID)
    }

#else
    public func discoveredResources(for tabID: UUID? = nil) -> [WebpageResource] { [] }
    public func variantStreamItems(for tabID: UUID? = nil) -> [String: HLSVariantStreamItem] { [:] }
    public func selectedResourceIDs(for tabID: UUID? = nil) -> Set<String> { [] }
    public func isResourceSelected(_ id: String, tabID: UUID? = nil) -> Bool { false }
    public func toggleResourceSelection(_ id: String, tabID: UUID? = nil) {}
    public func selectResource(_ id: String, tabID: UUID? = nil) {}
    public func setDiscoveredResources(_ resources: [WebpageResource], for tabID: UUID? = nil) {}
    public func setVariantStreamItems(_ items: [HLSVariantStreamItem], for tabID: UUID? = nil) {}
    public func deselectResource(_ id: String, tabID: UUID? = nil) {}
    public func selectAllResources(tabID: UUID? = nil) {}
    public func deselectAllResources(tabID: UUID? = nil) {}
    public func cancelInFlightProbes(for tabID: UUID) {}
#endif

        // Streaming proposal/execution state. The orchestrator remains the only
    // owner of transfer execution; the browser owns confirmation presentation.
    @Published public var streamingProposal: StreamingTransferProposal? = nil
    @Published public var isPreparingStreaming: Bool = false
    @Published public var isShowingStreamingConfirmation: Bool = false
    @Published public var isExecutingStreaming: Bool = false
    @Published public var streamingProgress: StreamingTransferProgress? = nil
    @Published public var streamingErrorMessage: String? = nil
    public let streamingOrchestrator: StreamingDownloadOrchestrator?
    public let streamingDestinationDirectoryURL: URL
    var streamingExecutionTask: Task<Void, Never>?
    var activeStreamingTasks: [String: Task<Void, Never>] = [:]

    public var activeEngineConfiguration: EngineConfiguration {
        if let manager = downloadDelegate as? DownloadManagerViewModel {
            return manager.activeEngineConfiguration
        }
        return AppSettings.load().makeEngineConfiguration()
    }

    // Bounded Blob export state. Blob bytes are written by the per-tab
    // capture service; the view model only presents progress and lifecycle.
    #if !APP_STORE
    @Published public internal(set) var blobCaptureSnapshot: BlobExportSnapshot?
    #endif
    @Published public var blobCaptureErrorMessage: String?
    @Published public internal(set) var isCapturingBlob: Bool = false
    var activeBlobCaptureID: String?
    var activeBlobCaptureTabID: UUID?
    var activeBlobCaptureOriginalURL: URL?
    var activeBlobCaptureMIMEType: String?
    var activeBlobCaptureSuggestedFilename: String?
    var blobCaptureTimeoutTask: Task<Void, Never>?

    // Optional MSE capture state (7H.4). Metadata observation remains the
    // default; bytes are retained only while an explicit capture is active.
    #if !APP_STORE
    @Published public internal(set) var mseCaptureSnapshot: BrowserMSECaptureSnapshot?
    #endif
    @Published public var mseCaptureErrorMessage: String?
    @Published public internal(set) var isCapturingMSE: Bool = false
    var activeMSECaptureID: String?
    var activeMSECaptureTabID: UUID?

    // Interactive Stream Quality Picker state (Phase 3 Milestone 3.1)
    @Published public var isShowingQualityPicker: Bool = false
    @Published public var qualityPickerTargetResource: WebpageResource? = nil
    @Published public var qualityPickerTargetCandidate: BrowserMediaCandidate? = nil
    @Published public var qualityPickerOptions: [StreamQualityOption] = []
    @Published public var selectedQualityOption: StreamQualityOption? = nil
    @Published public var isInspectingQualities: Bool = false
    @Published public var qualityInspectionError: String? = nil
    @Published public var qualityPickerFilename: String = ""

    // Native Content Blocking & Shields (Phase 3 Milestone 3.2 & Workstream B Milestone B.2)
    @Published public var isAdBlockerEnabled: Bool = true
    @Published public var isTrackerBlockerEnabled: Bool = true
    @Published public var isAnnoyanceBlockerEnabled: Bool = true
    @Published public var cookiePolicy: BrowserCookiePolicy = .blockThirdParty
    @Published public var isPopupBlockerEnabled: Bool = true
    @Published public var adBlockerWhitelistedDomains: Set<String> = []
    @Published public var redirectBlockedDomains: Set<String> = []
    @Published public var redirectAllowedDomains: Set<String> = []
    @Published public var isShowingShieldSheet: Bool = false
    @Published public var isShowingClearDataSheet: Bool = false

    // Security & Permissions Prompts (Milestone B.2)
    @Published public var certificateWarningPrompt: BrowserCertificatePrompt? = nil
    @Published public var suspiciousDownloadPrompt: BrowserSuspiciousDownloadPrompt? = nil
    @Published public var permissionPrompt: BrowserPermissionPrompt? = nil

    // Safari-Style Reader Mode (Milestone B.3)
    @Published public var isShowingReaderMode: Bool = false
    @Published public var readerArticle: BrowserReaderArticle? = nil
    @Published public var isExtractingReaderArticle: Bool = false
    @Published public var readerSettings: BrowserReaderSettings = BrowserReaderSettings()
    @Published public var readerFeedbackBanner: String? = nil

    // Find in Page (Milestone B.3)
    @Published public var isShowingFindInPage: Bool = false
    @Published public var findInPageQuery: String = ""
    @Published public var findInPageResult: BrowserFindInPageResult = BrowserFindInPageResult()
    var findInPageGeneration: UInt64 = 0

    // Webpage & Link Sharing (Milestone B.3)
    @Published public var isShowingShareSheet: Bool = false
    @Published public var shareItems: [Any] = []

    // Custom Homepage & Session Persistence (Milestone B.3)
    public var browserHomepage: String = "https://duckduckgo.com"
    public var restoreTabsOnLaunch: Bool = true
    public let sessionStore: BrowserSessionStore?

    // User-controlled redirect & popup confirmation
    @Published public var redirectPrompt: BrowserRedirectPrompt? = nil
    var tabOriginChains: [UUID: Set<String>] = [:]

    public var activeTabOriginChain: Set<String> {
        guard let tabID = activeTabID else { return [] }
        return tabOriginChains[tabID] ?? []
    }

    public weak var downloadDelegate: BrowserDownloadDelegate?
    public var defaultDownloadThreadCount: Int {
        (downloadDelegate as? DownloadManagerViewModel)?.appSettings.defaultDownloadThreadCount
            ?? AppSettings.load().defaultDownloadThreadCount
    }
    public var onDownloadInitiated: (() -> Void)? = nil
    public var onOpenAddDownload: ((URL) -> Void)? = nil
    public var onOpenDownloads: (() -> Void)? = nil
    @Published public var preferredStreamingTransportPolicy: HTTPTransportPolicy? = .background

    var tabManager = BrowserTabManager()
    private var incognitoWebsiteDisplayOverrides: [String: BrowserWebsiteDisplayMode] = [:]
    #if !APP_STORE
    public var mediaCandidateCatalogs: [UUID: BrowserMediaCandidateCatalog] {
        get { discoveryCoordinator.mediaCandidateCatalogs }
        set { discoveryCoordinator.mediaCandidateCatalogs = newValue }
    }
    #else
    public var mediaCandidateCatalogs: [UUID: BrowserMediaCandidateCatalog] {
        get { [:] }
        set {}
    }
    #endif

    #if canImport(WebKit)
    public weak var webView: WKWebView?
    var pendingNavigationURLs: [UUID: URL] = [:]
    var tabSessions: [UUID: BrowserWebViewSession] = [:]

    // Navigation generation tracking to prevent stale callbacks from race conditions
    var tabNavigationGenerations: [UUID: UInt64] = [:]
    var tabNavigationTargets: [UUID: URL] = [:]

    // Memory pressure management & LRU tab eviction
    var tabLastAccessed: [UUID: Date] = [:]
    public var maxInactiveWebViews: Int = 3

    @discardableResult
    public func nextNavigationGeneration(for tabID: UUID, target: URL? = nil) -> UInt64 {
        cancelInFlightProbes(for: tabID)
        let next = tabNavigationGenerations[tabID, default: 0] &+ 1
        tabNavigationGenerations[tabID] = next
        tabNavigationTargets[tabID] = target
        autoFillCoordinator.resetForNavigation(tabID: tabID, generation: next)
        if tabID == activeTabID {
            syncAutoFillState()
            clearTransientDocumentPrompts()
        }
        return next
    }

    public func currentNavigationGeneration(for tabID: UUID) -> UInt64 {
        tabNavigationGenerations[tabID, default: 0]
    }

    public func isNavigationCurrent(tabID: UUID, generation: UInt64, url: URL?) -> Bool {
        guard let current = tabNavigationGenerations[tabID] else {
            // Only accept initial generation-0 callbacks for unregistered tabs
            return generation == 0
        }
        guard current == generation else { return false }

        if let expected = tabNavigationTargets[tabID],
           let actual = url {
            if expected.scheme?.lowercased() == "about" && actual.scheme?.lowercased() != "about" {
                return false
            }
        }
        return true
    }

    public func recordTabAccess(_ tabID: UUID) {
        tabLastAccessed[tabID] = Date()
    }

    public func handleMemoryWarning() {
        PipelineLogger.shared.log(stage: .browser, message: "[BrowserViewModel] Memory warning received. Evicting inactive WebViews.")
        evictInactiveWebViews(maxKeepInactive: 0)
    }

    public func evictInactiveWebViews(keepingActive activeID: UUID? = nil, maxKeepInactive: Int? = nil) {
        let effectiveMax = max(0, maxKeepInactive ?? maxInactiveWebViews)
        let keepID = activeID ?? self.activeTabID

        // Protect the active tab, its full popup ancestor chain, and any tab that currently
        // owns a live popup child so window.opener and parent JS auth state are never destroyed.
        var protectedIDs = Set<UUID>()
        var cursor = keepID
        while let id = cursor, protectedIDs.insert(id).inserted {
            cursor = tabManager.tab(withID: id)?.parentTabID
        }
        for tab in tabManager.tabs where tabSessions[tab.id] != nil {
            if let parentID = tab.parentTabID {
                protectedIDs.insert(parentID)
            }
        }

        let candidateIDs = tabSessions.keys.filter { !protectedIDs.contains($0) }
        guard candidateIDs.count > effectiveMax else { return }

        let sortedCandidates = candidateIDs.sorted { id1, id2 in
            let d1 = tabLastAccessed[id1] ?? .distantPast
            let d2 = tabLastAccessed[id2] ?? .distantPast
            return d1 < d2
        }

        let evictCount = candidateIDs.count - effectiveMax
        let toEvict = sortedCandidates.prefix(evictCount)

        for tabID in toEvict {
            if let session = tabSessions.removeValue(forKey: tabID) {
                if var tab = tabManager.tab(withID: tabID), !tab.isIncognito,
                   let stateData = captureInteractionState(from: session.webView) {
                    tab.interactionStateData = stateData
                    tabManager.updateTab(tab)
                }
                session.tearDown()
                PipelineLogger.shared.log(stage: .browser, message: "[BrowserViewModel] Evicted inactive WebView session for tab \(tabID).")
            }
        }
    }

    private func captureInteractionState(from webView: WKWebView) -> Data? {
        #if os(iOS) || os(macOS)
        if #available(iOS 15.0, macOS 12.0, *) {
            return webView.interactionState as? Data
        }
        #endif
        return nil
    }

    public func ensureRestoredTabLoaded(for tabID: UUID) {
        guard let tab = tabManager.tab(withID: tabID),
              let url = tab.url,
              url.absoluteString != "about:blank" else { return }
        let session = webViewSession(for: tabID)
        // WebKit owns the initial navigation of popup tabs created via createWebViewWith.
        // Never issue a duplicate load() before commit, which can restart/invalidate OAuth flows.
        guard !session.isPopupConfiguration else { return }
        if session.webView.url == nil {
            if !tab.isIncognito, let stateData = tab.interactionStateData {
                if #available(iOS 15.0, macOS 12.0, *) {
                    session.webView.interactionState = stateData
                    if session.webView.url != nil {
                        return
                    }
                }
            }
            session.webView.load(URLRequest(url: url))
        }
    }

    /// Attaches the WebKit instance created by SwiftUI and delivers the
    /// navigation requested while the home view was being replaced.
    func attachWebView(_ webView: WKWebView, for tabID: UUID? = nil) {
        let targetTabID = tabID ?? activeTabID
        guard let targetTabID else { return }
        if targetTabID == activeTabID {
            self.webView = webView
            if canGoBack != webView.canGoBack {
                canGoBack = webView.canGoBack
            }
            if canGoForward != webView.canGoForward {
                canGoForward = webView.canGoForward
            }
        }
        recordTabAccess(targetTabID)
        // WebKit owns the initial navigation of popup tabs created via createWebViewWith.
        // Never issue a duplicate load() on attach, which replaces WebKit's original navigation
        // and severs window.opener.
        let isPopup = tabSessions[targetTabID]?.isPopupConfiguration ?? false
        let consumed = isPopup ? false : consumePendingNavigation(for: targetTabID) { request in
            webView.load(request)
        }
        if !consumed, !isPopup, webView.url == nil, let tab = tabManager.tab(withID: targetTabID), let url = tab.url, url.absoluteString != "about:blank" {
            webView.load(URLRequest(url: url))
        }
    }

    /// Delivers a pending request at most once. The injectable loader keeps
    /// the lifecycle behavior deterministic in unit tests without requiring
    /// a live WebKit navigation.
    @discardableResult
    func consumePendingNavigation(using load: (URLRequest) -> Void) -> Bool {
        guard let activeTabID else { return false }
        return consumePendingNavigation(for: activeTabID, using: load)
    }

    @discardableResult
    func consumePendingNavigation(
        for tabID: UUID,
        using load: (URLRequest) -> Void
    ) -> Bool {
        guard let url = pendingNavigationURLs.removeValue(forKey: tabID) else { return false }
        load(URLRequest(url: url))
        return true
    }
    #endif

    public init(
        downloadDelegate: BrowserDownloadDelegate? = nil,
        onDownloadInitiated: (() -> Void)? = nil,
        onOpenAddDownload: ((URL) -> Void)? = nil,
        onOpenDownloads: (() -> Void)? = nil,
        streamingOrchestrator: StreamingDownloadOrchestrator? = nil,
        streamingDestinationDirectoryURL: URL? = nil,
        sessionStore: BrowserSessionStore? = nil,
        bookmarkStore: BrowserBookmarkStore? = nil,
        historyStore: BrowserHistoryStore? = nil,
        sitePermissionsStore: BrowserSitePermissionsStore? = nil,
        quickAccessStore: QuickAccessStore? = nil,
        faviconService: FaviconService = .shared,
        tabPreviewCache: BrowserTabPreviewCache? = nil,
        certificateDecisionStore: BrowserCertificateDecisionStore? = nil,
        contentBlocker: BrowserContentBlocker? = nil,
        permissionCoordinator: BrowserPermissionCoordinator? = nil,
        promptHandler: BrowserPromptHandler? = nil,
        authenticationHandler: BrowserAuthenticationHandler? = nil,
        passwordManager: BrowserPasswordManager? = nil,
        formAutofillManager: BrowserFormAutofillManager? = nil,
        translationManager: BrowserTranslationManager? = nil,
        readingListManager: BrowserReadingListManager? = nil,
        qrScannerManager: BrowserQRScannerManager? = nil,
        pdfExportManager: BrowserPDFExportManager? = nil,
        diagnosticLogger: BrowserDiagnosticLogger = .shared,
        streamManifestExpander: StreamManifestResourceExpander = StreamManifestResourceExpander(),
        liveStreamRecorder: LiveStreamRecorder = .shared,
        openHomeTabOnLaunch: Bool = false
    ) {
        self.downloadDelegate = downloadDelegate
        self.onDownloadInitiated = onDownloadInitiated
        self.onOpenAddDownload = onOpenAddDownload
        self.onOpenDownloads = onOpenDownloads
        self.sessionStore = sessionStore
        self.bookmarkStore = bookmarkStore ?? BrowserBookmarkStore()
        self.historyStore = historyStore ?? BrowserHistoryStore()
        self.sitePermissionsStore = sitePermissionsStore ?? BrowserSitePermissionsStore()
        self.quickAccessStore = quickAccessStore ?? QuickAccessStore()
        self.faviconService = faviconService
        self.tabPreviewCache = tabPreviewCache ?? BrowserTabPreviewCache()
        self.certificateDecisionStore = certificateDecisionStore ?? BrowserCertificateDecisionStore()
        self.contentBlocker = contentBlocker ?? BrowserContentBlocker()
        self.permissionCoordinator = permissionCoordinator ?? BrowserPermissionCoordinator()
        self.promptHandler = promptHandler ?? BrowserPromptHandler()
        self.authenticationHandler = authenticationHandler ?? BrowserAuthenticationHandler()
        let resolvedPasswordManager = passwordManager ?? BrowserPasswordManager()
        self.passwordManager = resolvedPasswordManager
        self.autoFillCoordinator = BrowserAutoFillCoordinator(passwordManager: resolvedPasswordManager)
        self.formAutofillManager = formAutofillManager ?? BrowserFormAutofillManager(passwordManager: resolvedPasswordManager)
        self.translationManager = translationManager ?? BrowserTranslationManager()
        self.readingListManager = readingListManager ?? BrowserReadingListManager()
        self.qrScannerManager = qrScannerManager ?? BrowserQRScannerManager()
        self.pdfExportManager = pdfExportManager ?? BrowserPDFExportManager()
        self.diagnosticLogger = diagnosticLogger
        self.streamManifestExpander = streamManifestExpander
        self.liveStreamRecorder = liveStreamRecorder
        #if !APP_STORE
        self.discoveryCoordinator = BrowserResourceDiscoveryCoordinator(
            bridge: mediaDiscoveryBridge,
            streamManifestExpander: streamManifestExpander
        )
        #endif

        let orchestrator = streamingOrchestrator ?? (downloadDelegate as? DownloadManagerViewModel)?.streamingOrchestrator
        if let orchestrator, let vm = downloadDelegate as? DownloadManagerViewModel {
            Task {
                await vm.engine.setStreamingOrchestrator(orchestrator)
                await orchestrator.setDownloadEngine(vm.engine)
            }
        }
        self.streamingOrchestrator = orchestrator
        self.streamingDestinationDirectoryURL = streamingDestinationDirectoryURL ??
            (downloadDelegate as? DownloadManagerViewModel)?.downloadsDirectoryURL ??
            DownloadManagerViewModel.defaultDownloadsDirectory()

        let initialSettings = (downloadDelegate as? DownloadManagerViewModel)?.appSettings ?? AppSettings.load()
        self.isAdBlockerEnabled = initialSettings.isAdBlockerEnabled
        self.isTrackerBlockerEnabled = initialSettings.isTrackerBlockerEnabled
        self.isAnnoyanceBlockerEnabled = initialSettings.isAnnoyanceBlockerEnabled
        self.cookiePolicy = initialSettings.cookiePolicy
        self.isPopupBlockerEnabled = initialSettings.isPopupBlockerEnabled
        #if !APP_STORE
        self.isResourceGrabberEnabled = initialSettings.enableResourceGrabber
        #else
        self.isResourceGrabberEnabled = false
        #endif
        self.adBlockerWhitelistedDomains = Set(initialSettings.adBlockerWhitelistedDomains)
        self.redirectBlockedDomains = Set(initialSettings.redirectBlockedDomains)
        self.redirectAllowedDomains = Set(initialSettings.redirectAllowedDomains)
        self.selectedSearchEngine = initialSettings.browserSearchEngine
        self.activeSearchEngineID = initialSettings.activeSearchEngineID
        self.customSearchEngines = initialSettings.customSearchEngines
        self.browserHomepage = initialSettings.browserHomepage
        self.restoreTabsOnLaunch = initialSettings.restoreTabsOnLaunch
        self.quickAccessShortcuts = self.quickAccessStore.load()
        self.readerSettings = BrowserReaderSettings(
            theme: initialSettings.readerTheme,
            fontFamily: initialSettings.readerFontFamily,
            fontSize: initialSettings.readerFontSize
        )

        if initialSettings.restoreTabsOnLaunch,
           let sessionStore,
           let saved = sessionStore.loadSession(),
           !saved.tabs.isEmpty {
            var restoredManager = BrowserTabManager(tabs: saved.tabs, groups: saved.groups, activeTabID: saved.activeTabID)
            if openHomeTabOnLaunch {
                let isActiveAlreadyHome = restoredManager.activeTab.map { $0.url == nil && !$0.isIncognito } ?? false
                if !isActiveAlreadyHome {
                    if let existingHome = restoredManager.tabs.first(where: { $0.url == nil && !$0.isIncognito }) {
                        restoredManager.selectTab(existingHome.id)
                    } else {
                        _ = restoredManager.createTab(select: true, isIncognito: false, isDesktopMode: false)
                    }
                }
            }
            self.tabManager = restoredManager
        }

        super.init()
        self.tabPreviewCache.pruneOrphanedPreviews(activeTabIDs: Set(self.tabManager.tabs.map(\.id)))
        self.permissionCoordinator.provider = self
#if !APP_STORE
        discoveryCoordinator.onStateChanged = { [weak self] in
            guard let self = self else { return }
            self.discoveredResources = self.discoveryCoordinator.discoveredResources
            self.variantStreamItems = self.discoveryCoordinator.variantStreamItems
            self.selectedResourceIDs = self.discoveryCoordinator.selectedResourceIDs
            self.mediaCandidates = self.discoveryCoordinator.mediaCandidates
            self.isScanningResources = self.discoveryCoordinator.isScanningResources
            self.resourceScanError = self.discoveryCoordinator.resourceScanError
        }
        discoveryCoordinator.pageTitleProvider = { [weak self] tabID in
            guard let self else { return nil }
            if let tabID, let tab = self.tabManager.tab(withID: tabID) {
                let title = tab.displayName
                if title != "New Tab" && !title.isEmpty {
                    return title
                }
            }
            return self.pageTitle.isEmpty ? nil : self.pageTitle
        }
#endif

        #if canImport(WebKit)
        let blocker = self.contentBlocker
        Task { @MainActor [weak self] in
            await blocker.prepareRuleLists(
                whitelistedDomains: initialSettings.adBlockerWhitelistedDomains
            )
            guard let self else { return }
            for session in self.tabSessions.values {
                blocker.apply(
                    to: session.webView.configuration,
                    isAdBlockerEnabled: self.isAdBlockerEnabled,
                    isTrackerBlockerEnabled: self.isTrackerBlockerEnabled,
                    isAnnoyanceBlockerEnabled: self.isAnnoyanceBlockerEnabled,
                    cookiePolicy: self.cookiePolicy,
                    isCurrentDomainWhitelisted: false
                )
            }
        }
        #endif

        if let orchestrator {
            Task { await orchestrator.setURLResolver(self) }
        }
        publishTabState()
        #if !APP_STORE
        mediaDiscoveryBridge.observationHandler = { [weak self] observation in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.discoveryCoordinator.handleMediaDiscoveryObservation(
                    observation,
                    tabID: self.activeTabID,
                    activeTabID: self.activeTabID,
                    currentURL: self.currentURL,
                    streamingOrchestrator: self.streamingOrchestrator
                )
            }
        }
        #endif

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("LIDNavigateBrowserToURL"),
            object: nil,
            queue: .main
        ) { [weak self] notif in
            if let url = notif.userInfo?["url"] as? URL {
                self?.load(url: url)
            }
        }

        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleMemoryWarning()
        }
        #endif

        #if canImport(WebKit)
        if let activeID = activeTabID {
            recordTabAccess(activeID)
            ensureRestoredTabLoaded(for: activeID)
        }
        #endif
    }

    func publishTabState() {
        tabs = tabManager.tabs
        groups = tabManager.groups
        activeTabID = tabManager.activeTabID
        if restoreTabsOnLaunch, let sessionStore {
            let enrichedTabs: [BrowserTabState] = tabManager.tabs.map { tab in
                guard !tab.isIncognito,
                      let session = tabSessions[tab.id],
                      let stateData = captureInteractionState(from: session.webView) else {
                    return tab
                }
                var copy = tab
                copy.interactionStateData = stateData
                return copy
            }
            sessionStore.saveSession(tabs: enrichedTabs, groups: tabManager.groups, activeTabID: tabManager.activeTabID)
        }
    }

    func syncActiveTabState() {
        guard let activeTab = tabManager.activeTab else {
            currentURL = nil
            urlInputText = ""
            pageTitle = ""
            isLoading = false
            estimatedProgress = 0
            canGoBack = false
            canGoForward = false
            #if canImport(WebKit)
            webView = nil
            #endif
            translationManager.activateTab(nil)
            syncTranslationState()
            autoFillCoordinator.activateTab(nil)
            syncAutoFillState()
            clearTransientDocumentPrompts()
            lastSyncedActiveTabID = nil
            return
        }

        currentURL = activeTab.url
        urlInputText = activeTab.url?.absoluteString ?? ""
        pageTitle = activeTab.displayName == "New Tab" ? "" : activeTab.displayName
        isLoading = activeTab.isLoading
        estimatedProgress = activeTab.estimatedProgress
        canGoBack = activeTab.canGoBack
        canGoForward = activeTab.canGoForward

        #if canImport(WebKit)
        if activeTab.url == nil {
            webView = nil
        } else if let activeTabID,
           let session = tabSessions[activeTabID] {
            webView = session.webView
            canGoBack = session.webView.canGoBack
            canGoForward = session.webView.canGoForward
        } else {
            webView = nil
        }
        #endif
        if activeTab.url == nil || lastSyncedActiveTabID != activeTabID {
            clearTransientDocumentPrompts()
        }
        if activeTab.url == nil {
            translationManager.resetForNavigation(tabID: activeTabID)
            autoFillCoordinator.resetForNavigation(tabID: activeTabID)
        }
        lastSyncedActiveTabID = activeTabID
        translationManager.activateTab(activeTabID)
        syncTranslationState()
        autoFillCoordinator.activateTab(activeTabID)
        syncAutoFillState()
    }

    /// Clears webpage-scoped transient prompts, sheets, Reader Mode, Find in Page, and error banners
    /// without affecting shared global state (downloads, bookmarks, reading list, settings, passwords).
    public func clearTransientDocumentPrompts() {
        isShowingPasswordGeneratorSheet = false
        isShowingPDFExportSheet = false
        redirectPrompt = nil
        if let pendingCertificate = certificateWarningPrompt {
            certificateWarningPrompt = nil
            pendingCertificate.onCancel()
        }
        suspiciousDownloadPrompt = nil
        permissionPrompt = nil
        externalAppAlertMessage = nil
        isShowingReaderMode = false
        readerArticle = nil
        isExtractingReaderArticle = false
        readerFeedbackBanner = nil
        isShowingFindInPage = false
        findInPageQuery = ""
        findInPageResult = BrowserFindInPageResult()
        findInPageGeneration &+= 1
        errorMessage = nil
    }

    func syncAutoFillState() {
        detectedFormKind = autoFillCoordinator.detectedFormKind
        autoFillMatchedCredentials = autoFillCoordinator.matchingCredentials
        let isIncognito = activeTabID.flatMap { tabManager.tab(withID: $0)?.isIncognito } ?? false
        pendingCredentialSave = isIncognito ? nil : autoFillCoordinator.pendingSavePrompt
    }

    public static var defaultDesktopUserAgent: String { BrowserTabState.defaultDesktopUserAgent }
    public static var defaultMobileUserAgent: String { BrowserTabState.defaultMobileUserAgent }

    public var activeTab: BrowserTabState? {
        tabManager.activeTab
    }

    public var isCurrentTabDesktopMode: Bool {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab) else {
            return tabManager.activeTab?.isDesktopMode ?? false
        }
        return effectiveWebsiteDisplayMode(for: url, tabID: tab.id) == .desktop
    }

    public var currentWebsiteDomain: String? {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab) else {
            return nil
        }
        return WebsiteDisplayPreferenceStore.domainKey(for: url)
    }

    public var isCurrentWebsiteDisplayPreferenceExplicit: Bool {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab),
              let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) else {
            return false
        }
        if tab.isIncognito, incognitoWebsiteDisplayOverrides[domain] != nil {
            return true
        }
        return WebsiteDisplayPreferenceStore.preference(
            for: url,
            in: websiteDisplaySettings.websiteDisplayPreferences
        ) != nil
    }

    public var canClearCurrentWebsiteDisplayPreference: Bool {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab),
              let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) else {
            return false
        }
        if tab.isIncognito {
            return incognitoWebsiteDisplayOverrides[domain] != nil
        }
        return isCurrentWebsiteDisplayPreferenceExplicit
    }

    public var currentWebsiteDisplayPreferenceResetTitle: String {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab) else {
            return L10n.tr("Use Global Default")
        }
        let hasSavedPreference = WebsiteDisplayPreferenceStore.preference(
            for: url,
            in: websiteDisplaySettings.websiteDisplayPreferences
        ) != nil
        return tab.isIncognito && hasSavedPreference
            ? L10n.tr("Use Saved Website Preference")
            : L10n.tr("Use Global Default")
    }

    public var currentWebsiteDisplayPreferenceDescription: String {
        guard let tab = tabManager.activeTab,
              let url = displayModeURL(for: tab),
              let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) else {
            return L10n.tr("No website selected")
        }
        if tab.isIncognito, incognitoWebsiteDisplayOverrides[domain] != nil {
            return L10n.tr("Temporary for this private tab")
        }
        if WebsiteDisplayPreferenceStore.preference(
            for: url,
            in: websiteDisplaySettings.websiteDisplayPreferences
        ) != nil {
            return L10n.tr("Saved for this website")
        }
        let mode = effectiveWebsiteDisplayMode(for: url, tabID: tab.id)
        return L10n.tr("Using global default: %@", mode == .desktop ? "Desktop" : "Automatic / Mobile")
    }

    public var isCurrentTabIncognito: Bool {
        tabManager.activeTab?.isIncognito ?? false
    }

    public var activePDFTab: BrowserTabState? {
        guard let tab = tabManager.activeTab, tab.isPDFTab else { return nil }
        return tab
    }

    /// Opens a PDF document as a first-class browser tab rendered by PDFKit (`BrowserPDFPreviewView`).
    @discardableResult
    public func openPDFTab(
        url: URL,
        title: String? = nil,
        libraryEntryID: UUID? = nil,
        initialPage: Int = 1,
        initialZoomScale: Double? = nil,
        isIncognito: Bool = false
    ) -> UUID {
        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : url.lastPathComponent
        let id = createNewTab(with: nil, isIncognito: isIncognito)
        if var tab = tabManager.tab(withID: id) {
            tab.url = url
            tab.title = resolvedTitle
            tab.pdfDocumentURL = url
            tab.pdfTitle = resolvedTitle
            tab.pdfCurrentPage = max(1, initialPage)
            tab.pdfZoomScale = initialZoomScale
            tab.pdfLibraryEntryID = libraryEntryID
            _ = tabManager.updateTab(tab)
        }
        publishTabState()
        syncActiveTabState()
        return id
    }

    /// Preserves reading position per PDF tab and syncs back to the PDF Library when linked.
    public func updatePDFTabReadingPosition(tabID: UUID, page: Int, zoomScale: Double?) {
        let safePage = max(1, page)
        var linkedEntryID: UUID?
        if var tab = tabManager.tab(withID: tabID) {
            tab.pdfCurrentPage = safePage
            tab.pdfZoomScale = zoomScale
            linkedEntryID = tab.pdfLibraryEntryID
            _ = tabManager.updateTab(tab)
        }
        publishTabState()
        if let entryID = linkedEntryID {
            try? BrowserPDFLibraryStore().updateReadingPosition(
                entryID: entryID,
                page: safePage,
                zoomScale: zoomScale
            )
        }
    }

    #if canImport(WebKit)
    /// Creates a real popup child tab reusing WebKit's supplied `WKWebViewConfiguration`
    /// so `window.opener`, `window.postMessage()`, `window.closed`, and `window.close()`
    /// work for OAuth and other legitimate popup-based authentication flows.
    public func createPopupTab(
        with configuration: WKWebViewConfiguration,
        initialURL: URL? = nil,
        parentTabID: UUID? = nil
    ) -> WKWebView {
        let parentTab = parentTabID.flatMap { tabManager.tab(withID: $0) }
        let isIncognito = parentTab?.isIncognito ?? isCurrentTabIncognito
        let isDesktop = parentTab?.isDesktopMode ?? false
        let groupID = parentTab?.groupID
        saveActiveTabResourceState()
        let id = tabManager.createTab(
            select: true,
            isIncognito: isIncognito,
            isDesktopMode: isDesktop,
            groupID: groupID,
            afterTabID: parentTabID
        )
        if var tab = tabManager.tab(withID: id) {
            tab.url = initialURL
            if let parentTabID, parentTabID != id {
                tab.parentTabID = parentTabID
            }
            _ = tabManager.updateTab(tab)
        }

        let session = BrowserWebViewSession(
            tabID: id,
            viewModel: self,
            existingConfiguration: configuration
        )
        tabSessions[id] = session
        tabDiscoveredResources[id] = []
        tabVariantStreamItems[id] = [:]
        tabSelectedResourceIDs[id] = []
        tabResourceStates[id] = BrowserTabResourceState()
        let parentSession = parentTabID.flatMap { tabSessions[$0] }
        let sameController = parentSession.map { $0.webView.configuration.userContentController === session.webView.configuration.userContentController } ?? false
        let sameStore = parentSession.map { $0.webView.configuration.websiteDataStore === session.webView.configuration.websiteDataStore } ?? false
        PipelineLogger.shared.log(
            stage: .browser,
            message: "[OAuthDiag] createPopupTab parentTabID=\(parentTabID?.uuidString ?? "nil") popupTabID=\(id.uuidString) parentAlive=\(parentSession != nil) sameController=\(sameController) sameDataStore=\(sameStore) isIncognito=\(isIncognito) url=\(BrowserNavigationDiagnosticDetails.redactedOriginAndPath(initialURL))"
        )
        publishTabState()
        syncActiveTabState()
        publishMediaCandidates()
        setToolbarCollapsed(false)
        setTabSwitcherVisible(false, reason: "userOpenedPopupTab")
        recordTabAccess(id)
        return session.webView
    }
    #endif

    @discardableResult
    public func createNewTab(
        with url: URL? = nil,
        isIncognito: Bool = false,
        isDesktopMode: Bool = false,
        parentTabID: UUID? = nil
    ) -> UUID {
        let parentTab = parentTabID.flatMap { tabManager.tab(withID: $0) }
        let resolvedGroupID = parentTab?.groupID
        saveActiveTabResourceState()
        let id = tabManager.createTab(
            select: true,
            isIncognito: isIncognito,
            isDesktopMode: isDesktopMode,
            groupID: resolvedGroupID,
            afterTabID: parentTabID
        )
        if var tab = tabManager.tab(withID: id) {
            if let url {
                tab.url = url
                tab.isDesktopMode = effectiveWebsiteDisplayMode(for: url, tabID: id) == .desktop
            }
            if let parentTabID, parentTabID != id {
                tab.parentTabID = parentTabID
            }
            _ = tabManager.updateTab(tab)
        }
        publishTabState()
        syncActiveTabState()

        discoveredResources = []
        variantStreamItems = [:]
        selectedResourceIDs = []
        tabDiscoveredResources[id] = []
        tabVariantStreamItems[id] = [:]
        tabSelectedResourceIDs[id] = []
        tabResourceStates[id] = BrowserTabResourceState()
        publishMediaCandidates()
        setToolbarCollapsed(false)

        publishMediaCandidates()
        setToolbarCollapsed(false)
        setTabSwitcherVisible(false, reason: "userCreatedNewTab")
        recordTabAccess(id)
        #if canImport(WebKit)
        evictInactiveWebViews(keepingActive: id, maxKeepInactive: maxInactiveWebViews)
        #endif
        if let url = url {
            #if canImport(WebKit)
            let session = webViewSession(for: id)
            session.webView.load(URLRequest(url: url))
            if let host = url.host {
                recordTabOrigin(host, for: id)
            }
            #endif
        }
        return id
    }

    /// Toggles and persists the display preference for the current website.
    public func toggleDesktopMode(for tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        guard let id = targetID,
              let tab = tabManager.tab(withID: id) else { return }
        guard let url = displayModeURL(for: tab) else {
            let nextMode: BrowserWebsiteDisplayMode = tab.isDesktopMode ? .mobile : .desktop
            applyWebsiteDisplayMode(nextMode, to: id, reloadIfChanged: false)
            return
        }
        let currentMode = effectiveWebsiteDisplayMode(for: url, tabID: id)
        setWebsiteDisplayMode(isDesktop: currentMode != .desktop, for: id)
    }

    public func setWebsiteDisplayMode(isDesktop: Bool, for tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        guard let id = targetID,
              let tab = tabManager.tab(withID: id),
              let url = displayModeURL(for: tab),
              let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) else { return }
        let mode: BrowserWebsiteDisplayMode = isDesktop ? .desktop : .mobile

        if tab.isIncognito {
            incognitoWebsiteDisplayOverrides[domain] = mode
            objectWillChange.send()
            for incognitoTab in tabManager.tabs where incognitoTab.isIncognito {
                guard let tabURL = incognitoTab.url,
                      WebsiteDisplayPreferenceStore.domainKey(for: tabURL) == domain else { continue }
                applyWebsiteDisplayMode(mode, to: incognitoTab.id, reloadIfChanged: true)
            }
            return
        }

        var settings = websiteDisplaySettings
        guard WebsiteDisplayPreferenceStore.setPreference(
            for: url,
            mode: mode,
            in: &settings.websiteDisplayPreferences
        ) != nil else { return }
        settings.save()
        (downloadDelegate as? DownloadManagerViewModel)?.appSettings = settings
        objectWillChange.send()
        applyWebsiteDisplayModeToTabs(forDomain: domain, reloadIfChanged: true)
    }

    public func clearWebsiteDisplayPreference(for tabID: UUID? = nil) {
        let targetID = tabID ?? activeTabID
        guard let id = targetID,
              let tab = tabManager.tab(withID: id),
              let url = displayModeURL(for: tab),
              let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) else { return }
        if tab.isIncognito {
            incognitoWebsiteDisplayOverrides.removeValue(forKey: domain)
            objectWillChange.send()
            for incognitoTab in tabManager.tabs where incognitoTab.isIncognito {
                guard let tabURL = incognitoTab.url,
                      WebsiteDisplayPreferenceStore.domainKey(for: tabURL) == domain else { continue }
                let mode = effectiveWebsiteDisplayMode(for: tabURL, tabID: incognitoTab.id)
                applyWebsiteDisplayMode(mode, to: incognitoTab.id, reloadIfChanged: true)
            }
            return
        }
        var settings = websiteDisplaySettings
        guard WebsiteDisplayPreferenceStore.clearPreference(
            for: url,
            in: &settings.websiteDisplayPreferences
        ) != nil else { return }
        settings.save()
        (downloadDelegate as? DownloadManagerViewModel)?.appSettings = settings
        objectWillChange.send()
        applyWebsiteDisplayModeToTabs(forDomain: domain, reloadIfChanged: true)
    }

    public func applyCurrentWebsiteDisplayModesToOpenTabs() {
        reloadSettings()
        for tab in tabManager.tabs {
            guard let url = tab.url else { continue }
            let mode = effectiveWebsiteDisplayMode(for: url, tabID: tab.id)
            applyWebsiteDisplayMode(mode, to: tab.id, reloadIfChanged: true)
        }
    }

    @discardableResult
    public func prepareWebsiteDisplayMode(for url: URL, tabID: UUID) -> BrowserWebsiteDisplayMode {
        let mode = effectiveWebsiteDisplayMode(for: url, tabID: tabID)
        applyWebsiteDisplayMode(mode, to: tabID, reloadIfChanged: false)
        return mode
    }

    private var websiteDisplaySettings: AppSettings {
        (downloadDelegate as? DownloadManagerViewModel)?.appSettings ?? AppSettings.load()
    }

    private func displayModeURL(for tab: BrowserTabState) -> URL? {
        tab.id == activeTabID ? (currentURL ?? tab.url) : tab.url
    }

    private func effectiveWebsiteDisplayMode(for url: URL, tabID: UUID?) -> BrowserWebsiteDisplayMode {
        let settings = websiteDisplaySettings
        let temporaryOverride: BrowserWebsiteDisplayMode?
        if let tabID,
           tabManager.tab(withID: tabID)?.isIncognito == true,
           let domain = WebsiteDisplayPreferenceStore.domainKey(for: url) {
            temporaryOverride = incognitoWebsiteDisplayOverrides[domain]
        } else {
            temporaryOverride = nil
        }
        return BrowserDisplayModeManager.effectiveMode(
            for: url,
            settings: settings,
            temporaryOverride: temporaryOverride
        )
    }

    private func applyWebsiteDisplayModeToTabs(forDomain domain: String, reloadIfChanged: Bool) {
        for tab in tabManager.tabs {
            guard let url = tab.url,
                  WebsiteDisplayPreferenceStore.domainKey(for: url) == domain else { continue }
            let mode = effectiveWebsiteDisplayMode(for: url, tabID: tab.id)
            applyWebsiteDisplayMode(mode, to: tab.id, reloadIfChanged: reloadIfChanged)
        }
    }

    private func applyWebsiteDisplayMode(
        _ mode: BrowserWebsiteDisplayMode,
        to tabID: UUID,
        reloadIfChanged: Bool
    ) {
        guard var tab = tabManager.tab(withID: tabID) else { return }
        let isDesktop = mode == .desktop
        let changed = tab.isDesktopMode != isDesktop
        if changed {
            tab.isDesktopMode = isDesktop
            _ = tabManager.updateTab(tab)
            publishTabState()
        }

        #if canImport(WebKit)
        if let session = tabSessions[tabID] {
            // Keep WebKit's native User-Agent consistent with its reported platform traits;
            // rely solely on preferredContentMode for Desktop vs Mobile mode.
            session.webView.customUserAgent = nil
            if #available(iOS 13.0, macOS 10.15, *) {
                session.webView.configuration.defaultWebpagePreferences.preferredContentMode = isDesktop ? .desktop : .mobile
            }
            if changed && reloadIfChanged {
                session.webView.reload()
            }
        }
        #endif
    }

    public func showBookmarksAndHistory() {
        isShowingBookmarksAndHistory = true
    }

    public func setSearchEngine(id: String) {
        self.activeSearchEngineID = id
        if let builtIn = BrowserSearchEngine(rawValue: id) {
            self.selectedSearchEngine = builtIn
        }
        var settings = AppSettings.load()
        settings.activeSearchEngineID = id
        if let builtIn = BrowserSearchEngine(rawValue: id) {
            settings.browserSearchEngine = builtIn
        }
        settings.save()
    }

    public func setSearchEngine(_ engine: BrowserSearchEngine) {
        setSearchEngine(id: engine.rawValue)
    }

    public var currentSearchEngineName: String {
        if let custom = customSearchEngines.first(where: { $0.id == activeSearchEngineID }) {
            return custom.name
        }
        if let builtIn = BrowserSearchEngine(rawValue: activeSearchEngineID) {
            return builtIn.displayName
        }
        return selectedSearchEngine.displayName
    }

    public var currentSearchEngineTemplate: String {
        if let custom = customSearchEngines.first(where: { $0.id == activeSearchEngineID }) {
            return custom.urlTemplate
        }
        if let builtIn = BrowserSearchEngine(rawValue: activeSearchEngineID) {
            return builtIn.urlTemplate
        }
        return selectedSearchEngine.urlTemplate
    }

    // MARK: - Quick Access Management

    public func addQuickAccessShortcut(name: String, url: URL, faviconURL: URL? = nil) {
        quickAccessStore.add(name: name, url: url, faviconURL: faviconURL)
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func updateQuickAccessShortcut(_ shortcut: QuickAccessShortcut) {
        quickAccessStore.update(shortcut)
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func deleteQuickAccessShortcut(id: String) {
        quickAccessStore.delete(id: id)
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func moveQuickAccessShortcut(id: String, direction: QuickAccessMoveDirection) {
        quickAccessStore.move(id: id, direction: direction)
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func moveQuickAccessShortcuts(fromOffsets source: IndexSet, toOffset destination: Int) {
        quickAccessStore.move(fromOffsets: source, toOffset: destination)
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func reloadQuickAccessShortcuts() {
        self.quickAccessShortcuts = self.quickAccessStore.load()
    }

    public func openDownloads() {
        if let onOpenDownloads {
            onOpenDownloads()
        } else {
            isShowingDownloadSheet = true
        }
    }

    public var activeDownloadCount: Int {
        guard let vm = downloadDelegate as? DownloadManagerViewModel else { return 0 }
        return vm.unifiedTransfers.filter { $0.state == .downloading }.count
    }

    public var activeDownloadProgress: Double {
        guard let vm = downloadDelegate as? DownloadManagerViewModel else { return 0.0 }
        let active = vm.unifiedTransfers.filter { $0.state == .downloading }
        guard !active.isEmpty else { return 0.0 }
        let sum = active.reduce(into: 0.0) { $0 += $1.progressFraction }
        return sum / Double(active.count)
    }

    public func closeAllIncognitoTabs() {
        let incognitoIDs = tabs.filter(\.isIncognito).map(\.id)
        for id in incognitoIDs {
            _ = closeTab(id)
        }
    }

    public func closeAllTabs() {
        closeTabs(tabs.map(\.id))
    }

    public func closeTabs(_ ids: [UUID]) {
        var seen = Set<UUID>()
        let uniqueIDs = ids.filter { seen.insert($0).inserted && tabManager.tab(withID: $0) != nil }
        guard !uniqueIDs.isEmpty else { return }

        let snapshots = uniqueIDs.compactMap { closedTabSnapshot(for: $0) }
        if uniqueIDs.count == 1 {
            if let snapshot = snapshots.first {
                showUndoNotification(for: snapshot)
            }
        } else if !snapshots.isEmpty {
            recoverableBulkClosedTabOperations.append(snapshots)
        }

        for id in uniqueIDs {
            _ = closeTab(id, captureUndo: false)
        }
    }

    /// Single source of truth for tab switcher presentation transitions with diagnostic logging.
    public func setTabSwitcherVisible(_ visible: Bool, reason: String) {
        let previous = isShowingTabSwitcher
        guard previous != visible else { return }
        isShowingTabSwitcher = visible
        PipelineLogger.shared.log(
            stage: .browser,
            message: "[TabSwitcher] \(previous) -> \(visible) reason=\(reason) activeTabID=\(activeTabID?.uuidString ?? "nil") tabCount=\(tabManager.tabs.count)"
        )
    }

    /// Dismisses the tab switcher. Creates a single new normal blank tab whenever exiting
    /// the switcher without an active tab (either all tabs closed or active tab closed).
    public func dismissTabSwitcher() {
        pendingUndoExpirationTask?.cancel()
        pendingUndoExpirationTask = nil
        pendingUndoTab = nil
        if tabManager.activeTab == nil {
            _ = createNewTab(with: nil, isIncognito: false)
        } else {
            setTabSwitcherVisible(false, reason: "userDismissedSwitcher")
        }
    }

    public func undoClosedTab() {
        guard let snapshot = pendingUndoTab else { return }
        pendingUndoExpirationTask?.cancel()
        pendingUndoExpirationTask = nil
        pendingUndoTab = nil
        restoreClosedTabs([snapshot])
    }

    public func restoreBulkClosedTabs() {
        let operations = recoverableBulkClosedTabOperations
        recoverableBulkClosedTabOperations = []
        guard !operations.isEmpty else { return }

        let hadActiveTabBeforeRestore = tabManager.activeTabID != nil
        var activeTabToRestore: UUID?
        for operation in operations.reversed() {
            for snapshot in operation.sorted(by: { $0.originalPosition < $1.originalPosition }) {
                _ = tabManager.restoreTab(snapshot)
            }
            if activeTabToRestore == nil {
                activeTabToRestore = operation.first(where: { $0.wasActive })?.tab.id
            }
        }
        applyResolvedDisplayModes(to: operations.flatMap { $0 })
        restoreActiveTabAfterRecovery(hadActiveTabBeforeRestore ? nil : activeTabToRestore)
    }

    @discardableResult
    public func selectTab(_ id: UUID, dismissSwitcher: Bool = true) -> Bool {
        saveActiveTabResourceState()
        guard tabManager.selectTab(id) else { return false }
        if let url = tabManager.tab(withID: id)?.url {
            let mode = effectiveWebsiteDisplayMode(for: url, tabID: id)
            applyWebsiteDisplayMode(mode, to: id, reloadIfChanged: true)
        }
        recordTabAccess(id)
        publishTabState()
        syncActiveTabState()

        // Restore tab-scoped discovered resources, variant items, and selections
        restoreTabResourceState(for: id)

        publishMediaCandidates()
        setToolbarCollapsed(false)
        if dismissSwitcher {
            setTabSwitcherVisible(false, reason: "userSelectedTab")
        }
        errorMessage = nil
        #if canImport(WebKit)
        ensureRestoredTabLoaded(for: id)
        #endif
        return true
    }

    /// Closing any tab (active, inactive, grouped, incognito, last, or bulk) always preserves
    /// the tab switcher presentation state.
    @discardableResult
    public func closeTab(_ id: UUID) -> UUID? {
        closeTab(id, captureUndo: true)
    }

    @discardableResult
    private func closeTab(
        _ id: UUID,
        captureUndo: Bool
    ) -> UUID? {
        let snapshot = captureUndo ? closedTabSnapshot(for: id) : nil
        if let snapshot {
            showUndoNotification(for: snapshot)
        }
        let isIncognito = tabManager.tab(withID: id)?.isIncognito ?? false
        tabPreviewCache.removePreview(for: id)
        cancelInFlightProbes(for: id)
        tabDiscoveredResources.removeValue(forKey: id)
        tabVariantStreamItems.removeValue(forKey: id)
        tabSelectedResourceIDs.removeValue(forKey: id)
        tabResourceStates.removeValue(forKey: id)
        #if canImport(WebKit)
#if !APP_STORE
        cancelBlobCapture(for: id)
        cancelMSECapture(for: id)
#endif
        pendingNavigationURLs.removeValue(forKey: id)
        tabNavigationGenerations.removeValue(forKey: id)
        tabNavigationTargets.removeValue(forKey: id)
        tabLastAccessed.removeValue(forKey: id)
        if let session = tabSessions.removeValue(forKey: id) {
            session.tearDown()
            if isIncognito {
                let store = session.webView.configuration.websiteDataStore
                let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
                store.fetchDataRecords(ofTypes: dataTypes) { records in
                    store.removeData(ofTypes: dataTypes, for: records) { }
                }
            }
        }
        #endif
        tabOriginChains.removeValue(forKey: id)
        mediaCandidateCatalogs.removeValue(forKey: id)
        translationManager.removeTab(id)
        autoFillCoordinator.removeTab(id)
        if redirectPrompt?.sourceTabID == id || id == activeTabID {
            clearTransientDocumentPrompts()
        }
        let replacement = tabManager.closeTab(id)
        if isIncognito, !tabManager.tabs.contains(where: \.isIncognito) {
            incognitoWebsiteDisplayOverrides.removeAll()
        }
        publishTabState()
        syncActiveTabState()

        // Restore tab-scoped discovered resources, variant items, and selections for the replacement tab
        restoreTabResourceState(for: replacement)

        publishMediaCandidates()
        return replacement
    }

    private func closedTabSnapshot(for id: UUID) -> BrowserClosedTabSnapshot? {
        guard var tab = tabManager.tab(withID: id),
              !tab.isIncognito,
              let url = tab.url,
              url.absoluteString != "about:blank",
              let position = tabManager.tabs.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let wasActive = tabManager.activeTabID == id
        if wasActive {
            tab.url = currentURL ?? tab.url
            if !pageTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tab.title = pageTitle
            }
        }
        let group = tab.groupID.flatMap { groupID in
            tabManager.groups.first(where: { $0.id == groupID })
        }
        #if canImport(WebKit)
        if let session = tabSessions[id],
           let stateData = captureInteractionState(from: session.webView) {
            tab.interactionStateData = stateData
        }
        #endif
        return BrowserClosedTabSnapshot(
            tab: tab,
            originalPosition: position,
            group: group,
            wasActive: wasActive
        )
    }

    private func showUndoNotification(for snapshot: BrowserClosedTabSnapshot) {
        pendingUndoExpirationTask?.cancel()
        pendingUndoTab = snapshot
        pendingUndoExpirationTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return
            }
            guard let self, self.pendingUndoTab?.id == snapshot.id else { return }
            self.pendingUndoTab = nil
            self.pendingUndoExpirationTask = nil
        }
    }

    private func restoreClosedTabs(_ snapshots: [BrowserClosedTabSnapshot]) {
        let hadActiveTabBeforeRestore = tabManager.activeTabID != nil
        for snapshot in snapshots.sorted(by: { $0.originalPosition < $1.originalPosition }) {
            _ = tabManager.restoreTab(snapshot)
        }
        applyResolvedDisplayModes(to: snapshots)
        restoreActiveTabAfterRecovery(hadActiveTabBeforeRestore ? nil : snapshots.first(where: { $0.wasActive })?.tab.id)
    }

    private func applyResolvedDisplayModes(to snapshots: [BrowserClosedTabSnapshot]) {
        for snapshot in snapshots {
            guard var tab = tabManager.tab(withID: snapshot.tab.id),
                  let url = tab.url else { continue }
            tab.isDesktopMode = effectiveWebsiteDisplayMode(for: url, tabID: tab.id) == .desktop
            _ = tabManager.updateTab(tab)
        }
    }

    private func restoreActiveTabAfterRecovery(_ preferredTabID: UUID?) {
        if let preferredTabID {
            _ = tabManager.selectTab(preferredTabID)
        }
        publishTabState()
        syncActiveTabState()
        restoreTabResourceState(for: tabManager.activeTabID)
        publishMediaCandidates()
        #if canImport(WebKit)
        if let activeID = tabManager.activeTabID {
            ensureRestoredTabLoaded(for: activeID)
        }
        #endif
    }

    // MARK: - Tab Renaming & Grouping

    @discardableResult
    public func renameTab(_ id: UUID, newTitle: String?) -> Bool {
        let changed = tabManager.renameTab(id, newTitle: newTitle)
        if changed {
            publishTabState()
            syncActiveTabState()
        }
        return changed
    }

    @discardableResult
    public func createGroup(
        title: String,
        colorName: String = "blue",
        tabIDs: [UUID] = []
    ) -> BrowserTabGroup {
        let group = tabManager.createGroup(title: title, colorName: colorName, tabIDs: tabIDs)
        publishTabState()
        return group
    }

    @discardableResult
    public func renameGroup(_ id: UUID, newTitle: String) -> Bool {
        let changed = tabManager.renameGroup(id, newTitle: newTitle)
        if changed {
            publishTabState()
        }
        return changed
    }

    public func deleteGroup(_ id: UUID, closeContainedTabs: Bool = false) {
        if closeContainedTabs {
            let containedTabIDs = tabs.filter { $0.groupID == id }.map(\.id)
            closeTabs(containedTabIDs)
        } else {
            tabManager.deleteGroup(id, closeContainedTabs: false)
            publishTabState()
            syncActiveTabState()
        }
    }

    @discardableResult
    public func addTabToGroup(tabID: UUID, groupID: UUID) -> Bool {
        let changed = tabManager.addTabToGroup(tabID: tabID, groupID: groupID)
        if changed {
            publishTabState()
        }
        return changed
    }

    @discardableResult
    public func removeTabFromGroup(tabID: UUID) -> Bool {
        let changed = tabManager.removeTabFromGroup(tabID: tabID)
        if changed {
            publishTabState()
        }
        return changed
    }

    @discardableResult
    public func groupTabs(sourceTabID: UUID, targetTabID: UUID) -> UUID? {
        let groupID = tabManager.groupTabs(sourceTabID: sourceTabID, targetTabID: targetTabID)
        if groupID != nil {
            publishTabState()
        }
        return groupID
    }

    public func toggleGroupCollapse(_ groupID: UUID) {
        tabManager.toggleGroupCollapse(groupID)
        publishTabState()
    }

    public func tabsInGroup(_ groupID: UUID) -> [BrowserTabState] {
        tabManager.tabsInGroup(groupID)
    }

    public func ungroupedTabs() -> [BrowserTabState] {
        tabManager.ungroupedTabs()
    }

    // MARK: - Redirect & Popup Confirmation Handling

    public func promptRedirectConfirmation(
        destinationURL: URL,
        originURL: URL?,
        sourceTabID: UUID?,
        reason: BrowserRedirectReason,
        isSuspicious: Bool
    ) {
        // Never display a background tab's redirect confirmation over the active tab.
        if let sourceTabID, let activeTabID, sourceTabID != activeTabID {
            return
        }
        self.redirectPrompt = BrowserRedirectPrompt(
            destinationURL: destinationURL,
            originURL: originURL,
            sourceTabID: sourceTabID,
            reason: reason,
            isSuspicious: isSuspicious
        )
    }

    public func confirmRedirectInNewTab(_ prompt: BrowserRedirectPrompt) {
        self.redirectPrompt = nil
        // If the source tab closed before approval, cancel the stale redirect safely.
        if let sourceTabID = prompt.sourceTabID, tabManager.tab(withID: sourceTabID) == nil {
            PipelineLogger.shared.log(
                stage: .browser,
                message: "[OAuthDiag] confirmRedirectInNewTab cancelled stale redirect; sourceTabID=\(sourceTabID.uuidString) closed"
            )
            return
        }
        let scheme = prompt.destinationURL.scheme?.lowercased() ?? ""
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            openExternalScheme(prompt.destinationURL)
        } else {
            let sourceTab = prompt.sourceTabID.flatMap { tabManager.tab(withID: $0) }
            let inheritIncognito = sourceTab?.isIncognito ?? false
            let inheritDesktop = sourceTab?.isDesktopMode ?? false
            createNewTab(
                with: prompt.destinationURL,
                isIncognito: inheritIncognito,
                isDesktopMode: inheritDesktop,
                parentTabID: prompt.sourceTabID
            )
        }
    }

    public func confirmRedirectInCurrentTab(_ prompt: BrowserRedirectPrompt) {
        self.redirectPrompt = nil
        let scheme = prompt.destinationURL.scheme?.lowercased() ?? ""
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            openExternalScheme(prompt.destinationURL)
        } else {
            #if canImport(WebKit)
            let targetID = prompt.sourceTabID ?? activeTabID
            if let tabID = targetID, let webView = webView(for: tabID) {
                if let host = prompt.destinationURL.host {
                    recordTabOrigin(host, for: tabID)
                }
                webView.load(URLRequest(url: prompt.destinationURL))
            }
            #endif
        }
    }

    public func cancelRedirectPrompt() {
        self.redirectPrompt = nil
    }

    public func permanentlyBlockRedirect(_ prompt: BrowserRedirectPrompt) {
        let target = prompt.destinationURL.host ?? prompt.destinationURL.absoluteString
        blockRedirectDomain(target)
        self.redirectPrompt = nil
    }

    public func alwaysAllowRedirect(_ prompt: BrowserRedirectPrompt, inNewTab: Bool = true) {
        let target = prompt.destinationURL.host ?? prompt.destinationURL.absoluteString
        allowRedirectDomain(target)
        if inNewTab {
            confirmRedirectInNewTab(prompt)
        } else {
            confirmRedirectInCurrentTab(prompt)
        }
    }

    public func blockRedirectDomain(_ domainOrHost: String) {
        let normalized = BrowserDomainMatcher.normalizeDomain(domainOrHost)
        guard !normalized.isEmpty else { return }
        redirectBlockedDomains.insert(normalized)
        redirectAllowedDomains.remove(normalized)
        persistShieldSettings()
    }

    public func allowRedirectDomain(_ domainOrHost: String) {
        let normalized = BrowserDomainMatcher.normalizeDomain(domainOrHost)
        guard !normalized.isEmpty else { return }
        redirectAllowedDomains.insert(normalized)
        redirectBlockedDomains.remove(normalized)
        persistShieldSettings()
    }

    public func removeBlockedRedirectDomain(_ domainOrHost: String) {
        let normalized = BrowserDomainMatcher.normalizeDomain(domainOrHost)
        guard !normalized.isEmpty else { return }
        redirectBlockedDomains.remove(normalized)
        persistShieldSettings()
    }

    public func removeAllowedRedirectDomain(_ domainOrHost: String) {
        let normalized = BrowserDomainMatcher.normalizeDomain(domainOrHost)
        guard !normalized.isEmpty else { return }
        redirectAllowedDomains.remove(normalized)
        persistShieldSettings()
    }

    public func recordTabOrigin(_ host: String, for tabID: UUID?) {
        guard let resolvedID = tabID ?? activeTabID else { return }
        let normalized = BrowserDomainMatcher.normalizeDomain(host)
        guard !normalized.isEmpty else { return }
        if tabOriginChains[resolvedID] == nil {
            tabOriginChains[resolvedID] = []
        }
        tabOriginChains[resolvedID]?.insert(normalized)
    }

    static let blockedExternalSchemes: Set<String> = [
        "file", "javascript", "data", "blob", "about", "itms-services", "smb", "afp", "ftp"
    ]

    public static func isAllowedExternalScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !blockedExternalSchemes.contains(scheme)
    }

    func openExternalScheme(_ url: URL) {
        guard Self.isAllowedExternalScheme(url) else { return }
        #if canImport(UIKit)
        PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] openExternalScheme UIApplication.shared.open scheme=\(url.scheme ?? "") host=\(url.host ?? "")")
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        #elseif canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }

    public func showTabSwitcher() {
        guard !tabs.isEmpty else { return }
        setTabSwitcherVisible(true, reason: "userOpenedSwitcher")
    }

    /// Selects the child tab's valid parent (without reloading it) and closes the child tab.
    @discardableResult
    public func returnToParentAndCloseChild(tabID: UUID? = nil) -> Bool {
        guard let childID = tabID ?? activeTabID,
              let childTab = tabManager.tab(withID: childID),
              let parentID = childTab.parentTabID,
              parentID != childID,
              tabManager.tab(withID: parentID) != nil else {
            return false
        }

        // Activate the parent first so closing the child never selects an unrelated tab
        #if canImport(WebKit)
        let parentHasLiveSession = tabSessions[parentID] != nil
        #else
        let parentHasLiveSession = false
        #endif
        PipelineLogger.shared.log(
            stage: .browser,
            message: "[OAuthDiag] returnToParentAndCloseChild childTabID=\(childID.uuidString) parentTabID=\(parentID.uuidString) parentAlive=\(parentHasLiveSession)"
        )
        _ = selectTab(parentID)
        _ = closeTab(childID)
        publishTabState()
        syncActiveTabState()
        return true
    }

    /// Uses live `WKWebView.canGoBack` when available; if no back history remains and
    /// the tab has a valid parent, switches back to the parent and closes the child.
    @discardableResult
    public func handleBackNavigationOrCloseToParent(tabID: UUID? = nil) -> Bool {
        let targetID = tabID ?? activeTabID
        let liveCanGoBack: Bool = {
            #if canImport(WebKit)
            if let id = targetID, let session = tabSessions[id] {
                return session.webView.canGoBack
            }
            if let webView {
                return webView.canGoBack
            }
            #endif
            return canGoBack
        }()

        if liveCanGoBack {
            goBack()
            return true
        }
        return returnToParentAndCloseChild(tabID: targetID)
    }

    public func handleEdgeGesture(
        startX: Double,
        translationX: Double,
        containerWidth: Double,
        modalPresented: Bool
    ) {
        guard !isShowingTabSwitcher && !modalPresented else { return }
        let liveCanGoBack: Bool = {
            #if canImport(WebKit)
            if let id = activeTabID, let session = tabSessions[id] {
                return session.webView.canGoBack
            }
            if let webView {
                return webView.canGoBack
            }
            #endif
            return canGoBack
        }()
        let hasValidParent: Bool = {
            guard let active = tabManager.activeTab,
                  let parentID = active.parentTabID,
                  parentID != active.id else {
                return false
            }
            return tabManager.tab(withID: parentID) != nil
        }()

        let policy = BrowserEdgeGesturePolicy()
        guard let action = policy.action(
            startX: startX,
            translationX: translationX,
            containerWidth: containerWidth,
            canGoBack: liveCanGoBack || hasValidParent,
            modalPresented: modalPresented
        ) else { return }

        switch action {
        case .goBack:
            _ = handleBackNavigationOrCloseToParent()
        case .showTabSwitcher:
            showTabSwitcher()
        }
    }

    /// Searches selected webpage text in the current browser tab using the active search engine,
    /// keeping the search inside the app instead of handing off to Safari or another browser.
    @discardableResult
    public func searchSelectedTextInCurrentTab(_ selectedText: String) -> URL? {
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let searchURL = BrowserURLResolver.searchURL(
                  for: trimmed,
                  engineID: activeSearchEngineID,
                  customEngines: customSearchEngines
              ) else {
            return nil
        }
        load(url: searchURL)
        return searchURL
    }

    /// Manually attempts to open the current website in its associated native iOS app.
    /// Uses `.universalLinksOnly: true` so it never falls back to Safari or redirects to the App Store.
    public func openCurrentPageInExternalApp() {
        guard let url = currentURL else { return }
        let targetURL: URL
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            targetURL = url
        } else if let service = Self.externalAppService(for: url) {
            targetURL = service.webURL
        } else {
            externalAppAlertMessage = L10n.tr("This site's app is not installed on this device.")
            return
        }

        #if canImport(UIKit)
        PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] manual UIApplication.shared.open universalLinksOnly=true host=\(targetURL.host ?? "")")
        UIApplication.shared.open(
            targetURL,
            options: [.universalLinksOnly: true]
        ) { [weak self] opened in
            PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] manual UIApplication.shared.open result opened=\(opened) host=\(targetURL.host ?? "")")
            guard !opened else { return }
            Task { @MainActor in
                self?.externalAppAlertMessage = L10n.tr("This site's app is not installed on this device.")
            }
        }
        #else
        externalAppAlertMessage = L10n.tr("This site's app is not installed on this device.")
        #endif
    }

    nonisolated public static func externalAppService(for url: URL) -> (serviceName: String, webURL: URL)? {
        BrowserExternalAppResolver.externalAppService(for: url)
    }

    #if canImport(WebKit)
    func webViewSession(for tabID: UUID) -> BrowserWebViewSession {
        recordTabAccess(tabID)
        if let existing = tabSessions[tabID] { return existing }
        if let url = tabManager.tab(withID: tabID)?.url {
            _ = prepareWebsiteDisplayMode(for: url, tabID: tabID)
        }
        let session = BrowserWebViewSession(tabID: tabID, viewModel: self)
        tabSessions[tabID] = session
        return session
    }

    func updateWebViewState(
        for tabID: UUID,
        webView: WKWebView,
        url: URL?,
        title: String?,
        isLoading: Bool,
        generation: UInt64? = nil
    ) {
        if let generation {
            guard isNavigationCurrent(tabID: tabID, generation: generation, url: url) else {
                BrowserDiagnosticLogger.shared.log(
                    category: .navigation,
                    message: "updateWebViewState dropped stale callback for tab \(tabID) (gen: \(generation))",
                    url: url,
                    tabID: tabID
                )
                return
            }
        }
        guard var tab = tabManager.tab(withID: tabID) else { return }
        let previousURL = tab.url
        if let url, url.absoluteString != "about:blank" {
            if let prev = previousURL,
               prev.absoluteString != "about:blank",
               (prev.host?.lowercased() != url.host?.lowercased() ||
                prev.path != url.path ||
                prev.query != url.query) {
                resetMediaDiscovery(for: tabID)
            }
            tab.url = url
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tab.title = title
        } else if !isLoading {
            tab.title = tab.url?.host ?? "New Tab"
        }
        tab.isLoading = isLoading
        tab.canGoBack = webView.canGoBack
        tab.canGoForward = webView.canGoForward
        tab.estimatedProgress = webView.estimatedProgress
        _ = tabManager.updateTab(tab)
        publishTabState()
        if !isLoading, let effectiveURL = tab.url, effectiveURL.absoluteString != "about:blank" {
            self.historyStore.recordVisit(url: effectiveURL, title: tab.title, isIncognito: tab.isIncognito)
            if tabID == activeTabID {
                Task { @MainActor [weak self] in
                    await self?.detectCurrentPageLanguage(for: tabID)
                }
            }
            #if canImport(UIKit)
            let tabIncognito = tab.isIncognito
            let expectedGeneration = tabNavigationGenerations[tabID]
            webView.takeSnapshot(with: nil) { [weak self] image, _ in
                guard let image, let data = image.jpegData(compressionQuality: 0.6) else { return }
                Task { @MainActor [weak self] in
                    self?.commitTabPreviewSnapshot(
                        data,
                        for: tabID,
                        isIncognito: tabIncognito,
                        expectedGeneration: expectedGeneration
                    )
                }
            }
            #endif
        }
        if tabID == activeTabID {
            self.webView = webView
            syncActiveTabState()
        }
    }

    /// Commits an asynchronously captured snapshot only if the target tab is still open
    /// and (when provided) its navigation generation has not been superseded.
    func commitTabPreviewSnapshot(
        _ data: Data,
        for tabID: UUID,
        isIncognito: Bool,
        expectedGeneration: UInt64? = nil
    ) {
        guard let liveTab = tabManager.tab(withID: tabID) else { return }
        if let expectedGeneration {
            #if canImport(WebKit)
            if let currentGeneration = tabNavigationGenerations[tabID], currentGeneration != expectedGeneration {
                return
            }
            #endif
        }
        tabPreviewCache.setPreview(data, for: tabID, isIncognito: liveTab.isIncognito || isIncognito)
        publishTabState()
    }

    func updateWebViewProgress(for tabID: UUID, webView: WKWebView) {
        guard var tab = tabManager.tab(withID: tabID) else { return }
        tab.estimatedProgress = webView.estimatedProgress
        _ = tabManager.updateTab(tab)
        publishTabState()
        if tabID == activeTabID {
            estimatedProgress = webView.estimatedProgress
        }
    }

    func updateWebViewNavigationHistory(for tabID: UUID, webView: WKWebView) {
        guard var tab = tabManager.tab(withID: tabID) else { return }
        var changed = false
        if tab.canGoBack != webView.canGoBack {
            tab.canGoBack = webView.canGoBack
            changed = true
        }
        if tab.canGoForward != webView.canGoForward {
            tab.canGoForward = webView.canGoForward
            changed = true
        }
        if let current = webView.url, current.absoluteString != "about:blank", tab.url != current {
            let previousURL = tab.url
            if let prev = previousURL,
               prev.absoluteString != "about:blank",
               (prev.host?.lowercased() != current.host?.lowercased() ||
                prev.path != current.path ||
                prev.query != current.query) {
                #if !APP_STORE
                resetMediaDiscovery(for: tabID)
                if tabID == activeTabID {
                    Task { @MainActor [weak self] in
                        self?.inspectCurrentPageResources()
                    }
                }
                #endif
            }
            tab.url = current
            changed = true
        }
        if changed {
            _ = tabManager.updateTab(tab)
            publishTabState()
        }
        if tabID == activeTabID {
            if self.webView !== webView {
                self.webView = webView
            }
            if canGoBack != webView.canGoBack {
                canGoBack = webView.canGoBack
            }
            if canGoForward != webView.canGoForward {
                canGoForward = webView.canGoForward
            }
            if let current = webView.url, current.absoluteString != "about:blank", currentURL != current {
                currentURL = current
                urlInputText = current.absoluteString
            }
        }
    }

    func handleWebViewError(
        _ error: Error,
        for tabID: UUID,
        webView: WKWebView,
        generation: UInt64? = nil
    ) {
        if let generation {
            guard isNavigationCurrent(tabID: tabID, generation: generation, url: webView.url) else {
                return
            }
        }
        updateWebViewState(
            for: tabID,
            webView: webView,
            url: tabManager.tab(withID: tabID)?.url,
            title: nil,
            isLoading: false,
            generation: generation
        )
        if tabID == activeTabID {
            let nsError = error as NSError
            let isCancelled = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
            let isPluginHandledLoad = (nsError.domain == "WebKitErrorDomain" && (nsError.code == 204 || nsError.code == 102))
            if !isCancelled && !isPluginHandledLoad {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func resetMediaDiscovery(for tabID: UUID) {
        #if !APP_STORE
        cancelInFlightProbes(for: tabID)
        cancelBlobCapture(for: tabID)
        cancelMSECapture(for: tabID)
        tabSessions[tabID]?.mediaDiscoveryBridge.reset()
        discoveryCoordinator.clearDiscoveryState(for: tabID, activeTabID: activeTabID)
        #endif
    }
    #endif

    #if canImport(WebKit)
    public func webViewForTab(_ tabID: UUID?) -> WKWebView? {
        guard let tabID else { return webView }
        return webViewSession(for: tabID).webView
    }

    func webView(for tabID: UUID?) -> WKWebView? {
        return webViewForTab(tabID)
    }
    #endif

}
#endif
