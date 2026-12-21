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
    public let warnings: [String]

    public init(
        categoryUsages: [StorageCategoryUsage],
        totalDownloadsBytes: Int64,
        totalDownloadsCount: Int,
        partialFiles: [URL],
        partialFilesBytes: Int64,
        freeSpaceBytes: Int64?,
        totalVolumeBytes: Int64?,
        warnings: [String] = []
    ) {
        self.categoryUsages = categoryUsages
        self.totalDownloadsBytes = totalDownloadsBytes
        self.totalDownloadsCount = totalDownloadsCount
        self.partialFiles = partialFiles
        self.partialFilesBytes = partialFilesBytes
        self.freeSpaceBytes = freeSpaceBytes
        self.totalVolumeBytes = totalVolumeBytes
        self.warnings = warnings
    }

    public static var empty: StorageUsageReport {
        StorageUsageReport(
            categoryUsages: DownloadCategory.allCases.map {
                StorageCategoryUsage(category: $0, bytes: 0, fileCount: 0)
            },
            totalDownloadsBytes: 0,
            totalDownloadsCount: 0,
            partialFiles: [],
            partialFilesBytes: 0,
            freeSpaceBytes: nil,
            totalVolumeBytes: nil
        )
    }
}

public struct StorageCleanupFailure: Equatable, Sendable {
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        self.url = url
        self.message = message
    }
}

/// Result of clearing leftover partial files or a category's files.
public struct StorageCleanupResult: Equatable, Sendable {
    public let deletedFileCount: Int
    public let freedBytes: Int64
    public let failures: [StorageCleanupFailure]

    public init(
        deletedFileCount: Int,
        freedBytes: Int64,
        failures: [StorageCleanupFailure] = []
    ) {
        self.deletedFileCount = deletedFileCount
        self.freedBytes = freedBytes
        self.failures = failures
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
        var warnings: [String] = []
        let normalizedActivePaths = Set(activeDestinationPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]

        if let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                warnings.append("Could not scan '\(url.lastPathComponent)': \(error.localizedDescription)")
                return true
            }
        ) {
            for case let fileURL as URL in enumerator {
                let values: URLResourceValues
                do {
                    values = try fileURL.resourceValues(forKeys: Set(keys))
                } catch {
                    warnings.append("Could not inspect '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
                    continue
                }
                guard values.isRegularFile == true else {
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
        } else {
            warnings.append("Could not scan '\(baseDirectory.lastPathComponent)'.")
        }

        for tempDir in additionalTempDirectories {
            guard fileManager.fileExists(atPath: tempDir.path) else { continue }
            guard let enumerator = fileManager.enumerator(
                    at: tempDir,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { url, error in
                        warnings.append("Could not scan '\(url.lastPathComponent)': \(error.localizedDescription)")
                        return true
                    }
                  ) else {
                warnings.append("Could not scan '\(tempDir.lastPathComponent)'.")
                continue
            }
            for case let fileURL as URL in enumerator {
                let values: URLResourceValues
                do {
                    values = try fileURL.resourceValues(forKeys: Set(keys))
                } catch {
                    warnings.append("Could not inspect '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
                    continue
                }
                guard values.isRegularFile == true else {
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
            totalVolumeBytes: volumeInfo.totalBytes,
            warnings: warnings
        )
    }

    /// Performs storage analysis on a utility executor.
    public static func analyzeAsync(
        in baseDirectory: URL,
        additionalTempDirectories: [URL] = [],
        activeDestinationPaths: Set<String> = []
    ) async -> StorageUsageReport {
        await Task.detached(priority: .utility) {
            analyze(
                in: baseDirectory,
                additionalTempDirectories: additionalTempDirectories,
                activeDestinationPaths: activeDestinationPaths
            )
        }.value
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
        var failures = report.warnings.map {
            StorageCleanupFailure(url: baseDirectory, message: $0)
        }

        for fileURL in report.partialFiles {
            let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            do {
                try fileManager.removeItem(at: fileURL)
                deletedCount += 1
                freedBytes += size
            } catch {
                PipelineLogger.shared.log("[StorageUsage] Failed to remove partial file '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
                failures.append(StorageCleanupFailure(url: fileURL, message: error.localizedDescription))
            }
        }

        return StorageCleanupResult(
            deletedFileCount: deletedCount,
            freedBytes: freedBytes,
            failures: failures
        )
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
        var failures: [StorageCleanupFailure] = []

        guard let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                failures.append(StorageCleanupFailure(
                    url: url,
                    message: "Could not scan this location: \(error.localizedDescription)"
                ))
                return true
            }
        ) else {
            return StorageCleanupResult(
                deletedFileCount: 0,
                freedBytes: 0,
                failures: [StorageCleanupFailure(
                    url: baseDirectory,
                    message: "Could not scan this directory."
                )]
            )
        }

        var targets: [(URL, Int64)] = []
        for case let fileURL as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try fileURL.resourceValues(forKeys: Set(keys))
            } catch {
                failures.append(StorageCleanupFailure(
                    url: fileURL,
                    message: "Could not inspect this file: \(error.localizedDescription)"
                ))
                continue
            }
            guard values.isRegularFile == true, !isPartialOrTemporaryFile(fileURL) else {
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
                failures.append(StorageCleanupFailure(url: fileURL, message: error.localizedDescription))
            }
        }

        return StorageCleanupResult(
            deletedFileCount: deletedCount,
            freedBytes: freedBytes,
            failures: failures
        )
    }

    /// Removes leftover partial files on a utility executor.
    public static func clearPartialFilesAsync(
        in baseDirectory: URL,
        additionalTempDirectories: [URL] = [],
        activeDestinationPaths: Set<String> = []
    ) async -> StorageCleanupResult {
        await Task.detached(priority: .utility) {
            clearPartialFiles(
                in: baseDirectory,
                additionalTempDirectories: additionalTempDirectories,
                activeDestinationPaths: activeDestinationPaths
            )
        }.value
    }

    /// Removes a category's completed files on a utility executor.
    public static func clearCategoryFilesAsync(
        _ category: DownloadCategory,
        in baseDirectory: URL,
        activeDestinationPaths: Set<String> = []
    ) async -> StorageCleanupResult {
        await Task.detached(priority: .utility) {
            clearCategoryFiles(
                category,
                in: baseDirectory,
                activeDestinationPaths: activeDestinationPaths
            )
        }.value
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
