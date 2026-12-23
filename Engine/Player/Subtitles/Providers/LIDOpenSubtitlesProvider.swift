import Foundation

/// Official OpenSubtitles REST API v1 provider.
/// Supports anonymous and authenticated search/download using runtime-injected API keys
/// (never hardcoded in source control).
public final class LIDOpenSubtitlesProvider: SubtitleProvider {
    /// Internal technical identifier used by the search manager to route downloads.
    /// Not displayed in user-facing UI.
    public let providerName: String = "opensubtitles_api_v1"

    private let baseURL: String
    private let userAgent: String
    private let urlSession: URLSession
    private let apiKeyProvider: @Sendable () -> String?
    private let tokenProvider: @Sendable () -> String?
    private let onTokenExpired: @Sendable () -> Void

    public init(
        baseURL: String = "https://api.opensubtitles.com/api/v1",
        userAgent: String = "LIDDownloadManager v1.0",
        urlSession: URLSession = .shared,
        apiKeyProvider: (@Sendable () -> String?)? = nil,
        tokenProvider: (@Sendable () -> String?)? = nil,
        onTokenExpired: (@Sendable () -> Void)? = nil
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.userAgent = userAgent
        self.urlSession = urlSession
        self.apiKeyProvider = apiKeyProvider ?? {
            if let env = ProcessInfo.processInfo.environment["OPENSUBTITLES_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !env.isEmpty {
                return env
            }
            if let plist = (Bundle.main.infoDictionary?["OPENSUBTITLES_API_KEY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !plist.isEmpty,
               !plist.hasPrefix("$(") {
                return plist
            }
            return nil
        }
        self.tokenProvider = tokenProvider ?? { nil }
        self.onTokenExpired = onTokenExpired ?? {}
    }

    /// Convenience initializer bound to an `LIDOpenSubtitlesAuthManager` instance.
    @MainActor
    public convenience init(
        authManager: LIDOpenSubtitlesAuthManager = .shared,
        baseURL: String = "https://api.opensubtitles.com/api/v1",
        userAgent: String = "LIDDownloadManager v1.0",
        urlSession: URLSession = .shared
    ) {
        self.init(
            baseURL: baseURL,
            userAgent: userAgent,
            urlSession: urlSession,
            apiKeyProvider: {
                MainActor.assumeIsolatedIfNeeded { authManager.resolvedAPIKey }
            },
            tokenProvider: {
                MainActor.assumeIsolatedIfNeeded { authManager.currentToken() }
            },
            onTokenExpired: {
                Task { @MainActor in authManager.handleExpiredToken() }
            }
        )
    }

    public func search(query: SubtitleSearchQuery) async throws -> [SubtitleSearchResult] {
        guard let apiKey = apiKeyProvider(), !apiKey.isEmpty else {
            throw SubtitleProviderError.missingAPIKey
        }

        let isSeries = query.season != nil && query.episode != nil
        var components = URLComponents(string: "\(baseURL)/subtitles")
        var items: [URLQueryItem] = []

        if let hash = query.movieHash, !hash.isEmpty {
            items.append(URLQueryItem(name: "moviehash", value: hash.lowercased()))
        }
        if let imdb = query.imdbId, !imdb.isEmpty {
            let digits = imdb.lowercased().replacingOccurrences(of: "tt", with: "")
            items.append(URLQueryItem(name: isSeries ? "parent_imdb_id" : "imdb_id", value: digits))
        }
        if let s = query.season, let e = query.episode {
            items.append(URLQueryItem(name: "type", value: "episode"))
            items.append(URLQueryItem(name: "season_number", value: String(s)))
            items.append(URLQueryItem(name: "episode_number", value: String(e)))
        } else if let year = query.year {
            items.append(URLQueryItem(name: "type", value: "movie"))
            items.append(URLQueryItem(name: "year", value: String(year)))
        }

        let primaryQuery = query.rawFilename?.isEmpty == false ? query.rawFilename! : query.query
        if !primaryQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "query", value: primaryQuery))
        }
        if query.language != "all" && !query.language.isEmpty {
            items.append(URLQueryItem(name: "languages", value: SubtitleLanguageCatalog.to2LetterCode(query.language)))
        }

        components?.queryItems = items
        guard let url = components?.url else {
            throw SubtitleProviderError.invalidResponse
        }

        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10.0)
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SubtitleProviderError.invalidResponse
        }
        try validateStatus(http)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else {
            throw SubtitleProviderError.invalidResponse
        }

        return entries.compactMap { mapEntry($0, query: query) }
    }

    public func download(result: SubtitleSearchResult) async throws -> Data {
        guard let apiKey = apiKeyProvider(), !apiKey.isEmpty else {
            throw SubtitleProviderError.missingAPIKey
        }

        let fileID: Int
        if let explicitID = result.remoteFileID, let numeric = Int(explicitID) {
            fileID = numeric
        } else if result.downloadURL.scheme == "opensubtitles-file",
                  let host = result.downloadURL.host,
                  let numeric = Int(host) {
            fileID = numeric
        } else {
            // Direct download link fallback
            let (directData, directResp) = try await urlSession.data(from: result.downloadURL)
            guard let http = directResp as? HTTPURLResponse else {
                throw SubtitleProviderError.invalidResponse
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                throw SubtitleProviderError.expiredDownloadLink
            }
            try validateStatus(http)
            return directData
        }

        guard let downloadEndpoint = URL(string: "\(baseURL)/download") else {
            throw SubtitleProviderError.invalidResponse
        }
        var request = URLRequest(url: downloadEndpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": fileID])

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SubtitleProviderError.invalidResponse
        }
        try validateStatus(http)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let linkString = json["link"] as? String,
              let fileURL = URL(string: linkString) else {
            throw SubtitleProviderError.invalidResponse
        }

        let (subtitleData, fileResponse) = try await urlSession.data(from: fileURL)
        guard let fileHTTP = fileResponse as? HTTPURLResponse else {
            throw SubtitleProviderError.invalidResponse
        }
        if fileHTTP.statusCode == 404 || fileHTTP.statusCode == 410 {
            throw SubtitleProviderError.expiredDownloadLink
        }
        try validateStatus(fileHTTP)
        return subtitleData
    }

    // MARK: - Helpers

    private func validateStatus(_ http: HTTPURLResponse) throws {
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            onTokenExpired()
            throw SubtitleProviderError.unauthorized
        case 403:
            throw SubtitleProviderError.invalidAPIKey
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            throw SubtitleProviderError.rateLimited(retryAfterSeconds: retry)
        default:
            throw SubtitleProviderError.badStatus(http.statusCode, nil)
        }
    }

    private func mapEntry(_ entry: [String: Any], query: SubtitleSearchQuery) -> SubtitleSearchResult? {
        guard let attributes = entry["attributes"] as? [String: Any],
              let lang = attributes["language"] as? String,
              let files = attributes["files"] as? [[String: Any]],
              let firstFile = files.first,
              let fileID = firstFile["file_id"] as? Int,
              let placeholderURL = URL(string: "opensubtitles-file://\(fileID)") else {
            return nil
        }

        let feature = attributes["feature_details"] as? [String: Any]
        let releaseName = (attributes["release"] as? String) ?? (firstFile["file_name"] as? String)
        let title = (feature?["title"] as? String) ?? (feature?["movie_name"] as? String) ?? query.query
        let returnedSeason = feature?["season_number"] as? Int
        let returnedEpisode = feature?["episode_number"] as? Int
        let returnedIMDb = (feature?["imdb_id"] as? Int).map { "tt\($0)" } ?? (feature?["imdb_id"] as? String)
        let hashMatch = (attributes["moviehash_match"] as? Bool) ?? false
        let isHI = (attributes["hearing_impaired"] as? Bool) ?? false
        let downloadCount = attributes["download_count"] as? Int
        let fileName = (firstFile["file_name"] as? String) ?? ""
        let format = (URL(fileURLWithPath: fileName).pathExtension.lowercased().isEmpty)
            ? "srt"
            : URL(fileURLWithPath: fileName).pathExtension.lowercased()

        let quality: SubtitleMatchQuality
        if hashMatch {
            quality = .exactHash
        } else if let reqRel = query.releaseGroup?.lowercased(), !reqRel.isEmpty,
                  let rel = releaseName?.lowercased(), rel.contains(reqRel) {
            quality = .exactRelease
        } else if let qS = query.season, let qE = query.episode,
                  returnedSeason == qS, returnedEpisode == qE {
            quality = .exactEpisode
        } else if let qYear = query.year, (feature?["year"] as? Int) == qYear {
            quality = .titleAndYear
        } else {
            quality = .keywordMatch
        }

        return SubtitleSearchResult(
            id: "osv1_\(fileID)",
            providerName: providerName,
            title: title,
            releaseName: releaseName,
            languageCode: SubtitleLanguageCatalog.to2LetterCode(lang),
            languageDisplayName: SubtitleLanguageCatalog.displayName(for: lang),
            format: format,
            downloadURL: placeholderURL,
            downloadCount: downloadCount,
            isHearingImpaired: isHI,
            matchQuality: quality,
            score: quality.badgePriority,
            season: returnedSeason,
            episode: returnedEpisode,
            imdbId: returnedIMDb,
            remoteFileID: String(fileID),
            isExactHashMatch: hashMatch
        )
    }
}

private extension MainActor {
    static func assumeIsolatedIfNeeded<T>(_ operation: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(operation)
        }
        var value: T!
        DispatchQueue.main.sync {
            value = MainActor.assumeIsolated(operation)
        }
        return value
    }
}
