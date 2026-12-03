import Foundation
#if canImport(Compression)
import Compression
#endif
#if canImport(Unrar)
import Unrar
#endif

public enum ArchiveOverwritePolicy: Sendable, Equatable {
    case fail
    case skip
    case overwrite
}

public struct ArchiveExtractionLimits: Sendable, Equatable {
    public let maxEntries: Int
    public let maxEntryUncompressedBytes: UInt64
    public let maxTotalUncompressedBytes: UInt64

    public static let `default` = ArchiveExtractionLimits()

    public init(
        maxEntries: Int = 10_000,
        maxEntryUncompressedBytes: UInt64 = 2 * 1024 * 1024 * 1024,
        maxTotalUncompressedBytes: UInt64 = 8 * 1024 * 1024 * 1024
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxEntryUncompressedBytes = max(1, maxEntryUncompressedBytes)
        self.maxTotalUncompressedBytes = max(1, maxTotalUncompressedBytes)
    }
}

public enum ArchiveExtractorError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedFormat(String)
    case invalidArchive(String)
    case unsafePath(String)
    case decompressionFailed(String)
    case crcMismatch(entry: String, expected: UInt32, actual: UInt32)
    case encryptedEntryUnsupported(String)
    case limitExceeded(String)
    case fileAlreadyExists(String)
    case sizeMismatch(entry: String, expected: UInt64, actual: UInt64)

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
        case .crcMismatch(let entry, let expected, let actual):
            return String(format: "CRC-32 mismatch for '%@' (expected 0x%08x, got 0x%08x).", entry, expected, actual)
        case .encryptedEntryUnsupported(let entry):
            return "Encrypted archive entry is not supported: \(entry)"
        case .limitExceeded(let reason):
            return "Archive extraction limit exceeded: \(reason)"
        case .fileAlreadyExists(let entry):
            return "Destination file already exists: \(entry)"
        case .sizeMismatch(let entry, let expected, let actual):
            return "Uncompressed size mismatch for '\(entry)' (expected \(expected) bytes, got \(actual))."
        }
    }
}

/// Pure-Swift ZIP archive extractor backed by Apple's `Compression` framework (`COMPRESSION_ZLIB`).
/// Supports ZIP64, stored (method 0) and raw-deflated (method 8) entries with streaming decompression,
/// CRC-32 verification, encryption detection, entry/size limits, and path-traversal protection.
public enum ArchiveExtractor {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64EOCDSignature: UInt32 = 0x06064b50
    private static let zip64EOCDLocatorSignature: UInt32 = 0x07064b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let zip64ExtraFieldID: UInt16 = 0x0001
    private static let streamBufferSize = 64 * 1024

    public static func canExtract(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "zip" || ext == "rar"
    }

    @discardableResult
    public static func extract(
        archiveURL: URL,
        to destinationDirectory: URL,
        limits: ArchiveExtractionLimits = .default,
        overwritePolicy: ArchiveOverwritePolicy = .fail,
        password: String? = nil
    ) throws -> [URL] {
        let ext = archiveURL.pathExtension.lowercased()
        switch ext {
        case "zip":
            let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
            return try extractZIPData(
                data,
                to: destinationDirectory,
                limits: limits,
                overwritePolicy: overwritePolicy
            )
        case "rar":
            return try extractRAR(
                archiveURL: archiveURL,
                to: destinationDirectory,
                limits: limits,
                overwritePolicy: overwritePolicy,
                password: password
            )
        default:
            throw ArchiveExtractorError.unsupportedFormat(ext)
        }
    }

    @discardableResult
    public static func extractRAR(
        archiveURL: URL,
        to destinationDirectory: URL,
        limits: ArchiveExtractionLimits = .default,
        overwritePolicy: ArchiveOverwritePolicy = .fail,
        password: String? = nil
    ) throws -> [URL] {
        #if canImport(Unrar)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let canonicalRoot = destinationDirectory.standardizedFileURL.path

        let archive: Unrar.Archive
        do {
            archive = try Unrar.Archive(fileURL: archiveURL, password: password)
        } catch {
            throw ArchiveExtractorError.invalidArchive("Failed to open RAR archive: \(error.localizedDescription)")
        }

        let entries: [Unrar.Entry]
        do {
            entries = try archive.entries()
        } catch {
            throw ArchiveExtractorError.invalidArchive("Failed to read RAR entries: \(error.localizedDescription)")
        }

        guard entries.count <= limits.maxEntries else {
            throw ArchiveExtractorError.limitExceeded("Archive has \(entries.count) entries (limit \(limits.maxEntries)).")
        }

        var totalUncompressed: UInt64 = 0
        var extractedURLs: [URL] = []

        for entry in entries {
            let normalizedName = entry.fileName.replacingOccurrences(of: "\\", with: "/")
            let sanitizedComponents = normalizedName
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            if sanitizedComponents.isEmpty || sanitizedComponents.contains("..") || sanitizedComponents.contains(".") || normalizedName.hasPrefix("/") {
                throw ArchiveExtractorError.unsafePath(entry.fileName)
            }

            let targetURL = sanitizedComponents.reduce(destinationDirectory) { partial, component in
                partial.appendingPathComponent(component, isDirectory: entry.directory && component == sanitizedComponents.last)
            }
            let canonicalTarget = targetURL.standardizedFileURL.path
            let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
            guard canonicalTarget == canonicalRoot || canonicalTarget.hasPrefix(rootPrefix) else {
                throw ArchiveExtractorError.unsafePath(entry.fileName)
            }

            if entry.directory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            if entry.encrypted && (password == nil || password?.isEmpty == true) {
                throw ArchiveExtractorError.encryptedEntryUnsupported(entry.fileName)
            }

            guard entry.uncompressedSize <= limits.maxEntryUncompressedBytes else {
                throw ArchiveExtractorError.limitExceeded("Entry '\(entry.fileName)' exceeds single-file limit.")
            }
            let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow && nextTotal <= limits.maxTotalUncompressedBytes else {
                throw ArchiveExtractorError.limitExceeded("Total uncompressed size exceeds limit.")
            }
            totalUncompressed = nextTotal

            if fm.fileExists(atPath: targetURL.path) {
                switch overwritePolicy {
                case .fail:
                    throw ArchiveExtractorError.fileAlreadyExists(entry.fileName)
                case .skip:
                    continue
                case .overwrite:
                    try fm.removeItem(at: targetURL)
                }
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: targetURL.path, contents: nil) else {
                throw ArchiveExtractorError.decompressionFailed("Could not create destination file '\(entry.fileName)'.")
            }

            let handle = try FileHandle(forWritingTo: targetURL)
            var writeError: Error?
            var writtenBytes: UInt64 = 0

            do {
                try archive.extract(entry) { chunk, _ in
                    guard writeError == nil else { return }
                    do {
                        try handle.write(contentsOf: chunk)
                        writtenBytes += UInt64(chunk.count)
                    } catch {
                        writeError = error
                    }
                }
            } catch {
                tryLogged({ try handle.close() })
                tryLogged({ try fm.removeItem(at: targetURL) })
                throw ArchiveExtractorError.decompressionFailed("Failed to extract '\(entry.fileName)': \(error.localizedDescription)")
            }

            try handle.close()
            if let writeError {
                tryLogged({ try fm.removeItem(at: targetURL) })
                throw ArchiveExtractorError.decompressionFailed(writeError.localizedDescription)
            }
            if writtenBytes != entry.uncompressedSize {
                tryLogged({ try fm.removeItem(at: targetURL) })
                throw ArchiveExtractorError.sizeMismatch(entry: entry.fileName, expected: entry.uncompressedSize, actual: writtenBytes)
            }

            extractedURLs.append(targetURL)
        }

        return extractedURLs
        #else
        throw ArchiveExtractorError.unsupportedFormat("rar")
        #endif
    }

    @discardableResult
    public static func extractZIPData(
        _ data: Data,
        to destinationDirectory: URL,
        limits: ArchiveExtractionLimits = .default,
        overwritePolicy: ArchiveOverwritePolicy = .fail
    ) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let canonicalRoot = destinationDirectory.standardizedFileURL.path

        guard let eocdOffset = findEOCDOffset(in: data) else {
            throw ArchiveExtractorError.invalidArchive("Missing End of Central Directory record.")
        }

        let (totalEntries, centralDirOffsetU64) = try resolveCentralDirectoryBounds(data: data, eocdOffset: eocdOffset)
        guard totalEntries <= UInt64(limits.maxEntries) else {
            throw ArchiveExtractorError.limitExceeded("Archive has \(totalEntries) entries (limit \(limits.maxEntries)).")
        }
        guard centralDirOffsetU64 <= UInt64(data.count) else {
            throw ArchiveExtractorError.invalidArchive("Central directory offset out of bounds.")
        }

        var cursor = Int(centralDirOffsetU64)
        var extractedURLs: [URL] = []
        var totalUncompressedBytes: UInt64 = 0

        for _ in 0..<Int(totalEntries) {
            guard cursor + 46 <= data.count,
                  readUInt32(data, at: cursor) == centralDirSignature else {
                throw ArchiveExtractorError.invalidArchive("Invalid central directory header.")
            }

            let flags = readUInt16(data, at: cursor + 8)
            let compressionMethod = readUInt16(data, at: cursor + 10)
            let expectedCRC32 = readUInt32(data, at: cursor + 16)
            let compressedSize32 = readUInt32(data, at: cursor + 20)
            let uncompressedSize32 = readUInt32(data, at: cursor + 24)
            let nameLength = Int(readUInt16(data, at: cursor + 28))
            let extraLength = Int(readUInt16(data, at: cursor + 30))
            let commentLength = Int(readUInt16(data, at: cursor + 32))
            let localHeaderOffset32 = readUInt32(data, at: cursor + 42)

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLength
            let extraEnd = nameEnd + extraLength
            let nextCursor = extraEnd + commentLength
            guard nextCursor <= data.count else {
                throw ArchiveExtractorError.invalidArchive("Central directory entry out of bounds.")
            }
            let entryName = String(data: data[nameStart..<nameEnd], encoding: .utf8) ?? ""
            let extraSlice = data[nameEnd..<extraEnd]
            cursor = nextCursor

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

            let (compressedSizeU64, uncompressedSizeU64, localHeaderOffsetU64) = try resolveZIP64EntrySizes(
                extraData: extraSlice,
                compressed32: compressedSize32,
                uncompressed32: uncompressedSize32,
                localOffset32: localHeaderOffset32,
                entryName: entryName
            )

            guard uncompressedSizeU64 <= limits.maxEntryUncompressedBytes else {
                throw ArchiveExtractorError.limitExceeded("Entry '\(entryName)' declares \(uncompressedSizeU64) bytes (limit \(limits.maxEntryUncompressedBytes)).")
            }
            guard totalUncompressedBytes <= limits.maxTotalUncompressedBytes - uncompressedSizeU64 else {
                throw ArchiveExtractorError.limitExceeded("Total uncompressed size exceeds limit of \(limits.maxTotalUncompressedBytes) bytes.")
            }
            guard localHeaderOffsetU64 <= UInt64(data.count),
                  Int(localHeaderOffsetU64) + 30 <= data.count,
                  readUInt32(data, at: Int(localHeaderOffsetU64)) == localHeaderSignature else {
                throw ArchiveExtractorError.invalidArchive("Invalid local file header for \(entryName).")
            }

            let localOffset = Int(localHeaderOffsetU64)
            let localFlags = readUInt16(data, at: localOffset + 6)
            if (flags & 0x0001) != 0 || (localFlags & 0x0001) != 0 || compressionMethod == 99 {
                throw ArchiveExtractorError.encryptedEntryUnsupported(entryName)
            }

            let localNameLen = Int(readUInt16(data, at: localOffset + 26))
            let localExtraLen = Int(readUInt16(data, at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            guard compressedSizeU64 <= UInt64(data.count - payloadStart) else {
                throw ArchiveExtractorError.invalidArchive("Compressed payload out of bounds for \(entryName).")
            }
            let payloadEnd = payloadStart + Int(compressedSizeU64)
            let compressedSlice = data[payloadStart..<payloadEnd]

            if fm.fileExists(atPath: targetURL.path) {
                switch overwritePolicy {
                case .fail:
                    throw ArchiveExtractorError.fileAlreadyExists(entryName)
                case .skip:
                    continue
                case .overwrite:
                    break
                }
            }

            let parentDir = targetURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

            let tempURL = parentDir.appendingPathComponent(".extract-\(UUID().uuidString).tmp")
            defer {
                if fm.fileExists(atPath: tempURL.path) {
                    do {
                        try fm.removeItem(at: tempURL)
                    } catch {
                        PipelineLogger.shared.log(
                            stage: .persistence,
                            message: "[ArchiveExtractor] Failed to remove temp file \(tempURL.path): \(error.localizedDescription)"
                        )
                    }
                }
            }

            let (actualBytes, actualCRC32) = try extractEntryToFile(
                compressedSlice: compressedSlice,
                compressionMethod: compressionMethod,
                expectedUncompressedSize: uncompressedSizeU64,
                maxEntryBytes: min(limits.maxEntryUncompressedBytes, limits.maxTotalUncompressedBytes - totalUncompressedBytes),
                entryName: entryName,
                tempURL: tempURL,
                fileManager: fm
            )

            guard actualBytes == uncompressedSizeU64 else {
                throw ArchiveExtractorError.sizeMismatch(entry: entryName, expected: uncompressedSizeU64, actual: actualBytes)
            }
            guard actualCRC32 == expectedCRC32 else {
                throw ArchiveExtractorError.crcMismatch(entry: entryName, expected: expectedCRC32, actual: actualCRC32)
            }

            if fm.fileExists(atPath: targetURL.path) {
                try fm.removeItem(at: targetURL)
            }
            try fm.moveItem(at: tempURL, to: targetURL)
            totalUncompressedBytes += actualBytes
            extractedURLs.append(targetURL)
        }

        return extractedURLs
    }

    private static func extractEntryToFile(
        compressedSlice: Data.SubSequence,
        compressionMethod: UInt16,
        expectedUncompressedSize: UInt64,
        maxEntryBytes: UInt64,
        entryName: String,
        tempURL: URL,
        fileManager fm: FileManager
    ) throws -> (bytesWritten: UInt64, crc32: UInt32) {
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw ArchiveExtractorError.invalidArchive("Unable to create temporary file for \(entryName).")
        }
        let handle = try FileHandle(forWritingTo: tempURL)
        defer {
            do {
                try handle.close()
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[ArchiveExtractor] Failed to close file handle for \(entryName): \(error.localizedDescription)"
                )
            }
        }

        switch compressionMethod {
        case 0:
            guard UInt64(compressedSlice.count) == expectedUncompressedSize else {
                throw ArchiveExtractorError.sizeMismatch(
                    entry: entryName,
                    expected: expectedUncompressedSize,
                    actual: UInt64(compressedSlice.count)
                )
            }
            var crc: UInt32 = 0xFFFFFFFF
            var offset = compressedSlice.startIndex
            while offset < compressedSlice.endIndex {
                let end = compressedSlice.index(offset, offsetBy: streamBufferSize, limitedBy: compressedSlice.endIndex) ?? compressedSlice.endIndex
                let chunk = compressedSlice[offset..<end]
                crc = updateCRC32(crc, bytes: chunk)
                handle.write(Data(chunk))
                offset = end
            }
            return (UInt64(compressedSlice.count), crc ^ 0xFFFFFFFF)

        case 8:
            #if canImport(Compression)
            if compressedSlice.isEmpty && expectedUncompressedSize == 0 {
                return (0, 0)
            }
            return try streamInflateRawDeflate(
                compressedSlice,
                maxEntryBytes: maxEntryBytes,
                entryName: entryName,
                handle: handle
            )
            #else
            throw ArchiveExtractorError.decompressionFailed("Compression framework unavailable on this platform.")
            #endif

        default:
            throw ArchiveExtractorError.unsupportedFormat("ZIP compression method \(compressionMethod)")
        }
    }

    #if canImport(Compression)
    private static func streamInflateRawDeflate(
        _ compressed: Data.SubSequence,
        maxEntryBytes: UInt64,
        entryName: String,
        handle: FileHandle
    ) throws -> (bytesWritten: UInt64, crc32: UInt32) {
        var dummySrc: UInt8 = 0
        var dummyDst: UInt8 = 0
        var stream = compression_stream(
            dst_ptr: &dummyDst,
            dst_size: 0,
            src_ptr: &dummySrc,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw ArchiveExtractorError.decompressionFailed("Failed to initialize ZLIB stream.")
        }
        defer { compression_stream_destroy(&stream) }

        var dstBuffer = [UInt8](repeating: 0, count: streamBufferSize)
        var totalWritten: UInt64 = 0
        var crc: UInt32 = 0xFFFFFFFF
        var reachedEnd = false

        try compressed.withUnsafeBytes { rawSrc in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                throw ArchiveExtractorError.decompressionFailed("Empty compressed buffer for \(entryName).")
            }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count

            while true {
                let status: compression_status = dstBuffer.withUnsafeMutableBufferPointer { dstPtr in
                    stream.dst_ptr = dstPtr.baseAddress!
                    stream.dst_size = streamBufferSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }

                let produced = streamBufferSize - stream.dst_size
                if produced > 0 {
                    if UInt64(produced) > maxEntryBytes - totalWritten {
                        throw ArchiveExtractorError.limitExceeded("Entry '\(entryName)' exceeded max uncompressed size of \(maxEntryBytes) bytes.")
                    }
                    let chunk = Data(bytes: dstBuffer, count: produced)
                    crc = updateCRC32(crc, bytes: chunk)
                    handle.write(chunk)
                    totalWritten += UInt64(produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    reachedEnd = true
                    return
                case COMPRESSION_STATUS_ERROR:
                    throw ArchiveExtractorError.decompressionFailed("Corrupt deflate stream for '\(entryName)'.")
                default:
                    throw ArchiveExtractorError.decompressionFailed("Unexpected compression status for '\(entryName)'.")
                }
            }
        }

        guard reachedEnd else {
            throw ArchiveExtractorError.decompressionFailed("Truncated deflate stream for '\(entryName)'.")
        }
        return (totalWritten, crc ^ 0xFFFFFFFF)
    }
    #endif

    private static func resolveCentralDirectoryBounds(data: Data, eocdOffset: Int) throws -> (totalEntries: UInt64, centralDirOffset: UInt64) {
        let entries16 = readUInt16(data, at: eocdOffset + 10)
        let offset32 = readUInt32(data, at: eocdOffset + 16)
        guard entries16 == 0xFFFF || offset32 == 0xFFFFFFFF else {
            return (UInt64(entries16), UInt64(offset32))
        }

        guard eocdOffset >= 20 else {
            throw ArchiveExtractorError.invalidArchive("Missing ZIP64 End of Central Directory locator.")
        }
        let locatorOffset = eocdOffset - 20
        guard readUInt32(data, at: locatorOffset) == zip64EOCDLocatorSignature else {
            throw ArchiveExtractorError.invalidArchive("Invalid ZIP64 End of Central Directory locator signature.")
        }
        let zip64EOCDOffset = readUInt64(data, at: locatorOffset + 8)
        guard zip64EOCDOffset <= UInt64(data.count),
              Int(zip64EOCDOffset) + 56 <= data.count,
              readUInt32(data, at: Int(zip64EOCDOffset)) == zip64EOCDSignature else {
            throw ArchiveExtractorError.invalidArchive("Invalid ZIP64 End of Central Directory record.")
        }
        let base = Int(zip64EOCDOffset)
        let totalEntries64 = readUInt64(data, at: base + 32)
        let centralDirOffset64 = readUInt64(data, at: base + 48)
        return (totalEntries64, centralDirOffset64)
    }

    private static func resolveZIP64EntrySizes(
        extraData: Data.SubSequence,
        compressed32: UInt32,
        uncompressed32: UInt32,
        localOffset32: UInt32,
        entryName: String
    ) throws -> (compressed: UInt64, uncompressed: UInt64, localOffset: UInt64) {
        var compressed = UInt64(compressed32)
        var uncompressed = UInt64(uncompressed32)
        var localOffset = UInt64(localOffset32)

        guard compressed32 == 0xFFFFFFFF || uncompressed32 == 0xFFFFFFFF || localOffset32 == 0xFFFFFFFF else {
            return (compressed, uncompressed, localOffset)
        }

        var idx = extraData.startIndex
        while idx + 4 <= extraData.endIndex {
            let headerID = UInt16(extraData[idx]) | (UInt16(extraData[idx + 1]) << 8)
            let dataSize = Int(UInt16(extraData[idx + 2]) | (UInt16(extraData[idx + 3]) << 8))
            let fieldStart = idx + 4
            let fieldEnd = fieldStart + dataSize
            guard fieldEnd <= extraData.endIndex else {
                throw ArchiveExtractorError.invalidArchive("Corrupt extra field for \(entryName).")
            }
            if headerID == zip64ExtraFieldID {
                var pos = fieldStart
                if uncompressed32 == 0xFFFFFFFF {
                    guard pos + 8 <= fieldEnd else { throw ArchiveExtractorError.invalidArchive("Truncated ZIP64 uncompressed size for \(entryName).") }
                    uncompressed = readUInt64(extraData, at: pos)
                    pos += 8
                }
                if compressed32 == 0xFFFFFFFF {
                    guard pos + 8 <= fieldEnd else { throw ArchiveExtractorError.invalidArchive("Truncated ZIP64 compressed size for \(entryName).") }
                    compressed = readUInt64(extraData, at: pos)
                    pos += 8
                }
                if localOffset32 == 0xFFFFFFFF {
                    guard pos + 8 <= fieldEnd else { throw ArchiveExtractorError.invalidArchive("Truncated ZIP64 local offset for \(entryName).") }
                    localOffset = readUInt64(extraData, at: pos)
                    pos += 8
                }
                return (compressed, uncompressed, localOffset)
            }
            idx = fieldEnd
        }

        throw ArchiveExtractorError.invalidArchive("Missing ZIP64 extended information extra field for \(entryName).")
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    public static func crc32(of data: Data) -> UInt32 {
        updateCRC32(0xFFFFFFFF, bytes: data) ^ 0xFFFFFFFF
    }

    private static func updateCRC32<S: Sequence>(_ crc: UInt32, bytes: S) -> UInt32 where S.Element == UInt8 {
        var current = crc
        for byte in bytes {
            let index = Int((current ^ UInt32(byte)) & 0xFF)
            current = crc32Table[index] ^ (current >> 8)
        }
        return current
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

    private static func readUInt64<C: Collection>(_ data: C, at offset: C.Index) -> UInt64 where C.Element == UInt8 {
        var result: UInt64 = 0
        var idx = offset
        for shift in stride(from: 0, to: 64, by: 8) {
            result |= UInt64(data[idx]) << shift
            idx = data.index(after: idx)
        }
        return result
    }

    // MARK: - Archive Creation (.zip & .tar.gz)

    public enum CreationFormat: String, CaseIterable, Sendable {
        case zip
        case tarGz = "tar.gz"

        public var fileExtension: String { rawValue }
    }

    /// Creates a compressed archive (`.zip` or `.tar.gz`) from a source file or folder.
    @discardableResult
    public static func createArchive(
        from sourceURL: URL,
        to destinationURL: URL,
        format: CreationFormat
    ) throws -> URL {
        switch format {
        case .zip:
            return try createZIP(from: sourceURL, to: destinationURL)
        case .tarGz:
            return try createTarGz(from: sourceURL, to: destinationURL)
        }
    }

    /// Creates a standard ZIP archive (Deflate/Store) from a file or directory.
    @discardableResult
    public static func createZIP(from sourceURL: URL, to destinationURL: URL) throws -> URL {
        let entries = try collectSourceEntries(from: sourceURL)
        var archiveData = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for entry in entries {
            let nameData = Data(entry.relativePath.utf8)
            let fileData = entry.isDirectory ? Data() : (try Data(contentsOf: entry.url, options: .mappedIfSafe))
            let crc = entry.isDirectory ? UInt32(0) : crc32(of: fileData)
            let uncompressedSize = UInt32(clamping: fileData.count)

            var method: UInt16 = 0
            var payload = fileData
            if !entry.isDirectory, !fileData.isEmpty, let deflated = deflateRaw(fileData), deflated.count < fileData.count {
                method = 8
                payload = deflated
            }
            let compressedSize = UInt32(clamping: payload.count)
            let localHeaderOffset = UInt32(clamping: archiveData.count)

            // Local file header (30 bytes + name)
            appendUInt32(&archiveData, localHeaderSignature)
            appendUInt16(&archiveData, 20) // version needed
            appendUInt16(&archiveData, 0x0800) // UTF-8 filename flag
            appendUInt16(&archiveData, method)
            appendUInt16(&archiveData, 0) // mod time
            appendUInt16(&archiveData, 0x5421) // mod date
            appendUInt32(&archiveData, crc)
            appendUInt32(&archiveData, compressedSize)
            appendUInt32(&archiveData, uncompressedSize)
            appendUInt16(&archiveData, UInt16(clamping: nameData.count))
            appendUInt16(&archiveData, 0) // extra len
            archiveData.append(nameData)
            archiveData.append(payload)

            // Central directory header (46 bytes + name)
            appendUInt32(&centralDirectory, centralDirSignature)
            appendUInt16(&centralDirectory, 20) // version made by
            appendUInt16(&centralDirectory, 20) // version needed
            appendUInt16(&centralDirectory, 0x0800) // UTF-8 flag
            appendUInt16(&centralDirectory, method)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0x5421)
            appendUInt32(&centralDirectory, crc)
            appendUInt32(&centralDirectory, compressedSize)
            appendUInt32(&centralDirectory, uncompressedSize)
            appendUInt16(&centralDirectory, UInt16(clamping: nameData.count))
            appendUInt16(&centralDirectory, 0) // extra
            appendUInt16(&centralDirectory, 0) // comment
            appendUInt16(&centralDirectory, 0) // disk start
            appendUInt16(&centralDirectory, 0) // internal attrs
            appendUInt32(&centralDirectory, entry.isDirectory ? 0x10 : 0) // external attrs
            appendUInt32(&centralDirectory, localHeaderOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let centralDirOffset = UInt32(clamping: archiveData.count)
        let centralDirSize = UInt32(clamping: centralDirectory.count)
        archiveData.append(centralDirectory)

        // End of central directory (22 bytes)
        appendUInt32(&archiveData, eocdSignature)
        appendUInt16(&archiveData, 0)
        appendUInt16(&archiveData, 0)
        appendUInt16(&archiveData, entryCount)
        appendUInt16(&archiveData, entryCount)
        appendUInt32(&archiveData, centralDirSize)
        appendUInt32(&archiveData, centralDirOffset)
        appendUInt16(&archiveData, 0)

        try archiveData.write(to: destinationURL, options: .atomic)
        return destinationURL
    }

    /// Creates a gzipped TAR (`.tar.gz`) archive from a file or directory.
    @discardableResult
    public static func createTarGz(from sourceURL: URL, to destinationURL: URL) throws -> URL {
        let entries = try collectSourceEntries(from: sourceURL)
        var tarData = Data()

        for entry in entries {
            let fileData = entry.isDirectory ? Data() : (try Data(contentsOf: entry.url, options: .mappedIfSafe))
            var header = Data(count: 512)
            let nameBytes = Array(entry.relativePath.utf8.prefix(100))
            header.replaceSubrange(0..<nameBytes.count, with: nameBytes)

            let modeString = entry.isDirectory ? "0000755\0" : "0000644\0"
            header.replaceSubrange(100..<108, with: Data(modeString.utf8))
            header.replaceSubrange(108..<116, with: Data("0000000\0".utf8))
            header.replaceSubrange(116..<124, with: Data("0000000\0".utf8))

            let sizeOctal = String(format: "%011o\0", fileData.count)
            header.replaceSubrange(124..<136, with: Data(sizeOctal.utf8))
            let mtimeOctal = String(format: "%011o\0", Int(Date().timeIntervalSince1970))
            header.replaceSubrange(136..<148, with: Data(mtimeOctal.utf8))

            // Checksum field filled with spaces initially
            header.replaceSubrange(148..<156, with: Data(repeating: 0x20, count: 8))
            header[156] = entry.isDirectory ? UInt8(ascii: "5") : UInt8(ascii: "0")
            header.replaceSubrange(257..<263, with: Data("ustar\0".utf8))
            header.replaceSubrange(263..<265, with: Data("00".utf8))

            let checksum = header.reduce(0) { $0 + Int($1) }
            let checksumOctal = String(format: "%06o\0 ", checksum)
            header.replaceSubrange(148..<156, with: Data(checksumOctal.utf8))

            tarData.append(header)
            if !fileData.isEmpty {
                tarData.append(fileData)
                let remainder = fileData.count % 512
                if remainder != 0 {
                    tarData.append(Data(count: 512 - remainder))
                }
            }
        }
        // Two 512-byte zero blocks mark end of TAR archive
        tarData.append(Data(count: 1024))

        guard let deflated = deflateRaw(tarData) else {
            throw ArchiveExtractorError.decompressionFailed("Failed to gzip-compress TAR stream.")
        }

        // Wrap raw deflate in gzip header + CRC32 + ISIZE trailer
        var gzipData = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        gzipData.append(deflated)
        appendUInt32(&gzipData, crc32(of: tarData))
        appendUInt32(&gzipData, UInt32(truncatingIfNeeded: tarData.count))

        try gzipData.write(to: destinationURL, options: .atomic)
        return destinationURL
    }

    private struct SourceArchiveEntry {
        let url: URL
        let relativePath: String
        let isDirectory: Bool
    }

    private static func collectSourceEntries(from sourceURL: URL) throws -> [SourceArchiveEntry] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw ArchiveExtractorError.invalidArchive("Source path does not exist: \(sourceURL.lastPathComponent)")
        }
        if !isDir.boolValue {
            return [SourceArchiveEntry(url: sourceURL, relativePath: sourceURL.lastPathComponent, isDirectory: false)]
        }

        let rootName = sourceURL.lastPathComponent
        var entries: [SourceArchiveEntry] = [
            SourceArchiveEntry(url: sourceURL, relativePath: rootName + "/", isDirectory: true)
        ]
        if let enumerator = fm.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let basePath = sourceURL.standardizedFileURL.path
            for case let itemURL as URL in enumerator {
                let itemPath = itemURL.standardizedFileURL.path
                let rel = String(itemPath.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !rel.isEmpty else { continue }
                let itemIsDir = (tryLogged({ try itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory })) ?? false
                let fullRel = itemIsDir ? "\(rootName)/\(rel)/" : "\(rootName)/\(rel)"
                entries.append(SourceArchiveEntry(url: itemURL, relativePath: fullRel, isDirectory: itemIsDir))
            }
        }
        return entries
    }

    private static func deflateRaw(_ input: Data) -> Data? {
        #if canImport(Compression)
        guard !input.isEmpty else { return Data() }
        let capacity = max(64, input.count + 512)
        var output = Data(count: capacity)
        let compressedSize: Int = input.withUnsafeBytes { srcRaw in
            guard let srcPtr = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return output.withUnsafeMutableBytes { dstRaw in
                guard let dstPtr = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_encode_buffer(dstPtr, capacity, srcPtr, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard compressedSize > 0 else { return nil }
        output.count = compressedSize
        return output
        #else
        return nil
        #endif
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
