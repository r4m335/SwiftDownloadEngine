import XCTest
@testable import DownloadEngineKit

final class LIDOpenSubtitlesProviderTests: XCTestCase {

    // MARK: - Filename & Episode Parsing

    func testParsesAllCommonEpisodeFormats() {
        let cases: [(String, String, Int, Int)] = [
            ("The.Last.of.Us.S01E05.1080p.WEB-DL.DDP5.1.H.264-GROUP.mkv", "The Last of Us", 1, 5),
            ("Show.Name.S1E5.720p.mkv", "Show Name", 1, 5),
            ("Show.Name.1x05.HDTV.mp4", "Show Name", 1, 5),
            ("Show.Name.1x5.avi", "Show Name", 1, 5),
            ("Show.Name.Season.1.Episode.5.1080p.mkv", "Show Name", 1, 5),
            ("Show Name Season 2 Episode 10.mp4", "Show Name", 2, 10)
        ]

        for (input, expectedTitle, expectedSeason, expectedEpisode) in cases {
            let parsed = LIDFilenameMetadataParser.parse(input)
            XCTAssertEqual(parsed.title, expectedTitle, "Failed title for \(input)")
            XCTAssertEqual(parsed.season, expectedSeason, "Failed season for \(input)")
            XCTAssertEqual(parsed.episode, expectedEpisode, "Failed episode for \(input)")
        }
    }

    // MARK: - Mock Provider Diagnostics, Ranking & Fallback

    private final class StubSubtitleProvider: SubtitleProvider, @unchecked Sendable {
        let providerName: String
        let handler: (SubtitleSearchQuery) throws -> [SubtitleSearchResult]
        var seenQueries: [SubtitleSearchQuery] = []

        init(name: String, handler: @escaping (SubtitleSearchQuery) throws -> [SubtitleSearchResult]) {
            self.providerName = name
            self.handler = handler
        }

        func search(query: SubtitleSearchQuery) async throws -> [SubtitleSearchResult] {
            seenQueries.append(query)
            return try handler(query)
        }

        func download(result: SubtitleSearchResult) async throws -> Data {
            Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)
        }
    }

    func testManagerReportsRateLimitAndPreservesOtherProviderResults() async {
        let rateLimited = StubSubtitleProvider(name: "rate_limited") { _ in
            throw SubtitleProviderError.rateLimited(retryAfterSeconds: 30)
        }
        let working = StubSubtitleProvider(name: "working") { query in
            [
                SubtitleSearchResult(
                    id: "ok_1",
                    providerName: "working",
                    title: query.query,
                    releaseName: "The.Last.of.Us.S01E05.1080p-GROUP",
                    languageCode: "en",
                    languageDisplayName: "English",
                    format: "srt",
                    downloadURL: URL(string: "https://example.com/sub.srt")!,
                    matchQuality: .exactEpisode,
                    season: 1,
                    episode: 5
                )
            ]
        }

        let manager = LIDSubtitleSearchManager(providers: [rateLimited, working])
        let outcome = await manager.searchWithDiagnostics(
            query: SubtitleSearchQuery(
                query: "The Last of Us",
                rawFilename: "The.Last.of.Us.S01E05.1080p.mkv",
                season: 1,
                episode: 5,
                language: "en"
            )
        )

        XCTAssertEqual(outcome.results.count, 1)
        XCTAssertTrue(outcome.hadRateLimit)
        XCTAssertEqual(outcome.failedProviderCount, 1)
        XCTAssertTrue(outcome.isPartialResult)
    }

    func testManagerRanksHashOverReleaseOverEpisodeOverMismatchedEpisode() async {
        let url = URL(string: "https://example.com/sub.srt")!
        let provider = StubSubtitleProvider(name: "ranker") { _ in
            [
                SubtitleSearchResult(id: "wrong_ep", providerName: "ranker", title: "Show", releaseName: "Show.S01E06", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .exactEpisode, season: 1, episode: 6),
                SubtitleSearchResult(id: "exact_ep", providerName: "ranker", title: "Show", releaseName: "Show.S01E05", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .exactEpisode, season: 1, episode: 5),
                SubtitleSearchResult(id: "exact_rel", providerName: "ranker", title: "Show", releaseName: "Show.S01E05.1080p-FLUX", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .exactRelease, season: 1, episode: 5),
                SubtitleSearchResult(id: "exact_hash", providerName: "ranker", title: "Show", releaseName: "Show.Hash", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .exactHash, isExactHashMatch: true)
            ]
        }

        let manager = LIDSubtitleSearchManager(providers: [provider])
        let results = await manager.search(
            query: SubtitleSearchQuery(
                query: "Show",
                season: 1,
                episode: 5,
                releaseGroup: "FLUX",
                resolution: "1080p",
                language: "en"
            )
        )

        XCTAssertEqual(results.map(\.id), ["exact_hash", "exact_rel", "exact_ep", "wrong_ep"])
    }

    func testManagerDeduplicatesAcrossProviders() async {
        let url = URL(string: "https://example.com/sub.srt")!
        let p1 = StubSubtitleProvider(name: "p1") { _ in
            [SubtitleSearchResult(id: "a", providerName: "p1", title: "Movie", releaseName: "Movie.2024.1080p", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .titleAndYear)]
        }
        let p2 = StubSubtitleProvider(name: "p2") { _ in
            [SubtitleSearchResult(id: "b", providerName: "p2", title: "Movie", releaseName: "Movie.2024.1080p", languageCode: "en", languageDisplayName: "English", format: "srt", downloadURL: url, matchQuality: .exactHash, isExactHashMatch: true)]
        }

        let manager = LIDSubtitleSearchManager(providers: [p1, p2])
        let results = await manager.search(query: SubtitleSearchQuery(query: "Movie", year: 2024, language: "en"))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.id, "b")
    }

    func testManagerFallbackRetriesBroaderQueryWhenInitialEmpty() async {
        let url = URL(string: "https://example.com/sub.srt")!
        let provider = StubSubtitleProvider(name: "fallback") { query in
            if query.releaseGroup != nil || query.rawFilename != nil {
                return []
            }
            return [
                SubtitleSearchResult(
                    id: "fb_1",
                    providerName: "fallback",
                    title: query.query,
                    releaseName: "Movie.2024",
                    languageCode: "hi",
                    languageDisplayName: "Hindi",
                    format: "srt",
                    downloadURL: url,
                    matchQuality: .titleAndYear
                )
            ]
        }

        let manager = LIDSubtitleSearchManager(providers: [provider])
        let results = await manager.search(
            query: SubtitleSearchQuery(
                query: "Movie",
                rawFilename: "Movie.2024.1080p-UNKNOWN.mkv",
                year: 2024,
                releaseGroup: "UNKNOWN",
                language: "hi"
            )
        )
        XCTAssertEqual(provider.seenQueries.count, 2)
        XCTAssertEqual(results.map(\.id), ["fb_1"])
    }

    func testOpenSubtitlesProviderThrowsMissingAPIKeyWhenUnconfigured() async {
        let provider = LIDOpenSubtitlesProvider(apiKeyProvider: { nil })
        do {
            _ = try await provider.search(query: SubtitleSearchQuery(query: "Inception", year: 2010))
            XCTFail("Expected missingAPIKey error")
        } catch let error as SubtitleProviderError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
