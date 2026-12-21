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
    // MARK: - Unified Dispatch Actions

    public func pauseTransfer(id: String) async throws {
        if let transfer = unifiedTransfers.first(where: { $0.id == id }) {
            if transfer.isTorrent, let hash = transfer.infoHash {
                try await pauseTorrent(infoHash: hash)
            } else {
                try await pauseDownload(id: id)
            }
        }
    }

    public func resumeTransfer(id: String) async throws {
        if let transfer = unifiedTransfers.first(where: { $0.id == id }) {
            if transfer.isTorrent, let hash = transfer.infoHash {
                try await resumeTorrent(infoHash: hash)
            } else {
                try await resumeOrRetryDownload(id: id)
            }
        }
    }

    public func removeTransfer(id: String, deleteFiles: Bool = false) async throws {
        if let transfer = unifiedTransfers.first(where: { $0.id == id }) {
            if transfer.isTorrent, let hash = transfer.infoHash {
                try await removeTorrent(infoHash: hash, deleteFiles: deleteFiles)
            } else {
                try await removeDownload(id: id, deleteFile: deleteFiles)
            }
        }
    }

    /// Resolves the active streaming orchestrator either directly or via the underlying engine.
    internal func resolveStreamingOrchestrator() async -> StreamingDownloadOrchestrator? {
        if let direct = self.streamingOrchestrator {
            return direct
        }
        return await engine.getStreamingOrchestrator()
    }

    /// Hands off active streaming transfers to background transport on lifecycle transitions.
    public func handoffActiveStreamingToBackground() async {
        await resolveStreamingOrchestrator()?.handoffActiveStreamingToBackground()
    }

    /// Loads the durable HLS parent record used by the segment details UI.
    public func hlsTransferRecord(for id: String) async -> HLSTransferRecord? {
        guard let orchestrator = await resolveStreamingOrchestrator(),
              let store = await orchestrator.hlsPersistenceStore else {
            return nil
        }
        return await tryLoggedAsync({ try await store.load(id: id) })
    }

    /// Loads the durable DASH parent record used by the segment details UI.
    public func dashTransferRecord(for id: String) async -> DASHTransferRecord? {
        guard let orchestrator = await resolveStreamingOrchestrator(),
              let store = await orchestrator.dashPersistenceStore else {
            return nil
        }
        return await tryLoggedAsync({ try await store.load(id: id) })
    }

    /// Deletes selected completed HLS segment files and refreshes the parent
    /// transfer snapshot so progress immediately reflects the new checkpoint.
    @discardableResult
    public func deleteHLSSegments(id: String, orders: Set<Int>) async throws -> Int {
        guard let orchestrator = await resolveStreamingOrchestrator() else { return 0 }
        let deleted = try await orchestrator.deleteHLSSegments(id: id, orders: orders)
        await refreshSnapshots()
        return deleted
    }

    public func selectTransfer(id: String) {
        self.selectedTransfer = unifiedTransfers.first(where: { $0.id == id })
    }

    public func clearSelectedTransfer() {
        self.selectedTransfer = nil
    }

    // MARK: - Bulk Operations

    public func pauseAll() async {
        await engine.pauseAllDownloads()
        if let te = torrentEngine {
            for task in torrentTasks {
                do {
                    try await te.pause(infoHash: task.infoHash)
                } catch {
                    PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to pause torrent \(task.infoHash): \(error)")
                }
            }
            await refreshTorrentSnapshots()
        }
    }

    public func resumeAll() async {
        await engine.resumeAllDownloads()
        if let te = torrentEngine {
            for task in torrentTasks where !task.isExplicitlyPaused {
                do {
                    try await te.resume(infoHash: task.infoHash)
                } catch {
                    PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to resume torrent \(task.infoHash): \(error)")
                }
            }
            await refreshTorrentSnapshots()
        }
    }

    public func cancelAll(deleteFiles: Bool = false) async {
        await engine.cancelAllDownloads(deleteFiles: deleteFiles)
        if let te = torrentEngine {
            for task in torrentTasks {
                do {
                    try await te.remove(infoHash: task.infoHash, deleteFiles: deleteFiles)
                } catch {
                    PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to remove torrent \(task.infoHash): \(error)")
                }
            }
            await refreshTorrentSnapshots()
        }
    }

    // MARK: - Selection & UI Feedback

    public func selectDownload(id: DownloadID) {
        self.selectedDownload = downloads.first { $0.id == id }
    }

    public func clearSelection() {
        self.selectedDownload = nil
    }

    public func clearError() {
        self.errorMessage = nil
    }

    public func showNotification(_ message: String, autoDismissSeconds: Double = 3.5) {
        self.userNotificationMessage = message
        if autoDismissSeconds > 0 {
            Task { @MainActor [weak self] in
                let ns = UInt64(autoDismissSeconds * 1_000_000_000)
                do { try await Task.sleep(nanoseconds: ns) } catch { /* Task cancelled */ }
                if self?.userNotificationMessage == message {
                    self?.userNotificationMessage = nil
                }
            }
        }
    }

    public func clearNotification() {
        self.userNotificationMessage = nil
    }

    // MARK: - Settings Configuration & Persistence

    /// Updates and persists complete AppSettings, seamlessly propagating decoupled
    /// EngineConfiguration to DownloadEngine, TorrentEngine, and StreamingDownloadOrchestrator.
    public func applySettings(_ newSettings: AppSettings) async throws {
        newSettings.save(to: userDefaults)
        // Also sync legacy keys so existing tests asserting on UserDefaults keys pass seamlessly:
        userDefaults.set(newSettings.maxConcurrentDownloads, forKey: SettingsKeys.maxConcurrentDownloads)
        userDefaults.set(newSettings.maxGlobalRequests, forKey: SettingsKeys.maxGlobalRequests)
        if newSettings.enableGlobalSpeedLimit {
            let limit = newSettings.globalBandwidthLimitBytes ?? (Int64(newSettings.globalSpeedLimitKBps) * 1024)
            userDefaults.set(limit, forKey: SettingsKeys.globalBandwidthLimit)
        } else {
            userDefaults.removeObject(forKey: SettingsKeys.globalBandwidthLimit)
        }
        userDefaults.set(newSettings.maxConcurrentTorrents, forKey: SettingsKeys.maxConcurrentTorrents)
        userDefaults.set(newSettings.defaultTorrentPriority.rawValue, forKey: SettingsKeys.defaultTorrentPriority)
        userDefaults.set(newSettings.seedingMode.rawValue, forKey: SettingsKeys.defaultSeedingMode)
        userDefaults.set(newSettings.targetRatio, forKey: SettingsKeys.defaultSeedingRatio)
        userDefaults.set(TimeInterval(newSettings.targetDurationMinutes * 60), forKey: SettingsKeys.defaultSeedingDuration)

        let previousBookmark = self.appSettings.defaultDownloadDirectoryBookmark
        self.appSettings = newSettings
        DownloadNotificationManager.notificationPolicy = newSettings.notificationPolicy
        if newSettings.defaultDownloadDirectoryBookmark != previousBookmark,
           let bookmarked = newSettings.resolvedDefaultDownloadDirectory() {
            do {
                let verified = try Self.ensureDirectoryExistsAndWritable(bookmarked.url)
                self.downloadsDirectoryURL = verified
            } catch {
                self.errorMessage = "Selected downloads folder is not writable (\(error.localizedDescription))."
            }
        }
        self.selectedSortOrder = newSettings.downloadSortOrder
        rebuildUnifiedTransfers()
        let engineConfig = newSettings.makeEngineConfiguration()

        try await engine.updateConfiguration(engineConfig)
        if let te = torrentEngine {
            do {
                try await te.updateConfiguration(engineConfig)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
            }
        }
        await (await resolveStreamingOrchestrator())?.updateConfiguration(engineConfig)

        self.maxConcurrentDownloads = newSettings.maxConcurrentDownloads
        self.maxGlobalRequests = newSettings.maxGlobalRequests
        self.globalBandwidthLimitBytesPerSecond = engineConfig.globalBandwidthLimitBytesPerSecond
        self.maxConcurrentTorrents = newSettings.maxConcurrentTorrents
        self.defaultTorrentPriority = newSettings.defaultTorrentPriority
        self.defaultSeedingPreference = engineConfig.defaultSeedingPreference
        await applyPowerStatePolicy()
    }

    /// Updates and persists notification category preferences, syncing `DownloadNotificationManager.notificationPolicy`.
    public func updateNotificationPolicy(_ policy: DownloadNotificationPolicy) {
        var updated = appSettings
        updated.notificationPolicy = policy
        updated.save(to: userDefaults)
        self.appSettings = updated
        DownloadNotificationManager.notificationPolicy = policy
    }

    public func handleIntentCommand(_ command: AppIntentCommand) async {
        switch command {
        case .addDownload(let urlString):
            self.addDownloadPrefilledURL = urlString
            self.showAddDownloadSheet = true
        case .pauseAll:
            await pauseAll()
        case .resumeAll:
            await resumeAll()
        }
    }

    // MARK: - Power Awareness, Archive Extraction & Queue Backup

    /// Applies Low Power Mode and battery-aware concurrency throttling or auto-pause based on `PowerStateMonitor`.
    public func applyPowerStatePolicy() async {
        let isLowPowerOrBattery = powerStateMonitor.shouldThrottleBackgroundWork
        if appSettings.pauseOnLowBattery && isLowPowerOrBattery {
            await engine.pauseAllDownloads()
            showNotification("Low battery detected: active downloads paused automatically.")
            return
        }

        let shouldThrottle = appSettings.throttleOnLowPowerMode && isLowPowerOrBattery
        guard shouldThrottle != isPowerThrottlingActive else { return }

        isPowerThrottlingActive = shouldThrottle
        let targetConcurrency = shouldThrottle ? 1 : max(1, appSettings.maxConcurrentDownloads)
        do {
            try await engine.setMaxConcurrentDownloads(targetConcurrency)
            self.maxConcurrentDownloads = targetConcurrency
            if shouldThrottle {
                showNotification("Low Power throttling active: concurrent downloads limited to 1.")
            } else {
                showNotification("Power throttling cleared: concurrency restored to \(targetConcurrency).")
            }
        } catch {
            PipelineLogger.shared.log(
                stage: .queue,
                message: "[DownloadManagerViewModel] Failed to apply power throttling concurrency: \(error.localizedDescription)"
            )
        }
    }

    /// Extracts a completed `.zip` or `.rar` transfer into a sibling folder using `ArchiveExtractor`.
    public func extractArchive(for transfer: UnifiedTransfer) async {
        let archiveURL = transfer.destinationURL
        guard ArchiveExtractor.canExtract(url: archiveURL) else {
            errorMessage = "Supported archive formats: .zip, .rar, .tar, .tar.gz, .tgz, .gz."
            return
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            errorMessage = "Archive file not found at '\(archiveURL.lastPathComponent)'."
            return
        }

        let destinationDir = archiveURL.deletingPathExtension()
        do {
            let extracted = try await Self.runArchiveExtraction(archiveURL: archiveURL, to: destinationDir)
            await refreshSnapshots()
            showNotification("Extracted \(extracted.count) file(s) to '\(destinationDir.lastPathComponent)'.")
        } catch {
            errorMessage = "Archive extraction failed: \(error.localizedDescription)"
        }
    }

    nonisolated private static func runArchiveExtraction(archiveURL: URL, to destinationDir: URL) async throws -> [URL] {
        try ArchiveExtractor.extract(archiveURL: archiveURL, to: destinationDir)
    }

    /// Exports the current download queue as a versioned JSON backup.
    public func exportQueueData(includeCompleted: Bool = true) async throws -> Data {
        try await engine.exportQueueData(includeCompleted: includeCompleted)
    }

    /// Imports queued downloads from a `QueueExportManifest` JSON backup.
    @discardableResult
    public func importQueueData(_ data: Data, autoStart: Bool = false) async throws -> Int {
        let report = try await importQueueDataWithReport(data, autoStart: autoStart)
        return report.importedItems.count
    }

    /// Imports queued downloads from a `QueueExportManifest` JSON backup and returns the full import report.
    public func importQueueDataWithReport(_ data: Data, autoStart: Bool = false) async throws -> QueueImportReport {
        let report = try await engine.importQueueDataWithReport(
            data,
            destinationDirectory: downloadsDirectoryURL,
            autoStart: autoStart
        )
        await refreshSnapshots()
        if report.authWarningCount > 0 {
            showNotification("Imported \(report.importedItems.count) queued download(s). \(report.authWarningCount) item(s) had authentication headers stripped and may fail until re-authenticated.")
        } else {
            showNotification("Imported \(report.importedItems.count) queued download(s).")
        }
        return report
    }

    public func updateSettings(
        maxConcurrent: Int,
        maxGlobalRequests: Int,
        globalBandwidthLimit: Int64?
    ) async throws {
        guard maxConcurrent >= 1 else {
            let error = "Maximum concurrent downloads must be at least 1."
            self.errorMessage = error
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }
        guard maxGlobalRequests >= 1 else {
            let error = "Global active HTTP request limit must be at least 1."
            self.errorMessage = error
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }

        var updated = appSettings
        updated.maxConcurrentDownloads = maxConcurrent
        updated.maxGlobalRequests = maxGlobalRequests
        if let limit = globalBandwidthLimit, limit > 0 {
            updated.enableGlobalSpeedLimit = true
            updated.globalSpeedLimitKBps = Int(limit / 1024)
            updated.globalBandwidthLimitBytes = limit
        } else {
            updated.enableGlobalSpeedLimit = false
            updated.globalBandwidthLimitBytes = nil
        }
        try await applySettings(updated)
    }

    public func applyPersistedSettings() async throws {
        try await applySettings(appSettings)
    }

    public func restoreQueue(autoStart: Bool = false) async throws {
        do {
            try await engine.restoreQueue(autoStart: autoStart)
            let effectiveOrchestrator = await resolveStreamingOrchestrator()
            await effectiveOrchestrator?.restoreStreamingTransfers(resumeInterrupted: autoStart)
            if let te = torrentEngine {
                do {
                    try await te.start()
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            }
            await refreshSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }
}

// MARK: - BrowserDownloadDelegate Conformance

extension DownloadManagerViewModel: BrowserDownloadDelegate {
    private func uniqueDownloadURL(in directory: URL, filename: String) -> URL {
        let original = URL(fileURLWithPath: filename).lastPathComponent
        let base = URL(fileURLWithPath: original).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: original).pathExtension
        var candidate = directory.appendingPathComponent(original)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(name)
            suffix += 1
        }
        return candidate
    }

    public func importCompletedBrowserFile(
        fileURL: URL,
        filename: String,
        expectedSize: Int64?,
        originalURL: URL? = nil,
        mimeType: String? = nil
    ) async throws {
        guard fileURL.isFileURL,
              FileManager.default.fileExists(atPath: fileURL.path) else {
            throw BrowserDownloadDelegateError.completedFileImportUnavailable
        }
        if let expectedSize {
            let actualSize = FileManager.default.fileSize(atPath: fileURL.path)
            guard actualSize == expectedSize else {
                throw BrowserDownloadDelegateError.completedFileImportUnavailable
            }
        }

        let targetDirectory: URL
        if appSettings.isAutomaticCategorizationEnabled {
            let cat = DownloadCategoryClassifier.classify(mimeType: mimeType, filename: filename)
            targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
        } else {
            targetDirectory = downloadsDirectoryURL
        }

        try FileManager.default.createDirectory(
            at: targetDirectory,
            withIntermediateDirectories: true
        )
        let destination = uniqueDownloadURL(
            in: targetDirectory,
            filename: filename
        )
        let temporaryDestination = targetDirectory
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).partial")
        do {
            try FileManager.default.copyItem(at: fileURL, to: temporaryDestination)
            try FileManager.default.moveItem(at: temporaryDestination, to: destination)
        } catch {
            do {
                try FileManager.default.removeItem(at: temporaryDestination)
            } catch {
                PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to remove temporaryDestination \(temporaryDestination.path): \(error)")
            }
            throw error
        }
        do {
            _ = try await engine.importCompletedFile(
                fileURL: destination,
                originalURL: originalURL ?? fileURL,
                filename: filename,
                mimeType: mimeType
            )
        } catch {
            do {
                try FileManager.default.removeItem(at: destination)
            } catch {
                PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to remove destination \(destination.path): \(error)")
            }
            throw error
        }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to remove source fileURL \(fileURL.path): \(error)")
        }
        await refreshSnapshots()
    }

    public func handleDownloadRequest(
        url: URL,
        filename: String?,
        threadCount: Int,
        speedLimitBytesPerSecond: Int64?
    ) async throws {
        try await handleDownloadRequest(
            url: url,
            filename: filename,
            threadCount: threadCount,
            speedLimitBytesPerSecond: speedLimitBytesPerSecond,
            headers: nil
        )
    }

    public func handleDownloadRequest(
        url: URL,
        filename: String?,
        threadCount: Int,
        speedLimitBytesPerSecond: Int64?,
        headers: [String: String]?
    ) async throws {
        _ = try await addDownload(
            urlText: url.absoluteString,
            filename: filename,
            threadCount: threadCount,
            speedLimitBytesPerSecond: speedLimitBytesPerSecond,
            headers: headers ?? [:],
            persistSensitiveHeaders: false,
            transportPolicy: .foreground,
            autoStart: true
        )
    }

    public var unifiedTransfersList: [UnifiedTransfer] {
        unifiedTransfers
    }

    public var downloadRecoveryManager: DownloadRecoveryManager? {
        recoveryManager
    }

    public func recordFailedBrowserDownload(
        url: URL,
        filename: String,
        reason: String,
        mimeType: String?
    ) async {
        await recordFailedDownloadItem(
            url: url,
            filename: filename,
            reason: reason,
            mimeType: mimeType
        )
    }

    public func beginPreparingBrowserDownload(
        id: String,
        url: URL,
        filename: String,
        mimeType: String?
    ) async {
        let lastComponent = URL(fileURLWithPath: filename).lastPathComponent
        let sanitized = FilenameExtensionHelper.sanitizeFilename(lastComponent)
        let resolvedFilename = sanitized.isEmpty ? "stream_\(UUID().uuidString.prefix(8)).mp4" : sanitized
        let targetDirectory: URL
        if appSettings.isAutomaticCategorizationEnabled {
            let cat = DownloadCategoryClassifier.classify(mimeType: mimeType, filename: resolvedFilename)
            targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
        } else {
            targetDirectory = downloadsDirectoryURL
        }
        let destURL = targetDirectory.appendingPathComponent(resolvedFilename)
        let snap = await engine.registerPreparingDownload(
            id: id,
            url: url,
            destinationURL: destURL,
            filename: resolvedFilename,
            mimeType: mimeType
        )
        upsertSnapshot(snap)
    }

    public func completePreparingBrowserDownload(id: String) async {
        await engine.removePreparingDownload(id: id)
        downloads.removeAll { $0.id == id }
        await refreshSnapshots()
    }

    public func failPreparingBrowserDownload(id: String, reason: String) async {
        await engine.failStreamingDownload(id: id, reason: reason)
        await refreshSnapshots()
    }

    /// Defensive handler for direct candidate download taps from UI components.
    public func handleDownloadTap(candidate: BrowserMediaCandidate) {
        guard let url = candidate.httpURL ?? URL(string: candidate.rawURL) else {
            errorMessage = "Invalid URL: The grabber captured a malformed link."
            return
        }

        if candidate.blobKind == .mediaSource || candidate.kind == .mediaSource || (url.scheme?.lowercased() == "blob" && candidate.mimeType == nil) {
            errorMessage = "This site uses MediaSource streaming. You must download the manifest (.m3u8 or .mpd) instead."
            return
        }

        guard url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" else {
            errorMessage = "Unsupported link type: \(url.scheme ?? "unknown"). Cannot download directly."
            return
        }

        if candidate.kind == .hlsManifest || candidate.kind == .dashManifest || url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "mpd" {
            errorMessage = "Streaming playlist manifest. Use the streaming workflow to download and assemble this media."
            return
        }

        if url.pathExtension.lowercased() == "ts" || url.pathExtension.lowercased() == "m4s" {
            errorMessage = "This is a streaming segment chunk. Download the playlist manifest (.m3u8 or .mpd) instead."
            return
        }

        Task { @MainActor in
            do {
                let filename = candidate.suggestedFilename.isEmpty ? nil : candidate.suggestedFilename
                let headers = candidate.requestContext?.effectiveHeaders(for: url, includeCredentials: true) ?? [:]
                _ = try await addDownload(urlText: url.absoluteString, filename: filename, headers: headers)
            } catch {
                errorMessage = "Engine error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Schedule Integration

    public func loadScheduleRules() async {
        await scheduleCoordinator.loadRules()
        self.scheduleRules = scheduleCoordinator.rules
    }

    public func isScheduled(transferID: String) -> Bool {
        scheduleCoordinator.isScheduled(downloadID: transferID)
    }

    public func toggleScheduled(transferID: String) {
        Task { @MainActor in
            await scheduleCoordinator.toggleScheduled(downloadID: transferID)
            self.scheduleRules = scheduleCoordinator.rules
            self.userNotificationMessage = isScheduled(transferID: transferID) ? "Added to Schedule" : "Removed from Schedule"
        }
    }

    public func saveScheduleRule(_ rule: ScheduleRule) async {
        do {
            try await scheduleCoordinator.saveRule(rule)
            self.scheduleRules = scheduleCoordinator.rules
            self.userNotificationMessage = rule.isEnabled
                ? "Schedule enabled. Notifications explain when the window starts and ends; iOS may delay background work."
                : "Schedule updated successfully"
        } catch {
            self.errorMessage = "Failed to save schedule: \(error.localizedDescription)"
        }
    }

    public func reconcileSchedule() async {
        let report = await scheduleCoordinator.reconcile()
        if !report.resumedDownloadIDs.isEmpty || !report.pausedDownloadIDs.isEmpty {
            await refreshSnapshots()
        }
    }
}

// MARK: - BrowserMagnetDelegate Conformance

extension DownloadManagerViewModel: BrowserMagnetDelegate {
    public var isTorrentEngineAvailable: Bool {
        torrentEngine != nil
    }

    public var isTorrentBackendNative: Bool {
        torrentEngine != nil && TorrentEngine.isNativeBackendAvailable
    }

    public func handleMagnetLink(_ magnet: MagnetLink) async throws {
        _ = try await addTorrent(magnetURI: magnet.uri.absoluteString)
    }
}

// MARK: - DownloadNotificationActionDelegate Conformance

extension DownloadManagerViewModel: DownloadNotificationActionDelegate {
    public func handleNotificationAction(actionIdentifier: String, transferID: String, userInfo: [String: Any]) {
        Task { @MainActor in
            switch actionIdentifier {
            case DownloadNotificationAction.pause:
                do {
                    try await self.pauseTransfer(id: transferID)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            case DownloadNotificationAction.resume:
                do {
                    try await self.resumeTransfer(id: transferID)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            case DownloadNotificationAction.cancel:
                do {
                    try await self.cancelDownload(id: transferID)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            case DownloadNotificationAction.retry:
                do {
                    try await self.retryDownload(id: transferID)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            case DownloadNotificationAction.remove:
                do {
                    try await self.cancelDownload(id: transferID, deleteFile: true)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
                }
            case DownloadNotificationAction.openInFiles:
                if let path = userInfo[DownloadNotificationManager.destinationURLUserInfoKey] as? String {
                    let fileURL = URL(fileURLWithPath: path)
                    #if canImport(UIKit) && !os(watchOS)
                    _ = await UIApplication.shared.open(fileURL)
                    #endif
                }
            default:
                break
            }
        }
    }
}
