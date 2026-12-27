#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#endif

/// Time range selector for clearing browsing data.
public enum BrowserClearDataTimeRange: String, CaseIterable, Identifiable {
    case lastHour = "Last Hour"
    case today = "Today"
    case allTime = "All Time"

    public var id: String { rawValue }

    public var cutoffDate: Date? {
        let calendar = Calendar.current
        let now = Date()
        switch self {
        case .lastHour:
            return calendar.date(byAdding: .hour, value: -1, to: now)
        case .today:
            return calendar.startOfDay(for: now)
        case .allTime:
            return nil
        }
    }
}

/// Sheet enabling selective clearing of history, cookies, cached data, site permissions, and tab previews.
public struct BrowserClearDataSheet: View {
    @ObservedObject public var viewModel: BrowserViewModel
    @Environment(\.presentationMode) private var presentationMode

    @State private var timeRange: BrowserClearDataTimeRange = .allTime
    @State private var clearHistory: Bool = true
    @State private var clearCookiesAndCache: Bool = true
    @State private var clearSitePermissions: Bool = false
    @State private var clearTabPreviews: Bool = false

    @State private var isShowingConfirmationAlert: Bool = false
    @State private var isClearing: Bool = false

    public init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Time Range Card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.accentColor)
                                Text(L10n.tr("TIME RANGE"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.accentColor)
                            }
                            Picker(L10n.tr("Time Range"), selection: $timeRange) {
                                ForEach(BrowserClearDataTimeRange.allCases) { range in
                                    Text(range.rawValue).tag(range)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(16)
                        .modifier(ClearDataGlassCardModifier())

                        // Data Types Card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 5) {
                                Image(systemName: "trash.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.red)
                                Text(L10n.tr("DATA TYPES TO CLEAR"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.red)
                            }

                            Toggle(L10n.tr("Browsing History"), isOn: $clearHistory)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Cookies & Cached Website Files"), isOn: $clearCookiesAndCache)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Saved Site Permissions"), isOn: $clearSitePermissions)
                                .font(.subheadline.weight(.medium))
                            Divider().opacity(0.5)
                            Toggle(L10n.tr("Visual Tab Previews"), isOn: $clearTabPreviews)
                                .font(.subheadline.weight(.medium))

                            Text(L10n.tr("Cookies & cached files apply to standard browsing (active Private tabs are isolated). Visual tab previews are cleared across all tabs."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(16)
                        .modifier(ClearDataGlassCardModifier())

                        // Destructive Action Capsule
                        Button(role: .destructive) {
                            isShowingConfirmationAlert = true
                        } label: {
                            HStack(spacing: 8) {
                                Spacer()
                                if isClearing {
                                    ProgressView()
                                        .tint(.red)
                                }
                                Text(L10n.tr("Clear Browsing Data Now"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(isSelectionEmpty ? .secondary.opacity(0.5) : .red)
                                Spacer()
                            }
                            .padding(.vertical, 13)
                            .background(
                                Color.red.opacity(isSelectionEmpty ? 0.04 : 0.12),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .stroke(Color.red.opacity(isSelectionEmpty ? 0.10 : 0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSelectionEmpty || isClearing)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.tr("Clear Browsing Data"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .alert(L10n.tr("Confirm Clear Data"), isPresented: $isShowingConfirmationAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) { }
                Button(L10n.tr("Clear Data"), role: .destructive) {
                    performClear()
                }
            } message: {
                Text(L10n.tr("This will permanently remove the selected browsing data for the '%@' time range. This action cannot be undone.", String(describing: timeRange.rawValue)))
            }
        }
        .modernStackNavigation()
        .modernSheetDetents()
    }

    private var isSelectionEmpty: Bool {
        !clearHistory && !clearCookiesAndCache && !clearSitePermissions && !clearTabPreviews
    }

    private func performClear() {
        isClearing = true
        let cutoff = timeRange.cutoffDate

        if clearHistory {
            viewModel.historyStore.clearHistory(since: cutoff)
        }

        if clearSitePermissions {
            viewModel.sitePermissionsStore.clearPermissions(since: cutoff)
        }

        if clearTabPreviews {
            viewModel.tabPreviewCache.clearAll()
        }

        #if canImport(WebKit)
        if clearCookiesAndCache {
            let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
            let date = cutoff ?? Date.distantPast
            WKWebsiteDataStore.default().removeData(ofTypes: dataTypes, modifiedSince: date) {
                Task { @MainActor in
                    self.isClearing = false
                    self.presentationMode.wrappedValue.dismiss()
                }
            }
            return
        }
        #endif

        isClearing = false
        presentationMode.wrappedValue.dismiss()
    }
}

private struct ClearDataGlassCardModifier: ViewModifier {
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
