import Foundation

/// Public Suffix List and registrable domain (eTLD+1) resolution.
///
/// Implements RFC 6265bis §5.1.3 and the official Public Suffix List specification
/// (https://publicsuffix.org/list/), supporting:
/// 1. Exact rules (e.g. `com`, `co.uk`, `github.io`, `nom.br`)
/// 2. Wildcard rules (e.g. `*.ck`, `*.er`, `*.nom.br`, `*.sch.uk`, `*.tokyo.jp`)
/// 3. Exception rules prefixed with `!` (e.g. `!www.ck`, `!metro.tokyo.jp`, `!city.kawasaki.jp`)
/// 4. Extensible runtime registration of arbitrary PSL rules via `addRule(_:)`.
public final class PublicSuffixList {

    /// Represents a parsed rule from the Public Suffix List.
    public struct Rule: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            case exact
            case wildcard
            case exception
        }

        public let raw: String
        public let kind: Kind
        /// Normalized labels in left-to-right order (excluding '*' or '!' markers).
        public let labels: [String]

        public init?(ruleString: String) {
            let trimmed = ruleString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }
            self.raw = trimmed
            if trimmed.hasPrefix("!") {
                self.kind = .exception
                let remainder = String(trimmed.dropFirst())
                self.labels = remainder.split(separator: ".").map(String.init)
            } else if trimmed.hasPrefix("*.") {
                self.kind = .wildcard
                let remainder = String(trimmed.dropFirst(2))
                self.labels = remainder.split(separator: ".").map(String.init)
            } else {
                self.kind = .exact
                self.labels = trimmed.split(separator: ".").map(String.init)
            }
            guard !labels.isEmpty else { return nil }
        }

        /// Matches the rule against host labels (in left-to-right order).
        /// Returns the number of host labels matched if successful, or nil otherwise.
        public func match(hostLabels: [String]) -> Int? {
            switch kind {
            case .exact:
                guard hostLabels.count >= labels.count else { return nil }
                let suffix = hostLabels.suffix(labels.count)
                return Array(suffix) == labels ? labels.count : nil

            case .wildcard:
                // Wildcard rule "*.b" matches any label under "b".
                // Total matched labels = labels.count + 1 (the wildcard label)
                guard hostLabels.count >= labels.count + 1 else { return nil }
                let suffix = hostLabels.suffix(labels.count)
                return Array(suffix) == labels ? (labels.count + 1) : nil

            case .exception:
                // Exception rule "!a.b" matches host suffix "a.b"
                guard hostLabels.count >= labels.count else { return nil }
                let suffix = hostLabels.suffix(labels.count)
                return Array(suffix) == labels ? labels.count : nil
            }
        }
    }

    private let lock = NSLock()
    private var rulesByTLD: [String: [Rule]] = [:]
    private var seenRules: Set<Rule> = []

    public init() {
        resetToDefaults()
    }

    private func insertRuleLocked(_ rule: Rule) {
        guard seenRules.insert(rule).inserted, let tld = rule.labels.last else { return }
        rulesByTLD[tld, default: []].append(rule)
    }

    /// Resets all rules to the standard built-in PSL rule set.
    public func resetToDefaults() {
        lock.lock()
        defer { lock.unlock() }
        rulesByTLD.removeAll(keepingCapacity: true)
        seenRules.removeAll(keepingCapacity: true)
        for raw in Self.defaultRuleStrings {
            if let rule = Rule(ruleString: raw) {
                insertRuleLocked(rule)
            }
        }
    }

    /// Adds an arbitrary PSL rule string (exact, wildcard `*.foo`, or exception `!bar.foo`).
    public func addRule(_ ruleString: String) {
        guard let rule = Rule(ruleString: ruleString) else { return }
        lock.lock()
        defer { lock.unlock() }
        insertRuleLocked(rule)
    }

    /// Adds a collection of PSL rule strings.
    public func addRules(_ ruleStrings: [String]) {
        let parsed = ruleStrings.compactMap { Rule(ruleString: $0) }
        lock.lock()
        defer { lock.unlock() }
        for rule in parsed {
            insertRuleLocked(rule)
        }
    }

    /// Parses and loads rules from official Public Suffix List (`public_suffix_list.dat`) text.
    /// Comments (`// ...`) and blank lines are ignored per the PSL specification.
    public func loadRules(fromPSLData dataString: String, replaceExisting: Bool = false) {
        let parsed: [Rule] = dataString
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> Rule? in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }
                // PSL lines take the first whitespace-delimited token if any trailing comment exists
                let token = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
                return Rule(ruleString: token)
            }

        lock.lock()
        defer { lock.unlock() }
        if replaceExisting {
            rulesByTLD.removeAll(keepingCapacity: true)
            seenRules.removeAll(keepingCapacity: true)
        }
        for rule in parsed {
            insertRuleLocked(rule)
        }
    }

    /// Loads Public Suffix List rules from a local `public_suffix_list.dat` file.
    public func loadRules(fromFileAt url: URL, replaceExisting: Bool = false) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        loadRules(fromPSLData: content, replaceExisting: replaceExisting)
    }

    private static func normalizedHost(_ host: String) -> String {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Extracts the public suffix (effective TLD) from a host string.
    public func publicSuffix(for host: String) -> String? {
        let trimmed = Self.normalizedHost(host)
        guard !trimmed.isEmpty else { return nil }

        // IP addresses, localhost, or single unqualified labels do not have a public suffix
        if Self.isIPAddress(trimmed) || trimmed == "localhost" || !trimmed.contains(".") {
            return nil
        }

        let hostLabels = trimmed.split(separator: ".").map(String.init)
        guard let tld = hostLabels.last else { return nil }

        lock.lock()
        let candidateRules = rulesByTLD[tld] ?? []
        lock.unlock()

        // Match against candidate rules in the TLD bucket
        var matchingRules: [(rule: Rule, matchedCount: Int)] = []
        for rule in candidateRules {
            if let count = rule.match(hostLabels: hostLabels) {
                matchingRules.append((rule, count))
            }
        }

        // Determine prevailing rule per PSL specification:
        // 1. If any exception rule matches, the exception rule with the most labels wins.
        // 2. Otherwise, the matching rule (exact or wildcard) with the most labels wins.
        // 3. If no rules match, the prevailing rule is "*" (1 label).
        let prevailingException = matchingRules
            .filter { $0.rule.kind == .exception }
            .max { $0.rule.labels.count < $1.rule.labels.count }

        let suffixLabelCount: Int
        if let exception = prevailingException {
            // "If the prevailing rule is an exception rule, modify it by removing the leftmost label."
            suffixLabelCount = max(1, exception.rule.labels.count - 1)
        } else if let bestMatch = matchingRules.max(by: { $0.matchedCount < $1.matchedCount }) {
            suffixLabelCount = bestMatch.matchedCount
        } else {
            // Default rule: 1 label (e.g. .com, .org)
            suffixLabelCount = 1
        }

        guard hostLabels.count >= suffixLabelCount else {
            return trimmed
        }
        return hostLabels.suffix(suffixLabelCount).joined(separator: ".")
    }

    /// Resolves the registrable domain (eTLD+1) for a host string per RFC 6265bis.
    public func registrableDomain(for host: String) -> String? {
        let trimmed = Self.normalizedHost(host)
        guard !trimmed.isEmpty else { return nil }

        // IP addresses and localhost are self-registrable
        if Self.isIPAddress(trimmed) || trimmed == "localhost" || !trimmed.contains(".") {
            return trimmed
        }

        guard let suffix = publicSuffix(for: trimmed) else {
            return trimmed
        }

        let suffixLabels = suffix.split(separator: ".").map(String.init)
        let hostLabels = trimmed.split(separator: ".").map(String.init)

        if hostLabels.count <= suffixLabels.count {
            return nil
        }

        let registrableCount = suffixLabels.count + 1
        let registrableLabels = hostLabels.suffix(registrableCount)
        return registrableLabels.joined(separator: ".")
    }

    // MARK: - Static Convenience Accessors

    private static let defaultInstance = PublicSuffixList()

    public static func publicSuffix(for host: String) -> String? {
        defaultInstance.publicSuffix(for: host)
    }

    public static func registrableDomain(for host: String) -> String? {
        defaultInstance.registrableDomain(for: host)
    }

    public static func isSameRegistrableDomain(_ lhsHost: String, _ rhsHost: String) -> Bool {
        let lhs = lhsHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhs = rhsHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lhs.isEmpty || rhs.isEmpty { return false }
        if lhs == rhs { return true }
        guard let leftReg = registrableDomain(for: lhs),
              let rightReg = registrableDomain(for: rhs) else {
            return false
        }
        return leftReg == rightReg
    }

    public static func isIPAddress(_ host: String) -> Bool {
        var sin = sockaddr_in()
        if host.withCString({ inet_pton(AF_INET, $0, &sin.sin_addr) }) == 1 {
            return true
        }
        var sin6 = sockaddr_in6()
        if host.withCString({ inet_pton(AF_INET6, $0, &sin6.sin6_addr) }) == 1 {
            return true
        }
        return false
    }

    // MARK: - Built-in PSL Rules

    private static let defaultRuleStrings: [String] = [
        // Multi-part cloud, CDN, and platform hosting providers (PSL Private Domains)
        "github.io", "githubusercontent.com", "gitlab.io",
        "pages.dev", "workers.dev", "r2.dev", "trycloudflare.com",
        "vercel.app", "now.sh", "netlify.app",
        "herokuapp.com", "herokudns.com", "herokuapp.com",
        "appspot.com", "firebaseapp.com", "web.app", "cloudfunctions.net", "run.app", "storage.googleapis.com",
        "cloudfront.net", "amazonaws.com", "s3.amazonaws.com", "s3-website.us-east-1.amazonaws.com",
        "azurewebsites.net", "blob.core.windows.net", "azureedge.net", "azurecontainer.io", "cloudapp.azure.com",
        "fastly.net", "b-cdn.net", "bunny.net", "akamaized.net", "edgekey.net", "edgesuite.net", "llnwd.net", "stackpathdns.com",
        "fly.dev", "onrender.com", "railway.app", "up.railway.app", "deno.dev",
        "glitch.me", "replit.app", "repl.co", "surge.sh",
        "digitaloceanspaces.com", "ondigitalocean.app",
        "myshopify.com", "blogspot.com", "wordpress.com", "tumblr.com", "wixsite.com", "squarespace.com", "webflow.io", "notion.site", "carrd.co",
        "substack.com", "medium.com", "bitbucket.io", "sourceforge.io", "readthedocs.io", "gitbook.io",
        "duckdns.org", "ngrok.io", "ngrok-free.app", "loca.lt",

        // Common country-code second level domains (ccSLDs)
        "co.uk", "org.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "sch.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "edu.nz",
        "co.in", "net.in", "org.in", "gen.in", "firm.in", "ind.in", "res.in", "gov.in", "ac.in", "edu.in",
        "co.il", "org.il", "net.il", "ac.il", "gov.il", "k12.il",
        "co.za", "org.za", "net.za", "gov.za", "ac.za", "edu.za",
        "co.jp", "ne.jp", "or.jp", "go.jp", "ac.jp", "ed.jp", "ad.jp", "gr.jp", "lg.jp",
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "esp.br", "etc.br",
        "com.sg", "net.sg", "org.sg", "gov.sg", "edu.sg", "per.sg",
        "com.my", "net.my", "org.my", "gov.my", "edu.my", "mil.my",
        "co.kr", "ne.kr", "or.kr", "go.kr", "ac.kr", "re.kr", "es.kr", "ms.kr", "hs.kr",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.tw", "net.tw", "org.tw", "gov.tw", "edu.tw", "idv.tw",
        "com.hk", "net.hk", "org.hk", "gov.hk", "edu.hk", "idv.hk",
        "com.mx", "net.mx", "org.mx", "gob.mx", "edu.mx",
        "com.tr", "net.tr", "org.tr", "gov.tr", "edu.tr", "bel.tr", "k12.tr",
        "com.ru", "net.ru", "org.ru", "gov.ru", "edu.ru",
        "com.ar", "net.ar", "org.ar", "gov.ar", "gob.ar", "edu.ar", "int.ar",
        "com.co", "net.co", "org.co", "gov.co", "edu.co", "nom.co",
        "com.es", "org.es", "nom.es", "gob.es", "edu.es",
        "com.pe", "net.pe", "org.pe", "gob.pe", "edu.pe",
        "com.ph", "net.ph", "org.ph", "gov.ph", "edu.ph",
        "com.pl", "net.pl", "org.pl", "edu.pl", "gov.pl", "waw.pl",
        "com.pt", "net.pt", "org.pt", "gov.pt", "edu.pt",
        "com.sa", "net.sa", "org.sa", "gov.sa", "edu.sa",
        "com.th", "co.th", "in.th", "or.th", "ac.th", "go.th", "mi.th",
        "com.ua", "net.ua", "org.ua", "gov.ua", "edu.ua", "co.ua", "kiev.ua",
        "com.ve", "net.ve", "org.ve", "gob.ve", "edu.ve",
        "com.vn", "net.vn", "org.vn", "gov.vn", "edu.vn", "biz.vn", "info.vn",
        "co.id", "or.id", "ac.id", "go.id", "web.id", "my.id", "biz.id",
        "co.ke", "or.ke", "ne.ke", "go.ke", "ac.ke", "sc.ke", "me.ke", "info.ke",
        "co.tz", "or.tz", "ac.tz", "go.tz", "ne.tz",
        "co.ug", "or.ug", "ac.ug", "go.ug", "ne.ug",
        "com.ng", "org.ng", "gov.ng", "edu.ng", "net.ng",
        "com.eg", "net.eg", "org.eg", "gov.eg", "edu.eg",
        "com.pk", "net.pk", "org.pk", "gov.pk", "edu.pk",
        "co.zw", "org.zw", "gov.zw", "ac.zw",
        "com.uy", "net.uy", "org.uy", "gub.uy", "edu.uy",
        "com.ec", "net.ec", "org.ec", "gob.ec", "edu.ec",
        "com.bo", "net.bo", "org.bo", "gob.bo", "edu.bo",
        "com.py", "net.py", "org.py", "gov.py", "edu.py",
        "com.gt", "net.gt", "org.gt", "gob.gt", "edu.gt",
        "com.sv", "org.sv", "gob.sv", "edu.sv",
        "com.hn", "net.hn", "org.hn", "gob.hn", "edu.hn",
        "com.ni", "net.ni", "org.ni", "gob.ni", "edu.ni",
        "co.cr", "or.cr", "ac.cr", "go.cr", "ed.cr",
        "com.pa", "net.pa", "org.pa", "gob.pa", "edu.pa",
        "com.do", "net.do", "org.do", "gob.do", "edu.do",
        "com.pr", "net.pr", "org.pr", "gov.pr", "edu.pr",
        "com.cu", "net.cu", "org.cu", "gov.cu", "edu.cu",
        "gouv.fr", "asso.fr", "nom.fr", "tm.fr", "prd.fr",
        "co.at", "or.at", "ac.at", "gv.at",
        "co.nl", "com.de", "co.it", "edu.it", "gov.it",
        "com.se", "org.se", "com.no", "co.dk", "com.fi",
        "com.ro", "org.ro", "com.gr", "edu.gr", "gov.gr",
        "com.bg", "com.hr", "com.si", "com.sk", "com.hu", "co.hu", "com.cz",
        "com.ee", "com.lv", "com.lt", "co.rs", "org.rs", "edu.rs", "gov.rs",
        "com.kz", "org.kz", "edu.kz", "gov.kz",
        "com.uz", "com.az", "com.ge", "com.am", "com.by",
        "com.gh", "edu.gh", "gov.gh", "org.gh",
        "com.et", "gov.et", "org.et", "edu.et",
        "com.ma", "co.ma", "net.ma", "org.ma", "ac.ma", "gov.ma",
        "com.tn", "net.tn", "org.tn", "gov.tn", "edu.tn",
        "com.dz", "net.dz", "org.dz", "gov.dz", "edu.dz",
        "com.ly", "net.ly", "org.ly", "gov.ly", "edu.ly",
        "com.jo", "net.jo", "org.jo", "gov.jo", "edu.jo",
        "com.lb", "net.lb", "org.lb", "gov.lb", "edu.lb",
        "com.kw", "net.kw", "org.kw", "gov.kw", "edu.kw",
        "com.qa", "net.qa", "org.qa", "gov.qa", "edu.qa",
        "com.om", "co.om", "net.om", "org.om", "gov.om", "edu.om",
        "com.bh", "net.bh", "org.bh", "gov.bh", "edu.bh",
        "com.np", "edu.np", "gov.np", "org.np", "net.np",
        "com.lk", "org.lk", "edu.lk", "gov.lk", "net.lk",
        "com.mm", "net.mm", "org.mm", "gov.mm", "edu.mm",
        "com.kh", "net.kh", "org.kh", "gov.kh", "edu.kh",
        "com.la", "net.la", "org.la", "gov.la", "edu.la",
        "com.bn", "net.bn", "org.bn", "gov.bn", "edu.bn",
        "com.fj", "net.fj", "org.fj", "gov.fj", "ac.fj",

        // Standard PSL Wildcard Rules
        "*.ck",
        "*.er",
        "*.bd",
        "*.nom.br",
        "*.sch.uk",
        "*.tokyo.jp",
        "*.kawasaki.jp",
        "*.kitakyushu.jp",
        "*.kobe.jp",
        "*.nagoya.jp",
        "*.sapporo.jp",
        "*.sendai.jp",
        "*.yokohama.jp",

        // Standard PSL Exception Rules
        "!www.ck",
        "!metro.tokyo.jp",
        "!city.kawasaki.jp",
        "!city.kitakyushu.jp",
        "!city.kobe.jp",
        "!city.nagoya.jp",
        "!city.sapporo.jp",
        "!city.sendai.jp",
        "!city.yokohama.jp"
    ]
}
