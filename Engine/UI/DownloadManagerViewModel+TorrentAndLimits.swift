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
    // MARK: - Torrent Operations

    private func applyCustomTrackers(to infoHash: String, using torrentEngine: TorrentEngine) async {
        for rawTracker in appSettings.customTorrentTrackers {
            let trimmed = rawTracker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            do {
                try await torrentEngine.addTracker(url: trimmed, tier: 0, for: infoHash)
            } catch is CancellationError {
                return
            } catch {
                PipelineLogger.shared.log(stage: .torrent, message: "[CustomTracker] Failed to add tracker \(trimmed) to \(infoHash): \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    public func addTorrent(
        magnetURI: String,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority? = nil,
        isSequential: Bool = false
    ) async throws -> UnifiedTransfer {
        guard let te = torrentEngine else {
            let error = "Torrent engine is not initialized."
            self.errorMessage = error
            let trimmed = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let magnetURL = URL(string: trimmed) {
                await recordFailedDownloadItem(
                    url: magnetURL,
                    filename: name ?? "Torrent Download",
                    reason: error,
                    category: .torrents
                )
            }
            throw TorrentEngineError.sessionNotRunning
        }
        if !TorrentEngine.isNativeBackendAvailable {
            self.errorMessage = "BitTorrent downloads require the native libtorrent backend, which is not linked in this build."
        }

        let trimmed = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedMagnet: MagnetLink
        do {
            parsedMagnet = try MagnetLinkParser.parse(trimmed)
        } catch {
            let message = "Invalid Magnet URI: provide a magnet link with a supported BitTorrent info-hash."
            self.errorMessage = message
            if !trimmed.isEmpty {
                let fallbackURL = URL(string: trimmed) ?? URL(string: "https://invalid-magnet.local")!
                await recordFailedDownloadItem(
                    url: fallbackURL,
                    filename: name ?? "Invalid Magnet",
                    reason: message,
                    category: .torrents
                )
            }
            throw TorrentEngineError.invalidMagnetURI("redacted")
        }
        let normalizedMagnetURI = parsedMagnet.uri.absoluteString

        let targetDir: URL
        if let explicitDir = saveDirectoryURL {
            targetDir = explicitDir
        } else if appSettings.isAutomaticCategorizationEnabled {
            targetDir = (tryLogged({ try categoryDownloadsDirectory(for: .torrents) })) ?? downloadsDirectoryURL
        } else {
            targetDir = downloadsDirectoryURL
        }
        do {
            try Self.ensureDirectoryExistsAndWritable(targetDir)
        } catch {
            let msg = "Cannot start torrent: destination directory is not writable (\(error.localizedDescription))"
            PipelineLogger.shared.log("[DownloadManager] \(msg)")
            self.errorMessage = msg
            await recordFailedDownloadItem(
                url: parsedMagnet.uri,
                filename: name ?? "Torrent Download",
                reason: msg,
                category: .torrents
            )
            throw error
        }

        let resolvedPriority = priority ?? defaultTorrentPriority
        do {
            let task = try await te.addTorrent(
                magnetURI: normalizedMagnetURI,
                name: name,
                saveDirectoryURL: targetDir,
                priority: resolvedPriority,
                isSequential: isSequential
            )
            do {
                try await te.setSeedingPreference(defaultSeedingPreference, for: task.infoHash)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
            }
            await applyCustomTrackers(to: task.infoHash, using: te)
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
            await recordFailedDownloadItem(
                url: parsedMagnet.uri,
                filename: name ?? "Torrent Download",
                reason: error.localizedDescription,
                category: .torrents
            )
            throw error
        }
    }

    @discardableResult
    public func addTorrent(
        fileURL: URL,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority? = nil,
        isSequential: Bool = false
    ) async throws -> UnifiedTransfer {
        guard let te = torrentEngine else {
            let error = "Torrent engine is not initialized."
            self.errorMessage = error
            await recordFailedDownloadItem(
                url: fileURL,
                filename: name ?? fileURL.lastPathComponent,
                reason: error,
                category: .torrents
            )
            throw TorrentEngineError.sessionNotRunning
        }
        if !TorrentEngine.isNativeBackendAvailable {
            self.errorMessage = "BitTorrent downloads require the native libtorrent backend, which is not linked in this build."
        }

        let resolvedPriority = priority ?? defaultTorrentPriority
        do {
            #if os(iOS) || os(macOS)
            let hasSecurityScope = fileURL.startAccessingSecurityScopedResource()
            defer {
                if hasSecurityScope {
                    fileURL.stopAccessingSecurityScopedResource()
                }
            }
            #endif

            let targetDir = saveDirectoryURL ?? downloadsDirectoryURL
            do {
                try Self.ensureDirectoryExistsAndWritable(targetDir)
            } catch {
                let msg = "Cannot start torrent: destination directory is not writable (\(error.localizedDescription))"
                PipelineLogger.shared.log("[DownloadManager] \(msg)")
                self.errorMessage = msg
                throw error
            }

            let task = try await te.addTorrent(
                fileURL: fileURL,
                name: name,
                saveDirectoryURL: targetDir,
                priority: resolvedPriority,
                isSequential: isSequential
            )
            do {
                try await te.setSeedingPreference(defaultSeedingPreference, for: task.infoHash)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
            }
            await applyCustomTrackers(to: task.infoHash, using: te)
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
            await recordFailedDownloadItem(
                url: fileURL,
                filename: name ?? fileURL.lastPathComponent,
                reason: error.localizedDescription,
                category: .torrents
            )
            throw error
        }
    }

    @discardableResult
    public func addTorrent(
        data: Data,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority? = nil,
        isSequential: Bool = false
    ) async throws -> UnifiedTransfer {
        let fallbackTorrentURL = URL(string: "torrent://\(UUID().uuidString.lowercased())")!
        guard let te = torrentEngine else {
            let error = "Torrent engine is not initialized."
            self.errorMessage = error
            await recordFailedDownloadItem(
                url: fallbackTorrentURL,
                filename: name ?? "Torrent Download",
                reason: error,
                category: .torrents
            )
            throw TorrentEngineError.sessionNotRunning
        }
        if !TorrentEngine.isNativeBackendAvailable {
            self.errorMessage = "BitTorrent downloads require the native libtorrent backend, which is not linked in this build."
        }

        let resolvedPriority = priority ?? defaultTorrentPriority
        let targetDir: URL
        if let explicitDir = saveDirectoryURL {
            targetDir = explicitDir
        } else if appSettings.isAutomaticCategorizationEnabled {
            targetDir = (tryLogged({ try categoryDownloadsDirectory(for: .torrents) })) ?? downloadsDirectoryURL
        } else {
            targetDir = downloadsDirectoryURL
        }
        do {
            try Self.ensureDirectoryExistsAndWritable(targetDir)
        } catch {
            let msg = "Cannot start torrent: destination directory is not writable (\(error.localizedDescription))"
            PipelineLogger.shared.log("[DownloadManager] \(msg)")
            self.errorMessage = msg
            await recordFailedDownloadItem(
                url: fallbackTorrentURL,
                filename: name ?? "Torrent Download",
                reason: msg,
                category: .torrents
            )
            throw error
        }

        do {
            let task = try await te.addTorrent(
                data: data,
                name: name,
                saveDirectoryURL: targetDir,
                priority: resolvedPriority,
                isSequential: isSequential
            )
            do {
                try await te.setSeedingPreference(defaultSeedingPreference, for: task.infoHash)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[DownloadManagerViewModel.swift] \(error.localizedDescription)")
            }
            await applyCustomTrackers(to: task.infoHash, using: te)
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
            await recordFailedDownloadItem(
                url: fallbackTorrentURL,
                filename: name ?? "Torrent Download",
                reason: error.localizedDescription,
                category: .torrents
            )
            throw error
        }
    }

    public func pauseTorrent(infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.pause(infoHash: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func resumeTorrent(infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.resume(infoHash: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func removeTorrent(infoHash: String, deleteFiles: Bool = false) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.remove(infoHash: infoHash, deleteFiles: deleteFiles)
            torrentTasks.removeAll { $0.infoHash.caseInsensitiveCompare(infoHash) == .orderedSame }
            if selectedTransfer?.infoHash?.caseInsensitiveCompare(infoHash) == .orderedSame {
                selectedTransfer = nil
            }
            rebuildUnifiedTransfers()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func setTorrentPriority(_ priority: TorrentPriority, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.setPriority(priority, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Fetches all files for a given torrent info-hash, updating internal cache.
    public func fetchTorrentFiles(for infoHash: String) async -> [TorrentFileInfo] {
        guard let te = torrentEngine else { return [] }
        let files = (await te.files(for: infoHash)) ?? []
        torrentFilesCache[infoHash] = files
        return files
    }

    /// Updates the download priority for a single file within a multi-file torrent.
    public func setTorrentFilePriority(infoHash: String, fileIndex: Int, priority: TorrentFilePriority) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.setFilePriority(priority, forFileAt: fileIndex, in: infoHash)
            let updatedFiles = (await te.files(for: infoHash)) ?? []
            torrentFilesCache[infoHash] = updatedFiles
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Updates download priorities for multiple files within a multi-file torrent in batch.
    public func setTorrentFilePriorities(infoHash: String, priorities: [Int: TorrentFilePriority]) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.setFilePriorities(priorities, for: infoHash)
            let updatedFiles = (await te.files(for: infoHash)) ?? []
            torrentFilesCache[infoHash] = updatedFiles
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Sets the seeding preference policy for a specific torrent.
    public func setSeedingPreference(infoHash: String, preference: SeedingPreference) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.setSeedingPreference(preference, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Milestone 4.2: Sequential Download Mode & Tracker Management

    public func setSequentialDownload(_ sequential: Bool, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.setSequentialDownload(sequential, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func fetchTrackers(for infoHash: String) async -> [TorrentTrackerInfo] {
        guard let te = torrentEngine else { return [] }
        return await te.trackers(for: infoHash)
    }

    public func addTracker(url: String, tier: Int = 0, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.addTracker(url: url, tier: tier, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func removeTracker(url: String, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.removeTracker(url: url, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func replaceTrackers(_ urls: [String], for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.replaceTrackers(urls, for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func forceReannounce(for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.forceReannounce(for: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Torrent Background Lifecycle

    public func suspendTorrentEngineForBackground() async {
        torrentRefreshTask?.cancel()
        torrentRefreshTask = nil
        if let te = torrentEngine {
            await te.suspendForBackground()
        }
        await refreshTorrentSnapshots()
    }

    public func resumeTorrentEngineFromBackground() async {
        if let te = torrentEngine {
            await te.resumeFromBackground()
            startTorrentPolling()
        }
        await refreshTorrentSnapshots()
    }

    // MARK: - Bandwidth & Rate Limits

    public func setSessionTorrentDownloadLimit(_ bytesPerSecond: Int) async throws {
        guard let te = torrentEngine else { return }
        try await te.setSessionDownloadLimit(bytesPerSecond)
    }

    public func setSessionTorrentUploadLimit(_ bytesPerSecond: Int) async throws {
        guard let te = torrentEngine else { return }
        try await te.setSessionUploadLimit(bytesPerSecond)
    }

    public func setTorrentDownloadLimit(bytesPerSecond: Int, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        try await te.setDownloadLimit(bytesPerSecond, for: infoHash)
        await refreshTorrentSnapshots()
    }

    public func setTorrentUploadLimit(bytesPerSecond: Int, for infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        try await te.setUploadLimit(bytesPerSecond, for: infoHash)
        await refreshTorrentSnapshots()
    }

    public func setTorrentDownloadLimit(id: UUID, bytesPerSecond: Int) async throws {
        guard let task = torrentTasks.first(where: { $0.id == id }) else { return }
        try await setTorrentDownloadLimit(bytesPerSecond: bytesPerSecond, for: task.infoHash)
    }

    public func setTorrentUploadLimit(id: UUID, bytesPerSecond: Int) async throws {
        guard let task = torrentTasks.first(where: { $0.id == id }) else { return }
        try await setTorrentUploadLimit(bytesPerSecond: bytesPerSecond, for: task.infoHash)
    }

    // MARK: - Error Recovery & Piece Hash Integrity

    public func recheckTorrent(infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.recheckTorrent(withHash: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func retryTorrent(infoHash: String) async throws {
        guard let te = torrentEngine else { return }
        do {
            try await te.retryTorrent(withHash: infoHash)
            await refreshTorrentSnapshots()
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    public func recheckTorrent(id: UUID) async throws {
        guard let task = torrentTasks.first(where: { $0.id == id }) else { return }
        try await recheckTorrent(infoHash: task.infoHash)
    }

    public func retryTorrent(id: UUID) async throws {
        guard let task = torrentTasks.first(where: { $0.id == id }) else { return }
        try await retryTorrent(infoHash: task.infoHash)
    }

    /// Imports a `.dat` or `.p2p` IP blocklist file, applies it to the active torrent session if enabled, and returns the rule count.
    @discardableResult
    public func importIPFilter(from fileURL: URL) async throws -> Int {
        let ranges = try TorrentIPFilterStore.importBlocklist(from: fileURL)
        if appSettings.ipFilterEnabled, let te = torrentEngine {
            try await te.applyIPFilter(ranges: ranges)
        }
        return ranges.count
    }

    /// Downloads and refreshes the IP blocklist from a remote URL, applying it to the active torrent session if enabled.
    @discardableResult
    public func refreshIPFilter(from remoteURL: URL) async throws -> Int {
        let ranges = try await TorrentIPFilterStore.refreshBlocklist(from: remoteURL)
        if appSettings.ipFilterEnabled, let te = torrentEngine {
            try await te.applyIPFilter(ranges: ranges)
        }
        return ranges.count
    }

    /// Configures and persists the default seeding preference for new torrents.
    public func updateSeedingSettings(defaultPreference: SeedingPreference) {
        self.defaultSeedingPreference = defaultPreference
        userDefaults.set(defaultPreference.mode.rawValue, forKey: SettingsKeys.defaultSeedingMode)
        userDefaults.set(defaultPreference.targetRatio, forKey: SettingsKeys.defaultSeedingRatio)
        userDefaults.set(defaultPreference.targetDurationSeconds, forKey: SettingsKeys.defaultSeedingDuration)
    }

    public func updateTorrentSettings(
        maxConcurrentTorrents: Int,
        defaultPriority: TorrentPriority,
        seedingPreference: SeedingPreference? = nil
    ) async throws {
        guard maxConcurrentTorrents >= 1 else {
            let error = "Max concurrent torrents must be at least 1."
            self.errorMessage = error
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }

        var updated = appSettings
        updated.maxConcurrentTorrents = maxConcurrentTorrents
        updated.defaultTorrentPriority = defaultPriority
        if let pref = seedingPreference {
            updated.seedingMode = pref.mode
            updated.targetRatio = pref.targetRatio
            updated.targetDurationMinutes = Int(pref.targetDurationSeconds / 60)
        }
        try await applySettings(updated)
    }

    public func updateTorrentSettings(maxConcurrent: Int, defaultPriority: TorrentPriority) async throws {
        try await updateTorrentSettings(maxConcurrentTorrents: maxConcurrent, defaultPriority: defaultPriority, seedingPreference: nil)
    }

}
