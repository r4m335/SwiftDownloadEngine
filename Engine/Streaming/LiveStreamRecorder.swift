import Foundation

#if canImport(Combine)
import Combine
#endif

#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

#if canImport(BackgroundTasks) && os(iOS)
import BackgroundTasks
#endif

/// State transitions for an active live stream recording session.
public enum LiveRecordingState: Equatable, Sendable {
    case idle
    case preparing
    case recording(duration: Double, segmentCount: Int, bytesWritten: Int64)
    case paused(duration: Double, segmentCount: Int, bytesWritten: Int64)
    case finalizing
    case completed(outputURL: URL, duration: Double, bytesWritten: Int64)
    case failed(error: String)
    case cancelled
}

/// Request parameters to initiate a live stream recording session.
public struct LiveRecordingRequest: Sendable, Codable, Equatable {
    public let manifestURL: URL
    public let manifestKind: StreamingManifestKind
    public let destinationURL: URL
    public let title: String
    public let requestContext: BrowserRequestContext?
    public let preferredQualityOption: StreamQualityOption?
    public let temporaryDirectoryURL: URL?

    public init(
        manifestURL: URL,
        manifestKind: StreamingManifestKind = .hls,
        destinationURL: URL,
        title: String? = nil,
        requestContext: BrowserRequestContext? = nil,
        preferredQualityOption: StreamQualityOption? = nil,
        temporaryDirectoryURL: URL? = nil
    ) {
        self.manifestURL = manifestURL
        self.manifestKind = manifestKind
        self.destinationURL = destinationURL
        self.title = title ?? destinationURL.deletingPathExtension().lastPathComponent
        self.requestContext = requestContext
        self.preferredQualityOption = preferredQualityOption
        self.temporaryDirectoryURL = temporaryDirectoryURL
    }
}

/// Discovered media segment awaiting or completing live recording capture.
public struct LiveRecordedSegment: Equatable, Sendable, Codable {
    public let sequenceNumber: Int64
    public let uri: URL
    public let duration: Double
    public let localFileURL: URL
    public let byteCount: Int64
    public let trackKind: String
    public let byteRangeLength: Int64?
    public let byteRangeOffset: Int64?

    public init(
        sequenceNumber: Int64,
        uri: URL,
        duration: Double,
        localFileURL: URL,
        byteCount: Int64,
        trackKind: String = "video",
        byteRangeLength: Int64? = nil,
        byteRangeOffset: Int64? = nil
    ) {
        self.sequenceNumber = sequenceNumber
        self.uri = uri
        self.duration = duration
        self.localFileURL = localFileURL
        self.byteCount = byteCount
        self.trackKind = trackKind
        self.byteRangeLength = byteRangeLength
        self.byteRangeOffset = byteRangeOffset
    }
}

/// Errors occurring during live stream recording lifecycle.
public enum LiveStreamRecorderError: LocalizedError, Equatable, Sendable {
    case invalidManifestURL
    case manifestFetchFailed(String)
    case streamIsNotLive
    case drmProtectedLiveStreamUnsupported(String)
    case unsupportedLiveEncryption(String)
    case noSegmentsDiscovered
    case assemblyFailed(String)
    case alreadyRecording
    case notRecording
    case cancelled
    case sessionNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidManifestURL:
            return "The live manifest URL is invalid or malformed."
        case .manifestFetchFailed(let reason):
            return "Failed to fetch live manifest: \(reason)"
        case .streamIsNotLive:
            return "The target stream is a static VOD playlist rather than a live stream."
        case .drmProtectedLiveStreamUnsupported(let details):
            return "DRM-protected live streams are not supported: \(details)"
        case .unsupportedLiveEncryption(let details):
            return "Unsupported live encryption: \(details)"
        case .noSegmentsDiscovered:
            return "No playable media segments could be captured from the live stream."
        case .assemblyFailed(let reason):
            return "Failed to assemble captured live segments into output file: \(reason)"
        case .alreadyRecording:
            return "A live recording session is already active."
        case .notRecording:
            return "No live recording session is currently active."
        case .cancelled:
            return "Live stream recording was cancelled by user."
        case .sessionNotFound(let id):
            return "Live recording session '\(id)' was not found."
        }
    }
}

/// Coordinates sliding-window manifest polling, segment deduplication, incremental disk writing,
/// multi-track audio/video remuxing, durable checkpointing, and relaunch recovery for live HLS broadcasts and dynamic DASH streams.
@MainActor
public final class LiveStreamRecorder: ObservableObject {

    public static let shared = LiveStreamRecorder()

    @Published public private(set) var state: LiveRecordingState = .idle
    @Published public private(set) var recordedDurationSeconds: Double = 0.0
    @Published public private(set) var recordedSegmentCount: Int = 0
    @Published public private(set) var bytesWritten: Int64 = 0
    @Published public private(set) var activeRequest: LiveRecordingRequest? = nil
    @Published public private(set) var interruptedRecordings: [LiveRecordingRecoverySummary] = []

    private var currentSessionID: String? = nil
    private var committedSegmentKeys = Set<String>()
    private var failedSegmentAttempts: [String: Int] = [:]
    private var recordedSegments: [LiveRecordedSegment] = []
    private var initializationSegmentURLs: [URL] = []
    private var trackInitializationURLs: [String: URL] = [:]
    private var cachedKeyData: [URL: Data] = [:]
    private var recordingTask: Task<Void, Never>? = nil
    private var isPaused: Bool = false
    private var sessionDirectory: URL? = nil

    #if canImport(UIKit) && !os(watchOS)
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    private let urlSession: URLSession
    public let libraryStore: LIDLibraryStore?
    public let recordingStore: LiveRecordingStore?

    public init(
        urlSession: URLSession = .shared,
        libraryStore: LIDLibraryStore? = nil,
        recordingStore: LiveRecordingStore? = nil
    ) {
        self.urlSession = urlSession
        self.libraryStore = libraryStore
        if let recordingStore {
            self.recordingStore = recordingStore
        } else {
            do {
                self.recordingStore = try LiveRecordingStore()
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to initialize LiveRecordingStore: \(error.localizedDescription)")
                self.recordingStore = nil
            }
        }
    }

    private func deleteRecordingSession(sessionID: String) async {
        guard let store = recordingStore else { return }
        do {
            try await store.delete(sessionID: sessionID)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to delete session \(sessionID): \(error.localizedDescription)")
        }
    }

    private func removeItemLogged(at url: URL, context: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to remove \(context) at \(url.path): \(error.localizedDescription)")
        }
    }

    // MARK: - Recording Control APIs

    /// Initiates continuous capture of a live HLS or dynamic DASH stream.
    public func startRecording(request: LiveRecordingRequest) throws {
        guard case .idle = state else {
            throw LiveStreamRecorderError.alreadyRecording
        }

        let sessionID = UUID().uuidString
        self.currentSessionID = sessionID
        self.activeRequest = request
        self.state = .preparing
        self.recordedDurationSeconds = 0.0
        self.recordedSegmentCount = 0
        self.bytesWritten = 0
        self.committedSegmentKeys.removeAll()
        self.failedSegmentAttempts.removeAll()
        self.recordedSegments.removeAll()
        self.initializationSegmentURLs.removeAll()
        self.trackInitializationURLs.removeAll()
        self.cachedKeyData.removeAll()
        self.isPaused = false

        let tempBase = request.temporaryDirectoryURL ?? FileManager.default.temporaryDirectory
        let scratchDir = tempBase.appendingPathComponent("LIDLiveRecording_\(sessionID)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
            self.sessionDirectory = scratchDir
        } catch {
            let msg = "Failed to create temporary recording directory: \(error.localizedDescription)"
            self.state = .failed(error: msg)
            throw LiveStreamRecorderError.assemblyFailed(msg)
        }

        #if canImport(UIKit) && !os(watchOS)
        if bgTaskID == .invalid {
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "DownloadEngineKit.liveRecording") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.pauseRecording()
                    if self.bgTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.bgTaskID)
                        self.bgTaskID = .invalid
                    }
                }
            }
        }
        #endif

        Task {
            await self.persistSessionCheckpoint(state: "preparing")
        }

        PipelineLogger.shared.log(
            "[\(logCategory(for: request.manifestKind))] Starting live capture for '\(request.title)' [session: \(sessionID)] -> \(scratchDir.lastPathComponent)"
        )
        DownloadNotificationManager.postLiveRecordingStartedNotification(sessionID: sessionID, title: request.title)

        self.recordingTask = Task { [weak self] in
            guard let self = self else { return }
            await self.runRecordingLoop(request: request, scratchDir: scratchDir)
        }
    }

    /// Pauses polling and downloading new live segments without finalizing.
    public func pauseRecording() {
        guard case .recording(let d, let c, let b) = state else { return }
        self.isPaused = true
        self.state = .paused(duration: d, segmentCount: c, bytesWritten: b)
        Task {
            await self.persistSessionCheckpoint(state: "paused")
        }
        if let kind = activeRequest?.manifestKind {
            PipelineLogger.shared.log("[\(logCategory(for: kind))] Live recording paused at \(String(format: "%.1f", d))s (\(c) segments).")
        }
    }

    /// Resumes polling and downloading newly published live segments.
    public func resumeRecording() {
        guard case .paused(let d, let c, let b) = state else { return }
        self.isPaused = false
        self.state = .recording(duration: d, segmentCount: c, bytesWritten: b)
        Task {
            await self.persistSessionCheckpoint(state: "recording")
        }
        if let kind = activeRequest?.manifestKind {
            PipelineLogger.shared.log("[\(logCategory(for: kind))] Live recording resumed.")
        }
    }

    /// Stops the live capture and finalizes all downloaded segments into the destination media file.
    public func stopRecording() async throws -> URL {
        guard activeRequest != nil, sessionDirectory != nil else {
            throw LiveStreamRecorderError.notRecording
        }

        self.recordingTask?.cancel()
        self.recordingTask = nil

        return try await finalizeRecording()
    }

    /// Halts capture immediately and deletes all temporary segment files from disk.
    public func cancelRecording() {
        self.recordingTask?.cancel()
        self.recordingTask = nil

        if let sid = currentSessionID {
            Task {
                await self.deleteRecordingSession(sessionID: sid)
                _ = await self.checkForInterruptedRecordings()
            }
        }

        if let scratchDir = sessionDirectory {
            do {
                try FileManager.default.removeItem(at: scratchDir)
            } catch {
                PipelineLogger.shared.log("[LiveStreamRecorder] Failed to remove scratchDir: \(error)")
            }
        }

        #if canImport(UIKit) && !os(watchOS)
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
        #endif

        if let kind = activeRequest?.manifestKind {
            PipelineLogger.shared.log("[\(logCategory(for: kind))] Live recording cancelled by user. Cleaned scratch files.")
        }

        self.sessionDirectory = nil
        self.activeRequest = nil
        self.currentSessionID = nil
        self.recordedSegments.removeAll()
        self.initializationSegmentURLs.removeAll()
        self.trackInitializationURLs.removeAll()
        self.committedSegmentKeys.removeAll()
        self.failedSegmentAttempts.removeAll()
        self.cachedKeyData.removeAll()
        self.state = .cancelled
    }

    // MARK: - Recovery & Resuming APIs

    /// Scans for interrupted live recording sessions stored durably on disk and updates published list.
    public func checkForInterruptedRecordings() async -> [LiveRecordingRecoverySummary] {
        let summaries = await recoverInterruptedRecordings()
        self.interruptedRecordings = summaries
        return summaries
    }

    /// Scans for interrupted live recording sessions stored durably on disk.
    public func recoverInterruptedRecordings() async -> [LiveRecordingRecoverySummary] {
        guard let store = recordingStore else { return [] }
        let records = await store.allInterruptedRecords()
        return records.map { LiveRecordingRecoverySummary(record: $0) }
    }

    /// Resumes live polling and segment appending for an interrupted recording session.
    public func resumeInterruptedRecording(sessionID: String) async throws {
        guard case .idle = state else {
            throw LiveStreamRecorderError.alreadyRecording
        }
        guard let store = recordingStore else {
            throw LiveStreamRecorderError.sessionNotFound(sessionID)
        }
        guard let record = await store.load(sessionID: sessionID) else {
            throw LiveStreamRecorderError.sessionNotFound(sessionID)
        }

        let scratchDir = URL(fileURLWithPath: record.scratchDirectoryPath)
        guard FileManager.default.fileExists(atPath: scratchDir.path) else {
            await deleteRecordingSession(sessionID: sessionID)
            _ = await checkForInterruptedRecordings()
            throw LiveStreamRecorderError.assemblyFailed("Scratch directory for session \(sessionID) no longer exists.")
        }

        self.currentSessionID = sessionID
        self.activeRequest = record.request
        self.sessionDirectory = scratchDir
        self.recordedSegments = record.recordedSegments
        self.initializationSegmentURLs = record.initializationSegmentURLs
        self.committedSegmentKeys = Set(record.committedSegmentKeys)
        self.recordedDurationSeconds = record.recordedDurationSeconds
        self.recordedSegmentCount = record.recordedSegmentCount
        self.bytesWritten = record.bytesWritten
        self.isPaused = false
        self.failedSegmentAttempts.removeAll()
        self.cachedKeyData.removeAll()

        self.trackInitializationURLs.removeAll()
        for url in record.initializationSegmentURLs {
            let filename = url.lastPathComponent
            if filename.contains("video") {
                self.trackInitializationURLs["video"] = url
            } else if filename.contains("audio") {
                self.trackInitializationURLs["audio"] = url
            } else {
                self.trackInitializationURLs["muxed"] = url
            }
        }

        self.state = .recording(
            duration: self.recordedDurationSeconds,
            segmentCount: self.recordedSegmentCount,
            bytesWritten: self.bytesWritten
        )

        #if canImport(UIKit) && !os(watchOS)
        if bgTaskID == .invalid {
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "DownloadEngineKit.liveRecording") { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.pauseRecording()
                    if self.bgTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.bgTaskID)
                        self.bgTaskID = .invalid
                    }
                }
            }
        }
        #endif

        PipelineLogger.shared.log(
            "[LiveStreamRecorder] Resuming live polling for session '\(record.request.title)' (\(sessionID)) with \(record.recordedSegments.count) existing segments."
        )
        DownloadNotificationManager.postLiveRecordingRecoveredNotification(sessionID: sessionID, title: record.request.title)

        self.recordingTask = Task { [weak self] in
            guard let self = self else { return }
            await self.runRecordingLoop(request: record.request, scratchDir: scratchDir)
        }

        _ = await checkForInterruptedRecordings()
    }

    /// Recovers and finalizes an interrupted recording session directly from disk.
    public func finalizeInterruptedRecording(sessionID: String, destinationURL: URL? = nil) async throws -> URL {
        guard let store = recordingStore else {
            throw LiveStreamRecorderError.sessionNotFound(sessionID)
        }
        guard let record = await store.load(sessionID: sessionID) else {
            throw LiveStreamRecorderError.sessionNotFound(sessionID)
        }

        let scratchDir = URL(fileURLWithPath: record.scratchDirectoryPath)
        guard FileManager.default.fileExists(atPath: scratchDir.path) else {
            await deleteRecordingSession(sessionID: sessionID)
            _ = await checkForInterruptedRecordings()
            throw LiveStreamRecorderError.assemblyFailed("Scratch directory for session \(sessionID) no longer exists.")
        }

        let targetDestination = destinationURL ?? record.request.destinationURL
        let finalURL = try await assembleRecordingOutput(
            segments: record.recordedSegments,
            initializationSegments: record.initializationSegmentURLs,
            destinationURL: targetDestination,
            scratchDir: scratchDir
        )

        await deleteRecordingSession(sessionID: sessionID)
        removeItemLogged(at: scratchDir, context: "scratch directory")
        _ = await checkForInterruptedRecordings()
        return finalURL
    }

    /// Discards an interrupted recording session, removing scratch files and persisted metadata.
    public func discardInterruptedRecording(sessionID: String) async {
        guard let store = recordingStore else { return }
        if let record = await store.load(sessionID: sessionID) {
            let scratchDir = URL(fileURLWithPath: record.scratchDirectoryPath)
            removeItemLogged(at: scratchDir, context: "scratch directory")
        }
        await deleteRecordingSession(sessionID: sessionID)
        _ = await checkForInterruptedRecordings()
    }

    // MARK: - Internal Polling Loop

    private func runRecordingLoop(request: LiveRecordingRequest, scratchDir: URL) async {
        var pollInterval: Double = 3.0
        var consecutiveErrors: Int = 0

        while !Task.isCancelled {
            if isPaused {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ }
                continue
            }

            do {
                let manifestData = try await fetchManifestData(url: request.manifestURL, requestContext: request.requestContext)
                consecutiveErrors = 0

                switch request.manifestKind {
                case .hls:
                    let nextInterval = try await processLiveHLSManifest(
                        manifestData: manifestData,
                        request: request,
                        scratchDir: scratchDir
                    )
                    if let interval = nextInterval {
                        pollInterval = max(1.0, min(interval, 10.0))
                    }

                case .dash:
                    let nextInterval = try await processLiveDASHManifest(
                        manifestData: manifestData,
                        request: request,
                        scratchDir: scratchDir
                    )
                    if let interval = nextInterval {
                        pollInterval = max(1.0, min(interval, 10.0))
                    }

                default:
                    throw LiveStreamRecorderError.streamIsNotLive
                }

            } catch {
                consecutiveErrors += 1
                PipelineLogger.shared.log(
                    "[\(logCategory(for: request.manifestKind))] Manifest poll error (count=\(consecutiveErrors)): \(error.localizedDescription)"
                )

                if consecutiveErrors >= 10 {
                    let err = "Live stream interrupted: server failed to respond after multiple attempts."
                    self.state = .failed(error: err)
                    await self.persistSessionCheckpoint(state: "failed")
                    DownloadNotificationManager.postLiveRecordingInterruptedNotification(
                        sessionID: currentSessionID ?? "unknown",
                        title: request.title,
                        reason: err
                    )
                    return
                }
            }

            let sleepNanos = UInt64(pollInterval * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: sleepNanos) } catch { /* Task cancelled */ }
        }
    }

    // MARK: - HLS Live Processing

    private func processLiveHLSManifest(
        manifestData: Data,
        request: LiveRecordingRequest,
        scratchDir: URL
    ) async throws -> Double? {
        guard let text = String(data: manifestData, encoding: .utf8) else {
            throw ManifestParserError.malformed(reason: "Manifest is not valid UTF-8.")
        }

        let manifest = try HLSManifestParser.parse(text, baseURL: request.manifestURL)

        if manifest.playlistType == .master {
            let targetMediaURL: URL
            let selectedVariant: HLSVariant?

            if let prefURI = request.preferredQualityOption?.uri {
                targetMediaURL = prefURI
                selectedVariant = manifest.variants.first(where: { $0.uri == prefURI })
            } else if let topVariant = manifest.variants.sorted(by: { $0.bandwidth > $1.bandwidth }).first {
                targetMediaURL = topVariant.uri
                selectedVariant = topVariant
            } else {
                throw LiveStreamRecorderError.noSegmentsDiscovered
            }

            let subData = try await fetchManifestData(url: targetMediaURL, requestContext: request.requestContext)
            guard let subText = String(data: subData, encoding: .utf8) else {
                throw ManifestParserError.malformed(reason: "Media playlist is not valid UTF-8.")
            }
            let mediaManifest = try HLSManifestParser.parse(subText, baseURL: targetMediaURL)
            let videoInterval = try await recordHLSMediaSegments(
                manifest: mediaManifest,
                trackKind: "video",
                request: request,
                scratchDir: scratchDir
            )

            // Capture external audio rendition if referenced by audioGroup
            if let audioGroup = selectedVariant?.audioGroup,
               let audioRendition = manifest.renditions.first(where: {
                   $0.type.uppercased() == "AUDIO" && $0.groupID == audioGroup && $0.uri != nil && $0.uri != targetMediaURL
               }),
               let audioURL = audioRendition.uri {
                do {
                    let audioData = try await fetchManifestData(url: audioURL, requestContext: request.requestContext)
                    if let audioText = String(data: audioData, encoding: .utf8) {
                        let audioManifest = try HLSManifestParser.parse(audioText, baseURL: audioURL)
                        _ = try await recordHLSMediaSegments(
                            manifest: audioManifest,
                            trackKind: "audio",
                            request: request,
                            scratchDir: scratchDir
                        )
                    }
                } catch {
                    PipelineLogger.shared.log("[LiveStreamRecorder] External HLS audio rendition failed (\(audioURL.lastPathComponent)): \(error)")
                }
            }

            return videoInterval
        } else {
            return try await recordHLSMediaSegments(
                manifest: manifest,
                trackKind: "muxed",
                request: request,
                scratchDir: scratchDir
            )
        }
    }

    private func recordHLSMediaSegments(
        manifest: HLSManifest,
        trackKind: String,
        request: LiveRecordingRequest,
        scratchDir: URL
    ) async throws -> Double? {
        if manifest.encryption == .sampleEncrypted || manifest.encryption == .unsupported {
            throw LiveStreamRecorderError.drmProtectedLiveStreamUnsupported("HLS FairPlay / SAMPLE-AES encryption detected.")
        }

        // Check for initialization map (EXT-X-MAP)
        if let map = manifest.segments.first(where: { $0.initializationMap != nil })?.initializationMap {
            try await downloadInitializationSegmentIfNeeded(
                url: map.uri,
                byteRange: map.byteRange,
                trackKind: trackKind,
                scratchDir: scratchDir,
                requestContext: request.requestContext
            )
        }

        for seg in manifest.segments {
            let key = "\(trackKind)_\(seg.sequenceNumber)_\(seg.uri.absoluteString)_\(seg.byteRange?.length ?? -1)_\(seg.byteRange?.offset ?? -1)"
            if committedSegmentKeys.contains(key) {
                continue
            }

            let segOrder = recordedSegments.count
            let segExt = seg.uri.pathExtension.isEmpty ? (trackKind == "audio" ? "aac" : "ts") : seg.uri.pathExtension
            let localURL = scratchDir.appendingPathComponent("seg_\(trackKind)_\(String(format: "%06d", segOrder)).\(segExt)")

            var downloadedBytes: Int64? = nil
            for attempt in 1...3 {
                do {
                    let bytes = try await downloadAndProcessSegment(
                        url: seg.uri,
                        byteRange: seg.byteRange,
                        encryption: seg.encryption,
                        sequenceNumber: seg.sequenceNumber,
                        destination: localURL,
                        requestContext: request.requestContext
                    )
                    downloadedBytes = bytes
                    break
                } catch {
                    if attempt < 3 {
                        do { try await Task.sleep(nanoseconds: UInt64(attempt * 100_000_000)) } catch { /* Task cancelled */ }
                    }
                }
            }

            if let bytes = downloadedBytes, bytes > 0 {
                let recorded = LiveRecordedSegment(
                    sequenceNumber: seg.sequenceNumber,
                    uri: seg.uri,
                    duration: seg.duration,
                    localFileURL: localURL,
                    byteCount: bytes,
                    trackKind: trackKind,
                    byteRangeLength: seg.byteRange?.length,
                    byteRangeOffset: seg.byteRange?.offset
                )
                self.recordedSegments.append(recorded)
                self.committedSegmentKeys.insert(key)
                self.recordedDurationSeconds += seg.duration
                self.recordedSegmentCount += 1
                self.bytesWritten += bytes

                if !isPaused {
                    self.state = .recording(
                        duration: self.recordedDurationSeconds,
                        segmentCount: self.recordedSegmentCount,
                        bytesWritten: self.bytesWritten
                    )
                }

                await persistSessionCheckpoint(state: "recording")

                PipelineLogger.shared.log(
                    "[Live HLS Recording] Segment [\(trackKind)] #\(segOrder) recorded (\(bytes) bytes, \(String(format: "%.1f", seg.duration))s). Total: \(String(format: "%.1f", self.recordedDurationSeconds))s"
                )
            } else {
                failedSegmentAttempts[key, default: 0] += 1
                PipelineLogger.shared.log(
                    "[Live HLS Recording] Failed downloading segment '\(seg.uri.lastPathComponent)' (attempts=\(failedSegmentAttempts[key]!))"
                )
            }
        }

        if manifest.lifecycle == .vod {
            PipelineLogger.shared.log("[Live HLS Recording] #EXT-X-ENDLIST detected: live broadcast concluded. Finalizing recording automatically.")
            _ = try await stopRecording()
            return nil
        }

        if manifest.isLowLatency, let partTarget = manifest.partTargetDuration {
            return partTarget
        }
        return manifest.targetDuration ?? (manifest.segments.last?.duration ?? 4.0)
    }

    // MARK: - DASH Live Processing

    private func processLiveDASHManifest(
        manifestData: Data,
        request: LiveRecordingRequest,
        scratchDir: URL
    ) async throws -> Double? {
        let inspection = try LIDDASHStreamAdapter.validateForPlayback(
            manifestData: manifestData,
            baseURL: request.manifestURL,
            preferredRepresentationID: request.preferredQualityOption?.dashVideoRepresentationID
        )

        guard inspection.isDynamicLive else {
            throw LiveStreamRecorderError.streamIsNotLive
        }

        guard let videoRep = inspection.selectedRepresentation else {
            throw LiveStreamRecorderError.noSegmentsDiscovered
        }

        // Discover matching audio representation from audio adaptation set
        let audioRep = inspection.manifest.periods.first?.adaptationSets.first(where: {
            $0.contentType == "audio" || ($0.mimeType?.lowercased().contains("audio") == true)
        })?.representations.first

        var pollInterval = 4.0
        if let minBuffer = inspection.manifest.minBufferTime, minBuffer > 0 {
            pollInterval = minBuffer
        }

        let videoTemplate = videoRep.segmentTemplate ?? inspection.manifest.periods.first?.adaptationSets.first(where: {
            $0.representations.contains(where: { $0.id == videoRep.id })
        })?.segmentTemplate

        let audioTemplate = audioRep?.segmentTemplate ?? inspection.manifest.periods.first?.adaptationSets.first(where: {
            $0.representations.contains(where: { $0.id == audioRep?.id })
        })?.segmentTemplate

        // Download video initialization segment if present
        if let template = videoTemplate, let initPattern = template.initialization, !initPattern.isEmpty {
            let expandedInitURL = try expandDASHPattern(
                initPattern,
                representation: videoRep,
                number: template.startNumber,
                time: template.presentationTimeOffset,
                baseURL: videoRep.baseURL ?? request.manifestURL
            )
            try await downloadInitializationSegmentIfNeeded(
                url: expandedInitURL,
                byteRange: nil,
                trackKind: "video",
                scratchDir: scratchDir,
                requestContext: request.requestContext
            )
        }

        // Download audio initialization segment if present
        if let aRep = audioRep, let aTemplate = audioTemplate, let initPattern = aTemplate.initialization, !initPattern.isEmpty {
            do {
                let expandedAudioInitURL = try expandDASHPattern(
                    initPattern,
                    representation: aRep,
                    number: aTemplate.startNumber,
                    time: aTemplate.presentationTimeOffset,
                    baseURL: aRep.baseURL ?? request.manifestURL
                )
                try await downloadInitializationSegmentIfNeeded(
                    url: expandedAudioInitURL,
                    byteRange: nil,
                    trackKind: "audio",
                    scratchDir: scratchDir,
                    requestContext: request.requestContext
                )
            } catch {
                PipelineLogger.shared.log("[LiveStreamRecorder] DASH audio init segment failed: \(error)")
            }
        }

        // Process Timeline-based template
        if let template = videoTemplate, !template.timeline.isEmpty, let mediaPattern = template.media {
            var runningTime: Int64 = template.presentationTimeOffset
            let timescale = template.timescale > 0 ? template.timescale : 1000

            for (idx, entry) in template.timeline.enumerated() {
                if let s = entry.start {
                    runningTime = s
                }
                let duration = max(1, entry.duration)
                let repeatCount: Int

                if entry.repeatCount >= 0 {
                    repeatCount = min(entry.repeatCount, 1000)
                } else if entry.repeatCount == -1 {
                    if let nextStart = template.timeline.dropFirst(idx + 1).first?.start, nextStart > runningTime {
                        let span = nextStart - runningTime
                        repeatCount = max(0, Int(span / duration) - 1)
                    } else {
                        let bufferDepthUnits = Int64(pollInterval * Double(timescale) * 3)
                        let estimatedUnits = max(duration, bufferDepthUnits)
                        repeatCount = max(0, min(30, Int(estimatedUnits / duration)))
                    }
                } else {
                    repeatCount = 0
                }

                for r in 0...repeatCount {
                    let segTime = runningTime + Int64(r) * duration
                    let segDuration = Double(duration) / Double(timescale)

                    // Download video chunk
                    try await downloadDASHChunk(
                        pattern: mediaPattern,
                        representation: videoRep,
                        trackKind: "video",
                        seqNumber: Int64(recordedSegments.count + 1),
                        time: segTime,
                        duration: segDuration,
                        scratchDir: scratchDir,
                        request: request
                    )

                    // Download corresponding audio chunk if audio representation exists
                    if let aRep = audioRep, let aTemplate = audioTemplate, let aMediaPattern = aTemplate.media {
                        let aTime = aTemplate.presentationTimeOffset + (segTime - template.presentationTimeOffset)
                        do {
                            _ = try await downloadDASHChunk(
                                pattern: aMediaPattern,
                                representation: aRep,
                                trackKind: "audio",
                                seqNumber: Int64(recordedSegments.count + 1),
                                time: aTime,
                                duration: segDuration,
                                scratchDir: scratchDir,
                                request: request
                            )
                        } catch {
                            PipelineLogger.shared.log("[LiveStreamRecorder] DASH timeline audio chunk failed (time=\(aTime)): \(error)")
                        }
                    }
                }
                runningTime += Int64(repeatCount + 1) * duration
            }
        } else if let template = videoTemplate, let segDurationUnits = template.duration, segDurationUnits > 0, let mediaPattern = template.media {
            // Duration-based template with standards-compliant ISO/IEC 23009-1 live availability window
            let timescale = template.timescale > 0 ? template.timescale : 1000
            let segDuration = Double(segDurationUnits) / Double(timescale)
            let baseNumber = template.startNumber > 0 ? template.startNumber : 1

            let now = Date()
            let availStart = inspection.manifest.availabilityStartTime ?? now.addingTimeInterval(-3600)
            let bufferDepth = inspection.manifest.timeShiftBufferDepth ?? inspection.manifest.minBufferTime ?? 30.0
            let delay = inspection.manifest.suggestedPresentationDelay ?? (segDuration * 2.0)
            let periodStart = inspection.manifest.periods.first?.start ?? 0.0

            let elapsedWallClock = max(0, now.timeIntervalSince(availStart) - periodStart)
            let liveEdgeTime = max(0, elapsedWallClock - delay)
            let earliestAvailableTime = max(0, liveEdgeTime - bufferDepth)

            let earliestSeq = baseNumber + Int64(earliestAvailableTime / segDuration)
            let latestSeq = max(earliestSeq, baseNumber + Int64(liveEdgeTime / segDuration))

            let windowStart = max(earliestSeq, latestSeq - 2)
            for segNumber in windowStart...latestSeq {
                let segTime = template.presentationTimeOffset + (segNumber - baseNumber) * segDurationUnits

                try await downloadDASHChunk(
                    pattern: mediaPattern,
                    representation: videoRep,
                    trackKind: "video",
                    seqNumber: segNumber,
                    time: segTime,
                    duration: segDuration,
                    scratchDir: scratchDir,
                    request: request
                )

                if let aRep = audioRep, let aTemplate = audioTemplate, let aMediaPattern = aTemplate.media {
                    let aBase = aTemplate.startNumber > 0 ? aTemplate.startNumber : 1
                    let aSegNum = aBase + (segNumber - baseNumber)
                    let aTime = aTemplate.presentationTimeOffset + (aSegNum - aBase) * (aTemplate.duration ?? segDurationUnits)
                    do {
                        _ = try await downloadDASHChunk(
                            pattern: aMediaPattern,
                            representation: aRep,
                            trackKind: "audio",
                            seqNumber: aSegNum,
                            time: aTime,
                            duration: segDuration,
                            scratchDir: scratchDir,
                            request: request
                        )
                    } catch {
                        PipelineLogger.shared.log("[LiveStreamRecorder] DASH duration audio chunk failed (seq=\(aSegNum)): \(error)")
                    }
                }
            }
        } else {
            throw LiveStreamRecorderError.noSegmentsDiscovered
        }

        return pollInterval
    }

    private func downloadDASHChunk(
        pattern: String,
        representation: DASHRepresentation,
        trackKind: String,
        seqNumber: Int64,
        time: Int64,
        duration: Double,
        scratchDir: URL,
        request: LiveRecordingRequest
    ) async throws {
        let key = "dash_\(trackKind)_\(representation.id ?? "rep")_\(time)_\(seqNumber)"
        if committedSegmentKeys.contains(key) { return }

        let segURL = try expandDASHPattern(
            pattern,
            representation: representation,
            number: seqNumber,
            time: time,
            baseURL: representation.baseURL ?? request.manifestURL
        )

        let segOrder = recordedSegments.count
        let localURL = scratchDir.appendingPathComponent("seg_\(trackKind)_\(String(format: "%06d", segOrder)).m4s")

        var downloadedBytes: Int64? = nil
        for attempt in 1...3 {
            do {
                let bytes = try await downloadAndProcessSegment(
                    url: segURL,
                    byteRange: nil,
                    encryption: nil,
                    sequenceNumber: seqNumber,
                    destination: localURL,
                    requestContext: request.requestContext
                )
                downloadedBytes = bytes
                break
            } catch {
                if attempt < 3 {
                    do { try await Task.sleep(nanoseconds: UInt64(attempt * 100_000_000)) } catch { /* Task cancelled */ }
                }
            }
        }

        if let bytes = downloadedBytes, bytes > 0 {
            let recorded = LiveRecordedSegment(
                sequenceNumber: seqNumber,
                uri: segURL,
                duration: duration,
                localFileURL: localURL,
                byteCount: bytes,
                trackKind: trackKind
            )
            self.recordedSegments.append(recorded)
            self.committedSegmentKeys.insert(key)
            if trackKind != "audio" {
                self.recordedDurationSeconds += duration
            }
            self.recordedSegmentCount += 1
            self.bytesWritten += bytes

            if !isPaused {
                self.state = .recording(
                    duration: self.recordedDurationSeconds,
                    segmentCount: self.recordedSegmentCount,
                    bytesWritten: self.bytesWritten
                )
            }

            await persistSessionCheckpoint(state: "recording")
        } else {
            failedSegmentAttempts[key, default: 0] += 1
            PipelineLogger.shared.log(
                "[Live DASH Recording] Failed chunk (\(trackKind)) seq=\(seqNumber) time=\(time) (attempt=\(failedSegmentAttempts[key]!))"
            )
        }
    }

    // MARK: - Finalization & Assembly

    private func finalizeRecording() async throws -> URL {
        self.state = .finalizing
        guard let request = activeRequest, let scratchDir = sessionDirectory else {
            throw LiveStreamRecorderError.notRecording
        }

        let sessionID = self.currentSessionID ?? UUID().uuidString

        guard !recordedSegments.isEmpty else {
            throw LiveStreamRecorderError.noSegmentsDiscovered
        }

        let cat = logCategory(for: request.manifestKind)
        PipelineLogger.shared.log("[\(cat)] Finalizing \(recordedSegments.count) segments into \(request.destinationURL.lastPathComponent)")

        let finalOutputURL = try await assembleRecordingOutput(
            segments: recordedSegments,
            initializationSegments: initializationSegmentURLs,
            destinationURL: request.destinationURL,
            scratchDir: scratchDir
        )

        if let sid = currentSessionID {
            await deleteRecordingSession(sessionID: sid)
        }

        do {
            try FileManager.default.removeItem(at: scratchDir)
        } catch {
            PipelineLogger.shared.log("[LiveStreamRecorder] Failed to remove scratchDir: \(error)")
        }

        #if canImport(UIKit) && !os(watchOS)
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
        #endif

        self.sessionDirectory = nil
        self.activeRequest = nil
        self.currentSessionID = nil

        self.state = .completed(
            outputURL: finalOutputURL,
            duration: self.recordedDurationSeconds,
            bytesWritten: self.bytesWritten
        )

        _ = await checkForInterruptedRecordings()

        PipelineLogger.shared.log(
            "[\(cat)] Live recording successfully completed -> \(finalOutputURL.lastPathComponent) (\(self.bytesWritten) bytes, \(String(format: "%.1f", self.recordedDurationSeconds))s)"
        )
        DownloadNotificationManager.postLiveRecordingStoppedNotification(sessionID: sessionID, title: request.title, duration: self.recordedDurationSeconds)
        DownloadNotificationManager.postLiveRecordingCompletedNotification(sessionID: sessionID, title: request.title, fileURL: finalOutputURL, duration: self.recordedDurationSeconds)

        return finalOutputURL
    }

    private func assembleRecordingOutput(
        segments: [LiveRecordedSegment],
        initializationSegments: [URL],
        destinationURL: URL,
        scratchDir: URL
    ) async throws -> URL {
        let destDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let videoSegments = segments.filter { $0.trackKind == "video" || $0.trackKind == "muxed" }
        let audioSegments = segments.filter { $0.trackKind == "audio" }

        var detectedContainer: DetectedFileType? = nil
        if let firstInit = initializationSegments.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            detectedContainer = FileTypeDetector.detect(at: firstInit)
        } else if let firstSeg = segments.first(where: { FileManager.default.fileExists(atPath: $0.localFileURL.path) }) {
            detectedContainer = FileTypeDetector.detect(at: firstSeg.localFileURL)
        }

        let isMPEGTS = (detectedContainer == .mpegTS)
        let isFMP4 = (detectedContainer == .fragmentedMP4 || detectedContainer == .isoBaseMediaFile)

        let targetURL: URL
        let requestedExt = destinationURL.pathExtension.lowercased()
        if isMPEGTS && requestedExt != "ts" {
            targetURL = destinationURL.deletingPathExtension().appendingPathExtension("ts")
        } else if isFMP4 && requestedExt == "ts" {
            targetURL = destinationURL.deletingPathExtension().appendingPathExtension("mp4")
        } else {
            targetURL = destinationURL
        }

        // Multi-track remuxing when both separate video and audio tracks were captured
        if !videoSegments.isEmpty && !audioSegments.isEmpty {
            let videoInit = trackInitializationURLs["video"] ?? initializationSegments.first(where: { $0.lastPathComponent.contains("video") })
            let audioInit = trackInitializationURLs["audio"] ?? initializationSegments.first(where: { $0.lastPathComponent.contains("audio") })

            let videoTrack = MediaAssemblyTrack(
                kind: .video,
                container: isMPEGTS ? .mpegTS : .fragmentedMP4,
                metadata: MediaAssemblyTrackMetadata(),
                initializationSegment: videoInit.map {
                    MediaAssemblySegment(fileURL: $0, role: .initialization, order: 0)
                },
                mediaSegments: videoSegments.enumerated().map { idx, s in
                    MediaAssemblySegment(fileURL: s.localFileURL, role: .media, order: idx + 1, actualByteCount: s.byteCount)
                }
            )

            let audioTrack = MediaAssemblyTrack(
                kind: .audio,
                container: isMPEGTS ? .mpegTS : .fragmentedMP4,
                metadata: MediaAssemblyTrackMetadata(),
                initializationSegment: audioInit.map {
                    MediaAssemblySegment(fileURL: $0, role: .initialization, order: 0)
                },
                mediaSegments: audioSegments.enumerated().map { idx, s in
                    MediaAssemblySegment(fileURL: s.localFileURL, role: .media, order: idx + 1, actualByteCount: s.byteCount)
                }
            )

            let assemblyReq = MediaAssemblyRequest(
                sourceLifecycle: .vod,
                container: isMPEGTS ? .mpegTS : .fragmentedMP4,
                encryption: .clear,
                tracks: [videoTrack, audioTrack],
                destinationURL: targetURL,
                temporaryDirectoryURL: scratchDir
            )

            do {
                let assemblyOutput = try await MediaAssembler.assemble(assemblyReq)
                let finalBytes = FileManager.default.fileSize(atPath: assemblyOutput.destinationURL.path) ?? bytesWritten
                self.bytesWritten = finalBytes
                _ = await (libraryStore ?? .shared).scanLibrary(in: destDir)
                return assemblyOutput.destinationURL
            } catch {
                PipelineLogger.shared.log("[LiveStreamRecorder] MediaAssembler multi-track remux failed: \(error.localizedDescription). Falling back to direct concatenation.")
            }
        }

        // Single-track or fallback ordered assembly
        let stagingOutputURL = scratchDir.appendingPathComponent("assembled_live_output.\(targetURL.pathExtension)")
        removeItemLogged(at: stagingOutputURL, context: "staging output")
        FileManager.default.createFile(atPath: stagingOutputURL.path, contents: nil)

        let outHandle: FileHandle
        do {
            outHandle = try FileHandle(forWritingTo: stagingOutputURL)
        } catch {
            throw LiveStreamRecorderError.assemblyFailed("Could not open handle for staging file at \(stagingOutputURL.path): \(error.localizedDescription)")
        }
        defer {
            do {
                try outHandle.close()
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to close staging handle: \(error.localizedDescription)")
            }
        }

        // 1. Write initialization segment(s) FIRST (essential for fMP4 and DASH)
        for initURL in initializationSegments {
            appendFile(from: initURL, to: outHandle)
        }

        // 2. Write media segments in sequential recorded order
        for seg in segments {
            appendFile(from: seg.localFileURL, to: outHandle)
        }
        try outHandle.synchronize()

        // 3. Move staging file to final target destination
        removeItemLogged(at: targetURL, context: "existing target file")
        try FileManager.default.moveItem(at: stagingOutputURL, to: targetURL)

        let finalBytes = FileManager.default.fileSize(atPath: targetURL.path) ?? bytesWritten
        self.bytesWritten = finalBytes

        _ = await (libraryStore ?? .shared).scanLibrary(in: destDir)
        return targetURL
    }

    private func appendFile(from sourceURL: URL, to outHandle: FileHandle) {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }
        do {
            let inHandle = try FileHandle(forReadingFrom: sourceURL)
            defer {
                do {
                    try inHandle.close()
                } catch {
                    PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to close input handle \(sourceURL.path): \(error.localizedDescription)")
                }
            }
            let bufferSize = 64 * 1024
            while true {
                let chunk = inHandle.readData(ofLength: bufferSize)
                if chunk.isEmpty { break }
                outHandle.write(chunk)
            }
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to read segment \(sourceURL.path): \(error.localizedDescription)")
        }
    }

    // MARK: - Segment & Key Helpers

    private func downloadInitializationSegmentIfNeeded(
        url: URL,
        byteRange: HLSByteRange?,
        trackKind: String,
        scratchDir: URL,
        requestContext: BrowserRequestContext?
    ) async throws {
        let key = "init_\(trackKind)_\(url.absoluteString)_\(byteRange?.length ?? -1)_\(byteRange?.offset ?? -1)"
        if committedSegmentKeys.contains(key) { return }

        let initFileName = "init_\(trackKind).mp4"
        let localURL = scratchDir.appendingPathComponent(initFileName)

        _ = try await downloadAndProcessSegment(
            url: url,
            byteRange: byteRange,
            encryption: nil,
            sequenceNumber: 0,
            destination: localURL,
            requestContext: requestContext
        )

        initializationSegmentURLs.append(localURL)
        trackInitializationURLs[trackKind] = localURL
        committedSegmentKeys.insert(key)
        PipelineLogger.shared.log("[LiveStreamRecorder] Downloaded initialization segment for track '\(trackKind)' (\(localURL.lastPathComponent))")
    }

    private func downloadAndProcessSegment(
        url: URL,
        byteRange: HLSByteRange?,
        encryption: HLSEncryption?,
        sequenceNumber: Int64,
        destination: URL,
        requestContext: BrowserRequestContext?
    ) async throws -> Int64 {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15.0
        if let headers = requestContext?.effectiveHeaders(for: url) {
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }

        if let br = byteRange {
            let offset = br.offset ?? 0
            let end = offset + br.length - 1
            req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        }

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw LiveStreamRecorderError.manifestFetchFailed("Segment HTTP \(code)")
        }

        var segmentPayload = data
        if let br = byteRange, http.statusCode == 200 {
            let offset = Int(br.offset ?? 0)
            let len = Int(br.length)
            if offset < data.count {
                let sliceEnd = min(data.count, offset + len)
                segmentPayload = data.subdata(in: offset..<sliceEnd)
            }
        }

        if let enc = encryption {
            switch enc.classification {
            case .aes128:
                guard let keyURL = enc.keyURL else {
                    throw LiveStreamRecorderError.unsupportedLiveEncryption("AES-128 segment has no key URL.")
                }
                let keyData: Data
                if let cached = cachedKeyData[keyURL] {
                    keyData = cached
                } else {
                    do {
                        let fetched = try await fetchKeyData(url: keyURL, requestContext: requestContext)
                        cachedKeyData[keyURL] = fetched
                        keyData = fetched
                    } catch {
                        throw LiveStreamRecorderError.unsupportedLiveEncryption("Failed to fetch AES-128 key from \(keyURL.absoluteString): \(error.localizedDescription)")
                    }
                }

                let ivData: Data
                if let ivStr = enc.iv, let parsed = HLSSegmentDecryptor.parseIV(ivStr) {
                    ivData = parsed
                } else {
                    ivData = HLSSegmentDecryptor.ivForSequenceNumber(sequenceNumber)
                }

                do {
                    segmentPayload = try HLSSegmentDecryptor.decrypt(data: segmentPayload, key: keyData, iv: ivData)
                } catch {
                    throw LiveStreamRecorderError.unsupportedLiveEncryption("AES-128 decryption failed: \(error.localizedDescription)")
                }

            case .sampleEncrypted, .unsupported:
                throw LiveStreamRecorderError.drmProtectedLiveStreamUnsupported("Encrypted live segment (classification=\(enc.classification.rawValue)) cannot be recorded.")

            case .clear:
                break
            }
        }

        try segmentPayload.write(to: destination, options: .atomic)
        return Int64(segmentPayload.count)
    }

    private func fetchKeyData(url: URL, requestContext: BrowserRequestContext?) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        if let headers = requestContext?.effectiveHeaders(for: url) {
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw LiveStreamRecorderError.unsupportedLiveEncryption("HTTP key fetch status \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return data
    }

    private func expandDASHPattern(
        _ pattern: String,
        representation: DASHRepresentation,
        number: Int64,
        time: Int64,
        baseURL: URL
    ) throws -> URL {
        var output = ""
        let characters = Array(pattern)
        var index = 0
        while index < characters.count {
            guard characters[index] == "$" else {
                output.append(characters[index])
                index += 1
                continue
            }
            if index + 1 < characters.count && characters[index + 1] == "$" {
                output.append("$")
                index += 2
                continue
            }
            guard let end = characters[(index + 1)...].firstIndex(of: "$"), end > index + 1 else {
                output.append(characters[index])
                index += 1
                continue
            }
            let token = String(characters[(index + 1)..<end])
            let pieces = token.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(pieces[0])
            var val = ""
            switch name {
            case "RepresentationID":
                val = representation.id ?? "1"
            case "Bandwidth":
                val = representation.bandwidth.map { String($0) } ?? "0"
            case "Number":
                val = String(number)
            case "Time":
                val = String(time)
            default:
                val = token
            }
            if pieces.count == 2 && pieces[1].hasSuffix("d") {
                let format = String(pieces[1].dropLast())
                if let width = Int(format), width > 0 {
                    val = String(repeating: "0", count: max(0, width - val.count)) + val
                }
            }
            output += val
            index = end + 1
        }

        if let direct = URL(string: output, relativeTo: baseURL)?.absoluteURL {
            return direct
        }
        throw LiveStreamRecorderError.assemblyFailed("Invalid expanded DASH URL: \(output)")
    }

    private func persistSessionCheckpoint(state: String) async {
        guard let sessionID = currentSessionID, let req = activeRequest, let scratchDir = sessionDirectory else { return }
        let record = LiveRecordingRecord(
            id: sessionID,
            request: req,
            state: state,
            recordedDurationSeconds: self.recordedDurationSeconds,
            recordedSegmentCount: self.recordedSegmentCount,
            bytesWritten: self.bytesWritten,
            recordedSegments: self.recordedSegments,
            initializationSegmentURLs: self.initializationSegmentURLs,
            committedSegmentKeys: Array(self.committedSegmentKeys),
            scratchDirectoryPath: scratchDir.path,
            outputContainerFormat: req.destinationURL.pathExtension,
            updatedAt: Date()
        )
        do {
            try await recordingStore?.save(record: record)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "[LiveStreamRecorder] Failed to persist recording snapshot for \(sessionID): \(error.localizedDescription)")
        }
    }

    // MARK: - Network Helpers

    private func fetchManifestData(url: URL, requestContext: BrowserRequestContext?) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        if let headers = requestContext?.effectiveHeaders(for: url) {
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }

        let (data, response) = try await urlSession.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw LiveStreamRecorderError.manifestFetchFailed("HTTP \(http.statusCode)")
        }
        return data
    }

    private func logCategory(for kind: StreamingManifestKind) -> String {
        switch kind {
        case .hls: return "Live HLS Recording"
        case .dash: return "Live DASH Recording"
        default: return "Live Recording"
        }
    }
}
