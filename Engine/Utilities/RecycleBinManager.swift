import Foundation

/// Metadata for a soft-deleted file or folder stored in the app's `.RecycleBin` directory.
public struct RecycleBinItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let originalName: String
    public let originalRelativePath: String
    public let trashedFilename: String
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let deletedAt: Date
    public let category: DownloadCategory

    public init(
        id: String = UUID().uuidString,
        originalName: String,
        originalRelativePath: String,
        trashedFilename: String,
        sizeBytes: Int64,
        isDirectory: Bool,
        deletedAt: Date = Date(),
        category: DownloadCategory
    ) {
        self.id = id
        self.originalName = originalName
        self.originalRelativePath = originalRelativePath
        self.trashedFilename = trashedFilename
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.deletedAt = deletedAt
        self.category = category
    }
}

/// Manages soft-deleted items strictly inside the app's own `baseDirectory/.RecycleBin`.
public enum RecycleBinManager: Sendable {
    private static let folderName = ".RecycleBin"
    private static let manifestFilename = "manifest.json"

    public static func recycleBinDirectory(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    public static func trashedURL(for item: RecycleBinItem, in baseDirectory: URL) -> URL {
        recycleBinDirectory(in: baseDirectory).appendingPathComponent(item.trashedFilename, isDirectory: item.isDirectory)
    }

    /// Lists all active recycle bin items sorted newest-first.
    public static func listItems(
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) -> [RecycleBinItem] {
        let binDir = recycleBinDirectory(in: baseDirectory)
        let manifestURL = binDir.appendingPathComponent(manifestFilename)
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([RecycleBinItem].self, from: data) else {
            return []
        }
        let valid = decoded.filter { item in
            fileManager.fileExists(atPath: trashedURL(for: item, in: baseDirectory).path)
        }
        if valid.count != decoded.count {
            saveManifest(valid, in: binDir)
        }
        return valid.sorted { $0.deletedAt > $1.deletedAt }
    }

    /// Returns item count and total byte size currently in the app's recycle bin.
    public static func usageSummary(
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) -> (count: Int, bytes: Int64) {
        let items = listItems(in: baseDirectory, fileManager: fileManager)
        let total = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return (items.count, total)
    }

    /// Moves a file or directory inside `baseDirectory` to the app's `.RecycleBin`.
    @discardableResult
    public static func moveToRecycleBin(
        url: URL,
        baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> RecycleBinItem {
        let stdBase = baseDirectory.standardizedFileURL
        let stdTarget = url.standardizedFileURL

        // Enforce app-sandbox boundary: only operate within baseDirectory.
        guard stdTarget.path.hasPrefix(stdBase.path) else {
            throw NSError(
                domain: "RecycleBinManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Cannot move item outside the app directory."]
            )
        }

        let binDir = recycleBinDirectory(in: baseDirectory)
        if !fileManager.fileExists(atPath: binDir.path) {
            try fileManager.createDirectory(at: binDir, withIntermediateDirectories: true)
        }

        var isDirObj: ObjCBool = false
        let exists = fileManager.fileExists(atPath: stdTarget.path, isDirectory: &isDirObj)
        guard exists else {
            throw NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileNoSuchFileError,
                userInfo: [NSLocalizedDescriptionKey: "File does not exist."]
            )
        }

        let isDirectory = isDirObj.boolValue
        let sizeBytes = computeSize(of: stdTarget, isDirectory: isDirectory, fileManager: fileManager)

        let relativePath: String = {
            let prefix = stdBase.path.hasSuffix("/") ? stdBase.path : stdBase.path + "/"
            if stdTarget.path.hasPrefix(prefix) {
                return String(stdTarget.path.dropFirst(prefix.count))
            }
            return stdTarget.lastPathComponent
        }()

        let itemID = UUID().uuidString
        let trashedName = "\(itemID)_\(stdTarget.lastPathComponent)"
        let destination = binDir.appendingPathComponent(trashedName, isDirectory: isDirectory)
        try fileManager.moveItem(at: stdTarget, to: destination)

        let category: DownloadCategory = isDirectory
            ? .others
            : DownloadCategoryClassifier.classify(url: stdTarget, mimeType: nil)

        let item = RecycleBinItem(
            id: itemID,
            originalName: stdTarget.lastPathComponent,
            originalRelativePath: relativePath,
            trashedFilename: trashedName,
            sizeBytes: sizeBytes,
            isDirectory: isDirectory,
            deletedAt: Date(),
            category: category
        )

        var items = listItems(in: baseDirectory, fileManager: fileManager)
        items.insert(item, at: 0)
        saveManifest(items, in: binDir)
        return item
    }

    /// Restores a recycled item back to its original path inside `baseDirectory`.
    @discardableResult
    public static func restore(
        _ item: RecycleBinItem,
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let sourceURL = trashedURL(for: item, in: baseDirectory)
        var targetURL = baseDirectory.appendingPathComponent(item.originalRelativePath, isDirectory: item.isDirectory)
        let parentDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        if fileManager.fileExists(atPath: targetURL.path) {
            let stem = (item.originalName as NSString).deletingPathExtension
            let ext = (item.originalName as NSString).pathExtension
            let restoredName = ext.isEmpty ? "\(stem)-restored" : "\(stem)-restored.\(ext)"
            targetURL = parentDir.appendingPathComponent(restoredName, isDirectory: item.isDirectory)
        }

        try fileManager.moveItem(at: sourceURL, to: targetURL)
        var items = listItems(in: baseDirectory, fileManager: fileManager)
        items.removeAll { $0.id == item.id }
        saveManifest(items, in: recycleBinDirectory(in: baseDirectory))
        return targetURL
    }

    /// Permanently removes a single item from the recycle bin.
    public static func permanentlyDelete(
        _ item: RecycleBinItem,
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        let targetURL = trashedURL(for: item, in: baseDirectory)
        if fileManager.fileExists(atPath: targetURL.path) {
            try fileManager.removeItem(at: targetURL)
        }
        var items = listItems(in: baseDirectory, fileManager: fileManager)
        items.removeAll { $0.id == item.id }
        saveManifest(items, in: recycleBinDirectory(in: baseDirectory))
    }

    /// Permanently empties all items in the app's recycle bin.
    @discardableResult
    public static func emptyRecycleBin(
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) -> StorageCleanupResult {
        let items = listItems(in: baseDirectory, fileManager: fileManager)
        var deletedCount = 0
        var freedBytes: Int64 = 0
        for item in items {
            let targetURL = trashedURL(for: item, in: baseDirectory)
            if fileManager.fileExists(atPath: targetURL.path) {
                if (try? fileManager.removeItem(at: targetURL)) != nil {
                    deletedCount += 1
                    freedBytes += item.sizeBytes
                }
            }
        }
        saveManifest([], in: recycleBinDirectory(in: baseDirectory))
        return StorageCleanupResult(deletedFileCount: deletedCount, freedBytes: freedBytes)
    }

    private static func saveManifest(_ items: [RecycleBinItem], in binDir: URL) {
        if !FileManager.default.fileExists(atPath: binDir.path) {
            try? FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        }
        let manifestURL = binDir.appendingPathComponent(manifestFilename)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    private static func computeSize(of url: URL, isDirectory: Bool, fileManager: FileManager) -> Int64 {
        if !isDirectory {
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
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
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
