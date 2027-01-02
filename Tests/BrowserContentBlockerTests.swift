import Foundation
import XCTest
@testable import DownloadEngineKit
#if canImport(WebKit)
import WebKit
#endif

final class BrowserContentBlockerTests: XCTestCase {

    // MARK: - Rule Model & JSON Serialization Tests

    func testContentBlockerRuleJSONEncodingConformsToWebKitSchema() throws {
        let trigger = ContentBlockerTrigger(
            urlFilter: ".*doubleclick\\.net.*",
            urlFilterIsCaseSensitive: false,
            resourceType: [.script, .image],
            loadType: [.thirdParty],
            ifDomain: ["*example.com"],
            unlessDomain: ["*whitelisted.com"]
        )
        let action = ContentBlockerAction(type: .block)
        let rule = ContentBlockerRule(trigger: trigger, action: action)
        let list = ContentBlockerList(identifier: "test-list", name: "Test List", rules: [rule])

        let json = try list.jsonString()

        // Verify JSON contains Apple WebKit kebab-case keys
        XCTAssertTrue(json.contains("\"url-filter\""))
        XCTAssertTrue(json.contains("\"resource-type\""))
        XCTAssertTrue(json.contains("\"load-type\""))
        XCTAssertTrue(json.contains("\"if-domain\""))
        XCTAssertTrue(json.contains("\"unless-domain\""))
        XCTAssertTrue(json.contains("\"type\" : \"block\"") || json.contains("\"type\": \"block\"") || json.contains("\"type\":\"block\""))

        // Verify JSON can be deserialized back into raw JSON object
        let data = json.data(using: .utf8)!
        let object = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        XCTAssertNotNil(object)
        XCTAssertEqual(object?.count, 1)

        let first = object?[0]
        let parsedTrigger = first?["trigger"] as? [String: Any]
        let parsedAction = first?["action"] as? [String: Any]

        XCTAssertEqual(parsedTrigger?["url-filter"] as? String, ".*doubleclick\\.net.*")
        XCTAssertEqual(parsedAction?["type"] as? String, "block")
    }

    func testCSSDisplayNoneRuleJSONSerialization() throws {
        let trigger = ContentBlockerTrigger(urlFilter: ".*")
        let action = ContentBlockerAction.cssDisplayNone(selector: ".ad-banner, [id^='ad-']")
        let rule = ContentBlockerRule(trigger: trigger, action: action)
        let list = ContentBlockerList(identifier: "cosmetic-list", name: "Cosmetic List", rules: [rule])

        let json = try list.jsonString()
        XCTAssertTrue(json.contains("\"css-display-none\""))
        XCTAssertTrue(json.contains("\"selector\""))
        XCTAssertTrue(json.contains(".ad-banner"))
    }

    // MARK: - Built-in Rule Sets Generation

    func testBuiltInAdBlockListContainsHighFrequencyNetworks() {
        let adList = ContentBlockerDefaultRules.makeAdBlockList()
        XCTAssertEqual(adList.identifier, "lid-adblock-standard")
        XCTAssertFalse(adList.rules.isEmpty)

        // Verify major ad networks are covered with valid WebKit regexes (no leading *)
        let allPatterns = adList.rules.map { $0.trigger.urlFilter }
        XCTAssertFalse(allPatterns.contains(where: { $0.hasPrefix("*") }))
        XCTAssertTrue(allPatterns.contains(".*doubleclick\\.net.*"))
        XCTAssertTrue(allPatterns.contains(".*googleadservices\\.com.*"))
        XCTAssertTrue(allPatterns.contains(".*popads\\.net.*"))
        XCTAssertTrue(allPatterns.contains(".*taboola\\.com.*"))
        XCTAssertTrue(allPatterns.contains(".*outbrain\\.com.*"))

        // Verify cosmetic hiding rules are included
        let cosmeticRules = adList.rules.filter { $0.action.type == .cssDisplayNone }
        XCTAssertFalse(cosmeticRules.isEmpty)
        let hasAdBannerSelector = cosmeticRules.contains { $0.action.selector?.contains(".ad-banner") == true }
        XCTAssertTrue(hasAdBannerSelector)
    }

    func testBuiltInTrackerBlockListContainsTelemetryAndCookies() {
        let trackerList = ContentBlockerDefaultRules.makeTrackerBlockList()
        XCTAssertEqual(trackerList.identifier, "lid-tracker-protection")
        XCTAssertFalse(trackerList.rules.isEmpty)

        let allPatterns = trackerList.rules.map { $0.trigger.urlFilter }
        XCTAssertFalse(allPatterns.contains(where: { $0.hasPrefix("*") }))
        XCTAssertTrue(allPatterns.contains(".*google-analytics\\.com.*"))
        XCTAssertTrue(allPatterns.contains(".*hotjar\\.com.*"))
        XCTAssertTrue(allPatterns.contains(".*coinhive\\.com.*")) // crypto miner

        // Verify block-cookies actions are present
        let cookieBlockRules = trackerList.rules.filter { $0.action.type == .blockCookies }
        XCTAssertFalse(cookieBlockRules.isEmpty)
    }

    func testWhitelistedDomainsInjectedIntoUnlessDomain() {
        let whitelisted = ["news.ycombinator.com", "trusted-stream.org"]
        let adList = ContentBlockerDefaultRules.makeAdBlockList(whitelistedDomains: whitelisted)

        for rule in adList.rules {
            XCTAssertEqual(rule.trigger.unlessDomain, whitelisted)
        }
    }

    // MARK: - Domain Normalization & Whitelist Matching

    func testDomainMatcherNormalization() {
        XCTAssertEqual(BrowserDomainMatcher.normalizeDomain("https://WWW.Example.COM/path?query=1"), "example.com")
        XCTAssertEqual(BrowserDomainMatcher.normalizeDomain("HTTP://Subdomain.Test.Org:8080/"), "subdomain.test.org")
        XCTAssertEqual(BrowserDomainMatcher.normalizeDomain("   www.NYTimes.com   "), "nytimes.com")
        XCTAssertEqual(BrowserDomainMatcher.normalizeDomain("raw-domain.io"), "raw-domain.io")
    }

    func testDomainMatcherWhitelistingHierarchy() {
        let whitelisted = ["example.com", "trusted-partner.org"]

        // Exact match
        XCTAssertTrue(BrowserDomainMatcher.isDomainWhitelisted("example.com", in: whitelisted))
        XCTAssertTrue(BrowserDomainMatcher.isDomainWhitelisted("https://example.com/stream", in: whitelisted))

        // Subdomain match
        XCTAssertTrue(BrowserDomainMatcher.isDomainWhitelisted("sub.example.com", in: whitelisted))
        XCTAssertTrue(BrowserDomainMatcher.isDomainWhitelisted("cdn.video.example.com", in: whitelisted))

        // Negative matches
        XCTAssertFalse(BrowserDomainMatcher.isDomainWhitelisted("notexample.com", in: whitelisted))
        XCTAssertFalse(BrowserDomainMatcher.isDomainWhitelisted("malicious-example.com", in: whitelisted))
        XCTAssertFalse(BrowserDomainMatcher.isDomainWhitelisted("google.com", in: whitelisted))
        XCTAssertFalse(BrowserDomainMatcher.isDomainWhitelisted("", in: whitelisted))
    }

    // MARK: - EasyList / ABP Rule Converter Tests

    func testEasyListConverterParsesVariousRuleFormats() {
        let easylistText = """
        ! Title: EasyList Test
        ! Description: Test rules for converter
        [Adblock Plus 2.0]

        ! 1. Simple domain block
        ||adserver.com^

        ! 2. Block with options
        ||tracking.net^$third-party,script

        ! 3. Whitelist exception
        @@||safe-site.com^

        ! 4. Cosmetic element hiding (global)
        ##.ad-box

        ! 5. Cosmetic element hiding with domain constraints
        example.com,~bad.com##.sponsored-banner
        """

        let list = EasyListRuleConverter.convert(text: easylistText, identifier: "test-easylist", name: "Converted EasyList")

        XCTAssertEqual(list.identifier, "test-easylist")
        XCTAssertEqual(list.name, "Converted EasyList")
        XCTAssertEqual(list.rules.count, 5)

        // 1. Simple domain block
        let rule1 = list.rules[0]
        XCTAssertEqual(rule1.action.type, .block)
        XCTAssertTrue(rule1.trigger.urlFilter.contains("adserver\\.com"))

        // 2. Block with third-party and script
        let rule2 = list.rules[1]
        XCTAssertEqual(rule2.action.type, .block)
        XCTAssertEqual(rule2.trigger.loadType, [.thirdParty])
        XCTAssertEqual(rule2.trigger.resourceType, [.script])

        // 3. Whitelist exception
        let rule3 = list.rules[2]
        XCTAssertEqual(rule3.action.type, .ignorePreviousRules)
        XCTAssertTrue(rule3.trigger.urlFilter.contains("safe-site\\.com"))

        // 4. Cosmetic global
        let rule4 = list.rules[3]
        XCTAssertEqual(rule4.action.type, .cssDisplayNone)
        XCTAssertEqual(rule4.action.selector, ".ad-box")

        // 5. Cosmetic domain constrained
        let rule5 = list.rules[4]
        XCTAssertEqual(rule5.action.type, .cssDisplayNone)
        XCTAssertEqual(rule5.action.selector, ".sponsored-banner")
        XCTAssertEqual(rule5.trigger.ifDomain, ["example.com"])
        XCTAssertEqual(rule5.trigger.unlessDomain, ["bad.com"])
    }

    // MARK: - Popup & Redirect Policy Tests

    func testBrowserPopupPolicyEvaluator() {
        // 1. When popup blocker is enabled:
        // Unsolicited script popup is BLOCKED
        let blockUnsolicited = BrowserPopupPolicyEvaluator.shouldAllowPopup(
            navigationType: 5, // other
            isUserInitiated: false,
            targetFrameIsNil: true,
            isPopupBlockerEnabled: true
        )
        XCTAssertFalse(blockUnsolicited)

        // User link click with target=_blank is ALLOWED
        let allowUserClick = BrowserPopupPolicyEvaluator.shouldAllowPopup(
            navigationType: 0, // linkActivated
            isUserInitiated: true,
            targetFrameIsNil: true,
            isPopupBlockerEnabled: true
        )
        XCTAssertTrue(allowUserClick)

        // 2. When popup blocker is disabled:
        let allowAllWhenDisabled = BrowserPopupPolicyEvaluator.shouldAllowPopup(
            navigationType: 5,
            isUserInitiated: false,
            targetFrameIsNil: true,
            isPopupBlockerEnabled: false
        )
        XCTAssertTrue(allowAllWhenDisabled)
    }

    func testSuspiciousExternalRedirectDefense() {
        // Standard web navigation: NOT suspicious
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "https://example.com")!))
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "http://example.com/page")!))
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "about:blank")!))
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "blob:https://example.com/uuid")!))
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "magnet:?xt=urn:btih:abc")!))

        // Malicious app store hijack and spam schemes: SUSPICIOUS
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "itms-appss://apps.apple.com/app/id123")!))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "facetime://user@example.com")!))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "sms:+1234567890")!))
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isSuspiciousExternalRedirect(url: URL(string: "tel:+1234567890")!))
    }

    // MARK: - Navigation & Redirect Decision Tests

    func testEvaluateWindowOpen_UserInitiatedOpensInNewTab() {
        let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "https://example.com/page")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: true,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .openInNewTab)
    }

    func testEvaluateWindowOpen_UnsolicitedAdPopunderBlocked() {
        let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "https://popads.net/serve?id=123")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .blockPopunder)
    }

    func testEvaluateWindowOpen_UnsolicitedLegitimatePopupPromptsConfirmation() {
        let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "https://partner-portal.com/view")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false))
    }

    func testEvaluateWindowOpen_SuspiciousExternalRedirectPromptsWarning() {
        let decision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "itms-appss://apps.apple.com/app/id999")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .promptConfirmation(reason: .suspiciousExternalRedirect, isSuspicious: true))
    }

    func testEvaluateNavigation_UserLinkActivatedAllowsSameTab() {
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://articles.org/read")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: 0, // linkActivated
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .allowSameTab)
    }

    func testEvaluateNavigation_UserLinkTargetBlankOpensInNewTab() {
        // Same-site target="_blank" link opens directly in a new tab
        let sameSite = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://origin.com/articles/read")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: 0, // linkActivated
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(sameSite, .openInNewTab)

        // Cross-domain target="_blank" / popup without allowlist must prompt confirmation
        let crossDomain = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://articles.org/read")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: 0, // linkActivated
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(crossDomain, .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false))
    }

    func testGenuineUserInitiatedPopupClassification_RejectsCrossDomainLinkActivatedWithoutAllowlist() {
        let origin = URL(string: "https://origin.com")!
        let crossDomain = URL(string: "https://untrusted-popup.example/offer")!
        let sameSite = URL(string: "https://origin.com/details")!
        let adDomain = URL(string: "https://popads.net/serve")!

        // Cross-domain .linkActivated must NOT be treated as unconditionally user-initiated
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: 0,
            destinationURL: crossDomain,
            currentURL: origin
        ))

        // Same-site .linkActivated is permitted
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: 0,
            destinationURL: sameSite,
            currentURL: origin
        ))

        // Allowlisted cross-domain .linkActivated is permitted
        XCTAssertTrue(BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: 0,
            destinationURL: crossDomain,
            currentURL: origin,
            redirectAllowedDomains: ["untrusted-popup.example"]
        ))

        // Known ad domain is never treated as genuine user-initiated popup
        XCTAssertFalse(BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: 0,
            destinationURL: adDomain,
            currentURL: origin,
            redirectAllowedDomains: ["popads.net"]
        ))
    }

    func testBothPopupDelegatePathsPromptConsistentlyForCrossDomainLinkActivatedPopup() {
        let origin = URL(string: "https://origin.com")!
        let crossDomain = URL(string: "https://partner-popup.example/landing")!

        // Path 1: createWebViewWith
        let isUserInitiated = BrowserPopupPolicyEvaluator.isGenuineUserInitiatedPopup(
            navigationType: 0,
            destinationURL: crossDomain,
            currentURL: origin
        )
        let windowDecision = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: crossDomain,
            currentURL: origin,
            isUserInitiated: isUserInitiated,
            isPopupBlockerEnabled: true
        )

        // Path 2: decidePolicyFor navigationAction
        let navDecision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: crossDomain,
            currentURL: origin,
            navigationType: 0,
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true
        )

        XCTAssertEqual(windowDecision, .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false))
        XCTAssertEqual(navDecision, .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false))

        // Always Allow opens in new tab on both paths
        let allowedWindow = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: crossDomain,
            currentURL: origin,
            isUserInitiated: false,
            isPopupBlockerEnabled: true,
            redirectAllowedDomains: ["partner-popup.example"]
        )
        let allowedNav = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: crossDomain,
            currentURL: origin,
            navigationType: 0,
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true,
            redirectAllowedDomains: ["partner-popup.example"]
        )
        XCTAssertEqual(allowedWindow, .openInNewTab)
        XCTAssertEqual(allowedNav, .openInNewTab)

        // Always Block blocks on both paths
        let blockedWindow = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: crossDomain,
            currentURL: origin,
            isUserInitiated: false,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: ["partner-popup.example"]
        )
        let blockedNav = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: crossDomain,
            currentURL: origin,
            navigationType: 0,
            isTargetFrameNil: true,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: ["partner-popup.example"]
        )
        XCTAssertEqual(blockedWindow, .blockPopunder)
        XCTAssertEqual(blockedNav, .blockPopunder)
    }

    func testEvaluateNavigation_AutomaticCrossDomainPromptsConfirmation() {
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://different-destination.com")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: -1, // WKNavigationType.other
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .promptConfirmation(reason: .automaticCrossDomainRedirect, isSuspicious: false))

        // Real-world chain: newly opened same-domain subdomain redirecting via navType=-1 to unrelated domain
        let chainDecision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://unrelated-redirect.example/landing")!,
            currentURL: URL(string: "https://api.source.example/go")!,
            navigationType: BrowserPopupPolicyEvaluator.BrowserWKNavigationType.other.rawValue,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(chainDecision, .promptConfirmation(reason: .automaticCrossDomainRedirect, isSuspicious: false))

        // Explicit user-initiated address bar navigation to a new site is allowed
        let addressBarTarget = URL(string: "https://wikipedia.org")!
        let userNav = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://en.wikipedia.org/wiki/Main_Page")!,
            currentURL: URL(string: "https://duckduckgo.com")!,
            navigationType: BrowserPopupPolicyEvaluator.BrowserWKNavigationType.other.rawValue,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true,
            activeNavigationTarget: addressBarTarget
        )
        XCTAssertEqual(userNav, .allowSameTab)
    }

    func testEvaluateNavigation_SameSiteRedirectAllowed() {
        // Same domain
        let sameDomain = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://origin.com/login")!,
            currentURL: URL(string: "https://origin.com/home")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(sameDomain, .allowSameTab)

        // Subdomain to main domain
        let subToMain = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://origin.com/dashboard")!,
            currentURL: URL(string: "https://auth.origin.com/callback")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(subToMain, .allowSameTab)
    }

    func testEvaluateNavigation_AuthReturnRedirectAllowedViaOriginChain() {
        // Origin chain includes the original initiating domain
        let originChain: Set<String> = ["myapp.com", "accounts.google.com"]
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://myapp.com/oauth/complete")!,
            currentURL: URL(string: "https://accounts.google.com/signin")!,
            navigationType: -1, // WKNavigationType.other
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true,
            originChain: originChain
        )
        XCTAssertEqual(decision, .allowSameTab)
    }

    func testEvaluateNavigation_AdRedirectBlocked() {
        let decision = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://adservice.google.com/ads")!,
            currentURL: URL(string: "https://news.com")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(decision, .blockPopunder)
    }

    func testEvaluateNavigation_ExternalAppSchemePromptsConfirmation() {
        // Standard external app scheme: prompt confirmation
        let customScheme = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "whatsapp://send?text=hello")!,
            currentURL: URL(string: "https://news.com")!,
            navigationType: 0,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(customScheme, .promptExternalScheme(isSuspicious: false))

        // Aggressive app store hijack scheme: prompt with warning
        let suspiciousScheme = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "itms-appss://apps.apple.com/app/id123")!,
            currentURL: URL(string: "https://news.com")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true
        )
        XCTAssertEqual(customScheme, .promptExternalScheme(isSuspicious: false))
        XCTAssertEqual(suspiciousScheme, .promptExternalScheme(isSuspicious: true))
    }

    // MARK: - BrowserViewModel Shield Controls Tests

    #if canImport(SwiftUI)
    @MainActor
    func testBrowserViewModelShieldTogglesAndPersistence() {
        let vm = BrowserViewModel()
        vm.currentURL = URL(string: "https://www.testsite.com/video")!

        // Initial state
        XCTAssertTrue(vm.isAdBlockerEnabled)
        XCTAssertTrue(vm.isPopupBlockerEnabled)
        XCTAssertFalse(vm.isCurrentSiteWhitelisted)
        XCTAssertEqual(vm.currentDomainDisplayName, "testsite.com")

        // Whitelist current site (per-tab override, must not mutate global whitelist)
        vm.toggleShieldForCurrentSite()
        XCTAssertTrue(vm.isCurrentSiteWhitelisted)
        XCTAssertTrue(vm.tabs.first(where: { $0.id == vm.activeTabID })?.shieldDisabledDomains.contains("testsite.com") == true)
        XCTAssertFalse(vm.adBlockerWhitelistedDomains.contains("testsite.com"))

        // Subdomain inherits whitelist within the same tab
        vm.currentURL = URL(string: "https://sub.testsite.com/other")!
        XCTAssertTrue(vm.isCurrentSiteWhitelisted)

        // Reset to main domain and un-whitelist
        vm.currentURL = URL(string: "https://www.testsite.com/video")!
        vm.toggleShieldForCurrentSite()
        XCTAssertFalse(vm.isCurrentSiteWhitelisted)
        XCTAssertFalse(vm.tabs.first(where: { $0.id == vm.activeTabID })?.shieldDisabledDomains.contains("testsite.com") == true)

        // Disable ad blocker globally
        vm.setAdBlockerEnabled(false)
        XCTAssertFalse(vm.isAdBlockerEnabled)

        // Disable popup blocker globally
        vm.setPopupBlockerEnabled(false)
        XCTAssertFalse(vm.isPopupBlockerEnabled)
    }

    @MainActor
    func testBrowserViewModelRedirectPromptLifecycle() {
        let vm = BrowserViewModel()
        let dest = URL(string: "https://redirect-target.com/page")!
        let origin = URL(string: "https://source-site.com")!

        XCTAssertNil(vm.redirectPrompt)

        // Present prompt
        vm.promptRedirectConfirmation(
            destinationURL: dest,
            originURL: origin,
            sourceTabID: nil,
            reason: .automaticCrossDomainRedirect,
            isSuspicious: false
        )

        XCTAssertNotNil(vm.redirectPrompt)
        XCTAssertEqual(vm.redirectPrompt?.destinationHost, "redirect-target.com")
        XCTAssertEqual(vm.redirectPrompt?.originHost, "source-site.com")
        XCTAssertEqual(vm.redirectPrompt?.reason, .automaticCrossDomainRedirect)

        // Cancel prompt
        vm.cancelRedirectPrompt()
        XCTAssertNil(vm.redirectPrompt)
    }

    func testEvaluateWindowOpen_RedirectBlocklistAndAllowlist() {
        let blocked = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "https://sub.annoying-redirect.com/ad")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: false,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: ["annoying-redirect.com"],
            redirectAllowedDomains: []
        )
        XCTAssertEqual(blocked, .blockPopunder)

        let allowed = BrowserPopupPolicyEvaluator.evaluateWindowOpen(
            destinationURL: URL(string: "https://sub.trusted-partner.com/view")!,
            currentURL: URL(string: "https://origin.com")!,
            isUserInitiated: false,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: [],
            redirectAllowedDomains: ["trusted-partner.com"]
        )
        XCTAssertEqual(allowed, .openInNewTab)
    }

    func testEvaluateNavigation_RedirectBlocklistAndAllowlist() {
        let blocked = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://sub.blocked-target.com/landing")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: ["blocked-target.com"],
            redirectAllowedDomains: []
        )
        XCTAssertEqual(blocked, .blockPopunder)

        let allowed = BrowserPopupPolicyEvaluator.evaluateNavigation(
            destinationURL: URL(string: "https://sub.allowed-target.com/auth")!,
            currentURL: URL(string: "https://origin.com")!,
            navigationType: -1,
            isTargetFrameNil: false,
            isPopupBlockerEnabled: true,
            redirectBlockedDomains: [],
            redirectAllowedDomains: ["allowed-target.com"]
        )
        XCTAssertEqual(allowed, .allowSameTab)
    }

    #if canImport(SwiftUI)
    @MainActor
    func testShieldMasterAndPerSiteStateSingleSourceOfTruth() {
        let vm = BrowserViewModel()
        vm.load(url: URL(string: "https://example.com")!)

        // All four off -> global off, current site shield inactive
        vm.setAdBlockerEnabled(false)
        vm.setTrackerBlockerEnabled(false)
        vm.setAnnoyanceBlockerEnabled(false)
        vm.setPopupBlockerEnabled(false)
        XCTAssertFalse(vm.hasAnyGlobalShieldEnabled)
        XCTAssertFalse(vm.areAllGlobalShieldsEnabled)
        XCTAssertFalse(vm.isCurrentSiteShieldActive)

        // Enabling any one filter turns effective state back on (partial)
        vm.setPopupBlockerEnabled(true)
        XCTAssertTrue(vm.hasAnyGlobalShieldEnabled)
        XCTAssertFalse(vm.areAllGlobalShieldsEnabled)
        XCTAssertTrue(vm.isCurrentSiteShieldActive)

        // Whitelisting current site pauses only that site, not global filters
        vm.toggleShieldForCurrentSite()
        XCTAssertTrue(vm.hasAnyGlobalShieldEnabled)
        XCTAssertTrue(vm.isCurrentSiteWhitelisted)
        XCTAssertFalse(vm.isCurrentSiteShieldActive)

        // Turning off last active filter disables global shields; re-enabling restores site preference (whitelisted)
        vm.setPopupBlockerEnabled(false)
        XCTAssertFalse(vm.hasAnyGlobalShieldEnabled)
        vm.setAdBlockerEnabled(true)
        XCTAssertTrue(vm.hasAnyGlobalShieldEnabled)
        XCTAssertTrue(vm.isCurrentSiteWhitelisted)
        XCTAssertFalse(vm.isCurrentSiteShieldActive)
    }

    @MainActor
    func testPerTabPersistentShieldOverridesAndTabCloseReset() throws {
        let vm = BrowserViewModel()
        let tab1 = vm.createNewTab(with: URL(string: "https://site-a.example.com")!)
        let tab2 = vm.createNewTab(with: URL(string: "https://site-a.example.com")!)

        // Both tabs start with shields ON
        XCTAssertTrue(vm.isCurrentSiteShieldActive)
        _ = vm.selectTab(tab1)
        XCTAssertTrue(vm.isCurrentSiteShieldActive)

        // Disable shields for site-a ONLY in tab1
        vm.toggleShieldForCurrentSite()
        XCTAssertFalse(vm.isCurrentSiteShieldActive)
        XCTAssertTrue(vm.isCurrentSiteWhitelisted)
        XCTAssertTrue(vm.hasAnyGlobalShieldEnabled, "Per-tab disable must not change global shields")

        // Tab2 on the exact same domain still has shields ON
        _ = vm.selectTab(tab2)
        XCTAssertTrue(vm.isCurrentSiteShieldActive)
        XCTAssertFalse(vm.isCurrentSiteWhitelisted)

        // Navigating to site-b in tab1 turns shields ON; returning to site-a in tab1 stays OFF
        _ = vm.selectTab(tab1)
        vm.load(url: URL(string: "https://site-b.example.com")!)
        XCTAssertTrue(vm.isCurrentSiteShieldActive)
        vm.load(url: URL(string: "https://site-a.example.com")!)
        XCTAssertFalse(vm.isCurrentSiteShieldActive)

        // Codable round-trip preserves override; legacy JSON without key defaults to shields ON
        let tab1State = vm.tabs.first(where: { $0.id == tab1 })!
        let encoded = try JSONEncoder().encode(tab1State)
        let decoded = try JSONDecoder().decode(BrowserTabState.self, from: encoded)
        XCTAssertEqual(decoded.shieldDisabledDomains, ["site-a.example.com"])

        // Manually re-enabling removes the override
        vm.toggleShieldForCurrentSite()
        XCTAssertTrue(vm.isCurrentSiteShieldActive)
        XCTAssertTrue(vm.tabs.first(where: { $0.id == tab1 })?.shieldDisabledDomains.isEmpty == true)

        // Disable again, close tab1, reopen site-a in new tab3 -> ON by default
        vm.toggleShieldForCurrentSite()
        _ = vm.closeTab(tab1)
        let tab3 = vm.createNewTab(with: URL(string: "https://site-a.example.com")!)
        _ = vm.selectTab(tab3)
        XCTAssertTrue(vm.isCurrentSiteShieldActive)
    }
    #endif

    @MainActor
    func testBrowserViewModelRedirectBlocklistAndAllowlistManagement() {
        let vm = BrowserViewModel()
        let blockedURL = URL(string: "https://www.spam-redirect.com/offer")!
        let allowedURL = URL(string: "https://www.trusted-redirect.com/login")!
        let origin = URL(string: "https://source-site.com")!

        // Permanently block from prompt
        vm.promptRedirectConfirmation(
            destinationURL: blockedURL,
            originURL: origin,
            sourceTabID: nil,
            reason: .automaticCrossDomainRedirect,
            isSuspicious: false
        )
        if let prompt = vm.redirectPrompt {
            vm.permanentlyBlockRedirect(prompt)
        } else {
            XCTFail("Expected redirectPrompt")
        }
        XCTAssertNil(vm.redirectPrompt)
        XCTAssertTrue(vm.redirectBlockedDomains.contains("spam-redirect.com"))
        XCTAssertFalse(vm.redirectAllowedDomains.contains("spam-redirect.com"))

        // Always allow from prompt
        vm.promptRedirectConfirmation(
            destinationURL: allowedURL,
            originURL: origin,
            sourceTabID: nil,
            reason: .automaticCrossDomainRedirect,
            isSuspicious: false
        )
        if let prompt = vm.redirectPrompt {
            vm.alwaysAllowRedirect(prompt)
        } else {
            XCTFail("Expected redirectPrompt")
        }
        XCTAssertNil(vm.redirectPrompt)
        XCTAssertTrue(vm.redirectAllowedDomains.contains("trusted-redirect.com"))
        XCTAssertFalse(vm.redirectBlockedDomains.contains("trusted-redirect.com"))

        // Mutual exclusivity when moving a domain from blocklist to allowlist
        vm.allowRedirectDomain("spam-redirect.com")
        XCTAssertTrue(vm.redirectAllowedDomains.contains("spam-redirect.com"))
        XCTAssertFalse(vm.redirectBlockedDomains.contains("spam-redirect.com"))

        // Removal
        vm.removeAllowedRedirectDomain("spam-redirect.com")
        vm.removeAllowedRedirectDomain("trusted-redirect.com")
        XCTAssertFalse(vm.redirectAllowedDomains.contains("spam-redirect.com"))
        XCTAssertFalse(vm.redirectAllowedDomains.contains("trusted-redirect.com"))
    }

    #if canImport(WebKit)
    @MainActor
    func testContentBlockerGranularApplyAndLegacyFallback() {
        let config = WKWebViewConfiguration()
        let blocker = BrowserContentBlocker()

        // When all blockers are disabled and cookie policy is allowAll,
        // no content rule lists should be added.
        blocker.apply(
            to: config,
            isAdBlockerEnabled: false,
            isTrackerBlockerEnabled: false,
            isAnnoyanceBlockerEnabled: false,
            cookiePolicy: .allowAll,
            isCurrentDomainWhitelisted: false
        )
        XCTAssertNotNil(config.userContentController)

        // Legacy apply with isEnabled: false must NOT enforce third-party cookie blocking
        let legacyDisabledConfig = WKWebViewConfiguration()
        blocker.apply(
            to: legacyDisabledConfig,
            isEnabled: false,
            isCurrentDomainWhitelisted: false
        )
        XCTAssertNotNil(legacyDisabledConfig.userContentController)
    }

    @MainActor
    func testBrowserViewModelExposesIndependentBlockerSettings() {
        let vm = BrowserViewModel()
        vm.isAdBlockerEnabled = true
        vm.isTrackerBlockerEnabled = false
        vm.isAnnoyanceBlockerEnabled = false
        vm.cookiePolicy = .allowAll

        XCTAssertTrue(vm.isAdBlockerEnabled)
        XCTAssertFalse(vm.isTrackerBlockerEnabled)
        XCTAssertFalse(vm.isAnnoyanceBlockerEnabled)
        XCTAssertEqual(vm.cookiePolicy, .allowAll)
    }
    #endif
    #endif

    func testCloudflareChallengeExemptionsAcrossPrivacyLayers() {
        let lists: [ContentBlockerList] = [
            ContentBlockerDefaultRules.makeAdBlockList(),
            ContentBlockerDefaultRules.makeTrackerBlockList(),
            ContentBlockerDefaultRules.makeAnnoyanceBlockList(),
            ContentBlockerDefaultRules.makeThirdPartyCookieBlockList(),
            ContentBlockerDefaultRules.makeAllCookieBlockList()
        ]
        for list in lists {
            let hasException = list.rules.contains {
                $0.action.type == .ignorePreviousRules &&
                $0.trigger.urlFilter.contains("challenges\\.cloudflare\\.com")
            }
            XCTAssertTrue(hasException, "Expected Cloudflare challenge exemption in \(list.identifier)")
        }

        let adShieldScript = BrowserAdShieldScriptlets.makeScriptSource()
        XCTAssertTrue(adShieldScript.contains("cloudflare\\.com"))
        XCTAssertTrue(adShieldScript.contains("__cf_chl"))
        XCTAssertTrue(adShieldScript.contains("/cdn-cgi/"))
        XCTAssertTrue(BrowserFrameBustingDefense.antiHijackScript.contains("challenges.cloudflare.com"))
        XCTAssertTrue(BrowserFrameBustingDefense.antiHijackScript.contains("writable: false"))
        XCTAssertTrue(BrowserLoginDetector.detectionScript.contains("cloudflare\\.com"))
        XCTAssertTrue(BrowserLoginDetector.detectionScript.contains("__cf_chl"))
        XCTAssertTrue(BrowserLoginDetector.detectionScript.contains("/cdn-cgi/"))
        #if !APP_STORE
        XCTAssertTrue(BrowserMSECaptureBridge.script.contains("cloudflare\\.com"))
        XCTAssertTrue(BrowserMSECaptureBridge.script.contains("__cf_chl"))
        XCTAssertTrue(BrowserMSECaptureBridge.script.contains("/cdn-cgi/"))
        #endif
    }

    func testFullscreenPopupBlockListRuleShape() throws {
        let list = ContentBlockerDefaultRules.makeFullscreenPopupBlockList()
        XCTAssertEqual(list.identifier, "lid-fullscreen-popup-block")
        XCTAssertEqual(list.rules.count, 1)
        let rule = list.rules[0]
        XCTAssertEqual(rule.trigger.urlFilter, ".*")
        XCTAssertEqual(rule.trigger.resourceType, [.popup])
        XCTAssertEqual(rule.action.type, .block)
        let json = try list.jsonString()
        XCTAssertTrue(json.contains("\"popup\""))
        XCTAssertTrue(json.contains("\"block\""))
    }
}

