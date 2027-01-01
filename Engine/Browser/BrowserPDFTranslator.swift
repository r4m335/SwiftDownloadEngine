#if canImport(PDFKit)
import Foundation
import PDFKit
import Combine

/// On-device PDF translator backed by LID's existing `BergamotModelManager`
/// and `BergamotTranslationProvider` (TranslateKit).
///
/// Extracts text page-by-page (falling back to Apple Vision OCR for scanned/image-based pages)
/// and stores translated text separately so the original PDF is never modified.
@MainActor
public final class BrowserPDFTranslator: ObservableObject {
    public enum TranslationPhase: Equatable {
        case idle
        case detectingLanguage
        case needsModelDownload(languageCode: String, displayName: String, formattedSize: String)
        case downloadingModel(languageCode: String, displayName: String)
        case translating
        case completed
        case alreadyEnglish
        case unsupportedLanguage(displayName: String)
        case lockedDocument
        case noTextFound
        case failed(String)
    }

    @Published public private(set) var phase: TranslationPhase = .idle
    @Published public private(set) var detectedLanguage: BrowserDetectedLanguage?
    @Published public private(set) var translatedPages: [Int: String] = [:]
    @Published public private(set) var ocrUsedPages: Set<Int> = []
    @Published public private(set) var completedPageCount: Int = 0
    @Published public private(set) var totalPageCount: Int = 0
    @Published public private(set) var downloadProgress: Double = 0
    @Published public private(set) var statusMessage: String?

    public let modelManager: BergamotModelManager
    private let provider: BergamotTranslationProvider
    private var translationTask: Task<Void, Never>?
    private var progressCancellable: AnyCancellable?

    public init(modelManager: BergamotModelManager? = nil) {
        let manager = modelManager ?? BergamotModelManager()
        self.modelManager = manager
        self.provider = BergamotTranslationProvider { code in
            BergamotModelCatalog.resolveInstalledModelFiles(
                for: code,
                in: manager.modelsDirectory
            )
        }
        self.progressCancellable = manager.$downloadProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] map in
                guard let self,
                      case .downloadingModel(let code, _) = self.phase else { return }
                self.downloadProgress = map[code] ?? 0
            }
    }

    public var isBusy: Bool {
        switch phase {
        case .detectingLanguage, .downloadingModel, .translating:
            return true
        default:
            return false
        }
    }

    public var hasTranslations: Bool {
        !translatedPages.isEmpty
    }

    /// Starts language detection and translation (or prompts for model download if missing).
    public func startTranslation(for document: PDFDocument, currentPage: Int = 1) {
        cancel()

        guard !document.isLocked else {
            phase = .lockedDocument
            statusMessage = "Unlock this PDF before translating."
            return
        }

        let total = document.pageCount
        guard total > 0 else {
            phase = .noTextFound
            statusMessage = "This PDF contains no readable pages."
            return
        }

        totalPageCount = total
        completedPageCount = translatedPages.count
        statusMessage = nil

        translationTask = Task { [weak self] in
            await self?.runDetectionAndTranslation(document: document, priorityPage: currentPage)
        }
    }

    /// Downloads the required Bergamot model and then proceeds with page-by-page translation.
    public func downloadModelAndTranslate(document: PDFDocument, currentPage: Int = 1) {
        guard case .needsModelDownload(let code, let displayName, _) = phase else { return }
        cancel()

        phase = .downloadingModel(languageCode: code, displayName: displayName)
        downloadProgress = 0
        statusMessage = "Downloading \(displayName) model…"

        translationTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.modelManager.downloadModel(for: code)
                try Task.checkCancellation()
                await self.translatePages(document: document, sourceLanguage: code, priorityPage: currentPage)
            } catch is CancellationError {
                self.phase = .idle
                self.statusMessage = nil
            } catch {
                self.phase = .failed(error.localizedDescription)
                self.statusMessage = error.localizedDescription
            }
        }
    }

    /// Translates a single page on demand (e.g. if the user jumps to an untranslated page).
    public func translatePageIfNeeded(_ pageNumber: Int, in document: PDFDocument) {
        guard translatedPages[pageNumber] == nil,
              !document.isLocked,
              let code = detectedLanguage?.languageCode,
              code != "en",
              modelManager.isModelInstalled(for: code),
              !isBusy else {
            return
        }

        translationTask = Task { [weak self] in
            await self?.translateSinglePage(pageNumber, document: document, sourceLanguage: code)
        }
    }

    /// Cancels any active detection, model download, or translation work.
    public func cancel() {
        translationTask?.cancel()
        translationTask = nil
        if case .downloadingModel(let code, _) = phase {
            modelManager.cancelDownload(for: code)
        }
        if isBusy {
            phase = hasTranslations ? .completed : .idle
            statusMessage = nil
        }
    }

    /// Releases the loaded translation model weights from memory.
    public func unloadModel() {
        provider.unloadModel()
    }

    /// Clears all translated pages and resets state back to idle.
    public func reset() {
        cancel()
        provider.unloadModel()
        detectedLanguage = nil
        translatedPages = [:]
        ocrUsedPages = []
        completedPageCount = 0
        totalPageCount = 0
        downloadProgress = 0
        statusMessage = nil
        phase = .idle
    }

    // MARK: - Private Pipeline

    private func runDetectionAndTranslation(document: PDFDocument, priorityPage: Int) async {
        phase = .detectingLanguage
        statusMessage = "Detecting document language…"

        let sampleText = await extractLanguageSample(from: document, startingAt: priorityPage)
        guard !Task.isCancelled else {
            phase = .idle
            statusMessage = nil
            return
        }

        guard let sampleText, !sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .noTextFound
            statusMessage = "No readable text found in this PDF."
            return
        }

        guard let detected = BrowserLanguageDetector.detect(
            from: BrowserLanguageSample(visibleText: sampleText)
        ) else {
            phase = .failed("Could not determine this PDF's language.")
            statusMessage = "Could not determine this PDF's language."
            return
        }

        detectedLanguage = detected
        if detected.isEnglish {
            phase = .alreadyEnglish
            statusMessage = "This PDF is already in English."
            return
        }

        guard let normalizedCode = BergamotModelCatalog.normalizeLanguageCode(detected.languageCode) else {
            phase = .unsupportedLanguage(displayName: detected.displayName)
            statusMessage = "On-device translation to English is not yet available for \(detected.displayName)."
            return
        }

        if modelManager.isModelInstalled(for: normalizedCode) {
            await translatePages(document: document, sourceLanguage: normalizedCode, priorityPage: priorityPage)
            return
        }

        // Refresh catalog once if we don't have a cached descriptor for this language yet.
        if modelManager.descriptor(for: normalizedCode) == nil {
            _ = try? await modelManager.refreshCatalog()
        }

        guard !Task.isCancelled else {
            phase = .idle
            statusMessage = nil
            return
        }

        if let descriptor = modelManager.descriptor(for: normalizedCode), !descriptor.artifacts.isEmpty {
            phase = .needsModelDownload(
                languageCode: normalizedCode,
                displayName: descriptor.displayName,
                formattedSize: descriptor.formattedEstimatedSize
            )
            statusMessage = "Download the \(descriptor.displayName) model (\(descriptor.formattedEstimatedSize)) to translate offline."
        } else {
            phase = .unsupportedLanguage(displayName: detected.displayName)
            statusMessage = "On-device translation to English is not yet available for \(detected.displayName)."
        }
    }

    private func translatePages(document: PDFDocument, sourceLanguage: String, priorityPage: Int) async {
        let total = document.pageCount
        totalPageCount = total
        phase = .translating

        // Translate the user's currently viewed page first, then remaining pages in order.
        let clampedPriority = min(max(priorityPage, 1), total)
        var pageOrder = [clampedPriority]
        pageOrder.append(contentsOf: (1...total).filter { $0 != clampedPriority })

        for pageNumber in pageOrder {
            if Task.isCancelled { break }
            if translatedPages[pageNumber] != nil { continue }
            await translateSinglePage(pageNumber, document: document, sourceLanguage: sourceLanguage)
        }

        if Task.isCancelled {
            phase = hasTranslations ? .completed : .idle
            statusMessage = nil
        } else if !hasTranslations {
            phase = .noTextFound
            statusMessage = "No translatable text was found in this PDF."
        } else {
            phase = .completed
            statusMessage = nil
        }
    }

    private func translateSinglePage(_ pageNumber: Int, document: PDFDocument, sourceLanguage: String) async {
        guard let page = document.page(at: pageNumber - 1) else { return }
        statusMessage = "Translating page \(pageNumber) of \(document.pageCount)…"

        let extraction = await extractText(from: page, pageNumber: pageNumber)
        guard !Task.isCancelled else { return }

        let chunks = splitIntoChunks(extraction.text)
        guard !chunks.isEmpty else {
            translatedPages[pageNumber] = ""
            completedPageCount = translatedPages.count
            return
        }

        do {
            let translatedChunks = try await provider.translateBatch(chunks, from: sourceLanguage)
            guard !Task.isCancelled else { return }
            translatedPages[pageNumber] = translatedChunks.joined(separator: "\n\n")
            if extraction.usedOCR {
                ocrUsedPages.insert(pageNumber)
            }
            completedPageCount = translatedPages.count
        } catch is CancellationError {
            return
        } catch BrowserTranslationError.cancelled {
            return
        } catch let error as BrowserTranslationError {
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            translationTask?.cancel()
        } catch {
            phase = .failed(error.localizedDescription)
            statusMessage = error.localizedDescription
            translationTask?.cancel()
        }
    }

    private func extractLanguageSample(from document: PDFDocument, startingAt page: Int) async -> String? {
        let total = document.pageCount
        guard total > 0 else { return nil }

        let clampedStart = min(max(page, 1), total)
        var candidates = [clampedStart]
        for idx in 1...min(3, total) where idx != clampedStart {
            candidates.append(idx)
        }

        var collected: [String] = []
        for pageNumber in candidates {
            guard !Task.isCancelled, let pdfPage = document.page(at: pageNumber - 1) else { break }
            if let text = pdfPage.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                collected.append(text)
            }
            if collected.joined(separator: "\n").count >= 200 {
                break
            }
        }

        let embedded = collected.joined(separator: "\n")
        if embedded.count >= 40 {
            return embedded
        }

        // Fall back to Apple Vision OCR on the starting page for scanned/image-based PDFs.
        if let pdfPage = document.page(at: clampedStart - 1) {
            let ocr = await extractText(from: pdfPage, pageNumber: clampedStart)
            if !ocr.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ocr.text
            }
        }

        return embedded.isEmpty ? nil : embedded
    }

    private func extractText(from page: PDFPage, pageNumber: Int) async -> (text: String, usedOCR: Bool) {
        if let raw = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return (raw, false)
        }

        #if canImport(UIKit) && canImport(Vision)
        do {
            let recognized = try await BrowserPDFOCR.recognizeText(on: page)
            let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return (trimmed, true)
            }
        } catch {
            // Leave empty if OCR fails on this page.
        }
        #endif

        return ("", false)
    }

    private func splitIntoChunks(_ text: String, maxChunkLength: Int = 900) -> [String] {
        let paragraphs = text
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var result: [String] = []
        var buffer = ""

        for paragraph in paragraphs {
            if buffer.isEmpty {
                buffer = paragraph
            } else if buffer.count + paragraph.count + 1 <= maxChunkLength {
                buffer += " " + paragraph
            } else {
                result.append(buffer)
                buffer = paragraph
            }
        }

        if !buffer.isEmpty {
            result.append(buffer)
        }

        return result
    }
}
#endif
