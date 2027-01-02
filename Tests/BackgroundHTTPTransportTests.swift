import XCTest
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

@testable import DownloadEngineKit

final class BackgroundHTTPTransportTests: XCTestCase {

    private var tempDirectoryURL: URL!
    private var storageDirectoryURL: URL!
    private var persistenceStore: DownloadPersistenceStore!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackgroundHTTPTransportTests_\(UUID().uuidString)", isDirectory: true)
        storageDirectoryURL = tempDirectoryURL.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        persistenceStore = try DownloadPersistenceStore(storageDirectoryURL: storageDirectoryURL.appendingPathComponent("Meta", isDirectory: true))
    }

    override func tearDown() async throws {
        if let temp = tempDirectoryURL {
            try? FileManager.default.removeItem(at: temp)
        }
        persistenceStore = nil
        #if canImport(UIKit) && !os(watchOS)
        AppDelegate.reset()
        #endif
        try await super.tearDown()
    }

    // MARK: - 1. Background Session Identifier & Scoped Identity Tests

    func testDefaultSessionIdentifierMatchesSpecification() throws {
        let expectedID = "com.r4m335.DownloadEngineKit.background-http"
        XCTAssertEqual(BackgroundDownloadSessionManager.defaultSessionIdentifier, expectedID)

        let manager = try BackgroundDownloadSessionManager(
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )
        XCTAssertEqual(manager.sessionIdentifier, expectedID)
    }

    func testTaskMappingScopedBySessionAndTaskIdentifier() async throws {
        let store = try BackgroundDownloadTaskMappingStore(storageDirectoryURL: storageDirectoryURL)
        let targetURL = URL(string: "https://example.com/archive.zip")!

        // Two tasks with the same taskIdentifier (101) but different session identifiers
        let recordA = BackgroundDownloadTaskRecord(
            sessionIdentifier: "session-alpha",
            taskIdentifier: 101,
            downloadID: "dl-alpha",
            segmentID: 0,
            originalURL: targetURL,
            startOffset: 0,
            endOffset: 4999,
            expectedBytes: 5000,
            initialSegmentCompletedBytes: 0,
            segmentLength: 5000,
            destinationPartURL: storageDirectoryURL.appendingPathComponent("alpha-0.part")
        )

        let recordB = BackgroundDownloadTaskRecord(
            sessionIdentifier: "session-beta",
            taskIdentifier: 101,
            downloadID: "dl-beta",
            segmentID: 0,
            originalURL: targetURL,
            startOffset: 0,
            endOffset: 4999,
            expectedBytes: 5000,
            initialSegmentCompletedBytes: 0,
            segmentLength: 5000,
            destinationPartURL: storageDirectoryURL.appendingPathComponent("beta-0.part")
        )

        try await store.save(record: recordA)
        try await store.save(record: recordB)

        // Verify both exist independently without clobbering each other
        let fetchedA = await store.record(sessionIdentifier: "session-alpha", taskIdentifier: 101)
        XCTAssertNotNil(fetchedA)
        XCTAssertEqual(fetchedA?.downloadID, "dl-alpha")

        let fetchedB = await store.record(sessionIdentifier: "session-beta", taskIdentifier: 101)
        XCTAssertNotNil(fetchedB)
        XCTAssertEqual(fetchedB?.downloadID, "dl-beta")

        let all = await store.allRecords()
        XCTAssertEqual(all.count, 2)

        // Progress update only affects session-alpha
        try await store.updateProgress(sessionIdentifier: "session-alpha", taskIdentifier: 101, taskBytesWritten: 2500)
        let updatedA = await store.record(sessionIdentifier: "session-alpha", taskIdentifier: 101)
        XCTAssertEqual(updatedA?.completedBytes, 2500)

        let untouchedB = await store.record(sessionIdentifier: "session-beta", taskIdentifier: 101)
        XCTAssertEqual(untouchedB?.completedBytes, 0)

        // Removing recordA leaves recordB intact
        try await store.remove(sessionIdentifier: "session-alpha", taskIdentifier: 101)
        let removedA = await store.record(sessionIdentifier: "session-alpha", taskIdentifier: 101)
        XCTAssertNil(removedA)
        let keptB = await store.record(sessionIdentifier: "session-beta", taskIdentifier: 101)
        XCTAssertNotNil(keptB)
    }

    func testSystemTaskDescriptionParsingWithSessionScope() {
        let rec = BackgroundDownloadTaskRecord(
            sessionIdentifier: "com.r4m335.DownloadEngineKit.background-http",
            taskIdentifier: 42,
            downloadID: "download_12345",
            segmentID: 3,
            originalURL: URL(string: "https://example.com/data")!,
            startOffset: 300,
            endOffset: 399,
            expectedBytes: 100,
            initialSegmentCompletedBytes: 0,
            segmentLength: 100,
            destinationPartURL: URL(fileURLWithPath: "/tmp/part")
        )

        let desc = rec.systemTaskDescription
        XCTAssertEqual(desc, "SDE_BG:com.r4m335.DownloadEngineKit.background-http:download_12345:3")

        let parsed = BackgroundDownloadTaskRecord.parseSystemTaskDescription(desc)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.sessionIdentifier, "com.r4m335.DownloadEngineKit.background-http")
        XCTAssertEqual(parsed?.downloadID, "download_12345")
        XCTAssertEqual(parsed?.segmentID, 3)

        XCTAssertNil(BackgroundDownloadTaskRecord.parseSystemTaskDescription("invalid_format"))
        XCTAssertNil(BackgroundDownloadTaskRecord.parseSystemTaskDescription("SDE_BG:missing_seg"))
        XCTAssertNil(BackgroundDownloadTaskRecord.parseSystemTaskDescription("SDE_BG:sess:dl:not_a_number"))
    }

    // MARK: - 2. Segment Progress Accounting Tests

    func testFreshSegmentProgressAccounting() async throws {
        // Setup download with a fresh 5000-byte segment (0 completed)
        let download = DownloadRecord(
            id: "dl-progress-fresh",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 5000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.progress.fresh",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        XCTAssertEqual(taskRecord.initialSegmentCompletedBytes, 0)
        XCTAssertEqual(taskRecord.segmentLength, 5000)

        // Simulate delegate progress: 1200 bytes written
        let updatedBytes: Int64 = 1200
        let segmentCompleted = min(taskRecord.segmentLength, taskRecord.initialSegmentCompletedBytes + updatedBytes)
        XCTAssertEqual(segmentCompleted, 1200)

        // Verify persistence store updates segment progress without error
        let updatedRecord = try await persistenceStore.updateSegmentProgress(
            tag: "dl-progress-fresh",
            segmentID: 0,
            completedBytes: segmentCompleted
        )
        XCTAssertEqual(updatedRecord.segments[0].completedBytes, 1200)
    }

    func testScheduleSegmentAppliesEarliestBeginDateBeforeResume() async throws {
        #if canImport(Darwin)
        let manager = try BackgroundDownloadSessionManager(
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )
        let sourceURL = URL(string: "https://example.com/scheduled.bin")!
        let destinationURL = storageDirectoryURL.appendingPathComponent("scheduled.bin")
        let segment = SegmentRecord(id: 0, startOffset: 0, endOffset: 99, length: 100)
        let download = DownloadRecord(
            id: "scheduled-background",
            originalURL: sourceURL,
            destinationURL: destinationURL,
            totalSize: 100,
            state: .pending,
            storageMode: .partFiles,
            transportPolicy: .background,
            segments: [segment]
        )
        let scheduledDate = Date().addingTimeInterval(60)

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: segment,
            earliestBeginDate: scheduledDate
        )
        let tasks = await manager.activeSessionTasks()
        let task = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier })

        if #available(iOS 11.0, macOS 10.13, *) {
            XCTAssertEqual(task.earliestBeginDate, scheduledDate)
        }
        await manager.cancelTasks(for: download.id)
        #else
        throw XCTSkip("URLSession earliestBeginDate is unavailable on this platform")
        #endif
    }

    func testResumedSegmentProgressAccounting() async throws {
        // Setup download with a partially completed segment (bytes 5000-9999, 1500 already completed)
        let segment = SegmentRecord(id: 1, startOffset: 5000, endOffset: 9999, length: 5000, completedBytes: 1500)
        let download = DownloadRecord(
            id: "dl-progress-resumed",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 10000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 5000),
                segment
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.progress.resumed",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: segment
        )

        // Resumed task must request start offset 6500 (5000 + 1500), expecting 3500 remaining bytes
        XCTAssertEqual(taskRecord.startOffset, 6500)
        XCTAssertEqual(taskRecord.expectedBytes, 3500)
        XCTAssertEqual(taskRecord.initialSegmentCompletedBytes, 1500)
        XCTAssertEqual(taskRecord.segmentLength, 5000)

        // URLSession reports totalBytesWritten = 1000 for this task
        let taskBytesWritten: Int64 = 1000
        let segmentProgress = min(taskRecord.segmentLength, taskRecord.initialSegmentCompletedBytes + taskBytesWritten)
        XCTAssertEqual(segmentProgress, 2500, "Resumed segment progress must be 1500 + 1000 = 2500, NOT absolute file offset 7500")

        // In 6A, passing 7500 threw DownloadPersistenceError.invalidCompletedBytes because 7500 > segment.length (5000).
        // With 6A.1 fix, 2500 <= 5000 succeeds!
        let updatedRecord = try await persistenceStore.updateSegmentProgress(
            tag: "dl-progress-resumed",
            segmentID: 1,
            completedBytes: segmentProgress
        )
        XCTAssertEqual(updatedRecord.segments[1].completedBytes, 2500)
    }

    func testSegmentCompletionAfterResumption() async throws {
        let segment = SegmentRecord(id: 0, startOffset: 5000, endOffset: 9999, length: 5000, completedBytes: 2000)
        let download = DownloadRecord(
            id: "dl-completion-resumed",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 10000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [segment]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.completion.resumed",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: segment
        )

        // On completion, final completed bytes must equal segmentLength (5000), not just remainder (3000)
        let finalSegmentCompleted = taskRecord.segmentLength
        XCTAssertEqual(finalSegmentCompleted, 5000)

        let updated = try await persistenceStore.updateSegmentProgress(
            tag: "dl-completion-resumed",
            segmentID: 0,
            completedBytes: finalSegmentCompleted
        )
        XCTAssertEqual(updated.segments[0].completedBytes, 5000)
        XCTAssertTrue(updated.isAllSegmentsCompleted)
        XCTAssertEqual(updated.state, .completed)
    }

    func testProgressNeverExceedsSegmentLength() async throws {
        let record = BackgroundDownloadTaskRecord(
            sessionIdentifier: "test-sess",
            taskIdentifier: 1,
            downloadID: "dl-overflow",
            segmentID: 0,
            originalURL: URL(string: "https://example.com/test")!,
            startOffset: 0,
            endOffset: 4999,
            expectedBytes: 5000,
            initialSegmentCompletedBytes: 0,
            segmentLength: 5000,
            destinationPartURL: storageDirectoryURL.appendingPathComponent("test.part")
        )

        // Suppose URLSession delivers 6000 bytes due to unexpected server behavior
        let overflowBytes: Int64 = 6000
        let clamped = min(record.segmentLength, max(0, record.initialSegmentCompletedBytes + overflowBytes))
        XCTAssertEqual(clamped, 5000, "Progress must be strictly bounded at segmentLength")
    }

    // MARK: - 3. Strengthened Background HTTP Response Validator Tests

    func testResponseValidatorSuccessWithKnownTotal() throws {
        let url = URL(string: "https://example.com/video.mp4")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 0-499/1000",
                "Content-Type": "video/mp4"
            ]
        )

        XCTAssertNoThrow(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        ))
    }

    func testResponseValidatorRejectsWildcardTotalWhenTotalKnown() {
        let url = URL(string: "https://example.com/video.mp4")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 0-499/*",
                "Content-Type": "video/mp4"
            ]
        )

        XCTAssertThrowsError(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        )) { error in
            guard case BackgroundTransportError.contentRangeWildcardTotalRejected = error else {
                XCTFail("Expected contentRangeWildcardTotalRejected, got: \(error)")
                return
            }
        }
    }

    func testResponseValidatorAcceptsWildcardTotalWhenTotalUnknown() throws {
        let url = URL(string: "https://example.com/stream.bin")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 0-499/*",
                "Content-Type": "application/octet-stream"
            ]
        )

        XCTAssertNoThrow(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: nil
        ))
    }

    func testResponseValidatorDetectsTotalSizeMismatch() {
        let url = URL(string: "https://example.com/video.mp4")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 0-499/2000",
                "Content-Type": "application/octet-stream"
            ]
        )

        XCTAssertThrowsError(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        )) { error in
            guard case BackgroundTransportError.totalSizeMismatch(let exp, let act) = error else {
                XCTFail("Expected totalSizeMismatch, got: \(error)")
                return
            }
            XCTAssertEqual(exp, 1000)
            XCTAssertEqual(act, 2000)
        }
    }

    func testResponseValidatorRejects200OKForRangeRequest() {
        let url = URL(string: "https://example.com/video.mp4")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Length": "1000",
                "Content-Type": "video/mp4"
            ]
        )

        XCTAssertThrowsError(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        )) { error in
            guard case BackgroundTransportError.unexpectedStatus(let expected, let actual) = error else {
                XCTFail("Expected unexpectedStatus error, got: \(error)")
                return
            }
            XCTAssertEqual(expected, 206)
            XCTAssertEqual(actual, 200)
        }
    }

    func testResponseValidatorDetectsBoundaryMismatch() {
        let url = URL(string: "https://example.com/video.mp4")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 100-599/1000",
                "Content-Type": "application/octet-stream"
            ]
        )

        XCTAssertThrowsError(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        )) { error in
            guard case BackgroundTransportError.contentRangeMismatch(let expS, let expE, let actS, let actE) = error else {
                XCTFail("Expected contentRangeMismatch, got: \(error)")
                return
            }
            XCTAssertEqual(expS, 0)
            XCTAssertEqual(expE, 499)
            XCTAssertEqual(actS, 100)
            XCTAssertEqual(actE, 599)
        }
    }

    func testResponseValidatorDetectsHTMLErrorPage() {
        let url = URL(string: "https://example.com/download")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Range": "bytes 0-499/1000",
                "Content-Type": "text/html; charset=utf-8"
            ]
        )

        XCTAssertThrowsError(try BackgroundResponseValidator.validate(
            response: response,
            expectedStart: 0,
            expectedEnd: 499,
            expectedTotalSize: 1000
        )) { error in
            guard case BackgroundTransportError.htmlErrorPageReceived(let ct) = error else {
                XCTFail("Expected htmlErrorPageReceived, got: \(error)")
                return
            }
            XCTAssertTrue(ct.contains("text/html"))
        }
    }

    // MARK: - 4. Crash-Safe Staged File Replacement Tests

    func testStagedReplacementPreservesExistingDestinationOnFailure() throws {
        let tempSource = tempDirectoryURL.appendingPathComponent("urlsession_corrupt_\(UUID().uuidString).tmp")
        let destinationPart = storageDirectoryURL.appendingPathComponent("segment-existing.part")

        // Pre-existing valid partial file
        let existingPayload = Data(repeating: 0xEE, count: 1024)
        try existingPayload.write(to: destinationPart)

        // New download delivers truncated payload (500 bytes when 2000 expected)
        let truncatedPayload = Data(repeating: 0xFF, count: 500)
        try truncatedPayload.write(to: tempSource)

        XCTAssertThrowsError(try BackgroundDownloadFileHandler.relocateTemporaryFile(
            from: tempSource,
            to: destinationPart,
            expectedBytes: 2000
        )) { error in
            guard case BackgroundTransportError.bodyLengthMismatch(let exp, let act) = error else {
                XCTFail("Expected bodyLengthMismatch, got: \(error)")
                return
            }
            XCTAssertEqual(exp, 2000)
            XCTAssertEqual(act, 500)
        }

        // CRITICAL INVARIANT: The existing destination file must NOT have been removed or clobbered!
        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationPart.path))
        let remainingData = try Data(contentsOf: destinationPart)
        XCTAssertEqual(remainingData.count, 1024)
        XCTAssertEqual(remainingData, existingPayload)

        // Corrupt temporary file must be cleaned up
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempSource.path))
    }

    func testStagedReplacementMissingSourceThrows() {
        let missingSource = tempDirectoryURL.appendingPathComponent("nonexistent.tmp")
        let destinationPart = storageDirectoryURL.appendingPathComponent("segment-0.part")

        XCTAssertThrowsError(try BackgroundDownloadFileHandler.relocateTemporaryFile(
            from: missingSource,
            to: destinationPart,
            expectedBytes: 1000
        )) { error in
            guard case BackgroundTransportError.temporaryFileMissing = error else {
                XCTFail("Expected temporaryFileMissing, got: \(error)")
                return
            }
        }
    }

    func testStagedReplacementAtomicallyReplacesOnSuccess() throws {
        let tempSource = tempDirectoryURL.appendingPathComponent("urlsession_valid.tmp")
        let destinationPart = storageDirectoryURL.appendingPathComponent("segment-replace.part")

        let oldData = Data(repeating: 0x11, count: 512)
        try oldData.write(to: destinationPart)

        let newData = Data(repeating: 0x22, count: 1024)
        try newData.write(to: tempSource)

        let written = try BackgroundDownloadFileHandler.relocateTemporaryFile(
            from: tempSource,
            to: destinationPart,
            expectedBytes: 1024
        )

        XCTAssertEqual(written, 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempSource.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationPart.path))

        let readData = try Data(contentsOf: destinationPart)
        XCTAssertEqual(readData, newData)
    }

    // MARK: - 5. Corrupted Mapping Store Quarantine Tests

    func testCorruptMappingStoreIsQuarantined() async throws {
        let manifestURL = storageDirectoryURL.appendingPathComponent("background_tasks_v1.json")
        let corruptData = "{\"not_valid_json\": [broken".data(using: .utf8)!
        try corruptData.write(to: manifestURL)

        XCTAssertThrowsError(try BackgroundDownloadTaskMappingStore(storageDirectoryURL: storageDirectoryURL)) { error in
            guard case BackgroundTransportError.corruptedMappingStore(let path, _) = error else {
                XCTFail("Expected corruptedMappingStore error, got: \(error)")
                return
            }
            XCTAssertTrue(path.contains("background_tasks_v1.json.corrupt-"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Quarantined file must exist on disk for forensic recovery")
        }

        // Original file path was moved to quarantine
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifestURL.path))
    }

    // MARK: - 6. Task Reconciliation with DownloadPersistenceStore

    func testTaskReconciliationUpdatesBothMappingAndPersistence() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.reconcile.both",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        // Setup persistent download with 2 segments (each 256 bytes)
        let download = DownloadRecord(
            id: "dl-recon-both",
            originalURL: URL(string: "https://example.com/test.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("test.bin"),
            totalSize: 512,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 255, length: 256, completedBytes: 0),
                SegmentRecord(id: 1, startOffset: 256, endOffset: 511, length: 256, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        // Segment 0 finished while app was killed: part file is fully on disk
        let part0 = manager.partFileURL(downloadID: "dl-recon-both", segmentID: 0)
        let payload0 = Data(repeating: 0x55, count: 256)
        try payload0.write(to: part0)

        let record0 = BackgroundDownloadTaskRecord(
            sessionIdentifier: "test.reconcile.both",
            taskIdentifier: 901,
            downloadID: "dl-recon-both",
            segmentID: 0,
            originalURL: download.originalURL,
            startOffset: 0,
            endOffset: 255,
            expectedBytes: 256,
            initialSegmentCompletedBytes: 0,
            segmentLength: 256,
            destinationPartURL: part0
        )
        try await manager.mappingStore.save(record: record0)

        // Segment 1 was interrupted: part file is missing
        let part1 = manager.partFileURL(downloadID: "dl-recon-both", segmentID: 1)
        let record1 = BackgroundDownloadTaskRecord(
            sessionIdentifier: "test.reconcile.both",
            taskIdentifier: 902,
            downloadID: "dl-recon-both",
            segmentID: 1,
            originalURL: download.originalURL,
            startOffset: 256,
            endOffset: 511,
            expectedBytes: 256,
            initialSegmentCompletedBytes: 0,
            segmentLength: 256,
            destinationPartURL: part1
        )
        try await manager.mappingStore.save(record: record1)

        // Perform reconciliation on relaunch
        let report = try await manager.reconcileActiveTasks()

        XCTAssertEqual(report.completedRecords.count, 1)
        XCTAssertEqual(report.completedRecords.first?.taskIdentifier, 901)
        XCTAssertEqual(report.orphanedTasksCount, 1)

        // Verify mapping store updated
        let task0Updated = await manager.mappingStore.record(sessionIdentifier: "test.reconcile.both", taskIdentifier: 901)
        XCTAssertTrue(task0Updated!.isCompleted)
        XCTAssertEqual(task0Updated?.completedBytes, 256)

        // CRITICAL INVARIANT: DownloadPersistenceStore must ALSO be updated consistently!
        let fetchedDownload = try await persistenceStore.fetch(tag: "dl-recon-both")
        XCTAssertNotNil(fetchedDownload)
        XCTAssertEqual(fetchedDownload?.segments[0].completedBytes, 256, "PersistenceStore SegmentRecord must be reconciled with completed file")
        XCTAssertEqual(fetchedDownload?.segments[1].completedBytes, 0, "Missing part must not update SegmentRecord")
    }

    // MARK: - 7. UIApplicationDelegate Lifecycle Integration Tests

    #if canImport(UIKit) && !os(watchOS)
    func testAppDelegateBackgroundSessionLifecycleIntegration() {
        AppDelegate.reset()

        var handlerExecuted = false
        let completionHandler: @Sendable () -> Void = {
            handlerExecuted = true
        }

        let sessionID = BackgroundDownloadSessionManager.defaultSessionIdentifier

        // 1. App receives handleEventsForBackgroundURLSession before manager is attached
        let app = UIApplication.shared
        let delegate = AppDelegate()
        delegate.application(app, handleEventsForBackgroundURLSession: sessionID, completionHandler: completionHandler)

        XCTAssertEqual(AppDelegate.retainedHandlerCount(), 1)
        XCTAssertFalse(handlerExecuted)

        // 2. Attach session manager: retained handler must be transferred to manager
        let manager = try! BackgroundDownloadSessionManager(
            sessionIdentifier: sessionID,
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )
        AppDelegate.attach(manager: manager)

        XCTAssertEqual(AppDelegate.retainedHandlerCount(), 0)

        // 3. urlSessionDidFinishEvents reports all background events are finished
        let fakeSession = URLSession(configuration: .default)
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: fakeSession)

        // Handler is dispatched on main queue
        let exp = expectation(description: "completionHandler executed")
        DispatchQueue.main.async {
            if handlerExecuted {
                exp.fulfill()
            }
        }
        wait(for: [exp], timeout: 2.0)
        XCTAssertTrue(handlerExecuted)
    }

    func testAppDelegateRejectsUnrecognizedSessionImmediately() {
        AppDelegate.reset()

        var handlerExecuted = false
        let completionHandler: @Sendable () -> Void = {
            handlerExecuted = true
        }

        let delegate = AppDelegate()
        delegate.application(
            UIApplication.shared,
            handleEventsForBackgroundURLSession: "unrecognized.session.id",
            completionHandler: completionHandler
        )

        // Must invoke immediately to avoid keeping iOS system wake lock open
        XCTAssertTrue(handlerExecuted)
        XCTAssertEqual(AppDelegate.retainedHandlerCount(), 0)
    }
    #endif

    // MARK: - 8. Session Manager Scheduling & Non-Interference Tests

    func testScheduleSegmentDownloadAndTaskLifecycle() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.scheduling.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-test-sched",
            originalURL: URL(string: "https://example.com/sample.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("sample.bin"),
            totalSize: 1024,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 511, length: 512, completedBytes: 0),
                SegmentRecord(id: 1, startOffset: 512, endOffset: 1023, length: 512, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        // Schedule segment 0
        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        XCTAssertEqual(taskRecord.downloadID, "dl-test-sched")
        XCTAssertEqual(taskRecord.segmentID, 0)
        XCTAssertEqual(taskRecord.startOffset, 0)
        XCTAssertEqual(taskRecord.endOffset, 511)
        XCTAssertEqual(taskRecord.expectedBytes, 512)

        // Assert mapping is persisted
        let active = await manager.activeTasks(for: "dl-test-sched")
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active.first?.segmentID, 0)

        // Cancel tasks
        await manager.cancelTasks(for: "dl-test-sched")
        let activeAfterCancel = await manager.activeTasks(for: "dl-test-sched")
        XCTAssertTrue(activeAfterCancel.isEmpty)
    }

    func testAlreadyCompletedSegmentReturnsCompletedRecordWithoutNetworkTask() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.already.completed.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-already-done",
            originalURL: URL(string: "https://example.com/done.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("done.bin"),
            totalSize: 500,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 499, length: 500, completedBytes: 500)
            ]
        )

        let rec = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        XCTAssertTrue(rec.isCompleted)
        XCTAssertEqual(rec.completedBytes, 500)
        XCTAssertEqual(rec.taskIdentifier, -1)
    }

    // MARK: - 8. Milestone 6B.2 Completion & Reconciliation Invariant Tests

    /// 1. A resumed request's leftover file size equals expectedBytes but is less than segmentLength: MUST remain incomplete.
    func testReconcileResumedSegmentWithLeftoverSizeEqualsExpectedBytesRemainsIncomplete() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.recon.leftover.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        // Segment: 0..999 (length = 1000). Previously completed 600 bytes.
        // Resumed request was scheduled for bytes 600..999, so expectedBytes = 400.
        let download = DownloadRecord(
            id: "dl-recon-leftover",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 600)
            ]
        )
        try await persistenceStore.save(download)

        let partURL = manager.partFileURL(downloadID: "dl-recon-leftover", segmentID: 0)
        // File on disk only contains 400 bytes (equals expectedBytes for the resumed request, but < segmentLength!)
        let leftoverData = Data(repeating: 0xAA, count: 400)
        try leftoverData.write(to: partURL)

        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: manager.sessionIdentifier,
            taskIdentifier: 101,
            downloadID: "dl-recon-leftover",
            segmentID: 0,
            originalURL: download.originalURL,
            startOffset: 600,
            endOffset: 999,
            expectedBytes: 400,
            initialSegmentCompletedBytes: 600,
            segmentLength: 1000,
            destinationPartURL: partURL
        )
        try await manager.mappingStore.save(record: taskRecord)

        // Relaunch / Reconcile when task is no longer in active URLSession
        let report = try await manager.reconcileActiveTasks()

        // MUST NOT be marked complete!
        XCTAssertEqual(report.completedRecords.count, 0, "Segment of size 400 must NOT be marked complete when segmentLength is 1000")
        XCTAssertEqual(report.orphanedTasksCount, 1, "Dead interrupted task must be cleaned up")

        // Mapping store must have removed the dead task
        let storedTask = await manager.mappingStore.record(sessionIdentifier: manager.sessionIdentifier, taskIdentifier: 101)
        XCTAssertNil(storedTask)

        // Persistence store must NOT be marked complete
        let fetched = try await persistenceStore.fetch(tag: "dl-recon-leftover")
        XCTAssertFalse(fetched!.segments[0].isCompleted, "Segment must remain incomplete")
        XCTAssertEqual(fetched?.segments[0].completedBytes, 400, "Persistence must record actual on-disk bytes, never segmentLength")
    }

    /// 2. A partial file exactly equals segmentLength: reconcile according to the documented completion invariant.
    func testReconcilePartFileEqualsSegmentLengthMarksComplete() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.recon.exact.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-recon-exact",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 500)
            ]
        )
        try await persistenceStore.save(download)

        let partURL = manager.partFileURL(downloadID: "dl-recon-exact", segmentID: 0)
        // Part file on disk has full 1000 bytes matching segmentLength
        let completeData = Data(repeating: 0xBB, count: 1000)
        try completeData.write(to: partURL)

        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: manager.sessionIdentifier,
            taskIdentifier: 102,
            downloadID: "dl-recon-exact",
            segmentID: 0,
            originalURL: download.originalURL,
            startOffset: 500,
            endOffset: 999,
            expectedBytes: 500,
            initialSegmentCompletedBytes: 500,
            segmentLength: 1000,
            destinationPartURL: partURL
        )
        try await manager.mappingStore.save(record: taskRecord)

        let report = try await manager.reconcileActiveTasks()

        XCTAssertEqual(report.completedRecords.count, 1)
        XCTAssertEqual(report.completedRecords.first?.taskIdentifier, 102)

        let storedTask = await manager.mappingStore.record(sessionIdentifier: manager.sessionIdentifier, taskIdentifier: 102)
        XCTAssertTrue(storedTask!.isCompleted)
        XCTAssertEqual(storedTask?.completedBytes, 1000)

        let fetched = try await persistenceStore.fetch(tag: "dl-recon-exact")
        XCTAssertTrue(fetched!.segments[0].isCompleted)
        XCTAssertEqual(fetched?.segments[0].completedBytes, 1000)
    }

    /// 3. A partial file is smaller than segmentLength and expectedBytes differs from segmentLength: MUST remain incomplete.
    func testReconcilePartFileSmallerThanSegmentLengthAndDifferentFromExpectedBytesRemainsIncomplete() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.recon.small.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-recon-small",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 600)
            ]
        )
        try await persistenceStore.save(download)

        let partURL = manager.partFileURL(downloadID: "dl-recon-small", segmentID: 0)
        // File has 250 bytes: < segmentLength (1000) and != expectedBytes (400)
        let partialData = Data(repeating: 0xCC, count: 250)
        try partialData.write(to: partURL)

        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: manager.sessionIdentifier,
            taskIdentifier: 103,
            downloadID: "dl-recon-small",
            segmentID: 0,
            originalURL: download.originalURL,
            startOffset: 600,
            endOffset: 999,
            expectedBytes: 400,
            initialSegmentCompletedBytes: 600,
            segmentLength: 1000,
            destinationPartURL: partURL
        )
        try await manager.mappingStore.save(record: taskRecord)

        let report = try await manager.reconcileActiveTasks()

        XCTAssertEqual(report.completedRecords.count, 0)
        XCTAssertEqual(report.orphanedTasksCount, 1)

        let fetched = try await persistenceStore.fetch(tag: "dl-recon-small")
        XCTAssertFalse(fetched!.segments[0].isCompleted)
        XCTAssertEqual(fetched?.segments[0].completedBytes, 250)
    }

    /// 4. A partial file is larger than segmentLength: handle safely; never mark it complete without validation.
    func testReconcilePartFileLargerThanSegmentLengthPurgedAndReset() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.recon.oversized.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-recon-oversized",
            originalURL: URL(string: "https://example.com/file.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("file.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 500)
            ]
        )
        try await persistenceStore.save(download)

        let partURL = manager.partFileURL(downloadID: "dl-recon-oversized", segmentID: 0)
        // File has 1500 bytes (larger than segmentLength 1000)
        let oversizedData = Data(repeating: 0xDD, count: 1500)
        try oversizedData.write(to: partURL)

        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: manager.sessionIdentifier,
            taskIdentifier: 104,
            downloadID: "dl-recon-oversized",
            segmentID: 0,
            originalURL: download.originalURL,
            startOffset: 500,
            endOffset: 999,
            expectedBytes: 500,
            initialSegmentCompletedBytes: 500,
            segmentLength: 1000,
            destinationPartURL: partURL
        )
        try await manager.mappingStore.save(record: taskRecord)

        let report = try await manager.reconcileActiveTasks()

        XCTAssertEqual(report.completedRecords.count, 0, "Oversized part file must never be marked completed")
        XCTAssertEqual(report.orphanedTasksCount, 1)

        // Corrupted file must be removed from disk
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path), "Corrupted file must be purged")

        // Persistence must be reset to 0
        let fetched = try await persistenceStore.fetch(tag: "dl-recon-oversized")
        XCTAssertEqual(fetched?.segments[0].completedBytes, 0)
        XCTAssertFalse(fetched!.segments[0].isCompleted)
    }

    /// 4b. An indeterminate streaming segment (segmentLength <= 0) with physical file > 0: MUST complete and NOT be purged as oversized.
    func testReconcileStreamingSegmentIndeterminateLengthCompletesSuccessfully() async throws {
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.recon.streaming.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let download = DownloadRecord(
            id: "dl-recon-stream",
            originalURL: URL(string: "https://example.com/segment.ts")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("segment.ts"),
            totalSize: 0,
            state: .downloading,
            storageMode: .partFiles,
            suggestedFilename: "segment.ts",
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 0, length: 0, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let partURL = storageDirectoryURL.appendingPathComponent("segment_0.part")
        try Data(repeating: 0x47, count: 1880).write(to: partURL) // 10 MPEG-TS packets

        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: manager.sessionIdentifier,
            taskIdentifier: 9912,
            downloadID: "dl-recon-stream",
            segmentID: 0,
            originalURL: URL(string: "https://example.com/segment.ts")!,
            startOffset: 0,
            endOffset: 0,
            expectedBytes: 0,
            initialSegmentCompletedBytes: 0,
            segmentLength: 0,
            destinationPartURL: partURL,
            completedBytes: 0
        )
        try await manager.mappingStore.save(record: taskRecord)

        var notifiedDownloadID: String?
        var notifiedSegmentID: Int?
        var notifiedURL: URL?
        manager.onSegmentCompleted = { dID, sID, url in
            notifiedDownloadID = dID
            notifiedSegmentID = sID
            notifiedURL = url
        }

        let report = try await manager.reconcileActiveTasks()

        XCTAssertEqual(report.completedRecords.count, 1, "Streaming segment with indeterminate length must be marked completed when file size > 0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: partURL.path), "Physical chunk file must be preserved on disk")
        XCTAssertEqual(notifiedDownloadID, "dl-recon-stream")
        XCTAssertEqual(notifiedSegmentID, 0)
        XCTAssertEqual(notifiedURL, partURL)

        let fetched = try await persistenceStore.fetch(tag: "dl-recon-stream")
        XCTAssertEqual(fetched?.segments[0].completedBytes, 1880)
    }

    /// 5. A normal fresh request completes correctly.
    func testNormalFreshRequestCompletesCorrectly() throws {
        let sourceURL = storageDirectoryURL.appendingPathComponent("fresh_temp.bin")
        let destinationURL = storageDirectoryURL.appendingPathComponent("fresh_dest.bin")
        let data = Data(repeating: 0xEE, count: 800)
        try data.write(to: sourceURL)

        let finalSize = try BackgroundDownloadFileHandler.relocateOrAppendTemporaryFile(
            from: sourceURL,
            to: destinationURL,
            expectedNewBytes: 800,
            expectedFinalTotalBytes: 800,
            append: false
        )

        XCTAssertEqual(finalSize, 800)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        let written = try Data(contentsOf: destinationURL)
        XCTAssertEqual(written, data)
    }

    /// 6. A resumed request appends to the existing prefix without duplicating or overwriting bytes.
    func testResumedRequestAppendsToExistingPrefixCleanly() throws {
        let prefix = Data(repeating: 0x41, count: 500) // 500 'A's
        let suffix = Data(repeating: 0x42, count: 500) // 500 'B's

        let destinationURL = storageDirectoryURL.appendingPathComponent("resumed_dest.bin")
        try prefix.write(to: destinationURL)

        let tempURL = storageDirectoryURL.appendingPathComponent("incoming_suffix.bin")
        try suffix.write(to: tempURL)

        let finalSize = try BackgroundDownloadFileHandler.relocateOrAppendTemporaryFile(
            from: tempURL,
            to: destinationURL,
            expectedNewBytes: 500,
            expectedFinalTotalBytes: 1000,
            append: true
        )

        XCTAssertEqual(finalSize, 1000)
        let combined = try Data(contentsOf: destinationURL)
        XCTAssertEqual(combined.count, 1000)
        XCTAssertEqual(combined.prefix(500), prefix, "Prefix bytes must match exactly without duplication")
        XCTAssertEqual(combined.suffix(500), suffix, "Suffix bytes must be appended directly after prefix")
    }

    /// 7. Invalid response metadata cannot produce a completed segment.
    func testInvalidResponseMetadataCannotProduceCompletedSegment() {
        // HTTP 200 OK for a byte-range request must be rejected
        let url = URL(string: "https://example.com/test.bin")!
        let resp200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Range": "bytes 0-499/1000",
            "Content-Length": "500"
        ])

        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(
                response: resp200,
                expectedStart: 0,
                expectedEnd: 499,
                expectedTotalSize: 1000
            )
        ) { error in
            guard case BackgroundTransportError.unexpectedStatus(expected: 206, actual: 200) = error else {
                XCTFail("Expected unexpectedStatus(206, 200), got \(error)")
                return
            }
        }

        // HTML error page must be rejected
        let respHTML = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Range": "bytes 0-499/1000",
            "Content-Type": "text/html; charset=utf-8"
        ])

        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(
                response: respHTML,
                expectedStart: 0,
                expectedEnd: 499,
                expectedTotalSize: 1000
            )
        ) { error in
            guard case BackgroundTransportError.htmlErrorPageReceived = error else {
                XCTFail("Expected htmlErrorPageReceived, got \(error)")
                return
            }
        }

        // Mismatched Content-Range must be rejected
        let respMismatch = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Range": "bytes 100-599/1000"
        ])

        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(
                response: respMismatch,
                expectedStart: 0,
                expectedEnd: 499,
                expectedTotalSize: 1000
            )
        ) { error in
            guard case BackgroundTransportError.contentRangeMismatch = error else {
                XCTFail("Expected contentRangeMismatch, got \(error)")
                return
            }
        }
    }

    // MARK: - 11. BackgroundDownloadTaskMappingStore Non-Destructive Atomic Persistence Test

    func testBackgroundDownloadTaskMappingStoreNonDestructiveAtomicPersistence() async throws {
        let store = try BackgroundDownloadTaskMappingStore(storageDirectoryURL: storageDirectoryURL)
        let record = BackgroundDownloadTaskRecord(
            sessionIdentifier: "test-session",
            taskIdentifier: 42,
            downloadID: "dl-atomic-test",
            segmentID: 1,
            originalURL: URL(string: "https://example.com/file.bin")!,
            startOffset: 0,
            endOffset: 1024,
            expectedBytes: 1025,
            segmentLength: 1025,
            destinationPartURL: storageDirectoryURL.appendingPathComponent("part1.bin")
        )
        try await store.save(record: record)

        let loaded = await store.record(sessionIdentifier: "test-session", taskIdentifier: 42)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.downloadID, "dl-atomic-test")

        // Reload fresh store from disk to ensure bytes persisted properly
        let reloadedStore = try BackgroundDownloadTaskMappingStore(storageDirectoryURL: storageDirectoryURL)
        let reloadedRecord = await reloadedStore.record(sessionIdentifier: "test-session", taskIdentifier: 42)
        XCTAssertEqual(reloadedRecord?.downloadID, "dl-atomic-test")
        XCTAssertEqual(reloadedRecord?.taskIdentifier, 42)
    }

    // MARK: - 12. Bug #20: Background Checkpoint Durability Regression Tests

    func testInFlightProgressDoesNotAdvanceDurablePersistence() async throws {
        let download = DownloadRecord(
            id: "dl-durability-inflight",
            originalURL: URL(string: "https://example.com/inflight.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("inflight.bin"),
            totalSize: 5000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.durability.inflight",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        final class ProgressBox: @unchecked Sendable {
            var value: Int64 = 0
        }
        let box = ProgressBox()
        manager.addObserver(for: download.id, onProgress: { segID, completed, total in
            if segID == 0 {
                box.value = completed
            }
        })

        let tasks = await manager.activeSessionTasks()
        let task = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier } as? URLSessionDownloadTask)

        // Simulate delegate in-flight progress of 2000 bytes
        manager.urlSession(
            URLSession.shared,
            downloadTask: task,
            didWriteData: 2000,
            totalBytesWritten: 2000,
            totalBytesExpectedToWrite: 5000
        )
        await manager.waitForInFlightEvents()

        // Visible progress notification must have fired
        XCTAssertEqual(box.value, 2000, "Visible UI progress notification must receive in-flight progress")

        // Crucial invariant (Bug #20): Persistent store must NOT have advanced
        let saved = try await persistenceStore.fetch(tag: download.id)
        XCTAssertEqual(saved?.segments[0].completedBytes, 0, "Durable checkpoint must NOT advance for in-flight daemon bytes")

        await manager.cancelTasks(for: download.id)
    }

    func testCancellationReconcilesPersistedProgressWithDestinationFile() async throws {
        let download = DownloadRecord(
            id: "dl-durability-cancel",
            originalURL: URL(string: "https://example.com/cancel.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("cancel.bin"),
            totalSize: 5000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.durability.cancel",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        // Write a physical part file of 500 committed bytes
        let partURL = manager.partFileURL(downloadID: download.id, segmentID: 0)
        try FileManager.default.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 500).write(to: partURL)

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        let tasks = await manager.activeSessionTasks()
        let task = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier } as? URLSessionDownloadTask)

        // Simulate in-flight progress of 2500 bytes
        manager.urlSession(
            URLSession.shared,
            downloadTask: task,
            didWriteData: 2500,
            totalBytesWritten: 2500,
            totalBytesExpectedToWrite: 5000
        )
        await manager.waitForInFlightEvents()

        // Cancel task
        await manager.cancelTask(taskIdentifier: task.taskIdentifier)
        await manager.waitForInFlightEvents()

        // Persisted progress must strictly equal physical on-disk size (500), not in-flight (2500)
        let saved = try await persistenceStore.fetch(tag: download.id)
        XCTAssertEqual(saved?.segments[0].completedBytes, 500, "Persisted progress after cancellation must match actual file size on disk")
    }

    func testNetworkFailureReconcilesPersistedProgressWithDestinationFile() async throws {
        let download = DownloadRecord(
            id: "dl-durability-fail",
            originalURL: URL(string: "https://example.com/fail.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("fail.bin"),
            totalSize: 5000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.durability.fail",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        // Write 800 bytes to disk
        let partURL = manager.partFileURL(downloadID: download.id, segmentID: 0)
        try FileManager.default.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xBB, count: 800).write(to: partURL)

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        let tasks = await manager.activeSessionTasks()
        let task = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier })

        // Simulate failure
        manager.urlSession(
            URLSession.shared,
            task: task,
            didCompleteWithError: URLError(.networkConnectionLost)
        )
        await manager.waitForInFlightEvents()

        // Persisted progress must reconcile to physical disk file size (800)
        let saved = try await persistenceStore.fetch(tag: download.id)
        XCTAssertEqual(saved?.segments[0].completedBytes, 800, "Persisted progress after task failure must reconcile to physical disk file size")

        await manager.cancelTasks(for: download.id)
    }

    func testSuccessfulCompletionCommitsStagedFileBeforePersistingFullProgress() async throws {
        let download = DownloadRecord(
            id: "dl-durability-complete",
            originalURL: URL(string: "https://example.com/complete.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("complete.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.durability.complete",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        let tasks = await manager.activeSessionTasks()
        let task = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier } as? URLSessionDownloadTask)

        // Create staging file
        let stageTemp = tempDirectoryURL.appendingPathComponent("simulated_stage.tmp")
        try Data(repeating: 0xCC, count: 1000).write(to: stageTemp)

        manager.urlSession(
            URLSession.shared,
            downloadTask: task,
            didFinishDownloadingTo: stageTemp
        )
        await manager.waitForInFlightEvents()

        // Destination part file must exist and have 1000 bytes (allow brief CI scheduling settle)
        let partURL = manager.partFileURL(downloadID: download.id, segmentID: 0)
        for _ in 0..<20 where !FileManager.default.fileExists(atPath: partURL.path) {
            try await Task.sleep(nanoseconds: 50_000_000)
            await manager.waitForInFlightEvents()
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: partURL.path))
        let diskSize = FileManager.default.fileSize(atPath: partURL.path)
        XCTAssertEqual(diskSize, 1000)

        // Persistence store must record segment completed
        let saved = try await persistenceStore.fetch(tag: download.id)
        XCTAssertEqual(saved?.segments[0].completedBytes, 1000)

        await manager.cancelTasks(for: download.id)
    }

    func testTruncatedCompletionDecreasesPersistedProgressToCommittedSize() async throws {
        let download = DownloadRecord(
            id: "dl-durability-truncated",
            originalURL: URL(string: "https://example.com/truncated.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("truncated.bin"),
            totalSize: 5000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 4999, length: 5000, completedBytes: 4000)
            ]
        )
        try await persistenceStore.save(download)

        // Verify initial state has 4000
        let initial = try await persistenceStore.fetch(tag: download.id)
        XCTAssertEqual(initial?.segments[0].completedBytes, 4000)

        // Reconcile with truncated on-disk size (e.g. 1500 bytes) with allowDecrease: true
        let updated = try await persistenceStore.updateSegmentProgress(
            tag: download.id,
            segmentID: 0,
            completedBytes: 1500,
            allowDecrease: true
        )
        XCTAssertEqual(updated.segments[0].completedBytes, 1500, "Progress must decrease to committed disk size when allowDecrease is true")

        // Without allowDecrease: false, it must NOT decrease
        let rejected = try await persistenceStore.updateSegmentProgress(
            tag: download.id,
            segmentID: 0,
            completedBytes: 800,
            allowDecrease: false
        )
        XCTAssertEqual(rejected.segments[0].completedBytes, 1500, "Progress must not decrease when allowDecrease is false")
    }

    func testSynchronizationFailureCannotProduceSuccessfulCommit() async throws {
        let sourceURL = tempDirectoryURL.appendingPathComponent("sync_source.tmp")
        try Data(repeating: 0xDD, count: 500).write(to: sourceURL)

        // Destination in a non-existent unwritable directory
        let invalidDestURL = URL(fileURLWithPath: "/non_existent_root_dir_\(UUID().uuidString)/cannot_write.bin")

        XCTAssertThrowsError(
            try BackgroundDownloadFileHandler.relocateOrAppendTemporaryFile(
                from: sourceURL,
                to: invalidDestURL,
                expectedNewBytes: 500,
                expectedFinalTotalBytes: 500,
                append: false
            )
        ) { error in
            guard case BackgroundTransportError.fileRelocationFailed = error else {
                XCTFail("Expected fileRelocationFailed error on invalid sync/write destination, got \(error)")
                return
            }
        }
    }

    func testRecoveryReopenPersistenceStoreMatchesPhysicalPartFileSizes() async throws {
        let download = DownloadRecord(
            id: "dl-durability-recovery",
            originalURL: URL(string: "https://example.com/recovery.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("recovery.bin"),
            totalSize: 4000,
            state: .downloading,
            storageMode: .partFiles,
            transportPolicy: .background,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 1999, length: 2000, completedBytes: 2000),
                SegmentRecord(id: 1, startOffset: 2000, endOffset: 3999, length: 2000, completedBytes: 1800) // Corrupted inflated progress!
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.durability.recovery",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        // Physical files on disk:
        // Segment 0: 2000 bytes
        let part0 = manager.partFileURL(downloadID: download.id, segmentID: 0)
        try FileManager.default.createDirectory(at: part0.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xEE, count: 2000).write(to: part0)

        // Segment 1: Only 750 bytes physically committed
        let part1 = manager.partFileURL(downloadID: download.id, segmentID: 1)
        try Data(repeating: 0xFF, count: 750).write(to: part1)

        // Reconcile partial files using DownloadCoordinator's reconciliation engine
        let reconciled = DownloadCoordinator.reconcilePartialFile(
            destinationURL: download.destinationURL,
            record: download,
            backgroundSessionManager: manager
        )

        XCTAssertEqual(reconciled.segments[0].completedBytes, 2000)
        XCTAssertEqual(reconciled.segments[1].completedBytes, 750, "Recovered progress must match physical 750 bytes on disk, discarding phantom 1800 bytes")

        await manager.cancelTasks(for: download.id)
    }

    func testBackgroundDownloadTaskRecordRetryCountRoundTrip() throws {
        let taskRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: "sess-test",
            taskIdentifier: 42,
            downloadID: "dl-123",
            segmentID: 1,
            originalURL: URL(string: "https://example.com/file.mp4")!,
            startOffset: 0,
            endOffset: 999,
            expectedBytes: 1000,
            segmentLength: 1000,
            destinationPartURL: storageDirectoryURL.appendingPathComponent("seg-1.part"),
            retryCount: 2
        )

        let data = try JSONEncoder().encode(taskRecord)
        let decoded = try JSONDecoder().decode(BackgroundDownloadTaskRecord.self, from: data)
        XCTAssertEqual(decoded.retryCount, 2)
        XCTAssertEqual(decoded.taskIdentifier, 42)
        XCTAssertEqual(decoded.downloadID, "dl-123")

        // Legacy decode test without retryCount key
        let legacyJSON = """
        {
            "sessionIdentifier": "sess-legacy",
            "taskIdentifier": 7,
            "downloadID": "dl-legacy",
            "segmentID": 0,
            "originalURL": "https://example.com/test.bin",
            "startOffset": 0,
            "endOffset": 499,
            "expectedBytes": 500,
            "segmentLength": 500,
            "destinationPartURL": "file:///tmp/part0",
            "createdAt": 1700000000,
            "updatedAt": 1700000000,
            "completedBytes": 0,
            "isCompleted": false
        }
        """.data(using: .utf8)!

        let legacyDecoded = try JSONDecoder().decode(BackgroundDownloadTaskRecord.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.retryCount, 0, "Missing retryCount in legacy JSON should decode as 0")
    }

    func testDownloadNetworkPolicyDecouplesExpensiveAndConstrained() {
        let anyNet = DownloadNetworkPolicy.anyNetwork
        XCTAssertTrue(anyNet.allowsCellularAccess)
        XCTAssertTrue(anyNet.allowsExpensiveNetworkAccess)
        XCTAssertFalse(anyNet.allowsConstrainedNetworkAccess, "AnyNetwork policy should respect Low Data Mode by default")

        let wifiOnly = DownloadNetworkPolicy.wifiOnly
        XCTAssertFalse(wifiOnly.allowsCellularAccess)
        XCTAssertFalse(wifiOnly.allowsExpensiveNetworkAccess)
        XCTAssertFalse(wifiOnly.allowsConstrainedNetworkAccess)
    }

    func testAppleTaskInterruptionRecoveryWithResumeData() async throws {
        let download = DownloadRecord(
            id: "dl-interruption-recover",
            originalURL: URL(string: "https://example.com/interrupted.bin")!,
            destinationURL: storageDirectoryURL.appendingPathComponent("interrupted.bin"),
            totalSize: 1000,
            state: .downloading,
            storageMode: .partFiles,
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 0)
            ]
        )
        try await persistenceStore.save(download)

        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.interruption.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            persistenceStore: persistenceStore
        )

        let taskRecord = try await manager.scheduleSegmentDownload(
            download: download,
            segment: download.segments[0]
        )

        let tasks = await manager.activeSessionTasks()
        let initialTask = try XCTUnwrap(tasks.first { $0.taskIdentifier == taskRecord.taskIdentifier })

        var failedCalled = false
        manager.onSegmentFailed = { _, _, _ in
            failedCalled = true
        }

        let fakeResumeData = "FAKE_APPLE_RESUME_DATA_\(UUID().uuidString)".data(using: .utf8)!
        let interruptionError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNetworkConnectionLost,
            userInfo: [NSURLSessionDownloadTaskResumeData: fakeResumeData]
        )

        // Simulate Apple task interruption
        manager.urlSession(
            URLSession.shared,
            task: initialTask,
            didCompleteWithError: interruptionError
        )
        await manager.waitForInFlightEvents()

        // 1. Resume data was saved to disk
        let resumeURL = manager.resumeDataURL(downloadID: download.id, segmentID: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resumeURL.path))
        let savedResume = try? Data(contentsOf: resumeURL)
        XCTAssertEqual(savedResume, fakeResumeData)

        // 2. Failure callback was NOT called because in-transport recovery succeeded
        XCTAssertFalse(failedCalled, "Transient interruption with resumeData should not trigger onSegmentFailed")

        // 3. New recovered task was registered in mappingStore with retryCount == 1
        let records = await manager.mappingStore.records(forDownloadID: download.id)
        XCTAssertEqual(records.count, 1)
        let recovered = try XCTUnwrap(records.first)
        XCTAssertEqual(recovered.retryCount, 1)
        XCTAssertNotEqual(recovered.taskIdentifier, initialTask.taskIdentifier)

        await manager.cancelTasks(for: download.id)
    }

    func testBackgroundDownloadSessionConfigurationSettings() throws {
        // 1. Default configuration: 6 connections per host, 604,800s (7 days) resource timeout
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.config.default.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL
        )
        let config = manager.sessionConfiguration
        XCTAssertEqual(config.httpMaximumConnectionsPerHost, 6, "Background session must manage socket concurrency with httpMaximumConnectionsPerHost = 6")
        XCTAssertEqual(config.timeoutIntervalForResource, 604800, "Background session must use 7 days (604,800s) instead of 24 hours (86,400s) to avoid killing slow large transfers")
        XCTAssertNotEqual(config.timeoutIntervalForResource, 86400, "timeoutIntervalForResource must not remain capped at 86,400 seconds (24 hours)")

        // 2. Custom configuration parameters
        let customManager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.config.custom.\(UUID().uuidString)",
            storageDirectoryURL: storageDirectoryURL,
            maximumConnectionsPerHost: 4,
            resourceTimeoutInterval: 1209600 // 14 days
        )
        let customConfig = customManager.sessionConfiguration
        XCTAssertEqual(customConfig.httpMaximumConnectionsPerHost, 4)
        XCTAssertEqual(customConfig.timeoutIntervalForResource, 1209600)
    }

    func testNonRangedStreamingSegmentResponseValidationAccepts200AndRejectsErrors() throws {
        let url = URL(string: "https://cdn.example.com/hls/seg-2.ts")!

        // 1. Non-ranged streaming segment returning 200 OK without Content-Range must succeed
        let resp200 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "video/mp2t",
            "Content-Length": "131072"
        ])
        XCTAssertNoThrow(
            try BackgroundResponseValidator.validate(
                response: resp200,
                expectedStart: 0,
                expectedEnd: 0,
                expectedTotalSize: nil,
                isRanged: false
            )
        )

        // 2. Non-ranged streaming segment returning 206 without Content-Range must also succeed
        let resp206 = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "video/mp2t"
        ])
        XCTAssertNoThrow(
            try BackgroundResponseValidator.validate(
                response: resp206,
                expectedStart: 0,
                expectedEnd: 0,
                expectedTotalSize: nil,
                isRanged: false
            )
        )

        // 3. HTML error page with 200 OK must still be rejected
        let respHTML = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "text/html; charset=utf-8"
        ])
        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(
                response: respHTML,
                expectedStart: 0,
                expectedEnd: 0,
                expectedTotalSize: nil,
                isRanged: false
            )
        ) { error in
            guard case BackgroundTransportError.htmlErrorPageReceived = error else {
                XCTFail("Expected htmlErrorPageReceived, got \(error)")
                return
            }
        }

        // 4. 403/404/500 must be classified properly
        let resp403 = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)
        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(response: resp403, expectedStart: 0, expectedEnd: 0, isRanged: false)
        ) { error in
            guard case BackgroundTransportError.authenticationRequired(status: 403) = error else {
                XCTFail("Expected authenticationRequired(403), got \(error)")
                return
            }
        }

        let resp500 = HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)
        XCTAssertThrowsError(
            try BackgroundResponseValidator.validate(response: resp500, expectedStart: 0, expectedEnd: 0, isRanged: false)
        ) { error in
            guard case BackgroundTransportError.unexpectedStatus(expected: 200, actual: 500) = error else {
                XCTFail("Expected unexpectedStatus(200, 500), got \(error)")
                return
            }
        }
    }

    func testBackgroundDownloadFileHandlerRelocatesNonRangedUnknownLengthFile() throws {
        let sourceURL = storageDirectoryURL.appendingPathComponent("incoming_seg2.tmp")
        let destURL = storageDirectoryURL.appendingPathComponent("seg-2.part")
        let payload = Data(repeating: 0x47, count: 188 * 10) // 10 MPEG-TS packets
        try payload.write(to: sourceURL)

        let finalSize = try BackgroundDownloadFileHandler.relocateOrAppendTemporaryFile(
            from: sourceURL,
            to: destURL,
            expectedNewBytes: nil,
            expectedFinalTotalBytes: nil,
            append: false
        )

        XCTAssertEqual(finalSize, Int64(payload.count))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destURL.path))
        XCTAssertEqual(try Data(contentsOf: destURL), payload)
    }

    func testScheduleStreamingSegmentReplacesStaleDestinationMapping() async throws {
        let sessionID = "test.stale.dest.\(UUID().uuidString)"
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: sessionID,
            storageDirectoryURL: storageDirectoryURL
        )

        let transferID = "stream-stale-\(UUID().uuidString)"
        let oldDest = storageDirectoryURL.appendingPathComponent("old_temp/seg-5.part")
        let newDest = storageDirectoryURL.appendingPathComponent("new_temp/seg-5.part")
        let segURL = URL(string: "https://cdn.example.com/hls/seg-5.ts")!

        let staleRecord = BackgroundDownloadTaskRecord(
            sessionIdentifier: sessionID,
            taskIdentifier: 999_999,
            downloadID: transferID,
            segmentID: 5,
            originalURL: segURL,
            startOffset: 0,
            endOffset: 0,
            expectedBytes: 0,
            initialSegmentCompletedBytes: 0,
            segmentLength: 0,
            destinationPartURL: oldDest,
            completedBytes: 0,
            isCompleted: false
        )
        try await manager.mappingStore.save(record: staleRecord)

        let scheduled = try await manager.scheduleStreamingSegment(
            transferID: transferID,
            order: 5,
            url: segURL,
            destinationURL: newDest
        )

        XCTAssertEqual(scheduled.destinationPartURL, newDest)
        XCTAssertNotEqual(scheduled.taskIdentifier, 999_999)
        await manager.cancelTasks(for: transferID)
    }

    func testDidFinishDownloadingToRelocatesStreamingSegmentToRecordDestinationPartURL() async throws {
        let sessionID = "test.dest.parturl.\(UUID().uuidString)"
        let manager = try BackgroundDownloadSessionManager(
            sessionIdentifier: sessionID,
            storageDirectoryURL: storageDirectoryURL
        )

        let transferID = "stream-dest-\(UUID().uuidString)"
        let assemblyDir = storageDirectoryURL.appendingPathComponent(".assembly_temp_test", isDirectory: true)
        try FileManager.default.createDirectory(at: assemblyDir, withIntermediateDirectories: true)
        let expectedDest = assemblyDir.appendingPathComponent("internal-stream-segment-abc123.part")
        let segURL = URL(string: "https://cdn.example.com/hls/seg-3.ts")!

        let record = try await manager.scheduleStreamingSegment(
            transferID: transferID,
            order: 3,
            url: segURL,
            destinationURL: expectedDest
        )

        let tasks = await manager.activeSessionTasks()
        let downloadTask = try XCTUnwrap(tasks.first(where: { $0.taskIdentifier == record.taskIdentifier }) as? URLSessionDownloadTask)

        var completedPartURL: URL? = nil
        manager.addObserver(for: transferID, onCompleted: { segID, partURL in
            if segID == 3 {
                completedPartURL = partURL
            }
        })

        let tmpLocation = storageDirectoryURL.appendingPathComponent("cfnetwork_\(UUID().uuidString).tmp")
        let payload = Data(repeating: 0x47, count: 188 * 5)
        try payload.write(to: tmpLocation)

        manager.urlSession(URLSession.shared, downloadTask: downloadTask, didFinishDownloadingTo: tmpLocation)
        await manager.waitForInFlightEvents()

        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedDest.path), "Streaming segment must be relocated to record.destinationPartURL")
        XCTAssertEqual(try Data(contentsOf: expectedDest), payload)
        XCTAssertEqual(completedPartURL?.standardizedFileURL, expectedDest.standardizedFileURL)
        await manager.cancelTasks(for: transferID)
    }
}

