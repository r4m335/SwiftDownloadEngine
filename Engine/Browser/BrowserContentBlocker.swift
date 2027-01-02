import Foundation

#if canImport(WebKit)
import WebKit
#endif

// MARK: - WebKit Content Blocker Rule Representation

/// WebKit action types supported by Apple's `WKContentRuleListStore`.
public enum ContentBlockerActionType: String, Codable, Sendable, Equatable, Hashable {
    case block = "block"
    case blockCookies = "block-cookies"
    case cssDisplayNone = "css-display-none"
    case ignorePreviousRules = "ignore-previous-rules"
    case makeHTTPS = "make-https"
}

/// Resource types that can trigger a content blocking rule.
public enum ContentBlockerResourceType: String, Codable, Sendable, Equatable, Hashable {
    case document = "document"
    case image = "image"
    case styleSheet = "style-sheet"
    case script = "script"
    case font = "font"
    case raw = "raw"
    case svgDocument = "svg-document"
    case media = "media"
    case popup = "popup"
}

/// Load context constraint: first-party or third-party.
public enum ContentBlockerLoadType: String, Codable, Sendable, Equatable, Hashable {
    case firstParty = "first-party"
    case thirdParty = "third-party"
}

/// Defines matching conditions for a WebKit content blocker rule.
public struct ContentBlockerTrigger: Codable, Sendable, Equatable, Hashable {
    public let urlFilter: String
    public let urlFilterIsCaseSensitive: Bool?
    public let resourceType: [ContentBlockerResourceType]?
    public let loadType: [ContentBlockerLoadType]?
    public let ifDomain: [String]?
    public let unlessDomain: [String]?
    public let ifTopUrl: [String]?
    public let unlessTopUrl: [String]?

    public init(
        urlFilter: String,
        urlFilterIsCaseSensitive: Bool? = nil,
        resourceType: [ContentBlockerResourceType]? = nil,
        loadType: [ContentBlockerLoadType]? = nil,
        ifDomain: [String]? = nil,
        unlessDomain: [String]? = nil,
        ifTopUrl: [String]? = nil,
        unlessTopUrl: [String]? = nil
    ) {
        self.urlFilter = urlFilter
        self.urlFilterIsCaseSensitive = urlFilterIsCaseSensitive
        self.resourceType = resourceType
        self.loadType = loadType
        self.ifDomain = ifDomain
        self.unlessDomain = unlessDomain
        self.ifTopUrl = ifTopUrl
        self.unlessTopUrl = unlessTopUrl
    }

    enum CodingKeys: String, CodingKey {
        case urlFilter = "url-filter"
        case urlFilterIsCaseSensitive = "url-filter-is-case-sensitive"
        case resourceType = "resource-type"
        case loadType = "load-type"
        case ifDomain = "if-domain"
        case unlessDomain = "unless-domain"
        case ifTopUrl = "if-top-url"
        case unlessTopUrl = "unless-top-url"
    }
}

/// Defines the action executed by WebKit when a trigger condition matches.
public struct ContentBlockerAction: Codable, Sendable, Equatable, Hashable {
    public let type: ContentBlockerActionType
    public let selector: String?

    public init(type: ContentBlockerActionType, selector: String? = nil) {
        self.type = type
        self.selector = selector
    }

    public static func block() -> ContentBlockerAction {
        ContentBlockerAction(type: .block)
    }

    public static func blockCookies() -> ContentBlockerAction {
        ContentBlockerAction(type: .blockCookies)
    }

    public static func cssDisplayNone(selector: String) -> ContentBlockerAction {
        ContentBlockerAction(type: .cssDisplayNone, selector: selector)
    }

    public static func ignorePreviousRules() -> ContentBlockerAction {
        ContentBlockerAction(type: .ignorePreviousRules)
    }
}

/// A complete WebKit content blocker rule composed of a trigger and an action.
public struct ContentBlockerRule: Codable, Sendable, Equatable, Hashable {
    public let trigger: ContentBlockerTrigger
    public let action: ContentBlockerAction

    public init(trigger: ContentBlockerTrigger, action: ContentBlockerAction) {
        self.trigger = trigger
        self.action = action
    }
}

/// A named collection of content blocker rules that compiles to a `WKContentRuleList`.
public struct ContentBlockerList: Codable, Sendable, Equatable {
    public let identifier: String
    public let name: String
    public let version: String
    public let rules: [ContentBlockerRule]

    public init(
        identifier: String,
        name: String,
        version: String = "1.0",
        rules: [ContentBlockerRule]
    ) {
        self.identifier = identifier
        self.name = name
        self.version = version
        self.rules = rules
    }

    /// Serializes the rule array to JSON string ready for `WKContentRuleListStore`.
    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let data = try encoder.encode(rules)
        guard let string = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "ContentBlockerError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode rules to UTF-8"])
        }
        return string
    }
}

// MARK: - EasyList & Custom Filter List Converter

/// Converts standard Adblock Plus / EasyList text format rules into WebKit JSON format.
/// Supports future filter list updates and community blocklists without app updates.
public enum EasyListRuleConverter {

    public static func convert(
        text: String,
        identifier: String = "custom-easylist",
        name: String = "Custom List"
    ) -> ContentBlockerList {
        var rules: [ContentBlockerRule] = []
        let lines = text.components(separatedBy: .newlines)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") {
                continue // Comment or metadata header
            }

            // 1. Element hiding rule: [domains]##selector
            if let separatorRange = line.range(of: "##") {
                let domainPart = String(line[..<separatorRange.lowerBound])
                let selectorPart = String(line[separatorRange.upperBound...])

                if !selectorPart.isEmpty {
                    var ifDomains: [String]? = nil
                    var unlessDomains: [String]? = nil

                    if !domainPart.isEmpty {
                        let domains = domainPart.components(separatedBy: ",")
                        var included: [String] = []
                        var excluded: [String] = []

                        for d in domains {
                            let trimmed = d.trimmingCharacters(in: .whitespaces)
                            if trimmed.hasPrefix("~") {
                                excluded.append(String(trimmed.dropFirst()))
                            } else if !trimmed.isEmpty {
                                included.append(trimmed)
                            }
                        }
                        if !included.isEmpty { ifDomains = included }
                        if !excluded.isEmpty { unlessDomains = excluded }
                    }

                    let trigger = ContentBlockerTrigger(
                        urlFilter: ".*",
                        ifDomain: ifDomains,
                        unlessDomain: unlessDomains
                    )
                    rules.append(ContentBlockerRule(trigger: trigger, action: .cssDisplayNone(selector: selectorPart)))
                    continue
                }
            }

            // 2. Exception rule: @@||domain^
            if line.hasPrefix("@@||") {
                let stripped = String(line.dropFirst(4))
                let domain = stripped.components(separatedBy: "^").first ?? stripped
                if !domain.isEmpty {
                    let escaped = NSRegularExpression.escapedPattern(for: domain)
                    let trigger = ContentBlockerTrigger(urlFilter: ".*" + escaped + ".*")
                    rules.append(ContentBlockerRule(trigger: trigger, action: .ignorePreviousRules()))
                    continue
                }
            }

            // 3. Domain block rule: ||domain^
            if line.hasPrefix("||") {
                let stripped = String(line.dropFirst(2))
                let parts = stripped.components(separatedBy: "$")
                let filterPart = parts[0].components(separatedBy: "^").first ?? parts[0]

                var resourceTypes: [ContentBlockerResourceType]? = nil
                var loadTypes: [ContentBlockerLoadType]? = nil

                if parts.count > 1 {
                    let options = parts[1].components(separatedBy: ",")
                    for opt in options {
                        switch opt.lowercased() {
                        case "image": resourceTypes = (resourceTypes ?? []) + [.image]
                        case "script": resourceTypes = (resourceTypes ?? []) + [.script]
                        case "third-party": loadTypes = [.thirdParty]
                        case "popup": resourceTypes = (resourceTypes ?? []) + [.popup]
                        default: break
                        }
                    }
                }

                if !filterPart.isEmpty {
                    let escaped = NSRegularExpression.escapedPattern(for: filterPart)
                    let trigger = ContentBlockerTrigger(
                        urlFilter: ".*" + escaped + ".*",
                        resourceType: resourceTypes,
                        loadType: loadTypes
                    )
                    rules.append(ContentBlockerRule(trigger: trigger, action: .block()))
                    continue
                }
            }

            // 4. Fallback keyword filter
            if !line.contains("#") && !line.contains("$") && line.count > 3 {
                let escaped = NSRegularExpression.escapedPattern(for: line)
                let trigger = ContentBlockerTrigger(urlFilter: ".*" + escaped + ".*")
                rules.append(ContentBlockerRule(trigger: trigger, action: .block()))
            }
        }

        return ContentBlockerList(identifier: identifier, name: name, rules: rules)
    }
}

// MARK: - Built-in High Performance Rule Sets

public enum ContentBlockerDefaultRules {

    /// Converts wildcard/domain patterns (e.g. `"*doubleclick.net*"` or `"doubleclick.net"`)
    /// into valid WebKit `WKContentRuleList` regular expressions (`".*doubleclick\\.net.*"`).
    static func domainRegexFilter(from pattern: String) -> String {
        var trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("*") { trimmed.removeFirst() }
        while trimmed.hasSuffix("*") { trimmed.removeLast() }
        var escaped = ""
        for ch in trimmed {
            switch ch {
            case ".":
                escaped += "\\."
            case "*":
                escaped += ".*"
            case "?", "+", "(", ")", "[", "]", "{", "}", "^", "$", "|", "\\":
                escaped += "\\\(ch)"
            default:
                escaped.append(ch)
            }
        }
        return ".*\(escaped).*"
    }

    /// Standard EasyList-compatible rules targeting invasive ad servers, banners, and popunders.
    public static func makeAdBlockList(whitelistedDomains: [String] = []) -> ContentBlockerList {
        let unless = whitelistedDomains.isEmpty ? nil : whitelistedDomains

        var rules: [ContentBlockerRule] = []

        // 1. High-frequency advertising networks, video ad servers & ad exchanges
        let adDomains = [
            "*doubleclick.net*",
            "*googleadservices.com*",
            "*googlesyndication.com*",
            "*adservice.google.*",
            "*pagead2.googlesyndication.com*",
            "*imasdk.googleapis.com*",
            "*s0.2mdn.net*",
            "*admob.com*",
            "*amazon-adsystem.com*",
            "*ads.yahoo.com*",
            "*advertising.com*",
            "*adform.net*",
            "*adroll.com*",
            "*bidswitch.net*",
            "*casalemedia.com*",
            "*contextweb.com*",
            "*indexexchange.com*",
            "*lijit.com*",
            "*media.net*",
            "*moatads.com*",
            "*omtrdc.net*",
            "*quantcast.com*",
            "*sharethrough.com*",
            "*smartadserver.com*",
            "*sovrn.com*",
            "*spotxchange.com*",
            "*teads.tv*",
            "*triplelift.com*",
            "*turn.com*",
            "*yieldmo.com*",
            "*zedo.com*",
            "*taboola.com*",
            "*outbrain.com*",
            "*popads.net*",
            "*propellerads.com*",
            "*exoclick.com*",
            "*adsterra.com*",
            "*popcash.net*",
            "*trafficjunky.net*",
            "*clickadu.com*",
            "*yllix.com*",
            "*mgid.com*",
            "*revcontent.com*",
            "*adcolony.com*",
            "*vungle.com*",
            "*applovin.com*",
            "*inmobi.com*",
            "*chartboost.com*",
            "*unityads.unity3d.com*",
            "*adnxs.com*",
            "*criteo.com*",
            "*openx.net*",
            "*rubiconproject.com*",
            "*pubmatic.com*",
            "*serving-sys.com*",
            "*zergnet.com*",
            "*juicyads.com*",
            "*ero-advertising.com*",
            "*hilltopads.net*",
            "*admaven.com*",
            "*ad-maven.com*",
            "*monetag.com*",
            "*exosrv.com*",
            "*realsrv.com*",
            "*magsrv.com*",
            "*tsyndicate.com*",
            "*tsyndicate.net*",
            "*adtng.com*",
            "*acscdn.com*",
            "*galaksion.com*",
            "*onclicka.com*",
            "*trafficstars.com*",
            "*adcash.com*",
            "*highperformanceformat.com*",
            "*profitablecpmrate.com*",
            "*effectivegatecpm.com*",
            "*topcreativeformat.com*",
            "*plugrush.com*",
            "*a-ads.com*",
            "*coinzilla.com*",
            "*bitmedia.io*",
            "*bidvertiser.com*",
            "*bidgear.com*",
            "*twinrdsrv.com*",
            "*popmyads.com*",
            "*popvertising.com*",
            "*revpush.com*",
            "*pushance.com*",
            "*tclckrlu.com*",
            "*heatherfield.click*",
            "*cloverhaven.club*",
            "*aarems.org*",
            "*valuesuffering.com*",
            "*welcomingexpulsion.com*",
            "*bertapert.com*"
        ]

        for domainPattern in adDomains {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: domainRegexFilter(from: domainPattern),
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        // 1b. Conservative YouTube ad-telemetry endpoints (player API & googlevideo.com delivery
        //     endpoints are intentionally excluded to avoid breaking YouTube playback).
        let youtubeAdPatterns = [
            ".*youtube\\.com/api/stats/ads.*",
            ".*youtube\\.com/pagead/.*",
            ".*youtube\\.com/ptracking.*"
        ]

        for pattern in youtubeAdPatterns {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: pattern,
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        // 2. URL keyword and query patterns indicative of banner / popup traffic
        // Note: WebKit WKContentRuleList regexes do not support `|` alternation or `{n}` quantifiers.
        let urlKeywords = [
            ".*[&?/]ad_unit=.*",
            ".*[&?/]ad_type=.*",
            ".*[&?/]adserver=.*",
            ".*[&?/]adzone=.*",
            ".*[&?/]affiliate=.*",
            ".*[&?/]bannerid=.*",
            ".*[&?/]popunder.*",
            ".*[&?/]exo_cid=.*",
            ".*[&?/]zoneid=.*",
            ".*/ads/.*\\.js.*",
            ".*/banners/.*\\.js.*",
            ".*/popups/.*\\.js.*",
            ".*/[a-f0-9]+/invoke\\.js.*",
            ".*/[0-9]+/[a-f0-9]+$"
        ]

        for pattern in urlKeywords {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: pattern,
                    urlFilterIsCaseSensitive: false,
                    loadType: [.thirdParty],
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        // 3. Cosmetic element hiding: suppress universal ad containers, YouTube ad slots, and floating overlays
        let cosmeticSelectors = [
            ".ad, .ads, .ad-banner, .ad-container, .ad-wrapper, .ad-box, .ad-slot, .ad-placeholder, .ad-unit, .ad-frame, .ad-space, .adslot, .advertisement, .advertisement-container",
            "[id^='ad-'], [id^='ad_'], [class^='ad-'], [class^='ad_'], [id^='div-gpt-ad'], .dfp-ad, .gpt-ad",
            "[id*='popunder'], [class*='popunder'], [id*='interstitial'], [class*='interstitial-ad'], [id*='interstitial-ad']",
            ".exo_wrapper, [id^='exo_'], [class*='exo-'], [data-exo]",
            "[class*='sticky-ad'], [id*='sticky-ad'], [class*='floating-ad'], [id*='floating-ad'], [class*='anchor-ad'], [id*='anchor-ad'], [class*='ad-anchor'], [id*='ad-anchor']",
            ".sponsored-content, .sponsored-card, .sponsored-post, .paid-content, .promoted-post, .promoted-card, .native-ad, .taboola-ad, .taboola-widget, .outbrain-ad, .OUTBRAIN, .trc_rbox_container, .mgbox, .mgid-widget, .revcontent-widget",
            "[id^='taboola-'], [data-widget-id*='outbrain'], [data-google-query-id], [data-ad-unit], [data-ad-unit-path], [data-ad-placement], [data-ad-container], [data-dfp-ad], [data-adslot], [data-ad-format], [data-ad-layout]",
            "iframe[src*='doubleclick'], iframe[src*='googleads'], iframe[id*='google_ads'], iframe[name^='google_ads_iframe'], iframe[id^='google_ads_iframe'], iframe[title='Advertisement'], iframe[title='3rd party ad content'], iframe[aria-label='Advertisement']",
            "iframe[src*='exoclick'], iframe[src*='exosrv'], iframe[src*='realsrv'], iframe[src*='magsrv']",
            "iframe[src*='tsyndicate'], iframe[src*='adtng'], iframe[src*='trafficstars'], iframe[src*='juicyads']",
            "iframe[src*='adsterra'], iframe[src*='propellerads'], iframe[src*='a-ads'], iframe[src*='bidgear']",
            "ins.adsbygoogle, .adsbygoogle, [data-ad-slot], [data-ad-client], [id*='google_ads']",
            "ytd-ad-slot-renderer, ytd-banner-promo-renderer, ytd-promoted-sparkles-web-renderer",
            "ytd-display-ad-renderer, ytd-companion-slot-renderer, ytd-in-feed-ad-layout-renderer",
            "ytd-player-legacy-desktop-watch-ads-renderer, ytd-mealbar-promo-renderer",
            "ytm-promoted-sparkles-web-renderer, ytm-companion-slot-renderer",
            "#player-ads, #masthead-ad, .ytp-ad-module, .ytp-ad-overlay-container, .ytp-ad-image-overlay"
        ]

        for selector in cosmeticSelectors {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: ".*",
                    unlessDomain: unless
                ),
                action: .cssDisplayNone(selector: selector)
            ))
        }

        rules.append(makeCloudflareChallengeExceptionRule(unlessDomain: unless))
        return ContentBlockerList(
            identifier: "lid-adblock-standard",
            name: "LID Standard Ad Blocker",
            version: "1.0",
            rules: rules
        )
    }

    /// Privacy and tracker protection rules targeting telemetry beacons, hotjars, and fingerprinters.
    public static func makeTrackerBlockList(whitelistedDomains: [String] = []) -> ContentBlockerList {
        let unless = whitelistedDomains.isEmpty ? nil : whitelistedDomains

        var rules: [ContentBlockerRule] = []

        let trackerDomains = [
            "*google-analytics.com*",
            "*googletagmanager.com*",
            "*hotjar.com*",
            "*scorecardresearch.com*",
            "*quantserve.com*",
            "*statcounter.com*",
            "*crazyegg.com*",
            "*branch.io*",
            "*segment.com*",
            "*mixpanel.com*",
            "*newrelic.com*",
            "*datadoghq-browser-agent.com*",
            "*yandex.ru/metrika*",
            "*mc.yandex.ru*",
            "*clarity.ms*",
            "*connect.facebook.net/signals/*",
            "*facebook.com/tr*",
            "*analytics.tiktok.com*",
            "*ads-twitter.com*",
            "*analytics.twitter.com*",
            "*bat.bing.com*",
            "*pixel.advertising.com*",
            "*app.adjust.com*",
            "*app.appsflyer.com*",
            "*amplitude.com*",
            "*heapanalytics.com*",
            "*fullstory.com*",
            "*logrocket.com*"
        ]

        for domain in trackerDomains {
            let regex = domainRegexFilter(from: domain)
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: regex,
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: regex,
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .blockCookies()
            ))
        }

        // Malicious crypto-miners
        let minerDomains = [
            "*coinhive.com*",
            "*coin-hive.com*",
            "*authedmine.com*",
            "*cryptoloot.pro*",
            "*webminepool.com*"
        ]

        for domain in minerDomains {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: domainRegexFilter(from: domain),
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        rules.append(makeCloudflareChallengeExceptionRule(unlessDomain: unless))
        return ContentBlockerList(
            identifier: "lid-tracker-protection",
            name: "LID Tracker & Privacy Protection",
            version: "1.0",
            rules: rules
        )
    }

    /// Annoyance protection rules targeting cookie banners (CMPs), newsletter modals, and social widgets (Milestone B.2 - Fanboy's Annoyance).
    public static func makeAnnoyanceBlockList(whitelistedDomains: [String] = []) -> ContentBlockerList {
        let unless = whitelistedDomains.isEmpty ? nil : whitelistedDomains
        var rules: [ContentBlockerRule] = []

        // 1. High-frequency CMP & cookie consent network scripts
        let cmpDomains = [
            "*onetrust.com*",
            "*cookiebot.com*",
            "*quantcast.mgr.consensu.org*",
            "*trustarc.com*",
            "*didomi.io*",
            "*iubenda.com*",
            "*usercentrics.eu*",
            "*osano.com*",
            "*fundingchoicesmessages.google.com*"
        ]
        for domain in cmpDomains {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: domainRegexFilter(from: domain),
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        // 2. Social widget scripts
        let socialDomains = [
            "*platform.twitter.com/widgets.js*",
            "*connect.facebook.net/*/sdk.js*",
            "*platform.linkedin.com/in.js*",
            "*addthis.com*",
            "*sharethis.com*"
        ]
        for domain in socialDomains {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(
                    urlFilter: domainRegexFilter(from: domain),
                    urlFilterIsCaseSensitive: false,
                    unlessDomain: unless
                ),
                action: .block()
            ))
        }

        // 3. Cosmetic selectors for cookie banners, newsletter prompts, and anti-adblock modals
        let annoyanceSelectors = [
            "#onetrust-consent-sdk, #onetrust-banner-sdk, .onetrust-pc-dark",
            ".cookie-banner, .cookie-notice, .cookie-consent, .cookie-law-info-bar, [id*='cookie-law']",
            "[id*='sp_message_container'], [class*='sp_message_container']",
            ".qc-cmp2-container, .qc-cmp-ui",
            "[class*='didomi-popup'], [id*='didomi-notice']",
            ".iubenda-cs-banner, .iubenda-banner",
            ".cmpbox, .evidon-banner",
            "[class*='newsletter-popup'], [id*='newsletter-popup'], .email-signup-modal, .omnisend-form-wrapper",
            ".adblock-overlay, [id*='adblock-modal'], .adblock-notice, .sp-message-open"
        ]
        for selector in annoyanceSelectors {
            rules.append(ContentBlockerRule(
                trigger: ContentBlockerTrigger(urlFilter: ".*", unlessDomain: unless),
                action: .cssDisplayNone(selector: selector)
            ))
        }

        rules.append(makeCloudflareChallengeExceptionRule(unlessDomain: unless))
        return ContentBlockerList(
            identifier: "lid-annoyance-blocking",
            name: "LID Annoyance & Cookie Notice Protection",
            version: "1.0",
            rules: rules
        )
    }

    /// Narrowly scoped exemption so Cloudflare Turnstile / Managed Challenge
    /// resources (`challenges.cloudflare.com`) are not blocked by privacy rules without
    /// whitelisting the host website itself.
    /// Uses simple WebKit-compatible regex syntax (no grouping/alternation).
    public static func makeCloudflareChallengeExceptionRule(unlessDomain: [String]? = nil) -> ContentBlockerRule {
        ContentBlockerRule(
            trigger: ContentBlockerTrigger(
                urlFilter: "^https?://[^/]*challenges\\.cloudflare\\.com/",
                unlessDomain: unlessDomain
            ),
            action: ContentBlockerAction(type: .ignorePreviousRules)
        )
    }

    /// Third-party cookie blocking rule (Milestone B.2).
    public static func makeThirdPartyCookieBlockList(whitelistedDomains: [String] = []) -> ContentBlockerList {
        let unless = whitelistedDomains.isEmpty ? nil : whitelistedDomains
        let rule = ContentBlockerRule(
            trigger: ContentBlockerTrigger(
                urlFilter: ".*",
                loadType: [.thirdParty],
                unlessDomain: unless
            ),
            action: .blockCookies()
        )
        return ContentBlockerList(
            identifier: "lid-third-party-cookies",
            name: "LID Third-Party Cookie Blocker",
            version: "1.0",
            rules: [rule, makeCloudflareChallengeExceptionRule(unlessDomain: unless)]
        )
    }

    /// Global cookie blocking rule (Milestone B.2).
    public static func makeAllCookieBlockList(whitelistedDomains: [String] = []) -> ContentBlockerList {
        let unless = whitelistedDomains.isEmpty ? nil : whitelistedDomains
        let rule = ContentBlockerRule(
            trigger: ContentBlockerTrigger(
                urlFilter: ".*",
                unlessDomain: unless
            ),
            action: .blockCookies()
        )
        return ContentBlockerList(
            identifier: "lid-all-cookies",
            name: "LID All Cookie Blocker",
            version: "1.0",
            rules: [rule, makeCloudflareChallengeExceptionRule(unlessDomain: unless)]
        )
    }

    /// Native WebKit content-blocking rule list evaluated inside `LocalDOMWindow.cpp`
    /// before window creation, preventing popup attempts from triggering fullscreen exit.
    public static func makeFullscreenPopupBlockList() -> ContentBlockerList {
        let rule = ContentBlockerRule(
            trigger: ContentBlockerTrigger(
                urlFilter: ".*",
                resourceType: [.popup]
            ),
            action: .block()
        )
        return ContentBlockerList(
            identifier: "lid-fullscreen-popup-block",
            name: "LID Fullscreen Popup Blocker",
            version: "1.0",
            rules: [rule]
        )
    }
}

// MARK: - Domain Normalization & Whitelisting Helpers

public enum BrowserDomainMatcher {

    /// Extracts and normalizes a root or registered domain from a given URL or string.
    public static func normalizeDomain(_ raw: String) -> String {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: str), let host = url.host {
            str = host
        }
        if str.hasPrefix("www.") {
            str = String(str.dropFirst(4))
        }
        return str
    }

    /// Checks whether a given host or URL is contained in or a subdomain of a whitelisted domain list.
    public static func isDomainWhitelisted(_ hostOrURL: String, in whitelistedDomains: [String]) -> Bool {
        let domain = normalizeDomain(hostOrURL)
        guard !domain.isEmpty else { return false }

        for entry in whitelistedDomains {
            let normalizedEntry = normalizeDomain(entry)
            guard !normalizedEntry.isEmpty else { continue }
            if domain == normalizedEntry || domain.hasSuffix("." + normalizedEntry) {
                return true
            }
        }
        return false
    }
}

// MARK: - Native WebKit Content Blocker Manager

#if canImport(WebKit)
/// Central coordinator managing compilation, caching, and lifecycle attachment of Apple's `WKContentRuleListStore`.
@MainActor
public final class BrowserContentBlocker: ObservableObject {
    public static let adBlockListID = "lid-adblock-standard"
    public static let trackerBlockListID = "lid-tracker-protection"
    public static let annoyanceBlockListID = "lid-annoyance-blocking"
    public static let thirdPartyCookieBlockListID = "lid-third-party-cookies"
    public static let allCookieBlockListID = "lid-all-cookies"
    public static let fullscreenPopupBlockListID = "lid-fullscreen-popup-block"

    @Published public private(set) var isCompiling: Bool = false
    @Published public private(set) var compiledRuleLists: [String: WKContentRuleList] = [:]
    @Published public private(set) var registeredCustomLists: [String: ContentBlockerList] = [:]
    @Published public private(set) var lastCompilationError: String? = nil
    private let customRuleListStore: WKContentRuleListStore?

    public init(ruleListStore: WKContentRuleListStore? = nil) {
        self.customRuleListStore = ruleListStore
    }

    // MARK: - Rule Compilation & Preparation

    /// Pre-compiles built-in rule lists into WebKit's native store and caches them in memory.
    public func prepareRuleLists(whitelistedDomains: [String] = []) async {
        isCompiling = true
        lastCompilationError = nil
        defer { isCompiling = false }

        let builtInLists: [(String, ContentBlockerList)] = [
            (Self.adBlockListID, ContentBlockerDefaultRules.makeAdBlockList(whitelistedDomains: whitelistedDomains)),
            (Self.trackerBlockListID, ContentBlockerDefaultRules.makeTrackerBlockList(whitelistedDomains: whitelistedDomains)),
            (Self.annoyanceBlockListID, ContentBlockerDefaultRules.makeAnnoyanceBlockList(whitelistedDomains: whitelistedDomains)),
            (Self.thirdPartyCookieBlockListID, ContentBlockerDefaultRules.makeThirdPartyCookieBlockList(whitelistedDomains: whitelistedDomains)),
            (Self.allCookieBlockListID, ContentBlockerDefaultRules.makeAllCookieBlockList(whitelistedDomains: whitelistedDomains)),
            (Self.fullscreenPopupBlockListID, ContentBlockerDefaultRules.makeFullscreenPopupBlockList())
        ]

        for (identifier, list) in builtInLists {
            do {
                let json = try list.jsonString()
                let compiled = try await compileRuleList(identifier: identifier, json: json)
                compiledRuleLists[identifier] = compiled
            } catch {
                lastCompilationError = error.localizedDescription
                PipelineLogger.shared.log("[BrowserContentBlocker] Failed to compile \(identifier): \(error.localizedDescription)")
            }
        }

        for (id, customList) in registeredCustomLists {
            do {
                let customJSON = try customList.jsonString()
                let compiled = try await compileRuleList(identifier: id, json: customJSON)
                compiledRuleLists[id] = compiled
            } catch {
                lastCompilationError = error.localizedDescription
                PipelineLogger.shared.log("[BrowserContentBlocker] Failed to compile custom \(id): \(error.localizedDescription)")
            }
        }
    }

    /// Compiles an individual rule list using the configured store or `WKContentRuleListStore.default()`.
    private func compileRuleList(identifier: String, json: String) async throws -> WKContentRuleList {
        guard let store = customRuleListStore ?? WKContentRuleListStore.default() else {
            throw NSError(domain: "BrowserContentBlocker", code: 2, userInfo: [NSLocalizedDescriptionKey: "WKContentRuleListStore is unavailable on this device."])
        }

        return try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { ruleList, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let ruleList = ruleList {
                    continuation.resume(returning: ruleList)
                } else {
                    continuation.resume(throwing: NSError(domain: "BrowserContentBlocker", code: 3, userInfo: [NSLocalizedDescriptionKey: "Unknown error compiling content rule list"]))
                }
            }
        }
    }

    // MARK: - WebKit Configuration Lifecycle Attachment

    /// Attaches or removes the native WebKit `resource-type: ["popup"]` rule list
    /// during element fullscreen without disturbing any other active content blocker lists.
    public func setFullscreenPopupBlockingEnabled(
        _ enabled: Bool,
        on userContentController: WKUserContentController
    ) {
        if enabled {
            if let existing = compiledRuleLists[Self.fullscreenPopupBlockListID] {
                userContentController.add(existing)
                PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Attached native popup block rule list (\(Self.fullscreenPopupBlockListID))")
            } else {
                Task { @MainActor [weak self, weak userContentController] in
                    guard let self, let userContentController else { return }
                    do {
                        let json = try ContentBlockerDefaultRules.makeFullscreenPopupBlockList().jsonString()
                        let compiled = try await self.compileRuleList(identifier: Self.fullscreenPopupBlockListID, json: json)
                        self.compiledRuleLists[Self.fullscreenPopupBlockListID] = compiled
                        if LIDOrientationManager.shared.isWebFullscreenActive {
                            userContentController.add(compiled)
                            PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Compiled & attached native popup block rule list (\(Self.fullscreenPopupBlockListID))")
                        }
                    } catch {
                        PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Failed to compile native popup block rule list: \(error.localizedDescription)")
                    }
                }
            }
        } else if let existing = compiledRuleLists[Self.fullscreenPopupBlockListID] {
            userContentController.remove(existing)
            PipelineLogger.shared.log(stage: .browser, message: "[FullscreenDiag] Removed native popup block rule list (\(Self.fullscreenPopupBlockListID))")
        }
    }

    /// Injects active content rule lists into a `WKWebViewConfiguration` with granular multi-list selection.
    public func apply(
        to configuration: WKWebViewConfiguration,
        isAdBlockerEnabled: Bool,
        isTrackerBlockerEnabled: Bool,
        isAnnoyanceBlockerEnabled: Bool,
        cookiePolicy: BrowserCookiePolicy,
        isCurrentDomainWhitelisted: Bool
    ) {
        let userContentController = configuration.userContentController
        userContentController.removeAllContentRuleLists()

        guard !isCurrentDomainWhitelisted else { return }

        if isAdBlockerEnabled, let list = compiledRuleLists[Self.adBlockListID] {
            userContentController.add(list)
        }
        if isTrackerBlockerEnabled, let list = compiledRuleLists[Self.trackerBlockListID] {
            userContentController.add(list)
        }
        if isAnnoyanceBlockerEnabled, let list = compiledRuleLists[Self.annoyanceBlockListID] {
            userContentController.add(list)
        }

        switch cookiePolicy {
        case .allowAll:
            break
        case .blockThirdParty:
            if let list = compiledRuleLists[Self.thirdPartyCookieBlockListID] {
                userContentController.add(list)
            }
        case .blockAll:
            if let list = compiledRuleLists[Self.allCookieBlockListID] {
                userContentController.add(list)
            }
        }

        for (id, _) in registeredCustomLists {
            if let list = compiledRuleLists[id] {
                userContentController.add(list)
            }
        }
    }

    /// Legacy overload for backward compatibility.
    public func apply(
        to configuration: WKWebViewConfiguration,
        isEnabled: Bool,
        isCurrentDomainWhitelisted: Bool
    ) {
        apply(
            to: configuration,
            isAdBlockerEnabled: isEnabled,
            isTrackerBlockerEnabled: isEnabled,
            isAnnoyanceBlockerEnabled: isEnabled,
            cookiePolicy: isEnabled ? .blockThirdParty : .allowAll,
            isCurrentDomainWhitelisted: isCurrentDomainWhitelisted
        )
    }

    /// Dynamically updates content rules for a live `WKWebView` instance with multi-list controls.
    public func update(
        for webView: WKWebView,
        isAdBlockerEnabled: Bool,
        isTrackerBlockerEnabled: Bool,
        isAnnoyanceBlockerEnabled: Bool,
        cookiePolicy: BrowserCookiePolicy,
        isCurrentDomainWhitelisted: Bool
    ) {
        apply(
            to: webView.configuration,
            isAdBlockerEnabled: isAdBlockerEnabled,
            isTrackerBlockerEnabled: isTrackerBlockerEnabled,
            isAnnoyanceBlockerEnabled: isAnnoyanceBlockerEnabled,
            cookiePolicy: cookiePolicy,
            isCurrentDomainWhitelisted: isCurrentDomainWhitelisted
        )
    }

    /// Legacy overload for backward compatibility.
    public func update(
        for webView: WKWebView,
        isEnabled: Bool,
        isCurrentDomainWhitelisted: Bool
    ) {
        update(
            for: webView,
            isAdBlockerEnabled: isEnabled,
            isTrackerBlockerEnabled: isEnabled,
            isAnnoyanceBlockerEnabled: isEnabled,
            cookiePolicy: isEnabled ? .blockThirdParty : .allowAll,
            isCurrentDomainWhitelisted: isCurrentDomainWhitelisted
        )
    }

    // MARK: - Extensible Filter Lists (Future Updates & Subscriptions)

    /// Registers a custom EasyList/ABP text blocklist or community URL feed.
    public func registerCustomEasyList(identifier: String, name: String, rawText: String) async throws {
        let parsed = EasyListRuleConverter.convert(text: rawText, identifier: identifier, name: name)
        registeredCustomLists[identifier] = parsed
        let json = try parsed.jsonString()
        let compiled = try await compileRuleList(identifier: identifier, json: json)
        compiledRuleLists[identifier] = compiled
    }

    /// Registers custom JSON rules directly.
    public func registerCustomJSONList(identifier: String, name: String, json: String) async throws {
        let compiled = try await compileRuleList(identifier: identifier, json: json)
        compiledRuleLists[identifier] = compiled
    }

    /// Removes a custom rule list.
    public func removeCustomList(identifier: String) async {
        registeredCustomLists.removeValue(forKey: identifier)
        compiledRuleLists.removeValue(forKey: identifier)
        if let store = WKContentRuleListStore.default() {
            _ = await tryLoggedAsync({ try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                store.removeContentRuleList(forIdentifier: identifier) { error in
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            } })
        }
    }
}
#else
@MainActor
public final class BrowserContentBlocker: ObservableObject {
    public static let adBlockListID = "lid-adblock-standard"
    public static let trackerBlockListID = "lid-tracker-protection"
    public static let annoyanceBlockListID = "lid-annoyance-blocking"
    public static let thirdPartyCookieBlockListID = "lid-third-party-cookies"
    public static let allCookieBlockListID = "lid-all-cookies"
    public static let fullscreenPopupBlockListID = "lid-fullscreen-popup-block"
    public init() {}
    public func prepareRuleLists(whitelistedDomains: [String] = []) async {}
}
#endif

// MARK: - Redirect & Popup Confirmation Models

/// Identifies the motivation for asking user confirmation on a redirect or popup.
public enum BrowserRedirectReason: String, Sendable, Equatable, Codable {
    case automaticWindowOpen = "JavaScript opened a new window"
    case automaticCrossDomainRedirect = "Automatic cross-domain redirect"
    case suspiciousExternalRedirect = "Suspicious external website redirect"
    case externalAppScheme = "External application request"
}

/// A structured model describing a redirect or popup event awaiting user confirmation.
public struct BrowserRedirectPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let destinationURL: URL
    public let originURL: URL?
    public let sourceTabID: UUID?
    public let reason: BrowserRedirectReason
    public let isSuspicious: Bool

    public init(
        id: UUID = UUID(),
        destinationURL: URL,
        originURL: URL?,
        sourceTabID: UUID? = nil,
        reason: BrowserRedirectReason,
        isSuspicious: Bool
    ) {
        self.id = id
        self.destinationURL = destinationURL
        self.originURL = originURL
        self.sourceTabID = sourceTabID
        self.reason = reason
        self.isSuspicious = isSuspicious
    }

    public var destinationHost: String {
        guard let host = destinationURL.host, !host.isEmpty else {
            return destinationURL.absoluteString
        }
        return host
    }

    public var originHost: String {
        guard let host = originURL?.host, !host.isEmpty else {
            return "Current Website"
        }
        return host
    }
}

/// The actionable disposition for a web navigation action or popup request.
public enum BrowserNavigationDecision: Equatable, Sendable {
    case allowSameTab
    case openInNewTab
    case blockPopunder
    case promptConfirmation(reason: BrowserRedirectReason, isSuspicious: Bool)
    case promptExternalScheme(isSuspicious: Bool)
}

// MARK: - Popup & Aggressive Navigation Policy Evaluator

public enum BrowserPopupPolicyEvaluator {

    /// Determines whether a `createWebViewWith` popup or secondary window should be allowed.
    /// Unsolicited script popups and ad triggers are rejected when the blocker is enabled.
    public static func shouldAllowPopup(
        navigationType: Int,
        isUserInitiated: Bool,
        targetFrameIsNil: Bool,
        isPopupBlockerEnabled: Bool
    ) -> Bool {
        guard isPopupBlockerEnabled else {
            return true // Blocker disabled: default WebKit behaviour
        }

        // Link clicks explicitly triggered by user tap (navigationType == 0)
        if navigationType == 0 && isUserInitiated {
            return true
        }

        // Disallow unsolicited window.open or target=_blank script popups
        if targetFrameIsNil && !isUserInitiated {
            return false
        }

        return false
    }

    /// Evaluates whether a redirect URL represents an aggressive external app-store hijack or scheme spam.
    public static func isSuspiciousExternalRedirect(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }

        // Allowed standard web schemes
        if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" || scheme == "magnet" {
            return false
        }

        // Aggressive app store hijacks often executed without user consent
        let suspiciousSchemes = ["itms-appss", "itms-services", "facetime", "sms", "tel"]
        return suspiciousSchemes.contains(scheme)
    }

    /// Checks whether a host belongs to known aggressive ad or popunder networks.
    public static func isKnownAdOrPopunderDomain(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        let knownAdPatterns = [
            "doubleclick",
            "googleadservices",
            "googlesyndication",
            "adservice.google",
            "taboola",
            "outbrain",
            "popads",
            "propellerads",
            "exoclick",
            "adsterra",
            "popcash",
            "trafficjunky",
            "clickadu",
            "yllix",
            "mgid",
            "revcontent",
            "criteo",
            "adnxs",
            "openx",
            "rubiconproject",
            "pubmatic",
            "zergnet",
            "popunder",
            "juicyads",
            "adskeeper",
            "hilltopads",
            "monetag",
            "galaksion",
            "onclickalgo",
            "onclicka",
            "acscdn",
            "adtng",
            "trafficstars",
            "admaven",
            "ad-maven",
            "adcash",
            "bidvertiser",
            "revpush",
            "pushance",
            "a-ads",
            "coinzilla",
            "bitmedia",
            "exosrv",
            "realsrv",
            "magsrv",
            "betteradsystem",
            "highperformanceformat",
            "profitablecpmrate",
            "effectivegatecpm",
            "topcreativeformat",
            "popmyads",
            "popvertising",
            "ero-advertising",
            "plugrush",
            "tsyndicate",
            "aarems.org",
            "valuesuffering.com",
            "welcomingexpulsion.com",
            "bertapert.com",
            "bidgear",
            "twinrdsrv",
            "tclckrlu",
            "heatherfield.click",
            "cloverhaven.club",
            "dzqxwy",
            "1xbet",
            "melbet",
            "mostbet"
        ]
        for pattern in knownAdPatterns {
            if host.contains(pattern) {
                return true
            }
        }
        return false
    }

    /// Checks whether two URLs belong to the same registered site or domain hierarchy.
    public static func isSameSite(currentURL: URL?, destinationURL: URL) -> Bool {
        guard let currentURL = currentURL,
              let currentHost = currentURL.host?.lowercased(),
              !currentHost.isEmpty,
              currentURL.scheme != "about" else {
            // Initial load or blank page
            return true
        }

        guard let destHost = destinationURL.host?.lowercased(), !destHost.isEmpty else {
            return true
        }

        let normCurrent = BrowserDomainMatcher.normalizeDomain(currentHost)
        let normDest = BrowserDomainMatcher.normalizeDomain(destHost)

        if normCurrent == normDest {
            return true
        }

        if normDest.hasSuffix("." + normCurrent) || normCurrent.hasSuffix("." + normDest) {
            return true
        }

        return false
    }

    private static func redirectTargetIdentifier(for url: URL) -> String {
        if let host = url.host, !host.isEmpty {
            return host
        }
        return url.absoluteString
    }

    /// Determines whether a popup/new-tab request should be treated as genuinely user-initiated.
    /// Does not treat WebKit's `navigationType == .linkActivated` (0) alone as proof of user intent
    /// for cross-domain popups unless the target domain is explicitly allowed.
    public static func isGenuineUserInitiatedPopup(
        navigationType: Int,
        destinationURL: URL?,
        currentURL: URL?,
        redirectAllowedDomains: [String] = []
    ) -> Bool {
        guard navigationType == 0, let destinationURL = destinationURL else {
            return false
        }

        if isKnownAdOrPopunderDomain(host: destinationURL.host) {
            return false
        }

        let target = redirectTargetIdentifier(for: destinationURL)
        if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectAllowedDomains) {
            return true
        }

        return isSameSite(currentURL: currentURL, destinationURL: destinationURL)
    }

    /// Checks whether a URL carries standard OAuth 2.0, OpenID Connect, or SAML protocol
    /// request structure. Intentionally does NOT match generic keywords like `/login`,
    /// `/signin`, `/auth`, or `/oauth` in the URL path alone.
    public static func hasOAuthOrOIDCRequestStructure(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return false
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              !items.isEmpty else {
            return false
        }
        var params: [String: String] = [:]
        for item in items {
            let key = item.name.lowercased()
            if params[key] == nil, let value = item.value {
                params[key] = value
            }
        }
        if params["samlrequest"] != nil {
            return true
        }
        let hasClientID = !(params["client_id"] ?? "").isEmpty
        let hasRedirectURI = !(params["redirect_uri"] ?? "").isEmpty
        let responseType = (params["response_type"] ?? "").lowercased()
        let hasValidResponseType = responseType.contains("code") || responseType.contains("id_token") || responseType.contains("token")
        let scope = (params["scope"] ?? "").lowercased()
        let hasOpenIDScope = scope.split(whereSeparator: { $0.isWhitespace || $0 == "+" || $0 == "," }).contains("openid")
        let hasProtocolProof = !(params["state"] ?? "").isEmpty || !(params["nonce"] ?? "").isEmpty || !(params["code_challenge"] ?? "").isEmpty

        if hasClientID && hasValidResponseType {
            return true
        }
        if hasRedirectURI && (hasClientID || hasProtocolProof) {
            return true
        }
        if hasOpenIDScope && (hasClientID || hasRedirectURI) {
            return true
        }
        return false
    }

    /// Evaluates whether a popup request is a legitimate user-initiated authentication flow
    /// based on multiple independent signals (trusted gesture + protocol structure or blank
    /// popup launched from an auth control), without hardcoding provider domains or trusting
    /// bare URL keywords.
    public static func isAuthorizedAuthenticationPopup(
        destinationURL: URL?,
        currentURL: URL?,
        hasRecentTrustedGesture: Bool,
        isAuthControlGesture: Bool,
        redirectBlockedDomains: [String] = []
    ) -> Bool {
        guard hasRecentTrustedGesture else {
            return false
        }
        if let destinationURL {
            let target = redirectTargetIdentifier(for: destinationURL)
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) {
                return false
            }
            if isKnownAdOrPopunderDomain(host: destinationURL.host) {
                return false
            }
            if isSuspiciousExternalRedirect(url: destinationURL) {
                return false
            }
            let isBlank = destinationURL.absoluteString.lowercased() == "about:blank" || destinationURL.absoluteString.isEmpty
            if isBlank {
                return isAuthControlGesture
            }
            return hasOAuthOrOIDCRequestStructure(destinationURL)
        }
        // Empty/nil URL popup (e.g. window.open('')) is allowed only from a trusted auth control gesture.
        return isAuthControlGesture
    }

    /// Evaluates a `createWebViewWith` window.open or secondary window request.
    public static func evaluateWindowOpen(
        destinationURL: URL?,
        currentURL: URL?,
        isUserInitiated: Bool,
        isPopupBlockerEnabled: Bool,
        redirectBlockedDomains: [String] = [],
        redirectAllowedDomains: [String] = [],
        hasRecentTrustedGesture: Bool = false,
        isAuthControlGesture: Bool = false
    ) -> BrowserNavigationDecision {
        if !isUserInitiated, let destinationURL = destinationURL {
            let target = redirectTargetIdentifier(for: destinationURL)
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) {
                return .blockPopunder
            }
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectAllowedDomains) {
                return .openInNewTab
            }
        }

        if let destinationURL = destinationURL {
            let target = redirectTargetIdentifier(for: destinationURL)
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) {
                return .blockPopunder
            }
            if isKnownAdOrPopunderDomain(host: destinationURL.host) {
                return .blockPopunder
            }
        }

        // 0. Legitimate user-initiated OAuth / OIDC / SAML / SSO popup -> open natively
        //    without adding the destination to permanent Always Allow.
        if isAuthorizedAuthenticationPopup(
            destinationURL: destinationURL,
            currentURL: currentURL,
            hasRecentTrustedGesture: hasRecentTrustedGesture,
            isAuthControlGesture: isAuthControlGesture,
            redirectBlockedDomains: redirectBlockedDomains
        ) {
            return .openInNewTab
        }

        guard isPopupBlockerEnabled else {
            return isUserInitiated ? .openInNewTab : .allowSameTab
        }

        // 1. User clicked a legitimate link with target="_blank" -> Open in new tab
        if isUserInitiated {
            return .openInNewTab
        }

        // 2. Unsolicited script popup
        guard let destinationURL = destinationURL else {
            return .blockPopunder
        }

        // 3. Ad network popunder -> block
        if isKnownAdOrPopunderDomain(host: destinationURL.host) {
            return .blockPopunder
        }

        // 4. Suspicious redirect / external scheme -> prompt with warning
        if isSuspiciousExternalRedirect(url: destinationURL) {
            return .promptConfirmation(reason: .suspiciousExternalRedirect, isSuspicious: true)
        }

        // 5. JavaScript window.open -> prompt user for confirmation
        return .promptConfirmation(reason: .automaticWindowOpen, isSuspicious: false)
    }

    /// Named mirrors of Apple's `WKNavigationType` raw values.
    /// In WebKit, `.other` (JS redirects, meta refreshes, HTTP 3xx) is `-1`, NOT `5`.
    public enum BrowserWKNavigationType: Int, Sendable {
        case other = -1
        case linkActivated = 0
        case formSubmitted = 1
        case backForward = 2
        case reload = 3
        case formResubmitted = 4
    }

    /// Evaluates navigation requests inside `decidePolicyFor navigationAction`.
    public static func evaluateNavigation(
        destinationURL: URL,
        currentURL: URL?,
        navigationType: Int,
        isTargetFrameNil: Bool,
        isPopupBlockerEnabled: Bool,
        originChain: Set<String> = [],
        redirectBlockedDomains: [String] = [],
        redirectAllowedDomains: [String] = [],
        activeNavigationTarget: URL? = nil
    ) -> BrowserNavigationDecision {
        let scheme = destinationURL.scheme?.lowercased() ?? ""
        let target = redirectTargetIdentifier(for: destinationURL)

        // 1. External custom app scheme (e.g. tel:, sms:, itms-appss:, whatsapp:)
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" && scheme != "magnet" {
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) {
                return .blockPopunder
            }
            if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectAllowedDomains) {
                return .allowSameTab
            }
            let isSuspicious = isSuspiciousExternalRedirect(url: destinationURL)
            return .promptExternalScheme(isSuspicious: isSuspicious)
        }

        // 2. User-initiated link click (navigationType == 0 is .linkActivated)
        if navigationType == BrowserWKNavigationType.linkActivated.rawValue {
            if isPopupBlockerEnabled {
                if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) ||
                    isKnownAdOrPopunderDomain(host: destinationURL.host) {
                    return .blockPopunder
                }
            }
            if isTargetFrameNil {
                if !isPopupBlockerEnabled ||
                    BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectAllowedDomains) ||
                    isSameSite(currentURL: currentURL, destinationURL: destinationURL) {
                    return .openInNewTab
                }
                let isSuspicious = isSuspiciousExternalRedirect(url: destinationURL)
                return .promptConfirmation(
                    reason: isSuspicious ? .suspiciousExternalRedirect : .automaticWindowOpen,
                    isSuspicious: isSuspicious
                )
            }
            return .allowSameTab
        }

        // 3. Back/Forward (2), Reload (3), or form resubmission (4) -> allow normally.
        //    `.other` (-1) is WebKit's real raw value for JS redirects, meta refreshes, and HTTP 3xx.
        //    Also inspect cross-domain `.other` (-1) and legacy `5` values so all automatic redirects
        //    pass through steps 4–9 below.
        let navKind = BrowserWKNavigationType(rawValue: navigationType)
        if navKind == .backForward || navKind == .reload || navKind == .formSubmitted || navKind == .formResubmitted {
            return .allowSameTab
        }
        guard navKind == .other else {
            return .allowSameTab
        }

        // 3.5. Explicit user-initiated address bar navigation target (same-site match)
        if let activeNavigationTarget,
           isSameSite(currentURL: activeNavigationTarget, destinationURL: destinationURL) {
            return .allowSameTab
        }

        // 4. Initial load or blank page -> always allow without prompting
        guard let currentURL = currentURL,
              let currentHost = currentURL.host,
              !currentHost.isEmpty,
              currentURL.scheme != "about" else {
            return .allowSameTab
        }

        // 4.5. User-configured permanent redirect rules (blocklist / allowlist)
        if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectBlockedDomains) {
            return .blockPopunder
        }
        if BrowserDomainMatcher.isDomainWhitelisted(target, in: redirectAllowedDomains) {
            return .allowSameTab
        }

        // If popup blocker is disabled, allow navigation
        guard isPopupBlockerEnabled else {
            return .allowSameTab
        }

        // 5. Ad network redirect or popunder -> block
        if isKnownAdOrPopunderDomain(host: destinationURL.host) {
            return .blockPopunder
        }

        // 6. Same site / subdomain navigation -> allow
        if isSameSite(currentURL: currentURL, destinationURL: destinationURL) {
            return .allowSameTab
        }

        // 7. Legitimate auth/return navigation (matches an origin in the active tab's chain)
        if let destHost = destinationURL.host {
            let normDest = BrowserDomainMatcher.normalizeDomain(destHost)
            for origin in originChain {
                let normOrigin = BrowserDomainMatcher.normalizeDomain(origin)
                if normDest == normOrigin || normDest.hasSuffix("." + normOrigin) {
                    return .allowSameTab
                }
            }
        }

        // 8. Suspicious redirect -> prompt with warning
        if isSuspiciousExternalRedirect(url: destinationURL) {
            return .promptConfirmation(reason: .suspiciousExternalRedirect, isSuspicious: true)
        }

        // 9. Unsolicited cross-domain redirect -> ask for confirmation
        return .promptConfirmation(reason: .automaticCrossDomainRedirect, isSuspicious: false)
    }
}
