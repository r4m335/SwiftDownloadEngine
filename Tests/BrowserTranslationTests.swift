import Foundation
import XCTest
@testable import DownloadEngineKit

final class BrowserTranslationTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserTranslationTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    // MARK: - Language Detection

    func testLanguageDetectionAcrossMultipleScriptsAndEnglishSuppression() {
        let englishSample = BrowserLanguageSample(
            htmlLang: "en-US",
            visibleText: "This is a standard English article that contains enough readable words for accurate language detection."
        )
        let enDet = BrowserLanguageDetector.detect(from: englishSample)
        XCTAssertNotNil(enDet)
        XCTAssertEqual(enDet?.languageCode, "en")
        XCTAssertEqual(enDet?.shouldPromptTranslation, false)

        let frenchSample = BrowserLanguageSample(
            htmlLang: "fr-CA",
            visibleText: "Bonjour, ceci est un article en français avec des informations importantes pour les utilisateurs du navigateur."
        )
        let frDet = BrowserLanguageDetector.detect(from: frenchSample)
        XCTAssertEqual(frDet?.languageCode, "fr")
        XCTAssertEqual(frDet?.shouldPromptTranslation, true)

        let malayalamSample = BrowserLanguageSample(
            htmlLang: "en", // Deliberately wrong <html lang="en">
            visibleText: "ഇത് മലയാളത്തിൽ എഴുതിയ ഒരു വെബ് പേജാണ്. ഉപയോക്താക്കൾക്ക് ഇത് ഇംഗ്ലീഷിലേക്ക് വിവർത്തനം ചെയ്യാൻ കഴിയും."
        )
        let mlDet = BrowserLanguageDetector.detect(from: malayalamSample)
        XCTAssertEqual(mlDet?.languageCode, "ml")
        XCTAssertEqual(mlDet?.shouldPromptTranslation, true)

        let hindiSample = BrowserLanguageSample(
            visibleText: "यह हिंदी में लिखा गया एक वेब पेज है जिसमें उपयोगकर्ताओं के लिए महत्वपूर्ण जानकारी शामिल है।"
        )
        XCTAssertEqual(BrowserLanguageDetector.detect(from: hindiSample)?.languageCode, "hi")

        let arabicSample = BrowserLanguageSample(
            visibleText: "هذه صفحة ويب مكتوبة باللغة العربية وتحتوي على معلومات مهمة للقراء والمستخدمين في المتصفح."
        )
        XCTAssertEqual(BrowserLanguageDetector.detect(from: arabicSample)?.languageCode, "ar")

        let japaneseSample = BrowserLanguageSample(
            visibleText: "これは日本語で書かれたウェブページです。ブラウザで英語に翻訳することができます。"
        )
        XCTAssertEqual(BrowserLanguageDetector.detect(from: japaneseSample)?.languageCode, "ja")

        let koreanSample = BrowserLanguageSample(
            visibleText: "이것은 한국어로 작성된 웹 페이지입니다. 사용자는 브라우저에서 영어로 번역할 수 있습니다."
        )
        XCTAssertEqual(BrowserLanguageDetector.detect(from: koreanSample)?.languageCode, "ko")

        let chineseSample = BrowserLanguageSample(
            visibleText: "这是一个用中文编写的网页，包含供用户阅读和翻译成英文的重要内容和文章信息。"
        )
        XCTAssertEqual(BrowserLanguageDetector.detect(from: chineseSample)?.languageCode, "zh")

        // Insufficient text must NOT trigger a prompt
        let shortSample = BrowserLanguageSample(htmlLang: "fr", visibleText: "Bonjour")
        XCTAssertNil(BrowserLanguageDetector.detect(from: shortSample))
    }

    // MARK: - Prompting, Exclusions & Incognito Isolation

    @MainActor
    func testTranslationPromptDeduplicationExclusionsAndIncognito() {
        let store = BrowserTranslationPreferencesStore(directoryURL: tempDirectory)
        let manager = BrowserTranslationManager(
            preferencesStore: store,
            cache: BrowserTranslationCache(),
            provider: MockTranslationProvider()
        )

        let frenchURL = URL(string: "https://lemonde.example.fr/article")!
        let frenchSample = BrowserLanguageSample(
            htmlLang: "fr",
            visibleText: "Bonjour, ceci est un article en français avec des informations importantes pour les utilisateurs du navigateur."
        )

        // First evaluation triggers prompt
        manager.evaluatePageLanguage(sample: frenchSample, url: frenchURL, isIncognito: false)
        XCTAssertEqual(manager.promptState?.languageCode, "fr")

        // Dismiss and re-evaluate same URL -> should NOT prompt repeatedly
        manager.dismissPrompt()
        XCTAssertNil(manager.promptState)
        manager.evaluatePageLanguage(sample: frenchSample, url: frenchURL, isIncognito: false)
        XCTAssertNil(manager.promptState)

        // Never translate language in incognito must NOT persist to disk
        manager.neverTranslateLanguage("de", isIncognito: true)
        XCTAssertTrue(manager.preferences.isLanguageExcluded("de"))
        let reloadedFromDisk = store.load()
        XCTAssertFalse(reloadedFromDisk.isLanguageExcluded("de"))

        // Never translate host in normal mode DOES persist to disk
        manager.neverTranslateHost("lemonde.example.fr", isIncognito: false)
        XCTAssertTrue(store.load().isHostExcluded("lemonde.example.fr"))
    }

    // MARK: - Batching, Deduplication & Cache

    @MainActor
    func testBatchTranslationDeduplicationAndCaching() async throws {
        let provider = MockTranslationProvider()
        let cache = BrowserTranslationCache(maxEntries: 100)
        let manager = BrowserTranslationManager(
            preferencesStore: BrowserTranslationPreferencesStore(directoryURL: tempDirectory),
            cache: cache,
            provider: provider
        )

        let items = [
            BrowserTranslationTextItem(id: "t-1", text: "Bonjour"),
            BrowserTranslationTextItem(id: "t-2", text: "Monde"),
            BrowserTranslationTextItem(id: "t-3", text: "Bonjour") // duplicate text
        ]

        let firstResult = try await manager.translateItems(items, sourceLanguage: "fr", isIncognito: false)
        XCTAssertEqual(firstResult["t-1"], "[en] Bonjour")
        XCTAssertEqual(firstResult["t-2"], "[en] Monde")
        XCTAssertEqual(firstResult["t-3"], "[en] Bonjour")
        let callsAfterFirst = await provider.callCount
        XCTAssertEqual(callsAfterFirst, 1)
        let sentCountAfterFirst = await provider.totalTextsTranslated
        XCTAssertEqual(sentCountAfterFirst, 2, "Duplicate text should be deduplicated before calling provider")
        XCTAssertEqual(cache.count, 2)

        // Second pass with same strings should hit cache with 0 provider calls
        let secondResult = try await manager.translateItems(items, sourceLanguage: "fr", isIncognito: false)
        XCTAssertEqual(secondResult["t-1"], "[en] Bonjour")
        let callsAfterSecond = await provider.callCount
        XCTAssertEqual(callsAfterSecond, 1)
    }

    // MARK: - DOM Bridge Scripts

    func testDOMBridgeScriptsPreserveExclusionsAndRestore() {
        let extract = BrowserTranslationDOMBridge.extractTranslatableNodesScript
        XCTAssertTrue(extract.contains("'SCRIPT': 1"))
        XCTAssertTrue(extract.contains("'CODE': 1"))
        XCTAssertTrue(extract.contains("'INPUT': 1"))
        XCTAssertTrue(extract.contains("notranslate"))

        let apply = BrowserTranslationDOMBridge.applyTranslationsScript(["t-1": "Hello"])
        XCTAssertTrue(apply.contains("Hello"))
        XCTAssertTrue(apply.contains("state.isApplying = true"))

        let restore = BrowserTranslationDOMBridge.restoreOriginalScript
        XCTAssertTrue(restore.contains("state.originals[id]"))
        XCTAssertTrue(restore.contains("state.observer.disconnect()"))
    }
}

private actor MockTranslationProvider: BrowserTranslationProvider {
    nonisolated let providerID = "mock-en"
    var callCount = 0
    var totalTextsTranslated = 0

    func translateBatch(_ texts: [String], from sourceLanguage: String?) async throws -> [String] {
        callCount += 1
        totalTextsTranslated += texts.count
        return texts.map { "[en] \($0)" }
    }
}
