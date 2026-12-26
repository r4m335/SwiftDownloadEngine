import Foundation

/// Evaluates local/private-network destinations and provides navigation-warning
/// and webpage-initiated private-network request protections without blocking
/// legitimate user-approved local NAS, router, or media server access.
public enum BrowserLocalNetworkGuard {
    public static let userScriptID = "lid.localNetworkFetchGuard"

    /// Returns `true` when `rawHost` refers to a loopback, link-local, mDNS `.local`,
    /// or RFC 1918 / RFC 4193 private-network address.
    public static func isLocalNetworkHost(_ rawHost: String) -> Bool {
        var host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Strip IPv6 brackets and zone identifier (e.g., [fe80::1%en0] -> fe80::1)
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }

        if let octets = parseIPv4(host) {
            let a = octets[0]
            let b = octets[1]
            // 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8
            if a == 0 || a == 10 || a == 127 { return true }
            // 169.254.0.0/16 (link-local)
            if a == 169 && b == 254 { return true }
            // 172.16.0.0/12
            if a == 172 && (16...31).contains(b) { return true }
            // 192.168.0.0/16
            if a == 192 && b == 168 { return true }
            return false
        }

        if host.contains(":") {
            if host == "::1" || host == "::" || host == "0:0:0:0:0:0:0:1" {
                return true
            }
            // IPv4-mapped IPv6 (e.g. ::ffff:192.168.1.1)
            if host.hasPrefix("::ffff:") {
                let mapped = String(host.dropFirst("::ffff:".count))
                return isLocalNetworkHost(mapped)
            }
            // Unique Local Address (fc00::/7 -> fc.. / fd..)
            if host.hasPrefix("fc") || host.hasPrefix("fd") {
                return true
            }
            // Link-Local (fe80::/10 -> fe8. / fe9. / fea. / feb.)
            if host.hasPrefix("fe8") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb") {
                return true
            }
        }

        return false
    }

    public static func isLocalNetworkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss",
              let host = url.host else {
            return false
        }
        return isLocalNetworkHost(host)
    }

    /// Automatic HTTPS upgrade should be skipped for local-network hosts so
    /// legitimate HTTP-only local servers (NAS, router, dev server) continue working.
    public static func shouldSkipHTTPSUpgrade(for url: URL) -> Bool {
        isLocalNetworkURL(url)
    }

    /// Returns `true` when navigating from a public HTTP/HTTPS page to a
    /// local-network destination that the user has not already approved.
    public static func shouldWarnOnNavigation(
        from sourceURL: URL?,
        to targetURL: URL,
        approvedHosts: Set<String>
    ) -> Bool {
        guard isLocalNetworkURL(targetURL),
              let targetHost = normalizedHost(from: targetURL) else {
            return false
        }
        if approvedHosts.contains(targetHost) {
            return false
        }
        guard let sourceURL,
              let sourceScheme = sourceURL.scheme?.lowercased(),
              sourceScheme == "http" || sourceScheme == "https",
              sourceURL.host != nil else {
            // Direct user entry (no public referring page) is allowed without nag prompt.
            return false
        }
        // Navigating within an already-local origin should not repeatedly warn.
        return !isLocalNetworkURL(sourceURL)
    }

    /// Prevents silent credential/file-download automation from local-network destinations
    /// triggered by cross-origin public webpages.
    public static func shouldBlockAutomaticDownload(from sourceURL: URL?, to targetURL: URL) -> Bool {
        guard isLocalNetworkURL(targetURL), let sourceURL else { return false }
        let sourceScheme = sourceURL.scheme?.lowercased() ?? ""
        return (sourceScheme == "http" || sourceScheme == "https") && !isLocalNetworkURL(sourceURL)
    }

    public static func normalizedHost(from url: URL) -> String? {
        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return nil
        }
        return host
    }

    public static func warningMessage(for targetURL: URL) -> String {
        let destination = targetURL.host ?? targetURL.absoluteString
        return "This address (\(destination)) belongs to a device on your local network.\n\nLocal devices may expose sensitive information or services. Only continue if you trust the device and know why you are accessing it."
    }

    /// JavaScript guard injected at `.atDocumentStart` that blocks silent cross-origin
    /// `fetch()` and `XMLHttpRequest` calls from public websites to private-network
    /// IPv4/IPv6/`.local`/`localhost` targets (DNS-rebinding / local-network probing defense).
    /// Pages served directly from a local-network origin are unaffected.
    public static let privateNetworkFetchGuardScript: String = """
    (function() {
      if (/(^|\\.)cloudflare\\.com$/.test(location.hostname) ||
          location.href.indexOf('__cf_chl') !== -1 ||
          location.pathname.indexOf('/cdn-cgi/') === 0) { return; }
      if (window.__lidLocalNetworkGuardInstalled) return;
      window.__lidLocalNetworkGuardInstalled = true;

      function isLocalHost(rawHost) {
        if (!rawHost) return false;
        var h = String(rawHost).trim().toLowerCase();
        if (h.startsWith('[') && h.endsWith(']')) h = h.slice(1, -1);
        var zoneIdx = h.indexOf('%');
        if (zoneIdx !== -1) h = h.slice(0, zoneIdx);
        if (h.endsWith('.')) h = h.slice(0, -1);
        if (!h) return false;
        if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local')) return true;
        var ipv4 = h.match(/^(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})$/);
        if (ipv4) {
          var a = parseInt(ipv4[1], 10);
          var b = parseInt(ipv4[2], 10);
          var c = parseInt(ipv4[3], 10);
          var d = parseInt(ipv4[4], 10);
          if (a > 255 || b > 255 || c > 255 || d > 255) return false;
          if (a === 0 || a === 10 || a === 127) return true;
          if (a === 169 && b === 254) return true;
          if (a === 172 && b >= 16 && b <= 31) return true;
          if (a === 192 && b === 168) return true;
          return false;
        }
        if (h.indexOf(':') !== -1) {
          if (h === '::1' || h === '::' || h === '0:0:0:0:0:0:0:1') return true;
          if (h.startsWith('::ffff:')) return isLocalHost(h.slice(7));
          if (h.startsWith('fc') || h.startsWith('fd')) return true;
          if (h.startsWith('fe8') || h.startsWith('fe9') || h.startsWith('fea') || h.startsWith('feb')) return true;
        }
        return false;
      }

      // Allow legitimate local web apps / routers / NAS UIs to talk to themselves and local peers.
      if (isLocalHost(window.location.hostname)) return;

      function shouldBlockTarget(input) {
        try {
          var raw = typeof input === 'string' ? input : (input && input.url ? input.url : '');
          if (!raw) return false;
          var parsed = new URL(raw, window.location.href);
          if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:' && parsed.protocol !== 'ws:' && parsed.protocol !== 'wss:') {
            return false;
          }
          return isLocalHost(parsed.hostname);
        } catch (e) {
          return false;
        }
      }

      if (typeof window.fetch === 'function') {
        var origFetch = window.fetch.bind(window);
        window.fetch = function(input, init) {
          if (shouldBlockTarget(input)) {
            return Promise.reject(new TypeError('Blocked request from public site to local network address.'));
          }
          return origFetch(input, init);
        };
      }

      if (typeof XMLHttpRequest === 'function' && XMLHttpRequest.prototype && typeof XMLHttpRequest.prototype.open === 'function') {
        var origOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function(method, url) {
          if (shouldBlockTarget(url)) {
            throw new DOMException('Blocked request from public site to local network address.', 'SecurityError');
          }
          return origOpen.apply(this, arguments);
        };
      }
    })();
    """

    private static func parseIPv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: [Int] = []
        result.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, let value = Int(part), (0...255).contains(value) else {
                return nil
            }
            result.append(value)
        }
        return result
    }
}
