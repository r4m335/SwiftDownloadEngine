import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(WebKit)
import WebKit
#endif
@testable import DownloadEngineKit

final class BrowserNavigationTests: XCTestCase {
    func testTabManagerPreservesSelectionAndChoosesReplacementAfterClose() {
        let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        var manager = BrowserTabManager(initialTab: BrowserTabState(id: firstID))
        let secondID = manager.createTab()

        XCTAssertEqual(manager.activeTabID, secondID)
        XCTAssertTrue(manager.selectTab(firstID))
        XCTAssertEqual(manager.activeTabID, firstID)

        var first = manager.tab(withID: firstID)!
        first.url = URL(string: "https://example.com/first")
        first.title = "First"
        _ = manager.updateTab(first)

        // Closing the active tab must never auto-select its neighbor
        XCTAssertNil(manager.closeTab(firstID))
        XCTAssertNil(manager.activeTabID)
        XCTAssertEqual(manager.tabs.count, 1)
        XCTAssertEqual(manager.tabs.first?.id, secondID)

        XCTAssertNil(manager.closeTab(secondID))
        XCTAssertTrue(manager.tabs.isEmpty)
        XCTAssertNil(manager.activeTabID)
    }

    func testTabManagerRestoresClosedTabAtOriginalPositionAndGroup() {
        let first = BrowserTabState(url: URL(string: "https://example.com/first"))
        var manager = BrowserTabManager(initialTab: first)
        let group = manager.createGroup(title: "Work")
        let secondID = manager.createTab(select: false)
        _ = manager.addTabToGroup(tabID: secondID, groupID: group.id)
        var second = manager.tab(withID: secondID)!
        second.url = URL(string: "https://example.com/second")
        _ = manager.updateTab(second)

        let snapshot = BrowserClosedTabSnapshot(
            tab: second,
            originalPosition: 1,
            group: group,
            wasActive: true
        )
        _ = manager.closeTab(secondID)

        XCTAssertTrue(manager.restoreTab(snapshot, select: snapshot.wasActive))
        XCTAssertEqual(manager.tabs.map(\.id), [first.id, secondID])
        XCTAssertEqual(manager.activeTabID, secondID)
        XCTAssertEqual(manager.tab(withID: secondID)?.groupID, group.id)
        XCTAssertEqual(manager.groups.first?.id, group.id)
    }

    func testEdgePolicyOnlyAcceptsDirectionalEdgeGestures() {
        let policy = BrowserEdgeGesturePolicy(activationWidth: 32, minimumTranslation: 60)

        XCTAssertEqual(
            policy.action(
                startX: 10,
                translationX: 80,
                containerWidth: 400,
                canGoBack: true,
                modalPresented: false
            ),
            .goBack
        )
        XCTAssertNil(policy.action(
            startX: 10,
            translationX: 80,
            containerWidth: 400,
            canGoBack: false,
            modalPresented: false
        ))
        XCTAssertEqual(
            policy.action(
                startX: 395,
                translationX: -80,
                containerWidth: 400,
                canGoBack: false,
                modalPresented: false
            ),
            .showTabSwitcher
        )
        XCTAssertNil(policy.action(
            startX: 200,
            translationX: -120,
            containerWidth: 400,
            canGoBack: true,
            modalPresented: false
        ))
        XCTAssertNil(policy.action(
            startX: 395,
            translationX: -120,
            containerWidth: 400,
            canGoBack: false,
            modalPresented: true
        ))
    }

    // MARK: - External App Detection & Prompt Permission Tests

    func testExternalAppServiceDetectionForCustomSchemesAndUniversalLinks() {
        // YouTube custom schemes
        let ytScheme1 = URL(string: "vnd.youtube:dQw4w9WgXcQ")!
        let ytResult1 = BrowserViewModel.externalAppService(for: ytScheme1)
        XCTAssertEqual(ytResult1?.serviceName, "YouTube")
        XCTAssertEqual(ytResult1?.webURL.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        let ytScheme2 = URL(string: "youtube://watch?v=dQw4w9WgXcQ")!
        let ytResult2 = BrowserViewModel.externalAppService(for: ytScheme2)
        XCTAssertEqual(ytResult2?.serviceName, "YouTube")
        XCTAssertEqual(ytResult2?.webURL.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        // YouTube web links
        let ytWeb1 = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        let ytResult3 = BrowserViewModel.externalAppService(for: ytWeb1)
        XCTAssertEqual(ytResult3?.serviceName, "YouTube")

        let ytShort = URL(string: "https://youtu.be/dQw4w9WgXcQ")!
        let ytResult4 = BrowserViewModel.externalAppService(for: ytShort)
        XCTAssertEqual(ytResult4?.serviceName, "YouTube")
        XCTAssertEqual(ytResult4?.webURL.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        // X / Twitter
        let twitterLink = URL(string: "https://twitter.com/example/status/123")!
        let twitterResult = BrowserViewModel.externalAppService(for: twitterLink)
        XCTAssertEqual(twitterResult?.serviceName, "X")

        let xLink = URL(string: "https://x.com/example")!
        let xResult = BrowserViewModel.externalAppService(for: xLink)
        XCTAssertEqual(xResult?.serviceName, "X")

        // Instagram
        let instaLink = URL(string: "https://instagram.com/p/12345")!
        let instaResult = BrowserViewModel.externalAppService(for: instaLink)
        XCTAssertEqual(instaResult?.serviceName, "Instagram")

        // Reddit
        let redditLink = URL(string: "https://reddit.com/r/apple")!
        let redditResult = BrowserViewModel.externalAppService(for: redditLink)
        XCTAssertEqual(redditResult?.serviceName, "Reddit")

        // Normal web page (not an external app)
        let normalWeb = URL(string: "https://example.com/test")!
        XCTAssertNil(BrowserViewModel.externalAppService(for: normalWeb))
    }

    func testExternalAppPromptDoesNotBypassSameServiceNavigation() {
        let currentYouTube = URL(string: "https://www.youtube.com/watch?v=firstVideo")!
        let nextYouTube = URL(string: "https://www.youtube.com/watch?v=secondVideo")!
        let externalSource = URL(string: "https://example.com/article")!

        // Link from another website prompts
        let fromExternal = BrowserExternalAppResolver.externalAppPrompt(
            for: nextYouTube,
            currentURL: externalSource,
            isExplicitlyAllowed: false
        )
        XCTAssertEqual(fromExternal?.serviceName, "YouTube")

        // Link clicked within YouTube must ALSO prompt (no same-service bypass)
        let fromSameService = BrowserExternalAppResolver.externalAppPrompt(
            for: nextYouTube,
            currentURL: currentYouTube,
            isExplicitlyAllowed: false
        )
        XCTAssertEqual(fromSameService?.serviceName, "YouTube")

        // Explicitly allowed exact URL skips the prompt
        let allowed = BrowserExternalAppResolver.externalAppPrompt(
            for: nextYouTube,
            currentURL: currentYouTube,
            isExplicitlyAllowed: true
        )
        XCTAssertNil(allowed)
    }

    #if canImport(SwiftUI)
    @MainActor
    func testExternalAppHandoffIsManualAndPopupPolicyRemainsIndependent() {
        let vm = BrowserViewModel()
        let ytURL = URL(string: "https://www.youtube.com/watch?v=indep1")!

        // External app service detection remains available for manual handoff & custom-scheme web fallback
        XCTAssertEqual(BrowserViewModel.externalAppService(for: ytURL)?.serviceName, "YouTube")

        // Popup allow/block policy remains completely independent
        let initialAllowed = vm.redirectAllowedDomains
        let initialBlocked = vm.redirectBlockedDomains
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://partner.example.org")!,
            currentURL: URL(string: "https://origin.example.com")!,
            navigationType: 0,
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true,
            originChain: ["origin.example.com"],
            redirectBlockedDomains: ["blocked.example.org"],
            redirectAllowedDomains: ["partner.example.org"]
        )
        XCTAssertEqual(decision, .openInNewTab)
        XCTAssertEqual(vm.redirectAllowedDomains, initialAllowed)
        XCTAssertEqual(vm.redirectBlockedDomains, initialBlocked)
        XCTAssertNil(vm.externalAppAlertMessage)
    }

    func testUniversalLinkGuardHandlesDirectLinksServerRedirectsAndCustomSchemes() {
        let googleRedirect = URL(string: "https://www.google.com/url?q=https://www.youtube.com/watch?v=abc")!
        let youtubeDest = URL(string: "https://www.youtube.com/watch?v=abc")!

        // 1. Direct user-activated link tap reloads programmatically once
        XCTAssertTrue(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: googleRedirect,
            currentURL: URL(string: "https://www.google.com/search?q=test")!,
            httpMethod: "GET",
            isMainFrame: true,
            navigationTypeRawValue: 0,
            hasPendingServerRedirect: false,
            lastProgrammaticReloadURL: nil
        ))

        // 2. The programmatic reload itself is allowed (no infinite loop)
        XCTAssertFalse(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: googleRedirect,
            currentURL: URL(string: "https://www.google.com/search?q=test")!,
            httpMethod: "GET",
            isMainFrame: true,
            navigationTypeRawValue: -1,
            hasPendingServerRedirect: false,
            lastProgrammaticReloadURL: googleRedirect.absoluteString
        ))

        // 3. Server-side HTTP 301/302/307/308 redirect (e.g. Google -> 302 -> YouTube)
        //    is intercepted and reloaded programmatically
        XCTAssertTrue(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: youtubeDest,
            currentURL: googleRedirect,
            httpMethod: "GET",
            isMainFrame: true,
            navigationTypeRawValue: -1,
            hasPendingServerRedirect: true,
            lastProgrammaticReloadURL: nil
        ))

        // 4. Subsequent programmatic reload of the redirect target is allowed
        XCTAssertFalse(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: youtubeDest,
            currentURL: googleRedirect,
            httpMethod: "GET",
            isMainFrame: true,
            navigationTypeRawValue: -1,
            hasPendingServerRedirect: false,
            lastProgrammaticReloadURL: youtubeDest.absoluteString
        ))

        // 5. Same-page fragment anchors and POST requests are never reloaded
        let article = URL(string: "https://example.com/post")!
        let anchor = URL(string: "https://example.com/post#comments")!
        XCTAssertFalse(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: anchor,
            currentURL: article,
            httpMethod: "GET",
            isMainFrame: true,
            navigationTypeRawValue: 0,
            hasPendingServerRedirect: false,
            lastProgrammaticReloadURL: nil
        ))
        XCTAssertFalse(BrowserUniversalLinkGuard.shouldReloadProgrammatically(
            url: youtubeDest,
            currentURL: article,
            httpMethod: "POST",
            isMainFrame: true,
            navigationTypeRawValue: 0,
            hasPendingServerRedirect: true,
            lastProgrammaticReloadURL: nil
        ))

        // 6. Custom app schemes resolve to HTTPS web URLs for both same-tab and new-tab paths
        let resolvedYouTube = BrowserUniversalLinkGuard.resolveInAppURL(for: URL(string: "youtube://www.youtube.com/watch?v=abc")!)
        XCTAssertEqual(resolvedYouTube.scheme, "https")
        let resolvedReddit = BrowserUniversalLinkGuard.resolveInAppURL(for: URL(string: "reddit://r/swift")!)
        XCTAssertEqual(resolvedReddit.scheme, "https")
    }

    @MainActor
    func testTabSwitchingSwapsActiveTabState() {
        let vm = BrowserViewModel()
        let initialTabID = vm.activeTabID!

        let secondTabID = vm.createNewTab()
        XCTAssertEqual(vm.activeTabID, secondTabID)

        #if canImport(WebKit)
        let firstWebView = vm.webViewForTab(initialTabID)
        let secondWebView = vm.webViewForTab(secondTabID)
        XCTAssertNotNil(firstWebView)
        XCTAssertNotNil(secondWebView)
        XCTAssertTrue(firstWebView !== secondWebView, "Each tab must maintain its own WKWebView instance")
        #endif

        // Switch back to initial tab
        XCTAssertTrue(vm.selectTab(initialTabID))
        XCTAssertEqual(vm.activeTabID, initialTabID)

        // Switch to second tab
        XCTAssertTrue(vm.selectTab(secondTabID))
        XCTAssertEqual(vm.activeTabID, secondTabID)
    }

    @MainActor
    func testSearchSelectedTextUsesActiveEngineInCurrentTab() {
        let vm = BrowserViewModel()
        let initialTabCount = vm.tabs.count
        let initialTabID = vm.activeTabID

        // Even domain-like selected text must be searched rather than navigated directly
        let searchURL = vm.searchSelectedTextInCurrentTab("  example.com  ")
        XCTAssertNotNil(searchURL)
        XCTAssertTrue(searchURL?.absoluteString.contains("example.com") == true)
        XCTAssertEqual(vm.activeTabID, initialTabID, "Search Web must remain in the current tab")
        XCTAssertEqual(vm.tabs.count, initialTabCount, "Search Web must not open a new tab")
        XCTAssertNil(vm.searchSelectedTextInCurrentTab("   \n  "))

        // Custom search engine support
        let custom = CustomSearchEngine(name: "Kagi", urlTemplate: "https://kagi.com/search?q=%s")
        vm.customSearchEngines = [custom]
        vm.activeSearchEngineID = custom.id
        let customSearchURL = vm.searchSelectedTextInCurrentTab("swift concurrency")
        XCTAssertEqual(customSearchURL?.host, "kagi.com")
        XCTAssertTrue(customSearchURL?.absoluteString.contains("swift%20concurrency") == true || customSearchURL?.absoluteString.contains("swift+concurrency") == true)
    }

    func testInAppBrowserLinkClassifiesWebVsSystemSchemes() {
        XCTAssertTrue(InAppBrowserLink<EmptyView>.isWebURL(URL(string: "https://github.com/r4m335/SwiftDownloadEngine")!))
        XCTAssertTrue(InAppBrowserLink<EmptyView>.isWebURL(URL(string: "http://example.com")!))
        XCTAssertFalse(InAppBrowserLink<EmptyView>.isWebURL(URL(string: "mailto:support@example.com")!))
        XCTAssertFalse(InAppBrowserLink<EmptyView>.isWebURL(URL(string: "tel:+1234567890")!))
    }

    @MainActor
    func testTabSwitcherRemainsOpenAcrossAllCloseOperationsAndInternalSelection() {
        let vm = BrowserViewModel()
        let tab1 = vm.createNewTab(with: URL(string: "https://one.example.com")!)
        let tab2 = vm.createNewTab(with: URL(string: "https://two.example.com")!)
        let incognitoTab = vm.createNewTab(with: URL(string: "https://private.example.com")!, isIncognito: true)
        let groupID = vm.groupTabs(sourceTabID: tab1, targetTabID: tab2)

        vm.showTabSwitcher()
        XCTAssertTrue(vm.isShowingTabSwitcher)

        // Internal tab selection must NOT dismiss the switcher
        _ = vm.selectTab(tab1, dismissSwitcher: false)
        XCTAssertTrue(vm.isShowingTabSwitcher)

        // Closing incognito tab keeps switcher open
        _ = vm.closeTab(incognitoTab)
        XCTAssertTrue(vm.isShowingTabSwitcher)

        // Closing active tab keeps switcher open with activeTabID == nil
        _ = vm.closeTab(tab1)
        XCTAssertTrue(vm.isShowingTabSwitcher)
        XCTAssertNil(vm.activeTabID)

        // Closing group / remaining tabs keeps switcher open
        if let groupID {
            vm.deleteGroup(groupID, closeContainedTabs: true)
        } else {
            vm.closeAllTabs()
        }
        XCTAssertTrue(vm.isShowingTabSwitcher)

        // Explicit Done when activeTab == nil creates 1 new normal blank tab and dismisses
        let countBeforeDismiss = vm.tabs.count
        vm.dismissTabSwitcher()
        XCTAssertFalse(vm.isShowingTabSwitcher)
        XCTAssertEqual(vm.tabs.count, countBeforeDismiss + 1)
        XCTAssertNotNil(vm.activeTabID)
        XCTAssertEqual(vm.tabs.first(where: { $0.id == vm.activeTabID })?.isIncognito, false)

        // Explicit user tap selection dismisses switcher
        let extra = vm.createNewTab(with: URL(string: "https://extra.example.com")!)
        vm.showTabSwitcher()
        XCTAssertTrue(vm.isShowingTabSwitcher)
        _ = vm.selectTab(extra, dismissSwitcher: true)
        XCTAssertFalse(vm.isShowingTabSwitcher)
    }

    #if canImport(WebKit)
    @MainActor
    func testDiagnosticHandlerInstallIsIdempotentAcrossRepeatedAndSharedConfigs() {
        let config = WKWebViewConfiguration()
        let handler1 = BrowserDiagnosticWebKitHandler(tabID: UUID())
        let handler2 = BrowserDiagnosticWebKitHandler(tabID: UUID())

        handler1.install(on: config)
        let countAfterFirst = config.userContentController.userScripts.count
        XCTAssertEqual(countAfterFirst, 1)
        XCTAssertTrue(BrowserDiagnosticWebKitHandler.isInstalled(on: config.userContentController))

        // Repeated install on same controller must not crash or duplicate scripts
        handler1.install(on: config)
        handler2.install(on: config)
        XCTAssertEqual(config.userContentController.userScripts.count, countAfterFirst)

        // Independent configuration installs cleanly on its own controller
        let independentConfig = WKWebViewConfiguration()
        handler2.install(on: independentConfig)
        XCTAssertEqual(independentConfig.userContentController.userScripts.count, 1)
        XCTAssertTrue(BrowserDiagnosticWebKitHandler.isInstalled(on: independentConfig.userContentController))

        BrowserDiagnosticWebKitHandler.uninstall(from: config.userContentController)
        XCTAssertFalse(BrowserDiagnosticWebKitHandler.isInstalled(on: config.userContentController))
        XCTAssertTrue(BrowserDiagnosticWebKitHandler.isInstalled(on: independentConfig.userContentController))
        BrowserDiagnosticWebKitHandler.uninstall(from: independentConfig.userContentController)
    }

    @MainActor
    func testPopupTabSharingParentContentControllerDoesNotCrashOrDuplicateScripts() {
        let vm = BrowserViewModel()
        let parentID = vm.createNewTab(with: URL(string: "https://app.example.com")!)
        let parentSession = vm.webViewSession(for: parentID)
        let sharedController = parentSession.webView.configuration.userContentController
        let initialScriptCount = sharedController.userScripts.count
        let registry = BrowserContentControllerRegistry.shared

        XCTAssertGreaterThan(initialScriptCount, 0)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 1)

        // Simulate WebKit passing the parent's configuration (sharing userContentController) to createWebViewWith
        let popupWebView = vm.createPopupTab(
            with: parentSession.webView.configuration,
            initialURL: URL(string: "https://accounts.example.com/oauth"),
            parentTabID: parentID
        )
        let popupID = vm.activeTabID!
        let popupSession = vm.webViewSession(for: popupID)

        XCTAssertTrue(popupSession.isPopupConfiguration)
        XCTAssertTrue(popupWebView.configuration.userContentController === sharedController)
        XCTAssertEqual(sharedController.userScripts.count, initialScriptCount, "Popup must not duplicate user scripts on shared controller")
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 2)

        // Closing popup must leave parent's scripts and handlers intact
        _ = vm.closeTab(popupID)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 1)
        XCTAssertEqual(sharedController.userScripts.count, initialScriptCount, "Closing popup must not strip parent user scripts")

        // Closing the final owner (parent) cleans up scripts and registry tracking
        _ = vm.closeTab(parentID)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 0)
        XCTAssertEqual(sharedController.userScripts.count, 0)
    }

    @MainActor
    func testNestedAndMultiplePopupsPreserveParentScriptsAndIncognitoIsolation() {
        let vm = BrowserViewModel()
        let parentID = vm.createNewTab(with: URL(string: "https://site.example.com")!, isIncognito: true)
        let parentSession = vm.webViewSession(for: parentID)
        let sharedController = parentSession.webView.configuration.userContentController
        let initialScriptCount = sharedController.userScripts.count
        let registry = BrowserContentControllerRegistry.shared

        _ = vm.createPopupTab(with: parentSession.webView.configuration, initialURL: URL(string: "https://auth1.example.com"), parentTabID: parentID)
        let popup1ID = vm.activeTabID!
        XCTAssertTrue(vm.tabs.first(where: { $0.id == popup1ID })?.isIncognito == true)

        _ = vm.createPopupTab(with: parentSession.webView.configuration, initialURL: URL(string: "https://auth2.example.com"), parentTabID: popup1ID)
        let popup2ID = vm.activeTabID!

        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 3)
        XCTAssertEqual(sharedController.userScripts.count, initialScriptCount)

        _ = vm.closeTab(popup2ID)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 2)
        XCTAssertEqual(sharedController.userScripts.count, initialScriptCount)

        _ = vm.closeTab(popup1ID)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 1)
        XCTAssertEqual(sharedController.userScripts.count, initialScriptCount)

        _ = vm.closeTab(parentID)
        XCTAssertEqual(registry.activeOwnerCount(for: sharedController), 0)
    }

    @MainActor
    func testEvictionProtectsPopupParentAndAncestorChain() {
        let vm = BrowserViewModel()
        let unrelatedID = vm.createNewTab(with: URL(string: "https://unrelated.example.com")!)
        _ = vm.webViewSession(for: unrelatedID)
        let parentID = vm.createNewTab(with: URL(string: "https://app.example.com")!)
        let parentSession = vm.webViewSession(for: parentID)

        _ = vm.createPopupTab(
            with: parentSession.webView.configuration,
            initialURL: URL(string: "https://auth1.example.com"),
            parentTabID: parentID
        )
        let popup1ID = vm.activeTabID!

        _ = vm.createPopupTab(
            with: parentSession.webView.configuration,
            initialURL: URL(string: "https://auth2.example.com"),
            parentTabID: popup1ID
        )
        let popup2ID = vm.activeTabID!

        // Evict aggressively while nested popup2 is active
        vm.evictInactiveWebViews(keepingActive: popup2ID, maxKeepInactive: 0)

        // Ancestor chain must remain alive; unrelated tab may be evicted
        XCTAssertTrue(vm.webView(for: parentID) === parentSession.webView)
        XCTAssertNotNil(vm.webView(for: popup1ID))
        XCTAssertNotNil(vm.webView(for: popup2ID))
    }

    @MainActor
    func testEnsureRestoredTabLoadedDoesNotReloadPopupConfiguration() {
        let vm = BrowserViewModel()
        let parentID = vm.createNewTab(with: URL(string: "https://app.example.com")!)
        let parentSession = vm.webViewSession(for: parentID)

        let popupWebView = vm.createPopupTab(
            with: parentSession.webView.configuration,
            initialURL: URL(string: "https://accounts.example.com/o/oauth2/v2/auth"),
            parentTabID: parentID
        )
        let popupID = vm.activeTabID!

        // Calling attachWebView or ensureRestoredTabLoaded before WebKit commits must not fire a duplicate load()
        vm.attachWebView(popupWebView, for: popupID)
        XCTAssertNil(popupWebView.url)
        XCTAssertFalse(popupWebView.isLoading)

        vm.ensureRestoredTabLoaded(for: popupID)
        XCTAssertNil(popupWebView.url)
        XCTAssertFalse(popupWebView.isLoading)
    }

    func testRedactedOriginAndPathStripsOAuthQueryAndFragmentParameters() {
        let raw = URL(string: "https://accounts.example.com/v3/signin/accountchooser?client_id=abc&nonce=secret-nonce&as=token&bs=sig&channel_id=123&rapt=xyz#frag")!
        let sanitized = BrowserNavigationDiagnosticDetails.redactedOriginAndPath(raw)
        XCTAssertEqual(sanitized, "https://accounts.example.com/v3/signin/accountchooser")
        XCTAssertFalse(sanitized.contains("nonce"))
        XCTAssertFalse(sanitized.contains("rapt"))
        XCTAssertFalse(sanitized.contains("secret-nonce"))
        XCTAssertFalse(sanitized.contains("frag"))
    }

    @MainActor
    func testCreateTabInsertsImmediatelyAfterSourceTabAndPreservesAppendDefault() {
        var manager = BrowserTabManager(initialTab: BrowserTabState())
        let tabA = manager.tabs[0].id
        let tabB = manager.createTab()
        let tabC = manager.createTab()
        XCTAssertEqual(manager.tabs.map(\.id), [tabA, tabB, tabC])

        let inserted = manager.createTab(afterTabID: tabA)
        XCTAssertEqual(manager.tabs.map(\.id), [tabA, inserted, tabB, tabC])

        // Manual tab without afterTabID still appends to the end
        let appended = manager.createTab()
        XCTAssertEqual(manager.tabs.map(\.id), [tabA, inserted, tabB, tabC, appended])
    }

    @MainActor
    func testRedirectAndPopupTabsInsertAfterSourceAndInheritContext() {
        let vm = BrowserViewModel()
        let tabA = vm.tabs[0].id
        let tabB = vm.createNewTab(with: URL(string: "https://b.example.com")!)
        let tabC = vm.createNewTab(with: URL(string: "https://c.example.com")!)

        // Group tabA and tabB so we verify group inheritance
        let groupID = vm.groupTabs(sourceTabID: tabA, targetTabID: tabB)
        let sourceTab = vm.tabs.first(where: { $0.id == tabA })!

        // Redirect confirmation from grouped tabA inserts right after tabA inside its group
        let prompt = BrowserRedirectPrompt(
            destinationURL: URL(string: "https://redirect.example.com")!,
            originURL: URL(string: "https://a.example.com"),
            sourceTabID: tabA,
            reason: .automaticWindowOpen,
            isSuspicious: false
        )
        vm.alwaysAllowRedirect(prompt, inNewTab: true)
        let redirectTabID = vm.activeTabID!
        let redirectTab = vm.tabs.first(where: { $0.id == redirectTabID })!
        XCTAssertEqual(vm.tabs.firstIndex(where: { $0.id == redirectTabID }),
                       (vm.tabs.firstIndex(where: { $0.id == tabA }) ?? -2) + 1)
        XCTAssertEqual(redirectTab.parentTabID, tabA)
        XCTAssertEqual(redirectTab.groupID, sourceTab.groupID)
        XCTAssertNotNil(groupID)
        XCTAssertTrue(vm.redirectAllowedDomains.contains("redirect.example.com"))

        // Incognito redirect must inherit isIncognito == true
        let privateSource = vm.createNewTab(with: URL(string: "https://priv.example.com")!, isIncognito: true)
        let privatePrompt = BrowserRedirectPrompt(
            destinationURL: URL(string: "https://priv-redirect.example.com")!,
            originURL: URL(string: "https://priv.example.com"),
            sourceTabID: privateSource,
            reason: .automaticWindowOpen,
            isSuspicious: false
        )
        vm.confirmRedirectInNewTab(privatePrompt)
        let privateRedirectID = vm.activeTabID!
        XCTAssertTrue(vm.tabs.first(where: { $0.id == privateRedirectID })?.isIncognito == true)
        XCTAssertEqual(vm.tabs.firstIndex(where: { $0.id == privateRedirectID }),
                       (vm.tabs.firstIndex(where: { $0.id == privateSource }) ?? -2) + 1)

        // Closing source tab before approval cancels the stale redirect safely
        let countBeforeStale = vm.tabs.count
        _ = vm.closeTab(tabC)
        let stalePrompt = BrowserRedirectPrompt(
            destinationURL: URL(string: "https://stale.example.com")!,
            originURL: URL(string: "https://c.example.com"),
            sourceTabID: tabC,
            reason: .automaticWindowOpen,
            isSuspicious: false
        )
        vm.confirmRedirectInNewTab(stalePrompt)
        XCTAssertEqual(vm.tabs.count, countBeforeStale - 1, "Stale redirect from closed source tab must not create a new tab")
    }

    func testUserInitiatedAuthPopupsAutoAllowWithoutBypassingAdProtection() {
        let origin = URL(string: "https://app.example.com")!
        let authURLs: [URL] = [
            URL(string: "https://appleid.apple.com/auth/authorize?client_id=com.example&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcb&response_type=code+id_token&scope=name+email")!,
            URL(string: "https://accounts.google.com/o/oauth2/v2/auth?client_id=123&redirect_uri=gis_transform&response_type=id_token&scope=openid+email")!,
            URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?client_id=abc&response_type=code&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcb")!,
            URL(string: "https://github.com/login/oauth/authorize?client_id=xyz&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcb&state=s1")!,
            URL(string: "https://sso.corp.example/adfs/ls/?SAMLRequest=PHNhbWw&RelayState=r1")!,
            URL(string: "https://idp.generic.example/connect/authorize?response_type=code&client_id=demo&scope=openid")!
        ]

        // With recent trusted gesture, all valid OAuth/OIDC/SAML providers open natively
        for url in authURLs {
            let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
                destinationURL: url,
                currentURL: origin,
                isUserInitiated: false,
                isPopupBlockerEnabled: true,
                hasRecentTrustedGesture: true,
                isAuthControlGesture: true
            )
            XCTAssertEqual(decision, .openInNewTab, "Expected auto-allow for \(url.host ?? "")")
        }

        // Without trusted gesture, even real OAuth URLs must still prompt confirmation
        let unsolicited = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: authURLs[1],
            currentURL: origin,
            isUserInitiated: false,
            isPopupBlockerEnabled: true,
            hasRecentTrustedGesture: false,
            isAuthControlGesture: false
        )
        XCTAssertEqual(unsolicited, .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false))

        // Blank popup allowed ONLY when launched from a trusted auth control
        XCTAssertEqual(
            BrowserPopupPolicyEvaluator.evaluateWindowOpen(
                destinationURL: URL(string: "about:blank"),
                currentURL: origin,
                isUserInitiated: false,
                isPopupBlockerEnabled: true,
                hasRecentTrustedGesture: true,
                isAuthControlGesture: true
            ),
            .openInNewTab
        )
        XCTAssertEqual(
            BrowserPopupPolicyEvaluator.evaluateWindowOpen(
                destinationURL: URL(string: "about:blank"),
                currentURL: origin,
                isUserInitiated: false,
                isPopupBlockerEnabled: true,
                hasRecentTrustedGesture: true,
                isAuthControlGesture: false
            ),
            .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false)
        )

        // Keyword spoofing without OAuth protocol structure must NOT auto-allow
        XCTAssertEqual(
            BrowserPopupPolicyEvaluator.evaluateWindowOpen(
                destinationURL: URL(string: "https://promo.example.net/login/oauth/offer"),
                currentURL: origin,
                isUserInitiated: false,
                isPopupBlockerEnabled: true,
                hasRecentTrustedGesture: true,
                isAuthControlGesture: true
            ),
            .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false)
        )

        // Known ad networks carrying fake OAuth params must ALWAYS be blocked
        XCTAssertEqual(
            BrowserPopupPolicyEvaluator.evaluateWindowOpen(
                destinationURL: URL(string: "https://doubleclick.net/oauth?client_id=1&response_type=code"),
                currentURL: origin,
                isUserInitiated: false,
                isPopupBlockerEnabled: true,
                hasRecentTrustedGesture: true,
                isAuthControlGesture: true
            ),
            .blockPopunder
        )
    }

    @MainActor
    func testSearchFromHomeWithNoActiveTabUsesUnifiedCreationAndKeepsSwitcherOpen() {
        let vm = BrowserViewModel()
        for idx in 1...4 {
            _ = vm.createNewTab(with: URL(string: "https://tab\(idx).example.com")!)
        }
        XCTAssertEqual(vm.tabs.count, 5)
        let tab5ID = vm.activeTabID!

        // Open tab switcher, close active Tab 5 -> 4 tabs, no active tab
        vm.showTabSwitcher()
        XCTAssertTrue(vm.isShowingTabSwitcher)
        _ = vm.closeTab(tab5ID)
        XCTAssertEqual(vm.tabs.count, 4)
        XCTAssertNil(vm.activeTabID)
        XCTAssertTrue(vm.isShowingTabSwitcher)

        // Dismiss switcher with Done when activeTab == nil -> creates a real blank 5th tab
        vm.dismissTabSwitcher()
        XCTAssertFalse(vm.isShowingTabSwitcher)
        XCTAssertEqual(vm.tabs.count, 5)
        let blankTabID = vm.activeTabID!
        XCTAssertNotNil(vm.tabResourceStates[blankTabID])
        XCTAssertNil(vm.pendingUndoTab, "Stale undo banner should be cleared when leaving the tab switcher")

        // Search inside that active blank tab navigates it in place (no extra tab created)
        vm.load(url: URL(string: "https://search.example.com")!)
        XCTAssertEqual(vm.tabs.count, 5)
        XCTAssertEqual(vm.activeTabID, blankTabID)
        XCTAssertEqual(vm.tabs.first(where: { $0.id == blankTabID })?.url?.host, "search.example.com")

        // Reopen tab switcher and close any tab -> switcher must stay open
        vm.showTabSwitcher()
        XCTAssertTrue(vm.isShowingTabSwitcher)
        _ = vm.closeTab(blankTabID)
        XCTAssertEqual(vm.tabs.count, 4)
        XCTAssertNil(vm.activeTabID)
        XCTAssertTrue(vm.isShowingTabSwitcher)
    }

    @MainActor
    func testAutoFillStateIsolatedPerTabNavigationAndHome() {
        let store = BrowserCredentialStore(inMemoryOnly: true)
        let pm = BrowserPasswordManager(store: store, isBiometricLockEnabled: false)
        let saved = pm.saveCredential(
            websiteName: "Example Login",
            url: URL(string: "https://login.example.com/signin")!,
            username: "tomsmith",
            password: "secret-password"
        )
        XCTAssertNotNil(saved)

        let coordinator = BrowserAutoFillCoordinator(passwordManager: pm)
        let tabA = UUID()
        let tabB = UUID()

        // Tab A detects login form
        coordinator.activateTab(tabA)
        coordinator.handleBridgeMessage(
            ["type": "formDetected", "formKind": "login", "origin": "https://login.example.com"],
            currentURL: URL(string: "https://login.example.com/signin")!,
            tabID: tabA,
            navigationGeneration: 1,
            isIncognito: false
        )
        XCTAssertEqual(coordinator.detectedFormKind, .login)
        XCTAssertEqual(coordinator.matchingCredentials.map(\.username), ["tomsmith"])

        // Switching to Tab B hides Tab A's prompt
        coordinator.activateTab(tabB)
        XCTAssertNil(coordinator.detectedFormKind)
        XCTAssertTrue(coordinator.matchingCredentials.isEmpty)

        // Switching back to Tab A restores Tab A's prompt
        coordinator.activateTab(tabA)
        XCTAssertEqual(coordinator.detectedFormKind, .login)
        XCTAssertEqual(coordinator.matchingCredentials.map(\.username), ["tomsmith"])

        // Navigating Tab A invalidates previous form detection
        coordinator.resetForNavigation(tabID: tabA, generation: 2)
        XCTAssertNil(coordinator.detectedFormKind)
        XCTAssertTrue(coordinator.matchingCredentials.isEmpty)

        // Stale callback from generation 1 is rejected
        coordinator.handleBridgeMessage(
            ["type": "formDetected", "formKind": "login", "origin": "https://login.example.com"],
            currentURL: URL(string: "https://login.example.com/signin")!,
            tabID: tabA,
            navigationGeneration: 1,
            isIncognito: false
        )
        XCTAssertNil(coordinator.detectedFormKind)

        // Closing Tab A or returning home (nil) clears published state
        coordinator.removeTab(tabA)
        XCTAssertNil(coordinator.detectedFormKind)
        XCTAssertTrue(coordinator.matchingCredentials.isEmpty)

        coordinator.activateTab(nil)
        XCTAssertNil(coordinator.detectedFormKind)
        XCTAssertTrue(coordinator.matchingCredentials.isEmpty)
    }

    @MainActor
    func testAutoFillCancelsInjectionWhenOriginChangesDuringAuthentication() async {
        let store = BrowserCredentialStore(inMemoryOnly: true)
        let pm = BrowserPasswordManager(store: store, isBiometricLockEnabled: false)
        let cred = pm.saveCredential(
            websiteName: "Example Login",
            url: URL(string: "https://login.example.com/signin")!,
            username: "tomsmith",
            password: "secret-password"
        )!

        let coordinator = BrowserAutoFillCoordinator(passwordManager: pm)
        let tabID = UUID()
        let originalURL = URL(string: "https://login.example.com/signin")!
        let attackerURL = URL(string: "https://other.example.net/login")!

        coordinator.activateTab(tabID)
        coordinator.updatePageContext(url: originalURL, formKind: .login, tabID: tabID, navigationGeneration: 1)

        // Simulate page navigating to another origin while authentication runs
        let script = await coordinator.authenticateAndBuildFillScript(
            for: cred,
            targetURL: originalURL,
            tabID: tabID,
            navigationGeneration: 1,
            currentURLProvider: { attackerURL }
        )
        XCTAssertNil(script, "Credential fill must be cancelled if the page origin changes during authentication")
    }

    @MainActor
    func testTransientDocumentPromptsIsolatedAcrossTabsNavigationAndClose() {
        let vm = BrowserViewModel()
        let tabA = vm.createNewTab(with: URL(string: "https://a.example.com")!)
        let tabB = vm.createNewTab(with: URL(string: "https://b.example.com")!)

        // Background tabA must NOT present a redirect prompt while tabB is active
        vm.promptRedirectConfirmation(
            destinationURL: URL(string: "https://popup.example.com")!,
            originURL: URL(string: "https://a.example.com"),
            sourceTabID: tabA,
            reason: .automaticWindowOpen,
            isSuspicious: false
        )
        XCTAssertNil(vm.redirectPrompt)

        // Active tabB prompt is allowed
        vm.promptRedirectConfirmation(
            destinationURL: URL(string: "https://popup-b.example.com")!,
            originURL: URL(string: "https://b.example.com"),
            sourceTabID: tabB,
            reason: .automaticWindowOpen,
            isSuspicious: false
        )
        XCTAssertNotNil(vm.redirectPrompt)

        // Populate transient webpage state on tabB
        vm.errorMessage = "Load failed"
        vm.isShowingFindInPage = true
        vm.findInPageQuery = "hello"
        vm.readerFeedbackBanner = "Reader active"
        vm.isShowingReaderMode = true
        vm.isShowingPasswordGeneratorSheet = true
        vm.isShowingPDFExportSheet = true
        vm.externalAppAlertMessage = "External app"

        // Background navigation on tabA must NOT clear active tabB's state
        _ = vm.nextNavigationGeneration(for: tabA, target: URL(string: "https://a2.example.com"))
        XCTAssertEqual(vm.errorMessage, "Load failed")
        XCTAssertEqual(vm.findInPageQuery, "hello")
        XCTAssertNotNil(vm.redirectPrompt)

        // Switching to tabA clears all transient webpage prompts from tabB
        _ = vm.selectTab(tabA, dismissSwitcher: false)
        XCTAssertNil(vm.errorMessage)
        XCTAssertFalse(vm.isShowingFindInPage)
        XCTAssertEqual(vm.findInPageQuery, "")
        XCTAssertNil(vm.readerFeedbackBanner)
        XCTAssertFalse(vm.isShowingReaderMode)
        XCTAssertFalse(vm.isShowingPasswordGeneratorSheet)
        XCTAssertFalse(vm.isShowingPDFExportSheet)
        XCTAssertNil(vm.externalAppAlertMessage)
        XCTAssertNil(vm.redirectPrompt)

        // Active navigation on tabA clears tabA's transient prompt
        vm.errorMessage = "Error on A"
        _ = vm.nextNavigationGeneration(for: tabA, target: URL(string: "https://a3.example.com"))
        XCTAssertNil(vm.errorMessage)
    }

    @MainActor
    func testSessionPersistenceRemovesEmptyTabsAndPreservesPopulated() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionEmptyTabTest_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let emptyGroup = BrowserTabGroup(title: "Empty Group")
        let populatedGroup = BrowserTabGroup(title: "Work")

        let emptyNormal = BrowserTabState(title: "New Tab")
        let emptyGrouped = BrowserTabState(title: "New Tab", groupID: emptyGroup.id)
        let emptyIncognito = BrowserTabState(isIncognito: true)
        let webTab = BrowserTabState(url: URL(string: "https://example.com")!, title: "Example", groupID: populatedGroup.id)
        let renamedToNewTab = BrowserTabState(url: URL(string: "https://docs.example.com")!, title: "Docs", customTitle: "New Tab")
        let pdfTab = BrowserTabState(pdfDocumentURL: URL(fileURLWithPath: "/tmp/doc.pdf"), pdfTitle: "Report")
        let historyTab = BrowserTabState(url: URL(string: "about:blank"), canGoBack: true)

        let store = BrowserSessionStore(directory: tempDir)
        store.saveSession(
            tabs: [emptyNormal, emptyGrouped, emptyIncognito, webTab, renamedToNewTab, pdfTab, historyTab],
            groups: [emptyGroup, populatedGroup],
            activeTabID: emptyNormal.id
        )

        let loaded = try XCTUnwrap(store.loadSession())
        XCTAssertEqual(loaded.tabs.map(\.id), [webTab.id, renamedToNewTab.id, pdfTab.id, historyTab.id])
        XCTAssertEqual(loaded.groups.map(\.id), [populatedGroup.id])
        XCTAssertEqual(loaded.activeTabID, webTab.id)
    }
    #endif
    #endif
}
