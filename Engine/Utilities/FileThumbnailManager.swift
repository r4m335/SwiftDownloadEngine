import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(QuickLookThumbnailing) && canImport(UIKit)
import QuickLookThumbnailing
#endif

final class InFlightRequestStore<Value: Sendable>: @unchecked Sendable {
    struct Request: Sendable {
        let id: UUID
        fileprivate let waiterID: UUID
        let task: Task<Value?, Never>
    }

    private struct Entry {
        let id: UUID
        let task: Task<Value?, Never>
        var waiterIDs: Set<UUID>
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func begin(
        for key: String,
        operation: @escaping @Sendable () async -> Value?
    ) -> Request {
        lock.lock()
        defer { lock.unlock() }

        let waiterID = UUID()
        if var entry = entries[key] {
            entry.waiterIDs.insert(waiterID)
            entries[key] = entry
            return Request(id: entry.id, waiterID: waiterID, task: entry.task)
        }

        let id = UUID()
        let task = Task.detached(priority: .utility, operation: operation)
        entries[key] = Entry(id: id, task: task, waiterIDs: [waiterID])
        return Request(id: id, waiterID: waiterID, task: task)
    }

    func finish(_ request: Request, for key: String, cancelIfUnused: Bool = false) {
        var taskToCancel: Task<Value?, Never>?
        lock.lock()
        if var entry = entries[key],
           entry.id == request.id,
           entry.waiterIDs.remove(request.waiterID) != nil {
            if entry.waiterIDs.isEmpty {
                entries.removeValue(forKey: key)
                if cancelIfUnused {
                    taskToCancel = entry.task
                }
            } else {
                entries[key] = entry
            }
        }
        lock.unlock()
        taskToCancel?.cancel()
    }
}

/// Generates, caches, and automatically prunes thumbnails for videos, images, PDFs,
/// audio artwork, and QuickLook-supported documents inside the app.
public final class FileThumbnailManager: @unchecked Sendable {
    public static let shared = FileThumbnailManager()

    /// Maximum on-disk thumbnail cache size (64 MB).
    public static let maxDiskCacheBytes: Int64 = 64 * 1024 * 1024
    /// Maximum age for unused cached thumbnails (14 days).
    public static let maxThumbnailAgeSeconds: TimeInterval = 14 * 24 * 60 * 60

    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.swiftdownloadengine.thumbnail.io", qos: .utility)

    #if canImport(UIKit)
    private let inFlightRequests = InFlightRequestStore<UIImage>()

    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 180
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    #endif

    private init() {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        self.cacheDirectory = caches.appendingPathComponent("FileThumbnails", isDirectory: true)
        if !fileManager.fileExists(atPath: cacheDirectory.path) {
            try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        }
    }

    /// Returns the total byte size and file count currently occupied by cached thumbnails.
    public func cacheUsage() -> (count: Int, bytes: Int64) {
        ioQueue.sync {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return (0, 0)
            }
            var count = 0
            var total: Int64 = 0
            for url in urls {
                if let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true {
                    count += 1
                    total += Int64(vals.fileSize ?? 0)
                }
            }
            return (count, total)
        }
    }

    /// Clears all cached thumbnails from memory and disk, returning deleted count and freed bytes.
    @discardableResult
    public func clearAllThumbnails() -> StorageCleanupResult {
        #if canImport(UIKit)
        memoryCache.removeAllObjects()
        #endif
        return ioQueue.sync {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return StorageCleanupResult(deletedFileCount: 0, freedBytes: 0)
            }
            var count = 0
            var freed: Int64 = 0
            for url in urls {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                if (try? fileManager.removeItem(at: url)) != nil {
                    count += 1
                    freed += size
                }
            }
            return StorageCleanupResult(deletedFileCount: count, freedBytes: freed)
        }
    }

    /// Removes cached thumbnails associated with a specific file URL (e.g. when deleted or moved).
    public func removeThumbnails(for fileURL: URL) {
        let pathPrefix = pathHashPrefix(for: fileURL)
        #if canImport(UIKit)
        memoryCache.removeAllObjects()
        #endif
        ioQueue.async { [cacheDirectory, fileManager] in
            guard let urls = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
            for cached in urls where cached.lastPathComponent.hasPrefix(pathPrefix) {
                try? fileManager.removeItem(at: cached)
            }
        }
    }

    /// Prunes expired thumbnails and enforces the 64 MB disk cache budget (LRU eviction).
    public func enforceCacheBudget(keeping validFileURLs: [URL]? = nil) {
        let validPrefixes: Set<String>? = validFileURLs.map { Set($0.map { pathHashPrefix(for: $0) }) }
        ioQueue.async { [cacheDirectory, fileManager] in
            guard let urls = try? fileManager.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let cutoff = Date().addingTimeInterval(-Self.maxThumbnailAgeSeconds)
            var surviving: [(url: URL, size: Int64, date: Date)] = []
            var totalBytes: Int64 = 0

            for url in urls {
                guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      vals.isRegularFile == true else { continue }
                let size = Int64(vals.fileSize ?? 0)
                let modDate = vals.contentModificationDate ?? .distantPast

                if let validPrefixes {
                    let prefix = String(url.lastPathComponent.prefix(16))
                    if !validPrefixes.contains(prefix) {
                        try? fileManager.removeItem(at: url)
                        continue
                    }
                }

                if modDate < cutoff {
                    try? fileManager.removeItem(at: url)
                    continue
                }

                surviving.append((url, size, modDate))
                totalBytes += size
            }

            if totalBytes > Self.maxDiskCacheBytes {
                let oldestFirst = surviving.sorted { $0.date < $1.date }
                for entry in oldestFirst {
                    guard totalBytes > Self.maxDiskCacheBytes else { break }
                    if (try? fileManager.removeItem(at: entry.url)) != nil {
                        totalBytes -= entry.size
                    }
                }
            }
        }
    }

    #if canImport(UIKit)
    /// Asynchronously fetches or generates a thumbnail for any supported file type.
    public func thumbnail(for url: URL, targetSize: CGSize = CGSize(width: 200, height: 200)) async -> UIImage? {
        guard !url.hasDirectoryPath else { return nil }
        let key = cacheKey(for: url)
        let nsKey = key as NSString

        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }

        let diskURL = cacheDirectory.appendingPathComponent("\(key).jpg", isDirectory: false)
        if let diskImage = loadFromDisk(at: diskURL) {
            let cost = Int(diskImage.size.width * diskImage.size.height * 4)
            memoryCache.setObject(diskImage, forKey: nsKey, cost: cost)
            return diskImage
        }

        guard !Task.isCancelled else { return nil }
        let request = inFlightRequests.begin(for: key) { [weak self] in
            guard let self, !Task.isCancelled,
                  let generated = await self.generateThumbnail(for: url, targetSize: targetSize),
                  !Task.isCancelled else {
                return nil
            }
            let cost = Int(generated.size.width * generated.size.height * 4)
            self.memoryCache.setObject(generated, forKey: key as NSString, cost: cost)
            self.saveToDisk(generated, at: diskURL)
            return generated
        }
        let generated = await withTaskCancellationHandler {
            await request.task.value
        } onCancel: {
            self.inFlightRequests.finish(request, for: key, cancelIfUnused: true)
        }
        inFlightRequests.finish(request, for: key)
        return Task.isCancelled ? nil : generated
    }

    private func loadFromDisk(at url: URL) -> UIImage? {
        ioQueue.sync {
            guard fileManager.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data) else {
                return nil
            }
            // Touch modification date for LRU tracking
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return image
        }
    }

    private func saveToDisk(_ image: UIImage, at url: URL) {
        ioQueue.async { [fileManager, cacheDirectory] in
            if !fileManager.fileExists(atPath: cacheDirectory.path) {
                try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            }
            if let data = image.jpegData(compressionQuality: 0.82) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func generateThumbnail(for url: URL, targetSize: CGSize) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let ext = url.pathExtension.lowercased()

        // 1. Images (downsampled via ImageIO)
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "ico"]
        if imageExts.contains(ext) {
            if let img = await downsampleImage(at: url, maxPixelSize: max(targetSize.width, targetSize.height) * 2) {
                return Task.isCancelled ? nil : img
            }
            guard !Task.isCancelled else { return nil }
        }

        // 2. Videos (AVAssetImageGenerator)
        let videoExts: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "mts", "flv", "wmv", "3gp", "vob"]
        if videoExts.contains(ext) {
            if let img = await generateVideoThumbnail(at: url, maxSize: CGSize(width: targetSize.width * 2, height: targetSize.height * 2)) {
                return Task.isCancelled ? nil : img
            }
            guard !Task.isCancelled else { return nil }
        }

        // 3. PDFs (PDFKit first page)
        if ext == "pdf" {
            if let img = await generatePDFThumbnail(at: url, maxSize: CGSize(width: targetSize.width * 2, height: targetSize.height * 2)) {
                return Task.isCancelled ? nil : img
            }
            guard !Task.isCancelled else { return nil }
        }

        // 4. Audio artwork (ID3 / iTunes metadata)
        let audioExts: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "alac", "aiff"]
        if audioExts.contains(ext) {
            if let img = await generateAudioArtworkThumbnail(at: url) {
                return Task.isCancelled ? nil : img
            }
            guard !Task.isCancelled else { return nil }
        }

        // 5. Fallback: Apple QuickLookThumbnailing (covers Office docs, RTF, Keynote/Pages/Numbers, additional media)
        #if canImport(QuickLookThumbnailing) && !os(watchOS)
        if let img = await generateQuickLookThumbnail(at: url, size: targetSize) {
            return Task.isCancelled ? nil : img
        }
        #endif

        return nil
    }

    private func downsampleImage(at url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            #if canImport(ImageIO)
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            guard !Task.isCancelled else { return nil }
            return UIImage(cgImage: cgImage)
            #else
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
            #endif
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func generateVideoThumbnail(at url: URL, maxSize: CGSize) async -> UIImage? {
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            #if canImport(AVFoundation)
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maxSize
            let time = CMTime(seconds: 1.0, preferredTimescale: 600)
            if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
                return Task.isCancelled ? nil : UIImage(cgImage: cgImage)
            }
            if let cgZero = try? generator.copyCGImage(at: .zero, actualTime: nil) {
                return Task.isCancelled ? nil : UIImage(cgImage: cgZero)
            }
            #endif
            return nil
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func generatePDFThumbnail(at url: URL, maxSize: CGSize) async -> UIImage? {
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            #if canImport(PDFKit)
            guard let document = PDFDocument(url: url),
                  let page = document.page(at: 0) else {
                return nil
            }
            guard !Task.isCancelled else { return nil }
            return page.thumbnail(of: maxSize, for: .mediaBox)
            #else
            return nil
            #endif
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func generateAudioArtworkThumbnail(at url: URL) async -> UIImage? {
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            #if canImport(AVFoundation)
            let asset = AVURLAsset(url: url)
            for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
                if let data = item.dataValue, let img = UIImage(data: data) {
                    return Task.isCancelled ? nil : img
                }
            }
            #endif
            return nil
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    #if canImport(QuickLookThumbnailing) && !os(watchOS)
    private func generateQuickLookThumbnail(at url: URL, size: CGSize) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: UIScreen.main.scale,
            representationTypes: .thumbnail
        )
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
                    if let error {
                        PipelineLogger.shared.log(
                            "[FileThumbnailManager] QuickLook failed for '\(url.lastPathComponent)': \(error.localizedDescription)"
                        )
                    }
                    continuation.resume(returning: representation?.uiImage)
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }
    #endif
    #endif

    // MARK: - Hashing

    private func pathHashPrefix(for url: URL) -> String {
        let stdPath = url.standardizedFileURL.path
        return String(sha256Hex(stdPath).prefix(16))
    }

    private func cacheKey(for url: URL) -> String {
        let prefix = pathHashPrefix(for: url)
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = vals?.fileSize ?? 0
        let ts = Int(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        return "\(prefix)_\(size)_\(ts)"
    }

    private func sha256Hex(_ string: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return String(abs(string.hashValue))
        #endif
    }
}
