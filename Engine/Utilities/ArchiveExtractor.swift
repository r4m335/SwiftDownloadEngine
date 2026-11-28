import Foundation
#if canImport(Compression)
import Compression
#endif

public enum ArchiveExtractorError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedFormat(String)
    case invalidArchive(String)
    case unsafePath(String)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Unsupported archive format: .\(ext)"
        case .invalidArchive(let reason):
            return "Invalid archive: \(reason)"
        case .unsafePath(let path):
            return "Blocked unsafe archive entry path: \(path)"
        case .decompressionFailed(let reason):
            return "Decompression failed: \(reason)"
        }
    }
}

/// Pure-Swift ZIP archive extractor backed by Apple's `Compression` framework (`COMPRESSION_ZLIB`).
/// Supports stored (method 0) and raw-deflated (method 8) entries with path-traversal protection.
public enum ArchiveExtractor {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50

    public static func canExtract(url: URL) -> Bool {
        url.pathExtension.lowercased() == "zip"
    }

    @discardableResult
    public static func extract(archiveURL: URL, to destinationDirectory: URL) throws -> [URL] {
        let ext = archiveURL.pathExtension.lowercased()
        guard ext == "zip" else {
            throw ArchiveExtractorError.unsupportedFormat(ext)
        }
        let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        return try extractZIPData(data, to: destinationDirectory)
    }

    @discardableResult
    public static func extractZIPData(_ data: Data, to destinationDirectory: URL) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let canonicalRoot = destinationDirectory.standardizedFileURL.path

        guard let eocdOffset = findEOCDOffset(in: data) else {
            throw ArchiveExtractorError.invalidArchive("Missing End of Central Directory record.")
        }

        let totalEntries = Int(readUInt16(data, at: eocdOffset + 10))
        let centralDirOffset = Int(readUInt32(data, at: eocdOffset + 16))
        guard centralDirOffset >= 0, centralDirOffset <= data.count else {
            throw ArchiveExtractorError.invalidArchive("Central directory offset out of bounds.")
        }

        var cursor = centralDirOffset
        var extractedURLs: [URL] = []

        for _ in 0..<totalEntries {
            guard cursor + 46 <= data.count,
                  readUInt32(data, at: cursor) == centralDirSignature else {
                throw ArchiveExtractorError.invalidArchive("Invalid central directory header.")
            }

            let compressionMethod = readUInt16(data, at: cursor + 10)
            let compressedSize = Int(readUInt32(data, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(data, at: cursor + 24))
            let nameLength = Int(readUInt16(data, at: cursor + 28))
            let extraLength = Int(readUInt16(data, at: cursor + 30))
            let commentLength = Int(readUInt16(data, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd <= data.count else {
                throw ArchiveExtractorError.invalidArchive("Central directory entry name out of bounds.")
            }
            let entryName = String(data: data[nameStart..<nameEnd], encoding: .utf8) ?? ""
            cursor = nameEnd + extraLength + commentLength

            guard !entryName.isEmpty,
                  !entryName.hasPrefix("/"),
                  !entryName.hasPrefix("\\"),
                  !entryName.split(separator: "/").contains("..") else {
                throw ArchiveExtractorError.unsafePath(entryName)
            }

            let targetURL = destinationDirectory.appendingPathComponent(entryName).standardizedFileURL
            let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
            guard targetURL.path == canonicalRoot || targetURL.path.hasPrefix(rootPrefix) else {
                throw ArchiveExtractorError.unsafePath(entryName)
            }

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard localHeaderOffset + 30 <= data.count,
                  readUInt32(data, at: localHeaderOffset) == localHeaderSignature else {
                throw ArchiveExtractorError.invalidArchive("Invalid local file header for \(entryName).")
            }
            let localNameLen = Int(readUInt16(data, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(data, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadStart >= 0, payloadEnd <= data.count else {
                throw ArchiveExtractorError.invalidArchive("Compressed payload out of bounds for \(entryName).")
            }

            let compressedSlice = data[payloadStart..<payloadEnd]
            let outputData: Data
            switch compressionMethod {
            case 0:
                outputData = Data(compressedSlice)
            case 8:
                outputData = try inflateRawDeflate(Data(compressedSlice), expectedSize: uncompressedSize)
            default:
                throw ArchiveExtractorError.unsupportedFormat("ZIP compression method \(compressionMethod)")
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try outputData.write(to: targetURL, options: .atomic)
            extractedURLs.append(targetURL)
        }

        return extractedURLs
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 {
            return Data()
        }
        #if canImport(Compression)
        let capacity = max(expectedSize, compressed.count * 4, 4096)
        var destination = Data(count: capacity)
        let decodedCount = compressed.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return destination.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    capacity,
                    srcBase,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount > 0 else {
            throw ArchiveExtractorError.decompressionFailed("ZLIB raw deflate returned 0 bytes.")
        }
        destination.count = decodedCount
        return destination
        #else
        throw ArchiveExtractorError.decompressionFailed("Compression framework unavailable on this platform.")
        #endif
    }

    private static func findEOCDOffset(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOffset = max(0, data.count - 65_557)
        for offset in stride(from: data.count - 22, through: minOffset, by: -1) {
            if readUInt32(data, at: offset) == eocdSignature {
                return offset
            }
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
