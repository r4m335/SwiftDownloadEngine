import XCTest
@testable import DownloadEngineKit

final class OpenSourceLicensesTests: XCTestCase {

    func testRegistryContainsAllRequiredComponents() {
        let licenses = OpenSourceLicensesRegistry.allLicenses
        let ids = Set(licenses.map { $0.id })

        XCTAssertTrue(ids.contains("swift-download-engine"), "Missing SwiftDownloadEngine MIT license entry")
        XCTAssertTrue(ids.contains("mpvkit"), "Missing MPVKit LGPL-2.1+ license entry")
        XCTAssertTrue(ids.contains("unrar-swift"), "Missing Unrar.swift license entry")
        XCTAssertFalse(ids.contains("libtorrent-rasterbar"), "libtorrent should not be bundled in App Store build")
        XCTAssertFalse(ids.contains("boost-cxx-libraries"), "Boost should not be bundled in App Store build")
    }

    #if !APP_STORE
    func testLibTorrentMetadataAndObligations() {
        let libtorrent = OpenSourceLicensesRegistry.libtorrent

        XCTAssertEqual(libtorrent.name, "libtorrent-rasterbar")
        XCTAssertEqual(libtorrent.version, "2.0.10")
        XCTAssertEqual(libtorrent.licenseName, "BSD 3-Clause License")
        XCTAssertEqual(libtorrent.spdxIdentifier, "BSD-3-Clause")
        XCTAssertTrue(libtorrent.copyright.contains("Arvid Norberg"))
        XCTAssertTrue(libtorrent.isLinked)
        XCTAssertFalse(libtorrent.isDynamicallyLinked)
        XCTAssertFalse(libtorrent.summary.isEmpty)
        XCTAssertNotNil(libtorrent.sourceURL)
    }

    func testBoostMetadata() {
        let boost = OpenSourceLicensesRegistry.boost

        XCTAssertEqual(boost.name, "Boost C++ Libraries")
        XCTAssertEqual(boost.spdxIdentifier, "BSL-1.0")
        XCTAssertTrue(boost.isLinked)
        XCTAssertTrue(boost.complianceNotes?.contains("Header-only") ?? false)
    }
    #endif

    func testMPVKitLGPLObligations() {
        let mpvkit = OpenSourceLicensesRegistry.mpvkit

        XCTAssertEqual(mpvkit.name, "MPVKit (libmpv & FFmpeg)")
        XCTAssertEqual(mpvkit.spdxIdentifier, "LGPL-2.1-or-later")
        XCTAssertTrue(mpvkit.copyright.contains("mpv"))
        XCTAssertTrue(mpvkit.copyright.contains("MPVKit"))

        XCTAssertTrue(mpvkit.isOfficialLGPLBuild, "MPVKit must use official LGPL build")
        XCTAssertEqual(mpvkit.sourceURL, "https://github.com/mpvkit/MPVKit")
        XCTAssertTrue(mpvkit.complianceNotes?.contains("MPVKit") ?? false)
    }

    func testOpenSSLStatusNotLinked() {
        let openssl = OpenSourceLicensesRegistry.openssl

        XCTAssertEqual(openssl.spdxIdentifier, "Apache-2.0")
        XCTAssertFalse(openssl.isLinked, "OpenSSL is not linked into the iOS build")
        XCTAssertTrue(openssl.complianceNotes?.contains("CMAKE_DISABLE_FIND_PACKAGE_OpenSSL=TRUE") ?? false)
    }

    func testLinkedLicensesFilter() {
        let linked = OpenSourceLicensesRegistry.linkedLicenses
        let unlinked = OpenSourceLicensesRegistry.allLicenses.filter { !$0.isLinked }

        XCTAssertEqual(unlinked.count, 0)
        XCTAssertFalse(linked.contains(where: { $0.id == "libtorrent-rasterbar" }))
        XCTAssertTrue(linked.contains(where: { $0.id == "mpvkit" }))
        XCTAssertTrue(linked.contains(where: { $0.id == "unrar-swift" }))
        XCTAssertTrue(linked.contains(where: { $0.id == "swift-download-engine" }))
    }

    func testOpenSourceLicenseCodableRoundTrip() throws {
        let original = OpenSourceLicensesRegistry.mpvkit
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(OpenSourceLicense.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.name, original.name)
        XCTAssertEqual(decoded.version, original.version)
        XCTAssertEqual(decoded.spdxIdentifier, original.spdxIdentifier)
        XCTAssertEqual(decoded.copyright, original.copyright)
        XCTAssertEqual(decoded.isDynamicallyLinked, original.isDynamicallyLinked)
        XCTAssertEqual(decoded.isOfficialLGPLBuild, original.isOfficialLGPLBuild)
    }
}
