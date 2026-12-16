import Foundation

public struct BrowserDetectedFormField: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let stableIdentifier: String
    public let tagName: String
    public let inputType: String
    public let autocomplete: String?
    public let name: String?
    public let elementID: String?
    public let label: String?
    public let placeholder: String?
    public let nearbyText: String?
    public let options: [String]
    public let frameIndex: Int

    public init(
        id: String,
        stableIdentifier: String,
        tagName: String,
        inputType: String,
        autocomplete: String? = nil,
        name: String? = nil,
        elementID: String? = nil,
        label: String? = nil,
        placeholder: String? = nil,
        nearbyText: String? = nil,
        options: [String] = [],
        frameIndex: Int = 0
    ) {
        self.id = id
        self.stableIdentifier = stableIdentifier
        self.tagName = tagName
        self.inputType = inputType
        self.autocomplete = autocomplete
        self.name = name
        self.elementID = elementID
        self.label = label
        self.placeholder = placeholder
        self.nearbyText = nearbyText
        self.options = options
        self.frameIndex = frameIndex
    }

    public var displayLabel: String {
        for candidate in [label, placeholder, name, elementID, nearbyText] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return inputType.capitalized
    }
}

/// Scans `WKWebView` documents (including same-origin iframes and SPA forms) for
/// fillable non-password form controls.
public enum BrowserFormFieldDetector {
    public static let scanFormsScript: String = """
    (function() {
        'use strict';
        var results = [];
        var counter = 0;

        function isVisible(el) {
            if (!el || el.disabled || el.readOnly) { return false; }
            var style = el.ownerDocument.defaultView.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden') { return false; }
            var rect = el.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
        }

        function findLabel(el, doc) {
            var aria = el.getAttribute('aria-label');
            if (aria && aria.trim()) { return aria.trim(); }
            if (el.id) {
                try {
                    var explicitLabel = doc.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                    if (explicitLabel && explicitLabel.textContent) {
                        return explicitLabel.textContent.trim();
                    }
                } catch (e) {}
            }
            var parentLabel = el.closest ? el.closest('label') : null;
            if (parentLabel && parentLabel.textContent) {
                return parentLabel.textContent.trim();
            }
            return null;
        }

        function findNearbyText(el) {
            var prev = el.previousElementSibling;
            if (prev && prev.textContent && prev.textContent.trim().length > 0 && prev.textContent.trim().length <= 80) {
                return prev.textContent.trim();
            }
            var parent = el.parentElement;
            if (parent && parent.previousElementSibling && parent.previousElementSibling.textContent) {
                var text = parent.previousElementSibling.textContent.trim();
                if (text.length > 0 && text.length <= 80) { return text; }
            }
            return null;
        }

        function buildStableIdentifier(tag, type, ac, name, label, placeholder, idx) {
            var parts = [tag, type];
            if (ac) { parts.push('ac:' + ac.toLowerCase()); }
            if (name) { parts.push('name:' + name.toLowerCase()); }
            else if (label) { parts.push('label:' + label.toLowerCase().slice(0, 48)); }
            else if (placeholder) { parts.push('ph:' + placeholder.toLowerCase().slice(0, 48)); }
            else { parts.push('idx:' + idx); }
            return parts.join('|');
        }

        function scanDocument(doc, frameIndex) {
            var ignoredTypes = {
                'hidden': true, 'password': true, 'search': true,
                'submit': true, 'button': true, 'reset': true,
                'image': true, 'file': true
            };
            var nodes = doc.querySelectorAll('input, select, textarea');
            var seenRadioNames = {};

            for (var i = 0; i < nodes.length; i++) {
                var el = nodes[i];
                if (!isVisible(el)) { continue; }
                var tag = el.tagName.toLowerCase();
                var type = tag === 'input' ? (el.getAttribute('type') || 'text').toLowerCase() : tag;
                if (ignoredTypes[type]) { continue; }

                var name = el.getAttribute('name') || null;
                if (type === 'radio' && name) {
                    var radioKey = frameIndex + '|' + name;
                    if (seenRadioNames[radioKey]) { continue; }
                    seenRadioNames[radioKey] = true;
                }

                var ac = el.getAttribute('autocomplete') || null;
                var label = findLabel(el, doc);
                var placeholder = el.getAttribute('placeholder') || null;
                var nearbyText = findNearbyText(el);
                var options = [];

                if (tag === 'select') {
                    for (var o = 0; o < el.options.length; o++) {
                        var optText = (el.options[o].text || el.options[o].value || '').trim();
                        if (optText) { options.push(optText); }
                    }
                } else if (type === 'radio' && name) {
                    var radios = doc.querySelectorAll('input[type="radio"][name="' + CSS.escape(name) + '"]');
                    for (var r = 0; r < radios.length; r++) {
                        var rLabel = findLabel(radios[r], doc) || radios[r].value;
                        if (rLabel) { options.push(rLabel.trim()); }
                    }
                }

                var token = 'lid-ff-' + (++counter);
                el.setAttribute('data-lid-autofill-id', token);

                results.push({
                    id: token,
                    stableIdentifier: buildStableIdentifier(tag, type, ac, name, label, placeholder, counter),
                    tagName: tag,
                    inputType: type,
                    autocomplete: ac,
                    name: name,
                    elementID: el.id || null,
                    label: label,
                    placeholder: placeholder,
                    nearbyText: nearbyText,
                    options: options,
                    frameIndex: frameIndex
                });
            }
        }

        scanDocument(document, 0);
        var iframes = document.querySelectorAll('iframe');
        for (var f = 0; f < iframes.length; f++) {
            try {
                if (iframes[f].contentDocument) {
                    scanDocument(iframes[f].contentDocument, f + 1);
                }
            } catch (e) { /* Cross-origin iframe skipped */ }
        }
        return JSON.stringify(results);
    })();
    """

    public static func parseScanResult(_ jsonString: String) -> [BrowserDetectedFormField] {
        guard let data = jsonString.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([BrowserDetectedFormField].self, from: data)) ?? []
    }
}
