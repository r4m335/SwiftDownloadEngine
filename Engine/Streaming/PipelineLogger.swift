import Foundation
#if canImport(os)
import os
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// System subsystem / pipeline stage for diagnostic telemetry.
public enum PipelineStage: String, Sendable {
    case coordinator = "Coordinator"
    case transport = "Transport"
    case persistence = "Persistence"
    case writer = "Writer"
    case torrent = "Torrent"
    case browser = "Browser"
    case viewmodel = "ViewModel"
    case ui = "UI"
    case engine = "Engine"
    case queue = "Queue"
    case assembler = "Assembler"
    case reconstruction = "Reconstruction"
    case general = "General"
}

/// Thread-safe in-memory diagnostic logger for streaming download pipelines (HLS/DASH).
/// Keeps a bounded circular buffer (last 200 lines) and automatically redacts
/// sensitive authentication tokens, session cookies, and credentialed URL parameters.
public final class PipelineLogger: ObservableObject {
    public static let shared = PipelineLogger()

    public static let maxLogCount: Int = 200
    private let lock = NSLock()
    private var logs: [String] = []

    @Published public private(set) var entries: [String] = []

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()

    private let logFileURL: URL? = {
        guard let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = docDir.appendingPathComponent("LID_Diagnostics", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            print("[PipelineLogger] Failed to create log directory: \(error)")
        }
        return dir.appendingPathComponent("player_diagnostics.log")
    }()

    private let maxFileSizeBytes: Int = 512 * 1024 // 512 KB rotating threshold

    public init() {
        loadPersistedLogs()
    }

    private func loadPersistedLogs() {
        guard let url = logFileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            print("[PipelineLogger] Failed to load persisted logs at \(url.path): \(error)")
            return
        }
        let lines = content.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        lock.lock()
        let tail = lines.suffix(Self.maxLogCount)
        logs = Array(tail)
        let snapshot = logs
        lock.unlock()
        entries = snapshot
    }

    private func appendToFile(_ line: String) {
        guard let url = logFileURL else { return }
        let lineWithNewline = line + "\n"
        guard let data = lineWithNewline.data(using: .utf8) else { return }

        rotateLogFileIfNeeded(url: url)

        let handle: FileHandle?
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            handle = nil
        }

        if let handle {
            defer {
                do {
                    try handle.close()
                } catch {
                    print("[PipelineLogger] Failed to close log handle: \(error)")
                }
            }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                print("[PipelineLogger] Failed to append log line: \(error)")
            }
        } else {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                print("[PipelineLogger] Failed to write log data: \(error)")
            }
        }
    }

    private func rotateLogFileIfNeeded(url: URL) {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            return
        }
        guard let size = attrs[.size] as? Int64,
              size > maxFileSizeBytes else { return }

        let oldURL = url.deletingPathExtension().appendingPathExtension("old.log")
        do {
            if FileManager.default.fileExists(atPath: oldURL.path) {
                try FileManager.default.removeItem(at: oldURL)
            }
            try FileManager.default.moveItem(at: url, to: oldURL)
        } catch {
            print("[PipelineLogger] Failed to rotate log file: \(error)")
        }
    }

    /// Structured logger for player diagnostics with session tracking and category filtering.
    public func logPlayer(session: String, category: String, message: String) {
        let msg = "[\(session)] [\(category)] \(message)"
        log(msg)
    }

    /// Logs a structured message with associated pipeline stage.
    public func log(stage: PipelineStage, message: String) {
        record("[\(stage.rawValue)] \(message)", category: stage.rawValue)
    }

    /// Logs a raw message, applies redaction, appends to the circular buffer,
    /// persists to rotating diagnostic file on disk, and emits to `os.Logger`.
    public func log(_ rawMessage: String) {
        record(rawMessage, category: PipelineStage.general.rawValue)
    }

    private func record(_ rawMessage: String, category: String) {
        let redacted = Self.redact(rawMessage)
        let timestamp = Self.dateFormatter.string(from: Date())
        let formattedLine = "[\(timestamp)] \(redacted)"

        lock.lock()
        logs.append(formattedLine)
        if logs.count > Self.maxLogCount {
            logs.removeFirst(logs.count - Self.maxLogCount)
        }
        let snapshot = logs
        lock.unlock()

        appendToFile(formattedLine)
        #if canImport(os)
        os.Logger(subsystem: "com.r4m335.DownloadEngineKit", category: category)
            .notice("\(redacted, privacy: .public)")
        #else
        print(formattedLine)
        #endif

        Task { @MainActor [weak self] in
            self?.entries = snapshot
        }
    }

    /// Returns a snapshot of all currently stored log lines in chronological order.
    public func allLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return logs
    }

    /// Formats all stored log lines into a single newline-delimited string for sharing or clipboard export.
    public func formattedLogText() -> String {
        allLogs().joined(separator: "\n")
    }

    /// Clears all recorded log entries from memory and disk.
    public func clear() {
        lock.lock()
        logs.removeAll()
        if let url = logFileURL {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                print("[PipelineLogger] Failed to remove logFileURL: \(error)")
            }
            let oldURL = url.deletingPathExtension().appendingPathExtension("old.log")
            do {
                try FileManager.default.removeItem(at: oldURL)
            } catch {
                print("[PipelineLogger] Failed to remove old log file: \(error)")
            }
        }
        lock.unlock()

        Task { @MainActor [weak self] in
            self?.entries = []
        }
    }

    /// Redacts all sensitive authorization headers, cookies, and authentication query parameters.
    public static func redact(_ raw: String) -> String {
        var text = raw
        let rules: [(pattern: String, template: String)] = [
            (#"(?i)(authorization\s*:\s*)(?:bearer\s+)?[^\r\n,;]+"#, "$1[REDACTED]"),
            (#"(?i)((?:set-)?cookie\s*:\s*)[^\r\n]+"#, "$1[REDACTED]"),
            (#"(?i)(cookies\s*:\s*\[)[^\]]+(\])"#, "$1REDACTED$2"),
            (#"(?i)([?&](?:token|sig|s|expires|key|auth|signature|session_id|session|hash|token_hash)=)[^&\s#"'>]+"#, "$1REDACTED"),
            (#"(?i)(bearer\s+)[A-Za-z0-9\-_.]+"#, "$1[REDACTED]")
        ]

        for rule in rules {
            do {
                let regex = try NSRegularExpression(pattern: rule.pattern)
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: rule.template)
            } catch {
                print("[PipelineLogger] Invalid redaction regex '\(rule.pattern)': \(error)")
            }
        }

        return text
    }
}

// MARK: - SwiftUI Diagnostic Log View

#if canImport(SwiftUI)
#if canImport(UIKit) && !os(watchOS)
public struct DiagnosticActivitySheet: UIViewControllerRepresentable {
    public let items: [Any]

    public init(items: [Any]) {
        self.items = items
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

/// Monospaced in-app diagnostic log viewer sheet with copy and share support,
/// and live active EngineConfiguration inspection for remote / Xcode-free debugging.
public struct DiagnosticLogView: View {
    public let configuration: EngineConfiguration
    @ObservedObject private var logger = PipelineLogger.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copiedAlert: Bool = false
    @State private var filterText: String = ""
    @State private var isShowingShareSheet: Bool = false
    @State private var isConfigExpanded: Bool = true

    public init(configuration: EngineConfiguration? = nil) {
        self.configuration = configuration ?? .default
    }

    private var filteredEntries: [String] {
        let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return logger.entries
        }
        return logger.entries.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private var activeEngineConfigurationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation {
                    isConfigExpanded.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: "cpu")
                        .foregroundColor(.blue)
                    Text(NSLocalizedString("Active Engine Configuration", comment: ""))
                        .font(.subheadline.bold())
                        .foregroundColor(.primary)
                    Spacer()
                    Image(systemName: isConfigExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isConfigExpanded {
                VStack(spacing: 6) {
                    configRow(title: "Max Concurrent Downloads", value: "\(configuration.maxConcurrentDownloads)")
                    configRow(title: "Max Global In-Flight Requests", value: "\(configuration.maxGlobalRequests)")
                    configRow(title: "Global Timeout", value: "\(Int(configuration.requestTimeoutSeconds))s req / \(Int(configuration.resourceTimeoutSeconds))s res")
                    configRow(title: "User-Agent", value: configuration.userAgent)
                    configRow(title: "Max Retry Attempts", value: "\(configuration.maxRetryAttempts)")
                    configRow(title: "Duplicate Naming Rule", value: configuration.duplicateNamingRule.rawValue)
                    configRow(title: "Cellular Usage", value: configuration.allowCellular ? "Allowed" : "Wi-Fi Only")
                    configRow(title: "Global Speed Limit", value: configuration.globalBandwidthLimitBytesPerSecond.map { "\($0 / 1024) KB/s" } ?? "Unlimited")
                    configRow(title: "Max Concurrent Torrents", value: "\(configuration.maxConcurrentTorrents)")
                    configRow(title: "Default Torrent Priority", value: "\(configuration.defaultTorrentPriority)")
                    configRow(title: "Default Seeding Behavior", value: "\(configuration.defaultSeedingPreference.mode.rawValue)")
                }
                .padding(.top, 4)
            }
        }
        .padding(12)
        #if canImport(UIKit)
        .background(Color(UIColor.secondarySystemBackground))
        #else
        .background(Color.secondary.opacity(0.1))
        #endif
        .cornerRadius(10)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func configRow(title: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundColor(.primary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                activeEngineConfigurationCard
                Divider()
                if logger.entries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(NSLocalizedString("No Pipeline Logs Recorded", comment: ""))
                            .font(.headline)
                        Text(NSLocalizedString("Logs from [HLS Pipeline] and [DASH Pipeline] will appear here automatically when downloads are initiated.", comment: ""))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .foregroundColor(.secondary)
                        TextField("Filter logs...", text: $filterText)
                            .font(.subheadline)
                        if !filterText.isEmpty {
                            Button {
                                filterText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Text("\(filteredEntries.count) / \(logger.entries.count)")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    #if canImport(UIKit)
                    .background(Color(UIColor.secondarySystemBackground))
                    #endif

                    Divider()

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(filteredEntries.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundColor(lineColor(for: line))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        #if canImport(UIKit)
                                        .textSelection(.enabled)
                                        #endif
                                }
                                Color.clear
                                    .frame(height: 1)
                                    .id("logBottomID")
                            }
                            .padding(12)
                        }
                        #if canImport(UIKit)
                        .background(Color(UIColor.black))
                        #else
                        .background(Color.black)
                        #endif
                        .onAppear {
                            proxy.scrollTo("logBottomID", anchor: .bottom)
                        }
                    }
                }
            }
            .navigationTitle("Pipeline Diagnostics")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .confirmationAction) {
                    Button {
                        copyToClipboard()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }

                    #if canImport(UIKit) && !os(watchOS)
                    Button {
                        isShowingShareSheet = true
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    #endif

                    Menu {
                        Button(role: .destructive) {
                            logger.clear()
                        } label: {
                            Label("Clear Logs", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            #if canImport(UIKit) && !os(watchOS)
            .sheet(isPresented: $isShowingShareSheet) {
                DiagnosticActivitySheet(items: [logger.formattedLogText()])
            }
            #endif
            .alert("Copied to Clipboard", isPresented: $copiedAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(NSLocalizedString("Pipeline diagnostic logs have been copied to your clipboard.", comment: ""))
            }
        }
    }

    private func lineColor(for entry: String) -> Color {
        if entry.localizedCaseInsensitiveContains("Error") || entry.localizedCaseInsensitiveContains("failed") {
            return .red
        }
        if entry.localizedCaseInsensitiveContains("Step 1b") {
            return .yellow
        }
        if entry.localizedCaseInsensitiveContains("Step 2") || entry.localizedCaseInsensitiveContains("succeeded") {
            return .green
        }
        #if canImport(UIKit)
        return Color(UIColor.systemGreen)
        #else
        return .green
        #endif
    }

    private func copyToClipboard() {
        #if canImport(UIKit)
        UIPasteboard.general.string = logger.formattedLogText()
        copiedAlert = true
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logger.formattedLogText(), forType: .string)
        copiedAlert = true
        #endif
    }
}
#endif

/// Executes a throwing synchronous operation, logging any non-cancellation error
/// to `PipelineLogger` instead of silently discarding it with `try?`.
@discardableResult
public func tryLogged<T>(
    _ context: String = #function,
    file: String = #fileID,
    line: Int = #line,
    _ body: () throws -> T?
) -> T? {
    do {
        return try body()
    } catch is CancellationError {
        return nil
    } catch {
        PipelineLogger.shared.log("[\(file):\(line) \(context)] \(error.localizedDescription)")
        return nil
    }
}

/// Executes a throwing async operation, logging any non-cancellation error
/// to `PipelineLogger` instead of silently discarding it.
@discardableResult
public func tryLoggedAsync<T>(
    _ context: String = #function,
    file: String = #fileID,
    line: Int = #line,
    _ body: () async throws -> T?
) async -> T? {
    do {
        return try await body()
    } catch is CancellationError {
        return nil
    } catch {
        PipelineLogger.shared.log("[\(file):\(line) \(context)] \(error.localizedDescription)")
        return nil
    }
}
