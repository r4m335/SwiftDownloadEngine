#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let appGroupIdentifier = "group.com.r4m335.SwiftDownloadEngine"
    private static let pendingPayloadsDefaultsKey = "SwiftDownloadEngine.ShareExtension.PendingPayloads"
    private static let customURLScheme = "swiftdownloadengine"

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

        extractFirstSupportedURL(from: items) { [weak self] url, title in
            DispatchQueue.main.async {
                guard let self else { return }
                if let url {
                    self.persistPendingPayload(url: url, title: title)
                    if let handoffURL = self.makeHandoffURL(for: url) {
                        self.openHostApp(url: handoffURL)
                    }
                }
                self.finishExtension()
            }
        }
    }

    private func extractFirstSupportedURL(
        from items: [NSExtensionItem],
        completion: @escaping (URL?, String?) -> Void
    ) {
        for item in items {
            let pageTitle = item.attributedTitle?.string ?? item.attributedContentText?.string
            guard let providers = item.attachments else { continue }

            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { result, _ in
                        if let url = result as? URL, self.isSupportedURL(url) {
                            completion(url, pageTitle)
                            return
                        }
                        if let data = result as? Data,
                           let raw = String(data: data, encoding: .utf8),
                           let url = self.firstSupportedURL(in: raw) {
                            completion(url, pageTitle)
                            return
                        }
                        completion(nil, nil)
                    }
                    return
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { result, _ in
                        if let text = result as? String,
                           let url = self.firstSupportedURL(in: text) {
                            completion(url, pageTitle)
                            return
                        }
                        completion(nil, nil)
                    }
                    return
                }
            }
        }
        completion(nil, nil)
    }

    private func isSupportedURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "http" || scheme == "https" || scheme == "magnet"
    }

    private func firstSupportedURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("magnet:?"), let url = URL(string: trimmed) {
            return url
        }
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

    private func makeHandoffURL(for targetURL: URL) -> URL? {
        let scheme = targetURL.scheme?.lowercased() ?? ""
        var components = URLComponents()
        components.scheme = Self.customURLScheme
        if scheme == "magnet" {
            components.host = "magnet"
            components.queryItems = [URLQueryItem(name: "uri", value: targetURL.absoluteString)]
        } else if scheme == "http" || scheme == "https" {
            components.host = "download"
            components.queryItems = [URLQueryItem(name: "url", value: targetURL.absoluteString)]
        } else {
            return nil
        }
        return components.url
    }

    private func persistPendingPayload(url: URL, title: String?) {
        struct Payload: Codable {
            let id: String
            let urlString: String
            let title: String?
            let createdAt: Date
        }
        let defaults = UserDefaults(suiteName: Self.appGroupIdentifier) ?? .standard
        var existing: [Payload] = []
        if let data = defaults.data(forKey: Self.pendingPayloadsDefaultsKey),
           let decoded = try? JSONDecoder().decode([Payload].self, from: data) {
            existing = decoded
        }
        existing.append(Payload(id: UUID().uuidString, urlString: url.absoluteString, title: title, createdAt: Date()))
        if let encoded = try? JSONEncoder().encode(existing) {
            defaults.set(encoded, forKey: Self.pendingPayloadsDefaultsKey)
        }
    }

    @discardableResult
    private func openHostApp(url: URL) -> Bool {
        var responder: UIResponder? = self
        let selector = sel_registerName("openURL:")
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func finishExtension() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
#endif
