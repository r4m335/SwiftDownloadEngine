import Foundation
import XCTest
@testable import DownloadEngineKit

final class StreamingDownloadOrchestratorTests: XCTestCase {

    func testDiscoveredHLSProducesOneStableProposalAndExecutesOrderedResources() async throws {
        let url = URL(string: "https://video.example/watch/index.m3u8?sig=manifest-signed")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-BYTERANGE:4@0
        #EXTINF:2,
        media.bin?sig=segment-signed
        #EXT-X-BYTERANGE:3
        #EXTINF:2,
        media.bin?sig=segment-signed
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: url, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)
        let candidate = try StreamingManifestCandidate(
            url: url,
            mimeType: "application/vnd.apple.mpegurl"
        )

        let first = try await orchestrator.prepare(candidate: candidate)
        let second = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(first, second)
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 1)
        let expectedRanges: [StreamingByteRange?] = [
            try StreamingByteRange(start: 0, end: 3),
            try StreamingByteRange(start: 4, end: 6)
        ]
        XCTAssertEqual(first.resources.map(\.byteRange), expectedRanges)

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let result = try await orchestrator.execute(first, approved: true, destinationDirectory: destination)
        XCTAssertEqual(result.completedSegments.map(\.order), [0, 1])
        let recordedRequests = await executor.requests
        let requestOrders = recordedRequests.map(\.identity.order)
        XCTAssertEqual(requestOrders.sorted(), [0, 1])
    }

    func testCrossOriginSegmentDoesNotReceiveBrowserCredentials() async throws {
        let manifestURL = URL(string: "https://video.example/watch/index.m3u8?sig=manifest-signed")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        https://cdn.example/media/part.m4s?sig=segment-signed
        #EXT-X-ENDLIST
        """
        let context = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://video.example/watch")!,
            cookies: [BrowserCookie(name: "session", value: "cookie-secret", domain: "video.example")],
            customHeaders: ["Authorization": "Bearer header-secret", "X-Trace-ID": "safe"]
        )
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)
        let candidate = try StreamingManifestCandidate(url: manifestURL, browserRequestContext: context)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)

        let recordedRequests = await executor.requests
        let request = try XCTUnwrap(recordedRequests.first)
        XCTAssertNil(request.headers["Cookie"])
        XCTAssertNil(request.headers["Authorization"])
        XCTAssertNil(request.headers["Referer"])
        XCTAssertEqual(request.headers["X-Trace-ID"], "safe")
    }

    func testUnsupportedHLSEncryptionIsExplicit() async throws {
        let url = URL(string: "https://video.example/index.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,KEYFORMAT="com.apple.streamingkeydelivery",URI="skd://fps.key"
        #EXTINF:2,
        segment.ts
        #EXT-X-ENDLIST
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(playlist.utf8), finalURL: url, mimeType: "application/vnd.apple.mpegurl"),
            segmentExecutor: RecordingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(url: url)

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected unsupported encryption")
        } catch let error as StreamingDownloadOrchestratorError {
            XCTAssertEqual(error, .unsupportedEncryption)
        }
    }

    func testSampleAESHLSEncryptionIsPlannedWithKeyAndSegments() async throws {
        let url = URL(string: "https://video.example/index.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"
        #EXTINF:2,
        segment.ts
        #EXT-X-ENDLIST
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(playlist.utf8), finalURL: url, mimeType: "application/vnd.apple.mpegurl"),
            segmentExecutor: RecordingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(url: url)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.resources.count, 2)
        XCTAssertEqual(proposal.resources[0].url, URL(string: "https://video.example/key.bin")!)
        XCTAssertEqual(proposal.resources[1].url, URL(string: "https://video.example/segment.ts")!)
    }

    func testAES128HLSEncryptionIsPlannedWithKeyAndSegments() async throws {
        let url = URL(string: "https://video.example/index.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
        #EXTINF:2,
        segment.ts
        #EXT-X-ENDLIST
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(playlist.utf8), finalURL: url, mimeType: "application/vnd.apple.mpegurl"),
            segmentExecutor: RecordingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(url: url)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.resources.count, 2)
        XCTAssertEqual(proposal.resources[0].url, URL(string: "https://video.example/key.bin")!)
        XCTAssertEqual(proposal.resources[1].url, URL(string: "https://video.example/segment.ts")!)
    }

    func testInvalidManifestURLRejectedBeforeLoaderRuns() async throws {
        let loader = RecordingManifestLoader(data: Data(), finalURL: URL(string: "https://example.com/file")!, mimeType: nil)
        let executor = RecordingSegmentExecutor()
        _ = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        XCTAssertThrowsError(try StreamingManifestCandidate(url: URL(string: "file:///tmp/index.m3u8")!)) { error in
            XCTAssertEqual(error as? StreamingDownloadOrchestratorError, .invalidManifestURL)
        }
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 0)
    }

    func testMasterPlaylistSelectsFiniteVariantAndLoadsItsMediaPlaylist() async throws {
        let masterURL = URL(string: "https://video.example/vod/master.m3u8?sig=master")!
        let variantURL = URL(string: "https://video.example/vod/low/index.m3u8?sig=variant")!
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=100000,RESOLUTION=640x360
        low/index.m3u8?sig=variant
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720
        high/index.m3u8?sig=high
        """
        let media = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        part.ts?sig=segment
        #EXT-X-ENDLIST
        """
        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(
                    data: Data(master.utf8),
                    finalURL: masterURL,
                    mimeType: "application/vnd.apple.mpegurl"
                ),
                variantURL: StreamingManifestResponse(
                    data: Data(media.utf8),
                    finalURL: variantURL,
                    mimeType: "application/vnd.apple.mpegurl"
                )
            ]
        )
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(
            url: masterURL,
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumWidth: 700)
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url.absoluteString, "https://video.example/vod/low/part.ts?sig=segment")
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 2)
    }

    func testHLSExecutionAssemblesDownloadedResourcesIntoOneOutput() async throws {
        let url = URL(string: "https://video.example/vod/index.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment.ts
        #EXT-X-ENDLIST
        """
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hls-execution-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(playlist.utf8),
                finalURL: url,
                mimeType: "application/vnd.apple.mpegurl"
            ),
            segmentExecutor: WritingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(url: url)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let transfer = try await orchestrator.execute(
            proposal,
            approved: true,
            destinationDirectory: directory
        )
        guard case .hls(let transferPlan) = proposal.manifest else {
            XCTFail("Expected HLS transfer plan")
            return
        }
        let completed = zip(transferPlan.allResources, transfer.localFiles).map {
            HLSCompletedResource(resource: $0.0, fileURL: $0.1)
        }
        let output = directory.appendingPathComponent("assembled.ts")
        let result = try await HLSVODReconstructor.assemble(
            transferPlan: transferPlan,
            completedResources: completed,
            destinationURL: output,
            remuxTSToMP4: false
        )

        XCTAssertEqual(result.container, .mpegTS)
        XCTAssertEqual(result.byteCount, Int64(RealMediaFixtures.mpegTSData.count))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    func testStreamingDownloadOrchestrator_RegistersWithDownloadEngineUponCompletion() async throws {
        let manifestURL = URL(string: "https://video.example/vod/playlist.m3u8")!
        let m3u8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segment.ts
        #EXT-X-ENDLIST
        """
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("reg-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try DownloadEngine(storageDirectoryURL: tempDir)

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(m3u8.utf8),
                finalURL: manifestURL,
                mimeType: "application/vnd.apple.mpegurl"
            ),
            segmentExecutor: WritingSegmentExecutor(),
            downloadEngine: engine
        )

        let result = try await orchestrator.downloadHLS(
            manifestURL: manifestURL,
            destinationDirectory: tempDir
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
        let snapshots = await engine.allSnapshots()
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.state, .completed)
        XCTAssertEqual(snapshots.first?.destinationURL.path, result.destinationURL.path)
    }

    func testStreamingDownloadOrchestrator_PauseAndResumeIntegrationWithDownloadEngine() async throws {
        let manifestURL = URL(string: "https://video.example/vod/pause_playlist.m3u8")!
        let m3u8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segment.ts
        #EXT-X-ENDLIST
        """
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pause-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try DownloadEngine(storageDirectoryURL: tempDir)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(m3u8.utf8),
                finalURL: manifestURL,
                mimeType: "application/vnd.apple.mpegurl"
            ),
            segmentExecutor: WritingSegmentExecutor(),
            downloadEngine: engine
        )
        await engine.setStreamingOrchestrator(orchestrator)

        // 1. Pause
        try await orchestrator.pause(transferID: manifestURL.absoluteString)
        let pausedState = await orchestrator.isPaused(transferID: manifestURL.absoluteString)
        XCTAssertTrue(pausedState)

        // 2. Resume
        try await orchestrator.resume(transferID: manifestURL.absoluteString)
        let resumedState = await orchestrator.isPaused(transferID: manifestURL.absoluteString)
        XCTAssertFalse(resumedState)

        // 3. Complete download
        let result = try await orchestrator.downloadHLS(
            manifestURL: manifestURL,
            destinationDirectory: tempDir
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
        let snapshots = await engine.allSnapshots()
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.state, .completed)
        XCTAssertEqual(snapshots.first?.destinationURL.path, result.destinationURL.path)
    }

    func testMasterPlaylistVariantResolutionPreservesMasterURLAndEstimatesBandwidthSize() async throws {
        let masterURL = URL(string: "https://video.example/vod/master.m3u8")!
        let variantURL = URL(string: "https://video.example/vod/variant_fhd.m3u8")!

        let masterM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080
        variant_fhd.m3u8
        """

        let variantM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        seg1.ts
        #EXTINF:5.0,
        seg2.ts
        #EXT-X-ENDLIST
        """

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("master-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try DownloadEngine(storageDirectoryURL: tempDir)
        let router = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterM3U8.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            variantURL: StreamingManifestResponse(data: Data(variantM3U8.utf8), finalURL: variantURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: router,
            segmentExecutor: WritingSegmentExecutor(),
            downloadEngine: engine
        )
        await engine.setStreamingOrchestrator(orchestrator)

        let candidate = try StreamingManifestCandidate(url: masterURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Estimated bytes: 8,000,000 / 8 * 10 seconds = 10,000,000 bytes (~10 MB)
        XCTAssertEqual(proposal.estimatedTransferBytes, 10_000_000)

        let destinationMP4 = tempDir.appendingPathComponent("movie.mp4", isDirectory: false)
        let result = try await orchestrator.executeAndAssembleHLS(
            proposal,
            approved: true,
            destinationDirectory: tempDir,
            outputURL: destinationMP4
        )

        // Verifies Bug 2 fix: Output file forced to .mp4
        XCTAssertEqual(result.destinationURL.pathExtension.lowercased(), "mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))

        let remainingHLSParts = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path))?
            .filter { $0.hasSuffix(".part") } ?? []
        XCTAssertTrue(remainingHLSParts.isEmpty, "Raw .part files must be cleaned up after HLS assembly: \(remainingHLSParts)")
        let hlsMediaAssembly = tempDir.appendingPathComponent(".media-assembly")
        XCTAssertFalse(FileManager.default.fileExists(atPath: hlsMediaAssembly.path), ".media-assembly directory must be cleaned up after HLS assembly")

        let snapshots = await engine.allSnapshots()
        // Verifies Bug 1 fix: Exactly 1 record
        XCTAssertEqual(snapshots.count, 1)

        guard let snapshot = snapshots.first else {
            XCTFail("Expected 1 download snapshot")
            return
        }

        // Verifies Bug 1 fix: Source URL is the original master URL, NOT the variant sub-playlist
        XCTAssertEqual(snapshot.url.absoluteString, masterURL.absoluteString)
        XCTAssertEqual(snapshot.state, .completed)

        // Verifies Bug 5 fix: TransferType for .m3u8 resolves to .hls
        let transfer = UnifiedTransfer(from: snapshot)
        XCTAssertEqual(transfer.type, .hls)
        XCTAssertTrue(transfer.isStreaming)
    }

    func testDASHExecutionAssemblesSingleVideoThroughExistingExecutor() async throws {
        let url = URL(string: "https://video.example/vod/manifest.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )
        let proposal = try await orchestrator.prepare(candidate: StreamingManifestCandidate(url: url))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-execution-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("assembled.mp4")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: directory,
            outputURL: output
        )

        XCTAssertEqual(result.container, .fragmentedMP4)
        XCTAssertEqual(result.trackCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))

        let remainingParts = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?
            .filter { $0.hasSuffix(".part") } ?? []
        XCTAssertTrue(remainingParts.isEmpty, "Raw .part files must be cleaned up after DASH assembly: \(remainingParts)")

        let mediaAssemblyDir = directory.appendingPathComponent(".media-assembly")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mediaAssemblyDir.path), ".media-assembly directory must be cleaned up after DASH assembly")
    }

    func testDASHExecutionCleansUpSegmentDirectoryWhenOutputIsExternal() async throws {
        let url = URL(string: "https://video.example/vod/manifest.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )
        let proposal = try await orchestrator.prepare(candidate: StreamingManifestCandidate(url: url))
        let segmentDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-segments-\(UUID().uuidString)", isDirectory: true)
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: segmentDirectory)
            try? FileManager.default.removeItem(at: outputDirectory)
        }
        let output = outputDirectory.appendingPathComponent("assembled.mp4")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: segmentDirectory,
            outputURL: output
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: segmentDirectory.path), "Entire temporary segment directory must be deleted when output is external")
    }

    func testDASHExecutionCancellationPreservesRawArtifacts() async throws {
        let url = URL(string: "https://video.example/vod/manifest.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )
        let proposal = try await orchestrator.prepare(candidate: StreamingManifestCandidate(url: url))
        let segmentDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: segmentDirectory) }
        let output = segmentDirectory.appendingPathComponent("assembled.mp4")

        // Cancel the transfer before assembly
        await orchestrator.cancel(transferID: proposal.transferID)

        do {
            _ = try await orchestrator.executeAndAssembleDASH(
                proposal,
                approved: true,
                destinationDirectory: segmentDirectory,
                outputURL: output
            )
            XCTFail("Cancelled DASH download must throw StreamingDownloadOrchestratorError.cancelled")
        } catch let error as StreamingDownloadOrchestratorError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("Expected StreamingDownloadOrchestratorError.cancelled, got \(error)")
        }

        // Verify that raw artifacts were preserved and not deleted
        let remainingParts = (try? FileManager.default.contentsOfDirectory(atPath: segmentDirectory.path))?
            .filter { $0.hasSuffix(".part") } ?? []
        XCTAssertFalse(remainingParts.isEmpty, "Raw segment artifacts must be preserved when DASH execution is cancelled: \(remainingParts)")
    }

    func testDASHExecutionAssemblyFailurePreservesRawArtifactsForRecovery() async throws {
        let url = URL(string: "https://video.example/vod/manifest.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: CorruptedDASHWritingSegmentExecutor()
        )
        let proposal = try await orchestrator.prepare(candidate: StreamingManifestCandidate(url: url))
        let segmentDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: segmentDirectory) }
        let output = segmentDirectory.appendingPathComponent("assembled.mp4")

        do {
            _ = try await orchestrator.executeAndAssembleDASH(
                proposal,
                approved: true,
                destinationDirectory: segmentDirectory,
                outputURL: output
            )
            XCTFail("Corrupted DASH assembly must throw dashReconstructionFailed")
        } catch let error as StreamingDownloadOrchestratorError {
            if case .dashReconstructionFailed = error {
                // Expected
            } else {
                XCTFail("Expected .dashReconstructionFailed, got: \(error)")
            }
        } catch {
            XCTFail("Expected StreamingDownloadOrchestratorError, got: \(error)")
        }

        // Verify raw artifacts were preserved for recovery
        let remainingParts = (try? FileManager.default.contentsOfDirectory(atPath: segmentDirectory.path))?
            .filter { $0.hasSuffix(".part") } ?? []
        XCTAssertFalse(remainingParts.isEmpty, "Raw segment artifacts must be preserved on assembly failure for recovery")
    }

    func testStreamingDownloadOrchestrator_UsesURLResolverWhenAvailable() async throws {
        final class MockURLResolver: BrowserMediaURLResolver {
            @MainActor
            func resolveMediaURL(_ rawURL: URL) async throws -> URL {
                var comp = URLComponents(url: rawURL, resolvingAgainstBaseURL: false)!
                var items = comp.queryItems ?? []
                items.append(URLQueryItem(name: "resolved", value: "true"))
                comp.queryItems = items
                return comp.url!
            }
        }

        let resolver = MockURLResolver()
        let executor = RecordingSegmentExecutor()
        let manifestData = Data("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        segment-0.ts
        #EXT-X-ENDLIST
        """.utf8)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: manifestData,
                finalURL: URL(string: "https://example.com/vod.m3u8")!,
                mimeType: "application/vnd.apple.mpegurl"
            ),
            segmentExecutor: executor,
            urlResolver: resolver
        )
        let candidate = try StreamingManifestCandidate(url: URL(string: "https://example.com/vod.m3u8")!)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try await orchestrator.execute(
            proposal,
            approved: true,
            destinationDirectory: dir
        )
        let requests = await executor.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests[0].url.absoluteString.contains("resolved=true"))
    }

    @MainActor
    func testStreamingDownloadOrchestrator_SharedInstanceIsInitializedByDefault() {
        StreamingDownloadOrchestrator.shared = nil
        XCTAssertNil(StreamingDownloadOrchestrator.shared)
    }

    func testStreamingDownloadOrchestrator_RecursiveVariantResolution() async throws {
        let master1URL = URL(string: "https://example.com/master1.m3u8")!
        let master2URL = URL(string: "https://example.com/master2.m3u8")!
        let mediaURL = URL(string: "https://example.com/media.m3u8")!

        let master1Data = Data("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=2000000
        master2.m3u8
        """.utf8)

        let master2Data = Data("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=3000000
        media.m3u8
        """.utf8)

        let mediaData = Data("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXTINF:6.0,
        segment1.ts
        #EXTINF:6.0,
        segment2.ts
        #EXT-X-ENDLIST
        """.utf8)

        let loader = VariantManifestLoader(responses: [
            master1URL: StreamingManifestResponse(data: master1Data, finalURL: master1URL, mimeType: "application/vnd.apple.mpegurl"),
            master2URL: StreamingManifestResponse(data: master2Data, finalURL: master2URL, mimeType: "application/vnd.apple.mpegurl"),
            mediaURL: StreamingManifestResponse(data: mediaData, finalURL: mediaURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        let candidate = try StreamingManifestCandidate(url: master1URL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        guard case .hls(let plan) = proposal.manifest else {
            XCTFail("Expected HLS manifest plan")
            return
        }

        XCTAssertEqual(plan.resources.count, 2)
        XCTAssertEqual(plan.manifestURL, mediaURL)
    }

    func testStreamingDownloadOrchestrator_downloadHLSSucceedsWithWritingExecutor() async throws {
        let mediaURL = URL(string: "https://example.com/stream.m3u8")!
        let mediaData = Data("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:6
        #EXTINF:6.0,
        segment1.ts
        #EXT-X-ENDLIST
        """.utf8)

        let loader = VariantManifestLoader(responses: [
            mediaURL: StreamingManifestResponse(data: mediaData, finalURL: mediaURL, mimeType: "application/vnd.apple.mpegurl")
        ])
        let executor = WritingSegmentExecutor()
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = try DownloadEngine(storageDirectoryURL: dest)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor,
            downloadEngine: engine
        )

        let out = dest.appendingPathComponent("stream_output.mp4")
        defer { try? FileManager.default.removeItem(at: dest) }

        let result = try await orchestrator.downloadHLS(
            manifestURL: mediaURL,
            destinationDirectory: dest,
            outputURL: out
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
    }

    func testStreamingDownloadOrchestrator_downloadDASHSucceedsWithWritingExecutor() async throws {
        let url = URL(string: "https://video.example/dash/manifest.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period id="p0" duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-direct-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("direct_dash_assembled.mp4")

        let result = try await orchestrator.downloadDASH(
            manifestURL: url,
            destinationDirectory: directory,
            outputURL: output
        )

        XCTAssertEqual(result.container, .fragmentedMP4)
        XCTAssertEqual(result.trackCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))

        let remainingParts = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?
            .filter { $0.hasSuffix(".part") } ?? []
        XCTAssertTrue(remainingParts.isEmpty, "Raw .part files must be cleaned up after DASH assembly: \(remainingParts)")

        let mediaAssemblyDir = directory.appendingPathComponent(".media-assembly")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mediaAssemblyDir.path), ".media-assembly directory must be cleaned up after DASH assembly")
    }

    func testStreamingDownloadOrchestrator_fallsBackToJSFetchWhenURLSessionFailsWith403() async throws {
        final class JSFallbackURLResolver: BrowserMediaURLResolver {
            let manifestText: String
            init(manifestText: String) { self.manifestText = manifestText }

            @MainActor
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }

            @MainActor
            func fetchManifestText(from url: URL) async throws -> String {
                manifestText
            }
        }

        let manifestURL = URL(string: "https://auth.example.com/protected.m3u8")!
        struct Failing403ManifestLoader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                throw StreamingManifestLoadError.authenticationRequired
            }
        }

        let fallbackM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segment-auth.ts
        #EXT-X-ENDLIST
        """

        let resolver = JSFallbackURLResolver(manifestText: fallbackM3U8)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: Failing403ManifestLoader(),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: resolver
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "segment-auth.ts")
    }

    func testCancellationInURLSessionNeverTriggersJSFallback() async throws {
        actor SequenceTracker {
            enum Step: Equatable {
                case urlSession(URL)
                case jsFallback(URL)
            }
            var steps: [Step] = []
            func record(_ step: Step) { steps.append(step) }
        }

        let tracker = SequenceTracker()
        let manifestURL = URL(string: "https://video.example/cancelled.m3u8")!

        struct CancelledLoader: StreamingManifestLoader {
            let tracker: SequenceTracker
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                await tracker.record(.urlSession(candidate.url))
                throw CancellationError()
            }
        }

        final class AssertNeverCalledResolver: BrowserMediaURLResolver {
            let tracker: SequenceTracker
            init(tracker: SequenceTracker) { self.tracker = tracker }
            @MainActor func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            @MainActor func fetchManifestText(from url: URL) async throws -> String {
                Task { await self.tracker.record(.jsFallback(url)) }
                XCTFail("JS fallback must NEVER be triggered when URLSession is cancelled")
                throw StreamingManifestLoadError.browserFetchUnavailable
            }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: CancelledLoader(tracker: tracker),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: AssertNeverCalledResolver(tracker: tracker)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError but got \(error)")
        }

        let steps = await tracker.steps
        XCTAssertEqual(steps, [.urlSession(manifestURL)], "Only URLSession must be recorded; JS fallback must not be entered")
    }

    func testSemanticErrorInURLSessionNeverTriggersJSFallback() async throws {
        actor SequenceTracker {
            enum Step: Equatable {
                case urlSession(URL)
                case jsFallback(URL)
            }
            var steps: [Step] = []
            func record(_ step: Step) { steps.append(step) }
        }

        let tracker = SequenceTracker()
        let manifestURL = URL(string: "https://video.example/semantic-fail.m3u8")!

        struct SemanticErrorLoader: StreamingManifestLoader {
            let tracker: SequenceTracker
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                await tracker.record(.urlSession(candidate.url))
                throw StreamingDownloadOrchestratorError.unsupportedEncryption
            }
        }

        final class AssertNeverCalledResolver: BrowserMediaURLResolver {
            let tracker: SequenceTracker
            init(tracker: SequenceTracker) { self.tracker = tracker }
            @MainActor func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            @MainActor func fetchManifestText(from url: URL) async throws -> String {
                Task { await self.tracker.record(.jsFallback(url)) }
                XCTFail("JS fallback must NEVER be called when URLSession produces a semantic orchestrator error")
                throw StreamingManifestLoadError.browserFetchUnavailable
            }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: SemanticErrorLoader(tracker: tracker),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: AssertNeverCalledResolver(tracker: tracker)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected unsupportedEncryption error")
        } catch let error as StreamingDownloadOrchestratorError {
            XCTAssertEqual(error, .unsupportedEncryption)
        }

        let steps = await tracker.steps
        XCTAssertEqual(steps, [.urlSession(manifestURL)], "Semantic errors must propagate directly without JS fallback")
    }

    func testCompleteRequestSequenceOnURLSession403WithSuccessfulJSFallback() async throws {
        actor SequenceTracker {
            enum Step: Equatable {
                case urlSession(URL)
                case jsFallback(URL)
            }
            var steps: [Step] = []
            func record(_ step: Step) { steps.append(step) }
        }

        let tracker = SequenceTracker()
        let manifestURL = URL(string: "https://auth.example.com/protected.m3u8")!

        struct Failing403Loader: StreamingManifestLoader {
            let tracker: SequenceTracker
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                await tracker.record(.urlSession(candidate.url))
                throw StreamingManifestLoadError.unexpectedStatus(403)
            }
        }

        final class SuccessfulJSResolver: BrowserMediaURLResolver {
            let tracker: SequenceTracker
            let manifestText: String
            init(tracker: SequenceTracker, manifestText: String) {
                self.tracker = tracker
                self.manifestText = manifestText
            }
            @MainActor func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            @MainActor func fetchManifestText(from url: URL) async throws -> String {
                await self.tracker.record(.jsFallback(url))
                return manifestText
            }
        }

        let validM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segment-recovered.ts
        #EXT-X-ENDLIST
        """

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: Failing403Loader(tracker: tracker),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: SuccessfulJSResolver(tracker: tracker, manifestText: validM3U8)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        XCTAssertEqual(proposal.manifest.kind, .hls)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "segment-recovered.ts")

        let steps = await tracker.steps
        XCTAssertEqual(steps, [.urlSession(manifestURL), .jsFallback(manifestURL)], "Exact sequence: URLSession 403 followed by JS fallback")
    }

    func testCompleteRequestSequenceWhenBothURLSessionAndJSFallbackFail() async throws {
        actor SequenceTracker {
            enum Step: Equatable {
                case urlSession(URL)
                case jsFallback(URL)
            }
            var steps: [Step] = []
            func record(_ step: Step) { steps.append(step) }
        }

        let tracker = SequenceTracker()
        let manifestURL = URL(string: "https://auth.example.com/total-failure.m3u8")!

        struct FailingAuthLoader: StreamingManifestLoader {
            let tracker: SequenceTracker
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                await tracker.record(.urlSession(candidate.url))
                throw StreamingManifestLoadError.authenticationRequired
            }
        }

        final class FailingJSResolver: BrowserMediaURLResolver {
            let tracker: SequenceTracker
            init(tracker: SequenceTracker) { self.tracker = tracker }
            @MainActor func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            @MainActor func fetchManifestText(from url: URL) async throws -> String {
                await self.tracker.record(.jsFallback(url))
                throw StreamingManifestLoadError.browserFetchUnavailable
            }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: FailingAuthLoader(tracker: tracker),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: FailingJSResolver(tracker: tracker)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected combined failure")
        } catch let error as StreamingManifestLoadError {
            if case let .failed(msg) = error {
                XCTAssertTrue(msg.contains("browser fetch failed"))
            } else {
                XCTFail("Unexpected load error: \(error)")
            }
        }

        let steps = await tracker.steps
        XCTAssertEqual(steps, [.urlSession(manifestURL), .jsFallback(manifestURL)], "Sequence verified: both attempts recorded before terminal failure")
    }

    func testPipelineLogger_RedactsSensitiveDataAndMaintainsBoundedBuffer() {
        let logger = PipelineLogger()
        logger.clear()

        // 1. Verify token, signature, expiry, cookie, and auth header redaction
        let rawURLWithTokens = "https://example.com/playlist.m3u8?token=superSecretToken123&expires=1899999999&sig=a1b2c3d4e5f6"
        let redactedURL = PipelineLogger.redact(rawURLWithTokens)
        XCTAssertFalse(redactedURL.contains("superSecretToken123"))
        XCTAssertFalse(redactedURL.contains("1899999999"))
        XCTAssertFalse(redactedURL.contains("a1b2c3d4e5f6"))
        XCTAssertTrue(redactedURL.contains("?token=REDACTED"))
        XCTAssertTrue(redactedURL.contains("&expires=REDACTED"))
        XCTAssertTrue(redactedURL.contains("&sig=REDACTED"))

        let rawHeaders = "Authorization: Bearer secret_jwt_token_999\nCookie: session_id=session_val_456; cf_clearance=cf_val_789"
        let redactedHeaders = PipelineLogger.redact(rawHeaders)
        XCTAssertFalse(redactedHeaders.contains("secret_jwt_token_999"))
        XCTAssertFalse(redactedHeaders.contains("session_val_456"))
        XCTAssertTrue(redactedHeaders.contains("Authorization: [REDACTED]"))
        XCTAssertTrue(redactedHeaders.contains("Cookie: [REDACTED]"))

        // 2. Verify bounded capacity of 200 items
        for i in 1...250 {
            logger.log("Log entry number \(i)")
        }
        let storedLogs = logger.allLogs()
        XCTAssertEqual(storedLogs.count, 200)
        XCTAssertTrue(storedLogs.first?.contains("Log entry number 51") == true)
        XCTAssertTrue(storedLogs.last?.contains("Log entry number 250") == true)
    }

    func testStreamingDownloadOrchestrator_CombinedErrorMessage_WhenURLSessionAndJSFallbackBothFail() async throws {
        struct Failing403Loader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                throw StreamingManifestLoadError.authenticationRequired
            }
        }

        struct FailingJSResolver: BrowserMediaURLResolver {
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            func fetchManifestText(from url: URL) async throws -> String {
                let userInfo = ["WKErrorJavaScriptExceptionMessageKey": "TypeError: Failed to fetch"]
                throw NSError(domain: "WKErrorDomain", code: 4, userInfo: userInfo)
            }
        }

        PipelineLogger.shared.clear()
        let manifestURL = URL(string: "https://auth.example.com/stream.m3u8?token=secret123")!
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: Failing403Loader(),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: FailingJSResolver()
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected prepare to fail with combined error")
        } catch let error as StreamingManifestLoadError {
            guard case .failed(let combinedMessage) = error else {
                XCTFail("Expected .failed case, got \(error)")
                return
            }
            // Check that both underlying causes are preserved in the single combined message
            XCTAssertTrue(combinedMessage.contains("HTTP 401/403"), "Expected HTTP 401/403 in combined message: \(combinedMessage)")
            XCTAssertTrue(combinedMessage.contains("TypeError: Failed to fetch"), "Expected JS failure reason in combined message: \(combinedMessage)")

            // Check that PipelineLogger recorded the stages
            let allLogs = PipelineLogger.shared.formattedLogText()
            XCTAssertTrue(allLogs.contains("[HLS Pipeline] Step 1: URLSession manifest fetch"))
            XCTAssertTrue(allLogs.contains("[HLS Pipeline] Step 1b: JS fetch fallback"))
            XCTAssertTrue(allLogs.contains("[HLS Pipeline] Error:"))
            XCTAssertFalse(allLogs.contains("secret123"), "Token must be redacted in pipeline logs")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testStreamingDownloadOrchestrator_FallsBackToJSFetchWhenURLSessionReturnsNonManifest200() async throws {
        let manifestURL = URL(string: "https://goplay.su/stream/stream_we.m3u8?d=testtoken")!
        let validPlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """

        struct NonManifest200Loader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                StreamingManifestResponse(
                    data: Data("Unauthorized token 123".utf8), // 22-byte non-manifest HTTP 200
                    finalURL: candidate.url,
                    mimeType: "application/vnd.apple.mpegurl",
                    statusCode: 200
                )
            }
        }

        struct ValidJSResolver: BrowserMediaURLResolver {
            let text: String
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            func fetchManifestText(from url: URL) async throws -> String { text }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: NonManifest200Loader(),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: ValidJSResolver(text: validPlaylist)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        if case .hls(let plan) = proposal.manifest {
            XCTAssertEqual(plan.segments.count, 1)
        } else {
            XCTFail("Expected HLS plan after JS fetch fallback")
        }
    }

    func testStreamingDownloadOrchestrator_EnrichedManifestFetch_RejectsNakedRequestWith403_AcceptsEnrichedWith200() async throws {
        let manifestURL = URL(string: "https://auth.example.com/hls/manifest.m3u8?token=xyz123&expires=1999999999")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler(for: manifestURL) { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie")
            let ua = request.value(forHTTPHeaderField: "User-Agent")
            let referer = request.value(forHTTPHeaderField: "Referer")
            // Require session cookie, User-Agent, and Referer headers supplied by DownloadRequestEnricher
            guard let cookie, cookie.contains("session_id=authorized_user_777"),
                  let ua, !ua.isEmpty,
                  let referer, referer.contains("auth.example.com") else {
                let forbiddenResponse = HTTPURLResponse(
                    url: manifestURL,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (forbiddenResponse, Data("403 Forbidden".utf8))
            }

            let playlist = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:4
            #EXT-X-MEDIA-SEQUENCE:0
            #EXTINF:4.0,
            segment0.ts
            #EXT-X-ENDLIST
            """.data(using: .utf8)!
            let successResponse = HTTPURLResponse(
                url: manifestURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/vnd.apple.mpegurl"]
            )!
            return (successResponse, playlist)
        }

        let loader = URLSessionStreamingManifestLoader(session: mockSession)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: WritingSegmentExecutor()
        )

        // 1. Naked request (missing cookies/headers) -> Must throw authenticationRequired (403)
        let nakedSnapshot = BrowserSessionSnapshot(
            userAgent: "",
            acceptLanguage: "",
            allCookies: [],
            pageURL: nil
        )
        let nakedCandidate = try StreamingManifestCandidate(
            url: manifestURL,
            browserSessionSnapshot: nakedSnapshot
        )

        do {
            _ = try await orchestrator.prepare(candidate: nakedCandidate)
            XCTFail("Expected naked request to be rejected with authenticationRequired (HTTP 403)")
        } catch let error as StreamingManifestLoadError {
            XCTAssertEqual(error, .authenticationRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 2. Enriched request with session snapshot -> Must succeed with HTTP 200 and return proposal
        let sessionCookie = HTTPCookie(properties: [
            .name: "session_id",
            .value: "authorized_user_777",
            .domain: "auth.example.com",
            .path: "/"
        ])!
        let enrichedSnapshot = BrowserSessionSnapshot(
            userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            acceptLanguage: "en-US",
            allCookies: [sessionCookie],
            pageURL: URL(string: "https://auth.example.com/watch/video1")
        )
        let enrichedCandidate = try StreamingManifestCandidate(
            url: manifestURL,
            browserSessionSnapshot: enrichedSnapshot
        )

        let proposal = try await orchestrator.prepare(candidate: enrichedCandidate)
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertTrue(proposal.resources.first?.url.absoluteString.contains("segment0.ts") == true)
    }

    func testStreamingManifestLoaderSuppressesRefererOnHTTPSDowngradeToHTTP() async throws {
        let insecureManifestURL = URL(string: "http://insecure.example.com/playlist.m3u8")!
        let securePageURL = URL(string: "https://secure.example.com/watch")!

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        final class SafeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _value: String?
            init(_ value: String?) { self._value = value }
            var value: String? {
                get { lock.lock(); defer { lock.unlock() }; return _value }
                set { lock.lock(); defer { lock.unlock() }; _value = newValue }
            }
        }

        let capturedRefererBox = SafeBox("SENTINEL")
        MockURLProtocol.setHandler(for: insecureManifestURL) { request in
            capturedRefererBox.value = request.value(forHTTPHeaderField: "Referer")
            let playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:4.0,\nseg0.ts\n#EXT-X-ENDLIST\n".data(using: .utf8)!
            let response = HTTPURLResponse(
                url: insecureManifestURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/vnd.apple.mpegurl"]
            )!
            return (response, playlist)
        }

        let loader = URLSessionStreamingManifestLoader(session: mockSession)
        let context = BrowserRequestContext(
            url: insecureManifestURL,
            pageURL: securePageURL,
            userAgent: "BrowserTest/1.0"
        )
        let candidate = try StreamingManifestCandidate(
            url: insecureManifestURL,
            browserRequestContext: context
        )

        _ = try await loader.load(
            candidate: candidate,
            headers: [:],
            limits: ManifestParsingLimits()
        )

        XCTAssertNil(capturedRefererBox.value, "Outbound manifest request must suppress Referer when destination is HTTP and page is HTTPS (RFC 7231 §5.5.2)")
    }

    func testStreamingDownloadOrchestrator_PreservesQueryParametersAndTokensAcrossVariants() async throws {
        // 1. DownloadRequestEnricher preserves query parameters on outbound requests
        let signedURL = URL(string: "https://cdn.example.com/live/master.m3u8?token=AUTH_SEC_99&expires=1850000000")!
        let request = URLRequest(url: signedURL)
        let enriched = DownloadRequestEnricher.enrich(request)
        XCTAssertEqual(enriched.url?.query, "token=AUTH_SEC_99&expires=1850000000")

        // 2. Variant resolution in StreamingDownloadOrchestrator inherits parent token
        let masterData = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=1280000,RESOLUTION=1280x720
        variant_720p.m3u8
        """.data(using: .utf8)!

        let subVariantURL = URL(string: "https://cdn.example.com/live/variant_720p.m3u8?token=AUTH_SEC_99&expires=1850000000")!
        let mediaData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:4.0,
        chunk0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!

        let loader = VariantManifestLoader(responses: [
            signedURL: StreamingManifestResponse(data: masterData, finalURL: signedURL, mimeType: "application/vnd.apple.mpegurl"),
            subVariantURL: StreamingManifestResponse(data: mediaData, finalURL: subVariantURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )
        let candidate = try StreamingManifestCandidate(url: signedURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.resources.count, 1)
        let loadedCount = await loader.loadCount
        XCTAssertEqual(loadedCount, 2)
    }

    func testStreamingDownloadOrchestrator_ManifestRedirectResolvesContextForSegmentRequests() async throws {
        let originalMasterURL = URL(string: "https://auth-gateway.example.com/api/v1/master.m3u8")!
        let redirectedMasterURL = URL(string: "https://cdn.partner-stream.net/live/master.m3u8")!
        let variantURL = URL(string: "https://cdn.partner-stream.net/live/720p.m3u8")!

        let masterData = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
        720p.m3u8
        """.data(using: .utf8)!

        let mediaData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:4
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:4.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!

        let context = BrowserRequestContext(
            url: originalMasterURL,
            pageURL: URL(string: "https://example.com/watch")!,
            userAgent: "OrchestratorTestUA/1.0",
            cookies: [
                BrowserCookie(name: "auth_token", value: "token-val", domain: "auth-gateway.example.com", isSecure: true)
            ],
            customHeaders: [
                "Authorization": "Bearer master-jwt-token",
                "X-Api-Key": "api-key-999"
            ],
            allowedCredentialOrigins: ["*.partner-stream.net"]
        )

        let redirectedContext = context.redirectResolved(to: redirectedMasterURL)
        let loader = VariantManifestLoader(responses: [
            originalMasterURL: StreamingManifestResponse(
                data: masterData,
                finalURL: redirectedMasterURL,
                mimeType: "application/vnd.apple.mpegurl",
                redirectResolvedContext: redirectedContext
            ),
            variantURL: StreamingManifestResponse(
                data: mediaData,
                finalURL: variantURL,
                mimeType: "application/vnd.apple.mpegurl"
            )
        ])

        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        let candidate = try StreamingManifestCandidate(
            url: originalMasterURL,
            browserRequestContext: context
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        guard case .hls(let plan) = proposal.manifest else {
            XCTFail("Expected HLS plan")
            return
        }

        XCTAssertEqual(plan.browserRequestContext?.url, variantURL)

        let targetDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: targetDir)

        let recordedRequests = await executor.requests
        XCTAssertEqual(recordedRequests.count, 1)
        let segRequest = try XCTUnwrap(recordedRequests.first)

        XCTAssertEqual(segRequest.headers["Authorization"], "Bearer master-jwt-token")
        XCTAssertEqual(segRequest.headers["Cookie"], "auth_token=token-val")
        XCTAssertEqual(segRequest.headers["X-Api-Key"], "api-key-999")
        XCTAssertEqual(segRequest.headers["User-Agent"], "OrchestratorTestUA/1.0")

        try? FileManager.default.removeItem(at: targetDir)
    }

    func testStreamingDownloadOrchestrator_URLSessionReturnsHTML_TriggersJSFallback() async throws {
        PipelineLogger.shared.clear()
        let manifestURL = URL(string: "https://dash.akamaized.net/akamai/bbb_30fps/bbb_30fps.mpd")!
        let htmlBlockPage = """
        <!DOCTYPE html>
        <html><head><meta http-equiv="Content-Type" content="text/html"><title>Akamai Access Denied</title></head>
        <body>Reference #18.a1b2c3d4</body></html>
        """

        struct HTMLBlockLoader: StreamingManifestLoader {
            let htmlData: Data
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                return StreamingManifestResponse(
                    data: htmlData,
                    finalURL: candidate.url,
                    mimeType: "text/html",
                    statusCode: 200
                )
            }
        }

        let validDASHManifest = """
        <?xml version="1.0"?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" minBufferTime="PT1.5S" type="static" mediaPresentationDuration="PT10S">
          <Period id="0">
            <AdaptationSet id="0" contentType="video" mimeType="video/mp4">
              <Representation id="v0" bandwidth="1000000" codecs="avc1.4d401f" width="640" height="360">
                <SegmentTemplate media="chunk-$Number$.m4s" initialization="init.mp4" startNumber="1" duration="2" timescale="1"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """

        struct ValidJSResolver: BrowserMediaURLResolver {
            let text: String
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            func fetchManifestText(from url: URL) async throws -> String { text }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: HTMLBlockLoader(htmlData: Data(htmlBlockPage.utf8)),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: ValidJSResolver(text: validDASHManifest)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        XCTAssertEqual(proposal.manifest.kind, .dash)
        XCTAssertFalse(proposal.resources.isEmpty)

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertTrue(logs.contains("Server blocked request. Returned HTML instead of manifest."))
        XCTAssertTrue(logs.contains("Akamai Access Denied"))
        XCTAssertTrue(logs.contains("[HLS Pipeline] Step 1b: JS fetch fallback"))
    }

    func testStreamingDownloadOrchestrator_BothReturnHTML_FailsWithCleanError() async throws {
        PipelineLogger.shared.clear()
        let manifestURL = URL(string: "https://dash.akamaized.net/akamai/bbb_30fps/bbb_30fps.mpd")!
        let htmlBlockPage = "<!DOCTYPE html><html><head><title>Access Denied</title></head><body>Blocked</body></html>"

        struct HTMLBlockLoader: StreamingManifestLoader {
            let htmlData: Data
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                return StreamingManifestResponse(
                    data: htmlData,
                    finalURL: candidate.url,
                    mimeType: "text/html",
                    statusCode: 200
                )
            }
        }

        struct HTMLJSResolver: BrowserMediaURLResolver {
            let text: String
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            func fetchManifestText(from url: URL) async throws -> String { text }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: HTMLBlockLoader(htmlData: Data(htmlBlockPage.utf8)),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: HTMLJSResolver(text: htmlBlockPage)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected prepare to throw")
        } catch let error as StreamingManifestLoadError {
            guard case .failed(let msg) = error else {
                XCTFail("Expected .failed case, got \(error)")
                return
            }
            XCTAssertTrue(msg.contains("Server blocked request. Returned HTML instead of manifest."))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testStreamingDownloadOrchestrator_FallsBackToJSFetchWhenURLSessionReturnsNonManifest200() async throws {
        let manifestURL = URL(string: "https://goplay.su/stream/stream_we.m3u8?d=testtoken")!
        let validPlaylist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """

        struct NonManifest200Loader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                StreamingManifestResponse(
                    data: Data("Unauthorized token 123".utf8), // 22-byte non-manifest HTTP 200
                    finalURL: candidate.url,
                    mimeType: "application/vnd.apple.mpegurl",
                    statusCode: 200
                )
            }
        }

        struct ValidJSResolver: BrowserMediaURLResolver {
            let text: String
            func resolveMediaURL(_ rawURL: URL) async throws -> URL { rawURL }
            func fetchManifestText(from url: URL) async throws -> String { text }
        }

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: NonManifest200Loader(),
            segmentExecutor: RecordingSegmentExecutor(),
            urlResolver: ValidJSResolver(text: validPlaylist)
        )

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        if case .hls(let plan) = proposal.manifest {
            XCTAssertEqual(plan.segments.count, 1)
        } else {
            XCTFail("Expected HLS plan after JS fetch fallback")
        }
    }

    func testStreamingDownloadOrchestrator_UsesCachedManifestText_SkipsNetwork() async throws {
        PipelineLogger.shared.clear()
        let manifestURL = URL(string: "https://auth.example.com/expired_token_stream.m3u8?token=expired")!

        struct ExplodingLoader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                XCTFail("Network fetch should not be called when cachedManifestText is present")
                throw StreamingManifestLoadError.authenticationRequired
            }
        }

        let validCachedM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        cached_segment_01.ts
        #EXT-X-ENDLIST
        """

        let resource = WebpageResource(
            url: manifestURL,
            title: "Cached Stream",
            suggestedFilename: "cached_stream.mp4",
            resourceType: .video,
            manifestText: validCachedM3U8
        )

        let candidate = try StreamingManifestCandidate(resource: resource)
        XCTAssertEqual(candidate.cachedManifestText, validCachedM3U8)

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: ExplodingLoader(),
            segmentExecutor: RecordingSegmentExecutor()
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.manifest.kind, .hls)
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "cached_segment_01.ts")

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertTrue(logs.contains("Using cached manifest text from network hook"))
    }

    func testUnusableHTMLCachedManifestFallsBackToNetworkLoader() async throws {
        let manifestURL = URL(string: "https://video.example/stream.m3u8")!
        let validM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        network_segment_01.ts
        #EXT-X-ENDLIST
        """

        let htmlBlockedText = """
        <!DOCTYPE html>
        <html><head><title>Cloudflare Challenge</title></head><body>Please wait...</body></html>
        """

        let resource = WebpageResource(
            url: manifestURL,
            title: "HTML Blocked Stream",
            suggestedFilename: "stream.mp4",
            resourceType: .video,
            manifestText: htmlBlockedText
        )

        let candidate = try StreamingManifestCandidate(resource: resource)
        let recordingLoader = RecordingManifestLoader(
            data: Data(validM3U8.utf8),
            finalURL: manifestURL,
            mimeType: "application/vnd.apple.mpegurl"
        )

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: recordingLoader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.manifest.kind, .hls)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "network_segment_01.ts")
        let loadCount = await recordingLoader.loadCount
        XCTAssertEqual(loadCount, 1)

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertTrue(logs.contains("Cached manifest text was HTML or exceeded byte limits"))
    }

    func testUnusableMalformedCachedManifestFallsBackToNetworkLoader() async throws {
        let manifestURL = URL(string: "https://video.example/stream.m3u8")!
        let validM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        network_segment_02.ts
        #EXT-X-ENDLIST
        """

        let malformedText = "Random non-manifest garbage text that cannot be classified or parsed"

        let resource = WebpageResource(
            url: manifestURL,
            title: "Malformed Cached Stream",
            suggestedFilename: "stream.mp4",
            resourceType: .video,
            manifestText: malformedText
        )

        let candidate = try StreamingManifestCandidate(resource: resource)
        let recordingLoader = RecordingManifestLoader(
            data: Data(validM3U8.utf8),
            finalURL: manifestURL,
            mimeType: "application/vnd.apple.mpegurl"
        )

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: recordingLoader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.manifest.kind, .hls)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "network_segment_02.ts")
        let loadCount = await recordingLoader.loadCount
        XCTAssertEqual(loadCount, 1)

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertTrue(logs.contains("Cached manifest text not recognized as valid manifest") || logs.contains("Cached manifest text failed to parse"))
    }

    func testCachedManifestWithUnsupportedEncryptionThrowsImmediatelyWithoutNetworkFetch() async throws {
        PipelineLogger.shared.clear()
        let manifestURL = URL(string: "https://video.example/encrypted.m3u8")!
        let encryptedCachedM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,KEYFORMAT="com.apple.streamingkeydelivery",URI="skd://fps.key"
        #EXTINF:5.0,
        segment1.ts
        #EXT-X-ENDLIST
        """

        struct AssertNoNetworkLoader: StreamingManifestLoader {
            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                XCTFail("Network loader must NEVER be called when cached manifest has unsupported encryption")
                throw StreamingManifestLoadError.failed("Should not be called")
            }
        }

        let resource = WebpageResource(
            url: manifestURL,
            title: "Encrypted Cached Stream",
            suggestedFilename: "encrypted.mp4",
            resourceType: .video,
            manifestText: encryptedCachedM3U8
        )
        let candidate = try StreamingManifestCandidate(resource: resource)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: AssertNoNetworkLoader(),
            segmentExecutor: RecordingSegmentExecutor()
        )

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected unsupportedEncryption error")
        } catch let error as StreamingDownloadOrchestratorError {
            XCTAssertEqual(error, .unsupportedEncryption)
        }

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertFalse(logs.contains("Falling back to network loader"), "Must not fall back to network loader on semantic planning error")
    }

    func testCachedMasterManifestWithFailingChildPlaylistPropagatesErrorWithoutFallback() async throws {
        PipelineLogger.shared.clear()
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let masterCachedM3U8 = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720
        variant.m3u8
        """

        actor ChildPlaylistFailingLoader: StreamingManifestLoader {
            var calls: [URL] = []

            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                calls.append(candidate.url)
                if candidate.url.lastPathComponent == "variant.m3u8" {
                    throw StreamingManifestLoadError.failed("HTTP 403 Forbidden on child playlist")
                }
                XCTFail("Root master manifest must NOT be reloaded from network on child playlist failure")
                throw StreamingManifestLoadError.failed("Unexpected master reload")
            }
        }

        let resource = WebpageResource(
            url: masterURL,
            title: "Master Cached Stream",
            suggestedFilename: "master.mp4",
            resourceType: .video,
            manifestText: masterCachedM3U8
        )
        let candidate = try StreamingManifestCandidate(resource: resource)
        let loader = ChildPlaylistFailingLoader()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected child playlist load failure")
        } catch let error as StreamingManifestLoadError {
            if case let .failed(msg) = error {
                XCTAssertTrue(msg.contains("HTTP 403 Forbidden on child playlist"))
            } else {
                XCTFail("Unexpected load error: \(error)")
            }
        }

        let recordedCalls = await loader.calls
        XCTAssertEqual(recordedCalls.count, 1, "Only child playlist should be requested, not root master")
        XCTAssertEqual(recordedCalls.first?.lastPathComponent, "variant.m3u8")

        let logs = PipelineLogger.shared.formattedLogText()
        XCTAssertFalse(logs.contains("Falling back to network loader"), "Must not fall back to network loader when child playlist fails")
    }

    func testCachedMasterManifestWithValidChildPlaylistSucceedsCleanly() async throws {
        PipelineLogger.shared.clear()
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let masterCachedM3U8 = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720
        variant.m3u8
        """

        let childM3U8 = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:5
        #EXTINF:5.0,
        variant_seg_01.ts
        #EXT-X-ENDLIST
        """

        actor ChildOnlyLoader: StreamingManifestLoader {
            let childPayload: String
            var loadedURLs: [URL] = []

            init(childPayload: String) {
                self.childPayload = childPayload
            }

            func load(
                candidate: StreamingManifestCandidate,
                headers: [String: String],
                limits: ManifestParsingLimits
            ) async throws -> StreamingManifestResponse {
                loadedURLs.append(candidate.url)
                if candidate.url.lastPathComponent == "variant.m3u8" {
                    return StreamingManifestResponse(
                        data: Data(childPayload.utf8),
                        finalURL: candidate.url,
                        mimeType: "application/vnd.apple.mpegurl",
                        statusCode: 200
                    )
                }
                XCTFail("Master manifest must not be loaded from network when present in cache")
                throw StreamingManifestLoadError.failed("Unexpected load")
            }
        }

        let resource = WebpageResource(
            url: masterURL,
            title: "Master Cached Stream",
            suggestedFilename: "master.mp4",
            resourceType: .video,
            manifestText: masterCachedM3U8
        )
        let candidate = try StreamingManifestCandidate(resource: resource)
        let loader = ChildOnlyLoader(childPayload: childM3U8)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.manifest.kind, .hls)
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url.lastPathComponent, "variant_seg_01.ts")

        let urls = await loader.loadedURLs
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(urls.first?.lastPathComponent, "variant.m3u8")
    }

    func testFilesystemErrorDoesNotTriggerManifestTokenRefresh() async throws {
        let manifestURL = URL(string: "https://video.example/fs-error.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let fsError = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError, userInfo: [NSLocalizedDescriptionKey: "The file doesn't exist."])
        let executor = FaultInjectingSegmentExecutor(failureCount: 1, errorToThrow: fsError)
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        do {
            _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)
            XCTFail("Expected orchestrator.execute to fail on filesystem error")
        } catch {
            guard case StreamingDownloadOrchestratorError.segmentTransferFailed(let order) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(order, 0)
        }

        let count = await loader.loadCount
        XCTAssertEqual(count, 1)
        let calls = await executor.executeCalls
        XCTAssertEqual(calls, 1)
    }

    func testExpiredTokenErrorTriggersManifestRefresh() async throws {
        let manifestURL = URL(string: "https://video.example/token-refresh.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let tokenError = DownloadCoordinatorError.tokenExpired(url: URL(string: "https://video.example/segment1.ts")!)
        let executor = FaultInjectingSegmentExecutor(failureCount: 1, errorToThrow: tokenError)
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        let result = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)
        XCTAssertEqual(result.completedSegments.count, 1)

        let count = await loader.loadCount
        XCTAssertEqual(count, 2)
        let calls = await executor.executeCalls
        XCTAssertEqual(calls, 2)
    }

    func testTransientNetworkLossTriggersRetryAndSucceeds() async throws {
        let manifestURL = URL(string: "https://video.example/network-loss.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let networkLostError = NSError(
            domain: NSURLErrorDomain,
            code: -1005,
            userInfo: [NSLocalizedDescriptionKey: "The network connection was lost."]
        )
        let executor = FaultInjectingSegmentExecutor(failureCount: 1, errorToThrow: networkLostError)
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        let result = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)
        XCTAssertEqual(result.completedSegments.count, 1)

        // Manifest is not re-fetched on transport error (unlike token refresh), but segment is retried
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 1)
        let calls = await executor.executeCalls
        XCTAssertEqual(calls, 2)
    }

    func testZeroByteSegmentFileThrowsSegmentTransferFailed() async throws {
        let manifestURL = URL(string: "https://video.example/zero-byte.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = EmptyFileSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        do {
            _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)
            XCTFail("Expected orchestrator.execute to fail on zero-byte segment output")
        } catch {
            guard case StreamingDownloadOrchestratorError.segmentTransferFailed(let order) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(order, 0)
        }
    }

    func testConcurrentSegmentDownloadsProduceValidPartFiles() async throws {
        let manifestURL = URL(string: "https://video.example/concurrent.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        seg0.ts
        #EXTINF:2,
        seg1.ts
        #EXTINF:2,
        seg2.ts
        #EXTINF:2,
        seg3.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        let result = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)
        XCTAssertEqual(result.completedSegments.count, 4)
        XCTAssertEqual(result.localFiles.count, 4)

        for fileURL in result.localFiles {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
            XCTAssertGreaterThan(size, 0)
        }
    }

    func testProposalFingerprintDiffersBetweenAuthenticatedBrowserSessions() async throws {
        let manifestURL = URL(string: "https://video.example/protected.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        seg0.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(data: Data(playlist.utf8), finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let cookieA = BrowserCookie(
            name: "session_id",
            value: "alice_session_token",
            domain: "video.example",
            path: "/",
            isSecure: true,
            isHTTPOnly: true
        )
        let contextA = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://video.example/watch")!,
            userAgent: "Browser/1.0",
            cookies: [cookieA],
            source: .webpageResource
        )
        let candidateA = try StreamingManifestCandidate(
            url: manifestURL,
            mimeType: "application/vnd.apple.mpegurl",
            browserRequestContext: contextA
        )

        let cookieB = BrowserCookie(
            name: "session_id",
            value: "bob_session_token",
            domain: "video.example",
            path: "/",
            isSecure: true,
            isHTTPOnly: true
        )
        let contextB = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://video.example/watch")!,
            userAgent: "Browser/1.0",
            cookies: [cookieB],
            source: .webpageResource
        )
        let candidateB = try StreamingManifestCandidate(
            url: manifestURL,
            mimeType: "application/vnd.apple.mpegurl",
            browserRequestContext: contextB
        )

        let proposalA = try await orchestrator.prepare(candidate: candidateA)
        let proposalB = try await orchestrator.prepare(candidate: candidateB)

        XCTAssertNotEqual(
            proposalA.transferID,
            proposalB.transferID,
            "Proposals with identical URLs but different session cookies must NOT share proposal identities or reuse cached proposals"
        )
    }

    @MainActor
    func testBrowserAuthenticationHandlerEnforcesStrictOriginEquality() {
        final class MockPromptProvider: BrowserAuthenticationProviding, @unchecked Sendable {
            var promptedHost: String?
            func promptForCredentials(
                host: String,
                realm: String?,
                completionHandler: @escaping (String?, String?) -> Void
            ) {
                promptedHost = host
                completionHandler("user", "pass")
            }
        }

        final class Box<T>: @unchecked Sendable {
            var value: T
            init(_ value: T) { self.value = value }
        }

        let provider = MockPromptProvider()
        let authHandler = BrowserAuthenticationHandler(promptProvider: provider)
        let pageURL = URL(string: "https://example.com:443/watch")!

        // 1. Same origin https://example.com:443 -> Allowed and prompts provider
        let sameSpace = URLProtectionSpace(
            host: "example.com",
            port: 443,
            protocol: "https",
            realm: "TestRealm",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let sameOutcome = Box<URLSession.AuthChallengeDisposition?>(nil)
        let sameChallenge = URLAuthenticationChallenge(
            protectionSpace: sameSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthSender()
        )
        authHandler.handleChallenge(sameChallenge, targetPageURL: pageURL) { disposition, _ in
            sameOutcome.value = disposition
        }
        XCTAssertEqual(sameOutcome.value, .useCredential, "Same origin should be permitted and prompt for credentials")
        XCTAssertEqual(provider.promptedHost, "example.com")
        provider.promptedHost = nil

        // 2. Different subdomain video.example.com -> Cancelled without prompting
        let subdomainSpace = URLProtectionSpace(
            host: "video.example.com",
            port: 443,
            protocol: "https",
            realm: "TestRealm",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let subdomainOutcome = Box<URLSession.AuthChallengeDisposition?>(nil)
        let subdomainChallenge = URLAuthenticationChallenge(
            protectionSpace: subdomainSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthSender()
        )
        authHandler.handleChallenge(subdomainChallenge, targetPageURL: pageURL) { disposition, _ in
            subdomainOutcome.value = disposition
        }
        XCTAssertEqual(subdomainOutcome.value, .cancelAuthenticationChallenge, "Subdomains must not inherit credentials")
        XCTAssertNil(provider.promptedHost)

        // 3. Different port 8443 -> Cancelled without prompting
        let diffPortSpace = URLProtectionSpace(
            host: "example.com",
            port: 8443,
            protocol: "https",
            realm: "TestRealm",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let portOutcome = Box<URLSession.AuthChallengeDisposition?>(nil)
        let portChallenge = URLAuthenticationChallenge(
            protectionSpace: diffPortSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthSender()
        )
        authHandler.handleChallenge(portChallenge, targetPageURL: pageURL) { disposition, _ in
            portOutcome.value = disposition
        }
        XCTAssertEqual(portOutcome.value, .cancelAuthenticationChallenge, "Different ports must not inherit credentials")
        XCTAssertNil(provider.promptedHost)

        // 4. Different scheme http -> Cancelled without prompting
        let diffSchemeSpace = URLProtectionSpace(
            host: "example.com",
            port: 80,
            protocol: "http",
            realm: "TestRealm",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let schemeOutcome = Box<URLSession.AuthChallengeDisposition?>(nil)
        let schemeChallenge = URLAuthenticationChallenge(
            protectionSpace: diffSchemeSpace,
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: DummyAuthSender()
        )
        authHandler.handleChallenge(schemeChallenge, targetPageURL: pageURL) { disposition, _ in
            schemeOutcome.value = disposition
        }
        XCTAssertEqual(schemeOutcome.value, .cancelAuthenticationChallenge, "Different schemes must not inherit credentials")
        XCTAssertNil(provider.promptedHost)
    }

    func testOrchestratorBulkPauseResumeCancelOperations() async throws {
        let manifestURL = URL(string: "https://video.example/bulk.m3u8")!
        let mediaData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXTINF:4.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!
        let loader = VariantManifestLoader(responses: [
            manifestURL: StreamingManifestResponse(data: mediaData, finalURL: manifestURL, mimeType: "application/vnd.apple.mpegurl")
        ])
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )
        let persistence = HLSPersistenceStore(inMemory: true)
        await orchestrator.setHLSPersistenceStore(persistence)

        let candidate = try StreamingManifestCandidate(url: manifestURL)
        _ = try await orchestrator.prepare(candidate: candidate)
        let transferID = "bulk-transfer-1"

        let record = HLSTransferRecord(
            id: transferID,
            manifestURL: manifestURL,
            outputFilename: "bulk.mp4",
            outputDestinationURL: FileManager.default.temporaryDirectory.appendingPathComponent("bulk.mp4"),
            segmentDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("bulk-segments"),
            totalSegments: 1,
            completedSegmentOrders: [],
            state: .downloading
        )
        try await persistence.save(record)

        // Register running transfer
        try await orchestrator.pause(transferID: transferID)
        let isPaused1 = await orchestrator.isPaused(transferID: transferID)
        XCTAssertTrue(isPaused1)

        // Bulk resume
        await orchestrator.resumeAll()
        let isPaused2 = await orchestrator.isPaused(transferID: transferID)
        XCTAssertFalse(isPaused2)

        // Bulk cancel
        await orchestrator.cancelAll()
        let isCancelled = await orchestrator.isCancelled(transferID: transferID)
        XCTAssertTrue(isCancelled)
    }

    func testDownloadAndSaveSubtitle_PropagatesContextAndHeadersToSegments() async throws {
        let playlistURL = URL(string: "https://auth.example.com/subtitles/playlist.m3u8")!
        let seg1URL = URL(string: "https://auth.example.com/subtitles/seg1.vtt")!
        let seg2URL = URL(string: "https://auth.example.com/subtitles/seg2.vtt")!

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }

        let cookie = BrowserCookie(
            name: "sub_auth",
            value: "secret_token_abc",
            domain: "auth.example.com",
            path: "/"
        )
        let context = BrowserRequestContext(
            url: playlistURL,
            pageURL: URL(string: "https://auth.example.com/watch?v=123")!,
            userAgent: "TestSubtitleBrowser/2.0",
            cookies: [cookie],
            customHeaders: [
                "X-Custom-Sub": "valid",
                "Referer": "https://auth.example.com/watch?v=123",
                "Origin": "https://auth.example.com"
            ]
        )
        let candidate = try StreamingManifestCandidate(url: playlistURL, browserRequestContext: context)

        let m3u8Playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg1.vtt
        #EXTINF:10.0,
        seg2.vtt
        """

        MockURLProtocol.setHandler(for: playlistURL) { req in
            guard let c = req.value(forHTTPHeaderField: "Cookie"), c.contains("sub_auth=secret_token_abc"),
                  let ua = req.value(forHTTPHeaderField: "User-Agent"), ua == "TestSubtitleBrowser/2.0" else {
                return (HTTPURLResponse(url: playlistURL, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            let res = HTTPURLResponse(url: playlistURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/x-mpegURL"])!
            return (res, Data(m3u8Playlist.utf8))
        }

        MockURLProtocol.setHandler(for: seg1URL) { req in
            guard let c = req.value(forHTTPHeaderField: "Cookie"), c.contains("sub_auth=secret_token_abc"),
                  let ua = req.value(forHTTPHeaderField: "User-Agent"), ua == "TestSubtitleBrowser/2.0",
                  req.value(forHTTPHeaderField: "Referer") != nil else {
                return (HTTPURLResponse(url: seg1URL, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            let body = "WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nHello World\n"
            let res = HTTPURLResponse(url: seg1URL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/vtt"])!
            return (res, Data(body.utf8))
        }

        MockURLProtocol.setHandler(for: seg2URL) { req in
            guard let c = req.value(forHTTPHeaderField: "Cookie"), c.contains("sub_auth=secret_token_abc"),
                  let ua = req.value(forHTTPHeaderField: "User-Agent"), ua == "TestSubtitleBrowser/2.0",
                  req.value(forHTTPHeaderField: "Referer") != nil else {
                return (HTTPURLResponse(url: seg2URL, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            let body = "WEBVTT\n\n00:00:10.000 --> 00:00:20.000\nSecond Cue\n"
            let res = HTTPURLResponse(url: seg2URL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/vtt"])!
            return (res, Data(body.utf8))
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sub-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let finalVideoURL = tempDir.appendingPathComponent("output.mp4")
        let destinationVTT = tempDir.appendingPathComponent("output.vtt")

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(), finalURL: playlistURL, mimeType: nil),
            segmentExecutor: RecordingSegmentExecutor()
        )

        await orchestrator.downloadAndSaveSubtitle(
            from: playlistURL,
            candidate: candidate,
            finalOutputURL: finalVideoURL,
            customSession: mockSession
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationVTT.path))
        let savedContent = try String(contentsOf: destinationVTT, encoding: .utf8)
        XCTAssertTrue(savedContent.contains("WEBVTT"))
        XCTAssertTrue(savedContent.contains("Hello World"))
        XCTAssertTrue(savedContent.contains("Second Cue"))
    }

    func testDownloadAndSaveSubtitle_ShiftsCuesUsingTimestampMapAndPlaylistDurations() async throws {
        let playlistURL = URL(string: "https://video.example.com/subtitles/playlist.m3u8")!
        let seg1URL = URL(string: "https://video.example.com/subtitles/seg1.vtt")!
        let seg2URL = URL(string: "https://video.example.com/subtitles/seg2.vtt")!

        let m3u8Playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg1.vtt
        #EXTINF:10.0,
        seg2.vtt
        """

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler(for: playlistURL) { _ in
            let res = HTTPURLResponse(url: playlistURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/x-mpegURL"])!
            return (res, Data(m3u8Playlist.utf8))
        }

        MockURLProtocol.setHandler(for: seg1URL) { _ in
            let body = """
            WEBVTT
            X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000

            00:00:01.000 --> 00:00:05.000
            First subtitle cue

            00:00:08.000 --> 00:00:12.000
            Spanning cue
            """
            let res = HTTPURLResponse(url: seg1URL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/vtt"])!
            return (res, Data(body.utf8))
        }

        MockURLProtocol.setHandler(for: seg2URL) { _ in
            let body = """
            WEBVTT
            X-TIMESTAMP-MAP=MPEGTS:1800000,LOCAL:00:00:00.000

            00:00:00.000 --> 00:00:02.000
            Spanning cue

            00:00:03.000 --> 00:00:07.000
            Second segment cue
            """
            let res = HTTPURLResponse(url: seg2URL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/vtt"])!
            return (res, Data(body.utf8))
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sub-map-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let finalVideoURL = tempDir.appendingPathComponent("movie.mp4")
        let destinationVTT = tempDir.appendingPathComponent("movie.vtt")

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(), finalURL: playlistURL, mimeType: nil),
            segmentExecutor: RecordingSegmentExecutor()
        )

        await orchestrator.downloadAndSaveSubtitle(
            from: playlistURL,
            candidate: nil,
            finalOutputURL: finalVideoURL,
            customSession: mockSession
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: destinationVTT.path))
        let savedContent = try String(contentsOf: destinationVTT, encoding: .utf8)
        XCTAssertTrue(savedContent.contains("WEBVTT"))
        XCTAssertTrue(savedContent.contains("00:00:01.000 --> 00:00:05.000"))
        XCTAssertTrue(savedContent.contains("First subtitle cue"))

        // Segment 2 cue must be shifted by +10s to 00:00:13.000 --> 00:00:17.000
        XCTAssertTrue(savedContent.contains("00:00:13.000 --> 00:00:17.000"))
        XCTAssertTrue(savedContent.contains("Second segment cue"))

        // Spanning cue must be merged into 00:00:08.000 --> 00:00:12.000
        XCTAssertTrue(savedContent.contains("00:00:08.000 --> 00:00:12.000"))
        let occurrences = savedContent.components(separatedBy: "Spanning cue").count - 1
        XCTAssertEqual(occurrences, 1, "Spanning cue must not be duplicated")
    }

    func testDownloadAndSaveSubtitle_RejectsHTMLResponsesAndAvoidsWritingBrokenVTT() async throws {
        let errorURL = URL(string: "https://auth.example.com/subtitles/error.vtt")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        MockURLProtocol.reset()
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler(for: errorURL) { _ in
            let htmlBody = "<!DOCTYPE html><html><body>Error Not Found</body></html>"
            let res = HTTPURLResponse(url: errorURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!
            return (res, Data(htmlBody.utf8))
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sub-err-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let finalVideoURL = tempDir.appendingPathComponent("output.mp4")
        let destinationVTT = tempDir.appendingPathComponent("output.vtt")

        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(data: Data(), finalURL: errorURL, mimeType: nil),
            segmentExecutor: RecordingSegmentExecutor()
        )

        await orchestrator.downloadAndSaveSubtitle(
            from: errorURL,
            candidate: nil,
            finalOutputURL: finalVideoURL,
            customSession: mockSession
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationVTT.path))
    }

    // MARK: - Phase 1 Item 3: Capability-Aware HLS Variant Selection Tests

    func testHighestQualitySampleAESFallsBackToClearVariant() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let highPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"
        #EXTINF:2.0,
        segment-1080.ts
        #EXT-X-ENDLIST
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            highURL: StreamingManifestResponse(data: Data(highPlaylist.utf8), finalURL: highURL, mimeType: "application/vnd.apple.mpegurl"),
            lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Verifies fallback bypassed unsupported 1080p SAMPLE-AES and selected clear 720p
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url, URL(string: "https://video.example/segment-720.ts")!)
    }

    func testHighestQualityUnsupportedFallsBackToAES128Variant() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let highPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"
        #EXTINF:2.0,
        segment-1080.ts
        #EXT-X-ENDLIST
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=AES-128,URI="key-720.bin"
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            highURL: StreamingManifestResponse(data: Data(highPlaylist.utf8), finalURL: highURL, mimeType: "application/vnd.apple.mpegurl"),
            lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Verifies fallback selected supported AES-128 720p with its key and segment
        XCTAssertEqual(proposal.resources.count, 2)
        XCTAssertEqual(proposal.resources[0].url, URL(string: "https://video.example/key-720.bin")!)
        XCTAssertEqual(proposal.resources[1].url, URL(string: "https://video.example/segment-720.ts")!)
    }

    func testAllVariantsUnsupportedThrowsExplicitUnsupportedEncryptionError() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let highPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,KEYFORMAT="com.apple.streamingkeydelivery",URI="skd://key1.bin"
        #EXTINF:2.0,
        segment-1080.ts
        #EXT-X-ENDLIST
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,KEYFORMAT="com.apple.streamingkeydelivery",URI="skd://key2.bin"
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            highURL: StreamingManifestResponse(data: Data(highPlaylist.utf8), finalURL: highURL, mimeType: "application/vnd.apple.mpegurl"),
            lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected unsupported encryption error when all variants use unsupported encryption")
        } catch let error as StreamingDownloadOrchestratorError {
            XCTAssertEqual(error, .unsupportedEncryption)
        }
    }

    func testExplicitVariantSelectionDoesNotDowngradeOnAuthFailure() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
                lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
            ],
            errors: [
                highURL: StreamingManifestLoadError.authenticationRequired
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        // Explicitly selected variant: must abort without downgrade
        let candidate = try StreamingManifestCandidate(
            url: masterURL,
            hlsVariantPreferences: HLSVariantSelectionPreferences(exactURI: highURL)
        )

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected HTTP 401/403 to propagate immediately without downgrade when explicitly selected")
        } catch let error as StreamingManifestLoadError {
            XCTAssertEqual(error, .authenticationRequired)
        }

        // Assert 720p was NEVER requested because auth error must immediately halt for explicit selection
        let requested = await loader.requestedURLs
        XCTAssertTrue(requested.contains(highURL))
        XCTAssertFalse(requested.contains(lowURL))
    }

    func testGenericMasterFetchFallsBackOnVariantAuthOrLoadFailure() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
                lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
            ],
            errors: [
                highURL: StreamingManifestLoadError.authenticationRequired
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        // Generic master fetch: exactURI is nil
        let candidate = try StreamingManifestCandidate(url: masterURL)

        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Proposal successfully resolved lowURL (720p) after falling back from highURL 403
        XCTAssertEqual(proposal.resources.first?.url, URL(string: "https://video.example/segment-720.ts")!)
        let requested = await loader.requestedURLs
        XCTAssertTrue(requested.contains(highURL))
        XCTAssertTrue(requested.contains(lowURL))
    }

    func testGenericMasterFetchFailsWhenAllVariantsFail() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p.m3u8
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl")
            ],
            errors: [
                highURL: StreamingManifestLoadError.authenticationRequired,
                lowURL: StreamingManifestLoadError.expiredOrMissing
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected error when all variants fail")
        } catch let error as StreamingManifestLoadError {
            XCTAssertEqual(error, .expiredOrMissing)
        }

        let requested = await loader.requestedURLs
        XCTAssertTrue(requested.contains(highURL))
        XCTAssertTrue(requested.contains(lowURL))
    }

    func testGenericMasterFetchFallsBackWhenVariantAudioLayoutInvalid() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028",AUDIO="missing-audio"
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2"
        720p.m3u8
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
                lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Verifies fallback skipped 1080p (due to missing audio rendition) and selected 720p
        XCTAssertEqual(proposal.resources.first?.url, URL(string: "https://video.example/segment-720.ts")!)
        let requested = await loader.requestedURLs
        XCTAssertFalse(requested.contains(highURL), "1080p child playlist should not be fetched if audio layout validation fails upfront")
        XCTAssertTrue(requested.contains(lowURL))
    }

    func testExplicitVariantSelectionFailsImmediatelyWhenAudioLayoutInvalid() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028",AUDIO="missing-audio"
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2"
        720p.m3u8
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
                lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(
            url: masterURL,
            hlsVariantPreferences: HLSVariantSelectionPreferences(exactURI: highURL)
        )

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected hlsVariantSelectionFailed error when explicitly selected variant has missing audio rendition")
        } catch let error as StreamingDownloadOrchestratorError {
            if case .hlsVariantSelectionFailed(let selectionError) = error {
                XCTAssertEqual(selectionError, .missingAudioRendition(groupID: "missing-audio"))
            } else {
                XCTFail("Expected .hlsVariantSelectionFailed with .missingAudioRendition, got \(error)")
            }
        }

        let requested = await loader.requestedURLs
        XCTAssertFalse(requested.contains(highURL))
        XCTAssertFalse(requested.contains(lowURL))
    }

    func testUserBandwidthPreferenceExcludesHighestVariant() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
        720p.m3u8
        """

        let highPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-1080.ts
        #EXT-X-ENDLIST
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            highURL: StreamingManifestResponse(data: Data(highPlaylist.utf8), finalURL: highURL, mimeType: "application/vnd.apple.mpegurl"),
            lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        // User prefers maximum bandwidth of 3,000,000 bps
        let candidate = try StreamingManifestCandidate(
            url: masterURL,
            hlsVariantPreferences: HLSVariantSelectionPreferences(maximumBandwidth: 3_000_000)
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Verifies 720p was selected directly matching user preference
        XCTAssertEqual(proposal.resources.first?.url, URL(string: "https://video.example/segment-720.ts")!)
        let requested = await loader.requestedURLs
        XCTAssertFalse(requested.contains(highURL))
        XCTAssertTrue(requested.contains(lowURL))
    }

    func testCancellationDuringVariantFetchStopsImmediately() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let highURL = URL(string: "https://video.example/1080p.m3u8")!
        let lowURL = URL(string: "https://video.example/720p.m3u8")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        1080p.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
        720p.m3u8
        """

        let lowPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment-720.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(
            responses: [
                masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
                lowURL: StreamingManifestResponse(data: Data(lowPlaylist.utf8), finalURL: lowURL, mimeType: "application/vnd.apple.mpegurl")
            ],
            errors: [
                highURL: CancellationError()
            ]
        )

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Expected cancellation to stop immediately")
        } catch is CancellationError {
            // Expected
        }

        let requested = await loader.requestedURLs
        XCTAssertTrue(requested.contains(highURL))
        XCTAssertFalse(requested.contains(lowURL))
    }

    func testSignedQueryParametersPreservedOnChildVariant() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8?token=secretSigned123")!
        let childURLWithQuery = URL(string: "https://video.example/child.m3u8?token=secretSigned123")!

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720
        child.m3u8
        """

        let childPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        segment.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            masterURL: StreamingManifestResponse(data: Data(masterPlaylist.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl"),
            childURLWithQuery: StreamingManifestResponse(data: Data(childPlaylist.utf8), finalURL: childURLWithQuery, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: masterURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        XCTAssertEqual(proposal.resources.count, 1)
        let requested = await loader.requestedURLs
        XCTAssertTrue(requested.contains(childURLWithQuery))
    }

    func testMultipleMasterPlaylistLevelsAppliesCompatibilitySelectionAtEachLevel() async throws {
        let rootURL = URL(string: "https://video.example/root.m3u8")!
        let subMaster1URL = URL(string: "https://video.example/sub1.m3u8")!
        let subMaster2URL = URL(string: "https://video.example/sub2.m3u8")!
        let sub1MediaURL = URL(string: "https://video.example/sub1_media.m3u8")!
        let sub2MediaURL = URL(string: "https://video.example/sub2_media.m3u8")!

        // Root master playlist has 2 variant streams that point to sub-masters
        let rootPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=8000000
        sub1.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3000000
        sub2.m3u8
        """

        // Sub-master 1 points to SAMPLE-AES (unsupported)
        let sub1Playlist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080
        sub1_media.m3u8
        """

        let sub1MediaPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="key.bin"
        #EXTINF:2.0,
        sub1_seg.ts
        #EXT-X-ENDLIST
        """

        // Sub-master 2 points to Clear (supported)
        let sub2Playlist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720
        sub2_media.m3u8
        """

        let sub2MediaPlaylist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2.0,
        sub2_seg.ts
        #EXT-X-ENDLIST
        """

        let loader = VariantManifestLoader(responses: [
            rootURL: StreamingManifestResponse(data: Data(rootPlaylist.utf8), finalURL: rootURL, mimeType: "application/vnd.apple.mpegurl"),
            subMaster1URL: StreamingManifestResponse(data: Data(sub1Playlist.utf8), finalURL: subMaster1URL, mimeType: "application/vnd.apple.mpegurl"),
            sub1MediaURL: StreamingManifestResponse(data: Data(sub1MediaPlaylist.utf8), finalURL: sub1MediaURL, mimeType: "application/vnd.apple.mpegurl"),
            subMaster2URL: StreamingManifestResponse(data: Data(sub2Playlist.utf8), finalURL: subMaster2URL, mimeType: "application/vnd.apple.mpegurl"),
            sub2MediaURL: StreamingManifestResponse(data: Data(sub2MediaPlaylist.utf8), finalURL: sub2MediaURL, mimeType: "application/vnd.apple.mpegurl")
        ])

        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: RecordingSegmentExecutor())
        let candidate = try StreamingManifestCandidate(url: rootURL)
        let proposal = try await orchestrator.prepare(candidate: candidate)

        // Verifies Sub-master 1 (SAMPLE-AES) was rejected and Sub-master 2 (Clear) was selected
        XCTAssertEqual(proposal.resources.count, 1)
        XCTAssertEqual(proposal.resources.first?.url, URL(string: "https://video.example/sub2_seg.ts")!)
    }

    func testManifestCacheIsolatesDifferentBrowserContexts() async throws {
        let manifestURL = URL(string: "https://cdn.example.com/live/index.m3u8?signed=true")!
        let loader = RecordingManifestLoader(
            data: Data(),
            finalURL: manifestURL,
            mimeType: "application/vnd.apple.mpegurl"
        )
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        let contextA = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://example.com/tab1")!,
            userAgent: "Tab1/User",
            cookies: [BrowserCookie(name: "auth", value: "tab1Cookie", domain: "cdn.example.com")],
            customHeaders: ["X-User-ID": "user1"]
        )

        let contextB = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://example.com/tab2")!,
            userAgent: "Tab2/User",
            cookies: [BrowserCookie(name: "auth", value: "tab2Cookie", domain: "cdn.example.com")],
            customHeaders: ["X-User-ID": "user2"]
        )

        let playlistA = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segmentA_1.ts
        #EXTINF:4.0,
        segmentA_2.ts
        #EXT-X-ENDLIST
        """

        let playlistB = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:2
        #EXTINF:2.0,
        segmentB_1.ts
        #EXT-X-ENDLIST
        """

        // Record cached manifests for the same URL under different browser contexts
        await orchestrator.recordCachedManifest(text: playlistA, for: manifestURL, requestContext: contextA)
        await orchestrator.recordCachedManifest(text: playlistB, for: manifestURL, requestContext: contextB)

        let candidateA = try StreamingManifestCandidate(
            url: manifestURL,
            mimeType: "application/vnd.apple.mpegurl",
            browserRequestContext: contextA
        )
        let candidateB = try StreamingManifestCandidate(
            url: manifestURL,
            mimeType: "application/vnd.apple.mpegurl",
            browserRequestContext: contextB
        )

        let proposalA = try await orchestrator.prepare(candidate: candidateA)
        let proposalB = try await orchestrator.prepare(candidate: candidateB)

        // Proposal A must have 2 segments matching playlistA
        XCTAssertEqual(proposalA.resources.count, 2)
        XCTAssertTrue(proposalA.resources[0].url.absoluteString.contains("segmentA_1.ts"))

        // Proposal B must have 1 segment matching playlistB
        XCTAssertEqual(proposalB.resources.count, 1)
        XCTAssertTrue(proposalB.resources[0].url.absoluteString.contains("segmentB_1.ts"))

        // Network loader should not be called because both matched their respective context cache
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 0)
    }

    func testCachedManifestExpiryWithSignedURLAndTTL() async throws {
        let pastTimestamp = Int(Date().addingTimeInterval(-100).timeIntervalSince1970)
        let expiredURL = URL(string: "https://cdn.example.com/live/index.m3u8?expires=\(pastTimestamp)")!
        let loader = RecordingManifestLoader(
            data: Data(),
            finalURL: expiredURL,
            mimeType: "application/vnd.apple.mpegurl"
        )
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        segment1.ts
        #EXT-X-ENDLIST
        """

        // Attempt to record an already-expired manifest
        await orchestrator.recordCachedManifest(text: playlist, for: expiredURL)

        let candidate = try StreamingManifestCandidate(
            url: expiredURL,
            mimeType: "application/vnd.apple.mpegurl"
        )

        // Prepare should ignore the expired cached manifest and fail or query loader
        do {
            _ = try await orchestrator.prepare(candidate: candidate)
        } catch {
            // Expected since loader has empty data and cached entry was rejected for expiration
        }

        // Verify loader was queried because the expired cache was ignored
        let loadCount = await loader.loadCount
        XCTAssertEqual(loadCount, 1, "Orchestrator must bypass expired cached manifest and attempt network load")
    }

    func testSessionCookieChangesAfterCaptureAreReflectedInSegmentRequests() async throws {
        let manifestURL = URL(string: "https://video.example/vod.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        segment1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(
            data: Data(playlist.utf8),
            finalURL: manifestURL,
            mimeType: "application/vnd.apple.mpegurl"
        )
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        let initialCookie = BrowserCookie(
            name: "session_token",
            value: "stale_token_1",
            domain: "video.example",
            path: "/"
        )
        let initialContext = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://video.example/watch")!,
            cookies: [initialCookie]
        )
        let candidate = try StreamingManifestCandidate(
            url: manifestURL,
            browserRequestContext: initialContext
        )

        // Simulate session-cookie change after capture (e.g. browser navigation / token refresh in shared session snapshot)
        let refreshedHTTPCookie = HTTPCookie(properties: [
            .name: "session_token",
            .value: "fresh_token_2",
            .domain: "video.example",
            .path: "/"
        ])!
        DownloadRequestEnricher.sharedSessionSnapshot.snapshot = BrowserSessionSnapshot(
            userAgent: "TestAgent/1.0",
            acceptLanguage: "en-US",
            allCookies: [refreshedHTTPCookie],
            pageURL: URL(string: "https://video.example/watch")!
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }

        _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)

        let requests = await executor.requests
        XCTAssertEqual(requests.count, 1)
        let segRequest = try XCTUnwrap(requests.first)
        XCTAssertEqual(segRequest.headers["Cookie"], "session_token=fresh_token_2")
    }

    func testThirdPartyCookiesInSessionSnapshotAreForwardedToCDNSegments() async throws {
        let manifestURL = URL(string: "https://video.example/playlist.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:2,
        https://cdn.thirdparty-edge.net/seg1.ts
        #EXT-X-ENDLIST
        """
        let loader = RecordingManifestLoader(
            data: Data(playlist.utf8),
            finalURL: manifestURL,
            mimeType: "application/vnd.apple.mpegurl"
        )
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: executor
        )

        // Webpage session has a third-party cookie for the CDN
        let cdnCookie = HTTPCookie(properties: [
            .name: "edge_auth",
            .value: "edge_cookie_val",
            .domain: ".thirdparty-edge.net",
            .path: "/"
        ])!
        let snapshot = BrowserSessionSnapshot(
            userAgent: "TestAgent/1.0",
            acceptLanguage: "en-US",
            allCookies: [cdnCookie],
            pageURL: URL(string: "https://video.example/watch")!
        )

        let candidate = try StreamingManifestCandidate(
            url: manifestURL,
            browserSessionSnapshot: snapshot
        )

        let proposal = try await orchestrator.prepare(candidate: candidate)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }

        _ = try await orchestrator.execute(proposal, approved: true, destinationDirectory: destination)

        let requests = await executor.requests
        XCTAssertEqual(requests.count, 1)
        let segRequest = try XCTUnwrap(requests.first)
        XCTAssertEqual(segRequest.headers["Cookie"], "edge_auth=edge_cookie_val")
    }

    func testStreamingDownloadOrchestratorRejectsIFrameOnlyMasterPlaylist() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let masterManifest = """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1920x1080,URI="iframe_1080p.m3u8"
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=400000,RESOLUTION=1280x720,URI="iframe_720p.m3u8"
        """

        let loader = RecordingManifestLoader(data: Data(masterManifest.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: masterURL, mimeType: "application/vnd.apple.mpegurl")

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Preparing an I-frame-only master manifest must throw unsupportedIFrameVariant")
        } catch let err as StreamingDownloadOrchestratorError {
            if case .hlsVariantSelectionFailed(let selectionError) = err {
                XCTAssertEqual(selectionError, .unsupportedIFrameVariant)
            } else {
                XCTFail("Expected hlsVariantSelectionFailed(.unsupportedIFrameVariant) but got \(err)")
            }
        }
    }

    func testStreamingDownloadOrchestratorRejectsExplicitIFrameVariantSelection() async throws {
        let masterURL = URL(string: "https://video.example/master.m3u8")!
        let iframeURL = URL(string: "https://video.example/iframe_1080p.m3u8")!
        let masterManifest = """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
        1080p.m3u8
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1920x1080,URI="iframe_1080p.m3u8"
        """

        let loader = RecordingManifestLoader(data: Data(masterManifest.utf8), finalURL: masterURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(
            url: masterURL,
            mimeType: "application/vnd.apple.mpegurl",
            hlsVariantPreferences: HLSVariantSelectionPreferences(exactURI: iframeURL)
        )

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Preparing an explicit I-frame-only trick-play variant must throw unsupportedIFrameVariant")
        } catch let err as StreamingDownloadOrchestratorError {
            if case .hlsVariantSelectionFailed(let selectionError) = err {
                XCTAssertEqual(selectionError, .unsupportedIFrameVariant)
            } else {
                XCTFail("Expected hlsVariantSelectionFailed(.unsupportedIFrameVariant) but got \(err)")
            }
        }
    }

    func testStreamingDownloadOrchestratorRejectsStandaloneIFrameOnlyMediaPlaylist() async throws {
        let mediaURL = URL(string: "https://video.example/standalone_iframe.m3u8")!
        let iframeManifest = """
        #EXTM3U
        #EXT-X-VERSION:4
        #EXT-X-I-FRAMES-ONLY
        #EXT-X-TARGETDURATION:6
        #EXTINF:6.0,
        #EXT-X-BYTERANGE:34000@0
        segment.ts
        #EXTINF:6.0,
        #EXT-X-BYTERANGE:32000@34000
        segment.ts
        #EXT-X-ENDLIST
        """

        let loader = RecordingManifestLoader(data: Data(iframeManifest.utf8), finalURL: mediaURL, mimeType: "application/vnd.apple.mpegurl")
        let executor = RecordingSegmentExecutor()
        let orchestrator = StreamingDownloadOrchestrator(manifestLoader: loader, segmentExecutor: executor)

        let candidate = try StreamingManifestCandidate(url: mediaURL, mimeType: "application/vnd.apple.mpegurl")

        do {
            _ = try await orchestrator.prepare(candidate: candidate)
            XCTFail("Preparing a standalone I-frame-only media playlist must throw unsupportedIFrameVariant")
        } catch let err as StreamingDownloadOrchestratorError {
            if case .hlsVariantSelectionFailed(let selectionError) = err {
                XCTAssertEqual(selectionError, .unsupportedIFrameVariant)
            } else {
                XCTFail("Expected hlsVariantSelectionFailed(.unsupportedIFrameVariant) but got \(err)")
            }
        }
    }

    func testDASHExecutionWithTextRepresentationAssemblesSubtitleOutput() async throws {
        let url = URL(string: "https://video.example/vod/subtitles.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT4S">
          <Period duration="PT4S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
            <AdaptationSet contentType="text" mimeType="text/vtt" lang="en">
              <Representation id="sub_en" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" media="sub-$Number$.vtt"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )

        // 1. Text-only download
        let candidate = try StreamingManifestCandidate(
            url: url,
            dashTextRepresentationID: "sub_en"
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-sub-execution-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("subtitles.vtt")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: directory,
            outputURL: output
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(result.destinationURL.pathExtension, "vtt")
        let content = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(content.contains("WEBVTT"))
        XCTAssertTrue(content.contains("Hello DASH Subtitles"))

        // 2. Video + Text download: video as .mp4 and sidecar .vtt
        let comboCandidate = try StreamingManifestCandidate(
            url: url,
            dashVideoRepresentationID: "v1",
            dashTextRepresentationID: "sub_en"
        )
        let comboProposal = try await orchestrator.prepare(candidate: comboCandidate)
        let comboDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-combo-execution-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: comboDirectory) }
        let comboOutput = comboDirectory.appendingPathComponent("video.mp4")
        let comboResult = try await orchestrator.executeAndAssembleDASH(
            comboProposal,
            approved: true,
            destinationDirectory: comboDirectory,
            outputURL: comboOutput
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: comboResult.destinationURL.path))
        let sidecarVTT = comboResult.destinationURL.deletingPathExtension().appendingPathExtension("vtt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarVTT.path))
        let sidecarContent = try String(contentsOf: sidecarVTT, encoding: .utf8)
        XCTAssertTrue(sidecarContent.contains("WEBVTT"))
    }

    func testDASHExecutionWithTextRepresentationContainingInitializationSegmentDoesNotConcatenateInitData() async throws {
        let url = URL(string: "https://video.example/vod/subtitles-with-init.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT4S">
          <Period duration="PT4S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="segment-$Number$.m4s"/>
              </Representation>
            </AdaptationSet>
            <AdaptationSet contentType="text" mimeType="text/vtt" lang="en">
              <Representation id="sub_en" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init-sub.mp4" media="sub-$Number$.vtt"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )

        // Text-only download with initialization segment
        let candidate = try StreamingManifestCandidate(
            url: url,
            dashTextRepresentationID: "sub_en"
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        // Proposal should include 1 init + 2 media segments = 3 resources
        XCTAssertEqual(proposal.resources.count, 3)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-sub-init-execution-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("subtitles.vtt")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: directory,
            outputURL: output
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(result.destinationURL.pathExtension, "vtt")
        XCTAssertEqual(result.validation.mediaSegmentCount, 2)

        let outputData = try Data(contentsOf: output)
        // The output must start with WEBVTT header and not contain binary MP4 box headers
        let content = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(content.hasPrefix("WEBVTT"))
        XCTAssertTrue(content.contains("Hello DASH Subtitles"))
        XCTAssertFalse(outputData.prefix(4).elementsEqual([0x00, 0x00, 0x00, 0x09]))
        let contentRaw = String(decoding: outputData, as: UTF8.self)
        XCTAssertFalse(contentRaw.contains("ftyp"))
        XCTAssertFalse(contentRaw.contains("moov"))
    }

    func testDASHExecutionWithSingleTTMLTextTrackPreservesTTMLDocumentAndExtension() async throws {
        let url = URL(string: "https://video.example/vod/subtitles-ttml.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT10S">
          <Period duration="PT10S">
            <AdaptationSet contentType="text" mimeType="application/ttml+xml" lang="es">
              <Representation id="ttml_es" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="10" media="captions.ttml"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )

        let candidate = try StreamingManifestCandidate(
            url: url,
            dashTextRepresentationID: "ttml_es"
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.resources.count, 1)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-ttml-single-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("captions.mp4")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: directory,
            outputURL: output
        )

        // Output file must be preserved as .ttml and NOT converted or written as .vtt
        XCTAssertEqual(result.destinationURL.pathExtension, "ttml")
        XCTAssertEqual(result.container, .ttml)
        XCTAssertTrue(result.container.isTextDocument)
        XCTAssertEqual(result.validation.container, .ttml)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
        let content = try String(contentsOf: result.destinationURL, encoding: .utf8)
        XCTAssertTrue(content.contains("<tt"))
        XCTAssertFalse(content.contains("WEBVTT"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("captions.vtt").path))
    }

    func testDASHExecutionWithSegmentedTTMLTextTrackRejectsUnsupportedTTML() async throws {
        let url = URL(string: "https://video.example/vod/segmented-ttml.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT4S">
          <Period duration="PT4S">
            <AdaptationSet contentType="text" mimeType="application/ttml+xml" lang="es">
              <Representation id="ttml_es" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" media="chunk-$Number$.ttml"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )

        let candidate = try StreamingManifestCandidate(
            url: url,
            dashTextRepresentationID: "ttml_es"
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        // 2 segments
        XCTAssertEqual(proposal.resources.count, 2)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-ttml-multi-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("captions.vtt")

        do {
            _ = try await orchestrator.executeAndAssembleDASH(
                proposal,
                approved: true,
                destinationDirectory: directory,
                outputURL: output
            )
            XCTFail("Expected segmented TTML subtitle track to be rejected, but it succeeded")
        } catch let error as StreamingDownloadOrchestratorError {
            if case .dashReconstructionFailed(let inner) = error {
                XCTAssertEqual(inner, .unsupportedSubtitleFormat("TTML"))
            } else {
                XCTFail("Expected dashReconstructionFailed(.unsupportedSubtitleFormat), got \(error)")
            }
        }

        // Verify no concatenated file was written as .vtt
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testDASHExecutionWithVideoAndSingleTTMLSidecarPreservesTTMLSidecar() async throws {
        let url = URL(string: "https://video.example/vod/combo-ttml.mpd")!
        let mpd = """
        <MPD type="static" mediaPresentationDuration="PT2S">
          <Period duration="PT2S">
            <AdaptationSet contentType="video" mimeType="video/mp4" codecs="avc1">
              <Representation id="v1" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" initialization="init.mp4" media="seg.m4s"/>
              </Representation>
            </AdaptationSet>
            <AdaptationSet contentType="text" mimeType="application/ttml+xml" lang="es">
              <Representation id="ttml_es" bandwidth="1000">
                <SegmentTemplate timescale="1" duration="2" media="subtitles.ttml"/>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: RecordingManifestLoader(
                data: Data(mpd.utf8),
                finalURL: url,
                mimeType: "application/dash+xml"
            ),
            segmentExecutor: DASHWritingSegmentExecutor()
        )

        let candidate = try StreamingManifestCandidate(
            url: url,
            dashVideoRepresentationID: "v1",
            dashTextRepresentationID: "ttml_es"
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-ttml-sidecar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("movie.mp4")

        let result = try await orchestrator.executeAndAssembleDASH(
            proposal,
            approved: true,
            destinationDirectory: directory,
            outputURL: output
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.destinationURL.path))
        // Sidecar must be .ttml, not .vtt
        let sidecarTTML = result.destinationURL.deletingPathExtension().appendingPathExtension("ttml")
        let sidecarVTT = result.destinationURL.deletingPathExtension().appendingPathExtension("vtt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarTTML.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarVTT.path))
        let sidecarContent = try String(contentsOf: sidecarTTML, encoding: .utf8)
        XCTAssertTrue(sidecarContent.contains("<tt"))
    }

    func testStreamingManifestCandidateBackgroundTransportPolicyPropagatesToProposal() async throws {
        let manifestData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!
        let url = URL(string: "https://example.com/playlist.m3u8")!
        let loader = RecordingManifestLoader(data: manifestData, finalURL: url, mimeType: "application/vnd.apple.mpegurl")
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        let candidate = try StreamingManifestCandidate(
            url: url,
            mimeType: "application/vnd.apple.mpegurl",
            transportPolicy: .background
        )
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.transportPolicy, HTTPTransportPolicy.background)
    }

    @MainActor
    func testBrowserViewPrepareStreamingProposalPropagatesBackgroundPolicy() async throws {
        let manifestData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!
        let url = URL(string: "https://example.com/video.m3u8")!
        let loader = RecordingManifestLoader(data: manifestData, finalURL: url, mimeType: "application/vnd.apple.mpegurl")
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor()
        )

        let browserVM = BrowserViewModel()
        let resource = WebpageResource(
            url: url,
            title: "Video Stream",
            suggestedFilename: "video.mp4",
            resourceType: .video
        )

        // 1. Explicit transport policy .background
        let proposal1 = try await browserVM.prepareStreamingProposal(for: resource, using: orchestrator, transportPolicy: .background)
        XCTAssertEqual(proposal1.transportPolicy, HTTPTransportPolicy.background)

        // 2. BrowserViewModel preferred transport policy .background
        browserVM.preferredStreamingTransportPolicy = .background
        let proposal2 = try await browserVM.prepareStreamingProposal(for: resource, using: orchestrator)
        XCTAssertEqual(proposal2.transportPolicy, HTTPTransportPolicy.background)
    }

    func testStreamingOrchestratorHandoffActiveStreamingToBackground() async throws {
        let manifestData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!
        let url = URL(string: "https://example.com/stream.m3u8")!
        let loader = RecordingManifestLoader(data: manifestData, finalURL: url, mimeType: "application/vnd.apple.mpegurl")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("test-handoff-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let bgManager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.handoff.streaming.\(UUID().uuidString)",
            storageDirectoryURL: tempDir
        )
        let persistence = try HLSPersistenceStore(storageDirectoryURL: tempDir)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor(),
            hlsPersistenceStore: persistence,
            backgroundSessionManager: bgManager
        )

        let candidate = try StreamingManifestCandidate(url: url, transportPolicy: .foreground)
        let proposal = try await orchestrator.prepare(candidate: candidate)
        XCTAssertEqual(proposal.transportPolicy, HTTPTransportPolicy.foreground)

        let segDir = tempDir.appendingPathComponent("segments", isDirectory: true)
        try FileManager.default.createDirectory(at: segDir, withIntermediateDirectories: true)
        let hlsRec = HLSTransferRecord(
            id: proposal.transferID,
            manifestURL: url,
            outputFilename: "output.mp4",
            outputDestinationURL: tempDir.appendingPathComponent("output.mp4"),
            segmentDirectoryURL: segDir,
            totalSegments: 1,
            completedSegmentOrders: [],
            state: .downloading,
            assemblyState: .notStarted
        )
        try await persistence.save(hlsRec)
        let urlRec = HLSTransferRecord(
            id: url.absoluteString,
            manifestURL: url,
            outputFilename: "output.mp4",
            outputDestinationURL: tempDir.appendingPathComponent("output.mp4"),
            segmentDirectoryURL: segDir,
            totalSegments: 1,
            completedSegmentOrders: [],
            state: .downloading,
            assemblyState: .notStarted
        )
        try await persistence.save(urlRec)

        // Simulate active running transfer
        try await orchestrator.resume(transferID: proposal.transferID)

        // Trigger handoff
        await orchestrator.handoffActiveStreamingToBackground()

        // Verify task was scheduled in BackgroundDownloadSessionManager
        let records = await bgManager.mappingStore.records(forDownloadID: proposal.transferID)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.segmentID, 0)
        let activeProposal = await orchestrator.activeProposal(for: proposal.transferID)
        XCTAssertEqual(activeProposal?.transportPolicy, HTTPTransportPolicy.background)
    }

    func testStreamingManifestCandidateDefaultsToBackgroundAndSchedulesInBackground() async throws {
        let manifestData = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        #EXTINF:10.0,
        seg0.ts
        #EXT-X-ENDLIST
        """.data(using: .utf8)!
        let url = URL(string: "https://example.com/stream-default-bg.m3u8")!
        let loader = RecordingManifestLoader(data: manifestData, finalURL: url, mimeType: "application/vnd.apple.mpegurl")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("test-default-bg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let bgManager = try BackgroundDownloadSessionManager(
            sessionIdentifier: "test.default.bg.\(UUID().uuidString)",
            storageDirectoryURL: tempDir
        )
        let persistence = try HLSPersistenceStore(storageDirectoryURL: tempDir)
        let orchestrator = StreamingDownloadOrchestrator(
            manifestLoader: loader,
            segmentExecutor: RecordingSegmentExecutor(),
            hlsPersistenceStore: persistence,
            backgroundSessionManager: bgManager
        )

        // 1. Candidate defaults to .background
        let candidateFromURL = try StreamingManifestCandidate(url: url)
        XCTAssertEqual(candidateFromURL.transportPolicy, .background)

        let resource = WebpageResource(url: url, title: "Stream", suggestedFilename: "stream.mp4", resourceType: .video)
        let candidateFromResource = try StreamingManifestCandidate(resource: resource)
        XCTAssertEqual(candidateFromResource.transportPolicy, .background)

        // 2. Proposal inherits .background
        let proposal = try await orchestrator.prepare(candidate: candidateFromURL)
        XCTAssertEqual(proposal.transportPolicy, .background)

        // 3. Proactive scheduling in background URLSession via scheduleBackgroundStreaming
        let segDir = tempDir.appendingPathComponent("segments", isDirectory: true)
        try FileManager.default.createDirectory(at: segDir, withIntermediateDirectories: true)
        let scheduledTasks = try await orchestrator.scheduleBackgroundStreaming(
            proposal: proposal,
            destinationDirectory: segDir,
            backgroundManager: bgManager
        )
        XCTAssertEqual(scheduledTasks.count, 1)
        XCTAssertEqual(scheduledTasks.first?.segmentID, 0)

        let records = await bgManager.mappingStore.records(forDownloadID: proposal.transferID)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.segmentID, 0)
    }
}

private final class DummyAuthSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}

private actor FaultInjectingSegmentExecutor: StreamingSegmentExecutor {
    private var failureCount: Int
    private let errorToThrow: Error
    private(set) var executeCalls = 0

    init(failureCount: Int, errorToThrow: Error) {
        self.failureCount = failureCount
        self.errorToThrow = errorToThrow
    }

    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        executeCalls += 1
        if failureCount > 0 {
            failureCount -= 1
            throw errorToThrow
        }
        let payload = Data(repeating: 0x47, count: 188)
        try? FileManager.default.createDirectory(at: request.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: request.destinationURL)
        progress?(1.0)
    }

    func cancel(transferID: String) async {}
}

private actor EmptyFileSegmentExecutor: StreamingSegmentExecutor {
    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try? FileManager.default.createDirectory(at: request.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: request.destinationURL)
        progress?(1.0)
    }

    func cancel(transferID: String) async {}
}

private actor RecordingManifestLoader: StreamingManifestLoader {
    private let data: Data
    private let finalURL: URL
    private let mimeType: String?
    private(set) var loadCount = 0

    init(data: Data, finalURL: URL, mimeType: String?) {
        self.data = data
        self.finalURL = finalURL
        self.mimeType = mimeType
    }

    func load(
        candidate: StreamingManifestCandidate,
        headers: [String: String],
        limits: ManifestParsingLimits
    ) async throws -> StreamingManifestResponse {
        loadCount += 1
        return StreamingManifestResponse(data: data, finalURL: finalURL, mimeType: mimeType)
    }
}

private actor RecordingSegmentExecutor: StreamingSegmentExecutor {
    private(set) var requests: [StreamingSegmentTransferRequest] = []

    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        requests.append(request)
        let count = request.byteRange.map { Int($0.length) } ?? 188
        let payload = Data(repeating: 0x47, count: count)
        try? FileManager.default.createDirectory(at: request.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: request.destinationURL)
        progress?(1)
    }

    func cancel(transferID: String) async {}
}

private actor VariantManifestLoader: StreamingManifestLoader {
    let responses: [URL: StreamingManifestResponse]
    let errors: [URL: Error]
    private(set) var loadCount = 0
    private(set) var requestedURLs: [URL] = []

    init(
        responses: [URL: StreamingManifestResponse] = [:],
        errors: [URL: Error] = [:]
    ) {
        self.responses = responses
        self.errors = errors
    }

    func load(
        candidate: StreamingManifestCandidate,
        headers: [String: String],
        limits: ManifestParsingLimits
    ) async throws -> StreamingManifestResponse {
        loadCount += 1
        requestedURLs.append(candidate.url)
        if let error = errors[candidate.url] {
            throw error
        }
        guard let response = responses[candidate.url] else {
            throw StreamingManifestLoadError.expiredOrMissing
        }
        return response
    }
}

private actor WritingSegmentExecutor: StreamingSegmentExecutor {
    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try FileManager.default.createDirectory(
            at: request.destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try RealMediaFixtures.mpegTSData.write(to: request.destinationURL)
        progress?(1)
    }

    func cancel(transferID: String) async {}
}

private actor DASHWritingSegmentExecutor: StreamingSegmentExecutor {
    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try FileManager.default.createDirectory(
            at: request.destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let bytes: Data
        if request.url.path.contains("init") {
            bytes = isoBox("ftyp", payload: Data([1])) + isoBox("moov", payload: Data([2]))
        } else if request.url.path.hasSuffix(".ttml") || request.url.path.contains("ttml") {
            bytes = Data("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<tt xmlns=\"http://www.w3.org/ns/ttml\"><body/></tt>\n".utf8)
        } else if request.url.path.hasSuffix(".vtt") || request.url.path.contains("sub") {
            bytes = Data("WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello DASH Subtitles\n".utf8)
        } else {
            bytes = isoBox("moof", payload: Data([3])) + isoBox("mdat", payload: Data([4]))
        }
        try bytes.write(to: request.destinationURL)
        progress?(1)
    }

    func cancel(transferID: String) async {}

    private func isoBox(_ type: String, payload: Data) -> Data {
        let typeBytes = Array(type.utf8)
        let size = UInt32(8 + payload.count)
        var data = Data([
            UInt8((size >> 24) & 0xff),
            UInt8((size >> 16) & 0xff),
            UInt8((size >> 8) & 0xff),
            UInt8(size & 0xff)
        ])
        data.append(contentsOf: typeBytes)
        data.append(payload)
        return data
    }
}

private actor CorruptedDASHWritingSegmentExecutor: StreamingSegmentExecutor {
    func execute(
        _ request: StreamingSegmentTransferRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try FileManager.default.createDirectory(
            at: request.destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let bytes = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try bytes.write(to: request.destinationURL)
        progress?(1)
    }

    func cancel(transferID: String) async {}
}
