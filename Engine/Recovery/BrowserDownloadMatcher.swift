import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Visual status dot for Resource Grabber items matching an existing transfer.
/// Strictly minimal: 🟢 downloading, 🔴 failed, 🟠 paused, 🔵 completed, nil if new.
public enum DownloadStatusDot: String, Equatable, Sendable {
    case downloading
    case failed
    case paused
    case completed

    #if canImport(SwiftUI)
    public var color: Color {
        switch self {
        case .downloading:
            return Color.green
        case .failed:
            return Color.red
        case .paused:
            return Color.orange
        case .completed:
            return Color.blue
        }
    }
    #endif
}

public enum MatchConfidence: String, Equatable, Sendable {
    case exactURL
    case normalizedURL
    case renditionAndFilename
    case filenameAndOrigin
}

public struct DownloadMatchResult: Equatable, Sendable {
    public let transferID: String
    public let statusDot: DownloadStatusDot
    public let confidence: MatchConfidence

    public init(
        transferID: String,
        statusDot: DownloadStatusDot,
        confidence: MatchConfidence
    ) {
        self.transferID = transferID
        self.statusDot = statusDot
        self.confidence = confidence
    }
}

/// Matches captured browser resources against existing active and persisted downloads.
/// Handles dynamic signed URLs, ephemeral tokens, and HLS variant renditions.
public struct BrowserDownloadMatcher: Sendable {
    private static let ephemeralQueryKeys: Set<String> = [
        "exp", "expires", "token", "sig", "signature", "key", "auth",
        "key-pair-id", "ttl", "tid",
        "se", "sp", "sv", "sr", "st"
    ]

    public init() {}

    /// Evaluates a WebpageResource against a list of unified transfers to find existing download records.
    public func match(
        resource: WebpageResource,
        transfers: [UnifiedTransfer]
    ) -> DownloadMatchResult? {
        // Exclude internal segment chunks from matching parent transfers
        if resource.isSegmentChunk { return nil }

        for transfer in transfers {
            // Check 1: Exact URL match
            if let transferURL = URL(string: transfer.source) {
                if transferURL.absoluteString.caseInsensitiveCompare(resource.url.absoluteString) == .orderedSame {
                    if transfer.type == .hls || resource.isStreamingManifest {
                        if matchesHLSRendition(resource: resource, transfer: transfer) {
                            let dot = dotForState(transfer.state)
                            return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .exactURL)
                        }
                    } else {
                        let dot = dotForState(transfer.state)
                        return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .exactURL)
                    }
                }

                // Check 2: Normalized URL match (scheme + host + path, ignoring ephemeral signed tokens)
                if areNormalizedURLsEqual(transferURL, resource.url) {
                    // For HLS variants, also verify rendition/quality match
                    if transfer.type == .hls || resource.isStreamingManifest {
                        if matchesHLSRendition(resource: resource, transfer: transfer) {
                            let dot = dotForState(transfer.state)
                            return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .normalizedURL)
                        }
                    } else {
                        let dot = dotForState(transfer.state)
                        return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .normalizedURL)
                    }
                }
            }

            // Check 3: HLS Rendition & Filename matching (when URLs differ due to refreshed master manifest)
            if (transfer.type == .hls || resource.isStreamingManifest),
               let transferURL = URL(string: transfer.source),
               let tHost = transferURL.host?.lowercased(),
               let rHost = resource.url.host?.lowercased(),
               tHost == rHost,
               (dotForState(transfer.state) == .failed || !isGenericMediaStem(resource.suggestedFilename)),
               matchesHLSRendition(resource: resource, transfer: transfer) {
                let dot = dotForState(transfer.state)
                return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .renditionAndFilename)
            }

            // Check 4: Filename and Host matching for ordinary HTTP media
            if transfer.type == .http && !resource.isStreamingManifest {
                if matchesFilenameAndHost(resource: resource, transfer: transfer) {
                    let dot = dotForState(transfer.state)
                    return DownloadMatchResult(transferID: transfer.id, statusDot: dot, confidence: .filenameAndOrigin)
                }
            }
        }

        return nil
    }

    /// Normalizes URLs by comparing scheme, host, and path while removing common signed query tokens.
    public func areNormalizedURLsEqual(_ urlA: URL, _ urlB: URL) -> Bool {
        guard urlA.scheme?.lowercased() == urlB.scheme?.lowercased(),
              urlA.host?.lowercased() == urlB.host?.lowercased(),
              urlA.path.lowercased() == urlB.path.lowercased() else {
            return false
        }

        // Compare non-ephemeral query items
        let queryA = filteredQueryItems(from: urlA)
        let queryB = filteredQueryItems(from: urlB)
        return queryA == queryB
    }

    private struct NormalizedQueryItem: Equatable, Comparable {
        let name: String
        let value: String

        static func < (lhs: NormalizedQueryItem, rhs: NormalizedQueryItem) -> Bool {
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.value < rhs.value
        }
    }

    private func filteredQueryItems(from url: URL) -> [NormalizedQueryItem] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return []
        }
        return items.compactMap { item in
            let key = item.name.lowercased()
            guard !Self.ephemeralQueryKeys.contains(key) else { return nil }
            return NormalizedQueryItem(name: key, value: item.value ?? "")
        }
        .sorted()
    }

    /// Validates whether a resource's HLS variant quality matches a transfer.
    /// Crucial safety rule: Never match 1080p if existing download is 480p!
    private func matchesHLSRendition(resource: WebpageResource, transfer: UnifiedTransfer) -> Bool {
        let transferName = transfer.name.lowercased()

        // Extract quality height from candidate resource
        var candidateHeight: Int? = nil
        if let hlsPrefs = resource.hlsVariantPreferences {
            candidateHeight = hlsPrefs.maximumHeight
        }

        // Extract quality height from existing transfer filename (e.g. "video-480p.mp4")
        var transferHeight: Int? = nil
        for resolution in [2160, 1440, 1080, 720, 480, 360, 288, 240, 184] {
            if transferName.contains("\(resolution)p") || transferName.contains("\(resolution)x") {
                transferHeight = resolution
                break
            }
        }

        if let cHeight = candidateHeight, let tHeight = transferHeight {
            if cHeight == tHeight {
                // Same quality resolution match
                return matchesFilenameStem(candidate: resource.suggestedFilename, existing: transfer.name)
            } else {
                // Different quality variant — must NOT match!
                return false
            }
        }

        // Compare bitrate labels (e.g. "1.0-mbps" vs "2.0-mbps" vs "4.0-mbps") when resolution height is absent
        let cBitrate = extractedBitrateLabel(from: resource.suggestedFilename)
        let tBitrate = extractedBitrateLabel(from: transfer.name)
        if let cBitrate, let tBitrate, cBitrate != tBitrate {
            return false
        }
        if let cBandwidth = resource.hlsVariantPreferences?.maximumBandwidth,
           cBandwidth > 0,
           tBitrate != nil,
           cBitrate == nil {
            return false
        }

        // If neither specifies height explicitly, fallback to exact stem comparison
        return matchesFilenameStem(candidate: resource.suggestedFilename, existing: transfer.name)
    }

    private func extractedBitrateLabel(from filename: String) -> String? {
        let lower = filename.lowercased()
        guard let range = lower.range(of: #"\d+(?:\.\d+)?[-_ ]?(?:mbps|kbps)"#, options: .regularExpression) else {
            return nil
        }
        return lower[range].replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
    }

    private func matchesFilenameAndHost(resource: WebpageResource, transfer: UnifiedTransfer) -> Bool {
        guard let transferURL = URL(string: transfer.source),
              let candidateHost = resource.url.host?.lowercased(),
              let transferHost = transferURL.host?.lowercased() else {
            return false
        }

        if candidateHost != transferHost {
            return false
        }

        // Avoid false positives when the filename is generic (e.g. "video.mp4", "stream.mp4")
        if isGenericMediaStem(resource.suggestedFilename) {
            return false
        }

        // If both sides know their byte length, mismatched sizes rule out a match
        if let candidateSize = resource.estimatedSize, candidateSize > 0,
           let transferTotal = transfer.totalBytes, transferTotal > 0,
           candidateSize != transferTotal {
            return false
        }

        return matchesFilenameStem(candidate: resource.suggestedFilename, existing: transfer.name)
    }

    private func matchesFilenameStem(candidate: String, existing: String) -> Bool {
        func normalize(_ name: String) -> String {
            var s = (name as NSString).deletingPathExtension.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let dupRange = s.range(of: #"\s*\(\d+\)$"#, options: .regularExpression) {
                s.removeSubrange(dupRange)
            }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let stemC = normalize(candidate)
        let stemE = normalize(existing)

        guard !stemC.isEmpty && !stemE.isEmpty && stemC != "download" && stemE != "download" else {
            return false
        }

        return stemC == stemE
    }

    private func isGenericMediaStem(_ filename: String) -> Bool {
        var stem = (filename as NSString).deletingPathExtension
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = stem.range(of: #"(?:[-_](?:\d{3,4}p|\d+x\d+|audio|subtitles?|thumbnails?))+$"#, options: .regularExpression) {
            stem.removeSubrange(range)
        }
        let genericStems: Set<String> = [
            "", "stream", "video", "audio", "media", "master", "playlist",
            "index", "manifest", "chunklist", "prog_index", "hls", "dash", "download"
        ]
        return genericStems.contains(stem)
    }

    private func dotForState(_ state: UnifiedTransferState) -> DownloadStatusDot {
        switch state {
        case .downloading, .preparing, .queued:
            return .downloading
        case .paused:
            return .paused
        case .completed, .seeding:
            return .completed
        case .failed:
            return .failed
        }
    }
}
