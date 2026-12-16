#if canImport(SwiftUI)
import SwiftUI
#if os(macOS)
import AppKit
#endif
#if canImport(PhotosUI) && os(iOS)
import PhotosUI
#endif
#if canImport(PhotosUI) && os(iOS)
@available(iOS 16.0, *)
private struct BrowserQRGalleryPickerButton: View {
    let onImageDataPicked: (Data) async -> Void
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            VStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle")
                    .font(.title3)
                Text("Gallery")
                    .font(.caption2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .cornerRadius(12)
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await onImageDataPicked(data)
                }
                selectedPhotoItem = nil
            }
        }
    }
}
#endif

#if canImport(AVFoundation) && os(iOS)
import AVFoundation
#endif
#if canImport(NetworkExtension) && os(iOS)
import NetworkExtension
#endif

public struct BrowserQRScannerView: View {
    @ObservedObject var manager: BrowserQRScannerManager
    public let isIncognito: Bool
    public var onOpenURLCurrentTab: ((URL) -> Void)?
    public var onOpenURLNewTab: ((URL) -> Void)?
    public var onShare: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingHistory: Bool = false

    public init(
        manager: BrowserQRScannerManager,
        isIncognito: Bool = false,
        onOpenURLCurrentTab: ((URL) -> Void)? = nil,
        onOpenURLNewTab: ((URL) -> Void)? = nil,
        onShare: ((String) -> Void)? = nil
    ) {
        self.manager = manager
        self.isIncognito = isIncognito
        self.onOpenURLCurrentTab = onOpenURLCurrentTab
        self.onOpenURLNewTab = onOpenURLNewTab
        self.onShare = onShare
    }

    public var body: some View {
        NavigationView {
            ZStack {
                cameraOrFallbackLayer

                VStack {
                    if let error = manager.errorMessage {
                        Text(error)
                            .font(.caption)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.red.opacity(0.85))
                            .foregroundColor(.white)
                            .cornerRadius(8)
                            .padding(.top, 12)
                    }

                    Spacer()

                    if manager.permissionStatus == .authorized {
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(Color.white.opacity(0.85), lineWidth: 3)
                            .frame(width: 240, height: 240)
                        Text("Align QR code within the frame")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.top, 10)
                    }

                    Spacer()

                    bottomControls
                }
                .padding()
            }
            .navigationTitle("Scan QR Code")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        manager.stopCamera()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("Scan History")
                }
            }
        }
        .task {
            await manager.prepareAndStartCamera(isIncognito: isIncognito)
        }
        .onDisappear {
            manager.stopCamera()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background || phase == .inactive {
                manager.stopCamera()
            } else if phase == .active {
                Task { await manager.prepareAndStartCamera(isIncognito: isIncognito) }
            }
        }
        .sheet(item: $manager.activeResult, onDismiss: {
            manager.resumeScanning()
        }) { result in
            BrowserQRResultSheet(
                result: result,
                onOpenCurrentTab: { url in
                    manager.stopCamera()
                    dismiss()
                    onOpenURLCurrentTab?(url)
                },
                onOpenNewTab: { url in
                    manager.stopCamera()
                    dismiss()
                    onOpenURLNewTab?(url)
                },
                onShare: { payload in
                    onShare?(payload)
                },
                onScanAgain: {
                    manager.resumeScanning()
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { !manager.detectedMultiResults.isEmpty },
            set: { if !$0 { manager.detectedMultiResults = [] } }
        )) {
            NavigationView {
                List(manager.detectedMultiResults) { item in
                    Button {
                        manager.selectResult(item, isIncognito: isIncognito)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.kind.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.accentColor)
                            Text(item.redactedHistoryPreview)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                        }
                    }
                }
                .navigationTitle("Multiple QR Codes")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { manager.resumeScanning() }
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingHistory) {
            BrowserQRHistoryView(
                manager: manager,
                onOpenURL: { url in
                    isShowingHistory = false
                    manager.stopCamera()
                    dismiss()
                    onOpenURLCurrentTab?(url)
                },
                onShare: { payload in
                    onShare?(payload)
                }
            )
        }
    }

    @ViewBuilder
    private var cameraOrFallbackLayer: some View {
        #if canImport(PhotosUI) && os(iOS)
@available(iOS 16.0, *)
private struct BrowserQRGalleryPickerButton: View {
    let onImageDataPicked: (Data) async -> Void
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            VStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle")
                    .font(.title3)
                Text("Gallery")
                    .font(.caption2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .cornerRadius(12)
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await onImageDataPicked(data)
                }
                selectedPhotoItem = nil
            }
        }
    }
}
#endif

#if canImport(AVFoundation) && os(iOS)
        if manager.permissionStatus == .authorized {
            BrowserQRCameraPreview(session: manager.detectionService.session)
                .ignoresSafeArea()
        } else {
            permissionStateView
        }
        #else
        permissionStateView
        #endif
    }

    private var permissionStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 52))
                .foregroundColor(.secondary)
            Text(permissionTitle)
                .font(.headline)
            Text(permissionMessage)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            #if os(iOS)
            if manager.permissionStatus == .denied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.08))
    }

    private var permissionTitle: String {
        switch manager.permissionStatus {
        case .denied, .restricted: return "Camera Access Denied"
        case .unavailable: return "Camera Unavailable"
        default: return "Camera Permission Required"
        }
    }

    private var permissionMessage: String {
        switch manager.permissionStatus {
        case .denied, .restricted:
            return "Enable camera access in iOS Settings to scan QR codes, or import an image from Photos below."
        case .unavailable:
            return "No camera is available on this device. You can still scan QR codes from saved images."
        default:
            return "Allow camera access to scan QR codes in real time."
        }
    }

    private var bottomControls: some View {
        HStack(spacing: 24) {
            if manager.isTorchSupported && manager.permissionStatus == .authorized {
                Button {
                    manager.toggleTorch()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: manager.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.title3)
                        Text(manager.isTorchOn ? "Light On" : "Flashlight")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial)
                    .cornerRadius(12)
                }
            }

            #if canImport(PhotosUI) && os(iOS)
            if #available(iOS 16.0, *) {
                BrowserQRGalleryPickerButton { data in
                    await manager.scanGalleryImageData(data, isIncognito: isIncognito)
                }
            }
            #endif
        }
    }
}

#if canImport(PhotosUI) && os(iOS)
@available(iOS 16.0, *)
private struct BrowserQRGalleryPickerButton: View {
    let onImageDataPicked: (Data) async -> Void
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
            VStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle")
                    .font(.title3)
                Text("Gallery")
                    .font(.caption2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .cornerRadius(12)
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await onImageDataPicked(data)
                }
                selectedPhotoItem = nil
            }
        }
    }
}
#endif

#if canImport(AVFoundation) && os(iOS)
private struct BrowserQRCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.previewLayer.session = session
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
#endif

public struct BrowserQRResultSheet: View {
    let result: BrowserQRParsedResult
    let onOpenCurrentTab: (URL) -> Void
    let onOpenNewTab: (URL) -> Void
    let onShare: (String) -> Void
    let onScanAgain: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isWiFiPasswordRevealed: Bool = false
    @State private var wifiJoinFeedback: String?
    @State private var copiedFeedback: String?

    public var body: some View {
        NavigationView {
            Form {
                Section("Detected Type") {
                    Text(result.kind.rawValue)
                        .font(.headline)
                    if let domain = result.displayDomain {
                        HStack {
                            Text("Destination Domain")
                            Spacer()
                            Text(domain)
                                .fontWeight(.semibold)
                                .foregroundColor(.accentColor)
                        }
                    }
                }

                contentSection

                if let copiedFeedback {
                    Section {
                        Text(copiedFeedback)
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                }

                actionsSection
            }
            .navigationTitle("QR Code Detected")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Scan Again") {
                        dismiss()
                        onScanAgain()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contentSection: some View {
        switch result.kind {
        case .unsafeRejected:
            Section("Security Warning") {
                Text(result.rejectionReason ?? "This QR code contains an unsafe URL scheme and was blocked.")
                    .foregroundColor(.red)
            }

        case .wifi:
            if let wifi = result.wifi {
                Section("Wi-Fi Network") {
                    labeledRow("Network Name", value: wifi.ssid)
                    labeledRow("Security", value: wifi.security)
                    if let pw = wifi.password, !pw.isEmpty {
                        HStack {
                            Text("Password")
                            Spacer()
                            Text(isWiFiPasswordRevealed ? pw : "••••••••")
                                .font(.system(.body, design: .monospaced))
                            Button {
                                isWiFiPasswordRevealed.toggle()
                            } label: {
                                Image(systemName: isWiFiPasswordRevealed ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    if let wifiJoinFeedback {
                        Text(wifiJoinFeedback)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

        case .contact:
            if let contact = result.contact {
                Section("Contact Details") {
                    if let name = contact.fullName { labeledRow("Name", value: name) }
                    if let phone = contact.phone { labeledRow("Phone", value: phone) }
                    if let email = contact.email { labeledRow("Email", value: email) }
                    if let org = contact.organization { labeledRow("Organization", value: org) }
                }
            }

        case .paymentPreview:
            if let payment = result.payment {
                Section("Payment Preview (Read-Only)") {
                    labeledRow("Scheme", value: payment.scheme)
                    if let payee = payment.payeeName { labeledRow("Payee", value: payee) }
                    if let addr = payment.payeeAddress { labeledRow("Address", value: addr) }
                    if let amount = payment.amount { labeledRow("Amount", value: "\(payment.currency ?? "") \(amount)") }
                }
            }

        default:
            Section("Content") {
                Text(result.rawPayload)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        Section("Actions") {
            if result.kind == .websiteURL, let url = result.url {
                Button("Open in Browser") { onOpenCurrentTab(url) }
                Button("Open in New Tab") { onOpenNewTab(url) }
            }

            if (result.kind == .email || result.kind == .phone || result.kind == .sms || result.kind == .location),
               let url = result.url {
                Button("Open in System App") {
                    #if os(iOS)
                    UIApplication.shared.open(url)
                    #endif
                }
            }

            if result.kind == .wifi, let wifi = result.wifi {
                Button("Connect to Wi-Fi") {
                    joinWiFi(wifi)
                }
                if let pw = wifi.password, !pw.isEmpty {
                    Button("Copy Password") {
                        copyText(pw, label: "Wi-Fi password copied")
                    }
                }
            }

            if result.kind != .unsafeRejected {
                Button("Copy") {
                    copyText(result.rawPayload, label: "Copied to clipboard")
                }
                Button("Share") {
                    onShare(result.rawPayload)
                }
            }
        }
    }

    private func copyText(_ text: String, label: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copiedFeedback = label
    }

    private func joinWiFi(_ wifi: BrowserQRWiFiConfig) {
        #if canImport(NetworkExtension) && os(iOS)
        let config: NEHotspotConfiguration
        if let pw = wifi.password, !pw.isEmpty, wifi.security.lowercased() != "nopass" {
            config = NEHotspotConfiguration(ssid: wifi.ssid, passphrase: pw, isWEP: wifi.security.uppercased() == "WEP")
        } else {
            config = NEHotspotConfiguration(ssid: wifi.ssid)
        }
        config.joinOnce = false
        NEHotspotConfigurationManager.shared.apply(config) { error in
            Task { @MainActor in
                wifiJoinFeedback = error == nil
                    ? "Requested iOS to join \"\(wifi.ssid)\"."
                    : (error?.localizedDescription ?? "Could not join network.")
            }
        }
        #else
        wifiJoinFeedback = "Wi-Fi joining is only supported on iOS."
        #endif
    }

    private func labeledRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

public struct BrowserQRHistoryView: View {
    @ObservedObject var manager: BrowserQRScannerManager
    let onOpenURL: (URL) -> Void
    let onShare: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""

    public var body: some View {
        let items = manager.filteredHistory(searchText: searchText)
        NavigationView {
            List {
                Section {
                    Toggle("Save Scan History", isOn: Binding(
                        get: { manager.isHistoryEnabled },
                        set: { manager.setHistoryEnabled($0) }
                    ))
                    if !manager.historyEntries.isEmpty {
                        Button("Clear Scan History", role: .destructive) {
                            manager.clearHistory()
                        }
                    }
                }

                Section("Recent Scans") {
                    if items.isEmpty {
                        Text("No scan history")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(items) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.kind.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.accentColor)
                                    Spacer()
                                    Text(entry.scannedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(entry.contentPreview)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                if let domain = entry.domain {
                                    Text(domain)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if entry.kind == .websiteURL,
                                   let raw = entry.actionablePayload,
                                   let url = URL(string: raw) {
                                    onOpenURL(url)
                                }
                            }
                            .contextMenu {
                                if let payload = entry.actionablePayload {
                                    Button("Share") { onShare(payload) }
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                manager.deleteHistoryEntry(id: items[idx].id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Recent Scans")
            .searchable(text: $searchText, prompt: "Search scan history")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
#endif
