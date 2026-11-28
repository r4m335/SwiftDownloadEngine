import XCTest
@testable import DownloadEngineKit

final class ObservabilityTests: XCTestCase {
    func testPipelineLoggerRecordsAndRedactsWithOSLogger() {
        let logger = PipelineLogger()
        logger.clear()
        logger.log(stage: .transport, message: "Requesting https://example.com/file?token=secret123")
        let logs = logger.allLogs()
        XCTAssertTrue(logs.contains(where: { $0.contains("[Transport]") && !$0.contains("secret123") }))
    }

    func testMetricKitObserverStartStopSafeInTests() {
        let logger = PipelineLogger()
        let observer = MetricKitObserver(logger: logger)
        observer.start()
        observer.stop()
    }
}
