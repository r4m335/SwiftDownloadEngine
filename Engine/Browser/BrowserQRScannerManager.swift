import Foundation
import Combine

@MainActor
public final class BrowserQRScannerManager: ObservableObject {
    @Published public private(set) var permissionStatus: BrowserQRCameraPermission = .notDetermined
    @Published public private(set) var isTorchSupported: Bool = false
    @Published public private(set) var isTorchOn: Bool = false
    @Published public var detectedMultiResults: [BrowserQRParsedResult] = []
    @Published public var activeResult: BrowserQRParsedResult?
    @Published public var errorMessage: String?
    @Published public private(set) var historyEntries: [BrowserQRHistoryEntry] = []
    @Published public var isHistoryEnabled: Bool = true

    private let historyStore: BrowserQRHistoryStore
    #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
    public let detectionService = BrowserQRDetectionService()
    #endif

    public init(historyStore: BrowserQRHistoryStore = BrowserQRHistoryStore()) {
        self.historyStore = historyStore
        let loaded = historyStore.load()
        self.historyEntries = loaded.entries
        self.isHistoryEnabled = loaded.isHistoryEnabled

        #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
        self.permissionStatus = BrowserQRDetectionService.currentPermission()
        detectionService.onTorchAvailabilityChanged = { [weak self] supported in
            Task { @MainActor [weak self] in
                self?.isTorchSupported = supported
            }
        }
        detectionService.onDetectPayloads = { [weak self] payloads in
            Task { @MainActor [weak self] in
                self?.handleDetectedPayloads(payloads, isIncognito: false)
            }
        }
        #else
        self.permissionStatus = .unavailable
        #endif
    }

    public func prepareAndStartCamera(isIncognito: Bool) async {
        errorMessage = nil
        #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
        detectionService.onDetectPayloads = { [weak self] payloads in
            Task { @MainActor [weak self] in
                self?.handleDetectedPayloads(payloads, isIncognito: isIncognito)
            }
        }
        let status = await BrowserQRDetectionService.requestPermission()
        permissionStatus = status
        if status == .authorized {
            detectionService.start()
        }
        #else
        _ = isIncognito
        permissionStatus = .unavailable
        #endif
    }

    public func stopCamera() {
        isTorchOn = false
        #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
        detectionService.stop()
        #endif
    }

    public func resumeScanning() {
        activeResult = nil
        detectedMultiResults = []
        errorMessage = nil
        #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
        detectionService.resume()
        #endif
    }

    public func toggleTorch() {
        #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
        isTorchOn = detectionService.setTorch(!isTorchOn)
        #endif
    }

    public func handleDetectedPayloads(_ payloads: [String], isIncognito: Bool) {
        let parsed = payloads.map { BrowserQRContentParser.parse($0) }
        guard !parsed.isEmpty else { return }

        if parsed.count == 1 {
            selectResult(parsed[0], isIncognito: isIncognito)
        } else {
            detectedMultiResults = parsed
        }
    }

    public func selectResult(_ result: BrowserQRParsedResult, isIncognito: Bool) {
        detectedMultiResults = []
        activeResult = result
        recordHistoryIfAllowed(result, isIncognito: isIncognito)
    }

    public func scanGalleryImageData(_ data: Data, isIncognito: Bool) async {
        errorMessage = nil
        do {
            let payloads = try await BrowserQRGalleryScanner.scanImageData(data)
            if payloads.isEmpty {
                errorMessage = "No QR code was found in the selected image."
                return
            }
            #if canImport(AVFoundation) && canImport(Vision) && os(iOS)
            detectionService.pause()
            #endif
            handleDetectedPayloads(payloads, isIncognito: isIncognito)
        } catch {
            errorMessage = "Failed to scan image: \(error.localizedDescription)"
        }
    }

    // MARK: - Scan History

    private func recordHistoryIfAllowed(_ result: BrowserQRParsedResult, isIncognito: Bool) {
        guard isHistoryEnabled, !isIncognito else { return }
        guard let entry = BrowserQRHistoryStore.makeHistoryEntry(from: result) else { return }
        historyEntries.insert(entry, at: 0)
        if historyEntries.count > BrowserQRHistoryStore.maximumEntries {
            historyEntries = Array(historyEntries.prefix(BrowserQRHistoryStore.maximumEntries))
        }
        historyStore.save(entries: historyEntries, isHistoryEnabled: isHistoryEnabled)
    }

    public func setHistoryEnabled(_ enabled: Bool) {
        isHistoryEnabled = enabled
        historyStore.save(entries: historyEntries, isHistoryEnabled: isHistoryEnabled)
    }

    public func deleteHistoryEntry(id: UUID) {
        historyEntries.removeAll { $0.id == id }
        historyStore.save(entries: historyEntries, isHistoryEnabled: isHistoryEnabled)
    }

    public func clearHistory() {
        historyEntries.removeAll()
        historyStore.save(entries: historyEntries, isHistoryEnabled: isHistoryEnabled)
    }

    public func filteredHistory(searchText: String) -> [BrowserQRHistoryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return historyEntries }
        return historyEntries.filter {
            $0.contentPreview.lowercased().contains(query) ||
            $0.kind.rawValue.lowercased().contains(query) ||
            ($0.domain?.lowercased().contains(query) ?? false)
        }
    }
}
