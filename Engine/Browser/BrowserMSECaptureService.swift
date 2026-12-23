#if !APP_STORE
import Foundation

#if canImport(WebKit)
import WebKit
#endif


public struct BrowserMSECaptureMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case metadata
        case chunk
        case complete
        case failure
        case cancel
    }

    public let kind: Kind
    public let captureID: String
    public let documentID: String?
    public let mediaSourceURL: String?
    public let mimeTypes: [String]?
    public let isPotentiallyProtected: Bool?
    public let chunkIndex: Int?
    public let offset: Int64?
    public let trackIndex: Int?
    public let segmentIndex: Int?
    public let base64: String?
    public let sha256: String?
    public let isSegmentEnd: Bool?
    public let timestampOffset: Double?
    public let appendTimestamp: Double?
    public let reason: String?

    public init(
        kind: Kind,
        captureID: String,
        documentID: String? = nil,
        mediaSourceURL: String? = nil,
        mimeTypes: [String]? = nil,
        isPotentiallyProtected: Bool? = nil,
        chunkIndex: Int? = nil,
        offset: Int64? = nil,
        trackIndex: Int? = nil,
        segmentIndex: Int? = nil,
        base64: String? = nil,
        sha256: String? = nil,
        isSegmentEnd: Bool? = nil,
        timestampOffset: Double? = nil,
        appendTimestamp: Double? = nil,
        reason: String? = nil
    ) {
        self.kind = kind
        self.captureID = captureID
        self.documentID = documentID
        self.mediaSourceURL = mediaSourceURL
        self.mimeTypes = mimeTypes
        self.isPotentiallyProtected = isPotentiallyProtected
        self.chunkIndex = chunkIndex
        self.offset = offset
        self.trackIndex = trackIndex
        self.segmentIndex = segmentIndex
        self.base64 = base64
        self.sha256 = sha256
        self.isSegmentEnd = isSegmentEnd
        self.timestampOffset = timestampOffset
        self.appendTimestamp = appendTimestamp
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case kind, type, captureID, documentID, mediaSourceURL, mimeTypes
        case isPotentiallyProtected, chunkIndex, offset, trackIndex, segmentIndex
        case base64, sha256, isSegmentEnd, timestampOffset, appendTimestamp, reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decoded = try container.decodeIfPresent(Kind.self, forKey: .kind) {
            kind = decoded
        } else {
            kind = try container.decode(Kind.self, forKey: .type)
        }
        captureID = try container.decode(String.self, forKey: .captureID)
        documentID = try container.decodeIfPresent(String.self, forKey: .documentID)
        mediaSourceURL = try container.decodeIfPresent(String.self, forKey: .mediaSourceURL)
        mimeTypes = try container.decodeIfPresent([String].self, forKey: .mimeTypes)
        isPotentiallyProtected = try container.decodeIfPresent(Bool.self, forKey: .isPotentiallyProtected)
        chunkIndex = try container.decodeIfPresent(Int.self, forKey: .chunkIndex)
        offset = try container.decodeIfPresent(Int64.self, forKey: .offset)
        trackIndex = try container.decodeIfPresent(Int.self, forKey: .trackIndex)
        segmentIndex = try container.decodeIfPresent(Int.self, forKey: .segmentIndex)
        base64 = try container.decodeIfPresent(String.self, forKey: .base64)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        isSegmentEnd = try container.decodeIfPresent(Bool.self, forKey: .isSegmentEnd)
        timestampOffset = try container.decodeIfPresent(Double.self, forKey: .timestampOffset)
        appendTimestamp = try container.decodeIfPresent(Double.self, forKey: .appendTimestamp)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(captureID, forKey: .captureID)
        try container.encodeIfPresent(documentID, forKey: .documentID)
        try container.encodeIfPresent(mediaSourceURL, forKey: .mediaSourceURL)
        try container.encodeIfPresent(mimeTypes, forKey: .mimeTypes)
        try container.encodeIfPresent(isPotentiallyProtected, forKey: .isPotentiallyProtected)
        try container.encodeIfPresent(chunkIndex, forKey: .chunkIndex)
        try container.encodeIfPresent(offset, forKey: .offset)
        try container.encodeIfPresent(trackIndex, forKey: .trackIndex)
        try container.encodeIfPresent(segmentIndex, forKey: .segmentIndex)
        try container.encodeIfPresent(base64, forKey: .base64)
        try container.encodeIfPresent(sha256, forKey: .sha256)
        try container.encodeIfPresent(isSegmentEnd, forKey: .isSegmentEnd)
        try container.encodeIfPresent(timestampOffset, forKey: .timestampOffset)
        try container.encodeIfPresent(appendTimestamp, forKey: .appendTimestamp)
        try container.encodeIfPresent(reason, forKey: .reason)
    }
}

public struct BrowserMSECaptureAck: Sendable, Equatable {
    public let captureID: String
    public let accepted: Bool
    public let snapshot: BrowserMSECaptureSnapshot?
    public let error: BrowserMSECaptureError?

    public init(
        captureID: String,
        accepted: Bool,
        snapshot: BrowserMSECaptureSnapshot? = nil,
        error: BrowserMSECaptureError? = nil
    ) {
        self.captureID = captureID
        self.accepted = accepted
        self.snapshot = snapshot
        self.error = error
    }
}

public actor BrowserMSECaptureReceiver {
    private let writer: BrowserMSECaptureWriter
    private var authorizedCaptureIDs: Set<String> = []
    private var expectedDocumentIDs: [String: String] = [:]

    public init(writer: BrowserMSECaptureWriter) {
        self.writer = writer
    }

    public func register(captureID: String, documentID: String?) {
        authorizedCaptureIDs.insert(captureID)
        if let documentID, !documentID.isEmpty {
            expectedDocumentIDs[captureID] = documentID
        } else {
            expectedDocumentIDs.removeValue(forKey: captureID)
        }
    }

    public func cancel(captureID: String) async {
        authorizedCaptureIDs.remove(captureID)
        expectedDocumentIDs.removeValue(forKey: captureID)
        await writer.cancel(captureID: captureID)
    }

    public nonisolated func receive(payload: Any) async -> BrowserMSECaptureAck {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = tryLogged({ try JSONSerialization.data(withJSONObject: payload) }) else {
            return BrowserMSECaptureAck(
                captureID: "",
                accepted: false,
                error: .fileOperationFailed
            )
        }
        return await receive(data: data)
    }

    public func receive(data: Data) async -> BrowserMSECaptureAck {
        var captureID = ""
        do {
            guard let message = tryLogged({ try JSONDecoder().decode(BrowserMSECaptureMessage.self, from: data) }) else {
                throw BrowserMSECaptureError.fileOperationFailed
            }
            captureID = message.captureID
            guard authorizedCaptureIDs.contains(message.captureID) else {
                throw BrowserMSECaptureError.captureNotAuthorized
            }
            if let expectedDocumentID = expectedDocumentIDs[message.captureID],
               message.documentID != expectedDocumentID {
                throw BrowserMSECaptureError.documentMismatch
            }

            switch message.kind {
            case .metadata:
                guard let mediaSourceURL = message.mediaSourceURL,
                      let mimeTypes = message.mimeTypes else {
                    throw BrowserMSECaptureError.unsupportedSession
                }
                let metadata = BrowserMSECaptureMetadata(
                    captureID: message.captureID,
                    mediaSourceURL: mediaSourceURL,
                    documentID: message.documentID,
                    mimeTypes: mimeTypes,
                    isPotentiallyProtected: message.isPotentiallyProtected == true
                )
                let snapshot = try await writer.begin(metadata: metadata)
                return BrowserMSECaptureAck(captureID: message.captureID, accepted: true, snapshot: snapshot)
            case .chunk:
                guard let index = message.chunkIndex,
                      let offset = message.offset,
                      let trackIndex = message.trackIndex,
                      let segmentIndex = message.segmentIndex,
                      let base64 = message.base64,
                      let checksum = message.sha256,
                      let data = Data(base64Encoded: base64) else {
                    throw BrowserMSECaptureError.fileOperationFailed
                }
                let snapshot = try await writer.appendChunk(
                    captureID: message.captureID,
                    chunkIndex: index,
                    offset: offset,
                    trackIndex: trackIndex,
                    segmentIndex: segmentIndex,
                    data: data,
                    sha256: checksum,
                    isSegmentEnd: message.isSegmentEnd == true,
                    timestampOffset: message.timestampOffset,
                    appendTimestamp: message.appendTimestamp
                )
                return BrowserMSECaptureAck(captureID: message.captureID, accepted: true, snapshot: snapshot)
            case .complete:
                let snapshot = try await writer.complete(captureID: message.captureID)
                authorizedCaptureIDs.remove(message.captureID)
                expectedDocumentIDs.removeValue(forKey: message.captureID)
                return BrowserMSECaptureAck(captureID: message.captureID, accepted: true, snapshot: snapshot)
            case .failure, .cancel:
                authorizedCaptureIDs.remove(message.captureID)
                expectedDocumentIDs.removeValue(forKey: message.captureID)
                await writer.cancel(captureID: message.captureID)
                return BrowserMSECaptureAck(captureID: message.captureID, accepted: true)
            }
        } catch let error as BrowserMSECaptureError {
            if !captureID.isEmpty {
                authorizedCaptureIDs.remove(captureID)
                expectedDocumentIDs.removeValue(forKey: captureID)
                await writer.cancel(captureID: captureID)
            }
            return BrowserMSECaptureAck(captureID: captureID, accepted: false, error: error)
        } catch {
            if !captureID.isEmpty {
                expectedDocumentIDs.removeValue(forKey: captureID)
                await writer.cancel(captureID: captureID)
            }
            return BrowserMSECaptureAck(captureID: captureID, accepted: false, error: .fileOperationFailed)
        }
    }

    public func handleWebContentProcessTermination(captureID: String? = nil) async -> [BrowserMSECaptureRecoveryRecord] {
        if let captureID {
            authorizedCaptureIDs.remove(captureID)
            expectedDocumentIDs.removeValue(forKey: captureID)
        } else {
            authorizedCaptureIDs.removeAll()
            expectedDocumentIDs.removeAll()
        }
        return await writer.handleWebContentProcessTermination(captureID: captureID)
    }

    public func recoverIncompleteCaptures() async -> [BrowserMSECaptureRecoveryRecord] {
        await writer.recoverIncompleteCaptures()
    }

    public func loadRecoveryRecord(for captureID: String) async -> BrowserMSECaptureRecoveryRecord? {
        await writer.loadRecoveryRecord(for: captureID)
    }

    public func finalizeInterruptedCapture(captureID: String) async throws -> BrowserMSECaptureSnapshot {
        try await writer.finalizeInterruptedCapture(captureID: captureID)
    }

    public func discardInterruptedCapture(captureID: String) async {
        authorizedCaptureIDs.remove(captureID)
        expectedDocumentIDs.removeValue(forKey: captureID)
        await writer.discardInterruptedCapture(captureID: captureID)
    }
}

public actor BrowserMSECaptureService {
    public nonisolated let receiver: BrowserMSECaptureReceiver

    public init(
        destinationDirectoryURL: URL,
        limits: BrowserMSECaptureLimits = .default
    ) {
        let writer = BrowserMSECaptureWriter(
            destinationDirectoryURL: destinationDirectoryURL,
            limits: limits
        )
        self.receiver = BrowserMSECaptureReceiver(writer: writer)
    }

    public func register(captureID: String, documentID: String?) async {
        await receiver.register(captureID: captureID, documentID: documentID)
    }

    public func cancel(captureID: String) async {
        await receiver.cancel(captureID: captureID)
    }

    public func handleWebContentProcessTermination(captureID: String? = nil) async -> [BrowserMSECaptureRecoveryRecord] {
        await receiver.handleWebContentProcessTermination(captureID: captureID)
    }

    public func recoverIncompleteCaptures() async -> [BrowserMSECaptureRecoveryRecord] {
        await receiver.recoverIncompleteCaptures()
    }

    public func loadRecoveryRecord(for captureID: String) async -> BrowserMSECaptureRecoveryRecord? {
        await receiver.loadRecoveryRecord(for: captureID)
    }

    public func finalizeInterruptedCapture(captureID: String) async throws -> BrowserMSECaptureSnapshot {
        try await receiver.finalizeInterruptedCapture(captureID: captureID)
    }

    public func discardInterruptedCapture(captureID: String) async {
        await receiver.discardInterruptedCapture(captureID: captureID)
    }

    public func receive(data: Data) async -> BrowserMSECaptureAck {
        await receiver.receive(data: data)
    }

    public nonisolated func receive(payload: Any) async -> BrowserMSECaptureAck {
        await receiver.receive(payload: payload)
    }
}

#if canImport(WebKit)
@MainActor
public final class BrowserMSECaptureWebKitHandler: NSObject, WKScriptMessageHandler {
    public let receiver: BrowserMSECaptureReceiver
    public var acknowledgementHandler: ((BrowserMSECaptureAck) -> Void)?

    public init(receiver: BrowserMSECaptureReceiver) {
        self.receiver = receiver
        super.init()
    }

    public func install(on configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: BrowserMSECaptureBridge.script,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        configuration.userContentController.add(self, name: BrowserMSECaptureBridge.messageName)
    }

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == BrowserMSECaptureBridge.messageName,
              let data = tryLogged({ try JSONSerialization.data(withJSONObject: message.body) }) else {
            return
        }
        let receiver = self.receiver
        let webView = message.webView
        Task { @MainActor [weak webView] in
            let acknowledgement = await receiver.receive(data: data)
            self.acknowledgementHandler?(acknowledgement)
            guard let webView,
                  !acknowledgement.captureID.isEmpty else { return }
            do {
                _ = try await webView.evaluateJavaScript(
                BrowserMSECaptureBridge.acknowledgeCommand(
                    captureID: acknowledgement.captureID,
                    accepted: acknowledgement.accepted
                )
            )
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[BrowserMSECaptureService.swift] \(error.localizedDescription)")
            }
        }
    }
}
#endif

// MARK: - Legacy Compatibility Typealiases
public typealias BrowserMSECapturePrototypeError = BrowserMSECaptureError
public typealias BrowserMSECapturePrototypeWriter = BrowserMSECaptureWriter
public typealias BrowserMSECapturePrototypeMessage = BrowserMSECaptureMessage
public typealias BrowserMSECapturePrototypeAck = BrowserMSECaptureAck
public typealias BrowserMSECapturePrototypeReceiver = BrowserMSECaptureReceiver
public typealias BrowserMSECapturePrototypeWebKitHandler = BrowserMSECaptureWebKitHandler
public typealias BrowserMSECapturePrototypeBridge = BrowserMSECaptureBridge
#endif
