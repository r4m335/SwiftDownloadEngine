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

/// Main-actor isolated view model bridging `DownloadEngine` and `TorrentEngine` to UI layers (SwiftUI / UIKit).
///
/// Features:
/// - Real-Time Observation: Conforms directly to `ObservableObject` with `@Published` state properties for automatic SwiftUI view redraws.
/// - Event Stream Subscription: Subscribes to `engine.events()` via an `AsyncStream<DownloadEvent>` and updates UI state.
/// - Unified Presentation: Merges HTTP snapshots and BitTorrent tasks into `unifiedTransfers` for consistent presentation.
/// - Authoritative Snapshot Sync: Keeps live snapshots without diverging from underlying queue/persistence.
/// - Action Dispatching: Exposes pause, resume, cancel, retry, remove, and add operations for both HTTP and BitTorrent.
/// - Configurable Settings & Persistence: Manages concurrency limits, request budgets, and bandwidth throttling, persisted via `UserDefaults`.
/// - Robust Edge-Case Handling: Validates input domains, sanitizes limits, manages stream lifecycle restarts, and surfaces user-facing errors.
@MainActor
public final class DownloadManagerViewModel: ObservableObject, AppIntentCommandHandling {
    public let engine: DownloadEngine
    public let torrentEngine: TorrentEngine?
    public private(set) var downloadsDirectoryURL: URL
    private let userDefaults: UserDefaults

    public enum SettingsKeys {
        public static let maxConcurrentDownloads = "DownloadEngineKit.maxConcurrentDownloads"
        public static let maxGlobalRequests = "DownloadEngineKit.maxGlobalRequests"
        public static let globalBandwidthLimit = "DownloadEngineKit.globalBandwidthLimit"
        public static let maxConcurrentTorrents = "DownloadEngineKit.maxConcurrentTorrents"
        public static let defaultTorrentPriority = "DownloadEngineKit.defaultTorrentPriority"
        public static let defaultSeedingMode = "DownloadEngineKit.defaultSeedingMode"
        public static let defaultSeedingRatio = "DownloadEngineKit.defaultSeedingRatio"
        public static let defaultSeedingDuration = "DownloadEngineKit.defaultSeedingDuration"
    }

    // HTTP-specific published properties (backward compatible)
    @Published public var downloads: [DownloadSnapshot] = []
    @Published public var selectedDownload: DownloadSnapshot? = nil
    @Published public var queueSummary: QueueSnapshot? = nil

    // Torrent-specific published properties
    @Published public var torrentTasks: [TorrentTask] = []
    @Published public var torrentQueueSummary: TorrentQueueSnapshot? = nil
    @Published public var torrentSessionStatus: TorrentSessionStatus? = nil
    @Published public var torrentFilesCache: [String: [TorrentFileInfo]] = [:]

    // Unified presentation properties
    @Published public var unifiedTransfers: [UnifiedTransfer] = []
    @Published public var selectedTransfer: UnifiedTransfer? = nil

    // Milestone 4.3: Live Bandwidth History & Aggregate Throughput
    public let bandwidthTracker = BandwidthHistoryTracker(maxDuration: 60.0)
    @Published public private(set) var bandwidthHistory: [BandwidthSample] = []
    @Published public private(set) var currentTotalDownloadSpeed: Double = 0.0
    @Published public private(set) var currentTotalUploadSpeed: Double = 0.0
    @Published public private(set) var peakDownloadSpeed: Double = 0.0
    @Published public private(set) var peakUploadSpeed: Double = 0.0

    @Published public var filterText: String = ""
    @Published public var selectedFilter: DownloadFilter = .all
    @Published public var selectedCategory: DownloadCategory? = nil
    @Published public var selectedSortOrder: DownloadSortOrder
    @Published public var selectedGroupingOption: DownloadGroupingOption

    // Codable UI Settings Model
    @Published public var appSettings: AppSettings

    /// Live active decoupled EngineConfiguration mapped from UI settings.
    public var activeEngineConfiguration: EngineConfiguration {
        appSettings.makeEngineConfiguration()
    }

    // HTTP Settings
    @Published public var maxConcurrentDownloads: Int = 3
    @Published public var maxGlobalRequests: Int = 12
    @Published public var globalBandwidthLimitBytesPerSecond: Int64? = nil

    // Torrent Settings
    @Published public var maxConcurrentTorrents: Int = 3
    @Published public var defaultTorrentPriority: TorrentPriority = .normal
    @Published public var defaultSeedingPreference: SeedingPreference = SeedingPreference(mode: .ratio, targetRatio: 1.0)

    // Schedule Coordinator & Rules
    public let scheduleCoordinator: ScheduleCoordinator
    @Published public var scheduleRules: [ScheduleRule] = []

    /// Dynamic active listening port string formatted for UI inspection.
    public var torrentActivePortString: String {
        guard let status = torrentSessionStatus, status.isListening else {
            return "Inactive"
        }
        return "\(status.listenPort) (TCP/UDP)"
    }

    /// Configured listening port range string for UI display.
    public var torrentPortRangeString: String {
        if let status = torrentSessionStatus {
            return "\(status.portRange.lowerBound) – \(status.portRange.upperBound) (TCP/UDP)"
        }
        return "6881 – 6891 (TCP/UDP)"
    }

    @Published public var errorMessage: String? = nil
    @Published public var userNotificationMessage: String? = nil
    @Published public var isObserving: Bool = false
    @Published public var selectedTab: Int = 0
    @Published public var showAddDownloadSheet: Bool = false
    @Published public var addDownloadPrefilledURL: String? = nil

    // Recovery & Link Refresh Management
    public let recoveryManager: DownloadRecoveryManager
    public let streamingOrchestrator: StreamingDownloadOrchestrator?
    public let powerStateMonitor: PowerStateMonitor
    private let liveActivityCoordinator = DownloadLiveActivityCoordinator()
    @Published public private(set) var isPowerThrottlingActive: Bool = false

    private var eventTask: Task<Void, Never>? = nil
    private var torrentRefreshTask: Task<Void, Never>? = nil
    private var bandwidthSamplingTask: Task<Void, Never>? = nil
    #if canImport(Combine)
    private var powerStateCancellable: AnyCancellable? = nil
    #endif

#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
    private let continuedProcessingCoordinator: ContinuedProcessingTaskCoordinator
#endif

    public typealias DownloadsDirectoryError = DownloadsDirectoryManager.Error

    /// Directory creation attributes ensuring standard POSIX permissions (0755) and
    /// completeUntilFirstUserAuthentication file protection on Apple platforms so background/locked writes succeed.
    nonisolated public static var defaultDirectoryAttributes: [FileAttributeKey: Any] {
        DownloadsDirectoryManager.defaultDirectoryAttributes
    }

    /// Verifies that a directory exists and is writable.
    /// Checks for file-vs-directory collision, applies completeUntilFirstUserAuthentication
    /// file protection on iOS, and runs a live write probe.
    @discardableResult
    nonisolated public static func ensureDirectoryExistsAndWritable(
        _ directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try DownloadsDirectoryManager.ensureDirectoryExistsAndWritable(directory, fileManager: fileManager)
    }

    /// Resolves and validates a writable downloads directory by checking primary and fallback sandbox locations.
    /// Throws if no candidate directory can be created or written to.
    nonisolated public static func validatedDownloadsDirectory(fileManager: FileManager = .default) throws -> URL {
        try DownloadsDirectoryManager.validatedDownloadsDirectory(fileManager: fileManager)
    }

    /// Resolves the default destination downloads directory with defensive validation and fallback cascades.
    nonisolated public static func defaultDownloadsDirectory() -> URL {
        DownloadsDirectoryManager.defaultDownloadsDirectory()
    }

    public init(
        engine: DownloadEngine,
        torrentEngine: TorrentEngine? = nil,
        downloadsDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        streamingOrchestrator: StreamingDownloadOrchestrator? = nil,
        powerStateMonitor: PowerStateMonitor? = nil
    ) {
        self.engine = engine
        self.torrentEngine = torrentEngine
        self.streamingOrchestrator = streamingOrchestrator
        self.powerStateMonitor = powerStateMonitor ?? PowerStateMonitor()
        let loadedSettingsAtInit = AppSettings.load(from: userDefaults)
        let resolvedDirectory: URL
        var directoryFallbackError: String? = nil
        if let custom = downloadsDirectory {
            do {
                resolvedDirectory = try Self.ensureDirectoryExistsAndWritable(custom)
            } catch {
                let defaultResolved = DownloadsDirectoryManager.resolveDefaultDownloadsDirectory()
                resolvedDirectory = defaultResolved.url
                directoryFallbackError = defaultResolved.fallbackError
                    ?? "Custom downloads directory '\(custom.lastPathComponent)' is not writable (\(error.localizedDescription)). Using default Downloads folder."
                PipelineLogger.shared.log("[DownloadManager] \(directoryFallbackError!)")
            }
        } else if let bookmarked = loadedSettingsAtInit.resolvedDefaultDownloadDirectory() {
            do {
                resolvedDirectory = try Self.ensureDirectoryExistsAndWritable(bookmarked.url)
                if let refreshed = bookmarked.refreshedBookmark {
                    var updated = loadedSettingsAtInit
                    updated.defaultDownloadDirectoryBookmark = refreshed
                    updated.save(to: userDefaults)
                }
            } catch {
                let defaultResolved = DownloadsDirectoryManager.resolveDefaultDownloadsDirectory()
                resolvedDirectory = defaultResolved.url
                directoryFallbackError = defaultResolved.fallbackError
                    ?? "Bookmarked downloads folder is not writable (\(error.localizedDescription)). Using default Downloads folder."
                PipelineLogger.shared.log("[DownloadManager] \(directoryFallbackError!)")
            }
        } else {
            let defaultResolved = DownloadsDirectoryManager.resolveDefaultDownloadsDirectory()
            resolvedDirectory = defaultResolved.url
            directoryFallbackError = defaultResolved.fallbackError
        }
        self.downloadsDirectoryURL = resolvedDirectory
        if let directoryFallbackError {
            self.errorMessage = directoryFallbackError
        }
        self.userDefaults = userDefaults
        self.scheduleCoordinator = ScheduleCoordinator(
            engine: engine,
            persistenceStore: engine.persistenceStore
        )
        let hlsStore: HLSPersistenceStore?
        do {
            hlsStore = try HLSPersistenceStore(storageDirectoryURL: engine.persistenceStore.storageDirectoryURL)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to initialize HLSPersistenceStore: \(error)")
            hlsStore = nil
        }
        self.recoveryManager = DownloadRecoveryManager(
            engine: engine,
            persistenceStore: engine.persistenceStore,
            hlsPersistenceStore: hlsStore,
            streamingOrchestrator: streamingOrchestrator
        )
        if let streamingOrchestrator {
            Task {
                await engine.setStreamingOrchestrator(streamingOrchestrator)
                await streamingOrchestrator.setDownloadEngine(engine)
            }
        }
#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
        self.continuedProcessingCoordinator = ContinuedProcessingTaskCoordinator(engine: engine)
        self.continuedProcessingCoordinator.registerIfAvailable()
#endif

        var loadedSettings = AppSettings.load(from: userDefaults)
        let legacyConcurrent = userDefaults.integer(forKey: SettingsKeys.maxConcurrentDownloads)
        if legacyConcurrent > 0 {
            loadedSettings.maxConcurrentDownloads = legacyConcurrent
        }
        let legacyRequests = userDefaults.integer(forKey: SettingsKeys.maxGlobalRequests)
        if legacyRequests > 0 {
            loadedSettings.maxGlobalRequests = legacyRequests
        }
        if let rawLimit = userDefaults.object(forKey: SettingsKeys.globalBandwidthLimit) as? NSNumber {
            let limit = rawLimit.int64Value
            if limit > 0 {
                loadedSettings.enableGlobalSpeedLimit = true
                loadedSettings.globalSpeedLimitKBps = Int(limit / 1024)
                loadedSettings.globalBandwidthLimitBytes = limit
            }
        }
        let legacyTorrents = userDefaults.integer(forKey: SettingsKeys.maxConcurrentTorrents)
        if legacyTorrents > 0 {
            loadedSettings.maxConcurrentTorrents = legacyTorrents
        }
        if let legacyPriorityRaw = userDefaults.object(forKey: SettingsKeys.defaultTorrentPriority) as? Int,
           let prio = TorrentPriority(rawValue: legacyPriorityRaw) {
            loadedSettings.defaultTorrentPriority = prio
        }
        self.appSettings = loadedSettings
        DownloadNotificationManager.notificationPolicy = loadedSettings.notificationPolicy
        self.selectedSortOrder = loadedSettings.downloadSortOrder
        self.selectedGroupingOption = loadedSettings.downloadGroupingOption

        self.maxConcurrentDownloads = loadedSettings.maxConcurrentDownloads
        self.maxGlobalRequests = loadedSettings.maxGlobalRequests
        self.globalBandwidthLimitBytesPerSecond = loadedSettings.enableGlobalSpeedLimit
            ? (loadedSettings.globalBandwidthLimitBytes ?? Int64(loadedSettings.globalSpeedLimitKBps) * 1024)
            : nil

        self.maxConcurrentTorrents = loadedSettings.maxConcurrentTorrents
        self.defaultTorrentPriority = loadedSettings.defaultTorrentPriority
        self.defaultSeedingPreference = SeedingPreference(
            mode: loadedSettings.seedingMode,
            targetRatio: loadedSettings.targetRatio,
            targetDurationSeconds: TimeInterval(loadedSettings.targetDurationMinutes * 60)
        )

        // Pre-create standard category subdirectories in sandbox
        tryLogged({ try DownloadsDirectoryManager.ensureAllCategoryDirectoriesExist(
            baseDirectory: self.downloadsDirectoryURL,
            categoryFolderMappings: nil,
            fileManager: .default
        ) })

        Task { [weak self] in
            await self?.loadScheduleRules()
            await self?.applyPowerStatePolicy()
        }

        #if canImport(Combine)
        self.powerStateCancellable = self.powerStateMonitor.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.applyPowerStatePolicy()
            }
        }
        #endif
    }

    /// Resolves the destination directory for a specific category based on current AppSettings.
    public func categoryDownloadsDirectory(for category: DownloadCategory) throws -> URL {
        let subfolder = appSettings.subfolderName(for: category)
        return try DownloadsDirectoryManager.categoryDownloadsDirectory(
            for: category,
            customSubfolderName: subfolder,
            baseDirectory: downloadsDirectoryURL
        )
    }

    /// Atomically organizes existing completed files located directly in the root downloads directory into category subfolders.
    @discardableResult
    public func organizeExistingDownloads() async throws -> Int {
        var mapping: [DownloadCategory: String] = [:]
        for cat in DownloadCategory.allCases {
            mapping[cat] = appSettings.subfolderName(for: cat)
        }
        let organized = try DownloadsDirectoryManager.organizeUncategorizedFiles(
            in: downloadsDirectoryURL,
            categoryFolderMappings: mapping
        )
        if !organized.isEmpty {
            await refreshSnapshots()
            rebuildUnifiedTransfers()
        }
        return organized.count
    }

    /// Creates a user-named folder inside the app's downloads directory and registers it in settings.
    @discardableResult
    public func createCustomFolder(named name: String) async throws -> URL {
        let folderURL = try DownloadsDirectoryManager.createCustomFolder(
            named: name,
            in: downloadsDirectoryURL
        )
        var updated = appSettings
        updated.registerCustomFolder(folderURL.lastPathComponent)
        try await applySettings(updated)
        return folderURL
    }

    /// Returns all available subfolder names in the app's downloads directory (category defaults, custom folders, and on-disk folders).
    public func availableDownloadSubfolders() -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        let candidates = DownloadCategory.allCases.map { appSettings.subfolderName(for: $0) }
            + appSettings.customFolders
            + DownloadsDirectoryManager.listSubfolders(in: downloadsDirectoryURL)
        for name in candidates {
            let key = name.lowercased()
            if seen.insert(key).inserted {
                result.append(name)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Event Subscription & Synchronization

    /// Starts observing asynchronous events from `DownloadEngine` and `TorrentEngine`.
    public func startObserving() async {
        guard !isObserving else { return }
        isObserving = true

        // Apply persisted settings to the underlying engine
        do {
            try await applyPersistedSettings()
        } catch {
            PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to apply persisted settings: \(error)")
        }

        // Automatically restore persistent queue on boot
        do {
            try await engine.restoreQueue(autoStart: false)
        } catch {
            PipelineLogger.shared.log(stage: .viewmodel, message: "Failed to restore queue on boot: \(error)")
        }

        // Automatically restore and recover durable streaming transfers (HLS and DASH)
        let effectiveOrchestrator = await resolveStreamingOrchestrator()
        await effectiveOrchestrator?.restoreStreamingTransfers(resumeInterrupted: true)

        // Initialize and start torrent engine if available
        if let te = torrentEngine {
            do {
                try await te.start()
                try await te.setMaxConcurrentTorrents(maxConcurrentTorrents)
            } catch {
                PipelineLogger.shared.log(stage: .torrent, message: "Failed to start torrent engine in startObserving: \(error)")
            }
            startTorrentPolling()
        }

        // Fetch authoritative initial snapshots
        await refreshSnapshots()

        DownloadNotificationManager.actionDelegate = self
        let activeIDs = Set(downloads.filter { $0.state == .downloading || $0.state == .paused }.map(\.id))
        await DownloadNotificationManager.reconcileActiveNotifications(knownActiveTransferIDs: activeIDs)

        // Start live bandwidth throughput sampling (Milestone 4.3)
        startBandwidthSampling()

        // Listen for real-time background events from HTTP engine
        eventTask?.cancel()
        let stream = await engine.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { break }
                self?.handleEngineEvent(event)
            }
            if !Task.isCancelled {
                self?.isObserving = false
            }
        }
    }

    /// Stops observing engine events and polling.
    public func stopObserving() {
        eventTask?.cancel()
        eventTask = nil
        torrentRefreshTask?.cancel()
        torrentRefreshTask = nil
        bandwidthSamplingTask?.cancel()
        bandwidthSamplingTask = nil
        isObserving = false
    }

    /// Starts the underlying BitTorrent engine and initiates background snapshot polling.
    public func startTorrentEngine() async throws {
        guard let te = torrentEngine else { return }
        try await te.start()
        try await te.setMaxConcurrentTorrents(maxConcurrentTorrents)
        startTorrentPolling()
        await refreshTorrentSnapshots()
    }

    /// Stops the underlying BitTorrent engine, saving state and canceling polling.
    public func stopTorrentEngine() async throws {
        torrentRefreshTask?.cancel()
        torrentRefreshTask = nil
        if let te = torrentEngine {
            await te.stop()
        }
        await refreshTorrentSnapshots()
    }

    private func startTorrentPolling() {
        torrentRefreshTask?.cancel()
        torrentRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { /* Task cancelled */ } // 1.5s
                guard !Task.isCancelled else { break }
                await self?.refreshTorrentSnapshots()
            }
        }
    }

    // MARK: - Milestone 4.3: Bandwidth Sampling & Aggregate Throughput

    /// Aggregates active download and upload throughput across all managed HTTP downloads and BitTorrent tasks.
    ///
    /// - Only actively transferring downloads (.downloading / .probing) and torrents (.downloading) contribute download bytes.
    /// - Active torrent tasks (.downloading / .seeding) contribute upload bytes.
    /// - Paused, pending, completed, failed, and cancelled transfers strictly report 0.0 throughput.
    nonisolated public static func computeAggregateThroughput(
        downloads: [DownloadSnapshot],
        torrents: [TorrentTask]
    ) -> (downloadBytesPerSecond: Double, uploadBytesPerSecond: Double) {
        var totalDownload: Double = 0.0
        var totalUpload: Double = 0.0

        for download in downloads {
            switch download.state {
            case .downloading, .probing:
                totalDownload += max(0, download.currentBytesPerSecond)
            case .pending, .paused, .completed, .failed, .cancelled:
                break
            }
        }

        for task in torrents {
            if task.state == .downloading {
                totalDownload += max(0, task.progress.downloadBytesPerSecond)
            }
            if task.state == .downloading || task.state == .seeding {
                totalUpload += max(0, task.progress.uploadBytesPerSecond)
            }
        }

        return (totalDownload, totalUpload)
    }

    /// Captures a point-in-time bandwidth sample and updates published metrics for UI subscribers.
    @MainActor
    public func sampleBandwidth(timestamp: Date = Date()) {
        let (down, up) = Self.computeAggregateThroughput(downloads: downloads, torrents: torrentTasks)
        bandwidthTracker.record(downloadSpeed: down, uploadSpeed: up, timestamp: timestamp)

        if down == 0 && up == 0 &&
            self.currentTotalDownloadSpeed == 0 &&
            self.currentTotalUploadSpeed == 0 &&
            !self.bandwidthHistory.isEmpty &&
            self.bandwidthHistory.allSatisfy({ $0.downloadBytesPerSecond == 0 && $0.uploadBytesPerSecond == 0 }) {
            return
        }

        self.currentTotalDownloadSpeed = down
        self.currentTotalUploadSpeed = up
        self.peakDownloadSpeed = bandwidthTracker.peakDownloadSpeed(asOf: timestamp)
        self.peakUploadSpeed = bandwidthTracker.peakUploadSpeed(asOf: timestamp)
        self.bandwidthHistory = bandwidthTracker.history(asOf: timestamp)
    }

    private func startBandwidthSampling() {
        bandwidthSamplingTask?.cancel()
        bandwidthSamplingTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ } // 1.0s interval
                guard !Task.isCancelled else { break }
                await MainActor.run { [weak self] in
                    self?.sampleBandwidth()
                }
            }
        }
    }

    /// Reloads all download records directly from both engines.
    public func refreshSnapshots() async {
        let snaps = await engine.allSnapshots()
        self.downloads = snaps
        self.queueSummary = await engine.queueSnapshot()

        if let selected = selectedDownload, let updated = snaps.first(where: { $0.id == selected.id }) {
            self.selectedDownload = updated
        }

        if let te = torrentEngine {
            self.torrentTasks = await te.allTasks()
            self.torrentQueueSummary = await te.queueSnapshot()
            self.torrentSessionStatus = await te.status()
        }

        rebuildUnifiedTransfers()
    }

    /// Reloads torrent snapshots directly from `TorrentEngine`.
    public func refreshTorrentSnapshots() async {
        guard let te = torrentEngine else { return }
        let tasks = await te.allTasks()
        for task in tasks {
            let infoHash = task.infoHash
            let name = task.name
            switch task.state {
            case .downloading, .checking:
                let remainingBytes = (task.progress.totalBytes > task.progress.bytesDownloaded)
                    ? Double(task.progress.totalBytes - task.progress.bytesDownloaded)
                    : 0.0
                let eta = (task.progress.downloadBytesPerSecond > 0 && remainingBytes > 0)
                    ? (remainingBytes / Double(task.progress.downloadBytesPerSecond))
                    : nil

                DownloadNotificationManager.updateTransferProgress(
                    transferID: infoHash,
                    filename: name,
                    progress: task.progress.progressFraction,
                    speedBytesPerSecond: Double(task.progress.downloadBytesPerSecond),
                    remainingSeconds: eta,
                    stateDescription: "Downloading"
                )
            case .finished:
                DownloadNotificationManager.postTorrentCompletedNotification(name: name, infoHash: infoHash)
            case .seeding:
                break
            case .error:
                let err = task.errorMessage ?? "BitTorrent error"
                if err.localizedCaseInsensitiveContains("disk") || err.localizedCaseInsensitiveContains("space") {
                    DownloadNotificationManager.postTorrentDiskFullNotification(name: name, infoHash: infoHash, availableBytes: 0)
                } else {
                    DownloadNotificationManager.postTorrentFailedNotification(name: name, infoHash: infoHash, error: err)
                }
            case .paused:
                DownloadNotificationManager.postTorrentPausedNotification(name: name, infoHash: infoHash)
            default:
                break
            }
        }
        self.torrentTasks = tasks
        self.torrentQueueSummary = await te.queueSnapshot()
        self.torrentSessionStatus = await te.status()
        rebuildUnifiedTransfers()
    }

    /// Sorts an array of unified transfers deterministically according to the specified sort order.
    nonisolated public static func sortTransfers(
        _ transfers: [UnifiedTransfer],
        by order: DownloadSortOrder
    ) -> [UnifiedTransfer] {
        transfers.sorted { a, b in
            switch order {
            case .dateAddedDesc:
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id

            case .dateAddedAsc:
                if a.createdAt != b.createdAt {
                    return a.createdAt < b.createdAt
                }
                return a.id < b.id

            case .nameAsc:
                let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
                if cmp != .orderedSame {
                    return cmp == .orderedAscending
                }
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id

            case .sizeDesc:
                let sizeA = a.totalBytes ?? -1
                let sizeB = b.totalBytes ?? -1
                if sizeA != sizeB {
                    return sizeA > sizeB
                }
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id

            case .progressDesc:
                let progA = a.progressFraction.isFinite ? a.progressFraction : 0.0
                let progB = b.progressFraction.isFinite ? b.progressFraction : 0.0
                if progA != progB {
                    return progA > progB
                }
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id

            case .speedDesc:
                let speedA = a.downloadSpeedBytesPerSecond
                let speedB = b.downloadSpeedBytesPerSecond
                if speedA != speedB {
                    return speedA > speedB
                }
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id

            case .durationDesc:
                let remA = (a.totalBytes != nil && a.downloadSpeedBytesPerSecond > 0)
                    ? Double(max(0, a.totalBytes! - a.completedBytes)) / a.downloadSpeedBytesPerSecond
                    : (a.state == .completed ? 0.0 : Double.greatestFiniteMagnitude)
                let remB = (b.totalBytes != nil && b.downloadSpeedBytesPerSecond > 0)
                    ? Double(max(0, b.totalBytes! - b.completedBytes)) / b.downloadSpeedBytesPerSecond
                    : (b.state == .completed ? 0.0 : Double.greatestFiniteMagnitude)
                if remA != remB {
                    return remA > remB
                }
                if a.createdAt != b.createdAt {
                    return a.createdAt > b.createdAt
                }
                return a.id < b.id
            }
        }
    }

    /// Updates the active download sort order, persisting to AppSettings and re-sorting unified transfers.
    public func updateSortOrder(_ newOrder: DownloadSortOrder) {
        self.selectedSortOrder = newOrder
        self.appSettings.downloadSortOrder = newOrder
        self.appSettings.save(to: userDefaults)
        self.rebuildUnifiedTransfers()
    }

    /// Updates the active download grouping option, persisting to AppSettings.
    public func updateGroupingOption(_ newOption: DownloadGroupingOption) {
        self.selectedGroupingOption = newOption
        self.appSettings.downloadGroupingOption = newOption
        self.appSettings.save(to: userDefaults)
    }

    /// Groups transfers deterministically according to the specified grouping option.
    nonisolated public static func groupTransfers(
        _ transfers: [UnifiedTransfer],
        by option: DownloadGroupingOption
    ) -> [(key: String, transfers: [UnifiedTransfer])] {
        guard option != .none else {
            return [("", transfers)]
        }

        var groups: [String: [UnifiedTransfer]] = [:]
        for transfer in transfers {
            let key: String
            switch option {
            case .none:
                key = ""
            case .type:
                key = transfer.type.shortName
            case .status:
                key = transfer.state.badgeText
            case .dateAdded:
                let cal = Calendar.current
                if cal.isDateInToday(transfer.createdAt) {
                    key = "Today"
                } else if cal.isDateInYesterday(transfer.createdAt) {
                    key = "Yesterday"
                } else if let weekAgo = cal.date(byAdding: .day, value: -7, to: Date()), transfer.createdAt >= weekAgo {
                    key = "This Week"
                } else {
                    key = "Earlier"
                }
            case .fileSize:
                let bytes = transfer.totalBytes ?? transfer.completedBytes
                if bytes < 10 * 1024 * 1024 {
                    key = "< 10 MB"
                } else if bytes < 100 * 1024 * 1024 {
                    key = "10 – 100 MB"
                } else if bytes < 1024 * 1024 * 1024 {
                    key = "100 MB – 1 GB"
                } else {
                    key = "> 1 GB"
                }
            case .domain:
                if let host = URL(string: transfer.source)?.host, !host.isEmpty {
                    key = host
                } else {
                    key = "Local / Swarm"
                }
            case .format:
                let ext = transfer.destinationURL.pathExtension.uppercased()
                key = ext.isEmpty ? "Unknown" : ext
            }
            groups[key, default: []].append(transfer)
        }

        return groups.keys.sorted().map { ($0, groups[$0]!) }
    }

    private func rebuildUnifiedTransfers() {
        let httpTransfers = downloads.map { UnifiedTransfer(from: $0) }
        let torrentTransfers = torrentTasks.map { UnifiedTransfer(from: $0) }
        let combined = httpTransfers + torrentTransfers
        let sorted = Self.sortTransfers(combined, by: selectedSortOrder)
        self.unifiedTransfers = sorted

        if let selected = selectedTransfer, let updated = sorted.first(where: { $0.id == selected.id }) {
            self.selectedTransfer = updated
        }

        let widgetSnapshot = ActiveDownloadsWidgetStore.buildSnapshot(from: sorted)
        ActiveDownloadsWidgetStore.saveSnapshot(widgetSnapshot)
        liveActivityCoordinator.sync(transfers: sorted)
    }

    private func handleEngineEvent(_ event: DownloadEvent) {
        switch event {
        case .added(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadQueuedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .queued(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadQueuedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .started(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadStartedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .progressUpdated(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.updateTransferProgress(
                transferID: snap.id,
                filename: snap.destinationURL.lastPathComponent,
                progress: snap.progressFraction,
                speedBytesPerSecond: snap.currentBytesPerSecond,
                remainingSeconds: snap.estimatedTimeRemaining,
                stateDescription: "Downloading"
            )

        case .paused(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadPausedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .resumed(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadResumedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .completed(let snap):
            var finalSnap = snap
            if appSettings.autoMoveOnCompletion {
                let category = DownloadCategoryClassifier.classify(
                    mimeType: nil,
                    filename: snap.destinationURL.lastPathComponent
                )
                let targetSubfolder = appSettings.autoMoveDestinationSubfolder(for: category)
                if let movedURL = tryLogged({ try DownloadsDirectoryManager.moveCompletedFile(
                    at: snap.destinationURL,
                    toSubfolder: targetSubfolder,
                    in: downloadsDirectoryURL
                ) }), movedURL != snap.destinationURL {
                    finalSnap = DownloadSnapshot(
                        id: snap.id,
                        url: snap.url,
                        destinationURL: movedURL,
                        state: snap.state,
                        priority: snap.priority,
                        completedBytes: snap.completedBytes,
                        totalBytes: snap.totalBytes,
                        progressFraction: snap.progressFraction,
                        currentBytesPerSecond: snap.currentBytesPerSecond,
                        averageBytesPerSecond: snap.averageBytesPerSecond,
                        elapsedTime: snap.elapsedTime,
                        estimatedTimeRemaining: snap.estimatedTimeRemaining,
                        failureReason: snap.failureReason,
                        checksumOutcome: snap.checksumOutcome,
                        enqueuedAt: snap.enqueuedAt,
                        transportPolicy: snap.transportPolicy,
                        networkPolicy: snap.networkPolicy
                    )
                    Task { [weak self] in
                        await self?.engine.updateDestinationURL(id: snap.id, newDestinationURL: movedURL)
                    }
                }
            }
            upsertSnapshot(finalSnap)
            DownloadNotificationManager.postDownloadCompletedNotification(
                filename: finalSnap.destinationURL.lastPathComponent,
                downloadID: finalSnap.id,
                destinationURL: finalSnap.destinationURL
            )

        case .failed(let snap, let error):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadFailedNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id,
                error: error
            )

        case .cancelled(let snap):
            upsertSnapshot(snap)
            DownloadNotificationManager.postDownloadCancelledNotification(
                filename: snap.destinationURL.lastPathComponent,
                downloadID: snap.id
            )

        case .removed(let id):
            DownloadNotificationManager.removeAllNotifications(for: id)
            downloads.removeAll { $0.id == id }
            if selectedDownload?.id == id {
                selectedDownload = nil
            }
            rebuildUnifiedTransfers()

        case .integrityVerified(let id, let outcome):
            if let index = downloads.firstIndex(where: { $0.id == id }) {
                let existing = downloads[index]
                let updated = DownloadSnapshot(
                    id: existing.id,
                    url: existing.url,
                    destinationURL: existing.destinationURL,
                    state: existing.state,
                    priority: existing.priority,
                    completedBytes: existing.completedBytes,
                    totalBytes: existing.totalBytes,
                    progressFraction: existing.progressFraction,
                    currentBytesPerSecond: existing.currentBytesPerSecond,
                    averageBytesPerSecond: existing.averageBytesPerSecond,
                    elapsedTime: existing.elapsedTime,
                    estimatedTimeRemaining: existing.estimatedTimeRemaining,
                    failureReason: existing.failureReason,
                    checksumOutcome: outcome,
                    enqueuedAt: existing.enqueuedAt,
                    transportPolicy: existing.transportPolicy,
                    networkPolicy: existing.networkPolicy
                )
                downloads[index] = updated
                if selectedDownload?.id == id {
                    selectedDownload = updated
                }
                rebuildUnifiedTransfers()
            }

        case .queueStateChanged(let summary):
            self.queueSummary = summary
        }
    }

    public func updateNetworkPolicy(for id: String, policy: DownloadNetworkPolicy) async {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            var existing = downloads[index]
            existing.networkPolicy = policy
            downloads[index] = existing
            if selectedDownload?.id == id {
                selectedDownload = existing
            }
            rebuildUnifiedTransfers()
        }
        do {
            _ = try await engine.coordinator.persistenceStore.updateNetworkPolicy(tag: id, policy: policy)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to update network policy for \(id): \(error)")
        }
    }

    private func upsertSnapshot(_ snap: DownloadSnapshot) {
        if let index = downloads.firstIndex(where: { $0.id == snap.id }) {
            downloads[index] = snap
        } else {
            downloads.append(snap)
        }

        if selectedDownload?.id == snap.id {
            selectedDownload = snap
        }
        rebuildUnifiedTransfers()
    }

    internal func upsertSnapshotForTesting(_ snap: DownloadSnapshot) {
        upsertSnapshot(snap)
    }

    // MARK: - Filtered Views

    /// Returns downloads matching current search query, status filter, and optional category filter.
    public var filteredDownloads: [DownloadSnapshot] {
        downloads.filter { snap in
            if !filterText.isEmpty {
                let filename = snap.destinationURL.lastPathComponent.lowercased()
                let urlString = snap.url.absoluteString.lowercased()
                let query = filterText.lowercased()
                guard filename.contains(query) || urlString.contains(query) else {
                    return false
                }
            }

            switch selectedFilter {
            case .all:
                break
            case .active:
                guard snap.state == .downloading || snap.state == .probing || snap.state == .pending else { return false }
            case .paused:
                guard snap.state == .paused else { return false }
            case .completed:
                guard snap.state == .completed else { return false }
            case .failed:
                if case .failed = snap.state {} else { return false }
            case .liveRecordings:
                guard snap.destinationURL.pathExtension.lowercased() == "ts" || snap.url.lastPathComponent.lowercased().contains("live") else { return false }
            case .torrents:
                return false
            case .http:
                guard snap.url.pathExtension.lowercased() != "m3u8" && snap.url.pathExtension.lowercased() != "mpd" else { return false }
            case .hls:
                guard snap.url.pathExtension.lowercased() == "m3u8" || snap.url.absoluteString.contains(".m3u8") else { return false }
            case .dash:
                guard snap.url.pathExtension.lowercased() == "mpd" || snap.url.absoluteString.contains(".mpd") else { return false }
            case .archived:
                return false
            }

            if let category = selectedCategory {
                let itemCategory = DownloadCategoryClassifier.classify(mimeType: nil, filename: snap.destinationURL.lastPathComponent)
                guard itemCategory == category else { return false }
            }

            return true
        }
    }

    /// Dynamically calculated status counts from unifiedTransfers covering both HTTP and BitTorrent transfers.
    /// Live counts automatically update when transfers are added, paused, resumed, completed, failed, or deleted.
    public var statusCounts: DownloadStatusCounts {
        var allCount = 0
        var activeCount = 0
        var pausedCount = 0
        var completedCount = 0
        var failedCount = 0
        var liveCount = 0
        var torrentCount = 0
        var httpCount = 0
        var hlsCount = 0
        var dashCount = 0
        var archivedCount = 0

        for item in unifiedTransfers {
            allCount += 1
            if item.matchesFilter(.active) { activeCount += 1 }
            if item.matchesFilter(.paused) { pausedCount += 1 }
            if item.matchesFilter(.completed) { completedCount += 1 }
            if item.matchesFilter(.failed) { failedCount += 1 }
            if item.matchesFilter(.liveRecordings) { liveCount += 1 }
            if item.matchesFilter(.torrents) { torrentCount += 1 }
            if item.matchesFilter(.http) { httpCount += 1 }
            if item.matchesFilter(.hls) { hlsCount += 1 }
            if item.matchesFilter(.dash) { dashCount += 1 }
            if item.matchesFilter(.archived) { archivedCount += 1 }
        }

        return DownloadStatusCounts(
            all: allCount,
            active: activeCount,
            paused: pausedCount,
            completed: completedCount,
            failed: failedCount,
            liveRecordings: liveCount,
            torrents: torrentCount,
            http: httpCount,
            hls: hlsCount,
            dash: dashCount,
            archived: archivedCount
        )
    }

    /// Returns unified transfers (HTTP + Torrent) matching current search query, given status filter, and optional category filter.
    public func filteredTransfers(for filter: DownloadFilter) -> [UnifiedTransfer] {
        unifiedTransfers.filter { item in
            if !filterText.isEmpty {
                let query = filterText.lowercased()
                let nameMatches = item.name.lowercased().contains(query)
                let sourceMatches = item.source.lowercased().contains(query)
                let hashMatches = item.infoHash?.lowercased().contains(query) ?? false
                guard nameMatches || sourceMatches || hashMatches else {
                    return false
                }
            }

            guard item.matchesFilter(filter) else { return false }

            if let category = selectedCategory {
                guard item.category == category else { return false }
            }

            return true
        }
    }

    /// Returns unified transfers (HTTP + Torrent) matching current search query, status filter, and optional category filter.
    public var filteredTransfers: [UnifiedTransfer] {
        filteredTransfers(for: selectedFilter)
    }

    // MARK: - Download Lifecycle Actions (HTTP)

    @discardableResult
    public func addDownload(
        urlText: String,
        filename: String? = nil,
        threadCount: Int = 6,
        speedLimitBytesPerSecond: Int64? = nil,
        headers: [String: String] = [:],
        persistSensitiveHeaders: Bool = true,
        transportPolicy: HTTPTransportPolicy = .foreground,
        autoStart: Bool = true,
        destinationDirectory: URL? = nil,
        category: DownloadCategory? = nil
    ) async throws -> DownloadSnapshot {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            let error = "Invalid URL: must be an http or https address with a valid host."
            self.errorMessage = error
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }
        let manifestKind = StreamingManifestClassifier.classify(url: url).kind
        if manifestKind == .hls || manifestKind == .dash || url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "mpd" {
            let error = "Streaming playlist manifests (.m3u8 / .mpd) must be downloaded using the streaming workflow to assemble segments into playable media."
            self.errorMessage = error
            throw DownloadCoordinatorError.invalidRequest(reason: error)
        }
        if url.pathExtension.lowercased() == "ts" || url.pathExtension.lowercased() == "m4s" {
            let error = "Streaming segment chunks (.ts / .m4s) must be downloaded as part of a complete streaming manifest."
            self.errorMessage = error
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
            throw error
        }

        let destURL = FileConflictResolver.uniqueDestinationURL(desiredFilename: resolvedFilename, directory: targetDirectory)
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
            configuredThreadCount: max(1, min(32, threadCount)),
            speedLimitBytesPerSecond: sanitizedLimit,
            transportPolicy: transportPolicy
        )

        do {
            let snapshot = try await engine.addDownload(request, priority: .normal, autoStart: autoStart)
            upsertSnapshot(snapshot)
#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
            if autoStart {
                continuedProcessingCoordinator.submit(downloadID: snapshot.id)
            }
#endif
            return snapshot
        } catch {
            self.errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Batch Download Lifecycle Actions

    @discardableResult
    public func addBatchDownloads(
        items: [BatchDownloadItem],
        threadCount: Int = 6,
        speedLimitBytesPerSecond: Int64? = nil,
        autoStart: Bool = true,
        categoryOverride: DownloadCategory? = nil
    ) async throws -> [DownloadSnapshot] {
        let activeItems = items.filter(\.isSelected)
        guard !activeItems.isEmpty else { return [] }

        var requests: [DownloadRequest] = []
        var allocatedPaths: Set<String> = []
        let sanitizedLimit: Int64? = speedLimitBytesPerSecond.flatMap { $0 > 0 ? $0 : nil }
        let threads = max(1, min(32, threadCount))

        for item in activeItems {
            let cat = categoryOverride ?? item.category
            let targetDirectory: URL
            if appSettings.isAutomaticCategorizationEnabled {
                targetDirectory = (tryLogged({ try categoryDownloadsDirectory(for: cat) })) ?? downloadsDirectoryURL
            } else {
                targetDirectory = downloadsDirectoryURL
            }

            try Self.ensureDirectoryExistsAndWritable(targetDirectory)
            let destURL = FileConflictResolver.uniqueDestinationURL(
                desiredFilename: item.filename,
                directory: targetDirectory,
                excludingPaths: allocatedPaths
            )
            allocatedPaths.insert(destURL.path)

            let request = DownloadRequest(
                url: item.url,
                destinationURL: destURL,
                headers: [:],
                persistSensitiveHeaders: true,
                configuredThreadCount: threads,
                speedLimitBytesPerSecond: sanitizedLimit,
                transportPolicy: .foreground
            )
            requests.append(request)
        }

        do {
            let snapshots = try await engine.addDownloads(requests, priority: .normal, autoStart: autoStart)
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
            if transfer.isTorrent, let hash = transfer.infoHash {
                try await torrentEngine?.resume(infoHash: hash)
            } else {
                try await recoveryManager.retry(transferID: transfer.id)
            }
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
        self.selectedTab = 1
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

    // MARK: - Torrent Operations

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
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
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
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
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
        guard let te = torrentEngine else {
            let error = "Torrent engine is not initialized."
            self.errorMessage = error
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
            await refreshTorrentSnapshots()
            let transfer = UnifiedTransfer(from: task)
            showNotification("Torrent added successfully: \(task.name)")
            return transfer
        } catch {
            self.errorMessage = error.localizedDescription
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
    private func resolveStreamingOrchestrator() async -> StreamingDownloadOrchestrator? {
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

    /// Applies Low Power Mode and battery-aware concurrency throttling based on `PowerStateMonitor`.
    public func applyPowerStatePolicy() async {
        let shouldThrottle = appSettings.throttleOnLowPowerMode && powerStateMonitor.shouldThrottleBackgroundWork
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
            errorMessage = "Only .zip and .rar archives can be extracted."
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
