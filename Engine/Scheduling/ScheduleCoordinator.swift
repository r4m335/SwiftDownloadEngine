import Foundation

#if canImport(UIKit)
import UIKit
#endif
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif
#if os(iOS) || os(tvOS) || os(watchOS)
import UserNotifications
#endif

/// Coordinates iOS-native download scheduling.
///
/// Architecture Guarantees:
/// 1. Reconciles active vs. paused states on app launch and foreground transitions.
/// 2. Creates background `URLSessionDownloadTask`s with `earliestBeginDate` before resume.
/// 3. Registers local `UNCalendarNotificationTrigger` reminders for user awareness.
/// 4. Handles overnight windows seamlessly (e.g. 23:00 to 06:00).
/// 5. Clearly segregates foreground-only BitTorrent transfers from background HTTP transfers.
@MainActor
public final class ScheduleCoordinator: ObservableObject {
    public static var torrentBackgroundLimitationMessage: String {
        L10n.tr("Torrents can only be downloaded while the app is in the foreground. iOS terminates background sockets. HTTP/HTTPS downloads will run via background scheduling.")
    }
    public static var scheduledBackgroundBehaviorMessage: String {
        L10n.tr("When the app goes to the background outside the window, scheduled HTTP downloads are handed to URLSession and requested to start at the next window. iOS start times are approximate; stop times are requested via BGAppRefreshTask and reconciled when iOS wakes the app or on next foreground.")
    }
    public static let scheduleReconcileTaskIdentifier = "com.r4m335.SwiftDownloadEngine.schedule-reconcile"
    private static var didRegisterBackgroundTask = false

    public let engine: DownloadEngine?
    public let persistenceStore: DownloadPersistenceStore
    public private(set) var calendar: Calendar
    public var resumeHandler: ((String) async -> Void)?
    public var pauseHandler: ((String) async -> Void)?

    @Published public private(set) var rules: [ScheduleRule] = []
    @Published public private(set) var isReconciling: Bool = false
    @Published public private(set) var lastReconciledAt: Date? = nil

    private var timeChangeObservers: [NSObjectProtocol] = []
    private let notificationPermissionKey = "DownloadEngineKit.scheduleNotificationPermissionRequested"
    private let userDefaults: UserDefaults

    public init(
        engine: DownloadEngine? = nil,
        persistenceStore: DownloadPersistenceStore,
        calendar: Calendar = .current,
        userDefaults: UserDefaults = .standard,
        resumeHandler: ((String) async -> Void)? = nil,
        pauseHandler: ((String) async -> Void)? = nil
    ) {
        self.engine = engine
        self.persistenceStore = persistenceStore
        self.calendar = calendar
        self.userDefaults = userDefaults
        self.resumeHandler = resumeHandler
        self.pauseHandler = pauseHandler
        registerTimeChangeObservers()
        registerBackgroundStopTaskIfNeeded()
    }

    deinit {
        let center = NotificationCenter.default
        for observer in timeChangeObservers {
            center.removeObserver(observer)
        }
    }

    private func registerTimeChangeObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [Notification.Name.NSSystemTimeZoneDidChange]
        for name in names {
            timeChangeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleTimeChange()
                }
            })
        }
#if canImport(UIKit) && !os(watchOS)
        timeChangeObservers.append(center.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleTimeChange()
            }
        })
#endif
    }

    private func registerBackgroundStopTaskIfNeeded() {
        #if canImport(BackgroundTasks) && os(iOS)
        guard Bundle.main.bundleIdentifier != nil,
              NSClassFromString("XCTest") == nil,
              !Self.didRegisterBackgroundTask else { return }
        Self.didRegisterBackgroundTask = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.scheduleReconcileTaskIdentifier, using: nil) { [weak self] task in
            guard let appRefreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    appRefreshTask.setTaskCompleted(success: false)
                    return
                }
                appRefreshTask.expirationHandler = {
                    appRefreshTask.setTaskCompleted(success: false)
                }
                await self.reconcile()
                self.scheduleNextStopReconciliation()
                appRefreshTask.setTaskCompleted(success: true)
            }
        }
        #endif
    }

    public func scheduleNextStopReconciliation(now: Date = Date()) {
        #if canImport(BackgroundTasks) && os(iOS)
        guard Bundle.main.bundleIdentifier != nil,
              NSClassFromString("XCTest") == nil else { return }
        let stopDates = rules.compactMap { rule -> Date? in
            guard rule.isEnabled, let stopTime = rule.stopTime else { return nil }
            let startMinutes = (rule.startTime.hour ?? 0) * 60 + (rule.startTime.minute ?? 0)
            let stopMinutes = (stopTime.hour ?? 0) * 60 + (stopTime.minute ?? 0)
            let stopWeekdays: Set<Int> = startMinutes > stopMinutes
                ? Set(rule.weekdays.map { $0 == 7 ? 1 : $0 + 1 })
                : rule.weekdays
            return nextOccurrence(after: now, matching: stopTime, weekdays: stopWeekdays)
        }
        guard let earliestStop = stopDates.min() else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.scheduleReconcileTaskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.scheduleReconcileTaskIdentifier)
        request.earliestBeginDate = earliestStop
        tryLogged({ try BGTaskScheduler.shared.submit(request) })
        #endif
    }

    private func handleTimeChange() async {
        calendar = Calendar.current
        await loadRules()
        for rule in rules {
            await updateNotifications(for: rule, requestPermission: false)
        }
        await reconcile()
    }

    /// Loads persisted schedule rules into memory.
    public func loadRules() async {
        do {
            let loaded = try await persistenceStore.fetchAllScheduleRules()
            if loaded.isEmpty {
                // Initialize a default rule (Night Owl: 02:00 to 06:00 daily)
                let defaultRule = ScheduleRule(
                    id: "default-night-schedule",
                    name: "Night Download Window",
                    isEnabled: false,
                    startTime: DateComponents(hour: 2, minute: 0),
                    stopTime: DateComponents(hour: 6, minute: 0),
                    weekdays: Set(1...7),
                    wifiOnly: true,
                    targetDownloadIDs: []
                )
                try await persistenceStore.saveScheduleRule(defaultRule)
                self.rules = [defaultRule]
            } else {
                self.rules = loaded
            }
        } catch {
            PipelineLogger.shared.log("[ScheduleCoordinator] Failed to load schedule rules: \(error.localizedDescription)")
            self.rules = []
        }
    }

    /// Persists or updates a schedule rule, updates local notifications, and reconciles state.
    public func saveRule(_ rule: ScheduleRule) async throws {
        let wasEnabled = rules.first(where: { $0.id == rule.id })?.isEnabled ?? false
        var updated = rule
        updated.updatedAt = Date()
        try await persistenceStore.saveScheduleRule(updated)
        if let idx = rules.firstIndex(where: { $0.id == updated.id }) {
            rules[idx] = updated
        } else {
            rules.append(updated)
        }
        await updateNotifications(for: updated, requestPermission: updated.isEnabled && !wasEnabled)
        scheduleNextStopReconciliation()
        await reconcile()
    }

    /// Deletes a schedule rule and cancels its scheduled notifications.
    public func deleteRule(id: String) async throws {
        try await persistenceStore.deleteScheduleRule(id: id)
        rules.removeAll { $0.id == id }
        await cancelNotifications(for: id)
    }

    // MARK: - Download Scheduling Tagging

    public func isScheduled(downloadID: String) -> Bool {
        rules.contains { $0.isEnabled && $0.contains(downloadID: downloadID) }
    }

    public func toggleScheduled(downloadID: String, ruleID: String? = nil) async {
        guard !rules.isEmpty else { return }
        let targetRuleID = ruleID ?? rules.first?.id
        guard let idx = rules.firstIndex(where: { $0.id == targetRuleID }) else { return }
        var rule = rules[idx]
        rule.toggle(downloadID: downloadID)
        do {
            try await saveRule(rule)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to save schedule rule \(rule.id): \(error)")
        }
    }

    public func addDownloadToSchedule(downloadID: String, ruleID: String? = nil) async {
        guard !rules.isEmpty else { return }
        let targetRuleID = ruleID ?? rules.first?.id
        guard let idx = rules.firstIndex(where: { $0.id == targetRuleID }) else { return }
        var rule = rules[idx]
        rule.add(downloadID: downloadID)
        do {
            try await saveRule(rule)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to save schedule rule \(rule.id): \(error)")
        }
    }

    public func removeDownloadFromSchedule(downloadID: String, ruleID: String? = nil) async {
        guard !rules.isEmpty else { return }
        let targetRuleID = ruleID ?? rules.first?.id
        guard let idx = rules.firstIndex(where: { $0.id == targetRuleID }) else { return }
        var rule = rules[idx]
        rule.remove(downloadID: downloadID)
        do {
            try await saveRule(rule)
        } catch {
            PipelineLogger.shared.log(stage: .persistence, message: "Failed to save schedule rule \(rule.id): \(error)")
        }
    }

    // MARK: - Occurrence & Window Calculations

    /// Calculates the next occurrence after a given date matching the schedule rule's startTime and weekdays.
    public func nextOccurrence(
        after date: Date = Date(),
        matching components: DateComponents,
        weekdays: Set<Int>,
        calendar customCalendar: Calendar? = nil
    ) -> Date? {
        let cal = customCalendar ?? self.calendar
        guard !weekdays.isEmpty, let targetHour = components.hour, let targetMinute = components.minute else {
            return nil
        }

        var candidateDates: [Date] = []
        for weekday in weekdays {
            var matching = DateComponents()
            matching.hour = targetHour
            matching.minute = targetMinute
            matching.second = 0
            matching.weekday = weekday

            if let next = cal.nextDate(
                after: date,
                matching: matching,
                matchingPolicy: .nextTime,
                direction: .forward
            ) {
                candidateDates.append(next)
            }
        }
        return candidateDates.min()
    }

    /// Evaluates whether a date falls within the schedule window.
    /// Handles same-day windows (09:00 -> 17:00) and overnight windows (23:00 -> 06:00).
    public func isDateInScheduleWindow(
        _ date: Date = Date(),
        rule: ScheduleRule,
        calendar customCalendar: Calendar? = nil
    ) -> Bool {
        guard rule.isEnabled else { return false }
        guard let startHour = rule.startTime.hour, let startMinute = rule.startTime.minute else { return false }

        let cal = customCalendar ?? self.calendar
        let currentHour = cal.component(.hour, from: date)
        let currentMinute = cal.component(.minute, from: date)
        let currentMinutesOfDay = currentHour * 60 + currentMinute
        let currentWeekday = cal.component(.weekday, from: date)

        let startMinutes = startHour * 60 + startMinute

        guard let stopTime = rule.stopTime,
              let stopHour = stopTime.hour,
              let stopMinute = stopTime.minute else {
            // No stop time defined: active from startTime onwards on scheduled weekdays
            return currentMinutesOfDay >= startMinutes && rule.weekdays.contains(currentWeekday)
        }

        let stopMinutes = stopHour * 60 + stopMinute

        if startMinutes < stopMinutes {
            // Case 1: Same-day window (e.g. 02:00 to 06:00)
            let isWithinTime = (currentMinutesOfDay >= startMinutes && currentMinutesOfDay < stopMinutes)
            let isAllowedDay = rule.weekdays.contains(currentWeekday)
            return isWithinTime && isAllowedDay
        } else if startMinutes > stopMinutes {
            // Case 2: Overnight window (e.g. 23:00 to 06:00)
            if currentMinutesOfDay >= startMinutes {
                // Evening part: started today
                return rule.weekdays.contains(currentWeekday)
            } else if currentMinutesOfDay < stopMinutes {
                // Morning part: started yesterday evening
                let yesterdayWeekday = currentWeekday == 1 ? 7 : currentWeekday - 1
                return rule.weekdays.contains(yesterdayWeekday)
            } else {
                return false
            }
        } else {
            // startMinutes == stopMinutes: instantaneous/empty window
            return false
        }
    }

    // MARK: - Task 3: App State Reconciliation

    /// Reconciles all scheduled downloads against current schedule windows.
    /// Automatically resumes/starts downloads if within window, or pauses them if outside window.
    @discardableResult
    public func reconcile(now: Date = Date()) async -> ScheduleReconciliationReport {
        isReconciling = true
        defer {
            isReconciling = false
            lastReconciledAt = Date()
        }

        var resumedIDs: [String] = []
        var pausedIDs: [String] = []
        var rulesToUpdate: [ScheduleRule] = []

        for rule in rules where rule.isEnabled {
            let isInsideWindow = isDateInScheduleWindow(now, rule: rule)
            var ghostIDs = Set<String>()

            for downloadID in rule.targetDownloadIDs {
                let record = await tryLoggedAsync({ try await persistenceStore.fetch(tag: downloadID) })
                let engineSnapshot = await engine?.snapshot(for: downloadID)

                let state: DownloadState
                if let record {
                    state = record.state
                } else if let engineSnapshot {
                    state = engineSnapshot.state
                } else if engine != nil {
                    // Download exists neither in persistent storage nor in engine memory: prune ghost download
                    ghostIDs.insert(downloadID)
                    continue
                } else {
                    // Decoupled / handler-only mock testing without engine or persistence
                    state = isInsideWindow ? .paused : .downloading
                }

                if isInsideWindow {
                    if let engine {
                        do {
                            try await engine.setDownloadNetworkPolicy(
                            rule.wifiOnly ? .wifiOnly : .anyNetwork,
                            for: downloadID
                        )
                        } catch is CancellationError {
                        } catch {
                            PipelineLogger.shared.log("[ScheduleCoordinator.swift] \(error.localizedDescription)")
                        }
                    }
                    // Inside window: Resume/start if paused or pending
                    if state == .paused || state == .pending {
                        if let handler = resumeHandler {
                            await handler(downloadID)
                            resumedIDs.append(downloadID)
                        } else if let engine = engine {
                            do {
                                try await engine.resumeDownload(id: downloadID)
                                resumedIDs.append(downloadID)
                            } catch {
                                PipelineLogger.shared.log("[ScheduleCoordinator] Failed to resume scheduled download \(downloadID): \(error.localizedDescription)")
                            }
                        }
                    }
                } else {
                    // Outside window: Pause if currently downloading
                    if state == .downloading || state == .pending {
                        if let handler = pauseHandler {
                            await handler(downloadID)
                            pausedIDs.append(downloadID)
                        } else if let engine = engine {
                            do {
                                try await engine.pauseDownload(id: downloadID)
                                pausedIDs.append(downloadID)
                            } catch {
                                PipelineLogger.shared.log("[ScheduleCoordinator] Failed to pause scheduled download \(downloadID): \(error.localizedDescription)")
                            }
                        }
                    }
                }
            }

            if !ghostIDs.isEmpty {
                var updatedRule = rule
                updatedRule.targetDownloadIDs.removeAll { ghostIDs.contains($0) }
                rulesToUpdate.append(updatedRule)
            }
        }

        for updatedRule in rulesToUpdate {
            do {
                try await persistenceStore.saveScheduleRule(updatedRule)
            } catch {
                PipelineLogger.shared.log(stage: .persistence, message: "Failed to save updated schedule rule \(updatedRule.id): \(error)")
            }
            if let idx = rules.firstIndex(where: { $0.id == updatedRule.id }) {
                rules[idx] = updatedRule
            }
        }

        scheduleNextStopReconciliation(now: now)

        return ScheduleReconciliationReport(
            timestamp: now,
            resumedDownloadIDs: resumedIDs,
            pausedDownloadIDs: pausedIDs
        )
    }

    // MARK: - Task 2: Background Preparation (earliestBeginDate & Notifications)

    /// Called when the application enters the background.
    /// Hands outside-window HTTP items to background URLSession with a deferred
    /// start date and sets up calendar reminders.
    public func prepareForBackground(now: Date = Date()) async {
        for rule in rules where rule.isEnabled {
            if !isDateInScheduleWindow(now, rule: rule) {
                // Create background tasks with the date before resume(). For
                // foreground-policy queue items this is the hybrid handoff.
                if let nextStart = nextOccurrence(after: now, matching: rule.startTime, weekdays: rule.weekdays) {
                    for downloadID in rule.targetDownloadIDs {
                        if let engine,
                           let snapshot = await engine.snapshot(for: downloadID),
                           snapshot.transportPolicy != .background || snapshot.state == .pending || snapshot.state == .paused {
                            do {
                                try await engine.handoffScheduledDownloadToBackground(
                                    id: downloadID,
                                    earliestBeginDate: nextStart,
                                    networkPolicy: rule.wifiOnly ? .wifiOnly : .anyNetwork
                                )
                            } catch {
                                PipelineLogger.shared.log("[ScheduleCoordinator] Failed to hand off scheduled download \(downloadID): \(error.localizedDescription)")
                            }
                        } else {
                            // Existing running background tasks cannot be made
                            // reliably later by mutating them. They already own
                            // the background URLSession lifecycle.
                        }
                    }
                }
            }
            await updateNotifications(for: rule, requestPermission: false)
        }
    }

    // MARK: - Local Notifications

    public func updateNotifications(for rule: ScheduleRule, requestPermission: Bool = false) async {
        #if os(iOS) || os(tvOS) || os(watchOS)
        guard Bundle.main.bundleIdentifier != nil, NSClassFromString("XCTest") == nil else { return }
        let center = UNUserNotificationCenter.current()
        let identifierPrefix = "schedule-\(rule.id)"

        // Remove existing notifications for this rule
        let pending = await center.pendingNotificationRequests()
        let existingIDs = pending.map { $0.identifier }.filter { $0.hasPrefix(identifierPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: existingIDs)

        guard rule.isEnabled else { return }

        if requestPermission {
            if !userDefaults.bool(forKey: notificationPermissionKey) {
                do {
                    _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[ScheduleCoordinator.swift] \(error.localizedDescription)")
                }
                userDefaults.set(true, forKey: notificationPermissionKey)
            }
        }

        let startHour = rule.startTime.hour ?? 2
        let startMinute = rule.startTime.minute ?? 0

        for weekday in rule.weekdays {
            let content = UNMutableNotificationContent()
            content.title = "Scheduled Downloads Starting"
            content.body = "Your scheduled downloads window has begun (\(rule.formattedStartTime))."
            content.sound = .default

            var matching = DateComponents()
            matching.hour = startHour
            matching.minute = startMinute
            matching.weekday = weekday

            let trigger = UNCalendarNotificationTrigger(dateMatching: matching, repeats: true)
            let reqID = "\(identifierPrefix)-day\(weekday)"
            let request = UNNotificationRequest(identifier: reqID, content: content, trigger: trigger)
            do {
                try await center.add(request)
            } catch is CancellationError {
            } catch {
                PipelineLogger.shared.log("[ScheduleCoordinator.swift] \(error.localizedDescription)")
            }
        }

        if let stopTime = rule.stopTime,
           let stopHour = stopTime.hour,
           let stopMinute = stopTime.minute {
            let startMinutes = (rule.startTime.hour ?? 0) * 60 + (rule.startTime.minute ?? 0)
            let stopMinutes = stopHour * 60 + stopMinute
            let stopWeekdays: Set<Int> = startMinutes > stopMinutes
                ? Set(rule.weekdays.map { $0 == 7 ? 1 : $0 + 1 })
                : rule.weekdays

            for weekday in stopWeekdays {
                let content = UNMutableNotificationContent()
                content.title = "Scheduled Downloads Window Ended"
                content.body = "Background downloads may continue until the app next reconciles the schedule."
                content.sound = .default

                var matching = DateComponents()
                matching.hour = stopHour
                matching.minute = stopMinute
                matching.weekday = weekday

                let trigger = UNCalendarNotificationTrigger(dateMatching: matching, repeats: true)
                let reqID = "\(identifierPrefix)-stop-day\(weekday)"
                let request = UNNotificationRequest(identifier: reqID, content: content, trigger: trigger)
                do {
                    try await center.add(request)
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[ScheduleCoordinator.swift] \(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    public func cancelNotifications(for ruleID: String) async {
        #if os(iOS) || os(tvOS) || os(watchOS)
        guard Bundle.main.bundleIdentifier != nil, NSClassFromString("XCTest") == nil else { return }
        let center = UNUserNotificationCenter.current()
        let identifierPrefix = "schedule-\(ruleID)"
        let pending = await center.pendingNotificationRequests()
        let existingIDs = pending.map { $0.identifier }.filter { $0.hasPrefix(identifierPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: existingIDs)
        #endif
    }
}

/// Report summarizing outcomes of a schedule reconciliation pass.
public struct ScheduleReconciliationReport: Sendable, Equatable {
    public let timestamp: Date
    public let resumedDownloadIDs: [String]
    public let pausedDownloadIDs: [String]

    public init(timestamp: Date, resumedDownloadIDs: [String], pausedDownloadIDs: [String]) {
        self.timestamp = timestamp
        self.resumedDownloadIDs = resumedDownloadIDs
        self.pausedDownloadIDs = pausedDownloadIDs
    }
}
