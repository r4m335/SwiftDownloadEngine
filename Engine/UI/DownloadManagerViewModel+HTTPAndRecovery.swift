import Foundation

#if canImport(UIKit)
import UIKit
#endif

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Combine)
import Combine
#endif

extension DownloadManagerViewModel {
    // MARK: - Download Lifecycle Actions (HTTP)

    public func recordFailedDownloadItem(
        url: URL,
        filename: String,
        reason: String,
        category: DownloadCategory? = nil,
        mimeType: String? = nil
    ) async {
        let lastComponent = URL(fileURLWithPath: filename).lastPathComponent
        let sanitized = FilenameExtensionHelper.sanitizeFilename(lastComponent)
        let resolvedFilename = sanitized.isEmpty ? "download_\(UUID().uuidString.prefix(8)).bin" : sanitized
        let targetDirectory: URL
        if appSettings.isAutomaticCategorizationEnabled {
            let cat = category ?? DownloadCategoryClassifier.classify(mimeType: mimeType, filename: resolvedFilename)
            targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
        } else {
            targetDirectory = downloadsDirectoryURL
        }
        let destURL = targetDirectory.appendingPathComponent(resolvedFilename)
        if let snapshot = await engine.recordFailedDownload(
            url: url,
            destinationURL: destURL,
            filename: resolvedFilename,
            reason: reason,
            mimeType: mimeType
        ) {
            upsertSnapshot(snapshot)
        }
    }

    @discardableResult
    public func addDownload(
        urlText: String,
        filename: String? = nil,
        threadCount: Int? = nil,
        speedLimitBytesPerSecond: Int64? = nil,
        headers: [String: String] = [:],
        persistSensitiveHeaders: Bool = true,
        transportPolicy: HTTPTransportPolicy? = nil,
        autoStart: Bool = true,
        destinationDirectory: URL? = nil,
        category: DownloadCategory? = nil,
        priority: DownloadPriority? = nil
    ) async throws -> DownloadSnapshot {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName: String = {
            if let custom = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return custom
            }
            if let parsed = URL(string: trimmed), !parsed.lastPathComponent.isEmpty, parsed.lastPathComponent != "/" {
                return parsed.lastPathComponent
            }
            return "download_\(UUID().uuidString.prefix(8)).bin"
        }()

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            let error = "Invalid URL: must be an http or https address with a valid host."
            self.errorMessage = error
            if !trimmed.isEmpty {
                let fallbackURL = URL(string: trimmed) ?? URL(string: "https://invalid.local")!
                await recordFailedDownloadItem(
                    url: fallbackURL,
                    filename: fallbackName,
                    reason: error,
                    category: category,
                    mimeType: headers["Content-Type"]
                )
            }
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }
        let manifestKind = StreamingManifestClassifier.classify(url: url).kind
        if manifestKind == .hls || manifestKind == .dash || url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "mpd" {
            let error = "Streaming playlist manifests (.m3u8 / .mpd) must be downloaded using the streaming workflow to assemble segments into playable media."
            self.errorMessage = error
            await recordFailedDownloadItem(
                url: url,
                filename: fallbackName,
                reason: error,
                category: category,
                mimeType: headers["Content-Type"]
            )
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }
        if url.pathExtension.lowercased() == "ts" || url.pathExtension.lowercased() == "m4s" {
            let error = "Streaming segment chunks (.ts / .m4s) must be downloaded as part of a complete streaming manifest."
            self.errorMessage = error
            await recordFailedDownloadItem(
                url: url,
                filename: fallbackName,
                reason: error,
                category: category,
                mimeType: headers["Content-Type"]
            )
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }

        let resolvedFilename: String
        if let custom = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            resolvedFilename = custom
        } else {
            let last = url.lastPathComponent
            resolvedFilename = (!last.isEmpty && last != "/") ? last : "download_\(UUID().uuidString.prefix(8)).bin"
        }

        let targetDirectory: URL
        if let explicitDir = destinationDirectory {
            targetDirectory = explicitDir
        } else if appSettings.isAutomaticCategorizationEnabled {
            let cat = category ?? DownloadCategoryClassifier.classify(mimeType: headers["Content-Type"], filename: resolvedFilename)
            targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
        } else {
            targetDirectory = downloadsDirectoryURL
        }

        do {
            try Self.ensureDirectoryExistsAndWritable(targetDirectory)
        } catch {
            let msg = "Cannot start download: destination directory is not writable (\(error.localizedDescription))"
            PipelineLogger.shared.log("[DownloadManager] \(msg)")
            self.errorMessage = msg
            await recordFailedDownloadItem(
                url: url,
                filename: resolvedFilename,
                reason: msg,
                category: category,
                mimeType: headers["Content-Type"]
            )
            throw error
        }

        guard let destURL = FileConflictResolver.resolveDestinationURL(
            desiredFilename: resolvedFilename,
            directory: targetDirectory,
            policy: appSettings.duplicateNamingRule
        ) else {
            let msg = "Skipped duplicate file '\(resolvedFilename)' per duplicate conflict policy."
            showNotification(msg)
            throw DownloadCoordinatorError.invalidRequest(reason: msg)
        }
        let sanitizedLimit: Int64? = speedLimitBytesPerSecond.flatMap { $0 > 0 ? $0 : nil }

        // Request notification permission immediately before the first meaningful download starts
        Task {
            _ = await DownloadNotificationManager.requestPermissionBeforeFirstDownload()
        }

        let request = DownloadRequest(
            url: url,
            destinationURL: destURL,
            headers: headers,
            persistSensitiveHeaders: persistSensitiveHeaders,
            configuredThreadCount: max(1, min(32, threadCount ?? appSettings.defaultDownloadThreadCount)),
            speedLimitBytesPerSecond: sanitizedLimit,
            transportPolicy: transportPolicy ?? appSettings.defaultHTTPTransportPolicy
        )

        do {
            let snapshot = try await engine.addDownload(
                request,
                priority: priority ?? defaultHTTPDownloadPriority,
                autoStart: autoStart
            )
            upsertSnapshot(snapshot)
#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
            if autoStart {
                continuedProcessingCoordinator.submit(downloadID: snapshot.id)
            }
#endif
            return snapshot
        } catch {
            self.errorMessage = error.localizedDescription
            await recordFailedDownloadItem(
                url: url,
                filename: resolvedFilename,
                reason: error.localizedDescription,
                category: category,
                mimeType: headers["Content-Type"]
            )
            throw error
        }
    }

    // MARK: - Batch Download Lifecycle Actions

    @discardableResult
    public func addBatchDownloads(
        items: [BatchDownloadItem],
        threadCount: Int? = nil,
        speedLimitBytesPerSecond: Int64? = nil,
        autoStart: Bool = true,
        categoryOverride: DownloadCategory? = nil,
        priority: DownloadPriority? = nil
    ) async throws -> [DownloadSnapshot] {
        let activeItems = items.filter(\.isSelected)
        guard !activeItems.isEmpty else { return [] }

        var requests: [DownloadRequest] = []
        var allocatedPaths: Set<String> = []
        let sanitizedLimit: Int64? = speedLimitBytesPerSecond.flatMap { $0 > 0 ? $0 : nil }
        let threads = max(1, min(32, threadCount ?? appSettings.defaultDownloadThreadCount))

        for item in activeItems {
            let cat = categoryOverride ?? item.category
            let targetDirectory: URL
            if appSettings.isAutomaticCategorizationEnabled {
                targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
            } else {
                targetDirectory = downloadsDirectoryURL
            }

            try Self.ensureDirectoryExistsAndWritable(targetDirectory)
            guard let destURL = FileConflictResolver.resolveDestinationURL(
                desiredFilename: item.filename,
                directory: targetDirectory,
                policy: appSettings.duplicateNamingRule,
                excludingPaths: allocatedPaths
            ) else {
                continue
            }
            allocatedPaths.insert(destURL.path)

            let request = DownloadRequest(
                url: item.url,
                destinationURL: destURL,
                headers: [:],
                persistSensitiveHeaders: true,
                configuredThreadCount: threads,
                speedLimitBytesPerSecond: sanitizedLimit,
                transportPolicy: appSettings.defaultHTTPTransportPolicy
            )
            requests.append(request)
        }

        do {
            let snapshots = try await engine.addDownloads(
                requests,
                priority: priority ?? defaultHTTPDownloadPriority,
                autoStart: autoStart
            )
            for snap in snapshots {
                upsertSnapshot(snap)
#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
                if autoStart {
                    continuedProcessingCoordinator.submit(downloadID: snap.id)
                }
#endif
            }
            showNotification("Added \(snapshots.count) batch downloads.")
            return snapshots
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func pauseDownload(id: DownloadID) async throws {
        do {
            try await engine.pauseDownload(id: id)
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func resumeDownload(id: DownloadID) async throws {
        do {
            try await engine.resumeDownload(id: id)
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func cancelDownload(id: DownloadID, deleteFile: Bool = false) async throws {
        do {
            try await engine.cancelDownload(id: id, deleteFile: deleteFile)
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func removeDownload(id: DownloadID, deleteFile: Bool = false) async throws {
        do {
            try await engine.removeDownload(id: id, deleteFile: deleteFile)
            await scheduleCoordinator.removeDownloadFromSchedule(downloadID: id)
            downloads.removeAll { $0.id == id }
            if selectedDownload?.id == id {
                selectedDownload = nil
            }
            rebuildUnifiedTransfers()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func deleteDownloadedFile(id: DownloadID, keepRecord: Bool = true) async throws {
        do {
            try await engine.deleteDownloadedFile(id: id, keepRecord: keepRecord)
            if !keepRecord {
                await scheduleCoordinator.removeDownloadFromSchedule(downloadID: id)
                downloads.removeAll { $0.id == id }
                if selectedDownload?.id == id {
                    selectedDownload = nil
                }
            }
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func retryDownload(id: DownloadID) async throws {
        do {
            try await engine.retryDownload(id: id)
            let filename = downloads.first(where: { $0.id == id })?.destinationURL.lastPathComponent ?? "Download"
            DownloadNotificationManager.postDownloadRetriedNotification(filename: filename, downloadID: id, attempt: 1)
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func restartDownload(id: DownloadID) async throws {
        do {
            try await engine.restartDownload(id: id)
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func resumeOrRetryDownload(id: DownloadID) async throws {
        guard let download = downloads.first(where: { $0.id == id }) else { return }
        if download.isNonResumable {
            try await restartDownload(id: id)
        } else if download.isFailed {
            try await retryDownload(id: id)
        } else {
            try await resumeDownload(id: id)
        }
    }

    /// Refreshes the download URL and token for a download (e.g. following a 401, 403, or 404/410 error).
    /// Preserves existing segment progress if server validators match, or restarts fresh if non-resumable.
    public func refreshDownloadLink(
        id: DownloadID,
        newURLText: String,
        newHeaders: [String: String]? = nil
    ) async throws {
        let trimmed = newURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newURL = URL(string: trimmed), let scheme = newURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            let msg = "Invalid URL: must be HTTP or HTTPS"
            self.errorMessage = msg
            throw DownloadCoordinatorError.invalidRequest(reason: msg)
        }

        do {
            _ = try await engine.coordinator.refreshDownload(
                id: id,
                newURL: newURL,
                newHeaders: newHeaders
            )
            try await resumeDownload(id: id)
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Recovery & Link Refresh Operations

    /// Retries a failed or paused transfer in-place, skipping completed segments.
    public func retryTransfer(_ transfer: UnifiedTransfer) async {
        do {
            try await recoveryManager.retry(transferID: transfer.id)
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Updates the download URL and headers of an existing download, validating identity and resuming in-place.
    public func updateTransferLink(
        transfer: UnifiedTransfer,
        newURLText: String,
        newHeaders: [String: String]? = nil,
        forceRestartIfNonResumable: Bool = false
    ) async throws {
        let isHLS = transfer.type == .hls || transfer.name.lowercased().hasSuffix(".m3u8")
        do {
            try await recoveryManager.updateDownloadLink(
                transferID: transfer.id,
                newURLText: newURLText,
                newHeaders: newHeaders,
                isHLS: isHLS,
                forceRestartIfNonResumable: forceRestartIfNonResumable
            )
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Starts a browser link-refresh session for a failed transfer, switching to the Browser tab.
    public func startBrowserLinkRefresh(for transfer: UnifiedTransfer) {
        let targetPageURL = recoveryManager.startBrowserRefresh(for: transfer)
        self.selectedTab = 0
        NotificationCenter.default.post(
            name: NSNotification.Name("LIDNavigateBrowserToURL"),
            object: nil,
            userInfo: targetPageURL != nil ? ["url": targetPageURL!] : nil
        )
    }

    /// Reconnects a captured browser resource to an existing download record and resumes it without creating duplicates.
    public func reconnectBrowserResource(
        transferID: String,
        resource: WebpageResource
    ) async throws {
        do {
            try await recoveryManager.reconnectBrowserResource(
                transferID: transferID,
                resource: resource
            )
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Universal Download Preparation Helpers

    /// Builds a `DownloadPreparationRequest` for a new single-URL download in the Downloader tab.
    public func makeNewDownloadPreparationRequest(prefilledURL: String? = nil) -> DownloadPreparationRequest {
        let trimmed = prefilledURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        let filename = parsedURL.map { BrowserURLResolver.suggestedFilename(from: $0) } ?? ""
        let ext = (filename as NSString).pathExtension.lowercased()
        let category = DownloadCategoryClassifier.classify(mimeType: nil, filename: filename.isEmpty ? nil : filename)
        let match = DownloadPreparationMatcher.match(url: parsedURL, existingTransfers: unifiedTransfers)

        let mode: DownloadPreparationMode = {
            if let url = parsedURL {
                let kind = StreamingManifestClassifier.classify(url: url).kind
                if kind == .hls { return .hls }
                if kind == .dash { return .dash }
            }
            return .newHTTP
        }()

        return DownloadPreparationRequest(
            mode: mode,
            sourceURL: parsedURL,
            finalURL: parsedURL,
            suggestedFilename: filename,
            detectedExtension: ext,
            category: category,
            sizeEstimate: .unknown,
            existingMatch: match,
            workerCount: max(1, appSettings.defaultDownloadThreadCount),
            autoStart: true
        )
    }

    /// Builds a `DownloadPreparationRequest` for updating an expired or failed transfer's URL.
    public func makeUpdateLinkPreparationRequest(for transfer: UnifiedTransfer) -> DownloadPreparationRequest {
        let parsedURL = URL(string: transfer.source)
        let ext = (transfer.name as NSString).pathExtension.lowercased()
        let sizeEstimate: DownloadSizeEstimate = {
            if let total = transfer.totalBytes, total > 0 { return .exact(total) }
            return .unknown
        }()
        let matchStatus: DownloadPreparationMatchStatus = {
            switch transfer.state {
            case .completed, .seeding: return .completed
            case .downloading: return .downloading
            case .paused: return .paused
            case .failed(let reason): return .failed(reason: reason)
            case .queued, .preparing: return .queued
            }
        }()
        return DownloadPreparationRequest(
            mode: .updateLink(transferID: transfer.id),
            sourceURL: parsedURL,
            finalURL: parsedURL,
            suggestedFilename: transfer.name,
            detectedExtension: ext,
            category: DownloadCategoryClassifier.classify(mimeType: nil, filename: transfer.name),
            sizeEstimate: sizeEstimate,
            existingMatch: DownloadPreparationMatch(
                transferID: transfer.id,
                name: transfer.name,
                status: matchStatus,
                progressFraction: transfer.progressFraction
            ),
            workerCount: max(1, appSettings.defaultDownloadThreadCount),
            autoStart: true
        )
    }

    /// Executes a confirmed `DownloadPreparationRequest` from Downloader or Details screens,
    /// preserving recovery semantics for `.updateLink` and all HTTP options (`filename`, `workerCount`,
    /// `speedLimitKBps`, `autoStart`, and extension override).
    public func executePreparedDownload(_ request: DownloadPreparationRequest) async throws {
        guard let url = request.effectiveURL else {
            throw URLError(.badURL)
        }
        let finalFilename = BrowserViewModel.resolvedFilename(
            base: request.suggestedFilename,
            extensionOverride: request.detectedExtension
        )
        let headers = request.requestContext?.effectiveHeaders(for: url) ?? [:]

        if case .updateLink(let transferID) = request.mode {
            let isHLS = request.executionEngine == .streamingHLS
            try await recoveryManager.updateDownloadLink(
                transferID: transferID,
                newURLText: url.absoluteString,
                newHeaders: headers.isEmpty ? nil : headers,
                isHLS: isHLS
            )
            await refreshSnapshots()
            return
        }

        let speedLimitBps = request.speedLimitKBps.flatMap { $0 > 0 ? $0 * 1024 : nil }
        _ = try await addDownload(
            urlText: url.absoluteString,
            filename: finalFilename.isEmpty ? nil : finalFilename,
            threadCount: max(1, request.workerCount),
            speedLimitBytesPerSecond: speedLimitBps,
            headers: headers,
            persistSensitiveHeaders: false,
            transportPolicy: .foreground,
            autoStart: request.autoStart,
            category: request.category
        )
    }

}
