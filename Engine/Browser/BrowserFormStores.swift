import Foundation
#if canImport(Security) && !os(Linux)
import Security
#endif

/// Keychain-backed secret storage for sensitive form fields (e.g. Passport, PAN, Aadhaar, Driving Licence,
/// or user-marked sensitive custom fields). Sensitive values are never written to plaintext JSON files.
public final class BrowserFormSecretVault: @unchecked Sendable {
    private let lock = NSLock()
    private let serviceName: String
    private let forceInMemoryForTesting: Bool
    private var memoryFallback: [UUID: String] = [:]

    public init(
        serviceName: String = "com.swiftdownloadengine.browser.formvault",
        inMemoryOnly: Bool = false
    ) {
        self.serviceName = serviceName
        self.forceInMemoryForTesting = inMemoryOnly
    }

    @discardableResult
    public func storeSecret(_ value: String, for fieldID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if value.isEmpty {
            return deleteSecretLocked(for: fieldID)
        }

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            guard let data = value.data(using: .utf8) else { return false }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: fieldID.uuidString
            ]
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var addQuery = query
                addQuery[kSecValueData as String] = data
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
            }
            return status == errSecSuccess
        }
        #endif

        memoryFallback[fieldID] = value
        return true
    }

    public func secret(for fieldID: UUID) -> String? {
        lock.lock()
        defer { lock.unlock() }

        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: fieldID.uuidString,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecReturnData as String: true
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess,
                  let data = result as? Data,
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return text
        }
        #endif

        return memoryFallback[fieldID]
    }

    @discardableResult
    public func deleteSecret(for fieldID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return deleteSecretLocked(for: fieldID)
    }

    private func deleteSecretLocked(for fieldID: UUID) -> Bool {
        #if canImport(Security) && !os(Linux)
        if !forceInMemoryForTesting {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: fieldID.uuidString
            ]
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        #endif

        memoryFallback.removeValue(forKey: fieldID)
        return true
    }
}

/// Persists built-in form profiles (Personal, Professional, Education, etc.).
/// Sensitive field values are stripped before JSON persistence and stored in `BrowserFormSecretVault`.
public final class BrowserFormProfileStore {
    private struct Envelope: Codable {
        var schemaVersion: Int = 1
        var activeProfileID: UUID?
        var profiles: [BrowserFormProfile]
    }

    private let fileURL: URL
    private let secretVault: BrowserFormSecretVault

    public init(
        directoryURL: URL? = nil,
        secretVault: BrowserFormSecretVault = BrowserFormSecretVault()
    ) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserFormAutofill", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserFormAutofill", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("profiles.json")
        self.secretVault = secretVault
    }

    public func load() -> (profiles: [BrowserFormProfile], activeProfileID: UUID) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let envelope = try? DurableStorage.load(from: fileURL, decoder: decoder) as Envelope?,
           !envelope.profiles.isEmpty {
            let hydrated = envelope.profiles.map { profile -> BrowserFormProfile in
                var copy = profile
                copy.fields = profile.fields.map { field in
                    var f = field
                    if f.isSensitive, let secret = secretVault.secret(for: f.id) {
                        f.value = secret
                    }
                    return f
                }
                return copy
            }
            let activeID = envelope.activeProfileID ?? hydrated[0].id
            return (hydrated, activeID)
        }

        let defaults = [
            BrowserFormProfile(name: "Personal Profile"),
            BrowserFormProfile(name: "Professional Profile"),
            BrowserFormProfile(name: "Education Profile")
        ]
        save(profiles: defaults, activeProfileID: defaults[0].id)
        return (defaults, defaults[0].id)
    }

    public func save(profiles: [BrowserFormProfile], activeProfileID: UUID?) {
        let sanitizedProfiles = profiles.map { profile -> BrowserFormProfile in
            var copy = profile
            copy.fields = profile.fields.map { field in
                var f = field
                if f.isSensitive {
                    _ = secretVault.storeSecret(f.value, for: f.id)
                    f.value = ""
                } else {
                    _ = secretVault.deleteSecret(for: f.id)
                }
                return f
            }
            return copy
        }

        let envelope = Envelope(activeProfileID: activeProfileID, profiles: sanitizedProfiles)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(envelope) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }
}

/// Persists user-created custom form fields. Allows duplicate-looking display names
/// and stores sensitive custom field values in `BrowserFormSecretVault`.
public final class BrowserCustomFieldStore {
    private struct Envelope: Codable {
        var schemaVersion: Int = 1
        var fields: [BrowserFormFieldItem]
    }

    private let fileURL: URL
    private let secretVault: BrowserFormSecretVault

    public init(
        directoryURL: URL? = nil,
        secretVault: BrowserFormSecretVault = BrowserFormSecretVault()
    ) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserFormAutofill", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserFormAutofill", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("custom_fields.json")
        self.secretVault = secretVault
    }

    public func load() -> [BrowserFormFieldItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? DurableStorage.load(from: fileURL, decoder: decoder) as Envelope? else {
            return []
        }
        return envelope.fields.map { field in
            var f = field
            if f.isSensitive, let secret = secretVault.secret(for: f.id) {
                f.value = secret
            }
            return f
        }
    }

    public func save(_ fields: [BrowserFormFieldItem]) {
        let sanitized = fields.map { field -> BrowserFormFieldItem in
            var f = field
            if f.isSensitive {
                _ = secretVault.storeSecret(f.value, for: f.id)
                f.value = ""
            } else {
                _ = secretVault.deleteSecret(for: f.id)
            }
            return f
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Envelope(fields: sanitized)) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }
}

/// Persists website-specific form field mappings scoped to normalized website origins.
public final class BrowserFormMappingStore {
    private struct Envelope: Codable {
        var schemaVersion: Int = 1
        var mappings: [BrowserFormWebsiteMapping]
    }

    private let fileURL: URL

    public init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserFormAutofill", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserFormAutofill", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("mappings.json")
    }

    public func load() -> [BrowserFormWebsiteMapping] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? DurableStorage.load(from: fileURL, decoder: decoder) as Envelope?)?.mappings ?? []
    }

    public func save(_ mappings: [BrowserFormWebsiteMapping]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Envelope(mappings: mappings)) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }
}
