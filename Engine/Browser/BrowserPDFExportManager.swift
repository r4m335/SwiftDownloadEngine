import Foundation
import Combine
#if canImport(WebKit)
import WebKit
#endif

public enum BrowserPDFExportState: Equatable {
    case idle
    case preparing
    case rendering
    case saving
    case ready(BrowserSavedPDFRecord, URL)
    case failed(String)

    public var statusMessage: String? {
        switch self {
        case .idle: return nil
        case .preparing: return "Preparing webpage..."
        case .rendering: return "Rendering PDF..."
        case .saving: return "Saving document..."
        case .ready: return "PDF Ready"
        case .failed(let message): return message
        }
    }

    public var isBusy: Bool {
        switch self {
        case .preparing, .rendering, .saving: return true
        default: return false
        }
    }
}

@MainActor
public final class BrowserPDFExportManager: ObservableObject {
    @Published public var configuration: BrowserPDFConfiguration = BrowserPDFConfiguration()
    @Published public var desiredFilename: String = "Webpage.pdf"
    @Published public private(set) var state: BrowserPDFExportState = .idle
    @Published public private(set) var savedRecords: [BrowserSavedPDFRecord] = []

    public let storage: BrowserPDFStorage
    public let libraryStore: BrowserPDFLibraryStore
    private let generator = BrowserPDFGenerator()
    private var excludesCurrentDocumentFromLibrary = false
    private var ephemeralPDFURL: URL?

    public init(
        storage: BrowserPDFStorage = BrowserPDFStorage(),
        libraryStore: BrowserPDFLibraryStore = BrowserPDFLibraryStore()
    ) {
        self.storage = storage
        self.libraryStore = libraryStore
        self.savedRecords = storage.loadRecords()
    }

    public func prepareSession(
        title: String?,
        url: URL?,
        preferReaderMode: Bool = false,
        isIncognito: Bool = false
    ) {
        if let ephemeralPDFURL {
            try? FileManager.default.removeItem(at: ephemeralPDFURL)
            self.ephemeralPDFURL = nil
        }
        excludesCurrentDocumentFromLibrary = isIncognito
        let existing = Set(savedRecords.map { $0.filename.lowercased() })
        desiredFilename = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: title,
            sourceURL: url,
            existingFilenames: existing
        )
        configuration.exportMode = preferReaderMode ? .readerMode : .originalWebpage
        state = .idle
    }

    public func reloadSavedRecords() {
        savedRecords = storage.loadRecords()
    }

    public func renameSavedRecord(id: UUID, to newFilename: String) {
        do {
            _ = try storage.renameRecord(id: id, to: newFilename)
            reloadSavedRecords()
        } catch {
            state = .failed("Failed to rename PDF: \(error.localizedDescription)")
        }
    }

    public func deleteSavedRecord(id: UUID) {
        storage.deleteRecord(id: id)
        reloadSavedRecords()
    }

    #if canImport(WebKit)
    public func exportPDF(
        webView: WKWebView?,
        pageTitle: String,
        sourceURL: URL?,
        readerArticle: BrowserReaderArticle? = nil,
        readerSettings: BrowserReaderSettings = BrowserReaderSettings()
    ) async {
        guard !state.isBusy else { return }
        let excludesFromLibrary = excludesCurrentDocumentFromLibrary

        state = .preparing
        do {
            let pdfData: Data
            switch configuration.exportMode {
            case .originalWebpage:
                guard let webView else {
                    throw BrowserPDFGenerationError.unavailableWebView
                }
                let metrics = await BrowserPDFPreparationService.prepare(
                    webView: webView,
                    configuration: configuration,
                    pageTitle: pageTitle,
                    sourceURL: sourceURL
                )
                state = .rendering
                do {
                    pdfData = try await generator.generatePDF(
                        from: webView,
                        configuration: configuration,
                        metrics: metrics
                    )
                } catch {
                    await BrowserPDFPreparationService.cleanup(webView: webView)
                    throw error
                }
                await BrowserPDFPreparationService.cleanup(webView: webView)

            case .readerMode:
                guard let article = readerArticle else {
                    throw BrowserPDFGenerationError.readerContentUnavailable
                }
                state = .rendering
                pdfData = try await generator.generateReaderModePDF(
                    article: article,
                    readerSettings: readerSettings,
                    configuration: configuration
                )
            }

            state = .saving
            let resolvedTitle = pageTitle.isEmpty ? (sourceURL?.host ?? "Webpage") : pageTitle
            let record: BrowserSavedPDFRecord
            let fileURL: URL
            if excludesFromLibrary {
                let ephemeral = try storage.saveEphemeralPDF(
                    data: pdfData,
                    desiredFilename: desiredFilename,
                    sourceURL: sourceURL,
                    pageTitle: resolvedTitle,
                    exportMode: configuration.exportMode
                )
                record = ephemeral.record
                fileURL = ephemeral.fileURL
                ephemeralPDFURL = fileURL
            } else {
                record = try storage.savePDF(
                    data: pdfData,
                    desiredFilename: desiredFilename,
                    sourceURL: sourceURL,
                    pageTitle: resolvedTitle,
                    exportMode: configuration.exportMode
                )
                reloadSavedRecords()
                fileURL = storage.fileURL(for: record)
                _ = try? libraryStore.addReference(
                    to: fileURL,
                    source: .created,
                    title: record.pageTitle
                )
            }
            state = .ready(record, fileURL)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
    #endif
}
