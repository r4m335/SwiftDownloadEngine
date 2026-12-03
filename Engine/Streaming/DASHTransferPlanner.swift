import Foundation

public enum DASHMediaType: String, Sendable, Equatable {
    case video
    case audio
    case text
}

public enum DASHPlannedResourceKind: String, Sendable, Equatable {
    case initialization
    case mediaSegment
}

public struct DASHByteRange: Sendable, Equatable, Hashable {
    public let start: Int64
    public let end: Int64

    public init(start: Int64, end: Int64) {
        self.start = start
        self.end = end
    }

    public var length: Int64 {
        guard end >= start else { return 0 }
        let difference = end - start
        return difference == Int64.max ? Int64.max : difference + 1
    }
}

public struct DASHPlannedResource: Sendable, Equatable {
    public let order: Int
    public let mediaType: DASHMediaType
    public let kind: DASHPlannedResourceKind
    public let url: URL
    public let byteRange: DASHByteRange?
    public let segmentNumber: Int64?
    public let segmentTime: Int64?
    public let duration: Int64?
    public let timescale: Int64

    public init(
        order: Int,
        mediaType: DASHMediaType,
        kind: DASHPlannedResourceKind,
        url: URL,
        byteRange: DASHByteRange? = nil,
        segmentNumber: Int64? = nil,
        segmentTime: Int64? = nil,
        duration: Int64? = nil,
        timescale: Int64 = 1
    ) {
        self.order = order
        self.mediaType = mediaType
        self.kind = kind
        self.url = url
        self.byteRange = byteRange
        self.segmentNumber = segmentNumber
        self.segmentTime = segmentTime
        self.duration = duration
        self.timescale = timescale
    }
}

public struct DASHTransferPlanningLimits: Sendable, Equatable {
    public let maxPeriodDuration: Double
    public let maxSegmentsPerRepresentation: Int
    public let maxTotalSegments: Int
    public let maxExpandedURLLength: Int

    public init(
        maxPeriodDuration: Double = 24 * 60 * 60,
        maxSegmentsPerRepresentation: Int = 100_000,
        maxTotalSegments: Int = 200_000,
        maxExpandedURLLength: Int = 8_192
    ) {
        self.maxPeriodDuration = max(0.01, maxPeriodDuration)
        self.maxSegmentsPerRepresentation = max(1, maxSegmentsPerRepresentation)
        self.maxTotalSegments = max(1, maxTotalSegments)
        self.maxExpandedURLLength = max(128, maxExpandedURLLength)
    }

    public static let `default` = DASHTransferPlanningLimits()
}

public enum DASHVODTransferPlanError: Error, LocalizedError, Sendable, Equatable {
    case dynamicMPD
    case multiplePeriodsUnsupported
    case invalidPeriodDuration
    case periodDurationLimitExceeded
    case noSupportedRepresentation
    case representationNotFound
    case incompatibleMediaTypes
    case drmProtectedRepresentation
    case unsupportedSegmentAddressing
    case missingInitialization
    case malformedTemplate
    case unboundedTimeline
    case timelineExpansionLimitExceeded
    case invalidResourceURL
    case invalidByteRange
    case noMediaSegments

    public var errorDescription: String? {
        switch self {
        case .dynamicMPD:
            return "Dynamic DASH MPDs are not supported for finite VOD planning."
        case .multiplePeriodsUnsupported:
            return "This DASH planner supports one finite Period at a time."
        case .invalidPeriodDuration:
            return "DASH Period duration is missing or invalid for finite planning."
        case .periodDurationLimitExceeded:
            return "DASH Period duration exceeds the planning safety limit."
        case .noSupportedRepresentation:
            return "DASH MPD contains no supported audio or video representation."
        case .representationNotFound:
            return "The requested DASH representation was not found."
        case .incompatibleMediaTypes:
            return "The requested DASH representation is not compatible with its media track."
        case .drmProtectedRepresentation:
            return "DRM-protected DASH representations are not supported by this planner."
        case .unsupportedSegmentAddressing:
            return "DASH segment addressing is unsupported or incomplete."
        case .missingInitialization:
            return "DASH representation is missing its initialization segment."
        case .malformedTemplate:
            return "DASH segment template is malformed or requires unavailable attributes."
        case .unboundedTimeline:
            return "DASH segment timeline is unbounded and cannot produce a finite plan."
        case .timelineExpansionLimitExceeded:
            return "DASH segment expansion exceeds the planning safety limit."
        case .invalidResourceURL:
            return "DASH contains an invalid or unsupported transfer URL."
        case .invalidByteRange:
            return "DASH contains an invalid byte range."
        case .noMediaSegments:
            return "DASH representation contains no media segments."
        }
    }
}

public struct DASHRepresentationTransferPlan: Sendable, Equatable {
    public let mediaType: DASHMediaType
    public let adaptationSetID: String?
    public let representationID: String?
    public let bandwidth: Int64?
    public let codecs: String?
    public let resources: [DASHPlannedResource]
    public let estimatedSegmentCount: Int
    public let estimatedDurationSeconds: Double?
    public let estimatedTransferBytes: Int64?

    public init(
        mediaType: DASHMediaType,
        adaptationSetID: String?,
        representationID: String?,
        bandwidth: Int64?,
        codecs: String?,
        resources: [DASHPlannedResource],
        estimatedSegmentCount: Int,
        estimatedDurationSeconds: Double?,
        estimatedTransferBytes: Int64?
    ) {
        self.mediaType = mediaType
        self.adaptationSetID = adaptationSetID
        self.representationID = representationID
        self.bandwidth = bandwidth
        self.codecs = codecs
        self.resources = resources
        self.estimatedSegmentCount = estimatedSegmentCount
        self.estimatedDurationSeconds = estimatedDurationSeconds
        self.estimatedTransferBytes = estimatedTransferBytes
    }
}

public struct DASHVODTransferPlan: Sendable, Equatable {
    public let manifestURL: URL
    public let periodID: String?
    public let video: DASHRepresentationTransferPlan?
    public let audio: DASHRepresentationTransferPlan?
    public let text: DASHRepresentationTransferPlan?
    public let browserRequestContext: BrowserRequestContext?
    public let estimatedTransferBytes: Int64?

    public init(
        manifestURL: URL,
        periodID: String?,
        video: DASHRepresentationTransferPlan?,
        audio: DASHRepresentationTransferPlan?,
        text: DASHRepresentationTransferPlan? = nil,
        browserRequestContext: BrowserRequestContext? = nil,
        estimatedTransferBytes: Int64? = nil
    ) {
        self.manifestURL = manifestURL
        self.periodID = periodID
        self.video = video
        self.audio = audio
        self.text = text
        self.browserRequestContext = browserRequestContext
        self.estimatedTransferBytes = estimatedTransferBytes
    }

    public var resources: [DASHPlannedResource] {
        (video?.resources ?? []) + (audio?.resources ?? []) + (text?.resources ?? [])
    }

    public var estimatedSegmentCount: Int {
        (video?.estimatedSegmentCount ?? 0) + (audio?.estimatedSegmentCount ?? 0) + (text?.estimatedSegmentCount ?? 0)
    }

    /// Returns headers eligible for this resource. Sensitive credentials are stripped
    /// automatically when a resource is on another origin from the MPD,
    /// unless the target origin is present in the verified allowlist.
    public func requestHeaders(for resource: DASHPlannedResource) -> [String: String] {
        guard let browserRequestContext else { return [:] }
        let headers = browserRequestContext.effectiveHeaders(for: resource.url)
        return BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: manifestURL,
            to: resource.url,
            allowedOrigins: browserRequestContext.allowedCredentialOrigins
        )
    }
}

/// Creates a finite, single-Period DASH VOD plan without performing network or
/// download-state operations.
public enum DASHTransferPlanner {

    public static func makeVODPlan(
        from manifest: DASHManifest,
        videoRepresentationID: String? = nil,
        audioRepresentationID: String? = nil,
        textRepresentationID: String? = nil,
        isTextOnly: Bool = false,
        browserRequestContext: BrowserRequestContext? = nil,
        limits: DASHTransferPlanningLimits = .default,
        sidxDataByRepresentationID: [String: Data] = [:]
    ) throws -> DASHVODTransferPlan {
        guard manifest.presentationType == .staticPresentation else {
            throw DASHVODTransferPlanError.dynamicMPD
        }
        guard !manifest.periods.isEmpty else {
            throw DASHVODTransferPlanError.noSupportedRepresentation
        }

        let manifestURL = try validatedURL(manifest.url, against: manifest.url, limits: limits)
        let manifestBaseURL = try validatedURL(
            manifest.baseURL ?? manifestURL,
            against: manifestURL,
            limits: limits
        )

        let isTextOnlyPlan = isTextOnly && textRepresentationID != nil
        var totalSegments = 0
        var allVideoResources: [DASHPlannedResource] = []
        var allAudioResources: [DASHPlannedResource] = []
        var allTextResources: [DASHPlannedResource] = []
        var totalVideoDuration: Double = 0
        var totalAudioDuration: Double = 0
        var totalTextDuration: Double = 0

        if !isTextOnlyPlan, let reqVideo = videoRepresentationID {
            let exists = manifest.periods.contains { period in
                period.adaptationSets.contains { set in
                    inferredMediaType(set) == .video && set.representations.contains { $0.id == reqVideo }
                }
            }
            if !exists {
                throw DASHVODTransferPlanError.representationNotFound
            }
        }

        if !isTextOnlyPlan, let reqAudio = audioRepresentationID {
            let exists = manifest.periods.contains { period in
                period.adaptationSets.contains { set in
                    inferredMediaType(set) == .audio && set.representations.contains { $0.id == reqAudio }
                }
            }
            if !exists {
                throw DASHVODTransferPlanError.representationNotFound
            }
        }

        if let reqText = textRepresentationID {
            let exists = manifest.periods.contains { period in
                period.adaptationSets.contains { set in
                    inferredMediaType(set) == .text && set.representations.contains { $0.id == reqText }
                }
            }
            if !exists {
                throw DASHVODTransferPlanError.representationNotFound
            }
        }

        var selectedVideoRepID = videoRepresentationID
        var selectedAudioRepID = audioRepresentationID
        var selectedTextRepID = textRepresentationID
        var firstVideoAdaptationSetID: String?
        var firstVideoRepresentationID: String?
        var firstVideoBandwidth: Int64?
        var firstVideoCodecs: String?
        var firstAudioAdaptationSetID: String?
        var firstAudioRepresentationID: String?
        var firstAudioBandwidth: Int64?
        var firstAudioCodecs: String?
        var firstTextAdaptationSetID: String?
        var firstTextRepresentationID: String?
        var firstTextBandwidth: Int64?
        var firstTextCodecs: String?

        var currentPeriodStart: Double = 0.0
        for (periodIndex, period) in manifest.periods.enumerated() {
            let periodStart = period.start ?? currentPeriodStart
            let periodDuration = try finitePeriodDuration(
                period: period,
                periodIndex: periodIndex,
                periods: manifest.periods,
                periodStart: periodStart,
                fallback: manifest.mediaPresentationDuration,
                limits: limits
            )
            currentPeriodStart = periodStart + periodDuration

            // Select video (unless text-only plan)
            let videoSelection: Selection?
            if isTextOnlyPlan {
                videoSelection = nil
            } else {
                let targetID = videoRepresentationID ?? selectedVideoRepID
                do {
                    videoSelection = try select(
                        mediaType: .video,
                        requestedID: targetID,
                        from: period.adaptationSets
                    )
                } catch DASHVODTransferPlanError.representationNotFound {
                    videoSelection = try select(
                        mediaType: .video,
                        requestedID: nil,
                        from: period.adaptationSets
                    )
                }
            }

            // Select audio (unless text-only plan)
            let audioSelection: Selection?
            if isTextOnlyPlan {
                audioSelection = nil
            } else {
                let targetID = audioRepresentationID ?? selectedAudioRepID
                do {
                    audioSelection = try select(
                        mediaType: .audio,
                        requestedID: targetID,
                        from: period.adaptationSets
                    )
                } catch DASHVODTransferPlanError.representationNotFound {
                    audioSelection = try select(
                        mediaType: .audio,
                        requestedID: nil,
                        from: period.adaptationSets
                    )
                }
            }

            // Select text (if requested)
            let textSelection: Selection?
            if textRepresentationID != nil || selectedTextRepID != nil {
                let targetID = textRepresentationID ?? selectedTextRepID
                do {
                    textSelection = try select(
                        mediaType: .text,
                        requestedID: targetID,
                        from: period.adaptationSets
                    )
                } catch DASHVODTransferPlanError.representationNotFound {
                    textSelection = try select(
                        mediaType: .text,
                        requestedID: nil,
                        from: period.adaptationSets
                    )
                }
            } else {
                textSelection = nil
            }

            if let videoSel = videoSelection {
                if selectedVideoRepID == nil {
                    selectedVideoRepID = videoSel.representation.id
                }
                if firstVideoRepresentationID == nil || videoSel.representation.id == videoRepresentationID {
                    firstVideoAdaptationSetID = videoSel.adaptationSet.id
                    firstVideoRepresentationID = videoSel.representation.id
                    firstVideoBandwidth = videoSel.representation.bandwidth
                    firstVideoCodecs = videoSel.representation.codecs ?? videoSel.adaptationSet.codecs
                }
            }

            if let audioSel = audioSelection {
                if selectedAudioRepID == nil {
                    selectedAudioRepID = audioSel.representation.id
                }
                if firstAudioRepresentationID == nil || audioSel.representation.id == audioRepresentationID {
                    firstAudioAdaptationSetID = audioSel.adaptationSet.id
                    firstAudioRepresentationID = audioSel.representation.id
                    firstAudioBandwidth = audioSel.representation.bandwidth
                    firstAudioCodecs = audioSel.representation.codecs ?? audioSel.adaptationSet.codecs
                }
            }

            if let textSel = textSelection {
                if selectedTextRepID == nil {
                    selectedTextRepID = textSel.representation.id
                }
                if firstTextRepresentationID == nil || textSel.representation.id == textRepresentationID {
                    firstTextAdaptationSetID = textSel.adaptationSet.id
                    firstTextRepresentationID = textSel.representation.id
                    firstTextBandwidth = textSel.representation.bandwidth
                    firstTextCodecs = textSel.representation.codecs ?? textSel.adaptationSet.codecs
                }
            }

            // Build video plan for this period
            if let videoSel = videoSelection {
                let sidx = sidxDataByRepresentationID[videoSel.representation.id ?? ""]
                let periodPlan = try buildRepresentationPlan(
                    mediaType: .video,
                    adaptationSet: videoSel.adaptationSet,
                    representation: videoSel.representation,
                    period: period,
                    manifestURL: manifestURL,
                    fallbackBaseURL: manifestBaseURL,
                    periodDuration: periodDuration,
                    periodStart: periodStart,
                    limits: limits,
                    totalSegments: &totalSegments,
                    sidxData: sidx
                )
                if allVideoResources.isEmpty {
                    allVideoResources.append(contentsOf: periodPlan.resources)
                } else {
                    let lastInit = allVideoResources.last { $0.kind == .initialization }
                    if let periodInit = periodPlan.resources.first(where: { $0.kind == .initialization }),
                       lastInit == nil || periodInit.url != lastInit?.url || periodInit.byteRange != lastInit?.byteRange {
                        allVideoResources.append(DASHPlannedResource(
                            order: allVideoResources.count,
                            mediaType: periodInit.mediaType,
                            kind: periodInit.kind,
                            url: periodInit.url,
                            byteRange: periodInit.byteRange,
                            segmentNumber: periodInit.segmentNumber,
                            segmentTime: periodInit.segmentTime,
                            duration: periodInit.duration,
                            timescale: periodInit.timescale
                        ))
                    }
                    let media = periodPlan.resources.filter { $0.kind == .mediaSegment }
                    for m in media {
                        allVideoResources.append(DASHPlannedResource(
                            order: allVideoResources.count,
                            mediaType: m.mediaType,
                            kind: m.kind,
                            url: m.url,
                            byteRange: m.byteRange,
                            segmentNumber: m.segmentNumber,
                            segmentTime: m.segmentTime,
                            duration: m.duration,
                            timescale: m.timescale
                        ))
                    }
                }
                if let dur = periodPlan.estimatedDurationSeconds {
                    totalVideoDuration += dur
                }
            }

            // Build audio plan for this period
            if let audioSel = audioSelection {
                let sidx = sidxDataByRepresentationID[audioSel.representation.id ?? ""]
                let periodPlan = try buildRepresentationPlan(
                    mediaType: .audio,
                    adaptationSet: audioSel.adaptationSet,
                    representation: audioSel.representation,
                    period: period,
                    manifestURL: manifestURL,
                    fallbackBaseURL: manifestBaseURL,
                    periodDuration: periodDuration,
                    periodStart: periodStart,
                    limits: limits,
                    totalSegments: &totalSegments,
                    sidxData: sidx
                )
                if allAudioResources.isEmpty {
                    allAudioResources.append(contentsOf: periodPlan.resources)
                } else {
                    let lastInit = allAudioResources.last { $0.kind == .initialization }
                    if let periodInit = periodPlan.resources.first(where: { $0.kind == .initialization }),
                       lastInit == nil || periodInit.url != lastInit?.url || periodInit.byteRange != lastInit?.byteRange {
                        allAudioResources.append(DASHPlannedResource(
                            order: allAudioResources.count,
                            mediaType: periodInit.mediaType,
                            kind: periodInit.kind,
                            url: periodInit.url,
                            byteRange: periodInit.byteRange,
                            segmentNumber: periodInit.segmentNumber,
                            segmentTime: periodInit.segmentTime,
                            duration: periodInit.duration,
                            timescale: periodInit.timescale
                        ))
                    }
                    let media = periodPlan.resources.filter { $0.kind == .mediaSegment }
                    for m in media {
                        allAudioResources.append(DASHPlannedResource(
                            order: allAudioResources.count,
                            mediaType: m.mediaType,
                            kind: m.kind,
                            url: m.url,
                            byteRange: m.byteRange,
                            segmentNumber: m.segmentNumber,
                            segmentTime: m.segmentTime,
                            duration: m.duration,
                            timescale: m.timescale
                        ))
                    }
                }
                if let dur = periodPlan.estimatedDurationSeconds {
                    totalAudioDuration += dur
                }
            }

            // Build text plan for this period
            if let textSel = textSelection {
                let sidx = sidxDataByRepresentationID[textSel.representation.id ?? ""]
                let periodPlan = try buildRepresentationPlan(
                    mediaType: .text,
                    adaptationSet: textSel.adaptationSet,
                    representation: textSel.representation,
                    period: period,
                    manifestURL: manifestURL,
                    fallbackBaseURL: manifestBaseURL,
                    periodDuration: periodDuration,
                    periodStart: periodStart,
                    limits: limits,
                    totalSegments: &totalSegments,
                    sidxData: sidx
                )
                if allTextResources.isEmpty {
                    allTextResources.append(contentsOf: periodPlan.resources)
                } else {
                    let lastInit = allTextResources.last { $0.kind == .initialization }
                    if let periodInit = periodPlan.resources.first(where: { $0.kind == .initialization }),
                       lastInit == nil || periodInit.url != lastInit?.url || periodInit.byteRange != lastInit?.byteRange {
                        allTextResources.append(DASHPlannedResource(
                            order: allTextResources.count,
                            mediaType: periodInit.mediaType,
                            kind: periodInit.kind,
                            url: periodInit.url,
                            byteRange: periodInit.byteRange,
                            segmentNumber: periodInit.segmentNumber,
                            segmentTime: periodInit.segmentTime,
                            duration: periodInit.duration,
                            timescale: periodInit.timescale
                        ))
                    }
                    let media = periodPlan.resources.filter { $0.kind == .mediaSegment }
                    for m in media {
                        allTextResources.append(DASHPlannedResource(
                            order: allTextResources.count,
                            mediaType: m.mediaType,
                            kind: m.kind,
                            url: m.url,
                            byteRange: m.byteRange,
                            segmentNumber: m.segmentNumber,
                            segmentTime: m.segmentTime,
                            duration: m.duration,
                            timescale: m.timescale
                        ))
                    }
                }
                if let dur = periodPlan.estimatedDurationSeconds {
                    totalTextDuration += dur
                }
            }
        }

        guard !allVideoResources.isEmpty || !allAudioResources.isEmpty || !allTextResources.isEmpty else {
            throw DASHVODTransferPlanError.noSupportedRepresentation
        }

        let videoPlan: DASHRepresentationTransferPlan?
        if !allVideoResources.isEmpty {
            let mediaSegments = allVideoResources.filter { $0.kind == .mediaSegment }
            guard !mediaSegments.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }
            let bytes = calculateEstimatedBytes(for: allVideoResources)
            videoPlan = DASHRepresentationTransferPlan(
                mediaType: .video,
                adaptationSetID: firstVideoAdaptationSetID,
                representationID: firstVideoRepresentationID,
                bandwidth: firstVideoBandwidth,
                codecs: firstVideoCodecs,
                resources: allVideoResources,
                estimatedSegmentCount: mediaSegments.count,
                estimatedDurationSeconds: totalVideoDuration > 0 ? totalVideoDuration : nil,
                estimatedTransferBytes: bytes
            )
        } else {
            videoPlan = nil
        }

        let audioPlan: DASHRepresentationTransferPlan?
        if !allAudioResources.isEmpty {
            let mediaSegments = allAudioResources.filter { $0.kind == .mediaSegment }
            guard !mediaSegments.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }
            let bytes = calculateEstimatedBytes(for: allAudioResources)
            audioPlan = DASHRepresentationTransferPlan(
                mediaType: .audio,
                adaptationSetID: firstAudioAdaptationSetID,
                representationID: firstAudioRepresentationID,
                bandwidth: firstAudioBandwidth,
                codecs: firstAudioCodecs,
                resources: allAudioResources,
                estimatedSegmentCount: mediaSegments.count,
                estimatedDurationSeconds: totalAudioDuration > 0 ? totalAudioDuration : nil,
                estimatedTransferBytes: bytes
            )
        } else {
            audioPlan = nil
        }

        let textPlan: DASHRepresentationTransferPlan?
        if !allTextResources.isEmpty {
            let mediaSegments = allTextResources.filter { $0.kind == .mediaSegment }
            guard !mediaSegments.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }
            let bytes = calculateEstimatedBytes(for: allTextResources)
            textPlan = DASHRepresentationTransferPlan(
                mediaType: .text,
                adaptationSetID: firstTextAdaptationSetID,
                representationID: firstTextRepresentationID,
                bandwidth: firstTextBandwidth,
                codecs: firstTextCodecs,
                resources: allTextResources,
                estimatedSegmentCount: mediaSegments.count,
                estimatedDurationSeconds: totalTextDuration > 0 ? totalTextDuration : nil,
                estimatedTransferBytes: bytes
            )
        } else {
            textPlan = nil
        }

        let allResources = (videoPlan?.resources ?? []) + (audioPlan?.resources ?? []) + (textPlan?.resources ?? [])
        let estimatedBytes = calculateEstimatedBytes(for: allResources)

        return DASHVODTransferPlan(
            manifestURL: manifestURL,
            periodID: manifest.periods.first?.id,
            video: videoPlan,
            audio: audioPlan,
            text: textPlan,
            browserRequestContext: browserRequestContext?.redirectResolved(to: manifestURL),
            estimatedTransferBytes: estimatedBytes
        )
    }

    private struct Selection {
        let adaptationSet: DASHAdaptationSet
        let representation: DASHRepresentation
    }

    private static func select(
        mediaType: DASHMediaType,
        requestedID: String?,
        from adaptationSets: [DASHAdaptationSet]
    ) throws -> Selection? {
        let candidates = adaptationSets.filter { adaptationSet in
            inferredMediaType(adaptationSet) == mediaType
        }
        guard !candidates.isEmpty else {
            if requestedID != nil { throw DASHVODTransferPlanError.representationNotFound }
            return nil
        }

        if let requestedID {
            for adaptationSet in candidates {
                if let representation = adaptationSet.representations.first(where: { $0.id == requestedID }) {
                    return Selection(adaptationSet: adaptationSet, representation: representation)
                }
            }
            throw DASHVODTransferPlanError.representationNotFound
        }

        var allOptions: [(adaptationSet: DASHAdaptationSet, representation: DASHRepresentation)] = []
        for adaptationSet in candidates {
            for representation in adaptationSet.representations {
                allOptions.append((adaptationSet, representation))
            }
        }
        guard let best = allOptions.max(by: { lhs, rhs in
            let lhsBw = lhs.representation.bandwidth ?? 0
            let rhsBw = rhs.representation.bandwidth ?? 0
            if lhsBw != rhsBw { return lhsBw < rhsBw }
            let lhsPixels = (lhs.representation.width ?? 0) * (lhs.representation.height ?? 0)
            let rhsPixels = (rhs.representation.width ?? 0) * (rhs.representation.height ?? 0)
            return lhsPixels < rhsPixels
        }) else {
            throw DASHVODTransferPlanError.noSupportedRepresentation
        }
        return Selection(adaptationSet: best.adaptationSet, representation: best.representation)
    }

    private static func inferredMediaType(_ adaptationSet: DASHAdaptationSet) -> DASHMediaType? {
        if let contentType = adaptationSet.contentType?.lowercased() {
            if contentType == "video" { return .video }
            if contentType == "audio" { return .audio }
            if contentType == "text" || contentType == "caption" || contentType == "subtitle" { return .text }
        }
        if let mimeType = adaptationSet.mimeType?.lowercased() {
            if mimeType.hasPrefix("video/") { return .video }
            if mimeType.hasPrefix("audio/") { return .audio }
            if mimeType.hasPrefix("text/") || mimeType.contains("vtt") || mimeType.contains("ttml") || mimeType.contains("caption") || mimeType.contains("subtitle") { return .text }
        }
        for representation in adaptationSet.representations {
            if let mimeType = representation.mimeType?.lowercased() {
                if mimeType.hasPrefix("video/") { return .video }
                if mimeType.hasPrefix("audio/") { return .audio }
                if mimeType.hasPrefix("text/") || mimeType.contains("vtt") || mimeType.contains("ttml") || mimeType.contains("caption") || mimeType.contains("subtitle") { return .text }
            }
        }
        return nil
    }

    private static func buildRepresentationPlan(
        mediaType: DASHMediaType,
        adaptationSet: DASHAdaptationSet,
        representation: DASHRepresentation,
        period: DASHPeriod,
        manifestURL: URL,
        fallbackBaseURL: URL,
        periodDuration: Double,
        periodStart: Double,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int,
        sidxData: Data? = nil
    ) throws -> DASHRepresentationTransferPlan {
        guard !adaptationSet.hasContentProtection, !representation.hasContentProtection else {
            throw DASHVODTransferPlanError.drmProtectedRepresentation
        }
        if let representationMIME = representation.mimeType?.lowercased() {
            let isCompatible: Bool
            switch mediaType {
            case .video:
                isCompatible = representationMIME.hasPrefix("video/")
            case .audio:
                isCompatible = representationMIME.hasPrefix("audio/")
            case .text:
                isCompatible = representationMIME.hasPrefix("text/") || representationMIME.contains("vtt") || representationMIME.contains("ttml") || representationMIME.contains("xml") || representationMIME.contains("caption") || representationMIME.contains("subtitle") || representationMIME.hasPrefix("application/")
            }
            guard isCompatible else {
                throw DASHVODTransferPlanError.incompatibleMediaTypes
            }
        }
        let baseURL = representation.baseURL ?? adaptationSet.baseURL ?? period.baseURL ?? fallbackBaseURL
        let resolvedBaseURL = try validatedURL(baseURL, against: manifestURL, limits: limits)
        let addressingCount = (representation.segmentTemplate != nil ? 1 : 0) +
                              (representation.segmentList != nil ? 1 : 0) +
                              (representation.segmentBase != nil ? 1 : 0)
        guard addressingCount <= 1 else {
            throw DASHVODTransferPlanError.unsupportedSegmentAddressing
        }

        let resources: [DASHPlannedResource]
        let estimatedDuration: Double?
        if let template = representation.segmentTemplate {
            let result = try buildTemplatePlan(
                mediaType: mediaType,
                representation: representation,
                template: template,
                baseURL: resolvedBaseURL,
                periodDuration: periodDuration,
                periodStart: periodStart,
                limits: limits,
                totalSegments: &totalSegments
            )
            resources = result.resources
            estimatedDuration = result.duration
        } else if let list = representation.segmentList {
            let result = try buildListPlan(
                mediaType: mediaType,
                representation: representation,
                list: list,
                baseURL: resolvedBaseURL,
                periodDuration: periodDuration,
                periodStart: periodStart,
                limits: limits,
                totalSegments: &totalSegments
            )
            resources = result.resources
            estimatedDuration = result.duration
        } else if let base = representation.segmentBase {
            let result = try buildBasePlan(
                mediaType: mediaType,
                representation: representation,
                base: base,
                baseURL: resolvedBaseURL,
                periodDuration: periodDuration,
                periodStart: periodStart,
                limits: limits,
                totalSegments: &totalSegments,
                sidxData: sidxData
            )
            resources = result.resources
            estimatedDuration = result.duration
        } else if representation.baseURL != nil || adaptationSet.baseURL != nil || period.baseURL != nil {
            // Single contiguous resource (e.g. sidecar .vtt file)
            let periodStartMs = Int64((periodStart * 1000.0).rounded())
            let res = DASHPlannedResource(
                order: totalSegments,
                mediaType: mediaType,
                kind: .mediaSegment,
                url: resolvedBaseURL,
                byteRange: nil,
                segmentNumber: 1,
                segmentTime: periodStartMs,
                duration: Int64((periodDuration * 1000.0).rounded()),
                timescale: 1000
            )
            totalSegments += 1
            resources = [res]
            estimatedDuration = periodDuration
        } else {
            throw DASHVODTransferPlanError.unsupportedSegmentAddressing
        }

        guard resources.contains(where: { $0.kind == .mediaSegment }) else {
            throw DASHVODTransferPlanError.noMediaSegments
        }
        let estimatedBytes = calculateEstimatedBytes(for: resources)

        return DASHRepresentationTransferPlan(
            mediaType: mediaType,
            adaptationSetID: adaptationSet.id,
            representationID: representation.id,
            bandwidth: representation.bandwidth,
            codecs: representation.codecs ?? adaptationSet.codecs,
            resources: resources,
            estimatedSegmentCount: resources.filter { $0.kind == .mediaSegment }.count,
            estimatedDurationSeconds: estimatedDuration,
            estimatedTransferBytes: estimatedBytes
        )
    }

    private static func buildBasePlan(
        mediaType: DASHMediaType,
        representation: DASHRepresentation,
        base: DASHSegmentBase,
        baseURL: URL,
        periodDuration: Double,
        periodStart: Double,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int,
        sidxData: Data? = nil
    ) throws -> BuiltResources {
        guard let initialization = base.initialization else {
            throw DASHVODTransferPlanError.missingInitialization
        }
        let initURL = try validatedURL(initialization.sourceURL ?? baseURL, against: baseURL, limits: limits)
        let initByteRange = try parseRange(initialization.range)

        var resources = [DASHPlannedResource(
            order: 0,
            mediaType: mediaType,
            kind: .initialization,
            url: initURL,
            byteRange: initByteRange,
            timescale: base.timescale
        )]

        var durationSeconds = 0.0
        let periodStartUnits = Int64((periodStart * Double(base.timescale)).rounded())

        if let sidxData {
            let sidxOffset: Int64
            if let rangeStr = base.indexRange, let parsedRange = tryLogged({ try parseRange(rangeStr) }) {
                sidxOffset = parsedRange.start
            } else if let end = initByteRange?.end {
                sidxOffset = end + 1
            } else {
                sidxOffset = 0
            }
            let sidxSegments = try DASHSidxParser.parse(data: sidxData, sidxOffset: sidxOffset)
            guard !sidxSegments.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }
            guard sidxSegments.count <= limits.maxSegmentsPerRepresentation else {
                throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
            }
            try reserveSegments(sidxSegments.count, limits: limits, totalSegments: &totalSegments)

            var currentSegTime = periodStartUnits
            for (index, seg) in sidxSegments.enumerated() {
                let segDurUnits = Int64(round(seg.duration * Double(base.timescale)))
                resources.append(DASHPlannedResource(
                    order: resources.count,
                    mediaType: mediaType,
                    kind: .mediaSegment,
                    url: baseURL,
                    byteRange: seg.byteRange,
                    segmentNumber: Int64(index + 1),
                    segmentTime: currentSegTime,
                    duration: segDurUnits,
                    timescale: base.timescale
                ))
                currentSegTime = try adding(currentSegTime, segDurUnits)
                durationSeconds += seg.duration
            }
        } else if let mediaRangeStr = base.mediaRange {
            let mediaRange = try parseRange(mediaRangeStr)
            try reserveSegments(1, limits: limits, totalSegments: &totalSegments)
            resources.append(DASHPlannedResource(
                order: resources.count,
                mediaType: mediaType,
                kind: .mediaSegment,
                url: baseURL,
                byteRange: mediaRange,
                segmentNumber: 1,
                segmentTime: periodStartUnits,
                duration: Int64(round(periodDuration * Double(base.timescale))),
                timescale: base.timescale
            ))
            durationSeconds = periodDuration
        } else {
            throw DASHVODTransferPlanError.unsupportedSegmentAddressing
        }

        let estimatedDuration = durationSeconds > 0 ? durationSeconds : periodDuration
        return BuiltResources(resources: resources, duration: estimatedDuration)
    }

    private struct BuiltResources {
        let resources: [DASHPlannedResource]
        let duration: Double?
    }

    private static func buildTemplatePlan(
        mediaType: DASHMediaType,
        representation: DASHRepresentation,
        template: DASHSegmentTemplate,
        baseURL: URL,
        periodDuration: Double,
        periodStart: Double,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int
    ) throws -> BuiltResources {
        guard let media = template.media, !media.isEmpty else {
            throw DASHVODTransferPlanError.missingInitialization
        }
        if mediaType != .text {
            guard let initialization = template.initialization, !initialization.isEmpty else {
                throw DASHVODTransferPlanError.missingInitialization
            }
        }

        var resources: [DASHPlannedResource] = []
        if let initialization = template.initialization, !initialization.isEmpty {
            let initializationURL = try expandURL(
                initialization,
                representation: representation,
                number: template.startNumber,
                time: template.presentationTimeOffset,
                baseURL: baseURL,
                limits: limits
            )
            resources.append(DASHPlannedResource(
                order: 0,
                mediaType: mediaType,
                kind: .initialization,
                url: initializationURL,
                timescale: template.timescale
            ))
        }

        let entries = try timelineEntries(
            template: template,
            periodDuration: periodDuration,
            limits: limits,
            totalSegments: &totalSegments
        )
        guard !entries.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }

        let periodStartUnits = Int64((periodStart * Double(template.timescale)).rounded())

        var segmentDuration = 0.0
        var allDurationsKnown = true
        for (index, entry) in entries.enumerated() {
            let number = try adding(template.startNumber, Int64(index))
            let url = try expandURL(
                media,
                representation: representation,
                number: number,
                time: entry.time,
                baseURL: baseURL,
                limits: limits
            )
            let relativeTime = entry.time >= template.presentationTimeOffset
                ? (entry.time - template.presentationTimeOffset)
                : entry.time
            let presentationTime = try adding(periodStartUnits, relativeTime)
            resources.append(DASHPlannedResource(
                order: resources.count,
                mediaType: mediaType,
                kind: .mediaSegment,
                url: url,
                segmentNumber: number,
                segmentTime: presentationTime,
                duration: entry.duration,
                timescale: template.timescale
            ))
            segmentDuration += Double(entry.duration) / Double(template.timescale)
        }
        if entries.contains(where: { $0.duration <= 0 }) { allDurationsKnown = false }
        if !allDurationsKnown || !segmentDuration.isFinite { segmentDuration = 0 }

        return BuiltResources(
            resources: resources,
            duration: segmentDuration > 0 ? segmentDuration : nil
        )
    }

    private struct TimelineEntry {
        let time: Int64
        let duration: Int64
    }

    private static func timelineEntries(
        template: DASHSegmentTemplate,
        periodDuration: Double,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int
    ) throws -> [TimelineEntry] {
        if template.timeline.isEmpty {
            guard let duration = template.duration, duration > 0 else {
                throw DASHVODTransferPlanError.unboundedTimeline
            }
            let units = Double(template.timescale) * periodDuration
            guard units.isFinite, units > 0 else { throw DASHVODTransferPlanError.invalidPeriodDuration }
            let countDouble = ceil(units / Double(duration))
            guard countDouble <= Double(limits.maxSegmentsPerRepresentation),
                  countDouble <= Double(Int.max) else {
                throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
            }
            let count = Int(countDouble)
            try reserveSegments(count, limits: limits, totalSegments: &totalSegments)
            return try (0..<count).map { index in
                let offset = try multiplying(duration, Int64(index))
                return TimelineEntry(
                    time: try adding(template.presentationTimeOffset, offset),
                    duration: duration
                )
            }
        }

        var entries: [TimelineEntry] = []
        var currentTime: Int64 = 0
        let periodUnits = try durationUnits(periodDuration, timescale: template.timescale)

        for (index, timeline) in template.timeline.enumerated() {
            guard timeline.duration > 0 else { throw DASHVODTransferPlanError.malformedTemplate }
            let start = timeline.start ?? currentTime
            guard start >= currentTime || index == 0 else {
                throw DASHVODTransferPlanError.malformedTemplate
            }
            let repeatCount: Int
            if timeline.repeatCount >= 0 {
                guard timeline.repeatCount < limits.maxSegmentsPerRepresentation else {
                    throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
                }
                repeatCount = timeline.repeatCount
            } else if timeline.repeatCount == -1 {
                let bound: Int64
                if let nextStart = template.timeline.dropFirst(index + 1).first?.start {
                    bound = nextStart
                } else {
                    bound = try adding(template.presentationTimeOffset, periodUnits)
                }
                guard bound > start else { throw DASHVODTransferPlanError.unboundedTimeline }
                let span = bound - start
                guard span % timeline.duration == 0 else {
                    throw DASHVODTransferPlanError.malformedTemplate
                }
                let count = span / timeline.duration
                guard count > 0, count <= Int64(limits.maxSegmentsPerRepresentation) else {
                    throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
                }
                repeatCount = Int(count - 1)
            } else {
                throw DASHVODTransferPlanError.malformedTemplate
            }

            let count = repeatCount + 1
            try reserveSegments(count, limits: limits, totalSegments: &totalSegments)
            for repetition in 0..<count {
                let offset = try multiplying(timeline.duration, Int64(repetition))
                entries.append(TimelineEntry(time: try adding(start, offset), duration: timeline.duration))
            }
            let totalOffset = try multiplying(timeline.duration, Int64(count))
            currentTime = try adding(start, totalOffset)
        }
        return entries
    }

    private static func buildListPlan(
        mediaType: DASHMediaType,
        representation: DASHRepresentation,
        list: DASHSegmentList,
        baseURL: URL,
        periodDuration: Double,
        periodStart: Double,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int
    ) throws -> BuiltResources {
        guard let initialization = list.initialization,
              let initializationURL = initialization.sourceURL else {
            throw DASHVODTransferPlanError.missingInitialization
        }
        guard list.segmentURLs.count <= limits.maxSegmentsPerRepresentation else {
            throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
        }
        guard !list.segmentURLs.isEmpty else { throw DASHVODTransferPlanError.noMediaSegments }
        try reserveSegments(list.segmentURLs.count, limits: limits, totalSegments: &totalSegments)

        let initURL = try validatedURL(initializationURL, against: baseURL, limits: limits)
        var resources = [DASHPlannedResource(
            order: 0,
            mediaType: mediaType,
            kind: .initialization,
            url: initURL,
            byteRange: try parseRange(initialization.range),
            timescale: list.timescale
        )]
        var durationSeconds = 0.0
        let periodStartUnits = Int64((periodStart * Double(list.timescale)).rounded())
        var currentSegTime = periodStartUnits
        for (index, segment) in list.segmentURLs.enumerated() {
            guard segment.indexURL == nil, let mediaURL = segment.mediaURL else {
                throw DASHVODTransferPlanError.unsupportedSegmentAddressing
            }
            let url = try validatedURL(mediaURL, against: baseURL, limits: limits)
            let number = try adding(list.startNumber, Int64(index))
            let segDuration = list.duration
            resources.append(DASHPlannedResource(
                order: resources.count,
                mediaType: mediaType,
                kind: .mediaSegment,
                url: url,
                byteRange: try parseRange(segment.mediaRange),
                segmentNumber: number,
                segmentTime: currentSegTime,
                duration: segDuration,
                timescale: list.timescale
            ))
            if let duration = segDuration {
                durationSeconds += Double(duration) / Double(list.timescale)
                currentSegTime = try adding(currentSegTime, duration)
            }
        }
        let estimatedDuration = list.duration == nil ? nil : durationSeconds
        if let estimatedDuration, estimatedDuration > periodDuration + 0.001 {
            throw DASHVODTransferPlanError.malformedTemplate
        }
        return BuiltResources(resources: resources, duration: estimatedDuration)
    }

    private static func finitePeriodDuration(
        period: DASHPeriod,
        periodIndex: Int = 0,
        periods: [DASHPeriod] = [],
        periodStart: Double = 0.0,
        fallback: Double?,
        limits: DASHTransferPlanningLimits
    ) throws -> Double {
        if let duration = period.duration, duration.isFinite, duration > 0 {
            guard duration <= limits.maxPeriodDuration else {
                throw DASHVODTransferPlanError.periodDurationLimitExceeded
            }
            return duration
        }
        let actualStart = period.start ?? periodStart
        if periodIndex + 1 < periods.count, let nextStart = periods[periodIndex + 1].start, nextStart > actualStart {
            let dur = nextStart - actualStart
            guard dur <= limits.maxPeriodDuration else {
                throw DASHVODTransferPlanError.periodDurationLimitExceeded
            }
            return dur
        }
        if let fallback, fallback.isFinite, fallback > 0 {
            let dur = fallback - actualStart
            if dur > 0 && dur <= limits.maxPeriodDuration {
                return dur
            }
        }
        throw DASHVODTransferPlanError.invalidPeriodDuration
    }

    private static func durationUnits(_ duration: Double, timescale: Int64) throws -> Int64 {
        let value = duration * Double(timescale)
        guard value.isFinite, value >= 0, value <= Double(Int64.max), value.rounded() == value else {
            throw DASHVODTransferPlanError.invalidPeriodDuration
        }
        return Int64(value)
    }

    private static func reserveSegments(
        _ count: Int,
        limits: DASHTransferPlanningLimits,
        totalSegments: inout Int
    ) throws {
        guard count >= 0,
              count <= limits.maxSegmentsPerRepresentation,
              totalSegments <= limits.maxTotalSegments - count else {
            throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
        }
        totalSegments += count
    }

    private static func expandURL(
        _ template: String,
        representation: DASHRepresentation,
        number: Int64,
        time: Int64,
        baseURL: URL,
        limits: DASHTransferPlanningLimits
    ) throws -> URL {
        let characters = Array(template)
        var output = ""
        var index = 0
        while index < characters.count {
            guard characters[index] == "$" else {
                output.append(characters[index])
                index += 1
                continue
            }
            if index + 1 < characters.count, characters[index + 1] == "$" {
                output.append("$")
                index += 2
                continue
            }
            guard let end = characters[(index + 1)...].firstIndex(of: "$"), end > index + 1 else {
                throw DASHVODTransferPlanError.malformedTemplate
            }
            let token = String(characters[(index + 1)..<end])
            output += try substitute(token, representation: representation, number: number, time: time)
            guard output.utf8.count <= limits.maxExpandedURLLength else {
                throw DASHVODTransferPlanError.timelineExpansionLimitExceeded
            }
            index = end + 1
        }
        guard let rawURL = URL(string: output, relativeTo: baseURL)?.absoluteURL else {
            throw DASHVODTransferPlanError.invalidResourceURL
        }
        return try validatedURL(rawURL, against: baseURL, limits: limits)
    }

    private static func substitute(
        _ token: String,
        representation: DASHRepresentation,
        number: Int64,
        time: Int64
    ) throws -> String {
        let pieces = token.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(pieces[0])
        let value: String
        switch name {
        case "RepresentationID":
            guard let id = representation.id, !id.isEmpty else { throw DASHVODTransferPlanError.malformedTemplate }
            value = id
        case "Bandwidth":
            guard let bandwidth = representation.bandwidth else { throw DASHVODTransferPlanError.malformedTemplate }
            value = String(bandwidth)
        case "Number":
            value = String(number)
        case "Time":
            value = String(time)
        default:
            throw DASHVODTransferPlanError.malformedTemplate
        }
        guard pieces.count == 1 || pieces[1].hasSuffix("d") else {
            throw DASHVODTransferPlanError.malformedTemplate
        }
        guard pieces.count == 2 else { return value }
        let format = String(pieces[1].dropLast())
        guard format.hasPrefix("0"), let width = Int(format), width >= 1, width <= 32 else {
            throw DASHVODTransferPlanError.malformedTemplate
        }
        return String(repeating: "0", count: max(0, width - value.count)) + value
    }

    private static func parseRange(_ value: String?) throws -> DASHByteRange? {
        guard let value else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let start = Int64(parts[0]),
              let end = Int64(parts[1]),
              start >= 0,
              end >= start,
              end < Int64.max else {
            throw DASHVODTransferPlanError.invalidByteRange
        }
        return DASHByteRange(start: start, end: end)
    }

    private static func calculateEstimatedBytes(for resources: [DASHPlannedResource]) -> Int64? {
        guard resources.allSatisfy({ $0.byteRange != nil }) else { return nil }
        var total: Int64 = 0
        for resource in resources {
            guard let length = resource.byteRange?.length else { return nil }
            let result = total.addingReportingOverflow(length)
            guard !result.overflow else { return nil }
            total = result.partialValue
        }
        return total
    }

    private static func extractHost(from url: URL) -> String? {
        if let host = url.host, !host.isEmpty {
            return host
        }
        if let compHost = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host, !compHost.isEmpty {
            return compHost
        }
        let str = url.absoluteString
        guard let schemeEnd = str.range(of: "://")?.upperBound else { return nil }
        let afterScheme = str[schemeEnd...]
        let authority = afterScheme.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let hostPart = authority.split(separator: "@").last ?? authority[...]
        let hostWithoutPort = hostPart.split(separator: ":").first ?? hostPart[...]
        let trimmed = hostWithoutPort.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func validatedURL(
        _ rawURL: URL,
        against baseURL: URL,
        limits: DASHTransferPlanningLimits
    ) throws -> URL {
        var resolved: URL?
        if rawURL.scheme != nil {
            resolved = rawURL
        } else if let combined = URL(string: rawURL.relativeString, relativeTo: baseURL)?.absoluteURL {
            resolved = combined
        } else if let combined = URL(string: rawURL.absoluteString, relativeTo: baseURL)?.absoluteURL {
            resolved = combined
        } else {
            let baseStr = baseURL.absoluteString
            let baseWithoutQuery = baseStr.components(separatedBy: "?").first ?? baseStr
            let lastSlash = baseWithoutQuery.lastIndex(of: "/")
            let basePath = lastSlash.map { String(baseWithoutQuery[..<$0]) } ?? baseWithoutQuery
            let rel = rawURL.relativeString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let manual = URL(string: "\(basePath)/\(rel)")?.absoluteURL {
                resolved = manual
            }
        }

        guard let finalResolved = resolved else {
            throw DASHVODTransferPlanError.invalidResourceURL
        }

        guard finalResolved.absoluteString.utf8.count <= limits.maxExpandedURLLength,
              let scheme = finalResolved.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = extractHost(from: finalResolved), !host.isEmpty else {
            throw DASHVODTransferPlanError.invalidResourceURL
        }

        if finalResolved.fragment != nil {
            let str = finalResolved.absoluteString
            if let hashIndex = str.firstIndex(of: "#") {
                let stripped = String(str[..<hashIndex])
                if let sanitized = URL(string: stripped) {
                    return sanitized
                }
            }
        }

        return finalResolved
    }

    private static func adding(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let result = lhs.addingReportingOverflow(rhs)
        guard !result.overflow else { throw DASHVODTransferPlanError.timelineExpansionLimitExceeded }
        return result.partialValue
    }

    private static func multiplying(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let result = lhs.multipliedReportingOverflow(by: rhs)
        guard !result.overflow else { throw DASHVODTransferPlanError.timelineExpansionLimitExceeded }
        return result.partialValue
    }
}
