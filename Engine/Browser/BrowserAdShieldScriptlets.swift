import Foundation
#if canImport(WebKit)
import WebKit
#endif

/// Brave-style cosmetic and JSON-pruning scriptlets injected at document start
/// to block first-party/inline ads (including YouTube player ads) and anti-adblock bait.
public enum BrowserAdShieldScriptlets {
    /// Generates the JavaScript payload for the given whitelisted domains.
    public static func makeScriptSource(whitelistedDomains: [String] = []) -> String {
        let normalized = whitelistedDomains
            .map { BrowserDomainMatcher.normalizeDomain($0) }
            .filter { !$0.isEmpty }
        let jsonArrayData = (tryLogged({ try JSONSerialization.data(withJSONObject: normalized, options: []) })) ?? Data("[]".utf8)
        let whitelistJSON = String(data: jsonArrayData, encoding: .utf8) ?? "[]"

        return """
        (function() {
            'use strict';
            if (window.__lidAdShieldInstalled) return;
            window.__lidAdShieldInstalled = true;

            var whitelist = \(whitelistJSON);
            var host = (window.location && window.location.hostname ? window.location.hostname : '').toLowerCase();
            if (host.indexOf('www.') === 0) host = host.slice(4);
            // Never interfere with Cloudflare Turnstile / Managed Challenge iframes
            if (host === 'challenges.cloudflare.com' || host.slice(-26) === '.challenges.cloudflare.com') {
                return;
            }
            for (var i = 0; i < whitelist.length; i++) {
                var w = whitelist[i];
                if (host === w || (host.length > w.length && host.slice(-w.length - 1) === '.' + w)) {
                    return;
                }
            }

            // Neutralize common anti-adblock bait globals & Adsterra atOptions
            try {
                Object.defineProperty(window, 'canRunAds', { get: function() { return true; }, set: function() {}, configurable: true });
                Object.defineProperty(window, 'isAdBlockActive', { get: function() { return false; }, set: function() {}, configurable: true });
                Object.defineProperty(window, 'atOptions', { get: function() { return undefined; }, set: function() {}, configurable: true });
            } catch (e) {}

            // Universal Brave/Firefox-style popup, popunder, and clickjacking ad shields
            (function installUniversalPopupShield() {
                var adUrlPattern = /(doubleclick|googlesyndication|googleadservices|popads|propellerads|exoclick|adsterra|popcash|clickadu|yllix|mgid|revcontent|juicyads|adskeeper|hilltopads|monetag|galaksion|onclicka|trafficstars|admaven|ad-maven|adcash|exosrv|realsrv|magsrv|tsyndicate|adtng|acscdn|bidvertiser|bidgear|twinrdsrv|plugrush|a-ads|coinzilla|bitmedia|highperformanceformat|profitablecpmrate|effectivegatecpm|topcreativeformat|tclckrlu|heatherfield\\.click|cloverhaven\\.club|aarems\\.org|valuesuffering\\.com|welcomingexpulsion\\.com|bertapert\\.com|\\/[a-f0-9]{32}\\/invoke\\.js|popunder|exo_cid=|zoneid=|1xbet|melbet|mostbet)/i;
                var lastTrustedClickTime = 0;
                document.addEventListener('pointerdown', function(ev) {
                    if (ev && ev.isTrusted) { lastTrustedClickTime = Date.now(); }
                }, true);

                // 1. Guard window.open against unsolicited popunders & about:blank ad tabs
                if (typeof window.open === 'function') {
                    var origOpen = window.open;
                    window.open = function(url, target, features) {
                        var strUrl = (url === undefined || url === null) ? '' : String(url).trim();
                        var hasRecentTrustedGesture = (Date.now() - lastTrustedClickTime) < 600;
                        if (!strUrl || strUrl === 'about:blank' || adUrlPattern.test(strUrl) || !hasRecentTrustedGesture) {
                            return { closed: false, focus: function(){}, blur: function(){}, close: function(){}, document: { write: function(){}, close: function(){} }, location: { href: strUrl } };
                        }
                        return origOpen.apply(this, arguments);
                    };
                }

                // 2. Block synthetic detached <a target="_blank">.click() popunders
                if (typeof HTMLAnchorElement !== 'undefined' && HTMLAnchorElement.prototype && typeof HTMLAnchorElement.prototype.click === 'function') {
                    var origAnchorClick = HTMLAnchorElement.prototype.click;
                    HTMLAnchorElement.prototype.click = function() {
                        var href = this.href || '';
                        var isDetached = !this.isConnected;
                        if ((this.target === '_blank' && isDetached) || adUrlPattern.test(href)) {
                            return;
                        }
                        return origAnchorClick.apply(this, arguments);
                    };
                }

                // 3. Cosmetic CSS for known ad containers & ad network iframes
                function injectCosmeticCSS() {
                    try {
                        if (document.getElementById('__lid_cosmetic_ad_css')) return;
                        var style = document.createElement('style');
                        style.id = '__lid_cosmetic_ad_css';
                        style.textContent = [
                            'ins.adsbygoogle, .adsbygoogle, [data-ad-slot], .exo-ipp, .exo_wrapper, [id^="exo_"], [data-exo], .popunder,',
                            '[class*="sticky-ad"], [id*="sticky-ad"], [class*="floating-ad"], [id*="floating-ad"],',
                            'iframe[src*="doubleclick"], iframe[src*="googlesyndication"],',
                            'iframe[src*="exoclick"], iframe[src*="exosrv"], iframe[src*="realsrv"], iframe[src*="magsrv"],',
                            'iframe[src*="tsyndicate"], iframe[src*="adtng"], iframe[src*="trafficstars"], iframe[src*="juicyads"],',
                            'iframe[src*="adsterra"], iframe[src*="propellerads"], iframe[src*="a-ads"], iframe[src*="bidgear"],',
                            'iframe[src*="hilltopads"], iframe[src*="monetag"], iframe[src*="admaven"], iframe[src*="adcash"],',
                            'iframe[src*="adskeeper"], iframe[src*="mgid"]',
                            '{ display: none !important; visibility: hidden !important; pointer-events: none !important; height: 0 !important; }'
                        ].join(' ');
                        (document.head || document.documentElement).appendChild(style);
                    } catch (e) {}
                }

                function hideAdElement(el) {
                    if (!el || !el.style) return;
                    el.style.setProperty('display', 'none', 'important');
                    el.style.setProperty('visibility', 'hidden', 'important');
                    el.style.setProperty('pointer-events', 'none', 'important');
                }

                function isCrossOriginAdURL(rawHref) {
                    if (!rawHref) return false;
                    if (adUrlPattern.test(rawHref)) return true;
                    try {
                        var parsed = new URL(rawHref, window.location.href);
                        if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false;
                        var h = parsed.hostname.toLowerCase();
                        if (h === host || (h.length > host.length && h.slice(-host.length - 1) === '.' + host)) {
                            return false;
                        }
                        if (/\\.(click|club|top|xyz|buzz|icu|cyou|cfd|sbs|pw)$/i.test(h) && /[?&](click|cid|zone|sub|tid|aff|ref|id)=/i.test(parsed.search)) {
                            return true;
                        }
                    } catch (e) {}
                    return false;
                }

                // 4. Neutralize invisible full-screen clickjacking overlays
                function scrubClickjackOverlays() {
                    try {
                        var vw = window.innerWidth || 0;
                        var vh = window.innerHeight || 0;
                        if (vw <= 0 || vh <= 0) return;
                        var candidates = document.querySelectorAll('a[target="_blank"], div[style*="fixed"], div[style*="absolute"]');
                        for (var i = 0; i < candidates.length; i++) {
                            var el = candidates[i];
                            if (!el || el.__lidCheckedSafe) continue;
                            var cs = window.getComputedStyle(el);
                            if (cs.position !== 'fixed' && cs.position !== 'absolute') continue;
                            var rect = el.getBoundingClientRect();
                            var coversLargeArea = rect.width >= vw * 0.65 && rect.height >= vh * 0.55;
                            if (!coversLargeArea) continue;
                            var isInvisible = cs.opacity === '0' || cs.visibility === 'hidden' || (cs.backgroundColor === 'rgba(0, 0, 0, 0)' && el.children.length === 0 && (el.textContent || '').trim() === '');
                            var z = parseInt(cs.zIndex, 10);
                            if (isInvisible && (isNaN(z) || z >= 10)) {
                                hideAdElement(el);
                            }
                        }
                    } catch (e) {}
                }

                // 5. Hide aggressive inline banner ads, bottom sticky ad bars, and floating reward/promo overlays
                function scrubAdBannersAndFloatingWidgets() {
                    try {
                        var vw = window.innerWidth || 0;
                        var vh = window.innerHeight || 0;
                        if (vw <= 0 || vh <= 0) return;

                        // 5a. Hide iframes pointing to known ad networks or standard third-party ad banner sizes
                        var iframes = document.querySelectorAll('iframe');
                        for (var i = 0; i < iframes.length; i++) {
                            var frame = iframes[i];
                            var src = frame.getAttribute('src') || '';
                            if (frame.__lidLastSrc === src && src !== '') continue;
                            frame.__lidLastSrc = src;
                            if (adUrlPattern.test(src) || (src && isCrossOriginAdURL(src))) {
                                hideAdElement(frame);
                                continue;
                            }
                            var frect = frame.getBoundingClientRect();
                            var isStandardBannerSize = (frect.width === 728 && frect.height === 90) ||
                                (frect.width === 320 && (frect.height === 50 || frect.height === 100)) ||
                                (frect.width === 300 && (frect.height === 250 || frect.height === 50)) ||
                                (frect.width === 468 && frect.height === 60) ||
                                (frect.width === 160 && frect.height === 600);
                            if (isStandardBannerSize && !frame.closest('video, .player, #player')) {
                                try {
                                    var fUrl = new URL(src, window.location.href);
                                    if (fUrl.hostname.toLowerCase() !== host && !fUrl.hostname.toLowerCase().endsWith('.' + host)) {
                                        hideAdElement(frame);
                                    }
                                } catch (e) {}
                            }
                        }

                        // 5b. Hide explicit ad-network anchor banners (and their tight wrapper if ad-only)
                        var links = document.querySelectorAll('a[href]');
                        for (var j = 0; j < links.length; j++) {
                            var a = links[j];
                            var href = a.getAttribute('href') || '';
                            if (a.__lidLastHref === href && href !== '') continue;
                            a.__lidLastHref = href;
                            var isCrossOriginBanner = false;
                            if (isCrossOriginAdURL(href)) {
                                isCrossOriginBanner = true;
                            } else if (a.target === '_blank' && a.querySelector('img') !== null && (a.textContent || '').trim() === '') {
                                try {
                                    var aUrl = new URL(href, window.location.href);
                                    if (aUrl.hostname && aUrl.hostname.toLowerCase() !== host && !aUrl.hostname.toLowerCase().endsWith('.' + host)) {
                                        var imgRect = a.getBoundingClientRect();
                                        if (imgRect.width >= 200 && imgRect.height >= 40) {
                                            isCrossOriginBanner = true;
                                        }
                                    }
                                } catch (e) {}
                            }
                            if (isCrossOriginBanner) {
                                var hasMedia = a.querySelector('img, video, canvas, svg') !== null;
                                if (hasMedia || a.target === '_blank') {
                                    hideAdElement(a);
                                    var parent = a.parentElement;
                                    if (parent && parent.tagName !== 'BODY' && parent.tagName !== 'MAIN' && parent.children.length === 1) {
                                        var pcs = window.getComputedStyle(parent);
                                        if (pcs.position === 'fixed' || pcs.position === 'sticky' || /ad|banner|promo|sponsor|exo/i.test((parent.className || '') + ' ' + (parent.id || ''))) {
                                            hideAdElement(parent);
                                        }
                                    }
                                }
                            }
                        }

                        // 5c. Hide visible fixed/sticky bottom ad strips, floating corner/circular widgets, and promotional/reward overlays
                        var fixedNodes = document.querySelectorAll('div, section, aside, footer, ins');
                        for (var k = 0; k < fixedNodes.length; k++) {
                            var node = fixedNodes[k];
                            if (node.closest && node.closest('header, nav, video, .video-player, #player')) continue;
                            if (node.querySelector && node.querySelector('video') !== null) continue;
                            var ncs = window.getComputedStyle(node);
                            if (ncs.position !== 'fixed' && ncs.position !== 'sticky') continue;
                            var nrect = node.getBoundingClientRect();
                            if (nrect.width < 60 || nrect.height < 30) continue;

                            var hasExternalTargetBlank = false;
                            var nodeLinks = node.querySelectorAll('a[href]');
                            for (var m = 0; m < nodeLinks.length; m++) {
                                var nhref = nodeLinks[m].getAttribute('href') || '';
                                if (isCrossOriginAdURL(nhref)) {
                                    hasExternalTargetBlank = true;
                                    break;
                                }
                                if (nodeLinks[m].target === '_blank') {
                                    try {
                                        var nu = new URL(nhref, window.location.href);
                                        if (nu.hostname && nu.hostname.toLowerCase() !== host && !nu.hostname.toLowerCase().endsWith('.' + host)) {
                                            hasExternalTargetBlank = true;
                                            break;
                                        }
                                    } catch (e) {}
                                }
                            }

                            var isBottomStickyStrip = nrect.bottom >= vh - 16 && nrect.height <= 140 && nrect.width >= vw * 0.5;
                            var isFloatingCornerWidget = ncs.position === 'fixed' && (hasExternalTargetBlank || (node.querySelector('img') !== null && node.querySelector('span, button, svg') !== null && parseInt(ncs.zIndex, 10) >= 100 && nrect.width <= 260 && nrect.height <= 260 && nrect.left >= vw * 0.35));
                            var hasAdIframe = node.querySelector('iframe[src]') !== null && hasExternalTargetBlank;
                            var textLower = (node.textContent || '').toLowerCase();
                            var isRewardFloating = (textLower.indexOf('reward zone') !== -1 || textLower.indexOf('claim reward') !== -1 || textLower.indexOf('spin & win') !== -1) && nrect.width <= vw * 0.85 && nrect.height <= vh * 0.7;

                            if ((isBottomStickyStrip && (hasExternalTargetBlank || hasAdIframe || node.querySelector('img') !== null && node.querySelectorAll('a[href]').length > 0 && hasExternalTargetBlank)) || isFloatingCornerWidget || isRewardFloating) {
                                hideAdElement(node);
                            }
                        }
                    } catch (e) {}
                }

                var scrubScheduled = false;
                function runAllScrubbers() {
                    injectCosmeticCSS();
                    scrubClickjackOverlays();
                    scrubAdBannersAndFloatingWidgets();
                }

                if (document.readyState === 'loading') {
                    document.addEventListener('DOMContentLoaded', runAllScrubbers);
                } else {
                    runAllScrubbers();
                }
                if (document.documentElement) {
                    var overlayObserver = new MutationObserver(function() {
                        if (scrubScheduled) return;
                        scrubScheduled = true;
                        var schedule = window.requestAnimationFrame || function(cb) { return setTimeout(cb, 50); };
                        schedule(function() {
                            scrubScheduled = false;
                            runAllScrubbers();
                        });
                    });
                    overlayObserver.observe(document.documentElement, {
                        childList: true,
                        subtree: true,
                        attributes: true,
                        attributeFilter: ['src', 'href', 'class', 'id', 'style']
                    });
                }
            })();

            var isYouTube = host === 'youtube.com' || host.slice(-12) === '.youtube.com' || host === 'youtube-nocookie.com' || host.slice(-20) === '.youtube-nocookie.com';
            if (!isYouTube) return;

            function pruneYouTubeAds(obj) {
                if (!obj || typeof obj !== 'object') return obj;
                try {
                    if ('adPlacements' in obj) obj.adPlacements = [];
                    if ('playerAds' in obj) obj.playerAds = [];
                    if ('adSlots' in obj) obj.adSlots = [];
                    if ('adBreakHeartbeatParams' in obj) delete obj.adBreakHeartbeatParams;
                    if (obj.playerResponse && typeof obj.playerResponse === 'object') {
                        pruneYouTubeAds(obj.playerResponse);
                    }
                } catch (e) {}
                return obj;
            }

            // 1. Trap window.ytInitialPlayerResponse
            try {
                var _ytPlayerResp = window.ytInitialPlayerResponse;
                if (_ytPlayerResp) pruneYouTubeAds(_ytPlayerResp);
                Object.defineProperty(window, 'ytInitialPlayerResponse', {
                    get: function() { return _ytPlayerResp; },
                    set: function(val) { _ytPlayerResp = pruneYouTubeAds(val); },
                    configurable: true
                });
            } catch (e) {}

            // 2. Patch fetch() for /youtubei/v1/player and /youtubei/v1/next
            if (typeof window.fetch === 'function') {
                var origFetch = window.fetch;
                window.fetch = function(input, init) {
                    var url = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                    var promise = origFetch.apply(this, arguments);
                    if (url.indexOf('/youtubei/v1/player') !== -1 || url.indexOf('/youtubei/v1/next') !== -1) {
                        return promise.then(function(response) {
                            try {
                                var clone = response.clone();
                                return clone.json().then(function(json) {
                                    pruneYouTubeAds(json);
                                    return new Response(JSON.stringify(json), {
                                        status: response.status,
                                        statusText: response.statusText,
                                        headers: response.headers
                                    });
                                }).catch(function() { return response; });
                            } catch (e) {
                                return response;
                            }
                        });
                    }
                    return promise;
                };
            }

            // 3. Auto-skip & fast-forward residual YouTube player ad states
            function skipResidualAd() {
                try {
                    var player = document.querySelector('.html5-video-player');
                    if (player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'))) {
                        var video = player.querySelector('video');
                        if (video && isFinite(video.duration) && video.duration > 0) {
                            video.muted = true;
                            video.currentTime = video.duration;
                        }
                        var skipBtn = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern');
                        if (skipBtn && typeof skipBtn.click === 'function') {
                            skipBtn.click();
                        }
                    }
                } catch (e) {}
            }

            if (document.documentElement) {
                var observer = new MutationObserver(skipResidualAd);
                observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
            }
            setInterval(skipResidualAd, 500);
        })();
        """
    }

    #if canImport(WebKit)
    public static func makeUserScript(whitelistedDomains: [String] = []) -> WKUserScript {
        WKUserScript(
            source: makeScriptSource(whitelistedDomains: whitelistedDomains),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
    }
    #endif
}
