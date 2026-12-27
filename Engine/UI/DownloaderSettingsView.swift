#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Dedicated sub-settings screen for download engine concurrency, network execution,
/// bandwidth limits, BitTorrent policies, storage routing, scheduling, and Keychain credentials.
public struct DownloaderSettingsView: View {
    @ObservedObject public var viewModel: DownloadManagerViewModel
    @AppStorage("downloadsCompactMode") private var downloadsCompactMode: Bool = false
    @State private var notificationStatus: NotificationPermissionStatus = .notDetermined

    // Engine Execution Settings (Codable AppSettings Layer)
    @State private var timeoutSeconds: Int = 30
    @State private var customUserAgent: String = ""
    @State private var maxRetryAttempts: Int = 3
    @State private var duplicateNamingRule: DuplicateNamingRule = .autoRename
    @State private var enableRenameTemplate: Bool = false
    @State private var enableBatchAndPatternDownloads: Bool = false
    @State private var renameTemplate: String = DownloadRenameTemplate.defaultTemplate
    @State private var allowCellular: Bool = true
    @State private var allowExpensiveNetwork: Bool = true
    @State private var allowConstrainedNetwork: Bool = false
    @State private var throttleOnLowPowerMode: Bool = true
    @State private var pauseOnLowBattery: Bool = false
    @State private var defaultHTTPTransportPolicy: HTTPTransportPolicy = .foreground

    // Keychain Sensitive Authentication & Proxy
    @State private var authServer: String = ""
    @State private var authUsername: String = ""
    @State private var authPassword: String = ""
    @State private var keychainFeedbackMessage: String? = nil
    @State private var proxyEnabled: Bool = false
    @State private var proxyProtocol: ProxyProtocol = .http
    @State private var proxyHost: String = ""
    @State private var proxyPortText: String = "8080"
    @State private var proxyUsername: String = ""
    @State private var proxyPassword: String = ""

    // HTTP Queue & Speed Limit
    @State private var maxConcurrent: Int = 3
    @State private var maxGlobalRequests: Int = 12
    @State private var maxRequestsPerHost: Int = 8
    @State private var defaultDownloadThreadCount: Int = 6
    @State private var defaultHTTPDownloadPriority: DownloadPriority = .normal
    @State private var enableGlobalSpeedLimit: Bool = false
    @State private var globalSpeedLimitKBps: String = "2048"

    // Download File Categorization
    @State private var isAutomaticCategorizationEnabled: Bool = true
    @State private var autoMoveOnCompletion: Bool = false
    @State private var categoryFolderMappings: [DownloadCategory: String] = [:]
    @State private var defaultAutoMoveFolder: String = ""
    @State private var availableSubfolders: [String] = []
    @State private var showingCreateFolderAlert: Bool = false
    @State private var newFolderName: String = ""
    @State private var folderFeedbackMessage: String? = nil
    @State private var isOrganizingDownloads: Bool = false
    @State private var organizeFeedbackMessage: String? = nil

    // Download Scheduler Settings
    @State private var scheduleEnabled: Bool = false
    @State private var scheduleStartTime: Date = Calendar.current.date(from: DateComponents(hour: 2, minute: 0)) ?? Date()
    @State private var scheduleEnableStopTime: Bool = true
    @State private var scheduleStopTime: Date = Calendar.current.date(from: DateComponents(hour: 6, minute: 0)) ?? Date()
    @State private var scheduleWeekdays: Set<Int> = Set(1...7)
    @State private var scheduleWifiOnly: Bool = true

    // UI Feedback & Sheets
    @State private var showSavedToast: Bool = false
    @State private var savedToastTask: Task<Void, Never>? = nil
    @State private var statusMessage: String? = nil
    @State private var showingDiagnostics: Bool = false
    @State private var isExportingQueue: Bool = false
    @State private var isImportingQueue: Bool = false
    @State private var exportedQueueData: Data = Data()
    @State private var queueBackupFeedback: String? = nil

    public init(viewModel: DownloadManagerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Downloader Settings"))
                            .font(.title2.weight(.bold))
                            .foregroundColor(.primary)
                        Text(L10n.tr("Configure concurrency, network rules, storage, scheduling, and proxy."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)

                    // Card 1: HTTP Queue & Concurrency
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Queue"),
                        title: L10n.tr("HTTP Queue Concurrency"),
                        systemImage: "arrow.triangle.merge",
                        tint: .blue
                    ) {
                        Stepper(value: $maxConcurrent, in: 1...10) {
                            stepperLabel(L10n.tr("Max Concurrent Downloads"), value: "\(maxConcurrent)")
                        }
                        settingsDivider
                        Stepper(value: $maxGlobalRequests, in: 1...128) {
                            stepperLabel(L10n.tr("Max Global HTTP Requests"), value: "\(maxGlobalRequests)")
                        }
                        settingsDivider
                        Stepper(value: $maxRequestsPerHost, in: 1...32) {
                            stepperLabel(L10n.tr("Max Requests Per Host"), value: "\(maxRequestsPerHost)")
                        }
                        settingsDivider
                        menuPickerRow(L10n.tr("Default Priority")) {
                            Picker(L10n.tr("Default HTTP Download Priority"), selection: $defaultHTTPDownloadPriority) {
                                Text(L10n.tr("Low")).tag(DownloadPriority.low)
                                Text(L10n.tr("Normal")).tag(DownloadPriority.normal)
                                Text(L10n.tr("High")).tag(DownloadPriority.high)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                        Text(L10n.tr("Global and per-host request limits are separate from concurrent downloads and worker threads."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Card 2: Download Acceleration
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Acceleration"),
                        title: L10n.tr("Download Acceleration"),
                        systemImage: "bolt.fill",
                        tint: .orange
                    ) {
                        Stepper(value: $defaultDownloadThreadCount, in: 1...32) {
                            stepperLabel(L10n.tr("Default Worker Threads"), value: "\(defaultDownloadThreadCount)")
                        }
                        Text(L10n.tr("Controls parallel HTTP range workers used per download when supported by the server."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Card 3: Network Rules & Execution
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Network"),
                        title: L10n.tr("Network Rules & Execution"),
                        systemImage: "network",
                        tint: .teal
                    ) {
                        Toggle(L10n.tr("Allow Cellular Data"), isOn: $allowCellular)
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Allow Expensive Networks (Hotspot)"), isOn: $allowExpensiveNetwork)
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Allow Low Data Mode"), isOn: $allowConstrainedNetwork)
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Stepper(value: $timeoutSeconds, in: 5...120, step: 5) {
                            stepperLabel(L10n.tr("Request Timeout"), value: "\(timeoutSeconds)s")
                        }
                        settingsDivider
                        Stepper(value: $maxRetryAttempts, in: 0...10) {
                            stepperLabel(L10n.tr("Max Retry Attempts"), value: "\(maxRetryAttempts)")
                        }
                        settingsDivider
                        menuPickerRow(L10n.tr("Duplicate Filename Rule")) {
                            Picker(L10n.tr("Duplicate Filename Rule"), selection: $duplicateNamingRule) {
                                ForEach(DuplicateNamingRule.allCases, id: \.self) { rule in
                                    Text(rule.rawValue).tag(rule)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                        settingsDivider
                        Toggle(L10n.tr("Multiple URL & Pattern Downloads"), isOn: $enableBatchAndPatternDownloads)
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Use Rename Template for Streams"), isOn: $enableRenameTemplate)
                            .font(.subheadline.weight(.medium))

                        if enableRenameTemplate {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(L10n.tr("Rename Template ({title}, {resolution}, {domain}, {date})"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                glassTextField(DownloadRenameTemplate.defaultTemplate, text: $renameTemplate)
                                Text(L10n.tr("Preview: %@", DownloadRenameTemplate.render(
                                    template: renameTemplate,
                                    context: DownloadRenameContext(
                                        title: "Sample Stream",
                                        resolution: "1080p",
                                        domain: "example.com",
                                        originalFilename: "stream.mp4"
                                    )
                                )))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            }
                        }

                        settingsDivider

                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("Custom User-Agent (Optional)"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            glassTextField(L10n.tr("Default iOS User-Agent"), text: $customUserAgent)
                        }
                    }

                    // Card 4: Speed & Bandwidth
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Bandwidth"),
                        title: L10n.tr("Speed & Bandwidth"),
                        systemImage: "speedometer",
                        tint: .indigo
                    ) {
                        Toggle(L10n.tr("Enable Global Speed Limit"), isOn: $enableGlobalSpeedLimit)
                            .font(.subheadline.weight(.medium))

                        if enableGlobalSpeedLimit {
                            HStack(spacing: 10) {
                                Text(L10n.tr("Max Download Speed"))
                                    .font(.subheadline)
                                Spacer()
                                TextField(L10n.tr("KB/s"), text: $globalSpeedLimitKBps)
                                    #if canImport(UIKit)
                                    .keyboardType(.numberPad)
                                    #endif
                                    .multilineTextAlignment(.trailing)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: 110)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(L10n.tr("KB/s"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Text(L10n.tr("Applies a client-side pacing limit across all active downloads."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Card 5: Storage & Categorization
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Storage"),
                        title: L10n.tr("Storage & Categorization"),
                        systemImage: "folder.fill",
                        tint: .purple
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Root Downloads Directory"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(viewModel.downloadsDirectoryURL.path)
                                .font(.caption2)
                                .foregroundColor(.primary.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        settingsDivider
                        Toggle(L10n.tr("Automatic File Categorization"), isOn: $isAutomaticCategorizationEnabled)
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Auto-Move on Completion"), isOn: $autoMoveOnCompletion)
                            .font(.subheadline.weight(.medium))

                        if autoMoveOnCompletion {
                            menuPickerRow(L10n.tr("Default Completion Folder")) {
                                Picker(L10n.tr("Default Completion Folder"), selection: $defaultAutoMoveFolder) {
                                    Text(L10n.tr("Category Default")).tag("")
                                    ForEach(availableSubfolders, id: \.self) { folder in
                                        Text(L10n.tr("Downloads/%@/", folder)).tag(folder)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }

                        if isAutomaticCategorizationEnabled || autoMoveOnCompletion {
                            ForEach(DownloadCategory.allCases) { category in
                                HStack {
                                    Label(category.displayName, systemImage: category.iconName)
                                        .font(.subheadline)
                                    Spacer()
                                    Picker(selection: Binding(
                                        get: { categoryFolderMappings[category] ?? category.defaultSubfolderName },
                                        set: { categoryFolderMappings[category] = $0 }
                                    )) {
                                        Text(L10n.tr("Downloads/%@/", category.defaultSubfolderName))
                                            .tag(category.defaultSubfolderName)
                                        ForEach(availableSubfolders.filter { $0 != category.defaultSubfolderName }, id: \.self) { folder in
                                            Text(L10n.tr("Downloads/%@/", folder)).tag(folder)
                                        }
                                    } label: {
                                        Text(category.displayName)
                                    }
                                    .pickerStyle(.menu)
                                    .labelsHidden()
                                }
                            }
                        }

                        settingsDivider

                        actionRow(L10n.tr("Create New Folder"), systemImage: "folder.badge.plus", tint: .accentColor) {
                            newFolderName = ""
                            folderFeedbackMessage = nil
                            showingCreateFolderAlert = true
                        }
                        if let folderMsg = folderFeedbackMessage {
                            Text(folderMsg).font(.caption).foregroundColor(.blue)
                        }

                        Button {
                            Task { @MainActor in
                                isOrganizingDownloads = true
                                defer { isOrganizingDownloads = false }
                                do {
                                    let count = try await viewModel.organizeExistingDownloads()
                                    organizeFeedbackMessage = count > 0
                                        ? "Successfully organized \(count) file\(count == 1 ? "" : "s") into category folders."
                                        : "All completed downloads are already organized."
                                } catch {
                                    organizeFeedbackMessage = "Organization failed: \(error.localizedDescription)"
                                }
                            }
                        } label: {
                            HStack {
                                Label(L10n.tr("Organize Existing Downloads"), systemImage: "folder.badge.gearshape")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                                if isOrganizingDownloads {
                                    ProgressView()
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isOrganizingDownloads)

                        if let msg = organizeFeedbackMessage {
                            Text(msg).font(.caption).foregroundColor(.blue)
                        }

                        actionRow(L10n.tr("Restore Queue from Disk"), systemImage: "arrow.clockwise.circle", tint: .accentColor) {
                            Task { @MainActor in
                                do {
                                    try await viewModel.restoreQueue(autoStart: false)
                                    statusMessage = "Queue successfully restored from disk."
                                } catch {
                                    statusMessage = "Restore failed: \(error.localizedDescription)"
                                }
                            }
                        }
                        if let msg = statusMessage {
                            Text(msg).font(.caption).foregroundColor(.blue)
                        }
                    }

                    // Card 6: Download Scheduler
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Schedule"),
                        title: L10n.tr("Download Scheduler"),
                        systemImage: "calendar.badge.clock",
                        tint: .green
                    ) {
                        Toggle(L10n.tr("Enable Scheduler"), isOn: $scheduleEnabled)
                            .font(.subheadline.weight(.medium))

                        if scheduleEnabled {
                            settingsDivider
                            DatePicker(L10n.tr("Start Time"), selection: $scheduleStartTime, displayedComponents: .hourAndMinute)
                                .font(.subheadline)
                            settingsDivider
                            Toggle(L10n.tr("Enable Stop Time"), isOn: $scheduleEnableStopTime)
                                .font(.subheadline.weight(.medium))
                            if scheduleEnableStopTime {
                                DatePicker(L10n.tr("Stop Time"), selection: $scheduleStopTime, displayedComponents: .hourAndMinute)
                                    .font(.subheadline)
                            }
                            settingsDivider
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.tr("Active Days"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                HStack(spacing: 6) {
                                    ForEach(ScheduleRule.orderedWeekdaySymbols, id: \.day) { item in
                                        let isSelected = scheduleWeekdays.contains(item.day)
                                        Button {
                                            if isSelected {
                                                if scheduleWeekdays.count > 1 {
                                                    scheduleWeekdays.remove(item.day)
                                                }
                                            } else {
                                                scheduleWeekdays.insert(item.day)
                                            }
                                        } label: {
                                            Text(item.symbol)
                                                .font(.caption2.bold())
                                                .frame(maxWidth: .infinity, minHeight: 30)
                                                .background(isSelected ? Color.accentColor : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                .foregroundColor(isSelected ? .white : .primary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            settingsDivider
                            Toggle(L10n.tr("Wi-Fi Only"), isOn: $scheduleWifiOnly)
                                .font(.subheadline.weight(.medium))
                            HStack {
                                Text(L10n.tr("Scheduled Downloads Tagged"))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(L10n.tr("%@ items", String(describing: viewModel.scheduleRules.first?.targetDownloadIDs.count ?? 0)))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                            }
                        }

                        Text(ScheduleCoordinator.scheduledBackgroundBehaviorMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Card 7: Authentication & Proxy
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Security"),
                        title: L10n.tr("Authentication & Proxy"),
                        systemImage: "lock.shield.fill",
                        tint: .mint
                    ) {
                        Toggle(L10n.tr("Enable Proxy"), isOn: $proxyEnabled)
                            .font(.subheadline.weight(.medium))

                        if proxyEnabled {
                            menuPickerRow(L10n.tr("Proxy Protocol")) {
                                Picker(L10n.tr("Proxy Protocol"), selection: $proxyProtocol) {
                                    ForEach(ProxyProtocol.allCases) { proto in
                                        Text(proto.rawValue).tag(proto)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                            glassURLField(L10n.tr("Proxy Host (e.g. 127.0.0.1)"), text: $proxyHost)
                            TextField(L10n.tr("Proxy Port (e.g. 8080)"), text: $proxyPortText)
                                .font(.subheadline)
                                #if canImport(UIKit)
                                .keyboardType(.numberPad)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            glassURLField(L10n.tr("Proxy Username (Optional)"), text: $proxyUsername)
                            SecureField(L10n.tr("Proxy Password (Optional)"), text: $proxyPassword)
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        settingsDivider
                        menuPickerRow(L10n.tr("HTTP Transport Mode")) {
                            Picker(L10n.tr("HTTP Transport Mode"), selection: $defaultHTTPTransportPolicy) {
                                Text(L10n.tr("Foreground (Multi-Segment)")).tag(HTTPTransportPolicy.foreground)
                                Text(L10n.tr("Background (iOS Managed)")).tag(HTTPTransportPolicy.background)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                        settingsDivider
                        Toggle(L10n.tr("Pause Downloads Below 20% Battery"), isOn: $pauseOnLowBattery)
                            .font(.subheadline.weight(.medium))
                        settingsDivider

                        Text(L10n.tr("Keychain Site Credentials"))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                        glassURLField(L10n.tr("Server / Host (e.g. example.com)"), text: $authServer)
                        glassURLField(L10n.tr("Username"), text: $authUsername)
                        SecureField("Password / Token", text: $authPassword)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        HStack(spacing: 10) {
                            Button {
                                saveKeychainCredentials()
                            } label: {
                                Text(L10n.tr("Save to Keychain"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        (authServer.isEmpty || authUsername.isEmpty || authPassword.isEmpty)
                                            ? Color.accentColor.opacity(0.4)
                                            : Color.accentColor,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(authServer.isEmpty || authUsername.isEmpty || authPassword.isEmpty)

                            Button(role: .destructive) {
                                clearKeychainCredentials()
                            } label: {
                                Text(L10n.tr("Clear"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.red)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 9)
                                    .background(Color.red.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(authServer.isEmpty)
                        }

                        if let msg = keychainFeedbackMessage {
                            Text(msg).font(.caption).foregroundColor(.blue)
                        }
                        Text(L10n.tr("Sensitive passwords and proxy credentials are encrypted in the iOS Keychain and never stored in plain AppSettings."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Card 8: Power & Queue Backup
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Power & Backup"),
                        title: L10n.tr("Power & Queue Backup"),
                        systemImage: "battery.100.bolt",
                        tint: .yellow
                    ) {
                        Toggle(L10n.tr("Throttle in Low Power Mode"), isOn: $throttleOnLowPowerMode)
                            .font(.subheadline.weight(.medium))

                        HStack {
                            Text(L10n.tr("Power Throttling Status"))
                                .font(.subheadline)
                            Spacer()
                            Text(viewModel.isPowerThrottlingActive ? L10n.tr("Active") : L10n.tr("Normal"))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(viewModel.isPowerThrottlingActive ? .orange : .secondary)
                        }

                        #if canImport(UniformTypeIdentifiers)
                        settingsDivider
                        actionRow(L10n.tr("Export Queue Backup..."), systemImage: "square.and.arrow.up", tint: .accentColor) {
                            Task {
                                do {
                                    exportedQueueData = try await viewModel.exportQueueData(includeCompleted: true)
                                    isExportingQueue = true
                                } catch {
                                    queueBackupFeedback = error.localizedDescription
                                }
                            }
                        }
                        actionRow(L10n.tr("Import Queue Backup..."), systemImage: "square.and.arrow.down", tint: .accentColor) {
                            isImportingQueue = true
                        }
                        #endif

                        if let queueBackupFeedback {
                            Text(queueBackupFeedback).font(.caption).foregroundColor(.blue)
                        }
                    }

                    // Card 9: Interface & Notifications
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Interface"),
                        title: L10n.tr("Interface & Notifications"),
                        systemImage: "bell.badge.fill",
                        tint: .pink
                    ) {
                        Toggle(isOn: $downloadsCompactMode) {
                            Label(L10n.tr("Compact Download Cards"), systemImage: "rectangle.grid.1x2")
                                .font(.subheadline.weight(.medium))
                        }

                        settingsDivider

                        HStack {
                            Label(L10n.tr("Transfer Notifications"), systemImage: "bell.badge")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(notificationStatusLabel)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(notificationStatusColor.opacity(0.15))
                                .foregroundColor(notificationStatusColor)
                                .clipShape(Capsule())
                        }

                        if notificationStatus == .notDetermined {
                            actionRow(L10n.tr("Enable Notifications"), systemImage: "bell.fill", tint: .accentColor) {
                                Task { @MainActor in
                                    _ = await DownloadNotificationManager.requestPermissionBeforeFirstDownload()
                                    notificationStatus = await DownloadNotificationManager.checkPermissionStatus()
                                }
                            }
                        } else {
                            #if canImport(UIKit)
                            actionRow(L10n.tr("Open System Notification Settings"), systemImage: "gear", tint: .secondary) {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            #endif
                        }

                        settingsDivider
                        Toggle(L10n.tr("Completed Downloads"), isOn: notificationPolicyBinding(\.notifyOnCompleted))
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Failed Downloads"), isOn: notificationPolicyBinding(\.notifyOnFailed))
                            .font(.subheadline.weight(.medium))
                        settingsDivider
                        Toggle(L10n.tr("Lifecycle Transitions"), isOn: notificationPolicyBinding(\.postUserBannerForLifecycleTransitions))
                            .font(.subheadline.weight(.medium))
                    }

                    // Card 10: Diagnostics
                    DownloaderSettingsGlassCard(
                        eyebrow: L10n.tr("Diagnostics"),
                        title: L10n.tr("Diagnostics & Debugging"),
                        systemImage: "doc.text.magnifyingglass",
                        tint: .gray
                    ) {
                        actionRow(L10n.tr("View Pipeline Diagnostics"), systemImage: "doc.text.magnifyingglass", tint: .accentColor) {
                            showingDiagnostics = true
                        }
                        Text(L10n.tr("Inspect in-memory diagnostic logs for HLS, DASH, and HTTP transfers with sensitive tokens and cookies redacted."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Apply Settings Action
                    Button {
                        saveSettings()
                    } label: {
                        HStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                            Text(L10n.tr("Apply Downloader Settings"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .foregroundColor(.white)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.accentColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }

            if showSavedToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(L10n.tr("Settings Saved"))
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .liquidGlassCapsule()
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle(L10n.tr("Downloader Settings"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onDisappear {
            savedToastTask?.cancel()
        }
        .task {
            notificationStatus = await DownloadNotificationManager.checkPermissionStatus()
        }
        .alert(L10n.tr("New Folder"), isPresented: $showingCreateFolderAlert) {
            TextField(L10n.tr("Folder Name"), text: $newFolderName)
            Button(L10n.tr("Create")) {
                let candidate = newFolderName
                Task { @MainActor in
                    do {
                        let created = try await viewModel.createCustomFolder(named: candidate)
                        availableSubfolders = viewModel.availableDownloadSubfolders()
                        folderFeedbackMessage = "Created folder 'Downloads/\(created.lastPathComponent)/'."
                    } catch {
                        folderFeedbackMessage = error.localizedDescription
                    }
                }
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Enter a name for the new folder inside the Downloads directory."))
        }
        .sheet(isPresented: $showingDiagnostics) {
            DiagnosticLogView(configuration: viewModel.activeEngineConfiguration)
        }
        #if canImport(UniformTypeIdentifiers)
        .fileExporter(
            isPresented: $isExportingQueue,
            document: QueueBackupJSONDocument(data: exportedQueueData),
            contentType: .json,
            defaultFilename: "download-queue-backup.json"
        ) { result in
            switch result {
            case .success:
                queueBackupFeedback = L10n.tr("Queue backup exported.")
            case .failure(let error):
                queueBackupFeedback = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $isImportingQueue,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    if let size = FileManager.default.fileSize(atPath: url.path), size > 20 * 1024 * 1024 {
                        queueBackupFeedback = L10n.tr("Queue backup file exceeds 20 MB.")
                        return
                    }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    Task {
                        do {
                            let report = try await viewModel.importQueueDataWithReport(data, autoStart: false)
                            if report.authWarningCount > 0 {
                                queueBackupFeedback = L10n.tr(
                                    "Imported %lld queued item(s). %lld had authentication headers stripped and may require sign-in.",
                                    Int64(report.importedItems.count),
                                    Int64(report.authWarningCount)
                                )
                            } else {
                                queueBackupFeedback = L10n.tr("Imported %lld queued item(s).", Int64(report.importedItems.count))
                            }
                        } catch {
                            queueBackupFeedback = error.localizedDescription
                        }
                    }
                } catch {
                    queueBackupFeedback = error.localizedDescription
                }
            case .failure(let error):
                queueBackupFeedback = error.localizedDescription
            }
        }
        #endif
        .onAppear {
            loadCurrentSettings()
        }
    }

    // MARK: - Glass Layout Helpers

    private var settingsDivider: some View {
        Divider().opacity(0.5)
    }

    private func stepperLabel(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.accentColor)
                .monospacedDigit()
        }
    }

    private func menuPickerRow<Content: View>(_ title: String, @ViewBuilder picker: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
            picker()
        }
    }

    private func glassTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func glassURLField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.subheadline)
            #if canImport(UIKit)
            .autocapitalization(.none)
            .keyboardType(.URL)
            #endif
            .disableAutocorrection(true)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func actionRow(_ title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(tint)
                    .frame(width: 22)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadCurrentSettings() {
        let settings = viewModel.appSettings
        self.maxConcurrent = settings.maxConcurrentDownloads
        self.maxGlobalRequests = settings.maxGlobalRequests
        self.maxRequestsPerHost = settings.maxRequestsPerHost
        self.defaultDownloadThreadCount = settings.defaultDownloadThreadCount
        self.defaultHTTPDownloadPriority = settings.defaultHTTPDownloadPriority
        self.timeoutSeconds = settings.timeoutSeconds
        self.customUserAgent = settings.customUserAgent ?? ""
        self.maxRetryAttempts = settings.maxRetryAttempts
        self.duplicateNamingRule = settings.duplicateNamingRule
        self.enableRenameTemplate = settings.enableRenameTemplate
        self.enableBatchAndPatternDownloads = settings.enableBatchAndPatternDownloads
        self.renameTemplate = settings.renameTemplate
        self.allowCellular = settings.allowCellular
        self.allowExpensiveNetwork = settings.allowExpensiveNetwork
        self.allowConstrainedNetwork = settings.allowConstrainedNetwork
        self.throttleOnLowPowerMode = settings.throttleOnLowPowerMode

        self.enableGlobalSpeedLimit = settings.enableGlobalSpeedLimit
        self.globalSpeedLimitKBps = String(settings.globalSpeedLimitKBps)
        self.isAutomaticCategorizationEnabled = settings.isAutomaticCategorizationEnabled
        self.autoMoveOnCompletion = settings.autoMoveOnCompletion
        self.defaultAutoMoveFolder = settings.defaultAutoMoveFolder ?? ""
        var mappings: [DownloadCategory: String] = [:]
        for category in DownloadCategory.allCases {
            mappings[category] = settings.subfolderName(for: category)
        }
        self.categoryFolderMappings = mappings
        self.availableSubfolders = viewModel.availableDownloadSubfolders()
        self.proxyEnabled = settings.proxyEnabled
        self.proxyProtocol = settings.proxyProtocol
        self.proxyHost = settings.proxyHost
        self.proxyPortText = String(settings.proxyPort)
        let savedProxyCreds = ProxyCredentialStore.load()
        self.proxyUsername = savedProxyCreds.username ?? ""
        self.proxyPassword = savedProxyCreds.password ?? ""
        self.defaultHTTPTransportPolicy = settings.defaultHTTPTransportPolicy
        self.pauseOnLowBattery = settings.pauseOnLowBattery

        if let rule = viewModel.scheduleRules.first {
            self.scheduleEnabled = rule.isEnabled
            let cal = Calendar.current
            self.scheduleStartTime = cal.date(from: rule.startTime) ?? Date()
            if let stopComp = rule.stopTime {
                self.scheduleEnableStopTime = true
                self.scheduleStopTime = cal.date(from: stopComp) ?? Date()
            } else {
                self.scheduleEnableStopTime = false
            }
            self.scheduleWeekdays = rule.weekdays
            self.scheduleWifiOnly = rule.wifiOnly
        }
    }

    private func saveSettings() {
        let speedKB = Int(globalSpeedLimitKBps) ?? 2048
        var updated = viewModel.appSettings
        updated.maxConcurrentDownloads = maxConcurrent
        updated.maxGlobalRequests = maxGlobalRequests
        updated.maxRequestsPerHost = maxRequestsPerHost
        updated.defaultDownloadThreadCount = defaultDownloadThreadCount
        updated.defaultHTTPDownloadPriority = defaultHTTPDownloadPriority
        updated.timeoutSeconds = timeoutSeconds
        updated.customUserAgent = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customUserAgent
        updated.maxRetryAttempts = maxRetryAttempts
        updated.duplicateNamingRule = duplicateNamingRule
        updated.enableRenameTemplate = enableRenameTemplate
        updated.enableBatchAndPatternDownloads = enableBatchAndPatternDownloads
        let cleanTemplate = renameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.renameTemplate = cleanTemplate.isEmpty ? DownloadRenameTemplate.defaultTemplate : cleanTemplate
        updated.allowCellular = allowCellular
        updated.allowExpensiveNetwork = allowExpensiveNetwork
        updated.allowConstrainedNetwork = allowConstrainedNetwork
        updated.throttleOnLowPowerMode = throttleOnLowPowerMode
        updated.enableGlobalSpeedLimit = enableGlobalSpeedLimit
        updated.globalSpeedLimitKBps = speedKB
        updated.isAutomaticCategorizationEnabled = isAutomaticCategorizationEnabled
        updated.autoMoveOnCompletion = autoMoveOnCompletion
        updated.defaultAutoMoveFolder = defaultAutoMoveFolder.isEmpty ? nil : defaultAutoMoveFolder
        for category in DownloadCategory.allCases {
            updated.setSubfolderName(categoryFolderMappings[category], for: category)
        }
        updated.proxyEnabled = proxyEnabled
        updated.proxyProtocol = proxyProtocol
        updated.proxyHost = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.proxyPort = max(1, min(65535, Int(proxyPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8080))
        updated.defaultHTTPTransportPolicy = defaultHTTPTransportPolicy
        updated.pauseOnLowBattery = pauseOnLowBattery
        ProxyCredentialStore.save(username: proxyUsername, password: proxyPassword)

        var currentRule = viewModel.scheduleRules.first ?? ScheduleRule()
        currentRule.isEnabled = scheduleEnabled
        let cal = Calendar.current
        currentRule.startTime = cal.dateComponents([.hour, .minute], from: scheduleStartTime)
        if scheduleEnableStopTime {
            currentRule.stopTime = cal.dateComponents([.hour, .minute], from: scheduleStopTime)
        } else {
            currentRule.stopTime = nil
        }
        currentRule.weekdays = scheduleWeekdays
        currentRule.wifiOnly = scheduleWifiOnly

        Task { @MainActor in
            await viewModel.saveScheduleRule(currentRule)
            do {
                try await viewModel.applySettings(updated)
                await viewModel.reconcileSchedule()
                savedToastTask?.cancel()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    showSavedToast = true
                }
                savedToastTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        showSavedToast = false
                    }
                }
            } catch {
                PipelineLogger.shared.log("[DownloaderSettingsView] Failed to apply settings: \(error.localizedDescription)")
            }
        }
    }

    private func saveKeychainCredentials() {
        let cleanHost = authServer.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = authUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, !cleanUser.isEmpty, !authPassword.isEmpty else { return }

        let success = viewModel.keychainManager.storeInternetPassword(
            username: cleanUser,
            password: authPassword,
            server: cleanHost
        )
        if success {
            keychainFeedbackMessage = "Credentials securely saved in Keychain for \(cleanHost)."
            authPassword = ""
        } else {
            keychainFeedbackMessage = "Failed to store credentials in Keychain."
        }
    }

    private func clearKeychainCredentials() {
        let cleanHost = authServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return }
        let cleanUser = authUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanUser.isEmpty {
            _ = viewModel.keychainManager.deleteInternetPassword(server: cleanHost)
        }
        authUsername = ""
        authPassword = ""
        keychainFeedbackMessage = "Cleared credentials for \(cleanHost)."
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Denied"
        case .notDetermined: return "Not Requested"
        }
    }

    private var notificationStatusColor: Color {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .red
        case .notDetermined: return .orange
        }
    }

    private func notificationPolicyBinding(_ keyPath: WritableKeyPath<DownloadNotificationPolicy, Bool>) -> Binding<Bool> {
        Binding(
            get: { viewModel.appSettings.notificationPolicy[keyPath: keyPath] },
            set: { newValue in
                var policy = viewModel.appSettings.notificationPolicy
                policy[keyPath: keyPath] = newValue
                viewModel.updateNotificationPolicy(policy)
            }
        )
    }
}

private struct DownloaderSettingsGlassCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                }
                Text(title)
                    .font(.headline)
                    .foregroundColor(.primary)
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: shape)
        .overlay(
            shape
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}

/// Dedicated Settings screen for BitTorrent queueing, ports, encryption, seeding, IP blocklist, and custom trackers.
#if canImport(UniformTypeIdentifiers)
private struct QueueBackupJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif
#endif
