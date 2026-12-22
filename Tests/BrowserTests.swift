import XCTest
@testable import DownloadEngineKit

@MainActor
final class BrowserTests: XCTestCase {

    // MARK: - 1. URL Normalization: Direct URLs

    func testDirectHTTPAndHTTPSURLs() {
        let httpsURL = "https://example.com/archive.zip"
        let resolvedHTTPS = BrowserURLResolver.resolve(input: httpsURL)
        XCTAssertEqual(resolvedHTTPS?.absoluteString, httpsURL)

        let httpURL = "http://example.com/data.bin?chunk=1"
        let resolvedHTTP = BrowserURLResolver.resolve(input: httpURL)
        XCTAssertEqual(resolvedHTTP?.absoluteString, httpURL)
    }

    func testBareDomainExpansionToHTTPS() {
        let bareDomain = "example.com"
        let resolved = BrowserURLResolver.resolve(input: bareDomain)
        XCTAssertEqual(resolved?.absoluteString, "https://example.com")

        let domainWithPath = "archive.org/details/classic-pc-games"
        let resolvedWithPath = BrowserURLResolver.resolve(input: domainWithPath)
        XCTAssertEqual(resolvedWithPath?.absoluteString, "https://archive.org/details/classic-pc-games")

        let subdomain = "sub.domain.co.uk/path/file.tar.gz"
        let resolvedSub = BrowserURLResolver.resolve(input: subdomain)
        XCTAssertEqual(resolvedSub?.absoluteString, "https://sub.domain.co.uk/path/file.tar.gz")
    }

    func testLocalhostExpansionToHTTP() {
        let lhPort = "localhost:8080"
        let resolvedPort = BrowserURLResolver.resolve(input: lhPort)
        XCTAssertEqual(resolvedPort?.absoluteString, "http://localhost:8080")

        let lhBare = "localhost"
        let resolvedBare = BrowserURLResolver.resolve(input: lhBare)
        XCTAssertEqual(resolvedBare?.absoluteString, "http://localhost")

        let lhPath = "localhost/api/test"
        let resolvedPath = BrowserURLResolver.resolve(input: lhPath)
        XCTAssertEqual(resolvedPath?.absoluteString, "http://localhost/api/test")
    }

    // MARK: - 2. Search Query Handling

    func testSpaceDelimitedInputGeneratesSearchURL() {
        let query = "swift download engine architecture"
        let resolved = BrowserURLResolver.resolve(input: query, searchEngine: .duckDuckGo)
        XCTAssertNotNil(resolved)
        XCTAssertTrue(resolved!.absoluteString.starts(with: "https://duckduckgo.com/?q="))
        XCTAssertTrue(resolved!.absoluteString.contains("swift%20download%20engine%20architecture") || resolved!.absoluteString.contains("swift+download+engine+architecture"))
    }

    func testGoogleAndBingSearchEngines() {
        let query = "open source download manager"

        let google = BrowserURLResolver.resolve(input: query, searchEngine: .google)
        XCTAssertNotNil(google)
        XCTAssertTrue(google!.absoluteString.starts(with: "https://www.google.com/search?q="))

        let bing = BrowserURLResolver.resolve(input: query, searchEngine: .bing)
        XCTAssertNotNil(bing)
        XCTAssertTrue(bing!.absoluteString.starts(with: "https://www.bing.com/search?q="))
    }

    func testSingleWordNonDomainGeneratesSearchQuery() {
        let singleWord = "documentation"
        let resolved = BrowserURLResolver.resolve(input: singleWord, searchEngine: .duckDuckGo)
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.absoluteString, "https://duckduckgo.com/?q=documentation")
    }

    func testEmptyAndWhitespaceInputReturnsNil() {
        XCTAssertNil(BrowserURLResolver.resolve(input: ""))
        XCTAssertNil(BrowserURLResolver.resolve(input: "   "))
        XCTAssertNil(BrowserURLResolver.resolve(input: "\n\t"))
    }

    // MARK: - 3. Security: Disallowed Schemes

    func testDisallowedSchemesAreRejected() {
        XCTAssertNil(BrowserURLResolver.resolve(input: "javascript:alert(document.cookie)"))
        XCTAssertNil(BrowserURLResolver.resolve(input: "file:///etc/passwd"))
        XCTAssertNil(BrowserURLResolver.resolve(input: "ftp://files.example.com/archive.zip"))
        XCTAssertNil(BrowserURLResolver.resolve(input: "data:text/html,<h1>Injected</h1>"))
        XCTAssertNil(BrowserURLResolver.resolve(input: "blob:https://example.com/550e8400-e29b-41d4-a716-446655440000"))
        XCTAssertNil(BrowserURLResolver.resolve(input: "vbscript:msgbox(1)"))
    }

    func testAboutBlankIsPermittedForEmptyState() {
        let resolved = BrowserURLResolver.resolve(input: "about:blank")
        XCTAssertEqual(resolved?.absoluteString, "about:blank")
        XCTAssertTrue(BrowserURLResolver.isValidWebNavigationURL(resolved))
    }

    // MARK: - 4. Download URL Validation

    func testDownloadURLValidation() {
        let validHTTPS = URL(string: "https://cdn.example.com/file.dmg")
        XCTAssertTrue(BrowserURLResolver.isValidDownloadURL(validHTTPS))

        let validHTTP = URL(string: "http://speedtest.server.org/100mb.bin")
        XCTAssertTrue(BrowserURLResolver.isValidDownloadURL(validHTTP))

        let blankURL = URL(string: "about:blank")
        XCTAssertFalse(BrowserURLResolver.isValidDownloadURL(blankURL))

        let fileURL = URL(string: "file:///private/var/mobile/file.zip")
        XCTAssertFalse(BrowserURLResolver.isValidDownloadURL(fileURL))

        let ftpURL = URL(string: "ftp://ftp.gnu.org/gnu/gcc/gcc.tar.gz")
        XCTAssertFalse(BrowserURLResolver.isValidDownloadURL(ftpURL))

        XCTAssertFalse(BrowserURLResolver.isValidDownloadURL(nil))
    }

    // MARK: - 5. URL Sanitization for Telemetry & Logging

    func testSensitiveQueryParamSanitization() {
        let sensitiveURL = URL(string: "https://s3.amazonaws.com/downloads/bundle.zip?AWSAccessKeyId=AKIAIOSFODNN7EXAMPLE&Signature=vjbyPxybdZaNmGa%2ByT272YEAiv4%3D&Expires=1700000000&fileId=98765")!
        let sanitized = BrowserURLResolver.sanitizeURLForLogging(sensitiveURL)

        XCTAssertFalse(sanitized.contains("vjbyPxybdZaNmGa"))
        XCTAssertFalse(sanitized.contains("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertTrue(sanitized.contains("REDACTED"))
        XCTAssertTrue(sanitized.contains("fileId=98765"))
    }

    func testTokenAndSecretRedaction() {
        let tokenURL = URL(string: "https://api.example.com/v1/download?token=secret_jwt_token_12345&version=2.0")!
        let sanitized = BrowserURLResolver.sanitizeURLForLogging(tokenURL)

        XCTAssertFalse(sanitized.contains("secret_jwt_token_12345"))
        XCTAssertTrue(sanitized.contains("token=REDACTED"))
        XCTAssertTrue(sanitized.contains("version=2.0"))
    }

    func testCleanURLRemainsUnchanged() {
        let cleanURL = URL(string: "https://opensource.apple.com/tarballs/xnu/xnu-7195.141.2.tar.gz")!
        let sanitized = BrowserURLResolver.sanitizeURLForLogging(cleanURL)
        XCTAssertEqual(sanitized, cleanURL.absoluteString)
    }

    // MARK: - 6. Filename Suggestion

    func testSuggestedFilenameExtraction() {
        let zipURL = URL(string: "https://example.com/releases/v1.0.0/App-Release.zip")!
        XCTAssertEqual(BrowserURLResolver.suggestedFilename(from: zipURL), "App-Release.zip")

        let urlWithQuery = URL(string: "https://example.com/download.tar.gz?token=abc")!
        XCTAssertEqual(BrowserURLResolver.suggestedFilename(from: urlWithQuery), "download.tar.gz")

        let rootURL = URL(string: "https://example.com/")!
        let fallback = BrowserURLResolver.suggestedFilename(from: rootURL)
        XCTAssertTrue(fallback.contains("example_com") || fallback.contains(".bin"))
    }

    // MARK: - 7. BrowserDownloadDelegate Boundary

    private final class MockDownloadDelegate: BrowserDownloadDelegate {
        struct DownloadRequest {
            let url: URL
            let filename: String?
        }

        var recordedURL: URL?
        var recordedFilename: String?
        var recordedThreads: Int?
        var recordedSpeedLimit: Int64?
        var recordedHeaders: [String: String]?
        var downloadRequests: [DownloadRequest] = []
        var didCallHandler = false

        func handleDownloadRequest(
            url: URL,
            filename: String?,
            threadCount: Int,
            speedLimitBytesPerSecond: Int64?
        ) async throws {
            didCallHandler = true
            recordedURL = url
            recordedFilename = filename
            recordedThreads = threadCount
            recordedSpeedLimit = speedLimitBytesPerSecond
            downloadRequests.append(DownloadRequest(url: url, filename: filename))
        }

        func handleDownloadRequest(
            url: URL,
            filename: String?,
            threadCount: Int,
            speedLimitBytesPerSecond: Int64?,
            headers: [String: String]?
        ) async throws {
            didCallHandler = true
            recordedURL = url
            recordedFilename = filename
            recordedThreads = threadCount
            recordedSpeedLimit = speedLimitBytesPerSecond
            recordedHeaders = headers
            downloadRequests.append(DownloadRequest(url: url, filename: filename))
        }
    }

    func testDownloadDelegateReceivesCorrectParameters() async throws {
        let mock = MockDownloadDelegate()
        let testURL = URL(string: "https://example.com/large_archive.iso")!

        try await mock.handleDownloadRequest(
            url: testURL,
            filename: "custom_archive.iso",
            threadCount: 8,
            speedLimitBytesPerSecond: 10 * 1024 * 1024
        )

        XCTAssertTrue(mock.didCallHandler)
        XCTAssertEqual(mock.recordedURL, testURL)
        XCTAssertEqual(mock.recordedFilename, "custom_archive.iso")
        XCTAssertEqual(mock.recordedThreads, 8)
        XCTAssertEqual(mock.recordedSpeedLimit, 10 * 1024 * 1024)
    }

    // MARK: - 7E: Browser request context safety

    func testBrowserRequestContextMatchesCookiesAndFiltersHeaders() {
        let pageURL = URL(string: "https://example.com/account/view")!
        let resourceURL = URL(string: "https://cdn.example.com/private/file.zip")!
        let context = BrowserRequestContext(
            url: resourceURL,
            pageURL: pageURL,
            userAgent: "BrowserTest/1.0",
            cookies: [
                BrowserCookie(name: "session", value: "secret", domain: ".example.com", path: "/private", isSecure: true),
                BrowserCookie(name: "wrong-host", value: "must-not-forward", domain: "other.example", isSecure: true),
                BrowserCookie(name: "expired", value: "old", domain: ".example.com", expiresDate: Date(timeIntervalSince1970: 1)),
                BrowserCookie(name: "insecure", value: "no", domain: ".example.com", isSecure: false)
            ],
            customHeaders: [
                "X-Trace-ID": "trace-1",
                "Host": "attacker.example",
                "Range": "bytes=0-10",
                "Cookie": "forged=value",
                "Authorization": "Bearer secret-token"
            ],
            source: .webpageResource
        )

        let headers = context.effectiveHeaders()
        XCTAssertEqual(headers["Cookie"], "session=secret; insecure=no")
        XCTAssertEqual(headers["Referer"], pageURL.absoluteString)
        XCTAssertEqual(headers["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(headers["X-Trace-ID"], "trace-1")
        XCTAssertEqual(headers["Authorization"], "Bearer secret-token")
        XCTAssertNil(headers["Host"])
        XCTAssertNil(headers["Range"])
        XCTAssertFalse(headers["Cookie"]?.contains("forged") == true)

        let publicHeaders = context.effectiveHeaders(includeCredentials: false)
        XCTAssertNil(publicHeaders["Cookie"])
        XCTAssertNil(publicHeaders["Authorization"])
        XCTAssertEqual(publicHeaders["User-Agent"], "BrowserTest/1.0")
    }

    func testBrowserRequestContextRedactsSensitiveValues() {
        let url = URL(string: "https://example.com/download.zip?token=private-value")!
        let context = BrowserRequestContext(
            url: url,
            cookies: [BrowserCookie(name: "session", value: "cookie-private", domain: "example.com")],
            customHeaders: ["Authorization": "Bearer header-private", "X-Trace": "safe"]
        )

        let redacted = context.redactedDescription
        XCTAssertFalse(redacted.contains("cookie-private"))
        XCTAssertFalse(redacted.contains("header-private"))
        XCTAssertFalse(redacted.contains("private-value"))
        XCTAssertTrue(redacted.contains("REDACTED"))
        XCTAssertTrue(redacted.contains("safe"))
        XCTAssertTrue(BrowserHeaderFilter.isApprovedForwardedHeader("Authorization"))
        XCTAssertTrue(BrowserHeaderFilter.isApprovedForwardedHeader("X-CSRF-Token"))
        XCTAssertFalse(BrowserHeaderFilter.isApprovedForwardedHeader("Sec-Fetch-Site"))
    }

    func testBrowserCredentialsAreRemovedOnCrossOriginRedirect() {
        let original = URL(string: "https://example.com/file.zip")!
        let sameOrigin = URL(string: "https://example.com:443/other.zip")!
        let crossOrigin = URL(string: "https://cdn.example.net/file.zip")!
        let headers = [
            "Cookie": "session=private",
            "Authorization": "Bearer private",
            "Referer": "https://example.com/account",
            "User-Agent": "BrowserTest/1.0",
            "X-Trace-ID": "trace-1"
        ]

        XCTAssertEqual(BrowserHeaderFilter.stripCredentialsOnRedirect(headers: headers, from: original, to: sameOrigin), headers)

        let stripped = BrowserHeaderFilter.stripCredentialsOnRedirect(headers: headers, from: original, to: crossOrigin)
        XCTAssertNil(stripped["Cookie"])
        XCTAssertNil(stripped["Authorization"])
        XCTAssertNil(stripped["Referer"])
        XCTAssertEqual(stripped["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(stripped["X-Trace-ID"], "trace-1")
    }

    func testBrowserCredentialsArePreservedForAllowlistedCrossOriginOrigins() {
        let original = URL(string: "https://example.com/master.m3u8")!
        let crossOriginAllowlisted = URL(string: "https://cdn.example.net/variant/720p.m3u8")!
        let crossOriginDisallowed = URL(string: "https://other.untrusted.com/child.m3u8")!
        let headers = [
            "Cookie": "session=private",
            "Authorization": "Bearer private",
            "Referer": "https://example.com/watch",
            "User-Agent": "BrowserTest/1.0",
            "X-Trace-ID": "trace-1"
        ]

        let preserved = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: original,
            to: crossOriginAllowlisted,
            allowedOrigins: ["cdn.example.net"]
        )
        XCTAssertEqual(preserved["Cookie"], "session=private")
        XCTAssertEqual(preserved["Authorization"], "Bearer private")
        XCTAssertEqual(preserved["Referer"], "https://example.com/watch")
        XCTAssertEqual(preserved["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(preserved["X-Trace-ID"], "trace-1")

        let stripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: original,
            to: crossOriginDisallowed,
            allowedOrigins: ["cdn.example.net"]
        )
        XCTAssertNil(stripped["Cookie"])
        XCTAssertNil(stripped["Authorization"])
        XCTAssertNil(stripped["Referer"])
        XCTAssertEqual(stripped["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(stripped["X-Trace-ID"], "trace-1")
    }

    func testBrowserRequestContextVerifiedAllowlistMatchingAndCredentialForwarding() throws {
        let masterURL = URL(string: "https://video.example.com/master.m3u8")!
        let childURL = URL(string: "https://edge.cdn-streaming.net/hls/720p.m3u8")!
        let untrustedURL = URL(string: "https://attacker.com/evil.m3u8")!

        let context = BrowserRequestContext(
            url: masterURL,
            pageURL: URL(string: "https://video.example.com/watch")!,
            userAgent: "TestAgent/1.0",
            cookies: [
                BrowserCookie(name: "auth_session", value: "token-abc-123", domain: "video.example.com", isSecure: true)
            ],
            customHeaders: [
                "Authorization": "Bearer master-jwt-token",
                "X-Api-Key": "api-key-999"
            ],
            allowedCredentialOrigins: ["*.cdn-streaming.net"]
        )

        XCTAssertTrue(context.isAllowedCredentialOrigin(childURL))
        XCTAssertFalse(context.isAllowedCredentialOrigin(untrustedURL))

        // Child URL on allowlisted host receives cookies and custom auth headers
        let childHeaders = context.effectiveHeaders(for: childURL)
        XCTAssertEqual(childHeaders["Cookie"], "auth_session=token-abc-123")
        XCTAssertEqual(childHeaders["Authorization"], "Bearer master-jwt-token")
        XCTAssertEqual(childHeaders["X-Api-Key"], "api-key-999")
        XCTAssertEqual(childHeaders["User-Agent"], "TestAgent/1.0")

        // Untrusted URL does NOT receive cookies
        let untrustedHeaders = context.effectiveHeaders(for: untrustedURL)
        XCTAssertNil(untrustedHeaders["Cookie"])

        // Strip credentials on redirect honors allowlist
        let strippedAllowed = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: childHeaders,
            from: masterURL,
            to: childURL,
            allowedOrigins: context.allowedCredentialOrigins
        )
        XCTAssertEqual(strippedAllowed["Authorization"], "Bearer master-jwt-token")
        XCTAssertEqual(strippedAllowed["Cookie"], "auth_session=token-abc-123")

        // Strip credentials on redirect for untrusted removes them
        let strippedUntrusted = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: childHeaders,
            from: masterURL,
            to: untrustedURL,
            allowedOrigins: context.allowedCredentialOrigins
        )
        XCTAssertNil(strippedUntrusted["Authorization"])
        XCTAssertNil(strippedUntrusted["Cookie"])

        // Codable round-trip preserves allowlist
        let encoded = try JSONEncoder().encode(context)
        let decoded = try JSONDecoder().decode(BrowserRequestContext.self, from: encoded)
        XCTAssertEqual(decoded.allowedCredentialOrigins, ["*.cdn-streaming.net"])
        XCTAssertEqual(decoded, context)
    }

    func testBrowserCredentialsAndRefererAreStrippedOnHTTPSDowngradeToHTTP() {
        let secureOrigin = URL(string: "https://example.com/file.zip")!
        let insecureSameHost = URL(string: "http://example.com/file.zip")!
        let insecureSubdomain = URL(string: "http://cdn.example.com/file.zip")!

        let headers = [
            "Cookie": "session=private",
            "Authorization": "Bearer private",
            "Referer": "https://example.com/account",
            "Origin": "https://example.com",
            "User-Agent": "BrowserTest/1.0",
            "X-Trace-ID": "trace-downgrade"
        ]

        // Even though same-host / same-site, an insecure downgrade must strip cookies, referer, origin, and authorization
        let sameHostStripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: secureOrigin,
            to: insecureSameHost
        )
        XCTAssertNil(sameHostStripped["Cookie"], "Cookies must not leak over unencrypted HTTP downgrade")
        XCTAssertNil(sameHostStripped["Authorization"], "Authorization must not leak over unencrypted HTTP downgrade")
        XCTAssertNil(sameHostStripped["Referer"], "Referer must not be sent on HTTPS -> HTTP downgrade (RFC 7231 §5.5.2)")
        XCTAssertNil(sameHostStripped["Origin"], "Origin must not leak HTTPS scheme over unencrypted HTTP")
        XCTAssertEqual(sameHostStripped["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(sameHostStripped["X-Trace-ID"], "trace-downgrade")

        let subdomainStripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: secureOrigin,
            to: insecureSubdomain
        )
        XCTAssertNil(subdomainStripped["Cookie"])
        XCTAssertNil(subdomainStripped["Authorization"])
        XCTAssertNil(subdomainStripped["Referer"])
        XCTAssertNil(subdomainStripped["Origin"])
        XCTAssertEqual(subdomainStripped["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(subdomainStripped["X-Trace-ID"], "trace-downgrade")
    }

    func testBrowserRequestContextRedirectResolved() {
        let originalURL = URL(string: "https://video.example.com/master.m3u8")!
        let pageURL = URL(string: "https://video.example.com/watch")!
        let context = BrowserRequestContext(
            url: originalURL,
            pageURL: pageURL,
            userAgent: "TestAgent/1.0",
            cookies: [
                BrowserCookie(name: "session", value: "secret-cookie", domain: "video.example.com", isSecure: true),
                BrowserCookie(name: "cdn_token", value: "cdn-val", domain: ".cdn-stream.com", isSecure: true)
            ],
            customHeaders: [
                "Authorization": "Bearer jwt-token",
                "X-Api-Key": "key-123",
                "X-Trace-ID": "trace-456"
            ],
            allowedCredentialOrigins: ["cdn-stream.com"]
        )

        // 1. Same-origin redirect preserves credentials, cookies, and updates url
        let sameOriginURL = URL(string: "https://video.example.com/cdn/final_master.m3u8")!
        let sameOriginResolved = context.redirectResolved(to: sameOriginURL)
        XCTAssertEqual(sameOriginResolved.url, sameOriginURL)
        XCTAssertEqual(sameOriginResolved.pageURL, pageURL)
        XCTAssertEqual(sameOriginResolved.customHeaders["Authorization"], "Bearer jwt-token")
        XCTAssertEqual(sameOriginResolved.customHeaders["X-Api-Key"], "key-123")
        XCTAssertEqual(sameOriginResolved.customHeaders["X-Trace-ID"], "trace-456")
        XCTAssertEqual(sameOriginResolved.cookies.count, 2)

        // 2. Allowlisted cross-origin redirect preserves credentials and updates url
        let allowlistedURL = URL(string: "https://cdn-stream.com/live/variant.m3u8")!
        let allowlistedResolved = context.redirectResolved(to: allowlistedURL)
        XCTAssertEqual(allowlistedResolved.url, allowlistedURL)
        XCTAssertEqual(allowlistedResolved.customHeaders["Authorization"], "Bearer jwt-token")
        XCTAssertEqual(allowlistedResolved.customHeaders["X-Api-Key"], "key-123")
        XCTAssertEqual(allowlistedResolved.customHeaders["X-Trace-ID"], "trace-456")
        XCTAssertEqual(allowlistedResolved.cookies.count, 2)

        // 3. Untrusted cross-origin redirect strips sensitive credentials and domain cookies
        let untrustedURL = URL(string: "https://untrusted-host.com/stream.m3u8")!
        let untrustedResolved = context.redirectResolved(to: untrustedURL)
        XCTAssertEqual(untrustedResolved.url, untrustedURL)
        XCTAssertNil(untrustedResolved.customHeaders["Authorization"])
        XCTAssertNil(untrustedResolved.customHeaders["X-Api-Key"])
        XCTAssertEqual(untrustedResolved.customHeaders["X-Trace-ID"], "trace-456")
        XCTAssertEqual(untrustedResolved.cookies.count, 0)

        // 4. Insecure HTTP downgrade strips credentials and cookies completely
        let downgradeURL = URL(string: "http://cdn-stream.com/stream.m3u8")!
        let downgradeResolved = context.redirectResolved(to: downgradeURL)
        XCTAssertEqual(downgradeResolved.url, downgradeURL)
        XCTAssertNil(downgradeResolved.customHeaders["Authorization"])
        XCTAssertNil(downgradeResolved.customHeaders["X-Api-Key"])
        XCTAssertNil(downgradeResolved.customHeaders["Cookie"])
        XCTAssertEqual(downgradeResolved.cookies.count, 0)
    }

    func testPublicSuffixAndSchemefulSameSiteRedirectSecurity() {
        // 1. site1.co.uk → site2.co.uk: unrelated (ccTLD multi-part public suffix)
        let coUkSite1 = URL(string: "https://site1.co.uk/media")!
        let coUkSite2 = URL(string: "https://site2.co.uk/media")!
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(coUkSite1, coUkSite2))
        XCTAssertFalse(BrowserHeaderFilter.isSameSiteOrSubdomain(coUkSite1, coUkSite2))

        // 2. site1.com.au → site2.com.au: unrelated
        let comAuSite1 = URL(string: "https://site1.com.au/video")!
        let comAuSite2 = URL(string: "https://site2.com.au/video")!
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(comAuSite1, comAuSite2))
        XCTAssertFalse(BrowserHeaderFilter.isSameSiteOrSubdomain(comAuSite1, comAuSite2))

        // 3. user.github.io → attacker.github.io: unrelated (multi-part platform public suffix)
        let githubUser = URL(string: "https://user.github.io/app")!
        let githubAttacker = URL(string: "https://attacker.github.io/exploit")!
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(githubUser, githubAttacker))
        XCTAssertFalse(BrowserHeaderFilter.isSameSiteOrSubdomain(githubUser, githubAttacker))

        // 4. video.example.com → cdn.example.com: same registrable domain
        let exampleVideo = URL(string: "https://video.example.com/stream.m3u8")!
        let exampleCDN = URL(string: "https://cdn.example.com/stream.m3u8")!
        XCTAssertTrue(BrowserHeaderFilter.isSchemefulSameSite(exampleVideo, exampleCDN))
        XCTAssertTrue(BrowserHeaderFilter.isSameSiteOrSubdomain(exampleVideo, exampleCDN))

        // 5. https://example.com → http://example.com: schemeful cross-site (scheme difference)
        let httpsExample = URL(string: "https://example.com/asset.mp4")!
        let httpExample = URL(string: "http://example.com/asset.mp4")!
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(httpsExample, httpExample))
        XCTAssertFalse(BrowserHeaderFilter.isSameSiteOrSubdomain(httpsExample, httpExample))

        // 6. Cross-origin redirect: no leaked Authorization header
        let authHeaders = [
            "Authorization": "Bearer secret-token",
            "Cookie": "session=abc",
            "User-Agent": "LID/1.0"
        ]
        let stripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: authHeaders,
            from: exampleVideo,
            to: exampleCDN
        )
        XCTAssertNil(stripped["Authorization"], "Authorization must NEVER be forwarded across origins (RFC 7235 §2.2)")
        // Same-site retains raw Cookie in header dict, but Authorization is stripped
        XCTAssertEqual(stripped["Cookie"], "session=abc")
        XCTAssertEqual(stripped["User-Agent"], "LID/1.0")

        // Cross-site redirect: both Authorization and Cookie must be stripped
        let crossSiteStripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: authHeaders,
            from: coUkSite1,
            to: coUkSite2
        )
        XCTAssertNil(crossSiteStripped["Authorization"])
        XCTAssertNil(crossSiteStripped["Cookie"])

        // 7. Valid parent-domain cookie: still eligible for a matching subdomain
        let parentCookie = BrowserCookie(
            name: "cdn_auth",
            value: "valid_token",
            domain: ".example.com",
            path: "/"
        )
        XCTAssertTrue(parentCookie.matches(url: exampleCDN))
        XCTAssertTrue(parentCookie.matches(url: exampleVideo))

        // Host-only cookie: not eligible for a different subdomain
        let hostOnlyCookie = BrowserCookie(
            name: "host_session",
            value: "host_only",
            domain: "video.example.com",
            path: "/"
        )
        XCTAssertTrue(hostOnlyCookie.matches(url: exampleVideo))
        XCTAssertFalse(hostOnlyCookie.matches(url: exampleCDN))
    }

    func testPublicSuffixWildcardAndExceptionRules() {
        // 1. Wildcard rule (*.ck):
        // Cook Islands wildcard: any direct subdomain under .ck is a public suffix
        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "foo.ck"), "foo.ck")
        XCTAssertNil(PublicSuffixList.registrableDomain(for: "foo.ck"), "foo.ck is a public suffix itself")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "bar.foo.ck"), "bar.foo.ck")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "www.bar.foo.ck"), "bar.foo.ck")

        // 2. Exception rule (!www.ck):
        // Overrides *.ck exception so www.ck is an ordinary registrable domain under .ck
        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "www.ck"), "ck")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "www.ck"), "www.ck")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "sub.www.ck"), "www.ck")

        // 3. Wildcard and exception in Japanese geo domains (*.tokyo.jp and !metro.tokyo.jp):
        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "other.tokyo.jp"), "other.tokyo.jp")
        XCTAssertNil(PublicSuffixList.registrableDomain(for: "other.tokyo.jp"))
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "app.other.tokyo.jp"), "app.other.tokyo.jp")

        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "metro.tokyo.jp"), "tokyo.jp")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "metro.tokyo.jp"), "metro.tokyo.jp")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "sub.metro.tokyo.jp"), "metro.tokyo.jp")

        // 4. Kawasaki exception rule (!city.kawasaki.jp vs *.kawasaki.jp):
        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "city.kawasaki.jp"), "kawasaki.jp")
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "city.kawasaki.jp"), "city.kawasaki.jp")
        XCTAssertEqual(PublicSuffixList.publicSuffix(for: "ward.kawasaki.jp"), "ward.kawasaki.jp")

        // 5. Dynamic runtime rule registration (arbitrary PSL rules):
        let psl = PublicSuffixList()
        psl.addRule("*.custom.test")
        psl.addRule("!exempt.custom.test")

        XCTAssertEqual(psl.publicSuffix(for: "wild.custom.test"), "wild.custom.test")
        XCTAssertNil(psl.registrableDomain(for: "wild.custom.test"))
        XCTAssertEqual(psl.registrableDomain(for: "app.wild.custom.test"), "app.wild.custom.test")

        XCTAssertEqual(psl.publicSuffix(for: "exempt.custom.test"), "custom.test")
        XCTAssertEqual(psl.registrableDomain(for: "exempt.custom.test"), "exempt.custom.test")
        XCTAssertEqual(psl.registrableDomain(for: "sub.exempt.custom.test"), "exempt.custom.test")

        // 6. Expanded built-in rules, trailing-dot normalization, and official PSL data loading:
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(
            URL(string: "https://bucket-a.r2.dev/file.mp4")!,
            URL(string: "https://bucket-b.r2.dev/file.mp4")!
        ))
        XCTAssertFalse(BrowserHeaderFilter.isSchemefulSameSite(
            URL(string: "https://site1.com.ar/video")!,
            URL(string: "https://site2.com.ar/video")!
        ))
        XCTAssertEqual(PublicSuffixList.registrableDomain(for: "sub.site.gouv.fr."), "site.gouv.fr")

        let customPSL = PublicSuffixList()
        customPSL.loadRules(fromPSLData: """
        // ===BEGIN TEST SECTION===

        // Comment line
        custom.tld
        *.dyn.tld
        !safe.dyn.tld
        """, replaceExisting: true)
        XCTAssertEqual(customPSL.publicSuffix(for: "app.custom.tld"), "custom.tld")
        XCTAssertEqual(customPSL.registrableDomain(for: "app.custom.tld"), "app.custom.tld")
        XCTAssertEqual(customPSL.publicSuffix(for: "x.dyn.tld"), "x.dyn.tld")
        XCTAssertEqual(customPSL.registrableDomain(for: "safe.dyn.tld"), "safe.dyn.tld")
    }

    func testSensitiveCustomHeadersDoNotCrossOriginsOnSameSiteAlone() {
        let sourceURL = URL(string: "https://www.example.com/watch")!
        let siblingSubdomainURL = URL(string: "https://cdn.example.com/segment.ts")!

        let context = BrowserRequestContext(
            url: sourceURL,
            pageURL: sourceURL,
            customHeaders: [
                "Authorization": "Bearer origin-secret",
                "X-Api-Key": "api-secret",
                "X-Auth-Token": "token-secret",
                "X-Trace-ID": "trace-ok"
            ]
        )

        // Same-origin includes sensitive custom headers
        let sameOriginHeaders = context.effectiveHeaders(for: sourceURL)
        XCTAssertEqual(sameOriginHeaders["Authorization"], "Bearer origin-secret")
        XCTAssertEqual(sameOriginHeaders["X-Api-Key"], "api-secret")
        XCTAssertEqual(sameOriginHeaders["X-Auth-Token"], "token-secret")

        // Same-site sibling subdomain without explicit allowlist must NOT receive sensitive custom headers
        let siblingHeaders = context.effectiveHeaders(for: siblingSubdomainURL)
        XCTAssertNil(siblingHeaders["Authorization"])
        XCTAssertNil(siblingHeaders["X-Api-Key"])
        XCTAssertNil(siblingHeaders["X-Auth-Token"])
        XCTAssertEqual(siblingHeaders["X-Trace-ID"], "trace-ok")

        // Redirect stripping also blocks sensitive custom headers across same-site origins without allowlist
        let stripped = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: [
                "Authorization": "Bearer origin-secret",
                "X-Api-Key": "api-secret",
                "Cookie": "session=abc",
                "X-Trace-ID": "trace-ok"
            ],
            from: sourceURL,
            to: siblingSubdomainURL
        )
        XCTAssertNil(stripped["Authorization"])
        XCTAssertNil(stripped["X-Api-Key"])
        XCTAssertEqual(stripped["Cookie"], "session=abc")
        XCTAssertEqual(stripped["X-Trace-ID"], "trace-ok")

        // Explicitly allowlisting the sibling origin permits forwarding
        let allowlistedContext = BrowserRequestContext(
            url: sourceURL,
            pageURL: sourceURL,
            customHeaders: [
                "Authorization": "Bearer origin-secret",
                "X-Api-Key": "api-secret"
            ],
            allowedCredentialOrigins: ["cdn.example.com"]
        )
        let allowlistedHeaders = allowlistedContext.effectiveHeaders(for: siblingSubdomainURL)
        XCTAssertEqual(allowlistedHeaders["Authorization"], "Bearer origin-secret")
        XCTAssertEqual(allowlistedHeaders["X-Api-Key"], "api-secret")
    }

    func testCookieHeaderPreservesSameNameCookiesAcrossDistinctPaths() {
        let targetURL = URL(string: "https://example.com/app/stream/video.mp4")!
        let context = BrowserRequestContext(
            url: targetURL,
            cookies: [
                BrowserCookie(name: "session", value: "root_val", domain: ".example.com", path: "/", isSecure: true),
                BrowserCookie(name: "session", value: "app_val", domain: ".example.com", path: "/app", isSecure: true),
                BrowserCookie(name: "session", value: "app_val", domain: ".example.com", path: "/app", isSecure: true)
            ]
        )

        let headers = context.effectiveHeaders(for: targetURL)
        // RFC 6265 §5.4: more specific path first, both distinct-path cookies preserved, exact duplicate collapsed
        XCTAssertEqual(headers["Cookie"], "session=app_val; session=root_val")
    }

    func testCookieHostOnlyVsDomainCookieSemantics() {
        let exactHostURL = URL(string: "https://video.example.com/watch")!
        let subHostURL = URL(string: "https://sub.video.example.com/watch")!
        let siblingHostURL = URL(string: "https://cdn.example.com/watch")!
        let apexURL = URL(string: "https://example.com/watch")!

        // 1. Host-only cookie (explicitly marked or default without leading dot):
        let hostOnlyCookie = BrowserCookie(
            name: "host_only_token",
            value: "secret",
            domain: "video.example.com",
            isHostOnly: true
        )
        XCTAssertTrue(hostOnlyCookie.isHostOnly)
        // Must match exact host:
        XCTAssertTrue(hostOnlyCookie.matches(url: exactHostURL))
        // RFC 6265 §5.3 step 6: A host-only cookie must NEVER match a subdomain:
        XCTAssertFalse(hostOnlyCookie.matches(url: subHostURL), "Host-only cookies must not match subdomains")
        XCTAssertFalse(hostOnlyCookie.matches(url: siblingHostURL))
        XCTAssertFalse(hostOnlyCookie.matches(url: apexURL))

        // 2. Domain-scoped cookie (domain begins with dot or isHostOnly is false):
        let domainCookie = BrowserCookie(
            name: "domain_token",
            value: "domain_secret",
            domain: ".example.com",
            isHostOnly: false
        )
        XCTAssertFalse(domainCookie.isHostOnly)
        // Must match apex and all subdomains:
        XCTAssertTrue(domainCookie.matches(url: apexURL))
        XCTAssertTrue(domainCookie.matches(url: exactHostURL))
        XCTAssertTrue(domainCookie.matches(url: subHostURL))
        XCTAssertTrue(domainCookie.matches(url: siblingHostURL))
        XCTAssertFalse(domainCookie.matches(url: URL(string: "https://attacker.com/watch")!))

        // 3. Foundation HTTPCookie conversion preserves host-only semantics
        let hostOnlyHTTP = hostOnlyCookie.toHTTPCookie()!
        let roundTrippedHostOnly = BrowserCookie(from: hostOnlyHTTP)!
        XCTAssertTrue(roundTrippedHostOnly.isHostOnly)
        XCTAssertTrue(roundTrippedHostOnly.matches(url: exactHostURL))
        XCTAssertFalse(roundTrippedHostOnly.matches(url: subHostURL))

        let domainHTTP = domainCookie.toHTTPCookie()!
        let roundTrippedDomain = BrowserCookie(from: domainHTTP)!
        XCTAssertFalse(roundTrippedDomain.isHostOnly)
        XCTAssertTrue(roundTrippedDomain.matches(url: subHostURL))
    }

    func testWebKitCompatibleCookieMatchingEdgeCases() {
        // 1. Secure cookies allowed on localhost / loopback in WebKit / Secure Contexts
        let localhostSecureCookie = BrowserCookie(
            name: "local_auth",
            value: "secret",
            domain: "localhost",
            isSecure: true
        )
        XCTAssertTrue(localhostSecureCookie.matches(url: URL(string: "http://localhost:8080/api")!))
        XCTAssertTrue(localhostSecureCookie.matches(url: URL(string: "https://localhost:8080/api")!))

        let ipSecureCookie = BrowserCookie(
            name: "ip_auth",
            value: "secret",
            domain: "127.0.0.1",
            isSecure: true
        )
        XCTAssertTrue(ipSecureCookie.matches(url: URL(string: "http://127.0.0.1:3000/media")!))

        // But secure cookie must still reject non-localhost plain HTTP
        let remoteSecureCookie = BrowserCookie(
            name: "remote_auth",
            value: "secret",
            domain: "example.com",
            isSecure: true
        )
        XCTAssertFalse(remoteSecureCookie.matches(url: URL(string: "http://example.com/media")!))
        XCTAssertTrue(remoteSecureCookie.matches(url: URL(string: "https://example.com/media")!))

        // 2. FQDN trailing dot handling
        let trailingDotCookie = BrowserCookie(
            name: "dot_cookie",
            value: "val",
            domain: ".example.com."
        )
        XCTAssertTrue(trailingDotCookie.matches(url: URL(string: "https://example.com/video")!))
        XCTAssertTrue(trailingDotCookie.matches(url: URL(string: "https://video.example.com/video")!))
        XCTAssertTrue(trailingDotCookie.matches(url: URL(string: "https://video.example.com./video")!))

        // 3. Percent-encoded and normalized path matching
        let encodedPathCookie = BrowserCookie(
            name: "path_cookie",
            value: "val",
            domain: "example.com",
            path: "/stream media/"
        )
        XCTAssertTrue(encodedPathCookie.matches(url: URL(string: "https://example.com/stream%20media/segment1.ts")!))
        XCTAssertTrue(encodedPathCookie.matches(url: URL(string: "https://example.com/stream%20media/")!))
        XCTAssertFalse(encodedPathCookie.matches(url: URL(string: "https://example.com/other/segment1.ts")!))
    }

    func testBrowserRequestContextThirdPartyAndUpdatedCookies() {
        let manifestURL = URL(string: "https://web.example.com/stream/manifest.m3u8")!
        let cdnSegmentURL = URL(string: "https://edge.cdn.net/hls/seg1.ts")!

        let initialCookie = BrowserCookie(
            name: "session_id",
            value: "old_session_1",
            domain: "web.example.com",
            path: "/"
        )
        let thirdPartyCookie = BrowserCookie(
            name: "cdn_auth",
            value: "cdn_token_xyz",
            domain: ".cdn.net",
            path: "/"
        )

        let initialContext = BrowserRequestContext(
            url: manifestURL,
            pageURL: URL(string: "https://web.example.com/watch")!,
            userAgent: "TestBrowser/1.0",
            cookies: [initialCookie, thirdPartyCookie]
        )

        // 1. Effective headers for manifest should only get manifest cookies
        let manifestHeaders = initialContext.effectiveHeaders(for: manifestURL)
        XCTAssertEqual(manifestHeaders["Cookie"], "session_id=old_session_1")

        // 2. Effective headers for third-party CDN segment gets third-party cookie
        let cdnHeaders = initialContext.effectiveHeaders(for: cdnSegmentURL)
        XCTAssertEqual(cdnHeaders["Cookie"], "cdn_auth=cdn_token_xyz")

        // 3. Updating cookies with refreshed session
        let updatedCookie = BrowserCookie(
            name: "session_id",
            value: "new_session_2",
            domain: "web.example.com",
            path: "/"
        )
        let newThirdPartyCookie = BrowserCookie(
            name: "edge_token",
            value: "edge_val",
            domain: ".cdn.net",
            path: "/"
        )

        let refreshedContext = initialContext.updatingCookies(with: [updatedCookie, newThirdPartyCookie])
        let refreshedManifestHeaders = refreshedContext.effectiveHeaders(for: manifestURL)
        XCTAssertEqual(refreshedManifestHeaders["Cookie"], "session_id=new_session_2")

        let refreshedCdnHeaders = refreshedContext.effectiveHeaders(for: cdnSegmentURL)
        XCTAssertTrue(refreshedCdnHeaders["Cookie"]?.contains("cdn_auth=cdn_token_xyz") == true)
        XCTAssertTrue(refreshedCdnHeaders["Cookie"]?.contains("edge_token=edge_val") == true)
    }

    func testBrowserRequestContextSuppressesRefererAndOriginOnHTTPDowngrade() {
        let securePage = URL(string: "https://example.com/watch")!
        let context = BrowserRequestContext(
            url: URL(string: "https://example.com/video.mp4")!,
            pageURL: securePage,
            userAgent: "BrowserTest/1.0",
            customHeaders: [
                "Origin": "https://example.com",
                "X-Trace-ID": "trace-ctx"
            ]
        )

        let insecureDest = URL(string: "http://example.com/video.mp4")!
        let headers = context.effectiveHeaders(for: insecureDest)

        XCTAssertNil(headers["Referer"], "Referer must be omitted when target URL is HTTP and page is HTTPS")
        XCTAssertNil(headers["Origin"], "Origin must be omitted when target URL is HTTP and origin is HTTPS")
        XCTAssertEqual(headers["User-Agent"], "BrowserTest/1.0")
        XCTAssertEqual(headers["X-Trace-ID"], "trace-ctx")

        let secureDest = URL(string: "https://example.com/video.mp4")!
        let secureHeaders = context.effectiveHeaders(for: secureDest)
        XCTAssertEqual(secureHeaders["Referer"], "https://example.com/watch")
        XCTAssertEqual(secureHeaders["Origin"], "https://example.com")
    }

    func testCustomAuthorizationHeaderDetection() {
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("Authorization"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("Proxy-Authorization"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Auth-Token"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Custom-Auth"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Access-Token"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Signature"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Media-Token"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Playback-Token"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-CDN-Auth"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Api-Key"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("x-session-secret"))
        XCTAssertTrue(BrowserHeaderFilter.isCustomAuthorizationHeader("X-Bearer-Token"))

        XCTAssertFalse(BrowserHeaderFilter.isCustomAuthorizationHeader("Content-Type"))
        XCTAssertFalse(BrowserHeaderFilter.isCustomAuthorizationHeader("Accept"))
        XCTAssertFalse(BrowserHeaderFilter.isCustomAuthorizationHeader("User-Agent"))

        // Approved forwarded header should approve custom authorization headers
        XCTAssertTrue(BrowserHeaderFilter.isApprovedForwardedHeader("X-Custom-Auth"))
        XCTAssertTrue(BrowserHeaderFilter.isApprovedForwardedHeader("X-Media-Token"))
        XCTAssertTrue(BrowserHeaderFilter.isApprovedForwardedHeader("X-Playback-Token"))
    }

    func testBrowserRequestContextCustomAuthHeadersRequireAllowlistForSameSiteSubdomain() {
        let pageURL = URL(string: "https://portal.example.com/watch")!
        let mediaURL = URL(string: "https://portal.example.com/stream/manifest.m3u8")!
        let cdnURL = URL(string: "https://cdn.example.com/stream/segment.ts")!
        let untrustedURL = URL(string: "https://malicious.org/segment.ts")!
        let downgradeURL = URL(string: "http://cdn.example.com/segment.ts")!

        let context = BrowserRequestContext(
            url: mediaURL,
            pageURL: pageURL,
            customHeaders: [
                "Authorization": "Bearer standard-token",
                "X-Custom-Auth": "custom-val",
                "X-Media-Token": "media-val",
                "X-Api-Key": "key-val",
                "X-Trace-ID": "trace-val"
            ]
        )

        // 1. Same-site subdomain without explicit allowlist must NOT receive sensitive custom headers
        let cdnHeaders = context.effectiveHeaders(for: cdnURL)
        XCTAssertNil(cdnHeaders["Authorization"])
        XCTAssertNil(cdnHeaders["X-Custom-Auth"])
        XCTAssertNil(cdnHeaders["X-Media-Token"])
        XCTAssertNil(cdnHeaders["X-Api-Key"])
        XCTAssertEqual(cdnHeaders["X-Trace-ID"], "trace-val")

        // 1b. Explicitly allowlisting the CDN origin permits forwarding sensitive custom headers
        let allowlistedContext = context.addingAllowedCredentialOrigins(["cdn.example.com"])
        let allowlistedHeaders = allowlistedContext.effectiveHeaders(for: cdnURL)
        XCTAssertEqual(allowlistedHeaders["X-Custom-Auth"], "custom-val")
        XCTAssertEqual(allowlistedHeaders["X-Media-Token"], "media-val")
        XCTAssertEqual(allowlistedHeaders["X-Api-Key"], "key-val")

        // 2. Untrusted cross-site gets NO credentials
        let untrustedHeaders = allowlistedContext.effectiveHeaders(for: untrustedURL)
        XCTAssertNil(untrustedHeaders["X-Custom-Auth"])
        XCTAssertNil(untrustedHeaders["X-Media-Token"])
        XCTAssertNil(untrustedHeaders["X-Api-Key"])
        XCTAssertNil(untrustedHeaders["Authorization"])

        // 3. Cleartext downgrade gets NO credentials even if allowlisted
        let downgradeHeaders = allowlistedContext.effectiveHeaders(for: downgradeURL)
        XCTAssertNil(downgradeHeaders["X-Custom-Auth"])
        XCTAssertNil(downgradeHeaders["X-Media-Token"])
        XCTAssertNil(downgradeHeaders["Authorization"])
    }

    func testBrowserHeaderFilterStripCredentialsOnRedirectCustomAuthHeaders() {
        let originalURL = URL(string: "https://auth.example.com/stream.m3u8")!
        let sameSiteCDN = URL(string: "https://cdn.example.com/stream.m3u8")!
        let partnerCDN = URL(string: "https://edge.partnercdn.net/stream.m3u8")!
        let untrustedCrossSite = URL(string: "https://thirdparty.com/stream.m3u8")!
        let insecureDowngrade = URL(string: "http://cdn.example.com/stream.m3u8")!

        let headers: [String: String] = [
            "Authorization": "Bearer token",
            "X-Custom-Auth": "auth123",
            "X-Signature": "sig456",
            "X-Normal-Header": "foo"
        ]

        // 1. Same-site without allowlist: sensitive headers stripped across origins (same-site alone is insufficient)
        let sameSiteResult = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: originalURL,
            to: sameSiteCDN
        )
        XCTAssertNil(sameSiteResult["Authorization"])
        XCTAssertNil(sameSiteResult["X-Custom-Auth"])
        XCTAssertNil(sameSiteResult["X-Signature"])
        XCTAssertEqual(sameSiteResult["X-Normal-Header"], "foo")

        // 2. Allowlisted cross-site: both standard and custom auth preserved
        let partnerResult = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: originalURL,
            to: partnerCDN,
            allowedOrigins: ["edge.partnercdn.net"]
        )
        XCTAssertEqual(partnerResult["Authorization"], "Bearer token")
        XCTAssertEqual(partnerResult["X-Custom-Auth"], "auth123")
        XCTAssertEqual(partnerResult["X-Signature"], "sig456")

        // 3. Untrusted cross-site: all credentials stripped
        let crossSiteResult = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: originalURL,
            to: untrustedCrossSite
        )
        XCTAssertNil(crossSiteResult["Authorization"])
        XCTAssertNil(crossSiteResult["X-Custom-Auth"])
        XCTAssertNil(crossSiteResult["X-Signature"])

        // 4. Insecure HTTP downgrade: all credentials stripped
        let downgradeResult = BrowserHeaderFilter.stripCredentialsOnRedirect(
            headers: headers,
            from: originalURL,
            to: insecureDowngrade,
            allowedOrigins: ["cdn.example.com"]
        )
        XCTAssertNil(downgradeResult["Authorization"])
        XCTAssertNil(downgradeResult["X-Custom-Auth"])
        XCTAssertNil(downgradeResult["X-Signature"])
    }

    func testBrowserRequestContextCanBeAttachedToResourceAndHandoff() {
        let url = URL(string: "https://example.com/file.pdf")!
        let context = BrowserRequestContext(url: url, source: .webpageResource)
        let resource = WebpageResource(
            url: url,
            title: "Report",
            suggestedFilename: "file.pdf",
            resourceType: .document,
            requestContext: context
        )
        let handoff = BrowserDownloadInterceptionManager().prepareHandoff(
            originalURL: url,
            requestContext: resource.requestContext
        )

        XCTAssertEqual(resource.requestContext, context)
        XCTAssertEqual(handoff?.requestContext, context)
    }

    func testPrepareHandoffStripsContextOnInsecureDowngrade() {
        let secureOriginal = URL(string: "https://example.com/download.zip")!
        let insecureFinal = URL(string: "http://example.com/files/download.zip")!
        let context = BrowserRequestContext(
            url: secureOriginal,
            pageURL: URL(string: "https://example.com/page")!,
            cookies: [BrowserCookie(name: "token", value: "secret123", domain: "example.com")]
        )

        let manager = BrowserDownloadInterceptionManager()
        let handoff = manager.prepareHandoff(
            originalURL: secureOriginal,
            finalURL: insecureFinal,
            requestContext: context
        )

        XCTAssertNotNil(handoff)
        XCTAssertEqual(handoff?.finalURL, insecureFinal)
        XCTAssertNil(handoff?.requestContext, "Insecure HTTPS -> HTTP downgrade must strip requestContext from handoff")
    }

    func testPrepareHandoffStripsContextOnCrossOriginWithoutMatchingCookies() {
        let original = URL(string: "https://trusted.example/download.bin")!
        let crossOrigin = URL(string: "https://unrelated.cdn.net/download.bin")!
        let context = BrowserRequestContext(
            url: original,
            cookies: [BrowserCookie(name: "scoped", value: "token", domain: "trusted.example")]
        )

        let manager = BrowserDownloadInterceptionManager()
        let handoff = manager.prepareHandoff(
            originalURL: original,
            finalURL: crossOrigin,
            requestContext: context
        )

        XCTAssertNotNil(handoff)
        XCTAssertEqual(handoff?.finalURL, crossOrigin)
        XCTAssertNil(handoff?.requestContext, "Cross-origin redirection without matching cookies must strip requestContext")
    }

    // MARK: - 7.5. Browser Request Context Manifest Cache Key Tests

    func testManifestCacheKeyPreservesCaseSensitivePathAndQueryTokens() {
        let urlA = URL(string: "https://cdn.example.com/Streams/VOD_Alpha/master.m3u8?token=AbCdEf123&Expires=1700000000")!
        let urlB = URL(string: "https://cdn.example.com/Streams/vod_alpha/master.m3u8?token=AbCdEf123&Expires=1700000000")!
        let urlC = URL(string: "https://cdn.example.com/Streams/VOD_Alpha/master.m3u8?token=abcdef123&Expires=1700000000")!
        let urlUpperCaseHost = URL(string: "HTTPS://CDN.EXAMPLE.COM/Streams/VOD_Alpha/master.m3u8?token=AbCdEf123&Expires=1700000000")!

        let keyA = BrowserRequestContext.manifestCacheKey(for: urlA)
        let keyB = BrowserRequestContext.manifestCacheKey(for: urlB)
        let keyC = BrowserRequestContext.manifestCacheKey(for: urlC)
        let keyUpper = BrowserRequestContext.manifestCacheKey(for: urlUpperCaseHost)

        // Case-sensitive paths must yield different cache keys
        XCTAssertNotEqual(keyA, keyB, "Case-sensitive path difference must yield distinct manifest cache keys")

        // Case-sensitive query signatures/tokens must yield different cache keys
        XCTAssertNotEqual(keyA, keyC, "Case-sensitive query difference must yield distinct manifest cache keys")
        XCTAssertNotEqual(keyB, keyC)

        // Scheme and host are case-insensitive per RFC 3986 and must yield identical cache keys
        XCTAssertEqual(keyA, keyUpper, "Scheme and host case differences must normalize to identical cache key")

        // Keys must not lowercase the path or query
        XCTAssertTrue(keyA.contains("/Streams/VOD_Alpha/"), "Cache key must preserve path casing")
        XCTAssertTrue(keyA.contains("token=AbCdEf123"), "Cache key must preserve query token casing")
    }

    func testManifestCacheKeyWithContextPreservesCaseSensitivity() {
        let url1 = URL(string: "https://cdn.example.com/hls/Variant_A/index.m3u8?sig=SECRET_TOKEN")!
        let url2 = URL(string: "https://cdn.example.com/hls/Variant_A/index.m3u8?sig=secret_token")!

        let context = BrowserRequestContext(
            url: url1,
            pageURL: URL(string: "https://example.com/watch?v=VIDEO_ID")!,
            userAgent: "TestBrowser/1.0",
            cookies: [BrowserCookie(name: "SessionID", value: "Token_XYZ", domain: "cdn.example.com")]
        )

        let key1 = BrowserRequestContext.manifestCacheKey(for: url1, requestContext: context)
        let key2 = BrowserRequestContext.manifestCacheKey(for: url2, requestContext: context)

        XCTAssertNotEqual(key1, key2, "Case-sensitive query token differences with context must yield distinct cache keys")
        XCTAssertTrue(key1.contains("sig=SECRET_TOKEN"))
        XCTAssertTrue(key2.contains("sig=secret_token"))
    }

    // MARK: - 8. Browser Navigation State & Quick Links

    func testBrowserNavigationStateDefaults() {
        let state = BrowserNavigationState()
        XCTAssertNil(state.currentURL)
        XCTAssertEqual(state.title, "")
        XCTAssertFalse(state.canGoBack)
        XCTAssertFalse(state.canGoForward)
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.estimatedProgress, 0.0)
        XCTAssertNil(state.errorMessage)
    }

    func testQuickLinksContainValidURLs() {
        let defaults = BrowserQuickLink.defaults
        XCTAssertFalse(defaults.isEmpty)

        for link in defaults {
            XCTAssertFalse(link.title.isEmpty)
            XCTAssertFalse(link.urlString.isEmpty)
            let url = URL(string: link.urlString)
            XCTAssertNotNil(url)
            XCTAssertTrue(BrowserURLResolver.isValidWebNavigationURL(url))
        }
    }

    // MARK: - 9. Milestone 7B: Download Resource Classification

    func testDownloadClassifierRecognizesCommonExtensions() {
        let extensions = [
            "zip", "7z", "rar", "tar", "gz", "pdf", "epub", "apk", "ipa",
            "exe", "msi", "dmg", "pkg", "iso", "img", "mp3", "m4a", "wav",
            "flac", "mp4", "mkv", "avi", "mov", "webm", "torrent", "bin"
        ]

        for ext in extensions {
            let url = URL(string: "https://example.com/files/download_target.\(ext)")!
            let classification = BrowserDownloadClassifier.classify(url: url, canShowMIMEType: false)
            XCTAssertTrue(classification.isDownload, "Extension .\(ext) should be recognized as a downloadable resource")
            XCTAssertNotNil(classification.suggestedFilename)
            XCTAssertTrue(classification.suggestedFilename!.hasSuffix(".\(ext)"))
        }
    }

    func testDownloadClassifierRejectsUnknownExtensions() {
        let unknownUrls = [
            URL(string: "https://example.com/page.unknown")!,
            URL(string: "https://example.com/asset.xyz")!,
            URL(string: "https://example.com/data.custom")!
        ]

        for url in unknownUrls {
            let classification = BrowserDownloadClassifier.classify(url: url)
            XCTAssertFalse(classification.isDownload)
            XCTAssertEqual(classification.confidence, .none)
        }
    }

    func testCaseInsensitiveExtensionMatching() {
        let upperURLs = [
            (URL(string: "https://example.com/ARCHIVE.ZIP")!, "ARCHIVE.ZIP"),
            (URL(string: "https://example.com/Video.MP4")!, "Video.MP4"),
            (URL(string: "https://example.com/System.ISO")!, "System.ISO"),
            (URL(string: "https://example.com/Package.DMG")!, "Package.DMG")
        ]

        for (url, expectedName) in upperURLs {
            let classification = BrowserDownloadClassifier.classify(url: url, canShowMIMEType: false)
            XCTAssertTrue(classification.isDownload)
            XCTAssertEqual(classification.suggestedFilename, expectedName)
        }
    }

    func testURLWithQueryParametersAfterExtension() {
        let urlWithQuery = URL(string: "https://cdn.example.com/build-v2.5.zip?token=secret123&auth_signature=abcdef&download=true")!
        let classification = BrowserDownloadClassifier.classify(url: urlWithQuery, canShowMIMEType: false)

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.suggestedFilename, "build-v2.5.zip")
    }

    func testContentDispositionAttachmentStandard() {
        let url = URL(string: "https://example.com/api/get_file")!
        let disposition = "attachment; filename=\"Quarterly Report.pdf\""

        let classification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            contentDisposition: disposition,
            mimeType: "application/pdf"
        )

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.confidence, .high)
        XCTAssertEqual(classification.suggestedFilename, "Quarterly Report.pdf")
    }

    func testContentDispositionRFC5987StarFilename() {
        let url = URL(string: "https://example.com/download")!
        let disposition = "attachment; filename*=UTF-8''Quarterly%20Report%202026.pdf"

        let classification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            contentDisposition: disposition
        )

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.confidence, .high)
        XCTAssertEqual(classification.suggestedFilename, "Quarterly Report 2026.pdf")
    }

    func testContentDispositionRFC6266Precedence() {
        // RFC 6266 section 4.3: filename* MUST take precedence over filename
        let url = URL(string: "https://example.com/download")!
        let disposition = "attachment; filename=\"fallback.pdf\"; filename*=UTF-8''preferred_name.pdf"

        let classification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            contentDisposition: disposition
        )

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.suggestedFilename, "preferred_name.pdf")
    }

    func testContentDispositionWithLanguageTag() {
        let url = URL(string: "https://example.com/docs")!
        let disposition = "attachment; filename*=utf-8'en'User%20Manual.epub"

        let classification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            contentDisposition: disposition
        )

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.suggestedFilename, "User Manual.epub")
    }

    func testURLWithoutExtensionWithAttachmentHeader() {
        let url = URL(string: "https://analytics.example.com/export/csv?team=engineers")!
        let disposition = "attachment; filename=\"metrics-2026.csv\""

        let classification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            contentDisposition: disposition,
            mimeType: "text/csv"
        )

        XCTAssertTrue(classification.isDownload)
        XCTAssertEqual(classification.confidence, .high)
        XCTAssertEqual(classification.suggestedFilename, "metrics-2026.csv")
    }

    func testNormalWebpagesAreNotClassifiedAsDownloads() {
        let webURLs = [
            (URL(string: "https://example.com/index.html")!, "text/html"),
            (URL(string: "https://example.com/about")!, "text/html; charset=utf-8"),
            (URL(string: "https://example.com/app.xhtml")!, "application/xhtml+xml"),
            (URL(string: "https://example.com/styles.css")!, "text/css"),
            (URL(string: "https://example.com/bundle.js")!, "application/javascript"),
            (URL(string: "https://example.com/api/status")!, "application/json")
        ]

        for (url, mime) in webURLs {
            let classification = BrowserDownloadClassifier.classify(
                url: url,
                statusCode: 200,
                contentDisposition: nil,
                mimeType: mime,
                canShowMIMEType: true
            )
            XCTAssertFalse(classification.isDownload, "Web resource \(url) with mime \(mime) should not be classified as a download")
            XCTAssertEqual(classification.confidence, .none)
        }
    }

    func testRedirectStatusCodesAreNotClassifiedAsDownloads() {
        let redirectCodes = [301, 302, 303, 307, 308]
        let downloadURL = URL(string: "https://example.com/download.zip")!

        for code in redirectCodes {
            let classification = BrowserDownloadClassifier.classify(
                url: downloadURL,
                statusCode: code,
                contentDisposition: "attachment; filename=\"download.zip\"",
                mimeType: "application/zip"
            )
            XCTAssertFalse(classification.isDownload, "HTTP redirect status \(code) must not be intercepted as a download")
        }
    }

    func testErrorStatusCodesAreNotClassifiedAsDownloads() {
        let errorCodes = [400, 401, 403, 404, 500, 502, 503]
        let downloadURL = URL(string: "https://example.com/missing.zip")!

        for code in errorCodes {
            let classification = BrowserDownloadClassifier.classify(
                url: downloadURL,
                statusCode: code,
                mimeType: "application/zip"
            )
            XCTAssertFalse(classification.isDownload, "HTTP error status \(code) must not be intercepted as a download")
        }
    }

    func testMIMETypesClassification() {
        let url = URL(string: "https://example.com/download/file")!

        let zipClassification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            mimeType: "application/zip"
        )
        XCTAssertTrue(zipClassification.isDownload)
        XCTAssertEqual(zipClassification.suggestedFilename, "file.zip")

        let dmgClassification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            mimeType: "application/x-apple-diskimage"
        )
        XCTAssertTrue(dmgClassification.isDownload)
        XCTAssertEqual(dmgClassification.suggestedFilename, "file.dmg")

        let torrentClassification = BrowserDownloadClassifier.classify(
            url: url,
            statusCode: 200,
            mimeType: "application/x-bittorrent"
        )
        XCTAssertTrue(torrentClassification.isDownload)
        XCTAssertEqual(torrentClassification.suggestedFilename, "file.torrent")
    }

    func testFilenameSanitizationAndTraversalPrevention() {
        // Path traversal in filename header
        let traversalHeader = "attachment; filename=\"../../../../etc/passwd.zip\""
        let (_, traversalName) = BrowserDownloadClassifier.parseContentDisposition(traversalHeader)
        XCTAssertEqual(traversalName, "passwd.zip")

        // Illegal characters in filename header
        let illegalHeader = "attachment; filename=\"my:special*file?name<test>|demo.tar.gz\""
        let (_, illegalName) = BrowserDownloadClassifier.parseContentDisposition(illegalHeader)
        XCTAssertEqual(illegalName, "my_special_file_name_test_demo.tar.gz")

        // Windows-style backslash traversal
        let winTraversalHeader = "attachment; filename=\"..\\..\\Windows\\System32\\file.iso\""
        let (_, winName) = BrowserDownloadClassifier.parseContentDisposition(winTraversalHeader)
        XCTAssertEqual(winName, "file.iso")

        // Inline disposition with "attachment" inside filename must NOT be classified as attachment
        let inlineHeader = "inline; filename=\"attachment_report.pdf\""
        let (inlineIsAttachment, inlineName) = BrowserDownloadClassifier.parseContentDisposition(inlineHeader)
        XCTAssertFalse(inlineIsAttachment)
        XCTAssertEqual(inlineName, "attachment_report.pdf")

        // Case-insensitive disposition type, FILENAME*, and FileName parameters
        let upperHeader = "ATTACHMENT; FILENAME*=UTF-8''my%20video.mp4; FileName=\"fallback.mp4\""
        let (upperIsAttachment, upperName) = BrowserDownloadClassifier.parseContentDisposition(upperHeader)
        XCTAssertTrue(upperIsAttachment)
        XCTAssertEqual(upperName, "my video.mp4")

        let mixedCaseStd = "Attachment; FileName=\"Report.pdf\""
        let (mixedIsAttachment, mixedName) = BrowserDownloadClassifier.parseContentDisposition(mixedCaseStd)
        XCTAssertTrue(mixedIsAttachment)
        XCTAssertEqual(mixedName, "Report.pdf")
    }

    func testUnsupportedSchemesRejectedByClassifier() {
        let unsupportedURLs = [
            URL(string: "javascript:alert(1)")!,
            URL(string: "file:///private/var/mobile/file.zip")!,
            URL(string: "ftp://mirror.example.com/file.iso")!,
            URL(string: "data:application/zip;base64,UEsDBA==")!
        ]

        for url in unsupportedURLs {
            let classification = BrowserDownloadClassifier.classify(
                url: url,
                contentDisposition: "attachment; filename=\"file.zip\"",
                mimeType: "application/zip"
            )
            XCTAssertFalse(classification.isDownload)
        }
    }

    func testSanitizeURLForDisplayMasksSensitiveParameters() {
        let signedURL = URL(string: "https://download.server.com/files/archive.zip?X-Amz-Signature=abcd1234ef56&X-Amz-Credential=key789&user_id=42")!
        let displayString = BrowserURLResolver.sanitizeURLForDisplay(signedURL)

        XCTAssertFalse(displayString.contains("abcd1234ef56"))
        XCTAssertFalse(displayString.contains("key789"))
        XCTAssertTrue(displayString.contains("REDACTED"))
        XCTAssertTrue(displayString.contains("user_id=42"))
    }

    // MARK: - 10. Milestone 7C: Native Download Interception & Handoff

    func testInterceptionManagerFilenameResolutionHierarchy() {
        let manager = BrowserDownloadInterceptionManager()
        let testURL = URL(string: "https://example.com/api/v1/download/resource")!

        // 1. Server-provided suggested filename takes highest precedence
        let resolvedServer = manager.resolveFilename(
            serverSuggested: "Official-Setup.dmg",
            contentDisposition: "attachment; filename=\"old_name.iso\"",
            url: testURL,
            mimeType: "application/octet-stream"
        )
        XCTAssertEqual(resolvedServer, "Official-Setup.dmg")

        // 2. Content-Disposition takes precedence when serverSuggested is nil or generic
        let resolvedDisposition = manager.resolveFilename(
            serverSuggested: nil,
            contentDisposition: "attachment; filename*=UTF-8''Invoice%202026.pdf",
            url: testURL,
            mimeType: "application/pdf"
        )
        XCTAssertEqual(resolvedDisposition, "Invoice 2026.pdf")

        // 3. URL path fallback when no header is present
        let pathURL = URL(string: "https://example.com/downloads/package-v1.tar.gz")!
        let resolvedPath = manager.resolveFilename(
            serverSuggested: nil,
            contentDisposition: nil,
            url: pathURL,
            mimeType: nil
        )
        XCTAssertEqual(resolvedPath, "package-v1.tar.gz")

        // 4. MIME type fallback when URL has no extension
        let noExtURL = URL(string: "https://example.com/stream/media_payload")!
        let resolvedMIME = manager.resolveFilename(
            serverSuggested: nil,
            contentDisposition: nil,
            url: noExtURL,
            mimeType: "video/mp4"
        )
        XCTAssertEqual(resolvedMIME, "media_payload.mp4")
    }

    func testInterceptionManagerPreparesValidHandoffWithRedirect() {
        let manager = BrowserDownloadInterceptionManager()
        let original = URL(string: "https://example.com/download/latest")!
        let finalRedirected = URL(string: "https://cdn.example.com/binaries/release-2026.iso")!

        let handoff = manager.prepareHandoff(
            originalURL: original,
            finalURL: finalRedirected,
            serverSuggestedFilename: "custom-ubuntu.iso",
            mimeType: "application/x-iso9660-image",
            expectedLength: 4_500_000_000,
            source: .nativeWebKitDownload
        )

        XCTAssertNotNil(handoff)
        XCTAssertEqual(handoff?.originalURL, original)
        XCTAssertEqual(handoff?.finalURL, finalRedirected)
        XCTAssertEqual(handoff?.suggestedFilename, "custom-ubuntu.iso")
        XCTAssertEqual(handoff?.mimeType, "application/x-iso9660-image")
        XCTAssertEqual(handoff?.expectedContentLength, 4_500_000_000)
        XCTAssertEqual(handoff?.source, .nativeWebKitDownload)
    }

    func testInterceptionManagerRejectsInvalidDownloadSchemes() {
        let manager = BrowserDownloadInterceptionManager()
        let fileURL = URL(string: "file:///private/var/mobile/secret.tar")!
        let handoffFile = manager.prepareHandoff(originalURL: fileURL)
        XCTAssertNil(handoffFile)

        let jsURL = URL(string: "javascript:void(0)")!
        let handoffJS = manager.prepareHandoff(originalURL: jsURL)
        XCTAssertNil(handoffJS)
    }

    func testIsIntentionalHandoffCancellation() {
        // WebKit download cancellation (WKErrorDomain code 2)
        let wkCancelledError = NSError(domain: "WKErrorDomain", code: 2, userInfo: nil)
        XCTAssertTrue(BrowserDownloadInterceptionManager.isIntentionalHandoffCancellation(wkCancelledError))

        // URLSession cancellation (NSURLErrorDomain code -999)
        let urlCancelledError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil)
        XCTAssertTrue(BrowserDownloadInterceptionManager.isIntentionalHandoffCancellation(urlCancelledError))

        // Real network errors must NOT be identified as intentional cancellations
        let timeoutError = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
        XCTAssertFalse(BrowserDownloadInterceptionManager.isIntentionalHandoffCancellation(timeoutError))

        let cannotConnectError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: nil)
        XCTAssertFalse(BrowserDownloadInterceptionManager.isIntentionalHandoffCancellation(cannotConnectError))
    }

    func testBrowserDownloadHandoffModelEquatability() {
        let url1 = URL(string: "https://example.com/archive.zip")!
        let url2 = URL(string: "https://cdn.example.com/archive.zip")!
        let fixedDate = Date(timeIntervalSince1970: 1700000000)

        let h1 = BrowserDownloadHandoff(
            originalURL: url1,
            finalURL: url2,
            suggestedFilename: "archive.zip",
            mimeType: "application/zip",
            expectedContentLength: 1048576,
            source: .nativeWebKitDownload,
            timestamp: fixedDate
        )

        let h2 = BrowserDownloadHandoff(
            originalURL: url1,
            finalURL: url2,
            suggestedFilename: "archive.zip",
            mimeType: "application/zip",
            expectedContentLength: 1048576,
            source: .nativeWebKitDownload,
            timestamp: fixedDate
        )

        XCTAssertEqual(h1, h2)
        XCTAssertEqual(h1.source.rawValue, "Native WebKit Download")
    }

    #if canImport(SwiftUI)
    @MainActor
    func testBrowserViewModelDuplicatePromptSuppression() {
        let vm = BrowserViewModel()
        let testURL = URL(string: "https://example.com/test.zip")!

        XCTAssertFalse(vm.shouldSuppressDuplicatePrompt(for: testURL))

        // Trigger prompt
        vm.promptDownload(for: testURL, suggestedFilename: "test.zip")
        XCTAssertTrue(vm.isShowingDownloadSheet)
        XCTAssertEqual(vm.downloadCandidateURL, testURL)
        XCTAssertEqual(vm.downloadCandidateFilename, "test.zip")

        // Repeated prompt immediately while sheet is showing must be suppressed
        XCTAssertTrue(vm.shouldSuppressDuplicatePrompt(for: testURL))

        // Close sheet
        vm.isShowingDownloadSheet = false

        // Repeated prompt within cooldown window must still be suppressed
        XCTAssertTrue(vm.shouldSuppressDuplicatePrompt(for: testURL))

        // Different URL should NOT be suppressed
        let otherURL = URL(string: "https://example.com/another.zip")!
        XCTAssertFalse(vm.shouldSuppressDuplicatePrompt(for: otherURL))
    }

    #if canImport(WebKit)
    @MainActor
    func testHomeSearchNavigationIsQueuedUntilWebViewIsReady() {
        let vm = BrowserViewModel()
        vm.navigate(to: "best free download managers")

        var deliveredRequest: URLRequest?
        XCTAssertTrue(vm.consumePendingNavigation { deliveredRequest = $0 })
        guard let searchURL = deliveredRequest?.url else {
            XCTFail("The pending search request did not contain a URL.")
            return
        }
        XCTAssertEqual(searchURL.host, "duckduckgo.com")
        XCTAssertEqual(
            URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value,
            "best free download managers"
        )

        // SwiftUI updates must not replay the same initial request.
        XCTAssertFalse(vm.consumePendingNavigation { _ in
            XCTFail("The initial navigation must be consumed only once.")
        })
    }

    @MainActor
    func testDirectHomeNavigationAndDisallowedSchemesRemainValidated() {
        let vm = BrowserViewModel()
        let directURL = URL(string: "https://example.com/library")!
        vm.load(url: directURL)

        var deliveredRequest: URLRequest?
        XCTAssertTrue(vm.consumePendingNavigation { deliveredRequest = $0 })
        XCTAssertEqual(deliveredRequest?.url, directURL)

        let invalidVM = BrowserViewModel()
        invalidVM.navigate(to: "javascript:alert(document.cookie)")
        XCTAssertNil(invalidVM.currentURL)
        XCTAssertFalse(invalidVM.consumePendingNavigation { _ in
            XCTFail("Disallowed schemes must not create navigation requests.")
        })
    }

    @MainActor
    func testBrowserTabsPreserveIndependentURLStateAndFinalHomeNavigation() {
        let vm = BrowserViewModel()
        let firstTabID = try! XCTUnwrap(vm.activeTabID)
        let firstURL = URL(string: "https://example.com/first")!
        vm.load(url: firstURL)

        let secondTabID = vm.createNewTab()
        let secondURL = URL(string: "https://example.com/second")!
        vm.load(url: secondURL)

        XCTAssertTrue(vm.selectTab(firstTabID))
        XCTAssertEqual(vm.currentURL, firstURL)
        XCTAssertTrue(vm.selectTab(secondTabID))
        XCTAssertEqual(vm.currentURL, secondURL)

        _ = vm.closeTab(firstTabID)
        XCTAssertEqual(vm.activeTabID, secondTabID)
        _ = vm.closeTab(secondTabID)
        XCTAssertNil(vm.activeTabID)
        XCTAssertNil(vm.currentURL)

        // Submitting from the resulting home screen creates a fresh tab.
        vm.navigate(to: "new search")
        XCTAssertNotNil(vm.activeTabID)
        XCTAssertNotNil(vm.currentURL)
    }
    #endif
    #endif

    // MARK: - Milestone 7D: Webpage Resource & Media Discovery Tests

    func testHTMLExtraction_VideoAudioImageAndLinks() {
        let baseURL = URL(string: "https://example.com/media/index.html")!
        let html = """
        <!DOCTYPE html>
        <html>
        <head><title>Test Media Gallery</title></head>
        <body>
            <video src="trailers/sample_1080p.mp4" controls></video>
            <audio src="podcast/episode42.mp3"></audio>
            <video>
                <source src="assets/highres_stream.webm" type="video/webm">
            </video>
            <a href="downloads/manual_v1.pdf">User Manual PDF</a>
            <a href="packages/installer_x64.zip">Windows Installer Archive</a>
            <a href="/about-us">Regular Webpage Navigation Link</a>
            <img src="images/banner_artwork.png" alt="Hero Banner Art">
        </body>
        </html>
        """

        let resources = WebpageResourceExtractor.extractResources(fromHTML: html, baseURL: baseURL)

        // Verify counts and categories
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/trailers/sample_1080p.mp4" && $0.resourceType == .video })
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/podcast/episode42.mp3" && $0.resourceType == .audio })
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/assets/highres_stream.webm" && $0.resourceType == .video })
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/downloads/manual_v1.pdf" && $0.resourceType == .document })
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/packages/installer_x64.zip" && $0.resourceType == .archive })
        XCTAssertTrue(resources.contains { $0.url.absoluteString == "https://example.com/media/images/banner_artwork.png" && $0.resourceType == .image })

        // Non-download navigation link (/about-us) must NOT be extracted
        XCTAssertFalse(resources.contains { $0.url.absoluteString.contains("about-us") })
    }

    func testHTMLExtraction_RelativeAndProtocolRelativeURLs() {
        let baseURL = URL(string: "https://example.com/articles/2026/")!
        let html = """
        <div>
            <video src="../media/clip.mp4#t=30s"></video>
            <a href="//cdn.example.org/bundles/update.tar.gz#checksum=abc">CDN Package</a>
            <img src="/static/logo.webp">
        </div>
        """

        let resources = WebpageResourceExtractor.extractResources(fromHTML: html, baseURL: baseURL)

        let video = resources.first { $0.resourceType == .video }
        XCTAssertNotNil(video)
        XCTAssertEqual(video?.url.absoluteString, "https://example.com/articles/media/clip.mp4")

        let archive = resources.first { $0.resourceType == .archive }
        XCTAssertNotNil(archive)
        XCTAssertEqual(archive?.url.absoluteString, "https://cdn.example.org/bundles/update.tar.gz")

        let image = resources.first { $0.resourceType == .image }
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.url.absoluteString, "https://example.com/static/logo.webp")
    }

    func testHTMLExtraction_DuplicateURLElimination() {
        let baseURL = URL(string: "https://example.com/gallery")!
        let html = """
        <div>
            <a href="file.zip">Download ZIP</a>
            <a href="file.zip#part1">Download ZIP Part 1</a>
            <a href="FILE.ZIP">Download Case Insensitive</a>
            <video src="movie.mp4"></video>
            <video src="movie.mp4#t=0"></video>
        </div>
        """

        let resources = WebpageResourceExtractor.extractResources(fromHTML: html, baseURL: baseURL)

        let zipMatches = resources.filter { $0.suggestedFilename.lowercased() == "file.zip" }
        XCTAssertEqual(zipMatches.count, 1, "Duplicate URLs with fragments or casing differences must be deduplicated")

        let movieMatches = resources.filter { $0.suggestedFilename.lowercased() == "movie.mp4" }
        XCTAssertEqual(movieMatches.count, 1, "Duplicate video URLs must be deduplicated")
    }

    func testWebpageResource_FilenameAndMIMETypeInference() {
        let baseURL = URL(string: "https://example.com/")!
        let candidates = [
            WebpageRawResourceCandidate(rawURL: "https://example.com/api/get_doc", tag: "a", text: "Report", declaredType: "application/pdf"),
            WebpageRawResourceCandidate(rawURL: "https://example.com/songs/track01.flac", tag: "audio", text: "Track 01", declaredType: "audio/flac"),
            WebpageRawResourceCandidate(rawURL: "https://example.com/archive.tar.bz2", tag: "a", text: "Source Code")
        ]

        let results = WebpageResourceExtractor.extractFromRawCandidates(candidates, baseURL: baseURL)

        XCTAssertEqual(results.count, 3)

        let doc = results.first { $0.title == "Report" }
        XCTAssertEqual(doc?.resourceType, .document)
        XCTAssertTrue(doc?.suggestedFilename.hasSuffix(".pdf") == true)

        let audio = results.first { $0.title == "Track 01" }
        XCTAssertEqual(audio?.resourceType, .audio)
        XCTAssertEqual(audio?.suggestedFilename, "track01.flac")

        let archive = results.first { $0.title == "Source Code" }
        XCTAssertEqual(archive?.resourceType, .archive)
        XCTAssertEqual(archive?.suggestedFilename, "archive.tar.bz2")
    }

    func testWebpageResource_HonestLimitations_UnsupportedSchemes() {
        let baseURL = URL(string: "https://example.com/")!
        let candidates = [
            WebpageRawResourceCandidate(rawURL: "blob:https://example.com/83bc537b-9447-4f67-a279-d6e06b3aa731", tag: "video"),
            WebpageRawResourceCandidate(rawURL: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", tag: "img"),
            WebpageRawResourceCandidate(rawURL: "https://example.com/live/master.m3u8", tag: "source", declaredType: "application/x-mpegURL"),
            WebpageRawResourceCandidate(rawURL: "https://example.com/streams/dash.mpd", tag: "source", declaredType: "application/dash+xml"),
            WebpageRawResourceCandidate(rawURL: "ftp://example.com/build.iso", tag: "a", text: "ISO File"),
            WebpageRawResourceCandidate(rawURL: "https://example.com/valid_release.dmg", tag: "a", text: "Mac Installer")
        ]

        let results = WebpageResourceExtractor.extractFromRawCandidates(candidates, baseURL: baseURL)

        // 1. Blob URL (supported for in-browser bounded Blob export)
        let blob = results.first { $0.url.absoluteString.hasPrefix("blob:") }
        XCTAssertNotNil(blob)
        XCTAssertTrue(blob!.isSupported)
        XCTAssertNil(blob!.unsupportedReason)
        XCTAssertTrue(blob!.isBlobResource)

        // 2. Data URI
        let dataURI = results.first { $0.url.absoluteString.hasPrefix("data:") }
        XCTAssertNotNil(dataURI)
        XCTAssertFalse(dataURI!.isSupported)
        XCTAssertTrue(dataURI!.unsupportedReason?.contains("Data URIs") == true)

        // 3. HLS m3u8 Manifest
        let hls = results.first { $0.url.absoluteString.contains("master.m3u8") }
        XCTAssertNotNil(hls)
        XCTAssertFalse(hls!.isSupported)
        XCTAssertTrue(hls!.unsupportedReason?.contains("manifest-aware") == true)

        // 4. DASH mpd Manifest
        let dash = results.first { $0.url.absoluteString.contains("dash.mpd") }
        XCTAssertNotNil(dash)
        XCTAssertFalse(dash!.isSupported)
        XCTAssertTrue(dash!.unsupportedReason?.contains("manifest-aware") == true)

        // 5. FTP scheme
        let ftp = results.first { $0.url.absoluteString.hasPrefix("ftp:") }
        XCTAssertNotNil(ftp)
        XCTAssertFalse(ftp!.isSupported)
        XCTAssertTrue(ftp!.unsupportedReason?.contains("Unsupported URL scheme") == true)

        // 6. Valid DMG download
        let dmg = results.first { $0.url.absoluteString.contains("valid_release.dmg") }
        XCTAssertNotNil(dmg)
        XCTAssertTrue(dmg!.isSupported)
        XCTAssertNil(dmg!.unsupportedReason)
    }

    func testWebpageResource_MalformedHTMLEmptyResults() {
        let baseURL = URL(string: "https://example.com/")!

        // Empty HTML
        let emptyResults = WebpageResourceExtractor.extractResources(fromHTML: "", baseURL: baseURL)
        XCTAssertTrue(emptyResults.isEmpty)

        // Malformed HTML without tags
        let malformed = "Just raw text with no tags or urls <<>> <tag without closing"
        let malformedResults = WebpageResourceExtractor.extractResources(fromHTML: malformed, baseURL: baseURL)
        XCTAssertTrue(malformedResults.isEmpty)

        // Broken anchor tag with valid URL inside
        let brokenTag = "<div><a href=\"broken_link.zip\" unclosed attribute... <p>Hello</p>"
        let brokenResults = WebpageResourceExtractor.extractResources(fromHTML: brokenTag, baseURL: baseURL)
        // NSRegularExpression handles partial content safely without crashing
        XCTAssertNotNil(brokenResults)
    }

    func testWebpageResource_CategorizationAccuracy() {
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "mp4", mimeType: nil), .video)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "mkv", mimeType: nil), .video)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "mp3", mimeType: nil), .audio)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "flac", mimeType: nil), .audio)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "pdf", mimeType: nil), .document)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "docx", mimeType: nil), .document)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "zip", mimeType: nil), .archive)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "tar", mimeType: nil), .archive)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "dmg", mimeType: nil), .archive)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "png", mimeType: nil), .image)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "webp", mimeType: nil), .image)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "unknown", mimeType: "video/mp4"), .video)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "dat", mimeType: "application/pdf"), .document)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: nil, mimeType: "application/zip"), .archive)
        XCTAssertEqual(WebpageResourceExtractor.categorize(extension: "html", mimeType: "text/html"), .other)
    }

    func testWebpageResource_MediaFirstExtractionExcludesImageNoise() {
        let baseURL = URL(string: "https://example.com/watch")!
        let candidates = [
            WebpageRawResourceCandidate(rawURL: "https://cdn.example/thumb", tag: "img", declaredType: "image/jpeg"),
            WebpageRawResourceCandidate(rawURL: "https://cdn.example/player/segment", tag: "video", declaredType: "video/mp4"),
            WebpageRawResourceCandidate(rawURL: "https://cdn.example/audio/track", tag: "audio", declaredType: "audio/mpeg"),
            WebpageRawResourceCandidate(rawURL: "https://cdn.example/site.css", tag: "link", declaredType: "text/css")
        ]

        let results = WebpageResourceExtractor.extractFromRawCandidates(
            candidates,
            baseURL: baseURL,
            mediaOnly: true
        )

        XCTAssertEqual(results.map(\.resourceType), [.video, .audio])
        XCTAssertFalse(results.contains { $0.url.absoluteString.contains("thumb") })
        XCTAssertFalse(results.contains { $0.url.absoluteString.contains("site.css") })
    }

    #if canImport(SwiftUI)
    @MainActor
    func testBrowserViewModel_ResourceInspectorState() async throws {
        let mockDelegate = MockDownloadDelegate()
        let vm = BrowserViewModel(downloadDelegate: mockDelegate)

        // Initial state
        XCTAssertFalse(vm.isShowingResourceInspector)
        XCTAssertFalse(vm.isScanningResources)
        XCTAssertTrue(vm.discoveredResources.isEmpty)
        XCTAssertTrue(vm.selectedResourceIDs.isEmpty)

        // Resource Grabber is disabled by default in App Store build
        XCTAssertFalse(vm.isResourceGrabberEnabled)
        vm.isResourceGrabberEnabled = true

        // Inspect with no URL
        vm.inspectCurrentPageResources()
        XCTAssertNotNil(vm.resourceScanError)

        // Mock populate discovered resources
        let res1 = WebpageResource(
            url: URL(string: "https://example.com/asset1.mp4")!,
            title: "Asset 1",
            suggestedFilename: "asset1.mp4",
            resourceType: .video,
            isSupported: true
        )
        let res2 = WebpageResource(
            url: URL(string: "https://example.com/asset2.pdf")!,
            title: "Asset 2",
            suggestedFilename: "asset2.pdf",
            resourceType: .document,
            isSupported: true
        )
        let unsupportedRes = WebpageResource(
            url: URL(string: "blob:https://example.com/uuid")!,
            title: "Blob Stream",
            suggestedFilename: "stream.blob",
            resourceType: .video,
            isSupported: false,
            unsupportedReason: "Blob URLs are unsupported."
        )

        vm.discoveredResources = [res1, res2, unsupportedRes]

        // Select supported resources and unsupported resource
        vm.selectedResourceIDs = [res1.id, res2.id, unsupportedRes.id]

        // Execute batch download
        try await vm.downloadSelectedResources()

        // Verify only supported resources were submitted to delegate
        XCTAssertEqual(mockDelegate.downloadRequests.count, 2)
        XCTAssertTrue(mockDelegate.downloadRequests.contains { $0.url == res1.url })
        XCTAssertTrue(mockDelegate.downloadRequests.contains { $0.url == res2.url })
        XCTAssertFalse(mockDelegate.downloadRequests.contains { $0.url == unsupportedRes.url })

        // Verify post-batch state
        XCTAssertTrue(vm.selectedResourceIDs.isEmpty)
        XCTAssertFalse(vm.isShowingResourceInspector)
        XCTAssertNotNil(vm.downloadSuccessNotification)
    }

    @MainActor
    func testExecuteDownload_RoutesBlobURLToBlobExport() async throws {
        let mockDelegate = MockDownloadDelegate()
        let vm = BrowserViewModel(downloadDelegate: mockDelegate)

        let blobURL = URL(string: "blob:https://example.com/3f4e19b5-4b0d-45bf-a621-c5e3170e1762")!
        vm.downloadCandidateURL = blobURL
        vm.downloadCandidateFilename = "blob_video.mp4"
        vm.isShowingDownloadSheet = true

        try await vm.executeDownload()

        // 1. Must NOT submit to normal HTTP download coordinator
        XCTAssertTrue(mockDelegate.downloadRequests.isEmpty, "Blob downloads must not be routed to HTTP download delegate")
        // 2. Sheet must be dismissed
        XCTAssertFalse(vm.isShowingDownloadSheet)
        // 3. Notification reflects export initiation
        XCTAssertNotNil(vm.downloadSuccessNotification)
        XCTAssertTrue(vm.downloadSuccessNotification?.contains("blob_video.mp4") == true)
    }

    @MainActor
    func testOpenResourceInspector_ImmediatelySyncsMediaCandidatesWithoutBlocking() {
        let mockDelegate = MockDownloadDelegate()
        let vm = BrowserViewModel(downloadDelegate: mockDelegate)

        let res = WebpageResource(
            url: URL(string: "https://example.com/live/master.m3u8")!,
            title: "Master Playlist",
            suggestedFilename: "master.m3u8",
            resourceType: .video,
            mimeType: "application/vnd.apple.mpegurl",
            isSupported: true
        )
        vm.ingestMediaResources([res], tabID: vm.activeTabID)

        XCTAssertEqual(vm.discoveredResources.count, 1)

        // When user opens resource inspector
        vm.openResourceInspector()

        // Must immediately be presented without waiting for DOM evaluation or getting stuck scanning
        XCTAssertTrue(vm.isShowingResourceInspector)
        XCTAssertFalse(vm.isScanningResources, "Should not be stuck scanning when resources are already detected")
        XCTAssertEqual(vm.discoveredResources.count, 1)
        XCTAssertEqual(vm.discoveredResources.first?.url, res.url)
    }

    func testWebpageResource_SegmentChunkClassification() {
        let tsResource = WebpageResource(
            url: URL(string: "https://example.com/segment_0001.ts")!,
            title: "segment_0001.ts",
            suggestedFilename: "segment_0001.ts",
            resourceType: .video,
            mimeType: "video/mp2t"
        )
        let m3u8Resource = WebpageResource(
            url: URL(string: "https://example.com/master.m3u8")!,
            title: "master.m3u8",
            suggestedFilename: "master.m3u8",
            resourceType: .video,
            mimeType: "application/vnd.apple.mpegurl"
        )
        let mp4Resource = WebpageResource(
            url: URL(string: "https://example.com/video.mp4")!,
            title: "video.mp4",
            suggestedFilename: "video.mp4",
            resourceType: .video
        )

        XCTAssertTrue(tsResource.isSegmentChunk)
        XCTAssertFalse(tsResource.isStreamingManifest)

        XCTAssertFalse(m3u8Resource.isSegmentChunk)
        XCTAssertTrue(m3u8Resource.isStreamingManifest)

        XCTAssertFalse(mp4Resource.isSegmentChunk)
        XCTAssertFalse(mp4Resource.isStreamingManifest)
    }

    @MainActor
    func testWebpageResource_MediaSourceBlobClassificationAndGuard() {
        let genericBlob = WebpageResource(
            url: URL(string: "blob:https://example.com/b404d0da-4a57-418f-a9cb-56b0635336bf")!,
            title: "stream",
            suggestedFilename: "blob_stream.bin",
            resourceType: .video,
            mimeType: nil
        )
        let octetBlob = WebpageResource(
            url: URL(string: "blob:https://example.com/stream-octet")!,
            title: "stream",
            suggestedFilename: "blob_stream.bin",
            resourceType: .video,
            mimeType: "application/octet-stream"
        )
        let validBlob = WebpageResource(
            url: URL(string: "blob:https://example.com/real-file")!,
            title: "real video",
            suggestedFilename: "video.mp4",
            resourceType: .video,
            mimeType: "video/mp4"
        )

        XCTAssertTrue(genericBlob.isMediaSourceBlob)
        XCTAssertTrue(octetBlob.isMediaSourceBlob)
        XCTAssertFalse(validBlob.isMediaSourceBlob)

        let vm = BrowserViewModel()
        let candidate = BrowserMediaCandidateClassifier.classify(resource: genericBlob)
        XCTAssertEqual(candidate.kind, .mediaSource)
        XCTAssertEqual(candidate.blobKind, .mediaSource)

        vm.exportBlobCandidate(candidate)
        XCTAssertNotNil(vm.blobCaptureErrorMessage)
        XCTAssertEqual(vm.blobCaptureErrorMessage, "This site uses MediaSource streaming. You must download the manifest (.m3u8 or .mpd) instead.")
    }

    @MainActor
    func testSocialMediaMSEBlobExportIsRejectedGenerically() {
        let vm = BrowserViewModel()
        let twitterBlob = WebpageResource(
            url: URL(string: "blob:https://twitter.com/1234-abcd")!,
            title: "Twitter Video",
            suggestedFilename: "stream.bin",
            resourceType: .video
        )
        let candidate = BrowserMediaCandidateClassifier.classify(resource: twitterBlob)
        vm.exportBlobCandidate(candidate)
        XCTAssertEqual(vm.blobCaptureErrorMessage, "This site uses MediaSource streaming. You must download the manifest (.m3u8 or .mpd) instead.")
    }

    @MainActor
    func testExecuteDownload_RoutesManifestToStreamingOrchestrator() async throws {
        let vm = BrowserViewModel()
        vm.downloadCandidateURL = URL(string: "https://example.com/stream.m3u8")!
        vm.downloadCandidateFilename = "stream.m3u8"
        try await vm.executeDownload()
        XCTAssertFalse(vm.isShowingDownloadSheet)
        XCTAssertTrue(vm.isPreparingStreaming || vm.isShowingStreamingConfirmation || vm.streamingErrorMessage != nil)
    }

    @MainActor
    func testPromptStreamingDownload_SurfacesErrorToBlobCaptureErrorMessageWhenFailing() async {
        let vm = BrowserViewModel()
        let resource = WebpageResource(
            url: URL(string: "https://example.com/unreachable/manifest.m3u8")!,
            title: "Test Stream",
            suggestedFilename: "manifest.m3u8",
            resourceType: .video
        )
        vm.promptStreamingDownload(for: resource)
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(vm.blobCaptureErrorMessage ?? vm.streamingErrorMessage)
    }
    #endif

    // MARK: - Task 4: Sniffer Filter Tests

    func testBrowserSnifferFilterMatching() {
        let filter = BrowserSnifferFilter(
            allowedExtensions: ["mp4", "mkv", "zip"],
            allowedMIMETypes: ["video/mp4", "application/zip"],
            isFilterEnabled: true
        )

        let mp4Candidate = BrowserMediaCandidate(
            id: "1",
            url: URL(string: "https://example.com/video.mp4")!,
            rawURL: "https://example.com/video.mp4",
            finalURL: URL(string: "https://example.com/video.mp4")!,
            kind: .directMedia,
            mimeType: "video/mp4",
            suggestedFilename: "video.mp4",
            availability: .downloadable
        )
        XCTAssertTrue(filter.matches(candidate: mp4Candidate))

        let imageCandidate = BrowserMediaCandidate(
            id: "2",
            url: URL(string: "https://example.com/image.png")!,
            rawURL: "https://example.com/image.png",
            finalURL: URL(string: "https://example.com/image.png")!,
            kind: .directFile,
            mimeType: "image/png",
            suggestedFilename: "image.png",
            availability: .downloadable
        )
        XCTAssertFalse(filter.matches(candidate: imageCandidate))

        let manifestCandidate = BrowserMediaCandidate(
            id: "3",
            url: URL(string: "https://example.com/stream.m3u8")!,
            rawURL: "https://example.com/stream.m3u8",
            kind: .hlsManifest,
            suggestedFilename: "stream.m3u8",
            availability: .requiresPlanning
        )
        XCTAssertTrue(filter.matches(candidate: manifestCandidate))

        let filtered = BrowserMediaDiscoveryBridge.filter(
            candidates: [mp4Candidate, imageCandidate, manifestCandidate],
            using: filter
        )
        XCTAssertEqual(filtered.count, 2)
        XCTAssertEqual(filtered.map(\.id), ["1", "3"])
    }

    func testSecurityHardeningExternalSchemesAndCrossOriginHeaderStripping() {
        // Blocked dangerous external schemes
        XCTAssertFalse(BrowserViewModel.isAllowedExternalScheme(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(BrowserViewModel.isAllowedExternalScheme(URL(string: "javascript:alert(1)")!))
        XCTAssertFalse(BrowserViewModel.isAllowedExternalScheme(URL(string: "data:text/html,hi")!))
        XCTAssertFalse(BrowserViewModel.isAllowedExternalScheme(URL(string: "itms-services://?action=download-manifest")!))
        XCTAssertTrue(BrowserViewModel.isAllowedExternalScheme(URL(string: "https://example.com")!))
        XCTAssertTrue(BrowserViewModel.isAllowedExternalScheme(URL(string: "mailto:user@example.com")!))

        // Cross-origin redirect with matching cookie strips sensitive Authorization / API key headers
        let originURL = URL(string: "https://origin.example/download")!
        let cdnURL = URL(string: "https://othercdn.net/file.mp4")!
        let cookie = BrowserCookie(name: "cdn_token", value: "abc", domain: "othercdn.net", path: "/")
        let context = BrowserRequestContext(
            url: originURL,
            pageURL: originURL,
            userAgent: "TestAgent",
            cookies: [cookie],
            customHeaders: [
                "Authorization": "Bearer secret-token",
                "X-API-Key": "secret-key",
                "Referer": "https://origin.example/"
            ]
        )

        let handoff = BrowserDownloadInterceptionManager.prepareHandoff(
            originalURL: originURL,
            finalURL: cdnURL,
            requestContext: context
        )
        XCTAssertNotNil(handoff)
        XCTAssertNil(handoff?.requestContext?.customHeaders["Authorization"])
        XCTAssertNil(handoff?.requestContext?.customHeaders["X-API-Key"])
        XCTAssertEqual(handoff?.requestContext?.customHeaders["Referer"], "https://origin.example/")
        XCTAssertEqual(handoff?.requestContext?.cookies.count, 1)
    }

    func testDotBlobNotDetectedAsMediaAndMediaSourcePlaceholderMessage() {
        let baseURL = URL(string: "https://example.com/page")!
        let rawCandidates = [
            WebpageRawResourceCandidate(
                rawURL: "https://example.com/assets/payload.blob",
                tag: "a",
                text: "payload.blob",
                declaredType: nil
            ),
            WebpageRawResourceCandidate(
                rawURL: "https://example.com/assets/video.mp4",
                tag: "video",
                text: "video.mp4",
                declaredType: "video/mp4"
            )
        ]

        let mediaOnly = WebpageResourceExtractor.extractFromRawCandidates(
            rawCandidates,
            baseURL: baseURL,
            mediaOnly: true
        )
        XCTAssertEqual(mediaOnly.count, 1)
        XCTAssertEqual(mediaOnly.first?.url.lastPathComponent, "video.mp4")

        let allResources = WebpageResourceExtractor.extractFromRawCandidates(
            rawCandidates,
            baseURL: baseURL,
            mediaOnly: false
        )
        XCTAssertFalse(allResources.contains(where: { $0.url.lastPathComponent == "payload.blob" && ($0.resourceType == .video || $0.resourceType == .audio) }))

        let mseSupport = BrowserMSECaptureSupportClassifier.evaluate(mimeType: "application/x-mediasource")
        XCTAssertEqual(mseSupport.status, .unsupported)
        XCTAssertTrue(mseSupport.reason.contains("MediaSource (MSE) stream"))
    }

    func testAboutSchemeRestrictedToBlankAndSrcdoc() {
        XCTAssertTrue(BrowserURLResolver.isValidWebNavigationURL(URL(string: "about:blank")))
        XCTAssertTrue(BrowserURLResolver.isValidWebNavigationURL(URL(string: "about:srcdoc")))
        XCTAssertFalse(BrowserURLResolver.isValidWebNavigationURL(URL(string: "about:config")))
        XCTAssertFalse(BrowserURLResolver.isValidWebNavigationURL(URL(string: "about:settings")))
    }

    func testHTTPSUpgradeFallbackBlocksTLSTrustFailuresAndCancellation() {
        XCTAssertFalse(BrowserURLResolver.shouldFallbackFromHTTPSUpgrade(
            domain: NSURLErrorDomain,
            code: NSURLErrorServerCertificateUntrusted
        ))
        XCTAssertFalse(BrowserURLResolver.shouldFallbackFromHTTPSUpgrade(
            domain: NSURLErrorDomain,
            code: NSURLErrorSecureConnectionFailed
        ))
        XCTAssertFalse(BrowserURLResolver.shouldFallbackFromHTTPSUpgrade(
            domain: NSURLErrorDomain,
            code: NSURLErrorCancelled
        ))
        XCTAssertTrue(BrowserURLResolver.shouldFallbackFromHTTPSUpgrade(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotConnectToHost
        ))
    }
}
