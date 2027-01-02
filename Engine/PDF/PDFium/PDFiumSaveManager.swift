import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

/// Safe, validated PDF save and crash-recovery manager.
///
/// Never writes directly over the original PDF during editing:
/// 1. Checks available disk space.
/// 2. Writes candidate bytes to an isolated temporary file.
/// 3. Validates the saved file by reopening it (PDFium if available, plus PDFKit fallback).
/// 4. Optionally checks whether the target file was modified externally since session open.
/// 5. Atomically replaces the original or writes a copy, preserving backup integrity on failure.
public enum PDFiumSaveManager {
    public struct SaveResult: Sendable, Equatable {
        public let savedURL: URL
        public let byteCount: Int
        public let pageCount: Int
        public let modifiedDate: Date?
    }

    public static var recoveryDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PDFEditRecovery", isDirectory: true)
    }

    public static func recoveryFileURL(for documentID: UUID) -> URL {
        recoveryDirectory.appendingPathComponent("\(documentID.uuidString).pdf")
    }

    /// Writes a crash-recovery working copy for an active editing session.
    public static func writeRecoveryCopy(_ data: Data, documentID: UUID) {
        let fm = FileManager.default
        try? fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        try? data.write(to: recoveryFileURL(for: documentID), options: .atomic)
    }

    /// Removes the crash-recovery working copy after a successful save or explicit discard.
    public static func clearRecoveryCopy(documentID: UUID) {
        try? FileManager.default.removeItem(at: recoveryFileURL(for: documentID))
    }

    /// Validates that `data` is a readable PDF with at least one page.
    public static func validatePDFData(_ data: Data, password: String? = nil) throws -> Int {
        guard !data.isEmpty else {
            throw PDFiumError.validationFailed("Output file is empty.")
        }
        guard data.starts(with: Array("%PDF-".utf8)) else {
            throw PDFiumError.validationFailed("Missing PDF file header.")
        }

        if PDFiumEngine.isAvailable {
            let count = try PDFiumDocument.pageCount(in: data, password: password)
            guard count > 0 else {
                throw PDFiumError.validationFailed("Exported PDF contains zero pages.")
            }
            return count
        }

        #if canImport(PDFKit)
        guard let doc = PDFDocument(data: data) else {
            throw PDFiumError.validationFailed("PDFKit could not reopen the exported PDF.")
        }
        if doc.isLocked, let password {
            _ = doc.unlock(withPassword: password)
        }
        guard doc.pageCount > 0 else {
            throw PDFiumError.validationFailed("Exported PDF contains zero pages.")
        }
        return doc.pageCount
        #else
        return 1
        #endif
    }

    /// Safely validates and writes `data` to `destinationURL`.
    @discardableResult
    public static func saveValidated(
        data: Data,
        to destinationURL: URL,
        expectedOriginalModifiedDate: Date? = nil,
        password: String? = nil,
        allowOverwrite: Bool = true
    ) throws -> SaveResult {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        // Pre-flight disk space check (2x document size + 4 MB safety buffer)
        let requiredBytes = Int64(data.count) * 2 + 4 * 1024 * 1024
        if let available = availableDiskSpace(at: parentDir), available < requiredBytes {
            throw PDFiumError.insufficientStorage(requiredBytes: requiredBytes, availableBytes: available)
        }

        // Detect external modification before overwriting an existing original
        if allowOverwrite,
           let expectedOriginalModifiedDate,
           fm.fileExists(atPath: destinationURL.path),
           let currentAttrs = try? fm.attributesOfItem(atPath: destinationURL.path),
           let currentDate = currentAttrs[.modificationDate] as? Date,
           abs(currentDate.timeIntervalSince(expectedOriginalModifiedDate)) > 1.0 {
            throw PDFiumError.externalModificationDetected
        }

        // Stage to temporary file in destination directory for atomic swap
        let tempURL = parentDir.appendingPathComponent(".lid-pdf-tmp-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: tempURL) }

        do {
            try data.write(to: tempURL, options: .atomic)
        } catch {
            throw PDFiumError.saveFailed(error.localizedDescription)
        }

        let stagedData = try Data(contentsOf: tempURL)
        let pageCount = try validatePDFData(stagedData, password: password)

        do {
            if fm.fileExists(atPath: destinationURL.path) {
                guard allowOverwrite else {
                    throw PDFiumError.saveFailed("Destination file already exists.")
                }
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
        } catch let error as PDFiumError {
            throw error
        } catch {
            throw PDFiumError.saveFailed(error.localizedDescription)
        }

        let modDate = (try? fm.attributesOfItem(atPath: destinationURL.path)[.modificationDate] as? Date) ?? nil
        return SaveResult(
            savedURL: destinationURL,
            byteCount: stagedData.count,
            pageCount: pageCount,
            modifiedDate: modDate
        )
    }

    private static func availableDiskSpace(at directory: URL) -> Int64? {
        #if os(iOS) || os(macOS)
        if let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: directory.path),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }
}
