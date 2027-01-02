import Foundation
import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(PDFium)
import PDFium
#endif

/// PDFium image inspection, insertion, transformation (move/resize/rotate),
/// replacement, deletion, and extraction.
public enum PDFiumImageEditor {
    public static func imageObjects(
        in data: Data,
        pageIndex: Int,
        password: String? = nil
    ) throws -> [PDFImageObjectInfo] {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                let count = Int(FPDFPage_CountObjects(page))
                var results: [PDFImageObjectInfo] = []
                for idx in 0..<count {
                    guard let obj = FPDFPage_GetObject(page, Int32(idx)),
                          FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_IMAGE else {
                        continue
                    }
                    let rect = PDFiumPage.bounds(of: obj)
                    var pxW: UInt32 = 0
                    var pxH: UInt32 = 0
                    FPDFImageObj_GetImagePixelSize(obj, &pxW, &pxH)
                    results.append(PDFImageObjectInfo(
                        id: idx,
                        pageIndex: pageIndex,
                        bounds: rect,
                        pixelWidth: Int(pxW),
                        pixelHeight: Int(pxH)
                    ))
                }
                return results
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Inserts an image (PNG/JPEG data) onto `pageIndex` at the specified PDF rect.
    public static func insertImage(
        in data: Data,
        pageIndex: Int,
        imageData: Data,
        targetRect: PDFRect,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                guard let bitmap = createBitmap(from: imageData) else {
                    throw PDFiumError.imageEditFailed("Could not decode image data into a PDFium bitmap.")
                }
                defer { FPDFBitmap_Destroy(bitmap) }

                guard let imageObj = FPDFPageObj_NewImageObj(doc) else {
                    throw PDFiumError.imageEditFailed("FPDFPageObj_NewImageObj returned nil.")
                }

                guard FPDFImageObj_SetBitmap(nil, 0, imageObj, bitmap) != 0 else {
                    FPDFPageObj_Destroy(imageObj)
                    throw PDFiumError.imageEditFailed("Failed to attach bitmap to image object.")
                }

                let w = max(1.0, targetRect.width)
                let h = max(1.0, targetRect.height)
                FPDFPageObj_Transform(imageObj, w, 0, 0, h, targetRect.left, targetRect.bottom)
                FPDFPage_InsertObject(page, imageObj)

                guard FPDFPage_GenerateContent(page) != 0 else {
                    throw PDFiumError.contentGenerationFailed
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Replaces the bitmap of an existing image object while keeping its current bounds/transform.
    public static func replaceImage(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        newImageData: Data,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                guard let obj = FPDFPage_GetObject(page, Int32(objectIndex)),
                      FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_IMAGE else {
                    throw PDFiumError.objectNotFound(objectIndex)
                }
                guard let bitmap = createBitmap(from: newImageData) else {
                    throw PDFiumError.imageEditFailed("Could not decode replacement image.")
                }
                defer { FPDFBitmap_Destroy(bitmap) }

                guard FPDFImageObj_SetBitmap(nil, 0, obj, bitmap) != 0 else {
                    throw PDFiumError.imageEditFailed("Failed to replace image bitmap.")
                }
                guard FPDFPage_GenerateContent(page) != 0 else {
                    throw PDFiumError.contentGenerationFailed
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Translates, scales, or rotates an existing image object by applying an affine transform.
    public static func transformImage(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        translateX: Double = 0,
        translateY: Double = 0,
        scaleX: Double = 1,
        scaleY: Double = 1,
        rotationDegrees: Double = 0,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                guard let obj = FPDFPage_GetObject(page, Int32(objectIndex)),
                      FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_IMAGE else {
                    throw PDFiumError.objectNotFound(objectIndex)
                }

                let radians = rotationDegrees * .pi / 180.0
                let cosR = cos(radians)
                let sinR = sin(radians)
                let a = scaleX * cosR
                let b = scaleX * sinR
                let c = -scaleY * sinR
                let d = scaleY * cosR

                FPDFPageObj_Transform(obj, a, b, c, d, translateX, translateY)
                guard FPDFPage_GenerateContent(page) != 0 else {
                    throw PDFiumError.contentGenerationFailed
                }
                return try PDFiumDocument.saveDocumentToData(doc)
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    /// Deletes an image object from a page.
    public static func deleteImage(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        password: String? = nil
    ) throws -> Data {
        try PDFiumObjectEditor.deleteObject(
            in: data,
            pageIndex: pageIndex,
            objectIndex: objectIndex,
            password: password
        )
    }

    /// Extracts raw image bytes from an image object (`FPDFImageObj_GetImageDataRaw`).
    public static func extractImageData(
        in data: Data,
        pageIndex: Int,
        objectIndex: Int,
        password: String? = nil
    ) throws -> Data {
        try PDFiumEngine.shared.performSync {
            #if canImport(PDFium)
            return try PDFiumDocument.withDocument(data: data, password: password) { doc in
                let page = try PDFiumPage.loadPage(in: doc, at: pageIndex)
                defer { FPDF_ClosePage(page) }

                guard let obj = FPDFPage_GetObject(page, Int32(objectIndex)),
                      FPDFPageObj_GetType(obj) == FPDF_PAGEOBJ_IMAGE else {
                    throw PDFiumError.objectNotFound(objectIndex)
                }

                let size = FPDFImageObj_GetImageDataRaw(obj, nil, 0)
                guard size > 0 else {
                    throw PDFiumError.imageEditFailed("No extractable raw image bytes found.")
                }
                var bytes = Data(count: Int(size))
                let written = bytes.withUnsafeMutableBytes { raw in
                    FPDFImageObj_GetImageDataRaw(obj, raw.baseAddress, size)
                }
                guard written > 0 else {
                    throw PDFiumError.imageEditFailed("Failed to read image bytes.")
                }
                return bytes.prefix(Int(written))
            }
            #else
            throw PDFiumError.libraryUnavailable
            #endif
        }
    }

    #if canImport(PDFium)
    private static func createBitmap(from imageData: Data) -> FPDF_BITMAP? {
        #if canImport(UIKit)
        guard let cgImage = UIImage(data: imageData)?.cgImage else { return nil }
        #elseif canImport(AppKit)
        guard let nsImage = NSImage(data: imageData),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        #else
        return nil
        #endif

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var bgraPixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &bgraPixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let bitmap = FPDFBitmap_Create(Int32(width), Int32(height), 1) else { return nil }
        guard let dest = FPDFBitmap_GetBuffer(bitmap) else {
            FPDFBitmap_Destroy(bitmap)
            return nil
        }
        let destStride = Int(FPDFBitmap_GetStride(bitmap))
        bgraPixels.withUnsafeBytes { src in
            guard let srcBase = src.baseAddress else { return }
            for row in 0..<height {
                memcpy(
                    dest.advanced(by: row * destStride),
                    srcBase.advanced(by: row * bytesPerRow),
                    bytesPerRow
                )
            }
        }
        return bitmap
    }
    #endif
}
