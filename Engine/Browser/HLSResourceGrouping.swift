import Foundation

/// Structured metadata describing an individual variant representation within an HLS master playlist.
public struct HLSVariantStreamItem: Identifiable, Sendable, Hashable {
    public let id: String
    public let masterURL: URL
    public let variantURL: URL
    public let bandwidth: Int
    public let resolution: HLSResolution?
    public let qualityLabel: String // e.g. "1080p", "720p", "480p", "360p"
    public let resolutionText: String? // e.g. "1920x1080"
    public let bitrateText: String // e.g. "5.0 Mbps", "850 Kbps"
    public let hasAudio: Bool
    public let audioText: String? // e.g. "Audio", "AAC"
    public let hasSubtitles: Bool
    public let subtitleText: String? // e.g. "Subtitles", "CC"
    public let codecs: String?
    public let videoCodec: String? // e.g. "H.264", "HEVC", "AV1"
    public let estimatedSizeBytes: Int64?
    public let estimatedSizeText: String?
    public let isLive: Bool
    public let isIFrameOnly: Bool
    public let isLowLatency: Bool

    public init(
        id: String,
        masterURL: URL,
        variantURL: URL,
        bandwidth: Int,
        resolution: HLSResolution? = nil,
        qualityLabel: String,
        resolutionText: String? = nil,
        bitrateText: String,
        hasAudio: Bool = true,
        audioText: String? = "Audio",
        hasSubtitles: Bool = false,
        subtitleText: String? = nil,
        codecs: String? = nil,
        videoCodec: String? = nil,
        estimatedSizeBytes: Int64? = nil,
        estimatedSizeText: String? = nil,
        isLive: Bool = false,
        isIFrameOnly: Bool = false,
        isLowLatency: Bool = false
    ) {
        self.id = id
        self.masterURL = masterURL
        self.variantURL = variantURL
        self.bandwidth = bandwidth
        self.resolution = resolution
        self.qualityLabel = qualityLabel
        self.resolutionText = resolutionText
        self.bitrateText = bitrateText
        self.hasAudio = hasAudio
        self.audioText = audioText
        self.hasSubtitles = hasSubtitles
        self.subtitleText = subtitleText
        self.codecs = codecs
        self.videoCodec = videoCodec
        self.estimatedSizeBytes = estimatedSizeBytes
        self.estimatedSizeText = estimatedSizeText
        self.isLive = isLive
        self.isIFrameOnly = isIFrameOnly
        self.isLowLatency = isLowLatency
    }
}

/// Associates observed HLS media playlists with a parsed master playlist so
/// the resource inspector presents one video and its available qualities.
public enum HLSResourceGrouping {
    private final class ManifestBox {
        let manifest: HLSManifest
        init(_ manifest: HLSManifest) { self.manifest = manifest }
    }
    private static let manifestCache = NSCache<NSString, ManifestBox>()

    private static func cachedParse(text: String, baseURL: URL) -> HLSManifest? {
        let key = "\(baseURL.absoluteString)|\(text.hashValue)" as NSString
        if let cached = manifestCache.object(forKey: key) {
            return cached.manifest
        }
        guard let manifest = tryLogged({ try HLSManifestParser.parse(text, baseURL: baseURL) }) else { return nil }
        manifestCache.setObject(ManifestBox(manifest), forKey: key)
        return manifest
    }

    public static func urlWithoutQuery(_ url: URL) -> String {
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: true) {
            components.query = nil
            components.fragment = nil
            return components.url?.absoluteString.lowercased() ?? url.absoluteString.lowercased()
        }
        return url.absoluteString.lowercased()
    }

    public static func variantURLs(in resources: [WebpageResource]) -> Set<String> {
        var urls = Set<String>()
        // 1. URLs from master manifest texts (variants + renditions)
        for manifest in masterManifests(in: resources) {
            for variant in manifest.variants {
                urls.insert(variant.uri.absoluteString)
                urls.insert(variant.uri.absoluteString.lowercased())
                urls.insert(urlWithoutQuery(variant.uri))
            }
            for rendition in manifest.renditions {
                if let rURI = rendition.uri {
                    urls.insert(rURI.absoluteString)
                    urls.insert(rURI.absoluteString.lowercased())
                    urls.insert(urlWithoutQuery(rURI))
                }
            }
        }
        // 2. URLs from already expanded variants in resources
        for res in resources {
            if let exact = res.hlsVariantPreferences?.exactURI {
                urls.insert(exact.absoluteString)
                urls.insert(exact.absoluteString.lowercased())
                urls.insert(urlWithoutQuery(exact))
            }
        }
        return urls
    }

    public static func isVariantOrRenditionURL(_ url: URL, matchingVariantURLs known: Set<String>) -> Bool {
        let exact = url.absoluteString
        let lower = exact.lowercased()
        let noQuery = urlWithoutQuery(url)
        return known.contains(exact) || known.contains(lower) || known.contains(noQuery)
    }

    public static func isVariantOrRenditionURL(_ url: URL, in resources: [WebpageResource]) -> Bool {
        isVariantOrRenditionURL(url, matchingVariantURLs: variantURLs(in: resources))
    }

    public static func qualitySummary(for resource: WebpageResource) -> String? {
        guard let text = resource.manifestText,
              let manifest = cachedParse(text: text, baseURL: resource.url),
              manifest.playlistType == .master else { return nil }
        let isLive = manifest.lifecycle == .live || manifest.lifecycle == .event || resource.isLive
        let deduplicated = HLSVariantSelector.deduplicate(manifest.variants)
        let variantsToSummarize: [HLSVariant] = {
            let primary = deduplicated.filter { !$0.isIFrameOnly }
            return primary.isEmpty ? deduplicated : primary
        }()
        var seenHeights = Set<Int>()
        var seenBadges = Set<String>()
        var qualityBadges: [String] = []

        if isLive {
            qualityBadges.append("LIVE")
        }

        let sorted = variantsToSummarize.sorted { lhs, rhs in
            let lRes = (lhs.resolution?.width ?? 0) * (lhs.resolution?.height ?? 0)
            let rRes = (rhs.resolution?.width ?? 0) * (rhs.resolution?.height ?? 0)
            if lRes != rRes { return lRes < rRes }
            return lhs.bandwidth < rhs.bandwidth
        }

        for variant in sorted {
            if let h = variant.resolution?.height {
                if seenHeights.insert(h).inserted {
                    let badge = variant.isIFrameOnly ? "\(h)p (I-Frame)" : "\(h)p"
                    qualityBadges.append(badge)
                }
            } else {
                let baseBadge = StreamQualityOption.resolutionQualityLabel(
                    height: nil,
                    bandwidth: Int64(variant.bandwidth),
                    uri: variant.uri
                )
                let badge = variant.isIFrameOnly ? "\(baseBadge) (I-Frame)" : baseBadge
                if seenBadges.insert(badge).inserted {
                    qualityBadges.append(badge)
                }
            }
        }
        return qualityBadges.isEmpty ? nil : qualityBadges.joined(separator: " · ")
    }

    /// Extracts rich metadata for every variant in a master playlist.
    public static func extractVariantStreamItems(for resource: WebpageResource) -> [HLSVariantStreamItem] {
        guard let text = resource.manifestText,
              let manifest = cachedParse(text: text, baseURL: resource.url),
              manifest.playlistType == .master,
              !manifest.variants.isEmpty else { return [] }

        let isLive = manifest.lifecycle == .live || manifest.lifecycle == .event || resource.isLive

        let hasMasterSubtitles = manifest.renditions.contains {
            $0.type.uppercased() == "SUBTITLES" || $0.type.uppercased() == "CLOSED-CAPTIONS"
        }

        let sorted = manifest.variants.sorted { lhs, rhs in
            if lhs.isIFrameOnly != rhs.isIFrameOnly {
                return !lhs.isIFrameOnly && rhs.isIFrameOnly
            }
            let lhsBandwidth = lhs.averageBandwidth ?? lhs.bandwidth
            let rhsBandwidth = rhs.averageBandwidth ?? rhs.bandwidth
            if lhsBandwidth != rhsBandwidth { return lhsBandwidth > rhsBandwidth }
            let lhsPixels = (lhs.resolution?.width ?? 0) * (lhs.resolution?.height ?? 0)
            let rhsPixels = (rhs.resolution?.width ?? 0) * (rhs.resolution?.height ?? 0)
            if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
            return lhs.uri.absoluteString < rhs.uri.absoluteString
        }
        let deduplicated = HLSVariantSelector.deduplicate(sorted)

        return deduplicated.map { variant in
            let height = variant.resolution?.height
            let baseLabel = StreamQualityOption.resolutionQualityLabel(
                height: height,
                bandwidth: Int64(variant.bandwidth),
                uri: variant.uri
            )
            let qualityLabel = variant.isIFrameOnly ? "\(baseLabel) (I-Frame)" : baseLabel
            let resText = variant.resolution.map { "\($0.width)x\($0.height)" }
            let bwText = formatBandwidth(variant.bandwidth)
            let hasSub = variant.subtitlesGroup != nil || hasMasterSubtitles

            let hasAud: Bool
            let audioText: String?
            if variant.isIFrameOnly {
                hasAud = false
                audioText = nil
            } else {
                let selectedAudio = HLSVariantSelector.selectAudioRendition(for: variant, master: manifest)
                let muxedInCodecs = isAudioInCodecs(variant.codecs)
                let legacyMuxed = (variant.codecs == nil && variant.audioGroup == nil)
                let hasInStreamAudioRendition = (variant.codecs == nil) && manifest.renditions.contains {
                    $0.type.uppercased() == "AUDIO" && $0.groupID == variant.audioGroup && $0.uri == nil
                }
                hasAud = (selectedAudio != nil) || muxedInCodecs || legacyMuxed || hasInStreamAudioRendition
                audioText = {
                    if !hasAud { return nil }
                    if let audioName = selectedAudio?.name, !audioName.isEmpty {
                        return audioName
                    }
                    return "Audio"
                }()
            }

            let vCodec = extractVideoCodecName(variant.codecs)
            let uriHash = String(EngineSHA256.hash(data: Data(variant.uri.absoluteString.utf8)).prefix(8))
            let iframePrefix = variant.isIFrameOnly ? "iframe-" : ""
            let id = "\(resource.id)-variant-\(iframePrefix)\(variant.bandwidth)-\(height ?? 0)-\(uriHash)"

            return HLSVariantStreamItem(
                id: id,
                masterURL: resource.url,
                variantURL: variant.uri,
                bandwidth: variant.bandwidth,
                resolution: variant.resolution,
                qualityLabel: qualityLabel,
                resolutionText: resText,
                bitrateText: bwText,
                hasAudio: hasAud,
                audioText: audioText,
                hasSubtitles: hasSub,
                subtitleText: hasSub ? "Subtitles" : nil,
                codecs: variant.codecs,
                videoCodec: vCodec,
                estimatedSizeBytes: isLive ? nil : nil,
                estimatedSizeText: isLive ? "Live Broadcast" : nil,
                isLive: isLive,
                isIFrameOnly: variant.isIFrameOnly,
                isLowLatency: manifest.isLowLatency
            )
        }
    }

    /// Converts an HLS master resource into individual selectable video items in the grabber list.
    public static func extractVariantResources(
        from masterResource: WebpageResource,
        includeIFrameVariants: Bool = false
    ) -> [WebpageResource] {
        let items = extractVariantStreamItems(for: masterResource)
        guard !items.isEmpty else {
            if let text = masterResource.manifestText,
               let manifest = cachedParse(text: text, baseURL: masterResource.url),
               (manifest.lifecycle == .live || manifest.lifecycle == .event || masterResource.isLive) {
                let liveTitle = masterResource.title.hasPrefix("[LIVE]") ? masterResource.title : "[LIVE] \(masterResource.title)"
                let liveResource = WebpageResource(
                    id: masterResource.id,
                    url: masterResource.url,
                    title: liveTitle,
                    suggestedFilename: masterResource.suggestedFilename,
                    resourceType: masterResource.resourceType,
                    mimeType: masterResource.mimeType,
                    estimatedSize: nil,
                    isSupported: false,
                    unsupportedReason: "Live stream recording required; VOD download unsupported for live/event manifests",
                    requestContext: masterResource.requestContext,
                    manifestText: masterResource.manifestText,
                    hlsVariantPreferences: masterResource.hlsVariantPreferences,
                    dashVideoRepresentationID: masterResource.dashVideoRepresentationID,
                    dashAudioRepresentationID: masterResource.dashAudioRepresentationID,
                    isDRMProtected: masterResource.isDRMProtected,
                    drmProtectionType: masterResource.drmProtectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: true
                )
                return [liveResource]
            }
            return [masterResource]
        }

        let hasPrimary = items.contains { !$0.isIFrameOnly }
        var seenFilenames = Set<String>()
        var result: [WebpageResource] = []

        for item in items {
            let isLive = item.isLive || masterResource.isLive
            let baseFilename = (masterResource.suggestedFilename as NSString).deletingPathExtension
            let safeQualityLabel = item.qualityLabel
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: "(", with: "")
                .replacingOccurrences(of: ")", with: "")

            let preferences = HLSVariantSelectionPreferences(
                maximumBandwidth: item.bandwidth,
                maximumWidth: item.resolution?.width,
                maximumHeight: item.resolution?.height,
                exactURI: item.variantURL
            )

            if item.isIFrameOnly {
                if hasPrimary && !includeIFrameVariants {
                    continue
                }
                let thumbFilename = "\(baseFilename)-\(safeQualityLabel)-thumbnails.m3u8"
                let thumbTitle = "\(isLive ? "[LIVE] " : "")HLS \(item.qualityLabel) (Thumbnails/Seek)"
                let res = WebpageResource(
                    id: item.id,
                    url: masterResource.url,
                    title: thumbTitle,
                    suggestedFilename: thumbFilename,
                    resourceType: .other,
                    mimeType: masterResource.mimeType ?? "application/vnd.apple.mpegurl",
                    estimatedSize: isLive ? nil : item.estimatedSizeBytes,
                    isSupported: false,
                    unsupportedReason: "I-frame-only trick-play streams are for seek thumbnails and cannot be downloaded as a complete video.",
                    requestContext: masterResource.requestContext,
                    manifestText: masterResource.manifestText,
                    hlsVariantPreferences: preferences,
                    dashVideoRepresentationID: masterResource.dashVideoRepresentationID,
                    dashAudioRepresentationID: masterResource.dashAudioRepresentationID,
                    isDRMProtected: masterResource.isDRMProtected,
                    drmProtectionType: masterResource.drmProtectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: isLive
                )
                result.append(res)
            } else {
                var filename = "\(baseFilename)-\(safeQualityLabel).mp4"
                let livePrefix = isLive ? "[LIVE] " : ""
                var title = "\(livePrefix)HLS \(item.qualityLabel)"
                if seenFilenames.contains(filename.lowercased()) {
                    let disambiguator = item.bitrateText.replacingOccurrences(of: " ", with: "")
                    filename = "\(baseFilename)-\(safeQualityLabel)-\(disambiguator).mp4"
                    title = "\(livePrefix)HLS \(item.qualityLabel) (\(item.bitrateText))"
                }
                seenFilenames.insert(filename.lowercased())

                let isSupported = !isLive
                let unsupportedReason = isLive ? "Live stream recording required; VOD download unsupported for live/event manifests" : nil

                let res = WebpageResource(
                    id: item.id,
                    url: masterResource.url, // Points to master manifest so orchestrator plans with variant preferences
                    title: title,
                    suggestedFilename: filename,
                    resourceType: .video,
                    mimeType: masterResource.mimeType ?? "application/vnd.apple.mpegurl",
                    estimatedSize: isLive ? nil : item.estimatedSizeBytes,
                    isSupported: isSupported,
                    unsupportedReason: unsupportedReason,
                    requestContext: masterResource.requestContext,
                    manifestText: masterResource.manifestText,
                    hlsVariantPreferences: preferences,
                    isDRMProtected: masterResource.isDRMProtected,
                    drmProtectionType: masterResource.drmProtectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: isLive
                )
                result.append(res)
            }
        }
        return result
    }

    public static func formatBandwidth(_ bandwidth: Int) -> String {
        if bandwidth >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bandwidth) / 1_000_000.0)
        } else {
            return "\(bandwidth / 1_000) Kbps"
        }
    }

    public static func formatBandwidthAsQuality(_ bandwidth: Int) -> String {
        formatBandwidth(bandwidth)
    }

    public static func isAudioInCodecs(_ codecs: String?) -> Bool {
        HLSVariantSelector.isAudioInCodecs(codecs)
    }

    public static func extractVideoCodecName(_ codecs: String?) -> String? {
        guard let codecs = codecs?.lowercased() else { return nil }
        if codecs.contains("avc1") || codecs.contains("h264") { return "H.264" }
        if codecs.contains("hvc1") || codecs.contains("hev1") || codecs.contains("h265") { return "HEVC" }
        if codecs.contains("av01") { return "AV1" }
        if codecs.contains("vp9") { return "VP9" }
        return nil
    }

    private static func masterManifests(in resources: [WebpageResource]) -> [HLSManifest] {
        resources.compactMap { resource in
            guard let text = resource.manifestText,
                  let manifest = cachedParse(text: text, baseURL: resource.url),
                  manifest.playlistType == .master else { return nil }
            return manifest
        }
    }
}
