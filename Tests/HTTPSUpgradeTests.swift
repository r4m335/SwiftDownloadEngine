import XCTest
@testable import DownloadEngineKit

final class HTTPSUpgradeTests: XCTestCase {
    func testUpgradesPublicHTTPURLToHTTPS() {
        let httpURL = URL(string: "http://example.com/path/page.html?q=1")!
        let upgraded = BrowserURLResolver.upgradedHTTPSURL(for: httpURL)
        XCTAssertEqual(upgraded?.absoluteString, "https://example.com/path/page.html?q=1")
    }

    func testDoesNotUpgradeAlreadyHTTPSOrNonHTTP() {
        let httpsURL = URL(string: "https://example.com/path")!
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: httpsURL))

        let magnetURL = URL(string: "magnet:?xt=urn:btih:1234567890abcdef1234567890abcdef12345678")!
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: magnetURL))
    }

    func testDoesNotUpgradeLocalhostOrPrivateNetworkHosts() {
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://localhost:8080/test")!))
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://127.0.0.1:3000/")!))
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://192.168.1.50/admin")!))
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://10.0.0.1/status")!))
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://172.16.5.4/")!))
        XCTAssertNil(BrowserURLResolver.upgradedHTTPSURL(for: URL(string: "http://printer.local/")!))
    }
}
