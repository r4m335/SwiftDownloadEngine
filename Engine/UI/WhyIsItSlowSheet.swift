#if canImport(SwiftUI)
import SwiftUI

/// Diagnostic sheet explaining what is limiting a transfer's speed or concurrency,
/// including server connection caps, missing resume support, network rules, speed limits, power state,
/// and remembered host capabilities.
public struct WhyIsItSlowSheet: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    public let transfer: UnifiedTransfer
    public let hostStore: HostCapabilitiesStore
    public let onDismiss: () -> Void

    @State private var resetFeedback: String? = nil

    public init(
        viewModel: DownloadManagerViewModel,
        transfer: UnifiedTransfer,
        hostStore: HostCapabilitiesStore = .shared,
        onDismiss: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.transfer = transfer
        self.hostStore = hostStore
        self.onDismiss = onDismiss
    }

    private var report: TransferBottleneckReport {
        let snapshot = viewModel.downloads.first(where: { $0.id == transfer.id })
        return TransferBottleneckAnalyzer.analyze(
            transferName: transfer.name,
            sourceURL: URL(string: transfer.source),
            isTorrent: transfer.isTorrent,
            canResume: transfer.canResume,
            transferSpeedLimitBps: nil,
            networkPolicy: snapshot?.networkPolicy ?? DownloadNetworkPolicy(),
            appSettings: viewModel.appSettings,
            isLowPowerMode: viewModel.powerStateMonitor.isLowPowerModeEnabled,
            batteryLevel: viewModel.powerStateMonitor.batteryLevel,
            isChargingOrFull: viewModel.powerStateMonitor.isChargingOrFull,
            hostStore: hostStore
        )
    }

    public var body: some View {
        let currentReport = report
        NavigationView {
            List {
                Section(header: Text(L10n.tr("Transfer Summary"))) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(currentReport.transferTitle)
                            .font(.headline)
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            Image(systemName: currentReport.limitingCount > 0 ? "tortoise.fill" : "hare.fill")
                                .foregroundColor(currentReport.limitingCount > 0 ? .orange : .green)
                            Text(currentReport.summaryHeadline)
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(currentReport.limitingCount > 0 ? .orange : .green)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(header: Text(L10n.tr("Bottleneck Analysis"))) {
                    if currentReport.factors.isEmpty {
                        Text(L10n.tr("No throttling or server limits detected for this transfer."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(currentReport.factors) { factor in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: factor.icon)
                                    .foregroundColor(color(for: factor.severity))
                                    .frame(width: 24)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(factor.title)
                                        .font(.subheadline.weight(.semibold))
                                    Text(factor.detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                if let host = currentReport.host {
                    Section(
                        header: Text(L10n.tr("Remembered Host Limits")),
                        footer: Text(L10n.tr("Automatically remembered from server responses and range probes for %@.", host))
                    ) {
                        if let rec = currentReport.rememberedHostLimits {
                            HStack {
                                Text(L10n.tr("Host"))
                                Spacer()
                                Text(rec.host)
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            if let supportsRanges = rec.supportsByteRanges {
                                HStack {
                                    Text(L10n.tr("Byte-Range Resume"))
                                    Spacer()
                                    Text(supportsRanges ? L10n.tr("Supported") : L10n.tr("Not Supported"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(supportsRanges ? .green : .orange)
                                }
                            }
                            if let cap = rec.observedConnectionCap {
                                HStack {
                                    Text(L10n.tr("Observed Connection Cap"))
                                    Spacer()
                                    Text("\(cap)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                            }
                            if let rateLimitedAt = rec.lastRateLimitedAt {
                                HStack {
                                    Text(L10n.tr("Last Rate Limit (429)"))
                                    Spacer()
                                    Text(rateLimitedAt, style: .relative)
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                }
                            }

                            Button(L10n.tr("Reset Host Limits")) {
                                hostStore.clearHost(host)
                                resetFeedback = L10n.tr("Cleared remembered limits for %@.", host)
                            }
                            .foregroundColor(.red)
                        } else {
                            Text(L10n.tr("No server-specific limits recorded yet for %@.", host))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if let resetFeedback {
                            Text(resetFeedback)
                                .font(.caption)
                                .foregroundColor(.blue)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle(L10n.tr("Why Is It Slow?"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done"), action: onDismiss)
                }
            }
        }
        .modernStackNavigation()
    }

    private func color(for severity: BottleneckSeverity) -> Color {
        switch severity {
        case .limiting: return .orange
        case .warning: return .yellow
        case .clear: return .green
        }
    }
}
#endif
