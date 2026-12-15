import Foundation

/// Pure routing and capability-validation helper that selects the optimal playback backend
/// (`AVFoundation` vs `libmpv`) for a given `LIDPlayerSource`.
public enum LIDBackendRouter: Sendable {

    private static let nonNativeCodecTokens: [String] = [
        "vp9", "vp09", "vp8", "vp08", "av01", "av1", "opus", "vorbis", "theora", "wma", "wmv"
    ]

    private static let nativeSupportedExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "flac", "caf", "aiff", "alac", "m3u8"
    ]

    private static let nativeNetworkStreamExtensions: Set<String> = [
        "mp4", "m4v", "mov", "m4a", "mp3", "aac"
    ]

    public static func isNativeSupportedExtension(_ ext: String) -> Bool {
        let lower = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        return nativeSupportedExtensions.contains(lower)
    }

    /// Returns true if a codec string or URL query parameter indicates a codec unsupported by AVFoundation.
    public static func containsNonNativeCodecHint(_ text: String?) -> Bool {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        return nonNativeCodecTokens.contains { token in
            raw.contains(token)
        }
    }

    private static func urlHasNonNativeCodecHint(_ url: URL) -> Bool {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryItems = components.queryItems {
            let codecKeys: Set<String> = ["codec", "codecs", "vcodec", "acodec", "mime", "type"]
            for item in queryItems where codecKeys.contains(item.name.lowercased()) {
                if containsNonNativeCodecHint(item.value) {
                    return true
                }
            }
        }
        return containsNonNativeCodecHint(url.query)
    }

    /// Determines the preferred playback backend for a given media source based on container,
    /// stream protocol, and codec hints.
    public static func selectBackend(for source: LIDPlayerSource) -> LIDMediaEngineBackendType {
        switch source {
        case .localFile, .partialDownload:
            return .mpv
        case .hlsStream(let url, let variantPreferences, _, _):
            if containsNonNativeCodecHint(variantPreferences?.preferredCodecPrefix) || urlHasNonNativeCodecHint(url) {
                return .mpv
            }
            // Preserve native HLS adaptive bitrate streaming initially.
            return .avFoundation
        case .torrentSwarm:
            // Preserve native BitTorrent AVAssetResourceLoader integration.
            return .avFoundation
        case .dashStream:
            return .mpv
        case .networkStream(let url, _, _):
            if urlHasNonNativeCodecHint(url) {
                return .mpv
            }
            let ext = url.pathExtension.lowercased()
            // Direct MP4, M4V, MOV, M4A, MP3 network streams route through AVFoundation for hardware decoding
            // and AVURLAssetHTTPHeaderFieldsKey support.
            if nativeNetworkStreamExtensions.contains(ext) {
                return .avFoundation
            }
            return .mpv
        }
    }

    /// Resolves the backend to actually use at runtime, falling back to AVFoundation when `mpvAvailable`
    /// is false and the source is natively playable.
    public static func resolveAvailableBackend(
        for source: LIDPlayerSource,
        mpvAvailable: Bool
    ) -> LIDMediaEngineBackendType {
        let preferred = selectBackend(for: source)
        guard preferred == .mpv, !mpvAvailable else {
            return preferred
        }

        switch source {
        case .localFile(let url, _), .partialDownload(let url, _, _):
            if isNativeSupportedExtension(url.pathExtension) && !urlHasNonNativeCodecHint(url) {
                return .avFoundation
            }
            return .mpv
        case .hlsStream, .torrentSwarm:
            return .avFoundation
        case .networkStream(let url, _, _):
            if nativeNetworkStreamExtensions.contains(url.pathExtension.lowercased()) && !urlHasNonNativeCodecHint(url) {
                return .avFoundation
            }
            return .mpv
        case .dashStream:
            return .mpv
        }
    }
}
