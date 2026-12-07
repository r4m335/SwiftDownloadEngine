import Foundation

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Remuxing contract for converting MPEG-TS containers to MP4.
public protocol MPEGTSMediaRemuxer: Sendable {
    func remux(sourceTSURL: URL, destinationMP4URL: URL) async throws
}

public struct AVFoundationMPEGTSMediaRemuxer: MPEGTSMediaRemuxer {
    public init() {}
    public func remux(sourceTSURL: URL, destinationMP4URL: URL) async throws {
        #if canImport(AVFoundation)
        try await MediaAssembler.remuxMPEGTSFileToMP4(sourceTSURL: sourceTSURL, destinationMP4URL: destinationMP4URL)
        #else
        throw MediaAssemblyError.muxingUnavailable
        #endif
    }
}

#if canImport(AVFoundation)
public enum MPEGTSRemuxer {
    static func extractPTSFromPacket(_ chunk: Data, offset: Int) -> UInt64? {
        guard offset + 188 <= chunk.count, chunk[offset] == 0x47 else { return nil }
        let byte1 = chunk[offset + 1]
        let pusi = (byte1 & 0x40) != 0
        guard pusi else { return nil }

        let byte3 = chunk[offset + 3]
        let afc = (byte3 >> 4) & 0x03
        var payloadOffset = offset + 4
        if afc == 0 || afc == 2 {
            return nil
        } else if afc == 3 {
            let adaptationLength = Int(chunk[offset + 4])
            payloadOffset = offset + 5 + adaptationLength
        }
        guard payloadOffset + 14 <= offset + 188 else { return nil }
        guard chunk[payloadOffset] == 0x00,
              chunk[payloadOffset + 1] == 0x00,
              chunk[payloadOffset + 2] == 0x01 else { return nil }
        let streamID = chunk[payloadOffset + 3]
        guard (streamID >= 0xC0 && streamID <= 0xDF) || (streamID >= 0xE0 && streamID <= 0xEF) else {
            return nil
        }
        let ptsDtsFlags = (chunk[payloadOffset + 7] >> 6) & 0x03
        guard (ptsDtsFlags & 0x02) != 0 else { return nil }

        let b0 = UInt64(chunk[payloadOffset + 9])
        let b1 = UInt64(chunk[payloadOffset + 10])
        let b2 = UInt64(chunk[payloadOffset + 11])
        let b3 = UInt64(chunk[payloadOffset + 12])
        let b4 = UInt64(chunk[payloadOffset + 13])
        return ((b0 & 0x0E) << 29) |
               ((b1 & 0xFF) << 22) |
               ((b2 & 0xFE) << 14) |
               ((b3 & 0xFF) << 7)  |
               ((b4 & 0xFE) >> 1)
    }

    static func readMPEGTSFirstPTS(fileURL: URL) -> UInt64? {
        guard let handle = MediaAssembler.openFileForReadingLogged(fileURL, context: "readMPEGTSFirstPTS") else { return nil }
        defer { MediaAssembler.closeHandleLogged(handle, context: "readMPEGTSFirstPTS") }
        let scanSize = 188 * 512
        do {
            guard let chunk = try handle.read(upToCount: scanSize), chunk.count >= 188 else { return nil }
            let count = chunk.count / 188
            for i in 0..<count {
                if let pts = extractPTSFromPacket(chunk, offset: i * 188) {
                    return pts
                }
            }
            return nil
        } catch {
            PipelineLogger.shared.log("[MediaAssembler] Failed to read MPEG-TS first PTS (\(fileURL.lastPathComponent)): \(error)")
            return nil
        }
    }

    static func readMPEGTSLastPTS(fileURL: URL, fileSize: Int64) -> UInt64? {
        guard let handle = MediaAssembler.openFileForReadingLogged(fileURL, context: "readMPEGTSLastPTS") else { return nil }
        defer { MediaAssembler.closeHandleLogged(handle, context: "readMPEGTSLastPTS") }
        let scanSize = Int64(188 * 512)
        let offset = max(0, fileSize - scanSize)
        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let chunk = try handle.readToEnd(), chunk.count >= 188 else { return nil }
            let count = chunk.count / 188
            for i in stride(from: count - 1, through: 0, by: -1) {
                if let pts = extractPTSFromPacket(chunk, offset: i * 188) {
                    return pts
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    public static func estimateMPEGTSDurationSync(fileURL: URL) -> Double {
        guard let fileSize = FileManager.default.fileSize(atPath: fileURL.path), fileSize >= 188 else {
            return 10.0
        }

        let firstPTS = readMPEGTSFirstPTS(fileURL: fileURL)
        let lastPTS = readMPEGTSLastPTS(fileURL: fileURL, fileSize: fileSize)
        if let first = firstPTS, let last = lastPTS, last > first {
            let dur = Double(last - first) / 90000.0
            if dur > 0.05 && dur < 86400.0 {
                return dur
            }
        }

        let estimated = Double(fileSize * 8) / 2_000_000.0
        return max(1.0, min(estimated, 14400.0))
    }

    static func estimateMPEGTSDuration(fileURL: URL, asset: AVAsset? = nil) async -> Double {
        if let asset {
            if let dur = await tryLoggedAsync({ try await asset.load(.duration) }), dur.isNumeric && dur.seconds > 0 {
                return dur.seconds
            }
        }
        return estimateMPEGTSDurationSync(fileURL: fileURL)
    }

    static func validateRemuxedMP4(_ url: URL) async -> Bool {
        let fileManager = FileManager.default
        guard let size = fileManager.fileSize(atPath: url.path), size > 0 else {
            return false
        }
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.load(.tracks)
            guard !tracks.isEmpty else { return false }
            let duration = try await asset.load(.duration)
            guard duration.isNumeric && duration.seconds > 0 else { return false }
            return true
        } catch {
            return false
        }
    }
    public static func remuxMPEGTSFileToMP4(sourceTSURL: URL, destinationMP4URL: URL) async throws {
        let fileManager = FileManager.default
        let tempDir = destinationMP4URL.deletingLastPathComponent()
        let tempMP4 = tempDir
            .appendingPathComponent("remux-\(UUID().uuidString).mp4", isDirectory: false)
        defer {
            do {
                if fileManager.fileExists(atPath: tempMP4.path) {
                    try fileManager.removeItem(at: tempMP4)
                }
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove tempMP4 \(tempMP4.path): \(error)")
            }
        }

        // Fast lossless FFmpeg remux first when Libavformat is available
        let ffmpegOK = await Task.detached(priority: .utility) {
            VideoToMP4Converter.remuxWithFFmpeg(sourceURL: sourceTSURL, destinationMP4URL: tempMP4)
        }.value
        if ffmpegOK, fileManager.fileExists(atPath: tempMP4.path) {
            let attrs = try? fileManager.attributesOfItem(atPath: tempMP4.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            if size > 256 {
                if fileManager.fileExists(atPath: destinationMP4URL.path) {
                    try fileManager.removeItem(at: destinationMP4URL)
                }
                try fileManager.moveItem(at: tempMP4, to: destinationMP4URL)
                PipelineLogger.shared.log("[MediaAssembler] Remux via FFmpeg succeeded: \(size) bytes")
                return
            }
        }

        // AVFoundation requires a .ts extension (or .m3u8 playlist wrapper) to parse MPEG-TS
        let tsFileURL = tempDir.appendingPathComponent("source-\(UUID().uuidString).ts", isDirectory: false)
        if fileManager.fileExists(atPath: tsFileURL.path) {
            try? fileManager.removeItem(at: tsFileURL)
        }
        do {
            try fileManager.copyItem(at: sourceTSURL, to: tsFileURL)
        } catch {
            do {
                try fileManager.linkItem(at: sourceTSURL, to: tsFileURL)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to linkItem for tsFileURL: \(error)")
            }
        }
        defer {
            do {
                try fileManager.removeItem(at: tsFileURL)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove tsFileURL \(tsFileURL.path): \(error)")
            }
        }

        // Create a local single-segment HLS manifest wrapper so AVFoundation can demux MPEG-TS reliably on iOS & macOS
        let playlistURL = tempDir.appendingPathComponent("manifest-\(UUID().uuidString).m3u8", isDirectory: false)
        let tempKeyURL = tempDir.appendingPathComponent("key.bin")
        let sourceKeyURL = sourceTSURL.deletingLastPathComponent().appendingPathComponent("key.bin")
        let destKeyURL = destinationMP4URL.deletingLastPathComponent().appendingPathComponent("key.bin")
        if !fileManager.fileExists(atPath: tempKeyURL.path) {
            if fileManager.fileExists(atPath: sourceKeyURL.path) {
                do {
                    try fileManager.copyItem(at: sourceKeyURL, to: tempKeyURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to copy sourceKeyURL: \(error)")
                }
            } else if fileManager.fileExists(atPath: destKeyURL.path) {
                do {
                    try fileManager.copyItem(at: destKeyURL, to: tempKeyURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to copy destKeyURL: \(error)")
                }
            }
        }
        let keyTag = fileManager.fileExists(atPath: tempKeyURL.path)
            ? "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"key.bin\"\n"
            : ""

        let tsAsset = AVURLAsset(url: tsFileURL)
        do {
            _ = try await tsAsset.load(.tracks, .isPlayable, .duration)
        } catch is CancellationError {
        } catch {
            PipelineLogger.shared.log("[MPEGTSRemuxer.swift] \(error.localizedDescription)")
        }
        let tsTracks = (await tryLoggedAsync({ try await tsAsset.load(.tracks) })) ?? []

        var targetAsset: AVAsset = tsAsset
        if tsTracks.isEmpty {
            let estimatedDuration = await estimateMPEGTSDuration(fileURL: tsFileURL, asset: tsAsset)
            let targetDuration = max(1, Int(ceil(estimatedDuration)))

            let m3u8Content = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:\(targetDuration)
            #EXT-X-MEDIA-SEQUENCE:0
            \(keyTag)#EXTINF:\(String(format: "%.3f", estimatedDuration)),
            \(tsFileURL.lastPathComponent)
            #EXT-X-ENDLIST
            """
            do {
                try m3u8Content.write(to: playlistURL, atomically: true, encoding: .utf8)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to write playlistURL: \(error)")
            }
            defer {
                do {
                    if fileManager.fileExists(atPath: playlistURL.path) {
                        try fileManager.removeItem(at: playlistURL)
                    }
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove playlistURL \(playlistURL.path): \(error)")
                }
                do {
                    if fileManager.fileExists(atPath: tempKeyURL.path) {
                        try fileManager.removeItem(at: tempKeyURL)
                    }
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove tempKeyURL \(tempKeyURL.path): \(error)")
                }
            }

            let playlistAsset = AVURLAsset(url: playlistURL)
            do {
                _ = try await playlistAsset.load(.tracks, .isPlayable, .duration)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[MPEGTSRemuxer.swift] \(error.localizedDescription)")
            }
            let pTracks = (await tryLoggedAsync({ try await playlistAsset.load(.tracks) })) ?? []
            if !pTracks.isEmpty {
                targetAsset = playlistAsset
            }
        }

        let videoTracks = targetAsset.tracks(withMediaType: .video)
        let audioTracks = targetAsset.tracks(withMediaType: .audio)
        let durationSec = targetAsset.duration.isNumeric ? targetAsset.duration.seconds : -1.0
        let playable: Bool
        if #available(macOS 12.0, iOS 15.0, *) {
            playable = targetAsset.isPlayable
        } else {
            playable = true
        }
        let trackCodecs = targetAsset.tracks.compactMap { track -> String? in
            let desc = (track.formatDescriptions as? [CMFormatDescription])?.first
            if let desc = desc {
                let mediaSubtype = CMFormatDescriptionGetMediaSubType(desc)
                let fourCC = String(format: "%c%c%c%c",
                                    (mediaSubtype >> 24) & 0xff,
                                    (mediaSubtype >> 16) & 0xff,
                                    (mediaSubtype >> 8) & 0xff,
                                    mediaSubtype & 0xff)
                return "\(track.mediaType.rawValue):\(fourCC)"
            }
            return track.mediaType.rawValue
        }.joined(separator: ", ")

        PipelineLogger.shared.log("[MediaAssembler] MPEG-TS source diagnostics: totalTracks=\(targetAsset.tracks.count), video=\(videoTracks.count), audio=\(audioTracks.count), duration=\(durationSec)s, playable=\(playable), codecs=[\(trackCodecs)]")

        var didSucceed = false
        var lastErrorReason: String? = nil

        // Attempt 1: AVAssetExportSession passthrough
        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 1: AVAssetExportSession with AVAssetExportPresetPassthrough...")
        if let exportSession = AVAssetExportSession(asset: targetAsset, presetName: AVAssetExportPresetPassthrough) {
            exportSession.outputURL = tempMP4
            exportSession.outputFileType = .mp4
            exportSession.shouldOptimizeForNetworkUse = true
            await withCheckedContinuation { continuation in
                exportSession.exportAsynchronously {
                    continuation.resume()
                }
            }
            if exportSession.status == .completed && fileManager.fileExists(atPath: tempMP4.path) {
                let size = fileManager.fileSize(atPath: tempMP4.path) ?? 0
                let isValid = await validateRemuxedMP4(tempMP4)
                if size > 0 && isValid {
                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 1 succeeded: \(size) bytes")
                    didSucceed = true
                } else {
                    lastErrorReason = "Attempt 1 output validation failed (size=\(size))"
                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 1 produced invalid MP4 (size=\(size))")
                }
            } else {
                let errDesc = exportSession.error?.localizedDescription ?? "unknown error"
                lastErrorReason = "Attempt 1 status=\(exportSession.status.rawValue), error=\(errDesc)"
                PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 1 failed: status=\(exportSession.status.rawValue), error=\(errDesc)")
            }
        } else {
            lastErrorReason = "AVAssetExportSession(preset: Passthrough) could not be initialized"
            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 1: export session could not be created with preset Passthrough")
        }

        // Attempt 2: AVAssetExportPresetHighestQuality
        if !didSucceed {
            do {
                try fileManager.removeItem(at: tempMP4)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove tempMP4: \(error)")
            }
            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 2: AVAssetExportSession with AVAssetExportPresetHighestQuality...")
            if let exportSession = AVAssetExportSession(asset: targetAsset, presetName: AVAssetExportPresetHighestQuality) {
                exportSession.outputURL = tempMP4
                exportSession.outputFileType = .mp4
                exportSession.shouldOptimizeForNetworkUse = true
                await withCheckedContinuation { continuation in
                    exportSession.exportAsynchronously {
                        continuation.resume()
                    }
                }
                if exportSession.status == .completed && fileManager.fileExists(atPath: tempMP4.path) {
                    let size = fileManager.fileSize(atPath: tempMP4.path) ?? 0
                    let isValid = await validateRemuxedMP4(tempMP4)
                    if size > 0 && isValid {
                        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 2 succeeded: \(size) bytes")
                        didSucceed = true
                    } else {
                        lastErrorReason = "Attempt 2 output validation failed (size=\(size))"
                        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 2 produced invalid MP4 (size=\(size))")
                    }
                } else {
                    let errDesc = exportSession.error?.localizedDescription ?? "unknown error"
                    lastErrorReason = "Attempt 2 status=\(exportSession.status.rawValue), error=\(errDesc)"
                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 2 failed: status=\(exportSession.status.rawValue), error=\(errDesc)")
                }
            } else {
                lastErrorReason = "AVAssetExportSession(preset: HighestQuality) could not be initialized"
                PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 2: export session could not be created with preset HighestQuality")
            }
        }

        // Attempt 3: AVAssetReader + AVAssetWriter if tracks are exposed
        if !didSucceed {
            do {
                try fileManager.removeItem(at: tempMP4)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove tempMP4: \(error)")
            }
            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: AVAssetReader + AVAssetWriter...")
            let assetToRead = targetAsset.tracks.isEmpty ? tsAsset : targetAsset
            if !assetToRead.tracks.isEmpty {
                do {
                    let writer = try AVAssetWriter(outputURL: tempMP4, fileType: .mp4)
                    let reader = try AVAssetReader(asset: assetToRead)
                    var outputsAndInputs: [(AVAssetReaderTrackOutput, AVAssetWriterInput, MediaAssemblyTrackKind)] = []

                    for track in assetToRead.tracks {
                        guard track.mediaType == .video || track.mediaType == .audio else { continue }
                        let kind: MediaAssemblyTrackKind = track.mediaType == .video ? .video : .audio
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        output.alwaysCopiesSampleData = false
                        guard reader.canAdd(output) else {
                            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: cannot add reader output for \(kind.rawValue)")
                            continue
                        }
                        reader.add(output)

                        let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil)
                        input.expectsMediaDataInRealTime = false
                        guard writer.canAdd(input) else {
                            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: cannot add writer input for \(kind.rawValue)")
                            continue
                        }
                        writer.add(input)

                        outputsAndInputs.append((output, input, kind))
                    }

                    if outputsAndInputs.isEmpty {
                        let msg = "No suitable video or audio tracks could be added to reader/writer"
                        lastErrorReason = msg
                        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: \(msg)")
                    } else if !reader.startReading() {
                        let rErr = reader.error?.localizedDescription ?? "unknown reader start error"
                        lastErrorReason = "Reader startReading failed: \(rErr)"
                        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: \(lastErrorReason!)")
                    } else if !writer.startWriting() {
                        let wErr = writer.error?.localizedDescription ?? "unknown writer start error"
                        lastErrorReason = "Writer startWriting failed: \(wErr)"
                        PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: \(lastErrorReason!)")
                        reader.cancelReading()
                    } else {
                        writer.startSession(atSourceTime: .zero)
                        let state = MultiTrackMediaMuxer.MuxState()

                        await withCheckedContinuation { continuation in
                            var resumed = false
                            let pending = outputsAndInputs.count
                            var completed = 0
                            let countLock = NSLock()

                            for (output, input, kind) in outputsAndInputs {
                                input.requestMediaDataWhenReady(on: DispatchQueue(label: "remux-track-\(UUID().uuidString)")) {
                                    while input.isReadyForMoreMediaData {
                                        guard let sample = output.copyNextSampleBuffer() else {
                                            input.markAsFinished()
                                            countLock.lock()
                                            completed += 1
                                            let isAllDone = completed >= pending
                                            countLock.unlock()
                                            if isAllDone && !resumed {
                                                resumed = true
                                                continuation.resume()
                                            }
                                            return
                                        }
                                        if input.append(sample) {
                                            state.lock.lock()
                                            state.samplesAppended += 1
                                            state.lock.unlock()
                                        } else {
                                            let wErr = writer.error?.localizedDescription ?? "unknown writer error"
                                            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: failed appending \(kind.rawValue) sample: \(wErr)")
                                            state.lock.lock()
                                            state.appendFailed = true
                                            state.lastError = wErr
                                            state.lock.unlock()
                                            reader.cancelReading()
                                            input.markAsFinished()
                                            countLock.lock()
                                            completed += 1
                                            let isAllDone = completed >= pending
                                            countLock.unlock()
                                            if isAllDone && !resumed {
                                                resumed = true
                                                continuation.resume()
                                            }
                                            return
                                        }
                                    }
                                }
                            }
                        }

                        state.lock.lock()
                        let failed = state.appendFailed
                        let samples = state.samplesAppended
                        let appendErr = state.lastError
                        state.lock.unlock()

                        if !failed && samples > 0 {
                            await writer.finishWriting()
                            if writer.status == .completed && fileManager.fileExists(atPath: tempMP4.path) {
                                let size = fileManager.fileSize(atPath: tempMP4.path) ?? 0
                                let isValid = await validateRemuxedMP4(tempMP4)
                                if size > 0 && isValid {
                                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3 succeeded: \(size) bytes, \(samples) samples appended")
                                    didSucceed = true
                                } else {
                                    lastErrorReason = "Attempt 3 output validation failed (size=\(size))"
                                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3 produced invalid MP4: size=\(size)")
                                }
                            } else {
                                let fErr = writer.error?.localizedDescription ?? "writer status: \(writer.status.rawValue)"
                                lastErrorReason = "Writer finishWriting failed: \(fErr)"
                                PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3 finishWriting failed: \(fErr)")
                            }
                        } else {
                            lastErrorReason = appendErr ?? "No samples appended or append failed (samples=\(samples))"
                            PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3 failed: appendFailed=\(failed), samples=\(samples), error=\(lastErrorReason!)")
                        }
                    }
                } catch {
                    lastErrorReason = "Attempt 3 threw error: \(error.localizedDescription)"
                    PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3 error: \(error.localizedDescription)")
                }
            } else {
                lastErrorReason = "No tracks exposed on assetToRead"
                PipelineLogger.shared.log("[MediaAssembler] Remux Attempt 3: assetToRead has no tracks")
            }
        }

        guard didSucceed else {
            let reason = lastErrorReason ?? "All remux attempts failed"
            PipelineLogger.shared.log("[MediaAssembler] MPEG-TS remuxing failed to produce valid MP4: \(destinationMP4URL.path). Reason: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }

        if fileManager.fileExists(atPath: destinationMP4URL.path) {
            do {
                try fileManager.removeItem(at: destinationMP4URL)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove destinationMP4URL: \(error)")
            }
        }
        try fileManager.moveItem(at: tempMP4, to: destinationMP4URL)
    }
}
#endif
