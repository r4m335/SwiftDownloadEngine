import Foundation

/// Provides standardized browser User-Agent strings for WebKit sessions.
///
/// Ensures the in-app browser presents consistent, standard Safari identification
/// so that verification systems (such as Cloudflare Turnstile and challenge services)
/// recognize a legitimate WebKit browser environment rather than an unidentified
/// or restricted embedded client.
public struct BrowserUserAgentHelper: Sendable {

    private static let fallbackSafariMajorMinor = (underscore: "18_0", dot: "18.0")

    /// Dynamic desktop Safari User-Agent derived from the host operating system version.
    public static var desktopSafariUserAgent: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(os.majorVersion).\(os.minorVersion)"
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(versionString) Safari/605.1.15"
    }

    /// Dynamic mobile Safari User-Agent derived from the host iOS version when running on iOS.
    public static var mobileSafariUserAgent: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let osString = "\(os.majorVersion)_\(os.minorVersion)"
        let versionString = "\(os.majorVersion).\(os.minorVersion)"
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(osString) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(versionString) Mobile/15E148 Safari/604.1"
        #else
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(fallbackSafariMajorMinor.underscore) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(fallbackSafariMajorMinor.dot) Mobile/15E148 Safari/604.1"
        #endif
    }

    /// Standard Safari `applicationNameForUserAgent` suffix derived from the host OS version.
    /// Letting WebKit append this to its native base UA preserves the real device/platform token
    /// (`iPhone`, `iPad`, or `Macintosh` under `preferredContentMode = .desktop`) while exposing
    /// standard `Version/` and `Safari/` tokens to challenge scripts such as Cloudflare Turnstile.
    public static var safariApplicationNameForUserAgent: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(os.majorVersion).\(os.minorVersion)"
        #if os(iOS)
        return "Version/\(versionString) Safari/604.1"
        #else
        return "Version/\(versionString) Safari/605.1.15"
        #endif
    }

    /// Standard Safari User-Agent matching the host platform and operating system version.
    public static var standardSafariUserAgent: String {
        #if os(iOS)
        return mobileSafariUserAgent
        #elseif os(macOS)
        return desktopSafariUserAgent
        #else
        return mobileSafariUserAgent
        #endif
    }

    /// Verifies whether a given User-Agent string is a standard Safari identification
    /// (requires `Mozilla/5.0`, `AppleWebKit/`, `Version/`, `Safari/`, and excludes
    /// non-Safari browser tokens such as Chrome, Edge, Firefox iOS, Opera, or WebView `wv`).
    public static func isStandardSafariUserAgent(_ ua: String) -> Bool {
        let lower = ua.lowercased()
        guard lower.hasPrefix("mozilla/5.0 ("),
              lower.contains("applewebkit/"),
              lower.contains("version/"),
              lower.contains("safari/") else {
            return false
        }
        let nonSafariTokens = ["chrome/", "crios/", "edg/", "edgios/", "fxios/", "opr/", "opera/", "ucbrowser/", "; wv)"]
        return !nonSafariTokens.contains(where: { lower.contains($0) })
    }
}
