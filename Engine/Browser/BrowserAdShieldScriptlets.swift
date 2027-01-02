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
            // Never interfere with Cloudflare Turnstile / Managed Challenge pages or frames
            if (/(^|\\.)cloudflare\\.com$/.test(location.hostname) ||
                location.href.indexOf('__cf_chl') !== -1 ||
                location.pathname.indexOf('/cdn-cgi/') === 0) {
                return;
            }
            for (var i = 0; i < whitelist.length; i++) {
                var w = whitelist[i];
                if (host === w || (host.length > w.length && host.slice(-w.length - 1) === '.' + w)) {
                    return;
                }
            }

            // Neutralize common anti-adblock bait globals & detection libraries
            try {
                var defConst = function(name, val) {
                    try {
                        Object.defineProperty(window, name, {
                            get: function() { return val; },
                            set: function() {},
                            configurable: true
                        });
                    } catch (e) {}
                };
                defConst('canRunAds', true);
                defConst('isAdBlockActive', false);
                defConst('adsBlocked', false);
                defConst('adBlockEnabled', false);
                defConst('adblockDetected', false);
                defConst('__adblock_detected__', false);
                defConst('google_ad_status', 1);
                defConst('atOptions', undefined);

                var makeNoopDetector = function() {
                    return {
                        onDetected: function() { return this; },
                        onNotDetected: function(cb) { if (typeof cb === 'function') { try { cb(); } catch (e) {} } return this; },
                        check: function() { return false; },
                        emitEvent: function() { return this; },
                        clearEvent: function() { return this; },
                        setOption: function() { return this; }
                    };
                };
                ['fuckAdBlock', 'blockAdBlock', 'sniffAdBlock'].forEach(function(lib) {
                    if (!window[lib]) {
                        defConst(lib, makeNoopDetector());
                    }
                });
            } catch (e) {}

            // Universal Brave/Firefox-style popup, popunder, and clickjacking ad shields
            (function installUniversalPopupShield() {
                var adUrlPattern = /(doubleclick|googlesyndication|googleadservices|popads|propellerads|exoclick|adsterra|popcash|clickadu|yllix|mgid|revcontent|juicyads|adskeeper|hilltopads|monetag|galaksion|onclicka|trafficstars|admaven|ad-maven|adcash|exosrv|realsrv|magsrv|tsyndicate|adtng|acscdn|bidvertiser|bidgear|twinrdsrv|plugrush|a-ads|coinzilla|bitmedia|highperformanceformat|profitablecpmrate|effectivegatecpm|topcreativeformat|tclckrlu|heatherfield\\.click|cloverhaven\\.club|aarems\\.org|valuesuffering\\.com|welcomingexpulsion\\.com|bertapert\\.com|\\/[a-f0-9]{32}\\/invoke\\.js|popunder|exo_cid=|zoneid=|1xbet|melbet|mostbet)/i;
                var authControlPattern = /\\b(sign\\s*in|log\\s*in|signin|login|continue\\s+with|sign\\s+up\\s+with|authenticate|single\\s+sign[-\\s]?on|sso|oauth|passkey)\\b/i;
                var lastTrustedClickTime = 0;
                var lastTrustedAuthClickTime = 0;

                function isElementFullscreenActive() {
                    try {
                        if (document.fullscreenElement || document.webkitFullscreenElement) {
                            return true;
                        }
                    } catch (e) {}
                    try {
                        if (window.top && window.top !== window && window.top.document &&
                            (window.top.document.fullscreenElement || window.top.document.webkitFullscreenElement)) {
                            return true;
                        }
                    } catch (e) {}
                    return false;
                }

                function reportTrustedGesture(target, isAuthControl) {
                    try {
                        var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.lidUserIntentBridge;
                        if (h && typeof h.postMessage === 'function') {
                            h.postMessage({ isAuthControl: Boolean(isAuthControl), ts: Date.now() });
                        }
                    } catch (e) {}
                }

                function looksLikeAuthControl(el) {
                    try {
                        var node = el;
                        for (var depth = 0; depth < 5 && node; depth++) {
                            var tag = (node.tagName || '').toUpperCase();
                            var role = (node.getAttribute && node.getAttribute('role') || '').toLowerCase();
                            if (tag === 'BUTTON' || tag === 'A' || tag === 'INPUT' || role === 'button' || role === 'link') {
                                var label = [
                                    node.innerText || '',
                                    node.value || '',
                                    (node.getAttribute && (node.getAttribute('aria-label') || '')) || '',
                                    (node.getAttribute && (node.getAttribute('title') || '')) || '',
                                    (node.getAttribute && (node.getAttribute('data-testid') || '')) || '',
                                    (node.getAttribute && (node.getAttribute('id') || '')) || '',
                                    (node.getAttribute && (node.getAttribute('name') || '')) || ''
                                ].join(' ');
                                if (authControlPattern.test(label)) { return true; }
                            }
                            node = node.parentElement;
                        }
                    } catch (e) {}
                    return false;
                }

                document.addEventListener('pointerdown', function(ev) {
                    if (ev && ev.isTrusted) {
                        var now = Date.now();
                        lastTrustedClickTime = now;
                        var isAuth = looksLikeAuthControl(ev.target);
                        if (isAuth) { lastTrustedAuthClickTime = now; }
                        reportTrustedGesture(ev.target, isAuth);
                    }
                }, true);
                document.addEventListener('keydown', function(ev) {
                    if (ev && ev.isTrusted && (ev.key === 'Enter' || ev.key === ' ')) {
                        var now = Date.now();
                        lastTrustedClickTime = now;
                        var isAuth = looksLikeAuthControl(ev.target);
                        if (isAuth) { lastTrustedAuthClickTime = now; }
                        reportTrustedGesture(ev.target, isAuth);
                    }
                }, true);

                // 1. Guard window.open against unsolicited popunders & ad networks while preserving
                //    genuine WindowProxy behavior for user-initiated blank/delayed OAuth popups.
                //    During element fullscreen, block non-auth popup requests before they reach
                //    WebChromeClient::createWindow(), which otherwise exits fullscreen unconditionally.
                if (typeof window.open === 'function') {
                    var origOpen = window.open;
                    window.open = function(url, target, features) {
                        var strUrl = (url === undefined || url === null) ? '' : String(url).trim();
                        var now = Date.now();
                        var hasRecentTrustedGesture = (now - lastTrustedClickTime) < 4000;
                        var isRecentAuthClick = (now - lastTrustedAuthClickTime) < 4000;
                        var isAdTarget = strUrl !== '' && adUrlPattern.test(strUrl);
                        var isBlankOrEmpty = strUrl === '' || /^about:blank/i.test(strUrl);
                        var inFullscreen = isElementFullscreenActive();
                        if (isAdTarget || !hasRecentTrustedGesture || (inFullscreen && (isBlankOrEmpty || !isRecentAuthClick))) {
                            return { closed: false, focus: function(){}, blur: function(){}, close: function(){}, document: { write: function(){}, close: function(){} }, location: { href: strUrl } };
                        }
                        return origOpen.apply(this, arguments);
                    };
                }

                // 2. Block synthetic detached <a target="_blank">.click() popunders (and non-auth _blank clicks in fullscreen)
                if (typeof HTMLAnchorElement !== 'undefined' && HTMLAnchorElement.prototype && typeof HTMLAnchorElement.prototype.click === 'function') {
                    var origAnchorClick = HTMLAnchorElement.prototype.click;
                    HTMLAnchorElement.prototype.click = function() {
                        var href = (this.href || '').trim();
                        var isDetached = !this.isConnected;
                        var isBlankTarget = this.target === '_blank';
                        var isRecentAuthClick = (Date.now() - lastTrustedAuthClickTime) < 4000;
                        var inFullscreen = isElementFullscreenActive();
                        if ((isBlankTarget && isDetached) || adUrlPattern.test(href) || (inFullscreen && isBlankTarget && !isRecentAuthClick)) {
                            return;
                        }
                        return origAnchorClick.apply(this, arguments);
                    };
                }

                // 3. Cosmetic CSS for universal ad containers, empty slots & ad network iframes
                function injectCosmeticCSS() {
                    try {
                        if (document.getElementById('__lid_cosmetic_ad_css')) return;
                        var style = document.createElement('style');
                        style.id = '__lid_cosmetic_ad_css';
                        style.textContent = [
                            'ins.adsbygoogle, .adsbygoogle, [data-ad-slot], [data-google-query-id], [data-ad-unit], [data-ad-unit-path], [data-ad-placement], [data-ad-container], [data-dfp-ad], [data-adslot], [data-ad-name], [data-ad-type], [data-ad-client], [data-ad-format], [id^="div-gpt-ad"],',
                            '.ad-slot, .ad-placeholder, .ad-unit, .ad-frame, .ad-banner, .ad-leaderboard, .ad-skyscraper, .ad-rectangle, .ad-mpu, .ad-label, .ad-caption, .advert-placeholder, .ad_wrapper, .ad_container, .ad_slot, .ad_unit, .ad_placeholder, .advertisement-container, .dfp-ad, .gpt-ad,',
                            '[data-testid*="ad-slot"], [data-testid*="ad-banner"], [data-testid*="sponsored-"], [aria-label="Advertisement"], [aria-label="Sponsored"], [aria-label="Sponsored content"],',
                            '.sponsored-content, .sponsored-card, .sponsored-post, .paid-content, .promoted-card, .native-ad,',
                            '.OUTBRAIN, .trc_rbox_container, [id^="taboola-"], .taboola-widget, .mgbox, .mgid-widget, .revcontent-widget,',
                            '.exo-ipp, .exo_wrapper, [id^="exo_"], [data-exo], .popunder,',
                            '[class*="sticky-ad"], [id*="sticky-ad"], [class*="floating-ad"], [id*="floating-ad"], [class*="anchor-ad"], [id*="anchor-ad"], [class*="ad-anchor"], [id*="ad-anchor"],',
                            'iframe[src*="doubleclick"], iframe[src*="googlesyndication"], iframe[src*="adnxs"], iframe[src*="criteo"], iframe[src*="rubiconproject"], iframe[src*="pubmatic"], iframe[src*="openx"], iframe[src*="amazon-adsystem"], iframe[src*="taboola"], iframe[src*="outbrain"], iframe[name^="google_ads_iframe"], iframe[id^="google_ads_iframe"], iframe[title="Advertisement"], iframe[aria-label="Advertisement"],',
                            'iframe[src*="exoclick"], iframe[src*="exosrv"], iframe[src*="realsrv"], iframe[src*="magsrv"],',
                            'iframe[src*="tsyndicate"], iframe[src*="adtng"], iframe[src*="trafficstars"], iframe[src*="juicyads"],',
                            'iframe[src*="adsterra"], iframe[src*="propellerads"], iframe[src*="a-ads"], iframe[src*="bidgear"],',
                            'iframe[src*="hilltopads"], iframe[src*="monetag"], iframe[src*="admaven"], iframe[src*="adcash"],',
                            'iframe[src*="adskeeper"], iframe[src*="mgid"]',
                            '{ display: none !important; visibility: hidden !important; pointer-events: none !important; height: 0 !important; min-height: 0 !important; margin: 0 !important; padding: 0 !important; }'
                        ].join(' ');
                        (document.head || document.documentElement).appendChild(style);
                    } catch (e) {}
                }

                var isMutatingByShield = false;
                var adAttrHintPattern = /(^|[-_\\s])(ad|ads|adslot|adunit|adbox|adwrap|adcontainer|adplaceholder|advertisement|sponsored|sponsor|promoted|paid[-_]?content|native[-_]?ad|dfp|gpt[-_]?ad|taboola|outbrain|mgid|revcontent|exo)([-_\\s]|$)/i;
                var adLabelExactPattern = /^\\s*(ad|ads|advertisement|sponsored|sponsored content|sponsored post|promoted|promoted content|paid content|paid post|paid partnership|branded content)\\s*$/i;
                var adLabelPipePattern = /(\\|\\s*sponsored\\b|\\bsponsored\\s*\\||\\bsponsored by\\b|\\bpaid content\\b|\\badvertisement\\b|\\bpromoted by\\b)/i;
                var ctaPattern = /\\b(learn more|shop now|buy now|book now|sign up|get offer|install now|download now|nominate now|apply now|claim now|visit site|order now|register now|try free|start free)\\b/i;

                function hideAdElement(el, collapseSpacing) {
                    if (!el || !el.style || el.__lidHiddenByShield) return;
                    var tag = (el.tagName || '').toUpperCase();
                    if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN') return;
                    el.__lidHiddenByShield = true;
                    isMutatingByShield = true;
                    try {
                        el.style.setProperty('display', 'none', 'important');
                        el.style.setProperty('visibility', 'hidden', 'important');
                        el.style.setProperty('pointer-events', 'none', 'important');
                        if (collapseSpacing) {
                            el.style.setProperty('height', '0', 'important');
                            el.style.setProperty('min-height', '0', 'important');
                            el.style.setProperty('margin', '0', 'important');
                            el.style.setProperty('padding', '0', 'important');
                            el.style.setProperty('overflow', 'hidden', 'important');
                        }
                    } finally {
                        isMutatingByShield = false;
                    }
                }

                function isProtectedElement(el) {
                    if (!el || el.nodeType !== 1) return true;
                    var tag = (el.tagName || '').toUpperCase();
                    if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN' || tag === 'HEADER' || tag === 'NAV' || tag === 'VIDEO' || tag === 'AUDIO') {
                        return true;
                    }
                    if (el.closest && el.closest('header, nav, video, audio, .video-player, .player, #player, [role="navigation"]')) {
                        return true;
                    }
                    if (el.querySelector && el.querySelector('video, audio') !== null) {
                        return true;
                    }
                    var meta = ((el.className && typeof el.className === 'string' ? el.className : '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
                    if (/\\b(chat|messenger|support|intercom|pip|picture-in-picture|audio-player|video-player|player-controls|podcast|briefing)\\b/i.test(meta)) {
                        return true;
                    }
                    return false;
                }

                function hasAdMetadata(el) {
                    if (!el || el.nodeType !== 1) return false;
                    var idClass = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
                    if (adAttrHintPattern.test(idClass)) return true;
                    if (el.attributes) {
                        for (var i = 0; i < el.attributes.length; i++) {
                            var name = el.attributes[i].name.toLowerCase();
                            if (name.indexOf('data-ad') === 0 || name === 'data-google-query-id' || name === 'data-dfp-ad' || name === 'data-adslot' || name === 'data-sponsor' || name === 'data-sponsored') {
                                return true;
                            }
                        }
                    }
                    return false;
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

                function queryWithin(root, selector) {
                    if (!root || !root.querySelectorAll) return [];
                    var list = Array.prototype.slice.call(root.querySelectorAll(selector));
                    if (root.nodeType === 1 && root.matches && root.matches(selector)) {
                        list.unshift(root);
                    }
                    return list;
                }

                // 4. Neutralize invisible full-screen clickjacking overlays
                function scrubClickjackOverlays(root) {
                    try {
                        var vw = window.innerWidth || 0;
                        var vh = window.innerHeight || 0;
                        if (vw <= 0 || vh <= 0) return;
                        var candidates = queryWithin(root, 'a[target="_blank"], div[style*="fixed"], div[style*="absolute"]');
                        for (var i = 0; i < candidates.length; i++) {
                            var el = candidates[i];
                            if (!el || el.__lidHiddenByShield || isProtectedElement(el)) continue;
                            var cs = window.getComputedStyle(el);
                            if (cs.position !== 'fixed' && cs.position !== 'absolute') continue;
                            var rect = el.getBoundingClientRect();
                            var coversLargeArea = rect.width >= vw * 0.65 && rect.height >= vh * 0.55;
                            if (!coversLargeArea) continue;
                            var isInvisible = cs.opacity === '0' || cs.visibility === 'hidden' || (cs.backgroundColor === 'rgba(0, 0, 0, 0)' && el.children.length === 0 && (el.textContent || '').trim() === '');
                            var z = parseInt(cs.zIndex, 10);
                            if (isInvisible && (isNaN(z) || z >= 10)) {
                                hideAdElement(el, false);
                            }
                        }
                    } catch (e) {}
                }

                // 5. Universal native sponsored card detection (multi-signal, supports third-party & first-party cards)
                function findNativeCardContainer(labelEl) {
                    var cur = labelEl;
                    var best = null;
                    for (var depth = 0; depth < 6 && cur && cur.parentElement; depth++) {
                        var parent = cur.parentElement;
                        var tag = (parent.tagName || '').toUpperCase();
                        if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN') break;
                        if (isProtectedElement(parent)) break;
                        var rect = parent.getBoundingClientRect();
                        if (rect.height > 620 || rect.width > (window.innerWidth || 430) * 1.05) break;
                        // Stop if container holds multiple unrelated top-level articles/headings
                        var headingCount = parent.querySelectorAll('h1, h2, h3').length;
                        if (headingCount > 2) break;
                        if (rect.width >= 100 && rect.height >= 45) {
                            best = parent;
                            if (tag === 'ARTICLE' || tag === 'LI' || hasAdMetadata(parent)) {
                                return parent;
                            }
                        }
                        cur = parent;
                    }
                    return best;
                }

                function scrubNativeSponsoredCards(root) {
                    try {
                        var labels = queryWithin(root, 'span, p, small, em, strong, label, figcaption, a, div');
                        for (var i = 0; i < labels.length; i++) {
                            var el = labels[i];
                            if (!el || el.__lidHiddenByShield || isProtectedElement(el)) continue;
                            if (el.children.length > 2) continue;
                            var rawText = (el.textContent || '').trim();
                            if (!rawText || rawText.length > 48) continue;

                            var isExactAdBadge = adLabelExactPattern.test(rawText);
                            var isPipeSponsored = adLabelPipePattern.test(rawText);
                            if (!isExactAdBadge && !isPipeSponsored) continue;

                            var card = findNativeCardContainer(el);
                            if (!card || card.__lidHiddenByShield || isProtectedElement(card)) continue;

                            // Require a second independent signal before hiding a native card
                            var cardText = (card.textContent || '').trim();
                            var hasCTA = false;
                            var buttons = card.querySelectorAll('a, button');
                            for (var b = 0; b < buttons.length; b++) {
                                if (ctaPattern.test((buttons[b].textContent || '').trim())) {
                                    hasCTA = true;
                                    break;
                                }
                            }
                            var hasExternalLink = false;
                            var links = card.querySelectorAll('a[href]');
                            for (var l = 0; l < links.length; l++) {
                                var href = links[l].getAttribute('href') || '';
                                if (isCrossOriginAdURL(href)) {
                                    hasExternalLink = true;
                                    break;
                                }
                                if (links[l].target === '_blank') {
                                    try {
                                        var lu = new URL(href, window.location.href);
                                        if (lu.hostname && lu.hostname.toLowerCase() !== host && !lu.hostname.toLowerCase().endsWith('.' + host)) {
                                            hasExternalLink = true;
                                            break;
                                        }
                                    } catch (e) {}
                                }
                            }
                            var hasMeta = hasAdMetadata(card) || hasAdMetadata(el);
                            var isStandalonePlaceholder = isExactAdBadge && cardText.length <= 24 && card.querySelectorAll('img').length === 0;

                            if (isStandalonePlaceholder || (isPipeSponsored && (hasCTA || hasMeta || hasExternalLink)) || (isExactAdBadge && (hasCTA || hasMeta || hasExternalLink))) {
                                hideAdElement(card, true);
                            }
                        }
                    } catch (e) {}
                }

                // 6. Universal empty ad slot collapse (reclaims reserved whitespace left after blocked requests)
                function isSlotEffectivelyEmpty(el) {
                    if (!el) return false;
                    if (el.querySelector && el.querySelector('video, audio, form, input, textarea, select') !== null) return false;
                    var imgs = el.querySelectorAll ? el.querySelectorAll('img') : [];
                    for (var i = 0; i < imgs.length; i++) {
                        if (imgs[i].complete && imgs[i].naturalWidth > 20 && imgs[i].naturalHeight > 20) {
                            return false;
                        }
                    }
                    var text = (el.textContent || '').replace(/[\\s\\u00a0\\u00d7\\u2715]+/g, ' ').trim();
                    if (text.length > 0 && !adLabelExactPattern.test(text) && !adLabelPipePattern.test(text)) {
                        return false;
                    }
                    return true;
                }

                function collapseAdWrapperChain(el) {
                    var target = el;
                    var cur = el;
                    for (var depth = 0; depth < 3 && cur && cur.parentElement; depth++) {
                        var parent = cur.parentElement;
                        var tag = (parent.tagName || '').toUpperCase();
                        if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN') break;
                        if (isProtectedElement(parent)) break;
                        var onlyOneChild = parent.children.length === 1;
                        if ((onlyOneChild || hasAdMetadata(parent)) && isSlotEffectivelyEmpty(parent)) {
                            target = parent;
                            cur = parent;
                        } else {
                            break;
                        }
                    }
                    hideAdElement(target, true);
                }

                function collapseEmptyAdSlots(root) {
                    try {
                        var slotSelector = [
                            '[id^="div-gpt-ad"]', '[data-ad-slot]', '[data-google-query-id]', '[data-ad-unit]',
                            '[data-ad-unit-path]', '[data-ad-placement]', '[data-ad-container]', '[data-dfp-ad]',
                            '[data-ad-name]', '[data-ad-type]', '[data-testid*="ad-slot"]',
                            '.ad-slot', '.ad-placeholder', '.ad-container', '.ad-wrapper', '.ad-unit', '.ad-box',
                            '.ad-banner', '.ad_wrapper', '.ad_container', '.ad_slot', '.ad_unit', '.ad_placeholder',
                            '.advert-placeholder', '.dfp-ad', '.gpt-ad', '.adsbygoogle'
                        ].join(',');
                        var slots = queryWithin(root, slotSelector);
                        for (var i = 0; i < slots.length; i++) {
                            var slot = slots[i];
                            if (!slot || slot.__lidHiddenByShield || isProtectedElement(slot)) continue;
                            if (isSlotEffectivelyEmpty(slot)) {
                                collapseAdWrapperChain(slot);
                            }
                        }
                    } catch (e) {}
                }

                // 7. Hide aggressive inline banner ads, blocked iframes, and floating ad/blank overlays
                function scrubAdBannersAndFloatingWidgets(root) {
                    try {
                        var vw = window.innerWidth || 0;
                        var vh = window.innerHeight || 0;
                        if (vw <= 0 || vh <= 0) return;

                        // 7a. Hide iframes pointing to known ad networks, standard ad sizes, or blocked empty ad iframes
                        var iframes = queryWithin(root, 'iframe');
                        for (var i = 0; i < iframes.length; i++) {
                            var frame = iframes[i];
                            if (!frame || frame.__lidHiddenByShield || isProtectedElement(frame)) continue;
                            var src = frame.getAttribute('src') || '';
                            var titleAttr = ((frame.getAttribute('title') || '') + ' ' + (frame.getAttribute('aria-label') || '') + ' ' + (frame.getAttribute('name') || '')).toLowerCase();
                            var isExplicitAdFrame = adUrlPattern.test(src) ||
                                (src && isCrossOriginAdURL(src)) ||
                                /google_ads_iframe|advertisement|3rd party ad/i.test(titleAttr) ||
                                hasAdMetadata(frame);
                            if (isExplicitAdFrame) {
                                collapseAdWrapperChain(frame);
                                continue;
                            }
                            var frect = frame.getBoundingClientRect();
                            var isStandardBannerSize = (frect.width === 728 && frect.height === 90) ||
                                (frect.width === 320 && (frect.height === 50 || frect.height === 100)) ||
                                (frect.width === 300 && (frect.height === 250 || frect.height === 50)) ||
                                (frect.width === 468 && frect.height === 60) ||
                                (frect.width === 160 && frect.height === 600);
                            if (isStandardBannerSize) {
                                try {
                                    var fUrl = new URL(src, window.location.href);
                                    if (fUrl.hostname.toLowerCase() !== host && !fUrl.hostname.toLowerCase().endsWith('.' + host)) {
                                        collapseAdWrapperChain(frame);
                                    }
                                } catch (e) {}
                            }
                        }

                        // 7b. Hide explicit ad-network anchor banners (and their tight wrapper if ad-only)
                        var links = queryWithin(root, 'a[href]');
                        for (var j = 0; j < links.length; j++) {
                            var a = links[j];
                            if (!a || a.__lidHiddenByShield) continue;
                            var href = a.getAttribute('href') || '';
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
                                    hideAdElement(a, true);
                                    var parent = a.parentElement;
                                    if (parent && parent.tagName !== 'BODY' && parent.tagName !== 'MAIN' && parent.children.length === 1 && !isProtectedElement(parent)) {
                                        var pcs = window.getComputedStyle(parent);
                                        if (pcs.position === 'fixed' || pcs.position === 'sticky' || hasAdMetadata(parent)) {
                                            hideAdElement(parent, true);
                                        }
                                    }
                                }
                            }
                        }

                        // 7c. Hide visible fixed/sticky ad overlays & blank dismissible ad boxes (never position/size alone!)
                        var fixedNodes = queryWithin(root, 'div, section, aside, footer, ins');
                        for (var k = 0; k < fixedNodes.length; k++) {
                            var node = fixedNodes[k];
                            if (!node || node.__lidHiddenByShield || isProtectedElement(node)) continue;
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

                            var hasCloseControl = false;
                            var closeBtns = node.querySelectorAll('button, [role="button"], span, div');
                            for (var c = 0; c < closeBtns.length; c++) {
                                var cb = closeBtns[c];
                                var cText = (cb.textContent || '').trim();
                                var cAria = (cb.getAttribute('aria-label') || '').toLowerCase();
                                var cCls = (typeof cb.className === 'string' ? cb.className : '').toLowerCase();
                                if (cText === '\\u00d7' || cText === '\\u2715' || cText === 'X' || cAria.indexOf('close') !== -1 || cAria.indexOf('dismiss') !== -1 || cCls.indexOf('close') !== -1) {
                                    hasCloseControl = true;
                                    break;
                                }
                            }

                            var isFloatingBlankBox = hasCloseControl && isSlotEffectivelyEmpty(node) && (parseInt(ncs.zIndex, 10) >= 10 || ncs.position === 'fixed');
                            var hasFloatingAdMeta = hasAdMetadata(node) && (hasCloseControl || isSlotEffectivelyEmpty(node) || hasExternalTargetBlank);
                            var isBottomStickyStrip = nrect.bottom >= vh - 16 && nrect.height <= 140 && nrect.width >= vw * 0.5;
                            var isFloatingCornerWidget = ncs.position === 'fixed' && (hasExternalTargetBlank || (node.querySelector('img') !== null && node.querySelector('span, button, svg') !== null && parseInt(ncs.zIndex, 10) >= 100 && nrect.width <= 260 && nrect.height <= 260 && nrect.left >= vw * 0.35));
                            var hasAdIframe = node.querySelector('iframe[src]') !== null && (hasExternalTargetBlank || hasCloseControl);
                            var textLower = (node.textContent || '').toLowerCase();
                            var isRewardFloating = (textLower.indexOf('reward zone') !== -1 || textLower.indexOf('claim reward') !== -1 || textLower.indexOf('spin & win') !== -1) && nrect.width <= vw * 0.85 && nrect.height <= vh * 0.7;

                            if (isFloatingBlankBox || hasFloatingAdMeta || (isBottomStickyStrip && (hasExternalTargetBlank || hasAdIframe)) || isFloatingCornerWidget || isRewardFloating) {
                                hideAdElement(node, true);
                            }
                        }
                    } catch (e) {}
                }

                // 8. Safe, unambiguous global cookie consent banner handling
                // Priority: reject all -> necessary/essential only -> decline/continue without accepting.
                // NEVER clicks accept-all / allow-all / agree / ambiguous buttons or login modals.
                var consentContainerHint = /(cookie|consent|gdpr|ccpa|privacy[-_]?banner|privacy[-_]?notice|onetrust|cookiebot|didomi|qc[-_]?cmp|usercentrics|trustarc|iubenda|osano|cmpbox|evidon|sp_message)/i;
                var consentTextHint = /\\b(cookie|cookies|consent|privacy preference|tracking technologies|personal data|manage preferences|essential cookies|necessary cookies)\\b/i;
                var safeConsentPriorityPatterns = [
                    /^\\s*(reject all|reject non[-\\s]?essential|reject optional|decline all|decline optional|deny all|refuse all|disallow all)\\s*$/i,
                    /^\\s*(accept only necessary|accept necessary only|only necessary|necessary only|necessary cookies only|use necessary cookies only|only essential|essential only|essential cookies only|accept essential only|accept only essential|keep only essential)\\s*$/i,
                    /^\\s*(continue without accepting|continue without agreeing|do not accept|reject|decline|refuse|deny)\\s*$/i
                ];
                var unsafeConsentButtonPattern = /\\b(accept all|allow all|agree to all|accept cookies|accept & continue|accept and continue|i agree|agree|got it|allow|accept|okay|ok|yes|confirm)\\b/i;

                function isConfirmedConsentDialog(el) {
                    if (!el || el.nodeType !== 1 || el.__lidConsentHandled || el.__lidHiddenByShield) return false;
                    var tag = (el.tagName || '').toUpperCase();
                    if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN') return false;
                    // Never touch login, auth, or payment dialogs
                    if (el.querySelector && el.querySelector('input[type="password"], input[autocomplete*="cc-"], input[autocomplete="current-password"]') !== null) {
                        return false;
                    }
                    var idClassAria = ((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('data-testid') || '')).toLowerCase();
                    var hasConsentAttr = consentContainerHint.test(idClassAria);
                    var role = (el.getAttribute('role') || '').toLowerCase();
                    var isDialogLike = role === 'dialog' || role === 'alertdialog' || role === 'region' || tag === 'DIALOG' || tag === 'ASIDE';
                    var text = (el.textContent || '').trim();
                    if (text.length < 12 || text.length > 3500) return false;
                    var hasConsentText = consentTextHint.test(text);
                    // Require at least two signals (or explicit consent container + cookie text)
                    return (hasConsentAttr && hasConsentText) || (isDialogLike && hasConsentText);
                }

                function restoreScrollIfConsentLocked() {
                    try {
                        var body = document.body;
                        var docEl = document.documentElement;
                        var otherDialogOpen = document.querySelector('[role="dialog"]:not([style*="display: none"]), dialog[open]') !== null;
                        if (otherDialogOpen) return;
                        if (body && window.getComputedStyle(body).overflow === 'hidden') {
                            body.style.removeProperty('overflow');
                        }
                        if (docEl && window.getComputedStyle(docEl).overflow === 'hidden') {
                            docEl.style.removeProperty('overflow');
                        }
                    } catch (e) {}
                }

                function handleCookieConsentBanners(root) {
                    try {
                        var selector = [
                            '[role="dialog"]', '[role="alertdialog"]', '[role="region"]', 'dialog',
                            '[id*="cookie"]', '[class*="cookie"]', '[id*="consent"]', '[class*="consent"]',
                            '[id*="gdpr"]', '[class*="gdpr"]', '[id*="onetrust"]', '[class*="onetrust"]',
                            '[id*="didomi"]', '[class*="didomi"]', '[class*="qc-cmp"]', '[id*="sp_message"]',
                            '[class*="iubenda"]', '[class*="usercentrics"]', '[class*="cmpbox"]', '[class*="evidon"]'
                        ].join(',');
                        var candidates = queryWithin(root, selector);
                        for (var i = 0; i < candidates.length; i++) {
                            var banner = candidates[i];
                            if (!isConfirmedConsentDialog(banner)) continue;

                            var buttons = banner.querySelectorAll('button, [role="button"], a[role="button"]');
                            var safeMatch = null;
                            var bestRank = safeConsentPriorityPatterns.length;

                            for (var b = 0; b < buttons.length; b++) {
                                var btn = buttons[b];
                                var label = (btn.getAttribute('aria-label') || btn.textContent || '').replace(/\\s+/g, ' ').trim();
                                if (!label || label.length > 48) continue;
                                // Explicitly block any button matching unsafe/accept-all wording
                                if (unsafeConsentButtonPattern.test(label) && !/only\\s+(necessary|essential)|necessary\\s+only|essential\\s+only/i.test(label)) {
                                    continue;
                                }
                                for (var r = 0; r < bestRank; r++) {
                                    if (safeConsentPriorityPatterns[r].test(label)) {
                                        bestRank = r;
                                        safeMatch = btn;
                                        break;
                                    }
                                }
                            }

                            if (safeMatch) {
                                banner.__lidConsentHandled = true;
                                try {
                                    safeMatch.click();
                                } catch (e) {}
                                setTimeout(restoreScrollIfConsentLocked, 350);
                            } else if (buttons.length === 0) {
                                // Purely informational notice requiring no consent decision
                                banner.__lidConsentHandled = true;
                                hideAdElement(banner, true);
                            }
                            // If decision buttons exist but none are an unambiguous safe rejection,
                            // intentionally leave the banner visible for the user to decide.
                        }
                    } catch (e) {}
                }

                // 9. Debounced subtree-scoped MutationObserver + SPA route hook
                var pendingRoots = [];
                var flushTimer = null;

                function runScrubbersOn(root) {
                    if (!root) return;
                    scrubClickjackOverlays(root);
                    scrubNativeSponsoredCards(root);
                    collapseEmptyAdSlots(root);
                    scrubAdBannersAndFloatingWidgets(root);
                    handleCookieConsentBanners(root);
                }

                function scheduleScrub(root) {
                    if (!root) return;
                    if (pendingRoots.indexOf(root) === -1) {
                        if (pendingRoots.length >= 25) {
                            pendingRoots = [document.body || document.documentElement];
                        } else {
                            pendingRoots.push(root);
                        }
                    }
                    if (flushTimer !== null) return;
                    flushTimer = setTimeout(function() {
                        flushTimer = null;
                        var batch = pendingRoots;
                        pendingRoots = [];
                        var scheduleFrame = window.requestAnimationFrame || function(cb) { cb(); };
                        scheduleFrame(function() {
                            injectCosmeticCSS();
                            for (var i = 0; i < batch.length; i++) {
                                if (batch[i] && batch[i].isConnected) {
                                    runScrubbersOn(batch[i]);
                                }
                            }
                        });
                    }, 120);
                }

                function runInitialScan() {
                    injectCosmeticCSS();
                    runScrubbersOn(document.body || document.documentElement);
                }

                if (document.readyState === 'loading') {
                    document.addEventListener('DOMContentLoaded', runInitialScan);
                } else {
                    runInitialScan();
                }

                // Hook SPA navigation (pushState / replaceState / popstate)
                try {
                    ['pushState', 'replaceState'].forEach(function(fn) {
                        if (history && typeof history[fn] === 'function') {
                            var orig = history[fn];
                            history[fn] = function() {
                                var res = orig.apply(this, arguments);
                                scheduleScrub(document.body || document.documentElement);
                                return res;
                            };
                        }
                    });
                    window.addEventListener('popstate', function() {
                        scheduleScrub(document.body || document.documentElement);
                    });
                } catch (e) {}

                if (document.documentElement) {
                    var overlayObserver = new MutationObserver(function(mutations) {
                        if (isMutatingByShield) return;
                        for (var i = 0; i < mutations.length; i++) {
                            var m = mutations[i];
                            if (m.type === 'childList') {
                                for (var n = 0; n < m.addedNodes.length; n++) {
                                    var added = m.addedNodes[n];
                                    if (added && added.nodeType === 1 && !added.__lidHiddenByShield) {
                                        scheduleScrub(added);
                                    }
                                }
                            } else if (m.type === 'attributes' && m.target && m.target.nodeType === 1 && !m.target.__lidHiddenByShield) {
                                scheduleScrub(m.target);
                            }
                        }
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
            if (isYouTube) {
                // Intentionally leave YouTube's fetch(), ytInitialPlayerResponse, and DOM untouched.
                // Rewriting /youtubei/v1/player Responses strips response.url and breaks playback,
                // and a subtree MutationObserver on document.documentElement stalls the SPA on iOS.
                return;
            }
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
