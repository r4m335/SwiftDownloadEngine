import Foundation
import Combine
#if canImport(WebKit)
import WebKit
#endif

public struct BrowserTranslationPromptState: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let url: URL
    public let languageCode: String
    public let languageName: String
}

@MainActor
public final class BrowserTranslationManager: ObservableObject {
    @Published public private(set) var detectedLanguage: BrowserDetectedLanguage?
    @Published public private(set) var promptState: BrowserTranslationPromptState?
    @Published public private(set) var isTranslated: Bool = false
    @Published public private(set) var isTranslating: Bool = false
    @Published public private(set) var translationProgress: Double = 0
    @Published public private(set) var translationError: String?
    @Published public var preferences: BrowserTranslationPreferences

    private let preferencesStore: BrowserTranslationPreferencesStore
    private let cache: BrowserTranslationCache
    private var provider: any BrowserTranslationProvider
    private var promptedURLs: Set<String> = []
    private var activeTranslationTask: Task<Void, Never>?

    public static let maxBatchSize = 40

    public init(
        preferencesStore: BrowserTranslationPreferencesStore = BrowserTranslationPreferencesStore(),
        cache: BrowserTranslationCache = BrowserTranslationCache(),
        provider: any BrowserTranslationProvider = BrowserTranslationService()
    ) {
        self.preferencesStore = preferencesStore
        self.cache = cache
        self.provider = provider
        self.preferences = preferencesStore.load()
    }

    public func setProvider(_ provider: any BrowserTranslationProvider) {
        self.provider = provider
    }

    public func resetForNavigation() {
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        detectedLanguage = nil
        promptState = nil
        isTranslated = false
        isTranslating = false
        translationProgress = 0
        translationError = nil
    }

    /// Evaluates a language sample for `url`, updating `detectedLanguage` and presenting
    /// `promptState` when the page is confidently non-English and not excluded.
    public func evaluatePageLanguage(
        sample: BrowserLanguageSample,
        url: URL?,
        isIncognito: Bool
    ) {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            return
        }
        guard !isTranslated, !isTranslating else { return }

        guard let detected = BrowserLanguageDetector.detect(from: sample) else {
            detectedLanguage = nil
            promptState = nil
            return
        }
        detectedLanguage = detected

        guard detected.shouldPromptTranslation,
              !detected.isEnglish,
              !detected.isUncertain else {
            promptState = nil
            return
        }

        guard preferences.automaticallyPromptToTranslate,
              !preferences.isLanguageExcluded(detected.languageCode),
              !preferences.isHostExcluded(url.host) else {
            promptState = nil
            return
        }

        // Do not prompt repeatedly for the same URL
        let key = "\(url.absoluteString)|\(isIncognito)"
        guard promptedURLs.insert(key).inserted else { return }

        promptState = BrowserTranslationPromptState(
            url: url,
            languageCode: detected.languageCode,
            languageName: detected.displayName
        )
    }

    public func dismissPrompt() {
        promptState = nil
    }

    public func neverTranslateLanguage(_ languageCode: String, isIncognito: Bool) {
        let norm = BrowserTranslationPreferences.normalizedLanguageCode(languageCode)
        preferences.excludedLanguages.insert(norm)
        if !isIncognito {
            preferencesStore.save(preferences)
        }
        promptState = nil
    }

    public func neverTranslateHost(_ host: String?, isIncognito: Bool) {
        guard let host, !host.isEmpty else { return }
        preferences.excludedHosts.insert(BrowserTranslationPreferences.normalizedHost(host))
        if !isIncognito {
            preferencesStore.save(preferences)
        }
        promptState = nil
    }

    public func savePreferences(_ updated: BrowserTranslationPreferences, isIncognito: Bool) {
        preferences = updated
        if !isIncognito {
            preferencesStore.save(updated)
        }
    }

    /// Translates extracted text items into English using cache + deduplication + provider batching.
    public func translateItems(
        _ items: [BrowserTranslationTextItem],
        sourceLanguage: String?,
        isIncognito: Bool
    ) async throws -> [String: String] {
        guard !items.isEmpty else {
            throw BrowserTranslationError.noTranslatableContent
        }

        let src = sourceLanguage ?? "auto"
        var uniqueTexts: [String] = []
        var seenText = Set<String>()
        var translatedBySource: [String: String] = [:]

        for item in items {
            if !isIncognito,
               let cached = cache.cachedTranslation(
                   for: item.text,
                   sourceLanguage: src,
                   targetLanguage: "en",
                   providerID: provider.providerID
               ) {
                translatedBySource[item.text] = cached
            } else if seenText.insert(item.text).inserted {
                uniqueTexts.append(item.text)
            }
        }

        if !uniqueTexts.isEmpty {
            let totalBatches = max(1, Int(ceil(Double(uniqueTexts.count) / Double(Self.maxBatchSize))))
            var batchIdx = 0
            var offset = 0
            while offset < uniqueTexts.count {
                try Task.checkCancellation()
                let end = min(uniqueTexts.count, offset + Self.maxBatchSize)
                let batch = Array(uniqueTexts[offset..<end])
                let outputs = try await provider.translateBatch(batch, from: sourceLanguage)
                guard outputs.count == batch.count else {
                    throw BrowserTranslationError.invalidResponse
                }
                for (sourceText, translatedText) in zip(batch, outputs) {
                    translatedBySource[sourceText] = translatedText
                    if !isIncognito {
                        cache.store(
                            translation: translatedText,
                            for: sourceText,
                            sourceLanguage: src,
                            targetLanguage: "en",
                            providerID: provider.providerID
                        )
                    }
                }
                batchIdx += 1
                translationProgress = Double(batchIdx) / Double(totalBatches)
                offset = end
            }
        } else {
            translationProgress = 1.0
        }

        var resultByID: [String: String] = [:]
        resultByID.reserveCapacity(items.count)
        for item in items {
            if let translated = translatedBySource[item.text] {
                resultByID[item.id] = translated
            }
        }
        return resultByID
    }

    #if canImport(WebKit)
    public func detectLanguage(in webView: WKWebView, httpContentLanguage: String? = nil, isIncognito: Bool) async {
        do {
            let raw = try await webView.evaluateJavaScript(BrowserTranslationDOMBridge.extractLanguageSampleScript)
            if let json = raw as? String,
               let sample = BrowserTranslationDOMBridge.parseLanguageSample(json, httpContentLanguage: httpContentLanguage) {
                evaluatePageLanguage(sample: sample, url: webView.url, isIncognito: isIncognito)
            }
        } catch {
            // Non-fatal: ignore detection failure on blank/transient pages
        }
    }

    public func translatePage(in webView: WKWebView, isIncognito: Bool) async {
        activeTranslationTask?.cancel()
        promptState = nil
        translationError = nil
        isTranslating = true
        translationProgress = 0

        defer { isTranslating = false }

        do {
            let raw = try await webView.evaluateJavaScript(BrowserTranslationDOMBridge.extractTranslatableNodesScript)
            guard let json = raw as? String else {
                throw BrowserTranslationError.noTranslatableContent
            }
            let items = BrowserTranslationDOMBridge.parseTextItems(json)
            let map = try await translateItems(
                items,
                sourceLanguage: detectedLanguage?.languageCode,
                isIncognito: isIncognito
            )
            let applyScript = BrowserTranslationDOMBridge.applyTranslationsScript(map)
            if !applyScript.isEmpty {
                _ = try await webView.evaluateJavaScript(applyScript)
                _ = try? await webView.evaluateJavaScript(BrowserTranslationDOMBridge.installDynamicObserverScript)
            }
            isTranslated = true
            translationProgress = 1.0
        } catch is CancellationError {
            translationError = BrowserTranslationError.cancelled.localizedDescription
        } catch {
            // Keep original webpage intact on error
            translationError = error.localizedDescription
        }
    }

    public func restoreOriginal(in webView: WKWebView) async {
        activeTranslationTask?.cancel()
        _ = try? await webView.evaluateJavaScript(BrowserTranslationDOMBridge.restoreOriginalScript)
        isTranslated = false
        isTranslating = false
        translationProgress = 0
        translationError = nil
    }
    #endif
}
