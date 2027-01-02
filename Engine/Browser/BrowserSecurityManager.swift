import Foundation

#if canImport(WebKit)
import WebKit
#endif

// MARK: - 1. Redirect Loop Detection

/// Detects infinite or malicious redirect loops within provisional browser navigations.
@MainActor
public final class BrowserRedirectLoopDetector {
    private var history: [(url: URL, canonicalKey: String, timestamp: Date)] = []
    public let maxHops: Int
    public let timeWindowSeconds: TimeInterval

    public init(maxHops: Int = 10, timeWindowSeconds: TimeInterval = 4.0) {
        self.maxHops = maxHops
        self.timeWindowSeconds = timeWindowSeconds
    }

    /// Normalizes a URL to scheme + host + path + query (ignoring fragment and non-root trailing slash)
    /// so distinct pages on the same domain are not mistaken for the same redirect target.
    private static func canonicalKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.string ?? url.absoluteString.lowercased()
    }

    /// Records a navigation attempt. Returns `(isLoopDetected: Bool, reason: String?)`.
    public func recordNavigation(url: URL) -> (isLoopDetected: Bool, reason: String?) {
        let now = Date()
        let currentKey = Self.canonicalKey(for: url)

        // Prune entries older than the evaluation window
        let cutoff = now.addingTimeInterval(-timeWindowSeconds)
        history.removeAll { $0.timestamp < cutoff }

        // Deduplicate back-to-back reports of the exact same URL within 100ms
        // (e.g. overlapping WebKit provisional/policy callbacks for one redirect hop).
        if let last = history.last, last.canonicalKey == currentKey, now.timeIntervalSince(last.timestamp) < 0.1 {
            return (false, nil)
        }

        history.append((url: url, canonicalKey: currentKey, timestamp: now))

        // Condition A: Ping-pong / cyclical redirect loop to the exact same URL (e.g. A -> B -> A -> B -> A)
        let occurrences = history.filter { $0.canonicalKey == currentKey }.count
        if occurrences >= 3 {
            let host = url.host ?? url.absoluteString
            return (
                true,
                "Cyclical redirect loop detected: '\(host)' repeatedly redirected back to itself. Navigation was stopped."
            )
        }

        // Condition B: Excessive hops in rapid succession
        if history.count >= maxHops {
            let host = url.host ?? url.absoluteString
            return (
                true,
                "Redirect loop detected: The website at '\(host)' redirected \(history.count) times in rapid succession. Navigation was aborted for your safety."
            )
        }

        return (false, nil)
    }

    /// Clears the navigation history on successful user-initiated navigation or committed load.
    public func reset() {
        history.removeAll()
    }
}

// MARK: - 2. Suspicious Download Security Inspector

/// Evaluates downloads for dangerous executable extensions, malicious scripts, and MIME type anomalies.
public enum BrowserDownloadSecurityInspector {

    /// Extensions commonly associated with malware, scripts, or unwanted executable payloads.
    public static let dangerousExtensions: Set<String> = [
        "exe", "scr", "bat", "vbs", "msi", "cmd", "apk",
        "pif", "gadget", "cpl", "wsf", "com", "hta", "jar",
        "reg", "ps1", "sh", "bin", "action", "command"
    ]

    /// Extensions requiring heightened scrutiny when initiated outside user gestures.
    public static let archiveExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "iso", "dmg", "pkg"
    ]

    public struct SecurityWarning: Equatable, Sendable {
        public let filename: String
        public let extensionName: String
        public let riskLevel: RiskLevel
        public let warningMessage: String

        public enum RiskLevel: String, Sendable {
            case high
            case medium
            case low
        }
    }

    /// Evaluates a URL and optional MIME type / suggested filename.
    public static func evaluate(
        url: URL,
        declaredFilename: String? = nil,
        mimeType: String? = nil
    ) -> SecurityWarning? {
        let name = declaredFilename ?? url.lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()

        if dangerousExtensions.contains(ext) {
            return SecurityWarning(
                filename: name,
                extensionName: ext,
                riskLevel: .high,
                warningMessage: "Warning: '\(name)' is an executable file (\(ext.uppercased())). Executable files can harm your device or access personal data. Download only from trusted sources."
            )
        }

        // Check for suspicious MIME type mismatch (e.g. file named photo.jpg but served as application/x-msdownload)
        if let mime = mimeType?.lowercased() {
            let executableMIMEs = [
                "application/x-msdownload",
                "application/x-executable",
                "application/x-sh",
                "application/x-bat",
                "application/vnd.android.package-archive"
            ]
            for badMime in executableMIMEs {
                if mime.contains(badMime) && !dangerousExtensions.contains(ext) {
                    return SecurityWarning(
                        filename: name,
                        extensionName: ext.isEmpty ? "unknown" : ext,
                        riskLevel: .high,
                        warningMessage: "Warning: '\(name)' declared as an image/document but served as an executable program (\(mime))."
                    )
                }
            }
        }

        return nil
    }
}

// MARK: - 3. HTTPS Certificate Error & Session Decision Store

/// Thread-safe session store of user-approved HTTPS certificate overrides.
@MainActor
public final class BrowserCertificateDecisionStore {
    private var allowedHostsForSession: Set<String> = []

    public init() {}

    public func allowHostForSession(_ hostOrURL: String) {
        let domain = BrowserDomainMatcher.normalizeDomain(hostOrURL)
        guard !domain.isEmpty else { return }

        allowedHostsForSession.insert(domain)
    }

    public func isHostAllowedForSession(_ hostOrURL: String) -> Bool {
        let domain = BrowserDomainMatcher.normalizeDomain(hostOrURL)
        guard !domain.isEmpty else { return false }

        return allowedHostsForSession.contains(domain)
    }

    public func revokeHostForSession(_ hostOrURL: String) {
        let domain = BrowserDomainMatcher.normalizeDomain(hostOrURL)
        guard !domain.isEmpty else { return }

        allowedHostsForSession.remove(domain)
    }

    public func clearAllSessionOverrides() {
        allowedHostsForSession.removeAll()
    }
}

// MARK: - 4. Frame-Busting & Anti-Hijack Defense

/// Injects user script defenses to prevent malicious subframes from hijacking `window.top.location`.
public enum BrowserFrameBustingDefense {

    public static let antiHijackScript: String = """
    (function() {
        try {
            var host = (window.location && window.location.hostname ? window.location.hostname : '').toLowerCase();
            // Never interfere with challenges.cloudflare.com or any Cloudflare challenge page/frame
            if (/(^|\\.)cloudflare\\.com$/.test(location.hostname) ||
                location.href.indexOf('__cf_chl') !== -1 ||
                location.pathname.indexOf('/cdn-cgi/') === 0) {
                return;
            }
            // Guard against unauthorized frame-busting lockouts
            if (window.top !== window.self) {
                // Neutralize malicious window.onbeforeunload spam in iframes
                window.onbeforeunload = null;
                Object.defineProperty(window, 'onbeforeunload', {
                    configurable: false,
                    writable: false,
                    value: null
                });
            }
        } catch(e) {}
    })();
    """

    #if canImport(WebKit)
    public static func makeUserScript() -> WKUserScript {
        WKUserScript(
            source: antiHijackScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
    }
    #endif
}

// MARK: - 4b. Media Playback Optimization

/// Ensures video elements configure inline playback and disable remote playback restrictions
/// preventing WebKit on iOS from stalling ManagedMediaSource / MediaSource adaptive video pipelines.
public enum BrowserMediaPlaybackOptimization {

    public static let script: String = """
    (function() {
        "use strict";
        if (/(^|\\.)cloudflare\\.com$/.test(location.hostname) ||
            location.href.indexOf('__cf_chl') !== -1 ||
            location.pathname.indexOf('/cdn-cgi/') === 0) { return; }
        if (window.__lidMediaPlaybackOptimized) return;
        window.__lidMediaPlaybackOptimized = true;

        function applyInlineAttributes(el) {
            if (!el || el.tagName !== "VIDEO") return;
            try {
                if (el.playsInline !== true) el.playsInline = true;
                if (!el.hasAttribute("playsinline")) el.setAttribute("playsinline", "");
                if (!el.hasAttribute("webkit-playsinline")) el.setAttribute("webkit-playsinline", "");
                if (el.disableRemotePlayback !== true) el.disableRemotePlayback = true;
                if (el.getAttribute("x-webkit-airplay") !== "deny") el.setAttribute("x-webkit-airplay", "deny");
            } catch (_) {}
        }

        function scanNode(root) {
            if (!root) return;
            if (root.tagName === "VIDEO") {
                applyInlineAttributes(root);
            }
            if (root.querySelectorAll) {
                var videos = root.querySelectorAll("video");
                for (var i = 0; i < videos.length; i++) {
                    applyInlineAttributes(videos[i]);
                }
            }
        }

        try {
            var origPlay = HTMLMediaElement.prototype.play;
            if (origPlay) {
                HTMLMediaElement.prototype.play = function() {
                    try {
                        if (this.tagName === "VIDEO") {
                            applyInlineAttributes(this);
                        } else if (this.disableRemotePlayback !== true) {
                            this.disableRemotePlayback = true;
                        }
                    } catch (_) {}
                    return origPlay.apply(this, arguments);
                };
            }

            var srcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "src");
            if (srcDesc && srcDesc.set) {
                var prevSet = srcDesc.set;
                var prevGet = srcDesc.get;
                Object.defineProperty(HTMLMediaElement.prototype, "src", {
                    configurable: true,
                    enumerable: srcDesc.enumerable !== false,
                    get: prevGet ? function() { return prevGet.call(this); } : undefined,
                    set: function(val) {
                        try {
                            if (this.tagName === "VIDEO") {
                                applyInlineAttributes(this);
                            } else {
                                this.disableRemotePlayback = true;
                            }
                        } catch (_) {}
                        return prevSet.call(this, val);
                    }
                });
            }

            var startObserver = function() {
                scanNode(document);
                if (typeof MutationObserver === "undefined") return;
                var observer = new MutationObserver(function(mutations) {
                    for (var i = 0; i < mutations.length; i++) {
                        var m = mutations[i];
                        if (m.type === "attributes" && m.target && m.target.tagName === "VIDEO") {
                            applyInlineAttributes(m.target);
                        } else if (m.type === "childList" && m.addedNodes) {
                            for (var j = 0; j < m.addedNodes.length; j++) {
                                scanNode(m.addedNodes[j]);
                            }
                        }
                    }
                });
                var root = document.documentElement || document;
                observer.observe(root, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ["playsinline", "webkit-playsinline", "src"]
                });
            };

            if (document.readyState === "loading") {
                document.addEventListener("DOMContentLoaded", startObserver, { once: true });
            } else {
                startObserver();
            }
        } catch (_) {}
    })();
    """

    #if canImport(WebKit)
    public static func makeUserScript() -> WKUserScript {
        WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
    }
    #endif
}

// MARK: - 5. Security & Permission Prompts

/// Guarantees a WebKit authentication challenge completion handler is invoked **exactly once**.
/// If released without an explicit decision (tab switch, close, navigation, alert dismissal, or
/// deallocated Task), `deinit` safely cancels the challenge instead of crashing WebKit.
public final class BrowserAuthChallengeResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((URLSession.AuthChallengeDisposition, URLCredential?) -> Void)?

    public init(completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        self.handler = completionHandler
    }

    public var isResolved: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler == nil
    }

    @discardableResult
    public func resolve(
        _ disposition: URLSession.AuthChallengeDisposition,
        credential: URLCredential? = nil
    ) -> Bool {
        lock.lock()
        guard let callback = handler else {
            lock.unlock()
            return false
        }
        handler = nil
        lock.unlock()
        callback(disposition, credential)
        return true
    }

    @discardableResult
    public func cancel() -> Bool {
        resolve(.cancelAuthenticationChallenge, credential: nil)
    }

    deinit {
        cancel()
    }
}

public struct BrowserCertificatePrompt: Identifiable, Sendable {
    public let id: UUID
    public let host: String
    public let message: String
    public let onProceed: @MainActor @Sendable () -> Void
    public let onCancel: @MainActor @Sendable () -> Void

    public init(
        id: UUID = UUID(),
        host: String,
        message: String,
        onProceed: @escaping @MainActor @Sendable () -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.host = host
        self.message = message
        self.onProceed = onProceed
        self.onCancel = onCancel
    }
}

public struct BrowserSuspiciousDownloadPrompt: Identifiable, Sendable {
    public let id: UUID
    public let warning: BrowserDownloadSecurityInspector.SecurityWarning
    public let onProceed: @MainActor @Sendable () -> Void
    public let onCancel: @MainActor @Sendable () -> Void

    public init(
        id: UUID = UUID(),
        warning: BrowserDownloadSecurityInspector.SecurityWarning,
        onProceed: @escaping @MainActor @Sendable () -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.warning = warning
        self.onProceed = onProceed
        self.onCancel = onCancel
    }
}

public struct BrowserPermissionPrompt: Identifiable, Sendable {
    public let id: UUID
    public let type: BrowserPermissionType
    public let host: String
    public let onDecision: @MainActor @Sendable (BrowserPermissionDecisionResult) -> Void

    public init(
        id: UUID = UUID(),
        type: BrowserPermissionType,
        host: String,
        onDecision: @escaping @MainActor @Sendable (BrowserPermissionDecisionResult) -> Void
    ) {
        self.id = id
        self.type = type
        self.host = host
        self.onDecision = onDecision
    }
}
