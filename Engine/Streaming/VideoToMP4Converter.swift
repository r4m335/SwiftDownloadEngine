import Foundation
#if canImport(Libavformat) && canImport(Libavcodec) && canImport(Libavutil)
import Libavformat
import Libavcodec
import Libavutil
#endif

/// Converts `.ts` and other AVFoundation-unsupported video containers (`.mkv`, `.avi`, `.flv`,
/// `.webm`, `.wmv`, `.vob`, `.ogv`, `.m2ts`, etc.) to `.mp4` after download completes.
public enum VideoToMP4Converter: Sendable {
    /// Video container extensions that AVFoundation does not natively support and should be converted to `.mp4`.
    public static let unsupportedAVFoundationVideoExtensions: Set<String> = [
        "ts", "m2ts", "mts", "mkv", "avi", "flv", "webm", "wmv", "vob", "ogv", "asf", "rm", "rmvb", "divx", "3gp", "3g2"
    ]

    /// Returns `true` when the file at `url` has an extension eligible for post-download `.mp4` conversion.
    public static func needsConversion(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return unsupportedAVFoundationVideoExtensions.contains(ext)
    }

    /// Converts a completed download file at `sourceURL` into an `.mp4` file in the same directory if needed.
    /// Removes the original source file only after verifying the `.mp4` output is valid and non-empty.
    /// Returns the resulting `.mp4` URL if converted, or `nil` if no conversion was needed or conversion could not be performed.
    @discardableResult
    public static func convertToMP4IfNeeded(at sourceURL: URL, fileManager: FileManager = .default) async -> URL? {
        guard needsConversion(url: sourceURL),
              fileManager.fileExists(atPath: sourceURL.path) else {
            return nil
        }

        let directory = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let finalMP4URL = FileConflictResolver.uniqueDestinationURL(
            desiredFilename: "\(stem).mp4",
            directory: directory
        )
        let stagingURL = directory.appendingPathComponent(".convert-\(UUID().uuidString).mp4", isDirectory: false)
        defer {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        // 1. Fast lossless stream-copy remux via FFmpeg (Libavformat)
        let ffmpegSucceeded = await Task.detached(priority: .utility) {
            remuxWithFFmpeg(sourceURL: sourceURL, destinationMP4URL: stagingURL)
        }.value

        if ffmpegSucceeded, isValidMP4Output(at: stagingURL, fileManager: fileManager) {
            do {
                if fileManager.fileExists(atPath: finalMP4URL.path) {
                    try fileManager.removeItem(at: finalMP4URL)
                }
                try fileManager.moveItem(at: stagingURL, to: finalMP4URL)
                try? fileManager.removeItem(at: sourceURL)
                PipelineLogger.shared.log("[VideoToMP4Converter] Converted '\(sourceURL.lastPathComponent)' -> '\(finalMP4URL.lastPathComponent)' via FFmpeg remux.")
                return finalMP4URL
            } catch {
                PipelineLogger.shared.log("[VideoToMP4Converter] Failed to move converted MP4 '\(finalMP4URL.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        // 2. Fallback for .ts files using AVFoundation remuxer
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "ts" || ext == "m2ts" || ext == "mts" {
            do {
                try await MPEGTSRemuxer.remuxMPEGTSFileToMP4(sourceTSURL: sourceURL, destinationMP4URL: finalMP4URL)
                if isValidMP4Output(at: finalMP4URL, fileManager: fileManager) {
                    try? fileManager.removeItem(at: sourceURL)
                    PipelineLogger.shared.log("[VideoToMP4Converter] Converted '\(sourceURL.lastPathComponent)' -> '\(finalMP4URL.lastPathComponent)' via AVFoundation fallback.")
                    return finalMP4URL
                }
            } catch {
                PipelineLogger.shared.log("[VideoToMP4Converter] AVFoundation fallback failed for '\(sourceURL.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        return nil
    }

    /// Performs fast lossless container remuxing to MP4 using FFmpeg `Libavformat`.
    public static func remuxWithFFmpeg(sourceURL: URL, destinationMP4URL: URL) -> Bool {
        #if canImport(Libavformat) && canImport(Libavcodec) && canImport(Libavutil)
        var ifmtCtx: UnsafeMutablePointer<AVFormatContext>? = nil
        guard avformat_open_input(&ifmtCtx, sourceURL.path, nil, nil) >= 0, let inCtx = ifmtCtx else {
            return false
        }
        defer {
            var mutableIn: UnsafeMutablePointer<AVFormatContext>? = inCtx
            avformat_close_input(&mutableIn)
        }

        guard avformat_find_stream_info(inCtx, nil) >= 0 else {
            return false
        }

        var ofmtCtx: UnsafeMutablePointer<AVFormatContext>? = nil
        guard avformat_alloc_output_context2(&ofmtCtx, nil, "mp4", destinationMP4URL.path) >= 0,
              let outCtx = ofmtCtx else {
            return false
        }
        defer {
            if let oformat = outCtx.pointee.oformat, (oformat.pointee.flags & AVFMT_NOFILE) == 0, outCtx.pointee.pb != nil {
                avio_closep(&outCtx.pointee.pb)
            }
            avformat_free_context(outCtx)
        }

        let streamCount = Int(inCtx.pointee.nb_streams)
        var streamMapping = Array(repeating: -1, count: streamCount)
        var outStreamIndex = 0

        for i in 0..<streamCount {
            guard let inStream = inCtx.pointee.streams[i],
                  let codecpar = inStream.pointee.codecpar else { continue }
            let mediaType = codecpar.pointee.codec_type
            guard mediaType == AVMEDIA_TYPE_VIDEO || mediaType == AVMEDIA_TYPE_AUDIO else {
                continue
            }
            guard let outStream = avformat_new_stream(outCtx, nil) else {
                return false
            }
            guard avcodec_parameters_copy(outStream.pointee.codecpar, codecpar) >= 0 else {
                return false
            }
            outStream.pointee.codecpar.pointee.codec_tag = 0
            streamMapping[i] = outStreamIndex
            outStreamIndex += 1
        }

        guard outStreamIndex > 0 else {
            return false
        }

        if let oformat = outCtx.pointee.oformat, (oformat.pointee.flags & AVFMT_NOFILE) == 0 {
            guard avio_open(&outCtx.pointee.pb, destinationMP4URL.path, AVIO_FLAG_WRITE) >= 0 else {
                return false
            }
        }

        var opts: OpaquePointer? = nil
        av_dict_set(&opts, "movflags", "+faststart", 0)
        let headerRes = avformat_write_header(outCtx, &opts)
        av_dict_free(&opts)
        guard headerRes >= 0 else {
            return false
        }

        guard let pkt = av_packet_alloc() else {
            return false
        }
        defer {
            var mutablePkt: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&mutablePkt)
        }

        var lastDTS: [Int: Int64] = [:]
        while av_read_frame(inCtx, pkt) >= 0 {
            let inIndex = Int(pkt.pointee.stream_index)
            guard inIndex >= 0 && inIndex < streamMapping.count else {
                av_packet_unref(pkt)
                continue
            }
            let outIndex = streamMapping[inIndex]
            guard outIndex >= 0,
                  let inStream = inCtx.pointee.streams[inIndex],
                  let outStream = outCtx.pointee.streams[outIndex] else {
                av_packet_unref(pkt)
                continue
            }

            pkt.pointee.stream_index = Int32(outIndex)
            av_packet_rescale_ts(pkt, inStream.pointee.time_base, outStream.pointee.time_base)
            pkt.pointee.pos = -1

            if pkt.pointee.dts == Int64.min {
                let prev = lastDTS[outIndex] ?? -1
                pkt.pointee.dts = prev + 1
            }
            if let prev = lastDTS[outIndex], pkt.pointee.dts <= prev {
                pkt.pointee.dts = prev + 1
            }
            if pkt.pointee.pts == Int64.min || pkt.pointee.pts < pkt.pointee.dts {
                pkt.pointee.pts = pkt.pointee.dts
            }
            lastDTS[outIndex] = pkt.pointee.dts

            if av_interleaved_write_frame(outCtx, pkt) < 0 {
                av_packet_unref(pkt)
                return false
            }
            av_packet_unref(pkt)
        }

        guard av_write_trailer(outCtx) >= 0 else {
            return false
        }
        return true
        #else
        return false
        #endif
    }

    private static func isValidMP4Output(at url: URL, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return false
        }
        return size > 256
    }
}
