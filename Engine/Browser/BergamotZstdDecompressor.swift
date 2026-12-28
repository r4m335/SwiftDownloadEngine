import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(libzstd)
import libzstd
#endif

/// Streaming Zstandard (`.zst`) decompressor and SHA-256 verifier for Mozilla translation model attachments.
public enum BergamotZstdDecompressor {
    /// Zstandard frame magic number: `0x28 0xB5 0x2F 0xFD` (little-endian `0xFD2FB528`).
    public static let magicBytes: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    /// Verifies that the file at `url` begins with the 4-byte Zstandard frame magic header.
    public static func hasZstdMagic(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
        return Array(header) == magicBytes
    }

    /// Computes a lowercase hex SHA-256 digest by streaming the file from disk.
    public static func sha256Hex(of url: URL) throws -> String {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        throw BrowserTranslationError.engineUnavailable
        #endif
    }

    /// Verifies the SHA-256 digest of `url` against `expectedHex` (case-insensitive).
    public static func verifySHA256(of url: URL, expectedHex: String) throws {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedExpected.isEmpty else {
            throw BrowserTranslationError.invalidResponse
        }
        let actual = try sha256Hex(of: url)
        guard actual == normalizedExpected else {
            throw BrowserTranslationError.invalidResponse
        }
    }

    /// Streams Zstandard decompression from `sourceURL` to `destinationURL`.
    /// Rejects non-Zstd headers, corrupted payloads, and truncated frames, removing any partial output.
    public static func decompressFile(from sourceURL: URL, to destinationURL: URL) throws {
        guard hasZstdMagic(at: sourceURL) else {
            throw BrowserTranslationError.invalidResponse
        }

        #if canImport(libzstd)
        guard let dstream = ZSTD_createDStream() else {
            throw BrowserTranslationError.engineFailed("Unable to allocate Zstandard decompressor.")
        }
        defer { ZSTD_freeDStream(dstream) }

        let initResult = ZSTD_initDStream(dstream)
        if ZSTD_isError(initResult) != 0 {
            throw BrowserTranslationError.engineFailed("ZSTD_initDStream failed.")
        }

        let inputHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inputHandle.close() }

        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        guard let outputHandle = try? FileHandle(forWritingTo: destinationURL) else {
            throw BrowserTranslationError.engineFailed("Unable to create decompressed model file.")
        }
        var succeeded = false
        defer {
            try? outputHandle.close()
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let inChunkSize = max(Int(ZSTD_DStreamInSize()), 64 * 1024)
        let outChunkSize = max(Int(ZSTD_DStreamOutSize()), 64 * 1024)
        var outBuffer = [UInt8](repeating: 0, count: outChunkSize)
        var lastReturn: Int = 1

        while true {
            try Task.checkCancellation()
            let inputData = try inputHandle.read(upToCount: inChunkSize) ?? Data()
            if inputData.isEmpty { break }

            try inputData.withUnsafeBytes { rawIn in
                var inBuf = ZSTD_inBuffer(src: rawIn.baseAddress, size: inputData.count, pos: 0)
                while inBuf.pos < inBuf.size {
                    try Task.checkCancellation()
                    let stepResult: Int = outBuffer.withUnsafeMutableBytes { rawOut in
                        var outBuf = ZSTD_outBuffer(dst: rawOut.baseAddress, size: outChunkSize, pos: 0)
                        let ret = ZSTD_decompressStream(dstream, &outBuf, &inBuf)
                        if outBuf.pos > 0 && ZSTD_isError(ret) == 0 {
                            outputHandle.write(Data(bytes: rawOut.baseAddress!, count: outBuf.pos))
                        }
                        return ret
                    }
                    if ZSTD_isError(stepResult) != 0 {
                        let msg = ZSTD_getErrorName(stepResult).map { String(cString: $0) } ?? "corrupt zstd stream"
                        throw BrowserTranslationError.engineFailed("Zstandard decompression failed: \(msg)")
                    }
                    lastReturn = stepResult
                }
            }
        }

        // ZSTD_decompressStream returns 0 strictly at the end of a complete frame.
        guard lastReturn == 0 else {
            throw BrowserTranslationError.invalidResponse
        }
        succeeded = true
        #else
        throw BrowserTranslationError.engineUnavailable
        #endif
    }
}
