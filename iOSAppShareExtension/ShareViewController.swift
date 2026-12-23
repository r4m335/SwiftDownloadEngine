#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let appGroupIdentifier = "group.com.r4m335.SwiftDownloadEngine"
    private static let queueDirectoryName = "SharedInbox"
    private static let pdfInboxDirectoryName = "SharedPDFInbox"
    private static let queueFileName = "ShareExtensionQueue.json"

    private enum PayloadKind: String, Codable {
        case url
        case pdf
    }

    private struct QueuePayload: Codable {
        let id: String
        let kind: PayloadKind
        let urlString: String
        let title: String?
        let createdAt: Date
    }

    private var didStartHandling = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStartHandling else { return }
        didStartHandling = true
        handleSharedItems()
    }

    private func handleSharedItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finishExtension()
            return
        }

        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ) else {
            failExtension(message: "Shared App Group container is unavailable.")
            return
        }

        extractFirstSupportedAttachment(from: items, containerURL: containerURL) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let payload):
                    do {
                        try self.enqueuePendingPayload(payload, containerURL: containerURL)
                        self.finishExtension()
                    } catch {
                        self.failExtension(message: error.localizedDescription)
                    }
                case .failure(let error):
                    self.failExtension(message: error.localizedDescription)
                }
            }
        }
    }

    private func extractFirstSupportedAttachment(
        from items: [NSExtensionItem],
        containerURL: URL,
        completion: @escaping (Result<QueuePayload, Error>) -> Void
    ) {
        for item in items {
            let pageTitle = item.attributedTitle?.string ?? item.attributedContentText?.string
            guard let providers = item.attachments else { continue }

            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                    provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { tempURL, error in
                        if let error {
                            completion(.failure(error))
                            return
                        }
                        guard let tempURL else {
                            completion(.failure(Self.makeError("No PDF file was provided.")))
                            return
                        }
                        do {
                            let copiedURL = try self.copyPDFToSharedInbox(from: tempURL, containerURL: containerURL)
                            let payload = QueuePayload(
                                id: UUID().uuidString,
                                kind: .pdf,
                                urlString: copiedURL.absoluteString,
                                title: pageTitle ?? tempURL.lastPathComponent,
                                createdAt: Date()
                            )
                            completion(.success(payload))
                        } catch {
                            completion(.failure(error))
                        }
                    }
                    return
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { result, error in
                        if let error {
                            completion(.failure(error))
                            return
                        }
                        let resolvedURL: URL?
                        if let url = result as? URL, self.isSupportedURL(url) {
                            resolvedURL = url
                        } else if let data = result as? Data,
                                  let raw = String(data: data, encoding: .utf8),
                                  let url = self.firstSupportedURL(in: raw) {
                            resolvedURL = url
                        } else {
                            resolvedURL = nil
                        }
                        guard let url = resolvedURL else {
                            completion(.failure(Self.makeError("Unsupported shared URL.")))
                            return
                        }
                        let payload = QueuePayload(
                            id: UUID().uuidString,
                            kind: .url,
                            urlString: url.absoluteString,
                            title: pageTitle,
                            createdAt: Date()
                        )
                        completion(.success(payload))
                    }
                    return
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { result, error in
                        if let error {
                            completion(.failure(error))
                            return
                        }
                        guard let text = result as? String,
                              let url = self.firstSupportedURL(in: text) else {
                            completion(.failure(Self.makeError("No supported HTTP or HTTPS URL found in shared text.")))
                            return
                        }
                        let payload = QueuePayload(
                            id: UUID().uuidString,
                            kind: .url,
                            urlString: url.absoluteString,
                            title: pageTitle,
                            createdAt: Date()
                        )
                        completion(.success(payload))
                    }
                    return
                }
            }
        }
        completion(.failure(Self.makeError("No supported attachment was found.")))
    }

    private func copyPDFToSharedInbox(from sourceURL: URL, containerURL: URL) throws -> URL {
        let fm = FileManager.default
        let inbox = containerURL.appendingPathComponent(Self.pdfInboxDirectoryName, isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)

        let rawName = sourceURL.lastPathComponent.isEmpty ? "SharedDocument.pdf" : sourceURL.lastPathComponent
        let safeName = rawName.replacingOccurrences(of: "/", with: "_")
        let target = inbox.appendingPathComponent("\(UUID().uuidString)-\(safeName)")

        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }
        if fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
        try fm.copyItem(at: sourceURL, to: target)
        return target
    }

    private func isSupportedURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "http" || scheme == "https"
    }

    private func firstSupportedURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = detector.firstMatch(in: trimmed, options: [], range: range),
               let url = match.url,
               isSupportedURL(url) {
                return url
            }
        }
        if let url = URL(string: trimmed), isSupportedURL(url) {
            return url
        }
        return nil
    }

    private func enqueuePendingPayload(_ payload: QueuePayload, containerURL: URL) throws {
        let fm = FileManager.default
        let queueDir = containerURL.appendingPathComponent(Self.queueDirectoryName, isDirectory: true)
        try fm.createDirectory(at: queueDir, withIntermediateDirectories: true)
        let queueFile = queueDir.appendingPathComponent(Self.queueFileName)

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: queueFile, options: .forMerging, error: &coordinationError) { url in
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601

                var existing: [QueuePayload] = []
                if let data = try? Data(contentsOf: url),
                   let decoded = try? decoder.decode([QueuePayload].self, from: data) {
                    existing = decoded
                }

                let isDuplicate = existing.contains {
                    $0.kind == payload.kind &&
                    $0.urlString.caseInsensitiveCompare(payload.urlString) == .orderedSame
                }
                guard !isDuplicate else { return }

                existing.append(payload)
                let encoded = try encoder.encode(existing)
                try encoded.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private func finishExtension() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func failExtension(message: String) {
        extensionContext?.cancelRequest(withError: Self.makeError(message))
    }

    private static func makeError(_ message: String) -> NSError {
        NSError(
            domain: "com.r4m335.SwiftDownloadEngine.ShareExtension",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
#endif
