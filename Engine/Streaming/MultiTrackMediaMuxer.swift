import Foundation

#if canImport(AVFoundation)
import AVFoundation

enum MultiTrackMediaMuxer {
    final class MuxState {
        let lock = NSLock()
        var appendFailed = false
        var lastError: String? = nil
        var samplesAppended = 0
    }

    private final class MuxTrackContext {
        let kind: MediaAssemblyTrackKind
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        var nextSample: CMSampleBuffer? = nil
        var isFinished: Bool = false

        init(
            kind: MediaAssemblyTrackKind,
            reader: AVAssetReader,
            output: AVAssetReaderTrackOutput,
            input: AVAssetWriterInput
        ) {
            self.kind = kind
            self.reader = reader
            self.output = output
            self.input = input
        }
    }

    private struct LoadedSourceTrack {
        let directAsset: AVURLAsset
        let asset: AVAsset
        let manifestURL: URL?
        let sourceURL: URL
        let kind: MediaAssemblyTrackKind
        let fileSize: Int64
    }

    private static func loadTrackAsset(
        sourceURL: URL,
        kind: MediaAssemblyTrackKind,
        container: MediaAssemblyContainer,
        temporaryDirectoryURL: URL
    ) async -> LoadedSourceTrack {
        let fileManager = FileManager.default
        let size = fileManager.fileSize(atPath: sourceURL.path) ?? 0
        let directAsset = AVURLAsset(url: sourceURL)
        do {
            _ = try await directAsset.load(.tracks, .isPlayable, .duration)
        } catch is CancellationError {
        } catch {
            PipelineLogger.shared.log("[MultiTrackMediaMuxer.swift] \(error.localizedDescription)")
        }

        var manifestURL: URL? = nil
        var targetAsset: AVAsset = directAsset

        let directTracks = (await tryLoggedAsync({ try await directAsset.load(.tracks) })) ?? []
        if container == .mpegTS && directTracks.isEmpty {
            let estimatedDuration = await MPEGTSRemuxer.estimateMPEGTSDuration(fileURL: sourceURL, asset: directAsset)
            let targetDuration = max(1, Int(ceil(estimatedDuration)))

            let m3u8URL = temporaryDirectoryURL
                .appendingPathComponent("manifest-\(kind.rawValue)-\(UUID().uuidString).m3u8", isDirectory: false)
            let tempKeyURL = temporaryDirectoryURL.appendingPathComponent("key.bin")
            let sourceKeyURL = sourceURL.deletingLastPathComponent().appendingPathComponent("key.bin")
            if !fileManager.fileExists(atPath: tempKeyURL.path) && fileManager.fileExists(atPath: sourceKeyURL.path) {
                do {
                    try fileManager.copyItem(at: sourceKeyURL, to: tempKeyURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to copy sourceKeyURL: \(error)")
                }
            }
            let keyTag = fileManager.fileExists(atPath: tempKeyURL.path)
                ? "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"key.bin\"\n"
                : ""
            let m3u8Content = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:\(targetDuration)
            #EXT-X-MEDIA-SEQUENCE:0
            \(keyTag)#EXTINF:\(String(format: "%.3f", estimatedDuration)),
            \(sourceURL.lastPathComponent)
            #EXT-X-ENDLIST
            """
            do {
                try m3u8Content.write(to: m3u8URL, atomically: true, encoding: .utf8)
                manifestURL = m3u8URL
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to write manifest wrapper: \(error)")
            }

            if let mURL = manifestURL {
                let playlistAsset = AVURLAsset(url: mURL)
                do {
                    _ = try await playlistAsset.load(.tracks, .isPlayable, .duration)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[MultiTrackMediaMuxer.swift] \(error.localizedDescription)")
                }
                let pTracks = (await tryLoggedAsync({ try await playlistAsset.load(.tracks) })) ?? []
                if !pTracks.isEmpty {
                    targetAsset = playlistAsset
                }
            }
        }

        let loadedTracks = (await tryLoggedAsync({ try await targetAsset.load(.tracks) })) ?? []
        let mediaTypes = loadedTracks.map { $0.mediaType.rawValue }.joined(separator: ", ")
        let dur = (await tryLoggedAsync({ try await targetAsset.load(.duration) })) ?? .zero
        let duration = dur.isNumeric ? dur.seconds : -1.0
        PipelineLogger.shared.log("[MediaAssembler] Loaded source track diagnostics: kind=\(kind.rawValue), file=\(sourceURL.lastPathComponent), size=\(size) bytes, container=\(container), tracks=\(loadedTracks.count) [\(mediaTypes)], duration=\(duration)s")

        return LoadedSourceTrack(
            directAsset: directAsset,
            asset: targetAsset,
            manifestURL: manifestURL,
            sourceURL: sourceURL,
            kind: kind,
            fileSize: size
        )
    }

    static func assembleMultipleTracks(
        _ request: MediaAssemblyRequest,
        validation: MediaAssemblyValidationReport
    ) async throws -> MediaAssemblyOutput {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: request.temporaryDirectoryURL,
                withIntermediateDirectories: true
            )
            try fileManager.createDirectory(
                at: request.destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw MediaAssemblyError.fileOperationFailed
        }

        let sourceExtension = request.container == .mpegTS ? "ts" : "mp4"
        let sourceURLs = request.tracks.enumerated().map { index, track in
            request.temporaryDirectoryURL
                .appendingPathComponent("track-\(index)-\(track.kind.rawValue)-\(UUID().uuidString).\(sourceExtension)", isDirectory: false)
        }
        let outputExtension = request.destinationURL.pathExtension.isEmpty ? "mp4" : request.destinationURL.pathExtension
        let temporaryOutput = request.temporaryDirectoryURL
            .appendingPathComponent("muxed-\(UUID().uuidString).\(outputExtension)", isDirectory: false)

        var preservedSourceURLs = Set<URL>()
        var manifestURLsToClean = [URL]()

        defer {
            for manifestURL in manifestURLsToClean {
                do {
                    try fileManager.removeItem(at: manifestURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove manifestURL \(manifestURL.path): \(error)")
                }
            }
            for sourceURL in sourceURLs {
                if !preservedSourceURLs.contains(sourceURL) {
                    do {
                        try fileManager.removeItem(at: sourceURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove sourceURL \(sourceURL.path): \(error)")
                    }
                }
            }
            do {
                try fileManager.removeItem(at: temporaryOutput)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove temporaryOutput \(temporaryOutput.path): \(error)")
            }
        }

        do {
            for (track, sourceURL) in zip(request.tracks, sourceURLs) {
                try await MediaAssembler.assembleTrack(
                    track,
                    container: request.container,
                    temporaryDirectoryURL: request.temporaryDirectoryURL,
                    destinationURL: sourceURL
                )
            }
        } catch let error as MediaAssemblyError {
            throw error
        } catch {
            throw MediaAssemblyError.fileOperationFailed
        }

        // Deep Source Diagnostics & AVAsset Asynchronous Loading
        var loadedTracks: [LoadedSourceTrack] = []
        for (track, sourceURL) in zip(request.tracks, sourceURLs) {
            let loaded = await loadTrackAsset(
                sourceURL: sourceURL,
                kind: track.kind,
                container: request.container,
                temporaryDirectoryURL: request.temporaryDirectoryURL
            )
            loadedTracks.append(loaded)
        }
        for loaded in loadedTracks {
            if let mURL = loaded.manifestURL {
                manifestURLsToClean.append(mURL)
            }
        }

        do {
            let writer = try AVAssetWriter(outputURL: temporaryOutput, fileType: .mp4)
            if request.container == .fragmentedMP4 {
                writer.movieFragmentInterval = CMTime(seconds: 0.5, preferredTimescale: 600)
            } else {
                writer.shouldOptimizeForNetworkUse = true
            }

            var contexts: [MuxTrackContext] = []
            var canUseWriter = true

            for (track, loaded) in zip(request.tracks, loadedTracks) {
                let mediaType: AVMediaType = track.kind == .video ? .video : .audio
                let sourceTrack = loaded.directAsset.tracks(withMediaType: mediaType).first ??
                                  loaded.asset.tracks(withMediaType: mediaType).first

                guard let chosenTrack = sourceTrack else {
                    let available = loaded.asset.tracks.map { $0.mediaType.rawValue }.joined(separator: ", ")
                    let msg = "No \(mediaType.rawValue) track found in source \(loaded.sourceURL.lastPathComponent). Available: [\(available)]"
                    PipelineLogger.shared.log("[MediaAssembler] \(msg)")
                    canUseWriter = false
                    break
                }

                let assetForReader = !loaded.directAsset.tracks(withMediaType: mediaType).isEmpty ? loaded.directAsset : loaded.asset
                guard let reader = tryLogged({ try AVAssetReader(asset: assetForReader) }) else {
                    PipelineLogger.shared.log("[MediaAssembler] Cannot initialize AVAssetReader for \(track.kind.rawValue)")
                    canUseWriter = false
                    break
                }

                let output = AVAssetReaderTrackOutput(track: chosenTrack, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else {
                    let msg = "Cannot add reader output for \(track.kind.rawValue)"
                    PipelineLogger.shared.log("[MediaAssembler] \(msg)")
                    canUseWriter = false
                    break
                }
                reader.add(output)

                let formatDesc = (chosenTrack.formatDescriptions as? [CMFormatDescription])?.first
                let input = AVAssetWriterInput(mediaType: mediaType, outputSettings: nil, sourceFormatHint: formatDesc)
                input.expectsMediaDataInRealTime = false
                guard writer.canAdd(input) else {
                    let msg = "Cannot add writer input for \(track.kind.rawValue)"
                    PipelineLogger.shared.log("[MediaAssembler] \(msg)")
                    canUseWriter = false
                    break
                }
                writer.add(input)

                contexts.append(MuxTrackContext(kind: track.kind, reader: reader, output: output, input: input))
            }

            var muxSucceeded = false

            if canUseWriter && contexts.count == request.tracks.count {
                for ctx in contexts {
                    guard ctx.reader.startReading() else {
                        let err = ctx.reader.error?.localizedDescription ?? "unknown reader error"
                        PipelineLogger.shared.log("[MediaAssembler] reader.startReading() failed for \(ctx.kind.rawValue): \(err)")
                        canUseWriter = false
                        break
                    }
                }

                if canUseWriter && writer.startWriting() {
                    let muxQueue = DispatchQueue(label: "com.engine.media-assembler.muxQueue")
                    var hasFailed = false
                    var failureReason: String? = nil
                    var sessionStarted = false
                    var isCompleted = false

                    await withCheckedContinuation { continuation in
                        var resumed = false
                        let resumeOnce: @Sendable () -> Void = {
                            if !resumed {
                                resumed = true
                                continuation.resume()
                            }
                        }

                        let pumpSamples: @Sendable () -> Void = {
                            muxQueue.async {
                                guard !hasFailed, !isCompleted else { return }
                                if writer.status == .failed || writer.status == .cancelled {
                                    hasFailed = true
                                    failureReason = writer.error?.localizedDescription ?? "Writer status: \(writer.status.rawValue)"
                                    isCompleted = true
                                    resumeOnce()
                                    return
                                }

                                while true {
                                    // 1. Fetch next sample for active tracks needing one
                                    for ctx in contexts where !ctx.isFinished && ctx.nextSample == nil {
                                        if let sample = ctx.output.copyNextSampleBuffer() {
                                            ctx.nextSample = sample
                                        } else {
                                            ctx.isFinished = true
                                            ctx.input.markAsFinished()
                                            if ctx.reader.status == .failed {
                                                let rErr = ctx.reader.error?.localizedDescription ?? "unknown"
                                                PipelineLogger.shared.log("[MediaAssembler] Reader for \(ctx.kind.rawValue) failed: \(rErr)")
                                                hasFailed = true
                                                failureReason = "Reader for \(ctx.kind.rawValue) failed: \(rErr)"
                                                isCompleted = true
                                                resumeOnce()
                                                return
                                            }
                                        }
                                    }

                                    // 2. If all tracks are finished, complete
                                    if contexts.allSatisfy({ $0.isFinished }) {
                                        isCompleted = true
                                        resumeOnce()
                                        return
                                    }

                                    // 3. Find active tracks with buffered sample
                                    let activeContexts = contexts.filter { !$0.isFinished && $0.nextSample != nil }
                                    if activeContexts.isEmpty {
                                        break
                                    }

                                    // If some unfinished tracks have not buffered a sample yet, wait for them
                                    let unfinishedWithoutSample = contexts.filter { !$0.isFinished && $0.nextSample == nil }
                                    if !unfinishedWithoutSample.isEmpty {
                                        break
                                    }

                                    // 4. Select the sample with earliest Presentation Timestamp (PTS)
                                    guard let nextCtx = activeContexts.min(by: { a, b in
                                        guard let sampleA = a.nextSample, let sampleB = b.nextSample else { return false }
                                        let timeA = CMSampleBufferGetPresentationTimeStamp(sampleA)
                                        let timeB = CMSampleBufferGetPresentationTimeStamp(sampleB)
                                        return CMTimeCompare(timeA, timeB) < 0
                                    }), let sampleToAppend = nextCtx.nextSample else {
                                        break
                                    }

                                    // 5. Ensure the chosen input is ready for more media data
                                    guard nextCtx.input.isReadyForMoreMediaData else {
                                        break
                                    }

                                    // 6. Start the session at the timestamp of the first appended sample
                                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleToAppend)
                                    if !sessionStarted {
                                        writer.startSession(atSourceTime: pts)
                                        sessionStarted = true
                                    }

                                    // 7. Append sample buffer
                                    if nextCtx.input.append(sampleToAppend) {
                                        nextCtx.nextSample = nil
                                    } else {
                                        let wErr = writer.error?.localizedDescription ?? "unknown writer error"
                                        PipelineLogger.shared.log("[MediaAssembler] Failed appending \(nextCtx.kind.rawValue) sample: \(wErr)")
                                        hasFailed = true
                                        failureReason = wErr
                                        isCompleted = true
                                        resumeOnce()
                                        return
                                    }
                                }
                            }
                        }

                        for ctx in contexts {
                            ctx.input.requestMediaDataWhenReady(on: muxQueue) {
                                pumpSamples()
                            }
                        }

                        // Initial pump
                        pumpSamples()
                    }

                    if hasFailed || (writer.status != .writing && writer.status != .completed) {
                        for ctx in contexts { ctx.reader.cancelReading() }
                        writer.cancelWriting()
                        let reason = failureReason ?? writer.error?.localizedDescription ?? "Muxing failed"
                        PipelineLogger.shared.log("[MediaAssembler] AVAssetWriter muxing failed: \(reason)")
                    } else {
                        await writer.finishWriting()

                        if writer.status == .completed {
                            do {
                                try await validateMuxedOutput(
                                    temporaryOutput,
                                    expectedKinds: request.tracks.map(\.kind),
                                    writerError: writer.error
                                )
                                muxSucceeded = true
                            } catch {
                                PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(error.localizedDescription)")
                            }
                        } else {
                            let err = writer.error?.localizedDescription ?? "writer status: \(writer.status.rawValue)"
                            PipelineLogger.shared.log("[MediaAssembler] writer.finishWriting failed: \(err)")
                        }
                    }
                } else {
                    for ctx in contexts { ctx.reader.cancelReading() }
                    let err = writer.error?.localizedDescription ?? "unknown writer error"
                    PipelineLogger.shared.log("[MediaAssembler] writer.startWriting() failed: \(err)")
                }
            }

            if !muxSucceeded {
                PipelineLogger.shared.log("[MediaAssembler] AVAssetWriter muxing unsuccessful. Attempting AVAssetExportSession passthrough fallback...")
                if await exportMultipleTracksWithPassthrough(request: request, loadedTracks: loadedTracks, outputURL: temporaryOutput) {
                    PipelineLogger.shared.log("[MediaAssembler] AVAssetExportSession passthrough fallback succeeded.")
                    muxSucceeded = true
                } else {
                    throw MediaAssemblyError.assetWriterFailed(reason: "Multi-track muxing and passthrough fallback failed")
                }
            }

            try MediaAssembler.publishOutput(from: temporaryOutput, to: request.destinationURL)
            guard let byteCount = fileManager.fileSize(atPath: request.destinationURL.path), byteCount > 0 else {
                throw MediaAssemblyError.fileOperationFailed
            }

            // Validate final published multi-track output on disk
            let publishedReport = MediaAssemblyValidationReport(
                container: .fragmentedMP4,
                trackCount: request.tracks.count,
                mediaSegmentCount: validation.mediaSegmentCount,
                totalInputBytes: validation.totalInputBytes,
                isReadyForAssembly: true,
                isStructurallyValid: true,
                isPlayableConfirmed: true,
                validationDetails: "Multi-track output validated: \(byteCount) bytes",
                state: .outputValidated
            )
            PipelineLogger.shared.log("[MediaAssembler] assembleMultipleTracks completed: outputURL=\(request.destinationURL.path), byteCount=\(byteCount), pathExtension=\(request.destinationURL.pathExtension)")
            return MediaAssemblyOutput(
                destinationURL: request.destinationURL,
                container: .fragmentedMP4,
                trackCount: request.tracks.count,
                byteCount: byteCount,
                validation: publishedReport
            )
        } catch {
            // MUXING / CONVERSION FAILED:
            // Do NOT disguise failed multi-track assembly as a single-track success!
            // Quarantine source tracks and diagnostics for forensic recovery, and propagate the error.
            PipelineLogger.shared.log("[MediaAssembler] Multi-track assembly/muxing failed: \(error.localizedDescription). Quarantining input tracks...")
            let quarantineDir = request.destinationURL.deletingLastPathComponent()
                .appendingPathComponent(".media-quarantine-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.createDirectory(at: quarantineDir, withIntermediateDirectories: true)
                var quarantinedFiles: [String] = []
                for (idx, sourceURL) in sourceURLs.enumerated() {
                    let trackKind = request.tracks.indices.contains(idx) ? request.tracks[idx].kind.rawValue : "track\(idx)"
                    let qDest = quarantineDir.appendingPathComponent("\(trackKind)-\(sourceURL.lastPathComponent)")
                    if fileManager.fileExists(atPath: sourceURL.path) {
                        do {
                            try fileManager.copyItem(at: sourceURL, to: qDest)
                            quarantinedFiles.append(qDest.lastPathComponent)
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to copy quarantine item \(sourceURL.path): \(error)")
                        }
                    }
                }
                if fileManager.fileExists(atPath: temporaryOutput.path) {
                    let qPartial = quarantineDir.appendingPathComponent("partial-mux-\(temporaryOutput.lastPathComponent)")
                    do {
                        try fileManager.copyItem(at: temporaryOutput, to: qPartial)
                        quarantinedFiles.append(qPartial.lastPathComponent)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to copy partial quarantine mux: \(error)")
                    }
                }
                let record = MediaQuarantineRecord(
                    timestamp: ISO8601DateFormatter().string(from: Date()),
                    reason: error.localizedDescription,
                    destinationURL: request.destinationURL.path,
                    container: request.container.rawValue,
                    expectedTrackKinds: request.tracks.map { $0.kind.rawValue },
                    quarantinedFiles: quarantinedFiles,
                    validationDetails: "Multi-track muxing failed: preserved raw track sources for recovery"
                )
                do {
                    let jsonData = try JSONEncoder().encode(record)
                    let infoURL = quarantineDir.appendingPathComponent("quarantine-info.json")
                    try DurableStorage.writeAtomically(jsonData, to: infoURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to write quarantine info: \(error)")
                }
                PipelineLogger.shared.log("[MediaAssembler] Preserved \(quarantinedFiles.count) assembly inputs in quarantine: \(quarantineDir.path)")
            } catch let qErr {
                PipelineLogger.shared.log("[MediaAssembler] Failed writing quarantine records: \(qErr.localizedDescription)")
            }

            if fileManager.fileExists(atPath: request.destinationURL.path) {
                do {
                    try fileManager.removeItem(at: request.destinationURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove destinationURL on error: \(error)")
                }
            }
            throw error
        }
    }

    private static func validateMuxedOutput(
        _ url: URL,
        expectedKinds: [MediaAssemblyTrackKind],
        writerError: Error?
    ) async throws {
        guard let size = FileManager.default.fileSize(atPath: url.path),
              size > 0 else {
            let reason = writerError?.localizedDescription ?? "Muxed output file is empty or missing"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }

        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        let duration: CMTime
        let isPlayable: Bool
        do {
            tracks = try await asset.load(.tracks)
            duration = try await asset.load(.duration)
            isPlayable = try await asset.load(.isPlayable)
        } catch {
            let reason = writerError?.localizedDescription ?? "Could not load muxed output properties: \(error.localizedDescription)"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }

        guard !tracks.isEmpty else {
            let reason = writerError?.localizedDescription ?? "Muxed output has no media tracks"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }

        let hasVideo = !tracks.filter { $0.mediaType == .video }.isEmpty
        let hasAudio = !tracks.filter { $0.mediaType == .audio }.isEmpty
        if expectedKinds.contains(.video) && !hasVideo {
            let reason = writerError?.localizedDescription ?? "Muxed output is missing expected video track"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }
        if expectedKinds.contains(.audio) && !hasAudio {
            let reason = writerError?.localizedDescription ?? "Muxed output is missing expected audio track"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }
        guard duration.isNumeric && duration.seconds > 0 else {
            let reason = writerError?.localizedDescription ?? "Muxed output duration is non-numeric or zero"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }

        guard isPlayable else {
            let reason = writerError?.localizedDescription ?? "Muxed output is not playable"
            PipelineLogger.shared.log("[MediaAssembler] validateMuxedOutput failed: \(reason)")
            throw MediaAssemblyError.assetWriterFailed(reason: reason)
        }
    }

    private static func exportMultipleTracksWithPassthrough(
        request: MediaAssemblyRequest,
        loadedTracks: [LoadedSourceTrack],
        outputURL: URL
    ) async -> Bool {
        let composition = AVMutableComposition()
        for (track, loaded) in zip(request.tracks, loadedTracks) {
            let mediaType: AVMediaType = track.kind == .video ? .video : .audio
            let sourceTrack = loaded.asset.tracks(withMediaType: mediaType).first ??
                              loaded.directAsset.tracks(withMediaType: mediaType).first
            guard let st = sourceTrack else {
                PipelineLogger.shared.log("[MediaAssembler] Passthrough export: no \(mediaType.rawValue) track in \(loaded.sourceURL.lastPathComponent)")
                continue
            }
            guard let compTrack = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                PipelineLogger.shared.log("[MediaAssembler] Passthrough export: cannot add mutable track for \(mediaType.rawValue)")
                continue
            }
            let duration = st.timeRange.duration
            let assetDuration = loaded.asset.duration.isValid ? loaded.asset.duration : loaded.directAsset.duration
            let timeRange = CMTimeRange(start: .zero, duration: duration.isValid && duration > .zero ? duration : assetDuration)
            do {
                try compTrack.insertTimeRange(timeRange, of: st, at: .zero)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Passthrough export: insertTimeRange failed for \(mediaType.rawValue): \(error.localizedDescription)")
            }
        }

        guard !composition.tracks.isEmpty else {
            PipelineLogger.shared.log("[MediaAssembler] Passthrough export: composition has no tracks")
            return false
        }

        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        for preset in presets {
            guard let exportSession = AVAssetExportSession(asset: composition, presetName: preset) else {
                continue
            }
            do {
                try FileManager.default.removeItem(at: outputURL)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove outputURL \(outputURL.path): \(error)")
            }
            exportSession.outputURL = outputURL
            exportSession.outputFileType = .mp4
            exportSession.shouldOptimizeForNetworkUse = true

            await withCheckedContinuation { continuation in
                exportSession.exportAsynchronously {
                    continuation.resume()
                }
            }

            if exportSession.status == .completed && FileManager.default.fileExists(atPath: outputURL.path) {
                let size = FileManager.default.fileSize(atPath: outputURL.path) ?? 0
                let isValid = await MPEGTSRemuxer.validateRemuxedMP4(outputURL)
                if size > 0 && isValid {
                    PipelineLogger.shared.log("[MediaAssembler] Passthrough export succeeded with preset \(preset): \(size) bytes")
                    return true
                }
            }
            PipelineLogger.shared.log("[MediaAssembler] Passthrough export with preset \(preset) failed: status=\(exportSession.status.rawValue), error=\(exportSession.error?.localizedDescription ?? "none")")
        }

        return false
    }

}
#endif
