import Foundation

public struct BrowserFormFillInstruction: Codable, Sendable, Equatable {
    public let fieldID: String
    public let value: String
    public let inputType: String
    public let frameIndex: Int

    public init(fieldID: String, value: String, inputType: String, frameIndex: Int) {
        self.fieldID = fieldID
        self.value = value
        self.inputType = inputType
        self.frameIndex = frameIndex
    }
}

/// Controlled WKWebView JavaScript bridge for Form AutoFill.
///
/// Transfers only the specific field values explicitly selected by the user,
/// dispatches framework-compatible `input`/`change`/`blur` events, and never
/// submits forms automatically.
public enum BrowserFormAutofillBridge {
    public static func buildFillScript(instructions: [BrowserFormFillInstruction]) -> String {
        guard !instructions.isEmpty,
              let data = try? JSONEncoder().encode(instructions),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }

        return """
        (function() {
            'use strict';
            var items = \(json);
            var filledCount = 0;

            function documentForFrame(frameIndex) {
                if (frameIndex === 0) { return document; }
                var iframes = document.querySelectorAll('iframe');
                var target = iframes[frameIndex - 1];
                try {
                    return target && target.contentDocument ? target.contentDocument : null;
                } catch (e) {
                    return null;
                }
            }

            function setNativeValue(el, value) {
                var tag = el.tagName.toLowerCase();
                var proto = tag === 'textarea' ? HTMLTextAreaElement.prototype
                    : (tag === 'select' ? HTMLSelectElement.prototype : HTMLInputElement.prototype);
                var descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
                if (descriptor && descriptor.set) {
                    descriptor.set.call(el, value);
                } else {
                    el.value = value;
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                el.dispatchEvent(new Event('blur', { bubbles: true }));
            }

            items.forEach(function(item) {
                var doc = documentForFrame(item.frameIndex);
                if (!doc) { return; }
                var el = doc.querySelector('[data-lid-autofill-id="' + item.fieldID + '"]');
                if (!el || el.disabled || el.readOnly) { return; }

                var type = (item.inputType || '').toLowerCase();
                if (type === 'password' || type === 'hidden') { return; }

                if (type === 'checkbox') {
                    var lower = (item.value || '').trim().toLowerCase();
                    var checked = (lower === 'true' || lower === '1' || lower === 'yes' || lower === 'on');
                    el.checked = checked;
                    el.dispatchEvent(new Event('input', { bubbles: true }));
                    el.dispatchEvent(new Event('change', { bubbles: true }));
                    filledCount++;
                } else if (type === 'radio') {
                    var name = el.getAttribute('name');
                    var targetVal = (item.value || '').trim().toLowerCase();
                    if (name) {
                        var radios = doc.querySelectorAll('input[type="radio"][name="' + CSS.escape(name) + '"]');
                        for (var r = 0; r < radios.length; r++) {
                            var rVal = (radios[r].value || '').trim().toLowerCase();
                            if (rVal === targetVal) {
                                radios[r].checked = true;
                                radios[r].dispatchEvent(new Event('input', { bubbles: true }));
                                radios[r].dispatchEvent(new Event('change', { bubbles: true }));
                                filledCount++;
                                break;
                            }
                        }
                    }
                } else if (el.tagName.toLowerCase() === 'select') {
                    var wanted = (item.value || '').trim().toLowerCase();
                    for (var o = 0; o < el.options.length; o++) {
                        var opt = el.options[o];
                        if ((opt.value || '').trim().toLowerCase() === wanted ||
                            (opt.text || '').trim().toLowerCase() === wanted) {
                            setNativeValue(el, opt.value);
                            filledCount++;
                            break;
                        }
                    }
                } else {
                    setNativeValue(el, item.value);
                    filledCount++;
                }
            });

            return filledCount;
        })();
        """
    }
}
