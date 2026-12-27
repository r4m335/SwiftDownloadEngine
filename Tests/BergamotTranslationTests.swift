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

    func testBergamotProviderRejectsUndeterminedLanguage() async {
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
    func testDownloadPipelineDecompressesAndDeduplicatesConcurrentRequests() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "BergamotTestDownload-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Minimal valid gzip payload containing "hello bergamot"
        let validGzipBase64 = "H4sIAAAAAAAEAMtIzcnJV0hKLUpPzM0vAQD2sEj4DgAAAA=="
        let validGzipData = try XCTUnwrap(Data(base64Encoded: validGzipBase64))

        MockBergamotURLProtocol.reset(responseData: validGzipData)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockBergamotURLProtocol.self]
        let session = URLSession(configuration: config)

        let manager = BergamotModelManager(
            modelsDirectory: tempDir,
            userDefaults: defaults,
            session: session
        )

        async let first = manager.downloadModel(for: "es")
        async let second = manager.downloadModel(for: "es")
        let (files1, files2) = try await (first, second)

        XCTAssertEqual(files1, files2)
        XCTAssertTrue(manager.isModelInstalled(for: "es"))
        XCTAssertEqual(manager.downloadProgress["es"], 1.0)
        XCTAssertEqual(try String(contentsOf: files1.modelURL, encoding: .utf8), "hello bergamot")
        XCTAssertEqual(MockBergamotURLProtocol.requestCount, 3, "Concurrent callers must share one 3-file download")
    }

    func testGzipDecompressionRejectsCorruptData() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Non-gzip bytes (no 1F 8B header)
        let corruptURL = tempDir.appendingPathComponent("corrupt.bin.gz")
        let outURL = tempDir.appendingPathComponent("out.bin")
        try Data([0xDE, 0xAD, 0xBE, 0xEF]).write(to: corruptURL)
        XCTAssertThrowsError(try BergamotModelManager.decompressGzipFile(from: corruptURL, to: outURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))

        // 2. Truncated valid gzip stream
        let validGzip = try XCTUnwrap(Data(base64Encoded: "H4sIAAAAAAAEAMtIzcnJV0hKLUpPzM0vAQD2sEj4DgAAAA=="))
        let truncatedURL = tempDir.appendingPathComponent("truncated.bin.gz")
        try validGzip.prefix(validGzip.count - 6).write(to: truncatedURL)
        XCTAssertThrowsError(try BergamotModelManager.decompressGzipFile(from: truncatedURL, to: outURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))

        // 3. Corrupted compressed payload with valid 1F 8B header
        var mutated = validGzip
        mutated[12] ^= 0xFF
        mutated[13] ^= 0xFF
        let mutatedURL = tempDir.appendingPathComponent("mutated.bin.gz")
        try mutated.write(to: mutatedURL)
        XCTAssertThrowsError(try BergamotModelManager.decompressGzipFile(from: mutatedURL, to: outURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))
    }
}

private final class MockBergamotURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _responseData = Data()
    private static var _requestCount = 0

    static var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _requestCount
    }

    static func reset(responseData: Data) {
        lock.lock(); defer { lock.unlock() }
        _responseData = responseData
        _requestCount = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data: Data
        Self.lock.lock()
        Self._requestCount += 1
        data = Self._responseData
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(data.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
