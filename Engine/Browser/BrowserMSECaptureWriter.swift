#if !APP_STORE
import Foundation

/// Native receiver for ordered MSE segment chunks. Bytes are written to staging
/// segment files immediately; reconstruction runs only when the user stops or
/// the page signals end-of-stream.
public actor BrowserMSECaptureWriter {
    private struct TrackState {
        let mimeType: String
        let kind: BrowserMSECaptureTrackKind
        var openSegmentIndex: Int?
        var openHandle: FileHandle?
        var openURL: URL?
        var openBytes: Int64
        var nextExpectedSegmentIndex: Int
        var initializationURL: URL?
        var initializationByteCount: Int64?
        var mediaSegments: [(url: URL, bytes: Int64)]
    }

    private struct Session {
        let metadata: BrowserMSECaptureMetadata
        let support: BrowserMSECaptureSupport
        let stagingDirectoryURL: URL
        var tracks: [Int: TrackState]
        var bytesCaptured: Int64
        var segmentCount: Int
        var nextChunkIndex: Int
        var nextChunkOffset: Int64
        var appendSequence: [BrowserMSECaptureAppendEvent]
        var lifecycle: BrowserMSECaptureLifecycle
    }

    private let destinationDirectoryURL: URL
    private let limits: BrowserMSECaptureLimits
    private var sessions: [String: Session] = [:]

    public init(
        destinationDirectoryURL: URL,
        limits: BrowserMSECaptureLimits = .default
    ) {
        self.destinationDirectoryURL = destinationDirectoryURL
        self.limits = limits
    }

    public func begin(metadata: BrowserMSECaptureMetadata) throws -> BrowserMSECaptureSnapshot {
        guard validCaptureID(metadata.captureID) else {
            throw BrowserMSECaptureError.invalidCaptureID
        }
        guard !sessions.keys.contains(metadata.captureID) else {
            throw BrowserMSECaptureError.captureAlreadyComplete
        }

        let support = BrowserMSECaptureSupportClassifier.evaluate(
            mimeTypes: metadata.mimeTypes,
            isPotentiallyProtected: metadata.isPotentiallyProtected
        )
        if support.status == .protectedMedia {
            throw BrowserMSECaptureError.protectedMedia
        }
        guard support.isCapturable else {
            throw BrowserMSECaptureError.unsupportedSession
        }

        let staging = destinationDirectoryURL
            .appendingPathComponent("MSECaptures", isDirectory: true)
            .appendingPathComponent(metadata.captureID, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw BrowserMSECaptureError.fileOperationFailed
        }

        var tracks: [Int: TrackState] = [:]
        for (index, mime) in metadata.mimeTypes.enumerated() {
            tracks[index] = TrackState(
                mimeType: mime,
                kind: BrowserMSECaptureSupportClassifier.trackKind(for: mime),
                openSegmentIndex: nil,
                openHandle: nil,
                openURL: nil,
                openBytes: 0,
                nextExpectedSegmentIndex: 0,
                initializationURL: nil,
                initializationByteCount: nil,
                mediaSegments: []
            )
        }

        sessions[metadata.captureID] = Session(
            metadata: metadata,
            support: support,
            stagingDirectoryURL: staging,
            tracks: tracks,
            bytesCaptured: 0,
            segmentCount: 0,
            nextChunkIndex: 0,
            nextChunkOffset: 0,
            appendSequence: [],
            lifecycle: .capturing
        )

        let recoveryRecord = BrowserMSECaptureRecoveryRecord(
            captureID: metadata.captureID,
            mediaSourceURL: metadata.mediaSourceURL,
            documentID: metadata.documentID,
            mimeTypes: metadata.mimeTypes,
            bytesCaptured: 0,
            segmentCount: 0,
            lifecycle: .capturing,
            stagingDirectoryURL: staging
        )
        persistRecoveryRecord(recoveryRecord)

        return BrowserMSECaptureSnapshot(
            captureID: metadata.captureID,
            bytesCaptured: 0,
            segmentCount: 0,
            lifecycle: .capturing,
            supportReason: support.reason,
            temporaryDirectoryURL: staging
        )
    }

    public func appendChunk(
        captureID: String,
        chunkIndex: Int,
        offset: Int64,
        trackIndex: Int,
        segmentIndex: Int,
        data: Data,
        sha256: String,
        isSegmentEnd: Bool,
        timestampOffset: Double? = nil,
        appendTimestamp: Double? = nil
    ) throws -> BrowserMSECaptureSnapshot {
        guard var session = sessions[captureID] else {
            throw BrowserMSECaptureError.unknownCapture
        }
        guard session.lifecycle == .capturing else {
            throw BrowserMSECaptureError.captureAlreadyComplete
        }

        do {
            guard chunkIndex == session.nextChunkIndex else {
                throw BrowserMSECaptureError.invalidChunkIndex
            }
            guard offset == session.nextChunkOffset else {
                throw BrowserMSECaptureError.invalidChunkOffset
            }
            guard !data.isEmpty, data.count <= limits.maximumChunkBytes else {
                throw BrowserMSECaptureError.chunkTooLarge
            }
            guard session.bytesCaptured <= limits.maximumBytes - Int64(data.count) else {
                throw BrowserMSECaptureError.sizeLimitExceeded
            }
            guard sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else {
                throw BrowserMSECaptureError.invalidChecksum
            }
            guard EngineSHA256.hash(data: data).caseInsensitiveCompare(sha256) == .orderedSame else {
                throw BrowserMSECaptureError.checksumMismatch
            }
            guard var track = session.tracks[trackIndex] else {
                throw BrowserMSECaptureError.unsupportedSession
            }
            if segmentIndex < 0 || segmentIndex > track.nextExpectedSegmentIndex {
                throw BrowserMSECaptureError.invalidSegmentIndex
            }
            if track.mediaSegments.count + (track.initializationURL == nil ? 0 : 1) >= limits.maximumSegmentsPerTrack {
                throw BrowserMSECaptureError.tooManySegments
            }

            if track.openSegmentIndex != segmentIndex {
                try closeOpenSegment(track: &track, container: session.support.container)
                guard segmentIndex == track.nextExpectedSegmentIndex else {
                    throw BrowserMSECaptureError.invalidSegmentIndex
                }
                let segmentURL = session.stagingDirectoryURL
                    .appendingPathComponent("track-\(trackIndex)-seg-\(segmentIndex).part", isDirectory: false)
                do {
                    try FileManager.default.removeItem(at: segmentURL)
                } catch {
                    PipelineLogger.shared.log(stage: .browser, message: "Failed to remove pre-existing segmentURL \(segmentURL.path): \(error)")
                }
                guard FileManager.default.createFile(atPath: segmentURL.path, contents: nil) else {
                    throw BrowserMSECaptureError.fileOperationFailed
                }
                track.openHandle = try FileHandle(forWritingTo: segmentURL)
                track.openURL = segmentURL
                track.openSegmentIndex = segmentIndex
                track.openBytes = 0
            }

            guard let handle = track.openHandle else {
                throw BrowserMSECaptureError.fileOperationFailed
            }
            try handle.write(contentsOf: data)
            track.openBytes += Int64(data.count)
            session.bytesCaptured += Int64(data.count)
            session.nextChunkIndex += 1
            session.nextChunkOffset += Int64(data.count)
            session.appendSequence.append(BrowserMSECaptureAppendEvent(
                chunkIndex: chunkIndex,
                trackIndex: trackIndex,
                segmentIndex: segmentIndex,
                byteCount: Int64(data.count),
                timestampOffset: timestampOffset,
                appendTimestamp: appendTimestamp
            ))

            if isSegmentEnd {
                try closeOpenSegment(track: &track, container: session.support.container)
                session.segmentCount += 1
            }

            session.tracks[trackIndex] = track
            sessions[captureID] = session

            let recoveryRecord = BrowserMSECaptureRecoveryRecord(
                captureID: captureID,
                mediaSourceURL: session.metadata.mediaSourceURL,
                documentID: session.metadata.documentID,
                mimeTypes: session.metadata.mimeTypes,
                bytesCaptured: session.bytesCaptured,
                segmentCount: session.segmentCount,
                lifecycle: .capturing,
                stagingDirectoryURL: session.stagingDirectoryURL,
                updatedAt: Date()
            )
            persistRecoveryRecord(recoveryRecord)

            return snapshot(for: session)
        } catch let error as BrowserMSECaptureError {
            abort(captureID: captureID)
            throw error
        } catch {
            abort(captureID: captureID)
            throw BrowserMSECaptureError.fileOperationFailed
        }
    }

    /// Finalizes open segments, runs MediaAssembler validation, and only then
    /// publishes a reconstructed file. Captured bytes alone are never success.
    public func complete(captureID: String) async throws -> BrowserMSECaptureSnapshot {
        guard var session = sessions[captureID] else {
            throw BrowserMSECaptureError.unknownCapture
        }
        guard session.lifecycle == .capturing else {
            throw BrowserMSECaptureError.captureAlreadyComplete
        }

        do {
            for key in session.tracks.keys.sorted() {
                guard var track = session.tracks[key] else { continue }
                try closeOpenSegment(track: &track, container: session.support.container)
                session.tracks[key] = track
            }
            session.lifecycle = .reconstructing
            sessions[captureID] = session

            let output = try await reconstruct(session: session)
            session.lifecycle = .completed
            let result = BrowserMSECaptureSnapshot(
                captureID: captureID,
                bytesCaptured: session.bytesCaptured,
                segmentCount: session.segmentCount,
                lifecycle: .completed,
                supportReason: session.support.reason,
                reconstructedURL: output,
                temporaryDirectoryURL: session.stagingDirectoryURL,
                bufferMetadata: bufferMetadata(for: session),
                appendSequence: session.appendSequence
            )
            cleanupStaging(session: session, keepOutput: output)
            sessions.removeValue(forKey: captureID)
            return result
        } catch let error as BrowserMSECaptureError {
            abort(captureID: captureID)
            throw error
        } catch {
            abort(captureID: captureID)
            throw BrowserMSECaptureError.reconstructionFailed
        }
    }

    public func cancel(captureID: String) {
        abort(captureID: captureID)
    }

    private func closeOpenSegment(
        track: inout TrackState,
        container: BrowserMSECaptureContainerHint
    ) throws {
        guard let handle = track.openHandle, let url = track.openURL else {
            track.openSegmentIndex = nil
            return
        }
        try handle.synchronize()
        try handle.close()
        track.openHandle = nil

        let bytes = track.openBytes
        guard bytes > 0 else {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                PipelineLogger.shared.log(stage: .browser, message: "Failed to remove empty segment url \(url.path): \(error)")
            }
            track.openURL = nil
            track.openSegmentIndex = nil
            track.openBytes = 0
            return
        }

        let role = classifySegment(url: url, container: container, track: track)
        let finalURL = url.deletingPathExtension().appendingPathExtension(role == .initialization ? "init" : "m4s")
        if FileManager.default.fileExists(atPath: finalURL.path) {
            try FileManager.default.removeItem(at: finalURL)
        }
        try FileManager.default.moveItem(at: url, to: finalURL)

        switch role {
        case .initialization:
            if track.initializationURL != nil {
                // Quality switches that re-append init are outside the narrow
                // prototype; treat as unsupported rather than corrupting output.
                throw BrowserMSECaptureError.unsupportedSession
            }
            track.initializationURL = finalURL
            track.initializationByteCount = bytes
        case .media:
            track.mediaSegments.append((finalURL, bytes))
        }

        track.nextExpectedSegmentIndex += 1
        track.openURL = nil
        track.openSegmentIndex = nil
        track.openBytes = 0
    }

    private enum SegmentRole {
        case initialization
        case media
    }

    private func classifySegment(
        url: URL,
        container: BrowserMSECaptureContainerHint,
        track: TrackState
    ) -> SegmentRole {
        switch container {
        case .mpegTS:
            return .media
        case .fragmentedMP4, .unsupported:
            if BrowserMSECaptureSegmentInspector.containsBoxes(url, required: ["ftyp", "moov"]) {
                return .initialization
            }
            return .media
        }
    }

    private func reconstruct(session: Session) async throws -> URL {
        guard session.bytesCaptured > 0, session.segmentCount > 0 else {
            throw BrowserMSECaptureError.incompleteCapture
        }

        let assemblyContainer: MediaAssemblyContainer
        switch session.support.container {
        case .fragmentedMP4: assemblyContainer = .fragmentedMP4
        case .mpegTS: assemblyContainer = .mpegTS
        case .unsupported: throw BrowserMSECaptureError.unsupportedSession
        }

        var tracks: [MediaAssemblyTrack] = []
        for key in session.tracks.keys.sorted() {
            guard let track = session.tracks[key] else { continue }
            let kind: MediaAssemblyTrackKind
            switch track.kind {
            case .video: kind = .video
            case .audio: kind = .audio
            case .unknown: throw BrowserMSECaptureError.unsupportedSession
            }

            if assemblyContainer == .fragmentedMP4 {
                guard let initURL = track.initializationURL,
                      let initBytes = track.initializationByteCount else {
                    throw BrowserMSECaptureError.missingInitializationSegment
                }
                guard !track.mediaSegments.isEmpty else {
                    throw BrowserMSECaptureError.incompleteCapture
                }
                let media = track.mediaSegments.enumerated().map { index, item in
                    MediaAssemblySegment(
                        fileURL: item.url,
                        role: .media,
                        order: index,
                        actualByteCount: item.bytes
                    )
                }
                tracks.append(MediaAssemblyTrack(
                    kind: kind,
                    container: .fragmentedMP4,
                    initializationSegment: MediaAssemblySegment(
                        fileURL: initURL,
                        role: .initialization,
                        order: 0,
                        actualByteCount: initBytes
                    ),
                    mediaSegments: media,
                    encryption: .clear
                ))
            } else {
                guard !track.mediaSegments.isEmpty else {
                    throw BrowserMSECaptureError.incompleteCapture
                }
                let media = track.mediaSegments.enumerated().map { index, item in
                    MediaAssemblySegment(
                        fileURL: item.url,
                        order: index,
                        actualByteCount: item.bytes
                    )
                }
                tracks.append(MediaAssemblyTrack(
                    kind: kind,
                    container: .mpegTS,
                    mediaSegments: media,
                    encryption: .clear
                ))
            }
        }

        let filename: String
        switch assemblyContainer {
        case .fragmentedMP4: filename = "mse-capture.mp4"
        case .mpegTS: filename = "mse-capture.ts"
        case .ttml: filename = "mse-capture.ttml"
        case .webVTT: filename = "mse-capture.vtt"
        case .text, .rawText: filename = "mse-capture.txt"
        }
        let destination = uniqueURL(directory: destinationDirectoryURL, filename: filename)

        let request = MediaAssemblyRequest(
            container: assemblyContainer,
            tracks: tracks,
            destinationURL: destination,
            temporaryDirectoryURL: session.stagingDirectoryURL.appendingPathComponent("assembly", isDirectory: true)
        )

        do {
            let output = try await MediaAssembler.assemble(request)
            return output.destinationURL
        } catch let error as MediaAssemblyError {
            switch error {
            case .encryptedMediaNotSupported:
                throw BrowserMSECaptureError.protectedMedia
            case .missingInitializationSegment:
                throw BrowserMSECaptureError.missingInitializationSegment
            case .invalidMediaData:
                throw BrowserMSECaptureError.invalidMediaData
            case .muxingUnavailable, .muxingFailed, .multipleTracksNotSupported:
                throw BrowserMSECaptureError.reconstructionFailed
            default:
                throw BrowserMSECaptureError.reconstructionFailed
            }
        } catch {
            throw BrowserMSECaptureError.reconstructionFailed
        }
    }

    private func snapshot(for session: Session) -> BrowserMSECaptureSnapshot {
        BrowserMSECaptureSnapshot(
            captureID: session.metadata.captureID,
            bytesCaptured: session.bytesCaptured,
            segmentCount: session.segmentCount,
            lifecycle: session.lifecycle,
            supportReason: session.support.reason,
            temporaryDirectoryURL: session.stagingDirectoryURL,
            bufferMetadata: bufferMetadata(for: session),
            appendSequence: session.appendSequence
        )
    }

    private func bufferMetadata(for session: Session) -> [BrowserMSECaptureBufferMetadata] {
        session.tracks.keys.sorted().compactMap { index in
            guard let track = session.tracks[index] else { return nil }
            return BrowserMSECaptureBufferMetadata(
                trackIndex: index,
                mimeType: track.mimeType,
                codecs: BrowserMSECaptureSupportClassifier.codecs(in: track.mimeType),
                kind: track.kind
            )
        }
    }

    // MARK: - Recovery & Termination Handling

    private func stagingDirectoryURL(for captureID: String) -> URL {
        destinationDirectoryURL
            .appendingPathComponent("MSECaptures", isDirectory: true)
            .appendingPathComponent(captureID, isDirectory: true)
    }

    private func persistRecoveryRecord(_ record: BrowserMSECaptureRecoveryRecord) {
        let captureDir = stagingDirectoryURL(for: record.captureID)
        let fileURL = captureDir.appendingPathComponent("mse_recovery.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(record)
            try DurableStorage.writeAtomically(data, to: fileURL)
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "Failed to write mse_recovery.json: \(error)")
        }
    }

    /// Handles unexpected WebContent process termination (e.g. iOS memory pressure),
    /// flushing staging handles, preserving segment data, and persisting recovery metadata.
    public func handleWebContentProcessTermination(captureID: String? = nil) -> [BrowserMSECaptureRecoveryRecord] {
        var records: [BrowserMSECaptureRecoveryRecord] = []
        let idsToProcess: [String]
        if let captureID, !captureID.isEmpty {
            idsToProcess = sessions.keys.filter { $0 == captureID }
        } else {
            idsToProcess = Array(sessions.keys)
        }

        let now = Date()
        for id in idsToProcess {
            guard var session = sessions.removeValue(forKey: id) else { continue }
            for (trackIndex, var track) in session.tracks {
                if let handle = track.openHandle {
                    tryLogged({ try handle.synchronize() })
                    tryLogged({ try handle.close() })
                    track.openHandle = nil
                    session.tracks[trackIndex] = track
                }
            }
            session.lifecycle = .interrupted
            let record = BrowserMSECaptureRecoveryRecord(
                captureID: id,
                mediaSourceURL: session.metadata.mediaSourceURL,
                documentID: session.metadata.documentID,
                mimeTypes: session.metadata.mimeTypes,
                bytesCaptured: session.bytesCaptured,
                segmentCount: session.segmentCount,
                lifecycle: .interrupted,
                stagingDirectoryURL: session.stagingDirectoryURL,
                updatedAt: now,
                failureReason: "WebContent process terminated unexpectedly (possible memory pressure or crash)."
            )
            persistRecoveryRecord(record)
            records.append(record)
        }
        return records
    }

    /// Reconciles on-disk MSE capture sessions at app launch, identifying interrupted captures.
    public func recoverIncompleteCaptures() -> [BrowserMSECaptureRecoveryRecord] {
        let parentDir = destinationDirectoryURL.appendingPathComponent("MSECaptures", isDirectory: true)
        guard let subdirs = tryLogged({ try FileManager.default.contentsOfDirectory(
            at: parentDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) }) else { return [] }

        var results: [BrowserMSECaptureRecoveryRecord] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for dir in subdirs {
            let recoveryURL = dir.appendingPathComponent("mse_recovery.json")
            guard FileManager.default.fileExists(atPath: recoveryURL.path) else { continue }
            do {
                if var record = try DurableStorage.load(from: recoveryURL, decoder: decoder) as BrowserMSECaptureRecoveryRecord? {
                    if record.lifecycle == .capturing {
                        record.lifecycle = .interrupted
                        record.failureReason = "Incomplete capture recovered at launch (captured \(record.bytesCaptured) bytes)."
                        record.updatedAt = Date()
                        persistRecoveryRecord(record)
                    }
                    if record.lifecycle == .interrupted {
                        results.append(record)
                    }
                }
            } catch {
                PipelineLogger.shared.log(stage: .browser, message: "[BrowserMSECaptureService] Corrupt recovery record at \(recoveryURL.path) was quarantined: \(error)")
                continue
            }
        }
        return results
    }

    /// Attempts to assemble an interrupted MSE capture into a playable media file
    /// from its preserved staging segments (both in-memory and across app restarts).
    public func finalizeInterruptedCapture(captureID: String) async throws -> BrowserMSECaptureSnapshot {
        if var existing = sessions[captureID], existing.lifecycle == .interrupted {
            existing.lifecycle = .capturing
            sessions[captureID] = existing
            return try await complete(captureID: captureID)
        }

        guard let record = loadRecoveryRecord(for: captureID),
              record.lifecycle == .interrupted else {
            throw BrowserMSECaptureError.unknownCapture
        }

        let metadata = BrowserMSECaptureMetadata(
            captureID: record.captureID,
            mediaSourceURL: record.mediaSourceURL,
            documentID: record.documentID,
            mimeTypes: record.mimeTypes
        )
        let support = BrowserMSECaptureSupportClassifier.evaluate(
            mimeTypes: metadata.mimeTypes,
            isPotentiallyProtected: metadata.isPotentiallyProtected
        )
        guard support.isCapturable else {
            throw BrowserMSECaptureError.unsupportedSession
        }

        let dir = record.stagingDirectoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw BrowserMSECaptureError.incompleteCapture
        }

        var tracks: [Int: TrackState] = [:]
        for (index, mimeType) in record.mimeTypes.enumerated() {
            tracks[index] = TrackState(
                mimeType: mimeType,
                kind: BrowserMSECaptureSupportClassifier.trackKind(for: mimeType),
                openSegmentIndex: nil,
                openHandle: nil,
                openURL: nil,
                openBytes: 0,
                nextExpectedSegmentIndex: 0,
                initializationURL: nil,
                initializationByteCount: nil,
                mediaSegments: []
            )
        }

        struct DiscoveredSegment {
            let trackIndex: Int
            let segmentIndex: Int
            let url: URL
            let ext: String
            let bytes: Int64
        }

        var discovered: [DiscoveredSegment] = []
        for fileURL in files {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "init" || ext == "m4s" || ext == "part" else { continue }
            let stem = fileURL.deletingPathExtension().lastPathComponent
            let parts = stem.split(separator: "-")
            // Expected format: track-<trackIndex>-seg-<segmentIndex>
            guard parts.count == 4,
                  parts[0] == "track",
                  parts[2] == "seg",
                  let trackIdx = Int(parts[1]),
                  let segIdx = Int(parts[3]) else { continue }
            let bytes = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            guard bytes > 0 else { continue }
            discovered.append(DiscoveredSegment(trackIndex: trackIdx, segmentIndex: segIdx, url: fileURL, ext: ext, bytes: bytes))
        }

        discovered.sort {
            if $0.trackIndex != $1.trackIndex { return $0.trackIndex < $1.trackIndex }
            return $0.segmentIndex < $1.segmentIndex
        }

        var totalBytes: Int64 = 0
        var totalSegments = 0
        for seg in discovered {
            guard var track = tracks[seg.trackIndex] else { continue }
            let isInit: Bool
            if seg.ext == "init" {
                isInit = true
            } else if seg.ext == "m4s" {
                isInit = false
            } else {
                isInit = classifySegment(url: seg.url, container: support.container, track: track) == .initialization
            }
            if isInit {
                if track.initializationURL == nil {
                    track.initializationURL = seg.url
                    track.initializationByteCount = seg.bytes
                }
            } else {
                track.mediaSegments.append((seg.url, seg.bytes))
            }
            track.nextExpectedSegmentIndex = max(track.nextExpectedSegmentIndex, seg.segmentIndex + 1)
            tracks[seg.trackIndex] = track
            totalBytes += seg.bytes
            totalSegments += 1
        }

        let restoredSession = Session(
            metadata: metadata,
            support: support,
            stagingDirectoryURL: dir,
            tracks: tracks,
            bytesCaptured: totalBytes,
            segmentCount: totalSegments,
            nextChunkIndex: 0,
            nextChunkOffset: totalBytes,
            appendSequence: [],
            lifecycle: .capturing
        )
        sessions[captureID] = restoredSession
        return try await complete(captureID: captureID)
    }

    /// Discards an interrupted MSE capture session and removes its staging directory from disk.
    public func discardInterruptedCapture(captureID: String) {
        if sessions[captureID] != nil {
            abort(captureID: captureID)
            return
        }
        let dir = stagingDirectoryURL(for: captureID)
        if FileManager.default.fileExists(atPath: dir.path) {
            tryLogged({ try FileManager.default.removeItem(at: dir) })
        }
    }

    /// Loads the recovery record for a given capture ID if present on disk.
    public func loadRecoveryRecord(for captureID: String) -> BrowserMSECaptureRecoveryRecord? {
        let captureDir = stagingDirectoryURL(for: captureID)
        let recoveryURL = captureDir.appendingPathComponent("mse_recovery.json")
        guard FileManager.default.fileExists(atPath: recoveryURL.path) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try DurableStorage.load(from: recoveryURL, decoder: decoder)
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "[BrowserMSECaptureService] Corrupt recovery record at \(recoveryURL.path) was quarantined: \(error)")
            return nil
        }
    }

    private func abort(captureID: String) {
        guard let session = sessions.removeValue(forKey: captureID) else { return }
        for track in session.tracks.values {
            tryLogged({ try track.openHandle?.close() })
        }
        cleanupStaging(session: session, keepOutput: nil)
    }

    private func cleanupStaging(session: Session, keepOutput: URL?) {
        do {
            try FileManager.default.removeItem(at: session.stagingDirectoryURL)
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "Failed to remove stagingDirectoryURL \(session.stagingDirectoryURL.path): \(error)")
        }
        _ = keepOutput
    }

    private func validCaptureID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= limits.maximumIdentifierLength &&
            value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private func uniqueURL(directory: URL, filename: String) -> URL {
        tryLogged({ try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) })
        let base = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: base.path) else { return base }
        let ext = base.pathExtension
        let stem = ext.isEmpty ? base.lastPathComponent : String(base.lastPathComponent.dropLast(ext.count + 1))
        for index in 1...10_000 {
            let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent("mse-\(UUID().uuidString).\(ext.isEmpty ? "bin" : ext)")
    }
}

enum BrowserMSECaptureSegmentInspector {
    static func containsBoxes(_ url: URL, required: Set<String>) -> Bool {
        guard let fileSizeInt = FileManager.default.fileSize(atPath: url.path),
              fileSizeInt > 0,
              let handle = tryLogged({ try FileHandle(forReadingFrom: url) }) else {
            return false
        }
        defer { tryLogged({ try handle.close() }) }

        let fileSize = UInt64(fileSizeInt)
        var offset: UInt64 = 0
        var boxes = Set<String>()
        while offset < fileSize {
            guard fileSize - offset >= 8 else { return false }
            do {
                try handle.seek(toOffset: offset)
                guard let header = try handle.read(upToCount: 8), header.count == 8 else { return false }
                var boxSize = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 |
                    UInt64(header[2]) << 8 | UInt64(header[3])
                let type = String(bytes: header[4...7], encoding: .ascii) ?? ""
                guard !type.isEmpty else { return false }
                var headerSize: UInt64 = 8
                if boxSize == 1 {
                    guard fileSize - offset >= 16 else { return false }
                    try handle.seek(toOffset: offset + 8)
                    guard let extended = try handle.read(upToCount: 8), extended.count == 8 else { return false }
                    boxSize = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                    headerSize = 16
                } else if boxSize == 0 {
                    boxSize = fileSize - offset
                }
                guard boxSize >= headerSize, boxSize <= fileSize - offset else { return false }
                boxes.insert(type)
                offset += boxSize
            } catch {
                return false
            }
        }
        return required.isSubset(of: boxes)
    }
}
#endif
