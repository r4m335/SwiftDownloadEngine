import Foundation

public enum RecycleBinManagerError: LocalizedError, Sendable {
    case itemOutsideBaseDirectory(path: String, base: String)
    case invalidManifestEntry(id: String)
    case itemNotFound(id: String)
    case invalidOperation(String)
    case rollbackFailed(operationError: String, rollbackError: String)
    case emptyFailedAfterDeleting(count: Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case .itemOutsideBaseDirectory(let path, let base):
            return "Cannot manage '\(path)' because it is outside the downloads directory '\(base)'."
        case .invalidManifestEntry(let id):
            return "Recycle Bin metadata for item '\(id)' is invalid."
        case .itemNotFound(let id):
            return "Recycle Bin item '\(id)' could not be found."
        case .invalidOperation(let reason):
            return reason
        case .rollbackFailed(let operationError, let rollbackError):
            return "\(operationError) Recovery also failed: \(rollbackError)"
        case .emptyFailedAfterDeleting(let count, let reason):
            return "Recycle Bin was only partially emptied (\(count) item(s) deleted): \(reason)"
        }
    }
}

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
        guard let decoded = try? loadManifest(in: baseDirectory, fileManager: fileManager) else {
            return []
        }
        return decoded.filter { item in
            fileManager.fileExists(atPath: trashedURL(for: item, in: baseDirectory).path)
        }
        .sorted { $0.deletedAt > $1.deletedAt }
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

        guard DownloadsDirectoryManager.isWithinDirectory(stdTarget, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(path: stdTarget.path, base: stdBase.path)
        }
        let resolvedTarget = stdTarget.resolvingSymlinksInPath().standardizedFileURL
        let resolvedBase = stdBase.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedTarget != resolvedBase else {
            throw RecycleBinManagerError.invalidOperation("The downloads root cannot be moved to the Recycle Bin.")
        }
        let binDir = try ensureRecycleBinDirectory(in: baseDirectory, fileManager: fileManager)
        guard !DownloadsDirectoryManager.isWithinDirectory(stdTarget, baseDirectory: binDir) else {
            throw RecycleBinManagerError.invalidOperation("Recycle Bin items cannot be moved into the Recycle Bin again.")
        }

        var isDirObj: ObjCBool = false
        let exists = fileManager.fileExists(atPath: stdTarget.path, isDirectory: &isDirObj)
        guard exists else {
            throw RecycleBinManagerError.invalidOperation("The selected file or folder no longer exists.")
        }

        guard let relativePath = relativePath(of: stdTarget, beneath: stdBase) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(path: stdTarget.path, base: stdBase.path)
        }
        let isDirectory = isDirObj.boolValue
        let sizeBytes = computeSize(of: stdTarget, isDirectory: isDirectory, fileManager: fileManager)
        var existingItems = try loadManifest(in: baseDirectory, fileManager: fileManager)
        let currentItems = existingItems.filter {
            fileManager.fileExists(atPath: trashedURL(for: $0, in: baseDirectory).path)
        }
        if currentItems.count != existingItems.count {
            try saveManifest(currentItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
            existingItems = currentItems
        }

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

        do {
            try saveManifest([item] + existingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
        } catch {
            do {
                try fileManager.moveItem(at: destination, to: stdTarget)
            } catch let rollbackError {
                throw RecycleBinManagerError.rollbackFailed(
                    operationError: error.localizedDescription,
                    rollbackError: rollbackError.localizedDescription
                )
            }
            throw error
        }
        return item
    }

    /// Restores a recycled item back to its original path inside `baseDirectory`.
    @discardableResult
    public static func restore(
        _ item: RecycleBinItem,
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let binDir = try ensureRecycleBinDirectory(in: baseDirectory, fileManager: fileManager)
        let existingItems = try loadManifest(in: baseDirectory, fileManager: fileManager)
        guard existingItems.contains(item) else {
            throw RecycleBinManagerError.itemNotFound(id: item.id)
        }
        let sourceURL = try validatedTrashedURL(for: item, in: baseDirectory)
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw RecycleBinManagerError.itemNotFound(id: item.id)
        }
        let targetURL = try originalURL(for: item, in: baseDirectory)
        let parentDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        var restoreURL = targetURL
        if fileManager.fileExists(atPath: restoreURL.path) {
            let stem = (item.originalName as NSString).deletingPathExtension
            let ext = (item.originalName as NSString).pathExtension
            let restoredName = ext.isEmpty ? "\(stem)-restored" : "\(stem)-restored.\(ext)"
            restoreURL = FileConflictResolver.uniqueDestinationURL(
                desiredFilename: restoredName,
                directory: parentDir,
                fileManager: fileManager
            )
        }

        try fileManager.moveItem(at: sourceURL, to: restoreURL)
        let remainingItems = existingItems.filter { $0.id != item.id }
        do {
            try saveManifest(remainingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
        } catch {
            do {
                try fileManager.moveItem(at: restoreURL, to: sourceURL)
                try saveManifest(existingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
            } catch let rollbackError {
                throw RecycleBinManagerError.rollbackFailed(
                    operationError: error.localizedDescription,
                    rollbackError: rollbackError.localizedDescription
                )
            }
            throw error
        }
        return restoreURL
    }

    /// Permanently removes a single item from the recycle bin.
    public static func permanentlyDelete(
        _ item: RecycleBinItem,
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        let binDir = try ensureRecycleBinDirectory(in: baseDirectory, fileManager: fileManager)
        let existingItems = try loadManifest(in: baseDirectory, fileManager: fileManager)
        guard existingItems.contains(item) else {
            throw RecycleBinManagerError.itemNotFound(id: item.id)
        }
        let targetURL = try validatedTrashedURL(for: item, in: baseDirectory)
        let remainingItems = existingItems.filter { $0.id != item.id }
        try saveManifest(remainingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
        guard fileManager.fileExists(atPath: targetURL.path) else { return }
        do {
            try fileManager.removeItem(at: targetURL)
        } catch {
            do {
                try saveManifest(existingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
            } catch let rollbackError {
                throw RecycleBinManagerError.rollbackFailed(
                    operationError: error.localizedDescription,
                    rollbackError: rollbackError.localizedDescription
                )
            }
            throw error
        }
    }

    /// Permanently empties all items in the app's recycle bin.
    /// Throws on manifest or filesystem failures; partial deletions are reported in the error.
    @discardableResult
    public static func emptyRecycleBin(
        in baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> StorageCleanupResult {
        let binDir = try ensureRecycleBinDirectory(in: baseDirectory, fileManager: fileManager)
        var remainingItems = try loadManifest(in: baseDirectory, fileManager: fileManager)
        let existingItems = remainingItems.filter {
            fileManager.fileExists(atPath: trashedURL(for: $0, in: baseDirectory).path)
        }
        if existingItems.count != remainingItems.count {
            try saveManifest(existingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
            remainingItems = existingItems
        }
        var deletedCount = 0
        var freedBytes: Int64 = 0
        for item in remainingItems {
            var targetURL: URL?
            do {
                let validatedURL = try validatedTrashedURL(for: item, in: baseDirectory)
                targetURL = validatedURL
                let nextItems = remainingItems.filter { $0.id != item.id }
                try saveManifest(nextItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
                try fileManager.removeItem(at: validatedURL)
                remainingItems = nextItems
                deletedCount += 1
                freedBytes += item.sizeBytes
            } catch {
                if let targetURL, fileManager.fileExists(atPath: targetURL.path) {
                    do {
                        try saveManifest(remainingItems, in: binDir, baseDirectory: baseDirectory, fileManager: fileManager)
                    } catch let rollbackError {
                        throw RecycleBinManagerError.rollbackFailed(
                            operationError: error.localizedDescription,
                            rollbackError: rollbackError.localizedDescription
                        )
                    }
                }
                if deletedCount > 0 {
                    throw RecycleBinManagerError.emptyFailedAfterDeleting(
                        count: deletedCount,
                        reason: error.localizedDescription
                    )
                }
                throw error
            }
        }
        return StorageCleanupResult(deletedFileCount: deletedCount, freedBytes: freedBytes)
    }

    private static func loadManifest(
        in baseDirectory: URL,
        fileManager: FileManager
    ) throws -> [RecycleBinItem] {
        let binDir = recycleBinDirectory(in: baseDirectory)
        guard DownloadsDirectoryManager.isWithinDirectory(binDir, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(path: binDir.path, base: baseDirectory.path)
        }
        let manifestURL = binDir.appendingPathComponent(manifestFilename)
        guard DownloadsDirectoryManager.isWithinDirectory(manifestURL, baseDirectory: binDir) else {
            throw RecycleBinManagerError.invalidOperation("Recycle Bin manifest resolves outside the Recycle Bin.")
        }
        guard fileManager.fileExists(atPath: manifestURL.path) else { return [] }
        let data = try Data(contentsOf: manifestURL)
        let items = try JSONDecoder().decode([RecycleBinItem].self, from: data)
        var ids = Set<String>()
        for item in items {
            guard isValidManifestEntry(item), ids.insert(item.id).inserted else {
                throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
            }
            _ = try originalURL(for: item, in: baseDirectory)
            guard DownloadsDirectoryManager.isWithinDirectory(
                trashedURL(for: item, in: baseDirectory),
                baseDirectory: binDir
            ) else {
                throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
            }
        }
        return items
    }

    private static func saveManifest(
        _ items: [RecycleBinItem],
        in binDir: URL,
        baseDirectory: URL,
        fileManager: FileManager
    ) throws {
        guard DownloadsDirectoryManager.isWithinDirectory(binDir, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(
                path: binDir.path,
                base: baseDirectory.path
            )
        }
        try fileManager.createDirectory(at: binDir, withIntermediateDirectories: true)
        guard DownloadsDirectoryManager.isWithinDirectory(binDir, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(
                path: binDir.path,
                base: baseDirectory.path
            )
        }
        let manifestURL = binDir.appendingPathComponent(manifestFilename)
        guard DownloadsDirectoryManager.isWithinDirectory(manifestURL, baseDirectory: binDir) else {
            throw RecycleBinManagerError.invalidOperation("Recycle Bin manifest resolves outside the Recycle Bin.")
        }
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifestURL, options: .atomic)
    }

    private static func ensureRecycleBinDirectory(
        in baseDirectory: URL,
        fileManager: FileManager
    ) throws -> URL {
        let binDir = recycleBinDirectory(in: baseDirectory)
        guard DownloadsDirectoryManager.isWithinDirectory(binDir, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(path: binDir.path, base: baseDirectory.path)
        }
        try fileManager.createDirectory(at: binDir, withIntermediateDirectories: true)
        guard DownloadsDirectoryManager.isWithinDirectory(binDir, baseDirectory: baseDirectory) else {
            throw RecycleBinManagerError.itemOutsideBaseDirectory(path: binDir.path, base: baseDirectory.path)
        }
        return binDir
    }

    private static func validatedTrashedURL(
        for item: RecycleBinItem,
        in baseDirectory: URL
    ) throws -> URL {
        guard isValidManifestEntry(item) else {
            throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
        }
        let url = trashedURL(for: item, in: baseDirectory)
        guard DownloadsDirectoryManager.isWithinDirectory(url, baseDirectory: recycleBinDirectory(in: baseDirectory)) else {
            throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
        }
        return url
    }

    private static func originalURL(
        for item: RecycleBinItem,
        in baseDirectory: URL
    ) throws -> URL {
        guard isValidManifestEntry(item) else {
            throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
        }
        let url = baseDirectory.appendingPathComponent(item.originalRelativePath, isDirectory: item.isDirectory)
        guard DownloadsDirectoryManager.isWithinDirectory(url, baseDirectory: baseDirectory),
              !DownloadsDirectoryManager.isWithinDirectory(url, baseDirectory: recycleBinDirectory(in: baseDirectory)) else {
            throw RecycleBinManagerError.invalidManifestEntry(id: item.id)
        }
        return url
    }

    private static func isValidManifestEntry(_ item: RecycleBinItem) -> Bool {
        guard !item.id.isEmpty,
              !item.originalName.isEmpty,
              item.originalName == URL(fileURLWithPath: item.originalName).lastPathComponent,
              !item.trashedFilename.isEmpty,
              item.trashedFilename != ".",
              item.trashedFilename != "..",
              item.trashedFilename != manifestFilename,
              !item.trashedFilename.contains("/"),
              !item.trashedFilename.contains("\0"),
              item.sizeBytes >= 0,
              !item.originalRelativePath.hasPrefix("/") else {
            return false
        }
        let components = item.originalRelativePath.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty
            && !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private static func relativePath(of url: URL, beneath baseDirectory: URL) -> String? {
        let urlComponents = url.standardizedFileURL.pathComponents
        let baseComponents = baseDirectory.standardizedFileURL.pathComponents
        guard urlComponents.count > baseComponents.count,
              urlComponents.prefix(baseComponents.count).elementsEqual(baseComponents) else {
            return nil
        }
        return urlComponents.dropFirst(baseComponents.count).joined(separator: "/")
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
