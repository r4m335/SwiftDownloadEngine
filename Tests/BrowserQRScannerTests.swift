import XCTest
@testable import DownloadEngineKit

final class BrowserQRScannerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserQRScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - BrowserQRContentParser

    func testParseWebsiteURLs() {
        let httpsResult = BrowserQRContentParser.parse("https://example.com/path?a=1")
        XCTAssertEqual(httpsResult.kind, .websiteURL)
        XCTAssertEqual(httpsResult.url?.absoluteString, "https://example.com/path?a=1")
        XCTAssertEqual(httpsResult.displayDomain, "example.com")

        let httpResult = BrowserQRContentParser.parse("http://sub.example.org:8080/test")
        XCTAssertEqual(httpResult.kind, .websiteURL)
        XCTAssertEqual(httpResult.url?.host, "sub.example.org")
        XCTAssertEqual(httpResult.displayDomain, "sub.example.org")
    }

    func testParseActionableSchemes() {
        let mail = BrowserQRContentParser.parse("mailto:hello@example.com?subject=Hi")
        XCTAssertEqual(mail.kind, .email)
        XCTAssertEqual(mail.url?.scheme?.lowercased(), "mailto")

        let tel = BrowserQRContentParser.parse("tel:+15551234567")
        XCTAssertEqual(tel.kind, .phone)
        XCTAssertEqual(tel.url?.scheme?.lowercased(), "tel")

        let sms = BrowserQRContentParser.parse("sms:+15551234567?body=Hello")
        XCTAssertEqual(sms.kind, .sms)
        XCTAssertEqual(sms.url?.scheme?.lowercased(), "sms")

        let geo = BrowserQRContentParser.parse("geo:37.7749,-122.4194")
        XCTAssertEqual(geo.kind, .location)
        XCTAssertEqual(geo.url?.scheme?.lowercased(), "geo")
    }

    func testParseWiFiWithEscapedCharacters() {
        let payload = #"WIFI:T:WPA;S:Home\;Network\:5G;P:pass\;word\\123;H:true;;"#
        let result = BrowserQRContentParser.parse(payload)
        XCTAssertEqual(result.kind, .wifi)
        XCTAssertEqual(result.wifi?.ssid, "Home;Network:5G")
        XCTAssertEqual(result.wifi?.security, "WPA")
        XCTAssertEqual(result.wifi?.password, #"pass;word\123"#)
        XCTAssertEqual(result.wifi?.isHidden, true)
        XCTAssertFalse(result.redactedHistoryPreview.contains("pass"))
    }

    func testParseVCard() {
        let vcard = """
        BEGIN:VCARD
        VERSION:3.0
        FN:Ada Lovelace
        ORG:Analytical Engine
        TEL:+15550102030
        EMAIL:ada@example.com
        END:VCARD
        """
        let result = BrowserQRContentParser.parse(vcard)
        XCTAssertEqual(result.kind, .contact)
        XCTAssertEqual(result.contact?.fullName, "Ada Lovelace")
        XCTAssertEqual(result.contact?.organization, "Analytical Engine")
        XCTAssertEqual(result.contact?.phone, "+15550102030")
        XCTAssertEqual(result.contact?.email, "ada@example.com")
    }

    func testParsePaymentURIAsPreviewOnly() {
        let upi = "upi://pay?pa=merchant@bank&pn=Coffee%20Shop&am=42.50&cu=INR"
        let result = BrowserQRContentParser.parse(upi)
        XCTAssertEqual(result.kind, .paymentPreview)
        XCTAssertNil(result.url)
        XCTAssertEqual(result.payment?.scheme, "UPI")
        XCTAssertEqual(result.payment?.payeeAddress, "merchant@bank")
        XCTAssertEqual(result.payment?.payeeName, "Coffee Shop")
        XCTAssertEqual(result.payment?.amount, "42.50")
        XCTAssertEqual(result.payment?.currency, "INR")
    }

    func testRejectsDangerousSchemes() {
        let dangerousPayloads = [
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,<script>alert(1)</script>",
            "vbscript:msgbox(1)",
            "blob:https://example.com/1234-5678"
        ]
        for payload in dangerousPayloads {
            let result = BrowserQRContentParser.parse(payload)
            XCTAssertEqual(result.kind, .unsafeRejected, "Expected rejection for \(payload)")
            XCTAssertNil(result.url)
            XCTAssertNotNil(result.rejectionReason)
        }
    }

    // MARK: - BrowserQRHistoryStore

    func testHistoryStoreRedactionAndPersistence() {
        let store = BrowserQRHistoryStore(directoryURL: tempDir)

        let wifiResult = BrowserQRContentParser.parse("WIFI:T:WPA;S:OfficeNet;P:SuperSecret123;;")
        let wifiEntry = BrowserQRHistoryStore.makeHistoryEntry(from: wifiResult)
        XCTAssertNotNil(wifiEntry)
        XCTAssertEqual(wifiEntry?.contentPreview, "Wi-Fi: OfficeNet")
        XCTAssertNil(wifiEntry?.actionablePayload)
        XCTAssertFalse(wifiEntry?.contentPreview.contains("SuperSecret123") ?? true)

        let paymentResult = BrowserQRContentParser.parse("upi://pay?pa=secret@upi&pn=Shop&am=10")
        let paymentEntry = BrowserQRHistoryStore.makeHistoryEntry(from: paymentResult)
        XCTAssertNotNil(paymentEntry)
        XCTAssertNil(paymentEntry?.actionablePayload)

        let unsafeResult = BrowserQRContentParser.parse("javascript:alert(1)")
        XCTAssertNil(BrowserQRHistoryStore.makeHistoryEntry(from: unsafeResult))

        let urlResult = BrowserQRContentParser.parse("https://apple.com")
        let urlEntry = BrowserQRHistoryStore.makeHistoryEntry(from: urlResult)!
        store.save(entries: [wifiEntry!, paymentEntry!, urlEntry], isHistoryEnabled: false)

        let loaded = store.load()
        XCTAssertEqual(loaded.isHistoryEnabled, false)
        XCTAssertEqual(loaded.entries.count, 3)
        XCTAssertEqual(loaded.entries.last?.actionablePayload, "https://apple.com")
    }

    // MARK: - BrowserQRScannerManager

    @MainActor
    func testScannerManagerMultiQRHistoryAndIncognito() {
        let store = BrowserQRHistoryStore(directoryURL: tempDir)
        let manager = BrowserQRScannerManager(historyStore: store)

        // Multi-QR pauses into selection list without recording history yet
        manager.handleDetectedPayloads(["https://one.example.com", "https://two.example.com"], isIncognito: false)
        XCTAssertEqual(manager.detectedMultiResults.count, 2)
        XCTAssertNil(manager.activeResult)
        XCTAssertEqual(manager.historyEntries.count, 0)

        // Selecting one records it
        let chosen = manager.detectedMultiResults[1]
        manager.selectResult(chosen, isIncognito: false)
        XCTAssertTrue(manager.detectedMultiResults.isEmpty)
        XCTAssertEqual(manager.activeResult?.url?.absoluteString, "https://two.example.com")
        XCTAssertEqual(manager.historyEntries.count, 1)

        // Incognito scan must NOT record history
        manager.handleDetectedPayloads(["https://private.example.com"], isIncognito: true)
        XCTAssertEqual(manager.activeResult?.url?.absoluteString, "https://private.example.com")
        XCTAssertEqual(manager.historyEntries.count, 1)

        // History disabled must NOT record history
        manager.setHistoryEnabled(false)
        manager.handleDetectedPayloads(["https://three.example.com"], isIncognito: false)
        XCTAssertEqual(manager.historyEntries.count, 1)

        // Search, delete, clear
        manager.setHistoryEnabled(true)
        manager.handleDetectedPayloads(["https://swift.org"], isIncognito: false)
        XCTAssertEqual(manager.historyEntries.count, 2)
        XCTAssertEqual(manager.filteredHistory(searchText: "swift").count, 1)

        if let firstID = manager.historyEntries.first?.id {
            manager.deleteHistoryEntry(id: firstID)
        }
        XCTAssertEqual(manager.historyEntries.count, 1)

        manager.clearHistory()
        XCTAssertTrue(manager.historyEntries.isEmpty)
    }
}
