import Foundation

/// Lifecycle states for managed downloads.
public enum DownloadState: Codable, Equatable, Sendable {
    case pending
    case probing
    case downloading
    case paused
    case completed
    case failed(reason: String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .cancelled:
            return true
        case .pending, .probing, .downloading, .paused, .failed:
            return false
        }
    }

    public var canResume: Bool {
        switch self {
        case .paused, .failed, .downloading:
            return true
        case .pending, .probing, .completed, .cancelled:
            return false
        }
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var failureReason: String? {
        if case .failed(let reason) = self { return reason }
        return nil
    }
}

/// Policy governing resumption of downloads when remote origin server provides no validator (no ETag and no Last-Modified).
public enum ResumeIntegrityPolicy: String, Codable, Sendable, CaseIterable {
    /// Compatibility mode: Permits resuming when remote Content-Length matches persisted size.
    /// Note: A remote file could change in content while retaining the exact same size.
    case compatibility

    /// Conservative mode: Requires strict validator presence (ETag or Last-Modified).
    /// If no validator is provided to verify resource identity, forces restarting the download fresh from byte 0.
    case conservative
}

/// Result of pre-resume validation against remote server headers.
public enum ResumeValidationResult: Equatable, Sendable {
    /// Safe to resume partial segment downloads.
    case valid

    /// Remote resource size changed, invalidating prior segment boundaries.
    case sizeMismatch(expected: Int64, actual: Int64)

    /// Remote entity tag or modification date changed; file was modified on server.
    case validatorMismatch(
        persistedETag: String?,
        remoteETag: String?,
        persistedLastModified: String?,
        remoteLastModified: String?
    )

    /// Server does not support Range requests; cannot resume.
    case unsupportedNonResumable
}

/// Explicit transport execution policy for HTTP transfers.
public enum HTTPTransportPolicy: String, Codable, Sendable, CaseIterable {
    /// Foreground / in-process streaming transport via concurrent SegmentDownloader.
    /// Default for interactive, direct-seek, or unsegmented downloads.
    case foreground

    /// System-managed out-of-process background URLSession transport.
    /// Uses BackgroundDownloadSessionManager with partFiles mode.
    case background
}

/// Durable segment progress record tracking byte ranges and offsets.
public struct SegmentRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let startOffset: Int64
    public var endOffset: Int64
    public var length: Int64
    public var completedBytes: Int64

    public var isCompleted: Bool {
        if length <= 0 {
            return completedBytes > 0
        }
        return completedBytes >= length
    }

    public var remainingBytes: Int64 {
        max(0, length - completedBytes)
    }

    public var resumeStartOffset: Int64 {
        startOffset + completedBytes
    }

    public init(
        id: Int,
        startOffset: Int64,
        endOffset: Int64,
        length: Int64,
        completedBytes: Int64 = 0
    ) {
        self.id = id
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.length = length
        self.completedBytes = completedBytes
    }

    public init(segment: DownloadSegment, completedBytes: Int64 = 0) {
        self.id = segment.id
        self.startOffset = segment.startOffset
        self.endOffset = segment.endOffset
        self.length = segment.length
        self.completedBytes = completedBytes
    }

    public func toDownloadSegment() -> DownloadSegment {
        DownloadSegment(id: id, startOffset: startOffset, endOffset: endOffset, length: length)
    }
}

/// Constants for internal streaming transfers.
public enum InternalStreamingConstants {
    public static let segmentIDPrefix = "internal-stream-segment-"
    public static let legacySegmentIDPrefix = "stream-segment-"
}

/// Comprehensive persistent download record tracking transfer state.
public struct DownloadRecord: Codable, Equatable, Identifiable, Sendable, SchemaVersioned {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public let id: String
    public var tag: String { id }
    public var originalURL: URL
    public var resolvedURL: URL?
    public var destinationURL: URL
    public var totalSize: Int64
    public var state: DownloadState
    public var storageMode: DownloadStorageMode
    public var transportPolicy: HTTPTransportPolicy
    public var networkPolicy: DownloadNetworkPolicy
    public var eTag: String?
    public var lastModified: String?
    public var suggestedFilename: String?
    public var mimeType: String?
    public var headers: [String: String]
    public var createdAt: Date
    public var updatedAt: Date
    public var segments: [SegmentRecord]
    public var isInternalStreamingSegment: Bool

    public var isStreamingSegment: Bool {
        isInternalStreamingSegment ||
        id.hasPrefix(InternalStreamingConstants.segmentIDPrefix) ||
        id.hasPrefix(InternalStreamingConstants.legacySegmentIDPrefix)
    }

    public var completedBytes: Int64 {
        segments.reduce(0) { $0 + $1.completedBytes }
    }

    public var remainingBytes: Int64 {
        max(0, totalSize - completedBytes)
    }

    public var fractionCompleted: Double {
        guard totalSize > 0 else { return 0 }
        return min(1.0, Double(completedBytes) / Double(totalSize))
    }

    public var isAllSegmentsCompleted: Bool {
        !segments.isEmpty && segments.allSatisfy { $0.isCompleted }
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        id: String = UUID().uuidString,
        originalURL: URL,
        resolvedURL: URL? = nil,
        destinationURL: URL,
        totalSize: Int64,
        state: DownloadState = .pending,
        storageMode: DownloadStorageMode = .directSeek,
        transportPolicy: HTTPTransportPolicy = .foreground,
        networkPolicy: DownloadNetworkPolicy = .anyNetwork,
        eTag: String? = nil,
        lastModified: String? = nil,
        suggestedFilename: String? = nil,
        mimeType: String? = nil,
        headers: [String: String] = [:],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        segments: [SegmentRecord] = [],
        isInternalStreamingSegment: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.originalURL = originalURL
        self.resolvedURL = resolvedURL
        self.destinationURL = destinationURL
        self.totalSize = totalSize
        self.state = state
        self.storageMode = storageMode
        self.transportPolicy = transportPolicy
        self.networkPolicy = networkPolicy
        self.eTag = eTag
        self.lastModified = lastModified
        self.suggestedFilename = suggestedFilename
        self.mimeType = mimeType
        var sanitizedHeaders: [String: String] = [:]
        for (k, v) in headers {
            let lower = k.lowercased()
            if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                // Scope credentials by download ID for strict session/task isolation
                KeychainManager.shared.storeGenericSecret(key: lower, account: "download:\(id)", data: Data(v.utf8))
                if originalURL.scheme?.lowercased() == "https", let host = originalURL.host?.lowercased() {
                    // Also store with host fallback for legacy queries
                    KeychainManager.shared.storeGenericSecret(key: lower, account: host, data: Data(v.utf8))
                }
            } else {
                sanitizedHeaders[k] = v
            }
        }
        self.headers = sanitizedHeaders
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.segments = segments
        self.isInternalStreamingSegment = isInternalStreamingSegment
    }

    /// Reconstitutes full request headers by retrieving sensitive credentials from Keychain scoped to this download ID.
    public var securedHeaders: [String: String] {
        var result = headers
        // Strip any residual sensitive headers from result first
        for key in Array(result.keys) {
            let lower = key.lowercased()
            if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                result.removeValue(forKey: key)
            }
        }
        for key in ["cookie", "authorization", "proxy-authorization"] {
            if let data = KeychainManager.shared.getGenericSecret(key: key, account: "download:\(id)"),
               let value = String(data: data, encoding: .utf8), !value.isEmpty {
                result[key.capitalized] = value
            } else if originalURL.scheme?.lowercased() == "https",
                      let host = originalURL.host?.lowercased(),
                      let data = KeychainManager.shared.getGenericSecret(key: key, account: host),
                      let value = String(data: data, encoding: .utf8), !value.isEmpty {
                result[key.capitalized] = value
            }
        }
        return result
    }

    /// Updates headers with Keychain sanitization for sensitive credentials.
    public mutating func updateHeaders(_ newHeaders: [String: String]) {
        for (k, v) in newHeaders {
            let lower = k.lowercased()
            if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                KeychainManager.shared.storeGenericSecret(key: lower, account: "download:\(id)", data: Data(v.utf8))
                if originalURL.scheme?.lowercased() == "https", let host = originalURL.host?.lowercased() {
                    KeychainManager.shared.storeGenericSecret(key: lower, account: host, data: Data(v.utf8))
                }
                for existingKey in Array(headers.keys) {
                    if existingKey.lowercased() == lower {
                        headers.removeValue(forKey: existingKey)
                    }
                }
            } else {
                headers[k] = v
            }
        }
        for existingKey in Array(headers.keys) {
            let lower = existingKey.lowercased()
            if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                headers.removeValue(forKey: existingKey)
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, originalURL, resolvedURL, destinationURL, totalSize, state, storageMode, transportPolicy, networkPolicy
        case eTag, lastModified, suggestedFilename, mimeType, headers, createdAt, updatedAt, segments, isInternalStreamingSegment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.id = try container.decode(String.self, forKey: .id)
        self.originalURL = try container.decode(URL.self, forKey: .originalURL)
        self.resolvedURL = try container.decodeIfPresent(URL.self, forKey: .resolvedURL)
        self.destinationURL = try container.decode(URL.self, forKey: .destinationURL)
        self.totalSize = try container.decode(Int64.self, forKey: .totalSize)
        if let stateString = tryLogged({ try container.decode(String.self, forKey: .state) }) {
            switch stateString.lowercased() {
            case "pending": self.state = .pending
            case "probing": self.state = .probing
            case "downloading": self.state = .downloading
            case "paused": self.state = .paused
            case "completed": self.state = .completed
            case "cancelled": self.state = .cancelled
            default: self.state = .failed(reason: stateString)
            }
        } else {
            self.state = try container.decode(DownloadState.self, forKey: .state)
        }
        self.storageMode = try container.decode(DownloadStorageMode.self, forKey: .storageMode)
        self.transportPolicy = try container.decodeIfPresent(HTTPTransportPolicy.self, forKey: .transportPolicy) ?? .foreground
        self.networkPolicy = try container.decodeIfPresent(DownloadNetworkPolicy.self, forKey: .networkPolicy) ?? .anyNetwork
        self.eTag = try container.decodeIfPresent(String.self, forKey: .eTag)
        self.lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        self.suggestedFilename = try container.decodeIfPresent(String.self, forKey: .suggestedFilename)
        self.mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        let decodedHeaders = try container.decode([String: String].self, forKey: .headers)
        var cleanHeaders: [String: String] = [:]
        for (k, v) in decodedHeaders {
            let lower = k.lowercased()
            if lower == "cookie" || lower == "authorization" || lower == "proxy-authorization" {
                KeychainManager.shared.storeGenericSecret(key: lower, account: "download:\(self.id)", data: Data(v.utf8))
                if self.originalURL.scheme?.lowercased() == "https", let host = self.originalURL.host?.lowercased() {
                    KeychainManager.shared.storeGenericSecret(key: lower, account: host, data: Data(v.utf8))
                }
            } else {
                cleanHeaders[k] = v
            }
        }
        self.headers = cleanHeaders
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.segments = try container.decode([SegmentRecord].self, forKey: .segments)
        self.isInternalStreamingSegment = (tryLogged({ try container.decodeIfPresent(Bool.self, forKey: .isInternalStreamingSegment) })) ?? false
    }

    /// Evaluates remote server headers before resuming an interrupted download.
    /// Validates remote server response consistency against recorded size.
    public func validateForResume(
        remoteETag: String?,
        remoteLastModified: String?,
        remoteTotalSize: Int64?,
        policy: ResumeIntegrityPolicy = .conservative
    ) -> ResumeValidationResult {
        // 1. File size consistency
        if let remoteTotalSize, remoteTotalSize != totalSize {
            return .sizeMismatch(expected: totalSize, actual: remoteTotalSize)
        }

        // 2. Strong validator check (ETag)
        if let persistedETag = eTag, let remoteETag = remoteETag {
            let normalizedPersisted = Self.normalizeValidator(persistedETag)
            let normalizedRemote = Self.normalizeValidator(remoteETag)
            if normalizedPersisted != normalizedRemote {
                return .validatorMismatch(
                    persistedETag: persistedETag,
                    remoteETag: remoteETag,
                    persistedLastModified: lastModified,
                    remoteLastModified: remoteLastModified
                )
            }
        }

        // 3. Weak validator fallback (Last-Modified) when ETag is absent
        if eTag == nil, let persistedLM = lastModified, let remoteLM = remoteLastModified {
            if persistedLM != remoteLM {
                return .validatorMismatch(
                    persistedETag: eTag,
                    remoteETag: remoteETag,
                    persistedLastModified: persistedLM,
                    remoteLastModified: remoteLM
                )
            }
        }

        // 4. Validator-absent evaluation
        let hasPersistedValidator = (eTag != nil || lastModified != nil)
        let hasRemoteValidator = (remoteETag != nil || remoteLastModified != nil)

        if !hasPersistedValidator && !hasRemoteValidator {
            switch policy {
            case .compatibility:
                return .valid
            case .conservative:
                return .unsupportedNonResumable
            }
        }

        return .valid
    }

    public mutating func updateSegmentProgress(segmentID: Int, completedBytes: Int64) {
        if let index = segments.firstIndex(where: { $0.id == segmentID }) {
            segments[index].completedBytes = min(segments[index].length, max(0, completedBytes))
            updatedAt = Date()
        }
    }

    public mutating func transition(to newState: DownloadState) {
        if state == .completed && newState != .completed {
            if case .failed = newState {
                self.state = newState
                self.updatedAt = Date()
                return
            }
            return
        }
        if state == .cancelled && newState != .cancelled {
            return
        }
        self.state = newState
        self.updatedAt = Date()
    }

    public static func normalizeValidator(_ validator: String) -> String {
        var trimmed = validator.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("W/") || trimmed.hasPrefix("w/") {
            trimmed = String(trimmed.dropFirst(2))
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
}

/// Errors raised by `DownloadPersistenceStore`.
public enum DownloadPersistenceError: Error, LocalizedError, Equatable, Sendable {
    case recordNotFound(tag: String)
    case segmentNotFound(tag: String, segmentID: Int)
    case invalidCompletedBytes(provided: Int64, segmentLength: Int64)
    case directoryCreationFailed(path: String, underlyingError: String)
    case serializationFailed(underlyingError: String)
    case corruptedRecord(tag: String, underlyingError: String)

    public var errorDescription: String? {
        switch self {
        case .recordNotFound(let tag):
            return "Download record not found for tag: \(tag)"
        case .segmentNotFound(let tag, let segmentID):
            return "Segment \(segmentID) not found in download record: \(tag)"
        case .invalidCompletedBytes(let provided, let segmentLength):
            return "Completed bytes (\(provided)) exceeds segment length (\(segmentLength))"
        case .directoryCreationFailed(let path, let underlying):
            return "Failed to create storage directory at \(path): \(underlying)"
        case .serializationFailed(let underlying):
            return "Failed to encode/decode download record: \(underlying)"
        case .corruptedRecord(let tag, let underlying):
            return "Corrupted record for tag \(tag): \(underlying)"
        }
    }
}

/// Thread-safe actor managing persistent download records on disk.
///
/// Features:
/// - Atomic disk writes preventing corrupt state during crashes or power cuts.
/// - In-memory cache for high-throughput progress updates without repetitive filesystem scans.
/// - ISO 8601 date serialization matching standard interchange formats.
/// - Segment-level progress persistence with atomic disk sync.
public actor DownloadPersistenceStore {
    public let storageDirectoryURL: URL

    private var cache: [String: DownloadRecord] = [:]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(storageDirectoryURL: URL? = nil) throws {
        let directoryURL: URL
        if let customURL = storageDirectoryURL {
            directoryURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            let fallback = FileManager.default.temporaryDirectory
            let base = appSupport ?? fallback
            directoryURL = base.appendingPathComponent("DownloadsEngine/Metadata", isDirectory: true)
        }

        self.storageDirectoryURL = directoryURL

        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = jsonEncoder

        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        self.decoder = jsonDecoder

        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            throw DownloadPersistenceError.directoryCreationFailed(
                path: directoryURL.path,
                underlyingError: error.localizedDescription
            )
        }
    }

    /// Safe fallback initializer that ensures storage is allocated without throwing.
    public init(inMemory: Bool) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("Downloads_Mem_\(UUID().uuidString)", isDirectory: true)
        tryLogged({ try FileManager.default.createDirectory(at: tempURL, withIntermediateDirectories: true) })
        self.storageDirectoryURL = tempURL
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = jsonEncoder
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        self.decoder = jsonDecoder
    }

    /// Persists or updates a download record atomically.
    public func save(_ record: DownloadRecord) throws {
        try writeRecordToDisk(record)
        cache[record.id] = record
    }

    /// Atomically updates a single segment's completed byte count.
    /// By default, completed bytes are monotonic (`max(existing, completedBytes)`).
    /// If `allowDecrease == true`, explicitly sets the byte count (e.g. during disk reconciliation or reset).
    @discardableResult
    public func updateSegmentProgress(
        tag: String,
        segmentID: Int,
        completedBytes: Int64,
        allowDecrease: Bool = false
    ) throws -> DownloadRecord {
        guard var record = try fetch(tag: tag) else {
            throw DownloadPersistenceError.recordNotFound(tag: tag)
        }

        guard let segmentIndex = record.segments.firstIndex(where: { $0.id == segmentID }) else {
            throw DownloadPersistenceError.segmentNotFound(tag: tag, segmentID: segmentID)
        }

        let segment = record.segments[segmentIndex]
        guard segment.length <= 0 || completedBytes <= segment.length else {
            throw DownloadPersistenceError.invalidCompletedBytes(
                provided: completedBytes,
                segmentLength: segment.length
            )
        }

        if allowDecrease {
            record.segments[segmentIndex].completedBytes = max(0, completedBytes)
        } else {
            record.segments[segmentIndex].completedBytes = max(record.segments[segmentIndex].completedBytes, max(0, completedBytes))
        }
        record.updatedAt = Date()

        if record.isAllSegmentsCompleted && record.state == .downloading {
            record.state = .completed
        }

        try writeRecordToDisk(record)
        cache[record.id] = record
        return record
    }

    /// Updates the overall state of a download record.
    @discardableResult
    public func updateState(tag: String, state: DownloadState) throws -> DownloadRecord {
        guard var record = try fetch(tag: tag) else {
            throw DownloadPersistenceError.recordNotFound(tag: tag)
        }

        record.transition(to: state)
        try writeRecordToDisk(record)
        cache[record.id] = record
        return record
    }

    /// Updates the network usage policy of a download record.
    @discardableResult
    public func updateNetworkPolicy(tag: String, policy: DownloadNetworkPolicy) throws -> DownloadRecord {
        guard var record = try fetch(tag: tag) else {
            throw DownloadPersistenceError.recordNotFound(tag: tag)
        }
        record.networkPolicy = policy
        record.updatedAt = Date()
        try writeRecordToDisk(record)
        cache[record.id] = record
        return record
    }

    /// Fetches a download record by its unique tag/ID.
    public func fetch(tag: String) throws -> DownloadRecord? {
        if let cached = cache[tag] {
            return cached
        }

        let fileURL = recordFileURL(tag: tag)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }

        do {
            if let record = try DurableStorage.load(from: fileURL, decoder: decoder) as DownloadRecord? {
                cache[record.id] = record
                return record
            }
            return nil
        } catch {
            throw DownloadPersistenceError.corruptedRecord(
                tag: tag,
                underlyingError: error.localizedDescription
            )
        }
    }

    /// Fetches all persisted download records found in storage.
    public func fetchAll() throws -> [DownloadRecord] {
        let fileURLs = try FileManager.default.contentsOfDirectory(
            at: storageDirectoryURL,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ).filter { Self.isDownloadRecordFile($0) }

        var results: [DownloadRecord] = []
        for fileURL in fileURLs {
            let tag = fileURL.deletingPathExtension().lastPathComponent
            if let cached = cache[tag] {
                results.append(cached)
                continue
            }

            do {
                if let record = try DurableStorage.load(from: fileURL, decoder: decoder) as DownloadRecord? {
                    cache[record.id] = record
                    results.append(record)
                }
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[DownloadPersistenceStore] Corrupted download record at \(fileURL.path) was quarantined: \(error.localizedDescription)"
                )
                continue
            }
        }

        return results.sorted { $0.createdAt > $1.createdAt }
    }

    /// Deletes a download record from memory and disk.
    public func delete(tag: String) throws {
        let record = tryLogged({ try fetch(tag: tag) })
        let fileURL = recordFileURL(tag: tag)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        cache.removeValue(forKey: tag)
        KeychainManager.shared.deleteCredentials(forDownloadId: tag)

        // If no other record uses this host, clean up host-scoped credentials as well
        if let host = record?.originalURL.host {
            let all = (tryLogged({ try fetchAll() })) ?? []
            let otherRecordHasHost = all.contains { $0.id != tag && $0.originalURL.host?.lowercased() == host.lowercased() }
            if !otherRecordHasHost {
                KeychainManager.shared.deleteCredentials(forHost: host)
            }
        }
    }

    /// Deletes all persisted download records and purges Keychain credentials.
    public func deleteAll() throws {
        let allRecords = (tryLogged({ try fetchAll() })) ?? []
        for r in allRecords {
            KeychainManager.shared.deleteCredentials(forDownloadId: r.id)
            if let host = r.originalURL.host {
                KeychainManager.shared.deleteCredentials(forHost: host)
            }
        }
        for (tag, record) in cache {
            KeychainManager.shared.deleteCredentials(forDownloadId: tag)
            if let host = record.originalURL.host {
                KeychainManager.shared.deleteCredentials(forHost: host)
            }
        }

        // Purge all remaining credentials from Keychain
        KeychainManager.shared.deleteAllCredentials()

        let fileURLs = try FileManager.default.contentsOfDirectory(
            at: storageDirectoryURL,
            includingPropertiesForKeys: nil
        ).filter { Self.isDownloadRecordFile($0) }

        for fileURL in fileURLs {
            try FileManager.default.removeItem(at: fileURL)
        }
        cache.removeAll()
    }

    private static let nonRecordFilenames: Set<String> = [
        "queue_manifest.json",
        "playback_history.json",
        "active_transfer_notifications.json",
        "background_tasks_v1.json",
        "schedule_rules.json"
    ]

    private static func isDownloadRecordFile(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "json" else { return false }
        let name = url.lastPathComponent
        if name.contains(".corrupt.") { return false }
        if nonRecordFilenames.contains(name) { return false }
        return true
    }

    /// Exports a record as raw JSON data.
    public func exportToData(tag: String) throws -> Data {
        guard let record = try fetch(tag: tag) else {
            throw DownloadPersistenceError.recordNotFound(tag: tag)
        }
        return try encoder.encode(record)
    }

    /// Imports and persists a record from raw JSON data.
    public func importFromData(_ data: Data) throws -> DownloadRecord {
        do {
            let record = try decoder.decode(DownloadRecord.self, from: data)
            try save(record)
            return record
        } catch {
            throw DownloadPersistenceError.serializationFailed(underlyingError: error.localizedDescription)
        }
    }

    // MARK: - Private Helpers

    public static func sanitizeFilename(_ tag: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        if tag.unicodeScalars.allSatisfy({ allowed.contains($0) }) && !tag.contains("..") {
            return tag
        }
        let digest = EngineSHA256.hash(data: Data(tag.utf8))
        let prefix = tag.prefix(20).unicodeScalars.filter { allowed.contains($0) }
        return "\(String(prefix))_\(digest.prefix(16))"
    }

    private func recordFileURL(tag: String) -> URL {
        let filename = Self.sanitizeFilename(tag)
        return storageDirectoryURL.appendingPathComponent("\(filename).json")
    }

    private func writeRecordToDisk(_ record: DownloadRecord) throws {
        let fileURL = recordFileURL(tag: record.id)
        let data: Data
        do {
            data = try encoder.encode(record)
        } catch {
            throw DownloadPersistenceError.serializationFailed(underlyingError: error.localizedDescription)
        }

        do {
            try DurableStorage.writeAtomically(data, to: fileURL)
        } catch {
            throw DownloadPersistenceError.serializationFailed(underlyingError: error.localizedDescription)
        }
    }

    // MARK: - Schedule Rules Persistence

    private var scheduleRulesCache: [String: ScheduleRule] = [:]

    private var scheduleDirectoryURL: URL {
        storageDirectoryURL.appendingPathComponent("ScheduleRules", isDirectory: true)
    }

    private func scheduleRuleFileURL(id: String) -> URL {
        scheduleDirectoryURL.appendingPathComponent("\(id).json")
    }

    /// Persists a schedule rule to memory cache and atomic disk JSON.
    public func saveScheduleRule(_ rule: ScheduleRule) throws {
        scheduleRulesCache[rule.id] = rule
        let fileURL = scheduleRuleFileURL(id: rule.id)
        let data = try encoder.encode(rule)
        try DurableStorage.writeAtomically(data, to: fileURL)
    }

    /// Fetches a schedule rule by ID.
    public func fetchScheduleRule(id: String) throws -> ScheduleRule? {
        if let cached = scheduleRulesCache[id] {
            return cached
        }
        let fileURL = scheduleRuleFileURL(id: id)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        if let rule = try DurableStorage.load(from: fileURL, decoder: decoder) as ScheduleRule? {
            scheduleRulesCache[rule.id] = rule
            return rule
        }
        return nil
    }

    /// Fetches all persisted schedule rules.
    public func fetchAllScheduleRules() throws -> [ScheduleRule] {
        let dir = scheduleDirectoryURL
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return Array(scheduleRulesCache.values).sorted { $0.createdAt < $1.createdAt }
        }
        let fileURLs = (tryLogged({ try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ).filter }) { $0.pathExtension == "json" }) ?? []

        var results: [ScheduleRule] = []
        for fileURL in fileURLs {
            let id = fileURL.deletingPathExtension().lastPathComponent
            if let cached = scheduleRulesCache[id] {
                results.append(cached)
                continue
            }
            do {
                if let rule = try DurableStorage.load(from: fileURL, decoder: decoder) as ScheduleRule? {
                    scheduleRulesCache[rule.id] = rule
                    results.append(rule)
                }
            } catch {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[DownloadPersistenceStore] Corrupt schedule rule at \(fileURL.path) was quarantined: \(error.localizedDescription)"
                )
                continue
            }
        }
        return results.sorted { $0.createdAt < $1.createdAt }
    }

    /// Deletes a schedule rule by ID.
    public func deleteScheduleRule(id: String) throws {
        let fileURL = scheduleRuleFileURL(id: id)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        scheduleRulesCache.removeValue(forKey: id)
    }
}

// MARK: - File Collision & Conflict Resolver

/// Manages filename sanitization and non-destructive duplicate resolution (e.g. "video (1).mp4").
public enum FileConflictResolver {
    /// Sanitizes filename by stripping illegal characters (/, \, :, *, ?, ", <, >, |), control characters,
    /// and preventing dot-only directory traversal sequences (e.g. ".", "..").
    public static func sanitizeFilename(_ name: String) -> String {
        let illegalCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        var sanitized = name.components(separatedBy: illegalCharacters).joined(separator: "_")
        sanitized = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonDotChars = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
        if sanitized.isEmpty || nonDotChars.isEmpty || sanitized == "." || sanitized == ".." {
            sanitized = "download"
        }
        return sanitized
    }

    /// Resolves file destination according to the configured duplicate naming/conflict policy.
    /// - Returns: The destination URL to use, or `nil` if the `.skip` policy was triggered because the file exists.
    public static func resolveDestinationURL(
        desiredFilename: String,
        directory: URL,
        policy: DuplicateConflictPolicy,
        fileManager: FileManager = .default,
        excludingPaths: Set<String> = []
    ) -> URL? {
        let sanitized = sanitizeFilename(desiredFilename)
        let destination = directory.appendingPathComponent(sanitized, isDirectory: false)
        let exists = fileManager.fileExists(atPath: destination.path) || excludingPaths.contains(destination.path)

        guard exists else {
            return destination
        }

        switch policy {
        case .autoRename:
            return uniqueDestinationURL(desiredFilename: desiredFilename, directory: directory, fileManager: fileManager, excludingPaths: excludingPaths)
        case .overwrite:
            return destination
        case .skip:
            return nil
        }
    }

    /// Resolves file collisions: if `directory/filename` already exists on disk or in `excludingPaths`,
    /// automatically produces `directory/filename (1).ext`, `directory/filename (2).ext`, etc.
    public static func uniqueDestinationURL(
        desiredFilename: String,
        directory: URL,
        fileManager: FileManager = .default,
        excludingPaths: Set<String> = []
    ) -> URL {
        let sanitized = sanitizeFilename(desiredFilename)
        let destination = directory.appendingPathComponent(sanitized, isDirectory: false)
        if !fileManager.fileExists(atPath: destination.path) && !excludingPaths.contains(destination.path) {
            return destination
        }

        let baseName = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension

        var counter = 1
        while true {
            let numberedName = ext.isEmpty ? "\(baseName) (\(counter))" : "\(baseName) (\(counter)).\(ext)"
            let candidateURL = directory.appendingPathComponent(numberedName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidateURL.path) && !excludingPaths.contains(candidateURL.path) {
                return candidateURL
            }
            counter += 1
        }
    }
}
