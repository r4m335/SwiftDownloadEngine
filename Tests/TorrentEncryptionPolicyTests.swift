import XCTest
@testable import DownloadEngineKit

final class TorrentEncryptionPolicyTests: XCTestCase {
    func testDefaultEncryptionPolicyAndCodableRoundTrip() throws {
        let defaults = AppSettings.default
        XCTAssertEqual(defaults.torrentEncryptionPolicy, .enabled)
        XCTAssertEqual(defaults.makeEngineConfiguration().torrentEncryptionPolicy, .enabled)

        for policy in TorrentEncryptionPolicy.allCases {
            var settings = AppSettings.default
            settings.torrentEncryptionPolicy = policy
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(decoded.torrentEncryptionPolicy, policy)
            XCTAssertEqual(decoded.makeEngineConfiguration().torrentEncryptionPolicy, policy)
        }
    }

    func testLegacyJSONWithoutEncryptionPolicyFallsBackToEnabled() throws {
        let json = """
        {
            "version": 1,
            "maxConcurrentDownloads": 3
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.torrentEncryptionPolicy, .enabled)
    }
}
