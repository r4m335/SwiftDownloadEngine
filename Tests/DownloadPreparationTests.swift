import XCTest
@testable import DownloadEngineKit

final class DownloadPreparationTests: XCTestCase {

    // MARK: - Size Estimates

    func testSizeEstimateDistinguishesExactEstimatedAndUnknown() {
        let exact = DownloadSizeEstimate.exact(1_048_576)
        XCTAssertTrue(exact.isExact)
        XCTAssertEqual(exact.bytes, 1_048_576)
        XCTAssertFalse(exact.displayText.contains("est."))

        let estimated = DownloadSizeEstimate.estimated(2_097_152)
        XCTAssertFalse(estimated.isExact)
        XCTAssertEqual(estimated.bytes, 2_097_152)
        XCTAssertTrue(estimated.displayText.contains("est."))
        XCTAssertTrue(estimated.displayText.hasPrefix("~"))

        let unknown = DownloadSizeEstimate.unknown
        XCTAssertFalse(unknown.isExact)
        XCTAssertNil(unknown.bytes)
        XCTAssertEqual(unknown.displayText, "Size unknown")
    }

    // MARK: - Mode & Execution Engine Routing

    func testPreparationModeRoutesToExpectedEngine() {
        XCTAssertEqual(DownloadPreparationRequest(mode: .newHTTP).executionEngine, .http)
        XCTAssertEqual(DownloadPreparationRequest(mode: .browserHandoff).executionEngine, .http)
        XCTAssertEqual(DownloadPreparationRequest(mode: .hls).executionEngine, .streamingHLS)
        XCTAssertEqual(DownloadPreparationRequest(mode: .dash).executionEngine, .streamingDASH)
    }

    func testQualitySelectorOnlyShownWithMultipleRepresentations() {
        let single = DownloadPreparationRequest(
            mode: .media,
            qualityOptions: [DownloadPreparationQualityOption(id: "720p", label: "720p")]
        )
        XCTAssertFalse(single.showsQualitySelector)

        let multiple = DownloadPreparationRequest(
            mode: .hls,
            qualityOptions: [
                DownloadPreparationQualityOption(id: "720p", label: "720p"),
                DownloadPreparationQualityOption(id: "1080p", label: "1080p")
            ]
        )
        XCTAssertTrue(multiple.showsQualitySelector)
        XCTAssertEqual(multiple.selectedQualityID, "720p")
    }

    // MARK: - Conservative Duplicate Matching

    func testDuplicateMatcherPreservesSignedQueryParameters() {
        let urlA = URL(string: "https://cdn.example.com/video.mp4?token=AAA&expires=100")!
        let urlB = URL(string: "https://cdn.example.com/video.mp4?token=BBB&expires=200")!
        let urlAWithFragment = URL(string: "HTTPS://CDN.EXAMPLE.COM/video.mp4?token=AAA&expires=100#t=10")!

        XCTAssertEqual(
            DownloadPreparationMatcher.canonicalComparisonKey(for: urlA),
            DownloadPreparationMatcher.canonicalComparisonKey(for: urlAWithFragment)
        )
        XCTAssertNotEqual(
            DownloadPreparationMatcher.canonicalComparisonKey(for: urlA),
            DownloadPreparationMatcher.canonicalComparisonKey(for: urlB),
            "Distinct signed URLs must never collide as duplicates"
        )
    }

    func testDuplicateMatcherMapsExistingTransferStates() {
        let url = URL(string: "https://example.com/movie.mp4?sig=xyz")!
        let transfer = UnifiedTransfer(
            id: "t-1",
            name: "movie.mp4",
            type: .http,
            state: .downloading,
            completedBytes: 640,
            totalBytes: 1_000,
            progressFraction: 0.64,
            destinationURL: URL(fileURLWithPath: "/tmp/movie.mp4"),
            source: url.absoluteString
        )

        let match = DownloadPreparationMatcher.match(url: url, existingTransfers: [transfer])
        XCTAssertEqual(match?.transferID, "t-1")
        XCTAssertEqual(match?.status, .downloading)
        XCTAssertEqual(match?.progressPercent, 64)

        let differentSigned = URL(string: "https://example.com/movie.mp4?sig=different")!
        XCTAssertNil(DownloadPreparationMatcher.match(url: differentSigned, existingTransfers: [transfer]))
    }

    // MARK: - Contextual Preview Router

    func testPreviewRouterSelectsExpectedRouteForEachContentType() {
        let imageReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/photo.png")!,
            detectedExtension: "png"
        )
        if case .image = DownloadPreviewRouter.route(for: imageReq) { } else {
            XCTFail("Expected image preview route")
        }

        let pdfReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/report.pdf")!,
            mimeType: "application/pdf"
        )
        if case .pdf = DownloadPreviewRouter.route(for: pdfReq) { } else {
            XCTFail("Expected PDF preview route")
        }

        let audioReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/song.mp3")!,
            detectedExtension: "mp3"
        )
        if case .audio = DownloadPreviewRouter.route(for: audioReq) { } else {
            XCTFail("Expected audio preview route")
        }

        let videoReq = DownloadPreparationRequest(
            mode: .media,
            sourceURL: URL(string: "https://example.com/clip.mp4")!,
            detectedExtension: "mp4"
        )
        if case .video = DownloadPreviewRouter.route(for: videoReq) { } else {
            XCTFail("Expected video preview route")
        }

        let hlsReq = DownloadPreparationRequest(
            mode: .hls,
            sourceURL: URL(string: "https://example.com/master.m3u8")!
        )
        if case .hls = DownloadPreviewRouter.route(for: hlsReq) { } else {
            XCTFail("Expected HLS preview route")
        }

        let dashReq = DownloadPreparationRequest(
            mode: .dash,
            sourceURL: URL(string: "https://example.com/manifest.mpd")!
        )
        if case .dash = DownloadPreviewRouter.route(for: dashReq) { } else {
            XCTFail("Expected DASH preview route")
        }

        let localZipReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(fileURLWithPath: "/tmp/archive.zip"),
            detectedExtension: "zip"
        )
        if case .archive = DownloadPreviewRouter.route(for: localZipReq) { } else {
            XCTFail("Expected archive preview route for local file")
        }

        let remoteZipReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/archive.zip")!,
            detectedExtension: "zip"
        )
        let remoteZipRoute = DownloadPreviewRouter.route(for: remoteZipReq)
        XCTAssertFalse(remoteZipRoute.isAvailable)
        XCTAssertEqual(remoteZipRoute.unavailableReason, "Download the archive to inspect its contents.")

        let docReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/notes.docx")!,
            detectedExtension: "docx"
        )
        if case .document = DownloadPreviewRouter.route(for: docReq) { } else {
            XCTFail("Expected document preview route")
        }

        let unknownReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: URL(string: "https://example.com/data.bin")!,
            detectedExtension: "bin"
        )
        let unknownRoute = DownloadPreviewRouter.route(for: unknownReq)
        XCTAssertFalse(unknownRoute.isAvailable)
        XCTAssertNotNil(unknownRoute.unavailableReason)

        let drmReq = DownloadPreparationRequest(
            mode: .hls,
            sourceURL: URL(string: "https://example.com/protected.m3u8")!,
            isProtectedMedia: true
        )
        let drmRoute = DownloadPreviewRouter.route(for: drmReq)
        XCTAssertFalse(drmRoute.isAvailable)
        XCTAssertEqual(drmRoute.unavailableReason, "Preview is unavailable for DRM-protected media.")
    }

    // MARK: - Credential Availability Indicator

    func testHasBrowserCredentialsRequiresUsableCookiesOrAuthHeaders() {
        let url = URL(string: "https://example.com/private/file.mp4")!

        // Empty context (e.g. UA/pageURL only) must NOT claim credentials are available
        let emptyCtx = BrowserRequestContext(url: url, userAgent: "Mozilla/5.0")
        let emptyReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: url,
            requestContext: emptyCtx
        )
        XCTAssertFalse(emptyReq.hasBrowserCredentials)

        // Matching cookie counts as usable credentials
        let cookie = BrowserCookie(name: "session", value: "secret123", domain: "example.com")
        let cookieCtx = BrowserRequestContext(url: url, cookies: [cookie])
        let cookieReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: url,
            requestContext: cookieCtx
        )
        XCTAssertTrue(cookieReq.hasBrowserCredentials)

        // Custom auth header counts as usable credentials
        let authCtx = BrowserRequestContext(url: url, customHeaders: ["Authorization": "Bearer token"])
        let authReq = DownloadPreparationRequest(
            mode: .browserHandoff,
            sourceURL: url,
            requestContext: authCtx
        )
        XCTAssertTrue(authReq.hasBrowserCredentials)
    }
}
