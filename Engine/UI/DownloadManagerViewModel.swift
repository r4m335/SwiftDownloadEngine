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
    public internal(set) var downloadsDirectoryURL: URL
    internal let userDefaults: UserDefaults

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
    public var defaultHTTPDownloadPriority: DownloadPriority {
        appSettings.defaultHTTPDownloadPriority
    }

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
    public let hostCapabilitiesStore: HostCapabilitiesStore
    public let libraryStore: LIDLibraryStore
    public let keychainManager: KeychainManager
    private let liveActivityCoordinator = DownloadLiveActivityCoordinator()
    @Published public internal(set) var isPowerThrottlingActive: Bool = false

    private var eventTask: Task<Void, Never>? = nil
    internal var torrentRefreshTask: Task<Void, Never>? = nil
    private var bandwidthSamplingTask: Task<Void, Never>? = nil
    private var previousByteSamples: [String: (bytes: Int64, timestamp: Date)] = [:]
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
        powerStateMonitor: PowerStateMonitor? = nil,
        hostCapabilitiesStore: HostCapabilitiesStore = .shared,
        libraryStore: LIDLibraryStore = .shared,
        keychainManager: KeychainManager = .shared
    ) {
        self.engine = engine
        self.torrentEngine = torrentEngine
        self.streamingOrchestrator = streamingOrchestrator
        self.powerStateMonitor = powerStateMonitor ?? PowerStateMonitor()
        self.hostCapabilitiesStore = hostCapabilitiesStore
        self.libraryStore = libraryStore
        self.keychainManager = keychainManager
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
            streamingOrchestrator: streamingOrchestrator,
            keychainManager: keychainManager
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
        ensureBandwidthSamplingStarted()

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
        previousByteSamples.removeAll()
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

    internal func startTorrentPolling() {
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
    /// Uses both engine-reported instantaneous speed and byte-delta growth so background URLSession
    /// transfers continue reporting accurate throughput immediately upon foreground return.
    @MainActor
    public func sampleBandwidth(timestamp: Date = Date()) {
        var activeIDs = Set<String>()
        var totalDownload: Double = 0.0
        var totalUpload: Double = 0.0

        for download in downloads {
            switch download.state {
            case .downloading, .probing:
                activeIDs.insert(download.id)
                let reportedSpeed = max(0, download.currentBytesPerSecond)
                var deltaSpeed: Double = 0.0
                if let prev = previousByteSamples[download.id] {
                    let elapsed = timestamp.timeIntervalSince(prev.timestamp)
                    if elapsed > 0 && download.completedBytes >= prev.bytes {
                        deltaSpeed = Double(download.completedBytes - prev.bytes) / elapsed
                    }
                }
                previousByteSamples[download.id] = (bytes: download.completedBytes, timestamp: timestamp)
                totalDownload += max(reportedSpeed, deltaSpeed)
            case .pending, .paused, .completed, .failed, .cancelled:
                break
            }
        }
        // Drop baselines for paused/completed/failed/cancelled or removed transfers
        previousByteSamples = previousByteSamples.filter { activeIDs.contains($0.key) }

        for task in torrentTasks {
            if task.state == .downloading {
                totalDownload += max(0, task.progress.downloadBytesPerSecond)
            }
            if task.state == .downloading || task.state == .seeding {
                totalUpload += max(0, task.progress.uploadBytesPerSecond)
            }
        }

        let down = totalDownload
        let up = totalUpload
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

    /// Ensures the independent 1s bandwidth sampling loop is running without duplicating tasks
    /// or depending on `isObserving`. Safe to call on every foreground transition.
    public func ensureBandwidthSamplingStarted() {
        if let existing = bandwidthSamplingTask, !existing.isCancelled {
            return
        }
        startBandwidthSampling()
    }

    private func startBandwidthSampling() {
        bandwidthSamplingTask?.cancel()
        bandwidthSamplingTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break } // 1.0s interval
                guard !Task.isCancelled else { break }
                await MainActor.run { [weak self] in
                    self?.sampleBandwidth()
                }
            }
            await MainActor.run { [weak self] in
                self?.bandwidthSamplingTask = nil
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

    internal func rebuildUnifiedTransfers() {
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
            if !snap.id.hasPrefix("stream-prep-") {
                DownloadNotificationManager.postDownloadQueuedNotification(
                    filename: snap.destinationURL.lastPathComponent,
                    downloadID: snap.id
                )
            }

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

    internal func upsertSnapshot(_ snap: DownloadSnapshot) {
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

}
