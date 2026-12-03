import Foundation

/// Disk usage summary for a single `DownloadCategory`.
public struct StorageCategoryUsage: Identifiable, Equatable, Sendable {
    public let category: DownloadCategory
    public let bytes: Int64
    public let fileCount: Int

    public var id: String { category.rawValue }

    public init(category: DownloadCategory, bytes: Int64, fileCount: Int) {
        self.category = category
        self.bytes = bytes
        self.fileCount = fileCount
    }
}

/// Complete storage breakdown for the app's downloads directory and device volume.
public struct StorageUsageReport: Equatable, Sendable {
    public let categoryUsages: [StorageCategoryUsage]
    public let totalDownloadsBytes: Int64
    public let totalDownloadsCount: Int
    public let partialFiles: [URL]
    public let partialFilesBytes: Int64
    public let freeSpaceBytes: Int64?
    public let totalVolumeBytes: Int64?

    public init(
        categoryUsages: [StorageCategoryUsage],
        totalDownloadsBytes: Int64,
        totalDownloadsCount: Int,
        partialFiles: [URL],
        partialFilesBytes: Int64,
        freeSpaceBytes: Int64?,
        totalVolumeBytes: Int64?
    ) {
        self.categoryUsages = categoryUsages
        self.totalDownloadsBytes = totalDownloadsBytes
        self.totalDownloadsCount = totalDownloadsCount
        self.partialFiles = partialFiles
        self.partialFilesBytes = partialFilesBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.totalVolumeBytes = totalVolumeBytes
    }
}

/// Result of clearing leftover partial files or a category's files.
public struct StorageCleanupResult: Equatable, Sendable {
    public let deletedFileCount: Int
    public let freedBytes: Int64

    public init(deletedFileCount: Int, freedBytes: Int64) {
        self.deletedFileCount = deletedFileCount
        self.freedBytes = freedBytes
    }
}

/// Computes storage usage across completed download categories, leftover partial files, and volume free space.
public enum StorageUsageAnalyzer: Sendable {
    private static let partialExtensions: Set<String> = ["part", "tmp", "partial", "crdownload", "download"]

    /// Returns `true` if the URL represents a temporary or partial download artifact.
    public static func isPartialOrTemporaryFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if partialExtensions.contains(ext) {
            return true
        }
        let name = url.lastPathComponent.lowercased()
        return name.contains(".part.") || name.hasSuffix(".part") || name.hasPrefix(".probe_")
    }

    /// Scans `baseDirectory` (and optionally `additionalTempDirectories`) to build a `StorageUsageReport`.
    /// Files matching `activeDestinationPaths` are excluded from leftover partial file reporting.
    public static func analyze(
        in baseDirectory: URL,
        additionalTempDirectories: [URL] = [],
        activeDestinationPaths: Set<String> = [],
        fileManager: FileManager = .default
    ) -> StorageUsageReport {
        var bytesByCategory: [DownloadCategory: Int64] = [:]
        var countsByCategory: [DownloadCategory: Int] = [:]
        for cat in DownloadCategory.allCases {
            bytesByCategory[cat] = 0
            countsByCategory[cat] = 0
        }

        var partialFiles: [URL] = []
        var partialBytes: Int64 = 0
        var totalDownloadsBytes: Int64 = 0
        var totalDownloadsCount: Int = 0
        let normalizedActivePaths = Set(activeDestinationPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]

        if let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                guard let values = tryLogged({ try fileURL.resourceValues(forKeys: Set(keys)) }),
                      values.isRegularFile == true else {
                    continue
                }
                let size = Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0)
                let stdPath = fileURL.standardizedFileURL.path

                if isPartialOrTemporaryFile(fileURL) {
                    if !normalizedActivePaths.contains(stdPath) {
                        partialFiles.append(fileURL)
                        partialBytes += size
                    }
                    continue
                }

                let ext = fileURL.pathExtension.lowercased()
                if ext == "json" || ext == "meta" {
                    continue
                }

                let category = DownloadCategoryClassifier.classify(url: fileURL, mimeType: nil)
                bytesByCategory[category, default: 0] += size
                countsByCategory[category, default: 0] += 1
                totalDownloadsBytes += size
                totalDownloadsCount += 1
            }
        }

        for tempDir in additionalTempDirectories {
            guard fileManager.fileExists(atPath: tempDir.path),
                  let enumerator = fileManager.enumerator(
                    at: tempDir,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                  ) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                guard let values = tryLogged({ try fileURL.resourceValues(forKeys: Set(keys)) }),
                      values.isRegularFile == true else {
                    continue
                }
                let stdPath = fileURL.standardizedFileURL.path
                guard !normalizedActivePaths.contains(stdPath) else { continue }
                let size = Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0)
                partialFiles.append(fileURL)
                partialBytes += size
            }
        }

        let categoryUsages = DownloadCategory.allCases.map { cat in
            StorageCategoryUsage(
                category: cat,
                bytes: bytesByCategory[cat, default: 0],
                fileCount: countsByCategory[cat, default: 0]
            )
        }
        .sorted { $0.bytes > $1.bytes }

        let volumeInfo = queryVolumeSpace(for: baseDirectory, fileManager: fileManager)

        return StorageUsageReport(
            categoryUsages: categoryUsages,
            totalDownloadsBytes: totalDownloadsBytes,
            totalDownloadsCount: totalDownloadsCount,
            partialFiles: partialFiles,
            partialFilesBytes: partialBytes,
            freeSpaceBytes: volumeInfo.freeBytes,
            totalVolumeBytes: volumeInfo.totalBytes
        )
    }

    /// Removes leftover partial and temporary files, returning the count and freed bytes.
    @discardableResult
    public static func clearPartialFiles(
        in baseDirectory: URL,
        additionalTempDirectories: [URL] = [],
        activeDestinationPaths: Set<String> = [],
        fileManager: FileManager = .default
    ) -> StorageCleanupResult {
        let report = analyze(
            in: baseDirectory,
            additionalTempDirectories: additionalTempDirectories,
            activeDestinationPaths: activeDestinationPaths,
            fileManager: fileManager
        )
        var deletedCount = 0
        var freedBytes: Int64 = 0

        for fileURL in report.partialFiles {
            let attrs = tryLogged({ try fileManager.attributesOfItem(atPath: fileURL.path) })
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            do {
                try fileManager.removeItem(at: fileURL)
                deletedCount += 1
                freedBytes += size
            } catch {
                PipelineLogger.shared.log("[StorageUsage] Failed to remove partial file '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        return StorageCleanupResult(deletedFileCount: deletedCount, freedBytes: freedBytes)
    }

    /// Removes all completed files in `baseDirectory` belonging to `category` (excluding any active transfer paths).
    @discardableResult
    public static func clearCategoryFiles(
        _ category: DownloadCategory,
        in baseDirectory: URL,
        activeDestinationPaths: Set<String> = [],
        fileManager: FileManager = .default
    ) -> StorageCleanupResult {
        let normalizedActivePaths = Set(activeDestinationPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var deletedCount = 0
        var freedBytes: Int64 = 0

        guard let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return StorageCleanupResult(deletedFileCount: 0, freedBytes: 0)
        }

        var targets: [(URL, Int64)] = []
        for case let fileURL as URL in enumerator {
            guard let values = tryLogged({ try fileURL.resourceValues(forKeys: Set(keys)) }),
                  values.isRegularFile == true,
                  !isPartialOrTemporaryFile(fileURL) else {
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            if ext == "json" || ext == "meta" { continue }
            let stdPath = fileURL.standardizedFileURL.path
            guard !normalizedActivePaths.contains(stdPath) else { continue }
            guard DownloadCategoryClassifier.classify(url: fileURL, mimeType: nil) == category else { continue }
            targets.append((fileURL, Int64(values.fileSize ?? 0)))
        }

        for (fileURL, size) in targets {
            do {
                try fileManager.removeItem(at: fileURL)
                deletedCount += 1
                freedBytes += size
            } catch {
                PipelineLogger.shared.log("[StorageUsage] Failed to remove file '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
            }
        }

        return StorageCleanupResult(deletedFileCount: deletedCount, freedBytes: freedBytes)
    }

    private static func queryVolumeSpace(for url: URL, fileManager: FileManager) -> (freeBytes: Int64?, totalBytes: Int64?) {
        #if os(iOS) || os(macOS) || os(tvOS) || os(watchOS)
        if let values = tryLogged({ try url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]) }) {
            let free = values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
            let total = values.volumeTotalCapacity.map(Int64.init)
            if free != nil || total != nil {
                return (free, total)
            }
        }
        #endif
        if let attrs = tryLogged({ try fileManager.attributesOfFileSystem(forPath: url.path) }) {
            let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value
            let total = (attrs[.systemSize] as? NSNumber)?.int64Value
            return (free, total)
        }
        return (nil, nil)
    }
}
