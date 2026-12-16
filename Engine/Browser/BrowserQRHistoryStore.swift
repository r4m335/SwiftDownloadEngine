import Foundation

public struct BrowserQRHistoryEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let contentPreview: String
    public let kind: BrowserQRContentKind
    public let domain: String?
    public let actionablePayload: String?
    public let scannedAt: Date

    public init(
        id: UUID = UUID(),
        contentPreview: String,
        kind: BrowserQRContentKind,
        domain: String? = nil,
        actionablePayload: String? = nil,
        scannedAt: Date = Date()
    ) {
        self.id = id
        self.contentPreview = contentPreview
        self.kind = kind
        self.domain = domain
        self.actionablePayload = actionablePayload
        self.scannedAt = scannedAt
    }
}

/// Persists non-sensitive QR scan history while excluding Wi-Fi passwords,
/// payment secrets, unsafe payloads, and incognito scans.
public final class BrowserQRHistoryStore {
    private struct Envelope: Codable {
        var schemaVersion: Int = 1
        var isHistoryEnabled: Bool = true
        var entries: [BrowserQRHistoryEntry]
    }

    public static let maximumEntries = 200
    private let fileURL: URL

    public init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("BrowserQRScanner", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserQRScanner", isDirectory: true)
        self.fileURL = baseDir.appendingPathComponent("qr_history.json")
    }

    public func load() -> (entries: [BrowserQRHistoryEntry], isHistoryEnabled: Bool) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? DurableStorage.load(from: fileURL, decoder: decoder) as Envelope? else {
            return ([], true)
        }
        return (envelope.entries, envelope.isHistoryEnabled)
    }

    public func save(entries: [BrowserQRHistoryEntry], isHistoryEnabled: Bool) {
        let trimmed = Array(entries.prefix(Self.maximumEntries))
        let envelope = Envelope(isHistoryEnabled: isHistoryEnabled, entries: trimmed)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(envelope) {
            tryLogged({ try DurableStorage.writeAtomically(data, to: fileURL) })
        }
    }

    public static func makeHistoryEntry(from result: BrowserQRParsedResult) -> BrowserQRHistoryEntry? {
        guard result.kind != .unsafeRejected else { return nil }
        // Never persist sensitive Wi-Fi passwords or payment URIs in history
        let actionable: String?
        switch result.kind {
        case .wifi, .paymentPreview:
            actionable = nil
        default:
            actionable = result.rawPayload
        }
        return BrowserQRHistoryEntry(
            contentPreview: result.redactedHistoryPreview,
            kind: result.kind,
            domain: result.displayDomain,
            actionablePayload: actionable
        )
    }
}
