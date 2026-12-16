import XCTest
import Foundation
@testable import DownloadEngineKit

final class DownloadRecoveryTests: XCTestCase {
    private var session: URLSession!
    private var tempDirectory: URL!
    private var persistenceStore: DownloadPersistenceStore!
    private var coordinator: DownloadCoordinator!

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LID_Recovery_Tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

        let storeDir = tempDirectory.appendingPathComponent("Store", isDirectory: true)
        persistenceStore = try DownloadPersistenceStore(storageDirectoryURL: storeDir)
        coordinator = try DownloadCoordinator(session: session, persistenceStore: persistenceStore)
    }

    override func tearDown() async throws {
        await coordinator?.cancelAll()
        session?.invalidateAndCancel()
        MockURLProtocol.reset()
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        session = nil
        coordinator = nil
        persistenceStore = nil
        try await super.tearDown()
    }

    // MARK: - 1. DownloadIdentityVerifier Tests

    func testIdentityVerifierCompatibleMatch() {
        let verifier = DownloadIdentityVerifier()
        let destination = tempDirectory.appendingPathComponent("sample.mp4")

        let record = DownloadRecord(
            id: "id_compat",
            originalURL: URL(string: "https://example.com/video.mp4?token=old123")!,
            resolvedURL: URL(string: "https://example.com/video.mp4?token=old123")!,
            destinationURL: destination,
            totalSize: 5_000_000,
            state: .failed(reason: "HTTP 403"),
            storageMode: .directSeek,
            eTag: "\"etag-v1\"",
            lastModified: "Mon, 16 Nov 2026 12:00:00 GMT",
            headers: [:],
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 2_499_999, length: 2_500_000, completedBytes: 2_500_000),
                SegmentRecord(id: 1, startOffset: 2_500_000, endOffset: 4_999_999, length: 2_500_000, completedBytes: 0)
            ]
        )

        let probe = DownloadIdentityVerifier.ProbeMetadata(
            finalURL: URL(string: "https://example.com/video.mp4?token=new456")!,
            totalSize: 5_000_000,
            eTag: "W/\"etag-v1\"",
            lastModified: "Mon, 16 Nov 2026 12:00:00 GMT",
            supportsRange: true,
            mimeType: "video/mp4",
            statusCode: 200,
            isRedirected: false,
            canResume: true
        )

        let outcome = verifier.verify(record: record, probe: probe)
        XCTAssertTrue(outcome.isCompatible)
        if case .compatible(let reasons) = outcome {
            XCTAssertTrue(reasons.contains { $0.contains("Exact file size match") })
            XCTAssertTrue(reasons.contains { $0.contains("ETag validator match") })
        } else {
            XCTFail("Expected compatible outcome")
        }
    }

    func testIdentityVerifierSizeMismatchIncompatible() {
        let verifier = DownloadIdentityVerifier()
        let destination = tempDirectory.appendingPathComponent("sample.mp4")

        let record = DownloadRecord(
            id: "id_size_mismatch",
            originalURL: URL(string: "https://example.com/video.mp4")!,
            resolvedURL: URL(string: "https://example.com/video.mp4")!,
            destinationURL: destination,
            totalSize: 5_000_000,
            state: .failed(reason: "interrupted"),
            storageMode: .directSeek,
            headers: [:],
            segments: []
        )

        let probe = DownloadIdentityVerifier.ProbeMetadata(
            finalURL: URL(string: "https://example.com/video_different.mp4")!,
            totalSize: 7_500_000,
            eTag: nil,
            lastModified: nil,
            supportsRange: true,
            mimeType: "video/mp4",
            statusCode: 200,
            isRedirected: false,
            canResume: true
        )

        let outcome = verifier.verify(record: record, probe: probe)
        XCTAssertTrue(outcome.isIncompatible)
        if case .incompatible(let reason) = outcome {
            XCTAssertTrue(reason.contains("File size mismatch"))
        } else {
            XCTFail("Expected incompatible outcome")
        }
    }

    func testIdentityVerifierETagMismatchIncompatible() {
        let verifier = DownloadIdentityVerifier()
        let destination = tempDirectory.appendingPathComponent("sample.mp4")

        let record = DownloadRecord(
            id: "id_etag_mismatch",
            originalURL: URL(string: "https://example.com/video.mp4")!,
            resolvedURL: URL(string: "https://example.com/video.mp4")!,
            destinationURL: destination,
            totalSize: 5_000_000,
            state: .failed(reason: "interrupted"),
            storageMode: .directSeek,
            eTag: "\"version-1\"",
            headers: [:],
            segments: []
        )

        let probe = DownloadIdentityVerifier.ProbeMetadata(
            finalURL: URL(string: "https://example.com/video.mp4")!,
            totalSize: 5_000_000,
            eTag: "\"version-2\"",
            lastModified: nil,
            supportsRange: true,
            mimeType: "video/mp4",
            statusCode: 200,
            isRedirected: false,
            canResume: true
        )

        let outcome = verifier.verify(record: record, probe: probe)
        XCTAssertTrue(outcome.isIncompatible)
        if case .incompatible(let reason) = outcome {
            XCTAssertTrue(reason.contains("ETag mismatch"))
        } else {
            XCTFail("Expected incompatible outcome")
        }
    }

    func testIdentityVerifierNoRangesRequiresRestart() {
        let verifier = DownloadIdentityVerifier()
        let destination = tempDirectory.appendingPathComponent("sample.mp4")

        let record = DownloadRecord(
            id: "id_no_ranges",
            originalURL: URL(string: "https://example.com/video.mp4")!,
            resolvedURL: URL(string: "https://example.com/video.mp4")!,
            destinationURL: destination,
            totalSize: 5_000_000,
            state: .failed(reason: "timeout"),
            storageMode: .directSeek,
            headers: [:],
            segments: [
                SegmentRecord(id: 0, startOffset: 0, endOffset: 2_499_999, length: 2_500_000, completedBytes: 1_000_000)
            ]
        )

        let probe = DownloadIdentityVerifier.ProbeMetadata(
            finalURL: URL(string: "https://example.com/video.mp4")!,
            totalSize: 5_000_000,
            eTag: nil,
            lastModified: nil,
            supportsRange: false,
            mimeType: "video/mp4",
            statusCode: 200,
            isRedirected: false,
            canResume: false
        )

        let outcome = verifier.verify(record: record, probe: probe)
        XCTAssertTrue(outcome.isRequiresRestart)
        if case .requiresRestart(let reason) = outcome {
            XCTAssertTrue(reason.contains("does not support HTTP Range"))
        } else {
            XCTFail("Expected requiresRestart outcome")
        }
    }

    // MARK: - 2. BrowserDownloadMatcher Tests

    func testBrowserDownloadMatcherExactURL() {
        let matcher = BrowserDownloadMatcher()
        let url = URL(string: "https://cdn.example.com/movies/video.mp4")!
        let resource = WebpageResource(
            id: "res_exact",
            url: url,
            title: "Sample Video",
            suggestedFilename: "video.mp4",
            resourceType: .video,
            mimeType: "video/mp4"
        )

        let transfer = UnifiedTransfer(
            id: "t_exact",
            name: "video.mp4",
            type: .http,
            state: .failed(reason: "HTTP 403"),
            completedBytes: 10_000,
            totalBytes: 50_000,
            progressFraction: 0.2,
            downloadSpeedBytesPerSecond: 0,
            uploadSpeedBytesPerSecond: 0,
            destinationURL: tempDirectory.appendingPathComponent("video.mp4"),
            source: url.absoluteString,
            createdAt: Date(),
            failureReason: "HTTP 403"
        )

        let match = matcher.match(resource: resource, transfers: [transfer])
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.transferID, "t_exact")
        XCTAssertEqual(match?.statusDot, .failed)
        XCTAssertEqual(match?.confidence, .exactURL)
    }

    func testBrowserDownloadMatcherNormalizedSignedURL() {
        let matcher = BrowserDownloadMatcher()
        let oldURL = URL(string: "https://cdn.example.com/video.mp4?token=exp111&sig=abc")!
        let newURL = URL(string: "https://cdn.example.com/video.mp4?token=exp222&sig=def")!

        let resource = WebpageResource(
            id: "res_signed",
            url: newURL,
            title: "Video",
            suggestedFilename: "video.mp4",
            resourceType: .video,
            mimeType: "video/mp4"
        )

        let transfer = UnifiedTransfer(
            id: "t_signed",
            name: "video.mp4",
            type: .http,
            state: .downloading,
            completedBytes: 25_000,
            totalBytes: 50_000,
            progressFraction: 0.5,
            downloadSpeedBytesPerSecond: 1024,
            uploadSpeedBytesPerSecond: 0,
            destinationURL: tempDirectory.appendingPathComponent("video.mp4"),
            source: oldURL.absoluteString,
            createdAt: Date(),
            failureReason: nil
        )

        let match = matcher.match(resource: resource, transfers: [transfer])
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.transferID, "t_signed")
        XCTAssertEqual(match?.statusDot, .downloading)
        XCTAssertEqual(match?.confidence, .normalizedURL)
    }

    func testBrowserDownloadMatcherPreservesContentQueryParamsAndRejectsGenericFilenameFalsePositives() {
        let matcher = BrowserDownloadMatcher()

        // 1. Content-identifying query parameters (v, t, h) must NOT be stripped
        let urlA = URL(string: "https://video.example.com/watch?v=alpha123&t=10&h=abc")!
        let urlB = URL(string: "https://video.example.com/watch?v=beta456&t=10&h=abc")!
        XCTAssertFalse(matcher.areNormalizedURLsEqual(urlA, urlB))

        // 2. Duplicate query parameters must NOT be collapsed
        let dupA = URL(string: "https://cdn.example.com/file.mp4?tag=a&tag=b")!
        let dupB = URL(string: "https://cdn.example.com/file.mp4?tag=b")!
        XCTAssertFalse(matcher.areNormalizedURLsEqual(dupA, dupB))

        // 3. Case-insensitive Key-Pair-Id is stripped
        let kpA = URL(string: "https://cdn.example.com/movie.mp4?key-pair-id=APKAI1&Signature=sig1")!
        let kpB = URL(string: "https://cdn.example.com/movie.mp4?Key-Pair-Id=APKAI2&signature=sig2")!
        XCTAssertTrue(matcher.areNormalizedURLsEqual(kpA, kpB))

        // 4. Generic filename ("video.mp4") at a different path must NOT falsely match
        let existingGeneric = UnifiedTransfer(
            id: "t_generic",
            name: "video.mp4",
            type: .http,
            state: .completed,
            completedBytes: 1_000,
            totalBytes: 1_000,
            destinationURL: tempDirectory.appendingPathComponent("video.mp4"),
            source: "https://cdn.example.com/a/video.mp4"
        )
        let otherGeneric = WebpageResource(
            id: "res_generic_other",
            url: URL(string: "https://cdn.example.com/b/video.mp4")!,
            title: "Video",
            suggestedFilename: "video.mp4",
            resourceType: .video,
            mimeType: "video/mp4"
        )
        XCTAssertNil(matcher.match(resource: otherGeneric, transfers: [existingGeneric]))

        // 5. Same non-generic filename with mismatched known sizes must NOT match
        let existingMovie = UnifiedTransfer(
            id: "t_movie",
            name: "documentary.mp4",
            type: .http,
            state: .completed,
            completedBytes: 10_000,
            totalBytes: 10_000,
            destinationURL: tempDirectory.appendingPathComponent("documentary.mp4"),
            source: "https://cdn.example.com/v1/documentary.mp4"
        )
        let differentSizeMovie = WebpageResource(
            id: "res_movie_diff_size",
            url: URL(string: "https://cdn.example.com/v2/documentary.mp4")!,
            title: "Documentary",
            suggestedFilename: "documentary.mp4",
            resourceType: .video,
            mimeType: "video/mp4",
            estimatedSize: 25_000
        )
        XCTAssertNil(matcher.match(resource: differentSizeMovie, transfers: [existingMovie]))
    }

    func testBrowserDownloadMatcherHLSRenditionSafety() {
        let matcher = BrowserDownloadMatcher()

        // Existing transfer is 480p
        let transfer480p = UnifiedTransfer(
            id: "t_480p",
            name: "stream-480p.mp4",
            type: .hls,
            state: .failed(reason: "HTTP 403"),
            completedBytes: 100,
            totalBytes: 200,
            progressFraction: 0.5,
            downloadSpeedBytesPerSecond: 0,
            uploadSpeedBytesPerSecond: 0,
            destinationURL: tempDirectory.appendingPathComponent("stream-480p.mp4"),
            source: "https://stream.example.com/master.m3u8?token=old",
            createdAt: Date(),
            failureReason: "HTTP 403"
        )

        // Captured resource 1: 1080p variant
        let resource1080p = WebpageResource(
            id: "res_1080p",
            url: URL(string: "https://stream.example.com/variant_1080p.m3u8?token=new")!,
            title: "stream 1080p",
            suggestedFilename: "stream-1080p.mp4",
            resourceType: .video,
            mimeType: "application/x-mpegurl",
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumHeight: 1080)
        )

        // Captured resource 2: 480p variant
        let resource480p = WebpageResource(
            id: "res_480p",
            url: URL(string: "https://stream.example.com/variant_480p.m3u8?token=new")!,
            title: "stream 480p",
            suggestedFilename: "stream-480p.mp4",
            resourceType: .video,
            mimeType: "application/x-mpegurl",
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumHeight: 480)
        )

        // 1080p should NOT match 480p transfer!
        let match1080 = matcher.match(resource: resource1080p, transfers: [transfer480p])
        XCTAssertNil(match1080, "1080p must not match existing 480p transfer")

        // 480p MUST match 480p transfer!
        let match480 = matcher.match(resource: resource480p, transfers: [transfer480p])
        XCTAssertNotNil(match480)
        XCTAssertEqual(match480?.transferID, "t_480p")
        XCTAssertEqual(match480?.statusDot, .failed)

        // Exact master URL shared across bitrate variants: only the failed 1.0-Mbps variant should get the red dot
        let masterURL = URL(string: "https://goplay.su/stream/stream_we.m3u8?d=abc")!
        let failed1Mbps = UnifiedTransfer(
            id: "t_1mbps",
            name: "Natural_High-1.0-Mbps.mp4",
            type: .hls,
            state: .failed(reason: "Malformed"),
            completedBytes: 0,
            totalBytes: 0,
            progressFraction: 0,
            downloadSpeedBytesPerSecond: 0,
            uploadSpeedBytesPerSecond: 0,
            destinationURL: tempDirectory.appendingPathComponent("Natural_High-1.0-Mbps.mp4"),
            source: masterURL.absoluteString,
            createdAt: Date(),
            failureReason: "Malformed"
        )
        let res1Mbps = WebpageResource(
            id: "res_1mbps",
            url: masterURL,
            title: "HLS 1.0 Mbps",
            suggestedFilename: "Natural_High-1.0-Mbps.mp4",
            resourceType: .video,
            mimeType: "application/vnd.apple.mpegurl",
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumBandwidth: 1_000_000)
        )
        let res2Mbps = WebpageResource(
            id: "res_2mbps",
            url: masterURL,
            title: "HLS 2.0 Mbps",
            suggestedFilename: "Natural_High-2.0-Mbps.mp4",
            resourceType: .video,
            mimeType: "application/vnd.apple.mpegurl",
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumBandwidth: 2_000_000)
        )
        XCTAssertEqual(matcher.match(resource: res1Mbps, transfers: [failed1Mbps])?.statusDot, .failed)
        XCTAssertNil(matcher.match(resource: res2Mbps, transfers: [failed1Mbps]))
    }

    func testBrowserDownloadMatcherStatusDotVariations() {
        let matcher = BrowserDownloadMatcher()

        func makeTransfer(id: String, state: UnifiedTransferState) -> UnifiedTransfer {
            UnifiedTransfer(
                id: id,
                name: "\(id).mp4",
                type: .http,
                state: state,
                completedBytes: 10,
                totalBytes: 20,
                progressFraction: 0.5,
                downloadSpeedBytesPerSecond: 0,
                uploadSpeedBytesPerSecond: 0,
                destinationURL: tempDirectory.appendingPathComponent("\(id).mp4"),
                source: "https://cdn.example.com/\(id).mp4",
                createdAt: Date(),
                failureReason: nil
            )
        }

        let downloading = makeTransfer(id: "down", state: .downloading)
        let paused = makeTransfer(id: "pause", state: .paused)
        let completed = makeTransfer(id: "comp", state: .completed)
        let failed = makeTransfer(id: "fail", state: .failed(reason: "err"))

        let allTransfers = [downloading, paused, completed, failed]

        let resDown = WebpageResource(id: "1", url: URL(string: "https://cdn.example.com/down.mp4")!, title: "", suggestedFilename: "down.mp4", resourceType: .video)
        let resPause = WebpageResource(id: "2", url: URL(string: "https://cdn.example.com/pause.mp4")!, title: "", suggestedFilename: "pause.mp4", resourceType: .video)
        let resComp = WebpageResource(id: "3", url: URL(string: "https://cdn.example.com/comp.mp4")!, title: "", suggestedFilename: "comp.mp4", resourceType: .video)
        let resFail = WebpageResource(id: "4", url: URL(string: "https://cdn.example.com/fail.mp4")!, title: "", suggestedFilename: "fail.mp4", resourceType: .video)
        let resNew = WebpageResource(id: "5", url: URL(string: "https://cdn.example.com/unrelated.mp4")!, title: "", suggestedFilename: "unrelated.mp4", resourceType: .video)

        XCTAssertEqual(matcher.match(resource: resDown, transfers: allTransfers)?.statusDot, .downloading)
        XCTAssertEqual(matcher.match(resource: resPause, transfers: allTransfers)?.statusDot, .paused)
        XCTAssertEqual(matcher.match(resource: resComp, transfers: allTransfers)?.statusDot, .completed)
        XCTAssertEqual(matcher.match(resource: resFail, transfers: allTransfers)?.statusDot, .failed)
        XCTAssertNil(matcher.match(resource: resNew, transfers: allTransfers))
    }

    // MARK: - 3. DownloadLinkRefresher Tests

    func testDownloadLinkRefresherSuccessPreservesSegments() async throws {
        let destination = tempDirectory.appendingPathComponent("refresh_target.mp4")
        let oldURL = URL(string: "https://media.example.com/video.mp4?sig=expired")!
        let newURL = URL(string: "https://media.example.com/video.mp4?sig=fresh")!

        let seg0 = SegmentRecord(id: 0, startOffset: 0, endOffset: 499, length: 500, completedBytes: 500)
        let seg1 = SegmentRecord(id: 1, startOffset: 500, endOffset: 999, length: 500, completedBytes: 0)

        let initialRecord = DownloadRecord(
            id: "target_id",
            originalURL: oldURL,
            resolvedURL: oldURL,
            destinationURL: destination,
            totalSize: 1000,
            state: .failed(reason: "HTTP 403"),
            storageMode: .directSeek,
            eTag: "\"v1\"",
            headers: ["Referer": "https://media.example.com/player"],
            segments: [seg0, seg1]
        )
        try await persistenceStore.save(initialRecord)

        // Mock probe response for fresh URL
        MockURLProtocol.setHandler(for: newURL) { req in
            let resp = HTTPURLResponse(
                url: newURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "1000",
                    "Accept-Ranges": "bytes",
                    "ETag": "\"v1\"",
                    "Content-Type": "video/mp4"
                ]
            )!
            return (resp, Data(repeating: 0x41, count: 1000))
        }

        let refresher = DownloadLinkRefresher(session: session, persistenceStore: persistenceStore)
        let (updated, outcome) = try await refresher.refresh(
            id: "target_id",
            newURL: newURL,
            newHeaders: ["Referer": "https://media.example.com/player", "Cookie": "sid=123"]
        )

        XCTAssertTrue(outcome.isCompatible)
        XCTAssertEqual(updated.originalURL, newURL)
        XCTAssertEqual(updated.resolvedURL, newURL)
        XCTAssertEqual(updated.segments.count, 2)
        XCTAssertEqual(updated.segments[0].completedBytes, 500, "Compatible completed segment bytes must be preserved")
        XCTAssertEqual(updated.segments[1].completedBytes, 0)
        XCTAssertEqual(updated.securedHeaders["Cookie"], "sid=123")
        XCTAssertNil(updated.headers["Cookie"], "Sensitive cookie must not be stored in plain text headers")
    }

    func testDownloadLinkRefresherSameOriginUpdatesCredentialsWithoutLeakage() async throws {
        KeychainManager.shared.resetFallbackStore()

        let destination = tempDirectory.appendingPathComponent("same_origin_target.mp4")
        let oldURL = URL(string: "https://media.example.com/video.mp4?token=expired")!
        let newURL = URL(string: "https://media.example.com/video.mp4?token=refreshed")!

        let seg0 = SegmentRecord(id: 0, startOffset: 0, endOffset: 499, length: 500, completedBytes: 500)
        let initialRecord = DownloadRecord(
            id: "same_origin_dl_id",
            originalURL: oldURL,
            resolvedURL: oldURL,
            destinationURL: destination,
            totalSize: 1000,
            state: .failed(reason: "HTTP 401"),
            storageMode: .directSeek,
            eTag: "\"etag-v1\"",
            headers: [
                "Authorization": "Bearer old_secret_token",
                "Cookie": "sess=old_cookie",
                "User-Agent": "EngineTest/1.0"
            ],
            segments: [seg0]
        )
        try await persistenceStore.save(initialRecord)

        // Ensure initial secured headers have old credentials and plaintext headers do not
        XCTAssertEqual(initialRecord.securedHeaders["Authorization"], "Bearer old_secret_token")
        XCTAssertNil(initialRecord.headers["Authorization"])
        XCTAssertNil(initialRecord.headers["Cookie"])

        var capturedProbeAuth: String?
        var capturedProbeCookie: String?

        MockURLProtocol.setHandler(for: newURL) { req in
            capturedProbeAuth = req.value(forHTTPHeaderField: "Authorization")
            capturedProbeCookie = req.value(forHTTPHeaderField: "Cookie")
            let resp = HTTPURLResponse(
                url: newURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "1000",
                    "Accept-Ranges": "bytes",
                    "ETag": "\"etag-v1\"",
                    "Content-Type": "video/mp4"
                ]
            )!
            return (resp, Data(repeating: 0x42, count: 1000))
        }

        let refresher = DownloadLinkRefresher(session: session, persistenceStore: persistenceStore)
        let (updated, outcome) = try await refresher.refresh(
            id: "same_origin_dl_id",
            newURL: newURL,
            newHeaders: [
                "Authorization": "Bearer new_refreshed_token",
                "Cookie": "sess=new_refreshed_cookie",
                "Proxy-Authorization": "Basic new_proxy"
            ]
        )

        XCTAssertTrue(outcome.isCompatible)
        // Verify probe received the new refreshed credentials
        XCTAssertEqual(capturedProbeAuth, "Bearer new_refreshed_token")
        XCTAssertEqual(capturedProbeCookie, "sess=new_refreshed_cookie")

        // Verify securedHeaders returns the new credentials (NOT the old ones)
        XCTAssertEqual(updated.securedHeaders["Authorization"], "Bearer new_refreshed_token")
        XCTAssertEqual(updated.securedHeaders["Cookie"], "sess=new_refreshed_cookie")
        XCTAssertEqual(updated.securedHeaders["Proxy-Authorization"], "Basic new_proxy")
        XCTAssertEqual(updated.securedHeaders["User-Agent"], "EngineTest/1.0")

        // Verify raw in-memory headers contain zero sensitive credentials
        XCTAssertNil(updated.headers["Authorization"])
        XCTAssertNil(updated.headers["authorization"])
        XCTAssertNil(updated.headers["Cookie"])
        XCTAssertNil(updated.headers["cookie"])
        XCTAssertNil(updated.headers["Proxy-Authorization"])
        XCTAssertNil(updated.headers["proxy-authorization"])

        // Verify persisted record on disk contains zero plaintext credentials in JSON
        let diskRecord = try await persistenceStore.fetch(tag: "same_origin_dl_id")
        XCTAssertNotNil(diskRecord)
        XCTAssertNil(diskRecord?.headers["Authorization"])
        XCTAssertNil(diskRecord?.headers["Cookie"])
        XCTAssertNil(diskRecord?.headers["Proxy-Authorization"])
        XCTAssertEqual(diskRecord?.securedHeaders["Authorization"], "Bearer new_refreshed_token")
        XCTAssertEqual(diskRecord?.securedHeaders["Cookie"], "sess=new_refreshed_cookie")
    }

    func testDownloadLinkRefresherRejectsIncompatibleFileWithoutWiping() async throws {
        let destination = tempDirectory.appendingPathComponent("target_incompat.mp4")
        let oldURL = URL(string: "https://media.example.com/file1.mp4")!
        let newURL = URL(string: "https://media.example.com/file2.mp4")!

        let seg0 = SegmentRecord(id: 0, startOffset: 0, endOffset: 499, length: 500, completedBytes: 500)
        let initialRecord = DownloadRecord(
            id: "id_incompat",
            originalURL: oldURL,
            resolvedURL: oldURL,
            destinationURL: destination,
            totalSize: 1000,
            state: .failed(reason: "HTTP 404"),
            storageMode: .directSeek,
            headers: [:],
            segments: [seg0]
        )
        try await persistenceStore.save(initialRecord)

        // Probe returns different size (2000 instead of 1000)
        MockURLProtocol.setHandler(for: newURL) { req in
            let resp = HTTPURLResponse(
                url: newURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "2000",
                    "Accept-Ranges": "bytes",
                    "Content-Type": "video/mp4"
                ]
            )!
            return (resp, Data(repeating: 0x42, count: 2000))
        }

        let refresher = DownloadLinkRefresher(session: session, persistenceStore: persistenceStore)

        do {
            _ = try await refresher.refresh(id: "id_incompat", newURL: newURL)
            XCTFail("Must reject incompatible resource with different size")
        } catch let err as DownloadRecoveryError {
            if case .incompatibleResource(let reason) = err {
                XCTAssertTrue(reason.contains("File size mismatch"))
            } else {
                XCTFail("Expected incompatibleResource error")
            }
        }

        // Verify that existing record in store was NOT modified or wiped
        let preserved = try await persistenceStore.fetch(tag: "id_incompat")
        XCTAssertEqual(preserved?.originalURL, oldURL)
        XCTAssertEqual(preserved?.segments.first?.completedBytes, 500, "Old progress must remain untouched upon rejection")
    }

    // MARK: - 4. HLSRecoveryCoordinator Tests

    func testHLSRecoveryCoordinatorReconcilesCompletedSegments() async throws {
        let hlsStoreDir = tempDirectory.appendingPathComponent("HLSStore", isDirectory: true)
        let hlsStore = try HLSPersistenceStore(storageDirectoryURL: hlsStoreDir)

        let segmentDir = tempDirectory.appendingPathComponent("HLSSegments", isDirectory: true)
        try FileManager.default.createDirectory(at: segmentDir, withIntermediateDirectories: true)

        let outputURL = tempDirectory.appendingPathComponent("video-480p.mp4")

        // Create mock completed segment files on disk: 0.part and 1.part
        try Data("seg0".utf8).write(to: segmentDir.appendingPathComponent("0.part"))
        try Data("seg1".utf8).write(to: segmentDir.appendingPathComponent("1.part"))

        let initialRecord = HLSTransferRecord(
            id: "hls_target",
            manifestURL: URL(string: "https://stream.example.com/variant-480p.m3u8?token=old")!,
            outputFilename: "video-480p.mp4",
            outputDestinationURL: outputURL,
            segmentDirectoryURL: segmentDir,
            totalSegments: 4,
            completedSegmentOrders: [0, 1],
            state: .failed,
            assemblyState: .notStarted
        )
        try await hlsStore.save(initialRecord)

        let coordinator = HLSRecoveryCoordinator(hlsPersistenceStore: hlsStore, streamingOrchestrator: nil)
        let freshManifestURL = URL(string: "https://stream.example.com/variant-480p.m3u8?token=fresh")!

        let updated = try await coordinator.recoverHLS(
            id: "hls_target",
            newManifestURL: freshManifestURL,
            expectedResolutionHeight: 480
        )

        XCTAssertEqual(updated.manifestURL, freshManifestURL)
        XCTAssertEqual(updated.completedSegmentOrders, [0, 1], "Completed segments on disk must be preserved")
        XCTAssertEqual(updated.totalSegments, 4)

        // Negative test: attempt to recover 480p transfer with 1080p requested
        do {
            _ = try await coordinator.recoverHLS(
                id: "hls_target",
                newManifestURL: freshManifestURL,
                expectedResolutionHeight: 1080
            )
            XCTFail("Must reject incompatible resolution rendition")
        } catch let err as DownloadRecoveryError {
            if case .incompatibleResource(let reason) = err {
                XCTAssertTrue(reason.contains("Selected quality (1080p) does not match"))
            } else {
                XCTFail("Expected incompatibleResource error")
            }
        }
    }

    // MARK: - 5. Cross-Origin and Protocol Downgrade Credential Sanitization

    func testDownloadLinkRefresherStripsCredentialsOnCrossOriginOrDowngrade() async throws {
        KeychainManager.shared.resetFallbackStore()

        let destination = tempDirectory.appendingPathComponent("downgrade_target.mp4")
        let httpsURL = URL(string: "https://secure.example.com/video.mp4")!
        let httpDowngradeURL = URL(string: "http://secure.example.com/video.mp4")!
        let crossOriginURL = URL(string: "https://other.example.com/video.mp4")!
        let portMismatchURL = URL(string: "https://secure.example.com:8443/video.mp4")!

        let seg = SegmentRecord(id: 0, startOffset: 0, endOffset: 999, length: 1000, completedBytes: 500)
        let record = DownloadRecord(
            id: "id_cred_strip",
            originalURL: httpsURL,
            resolvedURL: httpsURL,
            destinationURL: destination,
            totalSize: 1000,
            state: .failed(reason: "HTTP 403"),
            storageMode: .directSeek,
            headers: [
                "Cookie": "sess=old_secret",
                "Authorization": "Bearer old_token",
                "Proxy-Authorization": "Basic old_proxy",
                "User-Agent": "SafeClient/1.0"
            ],
            segments: [seg]
        )
        try await persistenceStore.save(record)

        // Mock response for probe
        let probeHandler: (URLRequest) -> (HTTPURLResponse, Data) = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "1000",
                    "Accept-Ranges": "bytes",
                    "Content-Type": "video/mp4"
                ]
            )!
            return (resp, Data(repeating: 0x55, count: 1000))
        }
        MockURLProtocol.setHandler(for: httpDowngradeURL, handler: probeHandler)
        MockURLProtocol.setHandler(for: crossOriginURL, handler: probeHandler)
        MockURLProtocol.setHandler(for: portMismatchURL, handler: probeHandler)

        let refresher = DownloadLinkRefresher(session: session, persistenceStore: persistenceStore)

        // Case 1: HTTPS -> HTTP Downgrade
        let (updatedDowngrade, _) = try await refresher.refresh(
            id: "id_cred_strip",
            newURL: httpDowngradeURL,
            newHeaders: [
                "Authorization": "Bearer new_leak",
                "Cookie": "new_cookie=123",
                "Proxy-Authorization": "Basic new_proxy",
                "User-Agent": "SafeClient/2.0"
            ]
        )

        XCTAssertEqual(updatedDowngrade.securedHeaders["User-Agent"], "SafeClient/2.0")
        XCTAssertNil(updatedDowngrade.securedHeaders["Authorization"], "Authorization must be stripped on HTTPS->HTTP downgrade")
        XCTAssertNil(updatedDowngrade.securedHeaders["Cookie"], "Cookie must be stripped on HTTPS->HTTP downgrade")
        XCTAssertNil(updatedDowngrade.securedHeaders["Proxy-Authorization"], "Proxy-Authorization must be stripped on HTTPS->HTTP downgrade")
        XCTAssertNil(KeychainManager.shared.getGenericSecret(key: "authorization", account: "download:id_cred_strip"))

        // Reset record with credentials
        var r2 = record
        r2.updateHeaders([
            "Cookie": "sess=old_secret2",
            "Authorization": "Bearer old_token2",
            "Proxy-Authorization": "Basic old_proxy2",
            "User-Agent": "SafeClient/1.0"
        ])
        try await persistenceStore.save(r2)

        // Case 2: Cross Origin Host
        let (updatedCrossHost, _) = try await refresher.refresh(
            id: "id_cred_strip",
            newURL: crossOriginURL,
            newHeaders: [
                "Authorization": "Bearer foreign_leak",
                "Cookie": "foreign_cookie=456",
                "Proxy-Authorization": "Basic foreign_proxy"
            ]
        )
        XCTAssertNil(updatedCrossHost.securedHeaders["Authorization"], "Authorization must be stripped on cross-origin refresh")
        XCTAssertNil(updatedCrossHost.securedHeaders["Cookie"], "Cookie must be stripped on cross-origin refresh")
        XCTAssertNil(updatedCrossHost.securedHeaders["Proxy-Authorization"], "Proxy-Authorization must be stripped on cross-origin refresh")

        // Reset record with credentials
        var r3 = record
        r3.updateHeaders([
            "Cookie": "sess=old_secret3",
            "Authorization": "Bearer old_token3",
            "Proxy-Authorization": "Basic old_proxy3"
        ])
        try await persistenceStore.save(r3)

        // Case 3: Port Mismatch
        let (updatedPortMismatch, _) = try await refresher.refresh(
            id: "id_cred_strip",
            newURL: portMismatchURL
        )
        XCTAssertNil(updatedPortMismatch.securedHeaders["Authorization"], "Authorization must be stripped on port change")
        XCTAssertNil(updatedPortMismatch.securedHeaders["Cookie"], "Cookie must be stripped on port change")
        XCTAssertNil(updatedPortMismatch.securedHeaders["Proxy-Authorization"], "Proxy-Authorization must be stripped on port change")
    }

    func testDownloadRecoveryManagerUpdateDownloadLinkDoesNotReintroduceCredentials() async throws {
        KeychainManager.shared.resetFallbackStore()

        let oldURL = URL(string: "https://media.example.com/video.mp4")!
        let crossURL = URL(string: "https://untrusted.example.com/video.mp4")!
        let dest = tempDirectory.appendingPathComponent("recovery_cred_test.mp4")

        let qm = try DownloadQueueManager(coordinator: coordinator, persistenceStore: persistenceStore)
        let engine = DownloadEngine(queueManager: qm, coordinator: coordinator, persistenceStore: persistenceStore)

        let initialRecord = DownloadRecord(
            id: "recov_t1",
            originalURL: oldURL,
            destinationURL: dest,
            totalSize: 1000,
            state: .failed(reason: "HTTP 403"),
            headers: ["Authorization": "Bearer original_secret"]
        )
        try await persistenceStore.save(initialRecord)

        let req = DownloadRequest(
            id: "recov_t1",
            url: oldURL,
            destinationURL: dest,
            headers: ["Authorization": "Bearer original_secret"]
        )
        try await qm.add(req)

        MockURLProtocol.setHandler(for: crossURL) { req in
            let resp = HTTPURLResponse(
                url: crossURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "1000",
                    "Accept-Ranges": "bytes",
                    "Content-Type": "video/mp4"
                ]
            )!
            return (resp, Data(repeating: 0x44, count: 1000))
        }

        let recoveryManager = await DownloadRecoveryManager(
            engine: engine,
            persistenceStore: persistenceStore,
            session: session
        )

        // User supplies new headers to updateDownloadLink with credentials, but to a cross-origin host
        try await recoveryManager.updateDownloadLink(
            transferID: "recov_t1",
            newURLText: crossURL.absoluteString,
            newHeaders: [
                "Authorization": "Bearer leaked_to_cross_origin",
                "Cookie": "leaked_cookie=123",
                "Proxy-Authorization": "Basic leaked_proxy",
                "User-Agent": "CustomSafeAgent"
            ],
            forceRestartIfNonResumable: false
        )

        let item = await qm.item(for: "recov_t1")
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.request.url, crossURL)
        XCTAssertEqual(item?.request.headers["User-Agent"], "CustomSafeAgent")
        XCTAssertNil(item?.request.headers["Authorization"], "Cross-origin refresh must not reintroduce Authorization into queue item")
        XCTAssertNil(item?.request.headers["Cookie"], "Cross-origin refresh must not reintroduce Cookie into queue item")
        XCTAssertNil(item?.request.headers["Proxy-Authorization"], "Cross-origin refresh must not reintroduce Proxy-Authorization into queue item")
    }
}
