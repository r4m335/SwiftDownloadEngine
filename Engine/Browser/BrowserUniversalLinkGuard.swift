import Foundation

/// General, site-agnostic navigation guard that keeps web navigations inside LID Browser
/// instead of letting iOS Universal Links or app-specific custom schemes hand them off
/// to external native apps.
///
/// Covers direct link taps, HTTP 301/302/303/307/308 server redirects (including search-engine
/// bounce redirects), new-tab creations, and custom app URL schemes that map to HTTPS URLs.
public enum BrowserUniversalLinkGuard {

    /// Maps app-specific custom URL schemes that have a web equivalent (e.g. `youtube://`,
    /// `instagram://`, `reddit://`) to their `http`/`https` web URL so the navigation stays
    /// inside LID Browser. Leaves standard web and internal schemes unchanged.
    public static func resolveInAppURL(for url: URL) -> URL {
        guard let scheme = url.scheme?.lowercased(),
              scheme != "http",
              scheme != "https",
              scheme != "about",
              scheme != "data",
              scheme != "blob",
              scheme != "file" else {
            return url
        }

        if let service = BrowserExternalAppResolver.externalAppService(for: url),
           let webScheme = service.webURL.scheme?.lowercased(),
           webScheme == "http" || webScheme == "https" {
            return service.webURL
        }

        return url
    }

    /// Returns `true` when a main-frame `http`/`https` `GET` navigation should be cancelled
    /// and re-issued programmatically via `WKWebView.load(_:)` so iOS Universal Links cannot
    /// hijack the navigation away from LID Browser.
    ///
    /// Uses a one-shot `lastProgrammaticReloadURL` token to prevent reload loops and skips
    /// same-document `#fragment` jumps and non-`GET` requests.
    public static func shouldReloadProgrammatically(
        url: URL,
        currentURL: URL?,
        httpMethod: String?,
        isMainFrame: Bool,
        navigationTypeRawValue: Int,
        hasPendingServerRedirect: Bool,
        lastProgrammaticReloadURL: String?
    ) -> Bool {
        guard isMainFrame,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        let method = (httpMethod ?? "GET").uppercased()
        guard method == "GET" else {
            return false
        }

        if let lastProgrammaticReloadURL, lastProgrammaticReloadURL == url.absoluteString {
            return false
        }

        if let currentURL, isSameDocumentFragmentNavigation(from: currentURL, to: url) {
            return false
        }

        // WKNavigationType.linkActivated == 0
        let isUserActivatedLink = navigationTypeRawValue == 0
        return isUserActivatedLink || hasPendingServerRedirect
    }

    private static func isSameDocumentFragmentNavigation(from currentURL: URL, to targetURL: URL) -> Bool {
        guard targetURL.fragment != nil else { return false }
        guard var current = URLComponents(url: currentURL, resolvingAgainstBaseURL: false),
              var target = URLComponents(url: targetURL, resolvingAgainstBaseURL: false) else {
            return false
        }
        current.fragment = nil
        target.fragment = nil
        return current.scheme?.lowercased() == target.scheme?.lowercased() &&
               current.host?.lowercased() == target.host?.lowercased() &&
               current.port == target.port &&
               current.path == target.path &&
               current.query == target.query
    }
}
