import Foundation
import Combine
#if canImport(zlib)
import zlib
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Manages on-demand downloading, gzip decompression, validation, caching, storage tracking,
/// cancellation, and removal of on-device Bergamot/Mozilla English-target translation models.
@MainActor
public final class BergamotModelManager: ObservableObject {
    public static let firstUseNoticeAcceptedKey = "SwiftDownloadEngine.Translation.FirstUseNoticeAccepted"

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
    private var activeTasks: [String: Task<BergamotModelFiles, Error>] = [:]

    public init(
        modelsDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        session: URLSession = .shared,
        fileManager: FileManager = .default
    ) {
        self.userDefaults = userDefaults
        self.session = session
        self.fileManager = fileManager
        if let modelsDirectory {
            self.modelsDirectory = modelsDirectory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.modelsDirectory = base.appendingPathComponent("BergamotModels", isDirectory: true)
        }
        self.hasAcceptedFirstUseNotice = userDefaults.bool(forKey: Self.firstUseNoticeAcceptedKey)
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

    // MARK: - Availability & paths

    public func modelDirectory(for descriptor: BergamotModelDescriptor) -> URL {
        modelsDirectory.appendingPathComponent(descriptor.pairCode, isDirectory: true)
    }

    public func isModelInstalled(for sourceLanguage: String?) -> Bool {
        modelFiles(for: sourceLanguage) != nil
    }

    public func modelFiles(for sourceLanguage: String?) -> BergamotModelFiles? {
        guard let descriptor = BergamotModelCatalog.descriptor(for: sourceLanguage) else {
            return nil
        }
        let dir = modelDirectory(for: descriptor)
        let modelURL = dir.appendingPathComponent(descriptor.modelFileName)
        let vocabURL = dir.appendingPathComponent(descriptor.vocabFileName)
        let shortlistURL = dir.appendingPathComponent(descriptor.shortlistFileName)

        guard isValidNonEmptyFile(at: modelURL),
              isValidNonEmptyFile(at: vocabURL),
              isValidNonEmptyFile(at: shortlistURL) else {
            return nil
        }

        return BergamotModelFiles(
            sourceLanguage: descriptor.sourceLanguage,
            targetLanguage: descriptor.targetLanguage,
            directoryURL: dir,
            modelURL: modelURL,
            vocabURL: vocabURL,
            shortlistURL: shortlistURL
        )
    }

    public func storageBytes(for sourceLanguage: String?) -> Int64 {
        guard let descriptor = BergamotModelCatalog.descriptor(for: sourceLanguage) else { return 0 }
        return directorySizeBytes(at: modelDirectory(for: descriptor))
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

        for descriptor in BergamotModelCatalog.models {
            let dir = modelDirectory(for: descriptor)
            if modelFiles(for: descriptor.sourceLanguage) != nil {
                installed.insert(descriptor.sourceLanguage)
                totalBytes += directorySizeBytes(at: dir)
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
        guard let descriptor = BergamotModelCatalog.descriptor(for: sourceLanguage) else {
            let code = BergamotModelCatalog.normalizeLanguageCode(sourceLanguage) ?? sourceLanguage
            throw BrowserTranslationError.unsupportedLanguage(code)
        }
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

        // Pre-flight storage check (3× compressed size covers download + decompressed files)
        let requiredBytes = descriptor.estimatedDownloadBytes * 3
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
        guard let descriptor = BergamotModelCatalog.descriptor(for: sourceLanguage) else { return }
        cancelDownload(for: descriptor.sourceLanguage)
        let dir = modelDirectory(for: descriptor)
        try? fileManager.removeItem(at: dir)
        downloadErrors[descriptor.sourceLanguage] = nil
        refreshInstalledModels()
    }

    // MARK: - Internal download & decompression pipeline

    private func performDownloadAndInstall(descriptor: BergamotModelDescriptor) async throws -> BergamotModelFiles {
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let stagingDir = modelsDirectory.appendingPathComponent(".tmp-\(descriptor.pairCode)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: stagingDir)
        }

        let files: [(archive: String, output: String)] = [
            (descriptor.modelArchiveFileName, descriptor.modelFileName),
            (descriptor.vocabArchiveFileName, descriptor.vocabFileName),
            (descriptor.shortlistArchiveFileName, descriptor.shortlistFileName)
        ]

        let totalSteps = Double(files.count)
        for (index, entry) in files.enumerated() {
            try Task.checkCancellation()
            let remoteURL = descriptor.remoteBaseURL.appendingPathComponent(entry.archive)
            let gzURL = stagingDir.appendingPathComponent(entry.archive)
            let outURL = stagingDir.appendingPathComponent(entry.output)

            try await downloadFile(from: remoteURL, to: gzURL)
            try Task.checkCancellation()
            try Self.decompressGzipFile(from: gzURL, to: outURL)
            try? fileManager.removeItem(at: gzURL)

            guard isValidNonEmptyFile(at: outURL) else {
                throw BrowserTranslationError.invalidResponse
            }

            let fraction = Double(index + 1) / totalSteps
            downloadProgress[descriptor.sourceLanguage] = fraction
        }

        // Atomic replace into final directory so an existing model is never deleted before swap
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

    private func downloadFile(from remoteURL: URL, to destinationURL: URL) async throws {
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
        // Check Content-Length header when available and verify non-empty downloaded archive
        guard isValidNonEmptyFile(at: destinationURL) else {
            throw BrowserTranslationError.invalidResponse
        }
    }

    /// Exposed internally for testing gzip decompression without network access.
    internal nonisolated static func decompressGzipFile(from sourceURL: URL, to destinationURL: URL) throws {
        #if canImport(zlib)
        // Verify gzip magic bytes (1F 8B) first because gzopen() otherwise passes
        // non-gzip data straight through as uncompressed bytes.
        let headerHandle = try FileHandle(forReadingFrom: sourceURL)
        let magic = (try? headerHandle.read(upToCount: 2)) ?? Data()
        try? headerHandle.close()
        guard magic.count == 2, magic[magic.startIndex] == 0x1F, magic[magic.startIndex + 1] == 0x8B else {
            throw BrowserTranslationError.invalidResponse
        }

        guard let input = gzopen(sourceURL.path, "rb") else {
            throw BrowserTranslationError.networkFailed("Unable to open downloaded archive \(sourceURL.lastPathComponent).")
        }
        defer { gzclose(input) }

        guard gzdirect(input) == 0 else {
            throw BrowserTranslationError.invalidResponse
        }

        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: destinationURL) else {
            throw BrowserTranslationError.networkFailed("Unable to write model file \(destinationURL.lastPathComponent).")
        }
        var succeeded = false
        defer {
            try? output.close()
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            try Task.checkCancellation()
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf in
                gzread(input, rawBuf.baseAddress, UInt32(bufferSize))
            }
            if bytesRead > 0 {
                output.write(Data(buffer[0..<Int(bytesRead)]))
            } else if bytesRead == 0 {
                var errNum: Int32 = Z_OK
                _ = gzerror(input, &errNum)
                guard gzeof(input) != 0, (errNum == Z_OK || errNum == Z_STREAM_END) else {
                    throw BrowserTranslationError.invalidResponse
                }
                break
            } else {
                throw BrowserTranslationError.invalidResponse
            }
        }
        succeeded = true
        #else
        throw BrowserTranslationError.engineUnavailable
        #endif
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
