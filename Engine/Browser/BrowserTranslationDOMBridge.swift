import Foundation

public struct BrowserTranslationTextItem: Codable, Sendable, Equatable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// DOM-preserving WebKit JavaScript bridge for language sampling, text extraction,
/// in-place English translation, dynamic SPA observation, and original restoration.
public enum BrowserTranslationDOMBridge {
    public static let messageHandlerName = "lidTranslationBridge"
    public static let maximumNodesPerPass = 2500
    public static let maximumCharactersPerPass = 120_000

    public static let extractLanguageSampleScript: String = """
    (function() {
        'use strict';
        var htmlLang = (document.documentElement && document.documentElement.getAttribute('lang')) || null;
        var metaLangEl = document.querySelector('meta[http-equiv="content-language" i], meta[name="language" i]');
        var metaLanguage = metaLangEl ? metaLangEl.getAttribute('content') : null;
        var ogEl = document.querySelector('meta[property="og:locale" i]');
        var ogLocale = ogEl ? ogEl.getAttribute('content') : null;

        var excludedTags = { 'SCRIPT': 1, 'STYLE': 1, 'CODE': 1, 'PRE': 1, 'NOSCRIPT': 1, 'SVG': 1, 'KBD': 1, 'SAMP': 1, 'VAR': 1 };
        var collected = [];
        var totalLen = 0;

        if (document.body) {
            var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null, false);
            var node;
            while ((node = walker.nextNode()) && totalLen < 2000) {
                var parent = node.parentElement;
                if (!parent || excludedTags[parent.tagName]) { continue; }
                var style = window.getComputedStyle(parent);
                if (style && (style.display === 'none' || style.visibility === 'hidden')) { continue; }
                var text = (node.nodeValue || '').trim();
                if (text.length < 3 || /^https?:\\/\\//i.test(text)) { continue; }
                collected.push(text);
                totalLen += text.length;
            }
        }

        return JSON.stringify({
            htmlLang: htmlLang,
            metaLanguage: metaLanguage,
            ogLocale: ogLocale,
            visibleText: collected.join(' ').slice(0, 2000)
        });
    })();
    """

    public static let extractTranslatableNodesScript: String = """
    (function() {
        'use strict';
        if (!window.__lidTranslationState) {
            window.__lidTranslationState = {
                counter: 0,
                nodes: {},
                originals: {},
                attrOriginals: {},
                isApplying: false,
                observer: null
            };
        }
        var state = window.__lidTranslationState;
        var excludedTags = {
            'SCRIPT': 1, 'STYLE': 1, 'CODE': 1, 'PRE': 1, 'KBD': 1,
            'SAMP': 1, 'VAR': 1, 'NOSCRIPT': 1, 'SVG': 1, 'CANVAS': 1,
            'INPUT': 1, 'TEXTAREA': 1, 'SELECT': 1, 'OPTION': 1
        };
        var items = [];
        var totalChars = 0;

        function isExcludedElement(el) {
            var cur = el;
            while (cur && cur.nodeType === 1) {
                if (excludedTags[cur.tagName]) { return true; }
                if (cur.isContentEditable) { return true; }
                var tr = cur.getAttribute('translate');
                if (tr && tr.toLowerCase() === 'no') { return true; }
                if (cur.classList && cur.classList.contains('notranslate')) { return true; }
                cur = cur.parentElement;
            }
            return false;
        }

        function isEligibleText(text) {
            var trimmed = text.trim();
            if (trimmed.length < 2) { return false; }
            if (/^https?:\\/\\//i.test(trimmed)) { return false; }
            if (/^[0-9\\s.,:%$€£¥₹+\\-\\/()]+$/.test(trimmed)) { return false; }
            return true;
        }

        function scanDoc(doc) {
            if (!doc || !doc.body) { return; }
            var walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT, null, false);
            var node;
            while ((node = walker.nextNode())) {
                if (items.length >= \(maximumNodesPerPass) || totalChars >= \(maximumCharactersPerPass)) { break; }
                if (node.__lidTranslated) { continue; }
                var parent = node.parentElement;
                if (!parent || isExcludedElement(parent)) { continue; }
                var style = doc.defaultView.getComputedStyle(parent);
                if (style && (style.display === 'none' || style.visibility === 'hidden')) { continue; }
                var raw = node.nodeValue || '';
                if (!isEligibleText(raw)) { continue; }

                var id = node.__lidTrID;
                if (!id) {
                    id = 't-' + (++state.counter);
                    node.__lidTrID = id;
                    state.nodes[id] = node;
                    state.originals[id] = raw;
                }
                items.push({ id: id, text: raw });
                totalChars += raw.length;
            }

            var attrEls = doc.querySelectorAll('img[alt], [title]');
            for (var i = 0; i < attrEls.length; i++) {
                if (items.length >= \(maximumNodesPerPass) || totalChars >= \(maximumCharactersPerPass)) { break; }
                var el = attrEls[i];
                if (isExcludedElement(el)) { continue; }
                ['alt', 'title'].forEach(function(attr) {
                    var val = el.getAttribute(attr);
                    if (!val || !isEligibleText(val)) { return; }
                    var key = attr + ':' + (el.__lidAttrID || (el.__lidAttrID = 'a-' + (++state.counter)));
                    if (state.attrOriginals[key] !== undefined) { return; }
                    state.nodes[key] = { el: el, attr: attr };
                    state.attrOriginals[key] = val;
                    items.push({ id: key, text: val });
                    totalChars += val.length;
                });
            }
        }

        scanDoc(document);
        var iframes = document.querySelectorAll('iframe');
        for (var f = 0; f < iframes.length; f++) {
            try {
                if (iframes[f].contentDocument) { scanDoc(iframes[f].contentDocument); }
            } catch (e) {}
        }
        return JSON.stringify(items);
    })();
    """

    public static func applyTranslationsScript(_ translations: [String: String]) -> String {
        guard !translations.isEmpty,
              let data = try? JSONEncoder().encode(translations),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }

        return """
        (function() {
            'use strict';
            var state = window.__lidTranslationState;
            if (!state) { return 0; }
            var map = \(json);
            var applied = 0;
            state.isApplying = true;
            try {
                Object.keys(map).forEach(function(id) {
                    var entry = state.nodes[id];
                    if (!entry) { return; }
                    if (id.indexOf('alt:') === 0 || id.indexOf('title:') === 0) {
                        if (entry.el && entry.attr) {
                            entry.el.setAttribute(entry.attr, map[id]);
                            applied++;
                        }
                    } else {
                        entry.nodeValue = map[id];
                        entry.__lidTranslated = true;
                        applied++;
                    }
                });
            } finally {
                state.isApplying = false;
            }
            return applied;
        })();
        """
    }

    public static let restoreOriginalScript: String = """
    (function() {
        'use strict';
        var state = window.__lidTranslationState;
        if (!state) { return false; }
        state.isApplying = true;
        try {
            if (state.observer) {
                state.observer.disconnect();
                state.observer = null;
            }
            Object.keys(state.originals).forEach(function(id) {
                var node = state.nodes[id];
                if (node) {
                    node.nodeValue = state.originals[id];
                    node.__lidTranslated = false;
                }
            });
            Object.keys(state.attrOriginals).forEach(function(key) {
                var entry = state.nodes[key];
                if (entry && entry.el && entry.attr) {
                    entry.el.setAttribute(entry.attr, state.attrOriginals[key]);
                }
            });
        } finally {
            state.isApplying = false;
        }
        return true;
    })();
    """

    public static let installDynamicObserverScript: String = """
    (function() {
        'use strict';
        var state = window.__lidTranslationState;
        if (!state || state.observer || !document.body) { return; }
        var timer = null;
        state.observer = new MutationObserver(function() {
            if (state.isApplying) { return; }
            if (timer) { clearTimeout(timer); }
            timer = setTimeout(function() {
                var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName);
                if (handler) {
                    handler.postMessage({ type: 'domMutated' });
                }
            }, 600);
        });
        state.observer.observe(document.body, { childList: true, subtree: true });
    })();
    """

    public static func parseLanguageSample(_ jsonString: String, httpContentLanguage: String? = nil) -> BrowserLanguageSample? {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return BrowserLanguageSample(
            htmlLang: dict["htmlLang"] as? String,
            metaLanguage: dict["metaLanguage"] as? String,
            ogLocale: dict["ogLocale"] as? String,
            httpContentLanguage: httpContentLanguage,
            visibleText: (dict["visibleText"] as? String) ?? ""
        )
    }

    public static func parseTextItems(_ jsonString: String) -> [BrowserTranslationTextItem] {
        guard let data = jsonString.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([BrowserTranslationTextItem].self, from: data)) ?? []
    }
}
