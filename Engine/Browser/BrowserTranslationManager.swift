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
    public let tabID: UUID?
    public let navigationGeneration: UInt64?

    public init(
        url: URL,
        languageCode: String,
        languageName: String,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil
    ) {
        self.url = url
        self.languageCode = languageCode
        self.languageName = languageName
        self.tabID = tabID
        self.navigationGeneration = navigationGeneration
    }
}

/// Webpage-specific translation state isolated strictly per tab ID and navigation generation.
/// Installed Bergamot models, preferences, and translation cache remain shared across tabs.
public struct BrowserTabTranslationState: Equatable, Sendable {
    public var navigationGeneration: UInt64 = 0
    public var detectedLanguage: BrowserDetectedLanguage?
    public var promptState: BrowserTranslationPromptState?
    public var isTranslated: Bool = false
    public var isTranslating: Bool = false
    public var translationProgress: Double = 0
    public var translationError: String?
    public var isToolbarDismissed: Bool = false
    public var pendingModelDownload: BergamotModelDescriptor?
    public var promptedKeys: Set<String> = []

    public init() {}
}

@MainActor
public final class BrowserTranslationManager: ObservableObject {
    @Published public private(set) var detectedLanguage: BrowserDetectedLanguage?
    @Published public private(set) var promptState: BrowserTranslationPromptState?
    @Published public private(set) var isTranslated: Bool = false
    @Published public private(set) var isTranslating: Bool = false
    @Published public private(set) var translationProgress: Double = 0
    @Published public private(set) var translationError: String?
    @Published public var isShowingFirstUseNotice: Bool = false
    @Published public var isToolbarDismissed: Bool = false
    @Published public var pendingModelDownload: BergamotModelDescriptor?
    @Published public var preferences: BrowserTranslationPreferences

    public private(set) var activeTabID: UUID?
    public let modelManager: BergamotModelManager
    private let preferencesStore: BrowserTranslationPreferencesStore
    private let cache: BrowserTranslationCache
    private var provider: any BrowserTranslationProvider
    private let usesCustomProvider: Bool

    /// Per-tab isolated translation state and cancellable tasks.
    private var tabStates: [UUID: BrowserTabTranslationState] = [:]
    private var tabTasks: [UUID: Task<Void, Never>] = [:]
    private let fallbackTabID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public static let maxBatchSize = 40

    public init(
        preferencesStore: BrowserTranslationPreferencesStore = BrowserTranslationPreferencesStore(),
        cache: BrowserTranslationCache = BrowserTranslationCache(),
        modelManager: BergamotModelManager? = nil,
        provider: (any BrowserTranslationProvider)? = nil
    ) {
        let resolvedModelManager = modelManager ?? BergamotModelManager()
        self.preferencesStore = preferencesStore
        self.cache = cache
        self.modelManager = resolvedModelManager
        if let provider {
            self.provider = provider
            self.usesCustomProvider = true
        } else {
            let modelsDir = resolvedModelManager.modelsDirectory
            self.provider = BergamotTranslationProvider { sourceLang in
                Self.resolveInstalledModelFiles(for: sourceLang, in: modelsDir)
            }
            self.usesCustomProvider = false
        }
        self.preferences = preferencesStore.load()
    }

    // MARK: - Per-Tab State Helpers

    private func effectiveTabID(_ tabID: UUID?) -> UUID {
        tabID ?? activeTabID ?? fallbackTabID
    }

    private func state(for tabID: UUID) -> BrowserTabTranslationState {
        tabStates[tabID] ?? BrowserTabTranslationState()
    }

    private func updateState(for tabID: UUID, _ mutate: (inout BrowserTabTranslationState) -> Void) {
        var current = state(for: tabID)
        mutate(&current)
        tabStates[tabID] = current
        if activeTabID == tabID || (activeTabID == nil && tabID == fallbackTabID) {
            projectToPublished(current)
        }
    }

    private func projectToPublished(_ state: BrowserTabTranslationState) {
        detectedLanguage = state.detectedLanguage
        promptState = state.promptState
        isTranslated = state.isTranslated
        isTranslating = state.isTranslating
        translationProgress = state.translationProgress
        translationError = state.translationError
        isToolbarDismissed = state.isToolbarDismissed
        pendingModelDownload = state.pendingModelDownload
    }

    private func clearPublished() {
        detectedLanguage = nil
        promptState = nil
        isTranslated = false
        isTranslating = false
        translationProgress = 0
        translationError = nil
        isToolbarDismissed = false
        pendingModelDownload = nil
    }

    /// Switches the active tab context, projecting only the destination tab's translation state.
    public func activateTab(_ tabID: UUID?) {
        activeTabID = tabID
        guard let tabID else {
            clearPublished()
            return
        }
        projectToPublished(state(for: tabID))
    }

    /// Cancels all pending translation work and discards all transient state for a closed tab.
    public func removeTab(_ tabID: UUID) {
        tabTasks[tabID]?.cancel()
        tabTasks.removeValue(forKey: tabID)
        tabStates.removeValue(forKey: tabID)
        if activeTabID == tabID {
            clearPublished()
        }
    }

    /// Checks whether a captured `(tabID, navigationGeneration)` still owns the tab's current document.
    public func isStateCurrent(tabID: UUID, generation: UInt64) -> Bool {
        guard let existing = tabStates[tabID] else {
            return generation == 0 && (activeTabID == tabID || (activeTabID == nil && tabID == fallbackTabID))
        }
        return existing.navigationGeneration == generation
    }

    public func navigationGeneration(for tabID: UUID?) -> UInt64 {
        state(for: effectiveTabID(tabID)).navigationGeneration
    }

    public func setTranslationError(_ message: String?, tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.translationError = message }
    }

    /// Resolves and stores the page's source language from a sample when manual translation
    /// is invoked before automatic detection has run.
    @discardableResult
    public func resolveSourceLanguage(from sample: BrowserLanguageSample, tabID: UUID? = nil) -> String? {
        let target = effectiveTabID(tabID)
        if let existing = state(for: target).detectedLanguage?.languageCode, existing != "und" {
            return existing
        }
        guard let detected = BrowserLanguageDetector.detect(from: sample) else {
            return nil
        }
        updateState(for: target) { $0.detectedLanguage = detected }
        return detected.languageCode == "und" ? nil : detected.languageCode
    }

    public var currentProviderID: String {
        provider.providerID
    }

    public func setProvider(_ provider: any BrowserTranslationProvider) {
        self.provider = provider
    }

    public func acceptFirstUseNotice() {
        modelManager.acceptFirstUseNotice()
        isShowingFirstUseNotice = false
    }

    public func dismissFirstUseNotice() {
        isShowingFirstUseNotice = false
    }

    public func dismissModelDownload(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.pendingModelDownload = nil }
    }

    public func dismissToolbar(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.isToolbarDismissed = true }
    }

    public func unloadTranslationModel() {
        if let bergamot = provider as? BergamotTranslationProvider {
            bergamot.unloadModel()
        }
    }

    private nonisolated static func resolveInstalledModelFiles(
        for sourceLanguage: String,
        in modelsDirectory: URL
    ) -> BergamotModelFiles? {
        BergamotModelCatalog.resolveInstalledModelFiles(for: sourceLanguage, in: modelsDirectory)
    }

    /// Clears transient document-specific state for `tabID` (defaults to `activeTabID`)
    /// when navigating to a new document, reloading, or returning to browser home.
    /// Preserves global preferences and installed models.
    public func resetForNavigation(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        tabTasks[target]?.cancel()
        tabTasks.removeValue(forKey: target)
        let nextGen = state(for: target).navigationGeneration &+ 1
        var fresh = BrowserTabTranslationState()
        fresh.navigationGeneration = nextGen
        tabStates[target] = fresh
        if activeTabID == target || (activeTabID == nil && target == fallbackTabID) {
            projectToPublished(fresh)
        }
    }

    /// Evaluates a language sample for `url`, updating `detectedLanguage` and presenting
    /// `promptState` only for the owning tab and generation when the page is HTTP/HTTPS.
    public func evaluatePageLanguage(
        sample: BrowserLanguageSample,
        url: URL?,
        isIncognito: Bool,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil
    ) {
        let target = effectiveTabID(tabID)
        let expectedGen = navigationGeneration ?? state(for: target).navigationGeneration
        guard isStateCurrent(tabID: target, generation: expectedGen) else { return }

        guard let url,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            updateState(for: target) {
                $0.detectedLanguage = nil
                $0.promptState = nil
            }
            return
        }

        let current = state(for: target)
        guard !current.isTranslated, !current.isTranslating else { return }

        guard let detected = BrowserLanguageDetector.detect(from: sample) else {
            updateState(for: target) {
                $0.detectedLanguage = nil
                $0.promptState = nil
            }
            return
        }
        updateState(for: target) { $0.detectedLanguage = detected }

        guard detected.shouldPromptTranslation,
              !detected.isEnglish,
              !detected.isUncertain else {
            updateState(for: target) { $0.promptState = nil }
            return
        }

        guard preferences.automaticallyPromptToTranslate,
              !preferences.isLanguageExcluded(detected.languageCode),
              !preferences.isHostExcluded(url.host) else {
            updateState(for: target) { $0.promptState = nil }
            return
        }

        // Per-tab + generation + incognito scoped prompt suppression
        let key = "\(target.uuidString)|\(expectedGen)|\(url.absoluteString)|\(isIncognito)"
        guard !state(for: target).promptedKeys.contains(key) else { return }

        updateState(for: target) {
            $0.promptedKeys.insert(key)
            $0.promptState = BrowserTranslationPromptState(
                url: url,
                languageCode: detected.languageCode,
                languageName: detected.displayName,
                tabID: target,
                navigationGeneration: expectedGen
            )
        }
    }

    public func dismissPrompt(tabID: UUID? = nil) {
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.promptState = nil }
    }

    public func neverTranslateLanguage(_ languageCode: String, isIncognito: Bool, tabID: UUID? = nil) {
        let norm = BrowserTranslationPreferences.normalizedLanguageCode(languageCode)
        preferences.excludedLanguages.insert(norm)
        if !isIncognito {
            preferencesStore.save(preferences)
        }
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.promptState = nil }
    }

    public func neverTranslateHost(_ host: String?, isIncognito: Bool, tabID: UUID? = nil) {
        guard let host, !host.isEmpty else { return }
        preferences.excludedHosts.insert(BrowserTranslationPreferences.normalizedHost(host))
        if !isIncognito {
            preferencesStore.save(preferences)
        }
        let target = effectiveTabID(tabID)
        updateState(for: target) { $0.promptState = nil }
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
        isIncognito: Bool,
        tabID: UUID? = nil,
        navigationGeneration: UInt64? = nil
    ) async throws -> [String: String] {
        guard !items.isEmpty else {
            throw BrowserTranslationError.noTranslatableContent
        }

        let target = effectiveTabID(tabID)
        let expectedGen = navigationGeneration ?? state(for: target).navigationGeneration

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
                guard isStateCurrent(tabID: target, generation: expectedGen) else {
                    throw BrowserTranslationError.cancelled
                }
                let end = min(uniqueTexts.count, offset + Self.maxBatchSize)
                let batch = Array(uniqueTexts[offset..<end])
                let outputs = try await provider.translateBatch(batch, from: sourceLanguage)
                guard isStateCurrent(tabID: target, generation: expectedGen) else {
                    throw BrowserTranslationError.cancelled
                }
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
                let progress = Double(batchIdx) / Double(totalBatches)
                updateState(for: target) { $0.translationProgress = progress }
                offset = end
            }
        } else if isStateCurrent(tabID: target, generation: expectedGen) {
            updateState(for: target) { $0.translationProgress = 1.0 }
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
    public func detectLanguage(
        in webView: WKWebView,
        httpContentLanguage: String? = nil,
        isIncognito: Bool,
        tabID: UUID? = nil
    ) async {
        let target = effectiveTabID(tabID)
        let capturedGen = state(for: target).navigationGeneration
        let capturedURL = webView.url

        guard let scheme = capturedURL?.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            updateState(for: target) {
                $0.detectedLanguage = nil
                $0.promptState = nil
            }
            return
        }

        do {
            let raw = try await webView.evaluateJavaScript(BrowserTranslationDOMBridge.extractLanguageSampleScript)
            guard isStateCurrent(tabID: target, generation: capturedGen),
                  webView.url == capturedURL else {
                return
            }
            if let json = raw as? String,
               let sample = BrowserTranslationDOMBridge.parseLanguageSample(json, httpContentLanguage: httpContentLanguage) {
                evaluatePageLanguage(
                    sample: sample,
                    url: capturedURL,
                    isIncognito: isIncognito,
                    tabID: target,
                    navigationGeneration: capturedGen
                )
            }
        } catch {
            // Non-fatal: ignore detection failure on blank/transient pages
        }
    }

    public func translatePage(
        in webView: WKWebView,
        isIncognito: Bool,
        tabID: UUID? = nil
    ) async {
        let target = effectiveTabID(tabID)
        tabTasks[target]?.cancel()
        tabTasks.removeValue(forKey: target)

        let capturedGen = state(for: target).navigationGeneration
        let capturedURL = webView.url

        guard let scheme = capturedURL?.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            updateState(for: target) {
                $0.promptState = nil
                $0.isTranslating = false
            }
            return
        }

        updateState(for: target) {
            $0.promptState = nil
            $0.translationError = nil
        }

        let work = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            defer {
                if self.tabTasks[target] != nil {
                    self.tabTasks.removeValue(forKey: target)
                }
                if self.isStateCurrent(tabID: target, generation: capturedGen) {
                    self.updateState(for: target) { $0.isTranslating = false }
                }
            }

            if !self.usesCustomProvider {
                if !self.modelManager.hasAcceptedFirstUseNotice {
                    if target == self.activeTabID {
                        self.isShowingFirstUseNotice = true
                    }
                    return
                }

                if self.state(for: target).detectedLanguage == nil {
                    await self.detectLanguage(in: webView, isIncognito: isIncognito, tabID: target)
                    guard self.isStateCurrent(tabID: target, generation: capturedGen),
                          webView.url == capturedURL else { return }
                    self.updateState(for: target) { $0.promptState = nil }
                }

                guard let sourceCode = self.state(for: target).detectedLanguage?.languageCode,
                      sourceCode != "und" else {
                    self.updateState(for: target) {
                        $0.translationError = BrowserTranslationError.languageUndetermined.localizedDescription
                    }
                    return
                }

                if self.state(for: target).detectedLanguage?.isEnglish == true {
                    self.updateState(for: target) {
                        $0.translationError = "This webpage appears to already be in English."
                    }
                    return
                }

                if self.modelManager.availableModels.isEmpty {
                    _ = try? await self.modelManager.refreshCatalog()
                    guard self.isStateCurrent(tabID: target, generation: capturedGen),
                          webView.url == capturedURL else { return }
                }

                guard let descriptor = self.modelManager.descriptor(for: sourceCode) else {
                    self.updateState(for: target) {
                        $0.translationError = BrowserTranslationError.unsupportedLanguage(sourceCode).localizedDescription
                    }
                    return
                }
                if !self.modelManager.isModelInstalled(for: descriptor.sourceLanguage) {
                    self.updateState(for: target) { $0.pendingModelDownload = descriptor }
                    return
                }
            }

            let wasAlreadyTranslated = self.state(for: target).isTranslated
            self.updateState(for: target) {
                $0.isTranslating = true
                if !wasAlreadyTranslated {
                    $0.isToolbarDismissed = false
                }
                $0.translationProgress = 0
            }

            do {
                let raw = try await webView.evaluateJavaScript(BrowserTranslationDOMBridge.extractTranslatableNodesScript)
                guard self.isStateCurrent(tabID: target, generation: capturedGen),
                      webView.url == capturedURL else { return }

                guard let json = raw as? String else {
                    if wasAlreadyTranslated { return }
                    throw BrowserTranslationError.noTranslatableContent
                }
                let items = BrowserTranslationDOMBridge.parseTextItems(json)
                if items.isEmpty && wasAlreadyTranslated {
                    return
                }
                let map = try await self.translateItems(
                    items,
                    sourceLanguage: self.state(for: target).detectedLanguage?.languageCode,
                    isIncognito: isIncognito,
                    tabID: target,
                    navigationGeneration: capturedGen
                )
                guard self.isStateCurrent(tabID: target, generation: capturedGen),
                      webView.url == capturedURL else { return }

                let applyScript = BrowserTranslationDOMBridge.applyTranslationsScript(map)
                if !applyScript.isEmpty {
                    _ = try await webView.evaluateJavaScript(applyScript)
                    _ = try? await webView.evaluateJavaScript(BrowserTranslationDOMBridge.installDynamicObserverScript)
                }
                guard self.isStateCurrent(tabID: target, generation: capturedGen) else { return }
                self.updateState(for: target) {
                    $0.isTranslated = true
                    $0.translationProgress = 1.0
                }
            } catch is CancellationError {
                if self.isStateCurrent(tabID: target, generation: capturedGen) {
                    self.updateState(for: target) {
                        $0.translationError = BrowserTranslationError.cancelled.localizedDescription
                    }
                }
            } catch {
                if self.isStateCurrent(tabID: target, generation: capturedGen) {
                    if let tErr = error as? BrowserTranslationError, tErr == .cancelled {
                        return
                    }
                    self.updateState(for: target) {
                        $0.translationError = error.localizedDescription
                    }
                }
            }
        }

        tabTasks[target] = work
        await work.value
    }

    public func confirmModelDownloadAndTranslate(in webView: WKWebView, isIncognito: Bool, tabID: UUID? = nil) async {
        let target = effectiveTabID(tabID)
        let capturedGen = state(for: target).navigationGeneration
        guard let descriptor = state(for: target).pendingModelDownload else { return }
        updateState(for: target) { $0.pendingModelDownload = nil; $0.translationError = nil }
        do {
            _ = try await modelManager.downloadModel(descriptor: descriptor)
            guard isStateCurrent(tabID: target, generation: capturedGen),
                  target == activeTabID else { return }
            await translatePage(in: webView, isIncognito: isIncognito, tabID: target)
        } catch {
            if isStateCurrent(tabID: target, generation: capturedGen) {
                updateState(for: target) { $0.translationError = error.localizedDescription }
            }
        }
    }

    public func restoreOriginal(in webView: WKWebView, tabID: UUID? = nil) async {
        let target = effectiveTabID(tabID)
        tabTasks[target]?.cancel()
        tabTasks.removeValue(forKey: target)
        _ = try? await webView.evaluateJavaScript(BrowserTranslationDOMBridge.restoreOriginalScript)
        updateState(for: target) {
            $0.isTranslated = false
            $0.isTranslating = false
            $0.isToolbarDismissed = false
            $0.translationProgress = 0
            $0.translationError = nil
        }
    }
    #endif
}
