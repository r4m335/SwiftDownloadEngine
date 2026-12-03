import Foundation

/// Remembered per-host HTTP capabilities and server limits observed across transfers.
public struct HostLimitsRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { host }
    public let host: String
    public var supportsByteRanges: Bool?
    public var observedConnectionCap: Int?
    public var lastRateLimitedAt: Date?
    public var lastUpdatedAt: Date

    public init(
        host: String,
        supportsByteRanges: Bool? = nil,
        observedConnectionCap: Int? = nil,
        lastRateLimitedAt: Date? = nil,
        lastUpdatedAt: Date = Date()
    ) {
        self.host = host.lowercased()
        self.supportsByteRanges = supportsByteRanges
        self.observedConnectionCap = observedConnectionCap
        self.lastRateLimitedAt = lastRateLimitedAt
        self.lastUpdatedAt = lastUpdatedAt
    }
}

/// Thread-safe, persistent store remembering per-host range support, connection caps, and rate limits.
public final class HostCapabilitiesStore: @unchecked Sendable {
    public static let shared = HostCapabilitiesStore()

    private let lock = NSLock()
    private let userDefaults: UserDefaults
    private let storageKey: String
    private var cache: [String: HostLimitsRecord]

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "SwiftDownloadEngine.HostCapabilitiesStore"
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        if let data = userDefaults.data(forKey: storageKey),
           let decoded = tryLogged({ try JSONDecoder().decode([String: HostLimitsRecord].self, from: data) }) {
            self.cache = decoded
        } else {
            self.cache = [:]
        }
    }

    public func record(forHost rawHost: String) -> HostLimitsRecord? {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return cache[host]
    }

    public func recordHostCapabilities(
        host rawHost: String,
        supportsByteRanges: Bool? = nil,
        observedConnectionCap: Int? = nil,
        rateLimited: Bool = false
    ) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return }

        lock.lock()
        var existing = cache[host] ?? HostLimitsRecord(host: host)
        if let supportsByteRanges {
            existing.supportsByteRanges = supportsByteRanges
        }
        if let cap = observedConnectionCap {
            existing.observedConnectionCap = max(1, cap)
        }
        if rateLimited {
            existing.lastRateLimitedAt = Date()
            if existing.observedConnectionCap == nil {
                existing.observedConnectionCap = 1
            }
        }
        existing.lastUpdatedAt = Date()
        cache[host] = existing
        persistLocked()
        lock.unlock()
    }

    public func clearHost(_ rawHost: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return }
        lock.lock()
        cache.removeValue(forKey: host)
        persistLocked()
        lock.unlock()
    }

    public func allRecords() -> [HostLimitsRecord] {
        lock.lock()
        defer { lock.unlock() }
        return Array(cache.values).sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
    }

    private func persistLocked() {
        if let data = tryLogged({ try JSONEncoder().encode(cache) }) {
            userDefaults.set(data, forKey: storageKey)
        }
    }
}
