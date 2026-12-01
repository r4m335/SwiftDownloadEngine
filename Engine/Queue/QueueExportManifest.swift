import Foundation

/// Portable, sanitized representation of a queued download item for export and import.
public struct QueueExportEntry: Codable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let destinationFileName: String
    public let priority: DownloadPriority
    public let configuredThreadCount: Int
    public let headers: [String: String]
    public let enqueuedAt: Date
    public let requiresAuthentication: Bool

    public init(
        id: String,
        url: URL,
        destinationFileName: String,
        priority: DownloadPriority = .normal,
        configuredThreadCount: Int = 4,
        headers: [String: String] = [:],
        enqueuedAt: Date = Date(),
        requiresAuthentication: Bool = false
    ) {
        self.id = id
        self.url = url
        self.destinationFileName = destinationFileName
        self.priority = priority
        self.configuredThreadCount = configuredThreadCount
        self.headers = headers
        self.enqueuedAt = enqueuedAt
        self.requiresAuthentication = requiresAuthentication
    }

    enum CodingKeys: String, CodingKey {
        case id, url, destinationFileName, priority, configuredThreadCount, headers, enqueuedAt, requiresAuthentication
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.url = try container.decode(URL.self, forKey: .url)
        self.destinationFileName = try container.decode(String.self, forKey: .destinationFileName)
        self.priority = try container.decodeIfPresent(DownloadPriority.self, forKey: .priority) ?? .normal
        self.configuredThreadCount = try container.decodeIfPresent(Int.self, forKey: .configuredThreadCount) ?? 4
        self.headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        self.enqueuedAt = try container.decodeIfPresent(Date.self, forKey: .enqueuedAt) ?? Date()
        self.requiresAuthentication = try container.decodeIfPresent(Bool.self, forKey: .requiresAuthentication) ?? false
    }
}

/// Summary returned by queue import, including any items whose credentials were stripped.
public struct QueueImportReport: Sendable, Equatable {
    public let importedItems: [QueueItem]
    public let authWarningEntryIDs: [String]

    public var authWarningCount: Int { authWarningEntryIDs.count }

    public init(importedItems: [QueueItem], authWarningEntryIDs: [String] = []) {
        self.importedItems = importedItems
        self.authWarningEntryIDs = authWarningEntryIDs
    }
}

/// Versioned manifest for exporting and importing download queues across devices or sessions.
public struct QueueExportManifest: Codable, Sendable, Equatable, SchemaVersioned {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public let exportedAt: Date
    public let entries: [QueueExportEntry]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        entries: [QueueExportEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.entries = entries
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        self.entries = try container.decode([QueueExportEntry].self, forKey: .entries)
    }
}

extension DownloadQueueManager {
    public static let maxImportedThreadCount = 32

    private static let sensitiveHeaderNames: Set<String> = [
        "authorization", "cookie", "set-cookie", "proxy-authorization", "x-api-key"
    ]

    /// Exports the current queue into a versioned JSON manifest with sensitive credential headers stripped.
    public func exportQueueData(includeCompleted: Bool = true) throws -> Data {
        let itemsToExport = allItems()
            .filter { includeCompleted || $0.state != .completed }
            .map { item in
                let hadSensitiveHeaders = item.request.headers.keys.contains {
                    Self.sensitiveHeaderNames.contains($0.lowercased())
                }
                let sanitizedHeaders = item.request.headers.filter {
                    !Self.sensitiveHeaderNames.contains($0.key.lowercased())
                }
                return QueueExportEntry(
                    id: item.id,
                    url: item.request.url,
                    destinationFileName: item.request.destinationURL.lastPathComponent,
                    priority: item.priority,
                    configuredThreadCount: min(Self.maxImportedThreadCount, max(1, item.request.configuredThreadCount)),
                    headers: sanitizedHeaders,
                    enqueuedAt: item.enqueuedAt,
                    requiresAuthentication: hadSensitiveHeaders
                )
            }
        let manifest = QueueExportManifest(entries: itemsToExport)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(manifest)
    }

    /// Imports entries from a `QueueExportManifest` JSON payload into the queue, skipping existing IDs/URLs.
    @discardableResult
    public func importQueueData(
        _ data: Data,
        destinationDirectory: URL,
        autoStart: Bool = false
    ) throws -> [QueueItem] {
        try importQueueDataWithReport(
            data,
            destinationDirectory: destinationDirectory,
            autoStart: autoStart
        ).importedItems
    }

    /// Imports entries from a `QueueExportManifest` JSON payload and reports any entries that lost credentials.
    public func importQueueDataWithReport(
        _ data: Data,
        destinationDirectory: URL,
        autoStart: Bool = false
    ) throws -> QueueImportReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(QueueExportManifest.self, from: data)
        let existingIDs = Set(allItems().map(\.id))
        let existingURLs = Set(allItems().map { $0.request.url.absoluteString })

        var imported: [QueueItem] = []
        var authWarningEntryIDs: [String] = []
        for entry in manifest.entries {
            if existingIDs.contains(entry.id) || existingURLs.contains(entry.url.absoluteString) {
                continue
            }
            let safeFilename = URL(fileURLWithPath: entry.destinationFileName).lastPathComponent
            let targetFilename = safeFilename.isEmpty ? "download_\(entry.id)" : safeFilename
            let destURL = destinationDirectory.appendingPathComponent(targetFilename)
            let strippedSensitive = entry.headers.keys.contains {
                Self.sensitiveHeaderNames.contains($0.lowercased())
            }
            let sanitizedHeaders = entry.headers.filter {
                !Self.sensitiveHeaderNames.contains($0.key.lowercased())
            }
            let clampedThreads = min(Self.maxImportedThreadCount, max(1, entry.configuredThreadCount))
            let request = DownloadRequest(
                id: entry.id,
                url: entry.url,
                destinationURL: destURL,
                headers: sanitizedHeaders,
                configuredThreadCount: clampedThreads
            )
            do {
                let item = try add(request, priority: entry.priority, autoStart: autoStart)
                imported.append(item)
                if entry.requiresAuthentication || strippedSensitive {
                    authWarningEntryIDs.append(entry.id)
                    PipelineLogger.shared.log(
                        stage: .queue,
                        message: "[DownloadQueueManager] Imported entry \(entry.id) had authentication headers stripped; download may fail until re-authenticated."
                    )
                }
            } catch {
                PipelineLogger.shared.log(
                    stage: .queue,
                    message: "[DownloadQueueManager] Skipped import entry \(entry.id): \(error.localizedDescription)"
                )
            }
        }
        return QueueImportReport(importedItems: imported, authWarningEntryIDs: authWarningEntryIDs)
    }
}
