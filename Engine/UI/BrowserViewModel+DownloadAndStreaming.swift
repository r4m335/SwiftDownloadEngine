#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Resource Inspection, Downloads & Streaming

extension BrowserViewModel {
    public func inspectStreamCandidate(_ candidate: BrowserMediaCandidate) {
        guard candidate.kind == .mediaSource else { return }
        #if !APP_STORE
        let support = BrowserMSECaptureSupportClassifier.evaluate(mimeType: candidate.mimeType)
        if support.status == .protectedMedia {
            mseCaptureErrorMessage = support.reason
        } else if support.isCapturable {
            mseCaptureErrorMessage = support.reason + " Start capture to retain appendBuffer payloads."
        } else {
            mseCaptureErrorMessage = support.reason + " Prefer HLS/DASH manifest discovery when available."
        }
        #else
        mseCaptureErrorMessage = "MediaSource capture is unavailable in this build."
        #endif
    }

    public func shouldSuppressDuplicatePrompt(for url: URL) -> Bool {
        interceptionManager.shouldSuppressDuplicate(for: url, isSheetPresented: isShowingDownloadSheet)
    }

    public func openAddDownload(for url: URL) {
        guard !StreamingManifestClassifier.classify(url: url).isManifest else { return }
        onOpenAddDownload?(url)
    }

    public func handleNativeDownloadHandoff(
        originalURL: URL,
        finalURL: URL? = nil,
        suggestedFilename: String? = nil,
        contentDisposition: String? = nil,
        mimeType: String? = nil,
        expectedLength: Int64? = nil,
        source: BrowserDownloadHandoffSource = .nativeWebKitDownload,
        requestContext: BrowserRequestContext? = nil
    ) {
        let dest = finalURL ?? originalURL
        guard !interceptionManager.shouldSuppressDuplicate(for: dest, isSheetPresented: isShowingDownloadSheet) else {
            return
        }
        guard let handoff = interceptionManager.prepareHandoff(
            originalURL: originalURL,
            finalURL: finalURL,
            serverSuggestedFilename: suggestedFilename,
            contentDisposition: contentDisposition,
            mimeType: mimeType,
            expectedLength: expectedLength,
            source: source,
            requestContext: requestContext
        ) else {
            return
        }

        interceptionManager.recordInterception(for: handoff.finalURL)
        activeHandoff = handoff
        activeDownloadCandidate = mediaCandidates.first {
            $0.url == handoff.finalURL || $0.rawURL.caseInsensitiveCompare(handoff.finalURL.absoluteString) == .orderedSame
        }
        activeDownloadResource = discoveredResources.first { $0.url == handoff.finalURL }
        downloadCandidateURL = handoff.finalURL
        downloadCandidateFilename = handoff.suggestedFilename
        downloadCandidateRequestContext = handoff.requestContext
        useBrowserCredentials = handoff.requestContext != nil
        downloadCandidateThreads = defaultDownloadThreadCount
        downloadCandidateSpeedLimitKBps = ""
        isShowingDownloadSheet = true
    }

    public func promptDownload(
        for candidate: BrowserMediaCandidate,
        customFilename: String? = nil
    ) {
        activeDownloadCandidate = candidate
        if activeDownloadResource == nil || (activeDownloadResource?.url != candidate.url && activeDownloadResource?.id != candidate.id) {
            activeDownloadResource = discoveredResources.first {
                $0.id == candidate.id ||
                $0.url.absoluteString.caseInsensitiveCompare(candidate.rawURL) == .orderedSame ||
                (candidate.httpURL != nil && $0.url == candidate.url)
            } ?? candidate.toWebpageResource()
        }
        let url = candidate.httpURL ?? URL(string: candidate.rawURL) ?? candidate.url
        downloadCandidateURL = url
        let resolvedFilename: String = {
            if let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return custom
            }
            if !candidate.suggestedFilename.isEmpty {
                return candidate.suggestedFilename
            }
            return BrowserURLResolver.suggestedFilename(from: url)
        }()
        downloadCandidateFilename = resolvedFilename
        downloadCandidateRequestContext = candidate.requestContext
        useBrowserCredentials = candidate.requestContext != nil
        downloadCandidateThreads = defaultDownloadThreadCount
        downloadCandidateSpeedLimitKBps = ""
        isShowingDownloadSheet = true
    }

    public func promptDownload(
        for url: URL,
        suggestedFilename: String?,
        requestContext: BrowserRequestContext? = nil
    ) {
        activeDownloadCandidate = mediaCandidates.first {
            $0.url == url || $0.rawURL.caseInsensitiveCompare(url.absoluteString) == .orderedSame
        }
        activeDownloadResource = discoveredResources.first { $0.url == url }
        handleNativeDownloadHandoff(
            originalURL: url,
            finalURL: url,
            suggestedFilename: suggestedFilename,
            source: .responseAttachment,
            requestContext: requestContext
        )
    }

    public var recoveryManager: DownloadRecoveryManager? {
        downloadDelegate?.downloadRecoveryManager
    }

    public func matchingTransferDot(for resource: WebpageResource) -> DownloadStatusDot? {
        guard let rm = recoveryManager else { return nil }
        let transfers = downloadDelegate?.unifiedTransfersList ?? []
        return rm.matcher.match(resource: resource, transfers: transfers)?.statusDot
    }

    public func matchingTransfer(for resource: WebpageResource) -> DownloadMatchResult? {
        guard let rm = recoveryManager else { return nil }
        let transfers = downloadDelegate?.unifiedTransfersList ?? []
        return rm.matcher.match(resource: resource, transfers: transfers)
    }

    /// Synchronizes all media candidates captured dynamically during video playback
    /// directly into discoveredResources, ensuring the resource grabber can display
    /// grabbed links immediately without waiting for DOM evaluation or showing a blocking spinner.
    public func syncMediaCandidatesToDiscoveredResources(for tabID: UUID? = nil) {
#if !APP_STORE
        discoveryCoordinator.discoveredResources = discoveredResources
        discoveryCoordinator.variantStreamItems = variantStreamItems
        discoveryCoordinator.selectedResourceIDs = selectedResourceIDs
        discoveryCoordinator.syncMediaCandidatesToDiscoveredResources(for: tabID, activeTabID: activeTabID)
        discoveredResources = discoveryCoordinator.discoveredResources
#endif
    }

        public func openResourceInspector() {
        syncMediaCandidatesToDiscoveredResources()
        isShowingResourceInspector = true
        if discoveredResources.isEmpty {
            inspectCurrentPageResources(includeNonVideo: false)
        } else {
            expandStreamingManifests()
        }
    }

    public struct BatchDownloadSummary: Equatable, Sendable {
        public let submitted: Int
        public let skipped: Int
        public let failed: Int
    }

    /// Validates and submits multiple selected resources from the Resource Inspector as a real batch
    /// without overwriting a single download configuration sheet.
    @MainActor
    public func enqueueBatchDownloadsFromInspector(for resources: [WebpageResource]) async -> BatchDownloadSummary {
        var submitted = 0
        var skipped = 0
        var failed = 0

        for resource in resources {
            guard !resource.isDRMProtected,
                  !resource.isSegmentChunk,
                  BrowserURLResolver.isValidDownloadURL(resource.url) else {
                skipped += 1
                continue
            }

            let matchedCandidate = self.mediaCandidates.first { cand in
                cand.id == resource.id ||
                cand.rawURL.caseInsensitiveCompare(resource.url.absoluteString) == .orderedSame ||
                (cand.httpURL != nil && cand.url == resource.url)
            }
            let candidate = matchedCandidate ?? BrowserMediaCandidateClassifier.classify(resource: resource)
            let decision = BrowserDownloadDecisionPipeline.decide(
                candidate: candidate,
                availableResources: discoveredResources,
                availableCandidates: mediaCandidates
            )

            switch decision.action {
            case .direct(let url, let filename, _, _, let decisionContext):
                guard let delegate = downloadDelegate else {
                    failed += 1
                    continue
                }
                let finalName = filename.isEmpty
                    ? (resource.suggestedFilename.isEmpty ? "download" : resource.suggestedFilename)
                    : filename
                let effectiveContext = resource.requestContext ?? decisionContext ?? candidate.requestContext
                do {
                    try await delegate.handleDownloadRequest(
                        url: url,
                        filename: finalName,
                        threadCount: defaultDownloadThreadCount,
                        speedLimitBytesPerSecond: nil,
                        headers: effectiveContext?.effectiveHeaders(for: url)
                    )
                    submitted += 1
                } catch {
                    failed += 1
                    recordFailedResourceDownload(
                        url: url,
                        filename: finalName,
                        reason: error.localizedDescription,
                        mimeType: resource.mimeType
                    )
                }
            default:
                skipped += 1
            }
        }

        return BatchDownloadSummary(submitted: submitted, skipped: skipped, failed: failed)
    }

    public func promptDownloadFromInspector(for resource: WebpageResource) {
        activeDownloadResource = resource
        resumeTargetTransferID = nil
        resumeTargetTransferName = nil
        existingTransferWarning = nil

        let match = matchingTransfer(for: resource)
        let isFailedOrRecovery = (match != nil) && (recoveryManager?.activeSession != nil || match?.statusDot == .failed)
        let targetID: String? = isFailedOrRecovery ? (recoveryManager?.activeSession?.targetTransferID ?? match?.transferID) : nil
        let targetName: String? = {
            if let targetID {
                return downloadDelegate?.unifiedTransfersList.first(where: { $0.id == targetID })?.name ?? resource.suggestedFilename
            }
            if let match {
                return downloadDelegate?.unifiedTransfersList.first(where: { $0.id == match.transferID })?.name ?? resource.suggestedFilename
            }
            return nil
        }()

        isShowingResourceInspector = false
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300000000) } catch { return }
            guard let self = self else { return }
            if let targetID, let targetName {
                self.resumeTargetTransferID = targetID
                self.resumeTargetTransferName = targetName
            } else if let match {
                self.existingTransferWarning = (
                    transferID: match.transferID,
                    statusDot: match.statusDot,
                    transferName: targetName ?? resource.suggestedFilename
                )
            }
            self.activeDownloadResource = resource
            let matchedCandidate = self.mediaCandidates.first { cand in
                cand.id == resource.id ||
                cand.rawURL.caseInsensitiveCompare(resource.url.absoluteString) == .orderedSame ||
                (cand.httpURL != nil && cand.url == resource.url)
            }
            let candidate = matchedCandidate ?? BrowserMediaCandidateClassifier.classify(resource: resource)
            self.activeDownloadCandidate = candidate
            self.downloadCandidateURL = resource.url
            let preferredFilename = (isFailedOrRecovery ? targetName : nil) ?? resource.suggestedFilename
            self.downloadCandidateFilename = preferredFilename.isEmpty
                ? (candidate.suggestedFilename.isEmpty ? "download" : candidate.suggestedFilename)
                : preferredFilename
            self.downloadCandidateRequestContext = resource.requestContext ?? candidate.requestContext
            self.useBrowserCredentials = (resource.requestContext != nil || candidate.requestContext != nil)
            self.downloadCandidateThreads = defaultDownloadThreadCount
            self.downloadCandidateSpeedLimitKBps = ""
            self.isShowingQualityPicker = false
            self.selectedQualityOption = nil
            self.isShowingDownloadSheet = true
        }
    }

    /// Prefills the global Add Download sheet with this resource's URL and dismisses the inspector.
    public func sendToGlobalAddDownload(for resource: WebpageResource) {
        isShowingResourceInspector = false
        onOpenAddDownload?(resource.url)
    }

    func findNewerCandidate(for url: URL) -> BrowserMediaCandidate? {
        mediaCandidates
            .filter { cand in
                guard let candURL = cand.httpURL, !cand.isExpired else { return false }
                return candURL.host?.lowercased() == url.host?.lowercased() &&
                       candURL.path == url.path &&
                       candURL != url
            }
            .max(by: { $0.lastObserved < $1.lastObserved })
    }

    /// Refreshes expired or expiring signed media tokens from the active webpage.
    public func refreshResourceToken(for resource: WebpageResource) {
        let isVariant = resource.hlsVariantPreferences != nil
        let exactURI = resource.hlsVariantPreferences?.exactURI
        let masterURL = resource.url

        var refreshedExactURI: URL? = nil
        var refreshedMasterURL: URL? = nil
        var candidateContext: BrowserRequestContext? = nil

        if isVariant {
            // 1. If variant has an exactURI, look for a newer candidate matching the variant URL
            if let exact = exactURI, let newerVariant = findNewerCandidate(for: exact) {
                refreshedExactURI = newerVariant.url
                candidateContext = newerVariant.requestContext
            }

            // 2. Also check if the master manifest URL has a newer candidate
            if let newerMaster = findNewerCandidate(for: masterURL) {
                refreshedMasterURL = newerMaster.url
                if candidateContext == nil {
                    candidateContext = newerMaster.requestContext
                }
                // If variant's exactURI did not match a separate candidate, propagate query token from master
                if refreshedExactURI == nil, let exact = exactURI, let parentQuery = newerMaster.url.query {
                    refreshedExactURI = exact.mergingParentQuery(parentQuery)
                }
            }
        } else {
            // Direct resource (or unexpanded master manifest): refresh resource.url
            if let newerDirect = findNewerCandidate(for: resource.url) {
                refreshedMasterURL = newerDirect.url
                candidateContext = newerDirect.requestContext
            }
        }

        let didRefresh = (isVariant && (refreshedExactURI != nil || refreshedMasterURL != nil)) || (!isVariant && refreshedMasterURL != nil)
        if didRefresh {
            let targetURL = isVariant ? (refreshedExactURI ?? exactURI ?? refreshedMasterURL ?? masterURL) : (refreshedMasterURL ?? resource.url)
            let baseContext = candidateContext ?? resource.requestContext
            let effectivePageURL = baseContext?.pageURL ?? currentURL ?? URL(string: "about:blank") ?? URL(fileURLWithPath: "/")
            let effectiveUserAgent = baseContext?.userAgent ?? BrowserViewModel.defaultDesktopUserAgent
            let effectiveCookies = baseContext?.cookies ?? []
            let effectiveCustomHeaders = baseContext?.customHeaders ?? [:]
            let effectiveAllowedOrigins = baseContext?.allowedCredentialOrigins ?? []
            let reconstructedContext = BrowserRequestContext(
                url: targetURL,
                pageURL: effectivePageURL,
                userAgent: effectiveUserAgent,
                cookies: effectiveCookies,
                customHeaders: effectiveCustomHeaders,
                captureDate: Date(),
                source: baseContext?.source ?? .webpageResource,
                allowedCredentialOrigins: effectiveAllowedOrigins
            )

            let updatedPreferences: HLSVariantSelectionPreferences? = {
                if let currentPrefs = resource.hlsVariantPreferences {
                    return HLSVariantSelectionPreferences(
                        maximumBandwidth: currentPrefs.maximumBandwidth,
                        maximumWidth: currentPrefs.maximumWidth,
                        maximumHeight: currentPrefs.maximumHeight,
                        exactURI: refreshedExactURI ?? currentPrefs.exactURI
                    )
                }
                return nil
            }()

            let updated = WebpageResource(
                id: resource.id,
                url: isVariant ? (refreshedMasterURL ?? resource.url) : (refreshedMasterURL ?? resource.url),
                title: resource.title,
                suggestedFilename: resource.suggestedFilename,
                resourceType: resource.resourceType,
                mimeType: resource.mimeType,
                estimatedSize: resource.estimatedSize,
                isSupported: resource.isSupported,
                unsupportedReason: resource.unsupportedReason,
                requestContext: reconstructedContext,
                manifestText: resource.manifestText,
                hlsVariantPreferences: updatedPreferences ?? resource.hlsVariantPreferences,
                dashVideoRepresentationID: resource.dashVideoRepresentationID,
                dashAudioRepresentationID: resource.dashAudioRepresentationID,
                dashTextRepresentationID: resource.dashTextRepresentationID,
                isDRMProtected: resource.isDRMProtected,
                drmProtectionType: resource.drmProtectionType,
                discoveredAt: resource.discoveredAt,
                isLive: resource.isLive
            )

            if let currentItem = variantStreamItems[resource.id] {
                variantStreamItems[resource.id] = HLSVariantStreamItem(
                    id: currentItem.id,
                    masterURL: refreshedMasterURL ?? currentItem.masterURL,
                    variantURL: refreshedExactURI ?? currentItem.variantURL,
                    bandwidth: currentItem.bandwidth,
                    resolution: currentItem.resolution,
                    qualityLabel: currentItem.qualityLabel,
                    resolutionText: currentItem.resolutionText,
                    bitrateText: currentItem.bitrateText,
                    hasAudio: currentItem.hasAudio,
                    audioText: currentItem.audioText,
                    hasSubtitles: currentItem.hasSubtitles,
                    subtitleText: currentItem.subtitleText,
                    codecs: currentItem.codecs,
                    videoCodec: currentItem.videoCodec,
                    estimatedSizeBytes: currentItem.estimatedSizeBytes,
                    estimatedSizeText: currentItem.estimatedSizeText,
                    isLive: currentItem.isLive,
                    isIFrameOnly: currentItem.isIFrameOnly,
                    isLowLatency: currentItem.isLowLatency
                )
            }

            var updatedResources = discoveredResources
            if let idx = updatedResources.firstIndex(where: { $0.id == resource.id }) {
                updatedResources[idx] = updated
                discoveredResources = updatedResources
            }

            promptDownloadFromInspector(for: updated)
            return
        }

        inspectCurrentPageResources()
    }

    public func executeDecision(_ decision: BrowserDownloadDecision) {
        switch decision.action {
        case .streaming(let manifestURL, _, let suggestedFilename, let cachedText, let requestContext):
            let res = WebpageResource(
                url: manifestURL,
                title: decision.candidate.suggestedFilename.isEmpty ? suggestedFilename : decision.candidate.suggestedFilename,
                suggestedFilename: suggestedFilename,
                resourceType: .video,
                requestContext: requestContext ?? decision.candidate.requestContext,
                manifestText: cachedText,
                hlsVariantPreferences: nil
            )
            self.presentQualityPicker(for: res)

        case .mseCapture(let candidate):
            #if canImport(WebKit) && !APP_STORE
            self.startMSECapture(candidate)
            #else
            self.mseCaptureErrorMessage = "MSE capture is unavailable in this build."
            #endif

        case .blobExport(let candidate):
            #if canImport(WebKit) && !APP_STORE
            self.exportBlobCandidate(candidate)
            #else
            self.blobCaptureErrorMessage = "Blob export is unavailable in this build."
            #endif

        case .direct(let url, let suggestedFilename, _, _, let requestContext):
            if decision.candidate.kind == .directMedia {
                do {
                    let plan = try DirectMediaTransferPlanner.makePlan(candidate: decision.candidate)
                    self.promptDownload(
                        for: plan.transferURL,
                        suggestedFilename: plan.filename,
                        requestContext: plan.requestContext
                    )
                } catch {
                    self.resourceScanError = error.localizedDescription
                }
            } else {
                self.promptDownload(
                    for: url,
                    suggestedFilename: suggestedFilename,
                    requestContext: requestContext
                )
            }

        case .protectedMedia(let reason):
            self.streamingErrorMessage = reason
            self.blobCaptureErrorMessage = reason
            self.mseCaptureErrorMessage = reason

        case .unsupported(let reason):
            self.streamingErrorMessage = reason
            self.blobCaptureErrorMessage = reason
            self.mseCaptureErrorMessage = reason
        }
    }

    public func recordFailedResourceDownload(
        url: URL,
        filename: String,
        reason: String,
        mimeType: String? = nil
    ) {
        let trimmedName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty
            ? (BrowserURLResolver.suggestedFilename(from: url).isEmpty ? "download" : BrowserURLResolver.suggestedFilename(from: url))
            : trimmedName
        Task { @MainActor [weak self] in
            await self?.downloadDelegate?.recordFailedBrowserDownload(
                url: url,
                filename: resolvedName,
                reason: reason,
                mimeType: mimeType
            )
        }
    }

    public func promptStreamingDownload(
        for resource: WebpageResource,
        customFilename: String? = nil,
        transportPolicy: HTTPTransportPolicy? = nil
    ) {
        PipelineLogger.shared.log("[HLS Pipeline] promptStreamingDownload invoked for resource: \(resource.url.absoluteString)")
        let requestedFilename = (customFilename?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (resource.suggestedFilename.isEmpty ? resource.title : resource.suggestedFilename)
        if let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            self.activeStreamingFilename = custom
        } else if !resource.suggestedFilename.isEmpty {
            self.activeStreamingFilename = resource.suggestedFilename
        }
        guard resource.isStreamingManifest || resource.url.pathExtension.lowercased() == "m3u8" || resource.url.pathExtension.lowercased() == "mpd" else {
            let errorMsg = "This resource is not a recognized HLS or DASH manifest."
            PipelineLogger.shared.log("[HLS Pipeline] \(errorMsg)")
            streamingErrorMessage = errorMsg
            blobCaptureErrorMessage = errorMsg
            recordFailedResourceDownload(url: resource.url, filename: requestedFilename, reason: errorMsg, mimeType: resource.mimeType)
            return
        }
        let effectiveOrchestrator = streamingOrchestrator ?? (downloadDelegate as? DownloadManagerViewModel)?.streamingOrchestrator
        guard let orchestrator = effectiveOrchestrator else {
            let errorMsg = "Streaming downloads are unavailable: StreamingDownloadOrchestrator is nil."
            PipelineLogger.shared.log("[HLS Pipeline] \(errorMsg)")
            streamingErrorMessage = errorMsg
            blobCaptureErrorMessage = errorMsg
            recordFailedResourceDownload(url: resource.url, filename: requestedFilename, reason: errorMsg, mimeType: resource.mimeType)
            return
        }
        guard !isPreparingStreaming else {
            PipelineLogger.shared.log("[HLS Pipeline] Streaming download is already preparing.")
            return
        }

        isShowingResourceInspector = false
        isShowingStreamingConfirmation = false
        isPreparingStreaming = true
        streamingErrorMessage = nil
        streamingProposal = nil
        streamingProgress = nil

        let preparingID = "stream-prep-\(UUID().uuidString.lowercased())"

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.downloadDelegate?.beginPreparingBrowserDownload(
                id: preparingID,
                url: resource.url,
                filename: requestedFilename,
                mimeType: resource.mimeType
            )
            do {
                #if canImport(WebKit)
                let sessionSnapshot: BrowserSessionSnapshot?
                if let wv = self.webView {
                    sessionSnapshot = await DownloadRequestEnricher.snapshot(from: wv)
                } else {
                    sessionSnapshot = nil
                }
                #else
                let sessionSnapshot: BrowserSessionSnapshot? = nil
                #endif
                PipelineLogger.shared.log("[HLS Pipeline] Setting active BrowserViewModel as urlResolver on orchestrator...")
                await orchestrator.setURLResolver(self)
                var effectiveResource = resource
                if effectiveResource.manifestText == nil || effectiveResource.manifestText?.isEmpty == true {
                    if let cachedText = self.discoveredResources.first(where: { $0.url == resource.url })?.manifestText, !cachedText.isEmpty {
                        effectiveResource = WebpageResource(
                            id: effectiveResource.id,
                            url: effectiveResource.url,
                            title: effectiveResource.title,
                            suggestedFilename: effectiveResource.suggestedFilename,
                            resourceType: effectiveResource.resourceType,
                            mimeType: effectiveResource.mimeType,
                            estimatedSize: effectiveResource.estimatedSize,
                            isSupported: effectiveResource.isSupported,
                            unsupportedReason: effectiveResource.unsupportedReason,
                            requestContext: effectiveResource.requestContext,
                            manifestText: cachedText,
                            hlsVariantPreferences: effectiveResource.hlsVariantPreferences,
                            dashVideoRepresentationID: effectiveResource.dashVideoRepresentationID,
                            dashAudioRepresentationID: effectiveResource.dashAudioRepresentationID,
                            dashTextRepresentationID: effectiveResource.dashTextRepresentationID,
                            isDRMProtected: effectiveResource.isDRMProtected,
                            drmProtectionType: effectiveResource.drmProtectionType,
                            discoveredAt: effectiveResource.discoveredAt,
                            isLive: effectiveResource.isLive
                        )
                    } else if let cachedText = self.mediaCandidates.first(where: { $0.url == resource.url })?.cachedManifestText, !cachedText.isEmpty {
                        effectiveResource = WebpageResource(
                            id: effectiveResource.id,
                            url: effectiveResource.url,
                            title: effectiveResource.title,
                            suggestedFilename: effectiveResource.suggestedFilename,
                            resourceType: effectiveResource.resourceType,
                            mimeType: effectiveResource.mimeType,
                            estimatedSize: effectiveResource.estimatedSize,
                            isSupported: effectiveResource.isSupported,
                            unsupportedReason: effectiveResource.unsupportedReason,
                            requestContext: effectiveResource.requestContext,
                            manifestText: cachedText,
                            hlsVariantPreferences: effectiveResource.hlsVariantPreferences,
                            dashVideoRepresentationID: effectiveResource.dashVideoRepresentationID,
                            dashAudioRepresentationID: effectiveResource.dashAudioRepresentationID,
                            dashTextRepresentationID: effectiveResource.dashTextRepresentationID,
                            isDRMProtected: effectiveResource.isDRMProtected,
                            drmProtectionType: effectiveResource.drmProtectionType,
                            discoveredAt: effectiveResource.discoveredAt,
                            isLive: effectiveResource.isLive
                        )
                    }
                }

                // If no specific variant was pre-selected, inspect the manifest first.
                // When multiple quality variants exist (e.g. 1080p, 720p, 480p, audio),
                // present the interactive StreamQualityPickerSheet so user can choose.
                if resource.hlsVariantPreferences == nil && resource.dashVideoRepresentationID == nil && resource.dashTextRepresentationID == nil && !self.isShowingQualityPicker {
                    do {
                        let options = try await StreamQualityInspector.inspect(
                            manifestText: effectiveResource.manifestText ?? "",
                            url: effectiveResource.url,
                            mimeType: effectiveResource.mimeType,
                            requestContext: effectiveResource.requestContext
                        )
                        if options.count > 1 {
                            PipelineLogger.shared.log("[HLS Pipeline] Discovered \(options.count) variants. Presenting StreamQualityPickerSheet...")
                            self.isPreparingStreaming = false
                            await self.downloadDelegate?.completePreparingBrowserDownload(id: preparingID)
                            self.presentQualityPicker(for: effectiveResource, preloadedOptions: options)
                            return
                        }
                    } catch {
                        PipelineLogger.shared.log("[HLS Pipeline] Quality inspection note: \(error.localizedDescription). Trying in-page browser fetch...")
                        if effectiveResource.manifestText == nil || effectiveResource.manifestText?.isEmpty == true {
                            if let jsManifest = try? await self.fetchManifestText(from: effectiveResource.url, maxBytes: 10 * 1024 * 1024),
                               !jsManifest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                effectiveResource = WebpageResource(
                                    id: effectiveResource.id,
                                    url: effectiveResource.url,
                                    title: effectiveResource.title,
                                    suggestedFilename: effectiveResource.suggestedFilename,
                                    resourceType: effectiveResource.resourceType,
                                    mimeType: effectiveResource.mimeType,
                                    estimatedSize: effectiveResource.estimatedSize,
                                    isSupported: effectiveResource.isSupported,
                                    unsupportedReason: effectiveResource.unsupportedReason,
                                    requestContext: effectiveResource.requestContext,
                                    manifestText: jsManifest,
                                    hlsVariantPreferences: effectiveResource.hlsVariantPreferences,
                                    dashVideoRepresentationID: effectiveResource.dashVideoRepresentationID,
                                    dashAudioRepresentationID: effectiveResource.dashAudioRepresentationID,
                                    dashTextRepresentationID: effectiveResource.dashTextRepresentationID,
                                    isDRMProtected: effectiveResource.isDRMProtected,
                                    drmProtectionType: effectiveResource.drmProtectionType,
                                    discoveredAt: effectiveResource.discoveredAt,
                                    isLive: effectiveResource.isLive
                                )
                                if let jsOptions = try? await StreamQualityInspector.inspect(
                                    manifestText: jsManifest,
                                    url: effectiveResource.url,
                                    mimeType: effectiveResource.mimeType,
                                    requestContext: effectiveResource.requestContext
                                ), jsOptions.count > 1 {
                                    PipelineLogger.shared.log("[HLS Pipeline] Discovered \(jsOptions.count) variants via browser fetch. Presenting StreamQualityPickerSheet...")
                                    self.isPreparingStreaming = false
                                    await self.downloadDelegate?.completePreparingBrowserDownload(id: preparingID)
                                    self.presentQualityPicker(for: effectiveResource, preloadedOptions: jsOptions)
                                    return
                                }
                            }
                        }
                    }
                }

                if effectiveResource.isLive {
                    let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
                    let videosDir = docDir.appendingPathComponent("Downloads/Videos", isDirectory: true)
                    let rawFilename = self.activeStreamingFilename ?? (effectiveResource.suggestedFilename.isEmpty ? "live_stream.mp4" : effectiveResource.suggestedFilename)
                    let lastComponent = URL(fileURLWithPath: rawFilename).lastPathComponent
                    let sanitized = FilenameExtensionHelper.sanitizeFilename(lastComponent)
                    let effectiveFilename = sanitized.isEmpty ? "live_stream.mp4" : sanitized
                    let destination = videosDir.appendingPathComponent(effectiveFilename)
                    let req = LiveRecordingRequest(
                        manifestURL: effectiveResource.url,
                        manifestKind: (effectiveResource.url.pathExtension.lowercased() == "mpd") ? .dash : .hls,
                        destinationURL: destination,
                        title: effectiveFilename,
                        requestContext: effectiveResource.requestContext,
                        preferredQualityOption: nil
                    )
                    do {
                        try liveStreamRecorder.startRecording(request: req)
                        await self.downloadDelegate?.completePreparingBrowserDownload(id: preparingID)
                        self.downloadSuccessNotification = L10n.tr("Live stream recording started: %@", effectiveFilename)
                        self.isPreparingStreaming = false
                    } catch {
                        let errorMsg = L10n.tr("Live recording error: %@", error.localizedDescription)
                        self.streamingErrorMessage = errorMsg
                        self.isPreparingStreaming = false
                        await self.downloadDelegate?.failPreparingBrowserDownload(id: preparingID, reason: errorMsg)
                    }
                    return
                }

                PipelineLogger.shared.log("[HLS Pipeline] Creating StreamingManifestCandidate and preparing proposal with orchestrator...")
                let effectivePolicy = transportPolicy ?? self.preferredStreamingTransportPolicy ?? .background
                let candidate = try StreamingManifestCandidate(
                    resource: effectiveResource,
                    browserSessionSnapshot: sessionSnapshot,
                    transportPolicy: effectivePolicy
                )
                let proposal = try await orchestrator.prepare(candidate: candidate)
                PipelineLogger.shared.log("[HLS Pipeline] Proposal prepared successfully. Automatically starting streaming download in background...")
                self.streamingProposal = proposal
                self.isPreparingStreaming = false
                self.downloadSuccessNotification = "Streaming download started"
                self.executeStreamingProposal()
            } catch {
                let errorMsg: String
                if case StreamingDownloadOrchestratorError.unsupportedEncryption = error {
                    errorMsg = "Download Failed: This video is protected by DRM (Digital Rights Management) and cannot be downloaded."
                } else {
                    errorMsg = "Streaming preparation failed: \(error.localizedDescription)"
                }
                PipelineLogger.shared.log("[HLS Pipeline] \(errorMsg)")
                self.streamingErrorMessage = errorMsg
                self.blobCaptureErrorMessage = errorMsg
                self.downloadSuccessNotification = nil
                self.isPreparingStreaming = false
                await self.downloadDelegate?.failPreparingBrowserDownload(id: preparingID, reason: errorMsg)
            }
        }
    }

    public func executeStreamingProposal() {
        guard let proposal = streamingProposal,
              let orchestrator = streamingOrchestrator ?? (downloadDelegate as? DownloadManagerViewModel)?.streamingOrchestrator,
              activeStreamingTasks[proposal.transferID] == nil else { return }

        let customFilename = activeStreamingFilename
        streamingProposal = nil
        isExecutingStreaming = true
        isShowingStreamingConfirmation = false
        streamingErrorMessage = nil
        onDownloadInitiated?()
        let destination = streamingDestinationDirectoryURL
        let progressSink: @Sendable (StreamingTransferProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.streamingProgress = progress
            }
        }
        #if canImport(UIKit) && !os(watchOS)
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "DownloadEngineKit.streamingDownload") {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
        #endif
        let transferID = proposal.transferID
        let task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.activeStreamingTasks.removeValue(forKey: transferID)
                    self.isExecutingStreaming = !self.activeStreamingTasks.isEmpty
                }
                #if canImport(UIKit) && !os(watchOS)
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
                #endif
            }
            do {
                let completionMessage: String
                let tempAssemblyDir = destination
                    .appendingPathComponent(".assembly_temp_\(UUID().uuidString)", isDirectory: true)
                try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(destination)
                try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(tempAssemblyDir)

                if proposal.transportPolicy == .background, let bgManager = orchestrator.backgroundSessionManager {
                    PipelineLogger.shared.log("[BrowserView] Explicitly scheduling streaming proposal in background URLSession transport...")
                    do {
                        _ = try await orchestrator.scheduleBackgroundStreaming(
                        proposal: proposal,
                        destinationDirectory: tempAssemblyDir,
                        backgroundManager: bgManager
                    )
                    } catch is CancellationError {
                    } catch {
                        PipelineLogger.shared.log("[BrowserViewModel.swift] \(error.localizedDescription)")
                    }
                }

                switch proposal.manifest {
                case .hls(let transferPlan):
                    let filename: String
                    if let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                        filename = custom.hasSuffix(".mp4") ? custom : custom + ".mp4"
                    } else {
                        filename = HLSVODReconstructionPlanner.suggestedFilename(for: transferPlan)
                    }
                    let targetURL = destination.appendingPathComponent(filename, isDirectory: false)
                    _ = try await orchestrator.executeAndAssembleHLS(
                        proposal,
                        approved: true,
                        destinationDirectory: tempAssemblyDir,
                        outputURL: targetURL,
                        progress: progressSink
                    )
                    completionMessage = "Streaming download completed: \(filename)."
                case .dash(let transferPlan):
                    let filename: String
                    let isTextOnly = transferPlan.video == nil && transferPlan.audio == nil && transferPlan.text != nil
                    if let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                        if isTextOnly {
                            if custom.hasSuffix(".vtt") {
                                filename = custom
                            } else if custom.hasSuffix(".mp4") {
                                filename = (custom as NSString).deletingPathExtension + ".vtt"
                            } else {
                                filename = custom + ".vtt"
                            }
                        } else {
                            filename = custom.hasSuffix(".mp4") ? custom : custom + ".mp4"
                        }
                    } else {
                        filename = DASHVODReconstructionPlanner.suggestedFilename(for: transferPlan)
                    }
                    let targetURL = destination.appendingPathComponent(filename, isDirectory: false)
                    _ = try await orchestrator.executeAndAssembleDASH(
                        proposal,
                        approved: true,
                        destinationDirectory: tempAssemblyDir,
                        outputURL: targetURL,
                        progress: progressSink
                    )
                    completionMessage = "Streaming download completed: \(filename)."
                }

                // Streaming downloads are registered, tracked, and completed directly in DownloadEngine
                // through StreamingDownloadOrchestrator. Avoid calling importCompletedFile to prevent duplicates.

                guard let self else { return }
                self.downloadSuccessNotification = completionMessage
            } catch is CancellationError {
            } catch {
                let errorMsg = "Streaming download failed: \(error.localizedDescription)"
                PipelineLogger.shared.log("[HLS Pipeline] \(errorMsg)")
                self?.streamingErrorMessage = errorMsg
                self?.blobCaptureErrorMessage = errorMsg
            }
        }
        activeStreamingTasks[transferID] = task
        streamingExecutionTask = task
    }

    public func cancelStreamingDownload() {
        streamingExecutionTask?.cancel()
        streamingExecutionTask = nil
        for (transferID, task) in activeStreamingTasks {
            task.cancel()
            if let orchestrator = streamingOrchestrator {
                Task { await orchestrator.cancel(transferID: transferID) }
            }
        }
        activeStreamingTasks.removeAll()
        if let transferID = streamingProposal?.transferID,
           let orchestrator = streamingOrchestrator {
            Task { await orchestrator.cancel(transferID: transferID) }
        }
        isPreparingStreaming = false
        isExecutingStreaming = false
        isShowingStreamingConfirmation = false
    }

    /// Initiates a background streaming transfer for a specific manifest resource variant.
    public func startStreamingTransfer(
        for resource: WebpageResource,
        customFilename: String? = nil,
        sessionSnapshot: BrowserSessionSnapshot? = nil,
        transportPolicy: HTTPTransportPolicy? = nil
    ) {
        let effectiveOrchestrator = streamingOrchestrator ?? (downloadDelegate as? DownloadManagerViewModel)?.streamingOrchestrator
        guard let orchestrator = effectiveOrchestrator else {
            let errorMsg = "Streaming downloads are unavailable: StreamingDownloadOrchestrator is nil."
            streamingErrorMessage = errorMsg
            blobCaptureErrorMessage = errorMsg
            return
        }

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                await orchestrator.setURLResolver(self)
                let effectivePolicy = transportPolicy ?? self.preferredStreamingTransportPolicy ?? .background
                let candidate = try StreamingManifestCandidate(
                    resource: resource,
                    browserSessionSnapshot: sessionSnapshot,
                    transportPolicy: effectivePolicy
                )
                let proposal = try await orchestrator.prepare(candidate: candidate)
                let destination = self.streamingDestinationDirectoryURL
                let tempAssemblyDir = destination
                    .appendingPathComponent(".assembly_temp_\(UUID().uuidString)", isDirectory: true)
                try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(destination)
                try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(tempAssemblyDir)

                if proposal.transportPolicy == .background, let bgManager = orchestrator.backgroundSessionManager {
                    PipelineLogger.shared.log("[BrowserView] Explicitly scheduling streaming proposal in background URLSession transport...")
                    do {
                        _ = try await orchestrator.scheduleBackgroundStreaming(
                        proposal: proposal,
                        destinationDirectory: tempAssemblyDir,
                        backgroundManager: bgManager
                    )
                    } catch is CancellationError {
                    } catch {
                        PipelineLogger.shared.log("[BrowserViewModel.swift] \(error.localizedDescription)")
                    }
                }

                let targetFilename: String = {
                    let isTextOnly: Bool
                    if case .dash(let plan) = proposal.manifest {
                        isTextOnly = plan.video == nil && plan.audio == nil && plan.text != nil
                    } else {
                        isTextOnly = false
                    }
                    if let custom = customFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                        if isTextOnly {
                            if custom.hasSuffix(".vtt") { return custom }
                            if custom.hasSuffix(".mp4") { return (custom as NSString).deletingPathExtension + ".vtt" }
                            return custom + ".vtt"
                        }
                        return custom.hasSuffix(".mp4") ? custom : custom + ".mp4"
                    }
                    if !resource.suggestedFilename.isEmpty && resource.suggestedFilename != resource.url.lastPathComponent {
                        let f = resource.suggestedFilename
                        if isTextOnly || f.hasSuffix(".vtt") {
                            return f.hasSuffix(".vtt") ? f : (f as NSString).deletingPathExtension + ".vtt"
                        }
                        return f.hasSuffix(".mp4") ? f : f + ".mp4"
                    }
                    switch proposal.manifest {
                    case .hls(let plan): return HLSVODReconstructionPlanner.suggestedFilename(for: plan)
                    case .dash(let plan): return DASHVODReconstructionPlanner.suggestedFilename(for: plan)
                    }
                }()
                let targetURL = destination.appendingPathComponent(targetFilename, isDirectory: false)

                switch proposal.manifest {
                case .hls:
                    _ = try await orchestrator.executeAndAssembleHLS(
                        proposal,
                        approved: true,
                        destinationDirectory: tempAssemblyDir,
                        outputURL: targetURL,
                        progress: { _ in }
                    )
                case .dash:
                    _ = try await orchestrator.executeAndAssembleDASH(
                        proposal,
                        approved: true,
                        destinationDirectory: tempAssemblyDir,
                        outputURL: targetURL,
                        progress: { _ in }
                    )
                }
            } catch {
                let errorMsg = "Streaming transfer failed: \(error.localizedDescription)"
                PipelineLogger.shared.log("[HLS Pipeline] \(errorMsg)")
                self.streamingErrorMessage = errorMsg
            }
        }
    }

    /// Asynchronously inspects and expands streaming master manifests (HLS and DASH)
    /// into individual selectable video and audio quality resources directly in `discoveredResources`.
    public func expandStreamingManifests(in resources: [WebpageResource]? = nil, tabID: UUID? = nil) {
        let targets = resources ?? discoveredResources
        let targetTabID = tabID ?? activeTabID
        let pageTitle = targetTabID.flatMap { tabManager.tab(withID: $0)?.title } ?? self.pageTitle
#if !APP_STORE
        discoveryCoordinator.discoveredResources = discoveredResources
        discoveryCoordinator.variantStreamItems = variantStreamItems
        discoveryCoordinator.selectedResourceIDs = selectedResourceIDs
        discoveryCoordinator.expandStreamingManifests(in: targets, tabID: tabID, activeTabID: activeTabID, pageTitle: pageTitle)
#endif
    }

    // MARK: - Universal Download Preparation (Phase 4)

    /// Builds a `DownloadPreparationRequest` from the current browser download handoff or media state,
    /// preserving browser credentials, exact vs estimated size, MIME type, and conservative duplicate status.
    public func makeDownloadPreparationRequest() -> DownloadPreparationRequest {
        let effectiveURL = downloadCandidateURL ?? activeHandoff?.finalURL ?? activeDownloadResource?.url
        let originalURL = activeHandoff?.originalURL ?? effectiveURL
        let rawFilename = downloadCandidateFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFilename: String = {
            if !rawFilename.isEmpty { return rawFilename }
            if let handoffName = activeHandoff?.suggestedFilename, !handoffName.isEmpty { return handoffName }
            if let effectiveURL { return BrowserURLResolver.suggestedFilename(from: effectiveURL) }
            return ""
        }()
        let ext = (resolvedFilename as NSString).pathExtension.lowercased()
        let mime = activeHandoff?.mimeType ?? activeDownloadResource?.mimeType ?? activeDownloadCandidate?.mimeType

        let mode: DownloadPreparationMode = {
            if let targetID = resumeTargetTransferID {
                return .updateLink(transferID: targetID)
            }
            if let url = effectiveURL {
                let classification = StreamingManifestClassifier.classify(url: url, mimeType: mime)
                if classification.kind == .hls { return .hls }
                if classification.kind == .dash { return .dash }
            }
            if activeDownloadCandidate != nil {
                return .media
            }
            if activeHandoff != nil {
                return .browserHandoff
            }
            return .newHTTP
        }()

        let sizeEstimate: DownloadSizeEstimate = {
            if let exact = activeHandoff?.expectedContentLength, exact > 0 {
                return .exact(exact)
            }
            if let est = activeDownloadResource?.estimatedSize, est > 0 {
                return .estimated(est)
            }
            if let est = activeDownloadCandidate?.toWebpageResource()?.estimatedSize, est > 0 {
                return .estimated(est)
            }
            return .unknown
        }()

        let category = DownloadCategoryClassifier.classify(mimeType: mime, filename: resolvedFilename)
        let existingTransfers = downloadDelegate?.unifiedTransfersList ?? []
        let match = DownloadPreparationMatcher.match(url: effectiveURL, existingTransfers: existingTransfers)
        let context = downloadCandidateRequestContext ?? activeHandoff?.requestContext

        let qualityOptions: [DownloadPreparationQualityOption] = {
            guard let effectiveURL else { return [] }
            let targetKey = DownloadPreparationMatcher.canonicalComparisonKey(for: effectiveURL)
            if mode == .hls {
                let matchingVariants = variantStreamItems.values.filter { item in
                    !item.isIFrameOnly &&
                    DownloadPreparationMatcher.canonicalComparisonKey(for: item.masterURL) == targetKey
                }
                return matchingVariants
                    .sorted { $0.bandwidth > $1.bandwidth }
                    .map { item in
                    DownloadPreparationQualityOption(
                        id: item.id,
                        label: item.qualityLabel,
                        resolution: item.resolutionText,
                        bitrateBps: item.bandwidth > 0 ? Int64(item.bandwidth) : nil,
                        estimatedBytes: item.estimatedSizeBytes,
                        variantURL: item.variantURL
                    )
                }
            }
            if mode == .dash {
                let matchingReps = discoveredResources.compactMap { res -> DownloadPreparationQualityOption? in
                    guard let repID = res.dashVideoRepresentationID, !repID.isEmpty else { return nil }
                    let manifestURL = res.associatedManifestURL ?? res.url
                    guard DownloadPreparationMatcher.canonicalComparisonKey(for: manifestURL) == targetKey else { return nil }
                    let label = res.resolutionText ?? repID
                    return DownloadPreparationQualityOption(
                        id: repID,
                        label: label,
                        resolution: res.resolutionText,
                        bitrateBps: res.bitrate.map { Int64($0) },
                        estimatedBytes: res.estimatedSize,
                        variantURL: nil
                    )
                }
                return matchingReps
            }
            return []
        }()

        return DownloadPreparationRequest(
            mode: mode,
            sourceURL: originalURL,
            finalURL: effectiveURL,
            originatingPageURL: currentURL,
            suggestedFilename: resolvedFilename,
            detectedExtension: ext,
            mimeType: mime,
            category: category,
            sizeEstimate: sizeEstimate,
            requestContext: context,
            qualityOptions: qualityOptions,
            selectedQualityID: qualityOptions.first?.id,
            cachedManifestText: activeDownloadCandidate?.cachedManifestText,
            existingMatch: match,
            workerCount: max(1, downloadCandidateThreads),
            speedLimitKBps: Int64(downloadCandidateSpeedLimitKBps.trimmingCharacters(in: .whitespacesAndNewlines)),
            autoStart: true
        )
    }

    /// Executes a confirmed `DownloadPreparationRequest` using the existing HTTP, streaming, or recovery engines,
    /// preserving cookies, User-Agent, Referer, custom headers, and explicit extension overrides.
    public func confirmPreparedDownload(_ request: DownloadPreparationRequest) async throws {
        guard let url = request.effectiveURL else {
            throw URLError(.badURL)
        }
        let finalFilename = Self.resolvedFilename(
            base: request.suggestedFilename,
            extensionOverride: request.detectedExtension
        )
        let headers = request.requestContext?.effectiveHeaders(for: url) ?? [:]

        // 1. Expired-link recovery: forward refreshed headers into recovery manager; never fall through to new download
        if case .updateLink(let targetID) = request.mode {
            guard let rm = recoveryManager else {
                throw NSError(
                    domain: "SwiftDownloadEngine.Recovery",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Download recovery is unavailable for this session."]
                )
            }
            try await rm.updateDownloadLink(
                transferID: targetID,
                newURLText: url.absoluteString,
                newHeaders: headers.isEmpty ? nil : headers,
                isHLS: request.executionEngine == .streamingHLS
            )
            resumeTargetTransferID = nil
            resumeTargetTransferName = nil
            activeHandoff = nil
            activeDownloadCandidate = nil
            activeDownloadResource = nil
            onDownloadInitiated?()
            return
        }

        // 2. Streaming manifests (HLS / DASH): route through existing StreamingDownloadOrchestrator
        if request.executionEngine == .streamingHLS || request.executionEngine == .streamingDASH {
            let resolvedStreamName = finalFilename.isEmpty ? BrowserURLResolver.suggestedFilename(from: url) : finalFilename
            let selectedOption = request.qualityOptions.first { $0.id == request.selectedQualityID }
            let targetStreamURL = (request.executionEngine == .streamingHLS ? selectedOption?.variantURL : nil) ?? url
            let targetKey = DownloadPreparationMatcher.canonicalComparisonKey(for: targetStreamURL)
            let selectedDASHRepID = (request.executionEngine == .streamingDASH) ? request.selectedQualityID : nil

            let resource: WebpageResource = {
                if request.executionEngine == .streamingHLS,
                   let existing = activeDownloadResource,
                   DownloadPreparationMatcher.canonicalComparisonKey(for: existing.url) == targetKey {
                    return existing
                }
                if request.executionEngine == .streamingDASH,
                   let existing = activeDownloadResource,
                   DownloadPreparationMatcher.canonicalComparisonKey(for: existing.url) == targetKey,
                   existing.dashVideoRepresentationID == selectedDASHRepID {
                    return existing
                }
                return WebpageResource(
                    url: targetStreamURL,
                    title: resolvedStreamName,
                    suggestedFilename: resolvedStreamName,
                    resourceType: .video,
                    mimeType: request.mimeType,
                    requestContext: request.requestContext,
                    manifestText: (activeDownloadResource == nil && targetStreamURL == url) ? request.cachedManifestText : nil,
                    dashVideoRepresentationID: selectedDASHRepID
                )
            }()
            startStreamingTransfer(
                for: resource,
                customFilename: finalFilename.isEmpty ? nil : finalFilename,
                sessionSnapshot: nil
            )
            activeHandoff = nil
            activeDownloadCandidate = nil
            activeDownloadResource = nil
            onDownloadInitiated?()
            return
        }

        // 3. Direct HTTP download: route through existing DownloadEngine
        let speedLimitBps = request.speedLimitKBps.flatMap { $0 > 0 ? $0 * 1024 : nil }
        guard let delegate = downloadDelegate else { return }
        try await delegate.handleDownloadRequest(
            url: url,
            filename: finalFilename.isEmpty ? nil : finalFilename,
            threadCount: max(1, request.workerCount),
            speedLimitBytesPerSecond: speedLimitBps,
            headers: headers,
            category: request.category,
            autoStart: request.autoStart
        )
        activeHandoff = nil
        activeDownloadCandidate = nil
        activeDownloadResource = nil
        onDownloadInitiated?()
    }

    /// Retries a failed existing transfer through the recovery manager without leaving the page.
    public func retryPreparedDownload(transferID: String) async throws {
        guard let rm = recoveryManager else {
            throw URLError(.cannotLoadFromNetwork)
        }
        try await rm.retry(transferID: transferID)
        onDownloadInitiated?()
    }

    /// Handles the single contextual Preview button without creating a download or changing queue state.
    /// Audio, video, HLS, and DASH stream through `LIDPlayerView` with browser credentials preserved.
    public func previewPreparedDownload(route: DownloadPreviewRoute, request: DownloadPreparationRequest) {
        let title = request.suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (request.effectiveURL?.lastPathComponent ?? "Preview")
            : request.suggestedFilename

        switch route {
        case .video(let url, let ctx), .audio(let url, let ctx):
            let headers = ctx?.effectiveHeaders(for: url) ?? [:]
            previewPlayerSource = IdentifiablePlayerSource(
                source: .networkStream(url: url, headers: headers, title: title)
            )
        case .hls(let url, let ctx):
            previewPlayerSource = IdentifiablePlayerSource(
                source: .hlsStream(url: url, variantPreferences: nil, title: title, requestContext: ctx)
            )
        case .dash(let url, let ctx):
            previewPlayerSource = IdentifiablePlayerSource(
                source: .dashStream(manifestURL: url, selectedRepresentationID: request.selectedQualityID, title: title, requestContext: ctx)
            )
        case .image(let url), .pdf(let url), .document(let url):
            let headers = request.requestContext?.effectiveHeaders(for: url) ?? [:]
            previewWebItem = DownloadWebPreviewItem(url: url, title: title, headers: headers)
        case .archive, .unavailable:
            break
        }
    }

    static func resolvedFilename(base: String, extensionOverride: String) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExt = extensionOverride
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !trimmedBase.isEmpty else { return "" }
        guard !trimmedExt.isEmpty else { return trimmedBase }
        let currentExt = (trimmedBase as NSString).pathExtension.lowercased()
        if currentExt == trimmedExt {
            return trimmedBase
        }
        let stem = currentExt.isEmpty ? trimmedBase : (trimmedBase as NSString).deletingPathExtension
        guard !stem.isEmpty else { return trimmedBase }
        return "\(stem).\(trimmedExt)"
    }

}
#endif
