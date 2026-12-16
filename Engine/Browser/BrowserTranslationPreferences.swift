import Foundation

public struct BrowserTranslationPreferences: Codable, Sendable, Equatable {
    public var automaticallyPromptToTranslate: Bool
    public var neverTranslateEnglish: Bool
    public var excludedLanguages: Set<String>
    public var excludedHosts: Set<String>

    public init(
        automaticallyPromptToTranslate: Bool = true,
        neverTranslateEnglish: Bool = true,
        excludedLanguages: Set<String> = [],
        excludedHosts: Set<String> = []
    ) {
        self.automaticallyPromptToTranslate = automaticallyPromptToTranslate
        self.neverTranslateEnglish = neverTranslateEnglish
        self.excludedLanguages = Set(excludedLanguages.map(Self.normalizedLanguageCode))
        self.excludedHosts = Set(excludedHosts.map(Self.normalizedHost))
    }

    public static func normalizedLanguageCode(_ code: String) -> String {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        return cleaned.split(separator: "-").first.map(String.init) ?? cleaned
    }

    public static func normalizedHost(_ host: String) -> String {
        var cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while cleaned.hasSuffix(".") {
            cleaned.removeLast()
        }
        return cleaned
    }

    public func isLanguageExcluded(_ code: String) -> Bool {
        let norm = Self.normalizedLanguageCode(code)
        if neverTranslateEnglish && norm == "en" {
            return true
        }
        return excludedLanguages.contains(norm)
    }

    public func isHostExcluded(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return excludedHosts.contains(Self.normalizedHost(host))
    }
}

public final class BrowserTranslationPreferencesStore {
    private let fileURL: URL

    public init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserTranslation", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserTranslation", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("translation_preferences.json")
    }

    public func load() -> BrowserTranslationPreferences {
        let decoder = JSONDecoder()
        return (try? DurableStorage.load(from: fileURL, decoder: decoder) as BrowserTranslationPreferences?)
            ?? BrowserTranslationPreferences()
    }

    public func save(_ preferences: BrowserTranslationPreferences) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(preferences) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }
}
