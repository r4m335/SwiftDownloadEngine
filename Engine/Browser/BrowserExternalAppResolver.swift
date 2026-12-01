import Foundation
#if canImport(WebKit)
import WebKit
#endif

/// Pure URL-scheme and host classifier for external app handoff prompts.
public enum BrowserExternalAppResolver {
    #if canImport(WebKit)
    public static func externalAppPrompt(
        for url: URL,
        navigationAction: WKNavigationAction,
        currentURL: URL?,
        isExplicitlyAllowed: Bool
    ) -> BrowserExternalAppLink? {
        if isExplicitlyAllowed {
            return nil
        }

        guard let (serviceName, webURL) = externalAppService(for: url) else {
            return nil
        }

        // Check if user is ALREADY navigating inside this same web service in the current tab
        // (e.g. they are already browsing on m.youtube.com and clicking another video on youtube.com)
        if let currentURL = currentURL,
           let (currentService, _) = externalAppService(for: currentURL),
           currentService == serviceName {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                // Keep browsing seamlessly inside the web service without prompt interruption
                return nil
            }
        }

        return BrowserExternalAppLink(url: url, webURL: webURL, serviceName: serviceName)
    }
    #endif

    public static func externalAppService(for url: URL) -> (serviceName: String, webURL: URL)? {
        let scheme = url.scheme?.lowercased() ?? ""

        // 1. Custom app schemes (e.g. youtube://, vnd.youtube:, twitter://, etc.)
        if scheme == "youtube" || scheme == "vnd.youtube" {
            let webURL = convertCustomSchemeToWebURL(url, service: "YouTube") ?? URL(string: "https://www.youtube.com")!
            return ("YouTube", webURL)
        }
        if scheme == "twitter" || scheme == "x" {
            let webURL = convertCustomSchemeToWebURL(url, service: "X") ?? URL(string: "https://x.com")!
            return ("X", webURL)
        }
        if scheme == "instagram" {
            let webURL = convertCustomSchemeToWebURL(url, service: "Instagram") ?? URL(string: "https://www.instagram.com")!
            return ("Instagram", webURL)
        }
        if scheme == "reddit" {
            let webURL = convertCustomSchemeToWebURL(url, service: "Reddit") ?? URL(string: "https://www.reddit.com")!
            return ("Reddit", webURL)
        }
        if scheme == "spotify" {
            let webURL = convertCustomSchemeToWebURL(url, service: "Spotify") ?? URL(string: "https://open.spotify.com")!
            return ("Spotify", webURL)
        }
        if scheme == "whatsapp" {
            let webURL = convertCustomSchemeToWebURL(url, service: "WhatsApp") ?? URL(string: "https://web.whatsapp.com")!
            return ("WhatsApp", webURL)
        }
        if scheme == "tg" {
            let webURL = convertCustomSchemeToWebURL(url, service: "Telegram") ?? URL(string: "https://t.me")!
            return ("Telegram", webURL)
        }
        if scheme == "discord" {
            let webURL = convertCustomSchemeToWebURL(url, service: "Discord") ?? URL(string: "https://discord.com")!
            return ("Discord", webURL)
        }
        if scheme == "itms-apps" || scheme == "itms-appss" || scheme == "itms" {
            return ("App Store", url)
        }

        // 2. HTTP/HTTPS Universal Links
        guard scheme == "http" || scheme == "https", let rawHost = url.host?.lowercased() else {
            return nil
        }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost

        // YouTube
        if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" {
            var webURL = url
            if host == "youtu.be" {
                let videoID = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !videoID.isEmpty {
                    webURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") ?? url
                }
            }
            return ("YouTube", webURL)
        }
        // Twitter / X
        if host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") || host == "t.co" {
            return ("X", url)
        }
        // Instagram
        if host == "instagram.com" || host.hasSuffix(".instagram.com") {
            return ("Instagram", url)
        }
        // Reddit
        if host == "reddit.com" || host.hasSuffix(".reddit.com") || host == "redd.it" {
            return ("Reddit", url)
        }
        // TikTok
        if host == "tiktok.com" || host.hasSuffix(".tiktok.com") {
            return ("TikTok", url)
        }
        // Spotify
        if host == "spotify.com" || host.hasSuffix(".spotify.com") {
            return ("Spotify", url)
        }
        // Telegram
        if host == "t.me" || host == "telegram.me" {
            return ("Telegram", url)
        }
        // WhatsApp
        if host == "wa.me" || host == "api.whatsapp.com" || host == "chat.whatsapp.com" {
            return ("WhatsApp", url)
        }
        // Discord
        if host == "discord.com" || host.hasSuffix(".discord.com") || host == "discord.gg" {
            return ("Discord", url)
        }
        // Netflix
        if host == "netflix.com" || host.hasSuffix(".netflix.com") {
            return ("Netflix", url)
        }
        // Facebook
        if host == "facebook.com" || host.hasSuffix(".facebook.com") || host == "fb.watch" {
            return ("Facebook", url)
        }
        // App Store
        if host == "apps.apple.com" || host == "itunes.apple.com" {
            return ("App Store", url)
        }

        return nil
    }

    private static func convertCustomSchemeToWebURL(_ url: URL, service: String) -> URL? {
        let scheme = url.scheme?.lowercased() ?? ""
        let absolute = url.absoluteString

        if scheme == "youtube" || scheme == "vnd.youtube" {
            if absolute.contains("watch?") {
                if let query = url.query {
                    return URL(string: "https://www.youtube.com/watch?\(query)")
                }
            }
            let raw = absolute.replacingOccurrences(of: "vnd.youtube://", with: "")
                              .replacingOccurrences(of: "vnd.youtube:", with: "")
                              .replacingOccurrences(of: "youtube://", with: "")
            let videoID = raw.components(separatedBy: "?").first?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
            if !videoID.isEmpty && !videoID.contains(".") {
                return URL(string: "https://www.youtube.com/watch?v=\(videoID)")
            }
            return URL(string: "https://www.youtube.com")
        }

        if scheme == "twitter" || scheme == "x" {
            if let host = url.host {
                return URL(string: "https://x.com/\(host)\(url.path)")
            }
            return URL(string: "https://x.com")
        }

        if scheme == "instagram" {
            if let host = url.host {
                return URL(string: "https://www.instagram.com/\(host)\(url.path)")
            }
            return URL(string: "https://www.instagram.com")
        }

        if scheme == "reddit" {
            return URL(string: "https://www.reddit.com\(url.path)")
        }

        return URL(string: "https://\(url.host ?? "")\(url.path)")
    }

    private static func externalAppService(for host: String) -> String? {
        if let dummyURL = URL(string: "https://\(host)") {
            return externalAppService(for: dummyURL)?.serviceName
        }
        return nil
    }

    private static func normalizedHost(_ host: String?) -> String {
        guard let host else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
