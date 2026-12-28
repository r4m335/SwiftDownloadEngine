import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Wire-format attachment metadata from Mozilla Remote Settings `translations-models-v2`.
public struct MozillaRemoteSettingsAttachment: Codable, Equatable, Sendable {
    public let hash: String
    public let size: Int64
    public let filename: String
    public let location: String
    public let mimetype: String?

    public init(hash: String, size: Int64, filename: String, location: String, mimetype: String? = nil) {
        self.hash = hash
        self.size = size
        self.filename = filename
        self.location = location
        self.mimetype = mimetype
    }
}

/// Wire-format model artifact record returned by Mozilla Remote Settings `translations-models-v2`.
public struct MozillaRemoteSettingsModelRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let version: String
    public let fileType: String
    public let architecture: String?
    public let sourceLanguage: String
    public let targetLanguage: String
    public let attachment: MozillaRemoteSettingsAttachment
    public let decompressedHash: String
    public let decompressedSize: Int64

    public init(
        id: String,
        name: String,
        version: String,
        fileType: String,
        architecture: String? = nil,
        sourceLanguage: String,
        targetLanguage: String,
        attachment: MozillaRemoteSettingsAttachment,
        decompressedHash: String,
        decompressedSize: Int64
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.fileType = fileType
        self.architecture = architecture
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.attachment = attachment
        self.decompressedHash = decompressedHash
        self.decompressedSize = decompressedSize
    }
}

private struct MozillaRemoteSettingsResponse: Codable {
    let data: [MozillaRemoteSettingsModelRecord]
}

/// Dedicated client for Mozilla's Remote Settings `translations-models-v2` collection.
/// Kept separate from `BergamotTranslationProvider` so distribution details never leak into inference.
public final class MozillaRemoteSettingsClient: @unchecked Sendable {
    public static let defaultRecordsURL = URL(
        string: "https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models-v2/records?targetLanguage=en"
    )!
    public static let defaultAttachmentBaseURL = URL(
        string: "https://firefox-settings-attachments.cdn.mozilla.net/"
    )!

    public let recordsURL: URL
    public let attachmentBaseURL: URL
    private let session: URLSession

    /// Preference order for selecting a single architecture per language pair on mobile devices.
    /// `base-memory` balances translation quality and mobile RAM footprint; `tiny` is smallest fallback.
    public static let preferredArchitectures: [String] = ["base-memory", "tiny", "base"]

    public init(
        recordsURL: URL = MozillaRemoteSettingsClient.defaultRecordsURL,
        attachmentBaseURL: URL = MozillaRemoteSettingsClient.defaultAttachmentBaseURL,
        session: URLSession = .shared
    ) {
        self.recordsURL = recordsURL
        self.attachmentBaseURL = attachmentBaseURL
        self.session = session
    }

    /// Fetches and groups English-target model bundles from Mozilla Remote Settings.
    public func fetchEnglishTargetModels() async throws -> [BergamotModelDescriptor] {
        var request = URLRequest(url: recordsURL)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw BrowserTranslationError.cancelled
        } catch {
            throw BrowserTranslationError.networkFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BrowserTranslationError.networkFailed("HTTP \(http.statusCode) while fetching translation model catalog.")
        }

        let decoded: MozillaRemoteSettingsResponse
        do {
            decoded = try JSONDecoder().decode(MozillaRemoteSettingsResponse.self, from: data)
        } catch {
            throw BrowserTranslationError.invalidResponse
        }

        return Self.buildDescriptors(from: decoded.data, attachmentBaseURL: attachmentBaseURL)
    }

    /// Pure grouping/selection helper converting raw Remote Settings records into `BergamotModelDescriptor` bundles.
    /// Handles both shared `vocab` and split `srcvocab` + `trgvocab` records.
    public static func buildDescriptors(
        from records: [MozillaRemoteSettingsModelRecord],
        attachmentBaseURL: URL = defaultAttachmentBaseURL
    ) -> [BergamotModelDescriptor] {
        let englishTargets = records.filter {
            $0.targetLanguage.lowercased() == "en" &&
            $0.sourceLanguage.lowercased() != "en" &&
            ($0.attachment.mimetype == nil || $0.attachment.mimetype == "application/zstd")
        }

        // Group by (sourceLanguage, architecture, version)
        struct GroupKey: Hashable {
            let source: String
            let architecture: String
            let version: String
        }

        var grouped: [GroupKey: [MozillaRemoteSettingsModelRecord]] = [:]
        for record in englishTargets {
            let key = GroupKey(
                source: record.sourceLanguage,
                architecture: (record.architecture ?? "base").lowercased(),
                version: record.version
            )
            grouped[key, default: []].append(record)
        }

        // Build valid complete bundles (must contain model + lex + either shared vocab OR srcvocab+trgvocab)
        var candidatesBySource: [String: [(archRank: Int, version: String, descriptor: BergamotModelDescriptor)]] = [:]

        for (key, groupRecords) in grouped {
            guard let modelRec = groupRecords.first(where: { $0.fileType == "model" }),
                  let lexRec = groupRecords.first(where: { $0.fileType == "lex" }) else {
                continue
            }

            let vocabRecords: [MozillaRemoteSettingsModelRecord]
            if let shared = groupRecords.first(where: { $0.fileType == "vocab" }) {
                vocabRecords = [shared]
            } else if let src = groupRecords.first(where: { $0.fileType == "srcvocab" }),
                      let trg = groupRecords.first(where: { $0.fileType == "trgvocab" }) {
                vocabRecords = [src, trg]
            } else {
                continue
            }

            let makeArtifact = { (rec: MozillaRemoteSettingsModelRecord, role: BergamotArtifactRole) -> BergamotModelArtifact? in
                guard let url = URL(string: rec.attachment.location, relativeTo: attachmentBaseURL)?.absoluteURL else {
                    return nil
                }
                return BergamotModelArtifact(
                    role: role,
                    archiveFileName: rec.attachment.filename,
                    decompressedFileName: rec.name,
                    downloadURL: url,
                    compressedSizeBytes: rec.attachment.size,
                    compressedSHA256: rec.attachment.hash,
                    decompressedSizeBytes: rec.decompressedSize,
                    decompressedSHA256: rec.decompressedHash
                )
            }

            guard let modelArtifact = makeArtifact(modelRec, .model),
                  let lexArtifact = makeArtifact(lexRec, .shortlist) else {
                continue
            }

            var vocabArtifacts: [BergamotModelArtifact] = []
            for vRec in vocabRecords {
                let role: BergamotArtifactRole = (vRec.fileType == "srcvocab") ? .sourceVocab : (vRec.fileType == "trgvocab" ? .targetVocab : .sharedVocab)
                if let art = makeArtifact(vRec, role) {
                    vocabArtifacts.append(art)
                }
            }
            guard vocabArtifacts.count == vocabRecords.count else { continue }

            let allArtifacts = [modelArtifact] + vocabArtifacts + [lexArtifact]
            let displayName = BrowserLanguageDetector.displayName(for: key.source)
            let descriptor = BergamotModelDescriptor(
                sourceLanguage: key.source,
                targetLanguage: "en",
                displayName: displayName,
                architecture: key.architecture,
                version: key.version,
                artifacts: allArtifacts,
                license: "MPL-2.0"
            )

            let rank = preferredArchitectures.firstIndex(of: key.architecture) ?? preferredArchitectures.count
            candidatesBySource[key.source, default: []].append((rank, key.version, descriptor))
        }

        // Select the single best bundle per source language (preferred architecture, then highest version)
        var selected: [BergamotModelDescriptor] = []
        for (_, candidates) in candidatesBySource {
            let best = candidates.sorted { lhs, rhs in
                if lhs.archRank != rhs.archRank {
                    return lhs.archRank < rhs.archRank
                }
                return lhs.version.compare(rhs.version, options: .numeric) == .orderedDescending
            }.first
            if let descriptor = best?.descriptor {
                selected.append(descriptor)
            }
        }

        return selected.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
