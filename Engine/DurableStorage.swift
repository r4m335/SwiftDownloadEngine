import Foundation

/// Defines a versioned persistence contract for durable schema evolution and migrations.
public protocol SchemaVersioned: Codable {
    /// The current schema version supported by this build of the application.
    static var currentSchemaVersion: Int { get }

    /// The schema version of this instance stored in persistent JSON data.
    var schemaVersion: Int { get }
}

/// Errors raised during persistent state operations.
public enum PersistenceStorageError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedFutureVersion(found: Int, supported: Int)
    case corruptedData(url: URL, underlyingError: String)
    case writeFailed(url: URL, underlyingError: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFutureVersion(found, supported):
            return "Unsupported schema version \(found). Maximum supported version is \(supported)."
        case let .corruptedData(url, underlyingError):
            return "Corrupted persistent storage at \(url.path): \(underlyingError)"
        case let .writeFailed(url, underlyingError):
            return "Failed to write persistent storage to \(url.path): \(underlyingError)"
        }
    }
}

/// Unified, crash-resilient storage primitives with schema migration and corruption quarantine.
public enum DurableStorage {
    /// Atomically writes data to the destination URL, guaranteeing integrity against crashes or app suspension.
    public static func writeAtomically(
        _ data: Data,
        to destinationURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let parentDir = destinationURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        let tempURL = parentDir.appendingPathComponent(".tmp.\(UUID().uuidString)", isDirectory: false)
        do {
            try data.write(to: tempURL, options: .atomic)
        } catch {
            throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: error.localizedDescription)
        }

        if fileManager.fileExists(atPath: destinationURL.path) {
            #if canImport(Darwin)
            do {
                _ = try fileManager.replaceItemAt(
                    destinationURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: .withoutDeletingBackupItem
                )
            } catch {
                let backupURL = parentDir.appendingPathComponent(".backup-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
                do {
                    try fileManager.moveItem(at: destinationURL, to: backupURL)
                } catch {
                    removeItemLoggingFailure(tempURL, fileManager: fileManager)
                    throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: "Failed to create backup: \(error.localizedDescription)")
                }
                do {
                    try fileManager.moveItem(at: tempURL, to: destinationURL)
                    removeItemLoggingFailure(backupURL, fileManager: fileManager)
                } catch {
                    do {
                        try fileManager.moveItem(at: backupURL, to: destinationURL)
                    } catch let restoreError {
                        PipelineLogger.shared.log(
                            stage: .persistence,
                            message: "[DurableStorage] Failed to restore backup \(backupURL.path) to \(destinationURL.path): \(restoreError.localizedDescription)"
                        )
                    }
                    removeItemLoggingFailure(tempURL, fileManager: fileManager)
                    throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: error.localizedDescription)
                }
            }
            #else
            let backupURL = parentDir.appendingPathComponent(".backup-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
            do {
                try fileManager.moveItem(at: destinationURL, to: backupURL)
            } catch {
                removeItemLoggingFailure(tempURL, fileManager: fileManager)
                throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: "Failed to create backup: \(error.localizedDescription)")
            }
            do {
                try fileManager.moveItem(at: tempURL, to: destinationURL)
                removeItemLoggingFailure(backupURL, fileManager: fileManager)
            } catch {
                do {
                    try fileManager.moveItem(at: backupURL, to: destinationURL)
                } catch let restoreError {
                    PipelineLogger.shared.log(
                        stage: .persistence,
                        message: "[DurableStorage] Failed to restore backup \(backupURL.path) to \(destinationURL.path): \(restoreError.localizedDescription)"
                    )
                }
                removeItemLoggingFailure(tempURL, fileManager: fileManager)
                throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: error.localizedDescription)
            }
            #endif
        } else {
            do {
                try fileManager.moveItem(at: tempURL, to: destinationURL)
            } catch {
                removeItemLoggingFailure(tempURL, fileManager: fileManager)
                throw PersistenceStorageError.writeFailed(url: destinationURL, underlyingError: error.localizedDescription)
            }
        }
    }

    private static func removeItemLoggingFailure(_ url: URL, fileManager: FileManager) {
        do {
            try fileManager.removeItem(at: url)
        } catch {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Failed to remove temporary file \(url.path): \(error.localizedDescription)"
            )
        }
    }

    /// Quarantines a corrupted persistence file by moving it to `<name>.corrupt.<timestamp>.<ext>`.
    @discardableResult
    public static func quarantineCorruptFile(
        at url: URL,
        error: Error? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        // Never re-quarantine an already-quarantined file; doing so creates ever-longer filenames that exceed OS limits.
        if url.lastPathComponent.contains(".corrupt.") {
            return url
        }
        let dir = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        let timestamp = Int(Date().timeIntervalSince1970)
        let corruptURL = dir.appendingPathComponent("\(baseName).corrupt.\(timestamp).\(ext)")
        do {
            try fileManager.moveItem(at: url, to: corruptURL)
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Quarantined corrupted storage file \(url.path) to \(corruptURL.path). Error: \(error?.localizedDescription ?? "unknown")"
            )
            return corruptURL
        } catch {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Failed to quarantine corrupt file \(url.path): \(error.localizedDescription)"
            )
            return nil
        }
    }

    /// Loads and decodes a model from disk, performing schema validation and optional migration.
    /// If data is corrupted, the file is quarantined and an error is logged.
    public static func load<T: Codable>(
        from url: URL,
        decoder: JSONDecoder = JSONDecoder(),
        fileManager: FileManager = .default,
        legacyFallback: ((Data) throws -> T)? = nil
    ) throws -> T? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        let data: Data
        do {
            if let fileSize = fileManager.fileSize(atPath: url.path), fileSize > 100 * 1024 * 1024 {
                throw PersistenceStorageError.corruptedData(
                    url: url,
                    underlyingError: "Persistence file exceeds maximum supported size (100MB): \(fileSize) bytes"
                )
            }
            data = try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Failed to read file at \(url.path): \(error.localizedDescription)"
            )
            throw PersistenceStorageError.corruptedData(url: url, underlyingError: error.localizedDescription)
        }

        // Try primary decoding
        do {
            let decoded = try decoder.decode(T.self, from: data)
            if let versioned = decoded as? (any SchemaVersioned) {
                let dynamicType = type(of: versioned)
                if versioned.schemaVersion > dynamicType.currentSchemaVersion {
                    throw PersistenceStorageError.unsupportedFutureVersion(
                        found: versioned.schemaVersion,
                        supported: dynamicType.currentSchemaVersion
                    )
                }
            }
            return decoded
        } catch let futureErr as PersistenceStorageError {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Future schema version detected at \(url.path): \(futureErr.localizedDescription)"
            )
            throw futureErr
        } catch let primaryError {
            // Attempt legacy fallback if provided
            if let legacyFallback {
                do {
                    let migrated = try legacyFallback(data)
                    PipelineLogger.shared.log(
                        stage: .persistence,
                        message: "[DurableStorage] Successfully migrated legacy data format at \(url.path) to \(T.self)"
                    )
                    return migrated
                } catch {
                    PipelineLogger.shared.log(
                        stage: .persistence,
                        message: "[DurableStorage] Legacy fallback decoding failed for \(url.path): \(error.localizedDescription)"
                    )
                }
            }

            // Both primary and legacy fallback failed: quarantine corrupt file
            let quarantinedAt = quarantineCorruptFile(at: url, error: primaryError, fileManager: fileManager)
            let desc = "Quarantined at \(quarantinedAt?.path ?? "unknown"): \(primaryError.localizedDescription)"
            throw PersistenceStorageError.corruptedData(url: url, underlyingError: desc)
        }
    }

    /// Loads a `SchemaVersioned` model from `UserDefaults`, migrating older schemas and preserving raw bytes on decode failure.
    public static func loadFromUserDefaults<T: SchemaVersioned>(
        _ type: T.Type,
        forKey key: String,
        defaults: UserDefaults = .standard,
        decoder: JSONDecoder = JSONDecoder(),
        migrate: ((T) -> T)? = nil
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do {
            let decoded = try decoder.decode(T.self, from: data)
            if decoded.schemaVersion > T.currentSchemaVersion {
                PipelineLogger.shared.log(
                    stage: .persistence,
                    message: "[DurableStorage] Future schema version \(decoded.schemaVersion) > \(T.currentSchemaVersion) for UserDefaults key '\(key)'; preserving stored data."
                )
                return nil
            }
            if decoded.schemaVersion < T.currentSchemaVersion, let migrate {
                let migrated = migrate(decoded)
                saveToUserDefaults(migrated, forKey: key, defaults: defaults)
                return migrated
            }
            return decoded
        } catch {
            let backupKey = "\(key).corrupt.\(Int(Date().timeIntervalSince1970))"
            defaults.set(data, forKey: backupKey)
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Failed to decode \(T.self) for UserDefaults key '\(key)' (preserved at '\(backupKey)'): \(error.localizedDescription)"
            )
            return nil
        }
    }

    /// Encodes and persists a `SchemaVersioned` model to `UserDefaults` with error logging.
    public static func saveToUserDefaults<T: SchemaVersioned>(
        _ value: T,
        forKey key: String,
        defaults: UserDefaults = .standard,
        encoder: JSONEncoder = JSONEncoder()
    ) {
        do {
            let data = try encoder.encode(value)
            defaults.set(data, forKey: key)
        } catch {
            PipelineLogger.shared.log(
                stage: .persistence,
                message: "[DurableStorage] Failed to encode \(T.self) for UserDefaults key '\(key)': \(error.localizedDescription)"
            )
        }
    }
}

extension FileManager {
    /// Safely resolves physical file size across Darwin (NSNumber) and Linux/POSIX (Int64/Int).
    public func fileSize(atPath path: String) -> Int64? {
        do {
            let attributes = try attributesOfItem(atPath: path)
            guard let sizeValue = attributes[.size] else { return nil }
            return (sizeValue as? NSNumber)?.int64Value ?? (sizeValue as? Int64)
        } catch {
            return nil
        }
    }

    /// Safely resolves physical file size across Darwin (NSNumber) and Linux/POSIX (Int64/Int).
    public func fileSize(at url: URL) -> Int64? {
        fileSize(atPath: url.path)
    }
}
