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

    func testQueueImportClampsThreadCountAndReportsStrippedAuthentication() async throws {
        let storageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QueueClampTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storageDir) }

        let store1 = try DownloadPersistenceStore(storageDirectoryURL: storageDir.appendingPathComponent("q1"))
        let coord1 = try DownloadCoordinator(persistenceStore: store1)
        let qm1 = DownloadQueueManager(coordinator: coord1, persistenceStore: store1)
        let reqAuth = DownloadRequest(
            id: "auth-item",
            url: URL(string: "https://example.com/private.bin")!,
            destinationURL: storageDir.appendingPathComponent("private.bin"),
            headers: ["Authorization": "Bearer secret-token", "Cookie": "sid=abc", "X-Custom": "keep"],
            configuredThreadCount: 8
        )
        _ = try await qm1.add(reqAuth, autoStart: false)
        let exported = try await qm1.exportQueueData()

        // Inject an extreme thread count (5000) and a zero thread count entry into the manifest JSON
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(QueueExportManifest.self, from: exported)
        XCTAssertTrue(decoded.entries.first?.requiresAuthentication == true)

        let extremeEntry = QueueExportEntry(
            id: "extreme-threads",
            url: URL(string: "https://example.com/extreme.bin")!,
            destinationFileName: "extreme.bin",
            configuredThreadCount: 5000
        )
        let zeroEntry = QueueExportEntry(
            id: "zero-threads",
            url: URL(string: "https://example.com/zero.bin")!,
            destinationFileName: "zero.bin",
            configuredThreadCount: 0
        )
        let modifiedManifest = QueueExportManifest(entries: decoded.entries + [extremeEntry, zeroEntry])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let modifiedData = try encoder.encode(modifiedManifest)

        let store2 = try DownloadPersistenceStore(storageDirectoryURL: storageDir.appendingPathComponent("q2"))
        let coord2 = try DownloadCoordinator(persistenceStore: store2)
        let qm2 = DownloadQueueManager(coordinator: coord2, persistenceStore: store2)
        let report = try await qm2.importQueueDataWithReport(modifiedData, destinationDirectory: storageDir, autoStart: false)
        XCTAssertEqual(report.importedItems.count, 3)
        XCTAssertEqual(report.authWarningEntryIDs, ["auth-item"])

        let importedExtreme = await qm2.item(for: "extreme-threads")
        XCTAssertEqual(importedExtreme?.request.configuredThreadCount, DownloadQueueManager.maxImportedThreadCount)

        let importedZero = await qm2.item(for: "zero-threads")
        XCTAssertEqual(importedZero?.request.configuredThreadCount, 1)
    }

    func testArchiveExtractorRejectsCRCMismatchEncryptionLimitsAndOverwrite() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveHardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. CRC-32 mismatch
        let badCRCZip = makeSingleStoredZIP(filename: "bad.txt", payload: Data("hello".utf8), crcOverride: 0xDEADBEEF)
        XCTAssertThrowsError(try ArchiveExtractor.extractZIPData(badCRCZip, to: tempDir)) { error in
            guard case .crcMismatch(let entry, _, _) = error as? ArchiveExtractorError else {
                return XCTFail("Expected crcMismatch, got \(error)")
            }
            XCTAssertEqual(entry, "bad.txt")
        }

        // 2. Encrypted entry rejection
        let encryptedZip = makeSingleStoredZIP(filename: "secret.txt", payload: Data("secret".utf8), flags: 0x0001)
        XCTAssertThrowsError(try ArchiveExtractor.extractZIPData(encryptedZip, to: tempDir)) { error in
            XCTAssertEqual(error as? ArchiveExtractorError, .encryptedEntryUnsupported("secret.txt"))
        }

        // 3. Size limit enforcement
        let largePayload = Data(repeating: 0x41, count: 512)
        let largeZip = makeSingleStoredZIP(filename: "big.bin", payload: largePayload)
        let tightLimits = ArchiveExtractionLimits(maxEntries: 10, maxEntryUncompressedBytes: 100, maxTotalUncompressedBytes: 100)
        XCTAssertThrowsError(try ArchiveExtractor.extractZIPData(largeZip, to: tempDir, limits: tightLimits)) { error in
            guard case .limitExceeded = error as? ArchiveExtractorError else {
                return XCTFail("Expected limitExceeded, got \(error)")
            }
        }

        // 4. Overwrite protection (.fail default vs .skip vs .overwrite)
        let validZip = makeSingleStoredZIP(filename: "doc.txt", payload: Data("v1".utf8))
        _ = try ArchiveExtractor.extractZIPData(validZip, to: tempDir)
        let updatedZip = makeSingleStoredZIP(filename: "doc.txt", payload: Data("v2".utf8))
        XCTAssertThrowsError(try ArchiveExtractor.extractZIPData(updatedZip, to: tempDir)) { error in
            XCTAssertEqual(error as? ArchiveExtractorError, .fileAlreadyExists("doc.txt"))
        }
        let skipped = try ArchiveExtractor.extractZIPData(updatedZip, to: tempDir, overwritePolicy: .skip)
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("doc.txt")), Data("v1".utf8))

        let overwritten = try ArchiveExtractor.extractZIPData(updatedZip, to: tempDir, overwritePolicy: .overwrite)
        XCTAssertEqual(overwritten.count, 1)
        XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("doc.txt")), Data("v2".utf8))

        // 5. ZIP64 EOCD + Extra Field support
        let zip64 = makeZIP64SingleStoredZIP(filename: "zip64.txt", payload: Data("zip64-ok".utf8))
        let z64Extracted = try ArchiveExtractor.extractZIPData(zip64, to: tempDir)
        XCTAssertEqual(z64Extracted.count, 1)
        XCTAssertEqual(try Data(contentsOf: z64Extracted[0]), Data("zip64-ok".utf8))
    }

    private func makeSingleStoredZIP(
        filename: String,
        payload: Data,
        flags: UInt16 = 0,
        crcOverride: UInt32? = nil
    ) -> Data {
        let nameData = Data(filename.utf8)
        let crc = crcOverride ?? ArchiveExtractor.crc32(of: payload)
        var out = Data()

        // Local file header (30 bytes + name)
        appendUInt32(0x04034b50, to: &out)
        appendUInt16(20, to: &out) // version
        appendUInt16(flags, to: &out)
        appendUInt16(0, to: &out)  // method: stored
        appendUInt16(0, to: &out)  // mod time
        appendUInt16(0, to: &out)  // mod date
        appendUInt32(crc, to: &out)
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
        appendUInt16(flags, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(crc, to: &out)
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

    private func makeZIP64SingleStoredZIP(filename: String, payload: Data) -> Data {
        let nameData = Data(filename.utf8)
        let crc = ArchiveExtractor.crc32(of: payload)
        var out = Data()

        // Local file header
        appendUInt32(0x04034b50, to: &out)
        appendUInt16(45, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(crc, to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        appendUInt16(UInt16(nameData.count), to: &out)
        appendUInt16(0, to: &out)
        out.append(nameData)
        out.append(payload)

        // Extra field (ZIP64: id 0x0001, size 24 -> uncompressed, compressed, localOffset)
        var extra = Data()
        appendUInt16(0x0001, to: &extra)
        appendUInt16(24, to: &extra)
        appendUInt64(UInt64(payload.count), to: &extra)
        appendUInt64(UInt64(payload.count), to: &extra)
        appendUInt64(0, to: &extra)

        let centralOffset = UInt64(out.count)
        appendUInt32(0x02014b50, to: &out)
        appendUInt16(45, to: &out)
        appendUInt16(45, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(crc, to: &out)
        appendUInt32(0xFFFFFFFF, to: &out)
        appendUInt32(0xFFFFFFFF, to: &out)
        appendUInt16(UInt16(nameData.count), to: &out)
        appendUInt16(UInt16(extra.count), to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt32(0, to: &out)
        appendUInt32(0xFFFFFFFF, to: &out)
        out.append(nameData)
        out.append(extra)

        let centralSize = UInt64(out.count) - centralOffset
        let zip64EOCDOffset = UInt64(out.count)
        // ZIP64 EOCD (56 bytes)
        appendUInt32(0x06064b50, to: &out)
        appendUInt64(44, to: &out)
        appendUInt16(45, to: &out)
        appendUInt16(45, to: &out)
        appendUInt32(0, to: &out)
        appendUInt32(0, to: &out)
        appendUInt64(1, to: &out)
        appendUInt64(1, to: &out)
        appendUInt64(centralSize, to: &out)
        appendUInt64(centralOffset, to: &out)

        // ZIP64 EOCD Locator (20 bytes)
        appendUInt32(0x07064b50, to: &out)
        appendUInt32(0, to: &out)
        appendUInt64(zip64EOCDOffset, to: &out)
        appendUInt32(1, to: &out)

        // Standard EOCD with 0xFFFF / 0xFFFFFFFF markers
        appendUInt32(0x06054b50, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(0xFFFF, to: &out)
        appendUInt16(0xFFFF, to: &out)
        appendUInt32(0xFFFFFFFF, to: &out)
        appendUInt32(0xFFFFFFFF, to: &out)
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

    private func appendUInt64(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
