import Foundation
#if canImport(Security) && !os(Linux)
import Security
#endif

/// A saved website credential stored in the encrypted Keychain vault.
///
/// `debugDescription` intentionally redacts `password` and `username` so credentials
/// are never leaked into diagnostics or console logs.
public struct BrowserSavedCredential: Identifiable, Codable, Sendable, Equatable, CustomDebugStringConvertible {
    public let id: UUID
    public var websiteName: String
    public var origin: String
    public var host: String
    public var username: String
    public var password: String
    public var notes: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int

    public init(
        id: UUID = UUID(),
        websiteName: String,
        origin: String,
        host: String,
        username: String,
        password: String,
        notes: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0
    ) {
        self.id = id
        self.websiteName = websiteName
        self.origin = origin
        self.host = Self.normalizedHost(host)
        self.username = username
        self.password = password
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
    }

    public var debugDescription: String {
        "BrowserSavedCredential(id: \(id.uuidString), host: \(host), username: REDACTED, password: REDACTED)"
    }

    public static func normalizedHost(_ rawHost: String) -> String {
        var cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while cleaned.hasSuffix(".") {
            cleaned.removeLast()
        }
        return cleaned
    }
}

/// Encrypted Keychain storage for browser vault credentials.
///
/// Security guarantees:
/// - Stores credentials exclusively in Apple Keychain (`kSecClassGenericPassword`)
///   with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (never in UserDefaults,
///   SQLite, or plaintext JSON files).
/// - Supports an optional `accessGroup` so a future Phase 5 Credential Provider
///   Extension can share the same Keychain vault.
/// - Provides an isolated in-memory store on non-Apple platforms for unit testing.
public final class BrowserCredentialStore: @unchecked Sendable {
    private let lock = NSLock()
    private let serviceName: String
    private let accessGroup: String?
    private let forceInMemoryForTesting: Bool
    private var memoryFallback: [UUID: BrowserSavedCredential] = [:]

    public init(
        serviceName: String = "com.swiftdownloadengine.browser.vault",
        accessGroup: String? = nil,
        inMemoryOnly: Bool = false
    ) {
        self.serviceName = serviceName
        self.accessGroup = accessGroup
        self.forceInMemoryForTesting = inMemoryOnly
    }

    @discardableResult
    public func save(_ credential: BrowserSavedCredential) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var normalized = credential
        normalized.host = BrowserSavedCredential.normalizedHost(credential.host)

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let payload = try? encoder.encode(normalized) else { return false }

            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: normalized.id.uuidString
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }

            let attributes: [String: Any] = [
                kSecValueData as String: payload,
                kSecAttrLabel as String: normalized.host,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]

            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updateStatus == errSecItemNotFound {
                var addQuery = query
                addQuery[kSecValueData as String] = payload
                addQuery[kSecAttrLabel as String] = normalized.host
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
            }
            return updateStatus == errSecSuccess
        }
        #endif

        memoryFallback[normalized.id] = normalized
        return true
    }

    public func loadAll() -> [BrowserSavedCredential] {
        lock.lock()
        defer { lock.unlock() }

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnData as String: true
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let items = result as? [Data] else {
                return []
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return items.compactMap { try? decoder.decode(BrowserSavedCredential.self, from: $0) }
        }
        #endif

        return Array(memoryFallback.values)
    }

    public func credential(id: UUID) -> BrowserSavedCredential? {
        loadAll().first { $0.id == id }
    }

    @discardableResult
    public func delete(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: id.uuidString
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        #endif

        memoryFallback.removeValue(forKey: id)
        return true
    }

    @discardableResult
    public func deleteAll() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName
            ]
            if let accessGroup {
                query[kSecAttrAccessGroup as String] = accessGroup
            }
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        #endif

        memoryFallback.removeAll()
        return true
    }
}
