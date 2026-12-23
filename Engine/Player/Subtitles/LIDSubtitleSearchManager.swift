import Foundation

/// Central coordinator aggregating, deduplicating, and ranking subtitle searches across all providers.
/// Ensures fail-soft execution while surfacing accurate diagnostics when providers fail or rate-limit.
public actor LIDSubtitleSearchManager {

    private let providers: [SubtitleProvider]
    private var searchCache: [String: SubtitleSearchOutcome] = [:]

    public init(providers: [SubtitleProvider]? = nil) {
        if let customProviders = providers {
            self.providers = customProviders
        } else {
            self.providers = [
                LIDOpenSubtitlesProvider(
                    tokenProvider: {
                        guard let data = KeychainManager.shared.getGenericSecret(
                            key: "opensubtitles.token",
                            account: "com.r4m335.SwiftDownloadEngine.subtitles"
                        ),
                        let token = String(data: data, encoding: .utf8),
                        !token.isEmpty else {
                            return nil
                        }
                        return token
                    },
                    onTokenExpired: {
                        Task { @MainActor in
                            LIDOpenSubtitlesAuthManager.shared.handleExpiredToken()
                        }
                    }
                ),
                LIDSubtitleDBProvider(),
                LIDStremioSubtitlesProvider(),
                LIDSubtitlesWebsiteProvider()
            ]
        }
    }

    /// Searches all registered providers concurrently, returning normalized ranked results.
    public func search(query: SubtitleSearchQuery, bypassCache: Bool = false) async -> [SubtitleSearchResult] {
        await searchWithDiagnostics(query: query, bypassCache: bypassCache).results
    }

    /// Searches all registered providers concurrently with multi-step fallback and provider error diagnostics.
    public func searchWithDiagnostics(query: SubtitleSearchQuery, bypassCache: Bool = false) async -> SubtitleSearchOutcome {
        let cacheKey = makeCacheKey(for: query)
        if !bypassCache, let cached = searchCache[cacheKey], !cached.results.isEmpty {
            return cached
        }

        // Primary query across all providers
        var (allResults, failures, rateLimited) = await executeQueryAcrossProviders(query)

        // Fallback query: if nothing matched and we had a rawFilename or releaseGroup, retry broader title/episode query
        if allResults.isEmpty && (query.rawFilename != nil || query.releaseGroup != nil) {
            var broader = query
            broader.rawFilename = nil
            broader.releaseGroup = nil
            let fallback = await executeQueryAcrossProviders(broader)
            allResults.append(contentsOf: fallback.results)
            failures += fallback.failures
            rateLimited = rateLimited || fallback.rateLimited
        }

        let deduplicated = deduplicateAndRank(results: allResults, query: query)
        let activeFailureCount = min(failures, providers.count)
        let errorMessage: String?
        if deduplicated.isEmpty && activeFailureCount > 0 {
            if rateLimited {
                errorMessage = "Subtitle search rate limit reached. Please try again shortly."
            } else {
                errorMessage = "Online subtitle search is temporarily unavailable. Please try again."
            }
        } else if !deduplicated.isEmpty && activeFailureCount > 0 && rateLimited {
            errorMessage = "Showing partial results; some sources are rate-limited."
        } else {
            errorMessage = nil
        }

        let outcome = SubtitleSearchOutcome(
            results: deduplicated,
            failedProviderCount: activeFailureCount,
            totalProviderCount: providers.count,
            hadRateLimit: rateLimited,
            userFriendlyErrorMessage: errorMessage
        )

        if !deduplicated.isEmpty {
            searchCache[cacheKey] = outcome
        }
        return outcome
    }

    /// Downloads subtitle data using the provider associated with the result.
    public func download(result: SubtitleSearchResult) async throws -> Data {
        guard let provider = providers.first(where: { $0.providerName == result.providerName }) else {
            var req = URLRequest(url: result.downloadURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 15.0)
            req.setValue("Mozilla/5.0 (compatible; LIDDownloadManager/1.0)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw SubtitleProviderError.invalidResponse
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                throw SubtitleProviderError.expiredDownloadLink
            }
            if http.statusCode == 429 {
                throw SubtitleProviderError.rateLimited(retryAfterSeconds: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
            }
            guard (200...299).contains(http.statusCode) else {
                throw SubtitleProviderError.badStatus(http.statusCode, nil)
            }
            return data
        }

        return try await provider.download(result: result)
    }

    /// Clear in-memory query cache.
    public func clearCache() {
        searchCache.removeAll()
    }

    // MARK: - Execution

    private struct ProviderBatchResult: Sendable {
        let results: [SubtitleSearchResult]
        let failed: Bool
        let rateLimited: Bool
    }

    private func executeQueryAcrossProviders(
        _ query: SubtitleSearchQuery
    ) async -> (results: [SubtitleSearchResult], failures: Int, rateLimited: Bool) {
        await withTaskGroup(of: ProviderBatchResult.self) { group in
            for provider in providers {
                group.addTask {
                    do {
                        let items = try await provider.search(query: query)
                        return ProviderBatchResult(results: items, failed: false, rateLimited: false)
                    } catch SubtitleProviderError.missingAPIKey {
                        // Unconfigured optional provider is not a runtime failure.
                        return ProviderBatchResult(results: [], failed: false, rateLimited: false)
                    } catch SubtitleProviderError.rateLimited {
                        return ProviderBatchResult(results: [], failed: true, rateLimited: true)
                    } catch {
                        return ProviderBatchResult(results: [], failed: true, rateLimited: false)
                    }
                }
            }

            var aggregated: [SubtitleSearchResult] = []
            var failures = 0
            var rateLimited = false
            for await batch in group {
                aggregated.append(contentsOf: batch.results)
                if batch.failed { failures += 1 }
                if batch.rateLimited { rateLimited = true }
            }
            return (aggregated, failures, rateLimited)
        }
    }

    private func makeCacheKey(for query: SubtitleSearchQuery) -> String {
        let q = query.query.lowercased()
        let raw = query.rawFilename?.lowercased() ?? ""
        let season = String(query.season ?? -1)
        let episode = String(query.episode ?? -1)
        let year = String(query.year ?? -1)
        let group = query.releaseGroup?.lowercased() ?? ""
        let lang = query.language.lowercased()
        let imdb = query.imdbId?.lowercased() ?? ""
        let movieHash = query.movieHash?.lowercased() ?? ""
        let infoHash = query.infoHash?.lowercased() ?? ""
        let parts: [String] = [q, raw, season, episode, year, group, lang, imdb, movieHash, infoHash]
        return parts.joined(separator: "|")
    }

    // MARK: - Deduplication & Ranking

    private func deduplicateAndRank(results: [SubtitleSearchResult], query: SubtitleSearchQuery) -> [SubtitleSearchResult] {
        var bestByKey: [String: SubtitleSearchResult] = [:]

        for item in results {
            let normalizedName = (item.releaseName ?? item.title)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(item.languageCode)_\(normalizedName)"

            var scored = item
            scored.score = calculateScore(for: item, query: query)

            if let existing = bestByKey[key] {
                if scored.score > existing.score {
                    bestByKey[key] = scored
                }
            } else {
                bestByKey[key] = scored
            }
        }

        return bestByKey.values.sorted { a, b in
            if a.score != b.score {
                return a.score > b.score
            }
            if a.matchQuality.badgePriority != b.matchQuality.badgePriority {
                return a.matchQuality.badgePriority > b.matchQuality.badgePriority
            }
            if (a.downloadCount ?? 0) != (b.downloadCount ?? 0) {
                return (a.downloadCount ?? 0) > (b.downloadCount ?? 0)
            }
            return a.languageDisplayName < b.languageDisplayName
        }
    }

    private func calculateScore(for result: SubtitleSearchResult, query: SubtitleSearchQuery) -> Int {
        var score = result.matchQuality.badgePriority

        if result.isExactHashMatch || result.matchQuality == .exactHash {
            score += 100
        }

        // Exact IMDb + season + episode bonus
        if let qIMDb = query.imdbId?.lowercased(), !qIMDb.isEmpty,
           let rIMDb = result.imdbId?.lowercased(),
           rIMDb == qIMDb || rIMDb == "tt\(qIMDb)" || "tt\(rIMDb)" == qIMDb {
            score += 25
            if let qS = query.season, let qE = query.episode,
               result.season == qS, result.episode == qE {
                score += 25
            }
        }

        // Strictly penalize mismatched episodes when structured episode data is returned
        if let qS = query.season, let qE = query.episode,
           let rS = result.season, let rE = result.episode {
            if rS == qS && rE == qE {
                score += 25
            } else {
                score -= 50
            }
        }

        // Boost if release group matches
        if let qRel = query.releaseGroup?.lowercased(), !qRel.isEmpty,
           let rRel = result.releaseName?.lowercased(), rRel.contains(qRel) {
            score += 20
        }

        // Boost if resolution matches
        if let qRes = query.resolution?.lowercased(), !qRes.isEmpty,
           let rRel = result.releaseName?.lowercased(), rRel.contains(qRes) {
            score += 10
        }

        // Boost if preferred language matches
        if query.language != "all" && result.languageCode == SubtitleLanguageCatalog.to2LetterCode(query.language) {
            score += 15
        }

        if result.isHearingImpaired {
            score += 5
        }

        return score
    }
}
