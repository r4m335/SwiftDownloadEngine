import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Unique identifier for downloads managed by `DownloadEngine`.
public typealias DownloadID = String

/// High-level, application-facing immutable snapshot of a download operation.
public struct DownloadSnapshot: Sendable, Equatable, Identifiable, Codable {
    public let id: DownloadID
    public let url: URL
    public let destinationURL: URL
    public let state: DownloadState
    public let priority: DownloadPriority
    public let completedBytes: Int64
    public let totalBytes: Int64?
    public let progressFraction: Double
    public let currentBytesPerSecond: Double
    public let averageBytesPerSecond: Double
    public let elapsedTime: TimeInterval
    public let estimatedTimeRemaining: TimeInterval?
    public let failureReason: String?
    public let checksumOutcome: ChecksumOutcome
    public let enqueuedAt: Date
    public let transportPolicy: HTTPTransportPolicy
    public var networkPolicy: DownloadNetworkPolicy

    public var isTerminal: Bool {
        state.isTerminal
    }

    public var canResume: Bool {
        state.canResume
    }

    public var isCompleted: Bool {
        state == .completed
    }

    public var isFailed: Bool {
        if case .failed = state { return true } else { return false }
    }

    public var isNonResumable: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("Resume unavailable") ||
                   reason.localizedCaseInsensitiveContains("non-resumable")
        }
        return false
    }

    public var isRateLimited: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("429") ||
                   reason.localizedCaseInsensitiveContains("rate-limit") ||
                   reason.localizedCaseInsensitiveContains("rate limited")
        }
        return false
    }

    public var isUnauthorized: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("unauthorized") ||
                   reason.localizedCaseInsensitiveContains("token expired") ||
                   reason.localizedCaseInsensitiveContains("401")
        }
        return false
    }

    public var isForbidden: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("forbidden") ||
                   reason.localizedCaseInsensitiveContains("access denied") ||
                   reason.localizedCaseInsensitiveContains("403")
        }
        return false
    }

    public var isLinkExpired: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("link expired") ||
                   reason.localizedCaseInsensitiveContains("not found") ||
                   reason.localizedCaseInsensitiveContains("404") ||
                   reason.localizedCaseInsensitiveContains("410")
        }
        return false
    }

    public var isTokenExpired: Bool {
        isUnauthorized
    }

    public var isAccessDenied: Bool {
        isForbidden
    }

    public var isOutOfDiskSpace: Bool {
        if case .failed(let reason) = state {
            return reason.localizedCaseInsensitiveContains("disk space") ||
                   reason.localizedCaseInsensitiveContains("out of space")
        }
        return false
    }

    public init(
        id: DownloadID,
        url: URL,
        destinationURL: URL,
        state: DownloadState,
        priority: DownloadPriority = .normal,
        completedBytes: Int64 = 0,
        totalBytes: Int64? = nil,
        progressFraction: Double = 0.0,
        currentBytesPerSecond: Double = 0.0,
        averageBytesPerSecond: Double = 0.0,
        elapsedTime: TimeInterval = 0.0,
        estimatedTimeRemaining: TimeInterval? = nil,
        failureReason: String? = nil,
        checksumOutcome: ChecksumOutcome = .notChecked,
        enqueuedAt: Date = Date(),
        transportPolicy: HTTPTransportPolicy = .foreground,
        networkPolicy: DownloadNetworkPolicy = .anyNetwork
    ) {
        self.id = id
        self.url = url
        self.destinationURL = destinationURL
        self.state = state
        self.priority = priority
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.progressFraction = progressFraction
        self.currentBytesPerSecond = currentBytesPerSecond
        self.averageBytesPerSecond = averageBytesPerSecond
        self.elapsedTime = elapsedTime
        self.estimatedTimeRemaining = estimatedTimeRemaining
        self.failureReason = failureReason
        self.checksumOutcome = checksumOutcome
        self.enqueuedAt = enqueuedAt
        self.transportPolicy = transportPolicy
        self.networkPolicy = networkPolicy
    }

    enum CodingKeys: String, CodingKey {
        case id, url, destinationURL, state, priority, completedBytes, totalBytes, progressFraction, currentBytesPerSecond, averageBytesPerSecond, elapsedTime, estimatedTimeRemaining, failureReason, checksumOutcome, enqueuedAt, transportPolicy, networkPolicy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(DownloadID.self, forKey: .id)
        url = try container.decode(URL.self, forKey: .url)
        destinationURL = try container.decode(URL.self, forKey: .destinationURL)
        state = try container.decode(DownloadState.self, forKey: .state)
        priority = try container.decodeIfPresent(DownloadPriority.self, forKey: .priority) ?? .normal
        completedBytes = try container.decodeIfPresent(Int64.self, forKey: .completedBytes) ?? 0
        totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes)
        progressFraction = try container.decodeIfPresent(Double.self, forKey: .progressFraction) ?? 0.0
        currentBytesPerSecond = try container.decodeIfPresent(Double.self, forKey: .currentBytesPerSecond) ?? 0.0
        averageBytesPerSecond = try container.decodeIfPresent(Double.self, forKey: .averageBytesPerSecond) ?? 0.0
        elapsedTime = try container.decodeIfPresent(TimeInterval.self, forKey: .elapsedTime) ?? 0.0
        estimatedTimeRemaining = try container.decodeIfPresent(TimeInterval.self, forKey: .estimatedTimeRemaining)
        failureReason = try container.decodeIfPresent(String.self, forKey: .failureReason)
        checksumOutcome = try container.decodeIfPresent(ChecksumOutcome.self, forKey: .checksumOutcome) ?? .notChecked
        enqueuedAt = try container.decodeIfPresent(Date.self, forKey: .enqueuedAt) ?? Date()
        transportPolicy = try container.decodeIfPresent(HTTPTransportPolicy.self, forKey: .transportPolicy) ?? .foreground
        networkPolicy = try container.decodeIfPresent(DownloadNetworkPolicy.self, forKey: .networkPolicy) ?? .anyNetwork
    }
}

/// Structured asynchronous event emitted during download and queue lifecycle transitions.
public enum DownloadEvent: Sendable, Equatable {
    case added(DownloadSnapshot)
    case queued(DownloadSnapshot)
    case started(DownloadSnapshot)
    case progressUpdated(DownloadSnapshot)
    case paused(DownloadSnapshot)
    case resumed(DownloadSnapshot)
    case completed(DownloadSnapshot)
    case failed(DownloadSnapshot, reason: String)
    case cancelled(DownloadSnapshot)
    case removed(id: DownloadID)
    case integrityVerified(id: DownloadID, outcome: ChecksumOutcome)
    case queueStateChanged(QueueSnapshot)

    public var downloadID: DownloadID? {
        switch self {
        case .added(let snap),
             .queued(let snap),
             .started(let snap),
             .progressUpdated(let snap),
             .paused(let snap),
             .resumed(let snap),
             .completed(let snap),
             .failed(let snap, _),
             .cancelled(let snap):
            return snap.id
        case .removed(let id),
             .integrityVerified(let id, _):
            return id
        case .queueStateChanged:
            return nil
        }
    }
}

/// Unified, high-level public facade coordinating download queues, transfers, and real-time event streams.
///
/// Features:
/// - Single Public Entry Point: Coordinates `DownloadQueueManager`, `DownloadCoordinator`, and `DownloadPersistenceStore`.
/// - Asynchronous Event Streams: Exposes `AsyncStream<DownloadEvent>` with non-competing, broadcast fan-out to multiple observers.
/// - Progress Event Coalescing: Throttles high-frequency progress emissions to avoid buffer overflow, while dispatching
///   all lifecycle state changes immediately.
/// - Authoritative State: Every snapshot reflects live engine and queue invariants without duplicating persisted storage.
/// - Thread-Safe Lifecycle: Built as an actor to enforce structured concurrency and eliminate data races.
public actor DownloadEngine {
    public let queueManager: DownloadQueueManager
    public let coordinator: DownloadCoordinator
    public let persistenceStore: DownloadPersistenceStore
    public let readabilityVerifier: MediaReadabilityVerifier
    public private(set) var configuration: EngineConfiguration

    private var subscribers: [UUID: AsyncStream<DownloadEvent>.Continuation] = [:]
    private var terminalEventsEmitted: Set<DownloadID> = []
    private var lastProgressEmittedAt: [DownloadID: TimeInterval] = [:]
    private var previousStates: [DownloadID: DownloadState] = [:]

    /// Designated initializer accepting a decoupled EngineConfiguration.
    /// The engine NEVER reads from UserDefaults or UI AppSettings directly.
    public init(
        configuration: EngineConfiguration,
        storageDirectoryURL: URL? = nil,
        session: URLSession? = nil,
        backgroundSessionManager: BackgroundDownloadSessionManager? = nil,
        readabilityVerifier: MediaReadabilityVerifier = DefaultMediaReadabilityVerifier()
    ) throws {
        self.configuration = configuration
        self.readabilityVerifier = readabilityVerifier
        let effectiveSession = session ?? ForegroundURLSession.make()
        let persistence = try DownloadPersistenceStore(storageDirectoryURL: storageDirectoryURL)
        let budget = SharedRequestBudget(
            maxGlobalRequests: configuration.maxGlobalRequests,
            maxRequestsPerHost: configuration.maxRequestsPerHost
        )
        let limiter = BandwidthLimiter(bytesPerSecond: configuration.globalBandwidthLimitBytesPerSecond)
        let bgManager: BackgroundDownloadSessionManager?
        if let backgroundSessionManager {
            bgManager = backgroundSessionManager
        } else {
            do {
                bgManager = try BackgroundDownloadSessionManager(
                    storageDirectoryURL: persistence.storageDirectoryURL,
                    persistenceStore: persistence
                )
            } catch {
                PipelineLogger.shared.log("[DownloadEngine] BackgroundDownloadSessionManager initialization failed: \(error.localizedDescription)")
                bgManager = nil
            }
        }
        let coord = try DownloadCoordinator(
            session: effectiveSession,
            persistenceStore: persistence,
            requestBudget: budget,
            globalBandwidthLimiter: limiter,
            backgroundSessionManager: bgManager
        )
        let queue = DownloadQueueManager(
            coordinator: coord,
            persistenceStore: persistence,
            maxConcurrentDownloads: configuration.maxConcurrentDownloads
        )
        self.queueManager = queue
        self.coordinator = coord
        self.persistenceStore = persistence

        Task { [weak self] in
            await self?.attachListeners()
        }
    }

    /// Convenience initializer configuring engine with default storage and components.
    public init(
        storageDirectoryURL: URL? = nil,
        maxConcurrentDownloads: Int = 3,
        maxGlobalRequests: Int = 12,
        maxRequestsPerHost: Int = 8,
        defaultHTTPDownloadPriority: DownloadPriority = .normal,
        globalBandwidthLimit: Int64? = nil,
        session: URLSession? = nil,
        backgroundSessionManager: BackgroundDownloadSessionManager? = nil,
        readabilityVerifier: MediaReadabilityVerifier = DefaultMediaReadabilityVerifier()
    ) throws {
        let config = EngineConfiguration(
            maxConcurrentDownloads: maxConcurrentDownloads,
            maxGlobalRequests: maxGlobalRequests,
            maxRequestsPerHost: maxRequestsPerHost,
            defaultHTTPDownloadPriority: defaultHTTPDownloadPriority,
            globalBandwidthLimitBytesPerSecond: globalBandwidthLimit
        )
        let effectiveSession = session ?? ForegroundURLSession.make()
        try self.init(
            configuration: config,
            storageDirectoryURL: storageDirectoryURL,
            session: effectiveSession,
            backgroundSessionManager: backgroundSessionManager,
            readabilityVerifier: readabilityVerifier
        )
    }

    /// Primary designated initializer accepting explicit engine components.
    public init(
        configuration: EngineConfiguration = .default,
        queueManager: DownloadQueueManager,
        coordinator: DownloadCoordinator,
        persistenceStore: DownloadPersistenceStore,
        readabilityVerifier: MediaReadabilityVerifier = DefaultMediaReadabilityVerifier()
    ) {
        self.configuration = configuration
        self.queueManager = queueManager
        self.coordinator = coordinator
        self.persistenceStore = persistenceStore
        self.readabilityVerifier = readabilityVerifier

        Task { [weak self] in
            await self?.attachListeners()
        }
    }

    /// Convenience initializer without configuration for legacy component injection.
    public init(
        queueManager: DownloadQueueManager,
        coordinator: DownloadCoordinator,
        persistenceStore: DownloadPersistenceStore,
        readabilityVerifier: MediaReadabilityVerifier = DefaultMediaReadabilityVerifier()
    ) {
        self.init(
            configuration: .default,
            queueManager: queueManager,
            coordinator: coordinator,
            persistenceStore: persistenceStore,
            readabilityVerifier: readabilityVerifier
        )
    }

    /// Dynamically applies a new EngineConfiguration at runtime.
    public func updateConfiguration(_ newConfig: EngineConfiguration) async throws {
        let previous = self.configuration
        self.configuration = newConfig
        try await queueManager.setMaxConcurrentDownloads(newConfig.maxConcurrentDownloads)
        try await queueManager.setMaxGlobalRequests(newConfig.maxGlobalRequests)
        try await queueManager.setMaxRequestsPerHost(newConfig.maxRequestsPerHost)
        await coordinator.globalBandwidthLimiter.setRateLimit(newConfig.globalBandwidthLimitBytesPerSecond)
        if previous.proxyEnabled != newConfig.proxyEnabled ||
            previous.proxyHost != newConfig.proxyHost ||
            previous.proxyPort != newConfig.proxyPort {
            await coordinator.updateSession(proxyDictionary: newConfig.connectionProxyDictionary)
        }
    }

    public weak var streamingOrchestrator: StreamingDownloadOrchestrator?
    private var streamingSpeeds: [DownloadID: Double] = [:]

    public func setStreamingOrchestrator(_ orchestrator: StreamingDownloadOrchestrator?) {
        self.streamingOrchestrator = orchestrator
    }

    public func getStreamingOrchestrator() -> StreamingDownloadOrchestrator? {
        self.streamingOrchestrator
    }

    private var listenersAttached = false

    /// Attaches internal listeners to `DownloadQueueManager` for automated event broadcasting.
    public func attachListeners() async {
        guard !listenersAttached else { return }
        listenersAttached = true
        await queueManager.setGlobalProgressHandler { [weak self] progress in
            Task { [weak self] in
                await self?.handleProgressUpdate(progress)
            }
        }
        await queueManager.setQueueChangedHandler { [weak self] snapshot in
            Task { [weak self] in
                await self?.handleQueueChanged(snapshot)
            }
        }
    }

    // MARK: - Event Subscription

    /// Subscribes to real-time download and queue lifecycle events via an `AsyncStream`.
    ///
    /// Each subscriber receives an independent, non-competing stream of broadcast events.
    /// When the consuming task is cancelled or finishes, observer registration is automatically cleaned up.
    public func events() -> AsyncStream<DownloadEvent> {
        let (stream, continuation) = AsyncStream<DownloadEvent>.makeStream(bufferingPolicy: .bufferingNewest(200))
        let subscriptionID = UUID()
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                await self?.removeSubscriber(subscriptionID)
            }
        }
        registerSubscriber(id: subscriptionID, continuation: continuation)
        return stream
    }

    private func registerSubscriber(id: UUID, continuation: AsyncStream<DownloadEvent>.Continuation) {
        subscribers[id] = continuation
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    /// Number of active event-stream subscribers.
    public var subscriberCount: Int {
        subscribers.count
    }

    private func broadcast(_ event: DownloadEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    // MARK: - Download Lifecycle Operations

    /// Enqueues a new download request through the engine pipeline.
    ///
    /// - Parameters:
    ///   - request: Target download request configuration.
    ///   - priority: Explicit scheduling priority; nil uses the configured HTTP default.
    ///   - autoStart: If true, immediately triggers the queue scheduler.
    /// - Returns: Initial immutable snapshot of the added download.
    @discardableResult
    public func addDownload(
        _ request: DownloadRequest,
        priority: DownloadPriority? = nil,
        autoStart: Bool = true
    ) async throws -> DownloadSnapshot {
        switch DownloadURLPolicy.classify(request.url) {
        case .directHTTP:
            break
        case .mustUseBlobCaptureService:
            throw DownloadQueueError.unsupportedScheme("Unsupported URL scheme 'blob'. Blob URLs must be captured in-browser via BrowserBlobCaptureService.")
        case .unsupported(let scheme, _):
            if scheme == "http" || scheme == "https" {
                throw DownloadQueueError.invalidURL("Download URL must have a valid non-empty host: \(BrowserURLResolver.sanitizeURLForLogging(request.url))")
            } else {
                let schemeName = scheme.isEmpty ? "unknown" : scheme
                throw DownloadQueueError.unsupportedScheme("Unsupported URL scheme '\(schemeName)'. Only HTTP and HTTPS URLs can be downloaded through the standard download engine.")
            }
        }
        await attachListeners()
        let item = try await queueManager.add(
            request,
            priority: priority ?? configuration.defaultHTTPDownloadPriority,
            autoStart: autoStart
        )
        let snap = await makeSnapshot(from: item)
        previousStates[request.id] = item.state
        terminalEventsEmitted.remove(request.id)

        broadcast(.added(snap))
        if item.state == .pending {
            broadcast(.queued(snap))
        }
        return snap
    }

    @discardableResult
    public func importCompletedFile(
        fileURL: URL,
        originalURL: URL,
        filename: String,
        mimeType: String? = nil
    ) async throws -> DownloadSnapshot {
        await attachListeners()
        guard fileURL.isFileURL,
              let totalBytes = FileManager.default.fileSize(atPath: fileURL.path),
              totalBytes >= 0 else {
            throw DownloadQueueError.persistenceError("The captured file is missing or has no valid size.")
        }

        let now = Date()
        let record = DownloadRecord(
            originalURL: originalURL,
            resolvedURL: originalURL,
            destinationURL: fileURL,
            totalSize: totalBytes,
            state: .completed,
            storageMode: .directSeek,
            transportPolicy: .foreground,
            suggestedFilename: filename,
            mimeType: mimeType,
            createdAt: now,
            updatedAt: now,
            segments: [
                SegmentRecord(
                    id: 0,
                    startOffset: 0,
                    endOffset: max(0, totalBytes - 1),
                    length: totalBytes,
                    completedBytes: totalBytes
                )
            ]
        )
        do {
            try await persistenceStore.save(record)
            let item = try await queueManager.addCompletedFile(record: record)
            let snapshot = await makeSnapshot(from: item)
            previousStates[item.id] = .completed
            terminalEventsEmitted.insert(item.id)
            broadcast(.added(snapshot))
            broadcast(.completed(snapshot))
            return snapshot
        } catch {
            do {
                try await persistenceStore.delete(tag: record.id)
            } catch let delErr {
                PipelineLogger.shared.log("[DownloadEngine] Warning: Rollback delete failed for \(record.id): \(delErr.localizedDescription)")
            }
            if let persistenceError = error as? DownloadQueueError {
                throw persistenceError
            }
            throw DownloadQueueError.persistenceError(error.localizedDescription)
        }
    }

    /// Registers an active streaming download (e.g. HLS or DASH), writing it to persistence
    /// and adding it to the queue manager so it immediately appears in the active Downloads UI.
    @discardableResult
    public func registerStreamingDownload(
        id: DownloadID,
        manifestURL: URL,
        destinationURL: URL,
        filename: String,
        totalBytes: Int64,
        mimeType: String? = "video/mp4"
    ) async throws -> DownloadSnapshot {
        await attachListeners()
        let now = Date()
        let record = DownloadRecord(
            id: id,
            originalURL: manifestURL,
            resolvedURL: manifestURL,
            destinationURL: destinationURL,
            totalSize: totalBytes,
            state: .downloading,
            storageMode: .directSeek,
            transportPolicy: .foreground,
            suggestedFilename: filename,
            mimeType: mimeType,
            createdAt: now,
            updatedAt: now,
            segments: [
                SegmentRecord(
                    id: 0,
                    startOffset: 0,
                    endOffset: max(0, totalBytes - 1),
                    length: totalBytes,
                    completedBytes: 0
                )
            ]
        )
        try await persistenceStore.save(record)
        let matchingPrepIDs = await queueManager.preparingIDs(matching: manifestURL)
        for prepID in matchingPrepIDs {
            await removePreparingDownload(id: prepID)
        }
        let item = try await queueManager.addActiveStreamingDownload(record: record)
        let snapshot = await makeSnapshot(from: item)
        previousStates[item.id] = .downloading
        broadcast(.added(snapshot))
        broadcast(.started(snapshot))
        return snapshot
    }

    /// Updates the progress of an active streaming download and broadcasts progress updates to the UI.
    public func updateStreamingDownloadProgress(
        id: DownloadID,
        completedBytes: Int64,
        totalBytes: Int64?,
        bytesPerSecond: Double = 0.0
    ) async {
        streamingSpeeds[id] = bytesPerSecond
        await queueManager.updateStreamingProgress(id: id, completedBytes: completedBytes, totalBytes: totalBytes)
        if let item = await queueManager.item(for: id) {
            let snapshot = await makeSnapshot(from: item)
            broadcast(.progressUpdated(snapshot))
        }
    }

    /// Completes an active streaming download after segments are assembled into the final playable file.
    @discardableResult
    public func completeStreamingDownload(
        id: DownloadID,
        finalFileURL: URL,
        totalBytes: Int64
    ) async throws -> DownloadSnapshot {
        let localFileURL = finalFileURL

        // Validate localFileURL
        guard FileManager.default.fileExists(atPath: localFileURL.path) else {
            let reason = "File not found at path: \(localFileURL.path)"
            PipelineLogger.shared.log("[DownloadEngine] \(reason)")
            await failStreamingDownload(id: id, reason: reason)
            throw DownloadError.fileNotFound
        }

        let actualSize = FileManager.default.fileSize(atPath: localFileURL.path) ?? totalBytes
        PipelineLogger.shared.log("[DownloadEngine] Validated localFileURL: \(localFileURL.path), size: \(actualSize) bytes, extension: .\(localFileURL.pathExtension)")

        // Verify media readability via injected verifier
        let isReadable = await readabilityVerifier.isMediaReadable(at: localFileURL)
        if !isReadable {
            let reason = "Failed to read final media file (format: \(localFileURL.pathExtension))"
            PipelineLogger.shared.log("[DownloadEngine] \(reason)")
            await failStreamingDownload(id: id, reason: reason)
            throw DownloadError.invalidMediaFile(reason)
        }

        await queueManager.completeStreaming(id: id, finalDestinationURL: localFileURL, totalBytes: actualSize)
        do {
            if let existing = try await persistenceStore.fetch(tag: id) {
                let updated = DownloadRecord(
                    id: existing.id,
                    originalURL: existing.originalURL,
                    resolvedURL: existing.resolvedURL,
                    destinationURL: finalFileURL,
                    totalSize: totalBytes,
                    state: .completed,
                    storageMode: existing.storageMode,
                    transportPolicy: existing.transportPolicy,
                    eTag: existing.eTag,
                    lastModified: existing.lastModified,
                    suggestedFilename: existing.suggestedFilename,
                    mimeType: existing.mimeType,
                    headers: existing.headers,
                    createdAt: existing.createdAt,
                    updatedAt: Date(),
                    segments: [
                        SegmentRecord(
                            id: 0,
                            startOffset: 0,
                            endOffset: max(0, totalBytes - 1),
                            length: totalBytes,
                            completedBytes: totalBytes
                        )
                    ]
                )
                try await persistenceStore.save(updated)
            }
        } catch {
            PipelineLogger.shared.log("[DownloadEngine] Error saving completed record for \(id): \(error.localizedDescription)")
            throw error
        }
        streamingSpeeds.removeValue(forKey: id)
        if let item = await queueManager.item(for: id) {
            let snapshot = await makeSnapshot(from: item)
            previousStates[item.id] = .completed
            terminalEventsEmitted.insert(item.id)
            broadcast(.completed(snapshot))
            let filename = localFileURL.lastPathComponent
            DownloadNotificationManager.postDownloadCompletedNotification(filename: filename, downloadID: id)
            return snapshot
        }
        throw DownloadQueueError.downloadNotFound(id: id)
    }

    /// Marks an active streaming download as failed and broadcasts the failure to the UI.
    public func failStreamingDownload(
        id: DownloadID,
        reason: String
    ) async {
        await queueManager.failStreaming(id: id, reason: reason)
        do {
            if var record = try await persistenceStore.fetch(tag: id) {
                record.state = .failed(reason: reason)
                record.updatedAt = Date()
                try await persistenceStore.save(record)
            }
        } catch {
            PipelineLogger.shared.log("[DownloadEngine] Error saving failed record for \(id): \(error.localizedDescription)")
        }
        streamingSpeeds.removeValue(forKey: id)
        if let item = await queueManager.item(for: id) {
            let snapshot = await makeSnapshot(from: item)
            previousStates[item.id] = .failed(reason: reason)
            broadcast(.failed(snapshot, reason: reason))
        }
    }

    /// Records a download that failed before or during initialization so it appears in Downloads with error details.
    @discardableResult
    public func recordFailedDownload(
        url: URL,
        destinationURL: URL,
        filename: String,
        reason: String,
        mimeType: String? = nil
    ) async -> DownloadSnapshot? {
        await attachListeners()
        let now = Date()
        let id = UUID().uuidString.lowercased()
        let record = DownloadRecord(
            id: id,
            originalURL: url,
            resolvedURL: url,
            destinationURL: destinationURL,
            totalSize: 0,
            state: .failed(reason: reason),
            storageMode: .directSeek,
            transportPolicy: .foreground,
            suggestedFilename: filename,
            mimeType: mimeType,
            createdAt: now,
            updatedAt: now,
            segments: []
        )
        do {
            try await persistenceStore.save(record)
        } catch {
            PipelineLogger.shared.log("[DownloadEngine] Error persisting failed download record for \(filename): \(error.localizedDescription)")
        }
        let item = await queueManager.addFailedRecord(record: record, reason: reason)
        let snapshot = await makeSnapshot(from: item)
        previousStates[item.id] = .failed(reason: reason)
        terminalEventsEmitted.insert(item.id)
        broadcast(.added(snapshot))
        broadcast(.failed(snapshot, reason: reason))
        return snapshot
    }

    /// Registers a temporary preparing download item in `.probing` state so it immediately appears in Downloads.
    @discardableResult
    public func registerPreparingDownload(
        id: DownloadID,
        url: URL,
        destinationURL: URL,
        filename: String,
        mimeType: String? = nil
    ) async -> DownloadSnapshot {
        await attachListeners()
        let now = Date()
        let record = DownloadRecord(
            id: id,
            originalURL: url,
            resolvedURL: url,
            destinationURL: destinationURL,
            totalSize: 0,
            state: .probing,
            storageMode: .directSeek,
            transportPolicy: .foreground,
            suggestedFilename: filename,
            mimeType: mimeType,
            createdAt: now,
            updatedAt: now,
            segments: []
        )
        let item = await queueManager.addPreparingRecord(record: record)
        let snapshot = await makeSnapshot(from: item)
        previousStates[item.id] = .probing
        broadcast(.added(snapshot))
        return snapshot
    }

    /// Removes a temporary preparing download item (for example when replaced by the real transfer or quality picker).
    public func removePreparingDownload(id: DownloadID) async {
        await queueManager.removePreparingRecord(id: id)
        previousStates.removeValue(forKey: id)
        terminalEventsEmitted.remove(id)
        do {
            try await persistenceStore.delete(tag: id)
        } catch {
            // Preparing items are only persisted if they transition to failed
        }
        broadcast(.removed(id: id))
    }

    /// Enqueues multiple download requests in bulk.
    @discardableResult
    public func addDownloads(
        _ requests: [DownloadRequest],
        priority: DownloadPriority? = nil,
        autoStart: Bool = true
    ) async throws -> [DownloadSnapshot] {
        await attachListeners()
        var added: [DownloadSnapshot] = []
        let resolvedPriority = priority ?? configuration.defaultHTTPDownloadPriority
        for req in requests {
            let snap = try await addDownload(req, priority: resolvedPriority, autoStart: false)
            added.append(snap)
        }
        if autoStart {
            _ = try await queueManager.add([], autoStart: true)
        }
        return added
    }

    /// Cooperatively pauses an active or queued download.
    public func pauseDownload(id: DownloadID) async throws {
        await attachListeners()
        if let orchestrator = streamingOrchestrator, await orchestrator.isManaging(id: id) {
            try await orchestrator.pause(transferID: id)
            await queueManager.pauseStreaming(id: id)
            do {
                if var record = try await persistenceStore.fetch(tag: id) {
                    record.state = .paused
                    record.updatedAt = Date()
                    try await persistenceStore.save(record)
                }
            } catch {
                PipelineLogger.shared.log("[DownloadEngine] Error saving paused record for \(id): \(error.localizedDescription)")
                throw error
            }
            if let item = await queueManager.item(for: id) {
                let snap = await makeSnapshot(from: item)
                previousStates[item.id] = .paused
                broadcast(.paused(snap))
            }
            return
        }
        try await queueManager.pause(id: id)
    }

    /// Resumes an interrupted or paused download.
    public func resumeDownload(id: DownloadID) async throws {
        await attachListeners()
        terminalEventsEmitted.remove(id)
        if let orchestrator = streamingOrchestrator, await orchestrator.isManaging(id: id) {
            try await orchestrator.resume(transferID: id)
            await queueManager.resumeStreaming(id: id)
            do {
                if var record = try await persistenceStore.fetch(tag: id) {
                    record.state = .downloading
                    record.updatedAt = Date()
                    try await persistenceStore.save(record)
                }
            } catch {
                PipelineLogger.shared.log("[DownloadEngine] Error saving downloading record for \(id): \(error.localizedDescription)")
                throw error
            }
            if let item = await queueManager.item(for: id) {
                let snap = await makeSnapshot(from: item)
                previousStates[item.id] = .downloading
                broadcast(.resumed(snap))
            }
            return
        }
        try await queueManager.resume(id: id)
    }

    /// Restarts a download from byte 0.
    public func restartDownload(id: DownloadID) async throws {
        await attachListeners()
        terminalEventsEmitted.remove(id)
        try await queueManager.restart(id: id)
    }

    /// Cancels a download, stopping active transfers and optionally deleting destination files.
    public func cancelDownload(id: DownloadID, deleteFile: Bool = false) async throws {
        if let orchestrator = streamingOrchestrator, await orchestrator.isManaging(id: id) {
            await orchestrator.cancel(transferID: id)
            try await queueManager.cancel(id: id, deleteDestinationFile: deleteFile)
            return
        }
        try await queueManager.cancel(id: id, deleteDestinationFile: deleteFile)
    }

    /// Removes a download record from the queue.
    ///
    /// - Parameters:
    ///   - id: Identifier of the download to remove.
    ///   - deleteFile: If false (default), the partially or fully downloaded file is preserved on disk.
    public func removeDownload(id: DownloadID, deleteFile: Bool = false) async throws {
        if let orchestrator = streamingOrchestrator {
            await orchestrator.removePersistedTransfer(id: id, deleteOutputFile: deleteFile)
        }
        try await queueManager.removeFromQueue(id: id, deleteDestinationFile: deleteFile)
    }

    /// Explicitly deletes the physical file for a download from disk, updating or removing the record.
    public func deleteDownloadedFile(id: DownloadID, keepRecord: Bool = true) async throws {
        if let orchestrator = streamingOrchestrator {
            await orchestrator.removePersistedTransfer(id: id, deleteOutputFile: true)
        }
        try await queueManager.deleteDownloadedFile(id: id, keepRecord: keepRecord)
        if keepRecord, let item = await queueManager.item(for: id) {
            let snap = await makeSnapshot(from: item)
            broadcast(.failed(snap, reason: "Downloaded file missing from disk"))
        }
    }

    /// Retries an eligible failed download.
    public func retryDownload(id: DownloadID) async throws {
        await attachListeners()
        terminalEventsEmitted.remove(id)
        try await queueManager.retry(id: id)
    }

    /// Pauses all active and queued downloads in bulk.
    public func pauseAllDownloads() async {
        if let orchestrator = streamingOrchestrator {
            await orchestrator.pauseAll()
        }
        await queueManager.pauseAll()
    }

    /// Resumes all paused downloads in bulk.
    public func resumeAllDownloads() async {
        if let orchestrator = streamingOrchestrator {
            await orchestrator.resumeAll()
        }
        await queueManager.resumeAll()
    }

    /// Cancels all active and queued downloads in bulk.
    public func cancelAllDownloads(deleteFiles: Bool = false) async {
        if let orchestrator = streamingOrchestrator {
            await orchestrator.cancelAll()
        }
        await queueManager.cancelAll(deleteDestinationFiles: deleteFiles)
    }

    // MARK: - State & Inspection APIs

    /// Returns the authoritative snapshot for a specific download ID.
    public func snapshot(for id: DownloadID) async -> DownloadSnapshot? {
        guard let item = await queueManager.item(for: id) else { return nil }
        return await makeSnapshot(from: item)
    }

    /// Returns snapshots of all downloads in priority and sequence order.
    public func allSnapshots() async -> [DownloadSnapshot] {
        let items = await queueManager.allItems()
        var result: [DownloadSnapshot] = []
        for item in items {
            let snap = await makeSnapshot(from: item)
            result.append(snap)
        }
        return result
    }

    /// Returns a high-level summary snapshot of the overall queue.
    public func queueSnapshot() async -> QueueSnapshot {
        await queueManager.snapshot()
    }

    /// Awaits until all pending and active downloads in the queue have settled or completed.
    public func waitUntilIdle(timeoutSeconds: TimeInterval = 10.0) async throws {
        try await queueManager.waitUntilIdle(timeoutSeconds: timeoutSeconds)
    }

    /// Restores the queue state from persistent disk storage after application or process launch.
    public func restoreQueue(autoStart: Bool = true) async throws {
        try await queueManager.restoreQueue(autoStart: autoStart)
    }

    /// Reconciles system background tasks with persisted manifests and on-disk part files.
    public func reconcileBackgroundTransfers() async throws -> BackgroundReconciliationReport {
        try await coordinator.reconcileBackgroundTransfers()
    }

    /// Exports the current queue into a versioned JSON manifest with sensitive headers stripped.
    public func exportQueueData(includeCompleted: Bool = true) async throws -> Data {
        try await queueManager.exportQueueData(includeCompleted: includeCompleted)
    }

    /// Imports entries from a `QueueExportManifest` JSON payload into the queue.
    @discardableResult
    public func importQueueData(
        _ data: Data,
        destinationDirectory: URL? = nil,
        autoStart: Bool = false
    ) async throws -> [QueueItem] {
        try await importQueueDataWithReport(
            data,
            destinationDirectory: destinationDirectory,
            autoStart: autoStart
        ).importedItems
    }

    /// Imports entries from a `QueueExportManifest` JSON payload and reports entries whose credentials were stripped.
    public func importQueueDataWithReport(
        _ data: Data,
        destinationDirectory: URL? = nil,
        autoStart: Bool = false
    ) async throws -> QueueImportReport {
        let dir = destinationDirectory ?? DownloadsDirectoryManager.defaultDownloadsDirectory()
        return try await queueManager.importQueueDataWithReport(
            data,
            destinationDirectory: dir,
            autoStart: autoStart
        )
    }

    // MARK: - Resource & Bandwidth Throttling Configuration

    /// Updates the global in-flight HTTP request limit across all downloads.
    public func setMaxGlobalRequests(_ limit: Int) async throws {
        try await queueManager.setMaxGlobalRequests(limit)
    }

    /// Updates the maximum number of in-flight HTTP requests allowed per host.
    public func setMaxRequestsPerHost(_ limit: Int) async throws {
        try await queueManager.setMaxRequestsPerHost(limit)
    }

    /// Updates or removes the global bandwidth rate limit.
    public func setGlobalSpeedLimit(_ bytesPerSecond: Int64?) async {
        await queueManager.setGlobalSpeedLimit(bytesPerSecond)
    }

    /// Updates or removes an individual download's bandwidth rate limit.
    public func setSpeedLimit(for id: DownloadID, bytesPerSecond: Int64?) async {
        await queueManager.setSpeedLimit(for: id, bytesPerSecond: bytesPerSecond)
    }

    /// Updates maximum concurrent downloads allowed in the queue.
    public func setMaxConcurrentDownloads(_ limit: Int) async throws {
        try await queueManager.setMaxConcurrentDownloads(limit)
    }

    /// Retrieves current speed and ETA metrics for a download.
    public func speedMetrics(for id: DownloadID) async -> SpeedMetrics? {
        await queueManager.speedMetrics(for: id)
    }

    /// Retrieves the final checksum verification outcome for a completed download.
    public func checksumOutcome(for id: DownloadID) async -> ChecksumOutcome {
        await queueManager.checksumOutcome(for: id)
    }

    // MARK: - Internal Event Dispatching

    private func handleProgressUpdate(_ progress: CoordinatorProgress) async {
        guard let item = await queueManager.item(for: progress.downloadID) else { return }
        let snap = await makeSnapshot(from: item, progress: progress)

        // Coalesce high-frequency progress events (maximum 20 Hz / once per 50ms per download)
        let now = ProcessInfo.processInfo.systemUptime
        let last = lastProgressEmittedAt[progress.downloadID] ?? 0
        if now - last >= 0.05 {
            lastProgressEmittedAt[progress.downloadID] = now
            broadcast(.progressUpdated(snap))
        }
    }

    private func handleQueueChanged(_ queueSnap: QueueSnapshot) async {
        for item in queueSnap.items {
            let id = item.id
            let prevState = previousStates[id]
            let currState = item.state
            previousStates[id] = currState

            let snap = await makeSnapshot(from: item)

            // Trigger lifecycle event only on real state transitions
            if prevState != currState {
                if prevState == .paused && (currState == .pending || currState == .downloading) {
                    broadcast(.resumed(snap))
                }

                switch currState {
                case .pending:
                    if prevState != .paused && prevState != nil {
                        broadcast(.queued(snap))
                    }
                case .downloading:
                    terminalEventsEmitted.remove(id)
                    broadcast(.started(snap))
                case .paused:
                    broadcast(.paused(snap))
                case .completed:
                    if !terminalEventsEmitted.contains(id) {
                        terminalEventsEmitted.insert(id)
                        broadcast(.completed(snap))
                        let filename = snap.destinationURL.lastPathComponent
                        DownloadNotificationManager.postDownloadCompletedNotification(filename: filename, downloadID: id)
                        let outcome = await coordinator.checksumOutcome(for: id)
                        if outcome != .notChecked {
                            broadcast(.integrityVerified(id: id, outcome: outcome))
                        }
                    }
                case .failed(let reason):
                    if !terminalEventsEmitted.contains(id) {
                        terminalEventsEmitted.insert(id)
                        broadcast(.failed(snap, reason: reason))
                    }
                case .cancelled:
                    if !terminalEventsEmitted.contains(id) {
                        terminalEventsEmitted.insert(id)
                        broadcast(.cancelled(snap))
                    }
                case .probing:
                    break
                }
            }
        }

        // Detect items removed from queue
        let currentIDs = Set(queueSnap.items.map { $0.id })
        for knownID in previousStates.keys where !currentIDs.contains(knownID) {
            previousStates.removeValue(forKey: knownID)
            terminalEventsEmitted.remove(knownID)
            lastProgressEmittedAt.removeValue(forKey: knownID)
            broadcast(.removed(id: knownID))
        }

        broadcast(.queueStateChanged(queueSnap))
    }

    private func makeSnapshot(from item: QueueItem, progress: CoordinatorProgress? = nil) async -> DownloadSnapshot {
        let coordProg: CoordinatorProgress?
        if let progress = progress {
            coordProg = progress
        } else {
            coordProg = await coordinator.currentProgress(for: item.id)
        }
        let metrics = await coordinator.speedMetrics(for: item.id)
        let outcome = await coordinator.checksumOutcome(for: item.id)

        var failureReason: String? = nil
        if case .failed(let reason) = item.state {
            failureReason = reason
        }

        let streamSpeed = streamingSpeeds[item.id]
        let currentBps = metrics?.currentBytesPerSecond ?? coordProg?.currentBytesPerSecond ?? streamSpeed ?? 0
        let avgBps = metrics?.averageBytesPerSecond ?? coordProg?.averageBytesPerSecond ?? streamSpeed ?? 0

        return DownloadSnapshot(
            id: item.id,
            url: item.request.url,
            destinationURL: item.request.destinationURL,
            state: item.state,
            priority: item.priority,
            completedBytes: item.completedBytes,
            totalBytes: item.totalBytes,
            progressFraction: item.fractionCompleted,
            currentBytesPerSecond: currentBps,
            averageBytesPerSecond: avgBps,
            elapsedTime: metrics?.elapsedTime ?? coordProg?.elapsedTime ?? 0,
            estimatedTimeRemaining: metrics?.estimatedTimeRemaining ?? coordProg?.estimatedTimeRemaining,
            failureReason: failureReason,
            checksumOutcome: outcome,
            enqueuedAt: item.enqueuedAt,
            transportPolicy: item.request.transportPolicy,
            networkPolicy: item.request.networkPolicy
        )
    }

    /// Configures earliestBeginDate on background session tasks via the coordinator.
    public func setBackgroundEarliestBeginDate(_ date: Date?, for downloadID: String? = nil) async {
        await coordinator.setBackgroundEarliestBeginDate(date, for: downloadID)
    }

    /// Moves a scheduled HTTP download to background URLSession transport and
    /// creates its segment tasks with the requested earliest start date.
    public func handoffScheduledDownloadToBackground(
        id: DownloadID,
        earliestBeginDate: Date,
        networkPolicy: DownloadNetworkPolicy? = nil
    ) async throws {
        if let networkPolicy {
            try await queueManager.setNetworkPolicy(networkPolicy, for: id)
            do {
                if var record = try await persistenceStore.fetch(tag: id) {
                    record.networkPolicy = networkPolicy
                    try await persistenceStore.save(record)
                }
            } catch {
                PipelineLogger.shared.log("[DownloadEngine] Error updating network policy for \(id): \(error.localizedDescription)")
                throw error
            }
        }
        try await queueManager.handoffToBackground(id: id, earliestBeginDate: earliestBeginDate)
    }

    /// Hands off all active foreground HTTP transfers to the background URLSession transport
    /// so they continue progressing seamlessly when the app enters inactive or background states.
    public func handoffActiveDownloadsToBackground() async {
        let snapshot = await queueManager.snapshot()
        for item in snapshot.items {
            guard item.request.transportPolicy == .foreground,
                  item.state == .downloading || item.state == .pending || item.state == .probing else {
                continue
            }
            // Skip streaming parent transfer entries as their segments are orchestrated by StreamingDownloadOrchestrator
            guard !item.id.hasPrefix("stream-run-") && !item.id.hasPrefix("hls-") && !item.id.hasPrefix("dash-") && !item.request.url.pathExtension.lowercased().contains("m3u8") && !item.request.url.pathExtension.lowercased().contains("mpd") else {
                continue
            }
            do {
                try await queueManager.handoffToBackground(id: item.id, earliestBeginDate: Date())
                PipelineLogger.shared.log(stage: .coordinator, message: "[DownloadEngine] Successfully handed off active download \(item.id) to background transport.")
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "[DownloadEngine] Failed to hand off active download \(item.id) to background: \(error.localizedDescription)")
            }
        }
        await streamingOrchestrator?.handoffActiveStreamingToBackground()
    }

    /// Updates the durable queue and download record network policy.
    public func setDownloadNetworkPolicy(_ policy: DownloadNetworkPolicy, for id: DownloadID) async throws {
        try await queueManager.setNetworkPolicy(policy, for: id)
        do {
            if var record = try await persistenceStore.fetch(tag: id) {
                record.networkPolicy = policy
                try await persistenceStore.save(record)
            }
        } catch {
            PipelineLogger.shared.log("[DownloadEngine] Error persisting network policy for \(id): \(error.localizedDescription)")
            throw error
        }
    }

    /// Updates the destination URL of a completed download across the queue manifest and durable record.
    public func updateDestinationURL(id: DownloadID, newDestinationURL: URL) async {
        await queueManager.updateDestinationURL(id: id, newDestinationURL: newDestinationURL)
        do {
            if var record = try await persistenceStore.fetch(tag: id) {
                record.destinationURL = newDestinationURL
                record.updatedAt = Date()
                try await persistenceStore.save(record)
            }
        } catch {
            PipelineLogger.shared.log("[DownloadEngine] Failed to update destination URL for \(id): \(error.localizedDescription)")
        }
    }

    /// Closes all active event streams upon engine termination.
    public func shutdown() {
        for continuation in subscribers.values {
            continuation.finish()
        }
        subscribers.removeAll()
    }

    deinit {
        for continuation in subscribers.values {
            continuation.finish()
        }
    }
}
