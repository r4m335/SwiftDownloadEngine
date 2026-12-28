import Foundation
import Combine
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Manages dynamic Remote Settings catalog fetching, on-demand Zstandard downloads,
/// dual SHA-256 integrity verification (compressed + decompressed), atomic installation,
/// storage tracking, cancellation, retries, and removal of Bergamot translation models.
@MainActor
public final class BergamotModelManager: ObservableObject {
    public static let firstUseNoticeAcceptedKey = "SwiftDownloadEngine.Translation.FirstUseNoticeAccepted"
    public static let cachedCatalogFileName = "catalog.json"

    @Published public private(set) var availableModels: [BergamotModelDescriptor] = []
    @Published public private(set) var isRefreshingCatalog: Bool = false
    @Published public private(set) var catalogError: String?
    @Published public private(set) var installedLanguageCodes: Set<String> = []
    @Published public private(set) var activeDownloads: Set<String> = []
    @Published public private(set) var downloadProgress: [String: Double] = [:]
    @Published public private(set) var downloadErrors: [String: String] = [:]
    @Published public private(set) var totalStorageBytes: Int64 = 0
    @Published public private(set) var hasAcceptedFirstUseNotice: Bool

    public let modelsDirectory: URL
    private let userDefaults: UserDefaults
    private let session: URLSession
    private let fileManager: FileManager
    private let remoteSettingsClient: MozillaRemoteSettingsClient
    private let maxDownloadRetries: Int
    private var activeTasks: [String: Task<BergamotModelFiles, Error>] = [:]

    public init(
        modelsDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        session: URLSession = .shared,
        fileManager: FileManager = .default,
        remoteSettingsClient: MozillaRemoteSettingsClient? = nil,
        maxDownloadRetries: Int = 2
    ) {
        self.userDefaults = userDefaults
        self.session = session
        self.fileManager = fileManager
        self.remoteSettingsClient = remoteSettingsClient ?? MozillaRemoteSettingsClient(session: session)
        self.maxDownloadRetries = max(0, maxDownloadRetries)
        if let modelsDirectory {
            self.modelsDirectory = modelsDirectory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.modelsDirectory = base.appendingPathComponent("BergamotModels", isDirectory: true)
        }
        self.hasAcceptedFirstUseNotice = userDefaults.bool(forKey: Self.firstUseNoticeAcceptedKey)
        loadCachedCatalog()
        refreshInstalledModels()
    }

    // MARK: - First-use notice

    public func acceptFirstUseNotice() {
        hasAcceptedFirstUseNotice = true
        userDefaults.set(true, forKey: Self.firstUseNoticeAcceptedKey)
    }

    public func resetFirstUseNotice() {
        hasAcceptedFirstUseNotice = false
        userDefaults.set(false, forKey: Self.firstUseNoticeAcceptedKey)
    }

    // MARK: - Dynamic Catalog

    private var cachedCatalogURL: URL {
        modelsDirectory.appendingPathComponent(Self.cachedCatalogFileName)
    }

    private func loadCachedCatalog() {
        guard let data = try? Data(contentsOf: cachedCatalogURL),
              let cached = try? JSONDecoder().decode([BergamotModelDescriptor].self, from: data) else {
            return
        }
        availableModels = cached
        BergamotModelCatalog.replaceModels(cached)
    }

    private func persistCatalog(_ models: [BergamotModelDescriptor]) {
        try? fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(models) {
            try? encoded.write(to: cachedCatalogURL, options: .atomic)
        }
    }

    /// Fetches the latest English-target model catalog from Mozilla Remote Settings.
    @discardableResult
    public func refreshCatalog() async throws -> [BergamotModelDescriptor] {
        guard !isRefreshingCatalog else { return availableModels }
        isRefreshingCatalog = true
        catalogError = nil
        defer { isRefreshingCatalog = false }

        do {
            let fetched = try await remoteSettingsClient.fetchEnglishTargetModels()
            availableModels = fetched
            BergamotModelCatalog.replaceModels(fetched)
            persistCatalog(fetched)
            refreshInstalledModels()
            return fetched
        } catch {
            catalogError = error.localizedDescription
            throw error
        }
    }

    public func descriptor(for sourceLanguage: String?) -> BergamotModelDescriptor? {
        guard let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) else { return nil }
        return availableModels.first { $0.sourceLanguage == code }
            ?? BergamotModelCatalog.descriptor(for: code)
    }

    // MARK: - Availability & paths

    public func modelDirectory(for pairCode: String) -> URL {
        modelsDirectory.appendingPathComponent(pairCode, isDirectory: true)
    }

    public func modelDirectory(for descriptor: BergamotModelDescriptor) -> URL {
        modelDirectory(for: descriptor.pairCode)
    }

    public func isModelInstalled(for sourceLanguage: String?) -> Bool {
        modelFiles(for: sourceLanguage) != nil
    }

    public func modelFiles(for sourceLanguage: String?) -> BergamotModelFiles? {
        BergamotModelCatalog.resolveInstalledModelFiles(
            for: sourceLanguage,
            in: modelsDirectory,
            fileManager: fileManager
        )
    }

    public func storageBytes(for sourceLanguage: String?) -> Int64 {
        guard let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) else { return 0 }
        return directorySizeBytes(at: modelDirectory(for: "\(code)en"))
    }

    public var formattedTotalStorage: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalStorageBytes)
    }

    public func availableDiskSpaceBytes() -> Int64? {
        try? fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        #if os(iOS) || os(macOS)
        if let values = try? modelsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        if let attrs = try? fileManager.attributesOfFileSystem(forPath: modelsDirectory.path),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }

    public func refreshInstalledModels() {
        var installed: Set<String> = []
        var totalBytes: Int64 = 0

        if let entries = try? fileManager.contentsOfDirectory(
            at: modelsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries {
                let manifestURL = entry.appendingPathComponent(BergamotModelCatalog.bundleManifestFileName)
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? JSONDecoder().decode(BergamotInstalledBundleManifest.self, from: data),
                      BergamotModelCatalog.resolveInstalledModelFiles(
                        for: manifest.sourceLanguage,
                        in: modelsDirectory,
                        fileManager: fileManager
                      ) != nil else {
                    continue
                }
                installed.insert(manifest.sourceLanguage)
                totalBytes += directorySizeBytes(at: entry)
            }
        }

        installedLanguageCodes = installed
        totalStorageBytes = totalBytes
    }

    // MARK: - Download / cancel / remove

    public func cancelDownload(for sourceLanguage: String) {
        guard let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) else { return }
        activeTasks[code]?.cancel()
        activeTasks[code] = nil
        activeDownloads.remove(code)
        downloadProgress[code] = nil
    }

    @discardableResult
    public func downloadModel(for sourceLanguage: String) async throws -> BergamotModelFiles {
        if availableModels.isEmpty {
            _ = try? await refreshCatalog()
        }
        guard let descriptor = descriptor(for: sourceLanguage) else {
            let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) ?? sourceLanguage
            throw BrowserTranslationError.unsupportedLanguage(code)
        }
        guard !descriptor.artifacts.isEmpty else {
            throw BrowserTranslationError.unsupportedLanguage(descriptor.sourceLanguage)
        }
        return try await downloadModel(descriptor: descriptor)
    }

    @discardableResult
    public func downloadModel(descriptor: BergamotModelDescriptor) async throws -> BergamotModelFiles {
        let code = descriptor.sourceLanguage

        // Already installed and valid
        if let existing = modelFiles(for: code) {
            refreshInstalledModels()
            return existing
        }

        // Prevent duplicate concurrent downloads
        if let existingTask = activeTasks[code] {
            return try await existingTask.value
        }

        // Pre-flight storage check (compressed + decompressed + 16 MB safety margin)
        let requiredBytes = descriptor.estimatedDownloadBytes + descriptor.totalDecompressedBytes + 16_000_000
        if let available = availableDiskSpaceBytes(), available < requiredBytes {
            let err = BrowserTranslationError.insufficientStorage(
                requiredBytes: requiredBytes,
                availableBytes: available
            )
            downloadErrors[code] = err.localizedDescription
            throw err
        }

        downloadErrors[code] = nil
        activeDownloads.insert(code)
        downloadProgress[code] = 0.0

        let task = Task<BergamotModelFiles, Error> { [weak self] in
            guard let self else { throw BrowserTranslationError.cancelled }
            return try await self.performDownloadAndInstall(descriptor: descriptor)
        }
        activeTasks[code] = task

        do {
            let files = try await task.value
            activeTasks[code] = nil
            activeDownloads.remove(code)
            downloadProgress[code] = 1.0
            refreshInstalledModels()
            return files
        } catch {
            activeTasks[code] = nil
            activeDownloads.remove(code)
            downloadProgress[code] = nil
            if error is CancellationError {
                downloadErrors[code] = nil
                throw BrowserTranslationError.cancelled
            }
            downloadErrors[code] = error.localizedDescription
            throw error
        }
    }

    public func removeModel(for sourceLanguage: String) {
        guard let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) else { return }
        cancelDownload(for: code)
        try? fileManager.removeItem(at: modelDirectory(for: "\(code)en"))
        downloadErrors[code] = nil
        refreshInstalledModels()
    }

    // MARK: - Internal download, SHA-256 verification, Zstd decompression & atomic install

    private func performDownloadAndInstall(descriptor: BergamotModelDescriptor) async throws -> BergamotModelFiles {
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let stagingDir = modelsDirectory.appendingPathComponent(".tmp-\(descriptor.pairCode)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: stagingDir)
        }

        var modelFileName: String?
        var vocabFileNames: [String] = []
        var shortlistFileName: String?

        let totalBytes = max(Int64(1), descriptor.estimatedDownloadBytes)
        var completedBytes: Int64 = 0

        for artifact in descriptor.artifacts {
            try Task.checkCancellation()
            let archiveURL = stagingDir.appendingPathComponent(artifact.archiveFileName)
            let outputURL = stagingDir.appendingPathComponent(artifact.decompressedFileName)

            PipelineLogger.shared.log(stage: .browser, message: "[Translation] Downloading \(artifact.role.rawValue): \(artifact.downloadURL.lastPathComponent) (\(artifact.compressedSizeBytes) bytes)")
            // 1. Download .zst attachment with bounded retries
            try await downloadFileWithRetry(from: artifact.downloadURL, to: archiveURL)
            try Task.checkCancellation()

            // 2. Verify compressed SHA-256 before decompressing
            try BergamotZstdDecompressor.verifySHA256(of: archiveURL, expectedHex: artifact.compressedSHA256)
            try Task.checkCancellation()

            // 3. Decompress .zst frame strictly
            try BergamotZstdDecompressor.decompressFile(from: archiveURL, to: outputURL)
            try? fileManager.removeItem(at: archiveURL)
            try Task.checkCancellation()

            // 4. Verify decompressed SHA-256 before installing
            try BergamotZstdDecompressor.verifySHA256(of: outputURL, expectedHex: artifact.decompressedSHA256)
            PipelineLogger.shared.log(stage: .browser, message: "[Translation] Verified & decompressed \(artifact.role.rawValue): \(artifact.decompressedFileName)")

            switch artifact.role {
            case .model:
                modelFileName = artifact.decompressedFileName
            case .sharedVocab, .sourceVocab, .targetVocab:
                vocabFileNames.append(artifact.decompressedFileName)
            case .shortlist:
                shortlistFileName = artifact.decompressedFileName
            }

            completedBytes += artifact.compressedSizeBytes
            downloadProgress[descriptor.sourceLanguage] = min(0.99, Double(completedBytes) / Double(totalBytes))
        }

        guard let modelFileName, let shortlistFileName, !vocabFileNames.isEmpty else {
            throw BrowserTranslationError.invalidResponse
        }

        // Write bundle.json inside stagingDir so installed files resolve offline
        let manifest = BergamotInstalledBundleManifest(
            sourceLanguage: descriptor.sourceLanguage,
            targetLanguage: descriptor.targetLanguage,
            pairCode: descriptor.pairCode,
            architecture: descriptor.architecture,
            version: descriptor.version,
            modelFileName: modelFileName,
            vocabFileNames: vocabFileNames,
            shortlistFileName: shortlistFileName
        )
        let manifestURL = stagingDir.appendingPathComponent(BergamotModelCatalog.bundleManifestFileName)
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: manifestURL, options: .atomic)

        // 5. Atomic replace into final directory
        let finalDir = modelDirectory(for: descriptor)
        if fileManager.fileExists(atPath: finalDir.path) {
            #if os(iOS) || os(macOS)
            _ = try fileManager.replaceItemAt(finalDir, withItemAt: stagingDir)
            #else
            let backupDir = modelsDirectory.appendingPathComponent(".bak-\(descriptor.pairCode)-\(UUID().uuidString)", isDirectory: true)
            try fileManager.moveItem(at: finalDir, to: backupDir)
            do {
                try fileManager.moveItem(at: stagingDir, to: finalDir)
                try? fileManager.removeItem(at: backupDir)
            } catch {
                try? fileManager.moveItem(at: backupDir, to: finalDir)
                throw error
            }
            #endif
        } else {
            try fileManager.moveItem(at: stagingDir, to: finalDir)
        }

        guard let installed = modelFiles(for: descriptor.sourceLanguage) else {
            throw BrowserTranslationError.invalidResponse
        }
        return installed
    }

    private func downloadFileWithRetry(from remoteURL: URL, to destinationURL: URL) async throws {
        var lastError: Error?
        for attempt in 0...maxDownloadRetries {
            try Task.checkCancellation()
            do {
                try await downloadFileOnce(from: remoteURL, to: destinationURL)
                return
            } catch let error as BrowserTranslationError {
                if case .cancelled = error { throw error }
                lastError = error
            } catch is CancellationError {
                throw BrowserTranslationError.cancelled
            } catch {
                lastError = BrowserTranslationError.networkFailed(error.localizedDescription)
            }

            if attempt < maxDownloadRetries {
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 300_000_000)
            }
        }
        throw lastError ?? BrowserTranslationError.networkFailed("Download failed.")
    }

    private func downloadFileOnce(from remoteURL: URL, to destinationURL: URL) async throws {
        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await session.download(from: remoteURL)
        } catch is CancellationError {
            throw BrowserTranslationError.cancelled
        } catch {
            throw BrowserTranslationError.networkFailed(error.localizedDescription)
        }
        defer {
            try? fileManager.removeItem(at: tempURL)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BrowserTranslationError.networkFailed("HTTP \(http.statusCode) for \(remoteURL.lastPathComponent)")
        }

        if fileManager.fileExists(atPath: destinationURL.path) {
            try? fileManager.removeItem(at: destinationURL)
        }
        try fileManager.moveItem(at: tempURL, to: destinationURL)
        guard isValidNonEmptyFile(at: destinationURL) else {
            throw BrowserTranslationError.invalidResponse
        }
    }

    private func isValidNonEmptyFile(at url: URL) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    private func directorySizeBytes(at url: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
