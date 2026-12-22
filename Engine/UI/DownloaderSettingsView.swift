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
    @State private var showingSavedAlert: Bool = false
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
        Form {
            // Section 1: HTTP Queue & Concurrency
            Section(
                header: Text(L10n.tr("HTTP Queue Concurrency")),
                footer: Text(L10n.tr("Global requests limit simultaneous HTTP requests across active downloads. Per-host requests limit how many target a single server, preventing it from consuming the global budget. Higher values may improve throughput but increase network and server load. These limits are separate from concurrent downloads and worker threads per download."))
            ) {
                Stepper("Max Concurrent HTTP Downloads: \(maxConcurrent)", value: $maxConcurrent, in: 1...10)
                Stepper(
                    L10n.tr("Maximum Global HTTP Requests: %@", String(maxGlobalRequests)),
                    value: $maxGlobalRequests,
                    in: 1...128
                )
                Stepper(
                    L10n.tr("Maximum Requests Per Host: %@", String(maxRequestsPerHost)),
                    value: $maxRequestsPerHost,
                    in: 1...32
                )
                Picker(L10n.tr("Default HTTP Download Priority"), selection: $defaultHTTPDownloadPriority) {
                    Text(L10n.tr("Low")).tag(DownloadPriority.low)
                    Text(L10n.tr("Normal")).tag(DownloadPriority.normal)
                    Text(L10n.tr("High")).tag(DownloadPriority.high)
                }
            }

            Section(
                header: Text(L10n.tr("Download Acceleration")),
                footer: Text(L10n.tr("Controls the parallel HTTP range workers used by each download. Higher values may improve speeds when supported by the server. This is separate from concurrent downloads and global request limits."))
            ) {
                Stepper(
                    L10n.tr("Default Worker Threads: %@", String(defaultDownloadThreadCount)),
                    value: $defaultDownloadThreadCount,
                    in: 1...32
                )
            }

            // Section 2: Network Rules & Engine Execution
            Section(
                header: Text(L10n.tr("Network Rules & Execution")),
                footer: Text(L10n.tr("Platform rules and execution timeouts for all downloads. Cellular downloads can be restricted to Wi-Fi only."))
            ) {
                Toggle(L10n.tr("Allow Cellular Data"), isOn: $allowCellular)
                Toggle(L10n.tr("Allow Expensive Networks (Hotspot)"), isOn: $allowExpensiveNetwork)
                Toggle(L10n.tr("Allow Low Data Mode"), isOn: $allowConstrainedNetwork)

                Stepper("Request Timeout: \(timeoutSeconds)s", value: $timeoutSeconds, in: 5...120, step: 5)

                Stepper("Max Retry Attempts: \(maxRetryAttempts)", value: $maxRetryAttempts, in: 0...10)

                Picker(L10n.tr("Duplicate Filename Rule"), selection: $duplicateNamingRule) {
                    ForEach(DuplicateNamingRule.allCases, id: \.self) { rule in
                        Text(rule.rawValue).tag(rule)
                    }
                }

                Toggle(L10n.tr("Multiple URL & Pattern Downloads"), isOn: $enableBatchAndPatternDownloads)

                Toggle(L10n.tr("Use Rename Template for Streams"), isOn: $enableRenameTemplate)

                if enableRenameTemplate {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Rename Template ({title}, {resolution}, {domain}, {date})"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField(DownloadRenameTemplate.defaultTemplate, text: $renameTemplate)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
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

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Custom User-Agent (Optional)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField(L10n.tr("Default iOS User-Agent"), text: $customUserAgent)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                }
            }

            // Section 3: Speed & Bandwidth Limit
            Section(
                header: Text(L10n.tr("Speed & Bandwidth")),
                footer: Text(L10n.tr("Applies a client-side pacing limit across all active HTTP and BitTorrent transfers."))
            ) {
                Toggle(L10n.tr("Enable Global Speed Limit"), isOn: $enableGlobalSpeedLimit)

                if enableGlobalSpeedLimit {
                    HStack {
                        Text(L10n.tr("Max Download Speed"))
                        Spacer()
                        TextField(L10n.tr("KB/s"), text: $globalSpeedLimitKBps)
                            #if canImport(UIKit)
                            .keyboardType(.numberPad)
                            #endif
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 100)
                        Text(L10n.tr("KB/s"))
                            .foregroundColor(.secondary)
                    }
                }
            }

            // Section 5: Storage, Categorization & Persistence
            Section(
                header: Text(L10n.tr("Download Storage & Categorization")),
                footer: Text(L10n.tr("Automatically classifies downloads into Videos, Music, Documents, Archives, Torrents, and Others subfolders inside the app sandbox."))
            ) {
                HStack {
                    Text(L10n.tr("Root Downloads Directory"))
                    Spacer()
                    Text(viewModel.downloadsDirectoryURL.path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Toggle(L10n.tr("Automatic File Categorization"), isOn: $isAutomaticCategorizationEnabled)

                Toggle(L10n.tr("Auto-Move on Completion"), isOn: $autoMoveOnCompletion)

                if autoMoveOnCompletion {
                    Picker(L10n.tr("Default Completion Folder"), selection: $defaultAutoMoveFolder) {
                        Text(L10n.tr("Category Default")).tag("")
                        ForEach(availableSubfolders, id: \.self) { folder in
                            Text(L10n.tr("Downloads/%@/", folder)).tag(folder)
                        }
                    }
                }

                if isAutomaticCategorizationEnabled || autoMoveOnCompletion {
                    ForEach(DownloadCategory.allCases) { category in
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
                            Label(category.displayName, systemImage: category.iconName)
                        }
                    }
                }

                Button {
                    newFolderName = ""
                    folderFeedbackMessage = nil
                    showingCreateFolderAlert = true
                } label: {
                    Label(L10n.tr("Create New Folder"), systemImage: "folder.badge.plus")
                }

                if let folderMsg = folderFeedbackMessage {
                    Text(folderMsg)
                        .font(.caption)
                        .foregroundColor(.blue)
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
                        if isOrganizingDownloads {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isOrganizingDownloads)

                if let msg = organizeFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                }

                Button {
                    Task { @MainActor in
                        do {
                            try await viewModel.restoreQueue(autoStart: false)
                            statusMessage = "Queue successfully restored from disk."
                        } catch {
                            statusMessage = "Restore failed: \(error.localizedDescription)"
                        }
                    }
                } label: {
                    Label(L10n.tr("Restore Queue from Disk"), systemImage: "arrow.clockwise.circle")
                }

                if let msg = statusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            // Section 7: Download Scheduler
            Section(
                header: Text(L10n.tr("Download Scheduler")),
                footer: Text("\(ScheduleCoordinator.scheduledBackgroundBehaviorMessage) \(ScheduleCoordinator.torrentBackgroundLimitationMessage)")
            ) {
                Toggle(L10n.tr("Enable Scheduler"), isOn: $scheduleEnabled)

                if scheduleEnabled {
                    DatePicker(L10n.tr("Start Time"), selection: $scheduleStartTime, displayedComponents: .hourAndMinute)

                    Toggle(L10n.tr("Enable Stop Time"), isOn: $scheduleEnableStopTime)

                    if scheduleEnableStopTime {
                        DatePicker(L10n.tr("Stop Time"), selection: $scheduleStopTime, displayedComponents: .hourAndMinute)
                    }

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
                                        .frame(maxWidth: .infinity, minHeight: 28)
                                        .background(isSelected ? Color.blue : Color.secondary.opacity(0.15))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Toggle(L10n.tr("Wi-Fi Only"), isOn: $scheduleWifiOnly)

                    HStack {
                        Text(L10n.tr("Scheduled Downloads Tagged"))
                        Spacer()
                        Text(L10n.tr("%@ items", String(describing: viewModel.scheduleRules.first?.targetDownloadIDs.count ?? 0)))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            // Section 8: Secure Credentials & Proxy (Stored in iOS Keychain)
            Section(
                header: Text(L10n.tr("Secure Authentication & Proxy")),
                footer: Text(L10n.tr("HTTP/HTTPS proxy applies to engine downloads. Sensitive auth passwords and proxy credentials are encrypted in the iOS Keychain (kSecClassInternetPassword) and never stored in plain AppSettings."))
            ) {
                Toggle(L10n.tr("Enable Proxy"), isOn: $proxyEnabled)
                if proxyEnabled {
                    Picker(L10n.tr("Proxy Protocol"), selection: $proxyProtocol) {
                        ForEach(ProxyProtocol.allCases) { proto in
                            Text(proto.rawValue).tag(proto)
                        }
                    }
                    TextField(L10n.tr("Proxy Host (e.g. 127.0.0.1)"), text: $proxyHost)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        #endif
                        .disableAutocorrection(true)
                    TextField(L10n.tr("Proxy Port (e.g. 8080)"), text: $proxyPortText)
                        #if canImport(UIKit)
                        .keyboardType(.numberPad)
                        #endif
                    TextField(L10n.tr("Proxy Username (Optional)"), text: $proxyUsername)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                    SecureField(L10n.tr("Proxy Password (Optional)"), text: $proxyPassword)
                }
                Picker(L10n.tr("HTTP Transport Mode"), selection: $defaultHTTPTransportPolicy) {
                    Text(L10n.tr("Foreground (Multi-Segment)")).tag(HTTPTransportPolicy.foreground)
                    Text(L10n.tr("Background (iOS Managed)")).tag(HTTPTransportPolicy.background)
                }
                Toggle(L10n.tr("Pause Downloads Below 20% Battery"), isOn: $pauseOnLowBattery)

                TextField(L10n.tr("Server / Host (e.g. example.com)"), text: $authServer)
                    #if canImport(UIKit)
                    .autocapitalization(.none)
                    .keyboardType(.URL)
                    #endif
                TextField(L10n.tr("Username"), text: $authUsername)
                    #if canImport(UIKit)
                    .autocapitalization(.none)
                    #endif
                SecureField("Password / Token", text: $authPassword)

                HStack {
                    Button(L10n.tr("Save to Keychain")) {
                        saveKeychainCredentials()
                    }
                    .disabled(authServer.isEmpty || authUsername.isEmpty || authPassword.isEmpty)

                    Spacer()

                    Button(L10n.tr("Clear")) {
                        clearKeychainCredentials()
                    }
                    .foregroundColor(.red)
                    .disabled(authServer.isEmpty)
                }

                if let msg = keychainFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            // Section 9: Power Awareness & Queue Backup
            Section(
                header: Text(L10n.tr("Power & Queue Backup")),
                footer: Text(L10n.tr("Reduces concurrent downloads to 1 when Low Power Mode or low battery (<20%) is active, and lets you export or restore your download queue as JSON."))
            ) {
                Toggle(L10n.tr("Throttle in Low Power Mode"), isOn: $throttleOnLowPowerMode)

                HStack {
                    Text(L10n.tr("Power Throttling Status"))
                    Spacer()
                    Text(viewModel.isPowerThrottlingActive ? L10n.tr("Active") : L10n.tr("Normal"))
                        .font(.caption)
                        .foregroundColor(viewModel.isPowerThrottlingActive ? .orange : .secondary)
                }

                #if canImport(UniformTypeIdentifiers)
                Button {
                    Task {
                        do {
                            exportedQueueData = try await viewModel.exportQueueData(includeCompleted: true)
                            isExportingQueue = true
                        } catch {
                            queueBackupFeedback = error.localizedDescription
                        }
                    }
                } label: {
                    Label(L10n.tr("Export Queue Backup..."), systemImage: "square.and.arrow.up")
                }

                Button {
                    isImportingQueue = true
                } label: {
                    Label(L10n.tr("Import Queue Backup..."), systemImage: "square.and.arrow.down")
                }
                #endif

                if let queueBackupFeedback {
                    Text(queueBackupFeedback)
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            // Section 10: Interface & Notifications
            Section(header: Text(L10n.tr("Interface & Notifications"))) {
                Toggle(isOn: $downloadsCompactMode) {
                    Label(L10n.tr("Compact Download Cards"), systemImage: "rectangle.grid.1x2")
                }

                HStack {
                    Label(L10n.tr("Transfer Notifications"), systemImage: "bell.badge")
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
                    Button {
                        Task { @MainActor in
                            _ = await DownloadNotificationManager.requestPermissionBeforeFirstDownload()
                            notificationStatus = await DownloadNotificationManager.checkPermissionStatus()
                        }
                    } label: {
                        Label(L10n.tr("Enable Notifications"), systemImage: "bell.fill")
                    }
                } else {
                    #if canImport(UIKit)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(L10n.tr("Open System Notification Settings"), systemImage: "gear")
                    }
                    #endif
                }

                Toggle(L10n.tr("Completed Downloads"), isOn: notificationPolicyBinding(\.notifyOnCompleted))
                Toggle(L10n.tr("Failed Downloads"), isOn: notificationPolicyBinding(\.notifyOnFailed))
                Toggle(L10n.tr("BitTorrent Transfers"), isOn: notificationPolicyBinding(\.notifyOnTorrentTransfers))
                Toggle(L10n.tr("Lifecycle Transitions"), isOn: notificationPolicyBinding(\.postUserBannerForLifecycleTransitions))
            }

            // Section 11: Pipeline Diagnostics & Remote Debugging
            Section(
                header: Text(L10n.tr("Diagnostics & Remote Debugging")),
                footer: Text(L10n.tr("Inspect in-memory diagnostic logs for HLS, DASH, HTTP and BitTorrent transfers with sensitive tokens and cookies redacted."))
            ) {
                Button {
                    showingDiagnostics = true
                } label: {
                    Label(L10n.tr("View Pipeline Diagnostics"), systemImage: "doc.text.magnifyingglass")
                }
            }

            // Section 10: Apply Settings Action
            Section {
                Button {
                    saveSettings()
                } label: {
                    HStack {
                        Spacer()
                        Text(L10n.tr("Apply Downloader Settings"))
                            .bold()
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle(L10n.tr("Downloader Settings"))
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
        .alert(L10n.tr("Downloader Settings Applied"), isPresented: $showingSavedAlert) {
            Button(L10n.tr("OK"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Default worker threads, HTTP download priority, concurrency, network limits, scheduler rules, and storage preferences have been updated."))
        }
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
                showingSavedAlert = true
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
