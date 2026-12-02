import Foundation

public enum BottleneckSeverity: String, Equatable, Sendable {
    case limiting
    case warning
    case clear
}

public struct TransferBottleneckFactor: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let icon: String
    public let severity: BottleneckSeverity

    public init(
        id: String,
        title: String,
        detail: String,
        icon: String,
        severity: BottleneckSeverity
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.icon = icon
        self.severity = severity
    }
}

public struct TransferBottleneckReport: Equatable, Sendable {
    public let transferTitle: String
    public let host: String?
    public let factors: [TransferBottleneckFactor]
    public let rememberedHostLimits: HostLimitsRecord?

    public var limitingCount: Int {
        factors.filter { $0.severity == .limiting || $0.severity == .warning }.count
    }

    public var summaryHeadline: String {
        let count = limitingCount
        if count == 0 {
            return "No active bottlenecks detected"
        }
        return "\(count) limiting factor\(count == 1 ? "" : "s") detected"
    }
}

/// Evaluates why a download may be slow or throttled across server, network, speed limit, and power state signals.
public enum TransferBottleneckAnalyzer: Sendable {
    public static func analyze(
        transferName: String,
        sourceURL: URL?,
        isTorrent: Bool,
        canResume: Bool,
        transferSpeedLimitBps: Int64?,
        networkPolicy: DownloadNetworkPolicy,
        appSettings: AppSettings,
        isLowPowerMode: Bool,
        batteryLevel: Float?,
        isChargingOrFull: Bool,
        isOnCellularOrExpensive: Bool = false,
        isConstrainedNetwork: Bool = false,
        hostStore: HostCapabilitiesStore = .shared
    ) -> TransferBottleneckReport {
        var factors: [TransferBottleneckFactor] = []
        let host = sourceURL?.host?.lowercased()
        let hostRecord = host.flatMap { hostStore.record(forHost: $0) }

        // 1. Server connection caps & rate limiting
        if let hostRecord, let rateLimitedAt = hostRecord.lastRateLimitedAt,
           Date().timeIntervalSince(rateLimitedAt) < 3600 {
            factors.append(TransferBottleneckFactor(
                id: "server_rate_limit",
                title: "Server Rate Limit (HTTP 429)",
                detail: "\(hostRecord.host) recently returned HTTP 429 Too Many Requests. Connections are backed off.",
                icon: "exclamationmark.octagon.fill",
                severity: .limiting
            ))
        }

        let perHostCap = hostRecord?.observedConnectionCap ?? appSettings.maxConcurrentDownloadsPerHost
        if !isTorrent {
            factors.append(TransferBottleneckFactor(
                id: "host_connection_cap",
                title: "Server Connection Cap",
                detail: "Limited to \(perHostCap) concurrent connection\(perHostCap == 1 ? "" : "s")\(host.map { " for \($0)" } ?? "").",
                icon: "server.rack",
                severity: perHostCap <= 1 ? .warning : .clear
            ))
        }

        // 2. Missing resume / byte-range support
        if !isTorrent {
            if hostRecord?.supportsByteRanges == false || !canResume {
                factors.append(TransferBottleneckFactor(
                    id: "missing_resume",
                    title: "Missing Resume / Range Support",
                    detail: "Server does not advertise Accept-Ranges: bytes. Multi-segment acceleration and resume are disabled.",
                    icon: "arrow.uturn.backward.circle.badge.ellipsis",
                    severity: .limiting
                ))
            } else if hostRecord?.supportsByteRanges == true {
                factors.append(TransferBottleneckFactor(
                    id: "range_supported",
                    title: "Byte-Range Resume Supported",
                    detail: "Server supports partial content (HTTP 206) and multi-segment transfers.",
                    icon: "checkmark.seal.fill",
                    severity: .clear
                ))
            }
        }

        // 3. Wi-Fi or cellular rules
        if !networkPolicy.allowsCellularAccess || !appSettings.allowCellular {
            factors.append(TransferBottleneckFactor(
                id: "wifi_only",
                title: "Wi-Fi Only Rule Active",
                detail: isOnCellularOrExpensive
                    ? "Paused or blocked because cellular data is disallowed."
                    : "Transfer will pause if the device switches from Wi-Fi to cellular.",
                icon: "wifi",
                severity: isOnCellularOrExpensive ? .limiting : .warning
            ))
        } else if isConstrainedNetwork && (!networkPolicy.allowsConstrainedNetworkAccess || !appSettings.allowConstrainedNetwork) {
            factors.append(TransferBottleneckFactor(
                id: "low_data_mode",
                title: "Low Data Mode Restriction",
                detail: "iOS Low Data Mode is active and constrained-network transfers are disabled.",
                icon: "antenna.radiowaves.left.and.right.slash",
                severity: .limiting
            ))
        }

        // 4. Active speed limit (per-transfer or global)
        if let itemLimit = transferSpeedLimitBps, itemLimit > 0 {
            factors.append(TransferBottleneckFactor(
                id: "item_speed_limit",
                title: "Per-Download Speed Limit",
                detail: "Capped at \(ByteCountFormatter.string(fromByteCount: itemLimit, countStyle: .file))/s.",
                icon: "speedometer",
                severity: .limiting
            ))
        } else if appSettings.enableGlobalSpeedLimit {
            let globalBytes = appSettings.globalBandwidthLimitBytes ?? Int64(appSettings.globalSpeedLimitKBps) * 1024
            factors.append(TransferBottleneckFactor(
                id: "global_speed_limit",
                title: "Global Speed Limit Active",
                detail: "All HTTP downloads share a global cap of \(ByteCountFormatter.string(fromByteCount: globalBytes, countStyle: .file))/s.",
                icon: "speedometer",
                severity: .limiting
            ))
        }

        // 5. Power state / Low Power Mode
        let lowBattery = (batteryLevel ?? 1.0) >= 0 && (batteryLevel ?? 1.0) < 0.20 && !isChargingOrFull
        if appSettings.throttleOnLowPowerMode && (isLowPowerMode || lowBattery) {
            let reason = isLowPowerMode
                ? "Low Power Mode is enabled, throttling concurrent background transfers."
                : "Battery is below 20% and unplugged, throttling background transfers."
            factors.append(TransferBottleneckFactor(
                id: "power_state",
                title: "Power State Throttling",
                detail: reason,
                icon: "battery.25",
                severity: .limiting
            ))
        }

        return TransferBottleneckReport(
            transferTitle: transferName,
            host: host,
            factors: factors,
            rememberedHostLimits: hostRecord
        )
    }
}
