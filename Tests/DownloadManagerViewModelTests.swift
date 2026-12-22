import XCTest
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@testable import DownloadEngineKit

final class DownloadManagerViewModelTests: XCTestCase {
    private var server: LocalHTTPRangeServer!
    private var tempDirectory: URL!
    private var persistenceStore: DownloadPersistenceStore!
    private var coordinator: DownloadCoordinator!
    private var queueManager: DownloadQueueManager!
    private var engine: DownloadEngine!
    private var viewModel: DownloadManagerViewModel!

    override func setUp() async throws {
        try await super.setUp()
        #if canImport(Glibc)
        Glibc.signal(SIGPIPE, SIG_IGN)
        #elseif canImport(Darwin)
        Darwin.signal(SIGPIPE, SIG_IGN)
        #endif

        server = LocalHTTPRangeServer()
        try server.start()

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SDE_UI_Tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

        let storeURL = tempDirectory.appendingPathComponent("Store", isDirectory: true)
        let downloadsDir = tempDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        persistenceStore = try DownloadPersistenceStore(storageDirectoryURL: storeURL)
        coordinator = try DownloadCoordinator(session: .shared, persistenceStore: persistenceStore)
        queueManager = DownloadQueueManager(
            coordinator: coordinator,
            persistenceStore: persistenceStore,
            maxConcurrentDownloads: 3
        )
        engine = DownloadEngine(
            queueManager: queueManager,
            coordinator: coordinator,
            persistenceStore: persistenceStore
        )
        viewModel = await DownloadManagerViewModel(
            engine: engine,
            downloadsDirectory: downloadsDir
        )
    }

    override func tearDown() async throws {
        if let vm = viewModel {
            await vm.stopObserving()
            await vm.cancelAll(deleteFiles: false)
        }
        if let engine = engine {
            await engine.shutdown()
        }
        server?.stop()
        server = nil
        viewModel = nil
        engine = nil
        queueManager = nil
        coordinator = nil
        persistenceStore = nil

        if let temp = tempDirectory {
            try? FileManager.default.removeItem(at: temp)
        }
        try await super.tearDown()
    }

    private func makePayload(size: Int, byte: UInt8 = 0x5A) -> Data {
        Data(repeating: byte, count: size)
    }

    // MARK: - 1. Start Download From UI

    func testStartDownloadFromUI() async throws {
        let size = 64 * 1024
        let payload = makePayload(size: size, byte: 0x12)
        server.register(path: "/ui_start.bin", data: payload)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_start.bin").absoluteString
        let snapshot = try await viewModel.addDownload(
            urlText: urlText,
            filename: "my_file.bin",
            threadCount: 4,
            autoStart: true
        )

        XCTAssertEqual(snapshot.destinationURL.lastPathComponent, "my_file.bin")
        let currentDownloads = await viewModel.downloads
        XCTAssertTrue(currentDownloads.contains { $0.id == snapshot.id })

        try await engine.waitUntilIdle(timeoutSeconds: 10.0)
        await viewModel.refreshSnapshots()

        let completedList = await viewModel.downloads
        let item = completedList.first { $0.id == snapshot.id }
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.state, .completed)
        XCTAssertEqual(item?.completedBytes, Int64(size))

        // Verify file written to configured UI downloads directory (or category subfolder)
        let expectedFile = snapshot.destinationURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFile.path))
        let downloadedData = try Data(contentsOf: expectedFile)
        XCTAssertEqual(downloadedData, payload)
    }

    // MARK: - 2. Progress Updates and Events

    func testProgressUpdatesAndEvents() async throws {
        let size = 384 * 1024
        let payload = makePayload(size: size, byte: 0x34)
        server.register(path: "/ui_progress.bin", data: payload, chunkDelayMs: 2)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_progress.bin").absoluteString
        let snapshot = try await viewModel.addDownload(
            urlText: urlText,
            filename: "progress.bin",
            autoStart: true
        )

        // Wait briefly for download progress to stream into viewModel
        var sawProgress = false
        for _ in 0..<50 {
            let list = await viewModel.downloads
            if let snap = list.first(where: { $0.id == snapshot.id }), snap.completedBytes > 0 {
                sawProgress = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sawProgress, "ViewModel should reflect streaming progress")

        try await engine.waitUntilIdle(timeoutSeconds: 15.0)
        await viewModel.refreshSnapshots()

        let finalItem = await viewModel.downloads.first { $0.id == snapshot.id }
        XCTAssertEqual(finalItem?.state, .completed)
    }

    // MARK: - 3. Pause and Resume Workflow

    func testUIPauseAndResumeWorkflow() async throws {
        let size = 512 * 1024
        let payload = makePayload(size: size, byte: 0x77)
        server.register(path: "/ui_pause_resume.bin", data: payload, chunkDelayMs: 2)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_pause_resume.bin").absoluteString
        let snapshot = try await viewModel.addDownload(
            urlText: urlText,
            filename: "paused.bin",
            autoStart: true
        )

        // Wait for download to be active
        for _ in 0..<50 {
            let list = await viewModel.downloads
            if let snap = list.first(where: { $0.id == snapshot.id }), snap.state == .downloading {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // Pause via ViewModel
        try await viewModel.pauseDownload(id: snapshot.id)
        await viewModel.refreshSnapshots()

        let pausedItem = await viewModel.downloads.first { $0.id == snapshot.id }
        XCTAssertEqual(pausedItem?.state, .paused)
        XCTAssertTrue(pausedItem?.canResume ?? false)

        // Resume via ViewModel
        try await viewModel.resumeDownload(id: snapshot.id)
        try await engine.waitUntilIdle(timeoutSeconds: 15.0)
        await viewModel.refreshSnapshots()

        let completedItem = await viewModel.downloads.first { $0.id == snapshot.id }
        XCTAssertEqual(completedItem?.state, .completed)
        XCTAssertEqual(completedItem?.completedBytes, Int64(size))
    }

    // MARK: - 4. Cancellation Workflow

    func testUICancellationWorkflow() async throws {
        let size = 512 * 1024
        let payload = makePayload(size: size, byte: 0x88)
        server.register(path: "/ui_cancel.bin", data: payload, chunkDelayMs: 2)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_cancel.bin").absoluteString
        let snapshot = try await viewModel.addDownload(
            urlText: urlText,
            filename: "cancelled.bin",
            autoStart: true
        )

        for _ in 0..<50 {
            let list = await viewModel.downloads
            if let snap = list.first(where: { $0.id == snapshot.id }), snap.state == .downloading {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // Cancel via ViewModel
        try await viewModel.cancelDownload(id: snapshot.id, deleteFile: false)
        await viewModel.refreshSnapshots()

        let cancelledItem = await viewModel.downloads.first { $0.id == snapshot.id }
        XCTAssertEqual(cancelledItem?.state, .cancelled)
        XCTAssertTrue(cancelledItem?.isTerminal ?? false)
    }

    // MARK: - 5. Failure Display Workflow

    func testUIFailureDisplayWorkflow() async throws {
        server.register(path: "/ui_fail.bin", data: Data(), statusCodeOverride: 404)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_fail.bin").absoluteString
        let dest = await viewModel.downloadsDirectoryURL.appendingPathComponent("fail.bin")
        let request = DownloadRequest(
            url: URL(string: urlText)!,
            destinationURL: dest,
            retryCount: 0
        )

        _ = try await engine.addDownload(request, autoStart: true)
        try await engine.waitUntilIdle(timeoutSeconds: 10.0)
        await viewModel.refreshSnapshots()

        let failedItem = await viewModel.downloads.first { $0.id == request.id }
        XCTAssertNotNil(failedItem)
        XCTAssertTrue(failedItem?.isFailed ?? false)
        XCTAssertNotNil(failedItem?.failureReason)
        XCTAssertFalse(failedItem?.failureReason?.isEmpty ?? true)
    }

    // MARK: - 6. Remove Download Workflow

    func testUIRemoveDownloadWorkflow() async throws {
        let payload = makePayload(size: 32 * 1024, byte: 0x99)
        server.register(path: "/ui_remove.bin", data: payload)

        await viewModel.startObserving()

        let urlText = server.baseURL.appendingPathComponent("ui_remove.bin").absoluteString
        let snapshot = try await viewModel.addDownload(
            urlText: urlText,
            filename: "remove_test.bin",
            autoStart: true
        )

        try await engine.waitUntilIdle(timeoutSeconds: 10.0)
        await viewModel.refreshSnapshots()

        let file = snapshot.destinationURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // Remove from UI without deleting file
        try await viewModel.removeDownload(id: snapshot.id, deleteFile: false)
        await viewModel.refreshSnapshots()

        let afterRemoval = await viewModel.downloads
        XCTAssertFalse(afterRemoval.contains { $0.id == snapshot.id })
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "File should be preserved on disk")
    }

    // MARK: - 7. Restored Downloads Workflow

    func testUIRestoredDownloadsWorkflow() async throws {
        let storeURL = tempDirectory.appendingPathComponent("RestoreUIStore", isDirectory: true)
        let persistence1 = try DownloadPersistenceStore(storageDirectoryURL: storeURL)
        let coord1 = try DownloadCoordinator(session: .shared, persistenceStore: persistence1)
        let queue1 = DownloadQueueManager(coordinator: coord1, persistenceStore: persistence1, maxConcurrentDownloads: 2)
        let engine1 = DownloadEngine(queueManager: queue1, coordinator: coord1, persistenceStore: persistence1)

        let req = DownloadRequest(
            url: server.baseURL.appendingPathComponent("restored_item.bin"),
            destinationURL: tempDirectory.appendingPathComponent("restored_item.bin")
        )
        _ = try await engine1.addDownload(req, priority: .high, autoStart: false)
        await engine1.shutdown()

        // Create new engine and viewModel pointing to same storage
        let persistence2 = try DownloadPersistenceStore(storageDirectoryURL: storeURL)
        let coord2 = try DownloadCoordinator(session: .shared, persistenceStore: persistence2)
        let queue2 = DownloadQueueManager(coordinator: coord2, persistenceStore: persistence2, maxConcurrentDownloads: 2)
        let engine2 = DownloadEngine(queueManager: queue2, coordinator: coord2, persistenceStore: persistence2)
        let vm2 = await DownloadManagerViewModel(engine: engine2)

        try await vm2.restoreQueue(autoStart: false)

        let restoredList = await vm2.downloads
        XCTAssertEqual(restoredList.count, 1)
        XCTAssertEqual(restoredList.first?.id, req.id)
        XCTAssertEqual(restoredList.first?.priority, .high)

        await engine2.shutdown()
    }

    // MARK: - 8. Settings Update Workflow

    func testUISettingsUpdateWorkflow() async throws {
        try await viewModel.updateSettings(
            maxConcurrent: 5,
            maxGlobalRequests: 20,
            globalBandwidthLimit: 1_500_000
        )

        let concurrent = await viewModel.maxConcurrentDownloads
        let requests = await viewModel.maxGlobalRequests
        let bandwidth = await viewModel.globalBandwidthLimitBytesPerSecond

        XCTAssertEqual(concurrent, 5)
        XCTAssertEqual(requests, 20)
        XCTAssertEqual(bandwidth, 1_500_000)
    }

    // MARK: - 9. Filtering and Search

    func testUIFilteringAndSearch() async throws {
        let d1 = DownloadSnapshot(
            id: "1",
            url: URL(string: "https://example.com/movie.mp4")!,
            destinationURL: URL(fileURLWithPath: "/tmp/movie.mp4"),
            state: .downloading
        )
        let d2 = DownloadSnapshot(
            id: "2",
            url: URL(string: "https://example.com/archive.zip")!,
            destinationURL: URL(fileURLWithPath: "/tmp/archive.zip"),
            state: .completed
        )
        let d3 = DownloadSnapshot(
            id: "3",
            url: URL(string: "https://example.com/photo.png")!,
            destinationURL: URL(fileURLWithPath: "/tmp/photo.png"),
            state: .failed(reason: "Disk full")
        )

        await MainActor.run {
            viewModel.downloads = [d1, d2, d3]
        }

        // Test filter by text
        await MainActor.run {
            viewModel.filterText = "movie"
        }
        var filtered = await viewModel.filteredDownloads
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.id, "1")

        // Test filter by category
        await MainActor.run {
            viewModel.filterText = ""
            viewModel.selectedFilter = .completed
        }
        filtered = await viewModel.filteredDownloads
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.id, "2")

        await MainActor.run {
            viewModel.selectedFilter = .failed
        }
        filtered = await viewModel.filteredDownloads
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.id, "3")
    }

    // MARK: - 10. Selection and Details

    func testUISelectAndDeselectDownload() async throws {
        let d = DownloadSnapshot(
            id: "select_test",
            url: URL(string: "https://example.com/test.bin")!,
            destinationURL: URL(fileURLWithPath: "/tmp/test.bin"),
            state: .completed
        )

        await MainActor.run {
            viewModel.downloads = [d]
            viewModel.selectDownload(id: "select_test")
            XCTAssertEqual(viewModel.selectedDownload?.id, "select_test")

            viewModel.clearSelection()
            XCTAssertNil(viewModel.selectedDownload)
        }
    }

    // MARK: - 11. ObservableObject & Published Properties

    func testViewModelObservableObjectAndPublishedProperties() async throws {
        await MainActor.run {
            // Confirm ObservableObject protocol conformance
            let observable: any ObservableObject = viewModel
            XCTAssertNotNil(observable)

            // Verify mutations to @Published state properties
            viewModel.filterText = "archive"
            XCTAssertEqual(viewModel.filterText, "archive")

            viewModel.selectedFilter = .paused
            XCTAssertEqual(viewModel.selectedFilter, .paused)

            let testSnapshot = DownloadSnapshot(
                id: "obs_test",
                url: URL(string: "https://example.com/obs.bin")!,
                destinationURL: URL(fileURLWithPath: "/tmp/obs.bin"),
                state: .paused
            )
            viewModel.downloads = [testSnapshot]
            XCTAssertEqual(viewModel.downloads.count, 1)
            XCTAssertEqual(viewModel.downloads.first?.id, "obs_test")
        }
    }

    // MARK: - 12. Settings Persistence Across Instances

    func testUISettingsPersistenceAcrossInstances() async throws {
        let suiteName = "test_settings_\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        defer {
            testDefaults.removePersistentDomain(forName: suiteName)
        }

        // Initialize first view model with custom UserDefaults suite
        let vm1 = await DownloadManagerViewModel(
            engine: engine,
            downloadsDirectory: tempDirectory,
            userDefaults: testDefaults
        )

        // Verify clean defaults
        let initialConcurrent = await vm1.maxConcurrentDownloads
        let initialRequests = await vm1.maxGlobalRequests
        let initialLimit = await vm1.globalBandwidthLimitBytesPerSecond
        XCTAssertEqual(initialConcurrent, 3)
        XCTAssertEqual(initialRequests, 12)
        XCTAssertNil(initialLimit)

        // Update settings and verify persistence
        try await vm1.updateSettings(
            maxConcurrent: 7,
            maxGlobalRequests: 28,
            globalBandwidthLimit: 4_194_304 // 4 MB/s
        )

        // Verify values saved in UserDefaults
        XCTAssertEqual(testDefaults.integer(forKey: DownloadManagerViewModel.SettingsKeys.maxConcurrentDownloads), 7)
        XCTAssertEqual(testDefaults.integer(forKey: DownloadManagerViewModel.SettingsKeys.maxGlobalRequests), 28)

        // Initialize a second ViewModel pointing to the same UserDefaults
        let vm2 = await DownloadManagerViewModel(
            engine: engine,
            downloadsDirectory: tempDirectory,
            userDefaults: testDefaults
        )

        // Assert that the persisted settings were loaded into vm2
        let restoredConcurrent = await vm2.maxConcurrentDownloads
        let restoredRequests = await vm2.maxGlobalRequests
        let restoredLimit = await vm2.globalBandwidthLimitBytesPerSecond

        XCTAssertEqual(restoredConcurrent, 7)
        XCTAssertEqual(restoredRequests, 28)
        XCTAssertEqual(restoredLimit, 4_194_304)

        // Test applying persisted settings to engine
        try await vm2.applyPersistedSettings()
        let actualLimit = await queueManager.maxConcurrentDownloads
        XCTAssertEqual(actualLimit, 7)
    }

    // MARK: - 13. URL and Input Validation Edge Cases

    func testAddDownloadInvalidURLAndEdgeCases() async throws {
        // Test 1: Empty / whitespace URL
        do {
            _ = try await viewModel.addDownload(urlText: "   ")
            XCTFail("Expected error for empty URL")
        } catch {
            let errorMsg = await viewModel.errorMessage
            XCTAssertNotNil(errorMsg)
            XCTAssertTrue(errorMsg?.contains("Invalid URL") == true)
        }

        // Test 2: Scheme missing host
        do {
            _ = try await viewModel.addDownload(urlText: "http://")
            XCTFail("Expected error for missing host")
        } catch {
            let errorMsg = await viewModel.errorMessage
            XCTAssertNotNil(errorMsg)
        }

        // Test 3: Unsupported scheme
        do {
            _ = try await viewModel.addDownload(urlText: "ftp://example.com/file.zip")
            XCTFail("Expected error for non-http/https scheme")
        } catch {
            let errorMsg = await viewModel.errorMessage
            XCTAssertNotNil(errorMsg)
        }

        // Test 4: clearError works
        await viewModel.clearError()
        let cleared = await viewModel.errorMessage
        XCTAssertNil(cleared)

        // Test 5: Worker clamping and negative speed sanitization
        let size = 16 * 1024
        server.register(path: "/clamp_test.bin", data: makePayload(size: size))
        let urlText = server.baseURL.appendingPathComponent("clamp_test.bin").absoluteString

        let snap = try await viewModel.addDownload(
            urlText: urlText,
            filename: "clamped.bin",
            threadCount: 99, // Should clamp to 32
            speedLimitBytesPerSecond: -100, // Should sanitize to nil
            autoStart: false
        )
        XCTAssertEqual(snap.destinationURL.lastPathComponent, "clamped.bin")
    }

    func testAddDownloadUsesConfiguredDefaultsUnlessExplicitOverridesAreProvided() async throws {
        await MainActor.run {
            viewModel.appSettings.defaultDownloadThreadCount = 9
            viewModel.appSettings.defaultHTTPDownloadPriority = .high
        }

        _ = try await viewModel.addDownload(
            urlText: server.baseURL.appendingPathComponent("default_threads.bin").absoluteString,
            filename: "default_threads.bin",
            autoStart: false
        )
        _ = try await viewModel.addDownload(
            urlText: server.baseURL.appendingPathComponent("explicit_threads.bin").absoluteString,
            filename: "explicit_threads.bin",
            threadCount: 3,
            autoStart: false,
            priority: .low
        )

        let manifestData = try await engine.exportQueueData()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(QueueExportManifest.self, from: manifestData)
        XCTAssertEqual(
            manifest.entries.first(where: { $0.destinationFileName == "default_threads.bin" })?.configuredThreadCount,
            9
        )
        XCTAssertEqual(
            manifest.entries.first(where: { $0.destinationFileName == "explicit_threads.bin" })?.configuredThreadCount,
            3
        )
        XCTAssertEqual(
            manifest.entries.first(where: { $0.destinationFileName == "default_threads.bin" })?.priority,
            .high
        )
        XCTAssertEqual(
            manifest.entries.first(where: { $0.destinationFileName == "explicit_threads.bin" })?.priority,
            .low
        )
    }

    // MARK: - 14. Settings Validation Edge Cases

    func testSettingsValidationAndEdgeCases() async throws {
        // Record existing valid settings
        let origConcurrent = await viewModel.maxConcurrentDownloads
        let origRequests = await viewModel.maxGlobalRequests

        // Test invalid maxConcurrent (< 1)
        do {
            try await viewModel.updateSettings(
                maxConcurrent: 0,
                maxGlobalRequests: 16,
                globalBandwidthLimit: nil
            )
            XCTFail("Expected failure for maxConcurrent < 1")
        } catch {
            let errorMsg = await viewModel.errorMessage
            XCTAssertNotNil(errorMsg)
            // Stored property should not be corrupted
            let current = await viewModel.maxConcurrentDownloads
            XCTAssertEqual(current, origConcurrent)
        }

        // Test invalid maxGlobalRequests (< 1)
        do {
            try await viewModel.updateSettings(
                maxConcurrent: 4,
                maxGlobalRequests: -5,
                globalBandwidthLimit: nil
            )
            XCTFail("Expected failure for maxGlobalRequests < 1")
        } catch {
            let errorMsg = await viewModel.errorMessage
            XCTAssertNotNil(errorMsg)
            let current = await viewModel.maxGlobalRequests
            XCTAssertEqual(current, origRequests)
        }

        // Test negative bandwidth is sanitized to nil (unlimited)
        try await viewModel.updateSettings(
            maxConcurrent: 4,
            maxGlobalRequests: 16,
            globalBandwidthLimit: -500
        )
        let bandwidth = await viewModel.globalBandwidthLimitBytesPerSecond
        XCTAssertNil(bandwidth)
    }

    // MARK: - 15. Event Stream Lifecycle Resilience

    func testEventStreamLifecycleResilience() async throws {
        // Call startObserving multiple times in succession
        await viewModel.startObserving()
        let isObs1 = await viewModel.isObserving
        XCTAssertTrue(isObs1)

        await viewModel.startObserving()
        let isObs2 = await viewModel.isObserving
        XCTAssertTrue(isObs2)

        // Stop observing
        await viewModel.stopObserving()
        let isObs3 = await viewModel.isObserving
        XCTAssertFalse(isObs3)

        // Resume observing after stop
        await viewModel.startObserving()
        let isObs4 = await viewModel.isObserving
        XCTAssertTrue(isObs4)

        // Perform a download to confirm live event flow continues after restart
        let payload = makePayload(size: 32 * 1024, byte: 0x77)
        server.register(path: "/lifecycle.bin", data: payload)
        let urlText = server.baseURL.appendingPathComponent("lifecycle.bin").absoluteString

        let snap = try await viewModel.addDownload(
            urlText: urlText,
            filename: "lifecycle.bin",
            threadCount: 2,
            autoStart: true
        )

        // Wait for event to arrive
        let exp = expectation(description: "Download completes after stream restart")
        Task {
            for _ in 0..<50 {
                let current = await viewModel.downloads.first { $0.id == snap.id }
                if current?.state == .completed {
                    exp.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await fulfillment(of: [exp], timeout: 5.0)

        await viewModel.stopObserving()
        let isObs5 = await viewModel.isObserving
        XCTAssertFalse(isObs5)
    }

    func testHandleDownloadTapRejectsMediaSourceAndManifests() async throws {
        let mediaSourceCandidate = BrowserMediaCandidate(
            id: "cand-mse",
            url: URL(string: "blob:https://twitter.com/x-stream")!,
            rawURL: "blob:https://twitter.com/x-stream",
            kind: .mediaSource,
            blobKind: .mediaSource,
            suggestedFilename: "stream.bin",
            availability: .metadataOnly
        )
        await viewModel.handleDownloadTap(candidate: mediaSourceCandidate)
        let err = await viewModel.errorMessage
        XCTAssertEqual(err, "This site uses MediaSource streaming. You must download the manifest (.m3u8 or .mpd) instead.")

        let manifestCandidate = BrowserMediaCandidate(
            id: "cand-hls",
            url: URL(string: "https://example.com/stream.m3u8")!,
            rawURL: "https://example.com/stream.m3u8",
            kind: .hlsManifest,
            suggestedFilename: "stream.m3u8",
            availability: .requiresPlanning
        )
        await viewModel.handleDownloadTap(candidate: manifestCandidate)
        let err2 = await viewModel.errorMessage
        XCTAssertEqual(err2, "Streaming playlist manifest. Use the streaming workflow to download and assemble this media.")

        do {
            _ = try await viewModel.addDownload(urlText: "https://example.com/stream.m3u8")
            XCTFail("Expected manifest to be rejected by addDownload")
        } catch {
            let addErr = await viewModel.errorMessage
            XCTAssertTrue(addErr?.contains("Streaming playlist manifests") == true)
        }

        do {
            _ = try await viewModel.addDownload(urlText: "https://example.com/chunk_0.ts")
            XCTFail("Expected segment chunk to be rejected by addDownload")
        } catch {
            let addErr = await viewModel.errorMessage
            XCTAssertTrue(addErr?.contains("Streaming segment chunks") == true)
        }
    }

    // MARK: - 16. Multi-Select and Bulk Removal Workflow

    func testMultiSelectAndBulkRemoval() async throws {
        let payload1 = makePayload(size: 8 * 1024, byte: 0x11)
        let payload2 = makePayload(size: 8 * 1024, byte: 0x22)
        let payload3 = makePayload(size: 8 * 1024, byte: 0x33)

        server.register(path: "/bulk1.bin", data: payload1)
        server.register(path: "/bulk2.bin", data: payload2)
        server.register(path: "/bulk3.bin", data: payload3)

        let snap1 = try await viewModel.addDownload(
            urlText: server.baseURL.appendingPathComponent("bulk1.bin").absoluteString,
            filename: "bulk1.bin",
            autoStart: false
        )
        let snap2 = try await viewModel.addDownload(
            urlText: server.baseURL.appendingPathComponent("bulk2.bin").absoluteString,
            filename: "bulk2.bin",
            autoStart: false
        )
        let snap3 = try await viewModel.addDownload(
            urlText: server.baseURL.appendingPathComponent("bulk3.bin").absoluteString,
            filename: "bulk3.bin",
            autoStart: false
        )

        await viewModel.refreshSnapshots()
        let initialTransfers = await viewModel.unifiedTransfers
        XCTAssertTrue(initialTransfers.contains { $0.id == snap1.id })
        XCTAssertTrue(initialTransfers.contains { $0.id == snap2.id })
        XCTAssertTrue(initialTransfers.contains { $0.id == snap3.id })

        // Simulate multi-selection of items 1 and 2
        var selectedIDs: Set<String> = [snap1.id, snap2.id]
        XCTAssertEqual(selectedIDs.count, 2)

        // Bulk removal of selected IDs
        for id in selectedIDs {
            try await viewModel.removeTransfer(id: id, deleteFiles: false)
        }
        await viewModel.refreshSnapshots()

        let remainingTransfers = await viewModel.unifiedTransfers
        XCTAssertFalse(remainingTransfers.contains { $0.id == snap1.id })
        XCTAssertFalse(remainingTransfers.contains { $0.id == snap2.id })
        XCTAssertTrue(remainingTransfers.contains { $0.id == snap3.id })

        // Pruning logic test:
        let remainingSet = Set(remainingTransfers.map(\.id))
        selectedIDs = selectedIDs.intersection(remainingSet)
        XCTAssertTrue(selectedIDs.isEmpty, "Selected IDs that no longer exist in unifiedTransfers should be pruned")
    }

    // MARK: - 17. Downloads Directory Validation and Error Handling

    func testEnsureDirectoryExistsAndWritableCreatesDirectoryAndSucceeds() throws {
        let testDir = tempDirectory.appendingPathComponent("TestValidDir_\(UUID().uuidString)", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: testDir.path))

        let validated = try DownloadsDirectoryManager.ensureDirectoryExistsAndWritable(testDir)
        XCTAssertEqual(validated.path, testDir.path)

        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: testDir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        // Ensure probe file was cleaned up
        let contents = try FileManager.default.contentsOfDirectory(atPath: testDir.path)
        XCTAssertTrue(contents.filter { $0.hasPrefix(".probe_") }.isEmpty)
    }

    func testEnsureDirectoryExistsThrowsWhenBlockedByRegularFile() throws {
        let blockingFile = tempDirectory.appendingPathComponent("BlockingFile_\(UUID().uuidString)", isDirectory: false)
        try Data("dummy".utf8).write(to: blockingFile)

        XCTAssertThrowsError(try DownloadsDirectoryManager.ensureDirectoryExistsAndWritable(blockingFile)) { error in
            guard let dirError = error as? DownloadsDirectoryManager.Error else {
                XCTFail("Expected DownloadsDirectoryManager.Error, got \(error)")
                return
            }
            if case .directoryIsAFile(let path) = dirError {
                XCTAssertEqual(path, blockingFile.path)
            } else {
                XCTFail("Expected .directoryIsAFile, got \(dirError)")
            }
        }
    }

    func testValidatedDownloadsDirectoryReturnsUsablePath() throws {
        let dir = try DownloadsDirectoryManager.validatedDownloadsDirectory()
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testDefaultDownloadsDirectoryNeverCrashesAndReturnsDirectory() {
        let dir = DownloadsDirectoryManager.defaultDownloadsDirectory()
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testFailedAddDownloadAndBrowserResourceAlwaysAppearInDownloadsWithReason() async throws {
        do {
            _ = try await viewModel.addDownload(urlText: "https://example.com/blocked.m3u8", filename: "blocked.m3u8")
            XCTFail("Expected addDownload to throw for .m3u8")
        } catch {
            // expected
        }

        let failedReason = "This media stream is encrypted with Digital Rights Management (FairPlay) and cannot be downloaded or captured."
        await viewModel.recordFailedBrowserDownload(
            url: URL(string: "https://example.com/drm_video.mp4")!,
            filename: "drm_video.mp4",
            reason: failedReason,
            mimeType: "video/mp4"
        )

        let transfers = await viewModel.unifiedTransfers
        let m3u8Item = transfers.first { $0.name == "blocked.m3u8" }
        XCTAssertNotNil(m3u8Item)
        XCTAssertEqual(m3u8Item?.isFailed, true)
        XCTAssertTrue(m3u8Item?.failureReason?.contains("Streaming playlist manifests") == true)

        let drmItem = transfers.first { $0.name == "drm_video.mp4" }
        XCTAssertNotNil(drmItem)
        XCTAssertEqual(drmItem?.isFailed, true)
        XCTAssertEqual(drmItem?.failureReason, failedReason)
    }

    func testPreparingBrowserDownloadAppearsImmediatelyAndTransitionsOnFailureOrCompletion() async throws {
        let prepURL = URL(string: "https://example.com/slow_stream.m3u8")!
        let prepID = "stream-prep-\(UUID().uuidString.lowercased())"
        await viewModel.beginPreparingBrowserDownload(
            id: prepID,
            url: prepURL,
            filename: "slow_stream.mp4",
            mimeType: "video/mp4"
        )

        var transfers = await viewModel.unifiedTransfers
        let prepItem = transfers.first { $0.id == prepID }
        XCTAssertNotNil(prepItem)
        XCTAssertEqual(prepItem?.state, .preparing)
        XCTAssertEqual(prepItem?.state.badgeText, "Preparing")
        XCTAssertTrue(prepItem?.matchesFilter(.active) == true)

        await viewModel.failPreparingBrowserDownload(id: prepID, reason: "Manifest timeout")
        transfers = await viewModel.unifiedTransfers
        let failedItem = transfers.first { $0.id == prepID }
        XCTAssertEqual(failedItem?.isFailed, true)
        XCTAssertEqual(failedItem?.failureReason, "Manifest timeout")

        let prepID2 = "stream-prep-\(UUID().uuidString.lowercased())"
        await viewModel.beginPreparingBrowserDownload(
            id: prepID2,
            url: prepURL,
            filename: "slow_stream_2.mp4",
            mimeType: "video/mp4"
        )
        await viewModel.completePreparingBrowserDownload(id: prepID2)
        transfers = await viewModel.unifiedTransfers
        XCTAssertNil(transfers.first { $0.id == prepID2 })
    }

    @MainActor
    func testSampleBandwidthComputesSpeedFromByteDeltasWhenInstantaneousIsZero() async {
        let vm = DownloadManagerViewModel(engine: engine)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(2.0)

        let url = server.baseURL.appendingPathComponent("delta.bin")
        let dest = tempDirectory.appendingPathComponent("delta.bin")

        vm.downloads = [
            DownloadSnapshot(
                id: "delta-test",
                url: url,
                destinationURL: dest,
                state: .downloading,
                completedBytes: 1_000_000,
                totalBytes: 5_000_000,
                currentBytesPerSecond: 0
            )
        ]
        vm.sampleBandwidth(timestamp: t0)
        XCTAssertEqual(vm.currentTotalDownloadSpeed, 0)

        // Advance completedBytes by 4 MB over 2 seconds with engine-reported speed still 0
        vm.downloads = [
            DownloadSnapshot(
                id: "delta-test",
                url: url,
                destinationURL: dest,
                state: .downloading,
                completedBytes: 5_000_000,
                totalBytes: 5_000_000,
                currentBytesPerSecond: 0
            )
        ]
        vm.sampleBandwidth(timestamp: t1)
        XCTAssertEqual(vm.currentTotalDownloadSpeed, 2_000_000, accuracy: 1.0)

        // Transitioning to paused must drop speed immediately to 0
        vm.downloads = [
            DownloadSnapshot(
                id: "delta-test",
                url: url,
                destinationURL: dest,
                state: .paused,
                completedBytes: 5_000_000,
                totalBytes: 5_000_000,
                currentBytesPerSecond: 0
            )
        ]
        vm.sampleBandwidth(timestamp: t1.addingTimeInterval(1.0))
        XCTAssertEqual(vm.currentTotalDownloadSpeed, 0)

        vm.ensureBandwidthSamplingStarted()
        vm.ensureBandwidthSamplingStarted()
        vm.stopObserving()
    }
}
