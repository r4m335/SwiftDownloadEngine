import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum BrowserTranslationError: Error, LocalizedError, Sendable, Equatable {
    case providerNotConfigured
    case engineUnavailable
    case languageUndetermined
    case engineFailed(String)
    case unsupportedLanguage(String)
    case modelNotInstalled(String)
    case firstUseNoticeRequired
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)
    case noTranslatableContent
    case networkFailed(String)
    case invalidResponse
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .providerNotConfigured:
            return "No translation service endpoint is configured."
        case .engineUnavailable:
            return "The on-device translation engine is unavailable in this build."
        case .languageUndetermined:
            return "Could not determine this webpage's language."
        case .engineFailed(let message):
            return "On-device translation failed: \(message)"
        case .unsupportedLanguage(let code):
            return "On-device translation to English is not yet available for \(BrowserLanguageDetector.displayName(for: code))."
        case .modelNotInstalled(let code):
            return "Download the \(BrowserLanguageDetector.displayName(for: code)) translation model to translate this page offline."
        case .firstUseNoticeRequired:
            return "Please review and accept the offline translation notice before translating."
        case .insufficientStorage(let required, let available):
            let fmt = ByteCountFormatter()
            fmt.allowedUnits = [.useMB, .useGB]
            fmt.countStyle = .file
            return "Not enough storage space to download this model (need \(fmt.string(fromByteCount: required)), \(fmt.string(fromByteCount: available)) available)."
        case .noTranslatableContent:
            return "No translatable text was found on this webpage."
        case .networkFailed(let message):
            return "Translation request failed: \(message)"
        case .invalidResponse:
            return "The translation service returned an unexpected response."
        case .cancelled:
            return "Translation was cancelled."
        }
    }
}

/// Pluggable translation provider abstraction targeting English (`"en"`).
public protocol BrowserTranslationProvider: Sendable {
    var providerID: String { get }
    func translateBatch(_ texts: [String], from sourceLanguage: String?) async throws -> [String]
}

/// Configurable HTTP translation service implementing `BrowserTranslationProvider`.
/// Supports standard JSON batch translation endpoints (`{ q, source, target }`).
public final class BrowserTranslationService: BrowserTranslationProvider, @unchecked Sendable {
    public let providerID: String
    public var endpointURL: URL?
    public var apiKey: String?
    private let session: URLSession

    public init(
        providerID: String = "cloud-http-v1",
        endpointURL: URL? = nil,
        apiKey: String? = nil,
        session: URLSession = .shared
    ) {
        self.providerID = providerID
        self.endpointURL = endpointURL
        self.apiKey = apiKey
        self.session = session
    }

    public func translateBatch(_ texts: [String], from sourceLanguage: String?) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        guard let endpointURL else {
            throw BrowserTranslationError.providerNotConfigured
        }

        try Task.checkCancellation()

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var body: [String: Any] = [
            "q": texts,
            "source": sourceLanguage ?? "auto",
            "target": "en",
            "format": "text"
        ]
        if let apiKey, !apiKey.isEmpty {
            body["api_key"] = apiKey
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw BrowserTranslationError.cancelled
        } catch {
            throw BrowserTranslationError.networkFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BrowserTranslationError.networkFailed("HTTP \(http.statusCode)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BrowserTranslationError.invalidResponse
        }

        if let array = json["translatedText"] as? [String], array.count == texts.count {
            return array
        }
        if let single = json["translatedText"] as? String, texts.count == 1 {
            return [single]
        }
        if let translations = json["translations"] as? [[String: Any]] {
            let mapped = translations.compactMap { $0["text"] as? String ?? $0["translatedText"] as? String }
            if mapped.count == texts.count {
                return mapped
            }
        }

        throw BrowserTranslationError.invalidResponse
    }
}
