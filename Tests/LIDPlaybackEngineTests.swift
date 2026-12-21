import XCTest
import Foundation
@testable import DownloadEngineKit

final class LIDPlaybackEngineTests: XCTestCase {

    // MARK: - 1. Player Source Model Tests

    func testPlayerSourceProperties() {
        let localURL = URL(fileURLWithPath: "/tmp/sample.mp4")
        let localSource = LIDPlayerSource.localFile(url: localURL, title: "Sample Video")
        XCTAssertEqual(localSource.title, "Sample Video")
        XCTAssertEqual(localSource.url, localURL)
        let canonicalLocalPath = LIDMediaIdentifier.canonicalFilePath(for: localURL.path)
            ?? localURL.standardizedFileURL.path
        XCTAssertEqual(localSource.mediaIdentifier, canonicalLocalPath)
        XCTAssertFalse(localSource.isStreaming)

        let streamURL = URL(string: "https://example.com/live/index.m3u8")!
        let streamSource = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: nil, title: "Live HLS")
        XCTAssertEqual(streamSource.title, "Live HLS")
        XCTAssertEqual(streamSource.url, streamURL)
        XCTAssertTrue(streamSource.isStreaming)

        let httpURL = URL(string: "https://example.com/video.mp4")!
        let httpSource = LIDPlayerSource.networkStream(url: httpURL, headers: ["User-Agent": "LIDPlayer"], title: "HTTP MP4")
        XCTAssertEqual(httpSource.title, "HTTP MP4")
        XCTAssertEqual(httpSource.url, httpURL)
        XCTAssertTrue(httpSource.isStreaming)

        let torrentSource = LIDPlayerSource.torrentSwarm(infoHash: "0123456789abcdef", fileIndex: 0, title: "Big Buck Bunny Torrent")
        XCTAssertEqual(torrentSource.title, "Big Buck Bunny Torrent")
        XCTAssertEqual(torrentSource.url, URL(string: "lidtorrent://0123456789abcdef/0"))
        XCTAssertEqual(torrentSource.mediaIdentifier, "torrent://0123456789abcdef/0")
        XCTAssertTrue(torrentSource.isStreaming)

        let dashURL = URL(string: "https://example.com/manifest.mpd")!
        let dashSource = LIDPlayerSource.dashStream(manifestURL: dashURL, selectedRepresentationID: "video-1080p", title: "DASH VOD")
        XCTAssertEqual(dashSource.title, "DASH VOD")
        XCTAssertEqual(dashSource.url, dashURL)
        XCTAssertEqual(dashSource.mediaIdentifier, "https://example.com/manifest.mpd#video-1080p")
        XCTAssertTrue(dashSource.isStreaming)
    }

    // MARK: - 2. Playable Media Extension Classification

    func testURLIsPlayableMediaDetection() {
        let playableURLs = [
            URL(string: "https://example.com/video.mp4")!,
            URL(string: "https://example.com/clip.m4v")!,
            URL(string: "https://example.com/movie.mov")!,
            URL(string: "https://example.com/film.mkv")!,
            URL(string: "https://example.com/stream.webm")!,
            URL(string: "https://example.com/song.mp3")!,
            URL(string: "https://example.com/audio.m4a")!,
            URL(string: "https://example.com/sound.aac")!,
            URL(string: "https://example.com/voice.wav")!,
            URL(string: "https://example.com/music.flac")!,
            URL(string: "https://example.com/track.ogg")!,
            URL(string: "https://example.com/playlist.m3u8")!
        ]

        for url in playableURLs {
            XCTAssertTrue(url.isPlayableMedia, "Expected \(url.lastPathComponent) to be playable media")
        }

        let nonPlayableURLs = [
            URL(string: "https://example.com/document.pdf")!,
            URL(string: "https://example.com/archive.zip")!,
            URL(string: "https://example.com/page.html")!,
            URL(string: "https://example.com/notes.txt")!,
            URL(string: "https://example.com/installer.dmg")!,
            URL(string: "https://example.com/os.iso")!
        ]

        for url in nonPlayableURLs {
            XCTAssertFalse(url.isPlayableMedia, "Expected \(url.lastPathComponent) not to be playable media")
        }
    }

    // MARK: - 3. Playback History & Resume Position Store Tests

    func testPlaybackHistoryStoreRecordAndResume() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LIDTestHistory_\(UUID().uuidString)")
        let tempFile = tempDir.appendingPathComponent("playback_history.json")
        let store = LIDPlaybackHistoryStore(storageURL: tempFile)

        let mediaID = "https://example.com/movies/interstellar.mp4"
        let title = "Interstellar"

        // Watch 45 seconds of a 120-second clip
        await store.recordPosition(mediaIdentifier: mediaID, title: title, positionSeconds: 45.0, durationSeconds: 120.0)

        let resumeSec = await store.resumePosition(mediaIdentifier: mediaID)
        XCTAssertEqual(resumeSec, 45.0, "Should accurately restore last watched position")

        let allRecords = await store.historyRecords()
        XCTAssertEqual(allRecords.count, 1)
        XCTAssertEqual(allRecords.first?.title, "Interstellar")
        XCTAssertFalse(allRecords.first?.isCompleted ?? true)
        XCTAssertEqual(allRecords.first?.progressFraction ?? 0, 45.0 / 120.0, accuracy: 0.01)

        // Simulate watching to 98% of duration (near completion)
        await store.recordPosition(mediaIdentifier: mediaID, title: title, positionSeconds: 118.0, durationSeconds: 120.0)

        let completedResumeSec = await store.resumePosition(mediaIdentifier: mediaID)
        XCTAssertNil(completedResumeSec, "Completed media should restart from beginning next time")

        let updatedRecords = await store.historyRecords()
        XCTAssertTrue(updatedRecords.first?.isCompleted ?? false)

        // Clear history
        await store.clearAllHistory()
        let clearedRecords = await store.historyRecords()
        XCTAssertTrue(clearedRecords.isEmpty)

        try? FileManager.default.removeItem(at: tempDir)
    }

    func testLegacyFileURLHistoryMatchesCanonicalPath() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LIDLegacyHistory_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let historyURL = directory.appendingPathComponent("history.json")
        let mediaURL = directory.appendingPathComponent("legacy_video.mp4")
        let legacyIdentifier = mediaURL.absoluteString
        let record = LIDPlaybackRecord(
            mediaIdentifier: legacyIdentifier,
            title: "Legacy Video",
            lastPositionSeconds: 42,
            durationSeconds: 100
        )
        let payload = LIDPlaybackHistoryStore.LIDPlaybackHistoryPayload(
            records: [legacyIdentifier: record]
        )
        try DurableStorage.writeAtomically(
            JSONEncoder().encode(payload),
            to: historyURL
        )

        let store = LIDPlaybackHistoryStore(storageURL: historyURL)
        let resumePosition = await store.resumePosition(mediaIdentifier: mediaURL.path)
        XCTAssertEqual(resumePosition, 42)

        let records = await store.historyRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(
            records.first?.mediaIdentifier,
            LIDMediaIdentifier.canonicalFilePath(for: mediaURL.path)
        )

        await store.recordPosition(
            mediaIdentifier: mediaURL.path,
            title: "Legacy Video",
            positionSeconds: 50,
            durationSeconds: 100
        )
        let updatedRecords = await store.historyRecords()
        XCTAssertEqual(updatedRecords.count, 1)
    }

    // MARK: - 4. Playback Speed & Aspect Ratio Models

    func testPlaybackSpeedEnum() {
        XCTAssertEqual(LIDPlaybackSpeed.speed0_25.rawValue, 0.25)
        XCTAssertEqual(LIDPlaybackSpeed.speed0_25.label, "0.25×")
        XCTAssertEqual(LIDPlaybackSpeed.speed1_00.rawValue, 1.0)
        XCTAssertEqual(LIDPlaybackSpeed.speed1_00.label, "1.0×")
        XCTAssertEqual(LIDPlaybackSpeed.speed2_00.rawValue, 2.0)
        XCTAssertEqual(LIDPlaybackSpeed.speed2_00.label, "2.0×")
        XCTAssertEqual(LIDPlaybackSpeed.speed4_00.rawValue, 4.0)
        XCTAssertEqual(LIDPlaybackSpeed.speed4_00.label, "4.0×")
        XCTAssertEqual(LIDPlaybackSpeed.allCases.count, 8)
    }

    func testAspectRatioEnum() {
        XCTAssertEqual(LIDAspectRatio.allCases.map(\.rawValue), [
            "Original", "16:9", "4:3", "Fill", "Stretch"
        ])
    }

    // MARK: - 5. Playback Engine State Management

    @MainActor
    func testPlaybackEngineControls() {
        let engine = LIDPlaybackEngine()
        XCTAssertEqual(engine.playbackState, .idle)
        XCTAssertEqual(engine.playbackSpeed, .speed1_00)
        XCTAssertEqual(engine.volume, 1.0)
        XCTAssertFalse(engine.isMuted)

        engine.setPlaybackSpeed(.speed1_50)
        XCTAssertEqual(engine.playbackSpeed, .speed1_50)
        XCTAssertEqual(engine.playbackRate, 1.50, accuracy: 0.001)

        // Continuous numeric rate slider
        engine.setPlaybackRate(1.37)
        XCTAssertEqual(engine.playbackRate, 1.37, accuracy: 0.001)

        // Temporary 2x speed boost and restoration
        engine.startTemporarySpeedBoost(rate: 2.0)
        XCTAssertEqual(engine.playbackRate, 2.0, accuracy: 0.001)
        engine.cancelTemporarySpeedBoost()
        XCTAssertEqual(engine.playbackRate, 1.37, accuracy: 0.001)

        // 0.0x pause behavior
        engine.setPlaybackRate(0.0)
        XCTAssertEqual(engine.playbackRate, 0.0)

        // Unrestricted subtitle delay on engine
        engine.setSubtitleDelay(seconds: -15.0)
        XCTAssertEqual(engine.subtitleDelay, -15.0, accuracy: 0.001)
        engine.setSubtitleDelay(seconds: 15.0)
        XCTAssertEqual(engine.subtitleDelay, 15.0, accuracy: 0.001)

        engine.setVolume(0.65)
        XCTAssertEqual(engine.volume, 0.65, accuracy: 0.001)

        // Clamping check
        engine.setVolume(2.5)
        XCTAssertEqual(engine.volume, 1.0)
        engine.setVolume(-0.5)
        XCTAssertEqual(engine.volume, 0.0)

        engine.toggleMute()
        XCTAssertTrue(engine.isMuted)
        engine.toggleMute()
        XCTAssertFalse(engine.isMuted)
    }

    // MARK: - 6. MPEG-TS Container Validation & Error Handling

    func testTSHeaderValidation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("TSValidationTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Valid TS file (starts with 0x47 sync byte)
        let validTSURL = tempDir.appendingPathComponent("valid.ts")
        var validData = Data([0x47])
        validData.append(Data(repeating: 0x00, count: 187))
        try validData.write(to: validTSURL)
        XCTAssertTrue(LIDPlaybackEngine.validateTSHeader(url: validTSURL), "File starting with 0x47 should be recognized as TS")

        // 2. Corrupt / HTML error page saved with .ts extension (e.g. starts with "<!DOCTYPE html>")
        let invalidTSURL = tempDir.appendingPathComponent("invalid.ts")
        let htmlData = "<!DOCTYPE html><html><body>Error 404</body></html>".data(using: .utf8)!
        try htmlData.write(to: invalidTSURL)
        XCTAssertFalse(LIDPlaybackEngine.validateTSHeader(url: invalidTSURL), "Non-0x47 file must fail TS sync byte validation")

        // 3. Non-existent file
        let missingURL = tempDir.appendingPathComponent("missing.ts")
        XCTAssertFalse(LIDPlaybackEngine.validateTSHeader(url: missingURL), "Missing file should fail validation")
    }

    // MARK: - 7. Playback State Helpers & Error Reporting

    @MainActor
    func testPlaybackStateHelpersAndFailureReporting() {
        let idle = LIDPlaybackState.idle
        XCTAssertFalse(idle.isLoading)
        XCTAssertFalse(idle.isBuffering)
        XCTAssertFalse(idle.isPlaying)
        XCTAssertFalse(idle.isFailed)
        XCTAssertNil(idle.errorMessage)

        let loading = LIDPlaybackState.loading
        XCTAssertTrue(loading.isLoading)
        XCTAssertFalse(loading.isPlaying)
        XCTAssertFalse(loading.isFailed)

        let buffering = LIDPlaybackState.buffering(progress: 0.5)
        XCTAssertTrue(buffering.isBuffering)
        XCTAssertFalse(buffering.isFailed)

        let failed = LIDPlaybackState.failed(error: "MPEG-2 Transport Stream (.ts) could not be decoded.")
        XCTAssertTrue(failed.isFailed)
        XCTAssertFalse(failed.isPlaying)
        XCTAssertEqual(failed.errorMessage, "MPEG-2 Transport Stream (.ts) could not be decoded.")
    }

    // MARK: - 8. Local Missing & Invalid TS File Loading

    @MainActor
    func testLocalFileLoadingErrorHandling() {
        let engine = LIDPlaybackEngine()

        // 1. Load non-existent local file
        let missingURL = URL(fileURLWithPath: "/tmp/non_existent_file_\(UUID().uuidString).mp4")
        engine.load(source: .localFile(url: missingURL, title: "Missing Video"))
        XCTAssertTrue(engine.playbackState.isFailed, "Loading missing local file must transition to failed state")
        XCTAssertTrue(engine.playbackState.errorMessage?.contains("does not exist") ?? false)

        // 2. Load invalid TS file
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("LIDTestInvalidTS_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let invalidTS = tempDir.appendingPathComponent("corrupted.ts")
        try? "Not a TS file".data(using: .utf8)?.write(to: invalidTS)

        engine.load(source: .localFile(url: invalidTS, title: "Corrupted TS"))
        XCTAssertTrue(engine.playbackState.isFailed, "Loading corrupted TS must transition to failed state")
        XCTAssertTrue(engine.playbackState.errorMessage?.contains("0x47") ?? false)
    }

    // MARK: - 9. AVFoundation Preview Rejection Fallback to VLCKit

    @MainActor
    func testAVFoundationPreviewFailureTriggersVLCKitFallback() {
        let engine = LIDPlaybackEngine()
        let streamURL = URL(string: "https://example.com/hls/master.m3u8")!
        let variantURL = URL(string: "https://example.com/hls/1080p.m3u8")!
        let prefs = HLSVariantSelectionPreferences(exactURI: variantURL)
        let context = BrowserRequestContext(
            url: streamURL,
            userAgent: "Mozilla/5.0",
            cookies: [],
            customHeaders: ["Authorization": "Bearer token123"]
        )
        let source = LIDPlayerSource.hlsStream(
            url: streamURL,
            variantPreferences: prefs,
            title: "Secured HLS",
            requestContext: context
        )

        // 1. Initial selection routes to AVFoundation
        engine.load(source: source, autoPlay: false)
        XCTAssertEqual(engine.activeBackendType, .avFoundation)

        // 2. Simulate AVFoundation error (e.g. 403 Forbidden on child variant or segment)
        engine.engineDidFail(engine.avBackend, error: "The server responded with 403 Forbidden")

        // 3. Backend must gracefully fall back to VLCKit, clearing AVPlayer
        XCTAssertEqual(engine.activeBackendType, .mpv, "Engine must fall back to VLCKit on AVFoundation failure")
        #if canImport(AVFoundation)
        XCTAssertNil(engine.player, "AVPlayer reference must be nil'd on fallback to decouple layer")
        #endif
    }

    @MainActor
    func testNonNativeCodecHLSStreamRouting() {
        let engine = LIDPlaybackEngine()
        let streamURL = URL(string: "https://example.com/hls/master.m3u8")!

        // Standard HLS routes to AVFoundation
        let standardSource = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: nil, title: "Standard HLS")
        XCTAssertEqual(engine.selectBackend(for: standardSource), .avFoundation)

        // Non-native VP9 codec routes directly to VLCKit
        let vp9Prefs = HLSVariantSelectionPreferences(preferredCodecPrefix: "vp09")
        let vp9Source = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: vp9Prefs, title: "VP9 HLS")
        XCTAssertEqual(engine.selectBackend(for: vp9Source), .mpv)

        // Non-native AV1 codec routes directly to VLCKit
        let av1Prefs = HLSVariantSelectionPreferences(preferredCodecPrefix: "av01")
        let av1Source = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: av1Prefs, title: "AV1 HLS")
        XCTAssertEqual(engine.selectBackend(for: av1Source), .mpv)
    }

    @MainActor
    func testPausedFallbackToMPVPreservesStateSpeedVolumeMuteAndPosition() {
        let engine = LIDPlaybackEngine()
        engine.isMPVAvailableOverride = true
        let streamURL = URL(string: "https://example.com/hls/master.m3u8")!
        let source = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: nil, title: "Fallback Preservation")

        engine.load(source: source, autoPlay: false)
        XCTAssertEqual(engine.activeBackendType, .avFoundation)

        engine.setPlaybackSpeed(.speed1_50)
        engine.setVolume(0.45)
        engine.toggleMute()
        engine.engineDidUpdateTime(engine.avBackend, currentSeconds: 42.5, durationSeconds: 120.0)
        engine.pause()
        XCTAssertEqual(engine.playbackState, .paused)

        // Trigger AVFoundation failure -> fallback to MPV
        engine.engineDidFail(engine.avBackend, error: "403 Forbidden")

        XCTAssertEqual(engine.activeBackendType, .mpv)
        XCTAssertEqual(engine.mpvBackend.playbackRate, 1.5, accuracy: 0.01)
        XCTAssertEqual(engine.mpvBackend.volume, 0.45, accuracy: 0.01)
        XCTAssertTrue(engine.mpvBackend.isMuted)
        XCTAssertEqual(engine.avBackend.playbackState, .idle)
    }

    @MainActor
    func testAVFoundationLoadWithAutoPlayFalseDoesNotReportPlayingBeforePlay() {
        let backend = LIDAVFoundationBackend()
        let streamURL = URL(string: "https://example.com/hls/master.m3u8")!
        let source = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: nil, title: "AutoPlay False")

        backend.load(source: source, autoPlay: false)
        XCTAssertEqual(backend.playbackState, .loading)
        backend.pause()
        XCTAssertEqual(backend.playbackState, .paused)
    }

    @MainActor
    func testRapidVideoSwitchDropsStaleCallbacksFromPreviousSession() {
        let engine = LIDPlaybackEngine()
        let urlA = URL(string: "https://example.com/a.m3u8")!
        let urlB = URL(string: "https://example.com/b.m3u8")!

        engine.load(source: .hlsStream(url: urlA, variantPreferences: nil, title: "Video A"), autoPlay: true)
        let genA = engine.sessionGeneration
        XCTAssertEqual(engine.activeBackendType, .avFoundation)

        engine.load(source: .hlsStream(url: urlB, variantPreferences: nil, title: "Video B"), autoPlay: false)
        let genB = engine.sessionGeneration
        XCTAssertNotEqual(genA, genB)

        // Simulate stale callback from previous backend/session
        engine.engineDidUpdateTime(engine.mpvBackend, currentSeconds: 99.0, durationSeconds: 200.0)
        XCTAssertEqual(engine.currentPositionSeconds, 0.0)
    }

    @MainActor
    func testQueryCodecHintRoutingForHLSAndNetworkStreams() {
        let engine = LIDPlaybackEngine()

        let hlsOpus = LIDPlayerSource.hlsStream(
            url: URL(string: "https://example.com/stream/master.m3u8?acodec=opus")!,
            variantPreferences: nil,
            title: "HLS Opus"
        )
        XCTAssertEqual(engine.selectBackend(for: hlsOpus), .mpv)

        let mp4AV1 = LIDPlayerSource.networkStream(
            url: URL(string: "https://example.com/video.mp4?codecs=av01.0.04M.08")!,
            headers: [:],
            title: "MP4 AV1"
        )
        XCTAssertEqual(engine.selectBackend(for: mp4AV1), .mpv)

        let mp4H264 = LIDPlayerSource.networkStream(
            url: URL(string: "https://example.com/video.mp4?codecs=avc1.4d401f")!,
            headers: [:],
            title: "MP4 H264"
        )
        XCTAssertEqual(engine.selectBackend(for: mp4H264), .avFoundation)
    }

    @MainActor
    func testResolveAvailableBackendFallsBackWhenMPVUnavailable() {
        let engine = LIDPlaybackEngine()
        let localMP4 = LIDPlayerSource.localFile(
            url: URL(fileURLWithPath: "/tmp/movie.mp4"),
            title: "Local MP4"
        )
        let localMKV = LIDPlayerSource.localFile(
            url: URL(fileURLWithPath: "/tmp/movie.mkv"),
            title: "Local MKV"
        )

        XCTAssertEqual(engine.resolveAvailableBackend(for: localMP4, mpvAvailable: true), .mpv)
        XCTAssertEqual(engine.resolveAvailableBackend(for: localMP4, mpvAvailable: false), .avFoundation)
        XCTAssertEqual(engine.resolveAvailableBackend(for: localMKV, mpvAvailable: false), .mpv)
    }

    @MainActor
    func testEngineDidFailSkipsMPVFallbackWhenMPVUnavailable() {
        let engine = LIDPlaybackEngine()
        engine.isMPVAvailableOverride = false
        let source = LIDPlayerSource.hlsStream(
            url: URL(string: "https://example.com/hls/master.m3u8")!,
            variantPreferences: nil,
            title: "HLS Fail"
        )
        engine.load(source: source, autoPlay: true)
        XCTAssertEqual(engine.activeBackendType, .avFoundation)

        engine.engineDidFail(engine.avBackend, error: "Network error")

        XCTAssertEqual(engine.activeBackendType, .avFoundation)
        XCTAssertEqual(engine.playbackState, .failed(error: "Network error"))
    }

    @MainActor
    func testSpeed4xAndCustomRatePreservedAcrossFallback() {
        let engine = LIDPlaybackEngine()
        engine.isMPVAvailableOverride = true

        engine.setPlaybackSpeed(.speed4_00)
        XCTAssertEqual(engine.playbackRate, 4.0, accuracy: 0.001)

        let streamURL = URL(string: "https://example.com/hls/master.m3u8")!
        let source = LIDPlayerSource.hlsStream(url: streamURL, variantPreferences: nil, title: "Custom Rate Fallback")
        engine.load(source: source, autoPlay: true)
        engine.setPlaybackRate(1.37)

        engine.engineDidFail(engine.avBackend, error: "403 Forbidden")
        XCTAssertEqual(engine.activeBackendType, .mpv)
        XCTAssertEqual(engine.mpvBackend.playbackRate, 1.37, accuracy: 0.001)
    }

    func testAVFoundationBufferedAheadCalculation() {
        let ranges: [(start: Double, end: Double)] = [
            (start: 0.0, end: 40.0),
            (start: 95.0, end: 120.0)
        ]
        XCTAssertEqual(LIDAVFoundationBackend.bufferedAheadSeconds(currentPosition: 100.0, loadedRanges: ranges), 20.0, accuracy: 0.001)
        XCTAssertEqual(LIDAVFoundationBackend.bufferedAheadSeconds(currentPosition: 10.0, loadedRanges: ranges), 30.0, accuracy: 0.001)
        XCTAssertEqual(LIDAVFoundationBackend.bufferedAheadSeconds(currentPosition: 60.0, loadedRanges: ranges), 0.0, accuracy: 0.001)
    }

    @MainActor
    func testPlayerSettingsSupports4xPlaybackSpeed() {
        let settings = LIDPlayerSettings(defaultPlaybackSpeed: 4.0, rememberPlaybackSpeed: false)
        XCTAssertEqual(settings.effectivePlaybackSpeed, 4.0, accuracy: 0.001)

        let remembered = LIDPlayerSettings(
            defaultPlaybackSpeed: 1.0,
            rememberPlaybackSpeed: true,
            lastSelectedPlaybackSpeed: 4.0
        )
        XCTAssertEqual(remembered.effectivePlaybackSpeed, 4.0, accuracy: 0.001)
    }
}
