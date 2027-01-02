import Foundation
import Combine

/// Isolated, per-document PDFium editing session.
///
/// Keyed by `documentID: UUID` so multiple open PDFs never share or leak
/// editing state, undo stacks, selections, or unsaved changes.
@MainActor
public final class PDFEditSession: ObservableObject {
    public let documentID: UUID
    public let originalURL: URL
    public let originalModifiedDate: Date?

    @Published public private(set) var workingData: Data
    @Published public private(set) var isDirty: Bool = false
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var hasDigitalSignatures: Bool = false
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastErrorMessage: String?
    @Published public private(set) var textObjects: [PDFTextObjectInfo] = []
    @Published public private(set) var imageObjects: [PDFImageObjectInfo] = []
    @Published public private(set) var pageObjects: [PDFPageObjectSummary] = []
    @Published public private(set) var history = PDFEditHistory()
    @Published public private(set) var revision: Int = 0

    public var password: String?

    public init(
        documentID: UUID = UUID(),
        originalURL: URL,
        initialData: Data,
        password: String? = nil
    ) {
        self.documentID = documentID
        self.originalURL = originalURL
        self.workingData = initialData
        self.password = password
        self.originalModifiedDate = (try? FileManager.default.attributesOfItem(atPath: originalURL.path)[.modificationDate] as? Date) ?? nil
        self.hasDigitalSignatures = (try? PDFiumDocument.containsDigitalSignatures(in: initialData, password: password)) ?? false
    }

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }

    public func refreshPageObjects(pageIndex: Int) {
        guard PDFiumEngine.isAvailable else { return }
        do {
            textObjects = try PDFiumTextEditor.textObjects(in: workingData, pageIndex: pageIndex, password: password)
            imageObjects = try PDFiumImageEditor.imageObjects(in: workingData, pageIndex: pageIndex, password: password)
            pageObjects = try PDFiumPage.objects(in: workingData, pageIndex: pageIndex, password: password)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Commits a new PDF `Data` snapshot resulting from an edit, updating undo history and recovery file.
    public func applyEditedData(_ newData: Data, label: String, status: String? = nil) {
        history.recordBeforeEdit(label: label, previousData: workingData)
        workingData = newData
        isDirty = true
        revision += 1
        lastErrorMessage = nil
        lastStatusMessage = status ?? label
        PDFiumSaveManager.writeRecoveryCopy(newData, documentID: documentID)
    }

    public func undo(currentPageIndex: Int) {
        guard let previous = history.undo(currentData: workingData) else { return }
        workingData = previous.data
        isDirty = history.canUndo
        revision += 1
        lastErrorMessage = nil
        lastStatusMessage = "Undid \(previous.label)"
        PDFiumSaveManager.writeRecoveryCopy(workingData, documentID: documentID)
        refreshPageObjects(pageIndex: currentPageIndex)
    }

    public func redo(currentPageIndex: Int) {
        guard let next = history.redo(currentData: workingData) else { return }
        workingData = next.data
        isDirty = true
        revision += 1
        lastErrorMessage = nil
        lastStatusMessage = "Redid \(next.label)"
        PDFiumSaveManager.writeRecoveryCopy(workingData, documentID: documentID)
        refreshPageObjects(pageIndex: currentPageIndex)
    }

    public func clearMessages() {
        lastErrorMessage = nil
        lastStatusMessage = nil
    }

    public func setError(_ message: String) {
        lastErrorMessage = message
        lastStatusMessage = nil
    }

    public func saveOverOriginal() throws -> PDFiumSaveManager.SaveResult {
        let result = try PDFiumSaveManager.saveValidated(
            data: workingData,
            to: originalURL,
            expectedOriginalModifiedDate: originalModifiedDate,
            password: password,
            allowOverwrite: true
        )
        isDirty = false
        PDFiumSaveManager.clearRecoveryCopy(documentID: documentID)
        lastStatusMessage = "Saved changes"
        lastErrorMessage = nil
        return result
    }

    public func saveCopy(to destinationURL: URL) throws -> PDFiumSaveManager.SaveResult {
        let result = try PDFiumSaveManager.saveValidated(
            data: workingData,
            to: destinationURL,
            password: password,
            allowOverwrite: true
        )
        lastStatusMessage = "Saved copy"
        lastErrorMessage = nil
        return result
    }

    public func discardRecoveryCopy() {
        PDFiumSaveManager.clearRecoveryCopy(documentID: documentID)
    }
}
