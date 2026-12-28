import Foundation

/// Role of an artifact file within a Bergamot/Marian translation model bundle.
public enum BergamotArtifactRole: String, Codable, Equatable, Sendable {
    case model
    case sharedVocab
    case sourceVocab
    case targetVocab
    case shortlist
}

/// Downloadable compressed artifact descriptor sourced dynamically from Mozilla Remote Settings.
public struct BergamotModelArtifact: Codable, Equatable, Sendable {
    public let role: BergamotArtifactRole
    public let archiveFileName: String
    public let decompressedFileName: String
    public let downloadURL: URL
    public let compressedSizeBytes: Int64
    public let compressedSHA256: String
    public let decompressedSizeBytes: Int64
    public let decompressedSHA256: String

    public init(
        role: BergamotArtifactRole,
        archiveFileName: String,
        decompressedFileName: String,
        downloadURL: URL,
        compressedSizeBytes: Int64,
        compressedSHA256: String,
        decompressedSizeBytes: Int64,
        decompressedSHA256: String
    ) {
        self.role = role
        self.archiveFileName = archiveFileName
        self.decompressedFileName = decompressedFileName
        self.downloadURL = downloadURL
        self.compressedSizeBytes = compressedSizeBytes
        self.compressedSHA256 = compressedSHA256
        self.decompressedSizeBytes = decompressedSizeBytes
        self.decompressedSHA256 = decompressedSHA256
    }
}

/// Metadata describing an on-device Bergamot/Mozilla translation model bundle targeting English (`"en"`).
public struct BergamotModelDescriptor: Codable, Identifiable, Equatable, Sendable {
    public var id: String { pairCode }

    /// Normalized source language tag (e.g. `"es"`, `"de"`, `"ja"`, `"zh-hans"`).
    public let sourceLanguage: String
    /// Always `"en"` for SwiftDownloadEngine.
    public let targetLanguage: String
    /// Directory key derived from source+target language codes (e.g. `"esen"`, `"zh-hansen"`).
    public let pairCode: String
    /// Localized display name for the source language.
    public let displayName: String
    /// Model architecture reported by Mozilla Remote Settings (e.g. `"base-memory"`, `"tiny"`, `"base"`).
    public let architecture: String
    /// Model version reported by Mozilla Remote Settings (e.g. `"3.0"`, `"3.1"`).
    public let version: String
    /// Exact downloadable artifacts for this bundle.
    public let artifacts: [BergamotModelArtifact]
    /// License identifier for the downloaded model weights.
    public let license: String

    public init(
        sourceLanguage: String,
        targetLanguage: String = "en",
        displayName: String,
        architecture: String = "base-memory",
        version: String = "3.0",
        artifacts: [BergamotModelArtifact] = [],
        license: String = "MPL-2.0"
    ) {
        let normalizedSource = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) ?? sourceLanguage.lowercased()
        let normalizedTarget = targetLanguage.lowercased()
        self.sourceLanguage = normalizedSource
        self.targetLanguage = normalizedTarget
        self.pairCode = "\(normalizedSource)\(normalizedTarget)"
        self.displayName = displayName
        self.architecture = architecture
        self.version = version
        self.artifacts = artifacts
        self.license = license
    }

    public var estimatedDownloadBytes: Int64 {
        let sum = artifacts.reduce(Int64(0)) { $0 + $1.compressedSizeBytes }
        return sum > 0 ? sum : 24_000_000
    }

    public var totalDecompressedBytes: Int64 {
        let sum = artifacts.reduce(Int64(0)) { $0 + $1.decompressedSizeBytes }
        return sum > 0 ? sum : estimatedDownloadBytes * 2
    }

    public var formattedEstimatedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: estimatedDownloadBytes)
    }
}

/// Persisted manifest written next to an installed model bundle so `BergamotTranslationProvider`
/// can resolve all decompressed files offline with zero network dependency.
public struct BergamotInstalledBundleManifest: Codable, Equatable, Sendable {
    public let sourceLanguage: String
    public let targetLanguage: String
    public let pairCode: String
    public let architecture: String
    public let version: String
    public let modelFileName: String
    public let vocabFileNames: [String]
    public let shortlistFileName: String
    public let installedAt: Date

    public init(
        sourceLanguage: String,
        targetLanguage: String,
        pairCode: String,
        architecture: String,
        version: String,
        modelFileName: String,
        vocabFileNames: [String],
        shortlistFileName: String,
        installedAt: Date = Date()
    ) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.pairCode = pairCode
        self.architecture = architecture
        self.version = version
        self.modelFileName = modelFileName
        self.vocabFileNames = vocabFileNames
        self.shortlistFileName = shortlistFileName
        self.installedAt = installedAt
    }
}

/// On-disk paths for a validated, decompressed Bergamot model ready for `TranslateKit`.
public struct BergamotModelFiles: Equatable, Sendable {
    public let sourceLanguage: String
    public let targetLanguage: String
    public let directoryURL: URL
    public let modelURL: URL
    /// One shared SentencePiece `.spm` file, or two (`[srcvocab, trgvocab]`) files.
    public let vocabURLs: [URL]
    public let shortlistURL: URL

    public init(
        sourceLanguage: String,
        targetLanguage: String = "en",
        directoryURL: URL,
        modelURL: URL,
        vocabURLs: [URL],
        shortlistURL: URL
    ) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.directoryURL = directoryURL
        self.modelURL = modelURL
        self.vocabURLs = vocabURLs
        self.shortlistURL = shortlistURL
    }
}

/// Dynamic catalog of English-target Bergamot models fetched from Mozilla Remote Settings.
/// Language availability is populated at runtime rather than hardcoded.
public enum BergamotModelCatalog {
    public static let bundleManifestFileName = "bundle.json"

    private static let lock = NSLock()
    private static var _models: [BergamotModelDescriptor] = []

    public static var models: [BergamotModelDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return _models
    }

    public static func replaceModels(_ newModels: [BergamotModelDescriptor]) {
        lock.lock()
        _models = newModels
        lock.unlock()
    }

    /// Normalizes a BCP-47 tag while preserving Chinese script subtags (`zh-hans`, `zh-hant`).
    public static func normalizeLanguageCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("zh-hant") || trimmed == "zh-tw" || trimmed == "zh-hk" || trimmed == "zh-mo" {
            return "zh-hant"
        }
        if trimmed.hasPrefix("zh-hans") || trimmed == "zh-cn" || trimmed == "zh-sg" || trimmed == "zh" {
            return "zh-hans"
        }

        let primary = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
        return primary.isEmpty ? nil : primary
    }

    public static func descriptor(for sourceLanguage: String?) -> BergamotModelDescriptor? {
        guard let code = normalizeLanguageCode(sourceLanguage) else { return nil }
        return models.first { $0.sourceLanguage == code }
    }

    public static func isSupported(_ sourceLanguage: String?) -> Bool {
        descriptor(for: sourceLanguage) != nil
    }

    /// Reads and validates an installed model bundle strictly from local disk (`bundle.json`).
    public static func resolveInstalledModelFiles(
        for sourceLanguage: String?,
        in modelsDirectory: URL,
        fileManager: FileManager = .default
    ) -> BergamotModelFiles? {
        guard let code = normalizeLanguageCode(sourceLanguage) else { return nil }
        let dir = modelsDirectory.appendingPathComponent("\(code)en", isDirectory: true)
        let manifestURL = dir.appendingPathComponent(bundleManifestFileName)

        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BergamotInstalledBundleManifest.self, from: data),
              !manifest.vocabFileNames.isEmpty else {
            return nil
        }

        let modelURL = dir.appendingPathComponent(manifest.modelFileName)
        let vocabURLs = manifest.vocabFileNames.map { dir.appendingPathComponent($0) }
        let shortlistURL = dir.appendingPathComponent(manifest.shortlistFileName)

        let allURLs = [modelURL, shortlistURL] + vocabURLs
        for url in allURLs {
            guard fileManager.fileExists(atPath: url.path),
                  let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.int64Value > 0 else {
                return nil
            }
        }

        return BergamotModelFiles(
            sourceLanguage: manifest.sourceLanguage,
            targetLanguage: manifest.targetLanguage,
            directoryURL: dir,
            modelURL: modelURL,
            vocabURLs: vocabURLs,
            shortlistURL: shortlistURL
        )
    }
}
