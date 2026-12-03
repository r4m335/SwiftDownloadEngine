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
            for (var i = 0; i < whitelist.length; i++) {
                var w = whitelist[i];
                if (host === w || (host.length > w.length && host.slice(-w.length - 1) === '.' + w)) {
                    return;
                }
            }

            // Neutralize common anti-adblock bait globals
            try {
                Object.defineProperty(window, 'canRunAds', { get: function() { return true; }, set: function() {}, configurable: true });
                Object.defineProperty(window, 'isAdBlockActive', { get: function() { return false; }, set: function() {}, configurable: true });
            } catch (e) {}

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
