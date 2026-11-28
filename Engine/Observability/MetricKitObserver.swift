import Foundation
#if canImport(MetricKit) && os(iOS)
import MetricKit
#endif

/// Subscribes to Apple `MetricKit` metric and diagnostic payloads (crashes, hangs,
/// disk-write exceptions, CPU exceptions) and routes redacted summaries into `PipelineLogger`.
public final class MetricKitObserver: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var isStarted = false
    private let logger: PipelineLogger

    public init(logger: PipelineLogger = .shared) {
        self.logger = logger
        super.init()
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStarted else { return }
        isStarted = true
        #if canImport(MetricKit) && os(iOS)
        guard NSClassFromString("XCTest") == nil else { return }
        MXMetricManager.shared.add(self)
        logger.log(stage: .engine, message: "[MetricKit] Subscribed to MXMetricManager payloads.")
        #endif
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard isStarted else { return }
        isStarted = false
        #if canImport(MetricKit) && os(iOS)
        guard NSClassFromString("XCTest") == nil else { return }
        MXMetricManager.shared.remove(self)
        #endif
    }
}

#if canImport(MetricKit) && os(iOS)
extension MetricKitObserver: MXMetricManagerSubscriber {
    public func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let begin = ISO8601DateFormatter().string(from: payload.timeStampBegin)
            let end = ISO8601DateFormatter().string(from: payload.timeStampEnd)
            logger.log(
                stage: .engine,
                message: "[MetricKit] Received MXMetricPayload (\(begin) .. \(end), includesMultipleApplicationVersions=\(payload.includesMultipleApplicationVersions))."
            )
        }
    }

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let crashes = payload.crashDiagnostics?.count ?? 0
            let hangs = payload.hangDiagnostics?.count ?? 0
            let diskWrites = payload.diskWriteExceptionDiagnostics?.count ?? 0
            let cpuExceptions = payload.cpuExceptionDiagnostics?.count ?? 0
            logger.log(
                stage: .engine,
                message: "[MetricKit] Received MXDiagnosticPayload (crashes=\(crashes), hangs=\(hangs), diskWrites=\(diskWrites), cpuExceptions=\(cpuExceptions))."
            )
        }
    }
}
#endif
