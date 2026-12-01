import XCTest
@testable import DownloadEngineKit

final class ShareExtensionHandoffTests: XCTestCase {
    func testMakeAndParseHTTPDownloadHandoffURL() {
        let target = URL(string: "https://example.com/path/video.mp4?token=abc&v=1")!
        let handoff = ShareExtensionHandoff.makeHandoffURL(for: target)
        XCTAssertNotNil(handoff)
        XCTAssertEqual(handoff?.scheme, ShareExtensionHandoff.customURLScheme)
        XCTAssertEqual(ShareExtensionHandoff.parseIncomingURL(handoff!), .httpDownload(target))
    }

    func testMakeAndParseMagnetHandoffURL() {
        let magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Sample"
        let magnetURL = URL(string: magnet)!
        let handoff = ShareExtensionHandoff.makeHandoffURL(for: magnetURL)
        XCTAssertNotNil(handoff)
        XCTAssertEqual(ShareExtensionHandoff.parseIncomingURL(handoff!), .magnet(magnet))
        XCTAssertEqual(ShareExtensionHandoff.parseIncomingURL(magnetURL), .magnet(magnet))
    }

    func testRejectsUnsupportedSchemes() {
        XCTAssertNil(ShareExtensionHandoff.makeHandoffURL(for: URL(string: "javascript:alert(1)")!))
        XCTAssertNil(ShareExtensionHandoff.parseIncomingURL(URL(string: "swiftdownloadengine://download?url=file:///etc/passwd")!))
        XCTAssertNil(ShareExtensionHandoff.parseIncomingURL(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    func testParsesTorrentFileURL() {
        let torrentURL = URL(fileURLWithPath: "/tmp/ubuntu-24.04.torrent")
        XCTAssertEqual(ShareExtensionHandoff.parseIncomingURL(torrentURL), .torrentFile(torrentURL))
    }

    func testPendingPayloadEnqueueAndConsume() {
        let suiteName = "ShareExtensionHandoffTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let p1 = ShareExtensionPayload(urlString: "https://example.com/a.zip", title: "Archive A")
        let p2 = ShareExtensionPayload(urlString: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567", title: "Torrent B")
        ShareExtensionHandoff.enqueuePendingPayload(p1, defaults: defaults)
        ShareExtensionHandoff.enqueuePendingPayload(p2, defaults: defaults)

        let consumed = ShareExtensionHandoff.consumePendingPayloads(defaults: defaults)
        XCTAssertEqual(consumed.map(\.urlString), [p1.urlString, p2.urlString])

        let secondConsume = ShareExtensionHandoff.consumePendingPayloads(defaults: defaults)
        XCTAssertTrue(secondConsume.isEmpty)
    }
}
