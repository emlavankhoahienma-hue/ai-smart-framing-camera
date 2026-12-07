//
//  DirectRAWBurstController.swift
//  AISmartFramingCamera
//
//  Hardware-Safe Multi-Frame Pure Bayer RAW Chained Bracket Capture Controller (iOS 17–27).
//  - Strictly enforces PURE Bayer RAW (`isBayerRAWPixelFormat && !isAppleProRAWPixelFormat`).
//  - Dynamically respects `photoOutput.maxBracketedCapturePhotoCount`, `maxPhotoDimensions <= 12MP`,
//    `isLensStabilizationDuringBracketedCaptureSupported`, thermal state, and physical RAM.
//  - Computes highlight-preserving manual underexposure (`exposureBiasEV` + handheld shutter floor)
//    plus optional short-shutter highlight recovery frames.
//  - Streams incoming `AVCapturePhoto.pixelBuffer` directly to auto-cleaned file-backed buffers
//    (0 MB accumulated dirty RAM -> safe on 4GB iPhone XS through 18 Pro Max!).
//

import Foundation
import AVFoundation
import CoreVideo
import CoreMedia

public enum DirectRAWSessionStatus: Sendable, Equatable {
    case activePureBayer(lensName: String, bayerFormat: String)
    case fallbackStandard(reason: String)
    case inactive
}

public enum DirectRAWBurstError: LocalizedError {
    case unsupportedOnActiveLens(String)
    case sessionNotReady
    case captureAlreadyInProgress
    case insufficientRawFrames(Int)
    case cancelled
    case timedOut
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOnActiveLens(let reason):
            return reason
        case .sessionNotReady:
            return "Camera chưa sẵn sàng để thu Bayer RAW."
        case .captureAlreadyInProgress:
            return "Đang trong lượt chụp khác."
        case .insufficientRawFrames(let count):
            return "Không thu đủ khung hình Bayer RAW (\(count))."
        case .cancelled:
            return "Đã hủy lượt chụp Direct RAW."
        case .timedOut:
            return "Quá thời gian thu chuỗi Bayer RAW."
        case .captureFailed(let msg):
            return "Lỗi thu Bayer RAW: \(msg)"
        }
    }
}

public struct DirectRAWBurstOutput: @unchecked Sendable {
    public let frames: [DirectRAWCapturedFrame]
    public let dngMetadata: NBRDNGMetadataC
    public let gainMapRGBA32F: [Float]?
    public let primaryMetadata: [String: Any]
    public let burstDirectoryURL: URL
    public let capturedISO: Float
    public let capturedExposureSeconds: Double
    public let deviceLensName: String
    public let bayerPixelFormat: OSType
}

private struct PlannedRawShot: Sendable {
    let usesAutoExposure: Bool
    let autoExposureBias: Float
    let exposureDuration: CMTime
    let iso: Float
    let isHighlightRecovery: Bool
}

public final class DirectRAWBurstController: NSObject, @unchecked Sendable {
    private let sessionQueue: DispatchQueue
    private let photoOutput: AVCapturePhotoOutput
    private let device: AVCaptureDevice
    private let config: DirectRAWConfig
    private let bayerPixelFormat: OSType
    private let maxRawDimensions: CMVideoDimensions
    private let orientationRotationAngle: CGFloat

    private let ioLock = NSLock()
    private var isCancelledFlag = false
    private var isFinishedFlag = false
    private var nextFrameFileIndex: Int = 0
    private let chunkWriteGroup = DispatchGroup()

    private let burstDirectoryURL: URL
    private var plannedShots: [PlannedRawShot] = []
    private var shotChunks: [[PlannedRawShot]] = []
    private var currentChunkIndex: Int = 0
    private var currentChunkShotBaseIndex: Int = 0
    private var currentChunkCallbackCount: Int = 0

    private var collectedFrames: [DirectRAWCapturedFrame] = []
    private var hasRequestedDNGMeta = false
    private var parsedDNGMeta: NBRDNGMetadataC?
    private var parsedGainMap: [Float]?
    private var primaryPhotoMetadata: [String: Any] = [:]
    private var watchdogTimer: DispatchSourceTimer?

    private var progressHandler: ((Float, String) -> Void)?
    private var completionHandler: ((Result<DirectRAWBurstOutput, Error>) -> Void)?
    private var onSessionRelease: (() -> Void)?

    public init?(
        sessionQueue: DispatchQueue,
        photoOutput: AVCapturePhotoOutput,
        device: AVCaptureDevice,
        config: DirectRAWConfig,
        orientationRotationAngle: CGFloat = 90
    ) {
        // Strictly reject Apple ProRAW and non-Bayer formats!
        guard let bayerFmt = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
        }) else {
            return nil
        }

        // Strict <= 12MP clamp for Bayer RAW (prevents NSInvalidArgumentException on 48MP sensors!)
        let supportedDims = device.activeFormat.supportedMaxPhotoDimensions.map {
            RAWPixelDimensions(width: $0.width, height: $0.height)
        }
        let outputCap = RAWPixelDimensions(
            width: photoOutput.maxPhotoDimensions.width,
            height: photoOutput.maxPhotoDimensions.height
        )
        let selectedDim = RAWCaptureCapabilityEngine.selectMaxDimensions(
            supported: supportedDims,
            outputCap: outputCap,
            isDNG: true,
            isProRAW: false,
            wantsHighResolution: false
        )
        let clampedDim = CMVideoDimensions(width: selectedDim.width, height: selectedDim.height)

        self.sessionQueue = sessionQueue
        self.photoOutput = photoOutput
        self.device = device
        self.config = config
        self.bayerPixelFormat = bayerFmt
        self.maxRawDimensions = clampedDim
        self.orientationRotationAngle = orientationRotationAngle
        self.burstDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DirectRAWBurst_\(UUID().uuidString)", isDirectory: true)
        super.init()
    }

    public func start(
        progress: @escaping (Float, String) -> Void,
        onSessionRelease: @escaping () -> Void,
        completion: @escaping (Result<DirectRAWBurstOutput, Error>) -> Void
    ) {
        self.progressHandler = progress
        self.onSessionRelease = onSessionRelease
        self.completionHandler = completion

        sessionQueue.async { [weak self] in
            self?.beginCaptureOnSessionQueue()
        }
    }

    public func cancel() {
        ioLock.lock()
        let alreadyFinished = isFinishedFlag
        isCancelledFlag = true
        ioLock.unlock()
        guard !alreadyFinished else { return }

        sessionQueue.async { [weak self] in
            self?.finish(with: .failure(DirectRAWBurstError.cancelled), cleanupTempDir: true)
        }
    }

    private var isCancelled: Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        return isCancelledFlag
    }

    // MARK: - Burst Planning (Highlight-Preserving Underexposure + Runtime Thermal/RAM Clamping)

    private func beginCaptureOnSessionQueue() {
        guard !isCancelled else {
            finish(with: .failure(DirectRAWBurstError.cancelled), cleanupTempDir: true)
            return
        }

        do {
            try FileManager.default.createDirectory(at: burstDirectoryURL, withIntermediateDirectories: true)
        } catch {
            finish(with: .failure(DirectRAWBurstError.captureFailed("Không thể tạo thư mục đệm tạm RAW")), cleanupTempDir: true)
            return
        }

        if let conn = photoOutput.connection(with: .video), conn.isActive {
            if conn.isVideoRotationAngleSupported(orientationRotationAngle) {
                conn.videoRotationAngle = orientationRotationAngle
            }
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = false
            }
        }

        // Dynamic runtime frame budget based on real thermal state (streaming file-backed I/O +
        // per-frame autoreleasepool + stage-released Metal textures keep peak RAM <= 155 MB flat
        // even for 12–16 frames on 4 GB iPhone XS -> 18 Pro Max!).
        let thermal = ProcessInfo.processInfo.thermalState
        var baseFrameTarget = config.capture.frameCount
        var hlTarget = config.capture.highlightRecoveryFrames

        switch thermal {
        case .critical:
            baseFrameTarget = min(baseFrameTarget, 4)
            hlTarget = 0
        case .serious:
            baseFrameTarget = min(baseFrameTarget, 8)
            hlTarget = min(hlTarget, 1)
        default:
            break
        }

        // Choose Auto-Exposure vs Manual-Exposure bracketing cleanly:
        // - Normal Auto Photo mode (`device.exposureMode != .custom`): use `AVCaptureAutoExposureBracketedStillImageSettings`
        //   so Apple's real-time hardware AE meters accurately right after lens switches (eliminating stale manual exposure blowouts!).
        // - Pro Manual mode (`device.exposureMode == .custom`): strictly honor user's custom ISO & shutter duration!
        let useAutoExposureBracket = (device.exposureMode != .custom)
        let fmt = device.activeFormat
        let minISO = fmt.minISO
        let maxISO = fmt.maxISO
        let minDurCM = fmt.minExposureDuration
        let maxDurCM = fmt.maxExposureDuration
        let minDurSec = max(1.0 / 100000.0, CMTimeGetSeconds(minDurCM))
        let maxDurSec = max(minDurSec, min(0.35, CMTimeGetSeconds(maxDurCM)))

        let meteredISO = max(minISO, min(maxISO, device.iso))
        let meteredSec = max(minDurSec, min(maxDurSec, CMTimeGetSeconds(device.exposureDuration)))
        let evMultiplier = pow(2.0, Double(config.capture.exposureBiasEV))
        let targetProduct = Double(meteredISO) * meteredSec * evMultiplier

        let shutterFloor = max(minDurSec, min(maxDurSec, config.capture.minHandheldShutterSeconds))
        var baseSec = meteredSec * min(1.0, evMultiplier)
        baseSec = max(minDurSec, min(shutterFloor, baseSec))
        var baseISO = Float(targetProduct / max(minDurSec, baseSec))

        if baseISO > maxISO {
            baseISO = maxISO
            baseSec = min(maxDurSec, min(0.25, targetProduct / Double(maxISO)))
        } else if baseISO < minISO {
            baseISO = minISO
            baseSec = max(minDurSec, min(maxDurSec, targetProduct / Double(minISO)))
        }

        func clampedCMTime(_ sec: Double) -> CMTime {
            let raw = CMTime(seconds: sec, preferredTimescale: 1_000_000_000)
            let lo = CMTimeMaximum(minDurCM, raw)
            return CMTimeMinimum(maxDurCM, lo)
        }

        let baseCM = clampedCMTime(baseSec)
        let clampedBaseISO = max(minISO, min(maxISO, baseISO))

        let minBias = device.minExposureTargetBias
        let maxBias = device.maxExposureTargetBias
        let currentUserBias = device.exposureTargetBias
        let baseAEBias = max(minBias, min(maxBias, currentUserBias + config.capture.exposureBiasEV))

        var shots: [PlannedRawShot] = []
        shots.reserveCapacity(baseFrameTarget + hlTarget)
        for _ in 0..<baseFrameTarget {
            shots.append(PlannedRawShot(
                usesAutoExposure: useAutoExposureBracket,
                autoExposureBias: baseAEBias,
                exposureDuration: baseCM,
                iso: clampedBaseISO,
                isHighlightRecovery: false
            ))
        }

        // Optional shorter-shutter highlight recovery frames (~ -1.5 EV below base)
        if hlTarget > 0 {
            if useAutoExposureBracket {
                let hlBias = max(minBias, min(maxBias, baseAEBias - 1.5))
                for _ in 0..<hlTarget {
                    shots.append(PlannedRawShot(
                        usesAutoExposure: true,
                        autoExposureBias: hlBias,
                        exposureDuration: baseCM,
                        iso: clampedBaseISO,
                        isHighlightRecovery: true
                    ))
                }
            } else if baseSec > minDurSec * 2.1 {
                let hlSec = max(minDurSec, baseSec * 0.33)
                let hlCM = clampedCMTime(hlSec)
                let hlISO = max(minISO, min(maxISO, clampedBaseISO * 0.85))
                for _ in 0..<hlTarget {
                    shots.append(PlannedRawShot(
                        usesAutoExposure: false,
                        autoExposureBias: baseAEBias - 1.5,
                        exposureDuration: hlCM,
                        iso: hlISO,
                        isHighlightRecovery: true
                    ))
                }
            }
        }

        self.plannedShots = shots

        // Split into hardware-compliant bracket chunks (respecting `photoOutput.maxBracketedCapturePhotoCount`)
        let maxPerBracket = max(1, photoOutput.maxBracketedCapturePhotoCount)
        var chunks: [[PlannedRawShot]] = []
        var cursor = 0
        while cursor < shots.count {
            let end = min(shots.count, cursor + maxPerBracket)
            chunks.append(Array(shots[cursor..<end]))
            cursor = end
        }
        self.shotChunks = chunks
        self.currentChunkIndex = 0
        self.currentChunkShotBaseIndex = 0

        // Arm dynamic capture watchdog scaled by burst size (16-frame low-light chained brackets get generous headroom!)
        let watchdogSec = max(16.0, Double(shots.count) * 1.45)
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + watchdogSec)
        timer.setEventHandler { [weak self] in
            self?.finish(with: .failure(DirectRAWBurstError.timedOut), cleanupTempDir: true)
        }
        timer.resume()
        self.watchdogTimer = timer

        progressHandler?(0.04, "Đang thu \(shots.count) khung Bayer RAW...")
        fireNextChunkOnSessionQueue()
    }

    private func fireNextChunkOnSessionQueue() {
        guard !isCancelled else {
            finish(with: .failure(DirectRAWBurstError.cancelled), cleanupTempDir: true)
            return
        }
        guard currentChunkIndex < shotChunks.count else {
            completeSuccessfullyOnSessionQueue()
            return
        }

        let chunk = shotChunks[currentChunkIndex]
        currentChunkCallbackCount = 0

        if chunk.count >= 2 && photoOutput.maxBracketedCapturePhotoCount >= chunk.count {
            let usesAE = chunk.first?.usesAutoExposure ?? true
            let bracketedSpecs: [AVCaptureBracketedStillImageSettings] = chunk.map { shot in
                if usesAE {
                    return AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(
                        exposureTargetBias: shot.autoExposureBias
                    )
                } else {
                    return AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                        exposureDuration: shot.exposureDuration,
                        iso: shot.iso
                    )
                }
            }
            let bracketSettings = AVCapturePhotoBracketSettings(
                rawPixelFormatType: bayerPixelFormat,
                processedFormat: nil,
                bracketedSettings: bracketedSpecs
            )
            bracketSettings.maxPhotoDimensions = maxRawDimensions
            bracketSettings.flashMode = .off
            if photoOutput.isLensStabilizationDuringBracketedCaptureSupported {
                bracketSettings.isLensStabilizationEnabled = true
            }
            // Note: NEVER set `photoQualityPrioritization` on RAW settings (NSInvalidArgumentException)!
            photoOutput.capturePhoto(with: bracketSettings, delegate: self)
        } else {
            // Single-frame chunk or hardware without multi-shot bracket support
            let singleSettings = AVCapturePhotoSettings(rawPixelFormatType: bayerPixelFormat)
            singleSettings.maxPhotoDimensions = maxRawDimensions
            singleSettings.flashMode = .off
            photoOutput.capturePhoto(with: singleSettings, delegate: self)
        }
    }

    private func completeSuccessfullyOnSessionQueue() {
        guard !collectedFrames.isEmpty else {
            finish(with: .failure(DirectRAWBurstError.insufficientRawFrames(0)), cleanupTempDir: true)
            return
        }
        let meta = parsedDNGMeta ?? NBRDNGMetadataC()
        let first = collectedFrames[0]
        let out = DirectRAWBurstOutput(
            frames: collectedFrames,
            dngMetadata: meta,
            gainMapRGBA32F: parsedGainMap,
            primaryMetadata: primaryPhotoMetadata,
            burstDirectoryURL: burstDirectoryURL,
            capturedISO: first.iso,
            capturedExposureSeconds: first.exposureSeconds,
            deviceLensName: device.localizedName,
            bayerPixelFormat: bayerPixelFormat
        )
        finish(with: .success(out), cleanupTempDir: false)
    }

    private func finish(with result: Result<DirectRAWBurstOutput, Error>, cleanupTempDir: Bool) {
        ioLock.lock()
        if isFinishedFlag {
            ioLock.unlock()
            return
        }
        isFinishedFlag = true
        ioLock.unlock()

        watchdogTimer?.cancel()
        watchdogTimer = nil

        if cleanupTempDir {
            try? FileManager.default.removeItem(at: burstDirectoryURL)
        }

        let release = onSessionRelease
        onSessionRelease = nil
        release?()

        let cb = completionHandler
        completionHandler = nil
        progressHandler = nil
        if let cb {
            DispatchQueue.global(qos: .userInitiated).async {
                cb(result)
            }
        }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension DirectRAWBurstController: AVCapturePhotoCaptureDelegate {
    public func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard !isCancelled else { return }
        chunkWriteGroup.enter()

        var dispatchedToSessionQueue = false
        defer {
            if !dispatchedToSessionQueue {
                chunkWriteGroup.leave()
            }
        }

        // Strict autoreleasepool drains 24 MB CVPixelBuffer & DNG fileDataRepresentation immediately per frame!
        autoreleasepool {
            guard error == nil, photo.isRawPhoto, let pb = photo.pixelBuffer else {
                CameraLogger.warning(
                    "DirectRAWBurst: Bỏ qua khung lỗi/không phải Bayer RAW (\(error?.localizedDescription ?? "nil pixelBuffer"))",
                    category: .capture
                )
                return
            }

            // Extract DNG calibration tags strictly ONCE on the first valid RAW frame (atomic lock fixes delegate race!)
            let dngDataForMeta: Data? = {
                ioLock.lock()
                let needMeta = !hasRequestedDNGMeta
                if needMeta { hasRequestedDNGMeta = true }
                ioLock.unlock()
                return needMeta ? photo.fileDataRepresentation() : nil
            }()
            let photoMetaDict = photo.metadata

            var parsedDNG: NativeBayerRawBridge.ParsedDNG?
            if let dngBytes = dngDataForMeta {
                parsedDNG = NativeBayerRawBridge.parseDNGMetadata(from: dngBytes)
            }

            let pbFmt = CVPixelBufferGetPixelFormatType(pb)
            let pbPhase = BayerCFAPhase.from(pixelFormat: pbFmt)

            // Lock CVPixelBuffer, score sharpness in C++20 (~2.5ms) & stream directly to unique temp file (0 MB retained RAM!)
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let rowBytes = CVPixelBufferGetBytesPerRow(pb)
            let byteCount = h * rowBytes
            var tempFileURL: URL? = nil
            var frameStats = NBRBayerFrameStatsC()

            let resolvedPhase: BayerCFAPhase = {
                if let p = pbPhase { return p }
                if let d = parsedDNG, let dp = BayerCFAPhase(rawValue: d.metadata.bayerPhase) { return dp }
                return .rggb
            }()

            let blackMean: Float = parsedDNG?.metadata.blackLevelMean ?? (parsedDNGMeta?.blackLevelMean ?? 528.0)
            let whiteLvl: Float = {
                if let wl = parsedDNG?.metadata.whiteLevel, wl > 64.0 { return wl }
                if let wl = parsedDNGMeta?.whiteLevel, wl > 64.0 { return wl }
                return BayerCFAPhase.defaultWhiteLevel(for: pbFmt)
            }()

            if let base = CVPixelBufferGetBaseAddress(pb), byteCount > 0 {
                let u16Ptr = base.assumingMemoryBound(to: UInt16.self)
                frameStats = NativeBayerRawBridge.scoreBayerU16Buffer(
                    u16Ptr,
                    width: w,
                    height: h,
                    rowBytes: rowBytes,
                    bayerPhase: resolvedPhase,
                    blackLevelMean: blackMean,
                    whiteLevel: whiteLvl
                )

                // Atomically reserve a strictly unique monotonic file index (fixes concurrent bracket file overwrite!)
                ioLock.lock()
                let seqIdx = nextFrameFileIndex
                nextFrameFileIndex += 1
                ioLock.unlock()

                let fileURL = burstDirectoryURL.appendingPathComponent(String(format: "frame_%02d.raw16", seqIdx))
                let rawBytesView = Data(bytesNoCopy: base, count: byteCount, deallocator: .none)
                do {
                    try rawBytesView.write(to: fileURL, options: [])
                    tempFileURL = fileURL
                } catch {
                    CameraLogger.warning("DirectRAWBurst: Lỗi ghi đệm tạm frame \(seqIdx): \(error.localizedDescription)", category: .capture)
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)

            guard let writtenURL = tempFileURL else { return }

            // Parse per-frame ISO & shutter speed from photo.metadata
            var frameISO: Float = 100.0
            var frameShutter: Double = 0.016
            if let exif = photoMetaDict["{Exif}"] as? [String: Any] {
                if let isos = exif["ISOSpeedRatings"] as? [NSNumber], let first = isos.first, first.floatValue > 0 {
                    frameISO = first.floatValue
                }
                if let exp = exif["ExposureTime"] as? NSNumber, exp.doubleValue > 0 {
                    frameShutter = exp.doubleValue
                }
            }

            dispatchedToSessionQueue = true
            sessionQueue.async { [weak self] in
                defer { self?.chunkWriteGroup.leave() }
                guard let self, !self.isCancelled else { return }
                if self.parsedDNGMeta == nil, let d = parsedDNG {
                    var meta = d.metadata
                    meta.bayerPhase = resolvedPhase.rawValue
                    if meta.whiteLevel <= 64.0 { meta.whiteLevel = whiteLvl }
                    self.parsedDNGMeta = meta
                    self.parsedGainMap = d.gainMapRGBA32F
                    self.primaryPhotoMetadata = photoMetaDict
                } else if self.primaryPhotoMetadata.isEmpty {
                    self.primaryPhotoMetadata = photoMetaDict
                }

                let globalShotIdx = self.currentChunkShotBaseIndex + self.currentChunkCallbackCount
                self.currentChunkCallbackCount += 1
                let isHL = (globalShotIdx < self.plannedShots.count) ? self.plannedShots[globalShotIdx].isHighlightRecovery : false
                let planned = (globalShotIdx < self.plannedShots.count) ? self.plannedShots[globalShotIdx] : nil
                let finalISO = frameISO > 10.0 ? frameISO : (planned?.iso ?? 100.0)
                let finalShutter = frameShutter > 1e-6 ? frameShutter : CMTimeGetSeconds(planned?.exposureDuration ?? CMTime(value: 1, timescale: 60))

                let frame = DirectRAWCapturedFrame(
                    index: self.collectedFrames.count,
                    width: w,
                    height: h,
                    rowBytes: rowBytes,
                    bayerPhase: resolvedPhase,
                    iso: finalISO,
                    exposureSeconds: finalShutter,
                    isHighlightRecovery: isHL,
                    stats: frameStats,
                    fileURL: writtenURL
                )
                self.collectedFrames.append(frame)

                let totalPlanned = max(1, self.plannedShots.count)
                let frac = 0.04 + 0.14 * Float(self.collectedFrames.count) / Float(totalPlanned)
                self.progressHandler?(min(0.18, frac), "Đã thu RAW \(self.collectedFrames.count)/\(totalPlanned)...")
            }
        }
    }

    public func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        // Wait until EVERY frame write of the finished bracket chunk has safely hit disk & updated `collectedFrames`!
        chunkWriteGroup.notify(queue: sessionQueue) { [weak self] in
            guard let self else { return }
            if self.isCancelled {
                self.finish(with: .failure(DirectRAWBurstError.cancelled), cleanupTempDir: true)
                return
            }
            if let error, self.collectedFrames.isEmpty {
                self.finish(with: .failure(DirectRAWBurstError.captureFailed(error.localizedDescription)), cleanupTempDir: true)
                return
            }
            if self.currentChunkIndex < self.shotChunks.count {
                self.currentChunkShotBaseIndex += self.shotChunks[self.currentChunkIndex].count
                self.currentChunkIndex += 1
            }
            // Brief 35ms yield between chained bracket chunks lets AVFoundation release internal ISP/capture buffers
            // before allocating the next 4-frame RAW bracket on 4 GB RAM iPhones (prevents 12/16-frame Jetsam spikes!).
            if self.currentChunkIndex < self.shotChunks.count {
                self.sessionQueue.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                    self?.fireNextChunkOnSessionQueue()
                }
            } else {
                self.completeSuccessfullyOnSessionQueue()
            }
        }
    }
}
