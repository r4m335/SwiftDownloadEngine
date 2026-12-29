import XCTest
@testable import DownloadEngineKit

final class BergamotTranslationTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BergamotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeRecord(
        id: String,
        source: String,
        target: String = "en",
        fileType: String,
        architecture: String,
        version: String,
        name: String,
        size: Int64 = 1024
    ) -> MozillaRemoteSettingsModelRecord {
        MozillaRemoteSettingsModelRecord(
            id: id,
            name: name,
            version: version,
            fileType: fileType,
            architecture: architecture,
            sourceLanguage: source,
            targetLanguage: target,
            attachment: MozillaRemoteSettingsAttachment(
                hash: String(repeating: "a", count: 64),
                size: size,
                filename: "\(name).zst",
                location: "main-workspace/translations-models-v2/\(id).zst",
                mimetype: "application/zstd"
            ),
            decompressedHash: String(repeating: "b", count: 64),
            decompressedSize: size * 2
        )
    }

    override func tearDown() {
        BergamotModelCatalog.replaceModels([])
        super.tearDown()
    }

    func testLanguageCodeNormalizationPreservesChineseScripts() {
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("es-MX"), "es")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("fr_FR"), "fr")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("zh-CN"), "zh-hans")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("zh-Hans-CN"), "zh-hans")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("zh-TW"), "zh-hant")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("zh-Hant-HK"), "zh-hant")
        XCTAssertEqual(BergamotModelCatalog.normalizeLanguageCode("ja-JP"), "ja")
    }

    func testRemoteSettingsClientGroupsSharedAndSplitVocabAndSelectsPreferredArchitecture() {
        let records: [MozillaRemoteSettingsModelRecord] = [
            // Spanish: both tiny v1.0 and base-memory v3.0 (should pick base-memory v3.0)
            makeRecord(id: "es-m-t", source: "es", fileType: "model", architecture: "tiny", version: "1.0", name: "model.esen.bin", size: 15_000_000),
            makeRecord(id: "es-v-t", source: "es", fileType: "vocab", architecture: "tiny", version: "1.0", name: "vocab.esen.spm", size: 300_000),
            makeRecord(id: "es-l-t", source: "es", fileType: "lex", architecture: "tiny", version: "1.0", name: "lex.esen.bin", size: 1_000_000),

            makeRecord(id: "es-m-bm", source: "es", fileType: "model", architecture: "base-memory", version: "3.0", name: "model.esen.intgemm.alphas.bin", size: 22_000_000),
            makeRecord(id: "es-v-bm", source: "es", fileType: "vocab", architecture: "base-memory", version: "3.0", name: "vocab.esen.spm", size: 350_000),
            makeRecord(id: "es-l-bm", source: "es", fileType: "lex", architecture: "base-memory", version: "3.0", name: "lex.50.50.esen.s2t.bin", size: 1_800_000),

            // Split vocab pair (srcvocab + trgvocab)
            makeRecord(id: "ja-m", source: "ja", fileType: "model", architecture: "base-memory", version: "3.1", name: "model.jaen.bin", size: 30_000_000),
            makeRecord(id: "ja-sv", source: "ja", fileType: "srcvocab", architecture: "base-memory", version: "3.1", name: "srcvocab.jaen.spm", size: 400_000),
            makeRecord(id: "ja-tv", source: "ja", fileType: "trgvocab", architecture: "base-memory", version: "3.1", name: "trgvocab.jaen.spm", size: 400_000),
            makeRecord(id: "ja-l", source: "ja", fileType: "lex", architecture: "base-memory", version: "3.1", name: "lex.jaen.bin", size: 3_000_000),

            // Incomplete pair (missing lex) should be ignored
            makeRecord(id: "zz-m", source: "zz", fileType: "model", architecture: "tiny", version: "1.0", name: "model.zzen.bin"),
            makeRecord(id: "zz-v", source: "zz", fileType: "vocab", architecture: "tiny", version: "1.0", name: "vocab.zzen.spm")
        ]

        let descriptors = MozillaRemoteSettingsClient.buildDescriptors(from: records)
        XCTAssertEqual(descriptors.count, 2)

        let es = descriptors.first { $0.sourceLanguage == "es" }
        XCTAssertEqual(es?.architecture, "base-memory")
        XCTAssertEqual(es?.version, "3.0")
        XCTAssertEqual(es?.artifacts.count, 3)

        let ja = descriptors.first { $0.sourceLanguage == "ja" }
        XCTAssertEqual(ja?.architecture, "base-memory")
        XCTAssertEqual(ja?.version, "3.1")
        XCTAssertEqual(ja?.artifacts.count, 4, "Split srcvocab + trgvocab bundle should contain 4 artifacts")
    }

    @MainActor
    func testFirstUseNoticePersistenceAndReset() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "BergamotTestDefaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = BergamotModelManager(modelsDirectory: tempDir, userDefaults: defaults)
        XCTAssertFalse(manager.hasAcceptedFirstUseNotice)

        manager.acceptFirstUseNotice()
        XCTAssertTrue(manager.hasAcceptedFirstUseNotice)

        let reloaded = BergamotModelManager(modelsDirectory: tempDir, userDefaults: defaults)
        XCTAssertTrue(reloaded.hasAcceptedFirstUseNotice)

        reloaded.resetFirstUseNotice()
        XCTAssertFalse(reloaded.hasAcceptedFirstUseNotice)
    }

    @MainActor
    func testInstalledBundleManifestValidationStorageTrackingAndRemoval() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "BergamotTestStorage-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = BergamotModelManager(modelsDirectory: tempDir, userDefaults: defaults)
        XCTAssertFalse(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.totalStorageBytes, 0)

        let modelDir = manager.modelDirectory(for: "esen")
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        let dummyData = Data(repeating: 0x42, count: 1024)
        try dummyData.write(to: modelDir.appendingPathComponent("model.esen.intgemm.alphas.bin"))
        try dummyData.write(to: modelDir.appendingPathComponent("vocab.esen.spm"))
        try dummyData.write(to: modelDir.appendingPathComponent("lex.50.50.esen.s2t.bin"))

        let manifest = BergamotInstalledBundleManifest(
            sourceLanguage: "es",
            targetLanguage: "en",
            pairCode: "esen",
            architecture: "base-memory",
            version: "3.0",
            modelFileName: "model.esen.intgemm.alphas.bin",
            vocabFileNames: ["vocab.esen.spm"],
            shortlistFileName: "lex.50.50.esen.s2t.bin"
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: modelDir.appendingPathComponent(BergamotModelCatalog.bundleManifestFileName))

        manager.refreshInstalledModels()
        XCTAssertTrue(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.modelFiles(for: "es")?.vocabURLs.count, 1)
        XCTAssertGreaterThan(manager.totalStorageBytes, 3072)

        manager.removeModel(for: "es")
        XCTAssertFalse(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.totalStorageBytes, 0)
    }

    func testZstdDecompressorRejectsInvalidMagicAndSHA256Mismatch() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let corruptURL = tempDir.appendingPathComponent("corrupt.zst")
        let outURL = tempDir.appendingPathComponent("out.bin")
        try Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: corruptURL)

        XCTAssertFalse(BergamotZstdDecompressor.hasZstdMagic(at: corruptURL))
        XCTAssertThrowsError(try BergamotZstdDecompressor.decompressFile(from: corruptURL, to: outURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))

        XCTAssertThrowsError(try BergamotZstdDecompressor.verifySHA256(of: corruptURL, expectedHex: String(repeating: "0", count: 64)))
    }

    func testBergamotProviderReportsMissingModelWhenCatalogSupportsLanguage() async {
        let esDescriptor = BergamotModelDescriptor(sourceLanguage: "es", displayName: "Spanish")
        BergamotModelCatalog.replaceModels([esDescriptor])

        let provider = BergamotTranslationProvider { _ in nil }
        XCTAssertEqual(provider.providerID, "bergamot-ondevice-v1")

        do {
            _ = try await provider.translateBatch(["Hola mundo"], from: "es")
            XCTFail("Expected modelNotInstalled error")
        } catch let error as BrowserTranslationError {
            XCTAssertEqual(error, .modelNotInstalled("es"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBergamotProviderRejectsUnsupportedAndUndeterminedLanguages() async {
        let provider = BergamotTranslationProvider { _ in nil }

        for code in [nil, "", "und"] {
            do {
                _ = try await provider.translateBatch(["Hola"], from: code)
                XCTFail("Expected languageUndetermined error for \(String(describing: code))")
            } catch let error as BrowserTranslationError {
                XCTAssertEqual(error, .languageUndetermined)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }

        do {
            _ = try await provider.translateBatch(["Hello"], from: "zz")
            XCTFail("Expected unsupportedLanguage error")
        } catch let error as BrowserTranslationError {
            XCTAssertEqual(error, .unsupportedLanguage("zz"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testEngineFailedErrorDoesNotReportNetworkFailure() {
        let description = BrowserTranslationError.engineFailed("Failed to mmap model").localizedDescription
        XCTAssertTrue(description.contains("On-device translation failed"))
        XCTAssertFalse(description.lowercased().contains("network"))
    }

    @MainActor
    func testResolveSourceLanguageBeforeManualTranslation() {
        let manager = BrowserTranslationManager()
        XCTAssertNil(manager.detectedLanguage)

        let sample = BrowserLanguageSample(
            htmlLang: "es",
            httpContentLanguage: nil,
            visibleText: "Hola, bienvenido a nuestro sitio web con mucha información útil para todos."
        )
        let resolved = manager.resolveSourceLanguage(from: sample)
        XCTAssertEqual(resolved, "es")
        XCTAssertEqual(manager.detectedLanguage?.languageCode, "es")
    }

    @MainActor
    func testBrowserTranslationManagerDefaultsToBergamotNotCloudHTTP() {
        let manager = BrowserTranslationManager()
        XCTAssertEqual(manager.currentProviderID, "bergamot-ondevice-v1")
    }

    @MainActor
    func testCrossTabTranslationStateIsStrictlyIsolated() {
        let manager = BrowserTranslationManager()
        let japaneseTab = UUID()
        let englishTab = UUID()
        let blankTab = UUID()

        let jaURL = URL(string: "https://example.jp/news")!
        let jaSample = BrowserLanguageSample(
            htmlLang: "ja",
            visibleText: "これは日本語のニュース記事です。多くの読者が毎日読んでいます。"
        )
        let enURL = URL(string: "https://example.com/article")!
        let enSample = BrowserLanguageSample(
            htmlLang: "en",
            visibleText: "This is an ordinary English news article with plenty of readable text."
        )

        // 1. Japanese tab detects Japanese and shows prompt
        manager.activateTab(japaneseTab)
        manager.evaluatePageLanguage(sample: jaSample, url: jaURL, isIncognito: false, tabID: japaneseTab)
        XCTAssertEqual(manager.detectedLanguage?.languageCode, "ja")
        XCTAssertEqual(manager.promptState?.languageCode, "ja")
        XCTAssertEqual(manager.promptState?.tabID, japaneseTab)

        // 2. Switching to English tab clears Japanese prompt & language
        manager.activateTab(englishTab)
        XCTAssertNil(manager.promptState)
        XCTAssertNil(manager.detectedLanguage)
        manager.evaluatePageLanguage(sample: enSample, url: enURL, isIncognito: false, tabID: englishTab)
        XCTAssertEqual(manager.detectedLanguage?.languageCode, "en")
        XCTAssertNil(manager.promptState)

        // 3. Switching to blank / home tab hides prompt and never creates one
        manager.activateTab(blankTab)
        XCTAssertNil(manager.promptState)
        XCTAssertNil(manager.detectedLanguage)
        manager.evaluatePageLanguage(sample: jaSample, url: nil, isIncognito: false, tabID: blankTab)
        XCTAssertNil(manager.promptState)

        // 4. Returning to Japanese tab restores only its prompt
        manager.activateTab(japaneseTab)
        XCTAssertEqual(manager.promptState?.languageCode, "ja")
        XCTAssertEqual(manager.detectedLanguage?.languageCode, "ja")

        // 5. Closing Japanese tab discards its state completely
        manager.removeTab(japaneseTab)
        XCTAssertNil(manager.promptState)
        XCTAssertNil(manager.detectedLanguage)

        // 6. Same URL in two separate tabs (normal vs incognito) has independent prompt history
        let tabA = UUID()
        let tabB = UUID()
        manager.activateTab(tabA)
        manager.evaluatePageLanguage(sample: jaSample, url: jaURL, isIncognito: false, tabID: tabA)
        XCTAssertNotNil(manager.promptState)

        manager.activateTab(tabB)
        manager.evaluatePageLanguage(sample: jaSample, url: jaURL, isIncognito: true, tabID: tabB)
        XCTAssertNotNil(manager.promptState)
        XCTAssertEqual(manager.promptState?.tabID, tabB)

        // 7. Stale navigation generation is discarded after rapid navigation
        let staleGen = manager.navigationGeneration(for: tabB)
        manager.resetForNavigation(tabID: tabB)
        XCTAssertNil(manager.promptState)
        manager.evaluatePageLanguage(sample: jaSample, url: jaURL, isIncognito: true, tabID: tabB, navigationGeneration: staleGen)
        XCTAssertNil(manager.promptState, "Stale navigation generation must not restore a prompt")
    }
}
