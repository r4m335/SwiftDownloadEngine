import Foundation

/// Matches saved vault credentials to browser page URLs using normalized origins
/// and Public Suffix List–validated domain boundaries.
public enum BrowserCredentialMatcher {

    /// Normalizes a URL to its canonical origin string (`scheme://host[:port]`).
    public static func normalizedOrigin(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let cleanHost = BrowserSavedCredential.normalizedHost(host)
        if let port = url.port {
            let defaultPort = (scheme == "https") ? 443 : 80
            if port != defaultPort {
                return "\(scheme)://\(cleanHost):\(port)"
            }
        }
        return "\(scheme)://\(cleanHost)"
    }

    /// Returns credentials matching `url`, ordered with exact-origin matches first,
    /// followed by most recently/frequently used accounts.
    public static func matchingCredentials(
        for url: URL,
        in credentials: [BrowserSavedCredential],
        allowValidatedRegistrableDomainMatch: Bool = true
    ) -> [BrowserSavedCredential] {
        guard let targetScheme = url.scheme?.lowercased(),
              (targetScheme == "http" || targetScheme == "https"),
              let rawTargetHost = url.host, !rawTargetHost.isEmpty else {
            return []
        }

        let targetHost = BrowserSavedCredential.normalizedHost(rawTargetHost)
        let targetOrigin = normalizedOrigin(for: url)
        let targetRegDomain = PublicSuffixList.registrableDomain(for: targetHost)

        var scored: [(credential: BrowserSavedCredential, rank: Int)] = []

        for cred in credentials {
            let credURL = URL(string: cred.origin)
            let credScheme = credURL?.scheme?.lowercased() ?? "https"

            // Never downgrade HTTPS credentials onto an unencrypted HTTP page
            if credScheme == "https" && targetScheme == "http" {
                continue
            }

            let credHost = BrowserSavedCredential.normalizedHost(cred.host)
            guard !credHost.isEmpty else { continue }

            // 1. Exact origin match (highest priority)
            if let targetOrigin,
               let credOrigin = credURL.flatMap({ normalizedOrigin(for: $0) }),
               credOrigin == targetOrigin {
                scored.append((cred, 3))
                continue
            }

            // 2. Exact host match (same scheme/upgradeable to HTTPS)
            if credHost == targetHost {
                scored.append((cred, 2))
                continue
            }

            // 3. Validated registrable-domain match (e.g. login.example.com <-> www.example.com)
            // Only for HTTPS and when both share a valid non-public-suffix registrable domain.
            if allowValidatedRegistrableDomainMatch,
               targetScheme == "https",
               let targetRegDomain,
               let credRegDomain = PublicSuffixList.registrableDomain(for: credHost),
               targetRegDomain == credRegDomain {
                scored.append((cred, 1))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
                if lhs.credential.useCount != rhs.credential.useCount {
                    return lhs.credential.useCount > rhs.credential.useCount
                }
                let lhsUsed = lhs.credential.lastUsedAt ?? .distantPast
                let rhsUsed = rhs.credential.lastUsedAt ?? .distantPast
                if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
                return lhs.credential.updatedAt > rhs.credential.updatedAt
            }
            .map(\.credential)
    }
}
