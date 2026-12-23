#if !APP_STORE
#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Blob & MSE Media Capture

extension BrowserViewModel {
    /// Starts an explicitly requested export for a complete, readable Blob
    /// candidate. The page reads bounded Blob slices; this method never asks
    /// WebKit to materialize the complete object in native memory.
    public func exportBlobCandidate(_ candidate: BrowserMediaCandidate) {
        let effectiveMIME = candidate.mimeType?.lowercased()
        let isMediaSourceMIME = effectiveMIME == "application/x-mediasource"
        let isGenericMIME = effectiveMIME == nil || effectiveMIME?.isEmpty == true || effectiveMIME == "application/octet-stream"
        let isBinOrStreamName = candidate.suggestedFilename.lowercased().hasSuffix(".bin") || candidate.suggestedFilename.lowercased().hasPrefix("blob_stream")
        let isMediaSource = candidate.blobKind == .mediaSource ||
            candidate.kind == .mediaSource ||
            isMediaSourceMIME ||
            (isGenericMIME && isBinOrStreamName)
        guard !isMediaSource else {
            let reason = "This site uses MediaSource streaming. You must download the manifest (.m3u8 or .mpd) instead."
            blobCaptureErrorMessage = reason
            recordFailedResourceDownload(url: candidate.url, filename: candidate.suggestedFilename, reason: reason, mimeType: candidate.mimeType)
            return
        }
        guard candidate.kind == .completeBlob,
              candidate.availability == .captureCandidate || candidate.availability == .uncertain,
              let blobURL = URL(string: candidate.rawURL),
              blobURL.scheme?.lowercased() == "blob" else {
            let reason = "This browser resource is not available for bounded Blob export."
            blobCaptureErrorMessage = reason
            recordFailedResourceDownload(url: candidate.url, filename: candidate.suggestedFilename, reason: reason, mimeType: candidate.mimeType)
            BrowserDiagnosticLogger.shared.log(
                category: .blobCapture,
                message: "Blob capture rejected: resource not eligible",
                details: ["rawURL": candidate.rawURL, "kind": candidate.kind.rawValue]
            )
            return
        }

        #if canImport(WebKit)
        let ownerTabID: UUID? = {
            if let activeTabID, mediaCandidateCatalogs[activeTabID]?.candidates.contains(where: { $0.id == candidate.id }) == true {
                return activeTabID
            }
            return mediaCandidateCatalogs.first { _, catalog in
                catalog.candidates.contains(where: { $0.id == candidate.id })
            }?.key
        }()
        let tabID = ownerTabID ?? activeTabID ?? tabManager.activeTabID ?? tabManager.tabs.first?.id
        guard let resolvedTabID = tabID else {
            blobCaptureErrorMessage = "No active browser tab found for Blob export."
            BrowserDiagnosticLogger.shared.log(
                category: .blobCapture,
                message: "Blob capture rejected: no active browser tab found",
                url: blobURL
            )
            return
        }
        let session = webViewSession(for: resolvedTabID)
        #else
        blobCaptureErrorMessage = "WebKit is not supported in this environment."
        return
        #endif

        if isCapturingBlob || isCapturingMSE {
            blobCaptureErrorMessage = "Another browser capture is already in progress."
            #if canImport(WebKit)
            BrowserDiagnosticLogger.shared.log(
                category: .blobCapture,
                message: "Blob capture rejected: another capture already in progress",
                url: blobURL,
                tabID: resolvedTabID
            )
            #endif
            return
        }

        let captureID = "blob-" + UUID().uuidString.lowercased()
        activeBlobCaptureID = captureID
        #if canImport(WebKit)
        activeBlobCaptureTabID = resolvedTabID
        #endif
        activeBlobCaptureOriginalURL = blobURL
        activeBlobCaptureMIMEType = candidate.mimeType
        activeBlobCaptureSuggestedFilename = candidate.suggestedFilename
        blobCaptureSnapshot = nil
        blobCaptureErrorMessage = nil
        isCapturingBlob = true
        scheduleBlobCaptureTimeout(for: captureID, tabID: resolvedTabID)

        #if canImport(WebKit)
        BrowserDiagnosticLogger.shared.log(
            category: .blobCapture,
            message: "Blob capture initialization started",
            url: blobURL,
            tabID: resolvedTabID,
            details: [
                "transferID": captureID,
                "candidateID": candidate.id,
                "suggestedFilename": candidate.suggestedFilename
            ]
        )

        let cleanDocID = candidate.documentID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let documentID = (cleanDocID?.isEmpty == false) ? cleanDocID : nil
        let service = session.blobCaptureService
        let webView = session.webView
        Task { @MainActor [weak self] in
            await service.authorize(
                transferID: captureID,
                tabID: resolvedTabID.uuidString,
                documentID: documentID,
                candidateID: candidate.id,
                suggestedFilename: candidate.suggestedFilename
            )
            BrowserDiagnosticLogger.shared.log(
                category: .blobCapture,
                message: "Native service accepted authorization",
                url: blobURL,
                tabID: resolvedTabID,
                details: ["transferID": captureID]
            )
            guard let self,
                  self.activeBlobCaptureID == captureID,
                  self.activeBlobCaptureTabID == resolvedTabID else {
                await service.cancel(captureID: captureID)
                BrowserDiagnosticLogger.shared.log(
                    category: .blobCapture,
                    message: "Blob capture aborted before JavaScript evaluation (tab changed or cancelled)",
                    url: blobURL,
                    tabID: resolvedTabID,
                    details: ["transferID": captureID]
                )
                return
            }
            do {
                BrowserDiagnosticLogger.shared.log(
                    category: .blobCapture,
                    message: "Invoking JavaScript blob capture bridge",
                    url: blobURL,
                    tabID: resolvedTabID,
                    details: ["transferID": captureID]
                )
                _ = try await webView.evaluateJavaScript(
                    BlobCaptureBridge.startCommand(
                        blobURL: blobURL,
                        transferID: captureID,
                        documentID: documentID,
                        tabID: resolvedTabID.uuidString,
                        candidateID: candidate.id
                    )
                )
                BrowserDiagnosticLogger.shared.log(
                    category: .blobCapture,
                    message: "JavaScript blob capture bridge invoked successfully",
                    url: blobURL,
                    tabID: resolvedTabID,
                    details: ["transferID": captureID]
                )
            } catch {
                BrowserDiagnosticLogger.shared.log(
                    category: .blobCapture,
                    message: "JavaScript blob capture bridge invocation failed",
                    url: blobURL,
                    tabID: resolvedTabID,
                    details: ["transferID": captureID, "error": error.localizedDescription]
                )
                await service.cancel(captureID: captureID)
                self.blobCaptureErrorMessage = "The browser Blob capture could not start: \(error.localizedDescription)"
                self.clearActiveBlobCaptureState()
            }
        }
        #endif
    }

    func clearActiveBlobCaptureState() {
        blobCaptureTimeoutTask?.cancel()
        blobCaptureTimeoutTask = nil
        activeBlobCaptureID = nil
        activeBlobCaptureTabID = nil
        activeBlobCaptureOriginalURL = nil
        activeBlobCaptureMIMEType = nil
        activeBlobCaptureSuggestedFilename = nil
        blobCaptureSnapshot = nil
        isCapturingBlob = false
    }

    func scheduleBlobCaptureTimeout(for captureID: String, tabID: UUID, timeoutSeconds: TimeInterval = 15) {
        blobCaptureTimeoutTask?.cancel()
        blobCaptureTimeoutTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(1.0, timeoutSeconds) * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: nanos) } catch { /* Task cancelled */ }
            guard !Task.isCancelled,
                  let self,
                  self.isCapturingBlob,
                  self.activeBlobCaptureID == captureID else { return }
            #if canImport(WebKit)
            if let session = self.tabSessions[tabID] {
                do {
                    _ = try await session.webView.evaluateJavaScript(
                    BlobCaptureBridge.cancelCommand(transferID: captureID)
                )
                } catch is CancellationError {
                } catch {
                    PipelineLogger.shared.log("[BrowserViewModel.swift] \(error.localizedDescription)")
                }
                let service = session.blobCaptureService
                await service.cancel(captureID: captureID)
            }
            #endif
            self.clearActiveBlobCaptureState()
            self.blobCaptureErrorMessage = "Blob export timed out. This site may use a streaming buffer or revoked Blob URL that cannot be exported directly."
        }
    }

    /// Cancels the active page reader and removes the native partial file.
    public func cancelBlobCapture(for tabID: UUID? = nil) {
        guard let captureID = activeBlobCaptureID else { return }
        if let tabID, activeBlobCaptureTabID != tabID { return }
        let targetTabID = activeBlobCaptureTabID
        if let targetTabID, let session = tabSessions[targetTabID] {
            _ = tryLogged({ try session.webView.evaluateJavaScript(
                BlobCaptureBridge.cancelCommand(transferID: captureID)
            ) })
            let service = session.blobCaptureService
            Task { await service.cancel(captureID: captureID) }
        }
        clearActiveBlobCaptureState()
    }

    /// Handles unexpected WebContent process termination (crash or memory pressure) for blob captures.
    /// Preserves the partial staging file for recovery instead of discarding it, and records diagnostics.
    public func handleBlobProcessTermination(for tabID: UUID) {
        if let session = tabSessions[tabID] {
            let service = session.blobCaptureService
            let tabString = tabID.uuidString
            Task {
                _ = await service.handleWebContentProcessTermination(tabID: tabString)
            }
        }
        if activeBlobCaptureTabID == tabID {
            clearActiveBlobCaptureState()
            blobCaptureErrorMessage = "The webpage process was terminated by iOS (likely memory pressure). Partial download preserved for recovery."
        }
    }

    /// Handles unexpected WebContent process termination (crash or memory pressure) for MSE captures.
    /// Preserves partial staging track segments for recovery and persists recovery metadata.
    public func handleMSEProcessTermination(for tabID: UUID) {
        if let session = tabSessions[tabID] {
            let service = session.mseCaptureService
            let captureID = activeMSECaptureID
            Task {
                _ = await service.handleWebContentProcessTermination(captureID: captureID)
            }
        }
        if activeMSECaptureTabID == tabID {
            activeMSECaptureID = nil
            activeMSECaptureTabID = nil
            activeMSECaptureSuggestedFilename = nil
            isCapturingMSE = false
            mseCaptureErrorMessage = "The webpage process was terminated by iOS (likely memory pressure). Partial MSE capture preserved for recovery."
        }
    }

    /// Finalizes a preserved interrupted MSE capture from its on-disk staging segments
    /// and imports the reconstructed file into the download manager.
    public func finalizeInterruptedMSECapture(
        captureID: String,
        tabID: UUID,
        suggestedFilename: String = "recovered_video.mp4"
    ) async -> Bool {
        guard let session = tabSessions[tabID] else { return false }
        do {
            let snapshot = try await session.mseCaptureService.finalizeInterruptedCapture(captureID: captureID)
            guard let outputURL = snapshot.reconstructedURL else { return false }
            let finalFilename = outputURL.lastPathComponent.isEmpty ? suggestedFilename : outputURL.lastPathComponent
            let pageURL = tabManager.tab(withID: tabID)?.url ?? currentURL
            try await downloadDelegate?.importCompletedBrowserFile(
                fileURL: outputURL,
                filename: finalFilename,
                expectedSize: snapshot.bytesCaptured > 0 ? snapshot.bytesCaptured : nil,
                originalURL: pageURL,
                mimeType: "video/mp4"
            )
            mseCaptureErrorMessage = nil
            return true
        } catch {
            mseCaptureErrorMessage = error.localizedDescription
            return false
        }
    }

    /// Discards a preserved interrupted MSE capture and cleans up its staging files.
    public func discardInterruptedMSECapture(captureID: String, tabID: UUID) {
        guard let session = tabSessions[tabID] else { return }
        Task {
            await session.mseCaptureService.discardInterruptedCapture(captureID: captureID)
        }
        mseCaptureErrorMessage = nil
    }

    func handleBlobCaptureAcknowledgement(
        _ acknowledgement: BlobCaptureAck,
        tabID: UUID
    ) {
        guard acknowledgement.transferID == activeBlobCaptureID,
              activeBlobCaptureTabID == tabID else { return }

        if let snapshot = acknowledgement.snapshot {
            blobCaptureSnapshot = snapshot
            if !snapshot.isComplete {
                scheduleBlobCaptureTimeout(for: acknowledgement.transferID, tabID: tabID)
            }
        }
        guard acknowledgement.accepted else {
            let reason = acknowledgement.error?.localizedDescription ??
                "The browser Blob could not be exported."
            blobCaptureErrorMessage = reason
            if let origURL = activeBlobCaptureOriginalURL {
                recordFailedResourceDownload(url: origURL, filename: activeBlobCaptureSuggestedFilename ?? "blob_export.bin", reason: reason, mimeType: activeBlobCaptureMIMEType)
            }
            clearActiveBlobCaptureState()
            return
        }
        if acknowledgement.snapshot?.isComplete == true {
            blobCaptureTimeoutTask?.cancel()
            blobCaptureTimeoutTask = nil
            guard let snapshot = acknowledgement.snapshot,
                  snapshot.bytesWritten > 0,
                  let finalURL = snapshot.finalURL else {
                let reason = "The Blob capture failed: 0 bytes received or no finalized output produced."
                blobCaptureErrorMessage = reason
                if let origURL = activeBlobCaptureOriginalURL {
                    recordFailedResourceDownload(url: origURL, filename: activeBlobCaptureSuggestedFilename ?? "blob_export.bin", reason: reason, mimeType: activeBlobCaptureMIMEType)
                }
                clearActiveBlobCaptureState()
                return
            }
            let candidateFilename = self.activeBlobCaptureSuggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
            let filename: String
            if let candidateFilename, !candidateFilename.isEmpty {
                filename = candidateFilename
            } else {
                filename = URL(fileURLWithPath: finalURL.path).lastPathComponent
            }
            guard !filename.isEmpty else {
                blobCaptureErrorMessage = "The Blob was captured but no finalized output filename was produced."
                clearActiveBlobCaptureState()
                return
            }
            let expectedSize = snapshot.expectedSize
            let originalURL = self.activeBlobCaptureOriginalURL
            let mimeType = self.activeBlobCaptureMIMEType
            Task { @MainActor [weak self] in
                do {
                    guard let self,
                          let downloadDelegate = self.downloadDelegate else {
                        throw BrowserDownloadDelegateError.completedFileImportUnavailable
                    }
                    try await downloadDelegate.importCompletedBrowserFile(
                        fileURL: finalURL,
                        filename: filename,
                        expectedSize: expectedSize,
                        originalURL: originalURL,
                        mimeType: mimeType
                    )
                    self.clearActiveBlobCaptureState()
                    self.downloadSuccessNotification = "Blob download completed: \(filename)"
                    self.onDownloadInitiated?()
                } catch {
                    guard let self else { return }
                    self.blobCaptureErrorMessage = error.localizedDescription
                    if let origURL = originalURL {
                        self.recordFailedResourceDownload(url: origURL, filename: filename, reason: error.localizedDescription, mimeType: mimeType)
                    }
                    self.clearActiveBlobCaptureState()
                }
            }
        }
    }

    /// Starts an explicit MSE capture for a supported MediaSource candidate.
    /// Observation remains metadata-only until this method runs.
    public func startMSECapture(_ candidate: BrowserMediaCandidate) {
        let ownerTabID: UUID? = {
            if let activeTabID, mediaCandidateCatalogs[activeTabID]?.candidates.contains(where: { $0.id == candidate.id }) == true {
                return activeTabID
            }
            return mediaCandidateCatalogs.first { _, catalog in
                catalog.candidates.contains(where: { $0.id == candidate.id })
            }?.key
        }()
        let tabID = ownerTabID ?? activeTabID ?? tabManager.activeTabID ?? tabManager.tabs.first?.id
        guard candidate.kind == .mediaSource,
              candidate.availability == .captureCandidate || candidate.availability == .uncertain,
              candidate.rawURL.lowercased().hasPrefix("blob:"),
              let resolvedTabID = tabID else {
            let reason = "This MediaSource session is not available for bounded capture."
            mseCaptureErrorMessage = reason
            recordFailedResourceDownload(url: candidate.url, filename: candidate.suggestedFilename, reason: reason, mimeType: candidate.mimeType)
            return
        }

        let support = BrowserMSECaptureSupportClassifier.evaluate(mimeType: candidate.mimeType)
        guard support.isCapturable else {
            mseCaptureErrorMessage = support.reason
            recordFailedResourceDownload(url: candidate.url, filename: candidate.suggestedFilename, reason: support.reason, mimeType: candidate.mimeType)
            return
        }

        if isCapturingBlob || isCapturingMSE {
            mseCaptureErrorMessage = "Another browser capture is already in progress."
            return
        }

        let captureID = "mse-" + UUID().uuidString.lowercased()
        activeMSECaptureID = captureID
        activeMSECaptureTabID = resolvedTabID
        activeMSECaptureSuggestedFilename = candidate.suggestedFilename.isEmpty ? nil : candidate.suggestedFilename
        mseCaptureSnapshot = nil
        mseCaptureErrorMessage = nil
        isCapturingMSE = true

        let session = webViewSession(for: resolvedTabID)
        let documentID = candidate.documentID
        let service = session.mseCaptureService
        let webView = session.webView
        let mediaSourceURL = candidate.rawURL
        Task { @MainActor [weak self] in
            await service.register(captureID: captureID, documentID: documentID)
            guard let self,
                  self.activeMSECaptureID == captureID,
                  self.activeMSECaptureTabID == resolvedTabID else {
                await service.cancel(captureID: captureID)
                return
            }
            do {
                _ = try await webView.evaluateJavaScript(
                    BrowserMSECaptureBridge.startCommand(
                        mediaSourceURL: mediaSourceURL,
                        captureID: captureID,
                        documentID: documentID
                    )
                )
            } catch {
                await service.cancel(captureID: captureID)
                self.mseCaptureErrorMessage = "The MediaSource capture could not start: \(error.localizedDescription)"
                self.isCapturingMSE = false
                self.activeMSECaptureID = nil
                self.activeMSECaptureTabID = nil
                self.activeMSECaptureSuggestedFilename = nil
            }
        }
    }

    /// Stops capture and attempts reconstruction. Success requires validated output.
    public func stopMSECapture() {
        guard let captureID = activeMSECaptureID,
              let tabID = activeMSECaptureTabID,
              let session = tabSessions[tabID] else { return }
        _ = tryLogged({ try session.webView.evaluateJavaScript(
            BrowserMSECaptureBridge.stopCommand(captureID: captureID)
        ) })
    }

    public func cancelMSECapture(for tabID: UUID? = nil) {
        guard let captureID = activeMSECaptureID else { return }
        if let tabID, activeMSECaptureTabID != tabID { return }
        let targetTabID = activeMSECaptureTabID
        if let targetTabID, let session = tabSessions[targetTabID] {
            _ = tryLogged({ try session.webView.evaluateJavaScript(
                BrowserMSECaptureBridge.cancelCommand(captureID: captureID)
            ) })
            let service = session.mseCaptureService
            Task { await service.cancel(captureID: captureID) }
        }
        activeMSECaptureID = nil
        activeMSECaptureTabID = nil
        activeMSECaptureSuggestedFilename = nil
        isCapturingMSE = false
    }

    func handleMSECaptureAcknowledgement(
        _ acknowledgement: BrowserMSECaptureAck,
        tabID: UUID
    ) {
        guard acknowledgement.captureID == activeMSECaptureID,
              activeMSECaptureTabID == tabID else { return }

        if let snapshot = acknowledgement.snapshot {
            mseCaptureSnapshot = snapshot
        }
        guard acknowledgement.accepted else {
            mseCaptureErrorMessage = acknowledgement.error?.localizedDescription ??
                "The MediaSource session could not be captured."
            isCapturingMSE = false
            activeMSECaptureID = nil
            activeMSECaptureTabID = nil
            activeMSECaptureSuggestedFilename = nil
            return
        }
        if let snapshot = acknowledgement.snapshot, snapshot.isSuccessfullyReconstructed {
            let outputURL = snapshot.reconstructedURL
            let capturedBytes = snapshot.bytesCaptured
            let defaultFilename = outputURL?.lastPathComponent ?? "mse-capture.mp4"
            let candidateFilename = self.activeMSECaptureSuggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
            let filename: String = {
                if let candidateFilename, !candidateFilename.isEmpty {
                    return candidateFilename.hasSuffix(".mp4") ? candidateFilename : candidateFilename + ".mp4"
                }
                return defaultFilename
            }()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let outputURL {
                    do {
                        try await self.downloadDelegate?.importCompletedBrowserFile(
                        fileURL: outputURL,
                        filename: filename,
                        expectedSize: capturedBytes > 0 ? capturedBytes : nil,
                        originalURL: nil,
                        mimeType: "video/mp4"
                    )
                    } catch is CancellationError {
                    } catch {
                        PipelineLogger.shared.log("[BrowserViewModel.swift] \(error.localizedDescription)")
                    }
                }
                self.isCapturingMSE = false
                self.activeMSECaptureID = nil
                self.activeMSECaptureTabID = nil
                self.activeMSECaptureSuggestedFilename = nil
                self.downloadSuccessNotification = "MSE capture completed: \(filename)"
                self.onDownloadInitiated?()
            }
        } else if acknowledgement.snapshot?.lifecycle == .cancelled {
            isCapturingMSE = false
            activeMSECaptureID = nil
            activeMSECaptureTabID = nil
            activeMSECaptureSuggestedFilename = nil
        }
    }

}
#endif
#endif
