import Foundation

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Execution boundary for a media assembler. Implementations must not download
/// resources or mutate download state; they consume completed local segment
/// files and return a published, validated output.
public protocol MediaAssemblyExecutor: Sendable {
    func assemble(_ request: MediaAssemblyRequest) async throws -> MediaAssemblyOutput
}


/// Validates and assembles supported clear VOD segment sets.
///
/// The first implementation intentionally supports one compatible track. MPEG-TS
/// inputs are packet-validated before ordered concatenation. Fragmented MP4 inputs
/// require an `ftyp`/`moov` initialization segment and `moof`/`mdat` media fragments;
/// arbitrary MP4 bytes are never blindly published.
public enum MediaAssembler {
    public static func validateInput(
        _ request: MediaAssemblyRequest
    ) throws -> MediaAssemblyValidationReport {
        guard request.sourceLifecycle == .vod else {
            throw MediaAssemblyError.liveSourceNotSupported
        }
        guard request.encryption == .clear else {
            throw MediaAssemblyError.encryptedMediaNotSupported(request.encryption)
        }
        guard request.destinationURL.isFileURL else {
            throw MediaAssemblyError.invalidDestinationURL
        }
        guard request.temporaryDirectoryURL.isFileURL else {
            throw MediaAssemblyError.invalidTemporaryDirectoryURL
        }
        guard !request.destinationURL.path.isEmpty else {
            throw MediaAssemblyError.invalidDestinationURL
        }
        guard !request.temporaryDirectoryURL.path.isEmpty else {
            throw MediaAssemblyError.invalidTemporaryDirectoryURL
        }
        guard !request.tracks.isEmpty else {
            throw MediaAssemblyError.noTracks
        }

        var seenKinds = Set<MediaAssemblyTrackKind>()
        var mediaSegmentCount = 0
        var totalBytes: Int64 = 0
        var hasUnknownByteCount = false

        for track in request.tracks {
            guard seenKinds.insert(track.kind).inserted else {
                throw MediaAssemblyError.duplicateTrack(track.kind)
            }
            guard track.container == request.container else {
                throw MediaAssemblyError.mixedTrackContainers
            }
            guard track.encryption == .clear else {
                throw MediaAssemblyError.encryptedMediaNotSupported(track.encryption)
            }
            guard isSupported(track.container) else {
                throw MediaAssemblyError.unsupportedContainer(track.container)
            }
            try validateMetadata(track.metadata, for: track.kind)

            if request.container == .fragmentedMP4 {
                guard let initializationSegment = track.initializationSegment else {
                    throw MediaAssemblyError.missingInitializationSegment(track.kind)
                }
                try validateSegment(
                    initializationSegment,
                    for: track.kind,
                    expectedRole: .initialization,
                    expectedOrder: nil
                )
                if let byteCount = knownByteCount(for: initializationSegment) {
                    let result = totalBytes.addingReportingOverflow(byteCount)
                    if result.overflow {
                        hasUnknownByteCount = true
                    } else {
                        totalBytes = result.partialValue
                    }
                } else {
                    hasUnknownByteCount = true
                }
            } else if let initializationSegment = track.initializationSegment {
                try validateSegment(
                    initializationSegment,
                    for: track.kind,
                    expectedRole: .initialization,
                    expectedOrder: nil
                )
            }

            guard !track.mediaSegments.isEmpty else {
                throw MediaAssemblyError.noMediaSegments(track.kind)
            }
            for (expectedOrder, segment) in track.mediaSegments.enumerated() {
                try validateSegment(
                    segment,
                    for: track.kind,
                    expectedRole: segment.role,
                    expectedOrder: expectedOrder
                )
                mediaSegmentCount += 1
                if let byteCount = knownByteCount(for: segment) {
                    let result = totalBytes.addingReportingOverflow(byteCount)
                    if result.overflow {
                        hasUnknownByteCount = true
                    } else {
                        totalBytes = result.partialValue
                    }
                } else {
                    hasUnknownByteCount = true
                }
            }
        }

        return MediaAssemblyValidationReport(
            container: request.container,
            trackCount: request.tracks.count,
            mediaSegmentCount: mediaSegmentCount,
            totalInputBytes: hasUnknownByteCount ? nil : totalBytes
        )
    }

    /// Copies validated segments to a temporary output and publishes it only after
    /// the resulting container structure has been checked.
    public static func assemble(
        _ request: MediaAssemblyRequest,
        remuxer: MPEGTSMediaRemuxer = AVFoundationMPEGTSMediaRemuxer()
    ) async throws -> MediaAssemblyOutput {
        let validation = try validateInput(request)
        if request.tracks.count > 1 {
#if canImport(AVFoundation)
            return try await assembleMultipleTracks(request, validation: validation)
#else
            throw MediaAssemblyError.muxingUnavailable
#endif
        }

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

        let temporaryOutput = request.temporaryDirectoryURL
            .appendingPathComponent("assembly-\(UUID().uuidString).part", isDirectory: false)
        defer {
            do {
                try fileManager.removeItem(at: temporaryOutput)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove temporaryOutput \(temporaryOutput.path): \(error)")
            }
        }

        do {
            let track = request.tracks[0]
            try await assembleTrack(
                track,
                container: request.container,
                temporaryDirectoryURL: request.temporaryDirectoryURL,
                destinationURL: temporaryOutput
            )
        } catch let error as MediaAssemblyError {
            throw error
        } catch {
            throw MediaAssemblyError.fileOperationFailed
        }

        guard validateOutput(temporaryOutput, container: request.container) else {
            throw MediaAssemblyError.invalidMediaData(request.container)
        }

        do {
            let parentDir = request.destinationURL.deletingLastPathComponent()
            try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(parentDir, fileManager: fileManager)

            let stagingPublishedURL: URL
            var publishedDestinationURL = request.destinationURL
            var finalContainer = request.container
            var needsRemuxCleanup = false
            if request.container == .mpegTS && request.destinationURL.pathExtension.lowercased() == "mp4" {
                #if canImport(AVFoundation)
                let remuxStaging = parentDir.appendingPathComponent(".remux-\(UUID().uuidString).mp4")
                do {
                    try await remuxer.remux(sourceTSURL: temporaryOutput, destinationMP4URL: remuxStaging)
                    stagingPublishedURL = remuxStaging
                    needsRemuxCleanup = true
                    finalContainer = .fragmentedMP4
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] MPEG-TS remux to MP4 failed: \(error.localizedDescription). Preserving valid MPEG-TS assembly as output.")
                    stagingPublishedURL = temporaryOutput
                    publishedDestinationURL = request.destinationURL.deletingPathExtension().appendingPathExtension("ts")
                    finalContainer = .mpegTS
                }
                #else
                stagingPublishedURL = temporaryOutput
                #endif
            } else {
                stagingPublishedURL = temporaryOutput
            }
            defer {
                if needsRemuxCleanup {
                    do {
                        try fileManager.removeItem(at: stagingPublishedURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove stagingPublishedURL \(stagingPublishedURL.path): \(error)")
                    }
                }
            }

            guard let stagingBytes = fileManager.fileSize(atPath: stagingPublishedURL.path), stagingBytes > 0 else {
                throw MediaAssemblyError.fileOperationFailed
            }

            if fileManager.fileExists(atPath: publishedDestinationURL.path) {
                #if canImport(Darwin)
                do {
                    _ = try fileManager.replaceItemAt(publishedDestinationURL, withItemAt: stagingPublishedURL, backupItemName: nil, options: [])
                    let destHandle = try FileHandle(forWritingTo: publishedDestinationURL)
                    defer {
                        do {
                            try destHandle.close()
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                        }
                    }
                    try destHandle.synchronize()
                } catch {
                    // Non-destructive fallback: preserve existing destination if move fails
                    let backupURL = publishedDestinationURL.deletingLastPathComponent()
                        .appendingPathComponent(".backup-\(UUID().uuidString)-\(publishedDestinationURL.lastPathComponent)")
                    try fileManager.moveItem(at: publishedDestinationURL, to: backupURL)
                    do {
                        try fileManager.moveItem(at: stagingPublishedURL, to: publishedDestinationURL)
                        let destHandle = try FileHandle(forWritingTo: publishedDestinationURL)
                        defer {
                            do {
                                try destHandle.close()
                            } catch {
                                PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                            }
                        }
                        try destHandle.synchronize()
                        do {
                            try fileManager.removeItem(at: backupURL)
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to remove backupURL \(backupURL.path): \(error)")
                        }
                    } catch {
                        do {
                            try fileManager.removeItem(at: publishedDestinationURL)
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to remove publishedDestinationURL: \(error)")
                        }
                        do {
                            try fileManager.moveItem(at: backupURL, to: publishedDestinationURL)
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to restore backupURL \(backupURL.path): \(error)")
                        }
                        throw error
                    }
                }
                #else
                let backupURL = publishedDestinationURL.deletingLastPathComponent()
                    .appendingPathComponent(".backup-\(UUID().uuidString)-\(publishedDestinationURL.lastPathComponent)")
                try fileManager.moveItem(at: publishedDestinationURL, to: backupURL)
                do {
                    try fileManager.moveItem(at: stagingPublishedURL, to: publishedDestinationURL)
                    let destHandle = try FileHandle(forWritingTo: publishedDestinationURL)
                    defer {
                        do {
                            try destHandle.close()
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                        }
                    }
                    try destHandle.synchronize()
                    do {
                        try fileManager.removeItem(at: backupURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove backupURL \(backupURL.path): \(error)")
                    }
                } catch {
                    do {
                        try fileManager.removeItem(at: publishedDestinationURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove publishedDestinationURL: \(error)")
                    }
                    do {
                        try fileManager.moveItem(at: backupURL, to: publishedDestinationURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to restore backupURL \(backupURL.path): \(error)")
                    }
                    throw error
                }
                #endif
            } else {
                try fileManager.moveItem(at: stagingPublishedURL, to: publishedDestinationURL)
                do {
                    let destHandle = try FileHandle(forWritingTo: publishedDestinationURL)
                    defer {
                        do {
                            try destHandle.close()
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                        }
                    }
                    try destHandle.synchronize()
                } catch {
                    do {
                        try fileManager.removeItem(at: publishedDestinationURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove publishedDestinationURL: \(error)")
                    }
                    throw error
                }
            }

            guard let byteCount = fileManager.fileSize(atPath: publishedDestinationURL.path), byteCount > 0 else {
                throw MediaAssemblyError.fileOperationFailed
            }

            // Validate the final published file on disk (structural integrity)
            let validationOutcome = MediaIntegrityValidator.validateStructure(
                fileURL: publishedDestinationURL,
                container: finalContainer
            )
            guard validationOutcome.isConfirmedValid else {
                let reason = validationOutcome.failureReason ?? "Published media failed structural validation"
                PipelineLogger.shared.log("[MediaAssembler] Final published file validation failed: \(reason)")
                quarantineFailedPublishedFile(fileURL: publishedDestinationURL, reason: reason, container: finalContainer)
                throw MediaAssemblyError.finalValidationFailed(reason: reason)
            }

            #if canImport(AVFoundation)
            let playability = await MediaIntegrityValidator.checkAVFoundationPlayability(fileURL: publishedDestinationURL)
            let isPlayableConfirmed: Bool? = playability.isPlayable
            let details = playability.isPlayable
                ? "Published file validated and confirmed playable: \(byteCount) bytes"
                : "Published file structurally valid (\(byteCount) bytes); AVFoundation: \(playability.reason ?? "not confirmed playable")"
            #else
            let isPlayableConfirmed: Bool? = nil
            let details = "Published file structurally valid: \(byteCount) bytes"
            #endif

            PipelineLogger.shared.log("[MediaAssembler] assemble completed: outputURL=\(publishedDestinationURL.path), byteCount=\(byteCount), pathExtension=\(publishedDestinationURL.pathExtension)")
            let publishedReport = MediaAssemblyValidationReport(
                container: finalContainer,
                trackCount: request.tracks.count,
                mediaSegmentCount: validation.mediaSegmentCount,
                totalInputBytes: validation.totalInputBytes,
                isReadyForAssembly: true,
                isStructurallyValid: true,
                isPlayableConfirmed: isPlayableConfirmed,
                validationDetails: details,
                state: .outputValidated
            )
            return MediaAssemblyOutput(
                destinationURL: publishedDestinationURL,
                container: finalContainer,
                trackCount: request.tracks.count,
                byteCount: byteCount,
                validation: publishedReport
            )
        } catch let error as MediaAssemblyError {
            throw error
        } catch {
            throw MediaAssemblyError.fileOperationFailed
        }
    }

#if canImport(AVFoundation)
    static func publishOutput(
        from temporaryURL: URL,
        to destinationURL: URL
    ) throws {
        let fileManager = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(parentDir, fileManager: fileManager)

        if fileManager.fileExists(atPath: destinationURL.path) {
            #if canImport(Darwin)
            do {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL, backupItemName: nil, options: [])
                let destHandle = try FileHandle(forWritingTo: destinationURL)
                defer {
                    do {
                        try destHandle.close()
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                    }
                }
                try destHandle.synchronize()
            } catch {
                // Non-destructive fallback: preserve existing destination if move fails
                let backupURL = destinationURL.deletingLastPathComponent()
                    .appendingPathComponent(".backup-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
                try fileManager.moveItem(at: destinationURL, to: backupURL)
                do {
                    try fileManager.moveItem(at: temporaryURL, to: destinationURL)
                    let destHandle = try FileHandle(forWritingTo: destinationURL)
                    defer {
                        do {
                            try destHandle.close()
                        } catch {
                            PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                        }
                    }
                    try destHandle.synchronize()
                    do {
                        try fileManager.removeItem(at: backupURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove backupURL \(backupURL.path): \(error)")
                    }
                } catch {
                    do {
                        try fileManager.removeItem(at: destinationURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to remove destinationURL \(destinationURL.path): \(error)")
                    }
                    do {
                        try fileManager.moveItem(at: backupURL, to: destinationURL)
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to restore backupURL \(backupURL.path): \(error)")
                    }
                    throw error
                }
            }
            #else
            let backupURL = destinationURL.deletingLastPathComponent()
                .appendingPathComponent(".backup-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
            try fileManager.moveItem(at: destinationURL, to: backupURL)
            do {
                try fileManager.moveItem(at: temporaryURL, to: destinationURL)
                let destHandle = try FileHandle(forWritingTo: destinationURL)
                defer {
                    do {
                        try destHandle.close()
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                    }
                }
                try destHandle.synchronize()
                do {
                    try fileManager.removeItem(at: backupURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove backupURL \(backupURL.path): \(error)")
                }
            } catch {
                do {
                    try fileManager.removeItem(at: destinationURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove destinationURL \(destinationURL.path): \(error)")
                }
                do {
                    try fileManager.moveItem(at: backupURL, to: destinationURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to restore backupURL \(backupURL.path): \(error)")
                }
                throw error
            }
            #endif
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destinationURL)
            do {
                let destHandle = try FileHandle(forWritingTo: destinationURL)
                defer {
                    do {
                        try destHandle.close()
                    } catch {
                        PipelineLogger.shared.log("[MediaAssembler] Failed to close destHandle: \(error)")
                    }
                }
                try destHandle.synchronize()
            } catch {
                do {
                    try fileManager.removeItem(at: destinationURL)
                } catch {
                    PipelineLogger.shared.log("[MediaAssembler] Failed to remove destinationURL: \(error)")
                }
                throw error
            }
        }
    }

    private static func assembleMultipleTracks(
        _ request: MediaAssemblyRequest,
        validation: MediaAssemblyValidationReport
    ) async throws -> MediaAssemblyOutput {
        try await MultiTrackMediaMuxer.assembleMultipleTracks(request, validation: validation)
    }

    public static func remuxMPEGTSFileToMP4(sourceTSURL: URL, destinationMP4URL: URL) async throws {
        try await MPEGTSRemuxer.remuxMPEGTSFileToMP4(sourceTSURL: sourceTSURL, destinationMP4URL: destinationMP4URL)
    }
#endif

    private static func isSupported(_ container: MediaAssemblyContainer) -> Bool {
        switch container {
        case .mpegTS, .fragmentedMP4, .ttml, .webVTT, .text, .rawText:
            return true
        }
    }

    private static func validateMetadata(
        _ metadata: MediaAssemblyTrackMetadata,
        for kind: MediaAssemblyTrackKind
    ) throws {
        if let timescale = metadata.timescale, timescale <= 0 {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
        if let duration = metadata.duration, (!duration.isFinite || duration < 0) {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
        if let sampleRate = metadata.sampleRate, sampleRate <= 0 {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
        if let channelCount = metadata.channelCount, channelCount <= 0 {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
        if let pixelWidth = metadata.pixelWidth, pixelWidth <= 0 {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
        if let pixelHeight = metadata.pixelHeight, pixelHeight <= 0 {
            throw MediaAssemblyError.invalidTrackMetadata(kind)
        }
    }

    private static func validateSegment(
        _ segment: MediaAssemblySegment,
        for kind: MediaAssemblyTrackKind,
        expectedRole: MediaAssemblySegmentRole?,
        expectedOrder: Int?
    ) throws {
        if let expectedRole {
            guard segment.role == expectedRole else {
                throw MediaAssemblyError.invalidSegmentRole(kind)
            }
        }
        guard segment.fileURL.isFileURL, !segment.fileURL.path.isEmpty else {
            throw MediaAssemblyError.invalidSegmentFileURL(kind, order: segment.order)
        }
        guard segment.isComplete else {
            throw MediaAssemblyError.incompleteSegment(kind, order: segment.order)
        }
        guard segment.order >= 0 else {
            throw MediaAssemblyError.invalidSegmentOrder(kind)
        }
        if let expectedOrder, segment.order != expectedOrder {
            throw MediaAssemblyError.invalidSegmentOrder(kind)
        }
        if let expectedByteCount = segment.expectedByteCount, expectedByteCount <= 0 {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }
        if let actualByteCount = segment.actualByteCount, actualByteCount <= 0 {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }
        if let expectedByteCount = segment.expectedByteCount,
           let actualByteCount = segment.actualByteCount,
           expectedByteCount != actualByteCount {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }
    }

    private static func knownByteCount(for segment: MediaAssemblySegment) -> Int64? {
        segment.actualByteCount ?? segment.expectedByteCount
    }

    private static func hasDifferingInitializationSegments(in periods: [MediaAssemblyTrackPeriod]) -> Bool {
        guard periods.count > 1 else { return false }
        guard let firstInit = periods.first?.initializationSegment else { return false }
        let fileManager = FileManager.default
        let firstSize = fileManager.fileSize(atPath: firstInit.fileURL.path) ?? firstInit.actualByteCount ?? firstInit.expectedByteCount
        let firstData: Data
        do {
            firstData = try Data(contentsOf: firstInit.fileURL, options: .mappedIfSafe)
        } catch {
            PipelineLogger.shared.log("[MediaAssembler] Failed to read first init segment (\(firstInit.fileURL.lastPathComponent)): \(error)")
            return true
        }

        for period in periods.dropFirst() {
            guard let nextInit = period.initializationSegment else { return true }
            let nextSize = fileManager.fileSize(atPath: nextInit.fileURL.path) ?? nextInit.actualByteCount ?? nextInit.expectedByteCount
            if let firstSize, let nextSize, firstSize != nextSize {
                return true
            }
            let nextData: Data
            do {
                nextData = try Data(contentsOf: nextInit.fileURL, options: .mappedIfSafe)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to read period init segment (\(nextInit.fileURL.lastPathComponent)): \(error)")
                return true
            }
            if firstData != nextData {
                return true
            }
        }
        return false
    }

    static func assembleTrack(
        _ track: MediaAssemblyTrack,
        container: MediaAssemblyContainer,
        temporaryDirectoryURL: URL,
        destinationURL: URL
    ) async throws {
        let fileManager = FileManager.default
        let periods = track.periods

        if container == .fragmentedMP4 && periods.count > 1 {
            let differingInits = hasDifferingInitializationSegments(in: periods)

            var periodPartURLs: [URL] = []
            defer {
                for partURL in periodPartURLs {
                    removeItemLogged(at: partURL, context: "period part cleanup")
                }
            }

            for period in periods {
                let partURL = temporaryDirectoryURL
                    .appendingPathComponent("period-part-\(period.periodIndex)-\(UUID().uuidString).mp4")
                guard fileManager.createFile(atPath: partURL.path, contents: nil) else {
                    throw MediaAssemblyError.fileOperationFailed
                }
                let handle = try FileHandle(forWritingTo: partURL)
                defer { closeHandleLogged(handle, context: "period part write") }
                if let initSeg = period.initializationSegment {
                    try copyValidatedSegment(
                        initSeg,
                        kind: track.kind,
                        container: container,
                        output: handle
                    )
                }
                for seg in period.mediaSegments {
                    try copyValidatedSegment(
                        seg,
                        kind: track.kind,
                        container: container,
                        output: handle
                    )
                }
                try handle.synchronize()
                periodPartURLs.append(partURL)
            }

            #if canImport(AVFoundation)
            do {
                if let remuxed = try await remuxPeriodFilesWithAVFoundation(
                    periodURLs: periodPartURLs,
                    kind: track.kind,
                    temporaryDirectoryURL: temporaryDirectoryURL,
                    outputURL: destinationURL
                ), remuxed {
                    return
                }
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] remuxPeriodFilesWithAVFoundation failed: \(error.localizedDescription)")
            }
            #endif

            // If periods have differing initialization segments (differing codecs or track parameters),
            // we must NOT fall back to concatenating Period 0's initialization with other periods' media segments.
            // That would produce an invalid or misleading output file.
            if differingInits {
                #if canImport(AVFoundation)
                throw MediaAssemblyError.differingInitializationSegmentsNotSupported(track.kind)
                #else
                throw MediaAssemblyError.muxingUnavailable
                #endif
            }

            // Box-level structural assembly is only valid when initialization segments across all periods are identical:
            guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
                throw MediaAssemblyError.fileOperationFailed
            }
            let outputHandle = try FileHandle(forWritingTo: destinationURL)
            defer { closeHandleLogged(outputHandle, context: "multi-period output write") }

            if let initSeg = periods[0].initializationSegment {
                try copyValidatedSegment(
                    initSeg,
                    kind: track.kind,
                    container: container,
                    output: outputHandle
                )
            }
            for period in periods {
                for seg in period.mediaSegments {
                    try copyValidatedSegment(
                        seg,
                        kind: track.kind,
                        container: container,
                        output: outputHandle
                    )
                }
            }
            try outputHandle.synchronize()
        } else {
            guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
                throw MediaAssemblyError.fileOperationFailed
            }
            let handle = try FileHandle(forWritingTo: destinationURL)
            defer { closeHandleLogged(handle, context: "single-period output write") }
            if let initialization = track.initializationSegment {
                try copyValidatedSegment(
                    initialization,
                    kind: track.kind,
                    container: container,
                    output: handle
                )
            }
            for segment in track.mediaSegments {
                if segment.role == .initialization {
                    continue
                }
                try copyValidatedSegment(
                    segment,
                    kind: track.kind,
                    container: container,
                    output: handle
                )
            }
            try handle.synchronize()
        }
    }

#if canImport(AVFoundation)
    private static func remuxPeriodFilesWithAVFoundation(
        periodURLs: [URL],
        kind: MediaAssemblyTrackKind,
        temporaryDirectoryURL: URL,
        outputURL: URL
    ) async throws -> Bool? {
        guard periodURLs.count > 1 else { return false }

        let composition = AVMutableComposition()
        let mediaType: AVMediaType = kind == .video ? .video : .audio
        guard let compTrack = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return false
        }

        var currentTime = CMTime.zero
        for periodURL in periodURLs {
            let asset = AVURLAsset(url: periodURL)
            let tracks = (await tryLoggedAsync({ try await asset.loadTracks(withMediaType: mediaType) })) ?? []
            guard let srcTrack = tracks.first else {
                return nil
            }
            let duration = (await tryLoggedAsync({ try await asset.load(.duration) })) ?? .zero
            guard duration.isNumeric && duration.seconds > 0 else {
                return nil
            }
            let timeRange = CMTimeRange(start: .zero, duration: duration)
            do {
                try compTrack.insertTimeRange(timeRange, of: srcTrack, at: currentTime)
                currentTime = CMTimeAdd(currentTime, duration)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] remuxPeriodFilesWithAVFoundation insertTimeRange failed: \(error)")
                return nil
            }
        }

        guard currentTime.seconds > 0 else { return nil }

        let fileManager = FileManager.default
        let stagingExport = temporaryDirectoryURL.appendingPathComponent("remux-export-\(UUID().uuidString).mp4")
        defer { removeItemLogged(at: stagingExport, context: "remux staging cleanup") }

        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        for preset in presets {
            if fileManager.fileExists(atPath: stagingExport.path) {
                removeItemLogged(at: stagingExport, context: "remux staging reset")
            }
            guard let exportSession = AVAssetExportSession(asset: composition, presetName: preset) else {
                continue
            }
            exportSession.outputURL = stagingExport
            exportSession.outputFileType = .mp4
            exportSession.shouldOptimizeForNetworkUse = true

            await withCheckedContinuation { continuation in
                exportSession.exportAsynchronously {
                    continuation.resume()
                }
            }

            if exportSession.status == .completed && fileManager.fileExists(atPath: stagingExport.path) {
                let size = fileManager.fileSize(atPath: stagingExport.path) ?? 0
                if size > 0 && validateOutput(stagingExport, container: .fragmentedMP4) {
                    if fileManager.fileExists(atPath: outputURL.path) {
                        removeItemLogged(at: outputURL, context: "remux output replace")
                    }
                    try fileManager.moveItem(at: stagingExport, to: outputURL)
                    PipelineLogger.shared.log("[MediaAssembler] Multi-period remux succeeded with preset \(preset): \(size) bytes")
                    return true
                }
            }
        }
        return nil
    }
#endif

    private static func copyValidatedSegment(
        _ segment: MediaAssemblySegment,
        kind: MediaAssemblyTrackKind,
        container: MediaAssemblyContainer,
        output: FileHandle
    ) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: segment.fileURL.path),
              let actualSize = fileManager.fileSize(atPath: segment.fileURL.path),
              actualSize > 0 else {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }
        if let expected = segment.expectedByteCount, expected != actualSize {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }
        if let declaredActual = segment.actualByteCount, declaredActual != actualSize {
            throw MediaAssemblyError.invalidSegmentSize(kind, order: segment.order)
        }

        switch container {
        case .mpegTS:
            guard validateMPEGTSFile(segment.fileURL) else {
                throw MediaAssemblyError.invalidMediaData(container)
            }
        case .fragmentedMP4:
            let required: Set<String> = segment.role == .initialization
                ? ["ftyp", "moov"]
                : ["moof", "mdat"]
            guard validateISOBaseMediaFile(segment.fileURL, requiredBoxes: required) else {
                throw MediaAssemblyError.invalidMediaData(container)
            }
        case .ttml, .webVTT, .text, .rawText:
            break
        }

        guard let input = openFileForReadingLogged(segment.fileURL, context: "copyValidatedSegment") else {
            throw MediaAssemblyError.fileOperationFailed
        }
        defer { closeHandleLogged(input, context: "copyValidatedSegment") }
        while true {
            let chunk = try input.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
        }
    }

    private static func quarantineFailedPublishedFile(
        fileURL: URL,
        reason: String,
        container: MediaAssemblyContainer
    ) {
        let fileManager = FileManager.default
        let quarantineDir = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".media-quarantine-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: quarantineDir, withIntermediateDirectories: true)
            let dest = quarantineDir.appendingPathComponent("invalid-output-\(fileURL.lastPathComponent)")
            if fileManager.fileExists(atPath: fileURL.path) {
                try fileManager.moveItem(at: fileURL, to: dest)
            }
            let record = MediaQuarantineRecord(
                timestamp: ISO8601DateFormatter().string(from: Date()),
                reason: reason,
                destinationURL: fileURL.path,
                container: container.rawValue,
                expectedTrackKinds: ["unknown"],
                quarantinedFiles: [dest.lastPathComponent],
                validationDetails: reason
            )
            do {
                let data = try JSONEncoder().encode(record)
                try DurableStorage.writeAtomically(data, to: quarantineDir.appendingPathComponent("quarantine-info.json"))
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to write quarantine info: \(error)")
            }
            PipelineLogger.shared.log("[MediaAssembler] Quarantined invalid published output to \(quarantineDir.path)")
        } catch {
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                PipelineLogger.shared.log("[MediaAssembler] Failed to remove fileURL \(fileURL.path): \(error)")
            }
        }
    }

    static func validateOutput(_ url: URL, container: MediaAssemblyContainer) -> Bool {
        MediaIntegrityValidator.validateStructure(fileURL: url, container: container).isConfirmedValid
    }

    static func openFileForReadingLogged(_ url: URL, context: String) -> FileHandle? {
        do {
            return try FileHandle(forReadingFrom: url)
        } catch {
            PipelineLogger.shared.log("[MediaAssembler] Failed to open \(url.lastPathComponent) (\(context)): \(error)")
            return nil
        }
    }

    static func closeHandleLogged(_ handle: FileHandle, context: String) {
        do {
            try handle.close()
        } catch {
            PipelineLogger.shared.log("[MediaAssembler] Failed to close handle (\(context)): \(error)")
        }
    }

    private static func removeItemLogged(at url: URL, context: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            PipelineLogger.shared.log("[MediaAssembler] Failed to remove \(url.lastPathComponent) (\(context)): \(error)")
        }
    }

    private static func validateMPEGTSFile(_ url: URL) -> Bool {
        guard let size = FileManager.default.fileSize(atPath: url.path),
              size > 0,
              size % 188 == 0,
              let handle = openFileForReadingLogged(url, context: "validateMPEGTSFile") else {
            return false
        }
        defer { closeHandleLogged(handle, context: "validateMPEGTSFile") }
        let packetsPerBuffer = 256
        let bufferSize = 188 * packetsPerBuffer
        do {
            while true {
                guard let chunk = try handle.read(upToCount: bufferSize), !chunk.isEmpty else { break }
                guard chunk.count % 188 == 0 else { return false }
                let packetCount = chunk.count / 188
                for i in 0..<packetCount {
                    guard chunk[i * 188] == 0x47 else { return false }
                }
            }
            return true
        } catch {
            return false
        }
    }

    private static func validateISOBaseMediaFile(
        _ url: URL,
        requiredBoxes: Set<String>
    ) -> Bool {
        guard let fileSizeInt = FileManager.default.fileSize(atPath: url.path),
              fileSizeInt > 0,
              let handle = openFileForReadingLogged(url, context: "validateISOBaseMediaFile") else {
            return false
        }
        defer { closeHandleLogged(handle, context: "validateISOBaseMediaFile") }

        let fileSize = UInt64(fileSizeInt)

        var offset: UInt64 = 0
        var boxes = Set<String>()
        do {
            while offset < fileSize {
                guard fileSize - offset >= 8 else { return false }
                try handle.seek(toOffset: offset)
                let header = try handle.read(upToCount: 8) ?? Data()
                guard header.count == 8 else { return false }
                var boxSize = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 |
                    UInt64(header[2]) << 8 | UInt64(header[3])
                let type = String(bytes: header[4...7], encoding: .ascii) ?? ""
                guard !type.isEmpty else { return false }
                var headerSize: UInt64 = 8
                if boxSize == 1 {
                    guard fileSize - offset >= 16 else { return false }
                    let extended = try handle.read(upToCount: 8) ?? Data()
                    guard extended.count == 8 else { return false }
                    boxSize = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                    headerSize = 16
                } else if boxSize == 0 {
                    boxSize = fileSize - offset
                }
                guard boxSize >= headerSize, boxSize <= fileSize - offset else { return false }
                boxes.insert(type)
                offset += boxSize
            }
            return requiredBoxes.isSubset(of: boxes)
        } catch {
            return false
        }
    }
}

/// Adapter for callers that use the common media-assembly executor boundary.
public struct FileMediaAssemblyExecutor: MediaAssemblyExecutor, Sendable {
    public init() {}

    public func assemble(_ request: MediaAssemblyRequest) async throws -> MediaAssemblyOutput {
        try await MediaAssembler.assemble(request)
    }
}
