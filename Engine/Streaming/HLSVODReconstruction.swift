import Foundation

public enum HLSVODReconstructionFormat: String, Sendable, Equatable {
    case mpegTS
    case fragmentedMP4

    public var mediaAssemblyContainer: MediaAssemblyContainer {
        switch self {
        case .mpegTS: return .mpegTS
        case .fragmentedMP4: return .fragmentedMP4
        }
    }

    public var fileExtension: String {
        switch self {
        case .mpegTS: return "ts"
        case .fragmentedMP4: return "mp4"
        }
    }
}

/// A completed local file paired with the exact planned resource it represents.
/// Remote URLs and request credentials are not stored in this assembly boundary.
public struct HLSCompletedResource: Sendable, Equatable {
    public let resource: HLSPlannedResource
    public let fileURL: URL

    public init(resource: HLSPlannedResource, fileURL: URL) {
        self.resource = resource
        self.fileURL = fileURL
    }
}

public enum HLSVODReconstructionError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedEncryption
    case decryptionFailed(HLSSegmentDecryptionError)
    case resourceCountMismatch
    case resourceOrderMismatch
    case invalidResourceFile
    case invalidResourceSize
    case unsupportedTrackLayout
    case assemblyFailed(MediaAssemblyError)

    public var errorDescription: String? {
        switch self {
        case .unsupportedEncryption:
            return "This HLS VOD uses encryption that the clear-media reconstruction path does not support."
        case .decryptionFailed(let error):
            return "HLS segment decryption failed: \(error.localizedDescription)"
        case .resourceCountMismatch:
            return "The completed HLS resources do not match the planned resource set."
        case .resourceOrderMismatch:
            return "The completed HLS resources are out of order or belong to another plan."
        case .invalidResourceFile:
            return "A completed HLS resource is not a readable local file."
        case .invalidResourceSize:
            return "A completed HLS resource has an unexpected byte count."
        case .unsupportedTrackLayout:
            return "This HLS VOD layout requires separate-track muxing that is not supported yet."
        case .assemblyFailed(let error):
            return error.localizedDescription
        }
    }
}

public struct HLSVODReconstructionPlan: Sendable, Equatable {
    public let format: HLSVODReconstructionFormat
    public let assemblyRequest: MediaAssemblyRequest

    public init(format: HLSVODReconstructionFormat, assemblyRequest: MediaAssemblyRequest) {
        self.format = format
        self.assemblyRequest = assemblyRequest
    }
}

/// Converts one finite, clear HLS media plan and its completed files into a
/// container-aware assembly request. It performs no network work.
public enum HLSVODReconstructionPlanner {
    public static func makePlan(
        from transferPlan: HLSVODTransferPlan,
        completedResources: [HLSCompletedResource],
        destinationURL: URL,
        temporaryDirectoryURL: URL? = nil
    ) throws -> HLSVODReconstructionPlan {
        let expectedResources = transferPlan.allResources
        guard completedResources.count == expectedResources.count else {
            throw HLSVODReconstructionError.resourceCountMismatch
        }

        for (index, completed) in completedResources.enumerated() {
            guard completed.resource == expectedResources[index] else {
                PipelineLogger.shared.log("[HLS Reconstruction] Resource order mismatch at index \(index)")
                throw HLSVODReconstructionError.resourceOrderMismatch
            }
            guard completed.fileURL.isFileURL,
                  FileManager.default.fileExists(atPath: completed.fileURL.path) else {
                PipelineLogger.shared.log("[HLS Reconstruction] Missing or unreadable segment file at index \(index): \(completed.fileURL.path)")
                throw HLSVODReconstructionError.invalidResourceFile
            }
            guard let size = FileManager.default.fileSize(atPath: completed.fileURL.path),
                  size > 0 else {
                PipelineLogger.shared.log("[HLS Reconstruction] Zero byte segment file at index \(index): \(completed.fileURL.path)")
                throw HLSVODReconstructionError.invalidResourceFile
            }
            if let byteRange = completed.resource.byteRange, size != byteRange.length {
                PipelineLogger.shared.log("[HLS Reconstruction] Byte count mismatch at index \(index): actual \(size), expected \(byteRange.length)")
                throw HLSVODReconstructionError.invalidResourceSize
            }
            if let encryption = completed.resource.encryption,
               encryption != .clear {
                throw HLSVODReconstructionError.unsupportedEncryption
            }
            if completed.resource.kind == .encryptionKey {
                throw HLSVODReconstructionError.unsupportedEncryption
            }
        }

        let videoCompleted = Array(completedResources.prefix(transferPlan.resources.count))
        let audioCompleted = transferPlan.audioPlan.map { Array(completedResources.suffix($0.count)) } ?? []

        let videoInit = videoCompleted.filter { $0.resource.kind == .initializationMap }
        let audioInit = audioCompleted.filter { $0.resource.kind == .initializationMap }
        let format: HLSVODReconstructionFormat = (videoInit.isEmpty && audioInit.isEmpty) ? .mpegTS : .fragmentedMP4
        let videoMedia = videoCompleted.filter { $0.resource.kind == .mediaSegment }
        guard !videoMedia.isEmpty else { throw HLSVODReconstructionError.resourceCountMismatch }

        let videoInitSegment = videoInit.first.map {
            MediaAssemblySegment(
                fileURL: $0.fileURL,
                role: .initialization,
                order: 0,
                expectedByteCount: $0.resource.byteRange?.length,
                actualByteCount: fileSize($0.fileURL)
            )
        }
        let videoMediaSegments = videoMedia.enumerated().map { index, completed in
            MediaAssemblySegment(
                fileURL: completed.fileURL,
                role: .media,
                order: index,
                expectedByteCount: completed.resource.byteRange?.length,
                actualByteCount: fileSize(completed.fileURL)
            )
        }
        let videoTrack = MediaAssemblyTrack(
            kind: .video,
            container: format.mediaAssemblyContainer,
            initializationSegment: videoInitSegment,
            mediaSegments: videoMediaSegments
        )

        var tracks = [videoTrack]

        if !audioCompleted.isEmpty {
            let audioMedia = audioCompleted.filter { $0.resource.kind == .mediaSegment }
            guard !audioMedia.isEmpty else { throw HLSVODReconstructionError.resourceCountMismatch }

            let audioInitSegment = audioInit.first.map {
                MediaAssemblySegment(
                    fileURL: $0.fileURL,
                    role: .initialization,
                    order: 0,
                    expectedByteCount: $0.resource.byteRange?.length,
                    actualByteCount: fileSize($0.fileURL)
                )
            }
            let audioMediaSegments = audioMedia.enumerated().map { index, completed in
                MediaAssemblySegment(
                    fileURL: completed.fileURL,
                    role: .media,
                    order: index,
                    expectedByteCount: completed.resource.byteRange?.length,
                    actualByteCount: fileSize(completed.fileURL)
                )
            }
            let audioTrack = MediaAssemblyTrack(
                kind: .audio,
                container: format.mediaAssemblyContainer,
                initializationSegment: audioInitSegment,
                mediaSegments: audioMediaSegments
            )
            tracks.append(audioTrack)
        }

        let request = MediaAssemblyRequest(
            container: format.mediaAssemblyContainer,
            tracks: tracks,
            destinationURL: destinationURL,
            temporaryDirectoryURL: temporaryDirectoryURL
        )
        return HLSVODReconstructionPlan(format: format, assemblyRequest: request)
    }

    public static func suggestedFilename(for transferPlan: HLSVODTransferPlan) -> String {
        let raw = transferPlan.manifestURL.deletingPathExtension().lastPathComponent
        let stem = raw.isEmpty ? "hls-vod" : raw
        let safe = stem.map { character in
            character.isLetter || character.isNumber || character == "-" || character == "_" ? character : "_"
        }
        return "\(String(safe)).mp4"
    }

    private static func fileSize(_ url: URL) -> Int64? {
        FileManager.default.fileSize(atPath: url.path)
    }
}

public enum HLSVODReconstructor {
    public static func assemble(
        transferPlan: HLSVODTransferPlan,
        completedResources: [HLSCompletedResource],
        destinationURL: URL,
        temporaryDirectoryURL: URL? = nil,
        remuxTSToMP4: Bool = true
    ) async throws -> MediaAssemblyOutput {
        let allPlanned = transferPlan.allResources
        let hasEncryption = allPlanned.contains {
            $0.kind == .encryptionKey || ($0.encryption != nil && $0.encryption != .clear)
        }

        let effectiveDestination: URL
        #if canImport(AVFoundation)
        if destinationURL.pathExtension.lowercased() == "ts" && remuxTSToMP4 {
            effectiveDestination = destinationURL.deletingPathExtension().appendingPathExtension("mp4")
        } else {
            effectiveDestination = destinationURL
        }
        #else
        effectiveDestination = destinationURL
        #endif

        let effectiveTempDir = temporaryDirectoryURL ?? effectiveDestination.deletingLastPathComponent().appendingPathComponent(
            ".media-assembly",
            isDirectory: true
        )
        do {
            try DownloadManagerViewModel.ensureDirectoryExistsAndWritable(effectiveTempDir)
        } catch {
            PipelineLogger.shared.log("[HLS Reconstruction] Failed to create assembly temp directory at \(effectiveTempDir.path): \(error.localizedDescription)")
            throw HLSVODReconstructionError.assemblyFailed(MediaAssemblyError.fileOperationFailed)
        }

        let resolvedPlan: HLSVODTransferPlan
        let resolvedCompleted: [HLSCompletedResource]

        var decryptedFilesToCleanUp: [URL] = []
        defer {
            for fileURL in decryptedFilesToCleanUp {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    PipelineLogger.shared.log("[HLSVODReconstruction] Failed to remove clean up file \(fileURL.path): \(error)")
                }
            }
        }

        if hasEncryption {
            var keyMap: [URL: Data] = [:]
            for completed in completedResources where completed.resource.kind == .encryptionKey {
                let keyData: Data
                do {
                    keyData = try Data(contentsOf: completed.fileURL, options: .mappedIfSafe)
                } catch {
                    throw HLSVODReconstructionError.decryptionFailed(.missingKeyData(completed.resource.url))
                }
                guard keyData.count == 16 else {
                    throw HLSVODReconstructionError.decryptionFailed(.missingKeyData(completed.resource.url))
                }
                keyMap[completed.resource.url] = keyData
            }

            var videoClearResources: [HLSPlannedResource] = []
            var videoClearFiles: [URL] = []
            var audioClearResources: [HLSPlannedResource] = []
            var audioClearFiles: [URL] = []
            var sampleAESKeyData: Data? = nil

            for (index, completed) in completedResources.enumerated() {
                let isVideo = index < transferPlan.resources.count
                switch completed.resource.kind {
                case .encryptionKey:
                    continue
                case .initializationMap:
                    let clearRes = HLSPlannedResource(
                        order: isVideo ? videoClearResources.count : audioClearResources.count,
                        kind: completed.resource.kind,
                        url: completed.resource.url,
                        byteRange: completed.resource.byteRange,
                        sequenceNumber: completed.resource.sequenceNumber,
                        duration: completed.resource.duration,
                        encryption: .clear
                    )
                    if isVideo {
                        videoClearResources.append(clearRes)
                        videoClearFiles.append(completed.fileURL)
                    } else {
                        audioClearResources.append(clearRes)
                        audioClearFiles.append(completed.fileURL)
                    }
                case .mediaSegment:
                    let fileURLToUse: URL
                    if case let .aes128(keyURL, explicitIV) = completed.resource.encryption {
                        guard let keyData = keyMap[keyURL] else {
                            throw HLSVODReconstructionError.decryptionFailed(.missingKeyData(keyURL))
                        }
                        let ivData: Data
                        if let explicitIV = explicitIV, let parsed = HLSSegmentDecryptor.parseIV(explicitIV) {
                            ivData = parsed
                        } else {
                            ivData = HLSSegmentDecryptor.ivForSequenceNumber(completed.resource.sequenceNumber ?? 0)
                        }
                        let ext = completed.fileURL.pathExtension.isEmpty ? "ts" : completed.fileURL.pathExtension
                        let decryptedURL = effectiveTempDir.appendingPathComponent("decrypted_seg_\(index).\(ext)")
                        do {
                            try HLSSegmentDecryptor.decryptFile(at: completed.fileURL, to: decryptedURL, key: keyData, iv: ivData)
                            decryptedFilesToCleanUp.append(decryptedURL)
                        } catch let decErr as HLSSegmentDecryptionError {
                            throw HLSVODReconstructionError.decryptionFailed(decErr)
                        } catch {
                            throw HLSVODReconstructionError.decryptionFailed(.fileWriteError(decryptedURL.path))
                        }
                        fileURLToUse = decryptedURL
                    } else if case let .sampleAES(keyURL, _) = completed.resource.encryption {
                        if let keyData = keyMap[keyURL] {
                            sampleAESKeyData = keyData
                        }
                        fileURLToUse = completed.fileURL
                    } else {
                        fileURLToUse = completed.fileURL
                    }
                    let clearRes = HLSPlannedResource(
                        order: isVideo ? videoClearResources.count : audioClearResources.count,
                        kind: .mediaSegment,
                        url: completed.resource.url,
                        byteRange: nil,
                        sequenceNumber: completed.resource.sequenceNumber,
                        duration: completed.resource.duration,
                        encryption: .clear
                    )
                    if isVideo {
                        videoClearResources.append(clearRes)
                        videoClearFiles.append(fileURLToUse)
                    } else {
                        audioClearResources.append(clearRes)
                        audioClearFiles.append(fileURLToUse)
                    }
                }
            }

            resolvedPlan = HLSVODTransferPlan(
                manifestURL: transferPlan.manifestURL,
                resources: videoClearResources,
                browserRequestContext: transferPlan.browserRequestContext,
                estimatedTransferBytes: transferPlan.estimatedTransferBytes,
                audioPlan: audioClearResources.isEmpty ? nil : audioClearResources,
                subtitleURL: transferPlan.subtitleURL
            )
            let allClearFiles = videoClearFiles + audioClearFiles
            let allClearResources = resolvedPlan.allResources
            guard allClearFiles.count == allClearResources.count else {
                throw HLSVODReconstructionError.resourceCountMismatch
            }
            resolvedCompleted = zip(allClearResources, allClearFiles).map {
                HLSCompletedResource(resource: $0.0, fileURL: $0.1)
            }

            if let keyData = sampleAESKeyData {
                let tempKeyURL = effectiveTempDir.appendingPathComponent("key.bin")
                do {
                    try keyData.write(to: tempKeyURL)
                } catch {
                    PipelineLogger.shared.log("[HLSVODReconstruction] Failed to write tempKeyURL: \(error)")
                }
                let destParentKeyURL = effectiveDestination.deletingLastPathComponent().appendingPathComponent("key.bin")
                do {
                    try keyData.write(to: destParentKeyURL)
                } catch {
                    PipelineLogger.shared.log("[HLSVODReconstruction] Failed to write destParentKeyURL: \(error)")
                }
                decryptedFilesToCleanUp.append(tempKeyURL)
            }
        } else {
            resolvedPlan = transferPlan
            resolvedCompleted = completedResources
        }

        let reconstructionPlan = try HLSVODReconstructionPlanner.makePlan(
            from: resolvedPlan,
            completedResources: resolvedCompleted,
            destinationURL: effectiveDestination,
            temporaryDirectoryURL: effectiveTempDir
        )
        do {
            let output = try await MediaAssembler.assemble(reconstructionPlan.assemblyRequest)
            return output
        } catch let error as MediaAssemblyError {
            throw HLSVODReconstructionError.assemblyFailed(error)
        }
    }
}
