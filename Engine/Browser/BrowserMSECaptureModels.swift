#if !APP_STORE
import Foundation

/// Narrow MSE capture support surface for 7H.4.
///
/// The prototype reconstructs only clear, single- or dual-track fMP4 sessions
/// (and single-track MPEG-TS). WebM, encrypted media, and arbitrary buffer
/// layouts are reported as unsupported rather than published as playable files.
public enum BrowserMSECaptureContainerHint: String, Codable, Sendable, Equatable {
    case fragmentedMP4
    case mpegTS
    case unsupported
}

public enum BrowserMSECaptureTrackKind: String, Codable, Sendable, Equatable {
    case video
    case audio
    case unknown
}

public enum BrowserMSECaptureSupportStatus: String, Codable, Sendable, Equatable {
    case capturable
    case unsupported
    case protectedMedia
}

public struct BrowserMSECaptureSupport: Sendable, Equatable {
    public let status: BrowserMSECaptureSupportStatus
    public let container: BrowserMSECaptureContainerHint
    public let reason: String

    public init(
        status: BrowserMSECaptureSupportStatus,
        container: BrowserMSECaptureContainerHint,
        reason: String
    ) {
        self.status = status
        self.container = container
        self.reason = reason
    }

    public var isCapturable: Bool { status == .capturable }
}

public struct BrowserMSECaptureBufferMetadata: Sendable, Equatable {
    public let trackIndex: Int
    public let mimeType: String
    public let codecs: [String]
    public let kind: BrowserMSECaptureTrackKind

    public init(trackIndex: Int, mimeType: String, codecs: [String], kind: BrowserMSECaptureTrackKind) {
        self.trackIndex = trackIndex
        self.mimeType = mimeType
        self.codecs = codecs
        self.kind = kind
    }
}

public struct BrowserMSECaptureAppendEvent: Sendable, Equatable {
    public let chunkIndex: Int
    public let trackIndex: Int
    public let segmentIndex: Int
    public let byteCount: Int64
    public let timestampOffset: Double?
    public let appendTimestamp: Double?

    public init(
        chunkIndex: Int,
        trackIndex: Int,
        segmentIndex: Int,
        byteCount: Int64,
        timestampOffset: Double? = nil,
        appendTimestamp: Double? = nil
    ) {
        self.chunkIndex = chunkIndex
        self.trackIndex = trackIndex
        self.segmentIndex = segmentIndex
        self.byteCount = byteCount
        self.timestampOffset = timestampOffset
        self.appendTimestamp = appendTimestamp
    }
}

public enum BrowserMSECaptureSupportClassifier {
    /// Evaluates whether a MediaSource MIME list can be reconstructed by the
    /// current prototype. Protection always wins over codec support.
    public static func evaluate(
        mimeTypes: [String],
        isPotentiallyProtected: Bool = false
    ) -> BrowserMSECaptureSupport {
        if isPotentiallyProtected {
            return BrowserMSECaptureSupport(
                status: .protectedMedia,
                container: .unsupported,
                reason: "Encrypted Media Extensions activity was observed; DRM-protected playback is not captured."
            )
        }

        let normalized = mimeTypes
            .map(normalizeMIME)
            .compactMap { $0 }
        guard !normalized.isEmpty else {
            return BrowserMSECaptureSupport(
                status: .unsupported,
                container: .unsupported,
                reason: "No SourceBuffer MIME type has been observed yet."
            )
        }

        if normalized.contains(where: { $0.hasPrefix("video/webm") || $0.hasPrefix("audio/webm") }) {
            return BrowserMSECaptureSupport(
                status: .unsupported,
                container: .unsupported,
                reason: "WebM MSE sessions are not reconstructed by this prototype."
            )
        }

        let tracks = normalized.map(trackKind(for:))
        if normalized.count == 1 {
            let mime = normalized[0]
            if mime.hasPrefix("video/mp2t") || mime == "video/mp2t" {
                return BrowserMSECaptureSupport(
                    status: .capturable,
                    container: .mpegTS,
                    reason: "Single MPEG-TS SourceBuffer can be concatenated after validation."
                )
            }
            if mime.hasPrefix("video/mp4") || mime.hasPrefix("audio/mp4") {
                return BrowserMSECaptureSupport(
                    status: .capturable,
                    container: .fragmentedMP4,
                    reason: "Single fragmented-MP4 SourceBuffer can be reconstructed after validation."
                )
            }
            if mime == "application/x-mediasource" {
                return BrowserMSECaptureSupport(
                    status: .unsupported,
                    container: .unsupported,
                    reason: "MediaSource (MSE) stream has no capturable manifest (.m3u8/.mpd) or supported MP4 SourceBuffer."
                )
            }
            return BrowserMSECaptureSupport(
                status: .unsupported,
                container: .unsupported,
                reason: "MIME type \(mime) is outside the supported MSE capture set."
            )
        }

        if normalized.count == 2 {
            let hasVideo = tracks.contains(.video) && normalized.contains(where: { $0.hasPrefix("video/mp4") })
            let hasAudio = tracks.contains(.audio) && normalized.contains(where: { $0.hasPrefix("audio/mp4") })
            if hasVideo && hasAudio {
                return BrowserMSECaptureSupport(
                    status: .capturable,
                    container: .fragmentedMP4,
                    reason: "Separate clear fMP4 audio and video SourceBuffers can be muxed after validation."
                )
            }
            return BrowserMSECaptureSupport(
                status: .unsupported,
                container: .unsupported,
                reason: "Only one video/mp4 plus one audio/mp4 SourceBuffer pair is supported for dual-track capture."
            )
        }

        return BrowserMSECaptureSupport(
            status: .unsupported,
            container: .unsupported,
            reason: "More than two SourceBuffers is outside the supported MSE capture set."
        )
    }

    public static func evaluate(mimeType: String?, isPotentiallyProtected: Bool = false) -> BrowserMSECaptureSupport {
        evaluate(
            mimeTypes: mimeType.map { [$0] } ?? [],
            isPotentiallyProtected: isPotentiallyProtected
        )
    }

    public static func trackKind(for mimeType: String) -> BrowserMSECaptureTrackKind {
        let mime = normalizeMIME(mimeType) ?? ""
        if mime.hasPrefix("video/") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        return .unknown
    }

    public static func codecs(in mimeType: String) -> [String] {
        guard let parameter = mimeType.split(separator: ";", maxSplits: 1).dropFirst().first else {
            return []
        }
        let value = parameter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.lowercased().hasPrefix("codecs=") else { return [] }
        return value.dropFirst("codecs=".count)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func normalizeMIME(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = value.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return result?.isEmpty == false ? result : nil
    }
}

public struct BrowserMSECaptureLimits: Sendable, Equatable {
    public let maximumBytes: Int64
    public let maximumChunkBytes: Int
    public let maximumSegmentsPerTrack: Int
    public let maximumIdentifierLength: Int

    public init(
        maximumBytes: Int64 = 512 * 1024 * 1024,
        maximumChunkBytes: Int = 256 * 1024,
        maximumSegmentsPerTrack: Int = 50_000,
        maximumIdentifierLength: Int = 128
    ) {
        self.maximumBytes = max(1, maximumBytes)
        self.maximumChunkBytes = max(1, maximumChunkBytes)
        self.maximumSegmentsPerTrack = max(1, maximumSegmentsPerTrack)
        self.maximumIdentifierLength = max(1, maximumIdentifierLength)
    }

    public static let `default` = BrowserMSECaptureLimits()
}

public enum BrowserMSECaptureLifecycle: String, Codable, Sendable, Equatable {
    case capturing
    case reconstructing
    case completed
    case failed
    case cancelled
    case unsupported
    case protectedMedia
    case interrupted
}

/// Durable recovery metadata for an in-flight or interrupted MSE capture session.
public struct BrowserMSECaptureRecoveryRecord: Codable, Sendable, Equatable, Identifiable, SchemaVersioned {
    public static let currentSchemaVersion: Int = 1

    public var schemaVersion: Int
    public var id: String { captureID }
    public let captureID: String
    public let mediaSourceURL: String
    public let documentID: String?
    public let mimeTypes: [String]
    public var bytesCaptured: Int64
    public var segmentCount: Int
    public var lifecycle: BrowserMSECaptureLifecycle
    public var stagingDirectoryURL: URL
    public let createdAt: Date
    public var updatedAt: Date
    public var failureReason: String?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        captureID: String,
        mediaSourceURL: String,
        documentID: String? = nil,
        mimeTypes: [String],
        bytesCaptured: Int64 = 0,
        segmentCount: Int = 0,
        lifecycle: BrowserMSECaptureLifecycle = .capturing,
        stagingDirectoryURL: URL,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        failureReason: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.captureID = captureID
        self.mediaSourceURL = mediaSourceURL
        self.documentID = documentID
        self.mimeTypes = mimeTypes
        self.bytesCaptured = bytesCaptured
        self.segmentCount = segmentCount
        self.lifecycle = lifecycle
        self.stagingDirectoryURL = stagingDirectoryURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.failureReason = failureReason
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, captureID, mediaSourceURL, documentID, mimeTypes
        case bytesCaptured, segmentCount, lifecycle, stagingDirectoryURL
        case createdAt, updatedAt, failureReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.captureID = try container.decode(String.self, forKey: .captureID)
        self.mediaSourceURL = try container.decode(String.self, forKey: .mediaSourceURL)
        self.documentID = try container.decodeIfPresent(String.self, forKey: .documentID)
        self.mimeTypes = try container.decode([String].self, forKey: .mimeTypes)
        self.bytesCaptured = try container.decode(Int64.self, forKey: .bytesCaptured)
        self.segmentCount = try container.decode(Int.self, forKey: .segmentCount)
        self.lifecycle = try container.decode(BrowserMSECaptureLifecycle.self, forKey: .lifecycle)
        self.stagingDirectoryURL = try container.decode(URL.self, forKey: .stagingDirectoryURL)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.failureReason = try container.decodeIfPresent(String.self, forKey: .failureReason)
    }
}

public struct BrowserMSECaptureSnapshot: Sendable, Equatable {
    public let captureID: String
    public let bytesCaptured: Int64
    public let segmentCount: Int
    public let lifecycle: BrowserMSECaptureLifecycle
    public let supportReason: String?
    public let reconstructedURL: URL?
    public let temporaryDirectoryURL: URL?
    public let bufferMetadata: [BrowserMSECaptureBufferMetadata]
    public let appendSequence: [BrowserMSECaptureAppendEvent]

    public init(
        captureID: String,
        bytesCaptured: Int64,
        segmentCount: Int,
        lifecycle: BrowserMSECaptureLifecycle,
        supportReason: String? = nil,
        reconstructedURL: URL? = nil,
        temporaryDirectoryURL: URL? = nil,
        bufferMetadata: [BrowserMSECaptureBufferMetadata] = [],
        appendSequence: [BrowserMSECaptureAppendEvent] = []
    ) {
        self.captureID = captureID
        self.bytesCaptured = bytesCaptured
        self.segmentCount = segmentCount
        self.lifecycle = lifecycle
        self.supportReason = supportReason
        self.reconstructedURL = reconstructedURL
        self.temporaryDirectoryURL = temporaryDirectoryURL
        self.bufferMetadata = bufferMetadata
        self.appendSequence = appendSequence
    }

    /// True only after reconstruction validation publishes a playable file.
    public var isSuccessfullyReconstructed: Bool {
        lifecycle == .completed && reconstructedURL != nil
    }
}

public enum BrowserMSECaptureError: Error, LocalizedError, Sendable, Equatable {
    case invalidCaptureID
    case captureNotAuthorized
    case documentMismatch
    case protectedMedia
    case unsupportedSession
    case sizeLimitExceeded
    case invalidChunkSize
    case unknownCapture
    case captureAlreadyComplete
    case invalidChunkIndex
    case invalidChunkOffset
    case chunkTooLarge
    case invalidChecksum
    case checksumMismatch
    case invalidSegmentIndex
    case tooManySegments
    case missingInitializationSegment
    case invalidMediaData
    case reconstructionFailed
    case incompleteCapture
    case fileOperationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCaptureID: return "The MSE capture identifier is invalid."
        case .captureNotAuthorized: return "The MSE capture is not authorized for this browser session."
        case .documentMismatch: return "The MSE capture belongs to a different browser document."
        case .protectedMedia: return "Protected or DRM-backed media cannot be captured."
        case .unsupportedSession: return "This MediaSource session is outside the supported capture set."
        case .sizeLimitExceeded: return "The MSE capture exceeds the configured size limit."
        case .invalidChunkSize: return "The MSE chunk size is invalid."
        case .unknownCapture: return "The MSE capture session is no longer available."
        case .captureAlreadyComplete: return "The MSE capture has already completed."
        case .invalidChunkIndex: return "The MSE chunk index is out of order."
        case .invalidChunkOffset: return "The MSE chunk offset is invalid."
        case .chunkTooLarge: return "The MSE chunk exceeds the configured bound."
        case .invalidChecksum: return "The MSE chunk checksum is invalid."
        case .checksumMismatch: return "The MSE chunk failed integrity verification."
        case .invalidSegmentIndex: return "The MSE segment index is invalid."
        case .tooManySegments: return "The MSE capture exceeded the segment count limit."
        case .missingInitializationSegment: return "A fragmented-MP4 initialization segment was not captured."
        case .invalidMediaData: return "Captured MSE bytes did not form a valid media container."
        case .reconstructionFailed: return "Captured MSE bytes could not be reconstructed into a playable file."
        case .incompleteCapture: return "The MSE capture ended before enough clear media was collected."
        case .fileOperationFailed: return "The temporary MSE capture output could not be written or finalized."
        }
    }
}

public struct BrowserMSECaptureMetadata: Codable, Sendable, Equatable {
    public let captureID: String
    public let mediaSourceURL: String
    public let documentID: String?
    public let mimeTypes: [String]
    public let isPotentiallyProtected: Bool

    public init(
        captureID: String,
        mediaSourceURL: String,
        documentID: String? = nil,
        mimeTypes: [String],
        isPotentiallyProtected: Bool = false
    ) {
        self.captureID = captureID
        self.mediaSourceURL = mediaSourceURL
        self.documentID = documentID
        self.mimeTypes = mimeTypes
        self.isPotentiallyProtected = isPotentiallyProtected
    }
}
#endif
