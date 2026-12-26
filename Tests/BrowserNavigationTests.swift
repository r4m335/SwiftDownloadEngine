import XCTest
#if canImport(SwiftUI)
import SwiftUI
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

        XCTAssertEqual(manager.closeTab(firstID), secondID)
        XCTAssertEqual(manager.activeTabID, secondID)
        XCTAssertEqual(manager.tabs.count, 1)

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
    func testBrowserViewModelExternalAppOneTimeBypassToken() {
        let vm = BrowserViewModel()
        let ytURL = URL(string: "https://www.youtube.com/watch?v=test123")!
        let otherYTURL = URL(string: "https://www.youtube.com/feed/trending")!

        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: ytURL))

        // Registering a one-time bypass applies only to the exact URL and only once
        vm.registerOneTimeExternalAppBypass(for: ytURL)
        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: otherYTURL))
        XCTAssertTrue(vm.consumeOneTimeExternalAppBypass(for: ytURL))
        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: ytURL))
    }

    @MainActor
    func testExternalAppHandoffAndPopupPolicyRemainIndependent() {
        let vm = BrowserViewModel()
        let ytURL = URL(string: "https://www.youtube.com/watch?v=indep1")!
        let otherYTURL = URL(string: "https://www.youtube.com/watch?v=indep2")!

        // Approving external-app continuation in browser must not modify popup allow/block lists
        let initialAllowed = vm.redirectAllowedDomains
        let initialBlocked = vm.redirectBlockedDomains
        let link = BrowserExternalAppLink(url: ytURL, webURL: ytURL, serviceName: "YouTube")
        vm.continueInBrowser(link)

        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: otherYTURL))
        XCTAssertTrue(vm.consumeOneTimeExternalAppBypass(for: ytURL))
        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: ytURL))
        XCTAssertEqual(vm.redirectAllowedDomains, initialAllowed)
        XCTAssertEqual(vm.redirectBlockedDomains, initialBlocked)

        // Modifying popup allow/block lists must not affect external-app handoff permissions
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
        XCTAssertFalse(vm.consumeOneTimeExternalAppBypass(for: otherYTURL))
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
    #endif
}
