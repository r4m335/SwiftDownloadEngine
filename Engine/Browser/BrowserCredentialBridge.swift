import Foundation

/// Controlled JavaScript bridge for populating browser login and registration forms.
///
/// Security guarantees:
/// - Never exposes the password vault or credential list to webpage JavaScript.
/// - Only injects a single user-selected credential after explicit native confirmation.
/// - Never auto-submits forms.
public enum BrowserCredentialBridge {

    /// Generates JavaScript that fills `username` and `password` into the active login form
    /// without submitting it.
    public static func fillLoginScript(username: String, password: String) -> String {
        let payload: [String: String] = ["username": username, "password": password]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }

        return """
        (function() {
            'use strict';
            var creds = \(json);
            function setNativeValue(el, value) {
                var proto = Object.getPrototypeOf(el);
                var descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
                if (descriptor && descriptor.set) {
                    descriptor.set.call(el, value);
                } else {
                    el.value = value;
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }
            function isVisible(el) {
                if (!el || el.disabled || el.type === 'hidden') { return false; }
                var style = window.getComputedStyle(el);
                if (!style || style.display === 'none' || style.visibility === 'hidden') { return false; }
                var rect = el.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
            }
            var pwFields = Array.prototype.slice.call(document.querySelectorAll('input[type="password"]')).filter(isVisible);
            if (pwFields.length === 0) { return false; }
            var pw = pwFields[0];
            var root = pw.form || document;
            var userSelectors = [
                'input[autocomplete="username"]',
                'input[autocomplete="email"]',
                'input[type="email"]',
                'input[name*="user" i]',
                'input[name*="email" i]',
                'input[name*="login" i]',
                'input[id*="user" i]',
                'input[id*="email" i]',
                'input[type="text"]'
            ];
            var userEl = null;
            for (var i = 0; i < userSelectors.length && !userEl; i++) {
                var list = root.querySelectorAll(userSelectors[i]);
                for (var j = 0; j < list.length; j++) {
                    if (isVisible(list[j])) { userEl = list[j]; break; }
                }
            }
            if (userEl && creds.username) { setNativeValue(userEl, creds.username); }
            if (pw && creds.password) { setNativeValue(pw, creds.password); }
            return true;
        })();
        """
    }

    /// Generates JavaScript that fills a newly generated password into visible
    /// registration password fields (`new-password` / password inputs) without submitting.
    public static func fillGeneratedPasswordScript(_ password: String) -> String {
        let payload: [String: String] = ["password": password]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }

        return """
        (function() {
            'use strict';
            var payload = \(json);
            function setNativeValue(el, value) {
                var proto = Object.getPrototypeOf(el);
                var descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
                if (descriptor && descriptor.set) {
                    descriptor.set.call(el, value);
                } else {
                    el.value = value;
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }
            function isVisible(el) {
                if (!el || el.disabled || el.type === 'hidden') { return false; }
                var style = window.getComputedStyle(el);
                if (!style || style.display === 'none' || style.visibility === 'hidden') { return false; }
                var rect = el.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
            }
            var pwFields = Array.prototype.slice.call(document.querySelectorAll('input[type="password"]')).filter(isVisible);
            if (pwFields.length === 0) { return false; }
            pwFields.forEach(function(el) { setNativeValue(el, payload.password); });
            return true;
        })();
        """
    }
}
