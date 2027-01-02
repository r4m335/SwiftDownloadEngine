#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif
#if canImport(Security)
import Security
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
    private let userDefaults: UserDefaults
    private var monitorTask: Task<Void, Never>?

    public init(engine: DownloadEngine, userDefaults: UserDefaults = .standard) {
        self.engine = engine
        self.userDefaults = userDefaults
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
        var pendingIDs = userDefaults.stringArray(forKey: Self.pendingIDsKey) ?? []
        if !pendingIDs.contains(downloadID) {
            pendingIDs.append(downloadID)
        }
        userDefaults.set(pendingIDs, forKey: Self.pendingIDsKey)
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
        let ids = userDefaults.stringArray(forKey: Self.pendingIDsKey) ?? []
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
                    userDefaults.removeObject(forKey: Self.pendingIDsKey)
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
        userDefaults.removeObject(forKey: Self.pendingIDsKey)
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
        let isFullscreenWindow = window.map { String(describing: type(of: $0)).contains("FullScreen") } ?? false
        if (Self.orientationManager?.isPlayerActive == true)
            || LIDOrientationManager.shared.isPlayerActive
            || LIDOrientationManager.shared.isWebFullscreenActive
            || isFullscreenWindow {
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

    /// Convenience initializer configuring production engines and view model via `AppCompositionRoot.live()`.
    public init() {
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

        let root = AppCompositionRoot.live(
            storageDirectory: storeDir,
            downloadsDirectory: downloadsDir,
            userDefaults: .standard,
            backgroundSessionManager: bgManager
        )
        self.playbackEngine = root.playbackEngine
        self.liveStreamRecorder = root.liveStreamRecorder
        #if canImport(UIKit) && !os(watchOS)
        AppDelegate.orientationManager = root.orientationManager
        #endif

        metricKitObserver.start()
        if let bg = bgManager {
            let orchestrator = root.streamingOrchestrator
            bg.onSegmentCompleted = { [weak orchestrator] downloadID, segmentID, partURL in
                Task { [weak orchestrator] in
                    await orchestrator?.handleSegmentCompleted(transferID: downloadID, order: segmentID, partURL: partURL)
                }
            }
        }

        let vm = root.makeDownloadManagerViewModel()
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

    /// Designated initializer accepting explicit engine.
    public init(engine: DownloadEngine, downloadsDirectory: URL? = nil) {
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
                    }
                    viewModel.ensureBandwidthSamplingStarted()
                    viewModel.sampleBandwidth()
                    if let orchestrator = viewModel.streamingOrchestrator {
                        await orchestrator.restoreStreamingTransfers(resumeInterrupted: true)
                    }
                    _ = await liveStreamRecorder.checkForInterruptedRecordings()
                    await viewModel.reconcileSchedule()
                    consumeSharedPayloads()
                    purgeLegacyGoogleDriveCredentialsIfNeeded()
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

                    if !hasActiveStreaming {
                        if let orchestrator = viewModel.streamingOrchestrator {
                            await orchestrator.pauseAll()
                        }
                        #if canImport(UIKit) && !os(watchOS)
                        if bgTaskID != .invalid {
                            UIApplication.shared.endBackgroundTask(bgTaskID)
                            bgTaskID = .invalid
                        }
                        #endif
                    }
                    await viewModel.refreshSnapshots()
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
        case .pdfFile(let fileURL, let title):
            openIncomingPDF(fileURL, title: title)
        }
    }

    @MainActor
    private func openIncomingPDF(_ fileURL: URL, title: String?) {
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { fileURL.stopAccessingSecurityScopedResource() }
        }
        let inboxDir = ShareExtensionHandoff.sharedPDFInboxDirectory()
        let destinationURL: URL
        if fileURL.standardizedFileURL.path.hasPrefix(inboxDir.standardizedFileURL.path) {
            destinationURL = fileURL
        } else {
            let safeCopy = inboxDir.appendingPathComponent("\(UUID().uuidString)-\(fileURL.lastPathComponent)")
            if (try? FileManager.default.copyItem(at: fileURL, to: safeCopy)) != nil {
                destinationURL = safeCopy
            } else {
                destinationURL = fileURL
            }
        }
        let libraryEntry = try? BrowserPDFLibraryStore().addReference(to: destinationURL, source: .imported)
        var userInfo: [String: Any] = [
            "url": destinationURL,
            "title": title ?? destinationURL.lastPathComponent,
            "initialPage": libraryEntry?.lastPage ?? 1
        ]
        if let entryID = libraryEntry?.id {
            userInfo["libraryEntryID"] = entryID
        }
        if let zoom = libraryEntry?.lastZoomScale {
            userInfo["initialZoomScale"] = zoom
        }
        NotificationCenter.default.post(
            name: .sdeOpenPDFInBrowserTab,
            object: nil,
            userInfo: userInfo
        )
    }

    @MainActor
    private func consumeSharedPayloads() {
        // 1. Drain coordinated App Group file queue, marking each item processed only after import succeeds.
        if let queueFileURL = try? ShareExtensionHandoff.sharedQueueFileURL() {
            let queued = ShareExtensionHandoff.readQueuedPayloads(from: queueFileURL)
            for payload in queued {
                if processSharedPayload(payload) {
                    try? ShareExtensionHandoff.markPayloadProcessed(id: payload.id, in: queueFileURL)
                }
            }
        }

        // 2. Drain any legacy UserDefaults pending payloads for backward compatibility.
        let legacyPayloads = ShareExtensionHandoff.consumePendingPayloads()
        for payload in legacyPayloads {
            _ = processSharedPayload(payload)
        }
    }

    @MainActor
    private func processSharedPayload(_ payload: ShareExtensionPayload) -> Bool {
        if payload.kind == .pdf || payload.urlString.lowercased().hasSuffix(".pdf") {
            guard let pdfURL = URL(string: payload.urlString),
                  !pdfURL.isFileURL || FileManager.default.fileExists(atPath: pdfURL.path) else {
                return false
            }
            openIncomingPDF(pdfURL, title: payload.title)
            return true
        }
        guard let url = URL(string: payload.urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        viewModel.addDownloadPrefilledURL = payload.urlString
        viewModel.showAddDownloadSheet = true
        return true
    }

    @MainActor
    private func consumePendingIntentCommands() async {
        let commands = AppIntentCommandBridge.consumePendingCommands()
        for command in commands {
            await viewModel.handleIntentCommand(command)
        }
    }

    @MainActor
    private func purgeLegacyGoogleDriveCredentialsIfNeeded() {
        let defaults = UserDefaults.standard
        let cleanupFlag = "LegacyGoogleDriveCleanup.completed"
        guard !defaults.bool(forKey: cleanupFlag) else { return }

        let legacyKeys = [
            "GoogleDriveService.clientID",
            "GoogleDriveService.tokenExpiry",
            "GoogleDriveService.userEmail",
            "GoogleDriveService.userDisplayName",
            "GoogleDriveService.storageUsed",
            "GoogleDriveService.storageLimit",
            "GoogleDriveService.accessToken",
            "GoogleDriveService.refreshToken"
        ]
        for key in legacyKeys {
            defaults.removeObject(forKey: key)
        }

        #if canImport(Security)
        let service = Bundle.main.bundleIdentifier ?? "GoogleDriveService"
        for account in ["accessToken", "refreshToken"] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
        #endif

        defaults.set(true, forKey: cleanupFlag)
    }
}
#endif
