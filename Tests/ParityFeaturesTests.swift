import XCTest
import Foundation
@testable import DownloadEngineKit

final class ParityFeaturesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParityTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testQueueExportAndImportRoundTripAndSanitizesCredentials() async throws {
        let store = try DownloadPersistenceStore(storageDirectoryURL: tempDir.appendingPathComponent("store1"))
        let coord = try DownloadCoordinator(persistenceStore: store)
        let qm1 = DownloadQueueManager(coordinator: coord, persistenceStore: store)

        let req = DownloadRequest(
            id: "export-1",
            url: URL(string: "https://example.com/archive.zip")!,
            destinationURL: tempDir.appendingPathComponent("archive.zip"),
            headers: [
                "Authorization": "Bearer secret-token",
                "Cookie": "session=abc",
                "Accept": "application/octet-stream"
            ],
            configuredThreadCount: 4
        )
        try await qm1.add(req, priority: .high, autoStart: false)

        let exportedData = try await qm1.exportQueueData()
        let store2 = try DownloadPersistenceStore(storageDirectoryURL: tempDir.appendingPathComponent("store2"))
        let coord2 = try DownloadCoordinator(persistenceStore: store2)
        let qm2 = DownloadQueueManager(coordinator: coord2, persistenceStore: store2)

        let imported = try await qm2.importQueueData(exportedData, destinationDirectory: tempDir.appendingPathComponent("imports"))
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported.first?.id, "export-1")
        XCTAssertEqual(imported.first?.priority, .high)
        XCTAssertNil(imported.first?.request.headers["Authorization"])
        XCTAssertNil(imported.first?.request.headers["Cookie"])
        XCTAssertEqual(imported.first?.request.headers["Accept"], "application/octet-stream")

        // Second import skips duplicates
        let duplicateRun = try await qm2.importQueueData(exportedData, destinationDirectory: tempDir.appendingPathComponent("imports"))
        XCTAssertTrue(duplicateRun.isEmpty)
    }

    func testArchiveExtractorExtractsStoredZIPAndBlocksPathTraversal() throws {
        let payload = Data("Hello from SwiftDownloadEngine!".utf8)
        let validZip = makeSingleStoredZIP(filename: "docs/readme.txt", payload: payload)
        let extractDir = tempDir.appendingPathComponent("extracted")
        let extracted = try ArchiveExtractor.extractZIPData(validZip, to: extractDir)
        XCTAssertEqual(extracted.count, 1)
        XCTAssertEqual(try Data(contentsOf: extractDir.appendingPathComponent("docs/readme.txt")), payload)

        let unsafeZip = makeSingleStoredZIP(filename: "../escape.txt", payload: payload)
        XCTAssertThrowsError(try ArchiveExtractor.extractZIPData(unsafeZip, to: extractDir)) { error in
            XCTAssertEqual(error as? ArchiveExtractorError, .unsafePath("../escape.txt"))
        }
    }

    @MainActor
    func testPowerStateMonitorDetectsLowPowerAndLowBattery() {
        var lowPower = false
        var batteryLevel: Float? = 0.80
        var charging = false

        let monitor = PowerStateMonitor(
            lowPowerProvider: { lowPower },
            batteryProvider: { (batteryLevel, charging) }
        )
        XCTAssertFalse(monitor.shouldThrottleBackgroundWork)

        lowPower = true
        monitor.refresh()
        XCTAssertTrue(monitor.shouldThrottleBackgroundWork)

        lowPower = false
        batteryLevel = 0.15
        charging = false
        monitor.refresh()
        XCTAssertTrue(monitor.shouldThrottleBackgroundWork)

        charging = true
        monitor.refresh()
        XCTAssertFalse(monitor.shouldThrottleBackgroundWork)
    }

    @MainActor
    func testDownloadManagerViewModelWiresPowerStateMonitorAndQueueBackup() async throws {
        var lowPower = false
        let monitor = PowerStateMonitor(
            lowPowerProvider: { lowPower },
            batteryProvider: { (0.90, true) }
        )

        let storageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParityVMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storageDir) }

        let suiteName = "ParityVMTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings.default
        settings.maxConcurrentDownloads = 4
        settings.throttleOnLowPowerMode = true
        settings.save(to: defaults)

        let engine = try DownloadEngine(storageDirectoryURL: storageDir)
        let vm = DownloadManagerViewModel(
            engine: engine,
            downloadsDirectory: storageDir,
            userDefaults: defaults,
            powerStateMonitor: monitor
        )

        await vm.applyPowerStatePolicy()
        XCTAssertFalse(vm.isPowerThrottlingActive)
        XCTAssertEqual(vm.maxConcurrentDownloads, 4)

        lowPower = true
        monitor.refresh()
        await vm.applyPowerStatePolicy()
        XCTAssertTrue(vm.isPowerThrottlingActive)
        XCTAssertEqual(vm.maxConcurrentDownloads, 1)

        lowPower = false
        monitor.refresh()
        await vm.applyPowerStatePolicy()
        XCTAssertFalse(vm.isPowerThrottlingActive)
        XCTAssertEqual(vm.maxConcurrentDownloads, 4)

        // Queue export/import via ViewModel -> DownloadEngine -> DownloadQueueManager
        let req = DownloadRequest(
            id: "vm-export-1",
            url: URL(string: "https://example.com/archive.zip")!,
            destinationURL: storageDir.appendingPathComponent("archive.zip")
        )
        _ = try await engine.queueManager.add(req, autoStart: false)
        let exported = try await vm.exportQueueData()
        try await engine.queueManager.removeFromQueue(id: "vm-export-1", deleteDestinationFile: false)
        let importedCount = try await vm.importQueueData(exported, autoStart: false)
        XCTAssertEqual(importedCount, 1)
    }

    private func makeSingleStoredZIP(filename: String, payload: Data) -> Data {
        let nameData = Data(filename.utf8)
        var out = Data()

        // Local file header (30 bytes + name)
        appendUInt32(0x04034b50, to: &out)
        appendUInt16(20, to: &out) // version
        appendUInt16(0, to: &out)  // flags
        appendUInt16(0, to: &out)  // method: stored
        appendUInt16(0, to: &out)  // mod time
        appendUInt16(0, to: &out)  // mod date
        appendUInt32(0, to: &out)  // crc32 (unused by extractor)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt16(UInt16(nameData.count), to: &out)
        appendUInt16(0, to: &out)  // extra len
        out.append(nameData)
        out.append(payload)

        let centralOffset = out.count
        // Central directory header (46 bytes + name)
        appendUInt32(0x02014b50, to: &out)
        appendUInt16(20, to: &out)
        appendUInt16(20, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(0, to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt16(UInt16(nameData.count), to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(0, to: &out)
        appendUInt32(0, to: &out) // local header offset
        out.append(nameData)

        let centralSize = out.count - centralOffset
        // EOCD (22 bytes)
        appendUInt32(0x06054b50, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(1, to: &out)
        appendUInt16(1, to: &out)
        appendUInt32(UInt32(centralSize), to: &out)
        appendUInt32(UInt32(centralOffset), to: &out)
        appendUInt16(0, to: &out)

        return out
    }

    private func appendUInt16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
