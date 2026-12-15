import XCTest
@testable import DownloadEngineKit
#if canImport(WebKit)
import WebKit
#endif

@MainActor
final class BrowserUserScriptManagerTests: XCTestCase {

    func testScriptRegistrationReplacementRemovalAndReset() {
        let manager = BrowserUserScriptManager(loadDefaultScript: true)
        XCTAssertEqual(manager.count, 1)
        XCTAssertTrue(manager.hasScript(id: BrowserUserScriptManager.defaultURLResolutionScriptID))

        manager.loadScript("window.__v = 1;", id: "custom.test", injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        XCTAssertEqual(manager.count, 2)
        XCTAssertEqual(manager.script(withID: "custom.test")?.injectionTime, .atDocumentEnd)
        XCTAssertEqual(manager.script(withID: "custom.test")?.forMainFrameOnly, true)

        // Replace existing script by ID
        manager.loadScript("window.__v = 2;", id: "custom.test", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        XCTAssertEqual(manager.count, 2)
        XCTAssertEqual(manager.script(withID: "custom.test")?.source, "window.__v = 2;")
        XCTAssertEqual(manager.script(withID: "custom.test")?.injectionTime, .atDocumentStart)

        // Remove by ID
        let removed = manager.removeScript(id: "custom.test")
        XCTAssertEqual(removed?.id, "custom.test")
        XCTAssertFalse(manager.hasScript(id: "custom.test"))

        // Reset to defaults
        manager.loadCustomScript("window.__extra = true;", id: "custom.extra")
        XCTAssertEqual(manager.count, 2)
        manager.resetToDefaults()
        XCTAssertEqual(manager.count, 1)
        XCTAssertTrue(manager.hasScript(id: BrowserUserScriptManager.defaultURLResolutionScriptID))
    }

    #if canImport(WebKit)
    func testRepeatedInjectIsIdempotentPerController() {
        let manager = BrowserUserScriptManager(loadDefaultScript: false)
        manager.loadScript("window.__a = 1;", id: "script.a", injectionTime: .atDocumentStart, forMainFrameOnly: false)
        manager.loadScript("window.__b = 2;", id: "script.b", injectionTime: .atDocumentEnd, forMainFrameOnly: true)

        let config = WKWebViewConfiguration()
        manager.inject(into: config)
        XCTAssertEqual(config.userContentController.userScripts.count, 2)
        XCTAssertEqual(manager.injectedScriptIDs(for: config.userContentController), Set(["script.a", "script.b"]))

        // Repeated inject must not duplicate already-installed scripts
        manager.inject(into: config)
        XCTAssertEqual(config.userContentController.userScripts.count, 2)

        // Newly added script is injected incrementally
        manager.loadScript("window.__c = 3;", id: "script.c", injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        manager.inject(into: config)
        XCTAssertEqual(config.userContentController.userScripts.count, 3)

        manager.clearInjectedTracking(for: config.userContentController)
        XCTAssertTrue(manager.injectedScriptIDs(for: config.userContentController).isEmpty)
    }
    #endif
}
