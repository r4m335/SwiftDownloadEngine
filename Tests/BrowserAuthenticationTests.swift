import XCTest
@testable import DownloadEngineKit

final class BrowserAuthenticationTests: XCTestCase {
    func testResolverCallsCompletionExactlyOnce() {
        var callCount = 0
        var lastDisposition: URLSession.AuthChallengeDisposition?
        let resolver = BrowserAuthChallengeResolver { disposition, _ in
            callCount += 1
            lastDisposition = disposition
        }

        XCTAssertFalse(resolver.isResolved)
        XCTAssertTrue(resolver.resolve(.performDefaultHandling))
        XCTAssertTrue(resolver.isResolved)
        XCTAssertFalse(resolver.cancel())
        XCTAssertFalse(resolver.resolve(.useCredential))

        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(lastDisposition, .performDefaultHandling)
    }

    func testResolverCancelsOnDeinitWhenUnresolved() {
        var callCount = 0
        var lastDisposition: URLSession.AuthChallengeDisposition?

        do {
            let _ = BrowserAuthChallengeResolver { disposition, _ in
                callCount += 1
                lastDisposition = disposition
            }
        }

        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(lastDisposition, .cancelAuthenticationChallenge)
    }

    func testResolverHandlesConcurrentCallsSafely() {
        let lock = NSLock()
        var callCount = 0
        let resolver = BrowserAuthChallengeResolver { _, _ in
            lock.lock()
            callCount += 1
            lock.unlock()
        }

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "test.auth.concurrent", attributes: .concurrent)
        for index in 0..<20 {
            group.enter()
            queue.async {
                if index.isMultiple(of: 2) {
                    _ = resolver.cancel()
                } else {
                    _ = resolver.resolve(.performDefaultHandling)
                }
                group.leave()
            }
        }
        group.wait()

        lock.lock()
        let total = callCount
        lock.unlock()
        XCTAssertEqual(total, 1)
    }
}
