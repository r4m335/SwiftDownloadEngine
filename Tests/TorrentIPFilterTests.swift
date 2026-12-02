import XCTest
@testable import DownloadEngineKit

final class TorrentIPFilterTests: XCTestCase {
    func testParseDatP2PAndCIDRBlocklists() {
        let content = """
        # Comment line
        // Another comment
        001.002.003.000 - 001.002.003.255 , 000 , Bogon Range
        Bad Peer Group:10.20.30.1-10.20.30.10
        192.168.50.0/24
        203.0.113.42
        """
        let ranges = TorrentIPFilterParser.parse(text: content)
        XCTAssertEqual(ranges.count, 4)

        XCTAssertTrue(TorrentIPFilterParser.isBlocked(ipAddress: "1.2.3.100", in: ranges))
        XCTAssertFalse(TorrentIPFilterParser.isBlocked(ipAddress: "1.2.4.1", in: ranges))

        XCTAssertTrue(TorrentIPFilterParser.isBlocked(ipAddress: "10.20.30.5", in: ranges))
        XCTAssertFalse(TorrentIPFilterParser.isBlocked(ipAddress: "10.20.30.11", in: ranges))

        XCTAssertTrue(TorrentIPFilterParser.isBlocked(ipAddress: "192.168.50.254", in: ranges))
        XCTAssertFalse(TorrentIPFilterParser.isBlocked(ipAddress: "192.168.51.1", in: ranges))

        XCTAssertTrue(TorrentIPFilterParser.isBlocked(ipAddress: "203.0.113.42", in: ranges))
        XCTAssertFalse(TorrentIPFilterParser.isBlocked(ipAddress: "203.0.113.43", in: ranges))
    }

    func testPackRangesBinaryLayout() {
        let ranges = [IPFilterRange(start: 0x01020304, end: 0x010203FF)]
        let packed = TorrentIPFilterParser.packRanges(ranges)
        XCTAssertEqual(packed.count, 8)
        XCTAssertEqual(packed, Data([0x04, 0x03, 0x02, 0x01, 0xFF, 0x03, 0x02, 0x01]))
    }

    func testImportAndLoadBlocklistFile() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IPFilterTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let source = tempDir.appendingPathComponent("blocklist.p2p")
        let dest = tempDir.appendingPathComponent("stored.dat")
        try Data("Spammer:45.33.32.1-45.33.32.255\n".utf8).write(to: source)

        let imported = try TorrentIPFilterStore.importBlocklist(from: source, to: dest)
        XCTAssertEqual(imported.count, 1)

        let loaded = TorrentIPFilterStore.loadRanges(from: dest)
        XCTAssertEqual(loaded, imported)
        XCTAssertTrue(TorrentIPFilterParser.isBlocked(ipAddress: "45.33.32.156", in: loaded))
    }

    func testAppSettingsIPFilterCodable() throws {
        var settings = AppSettings.default
        XCTAssertFalse(settings.ipFilterEnabled)
        XCTAssertEqual(settings.ipFilterURL, "")

        settings.ipFilterEnabled = true
        settings.ipFilterURL = "https://example.com/ipfilter.dat"
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertTrue(decoded.ipFilterEnabled)
        XCTAssertEqual(decoded.ipFilterURL, "https://example.com/ipfilter.dat")
        XCTAssertTrue(decoded.makeEngineConfiguration().ipFilterEnabled)
    }
}
