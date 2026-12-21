import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Scheduling priority for queued downloads.
///
/// Deterministic ordering: Higher priority downloads are scheduled ahead of lower priority downloads.
/// Within identical priority levels, deterministic FIFO (First-In, First-Out) scheduling applies.
public enum DownloadPriority: Int, Codable, Comparable, CaseIterable, Sendable {
    case low = 1
    case normal = 2
    case high = 3

    public static func < (lhs: DownloadPriority, rhs: DownloadPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Durable metadata and state representation of an item in the download queue.
public struct QueueItem: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var request: DownloadRequest
    public var priority: DownloadPriority
    public var sequenceIndex: Int64
    public var enqueuedAt: Date
    public var state: DownloadState
    public var completedBytes: Int64
    public var totalBytes: Int64?

    public var fractionCompleted: Double {
        guard let total = totalBytes, total > 0 else { return 0.0 }
        return min(1.0, Double(completedBytes) / Double(total))
    }

    public init(
        request: DownloadRequest,
        priority: DownloadPriority = .normal,
        sequenceIndex: Int64 = 0,
        enqueuedAt: Date = Date(),
        state: DownloadState = .pending,
        completedBytes: Int64 = 0,
        totalBytes: Int64? = nil
    ) {
        self.id = request.id
        self.request = request
        self.priority = priority
        self.sequenceIndex = sequenceIndex
        self.enqueuedAt = enqueuedAt
        self.state = state
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }
}

/// Durable serializable manifest representing the persistent state of the queue on disk.
public struct QueueManifest: Codable, Sendable, SchemaVersioned {
    public static let currentSchemaVersion: Int = 1
    public var schemaVersion: Int
    public var maxConcurrentDownloads: Int
    public var sequenceCounter: Int64
    public var items: [QueueItem]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        maxConcurrentDownloads: Int,
        sequenceCounter: Int64,
        items: [QueueItem]
    ) {
        self.schemaVersion = schemaVersion
        self.maxConcurrentDownloads = maxConcurrentDownloads
        self.sequenceCounter = sequenceCounter
        self.items = items
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case maxConcurrentDownloads
        case sequenceCounter
        case items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.maxConcurrentDownloads = try container.decode(Int.self, forKey: .maxConcurrentDownloads)
        self.sequenceCounter = try container.decode(Int64.self, forKey: .sequenceCounter)
        self.items = try container.decode([QueueItem].self, forKey: .items)
    }
}

/// Point-in-time snapshot of the overall queue state and metrics.
public struct QueueSnapshot: Sendable, Equatable {
    public let totalItems: Int
    public let activeCount: Int
    public let queuedCount: Int
    public let pausedCount: Int
    public let completedCount: Int
    public let failedCount: Int
    public let cancelledCount: Int
    public let items: [QueueItem]

    public init(
        totalItems: Int,
        activeCount: Int,
        queuedCount: Int,
        pausedCount: Int,
        completedCount: Int,
        failedCount: Int,
        cancelledCount: Int,
        items: [QueueItem]
    ) {
        self.totalItems = totalItems
        self.activeCount = activeCount
        self.queuedCount = queuedCount
        self.pausedCount = pausedCount
        self.completedCount = completedCount
        self.failedCount = failedCount
        self.cancelledCount = cancelledCount
        self.items = items
    }
}

/// Errors raised by `DownloadQueueManager`.
public enum DownloadQueueError: Error, LocalizedError, Equatable, Sendable {
    case downloadAlreadyExists(id: String)
    case downloadNotFound(id: String)
    case invalidStateTransition(id: String, from: DownloadState, to: DownloadState)
    case invalidConcurrencyLimit(Int)
    case persistenceError(String)
    case unsupportedScheme(String)
    case invalidURL(String)
    case fileNotFound
    case fileNotFoundAtPath(String)
    case invalidMediaFile(String)
    case muxingFailed(String)
    case unauthorized(url: URL)
    case forbidden(url: URL)
    case linkExpired(url: URL)
    case tokenExpired(url: URL)
    case accessDenied(url: URL, cooldownUntil: Date)
    case rateLimited(url: URL, retryAfter: TimeInterval?)
    case nonResumable(url: URL)
    case outOfDiskSpace(required: Int64, available: Int64)
    case destinationPathAlreadyInUse(path: String)

    public var errorDescription: String? {
        switch self {
        case .destinationPathAlreadyInUse(let path):
            return "Destination path '\(path)' is already in use by another download in the queue"
        case .downloadAlreadyExists(let id):
            return "Download with ID '\(id)' already exists in queue"
        case .downloadNotFound(let id):
            return "Download with ID '\(id)' not found in queue"
        case .invalidStateTransition(let id, let from, let to):
            return "Invalid queue state transition for '\(id)': from \(from) to \(to)"
        case .invalidConcurrencyLimit(let limit):
            return "Concurrency limit must be greater than zero, got: \(limit)"
        case .persistenceError(let reason):
            return "Queue persistence error: \(reason)"
        case .unsupportedScheme(let reason):
            return "Unsupported URL scheme: \(reason)"
        case .invalidURL(let reason):
            return "Invalid download URL: \(reason)"
        case .fileNotFound:
            return "File not found"
        case .fileNotFoundAtPath(let path):
            return "File not found at path: \(path)"
        case .invalidMediaFile(let reason):
            return reason
        case .muxingFailed(let reason):
            return reason
        case .unauthorized(let url):
            return "Authentication required (HTTP 401) for \(url.host ?? url.absoluteString). Please log in to continue download."
        case .forbidden(let url):
            return "Access forbidden (HTTP 403) for \(url.host ?? url.absoluteString). Please refresh the download link."
        case .linkExpired(let url):
            return "Download link expired or not found (HTTP 404/410) for \(url.host ?? url.absoluteString). Please refresh the download link."
        case .tokenExpired(let url):
            return "Session or token expired (HTTP 401) for \(url.host ?? url.absoluteString). Please re-login or refresh the download link."
        case .accessDenied(let url, let cooldown):
            let seconds = max(0, Int(cooldown.timeIntervalSinceNow))
            return "Access denied (HTTP 403) for \(url.host ?? url.absoluteString). Automatic retry paused for \(seconds)s cooldown."
        case .rateLimited(let url, let retryAfter):
            if let sec = retryAfter {
                return "Rate limited (HTTP 429) for \(url.host ?? url.absoluteString). Retry after \(Int(sec))s."
            } else {
                return "Rate limited (HTTP 429) for \(url.host ?? url.absoluteString). Backing off before retrying."
            }
        case .nonResumable(let url):
            return "Server does not support range requests or reliable resumption for \(url.host ?? url.absoluteString)."
        case .outOfDiskSpace(let required, let available):
            return "Insufficient disk space: required \(required) bytes, but only \(available) bytes are available."
        }
    }
}

public typealias DownloadError = DownloadQueueError

/// Persistent download queue and global lifecycle manager.
///
/// Features:
/// - Global Concurrency Control: Configurable limit (default 3) on simultaneously active downloads.
/// - Priority Scheduling: High priority downloads dispatch ahead of normal and low priorities.
/// - Deterministic FIFO: Within equal priorities, strictly First-In, First-Out order is maintained.
/// - Non-blocking Concurrency Limits: Reducing max concurrency allows active downloads to drain gracefully.
/// - Atomic Persistence: Queue metadata is written atomically, surviving ungraceful process crashes.
/// - Crash Reconciliation: Interrupted transfers (.downloading on crash) return safely to queue state without duplicate data.
/// - Terminal Invariants: Completed and explicitly cancelled downloads are never auto-restarted.
/// - Reusable Engine: Delegates segment allocation, HTTP range workers, disk I/O, and cryptographic hashing to `DownloadCoordinator`.
public actor DownloadQueueManager {
    private static func isInternalStreamingSegmentID(_ id: String) -> Bool {
        id.hasPrefix(InternalStreamingConstants.segmentIDPrefix) ||
        id.hasPrefix(InternalStreamingConstants.legacySegmentIDPrefix)
    }
    public let coordinator: DownloadCoordinator
    public let persistenceStore: DownloadPersistenceStore
    public let queueStoreURL: URL

    private var items: [String: QueueItem] = [:]
    private var sequenceCounter: Int64 = 0
    private var activeTasks: [String: Task<Void, Never>] = [:]
    public private(set) var maxConcurrentDownloads: Int
    public private(set) var maxConcurrentDownloadsPerHost: Int?
    private var isProcessingQueue: Bool = false

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var progressHandlers: [String: @Sendable (CoordinatorProgress) -> Void] = [:]
    private var globalProgressHandler: (@Sendable (CoordinatorProgress) -> Void)?
    private var onQueueChanged: (@Sendable (QueueSnapshot) -> Void)?
    private var lastQueuePersistTimes: [String: Date] = [:]
    private var lastQueuePersistBytes: [String: Int64] = [:]

    public init(
        coordinator: DownloadCoordinator,
        persistenceStore: DownloadPersistenceStore,
        queueStoreURL: URL? = nil,
        maxConcurrentDownloads: Int = 3,
        maxConcurrentDownloadsPerHost: Int? = nil
    ) {
        self.coordinator = coordinator
        self.persistenceStore = persistenceStore
        if let storeURL = queueStoreURL {
            self.queueStoreURL = storeURL
        } else {
            self.queueStoreURL = persistenceStore.storageDirectoryURL.appendingPathComponent("queue_manifest.json")
        }
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maxConcurrentDownloadsPerHost = maxConcurrentDownloadsPerHost.map { max(1, $0) }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    // MARK: - Queue Management Operations

    /// Adds a download request to the queue.
    ///
    /// - Parameters:
    ///   - request: Target download request.
    ///   - priority: Priority level (.high, .normal, .low).
    ///   - autoStart: If true, immediately triggers the scheduler to process eligible items.
    /// - Returns: The newly created `QueueItem`.
    @discardableResult
    public func add(
        _ request: DownloadRequest,
        priority: DownloadPriority = .normal,
        autoStart: Bool = true
    ) throws -> QueueItem {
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
        guard items[request.id] == nil else {
            throw DownloadQueueError.downloadAlreadyExists(id: request.id)
        }
        let destPath = request.destinationURL.standardizedFileURL.path
        if items.values.contains(where: { $0.request.destinationURL.standardizedFileURL.path == destPath && $0.id != request.id }) {
            throw DownloadQueueError.destinationPathAlreadyInUse(path: request.destinationURL.path)
        }
        sequenceCounter += 1
        let newItem = QueueItem(
            request: request,
            priority: priority,
            sequenceIndex: sequenceCounter,
            enqueuedAt: Date(),
            state: .pending
        )
        items[request.id] = newItem
        persistQueue()

        if autoStart {
            processQueue()
        }

        notifyQueueChanged()
        return newItem
    }

    /// Adds multiple download requests in bulk with all-or-nothing atomic validation.
    @discardableResult
    public func add(
        _ requests: [DownloadRequest],
        priority: DownloadPriority = .normal,
        autoStart: Bool = true
    ) throws -> [QueueItem] {
        // Pre-validate all requests before mutating queue state to prevent partial batch failure
        var seenIDs = Set(items.keys)
        var seenPaths = Set(items.values.map { $0.request.destinationURL.standardizedFileURL.path })

        for req in requests {
            switch DownloadURLPolicy.classify(req.url) {
            case .directHTTP:
                break
            case .mustUseBlobCaptureService:
                throw DownloadQueueError.unsupportedScheme("Unsupported URL scheme 'blob'. Blob URLs must be captured in-browser via BrowserBlobCaptureService.")
            case .unsupported(let scheme, _):
                if scheme == "http" || scheme == "https" {
                    throw DownloadQueueError.invalidURL("Download URL must have a valid non-empty host: \(BrowserURLResolver.sanitizeURLForLogging(req.url))")
                } else {
                    let schemeName = scheme.isEmpty ? "unknown" : scheme
                    throw DownloadQueueError.unsupportedScheme("Unsupported URL scheme '\(schemeName)'. Only HTTP and HTTPS URLs can be downloaded through the standard download engine.")
                }
            }
            guard !seenIDs.contains(req.id) else {
                throw DownloadQueueError.downloadAlreadyExists(id: req.id)
            }
            seenIDs.insert(req.id)

            let destPath = req.destinationURL.standardizedFileURL.path
            guard !seenPaths.contains(destPath) else {
                throw DownloadQueueError.destinationPathAlreadyInUse(path: req.destinationURL.path)
            }
            seenPaths.insert(destPath)
        }

        var added: [QueueItem] = []
        for req in requests {
            sequenceCounter += 1
            let newItem = QueueItem(
                request: req,
                priority: priority,
                sequenceIndex: sequenceCounter,
                enqueuedAt: Date(),
                state: .pending
            )
            items[req.id] = newItem
            added.append(newItem)
        }
        persistQueue()

        if autoStart {
            processQueue()
        }

        notifyQueueChanged()
        return added
    }

    /// Registers a file that has already been transferred outside the HTTP coordinator.
    /// Both the queue manifest and the durable download record are written before returning.
    @discardableResult
    public func addCompletedFile(
        record: DownloadRecord
    ) throws -> QueueItem {
        let request = DownloadRequest(
            id: record.id,
            url: record.originalURL,
            destinationURL: record.destinationURL,
            headers: record.headers,
            configuredThreadCount: 1,
            storageMode: .directSeek,
            transportPolicy: .foreground
        )
        guard items[request.id] == nil else {
            throw DownloadQueueError.downloadAlreadyExists(id: request.id)
        }
        if items.values.contains(where: { $0.request.destinationURL == record.destinationURL }) {
            throw DownloadQueueError.downloadAlreadyExists(id: record.destinationURL.path)
        }

        sequenceCounter += 1
        let item = QueueItem(
            request: request,
            priority: .normal,
            sequenceIndex: sequenceCounter,
            enqueuedAt: record.createdAt,
            state: .completed,
            completedBytes: record.totalSize,
            totalBytes: record.totalSize
        )
        items[item.id] = item
        persistQueue()
        notifyQueueChanged()
        return item
    }

    /// Updates the destination URL of a queued or completed download and persists the manifest.
    public func updateDestinationURL(id: String, newDestinationURL: URL) {
        guard var item = items[id] else { return }
        item.request.destinationURL = newDestinationURL
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Registers an active streaming download (e.g. HLS or DASH) into the queue.
    @discardableResult
    public func addActiveStreamingDownload(record: DownloadRecord) throws -> QueueItem {
        let request = DownloadRequest(
            id: record.id,
            url: record.originalURL,
            destinationURL: record.destinationURL,
            headers: record.headers,
            configuredThreadCount: 1,
            storageMode: .directSeek,
            transportPolicy: .foreground
        )
        if let existing = items[request.id] {
            return existing
        }

        sequenceCounter += 1
        let item = QueueItem(
            request: request,
            priority: .normal,
            sequenceIndex: sequenceCounter,
            enqueuedAt: record.createdAt,
            state: .downloading,
            completedBytes: record.completedBytes,
            totalBytes: record.totalSize > 0 ? record.totalSize : nil
        )
        items[item.id] = item
        persistQueue()
        notifyQueueChanged()
        return item
    }

    /// Updates the progress of an active streaming download.
    public func updateStreamingProgress(id: String, completedBytes: Int64, totalBytes: Int64?) {
        guard var item = items[id] else { return }
        item.completedBytes = completedBytes
        if let total = totalBytes, total > 0 {
            item.totalBytes = total
        }
        items[id] = item
        notifyQueueChanged()
    }

    /// Marks an active streaming download as paused in the queue.
    public func pauseStreaming(id: String) {
        guard var item = items[id] else { return }
        guard !item.state.isTerminal else { return }
        item.state = .paused
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Marks a paused streaming download as active (downloading) in the queue.
    public func resumeStreaming(id: String) {
        guard var item = items[id] else { return }
        guard item.state == .paused || item.state.canResume else { return }
        item.state = .downloading
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Completes an active streaming download, pointing to the final muxed file.
    public func completeStreaming(id: String, finalDestinationURL: URL, totalBytes: Int64) {
        guard var item = items[id] else { return }
        item.state = .completed
        item.completedBytes = totalBytes
        item.totalBytes = totalBytes
        item.request = DownloadRequest(
            id: item.request.id,
            url: item.request.url,
            destinationURL: finalDestinationURL,
            headers: item.request.headers,
            persistSensitiveHeaders: item.request.persistSensitiveHeaders,
            configuredThreadCount: item.request.configuredThreadCount,
            advancedMode: item.request.advancedMode,
            storageMode: item.request.storageMode,
            reserveDiskBytes: item.request.reserveDiskBytes,
            retryCount: item.request.retryCount,
            expectedSHA256: item.request.expectedSHA256,
            maxConcurrentRequests: item.request.maxConcurrentRequests,
            speedLimitBytesPerSecond: item.request.speedLimitBytesPerSecond,
            resumePolicy: item.request.resumePolicy,
            transportPolicy: item.request.transportPolicy,
            requestedByteRange: item.request.requestedByteRange
        )
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Marks an active streaming download as failed.
    public func failStreaming(id: String, reason: String) {
        guard var item = items[id] else { return }
        item.state = .failed(reason: reason)
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Registers a download that failed before or during initialization directly into the queue.
    @discardableResult
    public func addFailedRecord(record: DownloadRecord, reason: String) -> QueueItem {
        let request = DownloadRequest(
            id: record.id,
            url: record.originalURL,
            destinationURL: record.destinationURL,
            headers: record.headers,
            configuredThreadCount: 1,
            storageMode: .directSeek,
            transportPolicy: .foreground
        )
        if let existing = items[request.id] {
            return existing
        }

        sequenceCounter += 1
        let item = QueueItem(
            request: request,
            priority: .normal,
            sequenceIndex: sequenceCounter,
            enqueuedAt: record.createdAt,
            state: .failed(reason: reason),
            completedBytes: record.completedBytes,
            totalBytes: record.totalSize > 0 ? record.totalSize : nil
        )
        items[item.id] = item
        persistQueue()
        notifyQueueChanged()
        return item
    }

    /// Registers a transient preparing item (`.probing`) so the UI shows it immediately while stream preparation runs.
    @discardableResult
    public func addPreparingRecord(record: DownloadRecord) -> QueueItem {
        let request = DownloadRequest(
            id: record.id,
            url: record.originalURL,
            destinationURL: record.destinationURL,
            headers: record.headers,
            configuredThreadCount: 1,
            storageMode: .directSeek,
            transportPolicy: .foreground
        )
        if let existing = items[request.id] {
            return existing
        }

        sequenceCounter += 1
        let item = QueueItem(
            request: request,
            priority: .normal,
            sequenceIndex: sequenceCounter,
            enqueuedAt: record.createdAt,
            state: .probing,
            completedBytes: 0,
            totalBytes: nil
        )
        items[item.id] = item
        notifyQueueChanged()
        return item
    }

    /// Removes a transient preparing item (either replaced by the real stream or dismissed for quality picking).
    public func removePreparingRecord(id: String) {
        guard items.removeValue(forKey: id) != nil else { return }
        notifyQueueChanged()
    }

    /// Returns any active `stream-prep-` item IDs matching the given URL.
    public func preparingIDs(matching url: URL) -> [String] {
        items.values
            .filter { $0.id.hasPrefix("stream-prep-") && $0.request.url == url }
            .map(\.id)
    }

    /// Cooperatively pauses a download.
    ///
    /// If actively downloading, awaits worker settlement and flushes disk buffers before releasing the concurrency slot.
    /// If pending in queue, marks the item as paused so it will not be dispatched.
    public func pause(id: String) async throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        guard !item.state.isTerminal else {
            return // Completed and cancelled downloads are terminal
        }

        item.state = .paused
        items[id] = item

        if let task = activeTasks.removeValue(forKey: id) {
            do {
                try await coordinator.pause(id: id)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator pause failed for \(id): \(error.localizedDescription)")
            }
            task.cancel()
            _ = await task.value
        }

        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Hands a scheduled HTTP download to the background transport. The queue
    /// item remains durable and is launched through the normal queue worker, but
    /// its request is converted to background policy before that worker starts.
    public func handoffToBackground(id: String, earliestBeginDate: Date) async throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        guard !item.state.isTerminal else { return }

        if activeTasks[id] != nil {
            try await pause(id: id)
            guard let paused = items[id] else { return }
            item = paused
        }

        item.request.transportPolicy = .background
        item.state = .pending
        items[id] = item
        await coordinator.setPendingBackgroundEarliestBeginDate(earliestBeginDate, for: id)
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Applies the schedule's network policy to a queued request before its
    /// next transport task is created.
    public func setNetworkPolicy(_ policy: DownloadNetworkPolicy, for id: String) throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        item.request.networkPolicy = policy
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Updates the request URL and headers of an existing queued download.
    public func updateRequest(
        id: String,
        newURL: URL,
        newHeaders: [String: String]? = nil
    ) throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        item.request.url = newURL
        if let h = newHeaders {
            item.request.headers = h
        }
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    /// Resumes an eligible paused or failed download.
    ///
    /// Synchronizes request URL and credentials from persistence, transitions state to `.pending`,
    /// and triggers queue scheduling.
    public func resume(id: String) async throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        guard item.state == .paused || item.state.canResume else {
            return
        }

        if let record = await tryLoggedAsync({ try await persistenceStore.fetch(tag: id) }) {
            if record.originalURL != item.request.url {
                item.request.url = record.originalURL
            }
            item.request.headers = record.securedHeaders
            if record.totalSize > 0 {
                item.totalBytes = record.totalSize
            }
        }

        item.state = .pending
        items[id] = item
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Restarts a download from byte 0, discarding partial data and resetting persistence records.
    public func restart(id: String) async throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }

        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel()
            _ = await task.value
        }

        do {
            try await coordinator.cancel(id: id, deleteDestinationFile: true)
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator cancel failed for \(id): \(error.localizedDescription)")
        }

        await cleanupDiskFiles(for: id, destinationURL: item.request.destinationURL, deleteFiles: true)
        do {
            try await persistenceStore.delete(tag: id)
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Failed to delete persistence record for \(id): \(error.localizedDescription)")
        }

        item.completedBytes = 0
        item.state = .pending
        items[id] = item
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Cancels a download, stopping active transfers and optionally deleting destination files.
    public func cancel(id: String, deleteDestinationFile: Bool = false) async throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        guard item.state != .completed else {
            return // Completed downloads cannot be cancelled
        }

        item.state = .cancelled
        items[id] = item

        do {
            try await coordinator.cancel(id: id, deleteDestinationFile: deleteDestinationFile)
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator cancel failed for \(id): \(error.localizedDescription)")
        }

        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel()
            _ = await task.value
        }

        await cleanupDiskFiles(for: id, destinationURL: item.request.destinationURL, deleteFiles: deleteDestinationFile)

        if deleteDestinationFile {
            do {
                try await persistenceStore.delete(tag: id)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Failed to delete persistence record for \(id): \(error.localizedDescription)")
            }
            KeychainManager.shared.deleteCredentials(forDownloadId: id)
        } else {
            do {
                _ = try await persistenceStore.updateState(tag: id, state: .cancelled)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Failed to persist cancelled state for \(id): \(error.localizedDescription)")
            }
        }

        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Cancels mapped background session tasks and removes temporary part files from PartStaging.
    private func cleanupBackgroundTasksAndFiles(for id: String, deleteFiles: Bool) async {
        if let bgManager = await coordinator.getBackgroundSessionManager() {
            await bgManager.cancelTasks(for: id)
            if deleteFiles {
                let stagingDir = bgManager.temporaryDirectoryURL
                if let files = tryLogged({ try FileManager.default.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil) }) {
                    for file in files where file.lastPathComponent.hasPrefix("\(id)_segment-") {
                        removeFileLoggingFailure(at: file, context: "background staging")
                    }
                }
            }
        }
    }

    /// Cleans up disk files including destination file, foreground `.tmp/segment-*.part` files, and background PartStaging files.
    private func cleanupDiskFiles(for id: String, destinationURL: URL, deleteFiles: Bool) async {
        await cleanupBackgroundTasksAndFiles(for: id, deleteFiles: deleteFiles)
        guard deleteFiles else { return }

        // Remove destination file
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            removeFileLoggingFailure(at: destinationURL, context: "destination")
        }

        // Clean foreground segment part files from parentDir/.tmp
        let parentDir = destinationURL.deletingLastPathComponent()
        let tempDir = parentDir.appendingPathComponent(".tmp", isDirectory: true)

        if let files = tryLogged({ try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) }) {
            if let record = await tryLoggedAsync({ try await persistenceStore.fetch(tag: id) }), !record.segments.isEmpty {
                let segPartNames = Set(record.segments.map { "segment-\($0.id).part" })
                for file in files where segPartNames.contains(file.lastPathComponent) {
                    removeFileLoggingFailure(at: file, context: "segment part")
                }
            } else {
                for file in files where file.pathExtension == "part" && file.lastPathComponent.hasPrefix("segment-") {
                    removeFileLoggingFailure(at: file, context: "orphan segment part")
                }
            }
        }
    }

    private func removeFileLoggingFailure(at url: URL, context: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            PipelineLogger.shared.log(
                stage: .queue,
                message: "[DownloadQueueManager] Failed to remove \(context) file \(url.path): \(error.localizedDescription)"
            )
        }
    }

    /// Retries a failed download.
    public func retry(id: String) throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        guard case .failed = item.state else {
            throw DownloadQueueError.invalidStateTransition(id: id, from: item.state, to: .pending)
        }

        item.state = .pending
        items[id] = item
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Retries all failed downloads in bulk.
    public func retryAll() {
        for (id, item) in items {
            if case .failed = item.state {
                items[id]?.state = .pending
            }
        }
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Pauses all active and queued downloads.
    public func pauseAll() async {
        for (id, item) in items where item.state == .pending {
            items[id]?.state = .paused
        }

        let activeIDs = Array(activeTasks.keys)
        for id in activeIDs {
            items[id]?.state = .paused
            if let task = activeTasks.removeValue(forKey: id) {
                do {
                    try await coordinator.pause(id: id)
                } catch {
                    PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator pause failed for \(id): \(error.localizedDescription)")
                }
                task.cancel()
                _ = await task.value
            }
        }

        persistQueue()
        notifyQueueChanged()
    }

    /// Resumes all eligible paused downloads.
    public func resumeAll() async {
        for (id, item) in items where item.state == .paused {
            do {
                try await resume(id: id)
            } catch {
                items[id]?.state = .pending
            }
        }
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Cancels all active and queued downloads, including paused and failed items.
    public func cancelAll(deleteDestinationFiles: Bool = false) async {
        // Mark all non-completed items as cancelled upfront so processQueue will not pick them up
        for id in items.keys {
            if items[id]?.state != .completed {
                items[id]?.state = .cancelled
            }
        }

        // Cancel all active tasks
        let activeIDs = Array(activeTasks.keys)
        for id in activeIDs {
            do {
                try await coordinator.cancel(id: id, deleteDestinationFile: deleteDestinationFiles)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator cancel failed for \(id): \(error.localizedDescription)")
            }
            if let task = activeTasks.removeValue(forKey: id) {
                task.cancel()
                _ = await task.value
            }
            if let dest = items[id]?.request.destinationURL {
                await cleanupDiskFiles(for: id, destinationURL: dest, deleteFiles: deleteDestinationFiles)
            }
        }

        // Clean up remaining non-active cancelled items
        for (id, item) in items where item.state == .cancelled {
            await cleanupDiskFiles(for: id, destinationURL: item.request.destinationURL, deleteFiles: deleteDestinationFiles)
            if deleteDestinationFiles {
                do {
                    try await persistenceStore.delete(tag: id)
                } catch {
                    PipelineLogger.shared.log("[DownloadQueueManager] Failed to delete persistence record for \(id): \(error.localizedDescription)")
                }
                KeychainManager.shared.deleteCredentials(forDownloadId: id)
            } else {
                do {
                    _ = try await persistenceStore.updateState(tag: id, state: .cancelled)
                } catch {
                    PipelineLogger.shared.log("[DownloadQueueManager] Failed to persist cancelled state for \(id): \(error.localizedDescription)")
                }
            }
        }

        persistQueue()
        notifyQueueChanged()
    }

    /// Removes all completed download records from the queue without deleting downloaded files by default.
    public func removeCompleted(deleteDestinationFiles: Bool = false) async {
        let completedIDs = items.values.filter { $0.state == .completed }.map { $0.id }
        for id in completedIDs {
            do {
                try await removeFromQueue(id: id, deleteDestinationFile: deleteDestinationFiles)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed to remove completed item \(id): \(error.localizedDescription)")
            }
        }
    }

    /// Removes a download record from the queue.
    ///
    /// By default, does NOT delete the downloaded file from disk (`deleteDestinationFile = false`).
    public func removeFromQueue(id: String, deleteDestinationFile: Bool = false) async throws {
        guard let item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }

        do {
            try await coordinator.cancel(id: id, deleteDestinationFile: deleteDestinationFile)
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Warning: Coordinator cancel failed for \(id): \(error.localizedDescription)")
        }

        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel()
            _ = await task.value
        }

        await cleanupDiskFiles(for: id, destinationURL: item.request.destinationURL, deleteFiles: deleteDestinationFile)

        do {
            try await persistenceStore.delete(tag: id)
            KeychainManager.shared.deleteCredentials(forDownloadId: id)
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Error deleting item \(id) from persistenceStore: \(error.localizedDescription)")
            throw error
        }

        items.removeValue(forKey: id)
        progressHandlers.removeValue(forKey: id)
        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    /// Explicitly deletes the physical downloaded file from disk and updates or removes the corresponding record.
    ///
    /// - Parameters:
    ///   - id: Identifier of the download.
    ///   - keepRecord: If true, the record is retained in queue and persistence but transitioned to `.failed(reason: "Downloaded file missing from disk")`.
    ///                 If false, the record is removed entirely from queue and persistence.
    public func deleteDownloadedFile(id: String, keepRecord: Bool = true) async throws {
        guard let item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        let fileURL = item.request.destinationURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed deleting downloaded file \(fileURL.path): \(error.localizedDescription)")
                throw error
            }
        }
        if keepRecord {
            var updated = item
            updated.state = .failed(reason: "Downloaded file missing from disk")
            items[id] = updated
            do {
                if var record = try await persistenceStore.fetch(tag: id) {
                    record.state = .failed(reason: "Downloaded file missing from disk")
                    record.updatedAt = Date()
                    try await persistenceStore.save(record)
                }
            } catch {
                PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed persisting failed state for \(id): \(error.localizedDescription)")
                throw error
            }
            persistQueue()
            notifyQueueChanged()
        } else {
            try await removeFromQueue(id: id, deleteDestinationFile: true)
        }
    }

    /// Updates the scheduling priority of a queued download.
    ///
    /// If the download is actively running, its priority metadata is updated without interrupting the active transfer.
    public func updatePriority(id: String, priority: DownloadPriority) throws {
        guard var item = items[id] else {
            throw DownloadQueueError.downloadNotFound(id: id)
        }
        item.priority = priority
        items[id] = item
        persistQueue()

        if item.state == .pending {
            processQueue()
        }
        notifyQueueChanged()
    }

    /// Adjusts the maximum number of concurrent downloads.
    ///
    /// If increased, triggers immediate scheduling of eligible queued items.
    /// If decreased, running downloads continue to completion without interruption.
    public func setMaxConcurrentDownloads(_ newLimit: Int) throws {
        guard newLimit >= 1 else {
            throw DownloadQueueError.invalidConcurrencyLimit(newLimit)
        }
        let oldLimit = maxConcurrentDownloads
        maxConcurrentDownloads = newLimit
        persistQueue()

        if newLimit > oldLimit {
            processQueue()
        }
        notifyQueueChanged()
    }

    // MARK: - Persistence & Restoration

    /// Restores the queue from the persisted manifest and reconciles state with `DownloadPersistenceStore`.
    ///
    /// - Parameter autoStart: If true, dispatches eligible queued downloads up to the concurrency limit.
    public func restoreQueue(autoStart: Bool = true) async throws {
        // 1. Attempt to load manifest if present with schema validation & corruption quarantine
        if FileManager.default.fileExists(atPath: queueStoreURL.path) {
            do {
                if let manifest = try DurableStorage.load(
                    from: queueStoreURL,
                    decoder: decoder,
                    legacyFallback: { data in
                        struct LegacyQueueManifest: Codable {
                            var maxConcurrentDownloads: Int
                            var sequenceCounter: Int64
                            var items: [QueueItem]
                        }
                        let legacy = try JSONDecoder().decode(LegacyQueueManifest.self, from: data)
                        return QueueManifest(
                            schemaVersion: 0,
                            maxConcurrentDownloads: legacy.maxConcurrentDownloads,
                            sequenceCounter: legacy.sequenceCounter,
                            items: legacy.items
                        )
                    }
                ) {
                    if manifest.maxConcurrentDownloads > 0 {
                        self.maxConcurrentDownloads = manifest.maxConcurrentDownloads
                    }
                    self.sequenceCounter = max(self.sequenceCounter, manifest.sequenceCounter)
                    for item in manifest.items where !Self.isInternalStreamingSegmentID(item.id) {
                        if activeTasks[item.id] == nil {
                            var restoredItem = item
                            for k in Array(restoredItem.request.headers.keys) {
                                let lower = k.lowercased()
                                if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                                    restoredItem.request.headers.removeValue(forKey: k)
                                }
                            }
                            for key in ["cookie", "authorization", "proxy-authorization"] {
                                if let data = KeychainManager.shared.getGenericSecret(key: key, account: "download:\(restoredItem.id)"),
                                   let val = String(data: data, encoding: .utf8), !val.isEmpty {
                                    restoredItem.request.headers[key.capitalized] = val
                                } else if restoredItem.request.url.scheme?.lowercased() == "https",
                                          let host = restoredItem.request.url.host?.lowercased(),
                                          let data = KeychainManager.shared.getGenericSecret(key: key, account: host),
                                          let val = String(data: data, encoding: .utf8), !val.isEmpty {
                                    restoredItem.request.headers[key.capitalized] = val
                                }
                            }
                            self.items[item.id] = restoredItem
                        }
                    }
                }
            } catch {
                PipelineLogger.shared.log(
                    stage: .queue,
                    message: "[DownloadQueueManager] Manifest at \(queueStoreURL.path) corrupted or unreadable: \(error.localizedDescription). Quarantined and recovering from persistence store."
                )
            }
        }

        // 2. Reconcile with persistence store records (source of truth for disk data & segments)
        do {
            let storedRecords = try await persistenceStore.fetchAll()
            for rawRecord in storedRecords {
                // Streaming segment requests have their own durable parent
                // record. They must never become user-visible queue items.
                if Self.isInternalStreamingSegmentID(rawRecord.id) || rawRecord.isStreamingSegment {
                    continue
                }
                // Reconcile saved checkpoint with physical partial file on disk
                let record = DownloadCoordinator.reconcilePartialFile(
                    destinationURL: rawRecord.destinationURL,
                    record: rawRecord
                )
                if record != rawRecord {
                    do {
                        _ = try await persistenceStore.save(record)
                    } catch {
                        PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed to reconcile persistence record for \(record.id): \(error.localizedDescription)")
                    }
                }

                if var existing = self.items[record.id] {
                    // Use the authoritative reconciled progress from disk record (allows decreases after file reconciliation)
                    existing.completedBytes = record.completedBytes
                    if record.totalSize > 0 {
                        existing.totalBytes = record.totalSize
                    }
                    existing.request.headers = record.securedHeaders

                    // Reconcile state
                    switch record.state {
                    case .completed:
                        existing.state = .completed
                    case .cancelled:
                        existing.state = .cancelled
                    case .paused:
                        existing.state = .paused
                    case .failed(let reason):
                        existing.state = .failed(reason: reason)
                    case .downloading, .probing, .pending:
                        // Process was terminated during transfer -> restore as paused with recoverable progress
                        existing.state = .paused
                    }
                    self.items[record.id] = existing
                } else {
                    // Item in persistence store but missing from manifest: reconstruct it
                    self.sequenceCounter += 1
                    let request = DownloadRequest(
                        id: record.id,
                        url: record.originalURL,
                        destinationURL: record.destinationURL,
                        headers: record.securedHeaders,
                        configuredThreadCount: max(1, record.segments.count),
                        storageMode: record.storageMode,
                        transportPolicy: record.transportPolicy,
                        networkPolicy: record.networkPolicy
                    )
                    let restoredState: DownloadState
                    switch record.state {
                    case .completed:
                        restoredState = .completed
                    case .cancelled:
                        restoredState = .cancelled
                    case .paused:
                        restoredState = .paused
                    case .failed(let reason):
                        restoredState = .failed(reason: reason)
                    case .downloading, .probing, .pending:
                        restoredState = .paused
                    }
                    let item = QueueItem(
                        request: request,
                        priority: .normal,
                        sequenceIndex: self.sequenceCounter,
                        enqueuedAt: record.createdAt,
                        state: restoredState,
                        completedBytes: record.completedBytes,
                        totalBytes: record.totalSize > 0 ? record.totalSize : nil
                    )
                    self.items[record.id] = item
                }
            }
        } catch {
            PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed to fetch stored records during restoreQueue: \(error.localizedDescription)")
        }

        // 3. Ensure any items left in .downloading or .probing without an active task become .paused
        for (id, item) in self.items {
            if (item.state == .downloading || item.state == .probing) && activeTasks[id] == nil {
                var updated = item
                updated.state = .paused
                self.items[id] = updated
            }
            // Reconcile completed items with physical disk file
            if item.state == .completed {
                if FileManager.default.fileExists(atPath: item.request.destinationURL.path),
                   let diskSize = FileManager.default.fileSize(atPath: item.request.destinationURL.path),
                   diskSize >= 0 {
                    var updated = self.items[id] ?? item
                    if updated.completedBytes == 0 {
                        updated.completedBytes = diskSize
                    }
                    if updated.totalBytes == nil || updated.totalBytes == 0 {
                        updated.totalBytes = diskSize
                    }
                    self.items[id] = updated
                } else {
                    var updated = self.items[id] ?? item
                    updated.state = .failed(reason: "Downloaded file missing from disk")
                    self.items[id] = updated
                    do {
                        if var record = try await persistenceStore.fetch(tag: id) {
                            record.state = .failed(reason: "Downloaded file missing from disk")
                            record.updatedAt = Date()
                            try await persistenceStore.save(record)
                        }
                    } catch {
                        PipelineLogger.shared.log("[DownloadQueueManager] Warning: Failed persisting missing-file state for \(id): \(error.localizedDescription)")
                    }
                }
            }
        }

        persistQueue()
        if autoStart {
            processQueue()
        }
        notifyQueueChanged()
    }

    // MARK: - Queue Scheduling Engine

    private func processQueue() {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        defer { isProcessingQueue = false }

        while activeTasks.count < maxConcurrentDownloads {
            let activeHostCounts: [String: Int] = activeTasks.keys.reduce(into: [:]) { counts, activeID in
                if let host = items[activeID]?.request.url.host?.lowercased(), !host.isEmpty {
                    counts[host, default: 0] += 1
                }
            }
            let pendingItems = items.values.filter { item in
                guard item.state == .pending else { return false }
                if let perHostCap = maxConcurrentDownloadsPerHost,
                   let host = item.request.url.host?.lowercased(), !host.isEmpty {
                    return activeHostCounts[host, default: 0] < perHostCap
                }
                return true
            }
            guard !pendingItems.isEmpty else { break }

            // Deterministic scheduling:
            // 1. Highest priority first
            // 1. Highest effective priority (with starvation-prevention aging: +1 tier per 5 min waited)
            // 2. Earliest sequence index (FIFO) within equal effective priority
            // 3. Earliest enqueuedAt timestamp
            let now = Date()
            let sortedPending = pendingItems.sorted { a, b in
                let effA = Self.effectivePriorityRank(for: a, now: now)
                let effB = Self.effectivePriorityRank(for: b, now: now)
                if effA != effB {
                    return effA > effB
                }
                if a.sequenceIndex != b.sequenceIndex {
                    return a.sequenceIndex < b.sequenceIndex
                }
                return a.enqueuedAt < b.enqueuedAt
            }

            guard let nextItem = sortedPending.first else { break }
            launchDownloadTask(for: nextItem.id)
        }
    }

    private func launchDownloadTask(for id: String) {
        guard let item = items[id], item.state == .pending else { return }
        items[id]?.state = .downloading
        persistQueue()

        let task = Task<Void, Never> { [weak self] in
            guard let self = self else { return }
            do {
                try await self.coordinator.resume(item.request, progress: { [weak self] progress in
                    Task { [weak self] in
                        await self?.handleProgressUpdate(progress)
                    }
                })
                await self.handleDownloadFinished(id: id, error: nil)
            } catch is CancellationError {
                await self.handleDownloadCancelled(id: id)
            } catch DownloadCoordinatorError.cancelled {
                await self.handleDownloadCancelled(id: id)
            } catch {
                await self.handleDownloadFinished(id: id, error: error)
            }
        }
        activeTasks[id] = task
        notifyQueueChanged()
    }

    private func handleProgressUpdate(_ progress: CoordinatorProgress) {
        if let existing = items[progress.downloadID] {
            if progress.bytesReceived > 0 || existing.completedBytes == 0 {
                items[progress.downloadID]?.completedBytes = progress.bytesReceived
            }
            if let newTotal = progress.totalBytes, newTotal > 0 {
                items[progress.downloadID]?.totalBytes = newTotal
            }
            progressHandlers[progress.downloadID]?(progress)
            globalProgressHandler?(progress)

            let lastTime = lastQueuePersistTimes[progress.downloadID] ?? .distantPast
            let lastBytes = lastQueuePersistBytes[progress.downloadID] ?? 0
            let bytesDelta = abs(progress.bytesReceived - lastBytes)
            let timeDelta = Date().timeIntervalSince(lastTime)

            if bytesDelta >= 256 * 1024 || timeDelta >= 1.0 {
                lastQueuePersistTimes[progress.downloadID] = Date()
                lastQueuePersistBytes[progress.downloadID] = progress.bytesReceived
                persistQueue()
            }
        }
    }

    private func handleDownloadFinished(id: String, error: Error?) {
        let wasActive = (activeTasks.removeValue(forKey: id) != nil)
        guard wasActive else { return }

        // If item was already explicitly cancelled or paused by cancel/cancelAll/pause, do not overwrite state!
        guard let current = items[id], current.state != .cancelled && current.state != .paused else {
            persistQueue()
            processQueue()
            notifyQueueChanged()
            return
        }

        if let error = error {
            items[id]?.state = .failed(reason: error.localizedDescription)
        } else {
            items[id]?.state = .completed
            if let total = items[id]?.totalBytes {
                items[id]?.completedBytes = total
            }
            if let item = items[id],
               VideoToMP4Converter.needsConversion(url: item.request.destinationURL) {
                let sourceURL = item.request.destinationURL
                Task { [weak self] in
                    guard let convertedURL = await VideoToMP4Converter.convertToMP4IfNeeded(at: sourceURL) else { return }
                    await self?.updateCompletedFileToMP4(id: id, newURL: convertedURL)
                }
            }
        }

        persistQueue()
        processQueue()
        notifyQueueChanged()
    }

    private func updateCompletedFileToMP4(id: String, newURL: URL) {
        guard var item = items[id] else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: newURL.path)
        let newSize = (attrs?[.size] as? NSNumber)?.int64Value ?? item.completedBytes
        item.completedBytes = newSize
        item.totalBytes = newSize
        item.request = DownloadRequest(
            id: item.request.id,
            url: item.request.url,
            destinationURL: newURL,
            headers: item.request.headers,
            persistSensitiveHeaders: item.request.persistSensitiveHeaders,
            configuredThreadCount: item.request.configuredThreadCount,
            advancedMode: item.request.advancedMode,
            storageMode: item.request.storageMode,
            reserveDiskBytes: item.request.reserveDiskBytes,
            retryCount: item.request.retryCount,
            expectedSHA256: item.request.expectedSHA256,
            maxConcurrentRequests: item.request.maxConcurrentRequests,
            speedLimitBytesPerSecond: item.request.speedLimitBytesPerSecond,
            resumePolicy: item.request.resumePolicy,
            transportPolicy: item.request.transportPolicy,
            requestedByteRange: item.request.requestedByteRange
        )
        items[id] = item
        persistQueue()
        notifyQueueChanged()
    }

    private func handleDownloadCancelled(id: String) {
        let wasActive = (activeTasks.removeValue(forKey: id) != nil)
        if let current = items[id], current.state != .paused && current.state != .cancelled {
            items[id]?.state = .paused
        }

        if wasActive {
            persistQueue()
            processQueue()
            notifyQueueChanged()
        }
    }

    private func persistQueue() {
        let sanitizedItems = items.values.map { item -> QueueItem in
            var copy = item
            var strippedHeaders = copy.request.headers
            for (k, v) in copy.request.headers {
                let lower = k.lowercased()
                if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                    KeychainManager.shared.storeGenericSecret(key: lower, account: "download:\(copy.id)", data: Data(v.utf8))
                    if copy.request.url.scheme?.lowercased() == "https", let host = copy.request.url.host?.lowercased() {
                        KeychainManager.shared.storeGenericSecret(key: lower, account: host, data: Data(v.utf8))
                    }
                }
            }
            for existingKey in Array(strippedHeaders.keys) {
                let lower = existingKey.lowercased()
                if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                    strippedHeaders.removeValue(forKey: existingKey)
                }
            }
            copy.request.headers = strippedHeaders
            return copy
        }

        let manifest = QueueManifest(
            schemaVersion: QueueManifest.currentSchemaVersion,
            maxConcurrentDownloads: maxConcurrentDownloads,
            sequenceCounter: sequenceCounter,
            items: sanitizedItems
        )
        do {
            let data = try encoder.encode(manifest)
            try DurableStorage.writeAtomically(data, to: queueStoreURL)
        } catch {
            let nsErr = error as NSError
            PipelineLogger.shared.log("[DownloadQueueManager] Failed to write queue manifest to \(queueStoreURL.path): \(nsErr.domain) code \(nsErr.code) - \(nsErr.localizedDescription)")
        }
    }

    private func notifyQueueChanged() {
        let snap = self.snapshot()
        onQueueChanged?(snap)
    }

    // MARK: - Query & Inspection APIs

    public var isIdle: Bool {
        activeTasks.isEmpty && items.values.allSatisfy { $0.state != .pending }
    }

    public var activeCount: Int {
        activeTasks.count
    }

    public var queuedCount: Int {
        items.values.filter { $0.state == .pending }.count
    }

    public func item(for id: String) -> QueueItem? {
        items[id]
    }

    /// Wait time required to promote a queued download by one effective priority tier (prevents starvation).
    public static let priorityAgingIntervalSeconds: TimeInterval = 300.0

    /// Computes effective scheduling priority rank (0 = low, 1 = normal, 2 = high) after applying wait-time aging.
    public static func effectivePriorityRank(for item: QueueItem, now: Date = Date()) -> Int {
        let baseRank: Int
        switch item.priority {
        case .low: baseRank = 0
        case .normal: baseRank = 1
        case .high: baseRank = 2
        }
        let waited = max(0, now.timeIntervalSince(item.enqueuedAt))
        let agingBoost = Int(waited / priorityAgingIntervalSeconds)
        return min(2, baseRank + agingBoost)
    }

    public func allItems() -> [QueueItem] {
        Array(items.values).sorted { a, b in
            if a.priority != b.priority {
                return a.priority > b.priority
            }
            return a.sequenceIndex < b.sequenceIndex
        }
    }

    public func snapshot() -> QueueSnapshot {
        let all = allItems()
        return QueueSnapshot(
            totalItems: all.count,
            activeCount: activeTasks.count,
            queuedCount: all.filter { $0.state == .pending }.count,
            pausedCount: all.filter { $0.state == .paused }.count,
            completedCount: all.filter { $0.state == .completed }.count,
            failedCount: all.filter {
                if case .failed = $0.state { return true } else { return false }
            }.count,
            cancelledCount: all.filter { $0.state == .cancelled }.count,
            items: all
        )
    }

    /// Awaits until all pending and active downloads in the queue have settled or completed.
    public func waitUntilIdle(timeoutSeconds: TimeInterval = 10.0) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !isIdle {
            if Date() > deadline {
                throw DownloadQueueError.persistenceError("Timed out waiting for queue to become idle")
            }
            try await Task.sleep(nanoseconds: 20_000_000) // 20ms
        }
    }

    /// Returns items that are actively in progress.
    public func activeItems() -> [QueueItem] {
        activeTasks.keys.compactMap { items[$0] }
    }

    /// Registers a progress callback for a specific download ID.
    public func setProgressHandler(for id: String, handler: @escaping @Sendable (CoordinatorProgress) -> Void) {
        progressHandlers[id] = handler
    }

    /// Registers a global progress callback invoked whenever any download in the queue makes progress.
    public func setGlobalProgressHandler(_ handler: @escaping @Sendable (CoordinatorProgress) -> Void) {
        globalProgressHandler = handler
    }

    /// Registers a global queue state change observer.
    public func setQueueChangedHandler(_ handler: @escaping @Sendable (QueueSnapshot) -> Void) {
        onQueueChanged = handler
    }

    // MARK: - Resource & Bandwidth Throttling Controls

    /// Sets or removes the global bandwidth rate limit across all downloads.
    public func setGlobalSpeedLimit(_ bytesPerSecond: Int64?) async {
        await coordinator.setGlobalSpeedLimit(bytesPerSecond)
    }

    /// Sets or removes an individual download's speed limit.
    public func setSpeedLimit(for id: String, bytesPerSecond: Int64?) async {
        await coordinator.setSpeedLimit(for: id, bytesPerSecond: bytesPerSecond)
        if var item = items[id] {
            item.request.speedLimitBytesPerSecond = bytesPerSecond
            items[id] = item
            persistQueue()
        }
    }

    /// Retrieves current speed and ETA metrics for a download.
    public func speedMetrics(for id: String) async -> SpeedMetrics? {
        await coordinator.speedMetrics(for: id)
    }

    /// Retrieves the checksum outcome for a completed download.
    public func checksumOutcome(for id: String) async -> ChecksumOutcome {
        await coordinator.checksumOutcome(for: id)
    }

    /// Updates the global in-flight HTTP request limit.
    public func setMaxGlobalRequests(_ limit: Int) async throws {
        try await coordinator.requestBudget.setMaxGlobalRequests(limit)
    }

    /// Updates the maximum number of in-flight HTTP requests allowed per host.
    public func setMaxRequestsPerHost(_ limit: Int) async throws {
        try await coordinator.requestBudget.setMaxRequestsPerHost(limit)
    }
}
