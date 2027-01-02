import Foundation
#if canImport(PDFium)
import PDFium
#endif

/// Represents an open PDFium document backed by a `Data` buffer or new blank document.
///
/// All operations execute inside `PDFiumEngine.shared`'s serial queue.
/// Native `FPDF_DOCUMENT` handles never escape this scope.
public enum PDFiumDocument {
    #if canImport(PDFium)
    private final class DataWriteContext {
        var data = Data()
    }

    private static let writeBlockCallback: @convention(c) (
        UnsafeMutablePointer<FPDF_FILEWRITE>?,
        UnsafeRawPointer?,
        UInt
    ) -> Int32 = { writerPtr, buffer, size in
        guard let writerPtr, let buffer else { return 0 }
        let contextPtr = UnsafeRawPointer(writerPtr)
            .advanced(by: MemoryLayout<FPDF_FILEWRITE>.stride)
            .assumingMemoryBound(to: UnsafeMutableRawPointer?.self)
            .pointee
        guard let contextPtr else { return 0 }
        let context = Unmanaged<DataWriteContext>.fromOpaque(contextPtr).takeUnretainedValue()
        context.data.append(buffer.assumingMemoryBound(to: UInt8.self), count: Int(size))
        return 1
    }

    /// Loads a document from `data`, executes `body` on the serial queue, and closes deterministically.
    static func withDocument<T>(
        data: Data,
        password: String? = nil,
        body: (FPDF_DOCUMENT) throws -> T
    ) throws -> T {
        let doc: FPDF_DOCUMENT? = data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return nil }
            if let password, !password.isEmpty {
                return password.withCString { cPwd in
                    FPDF_LoadMemDocument(base, Int32(rawBuffer.count), cPwd)
                }
            }
            return FPDF_LoadMemDocument(base, Int32(rawBuffer.count), nil)
        }

        guard let doc else {
            let errCode = FPDF_GetLastError()
            if errCode == FPDF_ERR_PASSWORD {
                throw PDFiumError.passwordRequired
            }
            throw PDFiumError.documentLoadFailed(reason: "PDFium error code \(errCode)")
        }
        defer { FPDF_CloseDocument(doc) }
        return try body(doc)
    }

    /// Creates a brand new blank PDF document, executes `body`, and closes deterministically.
    static func withNewDocument<T>(body: (FPDF_DOCUMENT) throws -> T) throws -> T {
        guard let doc = FPDF_CreateNewDocument() else {
            throw PDFiumError.documentLoadFailed(reason: "FPDF_CreateNewDocument returned nil")
        }
        defer { FPDF_CloseDocument(doc) }
        return try body(doc)
    }

    /// Saves a `FPDF_DOCUMENT` into a `Data` buffer via `FPDF_SaveAsCopy`.
    static func saveDocumentToData(_ document: FPDF_DOCUMENT, flags: FPDF_DWORD = 0) throws -> Data {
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

        guard FPDF_SaveAsCopy(document, writerPtr, flags) != 0, !context.data.isEmpty else {
            throw PDFiumError.saveFailed("FPDF_SaveAsCopy returned failure.")
        }
        return context.data
    }

    /// Reads the document's permission bitmask (`0xFFFFFFFF` if unrestricted).
    static func permissions(of document: FPDF_DOCUMENT) -> UInt {
        UInt(FPDF_GetDocPermissions(document))
    }

    /// Returns `true` if the document contains any digital signature objects.
    static func hasDigitalSignatures(in document: FPDF_DOCUMENT) -> Bool {
        FPDF_GetSignatureCount(document) > 0
    }
    #endif

    // MARK: - High-Level Public API

    public static func pageCount(in data: Data, password: String? = nil) throws -> Int {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try withDocument(data: data, password: password) { doc in
                Int(FPDF_GetPageCount(doc))
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    public static func containsDigitalSignatures(in data: Data, password: String? = nil) throws -> Bool {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try withDocument(data: data, password: password) { doc in
                hasDigitalSignatures(in: doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    public static func pageSize(in data: Data, pageIndex: Int, password: String? = nil) throws -> CGSize {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try withDocument(data: data, password: password) { doc in
                let count = Int(FPDF_GetPageCount(doc))
                guard pageIndex >= 0, pageIndex < count else {
                    throw PDFiumError.invalidPageIndex(pageIndex)
                }
                guard let page = FPDF_LoadPage(doc, Int32(pageIndex)) else {
                    throw PDFiumError.invalidPageIndex(pageIndex)
                }
                defer { FPDF_ClosePage(page) }
                return CGSize(
                    width: Double(FPDF_GetPageWidthF(page)),
                    height: Double(FPDF_GetPageHeightF(page))
                )
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Creates a blank PDF with the requested number of pages (default US Letter `612 x 792`).
    public static func createBlankPDF(
        pageCount: Int = 1,
        width: Double = 612,
        height: Double = 792
    ) throws -> Data {
        let clampedCount = max(1, pageCount)
        return try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try withNewDocument { doc in
                for index in 0..<clampedCount {
                    guard let page = FPDFPage_New(doc, Int32(index), width, height) else {
                        throw PDFiumError.documentLoadFailed(reason: "Failed to create blank page \(index + 1).")
                    }
                    FPDFPage_GenerateContent(page)
                    FPDF_ClosePage(page)
                }
                return try saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }
}
