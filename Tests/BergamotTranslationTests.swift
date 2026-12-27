import XCTest
@testable import DownloadEngineKit

final class BergamotTranslationTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BergamotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCatalogContainsEnglishTargetPairsAndNormalizesCodes() {
        XCTAssertTrue(BergamotModelCatalog.isSupported("es"))
        XCTAssertTrue(BergamotModelCatalog.isSupported("es-ES"))
        XCTAssertTrue(BergamotModelCatalog.isSupported("fr_FR"))
        XCTAssertTrue(BergamotModelCatalog.isSupported("de"))
        XCTAssertFalse(BergamotModelCatalog.isSupported("zz"))

        let spanish = BergamotModelCatalog.descriptor(for: "es-MX")
        XCTAssertEqual(spanish?.pairCode, "esen")
        XCTAssertEqual(spanish?.targetLanguage, "en")
        XCTAssertEqual(spanish?.modelFileName, "model.esen.intgemm.alphas.bin")
        XCTAssertEqual(spanish?.vocabFileName, "vocab.esen.spm")
        XCTAssertEqual(spanish?.shortlistFileName, "lex.50.50.esen.s2t.bin")
        XCTAssertEqual(spanish?.license, "MPL-2.0")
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
    func testModelValidationStorageTrackingAndRemoval() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "BergamotTestStorage-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = BergamotModelManager(modelsDirectory: tempDir, userDefaults: defaults)
        XCTAssertFalse(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.totalStorageBytes, 0)

        let descriptor = try XCTUnwrap(BergamotModelCatalog.descriptor(for: "es"))
        let modelDir = manager.modelDirectory(for: descriptor)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        let dummyData = Data(repeating: 0x42, count: 1024)
        try dummyData.write(to: modelDir.appendingPathComponent(descriptor.modelFileName))
        try dummyData.write(to: modelDir.appendingPathComponent(descriptor.vocabFileName))
        try dummyData.write(to: modelDir.appendingPathComponent(descriptor.shortlistFileName))

        manager.refreshInstalledModels()
        XCTAssertTrue(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.storageBytes(for: "es"), 3072)
        XCTAssertEqual(manager.totalStorageBytes, 3072)

        manager.removeModel(for: "es")
        XCTAssertFalse(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.totalStorageBytes, 0)
    }

    func testBergamotProviderReportsMissingModelInsteadOfHTTPConfigError() async {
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

    func testBergamotProviderRejectsUnsupportedLanguage() async {
        let provider = BergamotTranslationProvider { _ in nil }
        do {
            _ = try await provider.translateBatch(["Hello"], from: "zz")
            XCTFail("Expected unsupportedLanguage error")
        } catch let error as BrowserTranslationError {
            XCTAssertEqual(error, .unsupportedLanguage("zz"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testBrowserTranslationManagerDefaultsToBergamotNotCloudHTTP() {
        let manager = BrowserTranslationManager()
        XCTAssertEqual(manager.currentProviderID, "bergamot-ondevice-v1")
    }
}
