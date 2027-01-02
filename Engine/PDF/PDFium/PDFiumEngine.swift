import Foundation
#if canImport(PDFium)
import PDFium
#endif

/// Serialized gateway to the PDFium native library.
///
/// PDFium APIs are **not** thread-safe across documents or pages. Every PDFium
/// call across LID must execute on `PDFiumEngine.shared`'s dedicated serial queue.
public final class PDFiumEngine: @unchecked Sendable {
    public static let shared = PDFiumEngine()

    private let serialQueue = DispatchQueue(
        label: "com.swiftdownloadengine.pdfium.serial",
        qos: .userInitiated
    )
    private var isInitialized = false

    /// Indicates whether the native PDFium binary target is linked in this build.
    public static var isAvailable: Bool {
        #if canImport(PDFium)
        return true
        #else
        return false
        #endif
    }

    private init() {}

    /// Executes a synchronous closure on PDFium's dedicated serial queue,
    /// guaranteeing the library is initialized before entry.
    public func performSync<T>(_ work: () throws -> T) throws -> T {
        guard Self.isAvailable else {
            throw PDFiumError.libraryUnavailable
        }
        return try serialQueue.sync {
            ensureInitializedLocked()
            return try work()
        }
    }

    /// Executes an asynchronous operation on PDFium's dedicated serial queue
    /// off the main UI thread.
    public func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        guard Self.isAvailable else {
            throw PDFiumError.libraryUnavailable
        }
        return try await withCheckedThrowingContinuation { continuation in
            serialQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: PDFiumError.libraryUnavailable)
                    return
                }
                self.ensureInitializedLocked()
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Runs a cleanup closure asynchronously on the serial queue (safe from `deinit`).
    func scheduleCleanup(_ cleanup: @escaping @Sendable () -> Void) {
        serialQueue.async(execute: cleanup)
    }

    private func ensureInitializedLocked() {
        #if canImport(PDFium)
        if !isInitialized {
            FPDF_InitLibrary()
            isInitialized = true
        }
        #endif
    }

    deinit {
        #if canImport(PDFium)
        if isInitialized {
            FPDF_DestroyLibrary()
            isInitialized = false
        }
        #endif
    }
}
