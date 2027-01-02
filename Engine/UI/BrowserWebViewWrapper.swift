#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// WKWebView subclass that routes selected-text "Search Web" actions into the app's
/// current browser tab using the user's configured search engine, without private APIs
/// or method swizzling.
final class LIDBrowserWKWebView: WKWebView {
    var onSearchSelectedText: ((String) -> Void)?

    #if os(iOS)
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(searchSelectedTextInApp) {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }

        let searchAction = UICommand(
            title: "Search Web",
            image: UIImage(systemName: "magnifyingglass"),
            action: #selector(searchSelectedTextInApp)
        )
        let menu = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("com.r4m335.SwiftDownloadEngine.searchWeb"),
            options: .displayInline,
            children: [searchAction]
        )

        // Place our Search Web action alongside the standard text-selection actions
        // while preserving Copy, Select All, Look Up, Translate, and Share.
        if builder.menu(for: .lookup) != nil {
            builder.replaceChildren(ofMenu: .lookup) { existing in
                let filtered = existing.filter { elem in
                    if let action = elem as? UIAction {
                        return action.title.caseInsensitiveCompare("Search Web") != .orderedSame
                    }
                    if let cmd = elem as? UICommand {
                        return cmd.title.caseInsensitiveCompare("Search Web") != .orderedSame
                    }
                    return true
                }
                return [searchAction] + filtered
            }
        } else {
            builder.insertSibling(menu, beforeMenu: .standardEdit)
        }
    }

    @objc private func searchSelectedTextInApp() {
        let script = "(window.getSelection ? String(window.getSelection()) : '').trim()"
        evaluateJavaScript(script) { [weak self] result, _ in
            guard let text = result as? String, !text.isEmpty else { return }
            self?.onSearchSelectedText?(text)
        }
    }
    #endif
}
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif


// MARK: - Platform WebView Wrapper (WebKit)

#if canImport(WebKit)

#if canImport(UIKit)
public final class BrowserContainerView: UIView {
    var currentWebView: WKWebView?
    #if os(iOS)
    private var parentCloseEdgePan: UIScreenEdgePanGestureRecognizer?
    var shouldAllowParentCloseEdgeSwipe: (() -> Bool)?
    var onParentCloseEdgeSwipe: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        installParentCloseEdgePanIfNeeded()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installParentCloseEdgePanIfNeeded()
    }

    private func installParentCloseEdgePanIfNeeded() {
        guard parentCloseEdgePan == nil else { return }
        let recognizer = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleParentCloseEdgePan(_:)))
        recognizer.edges = .left
        recognizer.delegate = self
        addGestureRecognizer(recognizer)
        parentCloseEdgePan = recognizer
    }

    @objc private func handleParentCloseEdgePan(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let translationX = recognizer.translation(in: self).x
        let velocityX = recognizer.velocity(in: self).x
        if translationX >= 70 || velocityX >= 300 {
            onParentCloseEdgeSwipe?()
        }
    }
    #endif

    public func setWebView(_ webView: WKWebView) {
        #if os(iOS)
        if #available(iOS 16.0, *), webView.fullscreenState != .notInFullscreen {
            return
        }
        #endif
        if currentWebView === webView && webView.superview === self { return }
        currentWebView?.removeFromSuperview()
        currentWebView = webView
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(webView)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let webView = currentWebView, webView.superview === self else { return }
        #if os(iOS)
        if #available(iOS 16.0, *), webView.fullscreenState != .notInFullscreen {
            return
        }
        #endif
        if webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

#if os(iOS)
extension BrowserContainerView: UIGestureRecognizerDelegate {
    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === parentCloseEdgePan {
            return shouldAllowParentCloseEdgeSwipe?() ?? false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        return gestureRecognizer === parentCloseEdgePan
    }
}
#endif

public struct PlatformWebView: UIViewRepresentable {
    @ObservedObject public var viewModel: BrowserViewModel
    public let tabID: UUID

    public init(viewModel: BrowserViewModel, tabID: UUID) {
        self.viewModel = viewModel
        self.tabID = tabID
    }

    public func makeCoordinator() -> BrowserWebViewCoordinator {
        viewModel.webViewSession(for: tabID).coordinator
    }

    public func makeUIView(context: Context) -> BrowserContainerView {
        let container = BrowserContainerView()
        let webView = viewModel.webViewSession(for: tabID).webView
        container.setWebView(webView)
        configureEdgeSwipe(on: container, for: webView)
        viewModel.attachWebView(webView, for: tabID)
        viewModel.ensureRestoredTabLoaded(for: tabID)
        return container
    }

    public func updateUIView(_ uiView: BrowserContainerView, context: Context) {
        let webView = viewModel.webViewSession(for: tabID).webView
        uiView.setWebView(webView)
        configureEdgeSwipe(on: uiView, for: webView)
        viewModel.attachWebView(webView, for: tabID)
    }

    private func configureEdgeSwipe(on container: BrowserContainerView, for webView: WKWebView) {
        #if os(iOS)
        let vm = viewModel
        let currentTabID = tabID
        container.shouldAllowParentCloseEdgeSwipe = { [weak vm, weak webView] in
            guard let vm,
                  !vm.isShowingTabSwitcher,
                  let webView,
                  !webView.canGoBack,
                  let tab = vm.tabs.first(where: { $0.id == currentTabID }),
                  let parentID = tab.parentTabID,
                  parentID != currentTabID,
                  vm.tabs.contains(where: { $0.id == parentID }) else {
                return false
            }
            return true
        }
        container.onParentCloseEdgeSwipe = { [weak vm] in
            guard let vm, !vm.isShowingTabSwitcher else { return }
            _ = vm.handleBackNavigationOrCloseToParent(tabID: currentTabID)
        }
        #endif
    }
}
#elseif canImport(AppKit)
public final class BrowserContainerView: NSView {
    var currentWebView: WKWebView?

    public func setWebView(_ webView: WKWebView) {
        if currentWebView === webView && webView.superview === self { return }
        currentWebView?.removeFromSuperview()
        currentWebView = webView
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    public override func layout() {
        super.layout()
        guard let webView = currentWebView, webView.superview === self else { return }
        if webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

public struct PlatformWebView: NSViewRepresentable {
    @ObservedObject public var viewModel: BrowserViewModel
    public let tabID: UUID

    public init(viewModel: BrowserViewModel, tabID: UUID) {
        self.viewModel = viewModel
        self.tabID = tabID
    }

    public func makeCoordinator() -> BrowserWebViewCoordinator {
        viewModel.webViewSession(for: tabID).coordinator
    }

    public func makeNSView(context: Context) -> BrowserContainerView {
        let container = BrowserContainerView()
        let webView = viewModel.webViewSession(for: tabID).webView
        container.setWebView(webView)
        viewModel.attachWebView(webView, for: tabID)
        viewModel.ensureRestoredTabLoaded(for: tabID)
        return container
    }

    public func updateNSView(_ nsView: BrowserContainerView, context: Context) {
        let webView = viewModel.webViewSession(for: tabID).webView
        nsView.setWebView(webView)
        viewModel.attachWebView(webView, for: tabID)
    }
}
#endif

@MainActor
public final class BrowserContentControllerRegistry {
    public static let shared = BrowserContentControllerRegistry()

    final class WeakOwnerBox {
        let tabID: UUID
        weak var coordinator: BrowserWebViewCoordinator?
        let diagHandler: BrowserDiagnosticWebKitHandler

        init(tabID: UUID, coordinator: BrowserWebViewCoordinator, diagHandler: BrowserDiagnosticWebKitHandler) {
            self.tabID = tabID
            self.coordinator = coordinator
            self.diagHandler = diagHandler
        }
    }

    final class ControllerEntry {
        let owners = NSMapTable<WKWebView, WeakOwnerBox>.weakToStrongObjects()
        var router: SharedScriptMessageRouter?
        var hasInstalledContentAndScripts: Bool = false

        var activeOwnerCount: Int {
            var count = 0
            let enumerator = owners.keyEnumerator()
            while enumerator.nextObject() != nil {
                count += 1
            }
            return count
        }

        func owner(for webView: WKWebView?) -> WeakOwnerBox? {
            guard let webView else { return nil }
            return owners.object(forKey: webView)
        }
    }

    @MainActor
    final class SharedScriptMessageRouter: NSObject, WKScriptMessageHandler {
        weak var entry: ControllerEntry?

        init(entry: ControllerEntry) {
            self.entry = entry
            super.init()
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let entry, let owner = entry.owner(for: message.webView) else {
                return
            }
            if message.name == BrowserDiagnosticLogger.messageName {
                owner.diagHandler.handleMessage(message, tabIDOverride: owner.tabID)
            } else {
                owner.coordinator?.userContentController(userContentController, didReceive: message)
            }
        }
    }

    private let entries = NSMapTable<WKUserContentController, ControllerEntry>.weakToStrongObjects()

    private init() {}

    private func entry(for controller: WKUserContentController) -> ControllerEntry {
        if let existing = entries.object(forKey: controller) {
            return existing
        }
        let created = ControllerEntry()
        entries.setObject(created, forKey: controller)
        return created
    }

    public func hasInstalledContentAndScripts(for controller: WKUserContentController) -> Bool {
        entries.object(forKey: controller)?.hasInstalledContentAndScripts ?? false
    }

    public func markContentAndScriptsInstalled(for controller: WKUserContentController) {
        entry(for: controller).hasInstalledContentAndScripts = true
    }

    public func activeOwnerCount(for controller: WKUserContentController) -> Int {
        entries.object(forKey: controller)?.activeOwnerCount ?? 0
    }

    /// Registers `webView` as an owner of `controller`, installing the shared script message
    /// router and diagnostic user script at most once per `WKUserContentController` instance.
    func register(
        webView: WKWebView,
        tabID: UUID,
        coordinator: BrowserWebViewCoordinator,
        diagHandler: BrowserDiagnosticWebKitHandler,
        on controller: WKUserContentController
    ) {
        let controllerEntry = entry(for: controller)
        controllerEntry.owners.setObject(
            WeakOwnerBox(tabID: tabID, coordinator: coordinator, diagHandler: diagHandler),
            forKey: webView
        )

        if controllerEntry.router == nil {
            let router = SharedScriptMessageRouter(entry: controllerEntry)
            controllerEntry.router = router

            // Only inject the diagnostic script once per controller instance.
            if !BrowserDiagnosticWebKitHandler.isInstalled(on: controller) {
                let diagScript = WKUserScript(
                    source: BrowserDiagnosticLogger.diagnosticScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
                controller.addUserScript(diagScript)
                controller.add(router, name: BrowserDiagnosticLogger.messageName)
            }
            controller.removeScriptMessageHandler(forName: BrowserLoginDetector.messageHandlerName)
            controller.removeScriptMessageHandler(forName: BrowserTranslationDOMBridge.messageHandlerName)
            controller.removeScriptMessageHandler(forName: BrowserWebViewCoordinator.userIntentMessageHandlerName)
            controller.add(router, name: BrowserLoginDetector.messageHandlerName)
            controller.add(router, name: BrowserTranslationDOMBridge.messageHandlerName)
            controller.add(router, name: BrowserWebViewCoordinator.userIntentMessageHandlerName)
        }
    }

    /// Unregisters `webView` from `controller`. Returns `true` only when `webView` was the
    /// last active owner and it is safe to remove user scripts and clear injection tracking.
    @discardableResult
    func unregister(webView: WKWebView, from controller: WKUserContentController) -> Bool {
        guard let controllerEntry = entries.object(forKey: controller) else {
            return true
        }
        controllerEntry.owners.removeObject(forKey: webView)
        if controllerEntry.activeOwnerCount > 0 {
            return false
        }

        controller.removeScriptMessageHandler(forName: BrowserDiagnosticLogger.messageName)
        controller.removeScriptMessageHandler(forName: BrowserLoginDetector.messageHandlerName)
        controller.removeScriptMessageHandler(forName: BrowserTranslationDOMBridge.messageHandlerName)
        controller.removeScriptMessageHandler(forName: BrowserWebViewCoordinator.userIntentMessageHandlerName)
        controllerEntry.router = nil
        controllerEntry.hasInstalledContentAndScripts = false
        entries.removeObject(forKey: controller)
        return true
    }
}

@MainActor
final class BrowserWebViewSession {
    // Process isolation: dedicated process pools for standard vs incognito tabs
    static let standardProcessPool = WKProcessPool()
    static let incognitoProcessPool = WKProcessPool()

    let tabID: UUID
    let isPopupConfiguration: Bool
    #if !APP_STORE
    let mediaDiscoveryBridge: BrowserMediaDiscoveryBridge
    let blobCaptureService: BrowserBlobCaptureService
    let mseCaptureService: BrowserMSECaptureService
    #endif
    let userScriptManager: BrowserUserScriptManager
    let webView: WKWebView
    let coordinator: BrowserWebViewCoordinator

    init(tabID: UUID, viewModel: BrowserViewModel, existingConfiguration: WKWebViewConfiguration? = nil) {
        self.tabID = tabID
        let tab = viewModel.tabs.first(where: { $0.id == tabID })
        let isIncognito = tab?.isIncognito ?? false
        let isDesktop = tab?.isDesktopMode ?? false

        // When WebKit supplies a popup configuration from createWebViewWith, reuse it directly
        // to preserve window.opener, window.postMessage(), window.closed, window.close(), and session cookies.
        let isPopupConfiguration = existingConfiguration != nil
        self.isPopupConfiguration = isPopupConfiguration
        let config = existingConfiguration ?? WKWebViewConfiguration()
        if !isPopupConfiguration {
            // Strict privacy isolation: use dedicated process pool and non-persistent store for incognito
            config.processPool = isIncognito ? Self.incognitoProcessPool : Self.standardProcessPool
            config.websiteDataStore = isIncognito ? WKWebsiteDataStore.nonPersistent() : .default()
        }
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = !viewModel.isPopupBlockerEnabled
#if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
#endif
        if #available(iOS 15.4, macOS 12.3, *) {
            // Allow DOM element fullscreen so custom HTML players (e.g. YouTube)
            // can expand inside the WebView instead of falling back to Apple's native video player.
            config.preferences.isElementFullscreenEnabled = true
        }
        if #available(iOS 13.0, macOS 10.15, *) {
            config.defaultWebpagePreferences.preferredContentMode = isDesktop ? .desktop : .mobile
        }
        // Append standard Safari Version/ and Safari/ tokens while keeping WebKit's native
        // device/platform token and preferredContentMode consistent for Turnstile/Cloudflare.
        config.applicationNameForUserAgent = BrowserUserAgentHelper.safariApplicationNameForUserAgent

        // Inherited popup configurations from WebKit often share the parent's WKUserContentController.
        // Only apply content-blocking rule lists and user scripts when this controller is not already managed.
        let controllerRegistry = BrowserContentControllerRegistry.shared
        let isControllerAlreadyManaged = controllerRegistry.hasInstalledContentAndScripts(for: config.userContentController)

        if !isControllerAlreadyManaged {
            // Native Content Blocking & Privacy Shields (Granular Multi-List Configuration)
            viewModel.contentBlocker.apply(
                to: config,
                isAdBlockerEnabled: viewModel.isAdBlockerEnabled,
                isTrackerBlockerEnabled: viewModel.isTrackerBlockerEnabled,
                isAnnoyanceBlockerEnabled: viewModel.isAnnoyanceBlockerEnabled,
                cookiePolicy: viewModel.cookiePolicy,
                isCurrentDomainWhitelisted: false
            )
        }

        #if !APP_STORE
        let bridge = BrowserMediaDiscoveryBridge()
        self.mediaDiscoveryBridge = bridge

        let blobCaptureService = BrowserBlobCaptureService(
            destinationDirectoryURL: viewModel.streamingDestinationDirectoryURL
                .appendingPathComponent("BlobExports", isDirectory: true)
        )
        self.blobCaptureService = blobCaptureService

        let mseCaptureService = BrowserMSECaptureService(
            destinationDirectoryURL: viewModel.streamingDestinationDirectoryURL
                .appendingPathComponent("MSEExports", isDirectory: true)
        )
        self.mseCaptureService = mseCaptureService
        #endif

        let diagHandler = BrowserDiagnosticWebKitHandler(tabID: tabID)

        let scriptManager = BrowserUserScriptManager(loadDefaultScript: false)
        // Frame-busting & anti-hijack defense (Milestone B.2)
        let frameBusting = BrowserFrameBustingDefense.makeUserScript()
        scriptManager.loadScript(
            frameBusting.source,
            id: "lid.frameBustingDefense",
            injectionTime: frameBusting.injectionTime == .atDocumentStart ? .atDocumentStart : .atDocumentEnd,
            forMainFrameOnly: frameBusting.isForMainFrameOnly
        )
        // Media playback optimization (ManagedMediaSource & playsinline activation)
        let mediaOpt = BrowserMediaPlaybackOptimization.makeUserScript()
        scriptManager.loadScript(
            mediaOpt.source,
            id: "lid.mediaPlaybackOptimization",
            injectionTime: mediaOpt.injectionTime == .atDocumentStart ? .atDocumentStart : .atDocumentEnd,
            forMainFrameOnly: mediaOpt.isForMainFrameOnly
        )
        if viewModel.isAdBlockerEnabled {
            let adShield = BrowserAdShieldScriptlets.makeUserScript(whitelistedDomains: Array(viewModel.adBlockerWhitelistedDomains))
            scriptManager.loadScript(
                adShield.source,
                id: "lid.adShieldScriptlets",
                injectionTime: adShield.injectionTime == .atDocumentStart ? .atDocumentStart : .atDocumentEnd,
                forMainFrameOnly: adShield.isForMainFrameOnly
            )
        }
        scriptManager.loadScript(
            BrowserLocalNetworkGuard.privateNetworkFetchGuardScript,
            id: BrowserLocalNetworkGuard.userScriptID,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        scriptManager.loadScript(
            BrowserLoginDetector.detectionScript,
            id: BrowserLoginDetector.scriptID,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        if !isControllerAlreadyManaged {
            scriptManager.inject(into: config)
            controllerRegistry.markContentAndScriptsInstalled(for: config.userContentController)
        }
        self.userScriptManager = scriptManager
        if #available(iOS 14.5, macOS 11.3, *) {
            config.upgradeKnownHostsToHTTPS = true
        }

        let webView = LIDBrowserWKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.onSearchSelectedText = { [weak viewModel] selectedText in
            Task { @MainActor in
                viewModel?.searchSelectedTextInCurrentTab(selectedText)
            }
        }
        #if os(iOS)
        if #available(iOS 16.0, *) {
            webView.isFindInteractionEnabled = true
        }
        #endif
        // Use WKWebView's native User-Agent for both mobile and desktop modes so Cloudflare
        // Turnstile sees a consistent engine/UA match; desktop mode is driven by preferredContentMode.
        webView.customUserAgent = nil
        self.webView = webView
        let coordinator = BrowserWebViewCoordinator(viewModel: viewModel, tabID: tabID)
        self.coordinator = coordinator
        controllerRegistry.register(
            webView: webView,
            tabID: tabID,
            coordinator: coordinator,
            diagHandler: diagHandler,
            on: config.userContentController
        )
        webView.navigationDelegate = coordinator
        #if canImport(UIKit)
        BrowserFullscreenDiagnosticObserver.shared.start()
        BrowserFullscreenDiagnosticObserver.shared.track(tabID: tabID, webView: webView)
        #endif
        webView.uiDelegate = coordinator
        #if os(iOS)
        webView.scrollView.delegate = coordinator
        webView.scrollView.panGestureRecognizer.addTarget(
            coordinator,
            action: #selector(BrowserWebViewCoordinator.handleWebViewPan(_:))
        )
        #endif
        coordinator.setupProgressObserver(for: webView)

        // Automatically load restored URL exactly once for independently created tabs.
        // For WebKit-supplied popup configurations, let WebKit perform the original navigation
        // so POST bodies, auth parameters, and about:blank -> JS redirects are preserved.
        if !isPopupConfiguration,
           let url = tab?.url,
           webView.url == nil,
           url.absoluteString != "about:blank" {
            webView.load(URLRequest(url: url))
        }
    }

    func tearDown() {
        coordinator.invalidateObservers()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        #if os(iOS)
        webView.scrollView.panGestureRecognizer.removeTarget(
            coordinator,
            action: #selector(BrowserWebViewCoordinator.handleWebViewPan(_:))
        )
        webView.scrollView.delegate = nil
        #endif
        let controller = webView.configuration.userContentController
        let isLastOwner = BrowserContentControllerRegistry.shared.unregister(webView: webView, from: controller)
        if isLastOwner {
            controller.removeAllUserScripts()
            userScriptManager.clearInjectedTracking(for: controller)
        }
#if !APP_STORE
        mediaDiscoveryBridge.reset()
#endif
    }
}

// MARK: - WKNavigationDelegate & WKUIDelegate Coordinator

public final class BrowserWebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    static let userIntentMessageHandlerName = "lidUserIntentBridge"
    private static let trustedGestureMaxAge: TimeInterval = 4.0

    public weak var viewModel: BrowserViewModel?
    let tabID: UUID?
    var progressObserver: NSKeyValueObservation?
    var fullscreenStateObserver: NSKeyValueObservation?
    private var lastObservedWebFullscreenActive: Bool = false
    var navigationObservers: [NSKeyValueObservation] = []
    let redirectLoopDetector = BrowserRedirectLoopDetector()
    private var hasPendingServerRedirect: Bool = false
    private var lastProgrammaticReloadURL: String?
    var lastScrollOffsetY: CGFloat = 0
    #if os(iOS)
    private var panReferenceTranslationY: CGFloat = 0
    private var isPanTrackingDisabledForGesture = false
    #endif

    // Single-use trusted user-gesture evidence scoped to this tab's current navigation generation
    private var lastTrustedGesture: (timestamp: Date, generation: UInt64, isAuthControl: Bool)?

    // Navigation generation to drop late/stale callbacks from superseded navigations
    public private(set) var navigationGeneration: UInt64 = 0
    public private(set) var activeNavigationTarget: URL?
    private var httpsUpgradeFallbackHosts: Set<String> = []
    private var approvedLocalNetworkHosts: Set<String> = []
    private var pendingHTTPSUpgrades: [String: URL] = [:]

    public init(viewModel: BrowserViewModel, tabID: UUID? = nil) {
        self.viewModel = viewModel
        self.tabID = tabID
        super.init()
    }

    deinit {
        invalidateObservers()
    }

    public func invalidateObservers() {
        progressObserver?.invalidate()
        progressObserver = nil
        navigationObservers.forEach { $0.invalidate() }
        navigationObservers.removeAll()
        #if os(iOS)
        if #available(iOS 16.0, *) {
            fullscreenStateObserver?.invalidate()
            fullscreenStateObserver = nil
        }
        #endif
    }

    public func startNavigation(generation: UInt64, target: URL?) {
        self.navigationGeneration = generation
        self.activeNavigationTarget = target
        self.lastTrustedGesture = nil
    }

    public func setupProgressObserver(for webView: WKWebView) {
        invalidateObservers()
        #if os(iOS)
        if #available(iOS 16.0, *) {
            lastObservedWebFullscreenActive = webView.fullscreenState != .notInFullscreen
            fullscreenStateObserver = webView.observe(\.fullscreenState, options: [.new]) { [weak self] wv, _ in
                let rawState = wv.fullscreenState.rawValue
                let isActive = wv.fullscreenState != .notInFullscreen
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let wasActive = self.lastObservedWebFullscreenActive
                    if wasActive == isActive {
                        return
                    }
                    self.lastObservedWebFullscreenActive = isActive
                    LIDOrientationManager.shared.isWebFullscreenActive = isActive
                    if let vm = self.viewModel {
                        let shouldBlockPopups = isActive && vm.isPopupBlockerEnabled
                        vm.contentBlocker.setFullscreenPopupBlockingEnabled(
                            shouldBlockPopups,
                            on: wv.configuration.userContentController
                        )
                    }
                    let inWindow = wv.window != nil
                    let hidden = wv.isHidden
                    let alpha = String(format: "%.2f", Double(wv.alpha))
                    PipelineLogger.shared.log(
                        stage: .browser,
                        message: "[FullscreenDiag] WKWebView fullscreenState=\(rawState) active=\(isActive) wasActive=\(wasActive) tabID=\(self.tabID?.uuidString ?? "none") inWindow=\(inWindow) hidden=\(hidden) alpha=\(alpha)"
                    )
                    wv.window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                    if !isActive && !LIDOrientationManager.shared.isPlayerActive {
                        let interfaceOrientation = wv.window?.windowScene?.interfaceOrientation
                        let isCurrentlyLandscape = (interfaceOrientation == .landscapeLeft || interfaceOrientation == .landscapeRight)
                        if isCurrentlyLandscape {
                            // Wait briefly so WebKit finishes dismissing WKFullScreenViewController before rotating.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                guard !LIDOrientationManager.shared.isWebFullscreenActive,
                                      !LIDOrientationManager.shared.isPlayerActive else { return }
                                LIDOrientationManager.shared.restorePortrait(session: "WEB_FULLSCREEN_EXIT")
                            }
                        }
                    }
                }
            }
        }
        #endif
        progressObserver = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor in
                guard let self, let vm = self.viewModel else { return }
                if let tabID = self.tabID {
                    vm.updateWebViewProgress(for: tabID, webView: wv)
                } else {
                    vm.estimatedProgress = wv.estimatedProgress
                }
            }
        }
        let handleHistoryChange: @Sendable (WKWebView) -> Void = { [weak self] wv in
            Task { @MainActor in
                guard let self, let vm = self.viewModel else { return }
                if let tabID = self.tabID {
                    vm.updateWebViewNavigationHistory(for: tabID, webView: wv)
                } else {
                    vm.canGoBack = wv.canGoBack
                    vm.canGoForward = wv.canGoForward
                    if let url = wv.url, url.absoluteString != "about:blank" {
                        vm.currentURL = url
                        vm.urlInputText = url.absoluteString
                    }
                }
            }
        }
        navigationObservers = [
            webView.observe(\.canGoBack, options: [.new]) { wv, _ in handleHistoryChange(wv) },
            webView.observe(\.canGoForward, options: [.new]) { wv, _ in handleHistoryChange(wv) },
            webView.observe(\.url, options: [.new]) { wv, _ in handleHistoryChange(wv) }
        ]
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        let gen: UInt64
        if let vm = self.viewModel, let tabID = self.tabID {
            gen = vm.nextNavigationGeneration(for: tabID, target: webView.url)
        } else {
            navigationGeneration &+= 1
            gen = navigationGeneration
        }
        self.navigationGeneration = gen
        self.activeNavigationTarget = webView.url
        let capturedGen = gen

        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Provisional navigation started (gen \(gen))",
            url: webView.url,
            tabID: tabID
        )
        Task { @MainActor [weak self] in
            guard let self = self, let vm = self.viewModel else { return }
            guard self.navigationGeneration == capturedGen else { return }
            if let tabID = self.tabID {
                guard vm.isNavigationCurrent(tabID: tabID, generation: capturedGen, url: webView.url) else { return }
                vm.updateWebViewState(
                    for: tabID,
                    webView: webView,
                    url: webView.url,
                    title: nil,
                    isLoading: true,
                    generation: capturedGen
                )
                #if !APP_STORE
                vm.resetMediaDiscovery(for: tabID)
                #endif
                vm.errorMessage = nil
                return
            }
            #if !APP_STORE
            if let activeID = vm.activeTabID {
                vm.resetMediaDiscovery(for: activeID)
            }
            #endif
            vm.isLoading = true
            vm.errorMessage = nil
#if !APP_STORE
            vm.mediaDiscoveryBridge.reset()
#endif
            if let url = webView.url, url.absoluteString != "about:blank" {
                vm.currentURL = url
                vm.urlInputText = url.absoluteString
            }
            vm.canGoBack = webView.canGoBack
            vm.canGoForward = webView.canGoForward
        }
    }

    private func navDiagLabel(for url: URL?) -> String {
        guard let url else { return "nil" }
        let scheme = url.scheme ?? ""
        let host = url.host ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        if scheme == "http" || scheme == "https" {
            return "\(scheme)://\(host)\(path)"
        }
        return "\(scheme):\(host)\(path)"
    }

    public func webView(
        _ webView: WKWebView,
        didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
    ) {
        hasPendingServerRedirect = true
        PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] serverRedirect url=\(navDiagLabel(for: webView.url)) lastReload=\(lastProgrammaticReloadURL != nil)")
        BrowserDiagnosticLogger.shared.log(
            category: .redirect,
            message: "Server redirect received",
            url: webView.url,
            tabID: tabID
        )
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasPendingServerRedirect = false
        lastProgrammaticReloadURL = nil
        let capturedGen = self.navigationGeneration
        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Navigation content committed (gen \(capturedGen))",
            url: webView.url,
            tabID: tabID
        )

        redirectLoopDetector.reset()

        if let host = webView.url?.host, let vm = viewModel {
            if let tabID = self.tabID {
                guard vm.isNavigationCurrent(tabID: tabID, generation: capturedGen, url: webView.url) else { return }
#if !APP_STORE
                vm.discoveryCoordinator.cancelInFlightProbes(for: tabID)
                vm.discoveryCoordinator.setNavigationGeneration(capturedGen, for: tabID)
                vm.discoveryCoordinator.nextDocumentGeneration(for: tabID)
#endif
            }
            vm.recordTabOrigin(host, for: tabID)
            var isPopup = false
            if let tabID = self.tabID {
                isPopup = vm.webViewSession(for: tabID).isPopupConfiguration
                PipelineLogger.shared.log(
                    stage: .browser,
                    message: "[OAuthDiag] didCommit tabID=\(tabID.uuidString) isPopup=\(isPopup) gen=\(capturedGen) url=\(BrowserNavigationDiagnosticDetails.redactedOriginAndPath(webView.url))"
                )
            }
            // Avoid churning content rule lists on a popup sharing the parent's WKUserContentController.
            if !isPopup {
                let isWhitelisted = vm.isDomainShieldDisabled(host, for: tabID)
                vm.contentBlocker.update(
                    for: webView,
                    isAdBlockerEnabled: vm.isAdBlockerEnabled,
                    isTrackerBlockerEnabled: vm.isTrackerBlockerEnabled,
                    isAnnoyanceBlockerEnabled: vm.isAnnoyanceBlockerEnabled,
                    cookiePolicy: vm.cookiePolicy,
                    isCurrentDomainWhitelisted: isWhitelisted
                )
            }
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentURL = webView.url
        if let key = currentURL?.absoluteString {
            pendingHTTPSUpgrades.removeValue(forKey: key)
        }
        let capturedGen = self.navigationGeneration
        let sanitizedCurrent = BrowserNavigationDiagnosticDetails.redactedOriginAndPath(currentURL)
        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Navigation finished (gen \(capturedGen)): \(webView.title ?? "")",
            url: currentURL,
            tabID: tabID,
            details: ["title": webView.title ?? ""]
        )
        if let tabID {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, let vm = self.viewModel else { return }
                let isPopup = vm.webViewSession(for: tabID).isPopupConfiguration
                PipelineLogger.shared.log(
                    stage: .browser,
                    message: "[OAuthDiag] didFinish tabID=\(tabID.uuidString) isPopup=\(isPopup) gen=\(capturedGen) url=\(sanitizedCurrent)"
                )
                if isPopup {
                    let probe = """
                    (function() {
                        var hasOpener = false;
                        var openerClosed = 'none';
                        try {
                            hasOpener = window.opener !== null && window.opener !== undefined;
                            if (hasOpener) { openerClosed = String(Boolean(window.opener.closed)); }
                        } catch (e) {
                            openerClosed = 'cross-origin';
                        }
                        return {
                            hasOpener: hasOpener,
                            openerClosed: openerClosed,
                            hasPostMessage: typeof window.postMessage === 'function',
                            bodyLen: document && document.body ? (document.body.innerText || '').trim().length : -1
                        };
                    })();
                    """
                    if let info = try? await webView.evaluateJavaScript(probe) as? [String: Any] {
                        PipelineLogger.shared.log(
                            stage: .browser,
                            message: "[OAuthDiag] popupState tabID=\(tabID.uuidString) hasOpener=\(info["hasOpener"] ?? "?") openerClosed=\(info["openerClosed"] ?? "?") hasPostMessage=\(info["hasPostMessage"] ?? "?") bodyLen=\(info["bodyLen"] ?? "?") url=\(sanitizedCurrent)"
                        )
                    }
                }
            }
        }

        // Inspect and capture session snapshot (User-Agent, language, and all cookies by domain)
        Task { @MainActor [weak self] in
            guard let self, self.navigationGeneration == capturedGen else { return }
            let snapshot = await DownloadRequestEnricher.snapshot(from: webView)
            BrowserDiagnosticLogger.shared.log(
                category: .cookie,
                message: "Browser session snapshot captured with \(snapshot.allCookies.count) cookies across \(snapshot.cookiesByDomain.count) domains and UA: \(snapshot.userAgent)",
                url: currentURL,
                tabID: self.tabID,
                details: ["domains": snapshot.cookiesByDomain.keys.joined(separator: ", ")]
            )
        }

        Task { @MainActor [weak self] in
            guard let self = self, let vm = self.viewModel else { return }
            guard self.navigationGeneration == capturedGen else { return }
            if let tabID = self.tabID {
                guard vm.isNavigationCurrent(tabID: tabID, generation: capturedGen, url: webView.url) else { return }
                vm.updateWebViewState(
                    for: tabID,
                    webView: webView,
                    url: webView.url,
                    title: webView.title,
                    isLoading: false,
                    generation: capturedGen
                )
                #if !APP_STORE
                if tabID == vm.activeTabID {
                    vm.inspectCurrentPageResources()
                }
                #endif
                return
            }
            vm.isLoading = false
            if let url = webView.url, url.absoluteString != "about:blank" {
                vm.currentURL = url
                vm.urlInputText = url.absoluteString
            }
            vm.pageTitle = webView.title ?? ""
            vm.canGoBack = webView.canGoBack
            vm.canGoForward = webView.canGoForward
        }
    }

    public func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        BrowserDiagnosticLogger.shared.log(
            category: .challenge,
            message: "Authentication challenge received for host: \(challenge.protectionSpace.host)",
            url: webView.url,
            tabID: tabID,
            details: [
                "host": challenge.protectionSpace.host,
                "method": challenge.protectionSpace.authenticationMethod,
                "previousFailures": "\(challenge.previousFailureCount)"
            ]
        )
        // HTTPS Certificate validation and user override handling (Milestone B.2)
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust {
            let resolver = BrowserAuthChallengeResolver(completionHandler: completionHandler)
            let host = challenge.protectionSpace.host
            let decisionStore = viewModel?.certificateDecisionStore ?? BrowserCertificateDecisionStore()
            if decisionStore.isHostAllowedForSession(host) {
                resolver.resolve(.useCredential, credential: URLCredential(trust: serverTrust))
                return
            }

            var secError: CFError?
            let isTrusted = SecTrustEvaluateWithError(serverTrust, &secError)
            if isTrusted {
                resolver.resolve(.performDefaultHandling)
                return
            }

            let errorMsg = secError.map { CFErrorCopyDescription($0) as String }
                ?? "The security certificate for this server is untrusted, expired, or invalid."

            Task { @MainActor [weak self] in
                guard let self, let vm = self.viewModel else {
                    resolver.cancel()
                    return
                }
                // Do not present interactive certificate warnings for background tabs.
                if let tabID = self.tabID, let activeID = vm.activeTabID, tabID != activeID {
                    resolver.cancel()
                    return
                }
                // Cancel any previously pending certificate prompt before replacing it.
                if let existing = vm.certificateWarningPrompt {
                    vm.certificateWarningPrompt = nil
                    existing.onCancel()
                }
                vm.certificateWarningPrompt = BrowserCertificatePrompt(
                    host: host,
                    message: "Your connection to '\(host)' is not private (\(errorMsg)). Attackers might be trying to steal your credentials or personal information.",
                    onProceed: {
                        decisionStore.allowHostForSession(host)
                        resolver.resolve(.useCredential, credential: URLCredential(trust: serverTrust))
                    },
                    onCancel: {
                        resolver.cancel()
                    }
                )
            }
            return
        }

        let authHandler = viewModel?.authenticationHandler ?? BrowserAuthenticationHandler()
        authHandler.handleChallenge(
            challenge,
            targetPageURL: webView.url,
            completionHandler: completionHandler
        )
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        let capturedGen = self.navigationGeneration
        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Navigation failed (gen \(capturedGen)): \(error.localizedDescription)",
            url: webView.url,
            tabID: tabID,
            details: [
                "domain": nsError.domain,
                "code": "\(nsError.code)",
                "isCancelled": "\(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)"
            ]
        )
        if let vm = self.viewModel, let tabID = self.tabID {
            guard vm.isNavigationCurrent(tabID: tabID, generation: capturedGen, url: webView.url) else {
                BrowserDiagnosticLogger.shared.log(
                    category: .navigation,
                    message: "Ignored didFail from stale navigation generation \(capturedGen)",
                    url: webView.url,
                    tabID: tabID
                )
                return
            }
        }
        handleNavigationError(error, webView: webView, generation: capturedGen)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        hasPendingServerRedirect = false
        lastProgrammaticReloadURL = nil
        let nsError = error as NSError
        let failedURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url
        if let failedURL,
           let originalHTTP = pendingHTTPSUpgrades.removeValue(forKey: failedURL.absoluteString) {
            if BrowserURLResolver.shouldFallbackFromHTTPSUpgrade(error: nsError) {
                if let host = originalHTTP.host?.lowercased() {
                    httpsUpgradeFallbackHosts.insert(host)
                }
                BrowserDiagnosticLogger.shared.log(
                    category: .navigation,
                    message: "HTTPS upgrade failed; falling back to HTTP for \(originalHTTP.host ?? originalHTTP.absoluteString)",
                    url: originalHTTP,
                    tabID: tabID
                )
                webView.load(URLRequest(url: originalHTTP))
                return
            } else {
                BrowserDiagnosticLogger.shared.log(
                    category: .navigation,
                    message: "Blocked HTTPS-to-HTTP downgrade due to TLS/cancellation error (\(nsError.code)) for \(originalHTTP.host ?? originalHTTP.absoluteString)",
                    url: failedURL,
                    tabID: tabID
                )
            }
        }
        let capturedGen = self.navigationGeneration
        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Provisional navigation failed (gen \(capturedGen)): \(error.localizedDescription)",
            url: webView.url,
            tabID: tabID,
            details: [
                "domain": nsError.domain,
                "code": "\(nsError.code)",
                "isCancelled": "\(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)"
            ]
        )
        if let vm = self.viewModel, let tabID = self.tabID {
            guard vm.isNavigationCurrent(tabID: tabID, generation: capturedGen, url: webView.url) else {
                BrowserDiagnosticLogger.shared.log(
                    category: .navigation,
                    message: "Ignored didFailProvisionalNavigation from stale navigation generation \(capturedGen)",
                    url: webView.url,
                    tabID: tabID
                )
                return
            }
        }
        handleNavigationError(error, webView: webView, generation: capturedGen)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let inWindow = webView.window != nil
        #if canImport(UIKit)
        let webViewAlpha = String(format: "%.2f", Double(webView.alpha))
        #else
        let webViewAlpha = String(format: "%.2f", Double(webView.alphaValue))
        #endif
        BrowserDiagnosticLogger.shared.log(
            category: .processTermination,
            message: "[FullscreenDiag] WebContent process terminated (inWindow=\(inWindow)). Triggering reload.",
            url: webView.url,
            tabID: tabID,
            details: [
                "webViewInWindow": "\(inWindow)",
                "webViewHidden": "\(webView.isHidden)",
                "webViewAlpha": webViewAlpha
            ]
        )
        #if !APP_STORE
        Task { @MainActor [weak self] in
            guard let self, let tabID = self.tabID else { return }
            self.viewModel?.handleBlobProcessTermination(for: tabID)
            self.viewModel?.handleMSEProcessTermination(for: tabID)
        }
        #endif
        guard webView.url != nil else { return }
        webView.reload()
    }

    private func presentLocalNetworkWarning(for targetURL: URL, in webView: WKWebView) {
        let message = BrowserLocalNetworkGuard.warningMessage(for: targetURL)
        let host = BrowserLocalNetworkGuard.normalizedHost(from: targetURL)
        #if canImport(UIKit)
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, let webView else { return }
            let alert = UIAlertController(
                title: "Connecting to a Local Network",
                message: message,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self, weak webView] _ in
                guard let self, let webView else { return }
                if let host {
                    self.approvedLocalNetworkHosts.insert(host)
                }
                webView.load(URLRequest(url: targetURL))
            })
            var presenter: UIViewController? = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?.rootViewController
            while let presented = presenter?.presentedViewController {
                presenter = presented
            }
            presenter?.present(alert, animated: true)
        }
        #else
        if let host {
            approvedLocalNetworkHosts.insert(host)
        }
        webView.load(URLRequest(url: targetURL))
        #endif
    }

    func handleErrorInternal(_ error: Error) {
        let nsError = error as NSError
        // Ignore NSURLErrorCancelled (-999), emitted on redirection or intentional user stops
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        // Ignore WebKit plugin handoff (204) and frame load interrupted by policy (102)
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 204 || nsError.code == 102) {
            return
        }
        Task { @MainActor [weak self] in
            guard let self = self, let vm = self.viewModel else { return }
            vm.isLoading = false
            vm.errorMessage = error.localizedDescription
        }
    }

    func handleNavigationError(_ error: Error, webView: WKWebView, generation: UInt64? = nil) {
        if let tabID {
            Task { @MainActor [weak self] in
                self?.viewModel?.handleWebViewError(error, for: tabID, webView: webView, generation: generation)
            }
        } else {
            handleErrorInternal(error)
        }
    }

    // MARK: - WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let destURL = navigationAction.request.url
        let isPopupBlockerEnabled = viewModel?.isPopupBlockerEnabled ?? true
        let redirectBlockedDomains = Array(viewModel?.redirectBlockedDomains ?? [])
        let redirectAllowedDomains = Array(viewModel?.redirectAllowedDomains ?? [])
        let isUserInitiated = BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: navigationAction.navigationType.rawValue,
            destinationURL: destURL,
            currentURL: webView.url,
            redirectAllowedDomains: redirectAllowedDomains
        )

        let hasRecentTrustedGesture: Bool
        let isAuthControlGesture: Bool
        if let gesture = lastTrustedGesture,
           gesture.generation == navigationGeneration,
           Date().timeIntervalSince(gesture.timestamp) <= Self.trustedGestureMaxAge {
            hasRecentTrustedGesture = true
            isAuthControlGesture = gesture.isAuthControl
        } else {
            hasRecentTrustedGesture = false
            isAuthControlGesture = false
        }

        let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: destURL,
            currentURL: webView.url,
            isUserInitiated: isUserInitiated,
            isPopupBlockerEnabled: isPopupBlockerEnabled,
            redirectBlockedDomains: redirectBlockedDomains,
            redirectAllowedDomains: redirectAllowedDomains,
            hasRecentTrustedGesture: hasRecentTrustedGesture,
            isAuthControlGesture: isAuthControlGesture
        )

        let usedAuthGesture = !isUserInitiated &&
            decision == .openInNewTab &&
            BrowserPopupPolicyEvaluator.isAuthorizedAuthenticationPopup(
                destinationURL: destURL,
                currentURL: webView.url,
                hasRecentTrustedGesture: hasRecentTrustedGesture,
                isAuthControlGesture: isAuthControlGesture,
                redirectBlockedDomains: redirectBlockedDomains
            )
        if usedAuthGesture {
            // Single-use consumption so one click cannot authorize multiple unrelated popups.
            lastTrustedGesture = nil
        }

        PipelineLogger.shared.log(
            stage: .browser,
            message: "[NavDiag] createWebViewWith url=\(BrowserNavigationDiagnosticDetails.redactedOriginAndPath(destURL)) srcOrigin=\(navigationAction.sourceFrame.securityOrigin.host) srcMain=\(navigationAction.sourceFrame.isMainFrame) navType=\(navigationAction.navigationType.rawValue) targetFrame=\(navigationAction.targetFrame == nil ? "nil" : "non-nil") userInit=\(isUserInitiated) gesture=\(hasRecentTrustedGesture) authCtrl=\(isAuthControlGesture) autoAuth=\(usedAuthGesture) decision=\(decision)"
        )

        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "createWebViewWith decision: \(decision)",
            url: destURL,
            tabID: tabID,
            details: [
                "targetFrame": navigationAction.targetFrame == nil ? "nil" : "non-nil",
                "navigationType": "\(navigationAction.navigationType.rawValue)",
                "isUserInitiated": "\(isUserInitiated)"
            ]
        )

        switch decision {
        case .openInNewTab:
            let inAppURL = destURL.map { BrowserUniversalLinkGuard.resolveInAppURL(for: $0) }
            if let vm = viewModel {
                // Return the real child WKWebView created with WebKit's supplied configuration
                // so window.opener, postMessage(), window.closed, and window.close() remain intact.
                return vm.createPopupTab(with: configuration, initialURL: inAppURL, parentTabID: tabID)
            }
            return nil

        case .allowSameTab:
            webView.load(navigationAction.request)
            return nil

        case .blockPopunder:
            BrowserDiagnosticLogger.shared.log(
                category: .policy,
                message: "Blocked advertisement popunder to: \(destURL?.host ?? "")",
                url: destURL,
                tabID: tabID
            )
            return nil

        case .promptConfirmation(let reason, let isSuspicious):
            if let destURL = destURL {
                Task { @MainActor [weak self] in
                    self?.viewModel?.promptRedirectConfirmation(
                        destinationURL: destURL,
                        originURL: webView.url,
                        sourceTabID: self?.tabID,
                        reason: reason,
                        isSuspicious: isSuspicious
                    )
                }
            }
            return nil

        case .promptExternalScheme(let isSuspicious):
            if let destURL = destURL {
                Task { @MainActor [weak self] in
                    self?.viewModel?.promptRedirectConfirmation(
                        destinationURL: destURL,
                        originURL: webView.url,
                        sourceTabID: self?.tabID,
                        reason: .externalAppScheme,
                        isSuspicious: isSuspicious
                    )
                }
            }
            return nil
        }
    }

    public func webViewDidClose(_ webView: WKWebView) {
        guard let tabID else { return }
        PipelineLogger.shared.log(
            stage: .browser,
            message: "[NavDiag] webViewDidClose tabID=\(tabID.uuidString)"
        )
        Task { @MainActor [weak self] in
            self?.viewModel?.returnToParentAndCloseChild(tabID: tabID)
        }
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        BrowserDiagnosticLogger.shared.log(
            category: .challenge,
            message: "JavaScript alert panel: \(message)",
            url: frame.request.url,
            tabID: tabID
        )
        completionHandler()
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        BrowserDiagnosticLogger.shared.log(
            category: .challenge,
            message: "JavaScript confirm panel: \(message)",
            url: frame.request.url,
            tabID: tabID
        )
        completionHandler(true)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        BrowserDiagnosticLogger.shared.log(
            category: .challenge,
            message: "JavaScript prompt panel: \(prompt)",
            url: frame.request.url,
            tabID: tabID
        )
        let pHandler = viewModel?.promptHandler ?? BrowserPromptHandler()
        pHandler.handlePrompt(
            prompt: prompt,
            defaultText: defaultText,
            frameURL: frame.request.url,
            completionHandler: completionHandler
        )
    }

    @available(iOS 15.0, macOS 12.0, *)
    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let permType: BrowserPermissionType
        switch type {
        case .camera: permType = .camera
        case .microphone: permType = .microphone
        case .cameraAndMicrophone: permType = .cameraAndMicrophone
        @unknown default: permType = .cameraAndMicrophone
        }
        decideWebKitPermission(
            type: permType,
            origin: origin,
            frame: frame,
            logPrefix: "media capture",
            decisionHandler: decisionHandler
        )
    }

    @available(iOS 17.4, macOS 14.4, *)
    public func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decideWebKitPermission(
            type: .geolocation,
            origin: origin,
            frame: frame,
            logPrefix: "geolocation",
            decisionHandler: decisionHandler
        )
    }

    @available(iOS 15.0, macOS 12.0, *)
    private func decideWebKitPermission(
        type permType: BrowserPermissionType,
        origin: WKSecurityOrigin,
        frame: WKFrameInfo,
        logPrefix: String,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let dLogger = viewModel?.diagnosticLogger ?? BrowserDiagnosticLogger.shared
        dLogger.log(
            category: .policy,
            message: "Requesting \(logPrefix) permission: \(permType.rawValue) for origin \(origin.host)",
            url: frame.request.url,
            tabID: tabID
        )

        let permCoordinator = viewModel?.permissionCoordinator ?? BrowserPermissionCoordinator()
        permCoordinator.decidePermission(
            type: permType,
            originHost: origin.host,
            frameURL: frame.request.url
        ) { decision in
            switch decision {
            case .grant: decisionHandler(.grant)
            case .deny: decisionHandler(.deny)
            case .prompt: decisionHandler(.prompt)
            }
        }
    }

#if canImport(UIKit)
    @available(iOS 13.0, *)
    public func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let linkURL = elementInfo.linkURL else {
            completionHandler(nil)
            return
        }

        let config = UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: nil
        ) { [weak self] _ in
            guard let self, let vm = self.viewModel else {
                return UIMenu(title: "", children: [])
            }

            let openAction = UIAction(
                title: "Open",
                image: UIImage(systemName: "safari")
            ) { _ in
                Task { @MainActor in
                    vm.load(url: linkURL)
                }
            }

            let openInNewTabAction = UIAction(
                title: "Open in New Tab",
                image: UIImage(systemName: "plus.square.on.square")
            ) { _ in
                Task { @MainActor in
                    vm.createNewTab(with: linkURL, isIncognito: false)
                }
            }

            let openInPrivateTabAction = UIAction(
                title: "Open in Private Tab",
                image: UIImage(systemName: "eye.slash")
            ) { _ in
                Task { @MainActor in
                    vm.createNewTab(with: linkURL, isIncognito: true)
                }
            }

            let copyAction = UIAction(
                title: "Copy Link Address",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.url = linkURL
            }

            let shareAction = UIAction(
                title: "Share Link...",
                image: UIImage(systemName: "square.and.arrow.up")
            ) { _ in
                Task { @MainActor in
                    vm.shareURL(linkURL)
                }
            }

            let downloadAction = UIAction(
                title: "Download Linked File",
                image: UIImage(systemName: "arrow.down.circle")
            ) { _ in
                let pageURL = webView.url
                let userAgent = webView.customUserAgent
                Task { @MainActor in
                    let context = BrowserRequestContext(
                        url: linkURL,
                        pageURL: pageURL,
                        userAgent: userAgent,
                        source: .directLink
                    )
                    vm.promptDownload(
                        for: linkURL,
                        suggestedFilename: nil,
                        requestContext: context
                    )
                }
            }

            return UIMenu(
                title: linkURL.absoluteString,
                children: [
                    openAction,
                    openInNewTabAction,
                    openInPrivateTabAction,
                    copyAction,
                    shareAction,
                    downloadAction
                ]
            )
        }

        completionHandler(config)
    }
#endif



    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }

        #if os(iOS)
        if LIDOrientationManager.shared.isWebFullscreenActive {
            let scheme = (url.scheme ?? "").lowercased()
            let isSafeInlineScheme = scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data"
            if !isSafeInlineScheme {
                PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Blocked external app scheme during fullscreen: \(scheme)")
                decisionHandler(.cancel, preferences)
                return
            }
            if navigationAction.targetFrame == nil {
                PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Blocked new-window navigation during fullscreen: \(url.host ?? "unknown")")
                decisionHandler(.cancel, preferences)
                return
            }
            if navigationAction.targetFrame?.isMainFrame == true,
               let currentHost = webView.url?.host?.lowercased(),
               let targetHost = url.host?.lowercased(),
               !targetHost.isEmpty,
               targetHost != currentHost,
               !targetHost.hasSuffix(".\(currentHost)") {
                PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Blocked cross-domain main-frame redirect during fullscreen: \(currentHost) -> \(targetHost)")
                decisionHandler(.cancel, preferences)
                return
            }
        }
        #endif

        BrowserDiagnosticLogger.shared.log(
            category: .policy,
            message: "Deciding policy for navigation action",
            url: url,
            tabID: tabID,
            details: [
                "method": navigationAction.request.httpMethod ?? "GET",
                "targetFrame": navigationAction.targetFrame == nil ? "nil" : "non-nil",
                "isMainFrame": "\(navigationAction.targetFrame?.isMainFrame ?? false)",
                "navigationType": "\(navigationAction.navigationType.rawValue)"
            ]
        )

        if navigationAction.targetFrame?.isMainFrame != false {
            let reloadMatch = lastProgrammaticReloadURL == url.absoluteString
            let kind: String
            if reloadMatch {
                kind = "programmaticReload"
            } else if hasPendingServerRedirect {
                kind = "serverRedirect"
            } else if navigationAction.navigationType == .linkActivated {
                kind = "linkTap"
            } else {
                kind = "other"
            }
            PipelineLogger.shared.log(
                stage: .browser,
                message: "[NavDiag] decidePolicy url=\(navDiagLabel(for: url)) kind=\(kind) navType=\(navigationAction.navigationType.rawValue) targetFrame=\(navigationAction.targetFrame == nil ? "nil" : (navigationAction.targetFrame!.isMainFrame ? "main" : "sub")) method=\(navigationAction.request.httpMethod ?? "GET") hasRedirect=\(hasPendingServerRedirect) reloadMatch=\(reloadMatch)"
            )
        }

        // Prompt before navigating from a public site to an unapproved local-network address.
        if navigationAction.targetFrame?.isMainFrame == true,
           BrowserLocalNetworkGuard.shouldWarnOnNavigation(
               from: webView.url,
               to: url,
               approvedHosts: approvedLocalNetworkHosts
           ) {
            decisionHandler(.cancel, preferences)
            presentLocalNetworkWarning(for: url, in: webView)
            return
        }

        // Try HTTPS first for main-frame GET requests to http:// URLs (falling back to HTTP if TLS fails).
        // Skip automatic HTTPS upgrade for local-network hosts so legitimate local HTTP servers keep working.
        if navigationAction.targetFrame?.isMainFrame == true,
           (navigationAction.request.httpMethod?.uppercased() ?? "GET") == "GET",
           let host = url.host?.lowercased(),
           !BrowserLocalNetworkGuard.shouldSkipHTTPSUpgrade(for: url),
           !httpsUpgradeFallbackHosts.contains(host),
           let upgradedURL = BrowserURLResolver.upgradedHTTPSURL(for: url) {
            pendingHTTPSUpgrades[upgradedURL.absoluteString] = url
            if let resolvedTabID = tabID,
               let mode = viewModel?.prepareWebsiteDisplayMode(for: upgradedURL, tabID: resolvedTabID) {
                preferences.preferredContentMode = mode == .desktop ? .desktop : .mobile
            }
            PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] branch=httpsUpgrade from=\(navDiagLabel(for: url)) to=\(navDiagLabel(for: upgradedURL)) action=cancel+load")
            decisionHandler(.cancel, preferences)
            webView.load(URLRequest(url: upgradedURL))
            return
        }

        // Subframe navigation (such as Cloudflare Turnstile iframes, about:srcdoc, about:blank)
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if !isMainFrame {
            if BrowserURLResolver.isValidWebNavigationURL(url) {
                decisionHandler(.allow, preferences)
                return
            }
        }

        // Never automatically hand off websites to external iOS apps.
        // If a page tries to navigate via an app-specific custom scheme that maps to an HTTPS web URL
        // (e.g. youtube:// -> https://www.youtube.com), keep the user inside LID Browser.
        let resolvedURL = BrowserUniversalLinkGuard.resolveInAppURL(for: url)
        if resolvedURL != url {
            PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] branch=customScheme from=\(navDiagLabel(for: url)) to=\(navDiagLabel(for: resolvedURL)) action=cancel+load")
            decisionHandler(.cancel, preferences)
            lastProgrammaticReloadURL = resolvedURL.absoluteString
            webView.load(URLRequest(url: resolvedURL))
            return
        }

        // Native download request via HTML5 <a download> attribute
        if #available(iOS 14.5, macOS 11.3, *) {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download, preferences)
                return
            }
        }

        // Redirect loop detection for actual redirect chains and automatic in-page redirects
        if isMainFrame && (hasPendingServerRedirect || (navigationAction.navigationType == .other && webView.isLoading)) {
            let loopEvaluation = redirectLoopDetector.recordNavigation(url: url)
            if loopEvaluation.isLoopDetected {
                hasPendingServerRedirect = false
                decisionHandler(.cancel, preferences)
                Task { @MainActor [weak self] in
                    self?.viewModel?.errorMessage = loopEvaluation.reason
                    self?.viewModel?.isLoading = false
                }
                return
            }
        } else if isMainFrame && navigationAction.navigationType == .linkActivated {
            hasPendingServerRedirect = false
            redirectLoopDetector.reset()
        }

        let isPopupBlockerEnabled = viewModel?.isPopupBlockerEnabled ?? true
        let originChain = viewModel?.activeTabOriginChain ?? []
        let redirectBlockedDomains = Array(viewModel?.redirectBlockedDomains ?? [])
        let redirectAllowedDomains = Array(viewModel?.redirectAllowedDomains ?? [])
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: url,
            currentURL: webView.url,
            navigationType: navigationAction.navigationType.rawValue,
            isTargetFrameNil: navigationAction.targetFrame == nil,
            isPopupBlockerEnabled: isPopupBlockerEnabled,
            originChain: originChain,
            redirectBlockedDomains: redirectBlockedDomains,
            redirectAllowedDomains: redirectAllowedDomains,
            activeNavigationTarget: activeNavigationTarget
        )

        if isMainFrame {
            PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] evaluator url=\(navDiagLabel(for: url)) decision=\(decision)")
        }

        switch decision {
        case .allowSameTab:
            if isMainFrame, url.host != nil,
               let resolvedTabID = tabID,
               let mode = viewModel?.prepareWebsiteDisplayMode(for: url, tabID: resolvedTabID) {
                preferences.preferredContentMode = mode == .desktop ? .desktop : .mobile
            }
            if let host = url.host {
                viewModel?.recordTabOrigin(host, for: tabID)
            }
            if BrowserUniversalLinkGuard.shouldReloadProgrammatically(
                url: url,
                currentURL: webView.url,
                httpMethod: navigationAction.request.httpMethod,
                isMainFrame: isMainFrame,
                navigationTypeRawValue: navigationAction.navigationType.rawValue,
                hasPendingServerRedirect: hasPendingServerRedirect,
                lastProgrammaticReloadURL: lastProgrammaticReloadURL
            ) {
                // Cancel the user-activated link or server-redirect chain (301/302/303/307/308)
                // and reload programmatically so iOS Universal Links never hijack navigation
                // away from LID Browser.
                hasPendingServerRedirect = false
                lastProgrammaticReloadURL = url.absoluteString
                PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] allowSameTab action=cancel+reload url=\(navDiagLabel(for: url))")
                decisionHandler(.cancel, preferences)
                webView.load(navigationAction.request)
            } else {
                if lastProgrammaticReloadURL == url.absoluteString {
                    lastProgrammaticReloadURL = nil
                }
                if isMainFrame {
                    PipelineLogger.shared.log(stage: .browser, message: "[NavDiag] allowSameTab action=allow url=\(navDiagLabel(for: url))")
                }
                decisionHandler(.allow, preferences)
            }

        case .openInNewTab:
            decisionHandler(.cancel, preferences)
            let inAppURL = BrowserUniversalLinkGuard.resolveInAppURL(for: url)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewModel?.createNewTab(with: inAppURL, parentTabID: self.tabID)
            }

        case .blockPopunder:
            decisionHandler(.cancel, preferences)
            BrowserDiagnosticLogger.shared.log(
                category: .policy,
                message: "Blocked advertisement redirect or popunder to: \(url.host ?? "")",
                url: url,
                tabID: tabID
            )

        case .promptConfirmation(let reason, let isSuspicious):
            decisionHandler(.cancel, preferences)
            Task { @MainActor [weak self] in
                self?.viewModel?.promptRedirectConfirmation(
                    destinationURL: url,
                    originURL: webView.url,
                    sourceTabID: self?.tabID,
                    reason: reason,
                    isSuspicious: isSuspicious
                )
            }

        case .promptExternalScheme(let isSuspicious):
            decisionHandler(.cancel, preferences)
            Task { @MainActor [weak self] in
                self?.viewModel?.promptRedirectConfirmation(
                    destinationURL: url,
                    originURL: webView.url,
                    sourceTabID: self?.tabID,
                    reason: .externalAppScheme,
                    isSuspicious: isSuspicious
                )
            }
        }
    }

    @available(iOS 14.5, macOS 11.3, *)
    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard let response = navigationResponse.response as? HTTPURLResponse,
              let url = response.url ?? navigationResponse.response.url else {
            decisionHandler(.allow)
            return
        }

        // Native Cloudflare challenge detection via `cf-mitigated: challenge` header.
        // Removes injected user scripts for this tab during the challenge and restores them
        // on the next non-challenge main-frame response. Logs redacted challenge lifecycle telemetry
        // to both BrowserDiagnosticLogger and PipelineLogger so it appears in exported diagnostic logs.
        if navigationResponse.isForMainFrame {
            let coop = response.value(forHTTPHeaderField: "Cross-Origin-Opener-Policy") ?? "none"
            let coep = response.value(forHTTPHeaderField: "Cross-Origin-Embedder-Policy") ?? "none"
            let isPopupResp: Bool = {
                guard let tabID, let vm = viewModel else { return false }
                return vm.tabSessions[tabID]?.isPopupConfiguration ?? false
            }()
            if isPopupResp || coop != "none" || coep != "none" {
                PipelineLogger.shared.log(
                    stage: .browser,
                    message: "[OAuthDiag] responseHeaders tabID=\(tabID?.uuidString ?? "nil") isPopup=\(isPopupResp) status=\(response.statusCode) mime=\(response.mimeType ?? "nil") coop=\(coop) coep=\(coep) url=\(BrowserNavigationDiagnosticDetails.redactedOriginAndPath(url))"
                )
            }
            let cfMitigated = response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased()
            let isChallenge = cfMitigated == "challenge"
            let cfRay = response.value(forHTTPHeaderField: "cf-ray") ?? "none"
            let setCookieHeader = response.value(forHTTPHeaderField: "set-cookie") ?? ""
            let issuedClearance = setCookieHeader.lowercased().contains("cf_clearance=")

            if isChallenge {
                let controller = webView.configuration.userContentController
                let removedCount = controller.userScripts.count
                controller.removeAllUserScripts()
                if let tabID {
                    viewModel?.webViewSession(for: tabID).userScriptManager.clearInjectedTracking(for: controller)
                    viewModel?.markChallengeActive(tabID)
                }
                let msg = "Cloudflare challenge detected (HTTP \(response.statusCode), cf-ray=\(cfRay), removedScripts=\(removedCount), issuedClearance=\(issuedClearance)) for \(url.host ?? "")"
                PipelineLogger.shared.log("[Cloudflare] \(msg)")
                BrowserDiagnosticLogger.shared.log(
                    category: .challenge,
                    message: msg,
                    url: url,
                    tabID: tabID,
                    details: [
                        "cfMitigated": cfMitigated ?? "none",
                        "cfRay": cfRay,
                        "issuedClearance": "\(issuedClearance)"
                    ]
                )
            } else if let tabID, viewModel?.isChallengeActive(tabID) == true {
                viewModel?.webViewSession(for: tabID).userScriptManager.install(on: webView.configuration)
                viewModel?.clearChallenge(tabID)
                let host = url.host?.lowercased() ?? ""
                let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
                cookieStore.getAllCookies { cookies in
                    let hasClearance = cookies.contains { cookie in
                        cookie.name == "cf_clearance" &&
                        (host == cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() ||
                         host.hasSuffix("." + cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()))
                    }
                    let msg = "Cloudflare challenge ended (HTTP \(response.statusCode), cf-ray=\(cfRay), issuedClearance=\(issuedClearance), hasClearanceCookie=\(hasClearance)) for \(host)"
                    PipelineLogger.shared.log("[Cloudflare] \(msg)")
                    BrowserDiagnosticLogger.shared.log(
                        category: .challenge,
                        message: msg,
                        url: url,
                        tabID: tabID,
                        details: [
                            "cfRay": cfRay,
                            "issuedClearance": "\(issuedClearance)",
                            "hasClearanceCookie": "\(hasClearance)"
                        ]
                    )
                }
            } else if issuedClearance {
                let msg = "Cloudflare cf_clearance cookie issued (HTTP \(response.statusCode), cf-ray=\(cfRay)) for \(url.host ?? "")"
                PipelineLogger.shared.log("[Cloudflare] \(msg)")
                BrowserDiagnosticLogger.shared.log(
                    category: .challenge,
                    message: msg,
                    url: url,
                    tabID: tabID,
                    details: ["cfRay": cfRay]
                )
            } else if cfRay != "none" || (url.host?.lowercased().contains("cloudflare.com") == true) {
                let scriptCount = webView.configuration.userContentController.userScripts.count
                PipelineLogger.shared.log("[Cloudflare] Main-frame response HTTP \(response.statusCode) host=\(url.host ?? "") cf-mitigated=\(cfMitigated ?? "none") cf-ray=\(cfRay) activeScripts=\(scriptCount)")
            }
        }

        // Case-insensitive header lookup for Content-Disposition and Content-Type
        var disposition: String? = nil
        var contentType: String? = nil
        for (k, v) in response.allHeaderFields {
            let keyStr = String(describing: k)
            if keyStr.caseInsensitiveCompare("Content-Disposition") == .orderedSame {
                disposition = v as? String
            } else if keyStr.caseInsensitiveCompare("Content-Type") == .orderedSame {
                contentType = v as? String
            }
        }
        if contentType == nil {
            contentType = response.mimeType
        }

        BrowserDiagnosticLogger.shared.log(
            category: .policy,
            message: "Deciding policy for navigation response (HTTP \(response.statusCode))",
            url: url,
            tabID: tabID,
            details: [
                "statusCode": "\(response.statusCode)",
                "mimeType": contentType ?? "unknown",
                "disposition": disposition ?? "none"
            ]
        )

        let outcome = BrowserNavigationResponseClassifier.evaluate(
            url: url,
            statusCode: response.statusCode,
            contentDisposition: disposition,
            contentType: contentType,
            canShowMIMEType: navigationResponse.canShowMIMEType
        )

        if outcome.isStreamingManifest, let resource = outcome.resource {
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.viewModel?.ingestMediaResource(resource, tabID: self.tabID)
            }
        }

        // Intercept top-level (main-frame) HLS stream navigations to render
        // an inline HTML5 player in the existing tab, preventing iOS WebKit
        // from presenting a full-screen native media document that dismisses
        // the tab upon closing.
        if navigationResponse.isForMainFrame && outcome.shouldPlayHLSInline {
            decisionHandler(.cancel)
            Task { @MainActor [weak self, weak webView] in
                guard let self = self, let webView = webView, let vm = self.viewModel else { return }
                vm.loadInlineHLSPlayer(
                    for: url,
                    title: outcome.suggestedFilename,
                    in: webView,
                    tabID: self.tabID
                )
            }
            return
        }

        if outcome.shouldInterceptAsDownload {
            if let vm = viewModel, vm.consumeDownloadInterceptionBypass(for: url) {
                decisionHandler(.allow)
                return
            }
            if #available(iOS 14.5, macOS 11.3, *) {
                // Use native WebKit download conversion to resolve redirects and server filename
                decisionHandler(.download)
            } else {
                // Fallback: cancel rendering and prompt directly
                decisionHandler(.cancel)
                Task { @MainActor [weak self] in
                    guard let self = self, let vm = self.viewModel else { return }
                    vm.captureBrowserRequestContext(
                        for: url,
                        pageURL: webView.url,
                        webView: webView,
                        source: .nativeInterception
                    ) { context in
                        vm.promptDownload(
                            for: url,
                            suggestedFilename: outcome.suggestedFilename,
                            requestContext: context
                        )
                    }
                }
            }
        } else {
            decisionHandler(.allow)
        }
    }

    @available(iOS 14.5, macOS 11.3, *)
    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    // MARK: - WKDownloadDelegate (Native Interception & Handoff)

    @available(iOS 14.5, macOS 11.3, *)
    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        // Resolve original and final redirected URLs
        let originalURL = download.originalRequest?.url ?? response.url
        let finalURL = response.url ?? originalURL

        // Halt WebKit internal disk download to prevent duplicate downloading and bypassing coordinator
        completionHandler(nil)

        guard let destinationURL = finalURL, BrowserURLResolver.isValidDownloadURL(destinationURL) else {
            return
        }

        Task { @MainActor [weak self] in
            guard let self = self,
                  let vm = self.viewModel,
                  let browser = vm.webView(for: self.tabID) else { return }
            vm.captureBrowserRequestContext(
                for: destinationURL,
                pageURL: browser.url,
                webView: browser,
                source: .nativeInterception,
                customHeaders: download.originalRequest?.allHTTPHeaderFields ?? [:]
            ) { context in
                vm.handleNativeDownloadHandoff(
                    originalURL: originalURL ?? destinationURL,
                    finalURL: destinationURL,
                    suggestedFilename: suggestedFilename,
                    mimeType: response.mimeType,
                    expectedLength: response.expectedContentLength > 0 ? response.expectedContentLength : nil,
                    source: .nativeWebKitDownload,
                    requestContext: context
                )
            }
        }
    }

    @available(iOS 14.5, macOS 11.3, *)
    public func download(
        _ download: WKDownload,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void
    ) {
        // Preserve valid HTTP/HTTPS redirects during download resolution
        if let newURL = request.url, BrowserURLResolver.isValidDownloadURL(newURL) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    @available(iOS 14.5, macOS 11.3, *)
    public func download(
        _ download: WKDownload,
        didFailWithError error: Error,
        resumeData: Data?
    ) {
        // Ignore intentional cancellations during handoff to DownloadCoordinator
        if BrowserDownloadInterceptionManager.isIntentionalHandoffCancellation(error) {
            return
        }

        Task { @MainActor [weak self] in
            self?.viewModel?.errorMessage = "Download preparation failed: \(error.localizedDescription)"
        }
    }

    @available(iOS 14.5, macOS 11.3, *)
    public func downloadDidFinish(_ download: WKDownload) {
        // WebKit download finished
    }
}

extension BrowserWebViewCoordinator: WKScriptMessageHandler {
    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let tabID else { return }
        let body = message.body
        if message.name == BrowserLoginDetector.messageHandlerName {
            let capturedGen = navigationGeneration
            Task { @MainActor [weak viewModel] in
                viewModel?.handleCredentialBridgeMessage(body, tabID: tabID, navigationGeneration: capturedGen)
            }
        } else if message.name == BrowserTranslationDOMBridge.messageHandlerName {
            Task { @MainActor [weak viewModel] in
                viewModel?.handleTranslationBridgeMessage(body, tabID: tabID)
            }
        } else if message.name == Self.userIntentMessageHandlerName,
                  let dict = body as? [String: Any] {
            let isAuthControl = (dict["isAuthControl"] as? Bool) ?? false
            lastTrustedGesture = (timestamp: Date(), generation: navigationGeneration, isAuthControl: isAuthControl)
        }
    }
}

#if os(iOS)
extension BrowserWebViewCoordinator: UIScrollViewDelegate {
    private static let panToolbarToggleThreshold: CGFloat = 34

    /// Observes vertical finger movement on the WebView's existing native pan gesture
    /// without consuming touches, so controls collapse/expand even on non-scrollable pages.
    @objc func handleWebViewPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            panReferenceTranslationY = pan.translation(in: pan.view).y
            isPanTrackingDisabledForGesture = pan.numberOfTouches > 1
        case .changed:
            if pan.numberOfTouches > 1 {
                isPanTrackingDisabledForGesture = true
                return
            }
            guard !isPanTrackingDisabledForGesture,
                  !LIDOrientationManager.shared.isWebFullscreenActive else { return }

            let translation = pan.translation(in: pan.view)
            let absX = abs(translation.x)
            let deltaY = translation.y - panReferenceTranslationY

            // Preserve horizontal swipes (back/forward navigation, carousels).
            if absX > abs(translation.y) && absX > 12 {
                isPanTrackingDisabledForGesture = true
                return
            }

            if deltaY <= -Self.panToolbarToggleThreshold {
                panReferenceTranslationY = translation.y
                viewModel?.setToolbarCollapsed(true)
            } else if deltaY >= Self.panToolbarToggleThreshold {
                panReferenceTranslationY = translation.y
                viewModel?.setToolbarCollapsed(false)
            }
        case .ended, .cancelled, .failed:
            panReferenceTranslationY = 0
            isPanTrackingDisabledForGesture = false
        default:
            break
        }
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        lastScrollOffsetY = scrollView.contentOffset.y
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !LIDOrientationManager.shared.isWebFullscreenActive else { return }
        guard scrollView.isDragging || scrollView.isTracking || scrollView.isDecelerating else { return }
        let y = scrollView.contentOffset.y
        if y <= 10 {
            lastScrollOffsetY = y
            viewModel?.setToolbarCollapsed(false)
            return
        }
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        if maxY > 40 && y >= maxY - 10 {
            lastScrollOffsetY = y
            return
        }
        let delta = y - lastScrollOffsetY
        if delta > 14 {
            lastScrollOffsetY = y
            viewModel?.setToolbarCollapsed(true)
        } else if delta < -14 {
            lastScrollOffsetY = y
            viewModel?.setToolbarCollapsed(false)
        }
    }
}
#endif

#if canImport(UIKit)
@MainActor
private final class BrowserFullscreenDiagnosticObserver {
    static let shared = BrowserFullscreenDiagnosticObserver()

    private var isStarted = false
    private weak var trackedWebView: WKWebView?
    private var trackedTabID: UUID?
    private var tokens: [NSObjectProtocol] = []

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let center = NotificationCenter.default
        let names: [(Notification.Name, String)] = [
            (UIDevice.orientationDidChangeNotification, "orientationDidChange"),
            (UIWindow.didBecomeKeyNotification, "windowDidBecomeKey"),
            (UIWindow.didBecomeVisibleNotification, "windowDidBecomeVisible"),
            (UIWindow.didBecomeHiddenNotification, "windowDidBecomeHidden"),
            (UIApplication.didReceiveMemoryWarningNotification, "memoryWarning")
        ]

        for (name, label) in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor in
                    self?.record(event: label, window: notification.object as? UIWindow)
                }
            }
            tokens.append(token)
        }
    }

    func track(tabID: UUID, webView: WKWebView) {
        trackedTabID = tabID
        trackedWebView = webView
    }

    private func record(event: String, window: UIWindow?) {
        let orientation = orientationDescription(UIDevice.current.orientation)
        let activeWindow = window ?? trackedWebView?.window ?? keyWindow()
        let windowClass = activeWindow.map { String(describing: type(of: $0)) } ?? "none"
        let topPresented = topPresentedControllerClass(from: activeWindow?.rootViewController)
        let playerActive = LIDOrientationManager.shared.isPlayerActive
        let webViewInWindow = trackedWebView?.window != nil
        let webViewHidden = trackedWebView?.isHidden ?? true
        let webViewAlpha = trackedWebView.map { String(format: "%.2f", Double($0.alpha)) } ?? "n/a"

        var details: [String: String] = [
            "event": event,
            "orientation": orientation,
            "playerActive": "\(playerActive)",
            "windowClass": windowClass,
            "presentedVC": topPresented,
            "webViewInWindow": "\(webViewInWindow)",
            "webViewHidden": "\(webViewHidden)",
            "webViewAlpha": webViewAlpha
        ]
        if let activeWindow {
            details["windowHidden"] = "\(activeWindow.isHidden)"
            details["windowIsKey"] = "\(activeWindow.isKeyWindow)"
            details["windowLevel"] = String(format: "%.1f", Double(activeWindow.windowLevel.rawValue))
            details["windowBounds"] = "\(Int(activeWindow.bounds.width))x\(Int(activeWindow.bounds.height))"
        }

        BrowserDiagnosticLogger.shared.log(
            category: .fullscreen,
            message: "[FullscreenDiag] \(event) (orient=\(orientation), vc=\(topPresented), win=\(windowClass))",
            url: trackedWebView?.url,
            tabID: trackedTabID,
            details: details
        )
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    private func topPresentedControllerClass(from root: UIViewController?) -> String {
        guard var current = root else { return "none" }
        var chain: [String] = []
        var depth = 0
        while let presented = current.presentedViewController, depth < 8 {
            chain.append(String(describing: type(of: presented)))
            current = presented
            depth += 1
        }
        return chain.isEmpty ? "none" : chain.joined(separator: " -> ")
    }

    private func orientationDescription(_ orientation: UIDeviceOrientation) -> String {
        switch orientation {
        case .portrait: return "portrait"
        case .portraitUpsideDown: return "portraitUpsideDown"
        case .landscapeLeft: return "landscapeLeft"
        case .landscapeRight: return "landscapeRight"
        case .faceUp: return "faceUp"
        case .faceDown: return "faceDown"
        case .unknown: return "unknown"
        @unknown default: return "other"
        }
    }
}
#endif

#endif // canImport(WebKit)

#endif
