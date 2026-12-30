import XCTest
@testable import DownloadEngineKit
#if canImport(WebKit)
import WebKit
#endif

final class AdBlockerShieldTests: XCTestCase {
    func testAdBlockListIncludesYouTubeEndpointsAndCosmeticSelectors() {
        let list = ContentBlockerDefaultRules.makeAdBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))
        let selectors = Set(list.rules.compactMap(\.action.selector))

        XCTAssertTrue(filters.contains(".*youtube\\.com/api/stats/ads.*"))
        XCTAssertTrue(filters.contains(".*youtube\\.com/pagead/.*"))
        XCTAssertTrue(filters.contains(".*youtube\\.com/ptracking.*"))
        // High-risk player API & video-delivery filters must stay excluded
        XCTAssertFalse(filters.contains(".*youtube\\.com/youtubei/v1/player/ad_break.*"))
        XCTAssertFalse(filters.contains(".*youtube\\.com/get_midroll_.*"))
        XCTAssertFalse(filters.contains { $0.contains("googlevideo\\.com/videoplayback") })
        XCTAssertTrue(filters.contains(".*imasdk\\.googleapis\\.com.*"))
        XCTAssertTrue(filters.contains(".*amazon-adsystem\\.com.*"))

        XCTAssertTrue(selectors.contains { $0.contains("ytd-ad-slot-renderer") })
        XCTAssertTrue(selectors.contains { $0.contains("#player-ads") })
        XCTAssertTrue(selectors.contains { $0.contains("ins.adsbygoogle") })
    }

    func testTrackerListIncludesMajorAnalyticsAndPixels() {
        let list = ContentBlockerDefaultRules.makeTrackerBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))

        XCTAssertTrue(filters.contains(".*connect\\.facebook\\.net/signals/.*"))
        XCTAssertTrue(filters.contains(".*analytics\\.tiktok\\.com.*"))
        XCTAssertTrue(filters.contains(".*app\\.appsflyer\\.com.*"))
    }

    func testAdShieldScriptletLeavesYouTubeUntouchedAndPreservesWhitelist() {
        let script = BrowserAdShieldScriptlets.makeScriptSource(whitelistedDomains: ["https://www.Example.com/watch"])
        XCTAssertTrue(script.contains("isYouTube"))
        XCTAssertFalse(script.contains("pruneYouTubeAds"))
        XCTAssertFalse(script.contains("adBreakHeartbeatParams"))
        XCTAssertFalse(script.contains("skipResidualAd"))
        XCTAssertTrue(script.contains("fuckAdBlock"))
        XCTAssertTrue(script.contains("adblockDetected"))
        XCTAssertTrue(script.contains("\"example.com\""))
    }

    func testAdBlockListAndScriptletBlockStreamingBannerAndFloatingAds() {
        let list = ContentBlockerDefaultRules.makeAdBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))
        let selectors = Set(list.rules.compactMap(\.action.selector))

        XCTAssertTrue(filters.contains(".*exosrv\\.com.*"))
        XCTAssertTrue(filters.contains(".*magsrv\\.com.*"))
        XCTAssertTrue(filters.contains(".*realsrv\\.com.*"))
        XCTAssertTrue(filters.contains(".*tsyndicate\\.com.*"))
        XCTAssertTrue(filters.contains(".*tclckrlu\\.com.*"))
        XCTAssertTrue(filters.contains(".*heatherfield\\.click.*"))
        XCTAssertTrue(filters.contains(".*cloverhaven\\.club.*"))

        XCTAssertTrue(selectors.contains { $0.contains(".exo_wrapper") })
        XCTAssertTrue(selectors.contains { $0.contains("sticky-ad") })

        XCTAssertTrue(BrowserPopupPolicyEvaluator.isKnownAdOrPopunderDomain(host: "sgp2.clck1.tclckrlu.com"))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isKnownAdOrPopunderDomain(host: "www.heatherfield.click"))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isKnownAdOrPopunderDomain(host: "cloverhaven.club"))

        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains("scrubAdBannersAndFloatingWidgets"))
        XCTAssertTrue(script.contains("reward zone"))
        XCTAssertTrue(script.contains("isCrossOriginAdURL"))
    }

    func testAsiaflixRotatingAdScriptsAndDomainsAreBlocked() {
        let list = ContentBlockerDefaultRules.makeAdBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))

        XCTAssertTrue(filters.contains(".*aarems\\.org.*"))
        XCTAssertTrue(filters.contains(".*valuesuffering\\.com.*"))
        XCTAssertTrue(filters.contains(".*welcomingexpulsion\\.com.*"))
        XCTAssertTrue(filters.contains(".*bertapert\\.com.*"))
        XCTAssertTrue(filters.contains(".*/[a-f0-9]+/invoke\\.js.*"))
        XCTAssertTrue(filters.contains(".*/[0-9]+/[a-f0-9]+$"))

        XCTAssertTrue(BrowserPopupPolicyEvaluator.isKnownAdOrPopunderDomain(host: "aarems.org"))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isKnownAdOrPopunderDomain(host: "wc.bertapert.com"))

        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains("atOptions"))
        XCTAssertTrue(script.contains("aarems\\.org"))
        XCTAssertTrue(script.contains("attributeFilter"))
    }

    func testGlobalCosmeticSelectorsAndUniversalScriptletCapabilities() {
        let list = ContentBlockerDefaultRules.makeAdBlockList()
        let selectors = Set(list.rules.compactMap(\.action.selector))

        // Generic ad slot, native card, GPT/DFP, and ad iframe selectors (no publisher-specific rules)
        XCTAssertTrue(selectors.contains { $0.contains(".ad-slot") && $0.contains(".ad-placeholder") })
        XCTAssertTrue(selectors.contains { $0.contains("div-gpt-ad") })
        XCTAssertTrue(selectors.contains { $0.contains(".sponsored-card") && $0.contains(".paid-content") })
        XCTAssertTrue(selectors.contains { $0.contains("[data-google-query-id]") && $0.contains("[data-ad-placement]") })
        XCTAssertTrue(selectors.contains { $0.contains("google_ads_iframe") && $0.contains("title='Advertisement'") })
        XCTAssertTrue(selectors.contains { $0.contains("anchor-ad") })

        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains("scrubNativeSponsoredCards"))
        XCTAssertTrue(script.contains("collapseEmptyAdSlots"))
        XCTAssertTrue(script.contains("collapseAdWrapperChain"))
        XCTAssertTrue(script.contains("isFloatingBlankBox"))
        XCTAssertTrue(script.contains("isProtectedElement"))
        XCTAssertTrue(script.contains("isMutatingByShield"))
        XCTAssertTrue(script.contains("pendingRoots"))
        XCTAssertTrue(script.contains("pushState"))
        XCTAssertTrue(script.contains("cloudflare\\.com"))
        // Must protect video/audio/PiP/chat/navigation
        XCTAssertTrue(script.contains("picture-in-picture"))
        XCTAssertTrue(script.contains("video-player"))
        XCTAssertTrue(script.contains("intercom"))
    }

    func testSafeGlobalCookieConsentHandlingGuardrails() {
        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains("handleCookieConsentBanners"))
        XCTAssertTrue(script.contains("isConfirmedConsentDialog"))
        XCTAssertTrue(script.contains("reject all"))
        XCTAssertTrue(script.contains("necessary only"))
        XCTAssertTrue(script.contains("continue without accepting"))
        // Must explicitly guard against clicking accept-all/allow-all or login modals
        XCTAssertTrue(script.contains("unsafeConsentButtonPattern"))
        XCTAssertTrue(script.contains("accept all"))
        XCTAssertTrue(script.contains("input[type=\"password\"]"))
        XCTAssertTrue(script.contains("__lidConsentHandled"))
        XCTAssertTrue(script.contains("restoreScrollIfConsentLocked"))
    }

    func testPopupShieldPreservesUserInitiatedBlankAuthWindows() {
        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains("isAdTarget || !hasRecentTrustedGesture"))
        XCTAssertFalse(script.contains("!strUrl || strUrl === 'about:blank' || adUrlPattern.test(strUrl)"))
        XCTAssertTrue(script.contains("4000"))
        XCTAssertTrue(script.contains("lidUserIntentBridge"))
    }

    func testConservativeCosmeticFilteringUsesConfirmedAdSelectorsOnly() {
        let script = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(script.contains(".ad-placeholder"))
        XCTAssertTrue(script.contains(".ad-leaderboard"))
        XCTAssertTrue(script.contains("[aria-label=\"Advertisement\"]"))
        XCTAssertTrue(script.contains("iframe[src*=\"criteo\"]"))
        XCTAssertTrue(script.contains("iframe[src*=\"amazon-adsystem\"]"))
        XCTAssertTrue(script.contains("collapseEmptyAdSlots"))
        // Must never include overly broad substring selectors that break legitimate UI
        XCTAssertFalse(script.contains("[class*=\"ad\"]"))
        XCTAssertFalse(script.contains("[id*=\"ad\"]"))
    }

    #if canImport(WebKit)
    @MainActor
    func testBuiltInContentRuleListsCompileWithWKContentRuleListStore() async throws {
        let storeDir = FileManager.default.temporaryDirectory.appendingPathComponent("wk-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let store = WKContentRuleListStore(url: storeDir)
        let blocker = BrowserContentBlocker(ruleListStore: store)
        await blocker.prepareRuleLists()
        XCTAssertNil(blocker.lastCompilationError, "All built-in content blocker lists must compile cleanly in WebKit: \(blocker.lastCompilationError ?? "")")
        XCTAssertNotNil(blocker.compiledRuleLists[BrowserContentBlocker.adBlockListID])
        XCTAssertNotNil(blocker.compiledRuleLists[BrowserContentBlocker.trackerBlockListID])
        XCTAssertNotNil(blocker.compiledRuleLists[BrowserContentBlocker.annoyanceBlockListID])
    }
    #endif
}
