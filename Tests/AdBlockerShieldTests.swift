import XCTest
@testable import DownloadEngineKit

final class AdBlockerShieldTests: XCTestCase {
    func testAdBlockListIncludesYouTubeEndpointsAndCosmeticSelectors() {
        let list = ContentBlockerDefaultRules.makeAdBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))
        let selectors = Set(list.rules.compactMap(\.action.selector))

        XCTAssertTrue(filters.contains(".*youtube\\.com/api/stats/ads.*"))
        XCTAssertTrue(filters.contains(".*youtube\\.com/pagead/.*"))
        XCTAssertTrue(filters.contains(".*youtube\\.com/youtubei/v1/player/ad_break.*"))
        XCTAssertTrue(filters.contains("*imasdk.googleapis.com*"))
        XCTAssertTrue(filters.contains("*amazon-adsystem.com*"))

        XCTAssertTrue(selectors.contains { $0.contains("ytd-ad-slot-renderer") })
        XCTAssertTrue(selectors.contains { $0.contains("#player-ads") })
        XCTAssertTrue(selectors.contains { $0.contains("ins.adsbygoogle") })
    }

    func testTrackerListIncludesMajorAnalyticsAndPixels() {
        let list = ContentBlockerDefaultRules.makeTrackerBlockList()
        let filters = Set(list.rules.map(\.trigger.urlFilter))

        XCTAssertTrue(filters.contains("*connect.facebook.net/signals/*"))
        XCTAssertTrue(filters.contains("*analytics.tiktok.com*"))
        XCTAssertTrue(filters.contains("*app.appsflyer.com*"))
    }

    func testAdShieldScriptletContainsYouTubePrunerAndWhitelist() {
        let script = BrowserAdShieldScriptlets.makeScriptSource(whitelistedDomains: ["https://www.Example.com/watch"])
        XCTAssertTrue(script.contains("adPlacements"))
        XCTAssertTrue(script.contains("playerAds"))
        XCTAssertTrue(script.contains("/youtubei/v1/player"))
        XCTAssertTrue(script.contains("ytp-ad-skip-button"))
        XCTAssertTrue(script.contains("\"example.com\""))
    }
}
