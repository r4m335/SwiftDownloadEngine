import Foundation

/// Metadata describing an on-device Bergamot/Mozilla translation model targeting English (`"en"`).
public struct BergamotModelDescriptor: Identifiable, Equatable, Sendable {
    public var id: String { pairCode }

    /// Normalized ISO 639-1 source language code (e.g. `"es"`, `"de"`, `"fr"`).
    public let sourceLanguage: String
    /// Always `"en"` for SwiftDownloadEngine.
    public let targetLanguage: String
    /// Concatenated pair identifier used in Mozilla model filenames (e.g. `"esen"`).
    public let pairCode: String
    /// Display name for the source language.
    public let displayName: String
    /// Approximate compressed download size in bytes (used for UI and pre-flight storage checks).
    public let estimatedDownloadBytes: Int64
    /// License identifier for the downloaded model artifact.
    public let license: String

    public init(
        sourceLanguage: String,
        targetLanguage: String = "en",
        displayName: String,
        estimatedDownloadBytes: Int64 = 24_000_000,
        license: String = "MPL-2.0"
    ) {
        let normalizedSource = sourceLanguage.lowercased()
        let normalizedTarget = targetLanguage.lowercased()
        self.sourceLanguage = normalizedSource
        self.targetLanguage = normalizedTarget
        self.pairCode = "\(normalizedSource)\(normalizedTarget)"
        self.displayName = displayName
        self.estimatedDownloadBytes = estimatedDownloadBytes
        self.license = license
    }

    public var modelArchiveFileName: String { "model.\(pairCode).intgemm.alphas.bin.gz" }
    public var vocabArchiveFileName: String { "vocab.\(pairCode).spm.gz" }
    public var shortlistArchiveFileName: String { "lex.50.50.\(pairCode).s2t.bin.gz" }

    public var modelFileName: String { "model.\(pairCode).intgemm.alphas.bin" }
    public var vocabFileName: String { "vocab.\(pairCode).spm" }
    public var shortlistFileName: String { "lex.50.50.\(pairCode).s2t.bin" }

    public var archiveFileNames: [String] {
        [modelArchiveFileName, vocabArchiveFileName, shortlistArchiveFileName]
    }

    public var remoteBaseURL: URL {
        URL(string: "https://media.githubusercontent.com/media/mozilla/firefox-translations-models/main/models/tiny/\(pairCode)/")!
    }

    public var formattedEstimatedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: estimatedDownloadBytes)
    }
}

/// On-disk paths for a validated, decompressed Bergamot model ready for `TranslateKit`.
public struct BergamotModelFiles: Equatable, Sendable {
    public let sourceLanguage: String
    public let targetLanguage: String
    public let directoryURL: URL
    public let modelURL: URL
    public let vocabURL: URL
    public let shortlistURL: URL

    public init(
        sourceLanguage: String,
        targetLanguage: String = "en",
        directoryURL: URL,
        modelURL: URL,
        vocabURL: URL,
        shortlistURL: URL
    ) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.directoryURL = directoryURL
        self.modelURL = modelURL
        self.vocabURL = vocabURL
        self.shortlistURL = shortlistURL
    }
}

/// Catalog of English-target tiny student models published by Mozilla (`firefox-translations-models`, MPL-2.0).
public enum BergamotModelCatalog: Sendable {
    public static let supportedLanguageCodes: [String] = [
        "az", "be", "bg", "bn", "bs", "ca", "cs", "da", "de", "el",
        "es", "et", "fa", "fi", "fr", "gu", "he", "hi", "hr", "hu",
        "id", "is", "it", "kn", "lt", "lv", "ml", "ms", "mt", "nb",
        "nl", "nn", "pl", "pt", "ro", "ru", "sk", "sl", "sq", "sr",
        "sv", "ta", "te", "tr", "uk", "vi"
    ]

    public static let models: [BergamotModelDescriptor] = supportedLanguageCodes.map { code in
        let name = BrowserLanguageDetector.displayName(for: code)
        return BergamotModelDescriptor(sourceLanguage: code, targetLanguage: "en", displayName: name)
    }

    public static func normalizeLanguageCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let primary = trimmed
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? trimmed
        return primary.isEmpty ? nil : primary
    }

    public static func descriptor(for sourceLanguage: String?) -> BergamotModelDescriptor? {
        guard let code = normalizeLanguageCode(sourceLanguage) else { return nil }
        return models.first { $0.sourceLanguage == code }
    }

    public static func isSupported(_ sourceLanguage: String?) -> Bool {
        descriptor(for: sourceLanguage) != nil
    }
}
