import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Asynchronously inspects HLS and DASH streaming master manifests, caching the results
/// and expanding master manifests into individual selectable video and audio quality resources
/// directly within the browser's Find Resources (Media Grabber) catalog.
public actor StreamManifestResourceExpander {

    public let maxConcurrentProbes: Int
    private var activeProbeCount: Int = 0

    private struct PendingSlot: Sendable {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var pendingSlots: [PendingSlot] = []

    public init(maxConcurrentProbes: Int = 3) {
        self.maxConcurrentProbes = max(1, maxConcurrentProbes)
    }

    public var currentActiveProbeCount: Int {
        activeProbeCount
    }

    public var currentPendingProbeCount: Int {
        pendingSlots.count
    }

    public var currentInFlightCount: Int {
        inFlight.count
    }

    public func isInFlight(for key: String) -> Bool {
        inFlight[key] != nil
    }

    public func hasInFlightTasks(for tabID: UUID) -> Bool {
        !(tabInFlightKeys[tabID]?.isEmpty ?? true)
    }

    public struct ExpansionResult: Sendable {
        public let masterURL: URL
        public let manifestText: String
        public let options: [StreamQualityOption]
        public let variants: [WebpageResource]
        public let variantStreamItems: [HLSVariantStreamItem]
        public let isExpanded: Bool
        public let cachedAt: Date
        public let expirationDate: Date?

        public func isExpired(now: Date = Date(), maxTTL: TimeInterval = 300) -> Bool {
            if let exp = expirationDate, now >= exp {
                return true
            }
            return now.timeIntervalSince(cachedAt) > maxTTL
        }

        public init(
            masterURL: URL,
            manifestText: String,
            options: [StreamQualityOption],
            variants: [WebpageResource],
            variantStreamItems: [HLSVariantStreamItem],
            isExpanded: Bool,
            cachedAt: Date = Date(),
            expirationDate: Date? = nil
        ) {
            self.masterURL = masterURL
            self.manifestText = manifestText
            self.options = options
            self.variants = variants
            self.variantStreamItems = variantStreamItems
            self.isExpanded = isExpanded
            self.cachedAt = cachedAt
            if let expirationDate = expirationDate {
                self.expirationDate = expirationDate
            } else {
                let masterExp = DirectMediaTransferPlanner.urlExpirationDate(masterURL)
                let variantExpirations = variants.compactMap { $0.expirationDate }
                let earliestVariant = variantExpirations.min()
                switch (masterExp, earliestVariant) {
                case let (m?, v?): self.expirationDate = min(m, v)
                case let (m?, nil): self.expirationDate = m
                case let (nil, v?): self.expirationDate = v
                case (nil, nil): self.expirationDate = nil
                }
            }
        }
    }

    /// In-memory cache of expansion results keyed by normalized manifest URL and browser context fingerprint.
    private var cache: [String: ExpansionResult] = [:]

    /// In-flight expansion tasks keyed by normalized manifest URL and browser context fingerprint
    /// to avoid duplicate concurrent network fetches while isolating different contexts.
    private var inFlight: [String: Task<ExpansionResult, Never>] = [:]

    /// Tracks manifest keys associated with each tabID for coordinated navigation/tab closure cancellation.
    private var tabInFlightKeys: [UUID: Set<String>] = [:]

    /// Tracks which tabIDs are currently observing/awaiting a given manifest key.
    private var keyTabOwners: [String: Set<UUID>] = [:]

    private func acquireProbeSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeProbeCount < maxConcurrentProbes {
            activeProbeCount += 1
            return true
        }
        let slotID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    pendingSlots.append(PendingSlot(id: slotID, continuation: continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelPendingSlot(slotID)
            }
        }
    }

    private func cancelPendingSlot(_ id: UUID) {
        if let idx = pendingSlots.firstIndex(where: { $0.id == id }) {
            let slot = pendingSlots.remove(at: idx)
            slot.continuation.resume(returning: false)
        }
    }

    private func releaseProbeSlot() {
        while !pendingSlots.isEmpty {
            let next = pendingSlots.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeProbeCount = max(0, activeProbeCount - 1)
    }

    private func removeTabKey(key: String, tabID: UUID) {
        tabInFlightKeys[tabID]?.remove(key)
        if tabInFlightKeys[tabID]?.isEmpty ?? false {
            tabInFlightKeys.removeValue(forKey: tabID)
        }
        keyTabOwners[key]?.remove(tabID)
        if keyTabOwners[key]?.isEmpty ?? false {
            keyTabOwners.removeValue(forKey: key)
        }
    }

    private func handleCallerCancelled(key: String, tabID: UUID?) {
        if let tabID {
            removeTabKey(key: key, tabID: tabID)
            if keyTabOwners[key]?.isEmpty ?? true {
                if let task = inFlight.removeValue(forKey: key) {
                    task.cancel()
                }
            }
        } else {
            if keyTabOwners[key]?.isEmpty ?? true {
                if let task = inFlight.removeValue(forKey: key) {
                    task.cancel()
                }
            }
        }
    }

    /// Cancels all in-flight expansion and probe tasks associated with the given tab.
    public func cancelInFlight(for tabID: UUID) {
        guard let keys = tabInFlightKeys.removeValue(forKey: tabID) else { return }
        for key in keys {
            keyTabOwners[key]?.remove(tabID)
            if keyTabOwners[key]?.isEmpty ?? true {
                keyTabOwners.removeValue(forKey: key)
                if let task = inFlight.removeValue(forKey: key) {
                    task.cancel()
                }
            }
        }
    }

    /// Clears the expansion cache and cancels all active in-flight expansion tasks.
    public func clearCache(
        for url: URL? = nil,
        requestContext: BrowserRequestContext? = nil
    ) {
        if let url = url {
            let key = BrowserRequestContext.manifestCacheKey(for: url, requestContext: requestContext)
            cache.removeValue(forKey: key)
            if let task = inFlight.removeValue(forKey: key) {
                task.cancel()
            }
            keyTabOwners.removeValue(forKey: key)
            for (tabID, var keys) in tabInFlightKeys {
                keys.remove(key)
                tabInFlightKeys[tabID] = keys.isEmpty ? nil : keys
            }
            if requestContext == nil {
                let bare = BrowserRequestContext.canonicalURLString(for: url)
                cache.removeValue(forKey: bare)
                if let task = inFlight.removeValue(forKey: bare) {
                    task.cancel()
                }
                keyTabOwners.removeValue(forKey: bare)
                for (tabID, var keys) in tabInFlightKeys {
                    keys.remove(bare)
                    tabInFlightKeys[tabID] = keys.isEmpty ? nil : keys
                }
            }
        } else {
            for task in inFlight.values {
                task.cancel()
            }
            cache.removeAll()
            inFlight.removeAll()
            tabInFlightKeys.removeAll()
            keyTabOwners.removeAll()
            for slot in pendingSlots {
                slot.continuation.resume(returning: false)
            }
            pendingSlots.removeAll()
            activeProbeCount = 0
        }
    }

    /// Retrieves cached variant stream item metadata by variant resource ID.
    public func variantItem(for resourceID: String) -> HLSVariantStreamItem? {
        for result in cache.values {
            if !result.isExpired(), let match = result.variantStreamItems.first(where: { $0.id == resourceID }) {
                return match
            }
        }
        return nil
    }

    /// Retrieves cached expansion result for a given manifest URL and optional browser context if available and unexpired.
    public func cachedResult(
        for url: URL,
        requestContext: BrowserRequestContext? = nil
    ) -> ExpansionResult? {
        let key = BrowserRequestContext.manifestCacheKey(for: url, requestContext: requestContext)
        if let direct = cache[key] {
            if direct.isExpired() || DirectMediaTransferPlanner.isURLExpired(url) {
                cache.removeValue(forKey: key)
                return nil
            }
            return direct
        }
        if requestContext == nil {
            let bareKey = BrowserRequestContext.canonicalURLString(for: url)
            if let bare = cache[bareKey] {
                if bare.isExpired() || DirectMediaTransferPlanner.isURLExpired(url) {
                    cache.removeValue(forKey: bareKey)
                    return nil
                }
                return bare
            }
        }
        return nil
    }

    public static func emptyResult(for url: URL) -> ExpansionResult {
        ExpansionResult(
            masterURL: url,
            manifestText: "",
            options: [],
            variants: [],
            variantStreamItems: [],
            isExpanded: false
        )
    }

    /// Asynchronously expands a master manifest resource into individual quality variants.
    /// If the manifest is already cached for the given browser context and unexpired, results return immediately without network latency.
    public func expand(
        manifestResource: WebpageResource,
        tabID: UUID? = nil,
        session: URLSession = .shared,
        pageTitle: String? = nil
    ) async -> [WebpageResource] {
        let key = BrowserRequestContext.manifestCacheKey(
            for: manifestResource.url,
            requestContext: manifestResource.requestContext
        )

        if let existing = cache[key] {
            if existing.isExpired() || manifestResource.isExpired() {
                cache.removeValue(forKey: key)
            } else {
                return existing.variants
            }
        }

        if let pending = inFlight[key] {
            if let tabID {
                tabInFlightKeys[tabID, default: []].insert(key)
                keyTabOwners[key, default: []].insert(tabID)
            }
            return await withTaskCancellationHandler {
                let result = await pending.value
                if let tabID {
                    self.removeTabKey(key: key, tabID: tabID)
                }
                return result.variants
            } onCancel: {
                Task {
                    await self.handleCallerCancelled(key: key, tabID: tabID)
                }
            }
        }

        if let tabID {
            tabInFlightKeys[tabID, default: []].insert(key)
            keyTabOwners[key, default: []].insert(tabID)
        }

        let task = Task<ExpansionResult, Never> {
            await self.performExpansion(manifestResource: manifestResource, session: session, pageTitle: pageTitle)
        }
        inFlight[key] = task

        return await withTaskCancellationHandler {
            let result = await task.value
            inFlight.removeValue(forKey: key)
            if let tabID {
                self.removeTabKey(key: key, tabID: tabID)
            }
            if !result.isExpired() && !Task.isCancelled && !result.variants.isEmpty {
                cache[key] = result
            }
            return result.variants
        } onCancel: {
            Task {
                await self.handleCallerCancelled(key: key, tabID: tabID)
            }
        }
    }

    private func performExpansion(
        manifestResource: WebpageResource,
        session: URLSession,
        pageTitle: String? = nil
    ) async -> ExpansionResult {
        if Task.isCancelled {
            return Self.emptyResult(for: manifestResource.url)
        }

        guard await acquireProbeSlot() else {
            return Self.emptyResult(for: manifestResource.url)
        }
        defer {
            releaseProbeSlot()
        }

        if Task.isCancelled {
            return Self.emptyResult(for: manifestResource.url)
        }

        let url = manifestResource.url
        var effectiveText = manifestResource.manifestText ?? ""

        // If manifest text was not captured during interception, load it using origin request context
        if effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let loaded = await tryLoggedAsync({ try await StreamQualityInspector.loadManifestText(
                from: url,
                requestContext: manifestResource.requestContext,
                session: session
            ) }) {
                if Task.isCancelled {
                    return Self.emptyResult(for: url)
                }
                effectiveText = loaded
            }
        }

        if Task.isCancelled {
            return Self.emptyResult(for: url)
        }

        do {
            let options = try await StreamQualityInspector.inspect(
                manifestText: effectiveText,
                url: url,
                mimeType: manifestResource.mimeType,
                requestContext: manifestResource.requestContext,
                session: session
            )

            if Task.isCancelled {
                return Self.emptyResult(for: url)
            }

            // If only 1 option was returned and it's a default/generic media fallback,
            // check if this is an HLS media playlist containing #EXT-X-TARGETDURATION
            if options.isEmpty || (options.count == 1 && (options[0].id.hasPrefix("default-") || (options[0].resolution == nil && options[0].hlsVariant == nil))) {
                let isMediaPlaylist = effectiveText.contains("#EXT-X-TARGETDURATION")
                let isLive = options.first?.isLive ?? (manifestResource.isLive || (isMediaPlaylist && !effectiveText.contains("#EXT-X-ENDLIST")))
                let isIFrameOnly = options.first?.isIFrameOnly ?? effectiveText.contains("#EXT-X-I-FRAMES-ONLY")

                if isIFrameOnly {
                    let baseStem: String = {
                        let raw = (manifestResource.suggestedFilename as NSString).deletingPathExtension
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? "video" : trimmed
                    }()
                    let thumbFilename = "\(baseStem)-IFRAME-thumbnails.m3u8"
                    let thumbTitle = "\(isLive ? "[LIVE] " : "")HLS IFRAME (Thumbnails/Seek)"
                    let thumbResource = WebpageResource(
                        id: manifestResource.id,
                        url: manifestResource.url,
                        title: thumbTitle,
                        suggestedFilename: thumbFilename,
                        resourceType: .other,
                        mimeType: manifestResource.mimeType ?? "application/vnd.apple.mpegurl",
                        estimatedSize: nil,
                        isSupported: false,
                        unsupportedReason: "I-frame-only trick-play streams are for seek thumbnails and cannot be downloaded as a complete video.",
                        requestContext: manifestResource.requestContext,
                        manifestText: effectiveText.isEmpty ? manifestResource.manifestText : effectiveText,
                        hlsVariantPreferences: manifestResource.hlsVariantPreferences,
                        dashVideoRepresentationID: manifestResource.dashVideoRepresentationID,
                        dashAudioRepresentationID: manifestResource.dashAudioRepresentationID,
                        dashTextRepresentationID: manifestResource.dashTextRepresentationID,
                        isDRMProtected: false,
                        drmProtectionType: nil,
                        discoveredAt: manifestResource.discoveredAt,
                        isLive: isLive
                    )
                    return ExpansionResult(
                        masterURL: url,
                        manifestText: effectiveText,
                        options: options,
                        variants: [thumbResource],
                        variantStreamItems: [],
                        isExpanded: false
                    )
                }

                let baseStem = Self.meaningfulBaseStem(for: manifestResource, pageTitle: pageTitle)
                let fallbackExt = manifestResource.url.pathExtension.isEmpty ? "m3u8" : manifestResource.url.pathExtension
                let resolvedFilename = "\(baseStem).\(fallbackExt)"
                let updatedTitle: String
                if isLive {
                    let base = manifestResource.title.isEmpty || Self.isOpaqueOrCodeStem((manifestResource.title as NSString).deletingPathExtension)
                        ? baseStem.replacingOccurrences(of: "_", with: " ")
                        : manifestResource.title
                    let cleanedBase = base.hasPrefix("[LIVE]") ? base : "[LIVE] \(base)"
                    if isMediaPlaylist && !cleanedBase.contains("Media Playlist") {
                        updatedTitle = "\(cleanedBase) (Media Playlist)"
                    } else {
                        updatedTitle = cleanedBase
                    }
                } else if isMediaPlaylist && !manifestResource.title.contains("Media Playlist") {
                    let base = manifestResource.title.isEmpty || Self.isOpaqueOrCodeStem((manifestResource.title as NSString).deletingPathExtension)
                        ? baseStem.replacingOccurrences(of: "_", with: " ")
                        : manifestResource.title
                    updatedTitle = "\(base) (Media Playlist)"
                } else {
                    updatedTitle = manifestResource.title
                }

                let drmEval = StreamDRMDetector.evaluate(manifestText: effectiveText, url: manifestResource.url)
                let mediaDRM = manifestResource.isDRMProtected || drmEval.isProtected
                let drmType = manifestResource.drmProtectionType ?? (mediaDRM ? drmEval.protectionType : nil)
                let isSupported = !isLive && !mediaDRM
                let unsupportedReason: String? = {
                    if mediaDRM {
                        return manifestResource.unsupportedReason ?? (drmType != nil ? "This media stream is encrypted with Digital Rights Management (\(drmType!)) and cannot be downloaded" : "DRM protected stream")
                    }
                    if isLive {
                        return "Live stream recording required; VOD download unsupported for live/event manifests"
                    }
                    return nil
                }()

                let mediaResource = WebpageResource(
                    id: manifestResource.id,
                    url: manifestResource.url,
                    title: updatedTitle,
                    suggestedFilename: resolvedFilename,
                    resourceType: manifestResource.resourceType,
                    mimeType: manifestResource.mimeType,
                    estimatedSize: isLive ? nil : manifestResource.estimatedSize,
                    isSupported: isSupported,
                    unsupportedReason: unsupportedReason,
                    requestContext: manifestResource.requestContext,
                    manifestText: effectiveText.isEmpty ? manifestResource.manifestText : effectiveText,
                    hlsVariantPreferences: manifestResource.hlsVariantPreferences,
                    dashVideoRepresentationID: manifestResource.dashVideoRepresentationID,
                    dashAudioRepresentationID: manifestResource.dashAudioRepresentationID,
                    dashTextRepresentationID: manifestResource.dashTextRepresentationID,
                    isDRMProtected: mediaDRM,
                    drmProtectionType: drmType,
                    discoveredAt: manifestResource.discoveredAt,
                    isLive: isLive
                )

                return ExpansionResult(
                    masterURL: url,
                    manifestText: effectiveText,
                    options: options,
                    variants: [mediaResource],
                    variantStreamItems: [],
                    isExpanded: false
                )
            }

            let (variants, items) = Self.buildVariants(
                from: options,
                masterResource: manifestResource,
                manifestText: effectiveText,
                pageTitle: pageTitle
            )

            return ExpansionResult(
                masterURL: url,
                manifestText: effectiveText,
                options: options,
                variants: variants,
                variantStreamItems: items,
                isExpanded: true
            )
        } catch {
            if Task.isCancelled {
                return Self.emptyResult(for: url)
            }
            // Graceful fallback on network or parsing error:
            // Attempt to parse existing text without child playlist if text was present
            if !effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let options = tryLogged({ try StreamQualityInspector.inspect(
                    manifestText: effectiveText,
                    url: url,
                    mimeType: manifestResource.mimeType,
                    durationSeconds: nil
                ) }), options.count > 1 {
                    if Task.isCancelled {
                        return Self.emptyResult(for: url)
                    }
                    let (variants, items) = Self.buildVariants(
                        from: options,
                        masterResource: manifestResource,
                        manifestText: effectiveText
                    )
                    return ExpansionResult(
                        masterURL: url,
                        manifestText: effectiveText,
                        options: options,
                        variants: variants,
                        variantStreamItems: items,
                        isExpanded: true
                    )
                }
            }

            let probeResource = WebpageResource(
                id: manifestResource.id,
                url: url,
                title: manifestResource.title,
                suggestedFilename: manifestResource.suggestedFilename,
                resourceType: manifestResource.resourceType,
                mimeType: manifestResource.mimeType,
                manifestText: effectiveText
            )
            if probeResource.isEmptyStreamingPlaylist {
                return ExpansionResult(
                    masterURL: url,
                    manifestText: effectiveText,
                    options: [],
                    variants: [],
                    variantStreamItems: [],
                    isExpanded: true
                )
            }

            return ExpansionResult(
                masterURL: url,
                manifestText: effectiveText,
                options: [],
                variants: [manifestResource],
                variantStreamItems: [],
                isExpanded: false
            )
        }
    }

    /// Derives a meaningful base filename stem for HLS/DASH streams, avoiding generic names like "stream", "master", or "index".
    public static func meaningfulBaseStem(
        for masterResource: WebpageResource,
        pageTitle: String? = nil
    ) -> String {
        let genericStems: Set<String> = [
            "", "stream", "video", "audio", "media", "master", "playlist",
            "index", "manifest", "chunklist", "prog_index", "hls", "dash", "download"
        ]
        let raw = (masterResource.suggestedFilename as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty, !genericStems.contains(raw.lowercased()), !isOpaqueOrCodeStem(raw) {
            return sanitizeFilenameStem(raw)
        }

        // Try original resource title if it is specific (not generic stream label, opaque code, or URL)
        let genericTitles: Set<String> = genericStems.union([
            "hls stream", "dash stream", "live stream", "streaming video",
            "video stream", "untitled", "new tab", "video",
            "hls master playlist", "dash manifest", "hls playlist",
            "master playlist", "hls video", "dash video", "hls media", "dash media"
        ])
        let rawTitle = (masterResource.title as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerTitle = rawTitle.lowercased()
        if !rawTitle.isEmpty,
           !genericTitles.contains(lowerTitle),
           !lowerTitle.hasPrefix("http://"),
           !lowerTitle.hasPrefix("https://") {
            let sanitizedTitle = sanitizeFilenameStem(rawTitle)
            if !sanitizedTitle.isEmpty, !genericStems.contains(sanitizedTitle.lowercased()), !isOpaqueOrCodeStem(sanitizedTitle) {
                return sanitizedTitle
            }
        }

        // Try meaningful parent path component from URL (e.g. .../big_buck_bunny/master.m3u8)
        let pathComponents = masterResource.url.pathComponents.dropFirst().dropLast().reversed()
        let ignoredSegments: Set<String> = [
            "hls", "dash", "v1", "v2", "v3", "stream", "streams", "media", "video",
            "videos", "cdn", "api", "live", "vod", "manifest", "manifests", "playlist", "assets",
            "embed", "watch", "player", "play", "edge", "public", "content", "files",
            "videoplayback", "storage", "bucket"
        ]
        for segment in pathComponents {
            let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = clean.lowercased()
            if clean.count >= 4, !ignoredSegments.contains(lower), !isOpaqueOrCodeStem(clean) {
                return sanitizeFilenameStem(clean)
            }
        }

        // Fall back to webpage title (e.g. "Big Buck Bunny - Watch Online")
        if let title = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty,
           title.lowercased() != "new tab",
           title.lowercased() != "untitled",
           !title.lowercased().hasPrefix("http://"),
           !title.lowercased().hasPrefix("https://") {
            let trimmedTitle: String = {
                for sep in [" | ", " - ", " — ", " :: "] {
                    if let range = title.range(of: sep, options: .backwards),
                       title[..<range.lowerBound].count >= 4 {
                        let suffix = title[range.upperBound...].lowercased()
                        let isBoilerplateSuffix = suffix.contains("watch") || suffix.contains("online") ||
                            suffix.contains("free") || suffix.contains("stream") ||
                            suffix.contains("hd") || suffix.contains(".com") || suffix.contains(".gr") ||
                            suffix.contains(".org") || suffix.contains(".net") || sep == " | " || sep == " :: "
                        if isBoilerplateSuffix {
                            return String(title[..<range.lowerBound])
                        }
                    }
                }
                return title
            }()
            let sanitized = sanitizeFilenameStem(trimmedTitle)
            if !sanitized.isEmpty {
                return sanitized
            }
        }

        if let host = (masterResource.requestContext?.pageURL?.host ?? masterResource.url.host)?
            .trimmingCharacters(in: .whitespacesAndNewlines) {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let sanitizedHost = sanitizeFilenameStem(cleanHost)
            if !sanitizedHost.isEmpty {
                return sanitizedHost
            }
        }

        return "video"
    }

    private static func isOpaqueOrCodeStem(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if lower.range(of: #"^[0-9a-f\-_]+$"#, options: .regularExpression) != nil {
            return true
        }
        guard lower.range(of: #"[a-z]"#, options: .regularExpression) != nil else {
            return true
        }
        let hasWordSeparators = trimmed.contains(" ") || trimmed.contains("_") || trimmed.contains("-")
        if !hasWordSeparators {
            let hasDigits = lower.range(of: #"[0-9]"#, options: .regularExpression) != nil
            if hasDigits && trimmed.count >= 8 {
                return true
            }
            let vowelCount = lower.filter { "aeiou".contains($0) }.count
            if trimmed.count >= 8 && vowelCount == 0 {
                return true
            }
            if trimmed.count >= 16 && lower != trimmed && trimmed.uppercased() != trimmed {
                return true
            }
        } else {
            let genericWords: Set<String> = [
                "stream", "video", "audio", "media", "master", "playlist",
                "index", "manifest", "chunklist", "prog", "hls", "dash",
                "download", "live", "vod", "clip", "source", "embed", "player"
            ]
            let segments = lower.components(separatedBy: CharacterSet(charactersIn: "_- "))
                .filter { !$0.isEmpty }
            if !segments.isEmpty && segments.allSatisfy({ seg in
                genericWords.contains(seg) ||
                seg.count <= 3 ||
                seg.range(of: #"^[0-9a-f]+$"#, options: .regularExpression) != nil ||
                seg.range(of: #"^(v|seg|chunk|frag|part|vid|stream|hls|dash|media|tok|key|sig)[0-9a-f]*$"#, options: .regularExpression) != nil ||
                (seg.range(of: #"[0-9]"#, options: .regularExpression) != nil && seg.count >= 5 && seg.range(of: #"^[a-z0-9]+$"#, options: .regularExpression) != nil)
            }) {
                return true
            }
        }
        return false
    }

    private static func sanitizeFilenameStem(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r\t")
        let parts = raw.components(separatedBy: invalid)
        let joined = parts.joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: "_", options: .regularExpression)
            .replacingOccurrences(of: #"_+"#, with: "_", options: .regularExpression)
        if joined.count > 160 {
            return String(joined.prefix(160)).trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        }
        return joined
    }

    /// Converts parsed stream quality options into individual `WebpageResource` candidates
    /// and associated `HLSVariantStreamItem` presentation models.
    public static func buildVariants(
        from options: [StreamQualityOption],
        masterResource: WebpageResource,
        manifestText: String?,
        durationSeconds: Double? = nil,
        includeIFrameVariants: Bool = false,
        pageTitle: String? = nil
    ) -> (variants: [WebpageResource], items: [HLSVariantStreamItem]) {
        let effectiveDuration = durationSeconds ?? masterResource.duration
        let baseStem = meaningfulBaseStem(for: masterResource, pageTitle: pageTitle)

        let effectiveText = manifestText ?? masterResource.manifestText ?? ""
        var drmResult = StreamDRMDetector.evaluate(manifestText: effectiveText, url: masterResource.url)
        if !drmResult.isProtected {
            for option in options {
                let optDrm = StreamDRMDetector.evaluate(manifestText: "", url: option.uri)
                if optDrm.isProtected {
                    drmResult = optDrm
                    break
                }
            }
        }

        var variants: [WebpageResource] = []
        var items: [HLSVariantStreamItem] = []
        var seenFilenames = Set<String>()
        let hasPrimaryVideo = options.contains { $0.hasVideo && !$0.isIFrameOnly }

        for option in options {
            let isLive = option.isLive || masterResource.isLive
            let variantID = "\(masterResource.id)-variant-\(option.id)"
            let qualityLabel = option.qualityBadge
            let safeQualityLabel = qualityLabel
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: "(", with: "")
                .replacingOccurrences(of: ")", with: "")

            let resText = option.resolutionText ?? option.resolution.map { "\($0.width) × \($0.height)" }
            let bitrateText = option.bitrateText

            let sizeText: String = {
                if isLive {
                    return "Live Broadcast"
                } else if let bytes = option.estimatedSizeBytes {
                    return "~\(StreamQualityOption.formatByteSize(bytes))"
                } else if let text = option.estimatedSizeText, !text.isEmpty {
                    return text
                } else {
                    return "Size unavailable"
                }
            }()

            let preferences = HLSVariantSelectionPreferences(
                maximumBandwidth: Int(option.bandwidth),
                maximumWidth: option.resolution?.width,
                maximumHeight: option.resolution?.height,
                exactURI: option.uri
            )

            let optionDrm = drmResult.isProtected ? drmResult : StreamDRMDetector.evaluate(manifestText: "", url: option.uri)

            let item = HLSVariantStreamItem(
                id: variantID,
                masterURL: masterResource.url,
                variantURL: option.uri,
                bandwidth: Int(option.bandwidth),
                resolution: option.resolution,
                qualityLabel: qualityLabel,
                resolutionText: resText,
                bitrateText: bitrateText,
                hasAudio: option.hasAudio,
                audioText: option.audioCodec ?? (option.hasAudio ? "Audio" : nil),
                hasSubtitles: option.hasSubtitles,
                subtitleText: option.subtitleText,
                codecs: option.codecs,
                videoCodec: option.videoCodec,
                estimatedSizeBytes: isLive ? nil : option.estimatedSizeBytes,
                estimatedSizeText: sizeText,
                isLive: isLive,
                isIFrameOnly: option.isIFrameOnly,
                isLowLatency: option.isLowLatency
            )
            items.append(item)

            if option.isIFrameOnly {
                // If primary full video variants exist, exclude trick-play I-frame variants from full download
                if hasPrimaryVideo && !includeIFrameVariants {
                    continue
                }

                // If retained or when only trick-play variants exist, provide through a distinct thumbnail/seek variant, not as a complete video
                let thumbFilename = "\(baseStem)-\(safeQualityLabel)-thumbnails.m3u8"
                let thumbTitle = "\(isLive ? "[LIVE] " : "")HLS \(qualityLabel) (Thumbnails/Seek)"
                let resource = WebpageResource(
                    id: variantID,
                    url: masterResource.url,
                    title: thumbTitle,
                    suggestedFilename: thumbFilename,
                    resourceType: .other,
                    mimeType: masterResource.mimeType ?? "application/vnd.apple.mpegurl",
                    estimatedSize: isLive ? nil : option.estimatedSizeBytes,
                    isSupported: false,
                    unsupportedReason: "I-frame-only trick-play streams are for seek thumbnails and cannot be downloaded as a complete video.",
                    requestContext: masterResource.requestContext,
                    manifestText: effectiveText,
                    hlsVariantPreferences: preferences,
                    dashVideoRepresentationID: option.dashVideoRepresentationID,
                    dashAudioRepresentationID: option.dashAudioRepresentationID,
                    dashTextRepresentationID: option.dashTextRepresentationID,
                    isDRMProtected: optionDrm.isProtected,
                    drmProtectionType: optionDrm.protectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: isLive,
                    resolutionText: resText,
                    duration: effectiveDuration,
                    codecs: option.codecs ?? option.videoCodec,
                    audioLanguage: option.audioCodec,
                    isAudioVideoSplit: option.hasVideo && !option.hasAudio
                )
                variants.append(resource)
            } else {
                let isSubtitle = option.hasSubtitles && !option.hasVideo && !option.hasAudio
                let manifestKind = option.manifestKind
                let kindPrefix = manifestKind == .dash ? "DASH" : "HLS"
                let fileExt = isSubtitle ? "vtt" : "mp4"

                var filename = "\(baseStem)-\(safeQualityLabel).\(fileExt)"
                if seenFilenames.contains(filename.lowercased()) {
                    let disambiguator = option.bitrateText.replacingOccurrences(of: " ", with: "")
                    filename = "\(baseStem)-\(safeQualityLabel)-\(disambiguator).\(fileExt)"
                }
                seenFilenames.insert(filename.lowercased())

                let title: String = {
                    let livePrefix = isLive ? "[LIVE] " : ""
                    if isSubtitle {
                        return "\(kindPrefix) \(option.label)"
                    } else if option.isAudioOnly {
                        return "\(livePrefix)\(kindPrefix) Audio (\(option.audioCodec ?? "AAC"))"
                    } else {
                        return "\(livePrefix)\(kindPrefix) \(qualityLabel)"
                    }
                }()

                let resourceType: WebpageResourceType = {
                    if isSubtitle {
                        return .other
                    } else if option.isAudioOnly {
                        return .audio
                    } else {
                        return .video
                    }
                }()

                let mimeType: String = {
                    if isSubtitle {
                        return "text/vtt"
                    }
                    return masterResource.mimeType ?? (manifestKind == .dash ? "application/dash+xml" : "application/vnd.apple.mpegurl")
                }()

                let isSupported = !optionDrm.isProtected && !isLive
                let unsupportedReason: String? = {
                    if optionDrm.isProtected {
                        return optionDrm.reason
                    }
                    if isLive {
                        return "Live stream recording required; VOD download unsupported for live/event manifests"
                    }
                    return nil
                }()

                let resource = WebpageResource(
                    id: variantID,
                    url: masterResource.url,
                    title: title,
                    suggestedFilename: filename,
                    resourceType: resourceType,
                    mimeType: mimeType,
                    estimatedSize: isLive ? nil : option.estimatedSizeBytes,
                    isSupported: isSupported,
                    unsupportedReason: unsupportedReason,
                    requestContext: masterResource.requestContext,
                    manifestText: effectiveText,
                    hlsVariantPreferences: preferences,
                    dashVideoRepresentationID: option.dashVideoRepresentationID,
                    dashAudioRepresentationID: option.dashAudioRepresentationID,
                    dashTextRepresentationID: option.dashTextRepresentationID,
                    isDRMProtected: optionDrm.isProtected,
                    drmProtectionType: optionDrm.protectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: isLive,
                    resolutionText: resText,
                    duration: effectiveDuration,
                    codecs: option.codecs ?? option.videoCodec,
                    audioLanguage: option.audioCodec,
                    isAudioVideoSplit: option.hasVideo && !option.hasAudio
                )
                variants.append(resource)
            }
        }

        return (variants, items)
    }

    /// Synchronously expands a manifest from known manifest text and optional duration.
    public static func expandSynchronously(
        masterResource: WebpageResource,
        manifestText: String,
        durationSeconds: Double? = nil,
        includeIFrameVariants: Bool = false,
        pageTitle: String? = nil
    ) -> (variants: [WebpageResource], items: [HLSVariantStreamItem]) {
        guard let options = tryLogged({ try StreamQualityInspector.inspect(
            manifestText: manifestText,
            url: masterResource.url,
            mimeType: masterResource.mimeType,
            durationSeconds: durationSeconds
        ) }), !options.isEmpty else {
            return ([masterResource], [])
        }

        if options.count == 1 && (options[0].id.hasPrefix("default-") || (options[0].resolution == nil && options[0].hlsVariant == nil)) {
            let singleOption = options[0]
            if singleOption.isIFrameOnly {
                let baseStem: String = {
                    let raw = (masterResource.suggestedFilename as NSString).deletingPathExtension
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "video" : trimmed
                }()
                let isLive = singleOption.isLive || masterResource.isLive
                let thumbFilename = "\(baseStem)-IFRAME-thumbnails.m3u8"
                let thumbTitle = "\(isLive ? "[LIVE] " : "")HLS IFRAME (Thumbnails/Seek)"
                let resource = WebpageResource(
                    id: masterResource.id,
                    url: masterResource.url,
                    title: thumbTitle,
                    suggestedFilename: thumbFilename,
                    resourceType: .other,
                    mimeType: masterResource.mimeType ?? "application/vnd.apple.mpegurl",
                    estimatedSize: nil,
                    isSupported: false,
                    unsupportedReason: "I-frame-only trick-play streams are for seek thumbnails and cannot be downloaded as a complete video.",
                    requestContext: masterResource.requestContext,
                    manifestText: manifestText,
                    hlsVariantPreferences: masterResource.hlsVariantPreferences,
                    dashVideoRepresentationID: masterResource.dashVideoRepresentationID,
                    dashAudioRepresentationID: masterResource.dashAudioRepresentationID,
                    dashTextRepresentationID: masterResource.dashTextRepresentationID,
                    isDRMProtected: masterResource.isDRMProtected,
                    drmProtectionType: masterResource.drmProtectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: isLive
                )
                return ([resource], [])
            }
            if singleOption.isLive || masterResource.isLive {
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
                    manifestText: manifestText,
                    hlsVariantPreferences: masterResource.hlsVariantPreferences,
                    dashVideoRepresentationID: masterResource.dashVideoRepresentationID,
                    dashAudioRepresentationID: masterResource.dashAudioRepresentationID,
                    dashTextRepresentationID: masterResource.dashTextRepresentationID,
                    isDRMProtected: masterResource.isDRMProtected,
                    drmProtectionType: masterResource.drmProtectionType,
                    discoveredAt: masterResource.discoveredAt,
                    isLive: true
                )
                return ([liveResource], [])
            }
            return ([masterResource], [])
        }

        return buildVariants(
            from: options,
            masterResource: masterResource,
            manifestText: manifestText,
            durationSeconds: durationSeconds,
            includeIFrameVariants: includeIFrameVariants,
            pageTitle: pageTitle
        )
    }
}
