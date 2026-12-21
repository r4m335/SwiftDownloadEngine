import XCTest
@testable import DownloadEngineKit

final class FileThumbnailManagerTests: XCTestCase {
    func testInFlightRequestsShareOneOperationForSameKey() async {
        let store = InFlightRequestStore<Int>()
        let counter = OperationCounter()

        let first = store.begin(for: "same-file") {
            await counter.increment()
            try? await Task.sleep(nanoseconds: 20_000_000)
            return 42
        }
        let second = store.begin(for: "same-file") {
            await counter.increment()
            return 7
        }

        XCTAssertEqual(first.id, second.id)
        let firstValue = await first.task.value
        let secondValue = await second.task.value
        let operationCount = await counter.value
        XCTAssertEqual(firstValue, 42)
        XCTAssertEqual(secondValue, 42)
        XCTAssertEqual(operationCount, 1)

        store.finish(first, for: "same-file")
        store.finish(second, for: "same-file")
    }

    func testCancellingLastWaiterCancelsSharedOperation() async {
        let store = InFlightRequestStore<Int>()
        let request = store.begin(for: "cancelled-file") {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return Task.isCancelled ? nil : 1
        }

        store.finish(request, for: "cancelled-file", cancelIfUnused: true)

        XCTAssertTrue(request.task.isCancelled)
        let value = await request.task.value
        XCTAssertNil(value)
    }

    private actor OperationCounter {
        private(set) var value = 0

        func increment() {
            value += 1
        }
    }
}
