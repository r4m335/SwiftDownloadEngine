import Foundation

#if !canImport(LibTorrent)

/// Fallback TorrentEngine for environments without native LibTorrent bridging (e.g. Linux WSL unit tests / headless CI).
/// Implements identical public actor interface backed by TorrentPersistenceStore and TorrentQueueScheduler.
public actor TorrentEngine {
    public static let isNativeBackendAvailable: Bool = false

    private let persistenceStore: TorrentPersistenceStore
    private var scheduler: TorrentQueueScheduler?
    private let storageDirectoryURL: URL
    private let portStart: UInt
    private let portEnd: UInt
    private var currentMaxConcurrentTorrents: Int
    public private(set) var configuration: EngineConfiguration
    private var isRunning = false
    public private(set) var isSuspended: Bool = false
    private var tasks: [String: TorrentTask] = [:]

    private var _sessionDownloadLimit: Int = 0
    private var _sessionUploadLimit: Int = 0
    private var _torrentDownloadLimits: [String: Int] = [:]
    private var _torrentUploadLimits: [String: Int] = [:]
    private var periodicResumeTask: Task<Void, Never>?
    public private(set) var periodicResumeSaveIntervalSeconds: TimeInterval = 60.0
    public private(set) var periodicResumeSaveCount: Int = 0
    public var isPeriodicResumeSavingActive: Bool {
        periodicResumeTask != nil && !(periodicResumeTask?.isCancelled ?? true)
    }

    public func setPeriodicResumeSaveInterval(_ seconds: TimeInterval) {
        periodicResumeSaveIntervalSeconds = max(0.05, seconds)
        if isRunning && !isSuspended {
            startPeriodicFastResumeSaving()
        }
    }

    public init(
        configuration: EngineConfiguration = .default,
        storageDirectoryURL: URL,
        portStart: UInt = 6881,
        portEnd: UInt = 6891,
        persistenceStore: TorrentPersistenceStore? = nil
    ) throws {
        self.configuration = configuration
        self.storageDirectoryURL = storageDirectoryURL
        self.portStart = portStart
        self.portEnd = portEnd
        self.currentMaxConcurrentTorrents = configuration.maxConcurrentTorrents
        if let store = persistenceStore {
            self.persistenceStore = store
        } else {
            let persistURL = storageDirectoryURL.appendingPathComponent("TorrentMetadata", isDirectory: true)
            self.persistenceStore = try TorrentPersistenceStore(storageDirectoryURL: persistURL)
        }
    }

    public init(
        storageDirectoryURL: URL,
        portStart: UInt = 6881,
        portEnd: UInt = 6891,
        maxConcurrentTorrents: Int,
        persistenceStore: TorrentPersistenceStore? = nil
    ) throws {
        var config = EngineConfiguration.default
        config.maxConcurrentTorrents = maxConcurrentTorrents
        try self.init(
            configuration: config,
            storageDirectoryURL: storageDirectoryURL,
            portStart: portStart,
            portEnd: portEnd,
            persistenceStore: persistenceStore
        )
    }

    private func logBridge(_ context: String, _ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            PipelineLogger.shared.log("[TorrentEngine] \(context) failed: \(error)")
        }
    }

    private func logAsync(_ context: String, _ operation: () async throws -> Void) async {
        do {
            try await operation()
        } catch {
            PipelineLogger.shared.log("[TorrentEngine] \(context) failed: \(error)")
        }
    }

    public func updateConfiguration(_ newConfig: EngineConfiguration) async throws {
        self.configuration = newConfig
        try await setMaxConcurrentTorrents(newConfig.maxConcurrentTorrents)
        if let dl = newConfig.torrentDownloadRateLimit {
            await logAsync("updateConfiguration.setSessionDownloadLimit") { try await setSessionDownloadLimit(dl) }
        }
        if isRunning {
            await logAsync("updateConfiguration.setSessionUploadLimit") {
                try await setSessionUploadLimit(newConfig.torrentUploadRateLimit ?? 0)
            }
        }
    }

    public func start() async throws {
        guard !isRunning else { return }
        isRunning = true
        PipelineLogger.shared.log("[TorrentEngine] Native LibTorrent backend is not linked in this build; peer transfers are unavailable.")
        let scheduler = try await TorrentQueueScheduler(
            persistenceStore: persistenceStore,
            maxConcurrentTorrents: currentMaxConcurrentTorrents
        )
        self.scheduler = scheduler
        let records = await scheduler.allRecords()
        for record in records {
            let state: TorrentState = record.isExplicitlyPaused ? .paused : .queued
            var task = TorrentTask(
                id: record.id,
                source: record.source,
                name: record.name,
                savePath: record.savePath,
                state: state,
                createdAt: record.createdAt,
                infoHash: record.infoHash,
                infoHashV1: record.infoHashV1,
                infoHashV2: record.infoHashV2,
                priority: record.priority,
                isExplicitlyPaused: record.isExplicitlyPaused,
                isSequentialDownload: record.isSequentialDownload,
                filePriorities: record.filePriorities,
                seedingPreference: record.seedingPreference,
                downloadLimit: _torrentDownloadLimits[record.infoHash.lowercased()] ?? 0,
                uploadLimit: _torrentUploadLimits[record.infoHash.lowercased()] ?? 0,
                isSeedingComplete: record.isSeedingComplete
            )
            if let custom = record.customTrackers {
                task.trackers = custom.enumerated().map { idx, u in
                    TorrentTrackerInfo(tier: idx, url: u, state: .notContacted)
                }
            }
            tasks[record.infoHash.lowercased()] = task
        }

        if let dl = configuration.torrentDownloadRateLimit {
            _sessionDownloadLimit = dl
        }
        if let ul = configuration.torrentUploadRateLimit {
            _sessionUploadLimit = ul
        }
        startPeriodicFastResumeSaving()
    }

    public func stop(timeoutSeconds: TimeInterval = 4.0) async {
        periodicResumeTask?.cancel()
        periodicResumeTask = nil
        isRunning = false
    }

    public func stop() async {
        await stop(timeoutSeconds: 3.0)
    }

    public func addTorrent(
        magnetURI: String,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority = .normal,
        isExplicitlyPaused: Bool = false,
        isSequential: Bool = false
    ) async throws -> TorrentTask {
        guard isRunning else { throw TorrentEngineError.sessionNotRunning }
        guard let infoHash = Self.extractInfoHash(from: magnetURI) else {
            throw TorrentEngineError.invalidMagnetURI(magnetURI)
        }
        guard let sched = scheduler else { throw TorrentEngineError.sessionNotRunning }
        if let duplicate = await sched.isDuplicate(infoHash: infoHash, source: magnetURI) {
            throw TorrentEngineError.duplicateTorrent(duplicate)
        }
        if tasks[infoHash.lowercased()] != nil {
            throw TorrentEngineError.duplicateTorrent(infoHash)
        }
        let saveDir = saveDirectoryURL ?? storageDirectoryURL
        let resolvedName = name ?? Self.extractDisplayName(from: magnetURI) ?? "Torrent-\(infoHash.prefix(8))"
        let hashes = TorrentMetadataParser.extractAllInfoHashes(from: magnetURI)

        let record: TorrentRecord
        do {
            record = try await sched.enqueue(
                infoHash: infoHash,
                source: magnetURI,
                name: resolvedName,
                savePath: saveDir.appendingPathComponent(resolvedName),
                priority: priority,
                isExplicitlyPaused: isExplicitlyPaused,
                isSequential: isSequential
            )
        } catch {
            throw error
        }

        var task = TorrentTask(
            id: record.id,
            source: record.source,
            name: record.name,
            savePath: record.savePath,
            state: record.state,
            createdAt: record.createdAt,
            infoHash: record.infoHash,
            infoHashV1: hashes.v1,
            infoHashV2: hashes.v2,
            priority: record.priority,
            isExplicitlyPaused: record.isExplicitlyPaused,
            isSequentialDownload: isSequential
        )
        task.errorMessage = "Native libtorrent backend is not linked in this build; peer transfers are unavailable."
        tasks[infoHash.lowercased()] = task
        return task
    }

    public func addTorrent(
        fileURL: URL,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority = .normal,
        isExplicitlyPaused: Bool = false,
        isSequential: Bool = false
    ) async throws -> TorrentTask {
        if let size = FileManager.default.fileSize(atPath: fileURL.path), size > 20 * 1024 * 1024 {
            throw TorrentEngineError.invalidTorrentFile("Torrent file exceeds 20MB: \(size) bytes")
        }
        let data = try Data(contentsOf: fileURL, options: .alwaysMapped)
        var resolvedName = name ?? fileURL.deletingPathExtension().lastPathComponent
        if name == nil, let parsed = Self.extractBencodedInfo(from: data), let parsedName = parsed.name {
            resolvedName = parsedName
        }
        return try await addTorrent(
            data: data,
            name: resolvedName,
            saveDirectoryURL: saveDirectoryURL,
            priority: priority,
            isExplicitlyPaused: isExplicitlyPaused,
            isSequential: isSequential
        )
    }

    public func addTorrent(
        data: Data,
        name: String? = nil,
        saveDirectoryURL: URL? = nil,
        priority: TorrentPriority = .normal,
        isExplicitlyPaused: Bool = false,
        isSequential: Bool = false
    ) async throws -> TorrentTask {
        guard isRunning else { throw TorrentEngineError.sessionNotRunning }
        guard !data.isEmpty else {
            throw TorrentEngineError.invalidTorrentFile("Empty data")
        }
        let infoHash: String
        let displayName: String
        if let parsed = Self.extractBencodedInfo(from: data) {
            infoHash = parsed.infoHash.lowercased()
            displayName = name ?? parsed.name ?? "Torrent-\(infoHash.prefix(8))"
        } else {
            let sha1 = data.prefix(20).map { String(format: "%02x", $0) }.joined()
            infoHash = (sha1.count == 40 ? sha1 : sha1.padding(toLength: 40, withPad: "0", startingAt: 0)).lowercased()
            displayName = name ?? "Torrent-\(infoHash.prefix(8))"
        }
        guard let sched = scheduler else { throw TorrentEngineError.sessionNotRunning }
        if let duplicate = await sched.isDuplicate(infoHash: infoHash, source: "raw-buffer") {
            throw TorrentEngineError.duplicateTorrent(duplicate)
        }
        if tasks[infoHash] != nil {
            throw TorrentEngineError.duplicateTorrent(infoHash)
        }
        let saveDir = saveDirectoryURL ?? storageDirectoryURL

        let record: TorrentRecord
        do {
            record = try await sched.enqueue(
                infoHash: infoHash,
                source: "raw-buffer",
                name: displayName,
                savePath: saveDir.appendingPathComponent(displayName),
                priority: priority,
                isExplicitlyPaused: isExplicitlyPaused,
                isSequential: isSequential
            )
        } catch {
            throw error
        }

        var task = TorrentTask(
            id: record.id,
            source: record.source,
            name: record.name,
            savePath: record.savePath,
            state: record.state,
            createdAt: record.createdAt,
            infoHash: record.infoHash,
            priority: record.priority,
            isExplicitlyPaused: record.isExplicitlyPaused,
            isSequentialDownload: isSequential
        )
        task.errorMessage = "Native libtorrent backend is not linked in this build; peer transfers are unavailable."
        tasks[infoHash] = task
        return task
    }

    public func pause(infoHash: String) async throws {
        guard isRunning else { throw TorrentEngineError.sessionNotRunning }
        let hash = infoHash.lowercased()
        guard var task = tasks[hash] else { throw TorrentEngineError.torrentNotFound }
        _ = try await scheduler?.pause(infoHash: hash)
        task.state = .paused
        task.isExplicitlyPaused = true
        tasks[hash] = task
    }

    public func pauseTorrent(infoHash: String) async throws {
        try await pause(infoHash: infoHash)
    }

    public func resume(infoHash: String) async throws {
        guard isRunning else { throw TorrentEngineError.sessionNotRunning }
        let hash = infoHash.lowercased()
        guard var task = tasks[hash] else { throw TorrentEngineError.torrentNotFound }
        let changes = try await scheduler?.resume(infoHash: hash) ?? (promoted: [], demoted: [])
        task.isExplicitlyPaused = false
        if let rec = await scheduler?.record(for: hash) {
            task.state = rec.state
        } else {
            task.state = changes.promoted.contains(hash) ? .downloading : .queued
        }
        tasks[hash] = task
    }

    public func resumeTorrent(infoHash: String) async throws {
        try await resume(infoHash: infoHash)
    }

    public func remove(infoHash: String, deleteFiles: Bool = false) async throws {
        guard isRunning else { throw TorrentEngineError.sessionNotRunning }
        let hash = infoHash.lowercased()
        guard let task = tasks[hash] else { throw TorrentEngineError.torrentNotFound }
        tasks.removeValue(forKey: hash)
        _ = try await scheduler?.remove(infoHash: hash)
        do {
            try await persistenceStore.deleteRecord(infoHash: hash)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to delete record for \(hash): \(error)")
        }
        do {
            try await persistenceStore.deleteResumeData(for: hash)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to delete resume data for \(hash): \(error)")
        }
        if deleteFiles {
            do {
                try FileManager.default.removeItem(at: task.savePath)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to remove torrent files at \(task.savePath.path): \(error)")
            }
        }
    }

    public func removeTorrent(infoHash: String, deleteFiles: Bool = false) async throws {
        try await remove(infoHash: infoHash, deleteFiles: deleteFiles)
    }

    public func setPriority(_ priority: TorrentPriority, for infoHash: String) async throws {
        let hash = infoHash.lowercased()
        guard var task = tasks[hash] else { throw TorrentEngineError.torrentNotFound }
        task.priority = priority
        tasks[hash] = task
        _ = try await scheduler?.setPriority(priority, for: hash)
    }

    public func task(for infoHash: String) async -> TorrentTask? {
        let hash = infoHash.lowercased()
        guard var task = tasks[hash] else { return nil }
        if let rec = await scheduler?.record(for: hash) {
            task.priority = rec.priority
            task.isExplicitlyPaused = rec.isExplicitlyPaused
            task.filePriorities = rec.filePriorities
            task.seedingPreference = rec.seedingPreference
            task.infoHashV1 = rec.infoHashV1
            task.infoHashV2 = rec.infoHashV2
            task.downloadLimit = _torrentDownloadLimits[hash] ?? 0
            task.uploadLimit = _torrentUploadLimits[hash] ?? 0
            task.isSuspended = isSuspended
            task.isSeedingComplete = rec.isSeedingComplete

            if rec.isExplicitlyPaused {
                task.state = .paused
            } else if rec.state == .queued {
                task.state = .queued
            } else {
                task.state = rec.state
            }

            if (task.state == .seeding || task.state == .finished) && !task.isExplicitlyPaused {
                let totalUploaded = max(rec.totalUploadedBytes, task.progress.bytesUploaded)
                let totalDownloaded = max(1, task.progress.totalBytes)
                let elapsed = rec.seedingStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0

                var shouldStop = rec.isSeedingComplete
                if !shouldStop, let sched = scheduler {
                    shouldStop = await sched.shouldStopSeeding(infoHash: hash, totalUploaded: totalUploaded, totalDownloaded: totalDownloaded, elapsedSeedingSeconds: elapsed)
                }

                if shouldStop {
                    await logAsync("task.markSeedingComplete(\(hash))") { try await scheduler?.markSeedingComplete(infoHash: hash) }
                    task.state = .finished
                    task.isSeedingComplete = true
                    DownloadNotificationManager.postTorrentSeedingStoppedNotification(name: task.name, infoHash: hash, reason: "Seeding limit reached")
                }
            }
            tasks[hash] = task
        }
        return task
    }

    public func files(for infoHash: String) async -> [TorrentFileInfo]? {
        let key = infoHash.lowercased()
        guard let task = tasks[key] else { return nil }
        let stored = await scheduler?.record(for: key)?.filePriorities ?? [:]
        let p1 = stored[0] ?? .normal
        let p2 = stored[1] ?? .normal
        let p3 = stored[2] ?? .normal
        let f1 = TorrentFileInfo(index: 0, path: "\(task.name)/chapter1.pdf", size: 2048, priority: p1, progressFraction: 0.5)
        let f2 = TorrentFileInfo(index: 1, path: "\(task.name)/chapter2.pdf", size: 4096, priority: p2, progressFraction: 0.2)
        let f3 = TorrentFileInfo(index: 2, path: "\(task.name)/video_extra.mkv", size: 16384, priority: p3, progressFraction: 0.0)
        return [f1, f2, f3]
    }

    public func setFilePriority(_ priority: TorrentFilePriority, forFileAt index: Int, in infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        var map = (await scheduler?.record(for: key)?.filePriorities) ?? [:]
        map[index] = priority
        try await scheduler?.setFilePriorities(map, for: key)
        tasks[key]?.filePriorities = map
    }

    public func setFilePriorities(_ priorities: [Int: TorrentFilePriority], for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        try await scheduler?.setFilePriorities(priorities, for: key)
        tasks[key]?.filePriorities = priorities
    }

    public func setSeedingPreference(_ preference: SeedingPreference, for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        try await scheduler?.setSeedingPreference(preference, for: key)
        tasks[key]?.seedingPreference = preference
    }

    // MARK: - Milestone 4.2: Sequential Download Mode & Tracker Management

    public func setSequentialDownload(_ sequential: Bool, for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard var task = tasks[key] else { throw TorrentEngineError.torrentNotFound }
        task.isSequentialDownload = sequential
        tasks[key] = task
        if var record = await persistenceStore.loadRecord(infoHash: key) {
            record.isSequentialDownload = sequential
            do {
                try await persistenceStore.saveRecord(record)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to save sequential download mode for \(key): \(error)")
            }
        }
    }

    public func isSequentialDownload(for infoHash: String) async -> Bool {
        let key = infoHash.lowercased()
        return tasks[key]?.isSequentialDownload ?? false
    }

    // MARK: - Milestone A.5: Piece Level Inspection & Prioritization

    public func havePiece(at index: Int, in infoHash: String) async -> Bool {
        let key = infoHash.lowercased()
        guard let task = tasks[key] else { return false }
        if task.state == .finished || task.state == .seeding || task.progress.progressFraction >= 1.0 {
            return true
        }
        let count = await pieceCount(for: key)
        if count > 0 {
            let completedPieces = Int(Double(count) * task.progress.progressFraction)
            return index < completedPieces
        }
        return false
    }

    public func setPiecePriority(_ priority: UInt8, at index: Int, in infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
    }

    public func pieceLength(for infoHash: String) async -> Int {
        let key = infoHash.lowercased()
        guard let task = tasks[key], task.progress.totalBytes > 0 else { return 1024 * 1024 }
        return 1024 * 1024
    }

    public func pieceCount(for infoHash: String) async -> Int {
        let key = infoHash.lowercased()
        guard let task = tasks[key], task.progress.totalBytes > 0 else { return 0 }
        let pLen = await pieceLength(for: key)
        return Int((task.progress.totalBytes + Int64(pLen) - 1) / Int64(pLen))
    }

    public func trackers(for infoHash: String) async -> [TorrentTrackerInfo] {
        let key = infoHash.lowercased()
        guard let task = tasks[key] else { return [] }
        if let existing = task.trackers {
            return existing
        }
        return [
            TorrentTrackerInfo(tier: 0, url: "udp://tracker.opentrackr.org:1337/announce", state: .working, numPeers: 12, numSeeds: 45)
        ]
    }

    public func addTracker(url: String, tier: Int = 0, for infoHash: String) async throws {
        let validated = try TorrentTrackerURLValidator.validate(url)
        let key = infoHash.lowercased()
        guard var task = tasks[key] else { throw TorrentEngineError.torrentNotFound }
        var current = task.trackers ?? []
        if !current.contains(where: { $0.url == validated.absoluteString }) {
            current.append(TorrentTrackerInfo(tier: tier, url: validated.absoluteString, state: .notContacted))
            task.trackers = current
            tasks[key] = task
        }
        if var record = await persistenceStore.loadRecord(infoHash: key) {
            var list = record.customTrackers ?? []
            if !list.contains(validated.absoluteString) {
                list.append(validated.absoluteString)
                record.customTrackers = list
                do {
                    try await persistenceStore.saveRecord(record)
                } catch {
                    PipelineLogger.shared.log(stage: .persistence, message: "Failed to save added tracker for \(key): \(error)")
                }
            }
        }
    }

    public func removeTracker(url: String, for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard var task = tasks[key] else { throw TorrentEngineError.torrentNotFound }
        task.trackers?.removeAll(where: { $0.url == url })
        tasks[key] = task
        if var record = await persistenceStore.loadRecord(infoHash: key) {
            record.customTrackers?.removeAll(where: { $0 == url })
            do {
                try await persistenceStore.saveRecord(record)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to save removed tracker for \(key): \(error)")
            }
        }
    }

    public func replaceTrackers(_ urls: [String], for infoHash: String) async throws {
        let validatedURLs = try urls.map { try TorrentTrackerURLValidator.validate($0).absoluteString }
        let key = infoHash.lowercased()
        guard var task = tasks[key] else { throw TorrentEngineError.torrentNotFound }
        task.trackers = validatedURLs.enumerated().map { TorrentTrackerInfo(tier: $0.offset, url: $0.element, state: .notContacted) }
        tasks[key] = task
        if var record = await persistenceStore.loadRecord(infoHash: key) {
            record.customTrackers = validatedURLs
            do {
                try await persistenceStore.saveRecord(record)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to save replaced trackers for \(key): \(error)")
            }
        }
    }

    public func forceReannounce(for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard var task = tasks[key] else { throw TorrentEngineError.torrentNotFound }
        if let current = task.trackers {
            task.trackers = current.map { t in
                var updated = t
                updated.state = .updating
                return updated
            }
            tasks[key] = task
        }
    }

    public func allTasks() async -> [TorrentTask] {
        var result: [TorrentTask] = []
        let records = await scheduler?.allRecords() ?? []
        let recMap = Dictionary(uniqueKeysWithValues: records.map { ($0.infoHash.lowercased(), $0) })
        for (hash, var t) in tasks {
            if let rec = recMap[hash] {
                t.priority = rec.priority
                t.isExplicitlyPaused = rec.isExplicitlyPaused
                t.filePriorities = rec.filePriorities
                t.seedingPreference = rec.seedingPreference
                t.infoHashV1 = rec.infoHashV1
                t.infoHashV2 = rec.infoHashV2
                t.downloadLimit = _torrentDownloadLimits[hash] ?? 0
                t.uploadLimit = _torrentUploadLimits[hash] ?? 0
                t.isSuspended = isSuspended
                t.isSeedingComplete = rec.isSeedingComplete

                if rec.isExplicitlyPaused {
                    t.state = .paused
                } else if rec.state == .queued {
                    t.state = .queued
                } else {
                    t.state = rec.state
                }

                if (t.state == .seeding || t.state == .finished) && !t.isExplicitlyPaused {
                    let totalUploaded = max(rec.totalUploadedBytes, t.progress.bytesUploaded)
                    let totalDownloaded = max(1, t.progress.totalBytes)
                    let elapsed = rec.seedingStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0

                    var shouldStop = rec.isSeedingComplete
                    if !shouldStop, let sched = scheduler {
                        shouldStop = await sched.shouldStopSeeding(infoHash: hash, totalUploaded: totalUploaded, totalDownloaded: totalDownloaded, elapsedSeedingSeconds: elapsed)
                    }

                    if shouldStop {
                        await logAsync("allTasks.markSeedingComplete(\(hash))") { try await scheduler?.markSeedingComplete(infoHash: hash) }
                        t.state = .finished
                        t.isSeedingComplete = true
                        DownloadNotificationManager.postTorrentSeedingStoppedNotification(name: t.name, infoHash: hash, reason: "Seeding limit reached")
                    }
                }
                tasks[hash] = t
            }
            result.append(t)
        }
        return result
    }

    public func status() -> TorrentSessionStatus {
        TorrentSessionStatus(
            isRunning: isRunning,
            isListening: isRunning,
            listenPort: UInt(portStart),
            portRange: UInt(portStart)...UInt(portEnd),
            libtorrentVersion: "unavailable",
            isNativeBackend: false
        )
    }

    public func sessionStatus() -> TorrentSessionStatus {
        status()
    }

    public func queueSnapshot() async -> TorrentQueueSnapshot? {
        await scheduler?.snapshot()
    }

    public func setMaxConcurrentTorrents(_ max: Int) async throws {
        currentMaxConcurrentTorrents = max
        _ = try await scheduler?.setMaxConcurrentTorrents(max)
    }

    public func maxConcurrentTorrents() async -> Int {
        currentMaxConcurrentTorrents
    }

    public func connectPeer(address: String, port: UInt, toTorrentWithHash infoHash: String) throws {
        // Fallback: no-op for non-native environment
    }

    public func saveState() async throws {}

    // MARK: - Bandwidth & Speed Limits

    public func setSessionDownloadLimit(_ bytesPerSecond: Int) async throws {
        _sessionDownloadLimit = bytesPerSecond
    }

    public func setSessionUploadLimit(_ bytesPerSecond: Int) async throws {
        _sessionUploadLimit = bytesPerSecond
    }

    public func setEncryptionPolicy(_ policy: TorrentEncryptionPolicy) async throws {}

    public func applyIPFilter(ranges: [IPFilterRange]) async throws {}

    public func sessionDownloadLimit() async -> Int {
        _sessionDownloadLimit
    }

    public func sessionUploadLimit() async -> Int {
        _sessionUploadLimit
    }

    public func setDownloadLimit(_ bytesPerSecond: Int, for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        _torrentDownloadLimits[key] = bytesPerSecond
        tasks[key]?.downloadLimit = bytesPerSecond
    }

    public func setUploadLimit(_ bytesPerSecond: Int, for infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        _torrentUploadLimits[key] = bytesPerSecond
        tasks[key]?.uploadLimit = bytesPerSecond
    }

    public func downloadLimit(for infoHash: String) async -> Int {
        _torrentDownloadLimits[infoHash.lowercased()] ?? 0
    }

    public func uploadLimit(for infoHash: String) async -> Int {
        _torrentUploadLimits[infoHash.lowercased()] ?? 0
    }

    // MARK: - Error Recovery & Piece Hash Integrity

    public func recheckTorrent(withHash infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        if var rec = await scheduler?.record(for: key) {
            rec.errorMessage = nil
            if rec.state == .error {
                rec.state = .checking
            }
            do {
                try await persistenceStore.saveRecord(rec)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[TorrentEngine] Failed to save record for \(key): \(error.localizedDescription)")
            }
        }
        tasks[key]?.errorMessage = nil
        if tasks[key]?.state == .error {
            tasks[key]?.state = .checking
        }
    }

    public func retryTorrent(withHash infoHash: String) async throws {
        let key = infoHash.lowercased()
        guard tasks[key] != nil else { throw TorrentEngineError.torrentNotFound }
        if var rec = await scheduler?.record(for: key) {
            rec.errorMessage = nil
            rec.state = .queued
            do {
                try await persistenceStore.saveRecord(rec)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[TorrentEngine] Failed to save record for \(key): \(error.localizedDescription)")
            }
        }
        tasks[key]?.errorMessage = nil
        let changes = await scheduler?.pumpQueue()
        for h in changes?.promoted ?? [] {
            if var t = tasks[h] {
                t.state = .downloading
                tasks[h] = t
            }
        }
        _ = await task(for: key)
    }

    // MARK: - Background Lifecycle & Fast-Resume Persistence

    public func saveFastResumeState(timeoutSeconds: TimeInterval = 2.0) async {
        let records = await scheduler?.allRecords() ?? []
        for rec in records {
            do {
                try await persistenceStore.saveRecord(rec)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "[TorrentEngine] Failed to save record for \(rec.infoHash): \(error.localizedDescription)")
            }
        }
        periodicResumeSaveCount &+= 1
    }

    public func suspendForBackground() async {
        guard isRunning, !isSuspended else { return }
        isSuspended = true
        periodicResumeTask?.cancel()
        periodicResumeTask = nil

        await saveFastResumeState()

        for k in tasks.keys {
            tasks[k]?.isSuspended = true
        }
    }

    public func resumeFromBackground() async {
        guard isRunning, isSuspended else { return }
        isSuspended = false

        for k in tasks.keys {
            tasks[k]?.isSuspended = false
        }

        if let sched = scheduler {
            _ = await sched.pumpQueue()
        }
        startPeriodicFastResumeSaving()
    }

    private func startPeriodicFastResumeSaving() {
        periodicResumeTask?.cancel()
        let intervalNs = UInt64(max(0.05, periodicResumeSaveIntervalSeconds) * 1_000_000_000)
        periodicResumeTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: intervalNs) } catch { /* Task cancelled */ }
                guard !Task.isCancelled else { break }
                await self?.saveFastResumeState()
            }
        }
    }

    deinit {
        periodicResumeTask?.cancel()
    }

    public static func extractInfoHash(from magnetURI: String) -> String? {
        TorrentMetadataParser.extractInfoHash(from: magnetURI)
    }

    public static func extractDisplayName(from magnetURI: String) -> String? {
        TorrentMetadataParser.extractDisplayName(from: magnetURI)
    }

    public static func extractBencodedInfo(from data: Data) -> (infoHash: String, name: String?, isMultiFile: Bool)? {
        TorrentMetadataParser.extractBencodedInfo(from: data)
    }
}


#endif
