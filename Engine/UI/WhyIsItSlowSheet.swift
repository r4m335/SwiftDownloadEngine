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
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        summaryCard(for: currentReport)
                        bottleneckCard(for: currentReport)
                        if let host = currentReport.host {
                            hostLimitsCard(for: currentReport, host: host)
                        }
                    }
                    .padding(16)
                }
            }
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

    private func summaryCard(for currentReport: TransferBottleneckReport) -> some View {
        let statusColor: Color = currentReport.limitingCount > 0 ? .orange : .green
        return VStack(alignment: .leading, spacing: 10) {
            WhySlowSectionHeader(icon: "gauge.with.dots.needle.33percent", title: L10n.tr("Transfer Summary"), color: statusColor)

            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: currentReport.limitingCount > 0 ? "tortoise.fill" : "hare.fill")
                        .foregroundColor(statusColor)
                        .font(.title3)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(currentReport.transferTitle)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    Text(currentReport.summaryHeadline)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(statusColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .modifier(WhySlowGlassCardModifier())
    }

    private func bottleneckCard(for currentReport: TransferBottleneckReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WhySlowSectionHeader(icon: "magnifyingglass", title: L10n.tr("Bottleneck Analysis"), color: .blue)
                .padding(.bottom, 10)

            if currentReport.factors.isEmpty {
                Text(L10n.tr("No throttling or server limits detected for this transfer."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(Array(currentReport.factors.enumerated()), id: \.element.id) { index, factor in
                    if index > 0 {
                        Divider()
                            .opacity(0.45)
                            .padding(.vertical, 6)
                    }

                    let sevColor = color(for: factor.severity)
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(sevColor.opacity(0.15))
                                .frame(width: 32, height: 32)
                            Image(systemName: factor.icon)
                                .foregroundColor(sevColor)
                                .font(.subheadline)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(factor.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                            Text(factor.detail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .modifier(WhySlowGlassCardModifier())
    }

    private func hostLimitsCard(for currentReport: TransferBottleneckReport, host: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WhySlowSectionHeader(icon: "server.rack", title: L10n.tr("Remembered Host Limits"), color: .indigo)
                .padding(.bottom, 10)

            if let rec = currentReport.rememberedHostLimits {
                HStack {
                    Text(L10n.tr("Host"))
                        .foregroundColor(.primary)
                    Spacer()
                    Text(rec.host)
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 6)

                if let supportsRanges = rec.supportsByteRanges {
                    Divider().opacity(0.45).padding(.vertical, 2)
                    HStack {
                        Text(L10n.tr("Byte-Range Resume"))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(supportsRanges ? L10n.tr("Supported") : L10n.tr("Not Supported"))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill((supportsRanges ? Color.green : Color.orange).opacity(0.16)))
                            .foregroundColor(supportsRanges ? .green : .orange)
                    }
                    .padding(.vertical, 6)
                }

                if let cap = rec.observedConnectionCap {
                    Divider().opacity(0.45).padding(.vertical, 2)
                    HStack {
                        Text(L10n.tr("Observed Connection Cap"))
                            .foregroundColor(.primary)
                        Spacer()
                        Text("\(cap)")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }

                if let rateLimitedAt = rec.lastRateLimitedAt {
                    Divider().opacity(0.45).padding(.vertical, 2)
                    HStack {
                        Text(L10n.tr("Last Rate Limit (429)"))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(rateLimitedAt, style: .relative)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    .padding(.vertical, 6)
                }

                Divider().opacity(0.45).padding(.vertical, 4)

                Button {
                    hostStore.clearHost(host)
                    resetFeedback = L10n.tr("Cleared remembered limits for %@.", host)
                } label: {
                    HStack {
                        Spacer()
                        Label(L10n.tr("Reset Host Limits"), systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.red)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.red.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            } else {
                Text(L10n.tr("No server-specific limits recorded yet for %@.", host))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            if let resetFeedback {
                Text(resetFeedback)
                    .font(.caption)
                    .foregroundColor(.blue)
                    .padding(.top, 8)
            }

            Text(L10n.tr("Automatically remembered from server responses and range probes for %@.", host))
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .modifier(WhySlowGlassCardModifier())
    }

    private func color(for severity: BottleneckSeverity) -> Color {
        switch severity {
        case .limiting: return .orange
        case .warning: return .yellow
        case .clear: return .green
        }
    }
}

private struct WhySlowSectionHeader: View {
    let icon: String
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(color)
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .tracking(0.5)
        }
    }
}

private struct WhySlowGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
