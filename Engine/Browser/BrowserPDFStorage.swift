import Foundation

public struct BrowserSavedPDFRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var filename: String
    public let sourceURL: URL?
    public let pageTitle: String
    public let createdAt: Date
    public var fileSizeBytes: Int64
    public let exportMode: BrowserPDFExportMode

    public init(
        id: UUID = UUID(),
        filename: String,
        sourceURL: URL?,
        pageTitle: String,
        createdAt: Date = Date(),
        fileSizeBytes: Int64,
        exportMode: BrowserPDFExportMode
    ) {
        self.id = id
        self.filename = filename
        self.sourceURL = sourceURL
        self.pageTitle = pageTitle
        self.createdAt = createdAt
        self.fileSizeBytes = fileSizeBytes
        self.exportMode = exportMode
    }
}

/// Manages local storage, metadata index, renaming, and deletion for exported webpage PDFs.
public final class BrowserPDFStorage {
    private struct IndexEnvelope: Codable {
        var schemaVersion: Int = 1
        var records: [BrowserSavedPDFRecord]
    }

    public let directoryURL: URL
    private let indexURL: URL
    private let fileManager: FileManager
    private let cacheDirectoryURL: URL?

    public init(
        directoryURL: URL? = nil,
        cacheDirectoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.cacheDirectoryURL = cacheDirectoryURL
        let baseDir = directoryURL ?? fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("SavedWebpagePDFs", isDirectory: true)
            ?? fileManager.temporaryDirectory.appendingPathComponent("SavedWebpagePDFs", isDirectory: true)
        self.directoryURL = baseDir
        self.indexURL = baseDir.appendingPathComponent("pdf_index.json")
    }

    public func fileURL(for record: BrowserSavedPDFRecord) -> URL {
        directoryURL.appendingPathComponent(record.filename)
    }

    public func loadRecords() -> [BrowserSavedPDFRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? DurableStorage.load(from: indexURL, decoder: decoder) as IndexEnvelope? else {
            return []
        }
        return envelope.records.filter { fileManager.fileExists(atPath: fileURL(for: $0).path) }
    }

    @discardableResult
    public func savePDF(
        data: Data,
        desiredFilename: String,
        sourceURL: URL?,
        pageTitle: String,
        exportMode: BrowserPDFExportMode
    ) throws -> BrowserSavedPDFRecord {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }

        let existing = loadRecords()
        let existingNames = Set(existing.map { $0.filename.lowercased() })
            .union((try? fileManager.contentsOfDirectory(atPath: directoryURL.path))?
                .filter { $0.lowercased().hasSuffix(".pdf") }
                .map { $0.lowercased() } ?? [])
        let safeName = deduplicatedFilename(desiredFilename, existingLowercased: existingNames)
        let targetURL = directoryURL.appendingPathComponent(safeName)

        try DurableStorage.writeAtomically(data, to: targetURL)

        let record = BrowserSavedPDFRecord(
            filename: safeName,
            sourceURL: sourceURL,
            pageTitle: pageTitle,
            fileSizeBytes: Int64(data.count),
            exportMode: exportMode
        )

        var updated = existing
        updated.insert(record, at: 0)
        do {
            try persistIndex(updated)
        } catch {
            do {
                try fileManager.removeItem(at: targetURL)
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "Failed to remove unindexed PDF \(targetURL.path) after index persistence failed: \(error)"
                )
            }
            throw error
        }
        return record
    }

    /// Keeps private browsing exports in the purgeable cache without adding an index/library entry.
    @discardableResult
    public func saveEphemeralPDF(
        data: Data,
        desiredFilename: String,
        sourceURL: URL?,
        pageTitle: String,
        exportMode: BrowserPDFExportMode
    ) throws -> (record: BrowserSavedPDFRecord, fileURL: URL) {
        guard let cacheRoot = cacheDirectoryURL ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileWriteUnknown)
        }
        let privateDirectory = cacheRoot.appendingPathComponent("IncognitoPDFs", isDirectory: true)
        try fileManager.createDirectory(at: privateDirectory, withIntermediateDirectories: true)
        let safeFilename = BrowserPDFFilenameBuilder.makeFilename(fromTitle: desiredFilename)
        let uniqueName = "\(UUID().uuidString.prefix(8))_\(safeFilename)"
        let fileURL = privateDirectory.appendingPathComponent(uniqueName)
        try data.write(to: fileURL, options: .atomic)

        let record = BrowserSavedPDFRecord(
            filename: safeFilename,
            sourceURL: sourceURL,
            pageTitle: pageTitle,
            fileSizeBytes: Int64(data.count),
            exportMode: exportMode
        )
        return (record, fileURL)
    }

    @discardableResult
    public func renameRecord(id: UUID, to newFilename: String) throws -> BrowserSavedPDFRecord? {
        var records = loadRecords()
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return nil }

        let oldRecord = records[idx]
        let oldURL = fileURL(for: oldRecord)

        let normalizedBase = BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: newFilename,
            sourceURL: oldRecord.sourceURL,
            existingFilenames: Set(
                records.enumerated()
                    .filter { $0.offset != idx }
                    .map { $0.element.filename.lowercased() }
            )
        )
        let newURL = directoryURL.appendingPathComponent(normalizedBase)

        let movedFile = oldURL != newURL && fileManager.fileExists(atPath: oldURL.path)
        if movedFile {
            try fileManager.moveItem(at: oldURL, to: newURL)
        }

        var renamed = oldRecord
        renamed.filename = normalizedBase
        records[idx] = renamed
        do {
            try persistIndex(records)
        } catch {
            if movedFile {
                do {
                    try fileManager.moveItem(at: newURL, to: oldURL)
                } catch {
                    PipelineLogger.shared.log(
                        stage: .persistence,
                        message: "Failed to restore renamed PDF \(newURL.path) after index persistence failed: \(error)"
                    )
                }
            }
            throw error
        }
        return renamed
    }

    public func deleteRecord(id: UUID) {
        var records = loadRecords()
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let target = fileURL(for: records[idx])
        try? fileManager.removeItem(at: target)
        records.remove(at: idx)
        do {
            try persistIndex(records)
        } catch {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "Failed to persist PDF index after deleting \(target.path): \(error)"
            )
        }
    }

    private func deduplicatedFilename(_ desired: String, existingLowercased: Set<String>) -> String {
        let baseTitle = desired.lowercased().hasSuffix(".pdf")
            ? String(desired.dropLast(4))
            : desired
        return BrowserPDFFilenameBuilder.makeFilename(
            fromTitle: baseTitle,
            sourceURL: nil,
            existingFilenames: existingLowercased
        )
    }

    private func persistIndex(_ records: [BrowserSavedPDFRecord]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(IndexEnvelope(records: records))
        try DurableStorage.writeAtomically(data, to: indexURL, fileManager: fileManager)
    }
}
