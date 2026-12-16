import Foundation

/// Bounded LRU in-memory translation cache keyed by
/// `(SHA256(originalText), sourceLanguage, targetLanguage, providerID)`.
public final class BrowserTranslationCache: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let textHash: String
        let sourceLanguage: String
        let targetLanguage: String
        let providerID: String
    }

    private let lock = NSLock()
    private var entries: [CacheKey: String] = [:]
    private var accessOrder: [CacheKey] = []
    public let maxEntries: Int

    public init(maxEntries: Int = 2000) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func cachedTranslation(
        for text: String,
        sourceLanguage: String,
        targetLanguage: String = "en",
        providerID: String
    ) -> String? {
        let key = makeKey(text: text, sourceLanguage: sourceLanguage, targetLanguage: targetLanguage, providerID: providerID)
        lock.lock()
        defer { lock.unlock() }
        guard let value = entries[key] else { return nil }
        touchLocked(key)
        return value
    }

    public func store(
        translation: String,
        for text: String,
        sourceLanguage: String,
        targetLanguage: String = "en",
        providerID: String
    ) {
        let key = makeKey(text: text, sourceLanguage: sourceLanguage, targetLanguage: targetLanguage, providerID: providerID)
        lock.lock()
        defer { lock.unlock() }
        entries[key] = translation
        touchLocked(key)
        while entries.count > maxEntries, !accessOrder.isEmpty {
            let lru = accessOrder.removeFirst()
            entries.removeValue(forKey: lru)
        }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func makeKey(
        text: String,
        sourceLanguage: String,
        targetLanguage: String,
        providerID: String
    ) -> CacheKey {
        let hash = EngineSHA256.hash(data: Data(text.utf8))
        return CacheKey(
            textHash: hash,
            sourceLanguage: BrowserTranslationPreferences.normalizedLanguageCode(sourceLanguage),
            targetLanguage: targetLanguage.lowercased(),
            providerID: providerID
        )
    }

    private func touchLocked(_ key: CacheKey) {
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
    }
}
