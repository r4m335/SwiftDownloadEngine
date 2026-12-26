import Foundation

public enum BrowserDetectedFormKind: String, Codable, Sendable, Equatable {
    case login
    case registration
}

public struct BrowserFormDetectionEvent: Sendable, Equatable {
    public let formKind: BrowserDetectedFormKind
    public let origin: String
    public let pageTitle: String
    public let hasUsernameField: Bool
    public let hasPasswordField: Bool

    public init(
        formKind: BrowserDetectedFormKind,
        origin: String,
        pageTitle: String,
        hasUsernameField: Bool,
        hasPasswordField: Bool
    ) {
        self.formKind = formKind
        self.origin = origin
        self.pageTitle = pageTitle
        self.hasUsernameField = hasUsernameField
        self.hasPasswordField = hasPasswordField
    }
}

public struct BrowserFormSubmissionEvent: Sendable, Equatable {
    public let origin: String
    public let pageTitle: String
    public let username: String
    public let password: String
    public let isRegistration: Bool

    public init(
        origin: String,
        pageTitle: String,
        username: String,
        password: String,
        isRegistration: Bool
    ) {
        self.origin = origin
        self.pageTitle = pageTitle
        self.username = username
        self.password = password
        self.isRegistration = isRegistration
    }
}

/// Lightweight WebKit form detector for login and registration forms (including SPAs).
///
/// Passive form detection never reads or transmits password field values.
public enum BrowserLoginDetector {
    public static let messageHandlerName = "lidCredentialBridge"
    public static let scriptID = "lid.loginDetector"

    public static let detectionScript: String = """
    (function() {
        'use strict';
        if (window.__lidLoginDetectorInstalled) { return; }
        window.__lidLoginDetectorInstalled = true;

        // Never inspect or observe Cloudflare Turnstile / Managed Challenge pages or frames
        try {
            if (/(^|\\.)cloudflare\\.com$/.test(location.hostname) ||
                location.href.indexOf('__cf_chl') !== -1 ||
                location.pathname.indexOf('/cdn-cgi/') !== -1) {
                return;
            }
        } catch (_) {}

        var lastReportKey = '';
        var scanTimer = null;

        function isVisible(el) {
            if (!el || el.disabled || el.type === 'hidden') { return false; }
            var style = window.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden') { return false; }
            var rect = el.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
        }

        function findUsernameInput(root) {
            var selectors = [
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
            for (var i = 0; i < selectors.length; i++) {
                var candidates = root.querySelectorAll(selectors[i]);
                for (var j = 0; j < candidates.length; j++) {
                    if (isVisible(candidates[j])) { return candidates[j]; }
                }
            }
            return null;
        }

        function classifyForms() {
            var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName);
            if (!handler) { return; }

            var passwordInputs = Array.prototype.slice.call(document.querySelectorAll('input[type="password"]')).filter(isVisible);
            if (passwordInputs.length === 0) {
                if (lastReportKey !== 'none') {
                    lastReportKey = 'none';
                    handler.postMessage({ type: 'formCleared', origin: window.location.origin });
                }
                return;
            }

            var isRegistration = passwordInputs.length >= 2 || passwordInputs.some(function(p) {
                var ac = (p.getAttribute('autocomplete') || '').toLowerCase();
                var name = (p.name || p.id || '').toLowerCase();
                return ac === 'new-password' || name.indexOf('confirm') !== -1 || name.indexOf('repeat') !== -1;
            });

            var firstPw = passwordInputs[0];
            var container = firstPw.form || document;
            var usernameEl = findUsernameInput(container) || findUsernameInput(document);
            var formKind = isRegistration ? 'registration' : 'login';
            var key = formKind + '|' + window.location.origin + '|' + (usernameEl ? '1' : '0');
            if (key === lastReportKey) { return; }
            lastReportKey = key;

            handler.postMessage({
                type: 'formDetected',
                formKind: formKind,
                origin: window.location.origin,
                pageTitle: document.title || '',
                hasUsernameField: !!usernameEl,
                hasPasswordField: true
            });
        }

        function scheduleScan() {
            if (scanTimer) { clearTimeout(scanTimer); }
            scanTimer = setTimeout(classifyForms, 250);
        }

        document.addEventListener('submit', function(event) {
            var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName);
            if (!handler) { return; }
            var form = event.target;
            if (!form || !form.querySelectorAll) { return; }
            var pwFields = Array.prototype.slice.call(form.querySelectorAll('input[type="password"]')).filter(isVisible);
            if (pwFields.length === 0) { return; }
            var password = pwFields[0].value || '';
            if (!password) { return; }
            var userEl = findUsernameInput(form);
            var username = userEl ? (userEl.value || '').trim() : '';
            if (!username) { return; }

            var isRegistration = pwFields.length >= 2 || pwFields.some(function(p) {
                return (p.getAttribute('autocomplete') || '').toLowerCase() === 'new-password';
            });

            handler.postMessage({
                type: 'formSubmitted',
                origin: window.location.origin,
                pageTitle: document.title || '',
                username: username,
                password: password,
                isRegistration: isRegistration
            });
        }, true);

        if (document.documentElement) {
            var observer = new MutationObserver(scheduleScan);
            observer.observe(document.documentElement, { childList: true, subtree: true });
        }
        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', scheduleScan);
        } else {
            scheduleScan();
        }
    })();
    """
}
