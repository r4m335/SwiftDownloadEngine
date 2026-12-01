import XCTest
@testable import DownloadEngineKit

#if canImport(SwiftUI)
import SwiftUI

final class L10nAndAccessibilityTests: XCTestCase {
    func testL10nFormattingAndFallback() {
        XCTAssertNotNil(L10n.bundle.path(forResource: "Localizable", ofType: "strings"))
        XCTAssertEqual(L10n.tr("Downloads"), "Downloads")
        XCTAssertEqual(L10n.tr("Tabs (%d open)", 3), "Tabs (3 open)")
        XCTAssertEqual(L10n.tr("%@, %d downloads", "Active", 5), "Active, 5 downloads")
    }

    func testAllLocalizationsContainEnglishKeys() throws {
        let bundle = L10n.bundle
        let enPath = try XCTUnwrap(bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en"))
        let enDict = try XCTUnwrap(NSDictionary(contentsOfFile: enPath) as? [String: String])
        XCTAssertFalse(enDict.isEmpty)

        for lang in ["es", "fr", "de"] {
            let path = try XCTUnwrap(
                bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: lang),
                "Missing Localizable.strings for \(lang)"
            )
            let dict = try XCTUnwrap(
                NSDictionary(contentsOfFile: path) as? [String: String],
                "Invalid .strings plist format for \(lang)"
            )
            for key in enDict.keys {
                XCTAssertNotNil(dict[key], "Missing key '\(key)' in \(lang).lproj/Localizable.strings")
            }
        }
    }

    func testScaledSystemFontModifierConstructsCleanly() {
        let view = Text("Dynamic").scaledFont(size: 14, weight: .semibold, design: .rounded, relativeTo: .subheadline)
        XCTAssertNotNil(view)
    }
}
#endif
