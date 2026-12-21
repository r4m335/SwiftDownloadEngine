import Foundation

#if canImport(UIKit)
import UIKit
#endif

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Combine)
import Combine
#else
/// Cross-platform fallback for Combine's ObservableObject on non-Apple environments.
public protocol ObservableObject: AnyObject {}

/// Cross-platform fallback for Combine's @Published property wrapper on non-Apple environments.
@propertyWrapper
public struct Published<Value> {
    public var wrappedValue: Value

    public init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    public var projectedValue: Published<Value> {
        get { self }
        set { self = newValue }
    }
}
#endif

/// UI filter options for the download manager list.
public enum DownloadFilter: String, CaseIterable, Sendable, Identifiable {
    case all = "All"
    case active = "Downloading"
    case paused = "Paused"
    case completed = "Completed"
    case failed = "Failed"
    case liveRecordings = "Live Recordings"
    case torrents = "Torrents"
    case http = "HTTP"
    case hls = "HLS"
    case dash = "DASH"
    case archived = "Archived"

    public static let downloading = DownloadFilter.active
    public var id: String { rawValue }

    /// Primary status categories displayed in the Downloads header and swipeable pager.
    public static let primaryPagerCases: [DownloadFilter] = [.all, .active, .paused, .completed, .failed]

    public var next: DownloadFilter? {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self), idx + 1 < all.count else { return nil }
        return all[idx + 1]
    }

    public var previous: DownloadFilter? {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self), idx > 0 else { return nil }
        return all[idx - 1]
    }

    public var nextPrimaryPager: DownloadFilter? {
        let visible = Self.primaryPagerCases
        guard let idx = visible.firstIndex(of: self), idx + 1 < visible.count else { return nil }
        return visible[idx + 1]
    }

    public var previousPrimaryPager: DownloadFilter? {
        let visible = Self.primaryPagerCases
        guard let idx = visible.firstIndex(of: self), idx > 0 else { return nil }
        return visible[idx - 1]
    }
}

/// Real-time aggregate count summary for download statuses across all unified transfers (HTTP & BitTorrent).
public struct DownloadStatusCounts: Equatable, Sendable {
    public var all: Int
    public var active: Int
    public var paused: Int
    public var completed: Int
    public var failed: Int
    public var liveRecordings: Int
    public var torrents: Int
    public var http: Int
    public var hls: Int
    public var dash: Int
    public var archived: Int

    public init(
        all: Int,
        active: Int,
        paused: Int,
        completed: Int,
        failed: Int,
        liveRecordings: Int = 0,
        torrents: Int = 0,
        http: Int = 0,
        hls: Int = 0,
        dash: Int = 0,
        archived: Int = 0
    ) {
        self.all = all
        self.active = active
        self.paused = paused
        self.completed = completed
        self.failed = failed
        self.liveRecordings = liveRecordings
        self.torrents = torrents
        self.http = http
        self.hls = hls
        self.dash = dash
        self.archived = archived
    }

    public func count(for filter: DownloadFilter) -> Int {
        switch filter {
        case .all: return all
        case .active: return active
        case .paused: return paused
        case .completed: return completed
        case .failed: return failed
        case .liveRecordings: return liveRecordings
        case .torrents: return torrents
        case .http: return http
        case .hls: return hls
        case .dash: return dash
        case .archived: return archived
        }
    }
}

/// Defensive manager for resolving, creating, and validating the downloads directory across the application.
public enum DownloadsDirectoryManager: Sendable {
    public enum Error: LocalizedError, Equatable, Sendable {
        case unwritableDirectory(path: String, underlyingError: String)
        case directoryIsAFile(path: String)
        case invalidFolderName(name: String)
        case allCandidatesFailed(testedPaths: [String], lastError: String)
        case directoryOutsideRoot(path: String, root: String)
        case cannotRenameRoot(path: String)
        case itemDoesNotExist(path: String)
        case notADirectory(path: String)
        case directoryCouldNotBeRead(path: String)

        public var errorDescription: String? {
            switch self {
            case .unwritableDirectory(let path, let underlyingError):
                return "Downloads directory at '\(path)' is not writable: \(underlyingError)"
            case .directoryIsAFile(let path):
                return "Downloads destination at '\(path)' already exists as a regular file, not a directory."
            case .invalidFolderName(let name):
                return "Folder name '\(name)' is invalid or contains unsupported path characters."
            case .allCandidatesFailed(let paths, let lastError):
                return "Failed to initialize a writable downloads directory (tested: \(paths.joined(separator: ", "))): \(lastError)"
            case .directoryOutsideRoot(let path, let root):
                return "Directory '\(path)' is outside the allowed downloads directory '\(root)'."
            case .cannotRenameRoot(let path):
                return "The downloads root directory '\(path)' cannot be renamed."
            case .itemDoesNotExist(let path):
                return "File or folder '\(path)' no longer exists."
            case .notADirectory(let path):
                return "Path '\(path)' is not a directory."
            case .directoryCouldNotBeRead(let path):
                return "Directory '\(path)' could not be enumerated."
            }
        }
    }

    /// Directory creation attributes ensuring standard POSIX permissions (0755) and
    /// completeUntilFirstUserAuthentication file protection on Apple platforms so background/locked writes succeed.
    public static var defaultDirectoryAttributes: [FileAttributeKey: Any] {
        var attrs: [FileAttributeKey: Any] = [
            .posixPermissions: NSNumber(value: Int16(0o755))
        ]
        #if canImport(Darwin)
        attrs[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        return attrs
    }

    /// Verifies that a directory exists and is writable.
    /// Checks for file-vs-directory collision, applies completeUntilFirstUserAuthentication
    /// file protection on iOS, and runs a live write probe.
    @discardableResult
    public static func ensureDirectoryExistsAndWritable(
        _ directory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                let msg = "A non-directory file already exists at downloads path: \(directory.path)"
                PipelineLogger.shared.log("[FileSystem] Error: \(msg)")
                throw Error.directoryIsAFile(path: directory.path)
            }
            #if canImport(Darwin)
            if let attrs = tryLogged({ try fileManager.attributesOfItem(atPath: directory.path) }),
               let protection = attrs[.protectionKey] as? FileProtectionType,
               protection == .complete {
                PipelineLogger.shared.log("[FileSystem] Warning: Directory at \(directory.path) has restrictive NSFileProtectionComplete. Upgrading to completeUntilFirstUserAuthentication.")
                do {
                    try fileManager.setAttributes(
                        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                        ofItemAtPath: directory.path
                    )
                } catch {
                    let nsErr = error as NSError
                    PipelineLogger.shared.log("[FileSystem] Operation: setAttributes, Path: \(directory.path), Domain: \(nsErr.domain), Code: \(nsErr.code), Description: \(nsErr.localizedDescription), UserInfo: \(nsErr.userInfo)")
                }
            }
            #endif
        } else {
            do {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: defaultDirectoryAttributes
                )
                PipelineLogger.shared.log("[FileSystem] Successfully created downloads directory at: \(directory.path)")
            } catch {
                let nsErr = error as NSError
                let logMsg = "[FileSystem] Operation: createDirectory, Path: \(directory.path), Domain: \(nsErr.domain), Code: \(nsErr.code), Description: \(nsErr.localizedDescription), UserInfo: \(nsErr.userInfo)"
                PipelineLogger.shared.log(logMsg)
                throw Error.unwritableDirectory(
                    path: directory.path,
                    underlyingError: "\(nsErr.localizedDescription) (Domain: \(nsErr.domain), Code: \(nsErr.code))"
                )
            }
        }

        // Live write probe verification
        let probeFile = directory.appendingPathComponent(".probe_\(UUID().uuidString).tmp", isDirectory: false)
        do {
            let probeData = Data("probe".utf8)
            try probeData.write(to: probeFile, options: .atomic)
            try fileManager.removeItem(at: probeFile)
        } catch {
            let nsErr = error as NSError
            let logMsg = "[FileSystem] Operation: writeProbe, Path: \(probeFile.path), Domain: \(nsErr.domain), Code: \(nsErr.code), Description: \(nsErr.localizedDescription), UserInfo: \(nsErr.userInfo)"
            PipelineLogger.shared.log(logMsg)
            throw Error.unwritableDirectory(
                path: directory.path,
                underlyingError: "\(nsErr.localizedDescription) (Domain: \(nsErr.domain), Code: \(nsErr.code))"
            )
        }

        return directory
    }

    /// Resolves and validates a writable downloads directory by checking primary and fallback sandbox locations.
    /// Throws if no candidate directory can be created or written to.
    public static func validatedDownloadsDirectory(fileManager: FileManager = .default) throws -> URL {
        var candidates: [URL] = []

        // 1. Primary: Documents/Downloads
        if let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            candidates.append(docs.appendingPathComponent("Downloads", isDirectory: true))
            // 2. Direct fallback: Documents directory directly
            candidates.append(docs)
        }

        // 3. Fallback: Application Support/Downloads (durable non-purgeable sandbox storage)
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("SwiftDownloadEngine/Downloads", isDirectory: true))
        }

        var testedPaths: [String] = []
        var lastError: Swift.Error?

        for candidate in candidates {
            testedPaths.append(candidate.path)
            do {
                let validated = try ensureDirectoryExistsAndWritable(candidate, fileManager: fileManager)
                PipelineLogger.shared.log("[FileSystem] Validated writable downloads directory: \(validated.path)")
                return validated
            } catch {
                lastError = error
                PipelineLogger.shared.log("[FileSystem] Candidate directory '\(candidate.path)' failed validation (\(error.localizedDescription)). Testing next candidate...")
            }
        }

        let failure = Error.allCandidatesFailed(
            testedPaths: testedPaths,
            lastError: lastError?.localizedDescription ?? "All sandbox directory candidates failed write probe"
        )
        PipelineLogger.shared.log("[FileSystem] Critical: \(failure.localizedDescription)")
        throw failure
    }

    /// Resolves and ensures the writable category subfolder within the downloads directory.
    @discardableResult
    public static func categoryDownloadsDirectory(
        for category: DownloadCategory,
        customSubfolderName: String? = nil,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let base = try (baseDirectory ?? validatedDownloadsDirectory(fileManager: fileManager))
        let subfolder = customSubfolderName ?? category.defaultSubfolderName
        let categoryDir = base.appendingPathComponent(subfolder, isDirectory: true)
        return try ensureDirectoryExistsAndWritable(categoryDir, fileManager: fileManager)
    }

    /// Pre-creates all standard category subdirectories in the downloads directory.
    public static func ensureAllCategoryDirectoriesExist(
        baseDirectory: URL? = nil,
        categoryFolderMappings: [DownloadCategory: String]? = nil,
        fileManager: FileManager = .default
    ) throws {
        let base = try (baseDirectory ?? validatedDownloadsDirectory(fileManager: fileManager))
        for category in DownloadCategory.allCases {
            let subfolder = categoryFolderMappings?[category] ?? category.defaultSubfolderName
            let categoryDir = base.appendingPathComponent(subfolder, isDirectory: true)
            _ = try ensureDirectoryExistsAndWritable(categoryDir, fileManager: fileManager)
        }
    }

    public struct OrganizedFileResult: Sendable, Equatable {
        public let originalURL: URL
        public let newURL: URL
        public let category: DownloadCategory

        public init(originalURL: URL, newURL: URL, category: DownloadCategory) {
            self.originalURL = originalURL
            self.newURL = newURL
            self.category = category
        }
    }

    /// Atomically moves completed files located directly in the root downloads directory
    /// into their corresponding category subfolders.
    /// Preserves existing subdirectories and ignores temporary/in-progress files (.tmp, .part).
    public static func organizeUncategorizedFiles(
        in rootDirectory: URL,
        categoryFolderMappings: [DownloadCategory: String]? = nil,
        fileManager: FileManager = .default
    ) throws -> [OrganizedFileResult] {
        var results: [OrganizedFileResult] = []
        let contents = try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        for item in contents {
            let values = tryLogged({ try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) })
            if values?.isDirectory == true {
                // Do not move existing subdirectories (Videos, Music, Documents, etc.)
                continue
            }
            guard values?.isRegularFile == true else { continue }

            let ext = item.pathExtension.lowercased()
            // Never move active segment/temporary/metadata files
            if ext == "tmp" || ext == "part" || ext == "json" || ext == "meta" || item.lastPathComponent.hasPrefix(".") {
                continue
            }

            let category = DownloadCategoryClassifier.classify(url: item, mimeType: nil)
            let subfolderName = categoryFolderMappings?[category] ?? category.defaultSubfolderName
            let categoryDir = rootDirectory.appendingPathComponent(subfolderName, isDirectory: true)
            _ = try ensureDirectoryExistsAndWritable(categoryDir, fileManager: fileManager)

            let targetURL = FileConflictResolver.uniqueDestinationURL(desiredFilename: item.lastPathComponent, directory: categoryDir)

            // Atomic move
            try fileManager.moveItem(at: item, to: targetURL)
            results.append(OrganizedFileResult(originalURL: item, newURL: targetURL, category: category))
            PipelineLogger.shared.log("[FileSystem] Atomically organized '\(item.lastPathComponent)' into '\(subfolderName)/\(targetURL.lastPathComponent)'")
        }

        return results
    }

    /// Resolves the default destination downloads directory with defensive validation and surfaces any temporary-directory fallback error.
    public static func resolveDefaultDownloadsDirectory() -> (url: URL, fallbackError: String?) {
        do {
            return (try validatedDownloadsDirectory(), nil)
        } catch {
            let emergencyURL = FileManager.default.temporaryDirectory.appendingPathComponent("EmergencyDownloads", isDirectory: true)
            _ = tryLogged({ try FileManager.default.createDirectory(at: emergencyURL, withIntermediateDirectories: true, attributes: defaultDirectoryAttributes) })
            let msg = "Downloads folder could not be accessed (\(error.localizedDescription)). Using temporary storage — files may be purged by the system."
            PipelineLogger.shared.log("[FileSystem] \(msg)")
            return (emergencyURL, msg)
        }
    }

    /// Resolves the default destination downloads directory with defensive validation and fallback cascades.
    public static func defaultDownloadsDirectory() -> URL {
        resolveDefaultDownloadsDirectory().url
    }

    /// Sanitizes a user-provided folder name, stripping path separators and rejecting relative traversal tokens.
    public static func sanitizeFolderName(_ rawName: String) -> String? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let invalidCharacters = CharacterSet(charactersIn: "/\\:\0")
            .union(.controlCharacters)
        let cleaned = trimmed.components(separatedBy: invalidCharacters).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty,
              cleaned != ".",
              cleaned != "..",
              !cleaned.hasPrefix(".") else {
            return nil
        }
        return cleaned
    }

    /// Creates and validates a user-named folder inside the app's downloads directory.
    @discardableResult
    public static func createCustomFolder(
        named rawName: String,
        in baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let sanitized = sanitizeFolderName(rawName) else {
            throw Error.invalidFolderName(name: rawName)
        }
        let base = try (baseDirectory ?? validatedDownloadsDirectory(fileManager: fileManager))
        let folderURL = base.appendingPathComponent(sanitized, isDirectory: true)
        return try ensureDirectoryExistsAndWritable(folderURL, fileManager: fileManager)
    }

    /// Renames a file or folder within the downloads tree, sanitizing the name and resolving collisions.
    @discardableResult
    public static func renameEntry(
        at sourceURL: URL,
        to rawName: String,
        within baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard isWithinDirectory(sourceURL, baseDirectory: baseDirectory) else {
            throw Error.directoryOutsideRoot(path: sourceURL.path, root: baseDirectory.path)
        }
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw Error.itemDoesNotExist(path: sourceURL.path)
        }
        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRoot = baseDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedSource != resolvedRoot else {
            throw Error.cannotRenameRoot(path: sourceURL.path)
        }
        guard let sanitizedName = sanitizeFolderName(rawName) else {
            throw Error.invalidFolderName(name: rawName)
        }
        guard sanitizedName != sourceURL.lastPathComponent else { return sourceURL }

        let parentDirectory = sourceURL.deletingLastPathComponent()
        guard isWithinDirectory(parentDirectory, baseDirectory: baseDirectory) else {
            throw Error.directoryOutsideRoot(path: parentDirectory.path, root: baseDirectory.path)
        }
        let targetURL = FileConflictResolver.uniqueDestinationURL(
            desiredFilename: sanitizedName,
            directory: parentDirectory,
            fileManager: fileManager,
            excludingPaths: [sourceURL.standardizedFileURL.path]
        )
        try fileManager.moveItem(at: sourceURL, to: targetURL)
        return targetURL
    }

    /// Lists all non-hidden subfolder names inside the downloads directory, sorted case-insensitively.
    public static func listSubfolders(
        in baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        guard let base = tryLogged({ try (baseDirectory ?? validatedDownloadsDirectory(fileManager: fileManager)) }),
              let contents = tryLogged({ try fileManager.contentsOfDirectory(
                at: base,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) }) else {
            return []
        }

        return contents.compactMap { url -> String? in
            let values = tryLogged({ try url.resourceValues(forKeys: [.isDirectoryKey]) })
            guard values?.isDirectory == true else { return nil }
            return url.lastPathComponent
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Atomically moves a completed download file into the specified subfolder inside `baseDirectory`.
    /// Returns the original URL unchanged if the file is already inside the target subfolder or missing.
    @discardableResult
    public static func moveCompletedFile(
        at sourceURL: URL,
        toSubfolder subfolderName: String,
        in baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            return sourceURL
        }
        guard let sanitized = sanitizeFolderName(subfolderName) else {
            throw Error.invalidFolderName(name: subfolderName)
        }
        let base = try (baseDirectory ?? validatedDownloadsDirectory(fileManager: fileManager))
        let targetDir = base.appendingPathComponent(sanitized, isDirectory: true)

        if sourceURL.deletingLastPathComponent().standardizedFileURL == targetDir.standardizedFileURL {
            return sourceURL
        }

        _ = try ensureDirectoryExistsAndWritable(targetDir, fileManager: fileManager)
        let targetURL = FileConflictResolver.uniqueDestinationURL(
            desiredFilename: sourceURL.lastPathComponent,
            directory: targetDir
        )
        try fileManager.moveItem(at: sourceURL, to: targetURL)
        PipelineLogger.shared.log("[FileSystem] Auto-moved completed download '\(sourceURL.lastPathComponent)' to '\(sanitized)/\(targetURL.lastPathComponent)'")
        return targetURL
    }

    /// Represents a file or folder inside the app's downloads directory tree.
    public struct DirectoryEntry: Identifiable, Equatable, Sendable {
        public let url: URL
        public let name: String
        public let isDirectory: Bool
        public let sizeBytes: Int64
        public let modificationDate: Date?
        public let category: DownloadCategory
        public let isHidden: Bool
        public let relativePath: String?
        public let isDirectorySizeAvailable: Bool

        public var id: String { url.standardizedFileURL.path }

        public init(
            url: URL,
            name: String,
            isDirectory: Bool,
            sizeBytes: Int64,
            modificationDate: Date?,
            category: DownloadCategory,
            isHidden: Bool = false,
            relativePath: String? = nil,
            isDirectorySizeAvailable: Bool = true
        ) {
            self.url = url
            self.name = name
            self.isDirectory = isDirectory
            self.sizeBytes = sizeBytes
            self.modificationDate = modificationDate
            self.category = category
            self.isHidden = isHidden
            self.relativePath = relativePath
            self.isDirectorySizeAvailable = isDirectorySizeAvailable
        }
    }

    public enum FileOperationStatus: Equatable, Sendable {
        case succeeded
        case failed
        case skipped
    }

    public struct FileOperationItemResult: Equatable, Sendable {
        public let sourceURL: URL
        public let destinationURL: URL?
        public let status: FileOperationStatus
        public let message: String?

        public init(
            sourceURL: URL,
            destinationURL: URL? = nil,
            status: FileOperationStatus,
            message: String? = nil
        ) {
            self.sourceURL = sourceURL
            self.destinationURL = destinationURL
            self.status = status
            self.message = message
        }
    }

    public struct FileOperationResult: Equatable, Sendable {
        public let items: [FileOperationItemResult]
        public let wasCancelled: Bool

        public init(items: [FileOperationItemResult], wasCancelled: Bool = false) {
            self.items = items
            self.wasCancelled = wasCancelled
        }

        public var successfulItems: [FileOperationItemResult] {
            items.filter { $0.status == .succeeded }
        }

        public var failedItems: [FileOperationItemResult] {
            items.filter { $0.status == .failed }
        }

        public var skippedItems: [FileOperationItemResult] {
            items.filter { $0.status == .skipped }
        }
    }

    public struct DirectoryContentsSummary: Equatable, Sendable {
        public let itemCount: Int
        public let directItemCount: Int
        public let recursiveFileCount: Int
        public let recursiveFolderCount: Int
        public let totalSizeBytes: Int64
        public let inaccessiblePaths: [String]

        public var isComplete: Bool { inaccessiblePaths.isEmpty }

        public init(
            itemCount: Int,
            directItemCount: Int,
            recursiveFileCount: Int,
            recursiveFolderCount: Int,
            totalSizeBytes: Int64,
            inaccessiblePaths: [String] = []
        ) {
            self.itemCount = itemCount
            self.directItemCount = directItemCount
            self.recursiveFileCount = recursiveFileCount
            self.recursiveFolderCount = recursiveFolderCount
            self.totalSizeBytes = totalSizeBytes
            self.inaccessiblePaths = inaccessiblePaths
        }

        public init(itemCount: Int, totalSizeBytes: Int64) {
            self.init(
                itemCount: itemCount,
                directItemCount: itemCount,
                recursiveFileCount: 0,
                recursiveFolderCount: 0,
                totalSizeBytes: totalSizeBytes
            )
        }
    }

    enum DirectoryEntrySortMode: CaseIterable, Sendable {
        case name
        case date
        case size
        case type
    }

    static func sortDirectoryEntries(
        _ entries: [DirectoryEntry],
        mode: DirectoryEntrySortMode,
        ascending: Bool
    ) -> [DirectoryEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }

            let primaryComparison: ComparisonResult
            switch mode {
            case .name:
                primaryComparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            case .date:
                primaryComparison = (lhs.modificationDate ?? .distantPast)
                    .compare(rhs.modificationDate ?? .distantPast)
            case .size:
                if lhs.sizeBytes < rhs.sizeBytes {
                    primaryComparison = .orderedAscending
                } else if lhs.sizeBytes > rhs.sizeBytes {
                    primaryComparison = .orderedDescending
                } else {
                    primaryComparison = .orderedSame
                }
            case .type:
                primaryComparison = lhs.category.displayName.localizedCaseInsensitiveCompare(rhs.category.displayName)
            }

            if primaryComparison != .orderedSame {
                return ascending
                    ? primaryComparison == .orderedAscending
                    : primaryComparison == .orderedDescending
            }

            let nameComparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameComparison != .orderedSame {
                return ascending
                    ? nameComparison == .orderedAscending
                    : nameComparison == .orderedDescending
            }

            return ascending ? lhs.id < rhs.id : lhs.id > rhs.id
        }
    }

    static func recentDirectoryEntries(
        _ entries: [DirectoryEntry],
        since cutoff: Date
    ) -> [DirectoryEntry] {
        let recentEntries = entries.filter { ($0.modificationDate ?? .distantPast) >= cutoff }
        return sortDirectoryEntries(recentEntries, mode: .date, ascending: false)
    }

    /// Returns whether `directory` resolves to the root or one of its descendants.
    public static func isWithinDirectory(_ directory: URL, baseDirectory: URL) -> Bool {
        let candidateComponents = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let rootComponents = baseDirectory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return candidateComponents.count >= rootComponents.count
            && candidateComponents.prefix(rootComponents.count).elementsEqual(rootComponents)
    }

    /// Lists direct children of `directory`, sorted folders-first then by name.
    /// Hidden children are included only when requested; the app-managed Recycle Bin is always excluded.
    /// Throws when the directory cannot be read or resolves outside `baseDirectory`.
    public static func listDirectoryEntries(
        in directory: URL,
        within baseDirectory: URL? = nil,
        includeHidden: Bool = false,
        fileManager: FileManager = .default
    ) throws -> [DirectoryEntry] {
        let allowedRoot = baseDirectory ?? directory
        guard isWithinDirectory(directory, baseDirectory: allowedRoot) else {
            throw Error.directoryOutsideRoot(path: directory.path, root: allowedRoot.path)
        }

        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isHiddenKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )

        let entries: [DirectoryEntry] = contents.compactMap { url in
            guard url.lastPathComponent != ".RecycleBin" else { return nil }
            let values = tryLogged({ try url.resourceValues(forKeys: Set(keys)) })
            let isDir = values?.isDirectory ?? false
            let size = isDir ? 0 : Int64(values?.fileSize ?? 0)
            let modDate = values?.contentModificationDate
            let category: DownloadCategory = isDir
                ? .others
                : DownloadCategoryClassifier.classify(url: url, mimeType: nil)
            return DirectoryEntry(
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir,
                sizeBytes: size,
                modificationDate: modDate,
                category: category,
                isHidden: values?.isHidden ?? url.lastPathComponent.hasPrefix("."),
                isDirectorySizeAvailable: !isDir
            )
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Enumerates a directory away from the calling actor, so large folders do not block UI refreshes.
    public static func listDirectoryEntriesAsync(
        in directory: URL,
        within baseDirectory: URL? = nil,
        includeHidden: Bool = false
    ) async throws -> [DirectoryEntry] {
        try await Task.detached(priority: .userInitiated) {
            try listDirectoryEntries(in: directory, within: baseDirectory, includeHidden: includeHidden)
        }.value
    }

    /// Searches a directory tree without following symbolic links or descending into packages.
    public static func searchDirectoryEntries(
        in directory: URL,
        query: String,
        within baseDirectory: URL,
        includeHidden: Bool = false
    ) throws -> [DirectoryEntry] {
        guard isWithinDirectory(directory, baseDirectory: baseDirectory) else {
            throw Error.directoryOutsideRoot(path: directory.path, root: baseDirectory.path)
        }
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else {
            return try listDirectoryEntries(
                in: directory,
                within: baseDirectory,
                includeHidden: includeHidden
            )
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isHiddenKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        let options: FileManager.DirectoryEnumerationOptions = includeHidden
            ? [.skipsPackageDescendants]
            : [.skipsHiddenFiles, .skipsPackageDescendants]
        _ = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [],
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: options,
            errorHandler: { url, error in
                PipelineLogger.shared.log(
                    stage: .engine,
                    message: "[DownloadsDirectoryManager] Skipped inaccessible search path \(url.path): \(error.localizedDescription)"
                )
                return true
            }
        ) else {
            throw Error.directoryCouldNotBeRead(path: directory.path)
        }

        let rootComponents = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var matches: [DirectoryEntry] = []
        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled {
                throw CancellationError()
            }
            if url.lastPathComponent == ".RecycleBin" {
                enumerator.skipDescendants()
                continue
            }
            guard isWithinDirectory(url, baseDirectory: baseDirectory) else {
                enumerator.skipDescendants()
                continue
            }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: keys)
            } catch {
                PipelineLogger.shared.log(
                    stage: .engine,
                    message: "[DownloadsDirectoryManager] Skipped unreadable search item \(url.path): \(error.localizedDescription)"
                )
                enumerator.skipDescendants()
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let name = url.lastPathComponent
            guard name.localizedCaseInsensitiveContains(cleanQuery) else { continue }
            let isDirectory = values.isDirectory == true
            let parentComponents = url.deletingLastPathComponent()
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .pathComponents
            let relativeComponents = parentComponents.dropFirst(rootComponents.count)
            let relativePath = relativeComponents.isEmpty
                ? nil
                : relativeComponents.joined(separator: "/")
            matches.append(
                DirectoryEntry(
                    url: url,
                    name: name,
                    isDirectory: isDirectory,
                    sizeBytes: isDirectory ? 0 : Int64(values.fileSize ?? 0),
                    modificationDate: values.contentModificationDate,
                    category: isDirectory
                        ? .others
                        : DownloadCategoryClassifier.classify(url: url, mimeType: nil),
                    isHidden: values.isHidden ?? name.hasPrefix("."),
                    relativePath: relativePath,
                    isDirectorySizeAvailable: !isDirectory
                )
            )
        }
        return sortDirectoryEntries(matches, mode: .name, ascending: true)
    }

    public static func searchDirectoryEntriesAsync(
        in directory: URL,
        query: String,
        within baseDirectory: URL,
        includeHidden: Bool = false
    ) async throws -> [DirectoryEntry] {
        try await Task.detached(priority: .userInitiated) {
            try searchDirectoryEntries(
                in: directory,
                query: query,
                within: baseDirectory,
                includeHidden: includeHidden
            )
        }.value
    }

    /// Copies selected Files-provider URLs into app storage without loading entire files into memory.
    public static func importFiles(
        _ sourceURLs: [URL],
        into destinationDirectory: URL,
        within baseDirectory: URL,
        fileManager: FileManager = .default
    ) -> FileOperationResult {
        guard isWithinDirectory(destinationDirectory, baseDirectory: baseDirectory) else {
            return .init(items: sourceURLs.map {
                .init(
                    sourceURL: $0,
                    status: .failed,
                    message: "The destination is outside app storage."
                )
            })
        }

        var results: [FileOperationItemResult] = []
        for sourceURL in sourceURLs {
            if Task.isCancelled {
                return .init(items: results, wasCancelled: true)
            }
            let startedAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if startedAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let values = try sourceURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isUbiquitousItemKey]
                )
                guard values.isDirectory != true, values.isRegularFile == true else {
                    results.append(.init(
                        sourceURL: sourceURL,
                        status: .skipped,
                        message: "Only individual files can be imported."
                    ))
                    continue
                }
                if values.isUbiquitousItem == true {
                    try fileManager.startDownloadingUbiquitousItem(at: sourceURL)
                }

                let expectedURL = destinationDirectory.appendingPathComponent(sourceURL.lastPathComponent)
                if sourceURL.resolvingSymlinksInPath().standardizedFileURL
                    == expectedURL.resolvingSymlinksInPath().standardizedFileURL {
                    results.append(.init(
                        sourceURL: sourceURL,
                        status: .skipped,
                        message: "The file is already in this folder."
                    ))
                    continue
                }
                let destinationURL = FileConflictResolver.uniqueDestinationURL(
                    desiredFilename: sourceURL.lastPathComponent,
                    directory: destinationDirectory,
                    fileManager: fileManager
                )

                var coordinationError: NSError?
                var copyError: Swift.Error?
                var copiedURL: URL?
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(
                    readingItemAt: sourceURL,
                    options: [],
                    error: &coordinationError
                ) { coordinatedURL in
                    do {
                        try fileManager.copyItem(at: coordinatedURL, to: destinationURL)
                        copiedURL = destinationURL
                    } catch {
                        copyError = error
                        if fileManager.fileExists(atPath: destinationURL.path) {
                            do {
                                try fileManager.removeItem(at: destinationURL)
                            } catch {
                                copyError = NSError(
                                    domain: "FileImport",
                                    code: 1,
                                    userInfo: [
                                        NSLocalizedDescriptionKey:
                                            "\(copyError?.localizedDescription ?? "Copy failed.") Cleanup failed: \(error.localizedDescription)"
                                    ]
                                )
                            }
                        }
                    }
                }

                if let coordinationError {
                    results.append(.init(
                        sourceURL: sourceURL,
                        status: .failed,
                        message: coordinationError.localizedDescription
                    ))
                } else if let copyError {
                    results.append(.init(
                        sourceURL: sourceURL,
                        status: .failed,
                        message: copyError.localizedDescription
                    ))
                } else if let copiedURL {
                    results.append(.init(
                        sourceURL: sourceURL,
                        destinationURL: copiedURL,
                        status: .succeeded
                    ))
                } else {
                    results.append(.init(
                        sourceURL: sourceURL,
                        status: .failed,
                        message: "The file provider did not return a readable file."
                    ))
                }
            } catch {
                results.append(.init(
                    sourceURL: sourceURL,
                    status: .failed,
                    message: error.localizedDescription
                ))
            }
        }
        return .init(items: results, wasCancelled: Task.isCancelled)
    }

    /// Recursively counts visible items and totals regular-file bytes without following symlinks or packages.
    public static func directoryContentsSummary(
        in directory: URL,
        within baseDirectory: URL,
        includeHidden: Bool = false,
        fileManager: FileManager = .default
    ) throws -> DirectoryContentsSummary {
        guard isWithinDirectory(directory, baseDirectory: baseDirectory) else {
            throw Error.directoryOutsideRoot(path: directory.path, root: baseDirectory.path)
        }
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey])
        guard rootValues.isDirectory == true else {
            throw Error.notADirectory(path: directory.path)
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .fileSizeKey
        ]
        var pendingDirectories = [directory]
        var itemCount = 0
        var directItemCount = 0
        var recursiveFileCount = 0
        var recursiveFolderCount = 0
        var totalSizeBytes: Int64 = 0
        var inaccessiblePaths = Set<String>()

        while let currentDirectory = pendingDirectories.popLast() {
            if Task.isCancelled {
                throw CancellationError()
            }
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: currentDirectory,
                    includingPropertiesForKeys: Array(keys),
                    options: includeHidden ? [] : [.skipsHiddenFiles]
                )
            } catch {
                if currentDirectory == directory { throw error }
                inaccessiblePaths.insert(currentDirectory.path)
                continue
            }
            for child in children {
                guard child.lastPathComponent != ".RecycleBin" else { continue }
                itemCount += 1
                if currentDirectory == directory {
                    directItemCount += 1
                }
                let values: URLResourceValues
                do {
                    values = try child.resourceValues(forKeys: keys)
                } catch {
                    inaccessiblePaths.insert(child.path)
                    continue
                }
                guard values.isSymbolicLink != true,
                      isWithinDirectory(child, baseDirectory: baseDirectory) else {
                    continue
                }
                if values.isDirectory == true {
                    recursiveFolderCount += 1
                    if values.isPackage != true {
                        pendingDirectories.append(child)
                    }
                } else if values.isRegularFile == true {
                    recursiveFileCount += 1
                    totalSizeBytes += Int64(values.fileSize ?? 0)
                }
            }
        }

        return DirectoryContentsSummary(
            itemCount: itemCount,
            directItemCount: directItemCount,
            recursiveFileCount: recursiveFileCount,
            recursiveFolderCount: recursiveFolderCount,
            totalSizeBytes: totalSizeBytes,
            inaccessiblePaths: inaccessiblePaths.sorted()
        )
    }

    /// Computes a directory summary away from the calling actor.
    public static func directoryContentsSummaryAsync(
        in directory: URL,
        within baseDirectory: URL,
        includeHidden: Bool = false
    ) async throws -> DirectoryContentsSummary {
        try await Task.detached(priority: .utility) {
            try directoryContentsSummary(in: directory, within: baseDirectory, includeHidden: includeHidden)
        }.value
    }
}

