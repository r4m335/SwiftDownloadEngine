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


extension BrowserViewModel {
        // MARK: - Interactive Stream Quality Picker (Phase 3 Milestone 3.1)

    public func presentQualityPicker(for resource: WebpageResource, preloadedOptions: [StreamQualityOption]? = nil) {
        qualityPickerTargetResource = resource
        qualityPickerTargetCandidate = resource
        let baseFilename = resource.suggestedFilename.isEmpty
            ? BrowserURLResolver.suggestedFilename(from: resource.url)
            : resource.suggestedFilename
        qualityPickerFilename = baseFilename
        selectedQualityOption = nil
        qualityInspectionError = nil
        isShowingQualityPicker = true

        if let preloaded = preloadedOptions, !preloaded.isEmpty {
            self.qualityPickerOptions = preloaded
            self.selectedQualityOption = preloaded.first
            self.isInspectingQualities = false
            return
        }

        qualityPickerOptions = []
        isInspectingQualities = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let options = try await StreamQualityInspector.inspect(
                    manifestText: resource.manifestText ?? "",
                    url: resource.url,
                    mimeType: resource.mimeType,
                    requestContext: resource.requestContext
                )
                self.qualityPickerOptions = options
                self.selectedQualityOption = options.first
                self.isInspectingQualities = false
            } catch {
                self.qualityInspectionError = error.localizedDescription
                self.isInspectingQualities = false
            }
        }
    }

    public func selectQualityOption(_ option: StreamQualityOption) {
        selectedQualityOption = option
        let base = (qualityPickerFilename as NSString).deletingPathExtension
        if option.isAudioOnly {
            qualityPickerFilename = "\(base).m4a"
        } else {
            qualityPickerFilename = "\(base).mp4"
        }
    }

    public func confirmQualitySelectionAndDownload() {
        isShowingQualityPicker = false
        let filename = qualityPickerFilename.trimmingCharacters(in: .whitespacesAndNewlines)

        if let resource = qualityPickerTargetResource {
            var prefs = resource.hlsVariantPreferences
            var targetURL = resource.url
            if let selected = selectedQualityOption {
                if selected.manifestKind == .hls {
                    if selected.isAudioOnly {
                        targetURL = selected.uri
                        prefs = nil
                    } else {
                        prefs = HLSVariantSelectionPreferences(
                            maximumBandwidth: Int(selected.bandwidth),
                            maximumWidth: selected.resolution?.width,
                            maximumHeight: selected.resolution?.height,
                            exactURI: selected.uri
                        )
                    }
                }
            }

            let isAudio = selectedQualityOption?.isAudioOnly == true
            let isText = selectedQualityOption?.dashTextRepresentationID != nil || selectedQualityOption?.label.lowercased().contains("subtitle") == true || selectedQualityOption?.label.lowercased().contains("caption") == true
            let effectiveFilename: String
            if !filename.isEmpty {
                effectiveFilename = filename
            } else {
                let fallback = !resource.suggestedFilename.isEmpty
                    ? resource.suggestedFilename
                    : (isText ? "subtitles.vtt" : (isAudio ? "audio.m4a" : "video.mp4"))
                effectiveFilename = applyRenameTemplateIfEnabled(
                    fallbackFilename: fallback,
                    url: targetURL,
                    resolutionHeight: selectedQualityOption?.resolution?.height
                )
            }

            let configuredResource = WebpageResource(
                id: resource.id,
                url: targetURL,
                title: effectiveFilename,
                suggestedFilename: effectiveFilename,
                resourceType: isText ? .other : (isAudio ? .audio : .video),
                mimeType: resource.mimeType,
                estimatedSize: selectedQualityOption?.estimatedSizeBytes ?? resource.estimatedSize,
                isSupported: selectedQualityOption?.isLive != true && resource.isSupported,
                unsupportedReason: selectedQualityOption?.isLive == true ? "Live stream recording required; VOD download unsupported for live/event manifests" : resource.unsupportedReason,
                requestContext: resource.requestContext,
                manifestText: (targetURL == resource.url) ? resource.manifestText : nil,
                hlsVariantPreferences: prefs,
                dashVideoRepresentationID: selectedQualityOption?.dashVideoRepresentationID,
                dashAudioRepresentationID: selectedQualityOption?.dashAudioRepresentationID,
                dashTextRepresentationID: selectedQualityOption?.dashTextRepresentationID,
                isDRMProtected: resource.isDRMProtected,
                drmProtectionType: resource.drmProtectionType,
                discoveredAt: resource.discoveredAt,
                isLive: selectedQualityOption?.isLive ?? resource.isLive
            )

            if selectedQualityOption?.isLive == true {
                let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
                let videosDir = docDir.appendingPathComponent("Downloads/Videos", isDirectory: true)
                let destination = videosDir.appendingPathComponent(effectiveFilename)
                let req = LiveRecordingRequest(
                    manifestURL: targetURL,
                    manifestKind: selectedQualityOption?.manifestKind ?? .hls,
                    destinationURL: destination,
                    title: effectiveFilename,
                    requestContext: resource.requestContext,
                    preferredQualityOption: selectedQualityOption
                )
                do {
                    try liveStreamRecorder.startRecording(request: req)
                    self.downloadSuccessNotification = L10n.tr("Live stream recording started: %@", effectiveFilename)
                } catch {
                    self.streamingErrorMessage = L10n.tr("Live recording error: %@", error.localizedDescription)
                }
                return
            }

            promptStreamingDownload(for: configuredResource, customFilename: effectiveFilename)
        } else if let candidate = qualityPickerTargetCandidate, let url = candidate.httpURL ?? URL(string: candidate.rawURL) {
            var prefs: HLSVariantSelectionPreferences? = nil
            var targetURL = url
            if let selected = selectedQualityOption {
                if selected.manifestKind == .hls {
                    if selected.isAudioOnly {
                        targetURL = selected.uri
                        prefs = nil
                    } else {
                        prefs = HLSVariantSelectionPreferences(
                            maximumBandwidth: Int(selected.bandwidth),
                            maximumWidth: selected.resolution?.width,
                            maximumHeight: selected.resolution?.height,
                            exactURI: selected.uri
                        )
                    }
                }
            }

            let isAudio = selectedQualityOption?.isAudioOnly == true
            let isText = selectedQualityOption?.dashTextRepresentationID != nil || selectedQualityOption?.label.lowercased().contains("subtitle") == true || selectedQualityOption?.label.lowercased().contains("caption") == true
            let effectiveFilename: String
            if !filename.isEmpty {
                effectiveFilename = filename
            } else {
                let fallback = !candidate.suggestedFilename.isEmpty
                    ? candidate.suggestedFilename
                    : (isText ? "subtitles.vtt" : (isAudio ? "audio.m4a" : "video.mp4"))
                effectiveFilename = applyRenameTemplateIfEnabled(
                    fallbackFilename: fallback,
                    url: targetURL,
                    resolutionHeight: selectedQualityOption?.resolution?.height
                )
            }

            if selectedQualityOption?.isLive == true {
                let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
                let videosDir = docDir.appendingPathComponent("Downloads/Videos", isDirectory: true)
                let destination = videosDir.appendingPathComponent(effectiveFilename)
                let req = LiveRecordingRequest(
                    manifestURL: targetURL,
                    manifestKind: selectedQualityOption?.manifestKind ?? .hls,
                    destinationURL: destination,
                    title: effectiveFilename,
                    requestContext: candidate.requestContext,
                    preferredQualityOption: selectedQualityOption
                )
                do {
                    try liveStreamRecorder.startRecording(request: req)
                    self.downloadSuccessNotification = L10n.tr("Live stream recording started: %@", effectiveFilename)
                } catch {
                    self.streamingErrorMessage = L10n.tr("Live recording error: %@", error.localizedDescription)
                }
                return
            }

            let configuredResource = WebpageResource(
                id: candidate.id,
                url: targetURL,
                title: effectiveFilename,
                suggestedFilename: effectiveFilename,
                resourceType: isText ? .other : (isAudio ? .audio : .video),
                mimeType: candidate.mimeType,
                estimatedSize: selectedQualityOption?.estimatedSizeBytes,
                isSupported: true,
                requestContext: candidate.requestContext,
                manifestText: (targetURL == url) ? candidate.cachedManifestText : nil,
                hlsVariantPreferences: prefs,
                dashVideoRepresentationID: selectedQualityOption?.dashVideoRepresentationID,
                dashAudioRepresentationID: selectedQualityOption?.dashAudioRepresentationID,
                dashTextRepresentationID: selectedQualityOption?.dashTextRepresentationID
            )

            promptStreamingDownload(for: configuredResource, customFilename: effectiveFilename)
        }
    }

    private func applyRenameTemplateIfEnabled(
        fallbackFilename: String,
        url: URL,
        resolutionHeight: Int?
    ) -> String {
        let settings = AppSettings.load()
        guard settings.enableRenameTemplate else { return fallbackFilename }
        let resolutionLabel = resolutionHeight.map { "\($0)p" }
        let titleValue = pageTitle.isEmpty ? nil : pageTitle
        let host = currentURL?.host ?? url.host
        return DownloadRenameTemplate.render(
            template: settings.renameTemplate,
            context: DownloadRenameContext(
                title: titleValue,
                resolution: resolutionLabel,
                domain: host,
                originalFilename: fallbackFilename
            )
        )
    }

    // MARK: - Native Content Blocking & Shields (Phase 3 Milestone 3.2)

    /// Single source of truth: true when at least one of the four global shield filters is enabled.
    public var hasAnyGlobalShieldEnabled: Bool {
        isAdBlockerEnabled || isTrackerBlockerEnabled || isAnnoyanceBlockerEnabled || isPopupBlockerEnabled
    }

    /// True when all four global shield filters are enabled.
    public var areAllGlobalShieldsEnabled: Bool {
        isAdBlockerEnabled && isTrackerBlockerEnabled && isAnnoyanceBlockerEnabled && isPopupBlockerEnabled
    }

    /// Effective protection state for the current website: false when all global filters
    /// are disabled or when the current website is whitelisted.
    public var isCurrentSiteShieldActive: Bool {
        hasAnyGlobalShieldEnabled && !isCurrentSiteWhitelisted
    }

    public func isDomainShieldDisabled(_ host: String?, for tabID: UUID?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        let resolvedID = tabID ?? activeTabID
        if let id = resolvedID,
           let tab = tabManager.tab(withID: id),
           BrowserDomainMatcher.isDomainWhitelisted(host, in: Array(tab.shieldDisabledDomains)) {
            return true
        }
        return BrowserDomainMatcher.isDomainWhitelisted(host, in: Array(adBlockerWhitelistedDomains))
    }

    public var isCurrentSiteWhitelisted: Bool {
        isDomainShieldDisabled(currentURL?.host, for: activeTabID)
    }

    public var currentDomainDisplayName: String {
        guard let host = currentURL?.host else { return "Current Website" }
        return BrowserDomainMatcher.normalizeDomain(host)
    }

    public func toggleShieldForCurrentSite() {
        guard let tabID = activeTabID,
              var tab = tabManager.tab(withID: tabID),
              let host = currentURL?.host else { return }
        let domain = BrowserDomainMatcher.normalizeDomain(host)
        if tab.shieldDisabledDomains.contains(domain) {
            tab.shieldDisabledDomains.remove(domain)
        } else if adBlockerWhitelistedDomains.contains(domain) {
            // Also clear any legacy global whitelist entry if user explicitly re-enables shields.
            adBlockerWhitelistedDomains.remove(domain)
            persistShieldSettings()
        } else {
            tab.shieldDisabledDomains.insert(domain)
        }
        _ = tabManager.updateTab(tab)
        publishTabState()
        updateActiveTabBlocker()
        reload()
    }

    public func setAdBlockerEnabled(_ enabled: Bool) {
        isAdBlockerEnabled = enabled
        persistShieldSettings()
        updateActiveTabBlocker()
    }

    public func setTrackerBlockerEnabled(_ enabled: Bool) {
        isTrackerBlockerEnabled = enabled
        persistShieldSettings()
        updateActiveTabBlocker()
    }

    public func setAnnoyanceBlockerEnabled(_ enabled: Bool) {
        isAnnoyanceBlockerEnabled = enabled
        persistShieldSettings()
        updateActiveTabBlocker()
    }

    public func setCookiePolicy(_ policy: BrowserCookiePolicy) {
        cookiePolicy = policy
        persistShieldSettings()
        updateActiveTabBlocker()
    }

    public func setPopupBlockerEnabled(_ enabled: Bool) {
        isPopupBlockerEnabled = enabled
        persistShieldSettings()
    }

    public func persistShieldSettings() {
        var current = AppSettings.load()
        current.isAdBlockerEnabled = isAdBlockerEnabled
        current.isTrackerBlockerEnabled = isTrackerBlockerEnabled
        current.isAnnoyanceBlockerEnabled = isAnnoyanceBlockerEnabled
        current.cookiePolicy = cookiePolicy
        current.isPopupBlockerEnabled = isPopupBlockerEnabled
        current.adBlockerWhitelistedDomains = Array(adBlockerWhitelistedDomains)
        current.redirectBlockedDomains = Array(redirectBlockedDomains).sorted()
        current.redirectAllowedDomains = Array(redirectAllowedDomains).sorted()
        current.save()
        if let vm = downloadDelegate as? DownloadManagerViewModel {
            vm.appSettings = current
        }
    }

    public func updateActiveTabBlocker() {
        #if canImport(WebKit)
        guard let webView = self.webView else { return }
        contentBlocker.update(
            for: webView,
            isAdBlockerEnabled: isAdBlockerEnabled,
            isTrackerBlockerEnabled: isTrackerBlockerEnabled,
            isAnnoyanceBlockerEnabled: isAnnoyanceBlockerEnabled,
            cookiePolicy: cookiePolicy,
            isCurrentDomainWhitelisted: isCurrentSiteWhitelisted
        )
        #endif
    }

    public func reloadSettings(from providedSettings: AppSettings? = nil) {
        let currentSettings = providedSettings ?? (downloadDelegate as? DownloadManagerViewModel)?.appSettings ?? AppSettings.load()
        self.isAdBlockerEnabled = currentSettings.isAdBlockerEnabled
        self.isTrackerBlockerEnabled = currentSettings.isTrackerBlockerEnabled
        self.isAnnoyanceBlockerEnabled = currentSettings.isAnnoyanceBlockerEnabled
        self.cookiePolicy = currentSettings.cookiePolicy
        self.isPopupBlockerEnabled = currentSettings.isPopupBlockerEnabled
        #if !APP_STORE
        self.isResourceGrabberEnabled = currentSettings.enableResourceGrabber
        #else
        self.isResourceGrabberEnabled = false
        #endif
        self.adBlockerWhitelistedDomains = Set(currentSettings.adBlockerWhitelistedDomains)
        self.redirectBlockedDomains = Set(currentSettings.redirectBlockedDomains)
        self.redirectAllowedDomains = Set(currentSettings.redirectAllowedDomains)
        self.selectedSearchEngine = currentSettings.browserSearchEngine
        self.activeSearchEngineID = currentSettings.activeSearchEngineID
        self.customSearchEngines = currentSettings.customSearchEngines
        self.browserHomepage = currentSettings.browserHomepage
        self.restoreTabsOnLaunch = currentSettings.restoreTabsOnLaunch
        self.readerSettings = BrowserReaderSettings(
            theme: currentSettings.readerTheme,
            fontFamily: currentSettings.readerFontFamily,
            fontSize: currentSettings.readerFontSize
        )
        #if canImport(WebKit)
        Task {
            await contentBlocker.prepareRuleLists(
                whitelistedDomains: currentSettings.adBlockerWhitelistedDomains
            )
        }
        #endif
        updateActiveTabBlocker()
        publishMediaCandidates()
    }

    // MARK: - Safari-Style Reader Mode (Milestone B.3)

    public func toggleReaderMode() {
        if isShowingReaderMode {
            closeReaderMode()
            return
        }
        #if canImport(WebKit)
        guard let webView, currentURL != nil else {
            readerFeedbackBanner = "Reader Mode is not available for this page."
            return
        }
        isExtractingReaderArticle = true
        webView.evaluateJavaScript(BrowserReaderExtractor.extractionScript) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                self.isExtractingReaderArticle = false
                if let dict = result as? [String: Any],
                   let article = BrowserReaderExtractor.parseExtraction(jsonDict: dict, sourceURL: self.currentURL) {
                    self.readerArticle = article
                    self.isShowingReaderMode = true
                } else {
                    let reason = (result as? [String: Any])?["reason"] as? String
                        ?? "Reader Mode is not available for this page."
                    self.readerFeedbackBanner = reason
                }
            }
        }
        #else
        readerFeedbackBanner = "Reader Mode requires WebKit runtime."
        #endif
    }

    public func closeReaderMode() {
        isShowingReaderMode = false
    }

    // MARK: - Find in Page (Milestone B.3)

    public func openFindInPage() {
        #if os(iOS) && canImport(WebKit)
        if #available(iOS 16.0, *),
           let webView,
           webView.isFindInteractionEnabled,
           let findInteraction = webView.findInteraction {
            findInteraction.presentFindNavigator(showingReplace: false)
            return
        }
        #endif
        isShowingFindInPage = true
    }

    public func closeFindInPage() {
        #if os(iOS) && canImport(WebKit)
        if #available(iOS 16.0, *),
           let webView,
           webView.isFindInteractionEnabled {
            webView.findInteraction?.dismissFindNavigator()
        }
        #endif
        isShowingFindInPage = false
        findInPageQuery = ""
        findInPageResult = BrowserFindInPageResult()
        #if canImport(WebKit)
        findInPageGeneration &+= 1
        webView?.evaluateJavaScript(BrowserFindInPageEngine.clearHighlightsScript, completionHandler: nil)
        #endif
    }

    public func updateFindInPageQuery(_ query: String) {
        findInPageQuery = query
        findInPageGeneration &+= 1
        let capturedGen = findInPageGeneration
        #if canImport(WebKit)
        guard let webView else { return }
        let script = BrowserFindInPageEngine.searchScript(query: query)
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            let res = BrowserFindInPageEngine.parseResult(from: result as? [String: Any])
            Task { @MainActor in
                guard let self, self.findInPageGeneration == capturedGen else { return }
                self.findInPageResult = res
            }
        }
        #endif
    }

    public func findInPageNext() {
        findInPageGeneration &+= 1
        let capturedGen = findInPageGeneration
        #if canImport(WebKit)
        guard let webView else { return }
        webView.evaluateJavaScript(BrowserFindInPageEngine.nextMatchScript) { [weak self] result, _ in
            let res = BrowserFindInPageEngine.parseResult(from: result as? [String: Any])
            Task { @MainActor in
                guard let self, self.findInPageGeneration == capturedGen else { return }
                self.findInPageResult = res
            }
        }
        #endif
    }

    public func findInPagePrevious() {
        findInPageGeneration &+= 1
        let capturedGen = findInPageGeneration
        #if canImport(WebKit)
        guard let webView else { return }
        webView.evaluateJavaScript(BrowserFindInPageEngine.previousMatchScript) { [weak self] result, _ in
            let res = BrowserFindInPageEngine.parseResult(from: result as? [String: Any])
            Task { @MainActor in
                guard let self, self.findInPageGeneration == capturedGen else { return }
                self.findInPageResult = res
            }
        }
        #endif
    }

    // MARK: - Webpage & Link Sharing (Milestone B.3)

    public func shareCurrentPage() {
        guard let url = currentURL else { return }
        let title = pageTitle.isEmpty ? (url.host ?? "Webpage") : pageTitle
        shareItems = [url, title]
        isShowingShareSheet = true
    }

    public func shareURL(_ url: URL, title: String? = nil) {
        let effectiveTitle = title ?? url.host ?? "Link"
        shareItems = [url, effectiveTitle]
        isShowingShareSheet = true
    }

    /// Rescans resources on the current webpage, preserving live streams, manifests, and MSE/blob candidates.
    public func rescanResources(includeNonVideo: Bool = false) {
        inspectCurrentPageResources(includeNonVideo: includeNonVideo)
    }

    /// Rescans resources on the current webpage, preserving live streams, manifests, and MSE/blob candidates.
    public func rescanCurrentPageResources(includeNonVideo: Bool = false) {
        inspectCurrentPageResources(includeNonVideo: includeNonVideo)
    }

    public func inspectCurrentPageResources(includeNonVideo: Bool = false) {
        guard isResourceGrabberEnabled else {
            isScanningResources = false
            return
        }
        #if !APP_STORE
        #if canImport(WebKit)
        guard let wv = activeSessionWebView else {
            isScanningResources = false
            resourceScanError = "Web browser engine is not ready."
            return
        }
        discoveryCoordinator.inspectCurrentPageResources(
            currentURL: currentURL,
            activeTabID: activeTabID,
            includeNonVideo: includeNonVideo,
            evaluateScript: { script, completion in
                wv.evaluateJavaScript(script, completionHandler: completion)
            },
            captureContexts: { [weak self] resources, pageURL, completion in
                guard let self = self else {
                    completion(resources)
                    return
                }
                self.captureRequestContexts(for: resources, pageURL: pageURL, webView: wv, completion: completion)
            }
        )
        #else
        discoveryCoordinator.inspectCurrentPageResources(
            currentURL: currentURL,
            activeTabID: activeTabID,
            includeNonVideo: includeNonVideo,
            evaluateScript: nil
        )
        #endif
        #else
        isScanningResources = false
        #endif
    }

    #if !APP_STORE
    func handleMediaDiscoveryObservation(
        _ observation: BrowserMediaDiscoveryObservation,
        tabID: UUID? = nil
    ) {
        let enrichedObservation: BrowserMediaDiscoveryObservation
        if let targetTabID = tabID ?? activeTabID {
            let docGen = observation.documentGeneration ?? discoveryCoordinator.currentDocumentGeneration(for: targetTabID)
            let navGen = observation.navigationGeneration ?? currentNavigationGeneration(for: targetTabID)
            enrichedObservation = BrowserMediaDiscoveryObservation(
                url: observation.url,
                rawURL: observation.rawURL,
                source: observation.source,
                tag: observation.tag,
                declaredType: observation.declaredType,
                eventID: observation.eventID,
                responseURL: observation.responseURL,
                method: observation.method,
                statusCode: observation.statusCode,
                contentLength: observation.contentLength,
                manifestKind: observation.manifestKind,
                manifestPrefix: observation.manifestPrefix,
                documentID: observation.documentID,
                appendedByteCount: observation.appendedByteCount,
                isPotentiallyProtected: observation.isPotentiallyProtected,
                pageOrigin: observation.pageOrigin,
                frameOrigin: observation.frameOrigin,
                mayUseBrowserCredentials: observation.mayUseBrowserCredentials,
                blobKind: observation.blobKind,
                width: observation.width,
                height: observation.height,
                duration: observation.duration,
                codecs: observation.codecs,
                documentGeneration: docGen,
                navigationGeneration: navGen
            )
        } else {
            enrichedObservation = observation
        }
        discoveryCoordinator.handleMediaDiscoveryObservation(
            enrichedObservation,
            tabID: tabID,
            activeTabID: activeTabID,
            currentURL: currentURL,
            streamingOrchestrator: streamingOrchestrator
        )
    }
    #endif

    func publishMediaCandidates() {
        #if !APP_STORE
        discoveryCoordinator.publishMediaCandidates(activeTabID: activeTabID)
        #endif
    }

    #if !APP_STORE
    func ingestMediaObservation(
        _ observation: BrowserMediaDiscoveryObservation,
        tabID: UUID?
    ) {
        discoveryCoordinator.ingestMediaObservation(observation, tabID: tabID, activeTabID: activeTabID)
    }
    #endif

    public func ingestMediaResources(
        _ resources: [WebpageResource],
        tabID: UUID? = nil,
        updateCatalog: Bool = true
    ) {
        #if !APP_STORE
        discoveryCoordinator.ingestMediaResources(
            resources,
            tabID: tabID,
            activeTabID: activeTabID,
            updateCatalog: updateCatalog
        )
        #endif
    }

    public func ingestMediaResource(
        _ resource: WebpageResource,
        tabID: UUID? = nil
    ) {
        #if !APP_STORE
        discoveryCoordinator.ingestMediaResource(resource, tabID: tabID, activeTabID: activeTabID)
        #endif
    }

    public func ingestMediaCandidates(
        _ candidates: [BrowserMediaCandidate],
        tabID: UUID? = nil
    ) {
        #if !APP_STORE
        discoveryCoordinator.ingestMediaCandidates(candidates, tabID: tabID, activeTabID: activeTabID)
        #endif
    }

    public func ingestMediaCandidate(
        _ candidate: BrowserMediaCandidate,
        tabID: UUID? = nil
    ) {
        #if !APP_STORE
        discoveryCoordinator.ingestMediaCandidate(candidate, tabID: tabID, activeTabID: activeTabID)
        #endif
    }

    public static func isPreservedCandidateOnRescan(_ candidate: BrowserMediaCandidate) -> Bool {
        #if !APP_STORE
        return BrowserResourceDiscoveryCoordinator.isPreservedCandidateOnRescan(candidate)
        #else
        return false
        #endif
    }

    public func resetMediaCandidateCatalog(for tabID: UUID? = nil) {
        #if !APP_STORE
        discoveryCoordinator.resetMediaCandidateCatalog(for: tabID, activeTabID: activeTabID)
        #endif
    }

        #if canImport(WebKit)
    /// Captures only cookies that can match each discovered resource. The WebKit
    /// store is never copied into the download engine wholesale.
    func captureRequestContexts(
        for resources: [WebpageResource],
        pageURL: URL,
        webView: WKWebView,
        completion: @escaping ([WebpageResource]) -> Void
    ) {
        let userAgentScript = "navigator.userAgent"
        webView.evaluateJavaScript(userAgentScript) { [weak self] result, _ in
            guard self != nil else { return }
            let userAgent = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let browserCookies = cookies.compactMap(BrowserCookie.init(from:))
                let contextualResources = resources.map { resource in
                    guard resource.isSupported || resource.isStreamingManifest else { return resource }
                    let matchingCookies = browserCookies.filter { $0.matches(url: resource.url) }
                    let context = BrowserRequestContext(
                        url: resource.url,
                        pageURL: pageURL,
                        userAgent: userAgent,
                        cookies: matchingCookies,
                        source: .webpageResource
                    )
                    return WebpageResource(
                        id: resource.id,
                        url: resource.url,
                        title: resource.title,
                        suggestedFilename: resource.suggestedFilename,
                        resourceType: resource.resourceType,
                        mimeType: resource.mimeType,
                        estimatedSize: resource.estimatedSize,
                        isSupported: resource.isSupported,
                        unsupportedReason: resource.unsupportedReason,
                        requestContext: context,
                        manifestText: resource.manifestText
                    )
                }
                Task { @MainActor in
                    completion(contextualResources)
                }
            }
        }
    }

    public func captureBrowserRequestContext(
        for resourceURL: URL,
        pageURL: URL?,
        webView: WKWebView,
        source: BrowserRequestContextSource,
        customHeaders: [String: String] = [:],
        allowedCredentialOrigins: Set<String> = [],
        completion: @escaping (BrowserRequestContext?) -> Void
    ) {
        let page = pageURL ?? webView.url
        webView.evaluateJavaScript("navigator.userAgent") { result, _ in
            let userAgent = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let sessionCookies = cookies.compactMap(BrowserCookie.init(from:))
                let context = BrowserRequestContext(
                    url: resourceURL,
                    pageURL: page,
                    userAgent: userAgent,
                    cookies: sessionCookies,
                    customHeaders: BrowserHeaderFilter.sanitizeHeaders(customHeaders).filter {
                        let key = $0.key.lowercased()
                        return BrowserHeaderFilter.isApprovedForwardedHeader(key) &&
                            key != "cookie" && key != "referer" && key != "user-agent"
                    },
                    source: source,
                    allowedCredentialOrigins: allowedCredentialOrigins
                )
                Task { @MainActor in
                    completion(context)
                }
            }
        }
    }
    #endif

    public func downloadSelectedResources() async throws {
        let targets = discoveredResources.filter { res in
            let isEligibleManifest = res.isStreamingManifest && res.resourceType != .other && res.unsupportedReason == nil
            return (res.isSupported || isEligibleManifest) && selectedResourceIDs.contains(res.id)
        }

        guard !targets.isEmpty else { return }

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

        for resource in targets {
            var resContext = resource.requestContext
            if resContext == nil, let snapshot = sessionSnapshot {
                let matchedCookies = snapshot.allCookies.compactMap { BrowserCookie(from: $0) }
                resContext = BrowserRequestContext(
                    url: resource.url,
                    pageURL: snapshot.pageURL ?? currentURL,
                    userAgent: snapshot.userAgent.isEmpty ? nil : snapshot.userAgent,
                    cookies: matchedCookies,
                    source: .webpageResource,
                    allowedCredentialOrigins: resource.requestContext?.allowedCredentialOrigins ?? []
                )
            }

            let decision = BrowserDownloadDecisionPipeline.decide(
                resource: resource,
                availableResources: self.discoveredResources,
                availableCandidates: self.mediaCandidates,
                preferManifestIfAvailable: true
            )

            switch decision.action {
            case .streaming(let manifestURL, _, let suggestedFilename, let cachedText, let requestContext):
                if streamingOrchestrator == nil && (downloadDelegate as? DownloadManagerViewModel)?.streamingOrchestrator == nil {
                    let errorMsg = "Streaming downloads are unavailable: StreamingDownloadOrchestrator is nil."
                    blobCaptureErrorMessage = errorMsg
                    streamingErrorMessage = errorMsg
                    return
                }
                let effectiveFilename: String = {
                    if !resource.suggestedFilename.isEmpty && resource.suggestedFilename != manifestURL.lastPathComponent {
                        return resource.suggestedFilename
                    }
                    if !decision.candidate.suggestedFilename.isEmpty {
                        return decision.candidate.suggestedFilename
                    }
                    return suggestedFilename
                }()
                let res = WebpageResource(
                    id: resource.id,
                    url: manifestURL,
                    title: resource.title,
                    suggestedFilename: effectiveFilename,
                    resourceType: resource.resourceType,
                    mimeType: resource.mimeType,
                    estimatedSize: resource.estimatedSize,
                    isSupported: true,
                    requestContext: requestContext ?? resContext ?? decision.candidate.requestContext,
                    manifestText: cachedText ?? resource.manifestText,
                    hlsVariantPreferences: resource.hlsVariantPreferences,
                    dashVideoRepresentationID: resource.dashVideoRepresentationID,
                    dashAudioRepresentationID: resource.dashAudioRepresentationID,
                    dashTextRepresentationID: resource.dashTextRepresentationID,
                    isDRMProtected: resource.isDRMProtected,
                    drmProtectionType: resource.drmProtectionType,
                    discoveredAt: resource.discoveredAt,
                    isLive: resource.isLive
                )
                if targets.count == 1 {
                    promptStreamingDownload(for: res, customFilename: effectiveFilename)
                } else {
                    startStreamingTransfer(for: res, customFilename: effectiveFilename, sessionSnapshot: sessionSnapshot)
                }

            case .blobExport(let candidate):
                #if canImport(WebKit) && !APP_STORE
                exportBlobCandidate(candidate)
                #endif

            case .mseCapture(let candidate):
                #if canImport(WebKit) && !APP_STORE
                startMSECapture(candidate)
                #endif

            case .direct(let url, let suggestedFilename, _, _, let requestContext):
                do {
                    if decision.candidate.kind == .directMedia {
                        let plan = try DirectMediaTransferPlanner.makePlan(candidate: decision.candidate)
                        let headers = useBrowserCredentials
                            ? (plan.requestHeaders.isEmpty ? nil : plan.requestHeaders)
                            : nil
                        try await downloadDelegate?.handleDownloadRequest(
                            url: plan.transferURL,
                            filename: plan.filename.isEmpty ? nil : plan.filename,
                            threadCount: defaultDownloadThreadCount,
                            speedLimitBytesPerSecond: nil,
                            headers: headers
                        )
                        continue
                    }
                    try await downloadDelegate?.handleDownloadRequest(
                        url: url,
                        filename: suggestedFilename.isEmpty ? nil : suggestedFilename,
                        threadCount: defaultDownloadThreadCount,
                        speedLimitBytesPerSecond: nil,
                        headers: (requestContext ?? resContext)?.effectiveHeaders(
                            for: url,
                            includeCredentials: useBrowserCredentials
                        )
                    )
                } catch {
                    blobCaptureErrorMessage = "Engine error: \(error.localizedDescription)"
                }

            case .protectedMedia(let reason), .unsupported(let reason):
                blobCaptureErrorMessage = reason
                streamingErrorMessage = reason
            }
        }

        selectedResourceIDs = []
        isShowingResourceInspector = false
        downloadSuccessNotification = "\(targets.count) download(s) queued successfully."
        onDownloadInitiated?()
    }

    /// Converts one discovered browser resource into a streaming proposal. The
    /// caller owns user confirmation and execution; ordinary HTTP resources keep
    /// using `downloadSelectedResources()` and the existing download delegate.
    public func prepareStreamingProposal(
        for resource: WebpageResource,
        using orchestrator: StreamingDownloadOrchestrator,
        transportPolicy: HTTPTransportPolicy? = nil
    ) async throws -> StreamingTransferProposal {
        let effectivePolicy = transportPolicy ?? preferredStreamingTransportPolicy ?? .background
        let candidate = try StreamingManifestCandidate(resource: resource, transportPolicy: effectivePolicy)
        return try await orchestrator.prepare(candidate: candidate)
    }

    public func navigate(to input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let url = BrowserURLResolver.resolve(input: trimmed, template: currentSearchEngineTemplate) else {
            errorMessage = "Invalid or unsupported web address. Only HTTP and HTTPS are permitted."
            return
        }

        // Trigger direct-file / stream detection ONLY on explicit submit (never while typing/pasting).
        // Skip for search queries (URLs synthesized from the configured search engine template).
        let isLikelyDirectURL = !trimmed.contains(where: \.isWhitespace) && (trimmed.contains("://") || trimmed.contains("."))
        if isLikelyDirectURL, !hasDownloadInterceptionBypass(for: url) {
            let classification = DownloadURLClassifier.classify(url: url)
            switch classification {
            case .downloadableFile, .browserCompatibleFile, .mediaStream:
                let suggested = url.lastPathComponent.isEmpty ? nil : url.lastPathComponent
                promptDownload(for: url, suggestedFilename: suggested)
                return
            case .regularWebpage, .unverified, .invalid, .checking:
                break
            }
        }

        load(url: url)
    }

    public func load(url: URL) {
        errorMessage = nil
        let targetTabID: UUID
        if let existingID = tabManager.activeTabID {
            targetTabID = existingID
        } else {
            // Unify with createNewTab(with: nil) so searching from the home screen with no active tab
            // initializes resource state, display mode, tab access, and eviction identically
            // while letting the rest of load(url:) perform navigation exactly once.
            targetTabID = createNewTab(with: nil)
        }
        cancelInFlightProbes(for: targetTabID)
        resetMediaDiscovery(for: targetTabID)
        setToolbarCollapsed(false)
        guard var tab = tabManager.tab(withID: targetTabID) else { return }
        tab.url = url
        tab.isLoading = true
        tab.estimatedProgress = 0
        tab.title = tab.title == "New Tab" ? "Loading…" : tab.title
        _ = tabManager.updateTab(tab)
        publishTabState()
        syncActiveTabState()

        #if canImport(WebKit)
        let gen = nextNavigationGeneration(for: targetTabID, target: url)
        if let session = tabSessions[targetTabID] {
            session.coordinator.startNavigation(generation: gen, target: url)
            pendingNavigationURLs[targetTabID] = url
            _ = consumePendingNavigation(for: targetTabID) { request in
                session.webView.load(request)
            }
        } else {
            pendingNavigationURLs[targetTabID] = url
        }
        #endif
    }

    #if canImport(WebKit)
    /// Loads an inline HTML5 player for an HLS stream directly into the active or specified tab,
    /// keeping the browser tab alive and preventing WebKit from launching the native full-screen player.
    public func loadInlineHLSPlayer(
        for url: URL,
        title: String? = nil,
        in webView: WKWebView,
        tabID: UUID? = nil
    ) {
        let displayTitle: String
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            displayTitle = title
        } else {
            let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            displayTitle = last.isEmpty ? (url.host ?? "HLS Stream") : last
        }

        let html = BrowserHLSInlinePlayer.html(for: url, title: displayTitle)
        webView.loadHTMLString(html, baseURL: url)

        let targetTabID = tabID ?? activeTabID
        if let targetTabID = targetTabID {
            updateWebViewState(
                for: targetTabID,
                webView: webView,
                url: url,
                title: displayTitle,
                isLoading: false
            )
        } else {
            currentURL = url
            urlInputText = url.absoluteString
            pageTitle = displayTitle
            isLoading = false
        }

        BrowserDiagnosticLogger.shared.log(
            category: .navigation,
            message: "Loaded inline HLS player for \(url.absoluteString)",
            url: url,
            tabID: targetTabID
        )
    }

    /// Convenience method to load the inline HLS player in the current tab session.
    public func loadInlineHLSPlayer(
        for url: URL,
        title: String? = nil,
        tabID: UUID? = nil
    ) {
        let targetTabID = tabID ?? activeTabID
        let targetWebView: WKWebView?
        if let targetTabID, let session = tabSessions[targetTabID] {
            targetWebView = session.webView
        } else {
            targetWebView = self.webView
        }
        if let wv = targetWebView {
            loadInlineHLSPlayer(for: url, title: title, in: wv, tabID: targetTabID)
        }
    }
    #endif

    #if canImport(WebKit)
    private var activeSessionWebView: WKWebView? {
        if let activeTabID, let sessionWebView = tabSessions[activeTabID]?.webView {
            return sessionWebView
        }
        return webView
    }
    #endif

    public func goBack() {
        errorMessage = nil
        #if canImport(WebKit)
        guard let targetWebView = activeSessionWebView else { return }
        if self.webView !== targetWebView {
            self.webView = targetWebView
        }
        targetWebView.goBack()
        canGoBack = targetWebView.canGoBack
        canGoForward = targetWebView.canGoForward
        #endif
    }

    public func goForward() {
        errorMessage = nil
        #if canImport(WebKit)
        guard let targetWebView = activeSessionWebView else { return }
        if self.webView !== targetWebView {
            self.webView = targetWebView
        }
        targetWebView.goForward()
        canGoBack = targetWebView.canGoBack
        canGoForward = targetWebView.canGoForward
        #endif
    }

    public func reload() {
        errorMessage = nil
        if let activeTabID {
            resetMediaDiscovery(for: activeTabID)
        }
        #if canImport(WebKit)
        if let wv = activeSessionWebView, wv.url != nil {
            wv.reload()
        } else if let url = currentURL {
            load(url: url)
        }
        #endif
    }

    public func stopLoading() {
        #if canImport(WebKit)
        webView?.stopLoading()
        #endif
        isLoading = false
    }

    public func goHome() {
        #if canImport(WebKit)
        webView?.stopLoading()
        if let blank = URL(string: "about:blank") {
            webView?.load(URLRequest(url: blank))
        }
        if let activeTabID {
            pendingNavigationURLs.removeValue(forKey: activeTabID)
        }
        webView = nil
        #endif
        if let activeTabID,
           var tab = tabManager.tab(withID: activeTabID) {
            tab.url = nil
            tab.title = "New Tab"
            tab.isLoading = false
            tab.canGoBack = false
            tab.canGoForward = false
            tab.estimatedProgress = 0
            _ = tabManager.updateTab(tab)
        }
        currentURL = nil
        urlInputText = ""
        pageTitle = ""
        publishTabState()
        syncActiveTabState()
        if let activeTabID {
            resetMediaDiscovery(for: activeTabID)
        } else {
            resetMediaCandidateCatalog(for: activeTabID)
            discoveredResources = []
            variantStreamItems = [:]
            selectedResourceIDs = []
        }
        setToolbarCollapsed(false)
        errorMessage = nil
    }

    public func prepareDownloadCurrentURL() {
        guard let url = currentURL, BrowserURLResolver.isValidDownloadURL(url) else {
            errorMessage = "The current page URL cannot be downloaded directly."
            return
        }

        #if canImport(WebKit)
        if let wv = webView {
            captureBrowserRequestContext(
                for: url,
                pageURL: wv.url ?? currentURL,
                webView: wv,
                source: .directLink
            ) { [weak self] context in
                guard let self = self else { return }
                self.handleNativeDownloadHandoff(
                    originalURL: url,
                    finalURL: url,
                    suggestedFilename: BrowserURLResolver.suggestedFilename(from: url),
                    source: .manualUserAction,
                    requestContext: context
                )
            }
            return
        }
        #endif

        downloadCandidateURL = url
        downloadCandidateFilename = BrowserURLResolver.suggestedFilename(from: url)
        downloadCandidateRequestContext = nil
        useBrowserCredentials = false
        downloadCandidateThreads = defaultDownloadThreadCount
        downloadCandidateSpeedLimitKBps = ""
        isShowingDownloadSheet = true
    }

    public func executeDownload() async throws {
        guard let url = downloadCandidateURL else { return }
        let customFilename = downloadCandidateFilename.trimmingCharacters(in: .whitespacesAndNewlines)

        #if canImport(WebKit)
        let sessionSnapshot: BrowserSessionSnapshot?
        if let wv = webView {
            sessionSnapshot = await DownloadRequestEnricher.snapshot(from: wv)
        } else {
            sessionSnapshot = nil
        }
        #else
        let sessionSnapshot: BrowserSessionSnapshot? = nil
        #endif

        var effectiveContext = downloadCandidateRequestContext
        if effectiveContext == nil, let snapshot = sessionSnapshot {
            let matchedCookies = snapshot.allCookies.compactMap { BrowserCookie(from: $0) }
            effectiveContext = BrowserRequestContext(
                url: url,
                pageURL: snapshot.pageURL ?? currentURL,
                userAgent: snapshot.userAgent.isEmpty ? nil : snapshot.userAgent,
                cookies: matchedCookies,
                source: .nativeInterception
            )
            downloadCandidateRequestContext = effectiveContext
        }

        // Dedicated direct execution for pre-selected streaming variants (HLS / DASH)
        if let res = activeDownloadResource, res.hlsVariantPreferences != nil || res.dashVideoRepresentationID != nil {
            isShowingDownloadSheet = false
            let finalFilename = customFilename.isEmpty ? res.suggestedFilename : customFilename
            activeStreamingFilename = finalFilename

            let isLive = res.isLive || (self.variantStreamItems[res.id]?.isLive == true)
            if isLive {
                let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
                let videosDir = docDir.appendingPathComponent("Downloads/Videos", isDirectory: true)
                let destination = videosDir.appendingPathComponent(finalFilename)
                let req = LiveRecordingRequest(
                    manifestURL: res.hlsVariantPreferences?.exactURI ?? res.url,
                    manifestKind: (res.url.pathExtension.lowercased() == "mpd") ? .dash : .hls,
                    destinationURL: destination,
                    title: finalFilename,
                    requestContext: res.requestContext ?? effectiveContext,
                    preferredQualityOption: nil
                )
                do {
                    try liveStreamRecorder.startRecording(request: req)
                    self.downloadSuccessNotification = L10n.tr("Live stream recording started: %@", finalFilename)
                } catch {
                    self.streamingErrorMessage = L10n.tr("Live recording error: %@", error.localizedDescription)
                }
                return
            }

            let configuredResource = WebpageResource(
                id: res.id,
                url: res.url,
                title: finalFilename,
                suggestedFilename: finalFilename,
                resourceType: res.resourceType,
                mimeType: res.mimeType,
                estimatedSize: res.estimatedSize,
                isSupported: true,
                requestContext: res.requestContext ?? effectiveContext,
                manifestText: res.manifestText,
                hlsVariantPreferences: res.hlsVariantPreferences,
                dashVideoRepresentationID: res.dashVideoRepresentationID,
                dashAudioRepresentationID: res.dashAudioRepresentationID,
                dashTextRepresentationID: res.dashTextRepresentationID,
                isDRMProtected: res.isDRMProtected,
                drmProtectionType: res.drmProtectionType,
                discoveredAt: res.discoveredAt,
                isLive: false
            )
            promptStreamingDownload(for: configuredResource, customFilename: finalFilename)
            return
        }

        // 1. Resolve candidate through BrowserDownloadDecisionPipeline
        let candidate: BrowserMediaCandidate
        if let active = activeDownloadCandidate {
            candidate = active
        } else if let resource = activeDownloadResource {
            candidate = BrowserMediaCandidateClassifier.classify(resource: resource)
        } else if let matched = mediaCandidates.first(where: {
            $0.url == url || $0.rawURL.caseInsensitiveCompare(url.absoluteString) == .orderedSame
        }) {
            candidate = matched
        } else if let matchedResource = discoveredResources.first(where: { $0.url == url }) {
            candidate = BrowserMediaCandidateClassifier.classify(resource: matchedResource)
        } else {
            let isBlob = url.scheme?.lowercased() == "blob"
            let manifest = StreamingManifestClassifier.classify(url: url)
            let kind: BrowserMediaCandidateKind
            let blobKind: BlobKind?
            if isBlob {
                kind = .completeBlob
                blobKind = .blob
            } else if manifest.isManifest || url.pathExtension.lowercased() == "m3u8" {
                kind = .hlsManifest
                blobKind = nil
            } else if url.pathExtension.lowercased() == "mpd" {
                kind = .dashManifest
                blobKind = nil
            } else {
                kind = .directMedia
                blobKind = nil
            }
            candidate = BrowserMediaCandidate(
                id: BrowserMediaCandidateClassifier.stableIdentity(rawURL: url.absoluteString, url: url),
                url: url,
                rawURL: url.absoluteString,
                kind: kind,
                blobKind: blobKind,
                suggestedFilename: customFilename.isEmpty ? BrowserURLResolver.suggestedFilename(from: url) : customFilename,
                availability: .downloadable,
                evidence: ["User confirmed from download sheet"],
                requestContext: effectiveContext
            )
        }

        let decision = BrowserDownloadDecisionPipeline.decide(
            candidate: candidate,
            availableResources: discoveredResources,
            availableCandidates: mediaCandidates,
            preferManifestIfAvailable: true
        )

        switch decision.action {
        case .protectedMedia(let reason):
            isShowingDownloadSheet = false
            streamingErrorMessage = reason
            blobCaptureErrorMessage = reason
            mseCaptureErrorMessage = reason
            recordFailedResourceDownload(
                url: url,
                filename: customFilename.isEmpty ? candidate.suggestedFilename : customFilename,
                reason: reason,
                mimeType: candidate.mimeType
            )
            return

        case .unsupported(let reason):
            isShowingDownloadSheet = false
            streamingErrorMessage = reason
            blobCaptureErrorMessage = reason
            mseCaptureErrorMessage = reason
            recordFailedResourceDownload(
                url: url,
                filename: customFilename.isEmpty ? candidate.suggestedFilename : customFilename,
                reason: reason,
                mimeType: candidate.mimeType
            )
            return

        case .streaming(let manifestURL, _, let suggestedFilename, let cachedText, let requestContext):
            isShowingDownloadSheet = false
            let finalFilename = customFilename.isEmpty ? suggestedFilename : customFilename
            activeStreamingFilename = finalFilename
            let res = WebpageResource(
                url: manifestURL,
                title: finalFilename,
                suggestedFilename: finalFilename,
                resourceType: .video,
                requestContext: requestContext ?? effectiveContext,
                manifestText: cachedText,
                hlsVariantPreferences: activeDownloadResource?.hlsVariantPreferences,
                dashVideoRepresentationID: activeDownloadResource?.dashVideoRepresentationID,
                dashAudioRepresentationID: activeDownloadResource?.dashAudioRepresentationID,
                dashTextRepresentationID: activeDownloadResource?.dashTextRepresentationID,
                isDRMProtected: activeDownloadResource?.isDRMProtected ?? false,
                drmProtectionType: activeDownloadResource?.drmProtectionType,
                discoveredAt: activeDownloadResource?.discoveredAt ?? Date(),
                isLive: activeDownloadResource?.isLive ?? false
            )
            promptStreamingDownload(for: res, customFilename: finalFilename)
            return

        case .mseCapture(let mseCandidate):
            isShowingDownloadSheet = false
            var configuredCandidate = mseCandidate
            if !customFilename.isEmpty {
                configuredCandidate = BrowserMediaCandidate(
                    id: mseCandidate.id,
                    url: mseCandidate.url,
                    rawURL: mseCandidate.rawURL,
                    finalURL: mseCandidate.finalURL,
                    kind: mseCandidate.kind,
                    blobKind: mseCandidate.blobKind,
                    mimeType: mseCandidate.mimeType,
                    suggestedFilename: customFilename,
                    estimatedSize: mseCandidate.estimatedSize,
                    availability: mseCandidate.availability,
                    evidence: mseCandidate.evidence,
                    documentID: mseCandidate.documentID,
                    requestContext: mseCandidate.requestContext ?? effectiveContext,
                    associatedManifestID: mseCandidate.associatedManifestID,
                    associatedManifestURL: mseCandidate.associatedManifestURL,
                    cachedManifestText: mseCandidate.cachedManifestText,
                    lastObserved: mseCandidate.lastObserved,
                    isLive: mseCandidate.isLive,
                    width: mseCandidate.width,
                    height: mseCandidate.height,
                    duration: mseCandidate.duration,
                    codecs: mseCandidate.codecs,
                    audioLanguage: mseCandidate.audioLanguage
                )
            }
            #if canImport(WebKit) && !APP_STORE
            startMSECapture(configuredCandidate)
            #else
            mseCaptureErrorMessage = "MSE capture is unavailable in this build."
            #endif
            return

        case .blobExport(let blobCandidate):
            isShowingDownloadSheet = false
            var configuredCandidate = blobCandidate
            if !customFilename.isEmpty {
                configuredCandidate = BrowserMediaCandidate(
                    id: blobCandidate.id,
                    url: blobCandidate.url,
                    rawURL: blobCandidate.rawURL,
                    finalURL: blobCandidate.finalURL,
                    kind: blobCandidate.kind,
                    blobKind: blobCandidate.blobKind,
                    mimeType: blobCandidate.mimeType,
                    suggestedFilename: customFilename,
                    estimatedSize: blobCandidate.estimatedSize,
                    availability: blobCandidate.availability,
                    evidence: blobCandidate.evidence,
                    documentID: blobCandidate.documentID,
                    requestContext: blobCandidate.requestContext ?? effectiveContext,
                    associatedManifestID: blobCandidate.associatedManifestID,
                    associatedManifestURL: blobCandidate.associatedManifestURL,
                    cachedManifestText: blobCandidate.cachedManifestText,
                    lastObserved: blobCandidate.lastObserved,
                    isLive: blobCandidate.isLive,
                    width: blobCandidate.width,
                    height: blobCandidate.height,
                    duration: blobCandidate.duration,
                    codecs: blobCandidate.codecs,
                    audioLanguage: blobCandidate.audioLanguage
                )
            }
            #if canImport(WebKit) && !APP_STORE
            exportBlobCandidate(configuredCandidate)
            #else
            blobCaptureErrorMessage = "Blob export is unavailable in this build."
            #endif
            downloadSuccessNotification = "Blob export started: \(configuredCandidate.suggestedFilename)"
            onDownloadInitiated?()
            return

        case .direct(let directURL, let suggestedFilename, _, _, let requestContext):
            let limit: Int64?
            if let kb = Int64(downloadCandidateSpeedLimitKBps), kb > 0 {
                limit = kb * 1024
            } else {
                limit = nil
            }

            let finalFilename = customFilename.isEmpty ? suggestedFilename : customFilename
            let effectiveHeaders = (requestContext ?? effectiveContext)?.effectiveHeaders(
                for: directURL,
                includeCredentials: useBrowserCredentials
            )

            // Suspicious download evaluation (Milestone B.2)
            if let warning = BrowserDownloadSecurityInspector.evaluate(url: directURL, declaredFilename: finalFilename) {
                isShowingDownloadSheet = false
                self.suspiciousDownloadPrompt = BrowserSuspiciousDownloadPrompt(
                    warning: warning,
                    onProceed: { [weak self] in
                        guard let self else { return }
                        Task { @MainActor in
                            self.suspiciousDownloadPrompt = nil
                            do {
                                try await self.downloadDelegate?.handleDownloadRequest(
                                url: directURL,
                                filename: finalFilename.isEmpty ? nil : finalFilename,
                                threadCount: self.downloadCandidateThreads,
                                speedLimitBytesPerSecond: limit,
                                headers: effectiveHeaders
                            )
                            } catch is CancellationError {
                            } catch {
                                PipelineLogger.shared.log("[BrowserViewModel+MediaAndFeatures.swift] \(error.localizedDescription)")
                            }
                            self.downloadSuccessNotification = "Download queued: \(finalFilename)"
                            self.onDownloadInitiated?()
                        }
                    },
                    onCancel: { [weak self] in
                        Task { @MainActor in
                            self?.suspiciousDownloadPrompt = nil
                        }
                    }
                )
                return
            }

            do {
                try await downloadDelegate?.handleDownloadRequest(
                    url: directURL,
                    filename: finalFilename.isEmpty ? nil : finalFilename,
                    threadCount: downloadCandidateThreads,
                    speedLimitBytesPerSecond: limit,
                    headers: effectiveHeaders
                )
                isShowingDownloadSheet = false
                downloadSuccessNotification = "Download queued: \(finalFilename)"
                onDownloadInitiated?()
            } catch {
                isShowingDownloadSheet = false
                blobCaptureErrorMessage = "Engine error: \(error.localizedDescription)"
                throw error
            }
        }
    }

    #if !APP_STORE
    public var userScriptManager: BrowserMediaDiscoveryBridge.UserScriptManager {
        mediaDiscoveryBridge.userScriptManager
    }
    #endif

    @MainActor
    public func resolveMediaURL(_ rawURL: URL) async throws -> URL {
        #if canImport(WebKit) && !APP_STORE
        let activeWebView = self.webView ?? (activeTabID.flatMap { tabSessions[$0]?.webView })
        guard let activeWebView else { return rawURL }
        return await mediaDiscoveryBridge.resolveMediaURL(rawURL, on: activeWebView)
        #else
        return rawURL
        #endif
    }

    @MainActor
    public func fetchManifestText(from url: URL) async throws -> String {
        try await fetchManifestText(from: url, maxBytes: 1_048_576)
    }

    @MainActor
    public func fetchManifestText(from url: URL, maxBytes: Int) async throws -> String {
        #if canImport(WebKit) && !APP_STORE
        let activeWebView = self.webView ?? (activeTabID.flatMap { tabSessions[$0]?.webView })
        guard let activeWebView else {
            throw StreamingManifestLoadError.browserFetchUnavailable
        }
        return try await mediaDiscoveryBridge.fetchManifestText(from: url, on: activeWebView, maxBytes: maxBytes)
        #else
        throw StreamingManifestLoadError.browserFetchUnavailable
        #endif
    }
}

#if canImport(CoreLocation)
import CoreLocation
#endif

extension BrowserViewModel: BrowserMediaURLResolver, BrowserPermissionProviding {
    public func requestPermission(
        type: BrowserPermissionType,
        originHost: String,
        frameURL: URL?,
        completionHandler: @escaping @Sendable (BrowserPermissionDecisionResult) -> Void
    ) {
        let store = self.sitePermissionsStore
        if let stored = store.permission(for: originHost, type: type) {
            if stored == .grant && type == .geolocation {
                ensureAppLocationAuthorizationIfNeeded()
            }
            completionHandler(stored)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else {
                completionHandler(.deny)
                return
            }
            self.permissionPrompt = BrowserPermissionPrompt(
                type: type,
                host: originHost,
                onDecision: { [weak self] decision in
                    if decision != .prompt {
                        store.setPermission(decision, for: originHost, type: type)
                    }
                    if decision == .grant && type == .geolocation {
                        self?.ensureAppLocationAuthorizationIfNeeded()
                    }
                    completionHandler(decision)
                    Task { @MainActor in
                        self?.permissionPrompt = nil
                    }
                }
            )
        }
    }

    private func ensureAppLocationAuthorizationIfNeeded() {
        #if os(iOS) && canImport(CoreLocation)
        let manager = CLLocationManager()
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        #endif
    }
}

extension BrowserViewModel {
    public func showPasswordVault() {
        isShowingPasswordVault = true
    }

    public func showFormAutofill() {
        isShowingFormAutofillSheet = true
    }

    public func scanCurrentFormForAutofill() async {
        #if canImport(WebKit)
        guard let webView else {
            formAutofillManager.applyDetectedFields([], websiteURL: currentURL)
            return
        }
        await formAutofillManager.scan(webView: webView)
        #else
        formAutofillManager.applyDetectedFields([], websiteURL: currentURL)
        #endif
    }

    public func fillSelectedFormFields() async -> Int {
        #if canImport(WebKit)
        guard let webView else { return 0 }
        return await formAutofillManager.fillSelected(in: webView)
        #else
        return 0
        #endif
    }

    public func handleCredentialBridgeMessage(
        _ body: Any,
        tabID: UUID,
        navigationGeneration: UInt64? = nil
    ) {
        guard tabID == activeTabID else { return }
        if let navigationGeneration,
           let currentGen = tabNavigationGenerations[tabID],
           navigationGeneration < currentGen {
            return
        }
        let isIncognito = tabManager.tab(withID: tabID)?.isIncognito ?? false
        let tabURL = tabManager.tab(withID: tabID)?.url ?? currentURL
        autoFillCoordinator.handleBridgeMessage(
            body,
            currentURL: tabURL,
            tabID: tabID,
            navigationGeneration: navigationGeneration ?? currentNavigationGeneration(for: tabID),
            isIncognito: isIncognito
        )
        syncAutoFillState()
    }

    public func fillAutoFillCredential(_ credential: BrowserSavedCredential) async -> Bool {
        #if canImport(WebKit)
        guard let tabID = activeTabID,
              let webView else { return false }
        let capturedGen = currentNavigationGeneration(for: tabID)
        let filled = await autoFillCoordinator.fillCredential(
            credential,
            in: webView,
            tabID: tabID,
            navigationGeneration: capturedGen,
            isStillCurrent: { [weak self, weak webView] in
                guard let self, let webView else { return false }
                return self.activeTabID == tabID &&
                    self.webView === webView &&
                    self.currentNavigationGeneration(for: tabID) == capturedGen
            }
        )
        if filled {
            autoFillCoordinator.dismissDetectedForm(tabID: tabID)
            syncAutoFillState()
        }
        return filled
        #else
        return false
        #endif
    }

    public func fillGeneratedPassword(_ password: String) async -> Bool {
        #if canImport(WebKit)
        guard let tabID = activeTabID,
              let webView else { return false }
        let capturedGen = currentNavigationGeneration(for: tabID)
        let capturedURL = webView.url
        guard activeTabID == tabID,
              self.webView === webView,
              currentNavigationGeneration(for: tabID) == capturedGen,
              webView.url == capturedURL else {
            return false
        }
        return await autoFillCoordinator.fillGeneratedPassword(password, in: webView)
        #else
        return false
        #endif
    }

    public func confirmPendingCredentialSave() {
        _ = autoFillCoordinator.confirmPendingSave(tabID: activeTabID)
        syncAutoFillState()
    }

    public func dismissPendingCredentialSave() {
        autoFillCoordinator.dismissPendingSave(tabID: activeTabID)
        syncAutoFillState()
    }

    // MARK: - Website Translation

    public func detectCurrentPageLanguage(for tabID: UUID) async {
        guard tabID == activeTabID else { return }
        #if canImport(WebKit)
        guard let webView else { return }
        let isIncognito = tabManager.tab(withID: tabID)?.isIncognito ?? false
        await translationManager.detectLanguage(in: webView, isIncognito: isIncognito, tabID: tabID)
        syncTranslationState()
        #endif
    }

    public func translateCurrentPage() async {
        #if canImport(WebKit)
        guard let webView, let targetTabID = activeTabID else { return }
        let isIncognito = isCurrentTabIncognito
        translationPrompt = nil
        isTranslatingPage = true
        if translationManager.detectedLanguage == nil {
            await translationManager.detectLanguage(in: webView, isIncognito: isIncognito, tabID: targetTabID)
            translationManager.dismissPrompt(tabID: targetTabID)
        }
        await translationManager.translatePage(in: webView, isIncognito: isIncognito, tabID: targetTabID)
        syncTranslationState()
        #endif
    }

    public func restoreOriginalPage() async {
        #if canImport(WebKit)
        guard let webView, let targetTabID = activeTabID else { return }
        await translationManager.restoreOriginal(in: webView, tabID: targetTabID)
        syncTranslationState()
        #endif
    }

    public func dismissTranslationPrompt() {
        translationManager.dismissPrompt(tabID: activeTabID)
        syncTranslationState()
    }

    public func neverTranslatePromptedLanguage() {
        guard let code = translationPrompt?.languageCode else { return }
        translationManager.neverTranslateLanguage(code, isIncognito: isCurrentTabIncognito, tabID: activeTabID)
        syncTranslationState()
    }

    public func handleTranslationBridgeMessage(_ body: Any, tabID: UUID) {
        guard tabID == activeTabID,
              isPageTranslated,
              let dict = body as? [String: Any],
              (dict["type"] as? String) == "domMutated" else {
            return
        }
        Task { @MainActor [weak self] in
            await self?.translateCurrentPage()
        }
    }

    func syncTranslationState() {
        let isWebPage: Bool = {
            guard activeTabID != nil,
                  let scheme = currentURL?.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }()
        if isWebPage,
           let prompt = translationManager.promptState,
           (prompt.tabID == nil || prompt.tabID == activeTabID),
           (prompt.navigationGeneration == nil || prompt.navigationGeneration == translationManager.navigationGeneration(for: activeTabID)) {
            translationPrompt = prompt
        } else {
            translationPrompt = nil
        }
        isPageTranslated = isWebPage && translationManager.isTranslated
        isTranslatingPage = isWebPage && translationManager.isTranslating
        translationErrorMessage = isWebPage ? translationManager.translationError : nil
    }

    // MARK: - Reading List

    public func showReadingList() {
        isShowingReadingList = true
    }

    public func addCurrentPageToReadingList(saveOffline: Bool = false) {
        guard let url = currentURL else { return }
        addURLToReadingList(url, title: pageTitle, saveOffline: saveOffline)
    }

    public func addURLToReadingList(_ url: URL, title: String? = nil, saveOffline: Bool = false) {
        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!
            : (url.host ?? url.absoluteString)
        let saved = readingListManager.addArticle(
            url: url,
            title: resolvedTitle,
            isIncognito: isCurrentTabIncognito
        )
        readingListDuplicateItem = readingListManager.duplicatePromptItem
        if readingListDuplicateItem == nil, let saved {
            readingListToastMessage = "Added to Reading List"
            if saveOffline || readingListManager.preferences.autoSaveOfflineOnAdd {
                #if canImport(WebKit)
                if let webView, webView.url == url {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let result = try? await webView.evaluateJavaScript(BrowserReaderExtractor.extractionScript) as? [String: Any],
                           let article = BrowserReaderExtractor.parseExtraction(jsonDict: result, sourceURL: url) {
                            _ = await self.readingListManager.saveOfflineArticle(id: saved.id, article: article)
                        }
                    }
                }
                #endif
            }
        }
    }

    public func openReadingListOfflineArticle(_ item: ReadingListItem, article: BrowserReaderArticle) {
        readingListManager.markOpened(url: item.url)
        readerArticle = article
        isShowingReaderMode = true
    }

    // MARK: - QR Code Scanner

    public func showQRScanner() {
        isShowingQRScanner = true
    }

    public func openQRScannedURL(_ url: URL, inNewTab: Bool) {
        isShowingQRScanner = false
        if inNewTab {
            createNewTab(with: url, isIncognito: isCurrentTabIncognito)
        } else {
            load(url: url)
        }
    }

    // MARK: - Save Webpage as PDF

    public func showPDFExport(preferReaderMode: Bool = false) {
        pdfExportManager.prepareSession(
            title: pageTitle,
            url: currentURL,
            preferReaderMode: preferReaderMode && readerArticle != nil,
            isIncognito: isCurrentTabIncognito
        )
        isShowingPDFExportSheet = true
    }

    #if canImport(WebKit)
    public func activePDFWebView() -> WKWebView? {
        self.webView ?? (activeTabID.flatMap { tabSessions[$0]?.webView })
    }
    #endif

    public func importPDFToDownloads(fileURL: URL, filename: String) async throws {
        guard let delegate = downloadDelegate else {
            throw BrowserDownloadDelegateError.completedFileImportUnavailable
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value
        let sourceURL = currentURL
        try await delegate.importCompletedBrowserFile(
            fileURL: fileURL,
            filename: filename,
            expectedSize: fileSize,
            originalURL: sourceURL,
            mimeType: "application/pdf"
        )
    }
}
#endif
