import Foundation

// MARK: - Download Preparation Mode & Engine Routing

/// Identifies which entry point produced a `DownloadPreparationRequest`.
public enum DownloadPreparationMode: Sendable, Equatable {
    case newHTTP
    case browserHandoff
    case media
    case hls
    case dash
    case retryFailed(transferID: String)
    case updateLink(transferID: String)
}

/// Authoritative execution engine selected by the coordinator.
/// Keeps ordinary HTTP and streaming manifest pipelines strictly separate.
public enum DownloadExecutionEngine: String, Sendable, Equatable {
    case http
    case streamingHLS
    case streamingDASH
}

// MARK: - File Size Distinction

/// Distinguishes exact server-reported byte counts from estimated or unknown sizes.
public enum DownloadSizeEstimate: Sendable, Equatable {
    case exact(Int64)
    case estimated(Int64)
    case unknown

    public var bytes: Int64? {
        switch self {
        case .exact(let value), .estimated(let value):
            return value > 0 ? value : nil
        case .unknown:
            return nil
        }
    }

    public var isExact: Bool {
        if case .exact(let value) = self, value > 0 { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .exact(let value) where value > 0:
            return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
        case .estimated(let value) where value > 0:
            return "~\(ByteCountFormatter.string(fromByteCount: value, countStyle: .file)) (est.)"
        default:
            return "Size unknown"
        }
    }
}

// MARK: - Media Quality Options

/// Selectable representation exposed only when a source provides multiple qualities (e.g. HLS/DASH).
public struct DownloadPreparationQualityOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let resolution: String?
    public let bitrateBps: Int64?
    public let estimatedBytes: Int64?
    public let variantURL: URL?

    public init(
        id: String,
        label: String,
        resolution: String? = nil,
        bitrateBps: Int64? = nil,
        estimatedBytes: Int64? = nil,
        variantURL: URL? = nil
    ) {
        self.id = id
        self.label = label
        self.resolution = resolution
        self.bitrateBps = bitrateBps
        self.estimatedBytes = estimatedBytes
        self.variantURL = variantURL
    }
}

// MARK: - Conservative Existing-Download Matching

public enum DownloadPreparationMatchStatus: Sendable, Equatable {
    case completed
    case downloading
    case paused
    case failed(reason: String)
    case queued

    public var displayLabel: String {
        switch self {
        case .completed: return "Already downloaded"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .failed: return "Download failed"
        case .queued: return "Queued"
        }
    }

    public var colorToken: String {
        switch self {
        case .completed: return "green"
        case .downloading: return "blue"
        case .paused: return "orange"
        case .failed: return "red"
        case .queued: return "gray"
        }
    }
}

public struct DownloadPreparationMatch: Sendable, Equatable {
    public let transferID: String
    public let name: String
    public let status: DownloadPreparationMatchStatus
    public let progressFraction: Double

    public init(
        transferID: String,
        name: String,
        status: DownloadPreparationMatchStatus,
        progressFraction: Double
    ) {
        self.transferID = transferID
        self.name = name
        self.status = status
        self.progressFraction = max(0, min(1, progressFraction))
    }

    public var progressPercent: Int {
        Int((progressFraction * 100).rounded())
    }
}

/// Performs conservative duplicate detection against existing transfers.
/// Preserves all query parameters and auth tokens so distinct signed URLs do not collide.
public enum DownloadPreparationMatcher {
    public static func canonicalComparisonKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    public static func match(
        url: URL?,
        existingTransfers: [UnifiedTransfer]
    ) -> DownloadPreparationMatch? {
        guard let url else { return nil }
        let targetKey = canonicalComparisonKey(for: url)

        for transfer in existingTransfers {
            guard let sourceURL = URL(string: transfer.source) else { continue }
            guard canonicalComparisonKey(for: sourceURL) == targetKey else { continue }

            let status: DownloadPreparationMatchStatus
            switch transfer.state {
            case .completed, .seeding:
                status = .completed
            case .downloading:
                status = .downloading
            case .paused:
                status = .paused
            case .failed(let reason):
                status = .failed(reason: reason)
            case .queued, .preparing:
                status = .queued
            }

            return DownloadPreparationMatch(
                transferID: transfer.id,
                name: transfer.name,
                status: status,
                progressFraction: transfer.progressFraction
            )
        }
        return nil
    }
}

// MARK: - Shared Preparation Request Model

/// Shared model uniting all single-item download entry points (HTTP, Browser handoff, Media, HLS, DASH, Recovery).
/// Raw cookie/header values are never exposed for manual editing; only availability is surfaced to UI.
public struct DownloadPreparationRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var mode: DownloadPreparationMode
    public var sourceURL: URL?
    public var finalURL: URL?
    public var originatingPageURL: URL?
    public var suggestedFilename: String
    public var detectedExtension: String
    public var mimeType: String?
    public var category: DownloadCategory
    public var sizeEstimate: DownloadSizeEstimate
    public var durationSeconds: Double?
    public var requestContext: BrowserRequestContext?
    public var qualityOptions: [DownloadPreparationQualityOption]
    public var selectedQualityID: String?
    public var cachedManifestText: String?
    public var existingMatch: DownloadPreparationMatch?
    public var isProtectedMedia: Bool

    // Advanced options (hidden behind Advanced section in UI)
    public var workerCount: Int
    public var speedLimitKBps: Int64?
    public var autoStart: Bool

    public init(
        id: UUID = UUID(),
        mode: DownloadPreparationMode,
        sourceURL: URL? = nil,
        finalURL: URL? = nil,
        originatingPageURL: URL? = nil,
        suggestedFilename: String = "",
        detectedExtension: String = "",
        mimeType: String? = nil,
        category: DownloadCategory = .others,
        sizeEstimate: DownloadSizeEstimate = .unknown,
        durationSeconds: Double? = nil,
        requestContext: BrowserRequestContext? = nil,
        qualityOptions: [DownloadPreparationQualityOption] = [],
        selectedQualityID: String? = nil,
        cachedManifestText: String? = nil,
        existingMatch: DownloadPreparationMatch? = nil,
        isProtectedMedia: Bool = false,
        workerCount: Int = 6,
        speedLimitKBps: Int64? = nil,
        autoStart: Bool = true
    ) {
        self.id = id
        self.mode = mode
        self.sourceURL = sourceURL
        self.finalURL = finalURL
        self.originatingPageURL = originatingPageURL
        self.suggestedFilename = suggestedFilename
        self.detectedExtension = detectedExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.mimeType = mimeType
        self.category = category
        self.sizeEstimate = sizeEstimate
        self.durationSeconds = durationSeconds
        self.requestContext = requestContext
        self.qualityOptions = qualityOptions
        self.selectedQualityID = selectedQualityID ?? qualityOptions.first?.id
        self.cachedManifestText = cachedManifestText
        self.existingMatch = existingMatch
        self.isProtectedMedia = isProtectedMedia
        self.workerCount = workerCount
        self.speedLimitKBps = speedLimitKBps
        self.autoStart = autoStart
    }

    public var effectiveURL: URL? {
        finalURL ?? sourceURL
    }

    public var sourceDomain: String? {
        guard let host = effectiveURL?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public var hasBrowserCredentials: Bool {
        guard let ctx = requestContext, let url = effectiveURL else { return false }
        let headers = ctx.effectiveHeaders(for: url)
        let hasCookieOrAuth = headers.contains { key, value in
            let lower = key.lowercased()
            let nonEmpty = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return nonEmpty && (lower == "cookie" || lower == "authorization" || lower == "proxy-authorization")
        }
        if hasCookieOrAuth { return true }
        return ctx.customHeaders.contains { key, value in
            let lower = key.lowercased()
            let nonEmpty = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return nonEmpty && lower != "user-agent" && lower != "referer" && lower != "accept" && lower != "accept-language"
        }
    }

    public var showsQualitySelector: Bool {
        qualityOptions.count >= 2
    }

    public var executionEngine: DownloadExecutionEngine {
        switch mode {
        case .hls:
            return .streamingHLS
        case .dash:
            return .streamingDASH
        default:
            return .http
        }
    }
}

// MARK: - Contextual Preview Router

/// Single internal route selected by `DownloadPreviewRouter` for the universal page's one Preview button.
public enum DownloadPreviewRoute: Sendable, Equatable {
    case image(URL)
    case pdf(URL)
    case audio(URL, requestContext: BrowserRequestContext?)
    case video(URL, requestContext: BrowserRequestContext?)
    case hls(URL, requestContext: BrowserRequestContext?)
    case dash(URL, requestContext: BrowserRequestContext?)
    case archive(URL)
    case document(URL)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }

    /// True only for video, audio, HLS, and DASH streams that can be played online
    /// in LID's media player without downloading the full file.
    public var isPlayableMedia: Bool {
        switch self {
        case .audio, .video, .hls, .dash:
            return true
        case .image, .pdf, .archive, .document, .unavailable:
            return false
        }
    }

    /// True only for resources that can be rendered directly inside LID's in-app browser
    /// or its integrated PDF viewer (PDF, images, plain text, HTML, XML, JSON, CSV, MD).
    /// Excludes office documents, archives, and unknown binary formats.
    public func canOpenInBrowser(fileExtension: String) -> Bool {
        let ext = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let browserTextExts: Set<String> = ["txt", "md", "csv", "json", "xml", "html", "htm", "log"]
        switch self {
        case .pdf, .image:
            return true
        case .document:
            return browserTextExts.contains(ext)
        case .audio, .video, .hls, .dash, .archive, .unavailable:
            return false
        }
    }

    /// The underlying URL when available for in-app browser viewing.
    public var directURL: URL? {
        switch self {
        case .image(let url), .pdf(let url), .archive(let url), .document(let url):
            return url
        case .audio(let url, _), .video(let url, _), .hls(let url, _), .dash(let url, _):
            return url
        case .unavailable:
            return nil
        }
    }

    public var buttonTitle: String {
        "Preview"
    }

    public var systemImage: String {
        switch self {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .audio: return "waveform"
        case .video, .hls, .dash: return "play.fill"
        case .archive: return "doc.zipper"
        case .document: return "doc.text"
        case .unavailable: return "eye.slash"
        }
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Result of classifying a URL entered on the Add Download / Download Preparation screen.
public enum DownloadPreparationURLKind: Equatable, Sendable {
    case invalid
    case checking
    case downloadableFile
    case browserCompatibleFile
    case mediaStream
    case regularWebpage
    case unverified(reason: String)

    public var label: String {
        switch self {
        case .invalid: return "Invalid URL"
        case .checking: return "Checking link…"
        case .downloadableFile: return "Downloadable file"
        case .browserCompatibleFile: return "Browser-compatible file"
        case .mediaStream: return "Media stream"
        case .regularWebpage: return "Webpage link"
        case .unverified: return "Unverified link"
        }
    }
}

public enum DownloadURLClassifier {
    private static let mediaExts: Set<String> = ["mp4", "mkv", "webm", "mov", "avi", "m4v", "ts", "flv", "wmv", "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "m3u8", "mpd"]
    private static let browserCompatibleExts: Set<String> = ["pdf", "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg", "tiff", "txt", "md", "csv", "json", "xml", "log"]
    private static let downloadableExts: Set<String> = ["zip", "rar", "tar", "gz", "tgz", "7z", "dmg", "pkg", "iso", "apk", "exe", "msi", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "epub", "bin"]

    /// Classifies a URL using HTTP response headers (`Content-Type`, `Content-Disposition`)
    /// when available, falling back conservatively to path extensions.
    public static func classify(
        url: URL?,
        mimeType: String? = nil,
        contentDisposition: String? = nil,
        fileExtension: String? = nil
    ) -> DownloadPreparationURLKind {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return .invalid
        }

        let mime = (mimeType ?? "").lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let disp = (contentDisposition ?? "").lowercased()
        let isAttachment = disp.contains("attachment")
        let ext = (fileExtension ?? url.pathExtension).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") ||
            mime.contains("mpegurl") || mime.contains("dash+xml") ||
            mediaExts.contains(ext) {
            return .mediaStream
        }

        if mime == "application/pdf" || mime.hasPrefix("image/") || mime == "text/plain" ||
            browserCompatibleExts.contains(ext) {
            return .browserCompatibleFile
        }

        if isAttachment || downloadableExts.contains(ext) ||
            mime.contains("octet-stream") || mime.contains("zip") || mime.contains("x-rar") ||
            mime.contains("x-7z") || mime.contains("x-tar") || mime.contains("gzip") ||
            mime.contains("officedocument") || mime == "application/msword" {
            return .downloadableFile
        }

        if (mime == "text/html" || mime == "application/xhtml+xml") && !isAttachment {
            return .regularWebpage
        }

        return .unverified(reason: "Could not confirm file type from response headers.")
    }
}

/// Maps a `DownloadPreparationRequest` to one contextual preview route without creating any download.
public enum DownloadPreviewRouter {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg", "tiff"]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "aiff", "alac"]
    private static let videoExtensions: Set<String> = ["mp4", "mkv", "webm", "mov", "avi", "m4v", "ts", "flv", "wmv"]
    private static let archiveExtensions: Set<String> = ["zip", "rar", "tar", "gz", "tgz", "7z"]
    private static let documentExtensions: Set<String> = ["txt", "md", "rtf", "csv", "json", "xml", "html", "htm", "doc", "docx", "xls", "xlsx", "ppt", "pptx"]

    public static func route(for request: DownloadPreparationRequest) -> DownloadPreviewRoute {
        if request.isProtectedMedia {
            return .unavailable(reason: "Preview is unavailable for DRM-protected media.")
        }

        guard let url = request.effectiveURL,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https" || scheme == "file") else {
            return .unavailable(reason: "Enter a valid link to preview.")
        }

        switch request.mode {
        case .hls:
            return .hls(url, requestContext: request.requestContext)
        case .dash:
            return .dash(url, requestContext: request.requestContext)
        default:
            break
        }

        let mime = request.mimeType?.lowercased() ?? ""
        let ext: String = {
            if !request.detectedExtension.isEmpty {
                return request.detectedExtension.lowercased()
            }
            return url.pathExtension.lowercased()
        }()

        // Streaming manifest detection from MIME or extension
        if ext == "m3u8" || mime.contains("mpegurl") {
            return .hls(url, requestContext: request.requestContext)
        }
        if ext == "mpd" || mime.contains("dash+xml") {
            return .dash(url, requestContext: request.requestContext)
        }

        // PDF
        if ext == "pdf" || mime == "application/pdf" {
            return .pdf(url)
        }

        // Images
        if imageExtensions.contains(ext) || mime.hasPrefix("image/") {
            return .image(url)
        }

        // Audio
        if audioExtensions.contains(ext) || mime.hasPrefix("audio/") {
            return .audio(url, requestContext: request.requestContext)
        }

        // Direct Video
        if videoExtensions.contains(ext) || mime.hasPrefix("video/") {
            return .video(url, requestContext: request.requestContext)
        }

        // Archives: remote archives cannot be inspected without downloading first
        if archiveExtensions.contains(ext) || mime.contains("zip") || mime.contains("tar") || mime.contains("rar") || mime.contains("gzip") {
            if url.isFileURL {
                return .archive(url)
            }
            return .unavailable(reason: "Download the archive to inspect its contents.")
        }

        // Documents
        if documentExtensions.contains(ext) || mime.hasPrefix("text/") || mime.contains("officedocument") || mime.contains("msword") {
            return .document(url)
        }

        return .unavailable(reason: "Preview is not available for this file type.")
    }
}
