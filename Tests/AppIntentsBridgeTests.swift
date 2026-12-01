import XCTest
@testable import DownloadEngineKit

final class AppIntentsBridgeTests: XCTestCase {
    func testEnqueueAndConsumePendingCommands() {
        let suiteName = "AppIntentsBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppIntentCommandBridge.enqueuePendingCommand(.pauseAll, defaults: defaults)
        AppIntentCommandBridge.enqueuePendingCommand(.addDownload(urlString: "https://example.com/file.zip"), defaults: defaults)
        AppIntentCommandBridge.enqueuePendingCommand(.resumeAll, defaults: defaults)

        let consumed = AppIntentCommandBridge.consumePendingCommands(defaults: defaults)
        XCTAssertEqual(consumed, [
            .pauseAll,
            .addDownload(urlString: "https://example.com/file.zip"),
            .resumeAll
        ])
        XCTAssertTrue(AppIntentCommandBridge.consumePendingCommands(defaults: defaults).isEmpty)
    }

    @MainActor
    func testDispatchRoutesToActiveHandlerAndIntentsPerform() async throws {
        let storageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppIntentsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storageDir) }

        let suiteName = "AppIntentsVMTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let engine = try DownloadEngine(storageDirectoryURL: storageDir)
        let vm = DownloadManagerViewModel(engine: engine, downloadsDirectory: storageDir, userDefaults: defaults)
        AppIntentCommandBridge.activeHandler = vm
        defer { AppIntentCommandBridge.activeHandler = nil }

        let handled = await AppIntentCommandBridge.dispatch(.addDownload(urlString: "https://example.com/demo.mp4"))
        XCTAssertTrue(handled)
        XCTAssertEqual(vm.addDownloadPrefilledURL, "https://example.com/demo.mp4")
        XCTAssertTrue(vm.showAddDownloadSheet)

        #if canImport(AppIntents)
        if #available(iOS 16.0, macOS 13.0, *) {
            vm.showAddDownloadSheet = false
            vm.addDownloadPrefilledURL = nil
            let addIntent = AddDownloadIntent(url: URL(string: "https://example.com/archive.zip")!)
            _ = try await addIntent.perform()
            XCTAssertEqual(vm.addDownloadPrefilledURL, "https://example.com/archive.zip")
            XCTAssertTrue(vm.showAddDownloadSheet)

            let pauseIntent = PauseAllDownloadsIntent()
            _ = try await pauseIntent.perform()

            let resumeIntent = ResumeAllDownloadsIntent()
            _ = try await resumeIntent.perform()
        }
        #endif
    }
}
