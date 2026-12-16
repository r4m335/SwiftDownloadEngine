import Foundation
#if canImport(AVFoundation) && canImport(Vision) && os(iOS)
import AVFoundation
import Vision
import UIKit

public enum BrowserQRCameraPermission: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unavailable
}

public final class BrowserQRDetectionService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.swiftdownloadengine.qr.capture")
    private var videoOutput: AVCaptureVideoDataOutput?
    private var captureDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isPaused = false
    private var lastPayload: String?
    private var lastDetectionDate: Date = .distantPast
    private var lastFrameProcessedAt: Date = .distantPast

    public var onDetectPayloads: (([String]) -> Void)?
    public var onTorchAvailabilityChanged: ((Bool) -> Void)?

    public static func currentPermission() -> BrowserQRCameraPermission {
        guard AVCaptureDevice.default(for: .video) != nil else {
            return .unavailable
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    public static func requestPermission() async -> BrowserQRCameraPermission {
        let current = currentPermission()
        guard current == .notDetermined else { return current }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        return granted ? .authorized : .denied
    }

    public func start() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            self.isPaused = false
            if self.isConfigured && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.setTorchLocked(false)
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    public func pause() {
        sessionQueue.async { [weak self] in
            self?.isPaused = true
        }
    }

    public func resume() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isPaused = false
            self.lastPayload = nil
            if self.isConfigured && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    public func setTorch(_ enabled: Bool) -> Bool {
        var result = false
        sessionQueue.sync {
            result = self.setTorchLocked(enabled)
        }
        return result
    }

    @discardableResult
    private func setTorchLocked(_ enabled: Bool) -> Bool {
        guard let device = captureDevice, device.hasTorch, device.isTorchAvailable else {
            return false
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
            return enabled
        } catch {
            return false
        }
    }

    private func configureIfNeeded() {
        guard !isConfigured else { return }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video) else {
            DispatchQueue.main.async { [weak self] in
                self?.onTorchAvailabilityChanged?(false)
            }
            return
        }

        captureDevice = device
        let torchAvailable = device.hasTorch
        DispatchQueue.main.async { [weak self] in
            self?.onTorchAvailabilityChanged?(torchAvailable)
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: sessionQueue)
            if session.canAddOutput(output) {
                session.addOutput(output)
            }
            videoOutput = output
            isConfigured = true
        } catch {
            isConfigured = false
        }
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard !isPaused else { return }
        let now = Date()
        // Throttle Vision barcode inference to ~10 Hz to keep CPU/battery low
        guard now.timeIntervalSince(lastFrameProcessedAt) >= 0.1 else { return }
        lastFrameProcessedAt = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        do {
            try handler.perform([request])
            let payloads = (request.results ?? [])
                .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            guard !payloads.isEmpty else { return }

            // Avoid duplicate rapid detections of the same QR payload
            if payloads.count == 1,
               payloads[0] == lastPayload,
               now.timeIntervalSince(lastDetectionDate) < 2.0 {
                return
            }

            lastPayload = payloads.first
            lastDetectionDate = now
            isPaused = true

            DispatchQueue.main.async { [weak self] in
                self?.onDetectPayloads?(payloads)
            }
        } catch {
            // Ignore transient frame decode errors
        }
    }
}

public enum BrowserQRGalleryScanner {
    public static func scanImageData(_ data: Data) async throws -> [String] {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else {
            return []
        }
        return try await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            var seen = Set<String>()
            return (request.results ?? [])
                .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }.value
    }
}
#else
public enum BrowserQRCameraPermission: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unavailable
}

public enum BrowserQRGalleryScanner {
    public static func scanImageData(_ data: Data) async throws -> [String] {
        _ = data
        return []
    }
}
#endif
