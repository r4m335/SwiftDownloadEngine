#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// Xcode 15/16 SDKs can import BackgroundTasks but do not declare the iOS 26
// continued-processing symbols. Enable this flag only in an Xcode 26+ build.
#if canImport(BackgroundTasks) && os(iOS) && SDE_ENABLE_BG_CONTINUED_PROCESSING
import BackgroundTasks

/// Bridges an explicit foreground download action to iOS 26's continued
/// processing task. URLSession remains the durable fallback if iOS expires or
/// cancels this foreground-originated task.
@MainActor
public final class ContinuedProcessingTaskCoordinator {
    private static let taskIdentifier = "com.r4m335.DownloadEngineKit.continued-download"
    private static let pendingIDsKey = "DownloadEngineKit.continuedProcessingDownloadIDs"
    private static var didRegister = false
    private static var didSubmit = false

    private let engine: DownloadEngine
    private var monitorTask: Task<Void, Never>?

    public init(engine: DownloadEngine) {
        self.engine = engine
    }

    public func registerIfAvailable() {
        guard #available(iOS 26.0, *) else { return }
        guard !Self.didRegister else { return }
        Self.didRegister = true
        registerAvailable()
    }

    @available(iOS 26.0, *)
    private func registerAvailable() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                self?.handle(task)
            }
        }
    }

    /// Call only in response to an explicit foreground download action.
    public func submit(downloadID: String) {
        guard #available(iOS 26.0, *) else { return }
        submitAvailable(downloadID: downloadID)
    }

    @available(iOS 26.0, *)
    private func submitAvailable(downloadID: String) {
        var pendingIDs = UserDefaults.standard.stringArray(forKey: Self.pendingIDsKey) ?? []
        if !pendingIDs.contains(downloadID) {
            pendingIDs.append(downloadID)
        }
        UserDefaults.standard.set(pendingIDs, forKey: Self.pendingIDsKey)
        guard !Self.didSubmit else { return }
        Self.didSubmit = true

        let request = BGContinuedProcessingTaskRequest(
            identifier: Self.taskIdentifier,
            title: "Downloading",
            subtitle: "Continuing while the app is in the background"
        )
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The foreground queue is already running; failure to obtain the
            // optional iOS 26 continuation must not fail the download itself.
            PipelineLogger.shared.log("[ContinuedProcessing] Submission unavailable: \(error.localizedDescription)")
        }
    }

    @available(iOS 26.0, *)
    private func handle(_ task: BGContinuedProcessingTask) {
        let ids = UserDefaults.standard.stringArray(forKey: Self.pendingIDsKey) ?? []
        guard !ids.isEmpty else {
            Self.didSubmit = false
            task.setTaskCompleted(success: true)
            return
        }

        task.progress.totalUnitCount = 1_000
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor [weak self, weak task] in
                await self?.handoffAfterExpiration(ids: ids)
                task?.setTaskCompleted(success: false)
            }
        }

        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self, weak task] in
            guard let self else { return }
            while !Task.isCancelled {
                let snapshots = await engine.allSnapshots().filter { ids.contains($0.id) }
                let fraction = snapshots.isEmpty
                    ? 1.0
                    : snapshots.map(\.progressFraction).reduce(0, +) / Double(snapshots.count)
                task?.progress.completedUnitCount = Int64(fraction * 1_000)

                if snapshots.isEmpty || snapshots.allSatisfy(\.isTerminal) {
                    UserDefaults.standard.removeObject(forKey: Self.pendingIDsKey)
                    Self.didSubmit = false
                    task?.setTaskCompleted(success: snapshots.allSatisfy(\.isCompleted))
                    return
                }

                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { /* Task cancelled */ }
            }
        }
    }

    private func handoffAfterExpiration(ids: [String]) async {
        for id in ids {
            do {
                try await engine.handoffScheduledDownloadToBackground(id: id, earliestBeginDate: Date())
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "Failed to handoff download \(id) to background after expiration: \(error)")
            }
        }
        await engine.streamingOrchestrator?.handoffActiveStreamingToBackground()
        UserDefaults.standard.removeObject(forKey: Self.pendingIDsKey)
        Self.didSubmit = false
    }
}
#endif

#if canImport(UIKit) && !os(watchOS)
@MainActor
public final class AppDelegate: NSObject, UIApplicationDelegate {
    public static var backgroundSessionManager: BackgroundDownloadSessionManager?
    public static var orientationManager: LIDOrientationManager?
    private static var retainedCompletionHandlers: [String: () -> Void] = [:]

    public func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundDownloadSessionManager.defaultSessionIdentifier else {
            // Unrecognized session identifier: invoke immediately to prevent battery drain
            completionHandler()
            return
        }

        if let manager = Self.backgroundSessionManager {
            manager.setEventsCompletionHandler(completionHandler)
        } else {
            // Retain until manager is instantiated or attached
            Self.retainedCompletionHandlers[identifier] = completionHandler
        }
    }

    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if Self.orientationManager?.isPlayerActive == true {
            return [.portrait, .landscapeLeft, .landscapeRight]
        } else {
            return .portrait
        }
    }

    public static func attach(manager: BackgroundDownloadSessionManager) {
        self.backgroundSessionManager = manager
        if let pending = retainedCompletionHandlers.removeValue(forKey: manager.sessionIdentifier) {
            manager.setEventsCompletionHandler(pending)
        }
    }

    public static func retainedHandlerCount() -> Int {
        return retainedCompletionHandlers.count
    }

    public static func reset() {
        backgroundSessionManager = nil
        retainedCompletionHandlers.removeAll()
    }
}
#endif

/// Top-level native SwiftUI application coordinator for iOS/macOS.
///
/// Features:
/// - Engine Lifecycle Bootstrapping: Automatically configures both `DownloadEngine` and `TorrentEngine`
///   with persistent storage located in the application sandbox (`Application Support` or `Documents`).
/// - Scene Phase Management: Listens to `.scenePhase` changes (`.active`, `.background`) to start observing
///   real-time transfer events, restore persistent queues, and perform bounded fast-resume saves on backgrounding.
/// - Shared Application State: Connects `DownloadManagerViewModel` to `DownloadManagerAppView`.
public struct SwiftDownloadEngineApp: App {
    #if canImport(UIKit) && !os(watchOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    @StateObject private var viewModel: DownloadManagerViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasRestoredQueue = false

    /// Resolves the app's persistent storage URL for download manifests and segment states.
    public static func defaultStorageDirectory() -> URL {
        let fileManager = FileManager.default
        let baseDir: URL
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            baseDir = appSupport.appendingPathComponent("SwiftDownloadEngine", isDirectory: true)
        } else {
            baseDir = DownloadManagerViewModel.defaultDownloadsDirectory().appendingPathComponent(".store", isDirectory: true)
        }
        do {
            try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(baseDir, fileManager: fileManager)
        } catch {
            PipelineLogger.shared.log("[SwiftDownloadEngineApp] Storage directory setup warning: \(error.localizedDescription)")
        }
        return baseDir
    }

    private let metricKitObserver = MetricKitObserver()
    private let playbackEngine: LIDPlaybackEngine
    private let liveStreamRecorder: LiveStreamRecorder

    /// Convenience initializer configuring production engines and view model automatically.
    public init() {
        let nowPlaying = LIDNowPlayingCoordinator()
        let playbackEngine = LIDPlaybackEngine(nowPlayingCoordinator: nowPlaying)
        self.playbackEngine = playbackEngine
        self.liveStreamRecorder = LiveStreamRecorder()
        #if canImport(UIKit) && !os(watchOS)
        AppDelegate.orientationManager = LIDOrientationManager()
        #endif
        let initialSettings = AppSettings.load(from: .standard)
        let downloadsDir: URL
        if let bookmarked = initialSettings.resolvedDefaultDownloadDirectory(),
           (tryLogged({ try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(bookmarked.url) })) != nil {
            downloadsDir = bookmarked.url
        } else {
            downloadsDir = DownloadManagerViewModel.defaultDownloadsDirectory()
        }
        let storeDir = Self.defaultStorageDirectory()

        var bgManager: BackgroundDownloadSessionManager? = nil
        #if canImport(UIKit) && !os(watchOS)
        do {
            let bgTransportDir = storeDir.appendingPathComponent("BackgroundTransport", isDirectory: true)
            let manager = try BackgroundDownloadSessionManager(
                sessionIdentifier: BackgroundDownloadSessionManager.defaultSessionIdentifier,
                storageDirectoryURL: bgTransportDir
            )
            bgManager = manager
            AppDelegate.attach(manager: manager)
        } catch {
            PipelineLogger.shared.log("Notice: BackgroundDownloadSessionManager initialization in AppDelegate skipped: \(error.localizedDescription)")
        }
        #endif

        let engineConfig = initialSettings.makeEngineConfiguration()
        let foregroundSession = ForegroundURLSession.make(
            maximumConnectionsPerHost: SegmentAllocator.maxThreadCount,
            proxyDictionary: engineConfig.connectionProxyDictionary
        )

        var engineInstance: DownloadEngine? = nil
        var storageFallbackError: String? = nil
        do {
            try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(storeDir)
            engineInstance = try DownloadEngine(
                configuration: engineConfig,
                storageDirectoryURL: storeDir,
                session: foregroundSession,
                backgroundSessionManager: bgManager
            )
        } catch {
            storageFallbackError = "Persistent download storage failed (\(error.localizedDescription)). Using temporary storage — queue state may not persist across restarts."
            PipelineLogger.shared.log(stage: .coordinator, message: storageFallbackError!)
            let fallbackStore = FileManager.default.temporaryDirectory.appendingPathComponent("Downloads_Fallback", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: fallbackStore, withIntermediateDirectories: true)
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "Failed to create fallbackStore: \(error)")
            }
            do {
                engineInstance = try DownloadEngine(
                    configuration: engineConfig,
                    storageDirectoryURL: fallbackStore,
                    session: foregroundSession,
                    backgroundSessionManager: nil
                )
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "Failed to create fallback DownloadEngine: \(error)")
                engineInstance = nil
            }
        }

        let engine: DownloadEngine
        if let initialized = engineInstance {
            engine = initialized
        } else {
            let emergencyStore = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: emergencyStore, withIntermediateDirectories: true)
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "Failed to create emergencyStore: \(error)")
            }
            let persistence: DownloadPersistenceStore
            do {
                persistence = try DownloadPersistenceStore(storageDirectoryURL: emergencyStore)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to create emergency DownloadPersistenceStore: \(error)")
                persistence = DownloadPersistenceStore(inMemory: true)
            }
            let fallbackStore = DownloadPersistenceStore(inMemory: true)
            let coordinator: DownloadCoordinator
            do {
                coordinator = try DownloadCoordinator(session: foregroundSession, persistenceStore: persistence)
            } catch {
                PipelineLogger.shared.log(stage: .coordinator, message: "Primary coordinator init failed, falling back to inMemory store: \(error)")
                do {
                    coordinator = try DownloadCoordinator(session: foregroundSession, persistenceStore: fallbackStore)
                } catch {
                    fatalError("Critical: Failed to initialize emergency DownloadCoordinator: \(error)")
                }
            }
            let qm = DownloadQueueManager(coordinator: coordinator, persistenceStore: persistence)
            engine = DownloadEngine(configuration: engineConfig, queueManager: qm, coordinator: coordinator, persistenceStore: persistence)
        }

        var torrentEngine: TorrentEngine? = nil
        do {
            let torrentStorage = storeDir.appendingPathComponent("Torrents", isDirectory: true)
            tryLogged({ try FileManager.default.createDirectory(at: torrentStorage, withIntermediateDirectories: true) })
            torrentEngine = try TorrentEngine(
                configuration: engineConfig,
                storageDirectoryURL: torrentStorage
            )
            if let te = torrentEngine {
                playbackEngine.configure(torrentEngine: te)
            }
        } catch {
            PipelineLogger.shared.log("Notice: TorrentEngine initialization skipped or deferred: \(error.localizedDescription)")
        }

        let hlsPersistenceStore: HLSPersistenceStore?
        do {
            hlsPersistenceStore = try HLSPersistenceStore(
                storageDirectoryURL: engine.persistenceStore.storageDirectoryURL
            )
            PipelineLogger.shared.log("[SwiftDownloadEngineApp] HLSPersistenceStore initialized at \(engine.persistenceStore.storageDirectoryURL.path)")
        } catch {
            let nsErr = error as NSError
            PipelineLogger.shared.log("[SwiftDownloadEngineApp] Critical: HLSPersistenceStore initialization failed at \(engine.persistenceStore.storageDirectoryURL.path): Domain=\(nsErr.domain), Code=\(nsErr.code), Description=\(nsErr.localizedDescription)")
            hlsPersistenceStore = nil
        }
        let dashPersistenceStore: DASHPersistenceStore?
        do {
            dashPersistenceStore = try DASHPersistenceStore(
                storageDirectoryURL: engine.persistenceStore.storageDirectoryURL
            )
            PipelineLogger.shared.log("[SwiftDownloadEngineApp] DASHPersistenceStore initialized at \(engine.persistenceStore.storageDirectoryURL.path)")
        } catch {
            let nsErr = error as NSError
            PipelineLogger.shared.log("[SwiftDownloadEngineApp] Critical: DASHPersistenceStore initialization failed at \(engine.persistenceStore.storageDirectoryURL.path): Domain=\(nsErr.domain), Code=\(nsErr.code), Description=\(nsErr.localizedDescription)")
            dashPersistenceStore = nil
        }
        metricKitObserver.start()
        let orchestrator = StreamingDownloadOrchestrator(
            configuration: engineConfig,
            downloadCoordinator: engine.coordinator,
            downloadEngine: engine,
            hlsPersistenceStore: hlsPersistenceStore,
            dashPersistenceStore: dashPersistenceStore,
            backgroundSessionManager: bgManager
        )
        if let bg = bgManager {
            bg.onSegmentCompleted = { [weak orchestrator] downloadID, segmentID, partURL in
                Task { [weak orchestrator] in
                    await orchestrator?.handleSegmentCompleted(transferID: downloadID, order: segmentID, partURL: partURL)
                }
            }
        }
        let vm = DownloadManagerViewModel(
            engine: engine,
            torrentEngine: torrentEngine,
            downloadsDirectory: downloadsDir,
            userDefaults: .standard,
            streamingOrchestrator: orchestrator
        )
        if let storageFallbackError {
            vm.errorMessage = storageFallbackError
        }
        Task { await engine.setStreamingOrchestrator(orchestrator) }
        AppIntentCommandBridge.activeHandler = vm
        _viewModel = StateObject(wrappedValue: vm)
    }

    /// Primary designated initializer allowing custom view model injection (e.g., testing or preview).
    public init(viewModel: DownloadManagerViewModel) {
        self.playbackEngine = LIDPlaybackEngine(nowPlayingCoordinator: LIDNowPlayingCoordinator())
        self.liveStreamRecorder = LiveStreamRecorder()
        #if canImport(UIKit) && !os(watchOS)
        if AppDelegate.orientationManager == nil {
            AppDelegate.orientationManager = LIDOrientationManager()
        }
        #endif
        if let orchestrator = viewModel.streamingOrchestrator {
            Task { await viewModel.engine.setStreamingOrchestrator(orchestrator) }
        } else {
            let hlsPersistenceStore = tryLogged({ try HLSPersistenceStore(
                storageDirectoryURL: viewModel.engine.persistenceStore.storageDirectoryURL
            ) })
            let dashPersistenceStore = tryLogged({ try DASHPersistenceStore(
                storageDirectoryURL: viewModel.engine.persistenceStore.storageDirectoryURL
            ) })
            #if canImport(UIKit) && !os(watchOS)
            let bgManager = AppDelegate.backgroundSessionManager
            #else
            let bgManager: BackgroundDownloadSessionManager? = nil
            #endif
            let orchestrator = StreamingDownloadOrchestrator(
                downloadCoordinator: viewModel.engine.coordinator,
                downloadEngine: viewModel.engine,
                hlsPersistenceStore: hlsPersistenceStore,
                dashPersistenceStore: dashPersistenceStore,
                backgroundSessionManager: bgManager
            )
            Task { await viewModel.engine.setStreamingOrchestrator(orchestrator) }
        }
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    /// Designated initializer accepting explicit engines.
    public init(engine: DownloadEngine, torrentEngine: TorrentEngine? = nil, downloadsDirectory: URL? = nil) {
        self.playbackEngine = LIDPlaybackEngine(nowPlayingCoordinator: LIDNowPlayingCoordinator())
        self.liveStreamRecorder = LiveStreamRecorder()
        #if canImport(UIKit) && !os(watchOS)
        if AppDelegate.orientationManager == nil {
            AppDelegate.orientationManager = LIDOrientationManager()
        }
        #endif
        let hlsPersistenceStore = tryLogged({ try HLSPersistenceStore(
            storageDirectoryURL: engine.persistenceStore.storageDirectoryURL
        ) })
        let dashPersistenceStore = tryLogged({ try DASHPersistenceStore(
            storageDirectoryURL: engine.persistenceStore.storageDirectoryURL
        ) })
        #if canImport(UIKit) && !os(watchOS)
        let bgManager = AppDelegate.backgroundSessionManager
        #else
        let bgManager: BackgroundDownloadSessionManager? = nil
        #endif
        let orchestrator = StreamingDownloadOrchestrator(
            downloadCoordinator: engine.coordinator,
            downloadEngine: engine,
            hlsPersistenceStore: hlsPersistenceStore,
            dashPersistenceStore: dashPersistenceStore,
            backgroundSessionManager: bgManager
        )
        let vm = DownloadManagerViewModel(
            engine: engine,
            torrentEngine: torrentEngine,
            downloadsDirectory: downloadsDirectory,
            userDefaults: .standard,
            streamingOrchestrator: orchestrator
        )
        Task { await engine.setStreamingOrchestrator(orchestrator) }
        AppIntentCommandBridge.activeHandler = vm
        _viewModel = StateObject(wrappedValue: vm)
    }

    public var body: some Scene {
        WindowGroup {
            DownloadManagerAppView(viewModel: viewModel)
                .onOpenURL { incomingURL in
                    handleIncomingURL(incomingURL)
                }
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                Task { @MainActor in
                    await viewModel.startObserving()
                    do {
                        try await viewModel.startTorrentEngine()
                        await viewModel.resumeTorrentEngineFromBackground()
                    } catch {
                        PipelineLogger.shared.log(stage: .ui, message: "Failed to start/resume torrent engine on active: \(error)")
                    }
                    if !hasRestoredQueue {
                        hasRestoredQueue = true
                        do {
                            try await viewModel.restoreQueue(autoStart: false)
                        } catch {
                            PipelineLogger.shared.log(stage: .ui, message: "Failed to restore queue on active: \(error)")
                        }
                        do {
                            _ = try await viewModel.engine.reconcileBackgroundTransfers()
                        } catch {
                            PipelineLogger.shared.log(stage: .ui, message: "Failed to reconcile background transfers on active: \(error)")
                        }
                    } else {
                        do {
                            _ = try await viewModel.engine.reconcileBackgroundTransfers()
                        } catch {
                            PipelineLogger.shared.log(stage: .ui, message: "Failed to reconcile background transfers: \(error)")
                        }
                        await viewModel.refreshSnapshots()
                        await viewModel.refreshTorrentSnapshots()
                    }
                    if let orchestrator = viewModel.streamingOrchestrator {
                        await orchestrator.restoreStreamingTransfers(resumeInterrupted: true)
                    }
                    _ = await liveStreamRecorder.checkForInterruptedRecordings()
                    await viewModel.reconcileSchedule()
                    consumeSharedPayloads()
                    await consumePendingIntentCommands()
                }
            case .background:
                #if canImport(UIKit) && !os(watchOS)
                var bgTaskID: UIBackgroundTaskIdentifier = .invalid
                bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "DownloadEngineKit.backgroundTask") {
                    Task { @MainActor in
                        if let orchestrator = viewModel.streamingOrchestrator {
                            await orchestrator.pauseAll()
                        }
                        await viewModel.suspendTorrentEngineForBackground()
                        if bgTaskID != .invalid {
                            UIApplication.shared.endBackgroundTask(bgTaskID)
                            bgTaskID = .invalid
                        }
                    }
                }
                #endif

                Task { @MainActor in
                    await viewModel.engine.handoffActiveDownloadsToBackground()
                    await viewModel.handoffActiveStreamingToBackground()
                    let hasActiveStreaming = await viewModel.streamingOrchestrator?.hasActiveTransfers() ?? false
                    let hasActiveTorrents = viewModel.torrentTasks.contains { $0.state == .downloading || $0.state == .seeding }

                    if !hasActiveStreaming && !hasActiveTorrents {
                        if let orchestrator = viewModel.streamingOrchestrator {
                            await orchestrator.pauseAll()
                        }
                        await viewModel.suspendTorrentEngineForBackground()
                        #if canImport(UIKit) && !os(watchOS)
                        if bgTaskID != .invalid {
                            UIApplication.shared.endBackgroundTask(bgTaskID)
                            bgTaskID = .invalid
                        }
                        #endif
                    } else if !hasActiveTorrents {
                        await viewModel.suspendTorrentEngineForBackground()
                    }
                    await viewModel.refreshSnapshots()
                    await viewModel.refreshTorrentSnapshots()
                    await viewModel.scheduleCoordinator.prepareForBackground()
                }
            case .inactive:
                Task { @MainActor in
                    await viewModel.engine.handoffActiveDownloadsToBackground()
                    await viewModel.handoffActiveStreamingToBackground()
                }
            @unknown default:
                break
            }
        }
    }
    @MainActor
    private func handleIncomingURL(_ incomingURL: URL) {
        guard let action = ShareExtensionHandoff.parseIncomingURL(incomingURL) else { return }
        switch action {
        case .httpDownload(let url):
            viewModel.addDownloadPrefilledURL = url.absoluteString
            viewModel.showAddDownloadSheet = true
        case .magnet(let uri):
            viewModel.addDownloadPrefilledURL = uri
            viewModel.showAddDownloadSheet = true
        case .torrentFile(let fileURL):
            let didAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess { fileURL.stopAccessingSecurityScopedResource() }
            }
            let inboxCopy = FileManager.default.temporaryDirectory
                .appendingPathComponent("Incoming-\(UUID().uuidString)-\(fileURL.lastPathComponent)")
            do {
                if FileManager.default.fileExists(atPath: inboxCopy.path) {
                    try FileManager.default.removeItem(at: inboxCopy)
                }
                try FileManager.default.copyItem(at: fileURL, to: inboxCopy)
                viewModel.addDownloadPrefilledURL = inboxCopy.absoluteString
            } catch {
                viewModel.addDownloadPrefilledURL = fileURL.absoluteString
            }
            viewModel.showAddDownloadSheet = true
        }
    }

    @MainActor
    private func consumeSharedPayloads() {
        let payloads = ShareExtensionHandoff.consumePendingPayloads()
        guard let latest = payloads.last else { return }
        viewModel.addDownloadPrefilledURL = latest.urlString
        viewModel.showAddDownloadSheet = true
    }

    @MainActor
    private func consumePendingIntentCommands() async {
        let commands = AppIntentCommandBridge.consumePendingCommands()
        for command in commands {
            await viewModel.handleIntentCommand(command)
        }
    }
}
#endif
