#if canImport(PDFium)
import Foundation
import PDFium

/// Phase 1 smoke test validating that PDFium initializes, opens a sample PDF,
/// reads page count, extracts text, modifies one text object, saves via
/// `FPDF_SaveAsCopy`, reopens the saved PDF, and releases all native handles.
public enum PDFiumSmokeTest {
    public struct Result: Sendable, Equatable {
        public let pageCount: Int
        public let originalTextPreview: String
        public let modifiedObjectCount: Int
        public let savedByteCount: Int
        public let verifiedAfterReload: Bool
    }

    public enum SmokeTestError: Error, LocalizedError {
        case failedToLoadDocument
        case emptyDocument
        case noEditableTextObjectFound
        case failedToGenerateContent
        case failedToSave
        case failedToReload

        public var errorDescription: String? {
            switch self {
            case .failedToLoadDocument: return "PDFium failed to load the sample PDF."
            case .emptyDocument: return "Sample PDF contains zero pages."
            case .noEditableTextObjectFound: return "No editable text object was found on page 1."
            case .failedToGenerateContent: return "FPDFPage_GenerateContent failed after modifying text."
            case .failedToSave: return "FPDF_SaveAsCopy failed to export the modified PDF."
            case .failedToReload: return "PDFium failed to reopen the saved PDF."
            }
        }
    }

    private final class DataWriteContext {
        var data = Data()
    }

    private static let writeBlockCallback: @convention(c) (
        UnsafeMutablePointer<FPDF_FILEWRITE>?,
        UnsafeRawPointer?,
        UInt
    ) -> Int32 = { writerPtr, buffer, size in
        guard let writerPtr, let buffer else { return 0 }
        let contextPtr = UnsafeRawPointer(writerPtr).advanced(by: MemoryLayout<FPDF_FILEWRITE>.stride)
            .assumingMemoryBound(to: UnsafeMutableRawPointer?.self).pointee
        guard let contextPtr else { return 0 }
        let context = Unmanaged<DataWriteContext>.fromOpaque(contextPtr).takeUnretainedValue()
        context.data.append(buffer.assumingMemoryBound(to: UInt8.self), count: Int(size))
        return 1
    }

    /// Executes the Phase 1 PDFium smoke test completely in-memory on a dedicated serial queue.
    public static func run(on pdfData: Data, replacementText: String = "PDFiumOK") throws -> Result {
        let queue = DispatchQueue(label: "com.swiftdownloadengine.pdfium.smoketest")
        return try queue.sync {
            FPDF_InitLibrary()
            defer { FPDF_DestroyLibrary() }

            let loadedDoc: FPDF_DOCUMENT? = pdfData.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return nil }
                return FPDF_LoadMemDocument(base, Int32(rawBuffer.count), nil)
            }
            guard let doc = loadedDoc else {
                throw SmokeTestError.failedToLoadDocument
            }
            defer { FPDF_CloseDocument(doc) }

            let pageCount = Int(FPDF_GetPageCount(doc))
            guard pageCount > 0 else {
                throw SmokeTestError.emptyDocument
            }

            guard let page = FPDF_LoadPage(doc, 0) else {
                throw SmokeTestError.emptyDocument
            }
            defer { FPDF_ClosePage(page) }

            let originalText = extractPageText(page: page)

            var modifiedCount = 0
            let objectCount = FPDFPage_CountObjects(page)
            for idx in 0..<objectCount {
                guard let obj = FPDFPage_GetObject(page, idx) else { continue }
                if FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_TEXT {
                    let utf16Units = Array(replacementText.utf16) + [0]
                    let ok = utf16Units.withUnsafeBufferPointer { buf in
                        FPDFText_SetText(obj, buf.baseAddress)
                    }
                    if ok != 0 {
                        modifiedCount += 1
                        break
                    }
                }
            }

            guard modifiedCount > 0 else {
                throw SmokeTestError.noEditableTextObjectFound
            }

            guard FPDFPage_GenerateContent(page) != 0 else {
                throw SmokeTestError.failedToGenerateContent
            }

            // Save via FPDF_SaveAsCopy into an in-memory buffer.
            let savedData = try saveDocument(doc)

            // Reopen and verify the exported document.
            let reloadedDoc: FPDF_DOCUMENT? = savedData.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return nil }
                return FPDF_LoadMemDocument(base, Int32(rawBuffer.count), nil)
            }
            guard let verifiedDoc = reloadedDoc else {
                throw SmokeTestError.failedToReload
            }
            defer { FPDF_CloseDocument(verifiedDoc) }

            let reloadedPageCount = Int(FPDF_GetPageCount(verifiedDoc))
            var verified = reloadedPageCount == pageCount
            if verified, let reloadedPage = FPDF_LoadPage(verifiedDoc, 0) {
                defer { FPDF_ClosePage(reloadedPage) }
                let reloadedText = extractPageText(page: reloadedPage)
                verified = reloadedText.contains(replacementText)
            } else {
                verified = false
            }

            return Result(
                pageCount: pageCount,
                originalTextPreview: String(originalText.prefix(120)),
                modifiedObjectCount: modifiedCount,
                savedByteCount: savedData.count,
                verifiedAfterReload: verified
            )
        }
    }

    private static func extractPageText(page: FPDF_PAGE) -> String {
        guard let textPage = FPDFText_LoadPage(page) else { return "" }
        defer { FPDFText_ClosePage(textPage) }

        let count = Int(FPDFText_CountChars(textPage))
        guard count > 0 else { return "" }

        var buffer = [UInt16](repeating: 0, count: count + 1)
        let written = buffer.withUnsafeMutableBufferPointer { ptr in
            FPDFText_GetText(textPage, 0, Int32(count), ptr.baseAddress)
        }
        guard written > 1 else { return "" }
        return String(utf16CodeUnits: buffer, count: Int(written) - 1)
    }

    private static func saveDocument(_ document: FPDF_DOCUMENT) throws -> Data {
        let context = DataWriteContext()
        let contextPointer = Unmanaged.passUnretained(context).toOpaque()
        let totalSize = MemoryLayout<FPDF_FILEWRITE>.stride + MemoryLayout<UnsafeMutableRawPointer?>.stride
        let rawStorage = UnsafeMutableRawPointer.allocate(
            byteCount: totalSize,
            alignment: MemoryLayout<FPDF_FILEWRITE>.alignment
        )
        defer { rawStorage.deallocate() }

        let writerPtr = rawStorage.assumingMemoryBound(to: FPDF_FILEWRITE.self)
        writerPtr.pointee.version = 1
        writerPtr.pointee.WriteBlock = writeBlockCallback
        rawStorage.advanced(by: MemoryLayout<FPDF_FILEWRITE>.stride)
            .storeBytes(of: Optional(contextPointer), as: UnsafeMutableRawPointer?.self)

        guard FPDF_SaveAsCopy(document, writerPtr, 0) != 0, !context.data.isEmpty else {
            throw SmokeTestError.failedToSave
        }
        return context.data
    }
}
#endif
