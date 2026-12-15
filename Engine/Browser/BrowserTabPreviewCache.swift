import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// In-memory and disk cache for visual tab thumbnails and website previews.
///
/// Security & Privacy Guarantees:
/// - Incognito tab previews are strictly ephemeral: stored only in memory while the tab
///   is open and NEVER written to persistent disk storage.
/// - When an incognito tab is closed, its memory cache is purged immediately.
@MainActor
public final class BrowserTabPreviewCache {
    private var memoryCache: [UUID: Data] = [:]
    private var memoryAccessOrder: [UUID] = []
    private var currentMemoryBytes: Int = 0
    private let fileManager = FileManager.default
    private let cacheDirectoryURL: URL?

    public let maxMemoryBytes: Int
    public let maxDiskBytes: Int
    public let maxDiskAge: TimeInterval

    public var memoryUsageBytes: Int { currentMemoryBytes }
    public var memoryEntryCount: Int { memoryCache.count }

    public init(
        customCacheDirectoryURL: URL? = nil,
        maxMemoryBytes: Int = 25 * 1024 * 1024,
        maxDiskBytes: Int = 50 * 1024 * 1024,
        maxDiskAge: TimeInterval = 7 * 24 * 60 * 60
    ) {
        self.maxMemoryBytes = max(0, maxMemoryBytes)
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.maxDiskAge = max(0, maxDiskAge)
        if let customCacheDirectoryURL {
            self.cacheDirectoryURL = customCacheDirectoryURL
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            self.cacheDirectoryURL = caches?.appendingPathComponent("TabPreviews", isDirectory: true)
        }

        if let dir = cacheDirectoryURL {
            tryLogged({ try fileManager.createDirectory(at: dir, withIntermediateDirectories: true) })
            pruneDiskCache()
        }
    }

    private func touchMemoryKey(_ tabID: UUID) {
        if let idx = memoryAccessOrder.firstIndex(of: tabID) {
            memoryAccessOrder.remove(at: idx)
        }
        memoryAccessOrder.append(tabID)
    }

    private func removeMemoryEntry(for tabID: UUID) {
        if let removed = memoryCache.removeValue(forKey: tabID) {
            currentMemoryBytes = max(0, currentMemoryBytes - removed.count)
        }
        if let idx = memoryAccessOrder.firstIndex(of: tabID) {
            memoryAccessOrder.remove(at: idx)
        }
    }

    private func storeInMemory(_ data: Data, for tabID: UUID) {
        if let existing = memoryCache[tabID] {
            currentMemoryBytes = max(0, currentMemoryBytes - existing.count)
        }
        memoryCache[tabID] = data
        currentMemoryBytes += data.count
        touchMemoryKey(tabID)
        evictMemoryIfNeeded()
    }

    private func evictMemoryIfNeeded() {
        guard maxMemoryBytes > 0 else {
            memoryCache.removeAll()
            memoryAccessOrder.removeAll()
            currentMemoryBytes = 0
            return
        }
        while currentMemoryBytes > maxMemoryBytes, !memoryAccessOrder.isEmpty {
            let lruID = memoryAccessOrder.removeFirst()
            if let removed = memoryCache.removeValue(forKey: lruID) {
                currentMemoryBytes = max(0, currentMemoryBytes - removed.count)
            }
        }
    }

    /// Stores thumbnail preview data for a tab.
    ///
    /// - Parameters:
    ///   - data: Encoded JPEG/PNG image data.
    ///   - tabID: The unique identifier of the tab.
    ///   - isIncognito: If true, preview is strictly kept in memory and never written to disk.
    public func setPreview(_ data: Data, for tabID: UUID, isIncognito: Bool) {
        storeInMemory(data, for: tabID)

        guard !isIncognito, let dir = cacheDirectoryURL else { return }
        let fileURL = dir.appendingPathComponent("\(tabID.uuidString).jpg")
        do {
            try data.write(to: fileURL, options: .atomic)
            pruneDiskCache()
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "Failed to write tab preview: \(error)")
        }
    }

    /// Retrieves thumbnail preview data for a tab.
    public func preview(for tabID: UUID) -> Data? {
        if let cached = memoryCache[tabID] {
            touchMemoryKey(tabID)
            return cached
        }

        guard let dir = cacheDirectoryURL else { return nil }
        let fileURL = dir.appendingPathComponent("\(tabID.uuidString).jpg")
        do {
            let diskData = try Data(contentsOf: fileURL, options: .alwaysMapped)
            storeInMemory(diskData, for: tabID)
            return diskData
        } catch {
            return nil
        }
    }

    /// Removes preview data from both memory and disk when a tab is closed.
    public func removePreview(for tabID: UUID) {
        removeMemoryEntry(for: tabID)

        if let dir = cacheDirectoryURL {
            let fileURL = dir.appendingPathComponent("\(tabID.uuidString).jpg")
            do {
                if fileManager.fileExists(atPath: fileURL.path) {
                    try fileManager.removeItem(at: fileURL)
                }
            } catch {
                PipelineLogger.shared.log(stage: .browser, message: "Failed to remove tab preview: \(error)")
            }
        }
    }

    /// Removes any cached previews (memory and disk) whose tab ID is not in `activeTabIDs`.
    public func pruneOrphanedPreviews(activeTabIDs: Set<UUID>) {
        let staleMemoryIDs = memoryCache.keys.filter { !activeTabIDs.contains($0) }
        for id in staleMemoryIDs {
            removeMemoryEntry(for: id)
        }

        guard let dir = cacheDirectoryURL else { return }
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        for fileURL in urls where fileURL.pathExtension.lowercased() == "jpg" {
            let stem = fileURL.deletingPathExtension().lastPathComponent
            if let uuid = UUID(uuidString: stem), activeTabIDs.contains(uuid) {
                continue
            }
            try? fileManager.removeItem(at: fileURL)
        }
    }

    /// Enforces `maxDiskAge` and `maxDiskBytes` limits on persisted preview files.
    public func pruneDiskCache(now: Date = Date()) {
        guard let dir = cacheDirectoryURL else { return }
        let resourceKeys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let modifiedAt: Date
            let size: Int
        }

        var remaining: [Entry] = []
        var totalBytes = 0

        for fileURL in urls where fileURL.pathExtension.lowercased() == "jpg" {
            let values = try? fileURL.resourceValues(forKeys: resourceKeys)
            guard values?.isRegularFile ?? true else { continue }
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? 0

            if maxDiskAge > 0, now.timeIntervalSince(modifiedAt) > maxDiskAge {
                try? fileManager.removeItem(at: fileURL)
                continue
            }

            remaining.append(Entry(url: fileURL, modifiedAt: modifiedAt, size: size))
            totalBytes += size
        }

        guard totalBytes > maxDiskBytes else { return }
        remaining.sort { $0.modifiedAt < $1.modifiedAt }
        for entry in remaining {
            guard totalBytes > maxDiskBytes else { break }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                totalBytes = max(0, totalBytes - entry.size)
            }
        }
    }

    /// Returns total bytes currently occupied by `.jpg` preview files on disk.
    public func diskUsageBytes() -> Int {
        guard let dir = cacheDirectoryURL,
              let urls = try? fileManager.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else { return 0 }
        return urls
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .reduce(0) { sum, url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                return sum + size
            }
    }

    /// Purges all previews (e.g. when clearing browsing data or app reset).
    public func clearAllPreviews() {
        memoryCache.removeAll()
        memoryAccessOrder.removeAll()
        currentMemoryBytes = 0

        if let dir = cacheDirectoryURL {
            do {
                if fileManager.fileExists(atPath: dir.path) {
                    try fileManager.removeItem(at: dir)
                }
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                PipelineLogger.shared.log(stage: .browser, message: "Failed to reset preview cache dir: \(error)")
            }
        }
    }

    public func clearAll() {
        clearAllPreviews()
    }
}
