import XCTest
@testable import DownloadEngineKit

final class BrowserLocalNetworkGuardTests: XCTestCase {
    func testDetectsPrivateIPv4AndLocalHostnames() {
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("192.168.1.1"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("10.0.0.5"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("172.16.0.1"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("172.31.255.254"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("127.0.0.1"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("169.254.1.10"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("localhost"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("my-nas.local"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("router.local."))
    }

    func testDetectsPrivateIPv6() {
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("::1"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("[::1]"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("fd00::1"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("fc00::abcd"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("fe80::1%en0"))
        XCTAssertTrue(BrowserLocalNetworkGuard.isLocalNetworkHost("::ffff:192.168.0.1"))
    }

    func testAllowsPublicHosts() {
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("example.com"))
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("8.8.8.8"))
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("172.15.255.255"))
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("172.32.0.1"))
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("192.169.1.1"))
        XCTAssertFalse(BrowserLocalNetworkGuard.isLocalNetworkHost("2001:4860:4860::8888"))
    }

    func testWarnsOnlyOnUnapprovedPublicToLocalNavigation() {
        let publicPage = URL(string: "https://example.com/")!
        let localNAS = URL(string: "http://192.168.1.50:5000/")!
        let localOther = URL(string: "http://my-nas.local/files")!

        XCTAssertTrue(BrowserLocalNetworkGuard.shouldWarnOnNavigation(from: publicPage, to: localNAS, approvedHosts: []))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldWarnOnNavigation(from: publicPage, to: localNAS, approvedHosts: ["192.168.1.50"]))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldWarnOnNavigation(from: localNAS, to: localOther, approvedHosts: []))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldWarnOnNavigation(from: nil, to: localNAS, approvedHosts: []))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldWarnOnNavigation(from: publicPage, to: URL(string: "https://docs.example.org/")!, approvedHosts: []))
    }

    func testSkipsHTTPSUpgradeForLocalAddresses() {
        XCTAssertTrue(BrowserLocalNetworkGuard.shouldSkipHTTPSUpgrade(for: URL(string: "http://192.168.1.1/")!))
        XCTAssertTrue(BrowserLocalNetworkGuard.shouldSkipHTTPSUpgrade(for: URL(string: "http://my-server.local:8080/")!))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldSkipHTTPSUpgrade(for: URL(string: "http://example.com/")!))
    }

    func testBlocksAutomaticDownloadFromPublicToLocal() {
        let publicPage = URL(string: "https://example.com/")!
        let localFile = URL(string: "http://192.168.1.10/secret.zip")!
        let publicFile = URL(string: "https://cdn.example.com/file.zip")!

        XCTAssertTrue(BrowserLocalNetworkGuard.shouldBlockAutomaticDownload(from: publicPage, to: localFile))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldBlockAutomaticDownload(from: localFile, to: localFile))
        XCTAssertFalse(BrowserLocalNetworkGuard.shouldBlockAutomaticDownload(from: publicPage, to: publicFile))
    }
}
