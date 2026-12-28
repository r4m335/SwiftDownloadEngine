import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(TranslateKit)
import TranslateKit
#endif

/// On-device neural machine translation provider backed by Bergamot via `TranslateKit`.
///
/// Translation executes strictly locally using mmap'd models stored by `BergamotModelManager`
/// and never sends webpage text over the network.
public final class BergamotTranslationProvider: BrowserTranslationProvider, @unchecked Sendable {
    public let providerID: String = "bergamot-ondevice-v1"

    private let modelResolver: @Sendable (String) -> BergamotModelFiles?
    private let workerQueue = DispatchQueue(label: "com.swiftdownloadengine.bergamot.engine", qos: .userInitiated)
    private var memoryWarningObserver: NSObjectProtocol?

    #if canImport(TranslateKit)
    private var engine: TranslateKit?
    private var loadedModel: TranslationModel?
    private var loadedSourceLanguage: String?
    #endif

    public init(modelResolver: @escaping @Sendable (String) -> BergamotModelFiles?) {
        self.modelResolver = modelResolver
        #if canImport(UIKit)
        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unloadModel()
        }
        #endif
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #if canImport(TranslateKit)
        loadedModel?.close()
        loadedModel = nil
        engine = nil
        #endif
    }

    /// Releases the currently loaded mmap'd model from memory. Safe to call from any thread.
    public func unloadModel() {
        workerQueue.async { [weak self] in
            #if canImport(TranslateKit)
            self?.loadedModel?.close()
            self?.loadedModel = nil
            self?.loadedSourceLanguage = nil
            #endif
        }
    }

    public func translateBatch(_ texts: [String], from sourceLanguage: String?) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        guard let normalizedCode = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage),
              normalizedCode != "und" else {
            throw BrowserTranslationError.languageUndetermined
        }
        guard let files = modelResolver(normalizedCode) else {
            if BergamotModelCatalog.isSupported(normalizedCode) {
                throw BrowserTranslationError.modelNotInstalled(normalizedCode)
            }
            throw BrowserTranslationError.unsupportedLanguage(normalizedCode)
        }

        try Task.checkCancellation()

        #if canImport(TranslateKit)
        return try await withCheckedThrowingContinuation { continuation in
            workerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: BrowserTranslationError.cancelled)
                    return
                }
                do {
                    let model = try self.loadOrReuseModel(files: files)
                    var results: [String] = []
                    results.reserveCapacity(texts.count)
                    for text in texts {
                        if Task.isCancelled {
                            throw BrowserTranslationError.cancelled
                        }
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            results.append(text)
                            continue
                        }
                        let translated = try model.translate(text, isHtml: false)
                        results.append(translated.text)
                    }
                    continuation.resume(returning: results)
                } catch is CancellationError {
                    continuation.resume(throwing: BrowserTranslationError.cancelled)
                } catch let error as BrowserTranslationError {
                    continuation.resume(throwing: error)
                } catch {
                    continuation.resume(throwing: BrowserTranslationError.engineFailed(error.localizedDescription))
                }
            }
        }
        #else
        throw BrowserTranslationError.engineUnavailable
        #endif
    }

    #if canImport(TranslateKit)
    private func loadOrReuseModel(files: BergamotModelFiles) throws -> TranslationModel {
        if let existing = loadedModel, loadedSourceLanguage == files.sourceLanguage {
            return existing
        }

        loadedModel?.close()
        loadedModel = nil
        loadedSourceLanguage = nil

        let kit: TranslateKit
        if let existingKit = engine {
            kit = existingKit
        } else {
            PipelineLogger.shared.log(stage: .browser, message: "[Translation] Initializing TranslateKit engine")
            let newKit = try TranslateKit()
            engine = newKit
            kit = newKit
        }

        let spec = ModelSpec(
            sourceLang: files.sourceLanguage,
            targetLang: files.targetLanguage,
            modelPath: files.modelURL.path,
            vocabPaths: files.vocabURLs.map(\.path),
            shortlistPath: files.shortlistURL.path,
            configYaml: nil,
            numWorkers: 1
        )
        PipelineLogger.shared.log(stage: .browser, message: "[Translation] Loading model \(files.sourceLanguage)->\(files.targetLanguage) model=\(files.modelURL.lastPathComponent) vocabs=\(files.vocabURLs.map(\.lastPathComponent).joined(separator: ",")) lex=\(files.shortlistURL.lastPathComponent)")
        let model = try kit.loadModel(spec)
        PipelineLogger.shared.log(stage: .browser, message: "[Translation] Model loaded successfully: \(files.sourceLanguage)->\(files.targetLanguage)")
        loadedModel = model
        loadedSourceLanguage = files.sourceLanguage
        return model
    }
    #endif
}
