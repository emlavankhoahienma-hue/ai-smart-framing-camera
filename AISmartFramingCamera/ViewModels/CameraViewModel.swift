import Foundation
import SwiftUI
import AVFoundation
import CoreImage
import Photos
import QuartzCore
import CoreMotion
import ImageIO
import UniformTypeIdentifiers
import simd
import Vision

@MainActor
private final class PhotographicStyleSwipeAnimator: NSObject {
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.22
    private var startSplit: Float = 0.5
    private var targetSplit: Float = 0.0
    private var baseTransition: PhotographicStyleSplitTransition = .inactive
    private var isSwipingToNext: Bool = true
    private var onStep: ((PhotographicStyleSplitTransition) -> Void)?
    private var onComplete: (() -> Void)?

    func start(
        from transition: PhotographicStyleSplitTransition,
        targetSplit: Float,
        isSwipingToNext: Bool,
        duration: CFTimeInterval = 0.22,
        onStep: @escaping (PhotographicStyleSplitTransition) -> Void,
        onComplete: @escaping () -> Void
    ) {
        cancel()
        self.baseTransition = transition
        self.startSplit = transition.splitPosition
        self.targetSplit = targetSplit
        self.isSwipingToNext = isSwipingToNext
        self.duration = max(0.08, duration)
        self.startTime = CACurrentMediaTime()
        self.onStep = onStep
        self.onComplete = onComplete

        let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        onStep = nil
        onComplete = nil
    }

    @objc private func handleFrame(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - startTime
        let rawT = min(1.0, max(0.0, elapsed / duration))
        // Smooth cubic ease-out khớp vật lý trượt trang của Camera iOS 18
        let inv = 1.0 - rawT
        let eased = Float(1.0 - inv * inv * inv)
        let currentSplit = startSplit + (targetSplit - startSplit) * eased

        let morph = isSwipingToNext ? (1.0 - currentSplit) : currentSplit
        let dominant = currentSplit < 0.5 ? baseTransition.rightStyle : baseTransition.leftStyle
        var updated = baseTransition
        updated.splitPosition = currentSplit
        updated.morphProgress = morph
        updated.dominantStyle = dominant
        onStep?(updated)

        if rawT >= 1.0 {
            let finish = onComplete
            cancel()
            finish?()
        }
    }
}

private final class CameraNotificationToken: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

private struct QRPixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

/// Multi-pass native Apple Vision QR + 1D/2D barcode scanner optimized for zero viewfinder FPS drop:
/// - Pass 1: Fast full-frame `VNDetectBarcodesRequest` directly on `CVPixelBuffer` (~5ms), returning ALL visible codes
/// - Pass 2: Lazy center 56% zoomed + high-contrast + sharpened pass for tiny/distant/faded/glare QRs
/// - Pass 3: Lazy center 72% inverted-polarity pass for dark-mode white-on-black QRs on screens/menus
/// - Cadence & fallback passes adapt automatically via `QRThermalCadencePolicy` to keep battery cool.
private final class QRCodeScannerEngine: @unchecked Sendable {
    private let lock = NSLock()
    private let scanQueue = DispatchQueue(label: "com.alignai.camera.qrScanQueue", qos: .userInitiated)
    private var hasCreatedCIContext = false
    private lazy var ciContext: CIContext = {
        hasCreatedCIContext = true
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .priorityRequestLow: true
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    private var isScanning = false
    private var lastSubmitTime: CFTimeInterval = 0
    private var lastDetectedTime: CFTimeInterval = 0
    private var hasActiveDetection = false
    private var missPassCounter: UInt64 = 0
    private var cachedSymbologies: [VNBarcodeSymbology]? = nil

    var onResults: (@Sendable ([DetectedQRCode]) -> Void)?

    func reset() {
        lock.lock()
        hasActiveDetection = false
        lastDetectedTime = 0
        missPassCounter = 0
        lock.unlock()
    }

    func clearCaches() {
        reset()
        scanQueue.async { [weak self] in
            guard let self, self.hasCreatedCIContext else { return }
            self.ciContext.clearCaches()
        }
    }

    private static func currentThermalLevel() -> QRThermalCadencePolicy.ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .fair
        }
    }

    func submitIfDue(pixelBuffer: CVPixelBuffer, now: CFTimeInterval) {
        let thermal = Self.currentThermalLevel()
        lock.lock()
        guard let interval = QRThermalCadencePolicy.scanInterval(
            thermal: thermal,
            hasActiveDetection: hasActiveDetection
        ) else {
            lock.unlock()
            return
        }
        guard !isScanning, (now - lastSubmitTime) >= interval else {
            lock.unlock()
            return
        }
        isScanning = true
        lastSubmitTime = now
        let currentMissCount = missPassCounter
        lock.unlock()

        let box = QRPixelBufferBox(buffer: pixelBuffer)
        scanQueue.async { [weak self] in
            guard let self else { return }
            let detectedCodes: [DetectedQRCode] = autoreleasepool {
                self.scanMultiPass(
                    buffer: box.buffer,
                    missCounter: currentMissCount,
                    thermal: thermal,
                    timestamp: now
                )
            }

            var callbackToInvoke: (@Sendable ([DetectedQRCode]) -> Void)?
            var payloadToEmit: [DetectedQRCode] = []
            var shouldEmit = false

            self.lock.lock()
            self.isScanning = false
            if !detectedCodes.isEmpty {
                self.hasActiveDetection = true
                self.lastDetectedTime = now
                self.missPassCounter = 0
                payloadToEmit = detectedCodes
                shouldEmit = true
            } else {
                self.missPassCounter &+= 1
                if self.hasActiveDetection && (now - self.lastDetectedTime) >= 0.95 {
                    self.hasActiveDetection = false
                    payloadToEmit = []
                    shouldEmit = true
                }
            }
            callbackToInvoke = self.onResults
            self.lock.unlock()

            if shouldEmit {
                callbackToInvoke?(payloadToEmit)
            }
        }
    }

    private func makeBarcodeRequest() -> VNDetectBarcodesRequest {
        let request = VNDetectBarcodesRequest()
        if let cached = cachedSymbologies {
            request.symbologies = cached
        } else {
            let preferred: [VNBarcodeSymbology] = [
                .qr, .microQR, .aztec, .dataMatrix, .pdf417,
                .ean13, .ean8, .upce, .code128, .code39
            ]
            let supported = (try? request.supportedSymbologies()) ?? [.qr]
            let resolved = preferred.filter { supported.contains($0) }
            let finalSymbologies = resolved.isEmpty ? [.qr] : resolved
            cachedSymbologies = finalSymbologies
            request.symbologies = finalSymbologies
        }
        return request
    }

    private func scanMultiPass(
        buffer: CVPixelBuffer,
        missCounter: UInt64,
        thermal: QRThermalCadencePolicy.ThermalLevel,
        timestamp: TimeInterval
    ) -> [DetectedQRCode] {
        // Pass 1: Native full-frame Vision scan (zero copy, handles ~95% of QR & barcodes in 4-8ms)
        let fullRequest = makeBarcodeRequest()
        let fullHandler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        if (try? fullHandler.perform([fullRequest])) != nil {
            let fullCodes = makeDetectedCodes(
                from: fullRequest.results,
                subCropTopLeft: CGRect(x: 0, y: 0, width: 1, height: 1),
                timestamp: timestamp
            )
            if !fullCodes.isEmpty {
                return fullCodes
            }
        }

        // Lazy thermal-aware gating for GPU CoreImage fallback passes (cuts idle GPU load by ~75%+)
        let fallbackKind = QRThermalCadencePolicy.fallbackPassKind(thermal: thermal, missCounter: missCounter)
        guard fallbackKind != 0 else { return [] }

        let width = CGFloat(CVPixelBufferGetWidth(buffer))
        let height = CGFloat(CVPixelBufferGetHeight(buffer))
        guard width >= 160, height >= 160 else { return [] }

        let baseCI = CIImage(cvPixelBuffer: buffer)

        if fallbackKind == 2 {
            // Pass 2: Center 56% zoom + high-contrast monochrome + sharpen (tiny, distant, dim, or glossy-screen QR)
            let cropFrac: CGFloat = 0.56
            let insetFrac: CGFloat = (1.0 - cropFrac) * 0.5
            let cropRect = CGRect(
                x: width * insetFrac,
                y: height * insetFrac,
                width: width * cropFrac,
                height: height * cropFrac
            )
            let cropped = baseCI
                .cropped(to: cropRect)
                .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY)
                    .concatenating(CGAffineTransform(scaleX: 1.5, y: 1.5)))

            let contrasted = cropped
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 0.0,
                    kCIInputContrastKey: 1.45
                ])
                .applyingFilter("CISharpenLuminance", parameters: [
                    kCIInputSharpnessKey: 0.70
                ])

            let pass2Request = makeBarcodeRequest()
            let pass2Handler = VNImageRequestHandler(ciImage: contrasted, orientation: .up, options: [.ciContext: ciContext])
            if (try? pass2Handler.perform([pass2Request])) != nil {
                let subCrop = CGRect(x: insetFrac, y: insetFrac, width: cropFrac, height: cropFrac)
                let pass2Codes = makeDetectedCodes(
                    from: pass2Request.results,
                    subCropTopLeft: subCrop,
                    timestamp: timestamp
                )
                if !pass2Codes.isEmpty {
                    return pass2Codes
                }
            }
        } else if fallbackKind == 3 {
            // Pass 3: Inverted-polarity center 72% pass (dark-mode white-on-black / neon QR codes)
            let cropFrac: CGFloat = 0.72
            let insetFrac: CGFloat = (1.0 - cropFrac) * 0.5
            let cropRect = CGRect(
                x: width * insetFrac,
                y: height * insetFrac,
                width: width * cropFrac,
                height: height * cropFrac
            )
            let inverted = baseCI
                .cropped(to: cropRect)
                .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 0.0,
                    kCIInputContrastKey: 1.32
                ])
                .applyingFilter("CIColorInvert")

            let pass3Request = makeBarcodeRequest()
            let pass3Handler = VNImageRequestHandler(ciImage: inverted, orientation: .up, options: [.ciContext: ciContext])
            if (try? pass3Handler.perform([pass3Request])) != nil {
                let subCrop = CGRect(x: insetFrac, y: insetFrac, width: cropFrac, height: cropFrac)
                let pass3Codes = makeDetectedCodes(
                    from: pass3Request.results,
                    subCropTopLeft: subCrop,
                    timestamp: timestamp
                )
                if !pass3Codes.isEmpty {
                    return pass3Codes
                }
            }
        }

        return []
    }

    private func makeDetectedCodes(
        from observations: [VNBarcodeObservation]?,
        subCropTopLeft: CGRect,
        timestamp: TimeInterval
    ) -> [DetectedQRCode] {
        guard let observations, !observations.isEmpty else { return [] }
        var results: [DetectedQRCode] = []
        results.reserveCapacity(min(8, observations.count))
        for obs in observations {
            guard let raw = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let box = QRCodePayloadParser.visionRectToFullFrameTopLeft(
                obs.boundingBox,
                subCropTopLeft: subCropTopLeft
            )
            let symLabel = Self.label(for: obs.symbology)
            results.append(
                DetectedQRCode(
                    rawValue: raw,
                    kind: QRCodePayloadParser.parse(raw, symbologyLabel: symLabel),
                    normalizedBoundingBox: box,
                    symbologyLabel: symLabel,
                    timestamp: timestamp
                )
            )
        }
        return results
    }

    private static func label(for symbology: VNBarcodeSymbology) -> String {
        switch symbology {
        case .qr: return "QR"
        case .microQR: return "Micro QR"
        case .aztec: return "Aztec"
        case .dataMatrix: return "DataMatrix"
        case .pdf417: return "PDF417"
        case .ean13: return "EAN-13"
        case .ean8: return "EAN-8"
        case .upce: return "UPC-E"
        case .code128: return "Code 128"
        case .code39: return "Code 39"
        default: return "QR"
        }
    }
}

private struct CameraFrameProcessingConfiguration: Sendable {
    var isHibernating = false
    var isSettingsVisible = false
    var tracksSuggestions = false
    var isAnalyzingLocalAI = false
    var isRecordingVideo = false
    var showDetectionBoxes = false
    var showHistogramInViewfinder = true
    var isVideo = false
    var isDualCameraActive = false
    var isQRScannerActive = true
    var isPhotoboothTimelapseRecording = false
    var isPhotoboothLiveBackdropActive = false
    var photoboothActiveSlotIndex = 0
    var photoboothActiveTakeID: UUID? = nil
    var photoboothPhysicalOrientation: PhotoboothPhysicalOrientation = .portrait
    var activeFilmPreset: FilmPreset = .standard
    var activeFilmIntensity: Float = 1.0
    var isFilmSimulationActive = false
    var activePhotographicStyle: PhotographicStyleState = .standard
}

/// Owns frame-rate work on AVFoundation's serial sample-buffer queue. UI state is
/// published only after hopping to the main queue, while configuration snapshots
/// and the most recent pixel buffer are protected for cross-queue access.
private final class CameraFrameProcessor: @unchecked Sendable {
    private let stateLock = NSLock()
    private weak var owner: CameraViewModel?
    private let qrScanner = QRCodeScannerEngine()
    private var configuration = CameraFrameProcessingConfiguration()
    private var latestPixelBuffer: CVPixelBuffer?
    private var latestFrameContext: TrackingFrameContext?
    private var lastHistogramComputeTime: CFTimeInterval = 0
    private var lastSuggestionUpdateTime: CFTimeInterval = 0
    private var lastVisionProcessTime: CFTimeInterval = 0
    private var latestSensorISO: Float = 0

    @MainActor
    func attach(to owner: CameraViewModel) {
        self.owner = owner
        qrScanner.onResults = { [weak owner] codes in
            Task { @MainActor [weak owner] in
                owner?.handleScannedQRCodesUpdate(codes)
            }
        }
    }

    func updateSensorISO(_ iso: Float) {
        stateLock.lock()
        latestSensorISO = iso
        stateLock.unlock()
    }

    private static func extractSensorISO(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let exif = CMGetAttachment(sampleBuffer, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [CFString: Any],
              let isoList = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber],
              let first = isoList.first else {
            return 0
        }
        return first.floatValue
    }

    func updateConfiguration(_ configuration: CameraFrameProcessingConfiguration) {
        stateLock.lock()
        self.configuration = configuration
        stateLock.unlock()
    }

    func clearBuffers() {
        stateLock.lock()
        latestPixelBuffer = nil
        latestFrameContext = nil
        stateLock.unlock()
        qrScanner.reset()
    }

    func clearMemoryCaches() {
        stateLock.lock()
        latestPixelBuffer = nil
        latestFrameContext = nil
        stateLock.unlock()
        qrScanner.clearCaches()
    }

    func latestPixelBufferSnapshot() -> CVPixelBuffer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestPixelBuffer
    }

    func latestTrackingFrameSnapshot() -> (CVPixelBuffer, TrackingFrameContext)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let buffer = latestPixelBuffer, let frame = latestFrameContext else { return nil }
        return (buffer, frame)
    }

    func process(_ sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        let snapshot = configuration
        stateLock.unlock()

        // Zero-Cost Gate 1: Khi đang ngủ đông, lập tức thoát ngay
        guard !snapshot.isHibernating else { return }

        // Luôn ghi nhận frame CVPixelBuffer mới nhất để MTKView (0.5x SuperView, Film Simulation, Horizon Lock)
        // tiếp tục hiển thị 60 FPS mượt mà cả trong lúc đang bấm quay video!
        if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            stateLock.lock()
            latestPixelBuffer = pixelBuffer
            stateLock.unlock()

            // Chế độ Phông nền Studio Photobooth thời gian thực (Vision + CIGuidedFilter + Metal, Zero-Cost khi tắt)
            if snapshot.isPhotoboothLiveBackdropActive && !snapshot.isVideo {
                PhotoboothLiveBackdropEngine.shared.submitCameraPixelBuffer(pixelBuffer)
            }

            // Ghi khung hình tua nhanh hậu trường mượt (~18 FPS) khi đang tạo dáng trong chế độ Photobooth;
            // đồng thời bỏ qua Vision/YOLO và Histogram nền để dành 100% băng thông cho liveview & ghi clip mượt
            if snapshot.isPhotoboothTimelapseRecording && !snapshot.isVideo {
                PhotoboothTimelapseRecorder.shared.samplePixelBufferIfDue(
                    pixelBuffer,
                    slotIndex: snapshot.photoboothActiveSlotIndex,
                    activeFilmPreset: snapshot.activeFilmPreset,
                    filmIntensity: snapshot.activeFilmIntensity,
                    isFilmActive: snapshot.isFilmSimulationActive,
                    takeID: snapshot.photoboothActiveTakeID,
                    photographicStyle: snapshot.activePhotographicStyle,
                    orientation: snapshot.photoboothPhysicalOrientation
                )
                return
            }

            if snapshot.isPhotoboothLiveBackdropActive && !snapshot.isVideo {
                return
            }
        }

        // Khi đang quay video: Bỏ qua toàn bộ AI tracking và Vision nặng nề để đảm bảo hiệu năng
        guard !snapshot.isRecordingVideo else { return }

        // Zero-Cost Gate 2: Trong chế độ Video chuẩn (không ghim bám đối tượng),
        // TUYỆT ĐỐI KHÔNG nạp VisionFramingEngine, YOLOv12 hay tracking để đạt 60 FPS cứng, hoàn toàn không giật lag!
        if snapshot.isVideo && !SpatialTrackingEngine.shared.isTrackingActive {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            stateLock.lock()
            latestPixelBuffer = pixelBuffer
            stateLock.unlock()

            guard !snapshot.isSettingsVisible else { return }
            let now = CACurrentMediaTime()
            if snapshot.isQRScannerActive {
                qrScanner.submitIfDue(pixelBuffer: pixelBuffer, now: now)
            }
            let thermal = ProcessInfo.processInfo.thermalState
            let histInterval: CFTimeInterval = (thermal == .serious || thermal == .critical) ? 0.16 : 0.068
            if snapshot.showHistogramInViewfinder, now - lastHistogramComputeTime >= histInterval {
                lastHistogramComputeTime = now
                stateLock.lock()
                let cachedISO = latestSensorISO
                stateLock.unlock()
                let iso = cachedISO > 0 ? cachedISO : Self.extractSensorISO(from: sampleBuffer)
                let telemetry = RealtimeHistogramEngine.shared.computeTelemetry(from: pixelBuffer, sensorISO: iso)
                DispatchQueue.main.async { [weak self] in
                    guard let owner = self?.owner else { return }
                    self?.updateSensorISO(owner.cameraService.currentISO)
                    if !owner.histogramTelemetry.isVisuallySimilar(to: telemetry) {
                        owner.histogramTelemetry = telemetry
                    }
                }
            }
            return
        }

        let frame = TrackingFrameContext.read(sampleBuffer,
            zoom: SpatialTrackingEngine.shared.currentDisplayZoom,
            fovLongDegrees: SpatialTrackingEngine.shared.currentCameraFOV)
        if let frame, frame.orientation == .up {
            SpatialTrackingEngine.shared.registerFrame(frame)
        }

        let needsImmediateCapture = VisionFramingEngine.shared.captureNextFrameForGemini
        // While one-shot Local AI is executing its 7 CoreML/Vision models, keep the 60 FPS
        // preview buffer & spatial frame context fresh, and pause live Vision/YOLO + histogram
        // work so Local AI gets 100% exclusive ANE/GPU bandwidth without viewfinder stutter or
        // Live Photo Jetsam contention.
        if snapshot.isAnalyzingLocalAI && !needsImmediateCapture {
            stateLock.lock()
            latestFrameContext = frame
            stateLock.unlock()
            return
        }

        // CameraService invokes this method on its serial videoDataQueue. Processing
        // in place avoids an extra frame copy and never sends CMSampleBuffer across
        // another concurrency boundary.
        let now = CACurrentMediaTime()
        let thermal = ProcessInfo.processInfo.thermalState
        let visionInterval: CFTimeInterval?
        if needsImmediateCapture || SpatialTrackingEngine.shared.isTrackingActive || snapshot.tracksSuggestions {
            // 100% full speed during active AI Compose / Target Tracking — zero latency compromise
            visionInterval = 0
        } else if snapshot.isDualCameraActive {
            // Dual Camera mode does not run AI Compose or live detection boxes: avoid unnecessary ANE/GPU heat
            visionInterval = nil
        } else if snapshot.showDetectionBoxes {
            switch thermal {
            case .nominal: visionInterval = 1.0 / 6.0
            case .fair: visionInterval = 1.0 / 3.5
            case .serious: visionInterval = 1.0 / 2.0
            case .critical: visionInterval = nil
            @unknown default: visionInterval = 1.0 / 4.0
            }
        } else {
            // Idle viewfinder: lightweight scene refresh only (~1.5Hz nominal -> cuts idle ANE/CPU heat ~78%)
            switch thermal {
            case .nominal: visionInterval = 0.65
            case .fair: visionInterval = 1.25
            case .serious: visionInterval = 2.50
            case .critical: visionInterval = nil
            @unknown default: visionInterval = 1.0
            }
        }
        if let interval = visionInterval, (interval == 0 || (now - lastVisionProcessTime >= interval)) {
            lastVisionProcessTime = now
            if TrackingPerformanceMonitor.shared.isEnabled, let frame {
                let f2vMs = max(0, (now - frame.timestamp) * 1000.0)
                TrackingPerformanceMonitor.shared.recordFrameToVisionLatency(ms: f2vMs)
            }
            VisionFramingEngine.shared.processVideoSampleBuffer(sampleBuffer, orientation: .up, frameContext: frame)
        } else if TrackingPerformanceMonitor.shared.isEnabled && SpatialTrackingEngine.shared.isTrackingActive {
            TrackingPerformanceMonitor.shared.recordDroppedFrame()
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        stateLock.lock()
        latestPixelBuffer = pixelBuffer
        latestFrameContext = frame
        stateLock.unlock()

        // Zero-cost O(1) gate when idle; drives C++20 Gyro-Predicted Pyramidal ZNCC tracker
        // when user double-taps Main Subject.
        MainSubjectLockTracker.shared.processFrameIfActive(
            pixelBuffer: pixelBuffer,
            zoom: SpatialTrackingEngine.shared.currentDisplayZoom
        )

        // Zero-cost O(1) gate when idle; feeds 15Hz Multi-Cue RGB anti-hijack verification &
        // live 0–100 frame aesthetics into AI Compose 2's C++20 3D World-Locked Optical Director.
        AIComposeV2DirectorService.shared.ingestLivePixelBuffer(
            pixelBuffer,
            timestamp: frame?.timestamp ?? now,
            fovLongDegrees: SpatialTrackingEngine.shared.currentCameraFOV,
            aspectWidthOverHeight: SpatialTrackingEngine.shared.currentBufferAspect,
            displayZoom: SpatialTrackingEngine.shared.currentDisplayZoom,
            rollDegrees: Double(DeviceMotionService.shared.horizonRollAngle) * 180.0 / .pi
        )

        guard !snapshot.isSettingsVisible else { return }

        // Lightweight multi-subject live detection (Faces · Pets · YOLO Objects) when user enables
        // "Khung nhận diện chủ thể" in Settings (0% CPU when disabled, video, or active AI).
        if snapshot.showDetectionBoxes &&
           !snapshot.isVideo &&
           !snapshot.isDualCameraActive &&
           !SpatialTrackingEngine.shared.isTrackingActive &&
           !MainSubjectLockTracker.shared.isActive {
            LiveSubjectDetectorEngine.shared.submitIfDue(pixelBuffer: pixelBuffer)
        }

        if snapshot.isQRScannerActive {
            qrScanner.submitIfDue(pixelBuffer: pixelBuffer, now: now)
        }

        if snapshot.tracksSuggestions, let frame,
           now - lastSuggestionUpdateTime >= 1.0 / 30.0 {
            lastSuggestionUpdateTime = now
            DispatchQueue.main.async { [weak self] in
                self?.owner?.refreshSuggestionProjection(frame: frame)
            }
        }
        let histThermal = ProcessInfo.processInfo.thermalState
        let histInterval: CFTimeInterval = (histThermal == .serious || histThermal == .critical) ? 0.16 : 0.068
        if snapshot.showHistogramInViewfinder, now - lastHistogramComputeTime >= histInterval {
            lastHistogramComputeTime = now
            stateLock.lock()
            let cachedISO = latestSensorISO
            stateLock.unlock()
            let iso = cachedISO > 0 ? cachedISO : Self.extractSensorISO(from: sampleBuffer)
            let telemetry = RealtimeHistogramEngine.shared.computeTelemetry(from: pixelBuffer, sensorISO: iso)
            DispatchQueue.main.async { [weak self] in
                guard let owner = self?.owner else { return }
                self?.updateSensorISO(owner.cameraService.currentISO)
                if !owner.histogramTelemetry.isVisuallySimilar(to: telemetry) {
                    owner.histogramTelemetry = telemetry
                }
            }
        }


    }
}

/// Isolated high-frequency state for the 60–120Hz Target Reticle & Guidance Ray overlay.
/// Keeping per-frame target coordinates here prevents `CameraViewModel.objectWillChange` from
/// invalidating and re-diffing the entire 2000-line `CameraMainView` 60–120 times/second!
@MainActor
public final class LiveTargetOverlayState: ObservableObject {
    @Published public private(set) var targetPoint: CGPoint? = nil
    @Published public private(set) var alignmentDistance: CGFloat = 1.0
    @Published public private(set) var isAligned: Bool = false
    @Published public private(set) var isSnapped: Bool = false
    @Published public private(set) var trackingQuality: TrackingQuality = .locked

    public init() {}

    /// Updates overlay state with a sub-pixel deadband (~0.12pt) so stationary micro-noise
    /// avoids redundant SwiftUI redraws even on the lightweight reticle subview.
    public func sync(
        targetPoint nextPoint: CGPoint?,
        alignmentDistance nextDist: CGFloat,
        isAligned nextAligned: Bool,
        isSnapped nextSnapped: Bool,
        trackingQuality nextQuality: TrackingQuality
    ) {
        let pointChanged: Bool = {
            switch (targetPoint, nextPoint) {
            case (nil, nil): return false
            case (nil, .some), (.some, nil): return true
            case (.some(let a), .some(let b)):
                return abs(a.x - b.x) >= 0.0003 || abs(a.y - b.y) >= 0.0003
            }
        }()
        let distChanged = abs(alignmentDistance - nextDist) >= 0.0015
        let flagsChanged = (isAligned != nextAligned) || (isSnapped != nextSnapped) || (trackingQuality != nextQuality)
        guard pointChanged || distChanged || flagsChanged else { return }

        targetPoint = nextPoint
        alignmentDistance = nextDist
        isAligned = nextAligned
        isSnapped = nextSnapped
        trackingQuality = nextQuality
    }
}

/// Visual choreography phases for the 60/120fps Huawei Pura-style AI Zoom effect.
public enum AIZoomVisualPhase: Equatable, Sendable {
    case idle
    case previewFrame   // Phase 1: Target crop preview + radial twinkling micro-dot matrix + 4 orbiting streaks
    case expanding      // Phase 2: World-locked 1:1 optical zoom expansion + floating zoom text + iridescent zoom ring
    case arrivalRim     // Phase 3: Transient perimeter iridescent shimmer upon arrival, fading cleanly to idle
}

/// Isolated 60–120Hz visual state for live zoom readouts, manual zoom button glide, and AI Zoom choreography.
/// Observing this only inside lightweight zoom overlays & zoom pill avoids invalidating `CameraMainView` at 60–120Hz.
@MainActor
public final class LiveZoomVisualState: ObservableObject {
    @Published public private(set) var liveDisplayZoom: CGFloat = 1.0
    @Published public private(set) var startDisplayZoom: CGFloat = 1.0
    @Published public private(set) var targetDisplayZoom: CGFloat = 1.0
    @Published public private(set) var phase: AIZoomVisualPhase = .idle
    @Published public private(set) var phaseStartTime: TimeInterval = 0
    @Published public private(set) var rampStartTime: TimeInterval = 0
    @Published public private(set) var arrivalStartTime: TimeInterval = 0
    @Published public private(set) var expectedRampDuration: TimeInterval = 0.64
    @Published public private(set) var isManualRamping: Bool = false
    @Published public private(set) var isAIZoomActiveHighlight: Bool = false

    private var arrivalDismissTask: Task<Void, Never>? = nil

    public init() {}

    public func beginAIZoomPreview(startZoom: CGFloat, targetZoom: CGFloat, now: TimeInterval) {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = nil
        let safeStart = (startZoom.isFinite && startZoom > 0.1) ? startZoom : 1.0
        let safeTarget = (targetZoom.isFinite && targetZoom > 0.1) ? targetZoom : safeStart
        startDisplayZoom = safeStart
        targetDisplayZoom = safeTarget
        liveDisplayZoom = safeStart
        isManualRamping = false
        isAIZoomActiveHighlight = false
        phaseStartTime = now
        phase = .previewFrame
    }

    public func setAIZoomHighlightActive(_ active: Bool) {
        if isAIZoomActiveHighlight != active {
            isAIZoomActiveHighlight = active
        }
    }

    public func beginAIZoomExpansion(targetZoom: CGFloat, expectedDuration: TimeInterval, now: TimeInterval) {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = nil
        let safeTarget = (targetZoom.isFinite && targetZoom > 0.1) ? targetZoom : targetDisplayZoom
        targetDisplayZoom = safeTarget
        expectedRampDuration = max(0.28, expectedDuration.isFinite ? expectedDuration : 0.64)
        rampStartTime = now
        isManualRamping = false
        isAIZoomActiveHighlight = true
        phase = .expanding
    }

    public func transitionToArrivalRim(now: TimeInterval) {
        guard phase == .expanding || phase == .previewFrame else { return }
        arrivalStartTime = now
        phase = .arrivalRim
        isAIZoomActiveHighlight = true
        scheduleArrivalDismiss()
    }

    public func handleRevealEnded(reachedTarget: Bool, sessionStillActive: Bool, now: TimeInterval) {
        if phase == .expanding || phase == .previewFrame {
            if reachedTarget && sessionStillActive {
                transitionToArrivalRim(now: now)
            } else {
                cancel(clearHighlight: !sessionStillActive)
            }
        } else if !sessionStillActive {
            cancel(clearHighlight: true)
        }
    }

    public func updateLiveDisplayZoom(_ disp: CGFloat, isTransitioning: Bool, now: TimeInterval) {
        guard disp.isFinite, disp > 0.1 else { return }
        if abs(liveDisplayZoom - disp) >= 0.0015 {
            liveDisplayZoom = disp
        }
        if isManualRamping && !isTransitioning {
            isManualRamping = false
        }
        if phase == .expanding {
            let logProg = ZoomOpticalChoreographyMath.opticalLogProgress(
                startZoom: startDisplayZoom,
                targetZoom: targetDisplayZoom,
                liveZoom: disp
            )
            let closeEnough = abs(disp - targetDisplayZoom) <= 0.035
            if logProg >= 0.985 || closeEnough {
                transitionToArrivalRim(now: now)
            }
        }
    }

    public func beginManualInteraction(targetZoom: CGFloat?, isSmoothRamp: Bool) {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = nil
        isAIZoomActiveHighlight = false
        if phase != .idle {
            phase = .idle
        }
        isManualRamping = isSmoothRamp
        if let tz = targetZoom, tz.isFinite, tz > 0.1 {
            targetDisplayZoom = tz
            if !isSmoothRamp && abs(liveDisplayZoom - tz) >= 0.0015 {
                liveDisplayZoom = tz
            }
        }
    }

    public func finishManualRamp(settledDisplayZoom: CGFloat) {
        isManualRamping = false
        if settledDisplayZoom.isFinite, settledDisplayZoom > 0.1, abs(liveDisplayZoom - settledDisplayZoom) >= 0.001 {
            liveDisplayZoom = settledDisplayZoom
        }
    }

    public func cancel(clearHighlight: Bool) {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = nil
        if phase != .idle {
            phase = .idle
        }
        if clearHighlight && isAIZoomActiveHighlight {
            isAIZoomActiveHighlight = false
        }
    }

    private func scheduleArrivalDismiss() {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = Task { @MainActor [weak self] in
            // Crisp hardware snap-out: 0.09s corner lock + 0.35s beam retraction + clean cut-off at 0.48s -> unmount at 0.52s
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.phase == .arrivalRim {
                self.phase = .idle
            }
        }
    }
}

@MainActor
public final class CameraViewModel: ObservableObject {
    /// Isolated 60–120Hz target reticle overlay state (zero CameraMainView re-renders during tracking).
    public let liveTargetOverlayState = LiveTargetOverlayState()
    /// Isolated 60–120Hz optical zoom & AI choreography visual state (zero CameraMainView re-renders during zoom).
    public let liveZoomVisualState = LiveZoomVisualState()
    /// Isolated 4Hz tracking performance telemetry state (default OFF; zero overhead unless enabled in Debug).
    public let trackingPerfHUDState = TrackingPerfHUDState()
    private struct AITrackingSource: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let frame: TrackingFrameContext
        let pose: simd_quatd
        let subjectRect: CGRect?
        let faceRects: [CGRect]
        var capturedDisplayZoom: CGFloat? = nil
    }

    private var cloudTrackingSource: AITrackingSource?
    private var localTrackingSource: AITrackingSource?
    @Published private(set) var localCompositionChoices: [LocalCompositionChoice] = []
    @Published var compositionPreviewPresentation: CompositionPreviewPresentation? {
        didSet {
            if (oldValue == nil) != (compositionPreviewPresentation == nil) {
                updateCameraHibernationState()
            }
        }
    }
    private var activeCompositionPreviewID: UUID?
    private var selectedCompositionPreviewID: UUID?
    @Published private(set) var localCompositionExplanation = ""
    private var localCompositionIntent: LocalCompositionIntent?
    private var localCompositionAim: CompositionAimGeometry?
    @Published private(set) var localCompositionAimPoint: CGPoint?
    @Published private(set) var localAnalysisSummary = ""
    private var localAnalysisRequestID = UUID()
    private var localAnalysisCompletedAt: TimeInterval?
    private struct SendableCGImage: @unchecked Sendable {
        let value: CGImage
    }
    private var localAnalysisTask: Task<Void, Never>?
    private var aiFilterRankingTask: Task<Void, Never>?
    private var localAnalysisCancellation: CompositionAnalysisCancellation?
    private var localEvidenceCandidates: [NeuralSubjectCandidate] = [] {
        didSet {
            if oldValue.isEmpty != localEvidenceCandidates.isEmpty {
                updateFrameProcessingConfiguration()
            }
        }
    }
    private var postZoomFaceCount = 0
    private var localAnalysisExpired = false
    private var localAnalysisFinished = false {
        didSet {
            if oldValue != localAnalysisFinished {
                updateFrameProcessingConfiguration()
            }
        }
    }
    @Published public private(set) var localSuggestionRects: [CGRect] = []
    @Published public private(set) var localSelectionMessage: String? = nil
    @Published public private(set) var localAnalysisProgress = "Đang đọc ảnh và nhận diện chủ thể…"
    private var allowsAutoCaptureForCurrentTarget = true
    // MARK: - Services
    public let cameraService = CameraService.shared
    public weak var previewLayer: AVCaptureVideoPreviewLayer?
    public weak var previewContainerView: PreviewContainerView?
    public let visionEngine = VisionFramingEngine.shared
    public let calculator = CompositionCalculator.shared
    public let filterEngine = FilmFilterEngine.shared
    public let haptics = HapticFeedbackService.shared
    public let geminiService = GeminiService.shared
    public let motionService = DeviceMotionService.shared
    private nonisolated let frameProcessor = CameraFrameProcessor()

    // MARK: - AI Session State Machine
    private var aiSessionGeneration: Int = 0 {
        didSet {
            localAnalysisRequestID = UUID()
            localAnalysisSummary = ""
            localAnalysisCompletedAt = nil
            localAnalysisCancellation?.cancel()
            localAnalysisCancellation = nil
            localAnalysisTask?.cancel()
            localAnalysisTask = nil
            aiFilterRankingTask?.cancel()
            aiFilterRankingTask = nil
            localCompositionChoices = []
            activeCompositionPreviewID = nil
            selectedCompositionPreviewID = nil
            compositionPreviewPresentation = nil
            localCompositionExplanation = ""
            localCompositionIntent = nil
            localCompositionAim = nil
            localCompositionAimPoint = nil
        }
    }
    private var targetPinGeneration: UInt64 = 0 {
        didSet { postZoomRecovery.reset() }
    }
    @Published public var aiSessionState: AISessionState = .idle {
        didSet {
            switch aiSessionState {
            case .idle:
                visionEngine.isIdlePreviewMode = true
                localCompositionAim = nil
                localCompositionAimPoint = nil
                liveZoomVisualState.cancel(clearHighlight: true)
            case .done:
                visionEngine.isIdlePreviewMode = true
                localCompositionAim = nil
                localCompositionAimPoint = nil
                liveZoomVisualState.cancel(clearHighlight: true)
            default:
                visionEngine.isIdlePreviewMode = false
                if isShowingPhotographicStylePad {
                    isShowingPhotographicStylePad = false
                }
            }
            updateFrameProcessingConfiguration()
            if (oldValue == .capturing) != (aiSessionState == .capturing) {
                updateCameraHibernationState()
            }
        }
    }

    // MARK: - Published UI States (Persisted)
    @Published public var isCameraReady: Bool = false
    @Published public var hasCameraPermission: Bool = false
    @Published public private(set) var permissionSnapshot: AppPermissionSnapshot = AppPermissionSnapshot()
    @Published public var isShowingPermissionGate: Bool = false {
        didSet {
            if oldValue != isShowingPermissionGate {
                updateCameraHibernationState()
            }
        }
    }
    @Published public private(set) var isSteppingPermissionsSequentially: Bool = false
    private var permissionFlowTask: Task<Void, Never>? = nil
    private static let permissionOnboardingDoneKey = "hasCompletedPermissionOnboarding_v2"

    @Published public var activeCompositionRule: CompositionRule = .goldenRatio {
        didSet { UserDefaults.standard.set(activeCompositionRule.rawValue, forKey: "activeCompositionRule") }
    }
    /// Quy tắc bố cục cụ thể AI vừa chọn cho phiên hiện tại (không ghi đè lựa chọn trong Cài đặt của người dùng).
    @Published public private(set) var resolvedSessionCompositionRule: CompositionRule? = nil

    public var displayedSessionCompositionRule: CompositionRule {
        if let resolved = resolvedSessionCompositionRule, resolved != .dynamicAI {
            return resolved
        }
        return activeCompositionRule == .dynamicAI ? .goldenRatio : activeCompositionRule
    }
    // Mặc định luôn là màu tự nhiên của máy — không lưu Preset mặc định qua các lần mở app
    @Published public var isFilmSimulationActive: Bool = false {
        didSet {
            if !isFilmSimulationActive {
                cancelTimedFilmPreview()
                isColorAppliedByAI = false
                let targetPreset: FilmPreset = (!activeProSoftwareWB.isIdentity || !filmTuning.isIdentity || !effectivePhotographicStyle.isIdentity || !effectiveVintageLightLeak.isIdentity || effectiveVintageDateStampStyle.isEnabled) ? .proColorGrade : .standard
                if selectedFilmPreset != targetPreset {
                    selectedFilmPreset = targetPreset
                }
                currentAIColorParams = nil
                geminiColorRecipe = nil
            }
            MechanicalShutterEngine.shared.activeFilmPreset = isFilmSimulationActive ? selectedFilmPreset : .standard
            if isFilmSimulationActive {
                triggerTimedFilmPreview()
            } else {
                pushLiveColorStateFastToPreview()
            }
        }
    }
    @Published public var selectedFilmPreset: FilmPreset = .standard {
        didSet {
            MechanicalShutterEngine.shared.activeFilmPreset = isFilmSimulationActive ? selectedFilmPreset : .standard
            if isFilmSimulationActive && selectedFilmPreset != .standard && selectedFilmPreset != .proColorGrade {
                triggerTimedFilmPreview()
            } else {
                pushLiveColorStateFastToPreview()
            }
        }
    }
    /// Cửa sổ xem thử trực tiếp ngắn (~3.2s) khi chọn/tinh chỉnh màu phim.
    /// Sau vài giây xem trước, khung ngắm trả về AVCaptureVideoPreviewLayer gốc mượt 60 FPS không gây lag,
    /// còn ảnh chụp thực tế luôn được áp đầy đủ công thức giả lập phim sau khi chụp.
    @Published public var isLiveFilmPreviewWindowActive: Bool = false
    private var liveFilmPreviewTimerTask: Task<Void, Never>? = nil
    private var isSilentBackgroundLightLeakRotation: Bool = false

    public var shouldShowLiveFilmPreview: Bool {
        isFilmSimulationActive
            && selectedFilmPreset != .standard
            && selectedFilmPreset != .proColorGrade
            && isLiveFilmPreviewWindowActive
    }

    public var livePreviewFilmTuning: FilmSimulationTuning {
        isLiveFilmPreviewWindowActive ? filmTuning : .neutral
    }

    public var livePreviewVintageLightLeak: VintageLightLeakConfig {
        isLiveFilmPreviewWindowActive ? effectiveVintageLightLeak : .off
    }

    public func triggerTimedFilmPreview(duration: TimeInterval = 3.2) {
        let hasPreviewableLook =
            (isFilmSimulationActive && selectedFilmPreset != .standard && selectedFilmPreset != .proColorGrade)
            || !filmTuning.isIdentity
            || !effectiveVintageLightLeak.isIdentity
        guard hasPreviewableLook else {
            cancelTimedFilmPreview()
            return
        }
        if !isLiveFilmPreviewWindowActive {
            isLiveFilmPreviewWindowActive = true
        }
        pushLiveColorStateFastToPreview()
        liveFilmPreviewTimerTask?.cancel()
        let nanos = UInt64(max(0.8, duration) * 1_000_000_000.0)
        liveFilmPreviewTimerTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.isLiveFilmPreviewWindowActive = false
            self.liveFilmPreviewTimerTask = nil
            self.pushLiveColorStateFastToPreview()
        }
    }

    public func cancelTimedFilmPreview() {
        liveFilmPreviewTimerTask?.cancel()
        liveFilmPreviewTimerTask = nil
        if isLiveFilmPreviewWindowActive {
            isLiveFilmPreviewWindowActive = false
        }
    }
    private var isColorAppliedByAI: Bool = false

    /// Trạng thái Photographic Styles 2D Control Pad (mặc định Tiêu chuẩn khi khởi chạy; lưu bộ nhớ theo từng preset trong phiên).
    private var photographicStyleMemory: [PhotographicStylePreset: PhotographicStyleState] = [:]
    /// Trạng thái bảng màu tức thời (bao gồm cả tọa độ đang giữ/kéo ngón tay trên Pad chưa nhả) để ngăn hiện tượng giật nháy màu khi giữ tay.
    public var activeInteractivePhotographicStyle: PhotographicStyleState {
        pendingInteractivePhotographicStyle ?? photographicStyle
    }
    /// Tự động đưa về `.standard` khi đang ở chế độ Video, chụp RAW DNG hoặc người dùng đang nhấn giữ so sánh ảnh gốc.
    public var effectivePhotographicStyle: PhotographicStyleState {
        if captureMode.isVideo || selectedPhotoFormat == .dng || isHoldingCompareOriginalStyle {
            return .standard
        }
        return activeInteractivePhotographicStyle
    }
    public var effectiveVintageLightLeak: VintageLightLeakConfig {
        (captureMode.isVideo || selectedPhotoFormat == .dng) ? .off : vintageLightLeak
    }
    public var effectiveVintageDateStampStyle: VintageDateStampStyle {
        (captureMode.isVideo || selectedPhotoFormat == .dng) ? .off : vintageDateStampStyle
    }
    /// Trạng thái HUD tách rời & bộ theo dõi xoay ngang (không gây re-diff CameraMainView khi kéo 120Hz).
    public let liveStyleHUD = PhotographicStyleLiveHUDState()
    public let styleOrientationMonitor = PhotographicStyleOrientationMonitor()
    private var pendingInteractivePhotographicStyle: PhotographicStyleState? = nil

    @Published public var photographicStyle: PhotographicStyleState = .standard {
        didSet {
            pendingInteractivePhotographicStyle = nil
            photographicStyleMemory[photographicStyle.preset] = photographicStyle
            liveStyleHUD.sync(from: photographicStyle)
            FilmFilterEngine.shared.activePhotographicStyle = effectivePhotographicStyle
            syncProColorPassthroughPreset()
            pushLiveColorStateFastToPreview()
        }
    }
    @Published public var isHoldingCompareOriginalStyle: Bool = false {
        didSet {
            guard isHoldingCompareOriginalStyle != oldValue else { return }
            FilmFilterEngine.shared.activePhotographicStyle = effectivePhotographicStyle
            pushLiveColorStateFastToPreview()
        }
    }
    @Published public var savedPhotographicRecipes: [PhotographicStyleCustomRecipe] = PhotographicStyleRecipeStore.loadUserRecipes()
    @Published public var isShowingPhotographicStylePad: Bool = false {
        didSet {
            if isShowingPhotographicStylePad {
                if isShowingFilmDrawer { isShowingFilmDrawer = false }
                if isFunctionDrawerOpen { isFunctionDrawerOpen = false }
                liveStyleHUD.sync(from: photographicStyle)
                styleOrientationMonitor.start()
            } else {
                commitInteractivePhotographicStyle()
                styleOrientationMonitor.stop()
                if activePhotographicStyleAxis != .none {
                    activePhotographicStyleAxis = .none
                }
                if isHoldingCompareOriginalStyle {
                    isHoldingCompareOriginalStyle = false
                }
                cancelPhotographicStyleSwipe()
            }
        }
    }
    @Published public var activePhotographicStyleAxis: PhotographicStyleActiveAxis = .none
    @Published public var photographicStyleSplit: PhotographicStyleSplitTransition = .inactive
    private let photographicStyleSwipeAnimator = PhotographicStyleSwipeAnimator()

    public func photographicStyleState(for preset: PhotographicStylePreset) -> PhotographicStyleState {
        photographicStyleMemory[preset] ?? PhotographicStyleState.defaultState(for: preset)
    }

    public func selectPhotographicStylePreset(_ preset: PhotographicStylePreset) {
        cancelPhotographicStyleSwipe()
        photographicStyle = photographicStyleState(for: preset)
    }

    public func updatePhotographicStyleSplit(_ split: PhotographicStyleSplitTransition) {
        photographicStyleSwipeAnimator.cancel()
        photographicStyleSplit = split
        liveStyleHUD.sync(from: split.isActive ? split.dominantStyle : photographicStyle)
        previewContainerView?.updatePhotographicStyleSplit(split)
    }

    public func cancelPhotographicStyleSwipe() {
        photographicStyleSwipeAnimator.cancel()
        if photographicStyleSplit.isActive {
            photographicStyleSplit = .inactive
            liveStyleHUD.sync(from: photographicStyle)
            previewContainerView?.updatePhotographicStyleSplit(.inactive)
        }
    }

    /// Trượt nốt ranh chia đôi GPU (60/120 FPS) về sát mép 0.0 hoặc 1.0 sau khi nhả tay rồi chốt phong cách mới.
    public func finishPhotographicStyleSwipe(
        from split: PhotographicStyleSplitTransition,
        targetSplitPosition: Float,
        isSwipingToNext: Bool,
        commitPreset: PhotographicStylePreset?
    ) {
        let distance = abs(targetSplitPosition - split.splitPosition)
        let duration = max(0.10, min(0.24, Double(distance) * 0.28))
        if commitPreset != nil {
            haptics.triggerSelectionChange()
        }
        photographicStyleSwipeAnimator.start(
            from: split,
            targetSplit: targetSplitPosition,
            isSwipingToNext: isSwipingToNext,
            duration: duration,
            onStep: { [weak self] stepSplit in
                guard let self else { return }
                self.photographicStyleSplit = stepSplit
                self.liveStyleHUD.sync(from: stepSplit.dominantStyle)
                self.previewContainerView?.updatePhotographicStyleSplit(stepSplit)
            },
            onComplete: { [weak self] in
                guard let self else { return }
                if let commitPreset {
                    self.photographicStyle = self.photographicStyleState(for: commitPreset)
                }
                self.photographicStyleSplit = .inactive
                self.previewContainerView?.updatePhotographicStyleSplit(.inactive)
            }
        )
    }

    @discardableResult
    public func stepPhotographicStylePreset(by delta: Int) -> Bool {
        let all = PhotographicStylePreset.allCases
        guard let currentIndex = all.firstIndex(of: photographicStyle.preset) else { return false }
        let nextIndex = currentIndex + delta
        guard nextIndex >= 0 && nextIndex < all.count else { return false }
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            selectPhotographicStylePreset(all[nextIndex])
        }
        return true
    }

    public func updatePhotographicStyle(tone: Float, color: Float) {
        var next = photographicStyle
        next.tone = tone.isFinite ? max(-1.0, min(1.0, tone)) : 0.0
        next.color = color.isFinite ? max(-1.0, min(1.0, color)) : 0.0
        photographicStyle = next
    }

    public func updatePhotographicStyle(palette: Float) {
        var next = photographicStyle
        next.palette = palette.isFinite ? max(0.0, min(1.0, palette)) : 1.0
        photographicStyle = next
    }

    /// Đường dẫn siêu mượt 120Hz khi đang kéo tay trên Pad 2D / thanh Palette:
    /// đẩy trực tiếp sang Metal GPU (<0.005ms) + chỉ cập nhật HUD/icon tách rời, không re-diff toàn bộ CameraMainView.
    public func updatePhotographicStyleInteractive(tone: Float? = nil, color: Float? = nil, palette: Float? = nil) {
        let current = pendingInteractivePhotographicStyle ?? photographicStyle
        var next = current
        if let tone {
            next.tone = tone.isFinite ? max(-1.0, min(1.0, tone)) : 0.0
        }
        if let color {
            next.color = color.isFinite ? max(-1.0, min(1.0, color)) : 0.0
        }
        if let palette {
            next.palette = palette.isFinite ? max(0.0, min(1.0, palette)) : 1.0
        }
        if pendingInteractivePhotographicStyle != nil,
           abs(next.tone - current.tone) < 0.0004,
           abs(next.color - current.color) < 0.0004,
           abs(next.palette - current.palette) < 0.0004 {
            return
        }
        pendingInteractivePhotographicStyle = next
        photographicStyleMemory[next.preset] = next
        if !liveStyleHUD.isInteracting {
            liveStyleHUD.isInteracting = true
        }
        liveStyleHUD.sync(from: next)

        let effective = effectivePhotographicStyle
        FilmFilterEngine.shared.activePhotographicStyle = effective
        previewContainerView?.pushLiveColorStateFast(
            isFilmActive: shouldShowLiveFilmPreview,
            preset: selectedFilmPreset,
            intensity: Float(filmSimulationIntensity),
            softwareWB: activeProSoftwareWB,
            filmTuning: livePreviewFilmTuning,
            photographicStyle: effective,
            lightLeak: livePreviewVintageLightLeak
        )
    }

    /// Chốt trạng thái 1 lần duy nhất khi nhả ngón tay sau khi kéo mượt trên Bảng màu.
    public func commitInteractivePhotographicStyle() {
        if liveStyleHUD.isInteracting {
            liveStyleHUD.isInteracting = false
        }
        guard let pending = pendingInteractivePhotographicStyle else { return }
        pendingInteractivePhotographicStyle = nil
        if photographicStyle != pending {
            photographicStyle = pending
        } else {
            liveStyleHUD.sync(from: photographicStyle)
        }
    }

    /// Chỉ đặt lại preset đang chọn về mặc định của chính nó (không xóa các preset khác trong phiên).
    public func resetActivePhotographicStylePreset() {
        haptics.triggerMedium()
        let reset = PhotographicStyleState.defaultState(for: photographicStyle.preset)
        photographicStyleMemory[photographicStyle.preset] = reset
        withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
            photographicStyle = reset
        }
    }

    /// Chạm đúp trên lưới 2D -> trả (Tone, Color) về mốc gốc (0, 0), giữ nguyên Preset & Palette hiện tại.
    public func resetPhotographicStyleAxesOnly() {
        var next = photographicStyle
        next.tone = next.preset.defaultTone
        next.color = next.preset.defaultColor
        photographicStyle = next
    }

    public func hasSessionEditsForPhotographicStyle(_ preset: PhotographicStylePreset) -> Bool {
        guard let stored = photographicStyleMemory[preset] else { return false }
        return stored.isModifiedFromPresetDefault
    }

    public func setPhotographicStyleHoldCompare(_ holding: Bool) {
        if holding && !isHoldingCompareOriginalStyle {
            haptics.triggerLight()
        }
        isHoldingCompareOriginalStyle = holding
    }

    /// Tăng/giảm chính xác từng bước (-10 / -1 / +1 / +10) khi người dùng chạm vào số trên Top HUD.
    public func nudgePhotographicStyle(toneDelta: Float = 0, colorDelta: Float = 0, paletteDelta: Float = 0) {
        var next = photographicStyle
        if toneDelta != 0 {
            next.tone = max(-1.0, min(1.0, next.tone + toneDelta))
        }
        if colorDelta != 0 {
            next.color = max(-1.0, min(1.0, next.color + colorDelta))
        }
        if paletteDelta != 0 {
            next.palette = max(0.0, min(1.0, next.palette + paletteDelta))
        }
        haptics.triggerSelectionChange()
        photographicStyle = next
    }

    /// Styles 3: Chọn chế độ Kết cấu (Chuẩn / Mịn da / Rạng rỡ / Film). Chọn Film tự bật Hạt phim nhưng vẫn cho tắt lẻ.
    public func selectPhotographicTextureMode(_ mode: PhotographicTextureMode) {
        var next = photographicStyle
        let previousMode = next.textureMode
        next.textureMode = mode
        if mode == .standard {
            next.textureIntensity = 0.0
        } else if previousMode == .standard || next.textureIntensity < 0.05 {
            next.textureIntensity = mode.defaultIntensity
        }
        if mode == .film && previousMode != .film {
            next.grainEnabled = true
        }
        haptics.triggerSelectionChange()
        photographicStyle = next
    }

    public func updatePhotographicTextureIntensity(_ intensity: Float) {
        var next = photographicStyle
        next.textureIntensity = intensity.isFinite ? max(0.0, min(1.0, intensity)) : 0.0
        photographicStyle = next
    }

    public func togglePhotographicGrain() {
        var next = photographicStyle
        next.grainEnabled.toggle()
        if next.grainEnabled && next.grainAmount < 0.05 {
            next.grainAmount = 0.36
        }
        haptics.triggerLight()
        photographicStyle = next
    }

    public func updatePhotographicGrain(amount: Float? = nil, size: Float? = nil) {
        var next = photographicStyle
        if let amount {
            next.grainAmount = amount.isFinite ? max(0.0, min(1.0, amount)) : 0.36
        }
        if let size {
            next.grainSize = size.isFinite ? max(0.7, min(1.8, size)) : 1.20
        }
        photographicStyle = next
    }

    public func saveCurrentPhotographicRecipe(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let s = photographicStyle
        var parts = [
            s.preset.displayName,
            "Tone \(s.toneDisplayText)",
            "Color \(s.colorDisplayText)",
            "Pal \(s.palettePercent)"
        ]
        if s.textureMode != .standard {
            parts.append("\(s.textureMode.displayName) \(s.texturePercent)")
        }
        if s.grainEnabled {
            parts.append("Hạt")
        }
        let recipe = PhotographicStyleCustomRecipe(
            name: trimmed,
            subtitle: parts.joined(separator: " · "),
            state: s,
            isBuiltIn: false
        )
        var updated = savedPhotographicRecipes
        updated.insert(recipe, at: 0)
        savedPhotographicRecipes = updated
        PhotographicStyleRecipeStore.saveUserRecipes(updated)
        haptics.triggerMedium()
    }

    public func deletePhotographicRecipe(id: String) {
        let updated = savedPhotographicRecipes.filter { $0.id != id }
        savedPhotographicRecipes = updated
        PhotographicStyleRecipeStore.saveUserRecipes(updated)
        haptics.triggerLight()
    }

    public func applyPhotographicRecipe(_ recipe: PhotographicStyleCustomRecipe) {
        cancelPhotographicStyleSwipe()
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            photographicStyle = recipe.state
        }
    }

    // MARK: - Mechanical Camera Shutter Audio & CoreHaptics Proxies
    @Published public var mechanicalShutterProfile: MechanicalShutterProfile = MechanicalShutterEngine.shared.selectedProfile {
        didSet { MechanicalShutterEngine.shared.selectedProfile = mechanicalShutterProfile }
    }
    @Published public var shutterSoundVolume: Float = MechanicalShutterEngine.shared.soundVolume {
        didSet { MechanicalShutterEngine.shared.soundVolume = shutterSoundVolume }
    }
    @Published public var mechanicalHapticIntensity: Float = MechanicalShutterEngine.shared.hapticIntensity {
        didSet { MechanicalShutterEngine.shared.hapticIntensity = mechanicalHapticIntensity }
    }
    @Published public var shutterRespectsSilentSwitch: Bool = MechanicalShutterEngine.shared.respectSilentSwitch {
        didSet { MechanicalShutterEngine.shared.respectSilentSwitch = shutterRespectsSilentSwitch }
    }
    @Published public var enableShutterHalfPressHaptic: Bool = MechanicalShutterEngine.shared.enableHalfPressHaptic {
        didSet { MechanicalShutterEngine.shared.enableHalfPressHaptic = enableShutterHalfPressHaptic }
    }
    @Published public var enableMechanicalDialTicks: Bool = MechanicalShutterEngine.shared.enableMechanicalDialTicks {
        didSet { MechanicalShutterEngine.shared.enableMechanicalDialTicks = enableMechanicalDialTicks }
    }

    public func previewMechanicalShutter(_ profile: MechanicalShutterProfile? = nil) {
        let p = profile ?? mechanicalShutterProfile
        mechanicalShutterProfile = p
        MechanicalShutterEngine.shared.firePreviewTest(profile: p)
    }

    // MARK: - Photobooth Studio Mode (Chụp 1–10 tấm · Chọn ảnh đẹp · Trang trí Sticker / AI Studio · Xuất 300 DPI)
    private static let photoboothPoseCueCatalog: [String] = [
        "Chữ V (Peace)",
        "Thả tim",
        "Nháy mắt",
        "Nghiêng đầu nhẹ",
        "Cười tự nhiên",
        "Tựa cằm",
        "Nhìn sang bên",
        "Tạo dáng tự do"
    ]

    @Published public var isPhotoboothModeActive: Bool = false {
        didSet {
            guard isPhotoboothModeActive != oldValue else { return }
            if isPhotoboothModeActive {
                if isShowingFilmDrawer { isShowingFilmDrawer = false }
                if isShowingPhotographicStylePad { isShowingPhotographicStylePad = false }
                if isFunctionDrawerOpen { isFunctionDrawerOpen = false }
                if isProPhotoModeEnabled { isProPhotoModeEnabled = false }
                if isWindowedZoomActive { isWindowedZoomActive = false }
                if isHorizonLockEnabled { isHorizonLockEnabled = false }
                if aiSessionState.isSessionActive { cancelAISession() }
                // Tạm tắt Live Photo khi vào Photobooth (giữ nguyên cài đặt UserDefaults của người dùng và khôi phục khi thoát)
                if photoboothSavedLivePhotoEnabled == nil {
                    photoboothSavedLivePhotoEnabled = isLivePhotoEnabled
                }
                cameraService.setLivePhotoCaptureEnabled(false)
                cameraService.setPhotoboothHorizonRotation(
                    enabled: true,
                    fallbackAngle: photoboothPhysicalOrientation.captureVideoRotationAngle(isFrontCamera: isFrontCamera)
                )
                startPhotoboothOrientationObserver()
                ensurePhotoboothSlotArraySize()
                if photoboothCapturedTakes.isEmpty && photoboothFilledCount == 0 {
                    PhotoboothTimelapseRecorder.shared.resetAll()
                    photoboothActiveRecordingTakeID = UUID()
                }
            } else {
                cleanupPhotoboothStateOnExit()
            }
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var isShowingPhotoboothEditor: Bool = false {
        didSet {
            if !isShowingPhotoboothEditor && isPhotoboothModeActive {
                PhotoboothLiveBackdropEngine.shared.resetTemporalHistory()
                // Theo dõi camera wake từ DeepFreeze để nút chụp không bị bỏ qua im lặng sau khi bấm Chụp lại
                if !isCameraReady && !cameraService.isAnySessionRunning {
                    photoboothIsWaitingCameraResume = true
                    startPhotoboothCameraResumeWatcher()
                } else {
                    photoboothIsWaitingCameraResume = false
                }
            }
            updateCameraHibernationState()
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var isPhotoboothLiveFramePickerOpen: Bool = false
    @Published public var isPhotoboothBackdropTrayOpen: Bool = false
    @Published public var photoboothLiveBackdrop: PhotoboothStudioBackdrop = .original {
        didSet {
            let active = isPhotoboothModeActive && !isShowingPhotoboothEditor && !isCameraHibernating && !captureMode.isVideo
            PhotoboothLiveBackdropEngine.shared.configure(isActive: active, backdrop: photoboothLiveBackdrop)
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var photoboothProcessingBackdropTakeIDs: Set<UUID> = []
    @Published public var photoboothTimer: PhotoboothTimerOption = .sec6
    @Published public var photoboothCapturePoolMode: PhotoboothCapturePoolMode = .plusTwo
    @Published public var photoboothCapturedTakes: [PhotoboothCaptureTake] = []
    @Published public var photoboothSelectedTakeIDs: [UUID?] = Array(repeating: nil, count: 4)
    @Published public var photoboothSlots: [PhotoboothSlotPhoto?] = Array(repeating: nil, count: 4)
    @Published public var photoboothActiveSlotIndex: Int = 0 {
        didSet { updateFrameProcessingConfiguration() }
    }
    @Published public var photoboothActiveRecordingTakeID: UUID = UUID() {
        didSet { updateFrameProcessingConfiguration() }
    }
    @Published public var photoboothRetakeTargetSlotIndex: Int? = nil {
        didSet { updateFrameProcessingConfiguration() }
    }
    @Published public var photoboothCountdownRemaining: Int = 0
    @Published public var isPhotoboothSequenceRunning: Bool = false {
        didSet {
            if isPhotoboothSequenceRunning {
                isPhotoboothLiveFramePickerOpen = false
                isPhotoboothBackdropTrayOpen = false
            }
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var photoboothFlashBlink: Bool = false
    @Published public var photoboothStripConfig: PhotoboothStripConfig = PhotoboothStripConfig()
    @Published public var photoboothPlacedStickers: [PlacedPhotoboothSticker] = []
    @Published public var isPhotoboothPoseCueEnabled: Bool = false {
        didSet {
            if !isPhotoboothPoseCueEnabled {
                photoboothCurrentPoseCue = nil
            }
        }
    }
    @Published public var photoboothCurrentPoseCue: String? = nil
    @Published public var isPhotoboothManualQuickReviewEnabled: Bool = true
    @Published public var photoboothPendingReviewTake: PhotoboothCaptureTake? = nil {
        didSet { updateFrameProcessingConfiguration() }
    }
    @Published public var photoboothIsWaitingCameraResume: Bool = false
    @Published public var photoboothEditorShouldStartOnSelection: Bool = false
    @Published public var photoboothHasAutoRankedCurrentPool: Bool = false
    @Published public var photoboothSlotsRevision: Int = 0
    @Published public var photoboothPhysicalOrientation: PhotoboothPhysicalOrientation = .portrait {
        didSet {
            guard photoboothPhysicalOrientation != oldValue else { return }
            PhotoboothLiveBackdropEngine.shared.setPhysicalOrientation(photoboothPhysicalOrientation)
            if isPhotoboothModeActive {
                cameraService.setPhotoboothHorizonRotation(
                    enabled: true,
                    fallbackAngle: photoboothPhysicalOrientation.captureVideoRotationAngle(isFrontCamera: isFrontCamera)
                )
            }
            updateFrameProcessingConfiguration()
        }
    }
    private var photoboothOrientationMotionToken: UUID? = nil
    private let photoboothOrientationLock = NSLock()
    private var photoboothLastGravityOrientation: PhotoboothPhysicalOrientation = .portrait
    private var photoboothLastOrientationCheckTime: CFTimeInterval = 0

    private var photoboothSavedLivePhotoEnabled: Bool? = nil
    private var isAwaitingPhotoboothShot: Bool = false {
        didSet {
            if isAwaitingPhotoboothShot != oldValue {
                updateFrameProcessingConfiguration()
            }
        }
    }
    private var isPhotoboothShotProcessing: Bool = false {
        didSet {
            if isPhotoboothShotProcessing != oldValue {
                updateFrameProcessingConfiguration()
            }
        }
    }
    private var photoboothPendingTakeIDForCapture: UUID? = nil
    private var photoboothPendingRetakeSlotForCapture: Int? = nil
    private var photoboothPendingReplacedTakeID: UUID? = nil
    private var photoboothSequenceTask: Task<Void, Never>? = nil
    private var photoboothRetakeResumeTask: Task<Void, Never>? = nil
    private var photoboothResumeWatchTask: Task<Void, Never>? = nil
    private var photoboothBackdropReprocessTasks: [UUID: Task<Void, Never>] = [:]

    public var photoboothTargetTakeCount: Int {
        if photoboothRetakeTargetSlotIndex != nil {
            return 1
        }
        return photoboothCapturePoolMode.targetTakeCount(for: photoboothStripConfig.layout)
    }

    public var photoboothFilledCount: Int {
        photoboothSlots.prefix(photoboothStripConfig.layout.slotCount).compactMap { $0 }.count
    }

    public var photoboothIsComplete: Bool {
        photoboothFilledCount >= photoboothStripConfig.layout.slotCount
    }

    public func selectPhotoboothFrameStyle(_ style: PhotoboothFrameStyle) {
        haptics.triggerSelectionChange()
        photoboothStripConfig.customBackgroundHex = nil
        photoboothStripConfig.frameStyle = style
    }

    public func selectPhotoboothLiveBackdrop(_ backdrop: PhotoboothStudioBackdrop) {
        haptics.triggerSelectionChange()
        photoboothLiveBackdrop = backdrop
    }

    public func togglePhotoboothBackdropTray() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            isPhotoboothBackdropTrayOpen.toggle()
            if isPhotoboothBackdropTrayOpen {
                isPhotoboothLiveFramePickerOpen = false
            }
        }
    }

    public func clearPhotoboothSelection() {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        photoboothSelectedTakeIDs = Array(repeating: nil, count: count)
        haptics.triggerSelectionChange()
        syncPhotoboothSlotsFromSelection()
    }

    public func setPhotoboothCapturePoolMode(_ mode: PhotoboothCapturePoolMode) {
        guard photoboothCapturePoolMode != mode else { return }
        cancelPhotoboothSequence()
        haptics.triggerSelectionChange()
        photoboothCapturePoolMode = mode
        updateFrameProcessingConfiguration()
    }

    public func togglePhotoboothPoseCue() {
        haptics.triggerSelectionChange()
        isPhotoboothPoseCueEnabled.toggle()
        if isPhotoboothPoseCueEnabled {
            let idx = photoboothCapturedTakes.count % Self.photoboothPoseCueCatalog.count
            photoboothCurrentPoseCue = Self.photoboothPoseCueCatalog[idx]
        } else {
            photoboothCurrentPoseCue = nil
        }
    }

    public func enterPhotoboothMode() {
        attemptFeature(.photobooth) {
            if isScreenCleanLiveModeEnabled {
                setScreenCleanLiveModeEnabled(false)
            }
            if captureMode.isVideo {
                selectCaptureMode(.photo)
            }
            haptics.triggerSelectionChange()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                isPhotoboothModeActive = true
            }
            // Mở sẵn bảng chọn Bố cục (4×1, 6 Cut, 2×2...) & Khung trước khi chụp để người dùng chọn ưng ý và đủ số ảnh ngay từ đầu
            if photoboothCapturedTakes.isEmpty && photoboothFilledCount == 0 {
                isPhotoboothLiveFramePickerOpen = true
            }
            Task { @MainActor in
                await PhotoboothAssetManager.shared.syncFeaturedPackIfWiFi()
            }
        }
    }

    public func exitPhotoboothMode() {
        cancelPhotoboothSequence()
        isShowingPhotoboothEditor = false
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            isPhotoboothModeActive = false
        }
    }

    private func startPhotoboothOrientationObserver() {
        stopPhotoboothOrientationObserver()
        photoboothOrientationLock.lock()
        photoboothLastGravityOrientation = photoboothPhysicalOrientation
        photoboothLastOrientationCheckTime = 0
        photoboothOrientationLock.unlock()

        photoboothOrientationMotionToken = DeviceMotionService.shared.subscribe { [weak self] sample in
            guard let self else { return }
            let now = CACurrentMediaTime()
            self.photoboothOrientationLock.lock()
            if now - self.photoboothLastOrientationCheckTime < 0.08 {
                self.photoboothOrientationLock.unlock()
                return
            }
            self.photoboothLastOrientationCheckTime = now
            let prev = self.photoboothLastGravityOrientation
            self.photoboothOrientationLock.unlock()

            let q = sample.deviceToWorld
            let g = q.inverse.act(SIMD3<Double>(0.0, 0.0, -1.0))
            guard g.x.isFinite, g.y.isFinite, g.z.isFinite else { return }
            let resolved = PhotoboothPhysicalOrientation.resolveFromGravity(
                gx: g.x, gy: g.y, gz: g.z, previous: prev
            )
            guard resolved != prev else { return }

            self.photoboothOrientationLock.lock()
            self.photoboothLastGravityOrientation = resolved
            self.photoboothOrientationLock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPhotoboothModeActive else { return }
                self.photoboothPhysicalOrientation = resolved
            }
        }
    }

    private func stopPhotoboothOrientationObserver() {
        if let token = photoboothOrientationMotionToken {
            DeviceMotionService.shared.unsubscribe(token)
            photoboothOrientationMotionToken = nil
        }
        photoboothOrientationLock.lock()
        photoboothLastGravityOrientation = .portrait
        photoboothOrientationLock.unlock()
        if photoboothPhysicalOrientation != .portrait {
            photoboothPhysicalOrientation = .portrait
        }
    }

    private func cleanupPhotoboothStateOnExit() {
        stopPhotoboothOrientationObserver()
        cameraService.setPhotoboothHorizonRotation(enabled: false, fallbackAngle: 90)
        cancelPhotoboothSequence()
        photoboothRetakeResumeTask?.cancel()
        photoboothRetakeResumeTask = nil
        photoboothResumeWatchTask?.cancel()
        photoboothResumeWatchTask = nil
        for (_, task) in photoboothBackdropReprocessTasks {
            task.cancel()
        }
        photoboothBackdropReprocessTasks.removeAll()
        photoboothProcessingBackdropTakeIDs.removeAll()
        isPhotoboothLiveFramePickerOpen = false
        isPhotoboothBackdropTrayOpen = false
        photoboothLiveBackdrop = .original
        PhotoboothLiveBackdropEngine.shared.releaseResources()
        photoboothRetakeTargetSlotIndex = nil
        photoboothPendingReviewTake = nil
        photoboothCurrentPoseCue = nil
        photoboothIsWaitingCameraResume = false
        photoboothHasAutoRankedCurrentPool = false
        photoboothPendingTakeIDForCapture = nil
        photoboothPendingRetakeSlotForCapture = nil
        photoboothPendingReplacedTakeID = nil
        isPhotoboothShotProcessing = false

        // Giải phóng triệt để toàn bộ ảnh chụp thô trong kho Photobooth, khung timelapse và bộ đệm mask nền
        let count = photoboothStripConfig.layout.slotCount
        photoboothCapturedTakes.removeAll()
        photoboothSelectedTakeIDs = Array(repeating: nil, count: count)
        photoboothSlots = Array(repeating: nil, count: count)
        photoboothPlacedStickers.removeAll()
        photoboothActiveSlotIndex = 0
        photoboothSlotsRevision &+= 1
        PhotoboothTimelapseRecorder.shared.resetAll()
        PhotoboothAssetManager.shared.clearCaches()
        PhotoboothColorGradingEngine.clearCaches()
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()

        // Khôi phục trạng thái Live Photo trước khi vào Photobooth
        if let savedLive = photoboothSavedLivePhotoEnabled {
            photoboothSavedLivePhotoEnabled = nil
            let effectiveLive = savedLive && selectedPhotoFormat != .dng && !isDirectRAWEnabled
            cameraService.setLivePhotoCaptureEnabled(effectiveLive)
        }
    }

    public func selectPhotoboothLayout(_ layout: PhotoboothLayout) {
        cancelPhotoboothSequence()
        haptics.triggerSelectionChange()
        photoboothStripConfig.layout = layout
        ensurePhotoboothSlotArraySize()
        // Nếu đã có sẵn kho ảnh chụp, tự động điền các ô trống mới phát sinh khi đổi sang bố cục nhiều khung hơn
        if !photoboothCapturedTakes.isEmpty {
            let assigned = Set(photoboothSelectedTakeIDs.compactMap { $0 })
            var unused = photoboothCapturedTakes.filter { !assigned.contains($0.id) }
            for idx in 0..<photoboothSelectedTakeIDs.count where photoboothSelectedTakeIDs[idx] == nil {
                guard !unused.isEmpty else { break }
                photoboothSelectedTakeIDs[idx] = unused.removeFirst().id
            }
        }
        syncPhotoboothSlotsFromSelection()
    }

    public func cyclePhotoboothTimer() {
        haptics.triggerSelectionChange()
        let all = PhotoboothTimerOption.allCases
        if let idx = all.firstIndex(of: photoboothTimer) {
            photoboothTimer = all[(idx + 1) % all.count]
        }
    }

    private func ensurePhotoboothSlotArraySize() {
        let count = photoboothStripConfig.layout.slotCount
        if photoboothSelectedTakeIDs.count < count {
            photoboothSelectedTakeIDs.append(contentsOf: Array(repeating: nil, count: count - photoboothSelectedTakeIDs.count))
        } else if photoboothSelectedTakeIDs.count > count {
            photoboothSelectedTakeIDs = Array(photoboothSelectedTakeIDs.prefix(count))
        }
        if photoboothSlots.count < count {
            photoboothSlots.append(contentsOf: Array(repeating: nil, count: count - photoboothSlots.count))
        } else if photoboothSlots.count > count {
            photoboothSlots = Array(photoboothSlots.prefix(count))
        }
        photoboothActiveSlotIndex = min(photoboothActiveSlotIndex, max(0, count - 1))
        if let retakeIdx = photoboothRetakeTargetSlotIndex {
            if retakeIdx >= count {
                photoboothRetakeTargetSlotIndex = nil
            } else {
                photoboothActiveSlotIndex = retakeIdx
                return
            }
        }
        if let nextEmpty = photoboothSlots.firstIndex(where: { $0 == nil }) {
            photoboothActiveSlotIndex = nextEmpty
        }
    }

    public func syncPhotoboothSlotsFromSelection() {
        let count = photoboothStripConfig.layout.slotCount
        if photoboothSelectedTakeIDs.count < count {
            photoboothSelectedTakeIDs.append(contentsOf: Array(repeating: nil, count: count - photoboothSelectedTakeIDs.count))
        } else if photoboothSelectedTakeIDs.count > count {
            photoboothSelectedTakeIDs = Array(photoboothSelectedTakeIDs.prefix(count))
        }
        let takesByID: [UUID: PhotoboothCaptureTake] = Dictionary(
            uniqueKeysWithValues: photoboothCapturedTakes.map { ($0.id, $0) }
        )
        var rebuilt: [PhotoboothSlotPhoto?] = Array(repeating: nil, count: count)
        for i in 0..<count {
            if let tid = photoboothSelectedTakeIDs[i], let take = takesByID[tid] {
                rebuilt[i] = take.toSlotPhoto()
            } else if i < photoboothSlots.count, let legacy = photoboothSlots[i], legacy.takeID == nil {
                rebuilt[i] = legacy
            } else {
                photoboothSelectedTakeIDs[i] = nil
            }
        }
        photoboothSlots = rebuilt
        if let retakeIdx = photoboothRetakeTargetSlotIndex, retakeIdx < count {
            photoboothActiveSlotIndex = retakeIdx
        } else if let nextEmpty = rebuilt.firstIndex(where: { $0 == nil }) {
            photoboothActiveSlotIndex = nextEmpty
        } else {
            photoboothActiveSlotIndex = min(photoboothActiveSlotIndex, max(0, count - 1))
        }
        photoboothSlotsRevision &+= 1
        updateFrameProcessingConfiguration()
    }

    public func assignTakeToPhotoboothSlot(takeID: UUID, slotIndex: Int) {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        guard slotIndex >= 0 && slotIndex < count,
              photoboothCapturedTakes.contains(where: { $0.id == takeID }) else { return }
        if let existingIdx = photoboothSelectedTakeIDs.firstIndex(of: takeID) {
            if existingIdx == slotIndex { return }
            let previousAtTarget = photoboothSelectedTakeIDs[slotIndex]
            photoboothSelectedTakeIDs[slotIndex] = takeID
            photoboothSelectedTakeIDs[existingIdx] = previousAtTarget
        } else {
            photoboothSelectedTakeIDs[slotIndex] = takeID
        }
        haptics.triggerSelectionChange()
        syncPhotoboothSlotsFromSelection()
    }

    public func toggleTakeInPhotoboothSelection(takeID: UUID, focusedSlotIndex: Int?) {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        guard photoboothCapturedTakes.contains(where: { $0.id == takeID }) else { return }

        // Chạm vào ảnh đã chọn -> bỏ chọn gọn gàng để dễ thao tác (không tự ý tráo chỗ gây rối)
        if let existingIdx = photoboothSelectedTakeIDs.firstIndex(of: takeID) {
            photoboothSelectedTakeIDs[existingIdx] = nil
            haptics.triggerSelectionChange()
            syncPhotoboothSlotsFromSelection()
            return
        }

        if let focused = focusedSlotIndex, focused >= 0 && focused < count, photoboothSelectedTakeIDs[focused] == nil {
            photoboothSelectedTakeIDs[focused] = takeID
        } else if let firstEmpty = photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil }) {
            photoboothSelectedTakeIDs[firstEmpty] = takeID
        } else if let focused = focusedSlotIndex, focused >= 0 && focused < count {
            photoboothSelectedTakeIDs[focused] = takeID
        } else if count > 0 {
            photoboothSelectedTakeIDs[count - 1] = takeID
        }
        haptics.triggerSelectionChange()
        syncPhotoboothSlotsFromSelection()
    }

    public func swapPhotoboothSlots(_ indexA: Int, _ indexB: Int) {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        guard indexA >= 0 && indexA < count && indexB >= 0 && indexB < count && indexA != indexB else { return }
        photoboothSelectedTakeIDs.swapAt(indexA, indexB)
        haptics.triggerSelectionChange()
        syncPhotoboothSlotsFromSelection()
    }

    public func applyPhotoboothSelectedTakeIDs(_ ids: [UUID]) {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        let validSet = Set(photoboothCapturedTakes.map { $0.id })
        var nextSelection: [UUID?] = Array(repeating: nil, count: count)
        var cursor = 0
        for id in ids where validSet.contains(id) && cursor < count {
            if !nextSelection.contains(id) {
                nextSelection[cursor] = id
                cursor += 1
            }
        }
        photoboothSelectedTakeIDs = nextSelection
        syncPhotoboothSlotsFromSelection()
    }

    public func updatePhotoboothTakeQualityScores(_ scoresByTakeID: [UUID: PhotoboothTakeQualityScore]) {
        guard !scoresByTakeID.isEmpty else { return }
        var changed = false
        for i in photoboothCapturedTakes.indices {
            let id = photoboothCapturedTakes[i].id
            if let score = scoresByTakeID[id], photoboothCapturedTakes[i].quality != score {
                photoboothCapturedTakes[i].quality = score
                changed = true
            }
        }
        if changed {
            syncPhotoboothSlotsFromSelection()
        }
    }

    public func updatePhotoboothTake(_ takeID: UUID, mutate: (inout PhotoboothCaptureTake) -> Void) {
        guard let idx = photoboothCapturedTakes.firstIndex(where: { $0.id == takeID }) else { return }
        mutate(&photoboothCapturedTakes[idx])
        syncPhotoboothSlotsFromSelection()
    }

    public func toggleMirrorPhotoboothSlot(at slotIndex: Int) {
        ensurePhotoboothSlotArraySize()
        guard slotIndex >= 0 && slotIndex < photoboothSlots.count else { return }
        if let tid = photoboothSelectedTakeIDs[slotIndex] {
            updatePhotoboothTake(tid) { $0.isMirrored.toggle() }
            haptics.triggerSelectionChange()
        } else if var slot = photoboothSlots[slotIndex] {
            slot.isMirrored.toggle()
            photoboothSlots[slotIndex] = slot
            photoboothSlotsRevision &+= 1
            haptics.triggerSelectionChange()
        }
    }

    public func updatePhotoboothSlotCrop(at slotIndex: Int, offsetX: CGFloat, offsetY: CGFloat, zoomScale: CGFloat) {
        ensurePhotoboothSlotArraySize()
        guard slotIndex >= 0 && slotIndex < photoboothSlots.count else { return }
        let cx = min(1.0, max(-1.0, offsetX))
        let cy = min(1.0, max(-1.0, offsetY))
        let zs = min(2.0, max(1.0, zoomScale))
        if let tid = photoboothSelectedTakeIDs[slotIndex] {
            updatePhotoboothTake(tid) { take in
                take.cropOffsetX = cx
                take.cropOffsetY = cy
                take.zoomScale = zs
            }
        } else if var slot = photoboothSlots[slotIndex] {
            slot.cropOffsetX = cx
            slot.cropOffsetY = cy
            slot.zoomScale = zs
            photoboothSlots[slotIndex] = slot
            photoboothSlotsRevision &+= 1
        }
    }

    public func removePhotoboothTake(_ takeID: UUID) {
        photoboothCapturedTakes.removeAll { $0.id == takeID }
        for i in photoboothSelectedTakeIDs.indices where photoboothSelectedTakeIDs[i] == takeID {
            photoboothSelectedTakeIDs[i] = nil
        }
        if photoboothPendingReviewTake?.id == takeID {
            photoboothPendingReviewTake = nil
        }
        PhotoboothTimelapseRecorder.shared.clearTake(takeID)
        syncPhotoboothSlotsFromSelection()
    }

    public func keepPendingPhotoboothTake(autoOpenEditor: Bool = true) {
        guard photoboothPendingReviewTake != nil else { return }
        let wasRetake = (photoboothPendingRetakeSlotForCapture != nil)
        photoboothPendingReviewTake = nil
        photoboothPendingRetakeSlotForCapture = nil
        photoboothPendingReplacedTakeID = nil
        photoboothRetakeTargetSlotIndex = nil
        haptics.triggerSelectionChange()
        guard autoOpenEditor else { return }
        let targetCount = photoboothCapturePoolMode.targetTakeCount(for: photoboothStripConfig.layout)
        if wasRetake || photoboothCapturedTakes.count >= targetCount {
            openPhotoboothEditor()
        }
    }

    public func retryPendingPhotoboothTake() {
        guard let pending = photoboothPendingReviewTake else { return }
        let retakeSlot = photoboothPendingRetakeSlotForCapture
        let previousTakeID = photoboothPendingReplacedTakeID
        photoboothPendingReviewTake = nil
        photoboothPendingRetakeSlotForCapture = nil
        // Hoàn tác tấm vừa chụp khỏi kho và khôi phục trạng thái trước đó nếu đang chụp lại 1 khung
        photoboothCapturedTakes.removeAll { $0.id == pending.id }
        for i in photoboothSelectedTakeIDs.indices where photoboothSelectedTakeIDs[i] == pending.id {
            photoboothSelectedTakeIDs[i] = nil
        }
        PhotoboothTimelapseRecorder.shared.clearTake(pending.id)
        if let retakeSlot {
            if retakeSlot >= 0 && retakeSlot < photoboothSelectedTakeIDs.count {
                photoboothSelectedTakeIDs[retakeSlot] = previousTakeID
            }
            photoboothRetakeTargetSlotIndex = retakeSlot
            photoboothActiveSlotIndex = retakeSlot
        }
        photoboothActiveRecordingTakeID = UUID()
        haptics.triggerSelectionChange()
        syncPhotoboothSlotsFromSelection()
    }

    private func startPhotoboothCameraResumeWatcher() {
        photoboothResumeWatchTask?.cancel()
        photoboothResumeWatchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<45 {
                guard !Task.isCancelled, self.isPhotoboothModeActive else { return }
                if (self.isCameraReady || self.cameraService.isAnySessionRunning) && !self.isCameraHibernating {
                    self.photoboothIsWaitingCameraResume = false
                    return
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            if !Task.isCancelled {
                self.photoboothIsWaitingCameraResume = false
            }
        }
    }

    public func startPhotoboothCaptureOrSequence() {
        guard isPhotoboothModeActive else { return }
        if isPhotoboothSequenceRunning {
            cancelPhotoboothSequence()
            return
        }
        // Nếu người dùng đang ở bảng xem nhanh "Giữ / Chụp lại" và bấm tiếp nút chụp, tự động giữ ảnh đó để chụp tiếp mượt mà
        if photoboothPendingReviewTake != nil {
            keepPendingPhotoboothTake(autoOpenEditor: false)
        }

        // Sau khi đóng Editor để Chụp lại, camera thức dậy từ DeepFreeze bất đồng bộ: đợi gọn tối đa 2.5s rồi tự chụp thay vì bỏ qua im lặng
        let cameraReadyNow = (isCameraReady || cameraService.isAnySessionRunning) && !isCameraHibernating && pendingCaptureMode == nil
        if !cameraReadyNow {
            photoboothIsWaitingCameraResume = true
            photoboothRetakeResumeTask?.cancel()
            photoboothRetakeResumeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for _ in 0..<42 {
                    guard !Task.isCancelled, self.isPhotoboothModeActive, !self.isShowingPhotoboothEditor else {
                        self.photoboothIsWaitingCameraResume = false
                        return
                    }
                    if (self.isCameraReady || self.cameraService.isAnySessionRunning)
                        && !self.isCameraHibernating
                        && self.pendingCaptureMode == nil {
                        self.photoboothIsWaitingCameraResume = false
                        self.executePhotoboothCaptureOrSequenceNow()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                guard !Task.isCancelled else { return }
                self.photoboothIsWaitingCameraResume = false
                self.showHUDNotice("Camera đang khởi động lại, vui lòng bấm chụp lại.")
            }
            return
        }

        executePhotoboothCaptureOrSequenceNow()
    }

    private func executePhotoboothCaptureOrSequenceNow() {
        ensurePhotoboothSlotArraySize()
        let isSingleRetake = (photoboothRetakeTargetSlotIndex != nil)
        let targetTakes = photoboothCapturePoolMode.targetTakeCount(for: photoboothStripConfig.layout)

        if !isSingleRetake && photoboothCapturedTakes.count >= targetTakes {
            resetPhotoboothSession()
        }

        if photoboothTimer == .manual {
            if isPhotoboothPoseCueEnabled {
                let cueIdx = photoboothCapturedTakes.count % Self.photoboothPoseCueCatalog.count
                photoboothCurrentPoseCue = Self.photoboothPoseCueCatalog[cueIdx]
            }
            _ = triggerSinglePhotoboothShot()
            return
        }

        isPhotoboothSequenceRunning = true
        photoboothSequenceTask?.cancel()
        photoboothSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let targetSessionCount = isSingleRetake
                ? (self.photoboothCapturedTakes.count + 1)
                : self.photoboothCapturePoolMode.targetTakeCount(for: self.photoboothStripConfig.layout)

            while self.isPhotoboothSequenceRunning && !Task.isCancelled {
                if self.photoboothCapturedTakes.count >= targetSessionCount {
                    break
                }
                let nextSlotIdx: Int
                if let retakeIdx = self.photoboothRetakeTargetSlotIndex {
                    nextSlotIdx = retakeIdx
                } else {
                    nextSlotIdx = min(
                        self.photoboothStripConfig.layout.slotCount - 1,
                        self.photoboothCapturedTakes.count
                    )
                }
                let takeID = UUID()
                self.photoboothActiveRecordingTakeID = takeID
                self.photoboothActiveSlotIndex = nextSlotIdx
                if self.photoboothCapturedTakes.count < self.photoboothStripConfig.layout.slotCount || isSingleRetake {
                    PhotoboothTimelapseRecorder.shared.clearSlot(nextSlotIdx)
                }

                if self.isPhotoboothPoseCueEnabled {
                    let cueIdx = self.photoboothCapturedTakes.count % Self.photoboothPoseCueCatalog.count
                    self.photoboothCurrentPoseCue = Self.photoboothPoseCueCatalog[cueIdx]
                }

                let secs = max(1, self.photoboothTimer.rawValue)
                for rem in stride(from: secs, through: 1, by: -1) {
                    guard !Task.isCancelled && self.isPhotoboothSequenceRunning else { return }
                    self.photoboothCountdownRemaining = rem
                    self.haptics.triggerCountdownTick(secondsLeft: rem)
                    try? await Task.sleep(nanoseconds: 950_000_000)
                }
                guard !Task.isCancelled && self.isPhotoboothSequenceRunning else { return }
                self.photoboothCountdownRemaining = 0

                var fired = self.triggerSinglePhotoboothShot()
                if !fired {
                    // Đợi nhẹ tối đa 600ms nếu pipeline vừa mới giải phóng
                    for _ in 0..<6 {
                        guard !Task.isCancelled && self.isPhotoboothSequenceRunning else { return }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        fired = self.triggerSinglePhotoboothShot()
                        if fired { break }
                    }
                }
                guard fired else {
                    self.isPhotoboothSequenceRunning = false
                    self.photoboothCountdownRemaining = 0
                    self.showHUDNotice("Camera đang bận, đã tạm dừng chuỗi chụp.")
                    return
                }

                // Đợi ảnh vừa chụp đi qua pipeline (tối đa ~4s) trước khi đếm nhịp kế tiếp
                var waitedMs = 0
                while (self.isAwaitingPhotoboothShot || self.isPhotoboothShotProcessing)
                        && waitedMs < 4000
                        && !Task.isCancelled
                        && self.isPhotoboothSequenceRunning {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    waitedMs += 80
                }
                guard !Task.isCancelled && self.isPhotoboothSequenceRunning else { return }
                if self.isAwaitingPhotoboothShot || self.isPhotoboothShotProcessing {
                    self.isAwaitingPhotoboothShot = false
                    self.isPhotoboothShotProcessing = false
                }
                if self.photoboothCapturedTakes.count >= targetSessionCount {
                    break
                }
                if self.isPhotoboothPoseCueEnabled {
                    let nextCueIdx = self.photoboothCapturedTakes.count % Self.photoboothPoseCueCatalog.count
                    self.photoboothCurrentPoseCue = Self.photoboothPoseCueCatalog[nextCueIdx]
                }
                try? await Task.sleep(nanoseconds: 650_000_000)
            }
            guard !Task.isCancelled else { return }
            self.isPhotoboothSequenceRunning = false
            self.photoboothCountdownRemaining = 0
            self.photoboothCurrentPoseCue = nil
            if isSingleRetake || self.photoboothCapturedTakes.count >= targetSessionCount {
                self.openPhotoboothEditor()
            }
        }
    }

    public func cancelPhotoboothSequence() {
        photoboothSequenceTask?.cancel()
        photoboothSequenceTask = nil
        photoboothRetakeResumeTask?.cancel()
        photoboothRetakeResumeTask = nil
        isPhotoboothSequenceRunning = false
        photoboothCountdownRemaining = 0
        photoboothCurrentPoseCue = nil
        photoboothIsWaitingCameraResume = false
        isAwaitingPhotoboothShot = false
        isPhotoboothShotProcessing = false
    }

    @discardableResult
    private func triggerSinglePhotoboothShot() -> Bool {
        // Kiểm tra đủ mọi guard của performStandardDirectPhotoCapture TRƯỚC khi bật isAwaitingPhotoboothShot
        // để tránh bị nuốt lệnh chụp và treo 4 giây / kẹt vĩnh viễn ở chế độ chụp tay
        guard isPhotoboothModeActive,
              (isCameraReady || cameraService.isAnySessionRunning),
              !isCameraHibernating,
              pendingCaptureMode == nil,
              recordingState == .idle,
              !isShutterPressing,
              aiSessionState != .capturing,
              !isAwaitingPhotoboothShot,
              !isPhotoboothShotProcessing else { return false }

        let takeID = photoboothActiveRecordingTakeID
        photoboothPendingTakeIDForCapture = takeID
        photoboothPendingRetakeSlotForCapture = photoboothRetakeTargetSlotIndex
        isAwaitingPhotoboothShot = true
        isPhotoboothShotProcessing = true
        haptics.triggerPhotoboothFlashPop()
        withAnimation(.easeIn(duration: 0.06)) {
            photoboothFlashBlink = true
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            withAnimation(.easeOut(duration: 0.22)) {
                self?.photoboothFlashBlink = false
            }
        }
        performDirectPhotoCapture()
        return true
    }

    private func handlePhotoboothDownscaledCapture(_ downscaledCG: CGImage) {
        guard isPhotoboothModeActive else {
            isAwaitingPhotoboothShot = false
            isPhotoboothShotProcessing = false
            photoboothPendingTakeIDForCapture = nil
            photoboothPendingRetakeSlotForCapture = nil
            return
        }
        let takeID = photoboothPendingTakeIDForCapture ?? photoboothActiveRecordingTakeID
        let retakeSlot = photoboothPendingRetakeSlotForCapture ?? photoboothRetakeTargetSlotIndex
        photoboothPendingTakeIDForCapture = nil
        isAwaitingPhotoboothShot = false
        isPhotoboothShotProcessing = false

        ensurePhotoboothSlotArraySize()
        let activeLiveBackdrop = photoboothLiveBackdrop
        let newTake = PhotoboothCaptureTake(
            id: takeID,
            image: downscaledCG,
            originalImage: downscaledCG,
            studioBackdrop: activeLiveBackdrop,
            isMirrored: false,
            capturedAt: Date()
        )
        photoboothCapturedTakes.append(newTake)

        // Khi bật Phông nền giả lập trong lúc chụp: tự động xử lý lại tách nền độ phân giải cao (CIGuidedFilter + Light Wrap)
        // mà vẫn giữ nguyên `originalImage` để người dùng đổi tông hoặc tắt phông nền sau khi chụp!
        if activeLiveBackdrop != .original {
            scheduleHighResStudioBackdropForTake(takeID: takeID, sourceCG: downscaledCG, backdrop: activeLiveBackdrop)
        }

        if let retakeIdx = retakeSlot, retakeIdx >= 0 && retakeIdx < photoboothSelectedTakeIDs.count {
            // Chụp lại 1 khung không xóa ảnh cũ trong kho — chỉ gán tấm mới vào đúng vị trí khung đó
            photoboothSelectedTakeIDs[retakeIdx] = newTake.id
        } else {
            photoboothHasAutoRankedCurrentPool = false
            if let firstEmpty = photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil }) {
                photoboothSelectedTakeIDs[firstEmpty] = newTake.id
            }
        }

        // Chuẩn bị mã takeID mới cho lượt chụp kế tiếp
        photoboothActiveRecordingTakeID = UUID()
        syncPhotoboothSlotsFromSelection()

        // Ở chế độ chụp tay (.manual): hiển thị thanh xác nhận nhanh Giữ / Chụp lại nếu người dùng bật,
        // hoặc mở thẳng Editor khi hoàn tất
        if !isPhotoboothSequenceRunning {
            let targetCount = photoboothCapturePoolMode.targetTakeCount(for: photoboothStripConfig.layout)
            if photoboothTimer == .manual && isPhotoboothManualQuickReviewEnabled {
                photoboothPendingRetakeSlotForCapture = retakeSlot
                photoboothPendingReviewTake = newTake
            } else {
                photoboothPendingRetakeSlotForCapture = nil
                photoboothPendingReplacedTakeID = nil
                photoboothRetakeTargetSlotIndex = nil
                if retakeSlot != nil || photoboothCapturedTakes.count >= targetCount {
                    openPhotoboothEditor()
                }
            }
        } else {
            photoboothPendingRetakeSlotForCapture = nil
            photoboothPendingReplacedTakeID = nil
            if retakeSlot != nil {
                photoboothRetakeTargetSlotIndex = nil
            }
        }
    }

    public func retakePhotoboothSlot(_ index: Int) {
        cancelPhotoboothSequence()
        ensurePhotoboothSlotArraySize()
        guard index >= 0 && index < photoboothStripConfig.layout.slotCount else { return }
        // Chụp lại 1 khung KHÔNG xóa các ảnh cũ trong kho để người dùng vẫn có thể đổi lại bất cứ lúc nào
        photoboothPendingReviewTake = nil
        photoboothPendingReplacedTakeID = (index < photoboothSelectedTakeIDs.count) ? photoboothSelectedTakeIDs[index] : nil
        photoboothRetakeTargetSlotIndex = index
        photoboothActiveSlotIndex = index
        photoboothActiveRecordingTakeID = UUID()
        PhotoboothTimelapseRecorder.shared.clearSlot(index)
        isShowingPhotoboothEditor = false
        updateFrameProcessingConfiguration()
        haptics.triggerSelectionChange()
    }

    public func cancelPhotoboothRetakeTarget() {
        photoboothRetakeTargetSlotIndex = nil
        photoboothPendingReviewTake = nil
        photoboothPendingReplacedTakeID = nil
        updateFrameProcessingConfiguration()
    }

    private func scheduleHighResStudioBackdropForTake(
        takeID: UUID,
        sourceCG: CGImage,
        backdrop: PhotoboothStudioBackdrop
    ) {
        photoboothBackdropReprocessTasks[takeID]?.cancel()
        photoboothProcessingBackdropTakeIDs.insert(takeID)
        photoboothBackdropReprocessTasks[takeID] = Task { @MainActor [weak self] in
            let composited = await PhotoboothSmartPlacementEngine.applyStudioBackdrop(
                to: sourceCG,
                takeID: takeID,
                backdrop: backdrop
            )
            guard let self, !Task.isCancelled else { return }
            self.photoboothProcessingBackdropTakeIDs.remove(takeID)
            self.photoboothBackdropReprocessTasks.removeValue(forKey: takeID)
            if let composited {
                self.updatePhotoboothTake(takeID) { take in
                    if take.studioBackdrop == backdrop {
                        take.backdropImage = composited
                    }
                }
            } else {
                // Trung thực: nếu ảnh chụp không tách được chủ thể rõ thì giữ lại nền gốc thay vì lỗi trống
                self.updatePhotoboothTake(takeID) { take in
                    if take.studioBackdrop == backdrop && take.backdropImage == nil {
                        take.studioBackdrop = .original
                    }
                }
            }
        }
    }

    public func replacePhotoboothSlot(_ index: Int, cgImage: CGImage) {
        ensurePhotoboothSlotArraySize()
        let count = photoboothStripConfig.layout.slotCount
        guard index >= 0 && index < count else { return }
        let safeCG = Self.downscalePhotoboothCGImage(cgImage, maxPixelDimension: 2048.0)
        let importedTake = PhotoboothCaptureTake(
            id: UUID(),
            image: safeCG,
            originalImage: safeCG,
            isMirrored: false,
            capturedAt: Date()
        )
        photoboothCapturedTakes.append(importedTake)
        photoboothSelectedTakeIDs[index] = importedTake.id
        syncPhotoboothSlotsFromSelection()
    }

    public func importPhotoboothPhotos(_ images: [CGImage], openEditorIfReady: Bool = true) {
        guard !images.isEmpty else { return }
        cancelPhotoboothSequence()
        photoboothPendingReviewTake = nil
        photoboothRetakeTargetSlotIndex = nil
        photoboothPendingReplacedTakeID = nil
        photoboothHasAutoRankedCurrentPool = false
        ensurePhotoboothSlotArraySize()

        for img in images {
            let safeCG = Self.downscalePhotoboothCGImage(img, maxPixelDimension: 2048.0)
            let take = PhotoboothCaptureTake(
                id: UUID(),
                image: safeCG,
                originalImage: safeCG,
                isMirrored: false,
                capturedAt: Date()
            )
            photoboothCapturedTakes.append(take)
            if let firstEmpty = photoboothSelectedTakeIDs.firstIndex(where: { $0 == nil }) {
                photoboothSelectedTakeIDs[firstEmpty] = take.id
            }
        }
        syncPhotoboothSlotsFromSelection()
        haptics.triggerMedium()
        if openEditorIfReady && photoboothFilledCount >= photoboothStripConfig.layout.slotCount {
            openPhotoboothEditor()
        }
    }

    public func openPhotoboothEditor(startOnSelection: Bool? = nil) {
        cancelPhotoboothSequence()
        photoboothPendingReviewTake = nil
        photoboothRetakeTargetSlotIndex = nil
        photoboothPendingReplacedTakeID = nil
        photoboothHasAutoRankedCurrentPool = false
        ensurePhotoboothSlotArraySize()
        let shouldSelect = startOnSelection
            ?? (photoboothCapturedTakes.count > photoboothStripConfig.layout.slotCount || !photoboothIsComplete)
        photoboothEditorShouldStartOnSelection = shouldSelect
        isShowingPhotoboothEditor = true
    }

    public func resetPhotoboothSession() {
        cancelPhotoboothSequence()
        let count = photoboothStripConfig.layout.slotCount
        photoboothCapturedTakes.removeAll()
        photoboothSelectedTakeIDs = Array(repeating: nil, count: count)
        photoboothSlots = Array(repeating: nil, count: count)
        photoboothActiveSlotIndex = 0
        photoboothRetakeTargetSlotIndex = nil
        photoboothPendingReviewTake = nil
        photoboothPendingReplacedTakeID = nil
        photoboothHasAutoRankedCurrentPool = false
        photoboothActiveRecordingTakeID = UUID()
        photoboothPlacedStickers.removeAll()
        photoboothStripConfig.customBackgroundHex = nil
        photoboothSlotsRevision &+= 1
        PhotoboothTimelapseRecorder.shared.resetAll()
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()
        updateFrameProcessingConfiguration()
        haptics.triggerLight()
    }

    public nonisolated static func downscalePhotoboothCGImage(_ image: CGImage, maxPixelDimension: CGFloat = 2048.0) -> CGImage {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        let maxSide = max(srcW, srcH)
        guard maxSide > maxPixelDimension, maxSide > 1 else { return image }
        let scale = maxPixelDimension / maxSide
        let dstW = max(1, Int((srcW * scale).rounded()))
        let dstH = max(1, Int((srcH * scale).rounded()))
        let colorSpace: CGColorSpace = {
            if let cs = image.colorSpace, cs.model == .rgb, cs.supportsOutput {
                return cs
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        return ctx.makeImage() ?? image
    }

    private nonisolated static func addAssetPlaceholderToAlignStudioAlbum(_ placeholder: PHObjectPlaceholder?) {
        guard let placeholder else { return }
        let albumTitle = "Align Studio"
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var targetAlbum: PHAssetCollection? = nil
        collections.enumerateObjects { col, _, stop in
            if col.localizedTitle == albumTitle || col.localizedTitle == "AlignAI Studio" {
                targetAlbum = col
                stop.pointee = true
            }
        }
        if let album = targetAlbum {
            if let albumChange = PHAssetCollectionChangeRequest(for: album) {
                albumChange.addAssets([placeholder] as NSArray)
            }
        } else {
            let albumChange = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
            albumChange.addAssets([placeholder] as NSArray)
        }
    }

    public func savePhotoboothTimelapseVideoToLibrary(url: URL, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else {
                    completion(false)
                    return
                }
                guard status == .authorized || status == .limited else {
                    completion(false)
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    let req = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    Self.addAssetPlaceholderToAlignStudioAlbum(req?.placeholderForCreatedAsset)
                }) { [weak self] success, _ in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            completion(false)
                            return
                        }
                        if success {
                            self.haptics.triggerSuccess()
                            self.showHUDNotice("Đã lưu Video Photobooth vào album Align Studio!")
                        } else {
                            self.haptics.triggerError()
                        }
                        completion(success)
                    }
                }
            }
        }
    }

    public func renderFinalPhotoboothStrip(targetWidth: CGFloat? = nil) -> CGImage? {
        PhotoboothStripRenderer.renderStrip(
            slots: photoboothSlots,
            config: photoboothStripConfig,
            stickers: photoboothPlacedStickers,
            assetManager: PhotoboothAssetManager.shared,
            targetWidth: targetWidth
        )
    }

    public func savePhotoboothStripToLibrary(completion: @escaping (Bool) -> Void) {
        let slotsSnapshot = photoboothSlots
        let configSnapshot = photoboothStripConfig
        let stickersSnapshot = photoboothPlacedStickers
        let assetManager = PhotoboothAssetManager.shared

        Task { @MainActor [weak self] in
            guard let self else {
                completion(false)
                return
            }
            guard let stripCG = await Self.renderPhotoboothStripAsync(
                slots: slotsSnapshot,
                config: configSnapshot,
                stickers: stickersSnapshot,
                assetManager: assetManager,
                targetWidth: nil
            ) else {
                completion(false)
                return
            }
            let uiImg = UIImage(cgImage: stripCG)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let outputData: Data? = autoreleasepool {
                    Self.encodeRenderedPhoto(stripCG, sourceData: nil, format: .heif)
                        ?? uiImg.jpegData(compressionQuality: 0.96)
                }
                guard let outputData else {
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                let typeInfo = RAWCaptureCapabilityEngine.detectCompanionImageType(data: outputData)
                let savedFormat: PhotoSaveFormat = (typeInfo.fileExtension.lowercased() == "jpg" || typeInfo.fileExtension.lowercased() == "jpeg") ? .jpeg : .heif

                // Lưu bản in vào kho nội bộ AppPhotoStorageService để hiện trong Thư viện của app
                autoreleasepool {
                    _ = AppPhotoStorageService.shared.persistCapture(
                        id: UUID(),
                        image: stripCG,
                        mainData: outputData,
                        format: savedFormat,
                        sceneType: .portrait,
                        preset: .standard,
                        compositionRule: .ruleOfThirds,
                        score: 1.0
                    )
                }

                PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            completion(false)
                            return
                        }
                        guard status == .authorized || status == .limited else {
                            completion(false)
                            return
                        }
                        PHPhotoLibrary.shared().performChanges({
                            let req = PHAssetCreationRequest.forAsset()
                            let opts = PHAssetResourceCreationOptions()
                            opts.uniformTypeIdentifier = typeInfo.utTypeIdentifier
                            opts.originalFilename = "AlignAI_Photobooth_\(Int(Date().timeIntervalSince1970)).\(typeInfo.fileExtension)"
                            req.addResource(with: .photo, data: outputData, options: opts)
                            Self.addAssetPlaceholderToAlignStudioAlbum(req.placeholderForCreatedAsset)
                        }) { [weak self] success, _ in
                            Task { @MainActor [weak self] in
                                guard let self else {
                                    completion(false)
                                    return
                                }
                                if success {
                                    self.haptics.triggerSuccess()
                                    self.latestAlbumThumbnail = uiImg
                                    self.showHUDNotice("Đã lưu dải ảnh Photobooth 300 DPI vào Align Studio!")
                                } else {
                                    self.haptics.triggerError()
                                }
                                completion(success)
                            }
                        }
                    }
                }
            }
        }
    }

    public func renderPhotoboothColorPrintDataAsync(
        paper: PhotoboothPrintPaperSize,
        includeSafeMargin: Bool,
        includeCutGuides: Bool
    ) async -> (image: CGImage, jpegData: Data)? {
        let slotsSnapshot = photoboothSlots
        let configSnapshot = photoboothStripConfig
        let stickersSnapshot = photoboothPlacedStickers
        let assetManager = PhotoboothAssetManager.shared

        guard let stripCG = await Self.renderPhotoboothStripAsync(
            slots: slotsSnapshot,
            config: configSnapshot,
            stickers: stickersSnapshot,
            assetManager: assetManager,
            targetWidth: nil
        ) else {
            return nil
        }

        let layout = configSnapshot.layout
        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard let sheetCG = PhotoboothPrintSheetComposer.composeColorPrintSheet(
                    stripCG: stripCG,
                    layout: layout,
                    paper: paper,
                    includeSafeMargin: includeSafeMargin,
                    includeCutGuides: includeCutGuides,
                    maxPreviewDimension: nil
                ),
                let jpegData = PhotoboothPrintSheetComposer.encode300DPIPrintJPEGData(
                    cgImage: sheetCG,
                    quality: 0.96
                ) else {
                    return nil
                }
                return (sheetCG, jpegData)
            }
        }.value
    }

    public func savePhotoboothColorPrintToLibrary(
        paper: PhotoboothPrintPaperSize,
        includeSafeMargin: Bool,
        includeCutGuides: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self else {
                completion(false)
                return
            }
            guard let result = await self.renderPhotoboothColorPrintDataAsync(
                paper: paper,
                includeSafeMargin: includeSafeMargin,
                includeCutGuides: includeCutGuides
            ) else {
                completion(false)
                return
            }
            let sheetCG = result.image
            let printData = result.jpegData
            let uiImg = UIImage(cgImage: sheetCG)

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                autoreleasepool {
                    _ = AppPhotoStorageService.shared.persistCapture(
                        id: UUID(),
                        image: sheetCG,
                        mainData: printData,
                        format: .jpeg,
                        sceneType: .portrait,
                        preset: .standard,
                        compositionRule: .ruleOfThirds,
                        score: 1.0
                    )
                }

                PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            completion(false)
                            return
                        }
                        guard status == .authorized || status == .limited else {
                            completion(false)
                            return
                        }
                        PHPhotoLibrary.shared().performChanges({
                            let req = PHAssetCreationRequest.forAsset()
                            let opts = PHAssetResourceCreationOptions()
                            opts.uniformTypeIdentifier = "public.jpeg"
                            opts.originalFilename = "AlignAI_Print_\(paper.shortFileTag)_\(Int(Date().timeIntervalSince1970)).jpg"
                            req.addResource(with: .photo, data: printData, options: opts)
                            Self.addAssetPlaceholderToAlignStudioAlbum(req.placeholderForCreatedAsset)
                        }) { [weak self] success, _ in
                            Task { @MainActor [weak self] in
                                guard let self else {
                                    completion(false)
                                    return
                                }
                                if success {
                                    self.haptics.triggerSuccess()
                                    self.latestAlbumThumbnail = uiImg
                                    self.showHUDNotice("Đã lưu bản in màu \(paper.shortBadge) 300 DPI!")
                                } else {
                                    self.haptics.triggerError()
                                }
                                completion(success)
                            }
                        }
                    }
                }
            }
        }
    }

    public nonisolated static func renderPhotoboothStripAsync(
        slots: [PhotoboothSlotPhoto?],
        config: PhotoboothStripConfig,
        stickers: [PlacedPhotoboothSticker],
        assetManager: PhotoboothAssetManager,
        targetWidth: CGFloat? = nil
    ) async -> CGImage? {
        let workerTask = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard !Task.isCancelled else { return nil }
            return autoreleasepool {
                PhotoboothStripRenderer.renderStrip(
                    slots: slots,
                    config: config,
                    stickers: stickers,
                    assetManager: assetManager,
                    targetWidth: targetWidth
                )
            }
        }
        return await withTaskCancellationHandler {
            await workerTask.value
        } onCancel: {
            workerTask.cancel()
        }
    }

    /// Tham số tinh chỉnh giả lập phim theo thời gian thực (Tương phản, Bão hòa, Độ ấm, Sáng/Tối, Hạt phim, Viền tối, Độ phai, Quầng sáng).
    @Published public var filmTuning: FilmSimulationTuning = .neutral {
        didSet {
            FilmFilterEngine.shared.activeFilmTuning = filmTuning
            syncProColorPassthroughPreset()
            if !filmTuning.isIdentity || isFilmSimulationActive {
                triggerTimedFilmPreview()
            } else {
                pushLiveColorStateFastToPreview()
            }
        }
    }

    /// Hiệu ứng Light Leak hữu cơ 0% - 100% (8 hoa văn cháy phim thực tế + tự đổi mẫu sau mỗi ảnh chụp).
    @Published public var vintageLightLeak: VintageLightLeakConfig = .off {
        didSet {
            let eff = effectiveVintageLightLeak
            FilmFilterEngine.shared.activeLightLeak = eff
            if !eff.isIdentity && eff.randomizeOnCapture {
                FilmFilterEngine.shared.onLightLeakCaptureConsumed = { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.vintageLightLeak.isIdentity, self.vintageLightLeak.randomizeOnCapture else { return }
                        var next = self.vintageLightLeak
                        next.patternIndex = (next.patternIndex + Int.random(in: 1...7)) % 8
                        self.isSilentBackgroundLightLeakRotation = true
                        self.vintageLightLeak = next
                        self.isSilentBackgroundLightLeakRotation = false
                    }
                }
            } else {
                FilmFilterEngine.shared.onLightLeakCaptureConsumed = nil
            }
            syncProColorPassthroughPreset()
            if !isSilentBackgroundLightLeakRotation && (!eff.isIdentity || isFilmSimulationActive) {
                triggerTimedFilmPreview()
            } else {
                pushLiveColorStateFastToPreview()
            }
        }
    }

    /// Dấu thời gian máy phim 35mm cổ điển (Tắt / Quartz / LED 90s / Compact nghiêng đỏ cam).
    @Published public var vintageDateStampStyle: VintageDateStampStyle = .off {
        didSet {
            FilmFilterEngine.shared.activeDateStampStyle = effectiveVintageDateStampStyle
            syncProColorPassthroughPreset()
        }
    }

    public func setLightLeakIntensity(_ intensity: Float) {
        var next = vintageLightLeak
        next.intensity = intensity.isFinite ? max(0.0, min(1.0, intensity)) : 0.0
        vintageLightLeak = next
    }

    public func setLightLeakRandomizeOnCapture(_ enabled: Bool) {
        var next = vintageLightLeak
        next.randomizeOnCapture = enabled
        vintageLightLeak = next
    }

    public func shuffleLightLeakPattern() {
        haptics.triggerSelectionChange()
        var next = vintageLightLeak
        next.patternIndex = (next.patternIndex + 1) % 8
        if next.intensity < 0.05 {
            next.intensity = 0.25
        }
        vintageLightLeak = next
    }

    public func selectVintageDateStampStyle(_ style: VintageDateStampStyle) {
        haptics.triggerSelectionChange()
        vintageDateStampStyle = style
    }

    /// Cân bằng trắng GPU chủ động khi ống kính đa tiêu cự ảo không hỗ trợ custom device gains phần cứng.
    @Published public var activeProSoftwareWB: ProPhotoSoftwareWBGrade = .inactive {
        didSet {
            syncProColorPassthroughPreset()
            pushLiveColorStateFastToPreview()
        }
    }

    private func pushLiveColorStateFastToPreview() {
        previewContainerView?.pushLiveColorStateFast(
            isFilmActive: shouldShowLiveFilmPreview,
            preset: selectedFilmPreset,
            intensity: Float(filmSimulationIntensity),
            softwareWB: activeProSoftwareWB,
            filmTuning: livePreviewFilmTuning,
            photographicStyle: effectivePhotographicStyle,
            lightLeak: livePreviewVintageLightLeak
        )
    }

    private func syncProColorPassthroughPreset() {
        guard !isFilmSimulationActive else { return }
        let needsPassthrough = !activeProSoftwareWB.isIdentity
            || !filmTuning.isIdentity
            || !effectivePhotographicStyle.isIdentity
            || !effectiveVintageLightLeak.isIdentity
            || effectiveVintageDateStampStyle.isEnabled
        let desired: FilmPreset = needsPassthrough ? .proColorGrade : .standard
        if selectedFilmPreset != desired {
            selectedFilmPreset = desired
        }
    }

    public func resetFilmTuning() {
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut(duration: 0.2)) {
            filmTuning = .neutral
        }
    }

    /// Reset sạch về màu tự nhiên của cảm biến (không áp bất kỳ bộ lọc phim/AI nào)
    public func resetToNaturalColor() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) {
            isColorAppliedByAI = false
            filmTuning = .neutral
            vintageLightLeak = .off
            vintageDateStampStyle = .off
            photographicStyleMemory.removeAll()
            photographicStyle = .standard
            isFilmSimulationActive = false
            selectedFilmPreset = activeProSoftwareWB.isIdentity ? .standard : .proColorGrade
            isAIFullColorEnabled = false
            currentAIColorParams = nil
            geminiColorRecipe = nil
        }
    }
    @Published public var selectedFilmCategory: FilmPresetCategory = .trending {
        didSet { UserDefaults.standard.set(selectedFilmCategory.rawValue, forKey: "selectedFilmCategory") }
    }
    @Published public var filmSimulationIntensity: Double = 1.0 {
        didSet {
            UserDefaults.standard.set(filmSimulationIntensity, forKey: "filmSimulationIntensity")
            if isFilmSimulationActive {
                triggerTimedFilmPreview()
            } else {
                pushLiveColorStateFastToPreview()
            }
        }
    }
    @Published public var isAIFullColorEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isAIFullColorEnabled, forKey: "isAIFullColorEnabled")
            if !isAIFullColorEnabled && isColorAppliedByAI {
                isColorAppliedByAI = false
                isFilmSimulationActive = false
                selectedFilmPreset = .standard
                currentAIColorParams = nil
                geminiColorRecipe = nil
            }
        }
    }
    @Published public var aiRecommendedPreset: FilmPreset? = nil
    // MARK: - Doka Unified AI Scan Specification (ScanResp & Plan 2)
    @Published public private(set) var latestScanResp: ScanResp? = nil
    public private(set) var aiComposeTimes: Int = 0
    @Published public var aiPresetMatchReason: String? = nil
    @Published public var isAutoZoomEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isAutoZoomEnabled, forKey: "isAutoZoomEnabled") }
    }
    @Published public var isZoomDebugOverlayEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isZoomDebugOverlayEnabled, forKey: "isZoomDebugOverlayEnabled")
            CameraLogger.isDebugTelemetryEnabled = isZoomDebugOverlayEnabled || isTrackingPerfHUDEnabled
        }
    }
    @Published public var isTrackingPerfHUDEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isTrackingPerfHUDEnabled, forKey: "isTrackingPerfHUDEnabled")
            TrackingPerformanceMonitor.shared.setEnabled(isTrackingPerfHUDEnabled)
            CameraLogger.isDebugTelemetryEnabled = isZoomDebugOverlayEnabled || isTrackingPerfHUDEnabled
        }
    }
    /// Thanh trượt ẩn trong chế độ Debug cho phép người dùng tự tinh chỉnh thời lượng zoom mượt (1x → 2x) trên máy thật.
    @Published public var debugSmoothZoomDuration: Double = ZoomAnimationProfile.defaultOneOctaveDuration {
        didSet {
            let clamped = max(
                ZoomAnimationProfile.minConfigurableDuration,
                min(ZoomAnimationProfile.maxConfigurableDuration, debugSmoothZoomDuration.isFinite ? debugSmoothZoomDuration : ZoomAnimationProfile.defaultOneOctaveDuration)
            )
            if abs(clamped - debugSmoothZoomDuration) > 1e-4 {
                debugSmoothZoomDuration = clamped
                return
            }
            cameraService.smoothZoomBaseDuration = clamped
        }
    }
    @Published public internal(set) var zoomDebugSnapshot: ZoomDebugSnapshot? = nil

    // Camera Mode & Live Photo
    @Published public private(set) var captureMode: CameraCaptureMode = .photo {
        didSet {
            UserDefaults.standard.set(captureMode.rawValue, forKey: "captureMode")
            windowedZoomAspectRatio = captureMode.isVideo ? .ratio16_9 : .ratio3_4
            MechanicalShutterEngine.shared.isVideoCaptureMode = captureMode.isVideo
            if captureMode.isVideo {
                if isScreenCleanLiveModeEnabled {
                    setScreenCleanLiveModeEnabled(false)
                }
                if isProPhotoModeEnabled { isProPhotoModeEnabled = false }
                if isShowingPhotographicStylePad { isShowingPhotographicStylePad = false }
                if isPhotoboothModeActive { exitPhotoboothMode() }
            } else {
                if isProVideoModeEnabled { isProVideoModeEnabled = false }
            }
            FilmFilterEngine.shared.activePhotographicStyle = effectivePhotographicStyle
            FilmFilterEngine.shared.activeLightLeak = effectiveVintageLightLeak
            FilmFilterEngine.shared.activeDateStampStyle = effectiveVintageDateStampStyle
            syncProColorPassthroughPreset()
            pushLiveColorStateFastToPreview()
            if oldValue == .proVideo && captureMode != .proVideo {
                proVideoService.resetToFullAuto()
            } else if captureMode == .proVideo {
                proVideoService.syncHardwareCapabilities()
            }
            updateFrameProcessingConfiguration()
            previewLayer?.connection?.applyPortraitOrientationCompatible()
        }
    }
    @Published public var isLivePhotoEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isLivePhotoEnabled, forKey: "isLivePhotoEnabled")
            cameraService.setLivePhotoCaptureEnabled(isLivePhotoEnabled)
            if isLivePhotoEnabled {
                NeuralSubjectIntelligenceEngine.shared.releaseAllModelCaches()
            } else if isScreenCleanLiveModeEnabled {
                isScreenCleanLiveModeEnabled = false
                screenCleanSavedLivePhotoEnabled = nil
                screenCleanSavedDirectRAWEnabled = nil
                screenCleanSavedUltraSharpEnabled = nil
                ScreenCleanLivePhotoEngine.shared.releaseAllResources()
            }
        }
    }
    @Published public private(set) var isScreenCleanLiveModeEnabled: Bool = false
    @Published public private(set) var isScreenCleanLiveProcessing: Bool = false
    private var screenCleanSavedLivePhotoEnabled: Bool? = nil
    private var screenCleanSavedDirectRAWEnabled: Bool? = nil
    private var screenCleanSavedUltraSharpEnabled: Bool? = nil

    public func toggleScreenCleanLiveMode() {
        setScreenCleanLiveModeEnabled(!isScreenCleanLiveModeEnabled)
    }

    public func setScreenCleanLiveModeEnabled(_ enabled: Bool) {
        if enabled {
            if isPhotoboothModeActive { exitPhotoboothMode() }
            if isProPhotoModeEnabled { isProPhotoModeEnabled = false }
            if captureMode.isVideo { selectCaptureMode(.photo) }

            if screenCleanSavedLivePhotoEnabled == nil {
                screenCleanSavedLivePhotoEnabled = isLivePhotoEnabled
                screenCleanSavedDirectRAWEnabled = isDirectRAWEnabled
                screenCleanSavedUltraSharpEnabled = isUltraSharpEnabled
            }
            if selectedPhotoFormat == .dng { selectedPhotoFormat = .heif }
            if isDirectRAWEnabled { isDirectRAWEnabled = false }
            if isUltraSharpEnabled { isUltraSharpEnabled = false }

            exitDualCameraIfNeeded { [weak self] in
                guard let self else { return }
                self.isScreenCleanLiveModeEnabled = true
                if !self.isLivePhotoEnabled {
                    self.isLivePhotoEnabled = true
                } else {
                    self.cameraService.setLivePhotoCaptureEnabled(true)
                }
                self.haptics.triggerSuccess()
                self.showHUDNotice("Live · Màn hình: Đã bật (mặc định Live Photo)")
            }
        } else {
            guard isScreenCleanLiveModeEnabled else { return }
            isScreenCleanLiveModeEnabled = false
            let restoreLive = screenCleanSavedLivePhotoEnabled
            let restoreDirectRAW = screenCleanSavedDirectRAWEnabled
            let restoreUltraSharp = screenCleanSavedUltraSharpEnabled
            screenCleanSavedLivePhotoEnabled = nil
            screenCleanSavedDirectRAWEnabled = nil
            screenCleanSavedUltraSharpEnabled = nil
            if let restoreLive, isLivePhotoEnabled != restoreLive {
                isLivePhotoEnabled = restoreLive
            }
            if let restoreDirectRAW, restoreDirectRAW && !isDirectRAWEnabled {
                isDirectRAWEnabled = true
            }
            if let restoreUltraSharp, restoreUltraSharp && !isUltraSharpEnabled {
                isUltraSharpEnabled = true
            }
            ScreenCleanLivePhotoEngine.shared.releaseAllResources()
            haptics.triggerLight()
            showHUDNotice("Đã tắt Live · Màn hình")
        }
    }
    @Published public var selectedPhotoFormat: PhotoSaveFormat = .heif {
        didSet {
            let normalized = selectedPhotoFormat.normalizedForCapture
            if normalized != selectedPhotoFormat {
                selectedPhotoFormat = normalized
                return
            }
            UserDefaults.standard.set(selectedPhotoFormat.rawValue, forKey: "selectedPhotoFormat")
            if selectedPhotoFormat == .dng {
                if isUltraSharpEnabled { isUltraSharpEnabled = false }
                if isLivePhotoEnabled { isLivePhotoEnabled = false }
                if isShowingPhotographicStylePad { isShowingPhotographicStylePad = false }
            }
            cameraService.setPhotoFormatWantsDNG(selectedPhotoFormat == .dng)
            FilmFilterEngine.shared.activePhotographicStyle = effectivePhotographicStyle
            FilmFilterEngine.shared.activeLightLeak = effectiveVintageLightLeak
            FilmFilterEngine.shared.activeDateStampStyle = effectiveVintageDateStampStyle
            syncProColorPassthroughPreset()
            pushLiveColorStateFastToPreview()
        }
    }
    @Published public private(set) var activeRAWCaptureTier: RAWCaptureModeTier = .unsupportedFallbackHEIF

    /// Honest UI badge for active photo capture format (HEIF / ProRAW / RAW / RAW·H fallback).
    public var activePhotoFormatBadge: String {
        switch selectedPhotoFormat {
        case .dng:
            if isFrontCamera || isDualCameraActive || activeRAWCaptureTier == .unsupportedFallbackHEIF {
                return "RAW·H"
            }
            return activeRAWCaptureTier == .appleProRAW ? "ProRAW" : "RAW"
        case .heif, .heic, .jpeg:
            return "HEIF"
        }
    }
    @Published public var isSuperResolutionRAWEnabled: Bool = UserDefaults.standard.bool(forKey: "isSuperResolutionRAWEnabled") {
        didSet { UserDefaults.standard.set(isSuperResolutionRAWEnabled, forKey: "isSuperResolutionRAWEnabled") }
    }
    @Published public private(set) var photoCapturePhase: PhotoCapturePhase = .preparing
    // Chế độ đi đường đã gỡ bỏ hoàn toàn khỏi UI & cấu hình (giữ hằng số false tương thích compile cho vùng khóa tracking)
    public let isStreetTrackingModeEnabled: Bool = false
    @Published public var liveISO: String = "ISO 32"
    @Published public var liveShutterSpeed: String = "1/400 s"
    @Published public var histogramTelemetry: HistogramTelemetry = .neutral
    @Published public var histogramBars: [HistogramBarData] = (0..<32).map {
        HistogramBarData(id: $0, height: 0.10, color: .white)
    }
    @Published public private(set) var isRecordingVideo: Bool = false {
        didSet {
            updateFrameProcessingConfiguration()
            if isRecordingVideo && !oldValue {
                snapshotLiveVideoMasterSpecs()
            }
        }
    }

    /// Chụp thông số quang học thực tế khi bắt đầu quay video để hiển thị đúng trên Khung Master Video
    public func snapshotLiveVideoMasterSpecs() {
        let focalMM: Double = isWindowedZoomActive
            ? windowedZoomFocalLength
            : (displayZoom >= 1.9 ? 52.0 : (displayZoom <= 0.6 ? 13.0 : 24.0))
        let apVal: Float = proVideoService.hardwareLensAperture > 0 ? proVideoService.hardwareLensAperture : 1.8
        let shutterSec: Double = currentLiveExposureDuration > 0 ? currentLiveExposureDuration : (1.0 / max(30.0, selectedVideoFormatOption.fps * 2.0))
        lastRecordedVideoSpecs = PhotoWatermarkSpecs.from(
            iso: currentLiveISO > 0 ? currentLiveISO : 100,
            shutterSpeed: shutterSec,
            focalLength: focalMM,
            aperture: apVal
        )
    }
    @Published public private(set) var recordingState: CameraRecordingState = .idle {
        didSet {
            if (oldValue == .idle) != (recordingState == .idle) {
                updateCameraHibernationState()
            }
        }
    }
    private var wantsVideoRecording = false {
        didSet {
            if oldValue != wantsVideoRecording {
                updateCameraHibernationState()
            }
        }
    }
    @Published public private(set) var pendingCaptureMode: CameraCaptureMode?
    @Published public private(set) var pendingProPhotoAfterModeSwitch = false
    private var modeTransitionGeneration: UInt64 = 0
    @Published public private(set) var isModeTransitionInFlight = false
    @Published public private(set) var isModeTransitionVeilVisible = false
    private var modeTransitionVeilTask: Task<Void, Never>? = nil
    @Published private var isSwitchingCamera = false

    /// Chế độ hiển thị lạc quan (0ms trên UI) để thanh trượt ẢNH/PRO/VIDEO, nút chụp và khung ngắm phản hồi ngay tức thì
    /// trong lúc AVFoundation commit cấu hình phần cứng trong 1 giao dịch nguyên tử duy nhất.
    public var visualCaptureMode: CameraCaptureMode {
        pendingCaptureMode ?? captureMode
    }

    public var isVisualProPhotoSelected: Bool {
        !visualCaptureMode.isVideo && (isProPhotoModeEnabled || pendingProPhotoAfterModeSwitch)
    }
    @Published public var recordedVideoURL: URL? = nil
    private var pendingRecordedVideoURLs: [URL] = []
    private var pendingPhotoPreview = false
    @Published public var isShowingVideoPreview: Bool = false {
        didSet { updateCameraHibernationState() }
    }

    // Video Duration & Resolution Stats (Mặc định 00:00:00, Đọc từ cài đặt hệ thống Camera iOS)
    @Published public var videoRecordingTimeString: String = "00:00:00"
    @Published public var videoRecordedDurationSeconds: TimeInterval = 0
    @Published public var activeVideoResolutionString: String = "1080P 30FPS"
    @Published public var selectedVideoCodec: VideoCodec = .hevc {
        didSet {
            UserDefaults.standard.set(selectedVideoCodec.rawValue, forKey: "selectedVideoCodec")
            cameraService.setVideoCodec(selectedVideoCodec)
        }
    }
    @Published public var selectedVideoFormatOption: VideoFormatOption = .hd60 {
        didSet {
            UserDefaults.standard.set(selectedVideoFormatOption.rawValue, forKey: "selectedVideoFormatOption")
            cameraService.setVideoFormatOption(selectedVideoFormatOption)
            if isProVideoModeEnabled && proVideoService.isShutter180Locked {
                proVideoService.apply180DegreeShutter(forFPS: selectedVideoFormatOption.fps)
            }
        }
    }

    public var supportedVideoFormatOptions: [VideoFormatOption] {
        let opts = cameraService.supportedVideoFormatOptions
        return opts.isEmpty ? VideoFormatOption.allCases : opts
    }

    private var videoRecordingTimer: Timer? = nil
    private var videoRecordingStartTime: Date? = nil

    // Pro Video Manual Controls Service & State
    public let proVideoService = ProVideoManualControlsService.shared
    @Published public var isProVideoModeEnabled: Bool = false {
        didSet {
            guard isProVideoModeEnabled != oldValue else { return }
            if isProVideoModeEnabled {
                isShowingFilmDrawer = false
                proVideoService.onSoftwareWhiteBalanceChanged = { [weak self] grade in
                    Task { @MainActor [weak self] in
                        self?.activeProSoftwareWB = grade
                    }
                }
                proVideoService.activate(activeFPS: selectedVideoFormatOption.fps)
            } else {
                isProVideoPanelExpanded = false
                proVideoService.deactivateAndResetToAuto()
                activeProSoftwareWB = .inactive
            }
        }
    }
    @Published public var selectedProTab: ProVideoParameterTab = .shutter
    @Published public var isProVideoPanelExpanded: Bool = false
    @Published public var isShowingProControlsDrawer: Bool = true

    // Pro Photo Manual Controls Service & State (Apple AVFoundation Hardware-Safe)
    public let proPhotoService = ProPhotoManualControlsService.shared
    @Published public var isProPhotoModeEnabled: Bool = false {
        didSet {
            guard isProPhotoModeEnabled != oldValue else { return }
            if isProPhotoModeEnabled {
                isShowingFilmDrawer = false
                proPhotoService.onSoftwareWhiteBalanceChanged = { [weak self] grade in
                    Task { @MainActor [weak self] in
                        self?.activeProSoftwareWB = grade
                    }
                }
                proPhotoService.activate(displayZoom: displayZoom)
            } else {
                isProPhotoPanelExpanded = false
                proPhotoService.deactivateAndResetToAuto()
                activeProSoftwareWB = .inactive
            }
        }
    }
    @Published public var selectedProPhotoTab: ProPhotoParameterTab = .shutter
    @Published public var isProPhotoPanelExpanded: Bool = false

    // Camera Parameters
    @Published public var currentZoom: CGFloat = 1.0
    @Published public var displayZoom: CGFloat = 1.0 {
        didSet {
            if isAIComposeV2SessionActive && abs(displayZoom - oldValue) > 0.005 {
                AIComposeV2DirectorService.shared.updateLiveOptics(
                    fovLongDegrees: Double(cameraService.effectiveVideoFieldOfView),
                    aspectWidthOverHeight: Double(SpatialTrackingEngine.shared.currentBufferAspect),
                    displayZoom: Double(displayZoom)
                )
                if let activePlan = aiComposeV2OverlayState.activePlan,
                   abs(activePlan.recommendedZoom - displayZoom) < 0.18 {
                    aiComposeV2OverlayState.markZoomApplied()
                }
            }
        }
    }
    @Published public var selectedZoomPreset: CGFloat = 1.0
    @Published public var isSimulatedUltraWideActive: Bool = false
    @Published public var simulatedUltraWideFactor: CGFloat = 1.0
    public var zoomFactor: CGFloat { currentZoom }
    public var availableDisplayZoomOptions: [CGFloat] {
        let opts = cameraService.availableDisplayZoomOptions
        if !UltraWideWarpEngine.live.isSupported {
            return opts.filter { $0 >= 0.99 }
        }
        if opts.isEmpty { return [0.5, 1.0, 2.0, 3.0] }
        return opts.contains(0.5) ? opts : ([0.5] + opts).sorted()
    }
    @Published public var activeZoomHUDText: String? = nil
    @Published public var isZoomHUDVisible: Bool = false
    private var zoomHUDDismissWorkItem: DispatchWorkItem? = nil

    public func presentZoomChangeHUD(displayZoom: CGFloat) {
        // Đã gỡ bảng báo 2.0x / 48mm TELE thừa ở đầu khung ngắm; giữ hàm rỗng để tương thích mọi caller & boundary khóa.
        _ = displayZoom
        zoomHUDDismissWorkItem?.cancel()
        zoomHUDDismissWorkItem = nil
        if isZoomHUDVisible {
            isZoomHUDVisible = false
        }
        if activeZoomHUDText != nil {
            activeZoomHUDText = nil
        }
    }

    public var minAvailableDisplayZoom: CGFloat {
        if isDualCameraActive || isFrontCamera {
            return 1.0
        }
        if cameraService.hasUltraWideLens || UltraWideWarpEngine.live.isSupported {
            return 0.5
        }
        return 1.0
    }

    public var maxAvailableDisplayZoom: CGFloat {
        return 10.0
    }

    private var videoContinuousZoomTimestamp: CFTimeInterval = 0
    private var videoContinuousLastZoom: CGFloat = 1.0

    public func canPerformPhysicalLensSwitch(for targetDisplayZoom: CGFloat) -> Bool {
        if isRecordingVideo || recordingState != .idle || wantsVideoRecording || isDualCameraActive || isFrontCamera {
            return false
        }
        if captureMode.isVideo {
            // Ở chế độ Video, tuyệt đối không gọi switchInputDeviceInternal sang camera Telephoto rời
            // để tránh configureVideoFormatInternal (60fps) tự động fallback ngược về Wide 1.0x gây mất zoom.
            // Các máy có Virtual Multi-Camera vẫn tự động chuyển ống kính quang học qua videoZoomFactor.
            return false
        }
        return true
    }

    private func syncSimulatedUltraWideState(for displayZoomVal: CGFloat) {
        if displayZoomVal < 0.99 && !cameraService.hasUltraWideLens && !isFrontCamera && !isDualCameraActive {
            self.isSimulatedUltraWideActive = true
            self.simulatedUltraWideFactor = displayZoomVal
            self.cameraService.isSimulatedUltraWideActive = true
            self.cameraService.simulatedUltraWideFactor = displayZoomVal
            EffectVideoAssetRecorder.shared.isSimulatedUW = true
            EffectVideoAssetRecorder.shared.simulatedFactor = displayZoomVal
        } else {
            self.isSimulatedUltraWideActive = false
            self.simulatedUltraWideFactor = 1.0
            self.cameraService.isSimulatedUltraWideActive = false
            self.cameraService.simulatedUltraWideFactor = 1.0
            EffectVideoAssetRecorder.shared.isSimulatedUW = false
            EffectVideoAssetRecorder.shared.simulatedFactor = 1.0
        }
    }

    public func beginVideoAwareManualZoomGesture() {
        if captureMode.isVideo && isShutterPressing {
            isShutterPressing = false
        }
        guard (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating else { return }
        if !captureMode.isVideo && isShutterPressing { return }
        cancelAIZoomForGesture()
        liveZoomVisualState.beginManualInteraction(targetZoom: displayZoom, isSmoothRamp: false)
        isPinchingZoom = true
    }

    public func setVideoAwareZoomContinuous(_ rawDisplayZoom: CGFloat) {
        if captureMode.isVideo && isShutterPressing {
            isShutterPressing = false
        }
        guard rawDisplayZoom.isFinite,
              (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating else { return }
        if !captureMode.isVideo && isShutterPressing { return }
        if !isPinchingZoom {
            beginVideoAwareManualZoomGesture()
        }
        let clamped = max(minAvailableDisplayZoom, min(rawDisplayZoom, maxAvailableDisplayZoom))
        syncSimulatedUltraWideState(for: clamped)
        liveZoomVisualState.beginManualInteraction(targetZoom: clamped, isSmoothRamp: false)
        self.displayZoom = clamped
        self.selectedZoomPreset = resolveClosestZoomPreset(for: clamped)
        presentZoomChangeHUD(displayZoom: clamped)

        let now = CACurrentMediaTime()
        if now - videoContinuousZoomTimestamp >= 0.020 || abs(clamped - videoContinuousLastZoom) > 0.04 {
            videoContinuousZoomTimestamp = now
            videoContinuousLastZoom = clamped
            cameraService.applyUnifiedDisplayZoom(
                clamped,
                source: .pinchContinuous,
                smooth: false,
                allowPhysicalSwitch: false,
                reason: "UI.pinchContinuous"
            )
        }
    }

    public func finishVideoAwareZoomGesture(_ rawFinalDisplayZoom: CGFloat) {
        if captureMode.isVideo && isShutterPressing {
            isShutterPressing = false
        }
        guard (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating else {
            isPinchingZoom = false
            return
        }
        if !captureMode.isVideo && isShutterPressing {
            isPinchingZoom = false
            return
        }
        guard rawFinalDisplayZoom.isFinite else {
            isPinchingZoom = false
            return
        }
        let clamped = max(minAvailableDisplayZoom, min(rawFinalDisplayZoom, maxAvailableDisplayZoom))
        syncSimulatedUltraWideState(for: clamped)
        self.displayZoom = clamped
        self.selectedZoomPreset = resolveClosestZoomPreset(for: clamped)
        videoContinuousLastZoom = clamped
        isPinchingZoom = false
        presentZoomChangeHUD(displayZoom: clamped)

        let allowSwitch = canPerformPhysicalLensSwitch(for: clamped)
        let requestID = UUID()
        manualZoomRequestID = requestID
        manualZoomSettledAt = CACurrentMediaTime()
        cameraService.applyUnifiedDisplayZoom(
            clamped,
            source: .manual,
            smooth: false,
            allowPhysicalSwitch: allowSwitch,
            reason: "UI.pinchFinish"
        ) { [weak self] actualDeviceZoom in
            guard let self, self.manualZoomRequestID == requestID else { return }
            self.manualZoomRequestID = nil
            self.pendingManualZoomTarget = nil
            self.manualZoomSettledAt = CACurrentMediaTime()
            self.zoomVerified = actualDeviceZoom != nil
            self.alignmentGate.reset()
            if self.isProPhotoModeEnabled {
                self.proPhotoService.handleHardwareLensChanged(displayZoom: self.displayZoom, isFront: self.isFrontCamera)
            }
        }
        haptics.triggerSelectionChange()
    }

    /// Đảm bảo cờ `isPinchingZoom` không bao giờ kẹt `true` khi SwiftUI hủy `MagnificationGesture` mà không gọi `.onEnded`.
    public func cancelStuckPinchIfNeeded() {
        pinchSettleWorkItem?.cancel()
        pinchSettleWorkItem = nil
        if isPinchingZoom {
            isPinchingZoom = false
            manualZoomSettledAt = CACurrentMediaTime()
        }
    }

    public func setVideoAwareZoomFromButton(_ rawDisplayZoom: CGFloat, smooth: Bool = true) {
        if captureMode.isVideo && isShutterPressing {
            isShutterPressing = false
        }
        guard rawDisplayZoom.isFinite,
              (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating else { return }
        if !captureMode.isVideo && isShutterPressing { return }
        cancelAIZoomForGesture()
        let clamped = max(minAvailableDisplayZoom, min(rawDisplayZoom, maxAvailableDisplayZoom))
        let useSmooth = smooth
        syncSimulatedUltraWideState(for: clamped)
        liveZoomVisualState.beginManualInteraction(targetZoom: clamped, isSmoothRamp: useSmooth)
        if !useSmooth {
            self.displayZoom = clamped
        }
        self.selectedZoomPreset = resolveClosestZoomPreset(for: clamped)

        let allowSwitch = canPerformPhysicalLensSwitch(for: clamped)
        let requestID = UUID()
        manualZoomRequestID = requestID
        manualZoomSettledAt = CACurrentMediaTime()
        cameraService.applyUnifiedDisplayZoom(
            clamped,
            source: .manual,
            smooth: useSmooth,
            allowPhysicalSwitch: allowSwitch,
            reason: "UI.zoomButton"
        ) { [weak self] actualDeviceZoom in
            guard let self, self.manualZoomRequestID == requestID else { return }
            self.manualZoomRequestID = nil
            self.pendingManualZoomTarget = nil
            self.manualZoomSettledAt = CACurrentMediaTime()
            if let actualDev = actualDeviceZoom {
                let settledDisp = self.cameraService.convertDeviceZoomToDisplayZoom(actualDev)
                self.displayZoom = settledDisp
                self.liveZoomVisualState.finishManualRamp(settledDisplayZoom: settledDisp)
            } else {
                self.liveZoomVisualState.finishManualRamp(settledDisplayZoom: self.displayZoom)
            }
            self.zoomVerified = actualDeviceZoom != nil
            self.alignmentGate.reset()
            if self.isProPhotoModeEnabled {
                self.proPhotoService.handleHardwareLensChanged(displayZoom: self.displayZoom, isFront: self.isFrontCamera)
            }
        }
    }

    @Published public var isRevealingZoomTarget: Bool = false {
        didSet {
            guard isRevealingZoomTarget != oldValue else { return }
            let now = CACurrentMediaTime()
            if isRevealingZoomTarget {
                liveZoomVisualState.beginAIZoomPreview(
                    startZoom: zoomRevealStartDisplayZoom,
                    targetZoom: pendingTargetZoomForReveal,
                    now: now
                )
            } else {
                let reached = abs(liveZoomVisualState.liveDisplayZoom - pendingTargetZoomForReveal) <= 0.22
                liveZoomVisualState.handleRevealEnded(
                    reachedTarget: reached,
                    sessionStillActive: aiSessionState.isSessionActive,
                    now: now
                )
            }
        }
    }
    @Published public var lockOnProgress: CGFloat = 0
    public var liveZoomFactorForReveal: CGFloat = 1.0
    public private(set) var pendingTargetZoomForReveal: CGFloat = 1.0
    public private(set) var zoomRevealStartDisplayZoom: CGFloat = 1.0
    private var zoomRevealStartsIn = true
    private var isZoomRampPhase: Bool = false {
        didSet {
            guard isZoomRampPhase != oldValue, isZoomRampPhase, isRevealingZoomTarget else { return }
            let estDur = max(
                0.36,
                cameraService.estimatedSmoothZoomDuration(
                    from: zoomRevealStartDisplayZoom,
                    to: pendingTargetZoomForReveal
                )
            )
            liveZoomVisualState.beginAIZoomExpansion(
                targetZoom: pendingTargetZoomForReveal,
                expectedDuration: estDur,
                now: CACurrentMediaTime()
            )
        }
    }
    @Published public var zoomExpansionProgress: CGFloat = 0.0
    private var zoomAwaitingVerification = false
    private var zoomVerified = true
    private var pendingManualZoomTarget: CGFloat?
    private var manualZoomRequestID: UUID?
    private var manualZoomSettledAt = -Double.infinity
    private var zoomFallbackAfter = Double.infinity
    private var postZoomRecovery = PostZoomRecoveryPolicy()
    private var zoomVerificationTask: Task<Void, Never>?
    private var zoomStartFrameTimestamp = -Double.infinity
    private var postZoomFaceMinimumTimestamp = -Double.infinity
    private var latestOpticalFrameTimestamp = -Double.infinity
    private var latestOpticalPoint: CGPoint?
    private var latestOpticalBox: CGRect?
    private var latestOpticalCalibration: TrackingCalibration?
    private var needsFocusOnTrackedSubject = false
    private var targetPinStartedAt = -Double.infinity
    private var lastFailedCaptureOpticalTimestamp = -Double.infinity
    private var lastFailedCaptureAttemptTime = -Double.infinity

    // MARK: - Sun Exposure Slider & Horizon Leveler
    @Published public var isShowingSunSlider: Bool = false
    @Published public var activeSunExposureBias: Float = 0.0

    // MARK: - Khung Chữ Ký Master (Master Watermark Frame cho Ảnh & Video)
    // Bật trong Cài đặt -> tự động gắn cho cả Ảnh & Video; đồng thời chạm 5 lần lên ảnh/video sau khi chụp luôn bật/tắt nhanh được.
    @Published public var isMasterWatermarkEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isMasterWatermarkEnabled, forKey: "isMasterWatermarkEnabled")
            if isMasterWatermarkEnabled {
                if !isVideoMasterFrameEnabled {
                    isVideoMasterFrameEnabled = true
                }
                if !captureMode.isVideo && selectedPhotoFormat == .dng {
                    selectedPhotoFormat = .heif
                    showHUDNotice("Đã chuyển sang HEIF để gắn Khung Master")
                }
            }
        }
    }
    @Published public var isMasterFrameFiveTapEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isMasterFrameFiveTapEnabled, forKey: "isMasterFrameFiveTapEnabled") }
    }
    @Published public var isVideoMasterFrameEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isVideoMasterFrameEnabled, forKey: "isVideoMasterFrameEnabled") }
    }
    @Published public var lastRecordedVideoSpecs: PhotoWatermarkSpecs = PhotoWatermarkSpecs()
    @Published public var masterWatermarkDeviceName: String = "ALIGN STUDIO ULTRA" {
        didSet { UserDefaults.standard.set(masterWatermarkDeviceName, forKey: "masterWatermarkDeviceName") }
    }
    @Published public var masterWatermarkTheme: WatermarkTheme = .white {
        didSet { UserDefaults.standard.set(masterWatermarkTheme.rawValue, forKey: "masterWatermarkTheme") }
    }
    @Published public var masterWatermarkLogoStyle: WatermarkLogoStyle = .alignStudio {
        didSet { UserDefaults.standard.set(masterWatermarkLogoStyle.rawValue, forKey: "masterWatermarkLogoStyle") }
    }
    @Published public var masterWatermarkCustomLogoImage: UIImage? = nil
    @Published public var isShowingMasterWatermarkConfig: Bool = false {
        didSet {
            if oldValue != isShowingMasterWatermarkConfig {
                updateCameraHibernationState()
            }
        }
    }

    public func setMasterWatermarkCustomLogo(_ image: UIImage) {
        self.masterWatermarkCustomLogoImage = image
        self.masterWatermarkLogoStyle = .customImage
        let logoFileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("master_watermark_logo.png")
        if let data = image.pngData() {
            try? data.write(to: logoFileURL)
        }
    }

    // MARK: - Khóa Đường Chân Trời 360° (Gimbal-Grade C++20 Horizon Lock — Zero Shake, 1.00x Upright)
    public let horizonLockHUDState = HorizonLockHUDState()
    private var isRestoringInitialSettings: Bool = true

    @Published public var isHorizonLockEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isHorizonLockEnabled, forKey: "isHorizonLockEnabled")
            DeviceMotionService.shared.setHorizonTrackingActive(isHorizonLockEnabled)
            cameraService.isHorizonLockActive = isHorizonLockEnabled
            EffectVideoAssetRecorder.shared.isHorizonLock = isHorizonLockEnabled

            // Tight dynamic zero-black inscribed zoom: stays ~1.00x when upright (NEVER forces 2.15x zoom-in
            // or hijacks the user's chosen lens!), and expands smoothly only as tilt increases (0px black borders).
            HorizonLock360Engine.shared.setEnabled(isHorizonLockEnabled, useConstant360Scale: false)
            if !isHorizonLockEnabled {
                horizonLockHUDState.reset()
            }
            _ = isRestoringInitialSettings
        }
    }

    // MARK: - Thước Đo Cân Bằng Chân Trời (Horizon Leveler) & Hiệu Chuẩn Gyro
    public let horizonLevelerService = HorizonLevelerService.shared
    @Published public var isHorizonLevelerEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isHorizonLevelerEnabled, forKey: "isHorizonLevelerEnabled")
            syncHorizonLevelerLifecycle()
        }
    }
    // Non-@Published so 60Hz Horizon updates stay isolated inside HorizonLevelerView without re-diffing CameraMainView
    public var currentRollDegrees: Double = 0.0
    public var isDeviceLevel: Bool = false
    @Published public var gyroRollOffsetDegrees: Double = 0.0 {
        didSet {
            UserDefaults.standard.set(gyroRollOffsetDegrees, forKey: "gyroRollOffsetDegrees")
            horizonLevelerService.updateRollOffset(gyroRollOffsetDegrees)
        }
    }

    // MARK: - Smart Multi-Pass QR & Barcode Scanner (Apple Vision Native + Multi-QR Selector)
    @Published public var isQRScannerEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isQRScannerEnabled, forKey: "isQRScannerEnabled")
            if !isQRScannerEnabled {
                qrMultiSelector.reset()
                detectedQRCodes = []
                detectedQRCode = nil
                isShowingQRMultiListSheet = false
            }
            updateFrameProcessingConfiguration()
        }
    }
    @Published public private(set) var detectedQRCodes: [DetectedQRCode] = []
    @Published public private(set) var detectedQRCode: DetectedQRCode? = nil
    @Published public var isShowingQRMultiListSheet: Bool = false {
        didSet {
            if oldValue != isShowingQRMultiListSheet {
                updateCameraHibernationState()
            }
        }
    }
    @Published public var qrDetailSheetTarget: DetectedQRCode? = nil {
        didSet {
            if (oldValue == nil) != (qrDetailSheetTarget == nil) {
                updateCameraHibernationState()
            }
        }
    }
    private var qrMultiSelector = QRCodeMultiSelector()
    private var suppressedQRPayload: String? = nil
    private var suppressedQRUntil: CFTimeInterval = 0
    private var memoryWarningToken: CameraNotificationToken? = nil

    public var activeQRCodeIndex: Int {
        guard let active = detectedQRCode,
              let idx = detectedQRCodes.firstIndex(where: { $0.rawValue == active.rawValue }) else {
            return 0
        }
        return idx
    }

    public func handleScannedQRCodesUpdate(_ codes: [DetectedQRCode]) {
        guard isQRScannerEnabled,
              !isCameraHibernating,
              !isRecordingVideo,
              !isAISessionActive,
              !isShowingPhotographicStylePad,
              !isPhotoboothModeActive else {
            if detectedQRCode != nil || !detectedQRCodes.isEmpty {
                qrMultiSelector.reset()
                detectedQRCodes = []
                detectedQRCode = nil
                isShowingQRMultiListSheet = false
            }
            return
        }

        let now = CACurrentMediaTime()
        let activeSuppressed: String? = (suppressedQRPayload != nil && now < suppressedQRUntil) ? suppressedQRPayload : nil
        let selection = qrMultiSelector.select(from: codes, suppressedRawValue: activeSuppressed)

        guard let primary = selection.primary else {
            if detectedQRCode != nil || !detectedQRCodes.isEmpty {
                withAnimation(.easeOut(duration: 0.18)) {
                    detectedQRCodes = []
                    detectedQRCode = nil
                }
                if isShowingQRMultiListSheet {
                    isShowingQRMultiListSheet = false
                }
            }
            return
        }

        // Only publish full array when payload list changes or any box moves past deadband (prevents SwiftUI thrashing)
        let shouldUpdateList: Bool
        if detectedQRCodes.count != selection.allCodes.count {
            shouldUpdateList = true
        } else {
            shouldUpdateList = zip(detectedQRCodes, selection.allCodes).contains { prev, next in
                if prev.rawValue != next.rawValue { return true }
                let delta = abs(prev.normalizedBoundingBox.midX - next.normalizedBoundingBox.midX)
                    + abs(prev.normalizedBoundingBox.midY - next.normalizedBoundingBox.midY)
                    + abs(prev.normalizedBoundingBox.width - next.normalizedBoundingBox.width)
                return delta >= 0.010
            }
        }
        if shouldUpdateList {
            detectedQRCodes = selection.allCodes
        }
        if selection.allCodes.count <= 1 && isShowingQRMultiListSheet {
            isShowingQRMultiListSheet = false
        }

        let isNewPayload = (detectedQRCode?.rawValue != primary.rawValue)
        if isNewPayload {
            haptics.triggerLight()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                detectedQRCode = primary
            }
        } else if let prev = detectedQRCode {
            let boxDelta = abs(prev.normalizedBoundingBox.midX - primary.normalizedBoundingBox.midX)
                + abs(prev.normalizedBoundingBox.midY - primary.normalizedBoundingBox.midY)
                + abs(prev.normalizedBoundingBox.width - primary.normalizedBoundingBox.width)
            if boxDelta >= 0.010 {
                detectedQRCode = primary
            }
        }
    }

    /// Ghim trực tiếp một mã QR bất kỳ trong khung hình (khi có nhiều mã QR cùng lúc).
    public func selectQRCode(_ code: DetectedQRCode) {
        if suppressedQRPayload == code.rawValue {
            suppressedQRPayload = nil
            suppressedQRUntil = 0
        }
        qrMultiSelector.pin(rawValue: code.rawValue)
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            detectedQRCode = code
        }
    }

    public func dismissCurrentQRCode() {
        if let active = detectedQRCode {
            suppressedQRPayload = active.rawValue
            suppressedQRUntil = CACurrentMediaTime() + 8.0
            if qrMultiSelector.userPinnedRawValue == active.rawValue {
                qrMultiSelector.pin(rawValue: nil)
            }
        }
        let nextSelection = qrMultiSelector.select(
            from: detectedQRCodes,
            suppressedRawValue: suppressedQRPayload
        )
        withAnimation(.easeOut(duration: 0.18)) {
            detectedQRCodes = nextSelection.allCodes
            detectedQRCode = nextSelection.primary
        }
        if nextSelection.allCodes.count <= 1 {
            isShowingQRMultiListSheet = false
        }
    }

    public func copyDetectedQRCode(_ code: DetectedQRCode? = nil) {
        guard let target = code ?? detectedQRCode else { return }
        UIPasteboard.general.string = target.copyableText
        haptics.triggerSuccess()
        showHUDNotice(target.copySuccessMessage)
    }

    public func copyCustomQRText(_ text: String, notice: String) {
        UIPasteboard.general.string = text
        haptics.triggerSuccess()
        showHUDNotice(notice)
    }

    public func handleDetectedQRCodePrimaryAction(_ code: DetectedQRCode? = nil) {
        guard let target = code ?? detectedQRCode else { return }
        haptics.triggerSelectionChange()
        if let url = target.openableURL {
            UIApplication.shared.open(url)
        } else {
            qrDetailSheetTarget = target
        }
    }

    /// Chủ động giải phóng toàn bộ bộ đệm GPU / CoreImage / CoreML / Thumbnail khi iOS cảnh báo áp lực RAM (chống Jetsam).
    public func handleSystemMemoryWarning() {
        let beforeMB = CameraLogger.currentMemoryFootprintMB()
        frameProcessor.clearMemoryCaches()
        FilmFilterEngine.shared.clearCache()
        PhotoDarkroomRenderEngine.shared.clearCaches()
        UnifiedMetalColorEngine.shared.flushCaches()
        PhotoboothAssetManager.shared.clearCaches()
        PhotoboothColorGradingEngine.clearCaches()
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()
        if !isPhotoboothModeActive {
            PhotoboothLiveBackdropEngine.shared.releaseResources()
        } else {
            PhotoboothLiveBackdropEngine.shared.resetTemporalHistory()
        }
        if isPhotoboothModeActive {
            PhotoboothTimelapseRecorder.shared.trimForMemoryWarning()
        } else {
            PhotoboothTimelapseRecorder.shared.resetAll()
        }
        UltraWideWarpEngine.shared.clearCaches()
        DualCameraAssetRecorder.shared.clearCaches()
        EffectVideoAssetRecorder.shared.clearCaches()
        GalleryThumbnailMemoryCache.clearAll()
        YOLODetectionEngine.shared.releaseTransientCaches()
        NeuralSubjectIntelligenceEngine.shared.scheduleReleaseAllModelCaches()
        if !SpatialTrackingEngine.shared.isTrackingActive && aiSessionState == .idle {
            visionEngine.clearHeldBuffers()
        }
        let afterMB = CameraLogger.currentMemoryFootprintMB()
        CameraLogger.warning(
            String(format: "MemoryWarning relief executed: %.1fMB -> %.1fMB", beforeMB, afterMB),
            category: .general
        )
    }
    @Published public var gyroPitchOffsetDegrees: Double = 0.0 {
        didSet { UserDefaults.standard.set(gyroPitchOffsetDegrees, forKey: "gyroPitchOffsetDegrees") }
    }
    @Published public var lastGyroCalibrationDate: Date? = nil {
        didSet { UserDefaults.standard.set(lastGyroCalibrationDate?.timeIntervalSince1970, forKey: "lastGyroCalibrationDate") }
    }
    @Published public var isShowingGyroCalibration: Bool = false {
        didSet { updateCameraHibernationState() }
    }
    @Published public var isShowingCrashDiagnosticsSheet: Bool = false {
        didSet { updateCameraHibernationState() }
    }
    @Published public var showAbnormalExitBanner: Bool = false
    @Published public var isRunningStressTest: Bool = false
    @Published public var stressTestStatusText: String = ""
    @Published public var stressTestReportText: String = ""
    private var stressTestTask: Task<Void, Never>? = nil
    private var hasTriggeredLevelHaptic: Bool = false
    private var lastLevelHapticTime: TimeInterval = -.infinity

    /// Đồng bộ vòng đời Thước Cân Bằng qua duy nhất `DeviceMotionService.shared` (1 CMMotionManager toàn app).
    public func syncHorizonLevelerLifecycle() {
        horizonLevelerService.isHapticsEnabled = isProximityHapticsEnabled && !isAISessionActive && !isShutterPressing
        horizonLevelerService.onLevelStateUpdated = { [weak self] roll, level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.horizonLevelerService.isHapticsEnabled = self.isProximityHapticsEnabled && !self.isAISessionActive && !self.isShutterPressing
                self.currentRollDegrees = roll
                self.isDeviceLevel = level
            }
        }
        if isHorizonLevelerEnabled && !isCameraHibernating && !isAppInBackground {
            // Luôn dùng trọng lực hiệu chuẩn gốc nhà máy của Apple CoreMotion (tránh lệch vĩnh viễn do offset cũ)
            horizonLevelerService.start(rollOffsetDegrees: 0.0)
        } else {
            horizonLevelerService.stop()
        }
    }

    // MARK: - Direct RAW (Pure Multi-Frame Bayer RAW ISP-Bypass + LMC XML Config)
    @Published public var isDirectRAWEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isDirectRAWEnabled, forKey: DirectRAWConfigStore.enabledDefaultsKey)
            guard oldValue != isDirectRAWEnabled else { return }
            if isDirectRAWEnabled {
                if isLivePhotoEnabled {
                    isLivePhotoEnabled = false
                }
                if isUltraSharpEnabled {
                    isUltraSharpEnabled = false
                }
                cameraService.setDirectBayerRAWMode(true)
            } else {
                if directRAWProgressString != nil {
                    cancelDirectRAWCapture()
                }
                cameraService.setDirectBayerRAWMode(false)
                DirectRAWMetalEngine.shared.releaseAllResources()
                directRAWSessionStatus = .inactive
            }
        }
    }
    @Published public private(set) var directRAWSessionStatus: DirectRAWSessionStatus = .inactive
    @Published public var directRAWProgressString: String? = nil {
        didSet {
            if (oldValue == nil) != (directRAWProgressString == nil) {
                updateCameraHibernationState()
            }
        }
    }
    @Published public var directRAWProgressPercentage: Float = 0.0
    private var directRAWGeneration: UInt64 = 0
    private var directRAWPendingCaptureSeq: UInt64? = nil
    private var pendingDirectRAWMetadata: [String: Any]? = nil

    // MARK: - Ultra Sharp (Bậc 1: Computational Photography Multi-Frame Fusion)
    @Published public var isUltraSharpEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isUltraSharpEnabled, forKey: "isUltraSharpEnabled")
        }
    }
    @Published public var ultraSharpBurstCount: Int = 8 {
        didSet {
            UserDefaults.standard.set(ultraSharpBurstCount, forKey: "ultraSharpBurstCount")
        }
    }
    @Published public var ultraSharpProgressString: String? = nil {
        didSet {
            if (oldValue == nil) != (ultraSharpProgressString == nil) {
                updateCameraHibernationState()
            }
        }
    }
    @Published public var ultraSharpProgressPercentage: Float = 0.0
    private var ultraSharpGeneration: UInt64 = 0
    private var ultraSharpPendingCaptureSeq: UInt64? = nil

    public var zoomRevealRect: CGRect {
        guard isRevealingZoomTarget, pendingTargetZoomForReveal > 0 else {
            return CGRect(x: 0, y: 0, width: 1.0, height: 1.0)
        }
        let targetSize = min(1.0, max(0.18,
            zoomRevealStartDisplayZoom / pendingTargetZoomForReveal))

        if !isZoomRampPhase {
            let p = max(0.0, min(1.0, lockOnProgress))
            let size = 1.0 - (1.0 - targetSize) * p
            return CGRect(x: (1 - size) / 2, y: (1 - size) / 2,
                          width: size, height: size)
        } else {
            let ratio = targetSize + (1.0 - targetSize) * zoomExpansionProgress
            return CGRect(x: (1 - ratio) / 2, y: (1 - ratio) / 2,
                          width: ratio, height: ratio)
        }
    }

    public var zoomRevealTargetZoom: CGFloat { pendingTargetZoomForReveal }

    @Published public var exposureBias: Float = 0.0
    @Published public var activeFlashMode: AVCaptureDevice.FlashMode = .auto {
        didSet {
            UserDefaults.standard.set(activeFlashMode.rawValue, forKey: "activeFlashMode")
            cameraService.setFlashMode(activeFlashMode)
        }
    }

    // MARK: - Dual Concurrent Camera (PIP — Zero-Lag Swap & Smooth Transition)
    @Published public var isDualCameraActive: Bool = false
    @Published public var isDualCameraSupported: Bool = CameraService.isDualCameraSupported
    @Published public var dualCameraPIPCorner: DualCameraPIPCorner = .topTrailing
    @Published public var dualCameraPIPScale: CGFloat = 1.0
    @Published public var isDualCameraSwapped: Bool = false
    @Published public private(set) var isDualCameraTransitionInFlight: Bool = false

    public func toggleDualCamera() {
        guard isDualCameraSupported else {
            haptics.triggerError()
            showHUDNotice("Không hỗ trợ MultiCam")
            return
        }
        guard !isDualCameraTransitionInFlight else { return }
        guard !isCameraHibernating, !isAppInBackground,
              !isRecordingVideo, recordingState == .idle, !wantsVideoRecording,
              !isShutterPressing, !isModeTransitionInFlight, !isSwitchingCamera else {
            return
        }

        haptics.triggerSelectionChange()
        isDualCameraTransitionInFlight = true
        modeTransitionVeilTask?.cancel()
        withAnimation(.easeOut(duration: 0.10)) {
            isModeTransitionVeilVisible = true
        }

        if isDualCameraActive {
            cameraService.stopDualCamera(primaryPreviewLayer: self.previewLayer) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isDualCameraTransitionInFlight = false
                    self.isDualCameraActive = false
                    self.isDualCameraSwapped = false
                    self.isCameraReady = !self.isCameraHibernating && !self.isAppInBackground && self.cameraService.isAnySessionRunning
                    self.updateFrameProcessingConfiguration()
                    self.previewContainerView?.syncDualCameraPrimaryLayer(
                        nil,
                        isDualActive: false,
                        singleSession: self.cameraService.captureSession
                    )
                    self.previewContainerView?.updateMetalPreviewState(
                        isActive: self.shouldShowLiveFilmPreview,
                        isDualCamera: false,
                        preset: self.selectedFilmPreset,
                        intensity: Float(self.filmSimulationIntensity)
                    )
                    self.scheduleModeTransitionVeilDismiss()
                    self.showHUDNotice("Dual Cam: Tắt")
                }
            }
        } else {
            // Tự động tắt các chế độ xung đột (Chân trời 360° / Windowed Zoom / Ultra Sharp / 0.5x giả lập) thay vì chặn báo lỗi bắt tắt tay
            if isHorizonLockEnabled { isHorizonLockEnabled = false }
            if isWindowedZoomActive { isWindowedZoomActive = false }
            if isUltraSharpEnabled { isUltraSharpEnabled = false }
            if isSimulatedUltraWideActive {
                isSimulatedUltraWideActive = false
                simulatedUltraWideFactor = 1.0
            }
            cameraService.currentDualCameraPIPCorner = dualCameraPIPCorner
            cameraService.currentDualCameraPIPScale = dualCameraPIPScale
            cameraService.isDualCameraSwapped = isDualCameraSwapped
            DualCameraAssetRecorder.shared.pipCorner = dualCameraPIPCorner
            DualCameraAssetRecorder.shared.pipScale = dualCameraPIPScale
            DualCameraAssetRecorder.shared.isSwapped = isDualCameraSwapped

            cameraService.startDualCamera(primaryPreviewLayer: self.previewLayer) { [weak self] success in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isDualCameraTransitionInFlight = false
                    if success {
                        self.isDualCameraActive = true
                        self.isCameraReady = !self.isCameraHibernating && !self.isAppInBackground && self.cameraService.isAnySessionRunning
                        self.updateFrameProcessingConfiguration()
                        let mainLayer = self.isDualCameraSwapped
                            ? self.cameraService.secondaryPreviewLayer
                            : self.cameraService.multiCamPrimaryPreviewLayer
                        self.previewContainerView?.syncDualCameraPrimaryLayer(
                            mainLayer,
                            isDualActive: true,
                            singleSession: self.cameraService.captureSession
                        )
                        self.previewContainerView?.updateMetalPreviewState(
                            isActive: self.shouldShowLiveFilmPreview,
                            isDualCamera: true,
                            preset: self.selectedFilmPreset,
                            intensity: Float(self.filmSimulationIntensity)
                        )
                        self.scheduleModeTransitionVeilDismiss()
                        self.showHUDNotice("Dual Cam PIP: Bật")
                    } else {
                        self.isDualCameraActive = false
                        self.isDualCameraSwapped = false
                        self.isCameraReady = !self.isCameraHibernating && !self.isAppInBackground && self.cameraService.isAnySessionRunning
                        self.previewContainerView?.syncDualCameraPrimaryLayer(
                            nil,
                            isDualActive: false,
                            singleSession: self.cameraService.captureSession
                        )
                        self.previewContainerView?.updateMetalPreviewState(
                            isActive: self.shouldShowLiveFilmPreview,
                            isDualCamera: false,
                            preset: self.selectedFilmPreset,
                            intensity: Float(self.filmSimulationIntensity)
                        )
                        self.scheduleModeTransitionVeilDismiss()
                        self.showHUDNotice("Không thể mở Dual Cam")
                    }
                }
            }
        }
    }

    public func swapDualCameraFeeds() {
        guard isDualCameraActive, !isDualCameraTransitionInFlight else { return }
        haptics.triggerSelectionChange()
        isDualCameraSwapped.toggle()
        cameraService.isDualCameraSwapped = isDualCameraSwapped
        DualCameraAssetRecorder.shared.isSwapped = isDualCameraSwapped
        let mainLayer = isDualCameraSwapped
            ? cameraService.secondaryPreviewLayer
            : cameraService.multiCamPrimaryPreviewLayer
        previewContainerView?.syncDualCameraPrimaryLayer(
            mainLayer,
            isDualActive: true,
            singleSession: cameraService.captureSession
        )
        showHUDNotice(isDualCameraSwapped ? "Camera chính: Trước · PIP: Sau" : "Camera chính: Sau · PIP: Trước")
    }

    private func scheduleModeTransitionVeilDismiss() {
        modeTransitionVeilTask?.cancel()
        modeTransitionVeilTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                self.isModeTransitionVeilVisible = false
            }
        }
    }

    public func setDualCameraPIPCorner(_ corner: DualCameraPIPCorner) {
        dualCameraPIPCorner = corner
        cameraService.currentDualCameraPIPCorner = corner
        DualCameraAssetRecorder.shared.pipCorner = corner
    }

    public func setDualCameraPIPScale(_ scale: CGFloat) {
        let clamped = max(0.75, min(1.75, scale))
        dualCameraPIPScale = clamped
        cameraService.currentDualCameraPIPScale = clamped
        DualCameraAssetRecorder.shared.pipScale = clamped
    }

    public func showHUDNotice(_ text: String) {
        zoomHUDDismissWorkItem?.cancel()
        activeZoomHUDText = text
        withAnimation(.spring(response: 0.22, dampingFraction: 0.75)) {
            self.isZoomHUDVisible = true
        }

        let workItem = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.35)) {
                self?.isZoomHUDVisible = false
            }
        }
        zoomHUDDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    // MARK: - Screen Flash (Low-Light Selfie)
    @Published public var isScreenFlashOverlayVisible: Bool = false
    @Published public private(set) var currentCameraPosition: AVCaptureDevice.Position = .back
    @Published public private(set) var currentLiveISO: Float = 100
    @Published public private(set) var currentLiveExposureDuration: Double = 0.0
    private var previousScreenBrightness: CGFloat? = nil
    private var screenFlashWatchdogTask: Task<Void, Never>? = nil

    public var isFrontCamera: Bool {
        currentCameraPosition == .front
    }

    /// Phat hien dieu kien thieu sang cho camera truoc qua do choi Histogram hoac thong so ISO/man trap
    public var isLowLightCondition: Bool {
        let avgLum = RealtimeHistogramEngine.shared.averageLuminance
        if avgLum < 0.28 {
            return true
        }
        if currentLiveISO >= 450 || currentLiveExposureDuration >= 0.033 {
            return true
        }
        return false
    }

    /// Xac dinh xem co nen kich hoat Screen Flash khi chup anh khong
    public var shouldActivateScreenFlash: Bool {
        guard !captureMode.isVideo else { return false }
        guard isFrontCamera else { return false }
        switch activeFlashMode {
        case .on:
            return true
        case .auto:
            return isLowLightCondition
        case .off:
            return false
        @unknown default:
            return false
        }
    }
    @Published public var isPinchingZoom: Bool = false

    @Published public internal(set) var pendingSuggestedZoom: CGFloat = 1.0
    public private(set) var hasExecutedAutoZoomForSession: Bool = false
    private var lastAutoZoomExecutionTime: Date = .distantPast

    // MARK: - Auto-Zoom Execution (1x, 2x, 3x Zoom-In & Zoom-Out with Cooldown, Floor >= 1.0x & Hysteresis)
    public func applyAISuggestedZoom(_ targetZoom: CGFloat, force: Bool = false) {
        guard isAutoZoomEnabled else { return }
        guard targetZoom.isFinite, currentZoom.isFinite else { return }
        // Hard rule: Auto-zoom MUST NEVER automatically drop below 1.0x (Ultra-Wide 0.5x is manual-only).
        let safeTargetZoom = max(1.0, targetZoom)
        // Allow immediate Zoom-Out (e.g. 2x/3x -> 1.0x) even before alignmentPerfect
        let isImmediateZoomOut = force && safeTargetZoom < displayZoom - 0.10
        let stateAllowsZoom: Bool = {
            if aiSessionState == .alignmentPerfect { return true }
            if isImmediateZoomOut, case .targetPlaced = aiSessionState { return true }
            return false
        }()
        guard stateAllowsZoom, !isPinchingZoom,
              !hasExecutedAutoZoomForSession, !zoomAwaitingVerification,
              (hasFreshOpticalLock || isTargetLocked || isImmediateZoomOut),
              canZoomCurrentSubject(to: safeTargetZoom) else { return }

        // Freeze new auto-zoom decisions during active zoom transition or post-zoom settle window
        if !force && cameraService.isZoomTransitioningOrSettling {
            return
        }

        // Cooldown: Tối thiểu 0.8s giữa các lần tự động zoom
        let now = Date()
        let timeSinceLast = now.timeIntervalSince(lastAutoZoomExecutionTime)
        if !force && timeSinceLast < 0.8 {
            CameraLogger.info("Bỏ qua auto zoom do đang trong thời gian cooldown (\(String(format: "%.1f", timeSinceLast))s < 0.8s)", category: .ai)
            return
        }

        // Hysteresis: Nếu mức zoom hiện tại đã rất gần mục tiêu (sai số < 0.12), không zoom lại
        let diff = safeTargetZoom - displayZoom
        guard abs(diff) > 0.12 else { return }

        lastAutoZoomExecutionTime = now

        CameraLogger.info("Thực thi AI Auto-Zoom Điện Ảnh: \(displayZoom)x -> \(safeTargetZoom)x", category: .ai)

        triggerZoomRevealAnimation(targetZoom: safeTargetZoom)
    }

    public func triggerZoomRevealAnimation(targetZoom: CGFloat) {
        guard targetZoom.isFinite, targetZoom > 0, currentZoom.isFinite,
              !isPinchingZoom, !zoomAwaitingVerification else { return }
        // Hard rule: Auto-zoom NEVER drops below 1.0x (manual user taps/pinch still allow 0.5x).
        let safeTargetZoom = min(maxAvailableDisplayZoom, max(1.0, targetZoom))
        CameraLogger.checkpoint(
            "VM.triggerZoomReveal",
            detail: String(format: "from=%.2fx to=%.2fx (req=%.2fx)", Double(displayZoom), Double(safeTargetZoom), Double(targetZoom)),
            category: .capture
        )
        let targetDeviceZoom = cameraService.convertDisplayZoomToDeviceZoom(safeTargetZoom)
        let resolvedRevealDisplayZoom = cameraService.convertDeviceZoomToDisplayZoom(targetDeviceZoom)
        // Khớp với ZoomTransitionController.Policy.autoDeadband (0.12x) để không rơi vào vòng chờ 4.2s khi chênh lệch nhỏ
        guard abs(resolvedRevealDisplayZoom - displayZoom) >= 0.12 else { return }
        hasExecutedAutoZoomForSession = true
        postZoomRecovery.reset()
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        zoomVerified = false
        zoomAwaitingVerification = true
        zoomFallbackAfter = .infinity
        zoomStartFrameTimestamp = frameProcessor.latestTrackingFrameSnapshot()?.1.timestamp ?? CACurrentMediaTime()
        postZoomFaceMinimumTimestamp = -Double.infinity
        pendingTargetZoomForReveal = resolvedRevealDisplayZoom
        presentZoomChangeHUD(displayZoom: safeTargetZoom)
        alignmentGate.reset()
        zoomRevealStartDisplayZoom = max(0.5, displayZoom)
        zoomRevealStartsIn = safeTargetZoom > displayZoom
        liveZoomFactorForReveal = displayZoom
        isZoomRampPhase = false
        lockOnProgress = 0.0
        zoomExpansionProgress = 0.0
        isRevealingZoomTarget = true
        let pinGeneration = targetPinGeneration
        let smoothDuration = max(0.42, cameraService.estimatedSmoothZoomDuration(from: displayZoom, to: safeTargetZoom))
        let previewWaveHoldDuration: TimeInterval = 0.62

        // Giai đoạn 1 (0.00s -> 0.62s): Khung cắt đích + sóng chấm 2 tầng (1x mịn -> để lại lưới neo 2x) lan tự nhiên ra 4 góc
        withAnimation(.easeOut(duration: 0.28)) {
            lockOnProgress = 1.0
        }

        // Giai đoạn 1b (0.46s): Vòng ánh sáng cam-vàng kích hoạt nhẹ trên nút zoom hiện tại ngay trước khi trượt ống kính
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { [weak self] in
            guard let self = self, self.targetPinGeneration == pinGeneration,
                  self.zoomAwaitingVerification, !self.isPinchingZoom,
                  self.isRevealingZoomTarget else { return }
            self.liveZoomVisualState.setAIZoomHighlightActive(true)
        }

        // Giai đoạn 2 (0.62s): Khởi chạy zoom quang học mượt đồng bộ 1:1 với khung mở rộng & nút zoom trượt sang tiêu cự đích
        DispatchQueue.main.asyncAfter(deadline: .now() + previewWaveHoldDuration) { [weak self] in
            guard let self = self, self.targetPinGeneration == pinGeneration,
                  self.zoomAwaitingVerification, !self.isPinchingZoom else { return }
            self.selectedZoomPreset = self.resolveClosestZoomPreset(for: safeTargetZoom)
            self.isZoomRampPhase = true
            self.isSimulatedUltraWideActive = false
            self.simulatedUltraWideFactor = 1.0
            self.cameraService.applyUnifiedDisplayZoom(
                safeTargetZoom,
                source: .auto,
                smooth: true,
                allowPhysicalSwitch: true,
                reason: "AI.triggerZoomReveal"
            ) { [weak self] actualDeviceZoom in
                guard let self,
                      self.targetPinGeneration == pinGeneration,
                      self.zoomAwaitingVerification else { return }
                let settledDisp: CGFloat
                if let actualDev = actualDeviceZoom {
                    settledDisp = self.cameraService.convertDeviceZoomToDisplayZoom(actualDev)
                    if !self.cameraService.isZoomTransitioningOrSettling {
                        self.currentZoom = actualDev
                        self.displayZoom = settledDisp
                    }
                } else {
                    settledDisp = self.displayZoom
                }
                // Nếu ZoomTransitionController từ chối lệnh zoom (cooldown đảo chiều, hysteresis chuyển ống kính,
                // giới hạn 10 lần/phút hoặc camera kẹp maxZoom), mở khóa ngay lập tức thay vì treo 4.2s + 1.8s!
                let wasRejectedOrClamped = actualDeviceZoom == nil ||
                    (abs(settledDisp - self.pendingTargetZoomForReveal) > 0.12 && !self.cameraService.isZoomTransitioningOrSettling)
                if wasRejectedOrClamped {
                    CameraLogger.warning(
                        String(format: "VM.triggerZoomReveal: zoom rejected/clamped (actual=%.2fx vs target=%.2fx) -> unlock immediately",
                               Double(settledDisp), Double(self.pendingTargetZoomForReveal)),
                        category: .ai
                    )
                    self.zoomVerificationTask?.cancel()
                    self.zoomVerificationTask = nil
                    self.zoomVerified = true
                    self.zoomAwaitingVerification = false
                    self.zoomFallbackAfter = .infinity
                    self.pendingSuggestedZoom = settledDisp
                    self.aiSuggestedZoom = settledDisp
                    self.alignmentGate.reset()
                    if self.isTargetLocked {
                        self.alignmentGate.lockTarget()
                    }
                    self.lastFailedCaptureOpticalTimestamp = -.infinity
                    self.lastFailedCaptureAttemptTime = -.infinity
                    self.issueAutoFocus()
                    withAnimation(.easeOut(duration: 0.22)) {
                        self.isRevealingZoomTarget = false
                        self.isZoomRampPhase = false
                        self.zoomExpansionProgress = 0.0
                        self.lockOnProgress = 0.0
                    }
                    self.selectedZoomPreset = self.resolveClosestZoomPreset(for: settledDisp)
                    self.applyPlannedEVBiasIfNeeded()
                }
            }

            withAnimation(.easeInOut(duration: smoothDuration)) {
                self.zoomExpansionProgress = 1.0
            }
        }
        zoomVerificationTask?.cancel()
        zoomVerificationTask = Task { [weak self] in
            await self?.verifyZoomAfterRamp(
                pinGeneration: pinGeneration,
                expectedDuration: smoothDuration + previewWaveHoldDuration
            )
        }
    }

    // AI Framing & Composition
    @Published public var framingResult: FramingTargetResult?
    public var alignmentState: FramingAlignmentState = .analyzing
    @Published public var isSmartExposureEnabled: Bool = true
    @Published public internal(set) var plannedEVBias: Float = 0.0
    private var autoFocusPolicy = AutoFocusCapturePolicy()

    // MARK: - Kho Chức Năng (Feature Drawer & Quick Tools)
    @Published public var isFunctionDrawerOpen: Bool = false {
        didSet {
            if isFunctionDrawerOpen && isShowingPhotographicStylePad {
                isShowingPhotographicStylePad = false
            }
        }
    }
    @Published public var viewfinderGridStyle: ViewfinderGridStyle = .off {
        didSet {
            UserDefaults.standard.set(viewfinderGridStyle.rawValue, forKey: "viewfinderGridStyle")
            let visible = viewfinderGridStyle.isVisible
            if isManualGridVisible != visible {
                isManualGridVisible = visible
            }
        }
    }
    @Published public var isManualGridVisible: Bool = false {
        didSet {
            UserDefaults.standard.set(isManualGridVisible, forKey: "isManualGridVisible")
            if isManualGridVisible && viewfinderGridStyle == .off {
                viewfinderGridStyle = .ruleOfThirds
            } else if !isManualGridVisible && viewfinderGridStyle != .off {
                viewfinderGridStyle = .off
            }
        }
    }

    /// Xoay vòng các kiểu lưới: Tắt → 1/3 → Tỷ lệ vàng → Đường chéo → Vuông 4×4 → Tâm ngắm → Tắt
    public func cycleViewfinderGridStyle() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
            viewfinderGridStyle = viewfinderGridStyle.next
        }
        syncActiveGuidelineFromLegacyGridStyle()
        showHUDNotice(viewfinderGridStyle == .off ? "Lưới: Tắt" : "Lưới: \(viewfinderGridStyle.shortLabel)")
    }

    // MARK: - Expanded 31 Composition Guidelines, Double-Tap Main Subject & AI Compose 2 (Beta)

    @Published public var activeGuideline: CompositionGuideline = .off {
        didSet {
            UserDefaults.standard.set(activeGuideline.rawValue, forKey: "activeCompositionGuideline")
            let mappedLegacy = Self.legacyGridStyle(for: activeGuideline)
            if viewfinderGridStyle != mappedLegacy {
                viewfinderGridStyle = mappedLegacy
            }
        }
    }

    @Published public var activeGuidelineOrientation: CompositionGuidelineOrientation = .normal {
        didSet {
            UserDefaults.standard.set(activeGuidelineOrientation.rawValue, forKey: "activeGuidelineOrientation")
        }
    }

    @Published public var isGuidelinesPickerPresented: Bool = false

    @Published public var isAIComposeV2BetaEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isAIComposeV2BetaEnabled, forKey: "isAIComposeV2BetaEnabled")
            if !isAIComposeV2BetaEnabled && isAIComposeV2SessionActive {
                cancelAIComposeV2Session()
            }
            AIComposeV2DirectorService.shared.setPosePrebufferEnabled(isAIComposeV2BetaEnabled && !isCameraHibernating)
        }
    }

    // Dedicated AI Compose 2 Configuration (100% independent from AI Compose 1)
    @Published public var aiComposeV2EngineMode: AIComposeV2EngineMode = .hybridAuto {
        didSet {
            UserDefaults.standard.set(aiComposeV2EngineMode.rawValue, forKey: "aiComposeV2_engineMode")
        }
    }

    @Published public var aiComposeV2FramingStyle: AIComposeV2FramingStyle = .editorial {
        didSet {
            UserDefaults.standard.set(aiComposeV2FramingStyle.rawValue, forKey: "aiComposeV2_framingStyle")
        }
    }

    @Published public var aiComposeV2AutoOpticalZoom: Bool = false {
        didSet {
            UserDefaults.standard.set(aiComposeV2AutoOpticalZoom, forKey: "aiComposeV2_autoOpticalZoom")
        }
    }

    @Published public var aiComposeV2CloudModelID: String = "" {
        didSet {
            UserDefaults.standard.set(aiComposeV2CloudModelID, forKey: "aiComposeV2_cloudModelID")
        }
    }

    @Published public var aiComposeV2ShowLiveScore: Bool = true {
        didSet {
            UserDefaults.standard.set(aiComposeV2ShowLiveScore, forKey: "aiComposeV2_showLiveScore")
            aiComposeV2OverlayState.showLiveScoreMeter = aiComposeV2ShowLiveScore
        }
    }

    public var aiComposeV2Config: AIComposeV2Config {
        AIComposeV2Config(
            engineMode: aiComposeV2EngineMode,
            framingStyle: aiComposeV2FramingStyle,
            autoOpticalZoom: aiComposeV2AutoOpticalZoom,
            preferredCloudModelID: aiComposeV2CloudModelID,
            showLiveScoreMeter: aiComposeV2ShowLiveScore
        )
    }

    public var aiComposeV2ConfigSummary: String {
        "\(aiComposeV2EngineMode.shortLabel) · \(aiComposeV2FramingStyle.titleVietnamese)"
    }

    @Published public var mainSubjectToastText: String? = nil
    @Published public private(set) var isAIComposeV2SessionActive: Bool = false

    /// Isolated high-frequency overlay states (zero CameraMainView re-renders during 20-120Hz tracking)
    public let mainSubjectOverlayState = MainSubjectOverlayState()
    public let aiComposeV2OverlayState = AIComposeV2OverlayState()
    public let liveSubjectBoxesState = LiveSubjectBoxesOverlayState()

    private var mainSubjectToastDismissTask: Task<Void, Never>? = nil
    private var aiComposeV2Task: Task<Void, Never>? = nil
    private var aiComposeV2Generation: UInt64 = 0
    private var aiComposeV2DidTriggerReadyHaptic: Bool = false
    private var aiComposeV2DidAutoCapture: Bool = false
    private var userExplicitlyLockedMainSubject: Bool = false

    public func selectCompositionGuideline(_ guideline: CompositionGuideline) {
        if activeGuideline != guideline {
            activeGuidelineOrientation = .normal
            withAnimation(.easeInOut(duration: 0.20)) {
                activeGuideline = guideline
            }
        }
    }

    public func cycleGuidelineOrientation() {
        guard activeGuideline.supportsOrientationFlip else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            activeGuidelineOrientation = activeGuidelineOrientation.next
        }
    }

    private func syncActiveGuidelineFromLegacyGridStyle() {
        let next: CompositionGuideline
        switch viewfinderGridStyle {
        case .off: next = .off
        case .ruleOfThirds: next = .ruleOfThirds
        case .goldenRatio: next = .phiGrid
        case .diagonal: next = .xDiagonal
        case .square4x4: next = .grid4x4
        case .centerCrosshair: next = .cross
        }
        if activeGuideline != next {
            activeGuideline = next
        }
    }

    private static func legacyGridStyle(for guideline: CompositionGuideline) -> ViewfinderGridStyle {
        switch guideline {
        case .off: return .off
        case .ruleOfThirds, .oneThirdVertical, .twoThirdsVertical, .oneThirdHorizontal,
             .twoThirdsHorizontal, .verticalThirds, .horizontalThirds:
            return .ruleOfThirds
        case .phiGrid, .goldenSpiral:
            return .goldenRatio
        case .diagonalTopLeft, .diagonalBottomLeft, .triangleV, .xDiagonal,
             .goldenTriangle, .harmoniousTriangle, .baroqueDiagonal:
            return .diagonal
        case .grid4x4:
            return .square4x4
        case .centerVertical, .centerHorizontal, .cross, .circle, .frameInFrame,
             .diamond, .lArrangement, .radialCenter, .radialUpperLeft,
             .radialUpperRight, .radialLowerLeft, .radialLowerRight,
             .convergingLines, .compoundCurve:
            return .centerCrosshair
        }
    }

    public func showMainSubjectToast(_ text: String) {
        mainSubjectToastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) {
            mainSubjectToastText = text
        }
        mainSubjectToastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_350_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                if self.mainSubjectToastText == text {
                    self.mainSubjectToastText = nil
                }
            }
        }
    }

    private func setupMainSubjectTrackerCallbacks() {
        MainSubjectLockTracker.shared.onTrackUpdate = { [weak self] rect, conf, isOccluded in
            Task { @MainActor [weak self] in
                self?.handleMainSubjectTrackUpdate(rect: rect, confidence: conf, isOccluded: isOccluded)
            }
        }
        MainSubjectLockTracker.shared.onTrackLost = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleMainSubjectTrackLost()
            }
        }
        LiveSubjectDetectorEngine.shared.onBoxesUpdated = { [weak self] boxes in
            Task { @MainActor [weak self] in
                guard let self, self.showDetectionBoxes else { return }
                self.liveSubjectBoxesState.update(boxes)
            }
        }
        HorizonLock360Engine.shared.onHUDUpdate = { [weak self] deg, frozen in
            Task { @MainActor [weak self] in
                guard let self, self.isHorizonLockEnabled else { return }
                self.horizonLockHUDState.sync(rollDegrees: deg, isOverheadFrozen: frozen)
            }
        }
    }

    /// Double-tap on viewfinder object to lock/unlock Main Subject (C++20 Gyro+ZNCC 60/120fps tracker).
    public func handleDoubleTapMainSubject(at normalizedPoint: CGPoint) {
        guard !isCameraHibernating,
              !captureMode.isVideo,
              !isRecordingVideo,
              !isPhotoboothModeActive,
              !isShowingPhotographicStylePad,
              !isWindowedZoomActive,
              aiSessionState != .capturing else { return }

        // If user already has a Main Subject locked and double-taps inside (padded) box -> deselect
        if mainSubjectOverlayState.isLocked,
           let currentRect = mainSubjectOverlayState.normalizedRect,
           MainSubjectTrackerMath.isPointInsidePaddedRect(normalizedPoint, rect: currentRect, normalizedPadding: 0.085) {
            haptics.triggerSelectionChange()
            clearMainSubjectLock(showToast: true)
            return
        }

        // Sync live optics FOV into C++20 SO(3) gyro predictor before locking
        let liveFOV = max(12.0, Double(cameraService.effectiveVideoFieldOfView) / max(0.5, Double(displayZoom)))
        let liveAspect = Double(SpatialTrackingEngine.shared.currentBufferAspect)
        MainSubjectLockTracker.shared.updateCameraOptics(fovVerticalDeg: liveFOV, aspectWidthOverHeight: liveAspect)

        // Merge fresh multi-subject detections (Faces/Pets/Objects) + hero entities for instant <0.5ms snap
        var candidates: [(rect: CGRect, label: String?)] = liveSubjectBoxesState.boxes.map {
            ($0.rect, $0.label)
        }
        candidates.append(contentsOf: heroDetectedEntities.map { ($0.rect, $0.label) })

        let latestBuffer = frameProcessor.latestPixelBufferSnapshot()
        let zoom = displayZoom
        haptics.triggerSelectionChange()
        userExplicitlyLockedMainSubject = true

        MainSubjectLockTracker.shared.snapAndLock(
            at: normalizedPoint,
            pixelBuffer: latestBuffer,
            existingCandidates: candidates,
            zoom: zoom
        ) { [weak self] snappedRect, label in
            Task { @MainActor [weak self] in
                guard let self, self.userExplicitlyLockedMainSubject else { return }
                self.mainSubjectOverlayState.setLocked(rect: snappedRect, label: label, confidence: 1.0)
                self.showMainSubjectToast("Main subject selected")
            }
        }
    }

    public func clearMainSubjectLock(showToast: Bool) {
        let wasLocked = mainSubjectOverlayState.isLocked || userExplicitlyLockedMainSubject
        userExplicitlyLockedMainSubject = false
        mainSubjectOverlayState.clear()
        MainSubjectLockTracker.shared.stopAndRelease()
        if showToast && wasLocked {
            showMainSubjectToast("Main subject cleared")
        }
    }

    private func handleMainSubjectTrackUpdate(rect: CGRect, confidence: Float, isOccluded: Bool = false) {
        if mainSubjectOverlayState.isLocked {
            mainSubjectOverlayState.updateTracked(rect: rect, confidence: confidence, isOccluded: isOccluded)
        }
    }

    private func handleMainSubjectTrackLost() {
        if userExplicitlyLockedMainSubject {
            userExplicitlyLockedMainSubject = false
            mainSubjectOverlayState.clear()
            showMainSubjectToast("Main subject cleared")
        }
    }

    // MARK: - AI Compose 2 (Next-Gen 3D World-Locked Optical Director) Session Lifecycle

    public func startAIComposeV2Session() {
        if isAIComposeV2SessionActive {
            cancelAIComposeV2Session()
            return
        }
        if isCameraHibernating { return }
        let isOperationalV2 = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
        guard isOperationalV2, recordingState == .idle, !wantsVideoRecording, !isShutterPressing else { return }
        if isDualCameraActive {
            exitDualCameraIfNeeded { [weak self] in
                self?.startAIComposeV2Session()
            }
            return
        }
        if captureMode.isVideo {
            selectCaptureMode(.photo) { [weak self] ok in
                guard let self, ok else { return }
                self.startAIComposeV2Session()
            }
            return
        }
        if isWindowedZoomActive { isWindowedZoomActive = false }

        guard let pixelBuffer = frameProcessor.latestPixelBufferSnapshot() else { return }

        // Ensure 200Hz CoreMotion SLERP pose buffer is active BEFORE async analysis runs!
        AIComposeV2DirectorService.shared.setPosePrebufferEnabled(true)
        let captureTimestamp = AIComposeV2DirectorService.shared.currentPoseTimestamp()

        aiComposeV2Task?.cancel()
        aiComposeV2Generation &+= 1
        let gen = aiComposeV2Generation
        aiComposeV2DidTriggerReadyHaptic = false
        aiComposeV2DidAutoCapture = false

        isAIComposeV2SessionActive = true
        aiComposeV2OverlayState.beginAnalyzing(showLiveScoreMeter: aiComposeV2ShowLiveScore)
        haptics.triggerSelectionChange()

        let currentZoomSnapshot = max(1.0, displayZoom)
        let maxZoomSnapshot = min(5.0, maxAvailableDisplayZoom)
        let captureOptics = NCV2OpticsCalibrationC(
            fovLongDegrees: Double(cameraService.effectiveVideoFieldOfView),
            aspectWidthOverHeight: Double(SpatialTrackingEngine.shared.currentBufferAspect),
            displayZoom: Double(currentZoomSnapshot),
            cx: 0.5,
            cy: 0.5
        )
        let lockedRectSnapshot: CGRect? = mainSubjectOverlayState.isLocked ? mainSubjectOverlayState.normalizedRect : nil
        let preferredGuidelineSnapshot: CompositionGuideline? = activeGuideline.isVisible ? activeGuideline : nil
        let configSnapshot = aiComposeV2Config
        let shouldTryCloud: Bool = {
            switch configSnapshot.engineMode {
            case .localOnly:
                return false
            case .cloudPreferred:
                return geminiService.hasAPIKey
            case .hybridAuto:
                return geminiService.hasAPIKey && NetworkMonitor.shared.checkConnection().isConnected
            }
        }()

        let pbBox = AIComposeV2PixelBufferBox(pixelBuffer)

        aiComposeV2Task = Task.detached(priority: .userInitiated) { [weak self] in
            var result: AIComposeV2Result? = nil

            // Dedicated Cloud AI Compose 2 path (falls back seamlessly to on-device if offline/error)
            if shouldTryCloud {
                let ci = CIImage(cvPixelBuffer: pbBox.value)
                let scale = min(1.0, 1280.0 / max(1.0, max(ci.extent.width, ci.extent.height)))
                let scaled = scale < 0.999 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
                if let cg = CompositionImageRenderer.createSharedCGImage(
                    scaled,
                    from: scaled.extent,
                    colorSpace: CGColorSpaceCreateDeviceRGB()
                ) {
                    result = await AIComposeV2CloudAdvisor.shared.analyze(
                        cgImage: cg,
                        currentZoom: currentZoomSnapshot,
                        maxZoom: maxZoomSnapshot,
                        lockedMainSubjectRect: lockedRectSnapshot,
                        preferredGuideline: preferredGuidelineSnapshot,
                        config: configSnapshot
                    )
                }
            }

            if result == nil && !Task.isCancelled {
                result = AIComposeV2Engine.shared.analyze(
                    pixelBuffer: pbBox.value,
                    currentZoom: currentZoomSnapshot,
                    maxZoom: maxZoomSnapshot,
                    lockedMainSubjectRect: lockedRectSnapshot,
                    preferredGuideline: preferredGuidelineSnapshot,
                    config: configSnapshot,
                    isCancelled: { Task.isCancelled }
                )
            }

            let finalResult = result
            await MainActor.run { [weak self] in
                guard let self,
                      self.aiComposeV2Generation == gen,
                      self.isAIComposeV2SessionActive else { return }
                guard let finalResult else {
                    self.cancelAIComposeV2Session()
                    return
                }
                self.aiComposeV2OverlayState.presentResult(finalResult, initialZoom: self.displayZoom)
                let rollDeg = Double(DeviceMotionService.shared.horizonRollAngle) * 180.0 / .pi

                // Anchor directly onto the 3D world sphere S^2 using the exact SLERP pose at `captureTimestamp`!
                _ = AIComposeV2DirectorService.shared.anchorSession(
                    plan: finalResult.primaryPlan,
                    captureTimestamp: captureTimestamp,
                    captureOptics: captureOptics,
                    initialPixelBuffer: pbBox.value,
                    currentZoom: self.displayZoom,
                    rollDegrees: rollDeg
                ) { [weak self] tick in
                    DispatchQueue.main.async { [weak self] in
                        self?.handleAIComposeV2DirectorTick(tick, expectedGeneration: gen)
                    }
                }

                if configSnapshot.autoOpticalZoom &&
                   abs(finalResult.primaryPlan.recommendedZoom - self.displayZoom) >= 0.22 {
                    self.applyAIComposeV2RecommendedZoom(finalResult.primaryPlan.recommendedZoom)
                }
                self.haptics.triggerSelectionChange()
            }
        }
    }

    private func handleAIComposeV2DirectorTick(_ tick: AIComposeV2DirectorTick, expectedGeneration: UInt64) {
        guard isAIComposeV2SessionActive, aiComposeV2Generation == expectedGeneration else { return }
        aiComposeV2OverlayState.updateLiveDirector(
            rect: tick.directorState.subjectRect,
            update: tick.coachingUpdate
        )
        if tick.didJustLock {
            haptics.triggerSelectionChange()
        }
        if tick.didJustBecomeReady && !aiComposeV2DidTriggerReadyHaptic {
            aiComposeV2DidTriggerReadyHaptic = true
            haptics.triggerSelectionChange()
        } else if !tick.coachingUpdate.isAligned {
            aiComposeV2DidTriggerReadyHaptic = false
        }
        if (tick.didJustBecomeReady || tick.coachingUpdate.isReadyToCapture),
           isAutoCaptureOnAlignEnabled, !aiComposeV2DidAutoCapture, !isShutterPressing {
            aiComposeV2DidAutoCapture = true
            takePhotoManual()
        }
    }

    public func cancelAIComposeV2Session() {
        aiComposeV2Task?.cancel()
        aiComposeV2Task = nil
        aiComposeV2Generation &+= 1
        aiComposeV2DidTriggerReadyHaptic = false
        aiComposeV2DidAutoCapture = false
        isAIComposeV2SessionActive = false
        aiComposeV2OverlayState.reset()
        AIComposeV2DirectorService.shared.stopSession()
    }

    public func selectAIComposeV2Plan(at index: Int) {
        guard isAIComposeV2SessionActive else { return }
        aiComposeV2DidTriggerReadyHaptic = false
        aiComposeV2DidAutoCapture = false
        aiComposeV2OverlayState.selectPlan(at: index, currentZoom: displayZoom)
        if let plan = aiComposeV2OverlayState.activePlan {
            let rollDeg = Double(DeviceMotionService.shared.horizonRollAngle) * 180.0 / .pi
            AIComposeV2DirectorService.shared.switchPlan(
                plan,
                currentZoom: displayZoom,
                rollDegrees: rollDeg
            )
            if aiComposeV2AutoOpticalZoom && abs(plan.recommendedZoom - displayZoom) >= 0.22 {
                applyAIComposeV2RecommendedZoom(plan.recommendedZoom)
            }
        }
    }

    public func cycleAIComposeV2AlternativePlan() {
        guard isAIComposeV2SessionActive else { return }
        aiComposeV2DidTriggerReadyHaptic = false
        aiComposeV2DidAutoCapture = false
        aiComposeV2OverlayState.cycleAlternativePlan(currentZoom: displayZoom)
        if let plan = aiComposeV2OverlayState.activePlan {
            let rollDeg = Double(DeviceMotionService.shared.horizonRollAngle) * 180.0 / .pi
            AIComposeV2DirectorService.shared.switchPlan(
                plan,
                currentZoom: displayZoom,
                rollDegrees: rollDeg
            )
        }
    }

    public func applyAIComposeV2RecommendedZoom(_ targetZoom: CGFloat) {
        guard isAIComposeV2SessionActive else { return }
        let clamped = max(minAvailableDisplayZoom, min(min(5.0, maxAvailableDisplayZoom), targetZoom))
        aiComposeV2OverlayState.markZoomApplied()
        setZoom(clamped)
        AIComposeV2DirectorService.shared.updateLiveOptics(
            fovLongDegrees: Double(cameraService.effectiveVideoFieldOfView),
            aspectWidthOverHeight: Double(SpatialTrackingEngine.shared.currentBufferAspect),
            displayZoom: Double(clamped)
        )
    }

    // MARK: - Hệ thống Kiểm soát Điều kiện Khả dụng (Capability Gating)
    public var featureContext: CameraFeatureContext {
        CameraFeatureContext(
            isVideo: captureMode.isVideo,
            isRecordingVideo: isRecordingVideo,
            isFrontCamera: isFrontCamera,
            isDualCameraActive: isDualCameraActive,
            isDualCameraSupported: isDualCameraSupported,
            isUltraSharpEnabled: isUltraSharpEnabled,
            isWindowedZoomActive: isWindowedZoomActive,
            isHorizonLockEnabled: isHorizonLockEnabled,
            isAISessionActive: aiSessionState.isSessionActive,
            selectedPhotoFormat: selectedPhotoFormat,
            canSwitchCamera: canSwitchCamera
        )
    }

    public func featureAvailability(_ feature: CameraFeature) -> FeatureAvailability {
        CameraFeatureGate.availability(for: feature, in: featureContext)
    }

    /// Thực thi hành động nếu thỏa điều kiện; nếu bị khóa sẽ rung cảnh báo nhẹ và hiển thị rõ điều kiện mở khóa trên HUD
    public func attemptFeature(_ feature: CameraFeature, perform action: () -> Void) {
        switch featureAvailability(feature) {
        case .available:
            action()
        case .disabled(_, let detailReason):
            haptics.triggerError()
            showHUDNotice(detailReason)
        }
    }

    // MARK: - 1-Tap Auto-Resolution Helpers (Tự hóa giải xung đột như Camera gốc Apple, không bắt tắt tay nút ẩn)

    public func exitDualCameraIfNeeded(then action: @escaping () -> Void) {
        guard !isCameraHibernating, !isAppInBackground else { return }
        guard isDualCameraActive else {
            action()
            return
        }
        guard !isDualCameraTransitionInFlight,
              !isRecordingVideo, recordingState == .idle, !wantsVideoRecording, !isShutterPressing else { return }
        isDualCameraTransitionInFlight = true
        modeTransitionVeilTask?.cancel()
        withAnimation(.easeOut(duration: 0.10)) {
            isModeTransitionVeilVisible = true
        }
        cameraService.stopDualCamera(primaryPreviewLayer: self.previewLayer) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isDualCameraTransitionInFlight = false
                self.isDualCameraActive = false
                self.isDualCameraSwapped = false
                self.isCameraReady = !self.isCameraHibernating && !self.isAppInBackground && self.cameraService.isAnySessionRunning
                self.updateFrameProcessingConfiguration()
                self.previewContainerView?.syncDualCameraPrimaryLayer(
                    nil,
                    isDualActive: false,
                    singleSession: self.cameraService.captureSession
                )
                self.previewContainerView?.updateMetalPreviewState(
                    isActive: self.shouldShowLiveFilmPreview,
                    isDualCamera: false,
                    preset: self.selectedFilmPreset,
                    intensity: Float(self.filmSimulationIntensity)
                )
                self.scheduleModeTransitionVeilDismiss()
                guard !self.isCameraHibernating, !self.isAppInBackground else { return }
                action()
            }
        }
    }

    public func toggleHorizonLockSmart() {
        attemptFeature(.horizonLock) {
            if !self.isHorizonLockEnabled && self.isWindowedZoomActive {
                self.isWindowedZoomActive = false
            }
            self.exitDualCameraIfNeeded { [weak self] in
                self?.toggleHorizonLock()
            }
        }
    }

    public func cycleAspectRatioSmart() {
        attemptFeature(.aspectRatio) {
            self.exitDualCameraIfNeeded { [weak self] in
                self?.cycleAspectRatio()
            }
        }
    }

    public func toggleWindowedZoomSmart() {
        attemptFeature(.windowedZoom) {
            self.exitDualCameraIfNeeded { [weak self] in
                guard let self else { return }
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    if !self.isWindowedZoomActive && self.isHorizonLockEnabled {
                        self.isHorizonLockEnabled = false
                    }
                    self.isWindowedZoomActive.toggle()
                    if self.isWindowedZoomActive && self.windowedZoomFocalLength <= 24.5 {
                        self.windowedZoomFocalLength = 50.0
                    }
                }
            }
        }
    }

    public func toggleLivePhotoSmart() {
        attemptFeature(.livePhoto) {
            if !self.isLivePhotoEnabled && self.selectedPhotoFormat == .dng {
                self.selectedPhotoFormat = .heif
                self.showHUDNotice("Đã chuyển sang HEIF cho Live Photo")
            }
            self.exitDualCameraIfNeeded { [weak self] in
                guard let self else { return }
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
                self.isLivePhotoEnabled.toggle()
            }
        }
    }

    public func prepareForFilmOrStyles() {
        if !captureMode.isVideo && selectedPhotoFormat == .dng {
            selectedPhotoFormat = .heif
            showHUDNotice("Đã chuyển sang HEIF để áp màu")
        }
    }
    @Published public var captureTimerSeconds: Int = 0 // 0s, 3s, 10s
    @Published public var countdownSecondsRemaining: Int = 0 {
        didSet {
            if countdownSecondsRemaining > 0 && countdownSecondsRemaining != oldValue {
                haptics.triggerCountdownTick(secondsLeft: countdownSecondsRemaining)
            }
        }
    }
    private var countdownTimer: Timer? = nil
    @Published public private(set) var plannedLightingScene: String = "normal"
    @Published public private(set) var plannedLightingDescription: String = ""
    @Published public var detectedScene: DetectedSceneType = .general
    @Published public var detectedSubjectRects: [CGRect] = []
    @Published public var detectedFaceRects: [CGRect] = []
    @Published public var liveDetectedEntities: [LiveDetectedEntity] = [] {
        didSet { updateHeroPresentation() }
    }
    @Published public private(set) var heroDetectedEntities: [LiveDetectedEntity] = []
    private var heroIdentity = HeroIdentitySelector()

    private func updateHeroPresentation() {
        let now = CACurrentMediaTime()
        let candidates = liveDetectedEntities.filter { entity in
            guard entity.confidence.isFinite, entity.confidence >= 0.48,
                  now - entity.lastSeen < 0.35 else { return false }
            return entity.category != .face || !liveDetectedEntities.contains {
                $0.category == .human && $0.rect.contains(CGPoint(x: entity.rect.midX, y: entity.rect.midY))
            }
        }
        let scores = candidates.map { entity -> (UUID, Double) in
            let kind: CompositionSubjectKind
            switch entity.category {
            case .human: kind = .person
            case .face: kind = .face
            case .animal: kind = .animal
            case .foregroundObject: kind = .object
            case .general: kind = .scenery
            }
            let hasFace = liveDetectedEntities.contains {
                $0.category == .face && entity.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
            }
            return (entity.id, HeroSubjectPolicy.score(bounds: entity.rect, kind: kind,
                confidence: Double(entity.confidence), evidence: nil, hasFace: hasFace))
        }
        let selected = heroIdentity.select(scores, timestamp: now)
        guard var hero = candidates.first(where: { $0.id == selected }) else {
            heroDetectedEntities = []; return
        }
        if hero.category == .human {
            let members = candidates.filter { $0.category == .human &&
                ($0.id == hero.id || HeroSubjectPolicy.coherent(hero.rect, $0.rect)) }
            if members.count > 1 {
                hero.rect = members.dropFirst().reduce(hero.rect) { $0.union($1.rect) }
                hero.label = "Nhóm \(members.count) người"
            }
        }
        heroDetectedEntities = [hero]
    }
    private let liveEntitySmoother = LiveDetectedEntitySmoother()
    private var latestSubjectDetectionResult: SubjectDetectionResult? = nil

    // MARK: - DOKA-STYLE TARGET TRACKING
    /// Initial target position determined ONCE by AI (normalized 0..1)
    @Published public var initialTargetPoint: CGPoint? = nil

    /// Real-time target position on screen (moves with phone gyroscope towards center (0.5, 0.5)).
    /// Not `@Published` on `CameraViewModel` so 60–120Hz IMU ticks NEVER re-render `CameraMainView`;
    /// high-frequency UI updates flow exclusively through `liveTargetOverlayState`.
    public var currentTargetPoint: CGPoint? = nil {
        didSet {
            let hasNow = (currentTargetPoint != nil)
            if hasActiveTargetPoint != hasNow {
                hasActiveTargetPoint = hasNow
            }
            liveTargetOverlayState.sync(
                targetPoint: currentTargetPoint,
                alignmentDistance: alignmentDistance,
                isAligned: isPerfectAlignment,
                isSnapped: isMagneticSnapped,
                trackingQuality: trackingQuality
            )
        }
    }
    /// Low-frequency presence flag (only flips on nil <-> non-nil target transitions).
    @Published public private(set) var hasActiveTargetPoint: Bool = false

    /// Distance from current target point to center (0.5, 0.5) (non-Published; forwarded to `liveTargetOverlayState`).
    public var alignmentDistance: CGFloat = 1.0 {
        didSet {
            liveTargetOverlayState.sync(
                targetPoint: currentTargetPoint,
                alignmentDistance: alignmentDistance,
                isAligned: isPerfectAlignment,
                isSnapped: isMagneticSnapped,
                trackingQuality: trackingQuality
            )
        }
    }
    @Published public var isPerfectAlignment: Bool = false {
        didSet {
            guard isPerfectAlignment != oldValue else { return }
            liveTargetOverlayState.sync(
                targetPoint: currentTargetPoint,
                alignmentDistance: alignmentDistance,
                isAligned: isPerfectAlignment,
                isSnapped: isMagneticSnapped,
                trackingQuality: trackingQuality
            )
        }
    }
    @Published public var isMagneticSnapped: Bool = false {
        didSet {
            guard isMagneticSnapped != oldValue else { return }
            liveTargetOverlayState.sync(
                targetPoint: currentTargetPoint,
                alignmentDistance: alignmentDistance,
                isAligned: isPerfectAlignment,
                isSnapped: isMagneticSnapped,
                trackingQuality: trackingQuality
            )
        }
    }

    /// Trạng thái khóa cứng mục tiêu khi tâm trắng khớp với tâm Target (0.5, 0.5)
    @Published public private(set) var isTargetLocked: Bool = false
    @Published public private(set) var lockedTargetPosition: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var lockedDevicePose: simd_quatd? = nil
    private var lockedAtTime: CFTimeInterval = 0
    private var lastSubjectInLockTime: CFTimeInterval = 0

    /// Ngưỡng thoát khóa cơ sở (ở 1.0x: ~5.73° = 0.10 rad). Tự động co giãn theo mức Zoom thực tế (FOV).
    private let baseUnlockAngleThreshold: Double = 0.10

    /// Ngưỡng thoát khóa góc quay tích lũy Gyro co giãn động theo FOV/Zoom hiện tại
    private var dynamicUnlockAngleThreshold: Double {
        let zoom = max(1.0, Double(displayZoom))
        return baseUnlockAngleThreshold / zoom
    }

    // Smooth Unlock Handoff: Chuyển tiếp mượt từ (0.5, 0.5) sang vị trí mục tiêu mới khi mở khóa
    private var unlockHandoffStartTime: CFTimeInterval = 0
    private var unlockHandoffStartPoint: CGPoint? = nil
    private let unlockHandoffDuration: CFTimeInterval = 0.20

    private func lockHardTarget() {
        guard !isTargetLocked else { return }
        CameraLogger.checkpoint(
            "VM.lockHardTarget",
            detail: String(format: "dispZoom=%.2fx pendingZoom=%.2fx autoZoom=%d", Double(displayZoom), Double(pendingSuggestedZoom), isAutoZoomEnabled ? 1 : 0),
            category: .tracking
        )
        isTargetLocked = true
        lockedTargetPosition = CGPoint(x: 0.5, y: 0.5)
        currentTargetPoint = lockedTargetPosition
        lockedDevicePose = SpatialTrackingEngine.shared.latestPose()
        lockedAtTime = CACurrentMediaTime()
        lastSubjectInLockTime = lockedAtTime
        unlockHandoffStartPoint = nil
        unlockHandoffStartTime = 0
        alignmentGate.lockTarget()
        HapticFeedbackService.shared.triggerMagneticSnap()

        // Phase 4: Đồng bộ chu trình Khóa tâm Hard Lock với chuyển Zoom quang học Z* mượt mà 60fps
        // Chỉ khởi chạy zoom reveal khi chênh lệch >= 0.125x (khớp autoDeadband=0.12 của ZoomTransitionController)
        let targetZoom = min(maxAvailableDisplayZoom, max(1.0, pendingSuggestedZoom))
        if isAutoZoomEnabled, abs(displayZoom - targetZoom) >= 0.125, !hasExecutedAutoZoomForSession, !zoomAwaitingVerification, canZoomCurrentSubject(to: targetZoom) {
            triggerZoomRevealAnimation(targetZoom: targetZoom)
        } else {
            // Pha 3: Nếu không cần zoom ống kính, thực thi ngay bước chỉnh sáng thông minh
            applyPlannedEVBiasIfNeeded()
        }
    }

    private func unlockHardTargetLock() {
        guard isTargetLocked else { return }
        isTargetLocked = false
        hasExecutedAutoZoomForSession = false
        lockedDevicePose = nil
        alignmentGate.unlockTarget()
        // Kích hoạt chuyển tiếp mượt (Smooth Unlock Handoff) từ (0.5, 0.5) sang vị trí mới
        unlockHandoffStartPoint = CGPoint(x: 0.5, y: 0.5)
        unlockHandoffStartTime = CACurrentMediaTime()
    }

    /// Quyết định Giữ khóa / Mở khóa bằng "Độ đồng thuận Không gian - Thị giác" (Spatial-Visual Coherence)
    private func shouldUnlockHardTarget() -> Bool {
        guard isTargetLocked else { return false }

        // 1. Nếu đang trong tiến trình chụp ảnh hoặc đang chuyển ống kính AI Zoom: Tuyệt đối giữ khóa 100%
        if aiSessionState == .capturing || isShutterPressing || zoomAwaitingVerification || isRevealingZoomTarget {
            return false
        }

        // 2. Điều kiện (a): Người dùng chủ động lia máy đi chỗ khác (Góc quay Gyro tích lũy vượt ngưỡng theo Zoom/FOV)
        if let lockedPose = lockedDevicePose,
           let currentPose = SpatialTrackingEngine.shared.latestPose() {
            let normLocked = simd_normalize(lockedPose)
            let normCurrent = simd_normalize(currentPose)
            let dot = max(-1.0, min(1.0, abs(simd_dot(normLocked.vector, normCurrent.vector))))
            let gyroAngle = 2.0 * acos(dot)
            if gyroAngle >= dynamicUnlockAngleThreshold {
                return true
            }
        }

        // 3. Điều kiện (b): Chống lỗi "Khóa vào không khí" (Subject moved away while phone is stationary)
        // Nếu máy tương đối tĩnh nhưng chủ thể AI/tâm điểm thực tế đã di chuyển ra xa hoặc mất dấu liên tục > 400ms:
        let now = CACurrentMediaTime()
        if now - lockedAtTime > 0.25 {
            let currentEstimated = SpatialTrackingEngine.shared.currentEstimatedScreenPoint
            let distanceToCenter = hypot(currentEstimated.x - 0.5, currentEstimated.y - 0.5)
            let exitRadius = max(0.06, Double(alignmentRadius) * 2.2)

            let isMovingSubject = detectedScene == .portrait || detectedScene == .pet
            let subjectStillNear = distanceToCenter <= exitRadius && (!isMovingSubject || hasFreshOpticalLock)
            if subjectStillNear {
                lastSubjectInLockTime = now
            } else if now - lastSubjectInLockTime > 0.60 {
                // Chủ thể đã thực sự rời xa tâm khóa > 600ms trong khi máy đứng yên
                return true
            }
        }

        return false
    }

    private func hasUserPannedAwayFromLock() -> Bool {
        shouldUnlockHardTarget()
    }

    /// Tính tọa độ chuyển tiếp mượt (Smooth Unlock Handoff) nếu vừa mở khóa
    private func resolveUnlockHandoffPoint(target: CGPoint) -> CGPoint {
        guard let handoffStart = unlockHandoffStartPoint, unlockHandoffStartTime > 0 else {
            return target
        }
        let elapsed = CACurrentMediaTime() - unlockHandoffStartTime
        if elapsed < unlockHandoffDuration {
            let t = elapsed / unlockHandoffDuration
            let smoothT = t * t * (3.0 - 2.0 * t) // Hermite smoothstep
            return CGPoint(
                x: handoffStart.x + (target.x - handoffStart.x) * smoothT,
                y: handoffStart.y + (target.y - handoffStart.y) * smoothT
            )
        } else {
            unlockHandoffStartPoint = nil
            unlockHandoffStartTime = 0
            return target
        }
    }

    // Gemini State
    @Published public var isGeminiAnalyzing: Bool = false
    @Published public var geminiError: String? = nil
    @Published public var geminiExplanation: String = ""
    @Published public var geminiColorRecipe: GeminiColorRecipe? = nil
    @Published public var useGeminiForAnalysis: Bool = false {
        didSet { UserDefaults.standard.set(useGeminiForAnalysis, forKey: "useGeminiForAnalysis") }
    }
    @Published public var activeModelUsedName: String = ""
    @Published public var geminiLatencyMs: Int = 0
    @Published public var aiSuggestedZoom: CGFloat? = nil

    // Legacy unreachable compile-compatibility state required strictly by SHA-256-locked trailing slice in TrackingBoundary.json.
    // All AI Video Director UI, overlays, and triggers are completely removed.
    @Published public var isAIVideoDirectorActive: Bool = false
    @Published public var isAIVideoDirectorAnalyzing: Bool = false
    @Published public var activeVideoGuidance: AIVideoDirectorGuidance? = nil
    private var videoDirectorGeneration: UInt64 = 0
    private var videoDirectorTimeoutTask: Task<Void, Never>?
    private var videoGuidanceRequest: GeminiService.VideoCinematographyRequest?
    @Published public var currentActiveWaypointIndex: Int = 0
    @Published public var videoDirectorError: String? = nil
    @Published public var hasCompletedAllWaypoints: Bool = false
    @Published public var waypointElapsedSeconds: Double = 0.0

    // MARK: - Chỉ Báo Nguồn AI (Local / Cloud)
    public var activeAIIndicatorType: ActiveAIIndicatorType {
        guard aiSessionState != .idle else { return .none }
        if let source = activeEngineSource {
            return source.isCloud ? .cloud : .local
        }
        if aiSessionState == .analyzing {
            let isConnected = NetworkMonitor.shared.checkConnection().isConnected
            return (useGeminiForAnalysis && geminiService.hasAPIKey && isConnected) ? .cloud : .local
        }
        return .none
    }

    // Capture & Review
    @Published public var latestCapturedPhoto: CapturedPhotoItem?
    @Published public var isShowingPhotoDetail: Bool = false {
        didSet {
            updateCameraHibernationState()
            // Giải phóng ngay ~120MB ảnh 12MP/48MP (original + processed + RAW Data) khi đóng màn xem ảnh;
            // ảnh đã lưu trên đĩa (AppPhotoStorageService) và nút thư viện chỉ cần thumbnail 160px (~100KB).
            if oldValue && !isShowingPhotoDetail && !pendingPhotoPreview {
                if let photo = latestCapturedPhoto {
                    latestAlbumThumbnail = Self.makeTinyAlbumThumbnail(from: photo.processedImage)
                }
                latestCapturedPhoto = nil
                pruneCompletedAISharpenResults()
            }
        }
    }
    @Published public var isShowingGallerySheet: Bool = false {
        didSet { updateCameraHibernationState() }
    }
    @Published public var latestAlbumThumbnail: UIImage? = nil {
        didSet {
            guard let img = latestAlbumThumbnail,
                  max(img.size.width * img.scale, img.size.height * img.scale) > 220 else { return }
            if let cg = img.cgImage {
                latestAlbumThumbnail = Self.makeTinyAlbumThumbnail(from: cg)
            }
        }
    }

    private static func makeTinyAlbumThumbnail(from cgImage: CGImage, maxPixelSize: CGFloat = 160) -> UIImage {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 0, h > 0 else { return UIImage(cgImage: cgImage) }
        let longest = max(w, h)
        if longest <= maxPixelSize {
            return UIImage(cgImage: cgImage)
        }
        let scale = maxPixelSize / longest
        let dstSize = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        return autoreleasepool {
            UIGraphicsImageRenderer(size: dstSize, format: fmt).image { ctx in
                ctx.cgContext.interpolationQuality = .medium
                UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: dstSize))
            }
        }
    }
    @Published public var isShowingSettings: Bool = false {
        didSet {
            updateCameraHibernationState()
        }
    }
    @Published public var isShowingFilmDrawer: Bool = false {
        didSet {
            if isShowingFilmDrawer && isShowingPhotographicStylePad {
                isShowingPhotographicStylePad = false
            }
            if isShowingFilmDrawer && isFilmSimulationActive {
                triggerTimedFilmPreview()
            }
        }
    }

    // MARK: - Windowed Zoom State (Optical Rangefinder Framing)
    @Published public var isWindowedZoomActive: Bool = false {
        didSet {
            if isWindowedZoomActive {
                if isShowingPhotographicStylePad {
                    isShowingPhotographicStylePad = false
                }
                if aiSessionState.isSessionActive {
                    cancelAISession()
                }
                updateWindowedCameraHardwareZoom()
                if isRecordingVideo {
                    let elapsed = videoRecordingStartTime.map { Date().timeIntervalSince($0) } ?? videoRecordedDurationSeconds
                    recordWindowedKeyframeIfNeeded(timestamp: max(0.0, elapsed))
                }
            } else {
                if !isRecordingVideo {
                    requestManualZoom(selectedZoomPreset, smooth: true)
                }
            }
        }
    }
    @Published public var windowedZoomFocalLength: Double = 24.0 {
        didSet {
            if isRecordingVideo, let start = videoRecordingStartTime, isWindowedZoomActive {
                let elapsed = Date().timeIntervalSince(start)
                recordWindowedKeyframeIfNeeded(timestamp: elapsed)
            }
        }
    }
    @Published public var windowedZoomAspectRatio: WindowedZoomAspectRatio = .ratio3_4 {
        didSet {
            if isRecordingVideo, let start = videoRecordingStartTime, isWindowedZoomActive {
                let elapsed = Date().timeIntervalSince(start)
                recordWindowedKeyframeIfNeeded(timestamp: elapsed)
            }
        }
    }
    @Published public var windowedZoomNormalizedCenter: CGPoint = CGPoint(x: 0.5, y: 0.5) {
        didSet {
            if isRecordingVideo, let start = videoRecordingStartTime, isWindowedZoomActive {
                let elapsed = Date().timeIntervalSince(start)
                recordWindowedKeyframeIfNeeded(timestamp: elapsed)
            }
        }
    }
    @Published public var effectiveWindowedBaseZoom: CGFloat = 1.0
    @Published public var videoInfoFrameStyle: VideoInfoFrameStyle = .off
    @Published public var recordedVideoWindowedKeyframes: [WindowedZoomKeyframe] = []

    @Published public var lastRecordedVideoWindowedFocal: Double? = nil
    @Published public var lastRecordedVideoWindowedAspect: WindowedZoomAspectRatio? = nil
    @Published public var lastRecordedVideoWindowedBaseZoom: CGFloat = 1.0
    @Published public var lastRecordedVideoWindowedCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)

    @Published public var showAlignmentSuccessFlash: Bool = false
    @Published public var isShutterPressing: Bool = false {
        didSet {
            if oldValue != isShutterPressing {
                updateCameraHibernationState()
            }
        }
    }
    private var hasTriggeredInstantShutterForCurrentCapture: Bool = false
    @Published public var activeFlashMode2: Bool = false
    @Published public var currentAIColorParams: AIColorParameters? = nil

    // MARK: - 3-Tier Deterministic Camera Freeze Coordinator (Active / SoftFreeze / DeepFreeze)
    @Published public var isCameraHibernating: Bool = false
    @Published public private(set) var cameraFreezeTier: CameraFreezeTier = .active
    @Published public private(set) var isFrozenVeilVisible: Bool = false
    @Published public private(set) var frozenBackdropImage: UIImage? = nil
    @Published public var isAppInBackground: Bool = false
    @Published public var isSceneInactive: Bool = false

    private var freezeStateMachine = CameraFreezeStateMachine()
    private var freezeEscalationTask: Task<Void, Never>? = nil
    private var frozenVeilFailsafeTask: Task<Void, Never>? = nil
    private var isApplyingFreezeDecision: Bool = false
    private var needsFreezeReevaluation: Bool = false
    private var lastHardwareResumeEpoch: UInt64 = UInt64.max
    private lazy var frozenSnapshotContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    private func currentFreezeReasons() -> CameraFreezeReason {
        var r: CameraFreezeReason = []
        if isAppInBackground { r.insert(.appBackground) }
        if isSceneInactive { r.insert(.sceneInactive) }
        if isShowingPermissionGate { r.insert(.permissionGate) }
        if isShowingGallerySheet { r.insert(.gallery) }
        if isShowingPhotoDetail { r.insert(.photoDetail) }
        if isShowingVideoPreview { r.insert(.videoPreview) }
        if isShowingPhotoboothEditor { r.insert(.photoboothEditor) }
        if isShowingSettings { r.insert(.settings) }
        if isShowingCrashDiagnosticsSheet { r.insert(.crashDiagnostics) }
        if isShowingGyroCalibration { r.insert(.gyroCalibration) }
        if qrDetailSheetTarget != nil { r.insert(.qrDetail) }
        if isShowingQRMultiListSheet { r.insert(.qrMultiList) }
        if compositionPreviewPresentation != nil { r.insert(.compositionPreview) }
        if isCompositionRuleSheetPresented { r.insert(.compositionRule) }
        if isShowingMasterWatermarkConfig { r.insert(.masterWatermarkConfig) }
        return r
    }

    private func currentFreezeActiveWork() -> CameraFreezeActiveWork {
        var w: CameraFreezeActiveWork = []
        if wantsVideoRecording || recordingState != .idle {
            w.insert(.recordingVideo)
        }
        if isShutterPressing || aiSessionState == .capturing || ultraSharpProgressString != nil || directRAWProgressString != nil {
            w.insert(.capturingPhoto)
        }
        return w
    }

    public func updateCameraHibernationState() {
        if isApplyingFreezeDecision {
            needsFreezeReevaluation = true
            return
        }
        isApplyingFreezeDecision = true
        defer { isApplyingFreezeDecision = false }

        repeat {
            needsFreezeReevaluation = false
            let now = CACurrentMediaTime()
            let reasons = currentFreezeReasons()
            let activeWork = currentFreezeActiveWork()
            _ = freezeStateMachine.setActiveWork(activeWork, now: now)
            let decision = freezeStateMachine.setReasons(reasons, now: now)
            applyFreezeDecision(decision)
        } while needsFreezeReevaluation
    }

    private func scheduleFreezeEscalationIfNeeded(delay: TimeInterval?, expectedEpoch: UInt64) {
        freezeEscalationTask?.cancel()
        freezeEscalationTask = nil
        guard let delay, delay.isFinite, delay > 0 else { return }
        let ns = UInt64(max(0.015, delay) * 1_000_000_000)
        freezeEscalationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard let self, !Task.isCancelled else { return }
            guard self.freezeStateMachine.epoch == expectedEpoch else { return }
            if self.isApplyingFreezeDecision {
                self.needsFreezeReevaluation = true
                return
            }
            self.isApplyingFreezeDecision = true
            defer { self.isApplyingFreezeDecision = false }
            let decision = self.freezeStateMachine.handleEscalationTimerFired(now: CACurrentMediaTime())
            self.applyFreezeDecision(decision)
        }
    }

    private func applyFreezeDecision(_ decision: CameraFreezeDecision) {
        scheduleFreezeEscalationIfNeeded(delay: decision.nextEscalationDelay, expectedEpoch: decision.epoch)

        let nextHibernating = (decision.currentTier != .active)
        if cameraFreezeTier != decision.currentTier {
            cameraFreezeTier = decision.currentTier
        }
        if isCameraHibernating != nextHibernating {
            isCameraHibernating = nextHibernating
            if nextHibernating {
                clearMainSubjectLock(showToast: false)
                cancelAIComposeV2Session()
                AIComposeV2DirectorService.shared.shutdownCompletely()
                LiveSubjectDetectorEngine.shared.reset()
                liveSubjectBoxesState.clear()
                HorizonLock360Engine.shared.setEnabled(false)
            }
        }

        // Capture a lightweight (<=320px, <0.4MB) frozen last frame BEFORE flushing camera buffers
        if decision.shouldShowFrozenVeil {
            frozenVeilFailsafeTask?.cancel()
            frozenVeilFailsafeTask = nil
            if frozenBackdropImage == nil {
                frozenBackdropImage = captureLightweightFrozenBackdrop()
            }
            if !isFrozenVeilVisible {
                isFrozenVeilVisible = true
            }
        } else if decision.currentTier == .softFreeze && isFrozenVeilVisible {
            // Active recording during brief `.sceneInactive`: do not obscure recording preview with veil
            isFrozenVeilVisible = false
            frozenBackdropImage = nil
        }

        // Always sync low-cost Tier 1 gates
        cameraService.setTelemetrySuppressed(decision.shouldSuppressCameraTelemetry)

        if decision.currentTier != .active {
            photographicStyleSwipeAnimator.cancel()
            proPhotoService.setPollingPaused(true)

            if decision.mustStopRecording && (wantsVideoRecording || recordingState != .idle) {
                wantsVideoRecording = false
                cameraService.stopRecordingVideo()
            }

            if decision.shouldCancelAISession {
                if aiSessionState != .capturing && (isAISessionActive || currentTargetPoint != nil) {
                    cancelAISession()
                }
                liveZoomVisualState.cancel(clearHighlight: true)
            }

            if decision.currentTier == .deepFreeze && ultraSharpProgressString != nil {
                cancelUltraSharpCapture()
            }
            if decision.currentTier == .deepFreeze && directRAWProgressString != nil {
                cancelDirectRAWCapture()
            }

            // Pause MTKView preview during Soft/Deep Freeze (active video recording encodes directly off
            // CameraService.captureOutput, independent of MTKView, saving GPU power even during Control Center peeks)
            previewContainerView?.setHibernating(decision.shouldPauseMetalAndAnalyzers)

            if !decision.keepHorizonGyroRunning {
                horizonLevelerService.stop()
            }

            if decision.shouldSuspendMotionAndTracking {
                suspendSpatialTracking()
                DeviceMotionService.shared.setHorizonTrackingActive(false)
                MechanicalShutterEngine.shared.suspendForCameraFreeze()
            }

            if decision.shouldSuspendHardwareSession {
                if decision.activeReasons.contains(.appBackground) {
                    deactivateScreenFlash()
                }
                isCameraReady = false
                let shouldDeactivateAudio = decision.activeReasons.contains(.appBackground)
                    || decision.activeReasons.contains(.videoPreview)
                    || decision.activeReasons.contains(.gallery)
                    || decision.activeReasons.contains(.photoDetail)
                    || decision.activeReasons.contains(.photoboothEditor)
                cameraService.suspendForDeepFreeze(
                    epoch: decision.epoch,
                    deactivateAudioSession: shouldDeactivateAudio
                )
            }

            flushCachesForFreeze(scope: decision.cacheFlushScope)
            updateFrameProcessingConfiguration()

            if decision.tierChanged || decision.shouldSuspendHardwareSession {
                CameraLogger.lifecycle(
                    "CAMERA_FREEZE_\(decision.currentTier.label.uppercased())",
                    detail: "epoch=\(decision.epoch) reasons=\(decision.activeReasons.debugSummary) hwStop=\(decision.shouldSuspendHardwareSession ? 1 : 0) flush=\(decision.cacheFlushScope)",
                    category: .general
                )
            }
        } else {
            // Returning to Tier 0 (Active live viewfinder)
            if isProPhotoModeEnabled {
                proPhotoService.setPollingPaused(false)
            }
            DeviceMotionService.shared.setHorizonTrackingActive(isHorizonLockEnabled)
            if isHorizonLockEnabled {
                HorizonLock360Engine.shared.setEnabled(true, useConstant360Scale: false)
            }
            AIComposeV2DirectorService.shared.setPosePrebufferEnabled(isAIComposeV2BetaEnabled)
            syncHorizonLevelerLifecycle()
            SpatialTrackingEngine.shared.prepare()
            previewContainerView?.setHibernating(false)
            updateFrameProcessingConfiguration()

            if decision.shouldResumeHardwareSession {
                guard hasCameraPermission && !isShowingPermissionGate else { return }
                let resumeEpoch = decision.epoch
                lastHardwareResumeEpoch = resumeEpoch
                armFrozenVeilFailsafeDismiss(expectedEpoch: resumeEpoch)
                cameraService.resumeFromDeepFreeze(epoch: resumeEpoch) { [weak self] running in
                    guard let self else { return }
                    guard self.freezeStateMachine.epoch == resumeEpoch,
                          self.cameraFreezeTier == .active else { return }
                    self.isCameraReady = running
                    if running {
                        self.applyPendingCaptureModeIfPossible()
                    } else if self.hasCameraPermission && !self.isShowingPermissionGate {
                        // Safety retry if AVFoundation was momentarily interrupted during rapid foreground return
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                            guard let self,
                                  self.cameraFreezeTier == .active,
                                  !self.isCameraReady,
                                  self.hasCameraPermission,
                                  !self.isShowingPermissionGate else { return }
                            self.cameraService.resumeFromDeepFreeze(epoch: self.freezeStateMachine.epoch) { [weak self] retryRunning in
                                guard let self, self.cameraFreezeTier == .active else { return }
                                self.isCameraReady = retryRunning
                                if retryRunning { self.applyPendingCaptureModeIfPossible() }
                            }
                        }
                    }
                }
            } else {
                // Waking from Tier 1 SoftFreeze: AVCaptureSession stayed warm -> 0ms instant dissolve
                dissolveFrozenVeilImmediately()
            }

            if decision.tierChanged {
                CameraLogger.lifecycle(
                    "CAMERA_FREEZE_ACTIVE",
                    detail: "epoch=\(decision.epoch) hwResume=\(decision.shouldResumeHardwareSession ? 1 : 0)",
                    category: .general
                )
            }

            Task { @MainActor [weak self] in
                await Task.yield()
                self?.presentPendingMediaPreviewIfPossible()
            }
        }
    }

    private func flushCachesForFreeze(scope: CameraFreezeCacheFlushScope) {
        switch scope {
        case .none:
            return
        case .cameraOnly:
            frameProcessor.clearMemoryCaches()
            visionEngine.clearHeldBuffers()
            UltraWideWarpEngine.shared.clearCaches()
            DualCameraAssetRecorder.shared.clearCaches()
            EffectVideoAssetRecorder.shared.clearCaches()
            YOLODetectionEngine.shared.releaseTransientCaches()
            CameraFramingDirector.resetTemporalState()
            zoomDebugSnapshot = nil
            NeuralSubjectIntelligenceEngine.shared.scheduleReleaseAllModelCaches()
        case .cameraAndPhotoEditor:
            frameProcessor.clearMemoryCaches()
            visionEngine.clearHeldBuffers()
            PhotoDarkroomRenderEngine.shared.clearCaches()
            StillPhotoTextRecognitionEngine.clearCaches()
            UltraWideWarpEngine.shared.clearCaches()
            DualCameraAssetRecorder.shared.clearCaches()
            EffectVideoAssetRecorder.shared.clearCaches()
            YOLODetectionEngine.shared.releaseTransientCaches()
            CameraFramingDirector.resetTemporalState()
            zoomDebugSnapshot = nil
            NeuralSubjectIntelligenceEngine.shared.scheduleReleaseAllModelCaches()
        case .allIncludingEditors:
            frameProcessor.clearMemoryCaches()
            visionEngine.clearHeldBuffers()
            FilmFilterEngine.shared.clearCache()
            PhotoDarkroomRenderEngine.shared.clearCaches()
            StillPhotoTextRecognitionEngine.clearCaches()
            UnifiedMetalColorEngine.shared.flushCaches()
            PhotoboothAssetManager.shared.clearCaches()
            UltraWideWarpEngine.shared.clearCaches()
            DualCameraAssetRecorder.shared.clearCaches()
            EffectVideoAssetRecorder.shared.clearCaches()
            GalleryThumbnailMemoryCache.clearAll()
            YOLODetectionEngine.shared.releaseTransientCaches()
            CameraFramingDirector.resetTemporalState()
            zoomDebugSnapshot = nil
            NeuralSubjectIntelligenceEngine.shared.scheduleReleaseAllModelCaches()
        }
    }

    private func captureLightweightFrozenBackdrop() -> UIImage? {
        guard let pb = cameraService.currentMultiCamPixelBuffer() ?? frameProcessor.latestPixelBufferSnapshot() else {
            return nil
        }
        let ciImage = CIImage(cvPixelBuffer: pb)
        let extent = ciImage.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        let maxDim: CGFloat = 320.0
        let scale = min(1.0, maxDim / max(extent.width, extent.height))
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = frozenSnapshotContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func armFrozenVeilFailsafeDismiss(expectedEpoch: UInt64) {
        frozenVeilFailsafeTask?.cancel()
        frozenVeilFailsafeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.cameraFreezeTier == .active, self.freezeStateMachine.epoch == expectedEpoch else { return }
            self.dissolveFrozenVeilImmediately()
        }
    }

    private func handleFirstFreshCameraFrameAfterResume() {
        guard cameraFreezeTier == .active else { return }
        if !isCameraReady {
            isCameraReady = true
        }
        dissolveFrozenVeilImmediately()
    }

    private func dissolveFrozenVeilImmediately() {
        frozenVeilFailsafeTask?.cancel()
        frozenVeilFailsafeTask = nil
        if isFrozenVeilVisible {
            withAnimation(.easeOut(duration: 0.16)) {
                isFrozenVeilVisible = false
            }
        }
        if frozenBackdropImage != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, !self.isFrozenVeilVisible else { return }
                self.frozenBackdropImage = nil
            }
        }
    }

    private func presentPendingMediaPreviewIfPossible() {
        guard !isCameraHibernating, !isAppInBackground, !isSceneInactive,
              recordingState == .idle, !wantsVideoRecording,
              !isShutterPressing,
              !isModeTransitionInFlight else { return }
        if !pendingRecordedVideoURLs.isEmpty {
            recordedVideoURL = pendingRecordedVideoURLs.removeFirst()
            isShowingVideoPreview = true
        } else if pendingPhotoPreview, latestCapturedPhoto != nil {
            pendingPhotoPreview = false
            if !isPhotoboothModeActive {
                isShowingPhotoDetail = true
            }
        }
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        let phaseLabel: String = {
            switch phase {
            case .active: return "active"
            case .inactive: return "inactive"
            case .background: return "background"
            @unknown default: return "unknown"
            }
        }()
        CameraLogger.lifecycle("SCENE_PHASE", detail: phaseLabel, category: .general)
        switch phase {
        case .background:
            isSceneInactive = false
            isAppInBackground = true
            flushPendingDeferredLibrarySaves()
            updateCameraHibernationState()

        case .inactive:
            // Control Center / Notification Center / App Switcher / Siri / System alert:
            // Enter SoftFreeze at 0ms (protects active recording & photo capture), auto-escalating to
            // DeepFreeze after 2.2s only when idle.
            isSceneInactive = true
            updateCameraHibernationState()

        case .active:
            isAppInBackground = false
            isSceneInactive = false
            refreshPermissionStatuses(autoEnterIfReady: isShowingPermissionGate)
            updateCameraHibernationState()
            // Only start session if freeze coordinator actually returned to `.active` and did not already
            // enqueue a resume for this epoch (never wakes hardware behind Gallery / Video Editor / Settings!).
            if cameraFreezeTier == .active,
               lastHardwareResumeEpoch != freezeStateMachine.epoch,
               hasCameraPermission,
               !isShowingPermissionGate,
               !cameraService.isAnySessionRunning {
                let fallbackEpoch = freezeStateMachine.epoch
                lastHardwareResumeEpoch = fallbackEpoch
                cameraService.resumeFromDeepFreeze(epoch: fallbackEpoch) { [weak self] running in
                    guard let self, self.cameraFreezeTier == .active else { return }
                    self.isCameraReady = running
                    if running { self.applyPendingCaptureModeIfPossible() }
                }
            }

        @unknown default:
            break
        }
    }

    // MARK: - Quiet Pro Camera User Settings
    @Published public var isAutoCaptureOnAlignEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isAutoCaptureOnAlignEnabled, forKey: "isAutoCaptureOnAlignEnabled") }
    }
    @Published public var showDetectionBoxes: Bool = false {
        didSet {
            UserDefaults.standard.set(showDetectionBoxes, forKey: "showDetectionBoxes")
            if !showDetectionBoxes {
                if !liveDetectedEntities.isEmpty { liveDetectedEntities = [] }
                LiveSubjectDetectorEngine.shared.reset()
                liveSubjectBoxesState.clear()
            }
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var showHistogramInViewfinder: Bool = true {
        didSet {
            UserDefaults.standard.set(showHistogramInViewfinder, forKey: "showHistogramInViewfinder")
            updateFrameProcessingConfiguration()
        }
    }
    @Published public var isHistogramBarExpanded: Bool = false {
        didSet {
            UserDefaults.standard.set(isHistogramBarExpanded, forKey: "isHistogramBarExpanded")
            if isHistogramBarExpanded && !showHistogramInViewfinder { showHistogramInViewfinder = true }
        }
    }
    @Published public var showAudioLevelMeter: Bool = false {
        didSet { UserDefaults.standard.set(showAudioLevelMeter, forKey: "showAudioLevelMeter") }
    }
    @Published public var audioLevels: (left: Float, right: Float) = (0.0, 0.0)
    @Published public var isSaveOriginalPhotoEnabled: Bool = false {
        didSet { UserDefaults.standard.set(isSaveOriginalPhotoEnabled, forKey: "isSaveOriginalPhotoEnabled") }
    }
    @Published public var isAISharpenEnabled: Bool = false {
        didSet { UserDefaults.standard.set(isAISharpenEnabled, forKey: "isAISharpenEnabled") }
    }
    @Published public private(set) var sharpeningPhotoIDs: Set<UUID> = []
    @Published public private(set) var sharpenedPhotosByID: [UUID: AISharpenPhotoResult] = [:]
    private var sharpenedPhotoLRUOrder: [UUID] = []
    private var activeAISharpenTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingDeferredLibrarySaves: [UUID: CapturedPhotoItem] = [:]

    public func isSharpeningPhoto(id: UUID) -> Bool {
        sharpeningPhotoIDs.contains(id)
    }

    public func sharpenedPhotoResult(for id: UUID) -> AISharpenPhotoResult? {
        sharpenedPhotosByID[id]
    }

    private func pruneCompletedAISharpenResults() {
        let keepID = latestCapturedPhoto?.id
        let activeIDs = sharpeningPhotoIDs
        sharpenedPhotosByID = sharpenedPhotosByID.filter { key, _ in
            key == keepID || activeIDs.contains(key)
        }
        sharpenedPhotoLRUOrder.removeAll { sharpenedPhotosByID[$0] == nil }
    }

    private func storeAISharpenResult(_ result: AISharpenPhotoResult) {
        sharpenedPhotosByID[result.photoID] = result
        sharpenedPhotoLRUOrder.removeAll { $0 == result.photoID }
        sharpenedPhotoLRUOrder.append(result.photoID)
        while sharpenedPhotoLRUOrder.count > 2 {
            let oldest = sharpenedPhotoLRUOrder.removeFirst()
            if oldest != latestCapturedPhoto?.id {
                sharpenedPhotosByID.removeValue(forKey: oldest)
            }
        }
    }

    private func flushPendingDeferredLibrarySaves() {
        for (_, task) in activeAISharpenTasks {
            task.cancel()
        }
        activeAISharpenTasks.removeAll()
        sharpeningPhotoIDs.removeAll()
        let pending = pendingDeferredLibrarySaves
        pendingDeferredLibrarySaves.removeAll()
        for (_, fallbackItem) in pending {
            savePhotoToLibrary(fallbackItem)
        }
    }

    private func startBackgroundAISharpen(
        for item: CapturedPhotoItem,
        sourceBeforeWatermark: CGImage,
        apiKey: String,
        watermarkSpecs: PhotoWatermarkSpecs?,
        watermarkDevice: String,
        watermarkTheme: WatermarkTheme,
        watermarkLogo: WatermarkLogoStyle,
        watermarkCustomLogo: UIImage?
    ) {
        let photoID = item.id
        sharpeningPhotoIDs.insert(photoID)
        pendingDeferredLibrarySaves[photoID] = item

        let postProcessClosure: (@Sendable (CGImage) -> CGImage)?
        if let specs = watermarkSpecs {
            postProcessClosure = { sharpenedCG in
                MasterWatermarkRenderer.shared.renderWatermark(
                    on: sharpenedCG,
                    deviceName: watermarkDevice,
                    theme: watermarkTheme,
                    logoStyle: watermarkLogo,
                    customLogo: watermarkCustomLogo,
                    specs: specs
                ) ?? sharpenedCG
            }
        } else {
            postProcessClosure = nil
        }

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await AISharpenPhotoService.shared.sharpenPhoto(
                    photoID: photoID,
                    sourceImage: sourceBeforeWatermark,
                    apiKey: apiKey,
                    saveFormat: item.saveFormat,
                    rawSourceData: item.rawPhotoData,
                    postProcess: postProcessClosure
                )

                // Atomically overwrite in-app Align Gallery record with sharpened photo (zero duplicate entry)
                if let finalData = result.encodedData {
                    autoreleasepool {
                        _ = AppPhotoStorageService.shared.persistCapture(
                            id: photoID,
                            image: result.sharpenedImage,
                            mainData: finalData,
                            format: item.saveFormat,
                            sceneType: item.sceneType,
                            preset: item.appliedPreset,
                            compositionRule: item.compositionRule,
                            score: item.alignmentScore,
                            iso: item.iso,
                            shutterSpeed: item.shutterSpeed
                        )
                    }
                }

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeAISharpenTasks.removeValue(forKey: photoID)
                    self.sharpeningPhotoIDs.remove(photoID)

                    let updatedItem = CapturedPhotoItem(
                        originalImage: item.originalImage,
                        processedImage: result.sharpenedImage,
                        rawPhotoData: item.rawPhotoData,
                        processedCompanionData: result.encodedData ?? item.processedCompanionData,
                        saveFormat: item.saveFormat,
                        preservesOriginalFile: false,
                        rawLocalFileURL: item.rawLocalFileURL,
                        livePhotoMovieURL: item.livePhotoMovieURL,
                        sceneType: item.sceneType,
                        appliedPreset: item.appliedPreset,
                        compositionRule: item.compositionRule,
                        alignmentScore: item.alignmentScore,
                        timestamp: item.timestamp,
                        iso: item.iso,
                        shutterSpeed: item.shutterSpeed,
                        aiColorParameters: item.aiColorParameters,
                        predecodedDisplayImage: result.sharpenedDisplayUIImage,
                        predecodedOriginalDisplayImage: item.predecodedOriginalDisplayImage,
                        predecodedMiniMapImage: result.sharpenedMiniMapUIImage,
                        id: photoID
                    )

                    if self.isShowingPhotoDetail || self.pendingPhotoPreview || self.latestCapturedPhoto?.id == photoID {
                        self.storeAISharpenResult(result)
                    }
                    if self.latestCapturedPhoto?.id == photoID {
                        self.latestCapturedPhoto = updatedItem
                    }
                    self.latestAlbumThumbnail = Self.makeTinyAlbumThumbnail(from: result.sharpenedImage)

                    if self.pendingDeferredLibrarySaves.removeValue(forKey: photoID) != nil {
                        self.savePhotoToLibrary(updatedItem)
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeAISharpenTasks.removeValue(forKey: photoID)
                    self.sharpeningPhotoIDs.remove(photoID)
                    if !(error is CancellationError) {
                        CameraLogger.warning("Làm nét ảnh bỏ qua, giữ ảnh gốc: \(error.localizedDescription)", category: .ai)
                    }
                    if let fallbackItem = self.pendingDeferredLibrarySaves.removeValue(forKey: photoID) {
                        self.savePhotoToLibrary(fallbackItem)
                    }
                }
            }
        }
        activeAISharpenTasks[photoID] = task
    }
    @Published public var isKeepScreenAwakeEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isKeepScreenAwakeEnabled, forKey: "isKeepScreenAwakeEnabled")
            UIApplication.shared.isIdleTimerDisabled = isKeepScreenAwakeEnabled
        }
    }
    @Published public var isProximityHapticsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(isProximityHapticsEnabled, forKey: "isProximityHapticsEnabled") }
    }
    @Published public var isGuidanceRayEnabled: Bool = false {
        didSet { UserDefaults.standard.set(isGuidanceRayEnabled, forKey: "isGuidanceRayEnabled") }
    }
    @Published public var isCompositionRuleSheetPresented: Bool = false {
        didSet { updateCameraHibernationState() }
    }

    // Engine Source Indicator
    @Published public var activeEngineSource: AIEngineSource? = nil
    @Published public var arTrackingWarning: String? = nil
    @Published public var activeFocusSquarePoint: CGPoint? = nil
    @Published public var isAEAFLocked: Bool = false
    @Published public var aeafLockPoint: CGPoint? = nil
    @Published public var saveErrorMessage: String? = nil

    // MARK: - Advanced Predictive Tracking State Machine
    @Published public var trackingQuality: TrackingQuality = .locked {
        didSet {
            guard trackingQuality != oldValue else { return }
            liveTargetOverlayState.sync(
                targetPoint: currentTargetPoint,
                alignmentDistance: alignmentDistance,
                isAligned: isPerfectAlignment,
                isSnapped: isMagneticSnapped,
                trackingQuality: trackingQuality
            )
        }
    }
    @Published public var trackingSensitivity: TrackingSensitivityPreset = .medium {
        didSet {
            UserDefaults.standard.set(trackingSensitivity.rawValue, forKey: "trackingSensitivity")
            applyTrackingSensitivityToEngines()
        }
    }

    public var confidenceAcceptThreshold: Double {
        switch trackingSensitivity {
        case .low: return 0.20
        case .medium: return 0.30
        case .high: return 0.40
        }
    }

    public var trackingEMAAlpha: CGFloat {
        switch trackingSensitivity {
        case .low: return 0.45
        case .medium: return 0.60
        case .high: return 0.75
        }
    }

    public var maxJumpPerFrame: CGFloat {
        switch trackingSensitivity {
        case .low: return 0.18
        case .medium: return 0.15 // Giới hạn bước nhảy tối ưu thực tế, chống giật nảy
        case .high: return 0.12
        }
    }

    private var lastProximityHapticTime: TimeInterval = 0

    // Internal State
    private var autoCaptureTask: Task<Void, Never>? = nil
    private var alignmentGate = AlignmentCaptureGate()
    public var viewfinderSize: CGSize = .zero
    private var isPreparingPinZoom = false
    private var pinZoomPlanTask: Task<Void, Never>?
    // Subject extent relative to the optical ROI, so crop checks use the whole
    // subject rather than assuming a small tracking patch is the whole object.
    private var subjectBoundsInTrackingBox: CGRect?
    @Published public var pinTrackingBox: CGRect?

    private var stateBeforeCapture: AISessionState = .idle
    private var isOneShotCaptured = false {
        didSet {
            if oldValue != isOneShotCaptured {
                updateFrameProcessingConfiguration()
            }
        }
    }
    private var lastFocusPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var lastForcedResetTime: TimeInterval = 0
    private var lastSmartFocusExposureTime: TimeInterval = 0
    private var pendingSmartFocusPoint: CGPoint?
    private var pendingSmartFocusStableCount: Int = 0
    private var focusSquareHideTask: Task<Void, Never>? = nil
    private var manualFocusLockUntil: CFTimeInterval = 0
    private let manualFocusCooldown: CFTimeInterval = 4.0
    private var smoothedSmartFocusPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private let focusEMAAlpha: CGFloat = 0.28
    private var ignoreSubjectAreaChangeUntil: CFTimeInterval = 0
    private var lastUserSunAdjustTime: CFTimeInterval = 0

    public init() {
        // Load saved settings
        let defaults = UserDefaults.standard
        let needsCleanSettingsMigration = defaults.object(forKey: "hasMigratedCleanSettings_v808") == nil

        // Khôi phục quy tắc bố cục mặc định người dùng chọn như ban đầu
        if let ruleRaw = defaults.string(forKey: "activeCompositionRule"), let rule = CompositionRule(rawValue: ruleRaw) {
            self.activeCompositionRule = rule
        }

        // Các thiết lập cố định sau khi tinh gọn Bảng điều khiển & Cài đặt (không bị ghi đè bởi UserDefaults cũ)
        self.trackingSensitivity = .medium
        self.isHorizonLevelerEnabled = true
        self.showHistogramInViewfinder = true
        self.isQRScannerEnabled = true
        self.isAutoZoomEnabled = true
        self.isUltraSharpEnabled = false
        if defaults.object(forKey: "isMasterWatermarkEnabled") != nil {
            self.isMasterWatermarkEnabled = defaults.bool(forKey: "isMasterWatermarkEnabled")
        } else {
            self.isMasterWatermarkEnabled = false
        }
        self.isZoomDebugOverlayEnabled = false
        self.isTrackingPerfHUDEnabled = false
        self.isAIFullColorEnabled = false
        self.showAudioLevelMeter = false

        // Luôn khởi động ở màu tự nhiên của cảm biến (không nạp Preset mặc định cũ)
        self.selectedFilmPreset = .standard
        self.isFilmSimulationActive = false
        if let categoryRaw = defaults.string(forKey: "selectedFilmCategory"), let cat = FilmPresetCategory(rawValue: categoryRaw) {
            self.selectedFilmCategory = cat
        }
        if defaults.object(forKey: "filmSimulationIntensity") != nil {
            let savedIntensity = defaults.double(forKey: "filmSimulationIntensity")
            self.filmSimulationIntensity = max(0.1, min(1.0, savedIntensity))
        }
        if let modeRaw = defaults.string(forKey: "captureMode"), let mode = CameraCaptureMode(rawValue: modeRaw) {
            self.captureMode = mode == .proVideo ? .video : mode
        }
        if let photoFormatRaw = defaults.string(forKey: "selectedPhotoFormat"), let photoFormat = PhotoSaveFormat(rawValue: photoFormatRaw) {
            let migrated = photoFormat.normalizedForCapture
            self.selectedPhotoFormat = migrated
            if migrated != photoFormat {
                defaults.set(migrated.rawValue, forKey: "selectedPhotoFormat")
            }
        } else {
            self.selectedPhotoFormat = .heif
        }
        if defaults.object(forKey: "isSuperResolutionRAWEnabled") != nil {
            self.isSuperResolutionRAWEnabled = defaults.bool(forKey: "isSuperResolutionRAWEnabled")
        }
        if let gridRaw = defaults.string(forKey: "viewfinderGridStyle"), let style = ViewfinderGridStyle(rawValue: gridRaw) {
            self.viewfinderGridStyle = style
        } else if defaults.bool(forKey: "isManualGridVisible") {
            self.viewfinderGridStyle = .ruleOfThirds
        }
        if let guideRaw = defaults.string(forKey: "activeCompositionGuideline"),
           let guide = CompositionGuideline(rawValue: guideRaw) {
            self.activeGuideline = guide
        } else {
            self.syncActiveGuidelineFromLegacyGridStyle()
        }
        if defaults.object(forKey: "activeGuidelineOrientation") != nil,
           let orient = CompositionGuidelineOrientation(rawValue: defaults.integer(forKey: "activeGuidelineOrientation")) {
            self.activeGuidelineOrientation = orient
        }
        if defaults.object(forKey: "isAIComposeV2BetaEnabled") != nil {
            self.isAIComposeV2BetaEnabled = defaults.bool(forKey: "isAIComposeV2BetaEnabled")
        }
        if let modeRaw = defaults.string(forKey: "aiComposeV2_engineMode"),
           let mode = AIComposeV2EngineMode(rawValue: modeRaw) {
            self.aiComposeV2EngineMode = mode
        }
        if let styleRaw = defaults.string(forKey: "aiComposeV2_framingStyle"),
           let style = AIComposeV2FramingStyle(rawValue: styleRaw) {
            self.aiComposeV2FramingStyle = style
        }
        if defaults.object(forKey: "aiComposeV2_autoOpticalZoom") != nil {
            self.aiComposeV2AutoOpticalZoom = defaults.bool(forKey: "aiComposeV2_autoOpticalZoom")
        }
        if let cloudModel = defaults.string(forKey: "aiComposeV2_cloudModelID") {
            self.aiComposeV2CloudModelID = cloudModel
        }
        if defaults.object(forKey: "aiComposeV2_showLiveScore") != nil {
            self.aiComposeV2ShowLiveScore = defaults.bool(forKey: "aiComposeV2_showLiveScore")
        }
        self.aiComposeV2OverlayState.showLiveScoreMeter = self.aiComposeV2ShowLiveScore
        AIComposeV2DirectorService.shared.setPosePrebufferEnabled(self.isAIComposeV2BetaEnabled)
        self.setupMainSubjectTrackerCallbacks()
        if defaults.object(forKey: "isVideoMasterFrameEnabled") != nil {
            self.isVideoMasterFrameEnabled = defaults.bool(forKey: "isVideoMasterFrameEnabled")
        }
        self.debugSmoothZoomDuration = self.cameraService.smoothZoomBaseDuration
        TrackingPerformanceMonitor.shared.setEnabled(false)
        CameraLogger.isDebugTelemetryEnabled = false
        if defaults.object(forKey: "isLivePhotoEnabled") != nil {
            self.isLivePhotoEnabled = defaults.bool(forKey: "isLivePhotoEnabled")
        }
        // Mặc định ưu tiên Cloud AI khi người dùng đã cấu hình API Key;
        // nếu chưa có API Key hoặc mất mạng thì tự động dùng Local AI trên máy.
        if self.geminiService.hasAPIKey {
            if defaults.object(forKey: "useGeminiForAnalysis") != nil {
                self.useGeminiForAnalysis = defaults.bool(forKey: "useGeminiForAnalysis")
            } else {
                self.useGeminiForAnalysis = true
            }
        } else {
            self.useGeminiForAnalysis = defaults.bool(forKey: "useGeminiForAnalysis")
        }
        self.geminiService.onActiveKeyConfigured = { [weak self] hasKey in
            DispatchQueue.main.async {
                guard let self else { return }
                if hasKey {
                    self.useGeminiForAnalysis = true
                }
            }
        }
        SpatialTrackingEngine.shared.isStreetMode = false
        if let devName = defaults.string(forKey: "masterWatermarkDeviceName"), !devName.isEmpty {
            self.masterWatermarkDeviceName = devName
        }
        if let themeRaw = defaults.string(forKey: "masterWatermarkTheme"), let theme = WatermarkTheme(rawValue: themeRaw) {
            self.masterWatermarkTheme = theme
        }
        if let logoRaw = defaults.string(forKey: "masterWatermarkLogoStyle"), let style = WatermarkLogoStyle(rawValue: logoRaw) {
            self.masterWatermarkLogoStyle = style
        } else {
            self.masterWatermarkLogoStyle = .alignStudio
        }
        let logoFileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("master_watermark_logo.png")
        if let imgData = try? Data(contentsOf: logoFileURL), let img = UIImage(data: imgData) {
            self.masterWatermarkCustomLogoImage = img
        }

        if defaults.object(forKey: "isHorizonLockEnabled") != nil {
            self.isHorizonLockEnabled = defaults.bool(forKey: "isHorizonLockEnabled")
            DeviceMotionService.shared.setHorizonTrackingActive(self.isHorizonLockEnabled)
            if self.isHorizonLockEnabled {
                HorizonLock360Engine.shared.setEnabled(true, useConstant360Scale: false)
            }
        }
        self.isRestoringInitialSettings = false
        if defaults.object(forKey: "gyroRollOffsetDegrees") != nil {
            self.gyroRollOffsetDegrees = defaults.double(forKey: "gyroRollOffsetDegrees")
        }
        if defaults.object(forKey: "gyroPitchOffsetDegrees") != nil {
            self.gyroPitchOffsetDegrees = defaults.double(forKey: "gyroPitchOffsetDegrees")
        }
        if let timestamp = defaults.object(forKey: "lastGyroCalibrationDate") as? Double {
            self.lastGyroCalibrationDate = Date(timeIntervalSince1970: timestamp)
        }
        if let flashRaw = defaults.object(forKey: "activeFlashMode") as? Int,
           let flash = AVCaptureDevice.FlashMode(rawValue: flashRaw) {
            self.activeFlashMode = flash
        }
        if let codecRaw = defaults.string(forKey: "selectedVideoCodec"), let codec = VideoCodec(rawValue: codecRaw) {
            self.selectedVideoCodec = codec
        }
        if let formatRaw = defaults.string(forKey: "selectedVideoFormatOption"), let format = VideoFormatOption(rawValue: formatRaw) {
            self.selectedVideoFormatOption = format
        }
        if defaults.object(forKey: "showDetectionBoxes") != nil {
            self.showDetectionBoxes = defaults.bool(forKey: "showDetectionBoxes")
        }

        // Di trú 1 lần cho các tùy chọn vẫn giữ nút điều khiển nhưng đổi giá trị mặc định
        if needsCleanSettingsMigration {
            self.isGuidanceRayEnabled = false
            self.isAutoCaptureOnAlignEnabled = true
            self.isHistogramBarExpanded = false
            self.isMasterFrameFiveTapEnabled = true
            defaults.set(false, forKey: "isGuidanceRayEnabled")
            defaults.set(true, forKey: "isAutoCaptureOnAlignEnabled")
            defaults.set(false, forKey: "isHistogramBarExpanded")
            defaults.set(true, forKey: "isMasterFrameFiveTapEnabled")
            defaults.set(true, forKey: "hasMigratedCleanSettings_v808")
        } else {
            if defaults.object(forKey: "isGuidanceRayEnabled") != nil {
                self.isGuidanceRayEnabled = defaults.bool(forKey: "isGuidanceRayEnabled")
            }
            if defaults.object(forKey: "isAutoCaptureOnAlignEnabled") != nil {
                self.isAutoCaptureOnAlignEnabled = defaults.bool(forKey: "isAutoCaptureOnAlignEnabled")
            }
            if defaults.object(forKey: "isHistogramBarExpanded") != nil {
                self.isHistogramBarExpanded = defaults.bool(forKey: "isHistogramBarExpanded")
            }
            if defaults.object(forKey: "isMasterFrameFiveTapEnabled") != nil {
                self.isMasterFrameFiveTapEnabled = defaults.bool(forKey: "isMasterFrameFiveTapEnabled")
            }
        }
        if defaults.object(forKey: "isSaveOriginalPhotoEnabled") != nil {
            self.isSaveOriginalPhotoEnabled = defaults.bool(forKey: "isSaveOriginalPhotoEnabled")
        }
        if defaults.object(forKey: "isAISharpenEnabled") != nil {
            self.isAISharpenEnabled = defaults.bool(forKey: "isAISharpenEnabled")
        }
        if defaults.object(forKey: DirectRAWConfigStore.enabledDefaultsKey) != nil {
            self.isDirectRAWEnabled = defaults.bool(forKey: DirectRAWConfigStore.enabledDefaultsKey)
        }
        if self.isDirectRAWEnabled {
            if self.isLivePhotoEnabled {
                self.isLivePhotoEnabled = false
            }
            self.cameraService.setDirectBayerRAWMode(true)
        }
        // Khóa mặc định BẬT cho Giữ màn hình luôn sáng & Âm thanh/rung căn góc (đã xóa nút khỏi Cài đặt)
        self.isKeepScreenAwakeEnabled = true
        self.isProximityHapticsEnabled = true
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        self.cameraService.setVideoCodec(self.selectedVideoCodec)
        self.cameraService.setVideoFormatOption(self.selectedVideoFormatOption)
        self.cameraService.setFlashMode(self.activeFlashMode)
        self.windowedZoomAspectRatio = self.captureMode.isVideo ? .ratio16_9 : .ratio3_4
        MechanicalShutterEngine.shared.isVideoCaptureMode = self.captureMode.isVideo
        self.isManualGridVisible = self.viewfinderGridStyle.isVisible
        self.cameraService.isHorizonLockActive = self.isHorizonLockEnabled
        EffectVideoAssetRecorder.shared.isHorizonLock = self.isHorizonLockEnabled
        if self.selectedPhotoFormat == .dng && self.isLivePhotoEnabled {
            self.isLivePhotoEnabled = false
        }
        self.currentCameraPosition = self.cameraService.currentCameraPosition

        // didSet không fire khi gán trong init -> gọi trực tiếp để engine nhận đúng ngưỡng
        applyTrackingSensitivityToEngines()
        frameProcessor.attach(to: self)
        updateFrameProcessingConfiguration()

        setupCallbacks()
        setupMotionCallbacks()
        self.cameraService.onFirstFreshFrameAfterResume = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleFirstFreshCameraFrameAfterResume()
            }
        }
        syncHorizonLevelerLifecycle()
        let memObs = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemMemoryWarning()
            }
        }
        self.memoryWarningToken = CameraNotificationToken(memObs)
        self.showAbnormalExitBanner = false
        CameraLogger.updateSessionStateSummary("session=0 hibernate=0 ai=idle zoom=1.00x")
    }

    private func updateFrameProcessingConfiguration() {
        CameraLogger.updateSessionStateSummary(
            String(
                format: "session=%d hibernate=%d ai=%@ zoom=%.2fx livePhoto=%d",
                cameraService.isSessionRunning ? 1 : 0,
                isCameraHibernating ? 1 : 0,
                String(describing: aiSessionState),
                displayZoom,
                isLivePhotoEnabled ? 1 : 0
            )
        )
        let qrActive = isQRScannerEnabled
            && !isCameraHibernating
            && !isShowingSettings
            && !isRecordingVideo
            && !isAISessionActive
            && !(aiSessionState == .analyzing && isOneShotCaptured && !localAnalysisFinished)
            && !isShowingPhotographicStylePad
            && !isPhotoboothModeActive
        if !qrActive && !isShowingQRMultiListSheet && qrDetailSheetTarget == nil && (detectedQRCode != nil || !detectedQRCodes.isEmpty) {
            qrMultiSelector.reset()
            detectedQRCodes = []
            detectedQRCode = nil
            isShowingQRMultiListSheet = false
        }
        // Keep pixelBuffer flowing during `.sceneInactive` while actively recording video (AI/Vision/QR already bypassed by `isRecordingVideo`).
        let frameProcessorHibernating = isCameraHibernating && !(isRecordingVideo && cameraFreezeTier == .softFreeze)
        frameProcessor.updateConfiguration(
            CameraFrameProcessingConfiguration(
                isHibernating: frameProcessorHibernating,
                isSettingsVisible: isShowingSettings,
                tracksSuggestions: aiSessionState == .analyzing && localAnalysisFinished && !localEvidenceCandidates.isEmpty,
                isAnalyzingLocalAI: aiSessionState == .analyzing && isOneShotCaptured && !localAnalysisFinished,
                isRecordingVideo: isRecordingVideo,
                showDetectionBoxes: showDetectionBoxes,
                showHistogramInViewfinder: showHistogramInViewfinder,
                isVideo: captureMode.isVideo,
                isDualCameraActive: isDualCameraActive,
                isQRScannerActive: qrActive,
                isPhotoboothTimelapseRecording: isPhotoboothModeActive
                    && !isShowingPhotoboothEditor
                    && !isCameraHibernating
                    && !captureMode.isVideo
                    && !isAwaitingPhotoboothShot
                    && !isPhotoboothShotProcessing
                    && photoboothPendingReviewTake == nil
                    && (photoboothRetakeTargetSlotIndex != nil || photoboothCapturedTakes.count < photoboothCapturePoolMode.targetTakeCount(for: photoboothStripConfig.layout)),
                isPhotoboothLiveBackdropActive: isPhotoboothModeActive
                    && photoboothLiveBackdrop != .original
                    && !isShowingPhotoboothEditor
                    && !isCameraHibernating
                    && !captureMode.isVideo,
                photoboothActiveSlotIndex: photoboothActiveSlotIndex,
                photoboothActiveTakeID: photoboothActiveRecordingTakeID,
                photoboothPhysicalOrientation: photoboothPhysicalOrientation,
                activeFilmPreset: selectedFilmPreset,
                activeFilmIntensity: Float(filmSimulationIntensity),
                isFilmSimulationActive: isFilmSimulationActive,
                activePhotographicStyle: effectivePhotographicStyle
            )
        )
    }

    // MARK: - Ultra Sharp Execution & Cancellation
    public func performUltraSharpPhotoCapture() {
        guard (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating, pendingCaptureMode == nil,
              recordingState == .idle,
              !isShutterPressing, aiSessionState != .capturing else { return }

        if aiSessionState == .analyzing { cancelAISession() }
        pinZoomPlanTask?.cancel()
        isPreparingPinZoom = false
        zoomVerificationTask?.cancel()
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomAwaitingVerification = false
        isRevealingZoomTarget = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        isPerfectAlignment = false
        stateBeforeCapture = aiSessionState
        visionEngine.stopTrackingObject()
        SpatialTrackingEngine.shared.stopTracking()
        activeFocusSquarePoint = nil
        isShowingSunSlider = false
        let now = CACurrentMediaTime()
        manualFocusLockUntil = now + 2.5
        ignoreSubjectAreaChangeUntil = now + 2.5

        withAnimation {
            aiSessionState = .capturing
            isShutterPressing = true
        }
        photoCapturePhase = .preparing
        if let prevSeq = ultraSharpPendingCaptureSeq {
            removeQueuedPhotoCapture(sequenceID: prevSeq)
        }
        ultraSharpPendingCaptureSeq = enqueuePhotoCaptureSettings()
        hasTriggeredInstantShutterForCurrentCapture = false
        ultraSharpGeneration &+= 1
        let expectedGeneration = ultraSharpGeneration
        ultraSharpProgressPercentage = 0.05
        ultraSharpProgressString = "Đang chụp Ultra Sharp..."

        UltraSharpService.shared.processUltraSharpCapture(
            cameraService: cameraService,
            requestedBurstCount: max(4, min(12, ultraSharpBurstCount > 0 ? ultraSharpBurstCount : 8)),
            sharpnessStrength: 0.42,
            progressHandler: { [weak self] info in
                Task { @MainActor [weak self] in
                    guard let self, self.ultraSharpGeneration == expectedGeneration else { return }
                    self.ultraSharpProgressPercentage = info.percentage
                    self.ultraSharpProgressString = info.message
                }
            },
            completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.ultraSharpGeneration == expectedGeneration else { return }
                    self.ultraSharpProgressString = nil
                    self.ultraSharpProgressPercentage = 0.0
                    self.isShutterPressing = false
                    self.aiSessionState = .idle

                    switch result {
                    case .success(let fusionResult):
                        self.ultraSharpPendingCaptureSeq = nil
                        let outputFormat: PhotoSaveFormat = .heif
                        self.cameraService(
                            self.cameraService,
                            didCapturePhoto: fusionResult.outputImage,
                            rawData: nil,
                            processedCompanionData: nil,
                            livePhotoMovieURL: nil,
                            iso: self.currentLiveISO,
                            shutterSpeed: 0.01,
                            format: outputFormat,
                            requestedHighResolution: true
                        )
                        if fusionResult.wasFallback {
                            self.showHUDNotice("Đã lưu frame nét nhất (Fallback)")
                        } else {
                            self.showHUDNotice("Đã gộp Ultra Sharp (\(fusionResult.usedFrameCount) frames)")
                        }

                    case .failure(let error):
                        if let seq = self.ultraSharpPendingCaptureSeq {
                            self.removeQueuedPhotoCapture(sequenceID: seq)
                            self.ultraSharpPendingCaptureSeq = nil
                        }
                        self.photoCapturePhase = .preparing
                        self.showHUDNotice("Lỗi Ultra Sharp: \(error.localizedDescription)")
                    }
                }
            }
        )
    }

    public func cancelUltraSharpCapture() {
        ultraSharpGeneration &+= 1
        UltraSharpService.shared.cancelCurrentOperation()
        ultraSharpProgressString = nil
        ultraSharpProgressPercentage = 0.0
        if let seq = ultraSharpPendingCaptureSeq {
            removeQueuedPhotoCapture(sequenceID: seq)
            ultraSharpPendingCaptureSeq = nil
        }
        isShutterPressing = false
        aiSessionState = .idle
        photoCapturePhase = .preparing
        showHUDNotice("Đã hủy Ultra Sharp")
    }

    // MARK: - Direct RAW Multi-Frame Bayer Execution & Cancellation

    public func performDirectRAWPhotoCapture() {
        guard (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating, pendingCaptureMode == nil,
              recordingState == .idle,
              !isShutterPressing, aiSessionState != .capturing else { return }

        // Honest graceful fallback for non-Bayer modes (Front TrueDepth, Dual Cam, Video, Photobooth)
        if isFrontCamera || isDualCameraActive || captureMode.isVideo || isPhotoboothModeActive {
            if isFrontCamera {
                showHUDNotice("Camera trước dùng chụp chuẩn")
            } else if isDualCameraActive {
                showHUDNotice("Dual Cam dùng chụp chuẩn")
            }
            performStandardDirectPhotoCapture()
            return
        }

        if aiSessionState == .analyzing { cancelAISession() }
        pinZoomPlanTask?.cancel()
        isPreparingPinZoom = false
        zoomVerificationTask?.cancel()
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomAwaitingVerification = false
        isRevealingZoomTarget = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        isPerfectAlignment = false
        stateBeforeCapture = aiSessionState
        visionEngine.stopTrackingObject()
        SpatialTrackingEngine.shared.stopTracking()
        activeFocusSquarePoint = nil
        isShowingSunSlider = false
        let now = CACurrentMediaTime()
        manualFocusLockUntil = now + 3.0
        ignoreSubjectAreaChangeUntil = now + 3.0

        let activeConfig = DirectRAWConfigStore.shared.activeConfig
        let lutURL = DirectRAWConfigStore.shared.resolveLUTURL(fileName: activeConfig.color.lutFileName)

        withAnimation {
            aiSessionState = .capturing
            isShutterPressing = true
        }
        photoCapturePhase = .preparing
        if let prevSeq = directRAWPendingCaptureSeq {
            removeQueuedPhotoCapture(sequenceID: prevSeq)
        }
        directRAWPendingCaptureSeq = enqueuePhotoCaptureSettings()
        hasTriggeredInstantShutterForCurrentCapture = false
        directRAWGeneration &+= 1
        let expectedGen = directRAWGeneration
        directRAWProgressPercentage = 0.03
        directRAWProgressString = "Direct RAW · \(activeConfig.name)"

        DirectRAWService.shared.captureAndProcess(
            cameraService: cameraService,
            config: activeConfig,
            lutFileURL: lutURL,
            progress: { [weak self] pct, msg in
                Task { @MainActor [weak self] in
                    guard let self, self.directRAWGeneration == expectedGen else { return }
                    self.directRAWProgressPercentage = pct
                    self.directRAWProgressString = msg
                }
            },
            completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.directRAWGeneration == expectedGen else { return }
                    self.directRAWProgressString = nil
                    self.directRAWProgressPercentage = 0.0
                    self.isShutterPressing = false
                    self.aiSessionState = .idle

                    switch result {
                    case .success(let outcome):
                        self.directRAWPendingCaptureSeq = nil
                        if let mergedDNG = outcome.mergedLinearDNGData {
                            let fmt = DateFormatter()
                            fmt.dateFormat = "yyyyMMdd_HHmmss"
                            let rawName = "AlignAI_DirectRAW_\(fmt.string(from: Date())).dng"
                            _ = Self.saveRawFileToAppSandbox(data: mergedDNG, filename: rawName)
                        }
                        self.pendingDirectRAWMetadata = outcome.sanitizedMetadata
                        self.cameraService(
                            self.cameraService,
                            didCapturePhoto: outcome.image,
                            rawData: nil,
                            processedCompanionData: nil,
                            livePhotoMovieURL: nil,
                            iso: outcome.iso,
                            shutterSpeed: outcome.exposureSeconds,
                            format: .heif,
                            requestedHighResolution: true
                        )
                        let dngTag = outcome.mergedLinearDNGData != nil ? " + DNG" : ""
                        self.showHUDNotice("Direct RAW · \(outcome.mergedFrameCount) khung (\(outcome.bayerPhase.label))\(dngTag)")

                    case .failure(let error):
                        if let seq = self.directRAWPendingCaptureSeq {
                            self.removeQueuedPhotoCapture(sequenceID: seq)
                            self.directRAWPendingCaptureSeq = nil
                        }
                        self.photoCapturePhase = .preparing
                        if case DirectRAWBurstError.cancelled = error {
                            return
                        }
                        if case DirectRAWBurstError.unsupportedOnActiveLens(let reason) = error {
                            self.showHUDNotice("\(reason) — dùng chụp chuẩn")
                            self.performStandardDirectPhotoCapture()
                            return
                        }
                        self.showHUDNotice("Direct RAW: \(error.localizedDescription)")
                    }
                }
            }
        )
    }

    public func cancelDirectRAWCapture() {
        directRAWGeneration &+= 1
        DirectRAWService.shared.cancelCurrentCapture()
        directRAWProgressString = nil
        directRAWProgressPercentage = 0.0
        if let seq = directRAWPendingCaptureSeq {
            removeQueuedPhotoCapture(sequenceID: seq)
            directRAWPendingCaptureSeq = nil
        }
        isShutterPressing = false
        aiSessionState = .idle
        photoCapturePhase = .preparing
        showHUDNotice("Đã hủy Direct RAW")
    }

    /// Chỉ dùng trong Simulator UI Snapshot CI (`-UI_SNAPSHOT_MODE`), tuyệt đối không chạy trên người dùng thật
    public func applyUISnapshotState(screen: String) {
        hasCameraPermission = true
        isCameraReady = true
        isCameraHibernating = false
        currentLiveISO = 200
        liveISO = "ISO 200"
        showHistogramInViewfinder = true
        isFunctionDrawerOpen = false
        isShowingFilmDrawer = false
        isFilmSimulationActive = false
        selectedFilmPreset = .standard
        isWindowedZoomActive = false
        isShowingSettings = false
        isUltraSharpEnabled = false
        isHistogramBarExpanded = false
        isProPhotoModeEnabled = false
        isProPhotoPanelExpanded = false
        viewfinderGridStyle = .off
        captureMode = .photo
        selectedZoomPreset = 1.0
        displayZoom = 1.0
        audioLevels = (left: 0.44, right: 0.36)

        // Tạo dữ liệu quang phổ RGB + Luma chân thực cho ảnh chụp kiểm thử giao diện
        let count = HistogramTelemetry.binCount
        let lumaBins = (0..<count).map { i -> Float in
            let t = Float(i) / Float(count - 1)
            let v = 0.10 + 0.64 * expf(-powf((t - 0.54) / 0.22, 2.0)) + 0.22 * expf(-powf((t - 0.22) / 0.11, 2.0))
            return min(0.95, v)
        }
        let redBins = (0..<count).map { i -> Float in
            let t = Float(i) / Float(count - 1)
            let v = 0.08 + 0.62 * expf(-powf((t - 0.60) / 0.21, 2.0)) + 0.16 * expf(-powf((t - 0.26) / 0.12, 2.0))
            return min(0.94, v)
        }
        let greenBins = (0..<count).map { i -> Float in
            let t = Float(i) / Float(count - 1)
            let v = 0.09 + 0.60 * expf(-powf((t - 0.52) / 0.22, 2.0)) + 0.19 * expf(-powf((t - 0.23) / 0.11, 2.0))
            return min(0.92, v)
        }
        let blueBins = (0..<count).map { i -> Float in
            let t = Float(i) / Float(count - 1)
            let v = 0.08 + 0.55 * expf(-powf((t - 0.44) / 0.22, 2.0)) + 0.26 * expf(-powf((t - 0.18) / 0.11, 2.0))
            return min(0.90, v)
        }
        histogramTelemetry = HistogramTelemetry(
            luma: lumaBins,
            red: redBins,
            green: greenBins,
            blue: blueBins,
            shadowClipRatio: 0.008,
            highlightClipRatio: 0.024,
            averageLuminance: 0.48,
            evOffset: 0.3
        )
        histogramBars = (0..<32).map { i in
            let idx = min(count - 1, Int(Float(i) * Float(count - 1) / 31.0))
            return HistogramBarData(id: i, height: CGFloat(lumaBins[idx]), color: .white)
        }
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-UI_SNAPSHOT_BG"), idx + 1 < args.count,
           let thumbImg = UIImage(contentsOfFile: args[idx + 1]) {
            latestAlbumThumbnail = thumbImg
        }

        switch screen {
        case "main_drawer":
            viewfinderGridStyle = .goldenRatio
            isFunctionDrawerOpen = true
        case "main_drawer_video":
            captureMode = .video
            isUltraSharpEnabled = false
            isMasterWatermarkEnabled = false
            viewfinderGridStyle = .diagonal
            isFunctionDrawerOpen = true
        case "main_histogram_pro":
            viewfinderGridStyle = .ruleOfThirds
            isHistogramBarExpanded = true
        case "main_film":
            selectedFilmPreset = .fujiPro400H
            isFilmSimulationActive = true
            isShowingFilmDrawer = true
        case "main_windowed":
            isWindowedZoomActive = true
            windowedZoomFocalLength = 50.0
            windowedZoomAspectRatio = .ratio3_4
            windowedZoomNormalizedCenter = CGPoint(x: 0.5, y: 0.46)
        case "main_video":
            captureMode = .video
            isUltraSharpEnabled = false
            windowedZoomAspectRatio = .ratio16_9
        case "main_pro_photo":
            captureMode = .photo
            isProPhotoModeEnabled = true
            selectedProPhotoTab = .shutter
            isProPhotoPanelExpanded = true
            proPhotoService.applySnapshotPreviewState()
        case "settings_capture", "settings_ai", "settings_advanced":
            isShowingSettings = true
        default:
            break
        }
    }

    // MARK: - Initialization & Permissions
    private static func mapAVStatus(_ status: AVAuthorizationStatus) -> AppPermissionGrantState {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    private static func mapPhotoStatus(_ status: PHAuthorizationStatus) -> AppPermissionGrantState {
        switch status {
        case .authorized: return .granted
        case .limited: return .limited
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    private static func readLivePermissionSnapshot() -> AppPermissionSnapshot {
        let onboardingDone = UserDefaults.standard.bool(forKey: permissionOnboardingDoneKey)
        return AppPermissionSnapshot(
            camera: mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video)),
            photos: mapPhotoStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite)),
            microphone: mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio)),
            hasCompletedOnboarding: onboardingDone
        )
    }

    /// Đánh giá trạng thái quyền khi vừa mở app:
    /// - Người dùng mới (hoặc chưa cấp Camera): mở màn hình Permission Studio đẹp thay vì bung 3 popup hệ thống chồng chéo.
    /// - Người dùng cũ đã cấp đủ quyền: vào thẳng khung ngắm 0ms không làm phiền.
    public func evaluatePermissionsOnLaunch() {
        let live = Self.readLivePermissionSnapshot()
        permissionSnapshot = live
        hasCameraPermission = live.canEnterCamera

        if live.shouldPresentPermissionGate {
            isShowingPermissionGate = true
        } else {
            isShowingPermissionGate = false
            if live.photos.isSatisfied {
                loadLatestPhotoFromAlbum()
            }
            startCamera()
        }
    }

    public func refreshPermissionStatuses(autoEnterIfReady: Bool = false) {
        let previous = permissionSnapshot
        var updated = Self.readLivePermissionSnapshot()
        // Keep active requesting spinner if a system prompt is currently presented
        for kind in AppPermissionKind.allCases where previous.state(for: kind) == .requesting && updated.state(for: kind) == .notDetermined {
            updated.setState(.requesting, for: kind)
        }

        let newlyGranted = AppPermissionKind.allCases.contains { kind in
            !previous.state(for: kind).isSatisfied && updated.state(for: kind).isSatisfied
        }

        withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
            permissionSnapshot = updated
        }
        hasCameraPermission = updated.canEnterCamera
        if newlyGranted {
            haptics.triggerSuccess()
        }
        if updated.photos.isSatisfied {
            loadLatestPhotoFromAlbum()
        }
        if autoEnterIfReady && !updated.shouldPresentPermissionGate {
            completePermissionOnboardingAndEnterCamera()
        }
    }

    public func openSystemAppSettings() {
        haptics.triggerSelectionChange()
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Xin một quyền cụ thể khi người dùng chạm trực tiếp vào dòng tương ứng trên màn hình cấp quyền.
    public func requestSinglePermission(_ kind: AppPermissionKind) {
        guard !isSteppingPermissionsSequentially else { return }
        let current = permissionSnapshot.state(for: kind)
        if current.needsSettingsRedirect {
            openSystemAppSettings()
            return
        }
        if current.isSatisfied {
            haptics.triggerLight()
            return
        }
        permissionFlowTask?.cancel()
        permissionFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performSinglePermissionRequest(kind)
            if self.permissionSnapshot.isAllSatisfied {
                try? await Task.sleep(nanoseconds: 520_000_000)
                if !Task.isCancelled && self.isShowingPermissionGate && self.permissionSnapshot.canEnterCamera {
                    self.completePermissionOnboardingAndEnterCamera()
                }
            }
        }
    }

    /// Nút CTA chính: dẫn người dùng đi qua từng quyền một cách nhịp nhàng (Camera -> Thư viện ảnh -> Micro)
    /// để mỗi dấu tick & lá khẩu độ nở sáng mượt mà trước khi hiện hộp thoại tiếp theo.
    public func runPrimaryPermissionAction() {
        guard !isSteppingPermissionsSequentially else { return }
        haptics.triggerSelectionChange()

        if permissionSnapshot.camera.needsSettingsRedirect {
            openSystemAppSettings()
            return
        }

        if permissionSnapshot.nextPendingPermission == nil {
            if permissionSnapshot.canEnterCamera {
                completePermissionOnboardingAndEnterCamera()
            } else {
                openSystemAppSettings()
            }
            return
        }

        permissionFlowTask?.cancel()
        permissionFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isSteppingPermissionsSequentially = true
            defer { self.isSteppingPermissionsSequentially = false }

            for kind in AppPermissionKind.allCases {
                if Task.isCancelled { return }
                if self.permissionSnapshot.state(for: kind) != .notDetermined { continue }

                let granted = await self.performSinglePermissionRequest(kind)
                if Task.isCancelled { return }

                // Nếu người dùng từ chối quyền Camera bắt buộc -> dừng tại bước 1 để hiện hướng dẫn Mở Cài đặt rõ ràng
                if kind == .camera && !granted {
                    return
                }

                // Nhịp dừng 320ms cho hiệu ứng vòng sáng + lá khẩu độ kịp hoàn tất trước popup kế tiếp
                if self.permissionSnapshot.nextPendingPermission != nil {
                    try? await Task.sleep(nanoseconds: 320_000_000)
                }
            }

            if !Task.isCancelled && self.permissionSnapshot.canEnterCamera {
                try? await Task.sleep(nanoseconds: 520_000_000)
                if !Task.isCancelled && self.isShowingPermissionGate {
                    self.completePermissionOnboardingAndEnterCamera()
                }
            }
        }
    }

    @discardableResult
    private func performSinglePermissionRequest(_ kind: AppPermissionKind) async -> Bool {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
            permissionSnapshot.setState(.requesting, for: kind)
        }

        let resolved: AppPermissionGrantState
        switch kind {
        case .camera:
            let ok = await AVCaptureDevice.requestAccess(for: .video)
            resolved = ok ? .granted : Self.mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video))
        case .photos:
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            resolved = Self.mapPhotoStatus(status)
        case .microphone:
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            resolved = ok ? .granted : Self.mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        }

        withAnimation(.spring(response: 0.42, dampingFraction: 0.74)) {
            permissionSnapshot.setState(resolved, for: kind)
        }
        hasCameraPermission = permissionSnapshot.canEnterCamera

        if resolved.isSatisfied {
            haptics.triggerSuccess()
            if kind == .photos {
                loadLatestPhotoFromAlbum()
            }
        } else {
            haptics.triggerLight()
        }
        return resolved.isSatisfied
    }

    public func completePermissionOnboardingAndEnterCamera() {
        permissionFlowTask?.cancel()
        permissionFlowTask = nil
        isSteppingPermissionsSequentially = false

        guard permissionSnapshot.canEnterCamera else {
            openSystemAppSettings()
            return
        }

        UserDefaults.standard.set(true, forKey: Self.permissionOnboardingDoneKey)
        permissionSnapshot.hasCompletedOnboarding = true
        hasCameraPermission = true
        haptics.triggerMedium()

        withAnimation(.spring(response: 0.44, dampingFraction: 0.88)) {
            isShowingPermissionGate = false
        }
        if permissionSnapshot.photos.isSatisfied {
            loadLatestPhotoFromAlbum()
        }
        startCamera()
    }

    public func requestPermissionsAndStart() {
        refreshPermissionStatuses(autoEnterIfReady: false)
        if permissionSnapshot.canEnterCamera {
            isShowingPermissionGate = false
            if permissionSnapshot.photos.isSatisfied {
                loadLatestPhotoFromAlbum()
            }
            startCamera()
        } else {
            isShowingPermissionGate = true
        }
    }

    /// Tải ảnh chụp gần đây nhất từ thư viện ảnh máy để hiển thị trên nút Album ở góc trái
    public func loadLatestPhotoFromAlbum() {
        // 1. Kiểm tra ngay kho ảnh cục bộ Align Studio (0ms delay, không phụ thuộc quyền Photos)
        if let latest = AppPhotoStorageService.shared.latestRecord(),
           let thumb = AppPhotoStorageService.shared.loadThumbnailImage(for: latest) {
            let uiThumb = UIImage(cgImage: thumb)
            DispatchQueue.main.async { [weak self] in
                self?.latestAlbumThumbnail = uiThumb
            }
            return
        }

        // 2. Fallback: Nếu kho cục bộ rỗng, tải từ Apple Photos nếu đã cấp quyền
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fetchOptions = PHFetchOptions()
            fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            fetchOptions.fetchLimit = 1
            let result = PHAsset.fetchAssets(with: .image, options: fetchOptions)
            guard let latestAsset = result.firstObject else { return }

            let imageManager = PHImageManager.default()
            let requestOptions = PHImageRequestOptions()
            requestOptions.isSynchronous = false
            requestOptions.deliveryMode = .opportunistic
            requestOptions.isNetworkAccessAllowed = true

            let targetSize = CGSize(width: 160, height: 160)
            imageManager.requestImage(for: latestAsset, targetSize: targetSize, contentMode: .aspectFill, options: requestOptions) { image, _ in
                guard let img = image else { return }
                DispatchQueue.main.async {
                    self?.latestAlbumThumbnail = img
                }
            }
        }
    }


    private func startCamera() {
        cameraService.delegate = self
        // Idempotent re-entry guard: if session is already running (e.g. repeated CameraMainView.onAppear),
        // do NOT reconfigure inputs/outputs or clobber active displayZoom.
        if cameraService.isSessionRunning {
            isCameraReady = true
            return
        }
        cameraService.setupSession { [weak self] success in
            guard let self = self else { return }
            guard success else {
                self.isCameraReady = false
                self.saveErrorMessage = "Không thể cấu hình camera. Hãy thử mở lại ứng dụng."
                return
            }
            self.cameraService.updateCaptureMode(self.captureMode)
            self.cameraService.setLivePhotoCaptureEnabled(self.isLivePhotoEnabled && !self.isPhotoboothModeActive)
            self.cameraService.setPhotoFormatWantsDNG(self.selectedPhotoFormat == .dng)
            self.displayZoom = self.cameraService.defaultDisplayZoom
            self.currentZoom = self.cameraService.currentZoom
            SpatialTrackingEngine.shared.updateCameraFieldOfView(self.cameraService.effectiveVideoFieldOfView)
            SpatialTrackingEngine.shared.updateZoomFactor(self.displayZoom)
            if self.isHorizonLockEnabled {
                HorizonLock360Engine.shared.updateConstant360Mode(false)
            }
            guard !self.isAppInBackground && self.cameraFreezeTier != .deepFreeze else { return }
            self.cameraService.start { [weak self] running in
                self?.isCameraReady = running
                if running { self?.applyPendingCaptureModeIfPossible() }
            }
        }
    }

    private func handleVisionDetectionWithSource(_ detection: SubjectDetectionResult,
                                                   frame: TrackingFrameContext?) {
        guard !isShowingSettings else { return }
        if let frame { refreshSuggestionProjection(frame: frame) }
        handleVisionDetection(detection)
    }

    fileprivate func refreshSuggestionProjection(frame: TrackingFrameContext) {
        guard aiSessionState == .analyzing, localAnalysisFinished,
              !localEvidenceCandidates.isEmpty, let source = localTrackingSource,
              let pose = SpatialTrackingEngine.shared.pose(at: frame.timestamp) else { return }
        let viewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        let projected = localEvidenceCandidates.map {
            reprojectSuggestion($0.boundingBox, from: source,
                                to: frame.calibration, pose: pose).intersection(viewport)
        }
        localSuggestionRects = projected.enumerated().map { index, rect in
            guard !rect.isNull, !rect.isEmpty else { return .zero }
            guard index < localSuggestionRects.count,
                  !localSuggestionRects[index].isEmpty else { return rect }
            let old = localSuggestionRects[index]
            // Camera motion is reprojected every frame; damp only small detector jitter.
            let a: CGFloat = hypot(rect.midX - old.midX, rect.midY - old.midY) > 0.12 ? 1 : 0.72
            return CGRect(x: old.minX + (rect.minX - old.minX) * a,
                          y: old.minY + (rect.minY - old.minY) * a,
                          width: old.width + (rect.width - old.width) * a,
                          height: old.height + (rect.height - old.height) * a)
        }
    }

    private func reprojectSuggestion(_ rect: CGRect, from source: AITrackingSource,
                                     to calibration: TrackingCalibration,
                                     pose: simd_quatd) -> CGRect {
        let corners = [CGPoint(x: rect.minX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY),
                       CGPoint(x: rect.maxX, y: rect.maxY)]
        let projections = corners.map { point in
            calibration.project(deviceRay: pose.inverse.act(
                source.pose.act(source.frame.calibration.deviceRay(at: point))))
        }
        guard projections.allSatisfy({ $0.isInFront &&
            $0.point.x.isFinite && $0.point.y.isFinite }) else {
            return CGRect(x: -1, y: -1, width: 0, height: 0)
        }
        let xs = projections.map(\.point.x), ys = projections.map(\.point.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max(),
              minX > -2, maxX < 3, minY > -2, maxY < 3 else {
            return CGRect(x: -1, y: -1, width: 0, height: 0)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: - Sensor to Display Coordinate Mapping for Simulated 0.5x
    /// Ánh xạ tọa độ chuẩn hóa từ cảm biến [0...1] sang khung hiển thị SuperView Full Frame
    public func mapSensorPointToDisplay(_ p: CGPoint, factor: CGFloat) -> CGPoint {
        p
    }

    // MARK: - AVCaptureVideoPreviewLayer Coordinate Mapping
    /// Chuyen doi bounding box chuan hoa [0...1] upright (goc tren-trai, da mirror tren camera truoc) sang toa do hien thi tren preview layer.
    /// Luu y: `videoDataOutput` da dat `isVideoMirrored = true` tren camera truoc (`CameraService.swift`), nen dung `previewLayer.layerRectConverted`
    /// tren camera truoc se mirror X lan thu 2 lam lat nguoc box sang phia doi dien!
    public func convertMetadataRectToLayerRect(_ uprightRect: CGRect, in screenSize: CGSize) -> CGRect {
        guard !uprightRect.isEmpty, !uprightRect.isNull else { return .zero }
        if !isFrontCamera, let previewLayer = self.previewLayer, previewLayer.bounds.width > 0 && previewLayer.bounds.height > 0 {
            let metadataOutputRect = CompositionPureCalculations.uprightToMetadataOutputRect(uprightRect)
            let converted = previewLayer.layerRectConverted(fromMetadataOutputRect: metadataOutputRect)
            if converted.width > 0 && converted.height > 0 && !converted.origin.x.isNaN && !converted.origin.y.isNaN {
                return converted
            }
        }
        return ARFramingOverlayView.convertBufferRectToScreen(uprightRect, in: screenSize)
    }

    /// Chuyen doi diem Upright sang toa do man hinh Preview Layer (tranh double-mirror tren camera truoc)
    public func convertUprightPointToLayerPoint(_ uprightPoint: CGPoint, in screenSize: CGSize) -> CGPoint {
        if !isFrontCamera, let previewLayer = self.previewLayer, previewLayer.bounds.width > 0 && previewLayer.bounds.height > 0 {
            let devPt = CompositionPureCalculations.uprightToCaptureDevicePoint(uprightPoint)
            let layerPt = previewLayer.layerPointConverted(fromCaptureDevicePoint: devPt)
            if layerPt.x.isFinite && layerPt.y.isFinite {
                return layerPt
            }
        }
        return ARFramingOverlayView.convertBufferPointToScreen(uprightPoint, in: screenSize)
    }

    public func cancelAIZoomForGesture() {
        manualZoomRequestID = nil
        // Tuyet doi khong xoa AI session, targetPoint hoac mang bounding box khi zoom 1x <-> 2x
        targetPinGeneration &+= 1
        alignmentGate.reset()
        pinchSettleWorkItem?.cancel()
        pinchSettleWorkItem = nil
        pinZoomPlanTask?.cancel()
        pinZoomPlanTask = nil
        isPreparingPinZoom = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        cameraService.cancelZoomRamp()
        isRevealingZoomTarget = false
        isZoomRampPhase = false
        zoomAwaitingVerification = false
        zoomVerified = false
        pendingManualZoomTarget = nil
        manualZoomSettledAt = CACurrentMediaTime()
        zoomFallbackAfter = .infinity
        postZoomRecovery.reset()
        postZoomFaceMinimumTimestamp = -Double.infinity
        hasExecutedAutoZoomForSession = true
    }

    private func finishManualZoomIfSettled(_ deviceZoom: CGFloat) {
        guard let target = pendingManualZoomTarget,
              abs(deviceZoom - target) <= 0.03 else { return }
        pendingManualZoomTarget = nil
        manualZoomSettledAt = CACurrentMediaTime()
        // A fresh optical observation after this timestamp is still mandatory.
        zoomVerified = true
        alignmentGate.reset()
    }

    private func setupCallbacks() {
        cameraService.onActiveVideoFormatChanged = { [weak self] format in
            DispatchQueue.main.async {
                self?.activeVideoResolutionString = format
            }
        }

        cameraService.onSelectedVideoFormatFallback = { [weak self] fallback in
            DispatchQueue.main.async {
                self?.selectedVideoFormatOption = fallback
            }
        }

        visionEngine.onDetectionWithSource = { [weak self] detection, _, frame in
            // Vision currently delivers on main; retain a safe boundary if a
            // future caller invokes this callback from its processing queue.
            if Thread.isMainThread {
                self?.handleVisionDetectionWithSource(detection, frame: frame)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.handleVisionDetectionWithSource(detection, frame: frame)
                }
            }
        }

        visionEngine.onTargetMeasurement = { [weak self] measurement in
            guard let self = self, !self.isShowingSettings else { return }
            self.handleVisualTargetTracked(measurement)
        }

        // Smart Autofocus (Face Priority > Saliency > Center)
        visionEngine.onSmartFocusPointCalculated = { [weak self] point, focusType in
            guard let self = self, !self.isShowingSettings else { return }
            self.handleSmartFocusCalculated(point: point, type: focusType)
        }

        // Subject Area Did Change Observer (Apple Camera App style)
        cameraService.onSubjectAreaDidChange = { [weak self] in
            guard let self = self else { return }
            self.handleSubjectAreaChanged()
        }

        cameraService.onLiveZoomFactorChanged = { [weak self] zoom in
            guard let self = self else { return }
            let disp = self.cameraService.convertDeviceZoomToDisplayZoom(zoom)
            self.liveZoomFactorForReveal = disp
            let isTransitioning = self.cameraService.isZoomTransitioningOrSettling
            // 1. Feed full 60–120Hz optical zoom ticks to isolated `LiveZoomVisualState` (ZERO CameraMainView redraws!)
            self.liveZoomVisualState.updateLiveDisplayZoom(
                disp,
                isTransitioning: isTransitioning,
                now: CACurrentMediaTime()
            )
            // 2. Throttle @Published `currentZoom` & `displayZoom` together during smooth zoom ramps so
            // CameraMainView/ARFramingOverlayView/TopCameraBar never suffer 120Hz full-tree SwiftUI invalidations
            // (exact values sync immediately on arrival/settle and whenever `!isTransitioning`).
            let nearRevealTarget = self.isRevealingZoomTarget && abs(disp - self.pendingTargetZoomForReveal) <= 0.06
            let uiThreshold: CGFloat = (self.manualZoomRequestID != nil || self.isRevealingZoomTarget) && !self.isPinchingZoom
                ? 0.08
                : 0.012
            if !isTransitioning || nearRevealTarget || abs(self.displayZoom - disp) >= uiThreshold {
                if abs(self.currentZoom - zoom) >= 0.0005 {
                    self.currentZoom = zoom
                }
                if abs(self.displayZoom - disp) >= 0.0005 {
                    self.displayZoom = disp
                }
            }
            let closestPreset = self.resolveClosestZoomPreset(for: disp)
            if self.isPinchingZoom || self.isRevealingZoomTarget {
                if self.selectedZoomPreset != closestPreset {
                    self.selectedZoomPreset = closestPreset
                }
            }
            SpatialTrackingEngine.shared.updateCameraFieldOfView(self.cameraService.effectiveVideoFieldOfView)
            SpatialTrackingEngine.shared.updateZoomFactor(disp)
            self.finishManualZoomIfSettled(zoom)
        }

        TrackingPerformanceMonitor.shared.onSnapshotUpdated = { [weak self] snap in
            self?.trackingPerfHUDState.snapshot = snap
        }

        // Realtime Exposure Stats Listener (ISO & Shutter Speed)
        // Khi đang mở Cài đặt: bỏ qua cập nhật để không ép SwiftUI re-render toàn bộ
        // Form cài đặt mỗi frame (gây lag khi lướt). Đóng cài đặt là tự cập nhật lại.
        cameraService.onLiveCameraStatsUpdated = { [weak self] stats in
            guard let self = self, !self.isShowingSettings else { return }
            self.currentLiveISO = stats.iso
            self.currentLiveExposureDuration = stats.exposureDurationSeconds
            let isoInt = Int(round(stats.iso))
            let newISO = "ISO \(isoInt)"
            if self.liveISO != newISO {
                self.liveISO = newISO
            }
            if self.liveShutterSpeed != stats.shutterSpeedString {
                self.liveShutterSpeed = stats.shutterSpeedString
            }
            self.proVideoService.updateLiveMeasurements(
                iso: stats.iso,
                shutterDuration: stats.exposureDurationSeconds,
                lensPosition: stats.lensPosition
            )
            if self.isProPhotoModeEnabled {
                self.proPhotoService.updateLiveMeasurements(
                    iso: stats.iso,
                    shutterDuration: stats.exposureDurationSeconds,
                    lensPosition: stats.lensPosition,
                    displayZoom: self.displayZoom
                )
            }
        }

        cameraService.onAudioLevelsUpdated = { [weak self] left, right in
            guard let self = self, self.showAudioLevelMeter, !self.isCameraHibernating else { return }
            self.audioLevels = (left, right)
        }

        cameraService.onDualCameraStateChanged = { [weak self] isActive in
            guard let self = self else { return }
            self.isDualCameraActive = isActive
            if isActive && self.isProPhotoModeEnabled {
                self.isProPhotoModeEnabled = false
            }
            self.isCameraReady = true
            self.updateFrameProcessingConfiguration()
            let dualLayer = isActive ? self.cameraService.multiCamPrimaryPreviewLayer : nil
            self.previewContainerView?.syncDualCameraPrimaryLayer(
                dualLayer,
                isDualActive: isActive,
                singleSession: self.cameraService.captureSession
            )
            self.previewContainerView?.updateMetalPreviewState(
                isActive: self.shouldShowLiveFilmPreview,
                isDualCamera: isActive,
                preset: self.selectedFilmPreset,
                intensity: Float(self.filmSimulationIntensity),
                softwareWB: self.activeProSoftwareWB,
                filmTuning: self.livePreviewFilmTuning,
                photographicStyle: self.effectivePhotographicStyle
            )
        }
        cameraService.onRAWCapabilityUpdated = { [weak self] tier, notice in
            guard let self = self else { return }
            self.activeRAWCaptureTier = tier
            if let notice, !notice.isEmpty {
                self.showHUDNotice(notice)
            }
        }

        cameraService.onRAWFallbackToHEIFNotice = { [weak self] notice in
            guard let self = self else { return }
            self.showHUDNotice(notice)
        }

        cameraService.onDirectRAWStatusUpdated = { [weak self] status in
            guard let self = self else { return }
            self.directRAWSessionStatus = status
        }
    }

    public func togglePhotoFormat() {
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut(duration: 0.2)) {
            switch selectedPhotoFormat {
            case .heif, .heic, .jpeg:
                if isFrontCamera {
                    selectedPhotoFormat = .heif
                    showHUDNotice("Camera trước không hỗ trợ RAW DNG — giữ HEIF")
                } else if isDualCameraActive {
                    selectedPhotoFormat = .heif
                    showHUDNotice("Dual Cam không hỗ trợ RAW DNG — giữ HEIF")
                } else {
                    selectedPhotoFormat = .dng
                }
            case .dng:
                selectedPhotoFormat = .heif
            }
        }
    }

    public func selectProPhotoMode() {
        attemptFeature(.proPhoto) {
            if captureMode == .photo && pendingCaptureMode == nil {
                pendingProPhotoAfterModeSwitch = false
                if !isProPhotoModeEnabled {
                    isProPhotoModeEnabled = true
                }
                return
            }
            pendingProPhotoAfterModeSwitch = true
            selectCaptureMode(.photo, keepProPhoto: true)
        }
    }

    public func selectCaptureMode(_ mode: CameraCaptureMode, keepProPhoto: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if !keepProPhoto {
            pendingProPhotoAfterModeSwitch = false
            if isProPhotoModeEnabled {
                isProPhotoModeEnabled = false
            }
        } else if mode.isVideo {
            pendingProPhotoAfterModeSwitch = false
            if isProPhotoModeEnabled {
                isProPhotoModeEnabled = false
            }
        }
        guard mode != captureMode || pendingCaptureMode != nil else {
            completion?(true)
            return
        }
        modeTransitionGeneration &+= 1
        let generation = modeTransitionGeneration
        pendingCaptureMode = mode
        if isShutterPressing || recordingState != .idle || wantsVideoRecording {
            if isModeTransitionInFlight {
                isModeTransitionInFlight = false
            }
            if isModeTransitionVeilVisible {
                modeTransitionVeilTask?.cancel()
                isModeTransitionVeilVisible = false
            }
            if wantsVideoRecording || recordingState != .idle {
                wantsVideoRecording = false
                cameraService.stopRecordingVideo()
            }
            completion?(false)
            return
        }
        let operational = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
        if !operational {
            if isModeTransitionInFlight {
                isModeTransitionInFlight = false
            }
            if isModeTransitionVeilVisible {
                modeTransitionVeilTask?.cancel()
                isModeTransitionVeilVisible = false
            }
            completion?(false)
            return
        }
        if aiSessionState != .idle {
            cancelAISession()
        }
        if isAIComposeV2SessionActive {
            cancelAIComposeV2Session()
        }
        if mode.isVideo {
            clearMainSubjectLock(showToast: false)
        }
        if mode.isVideo && countdownSecondsRemaining > 0 {
            cancelCountdownTimer()
        }
        let crossesPhotoVideoBoundary = (mode.isVideo != captureMode.isVideo)
        isModeTransitionInFlight = true
        if crossesPhotoVideoBoundary {
            modeTransitionVeilTask?.cancel()
            withAnimation(.easeOut(duration: 0.10)) {
                isModeTransitionVeilVisible = true
            }
        }
        cameraService.updateCaptureMode(mode) { [weak self] success in
            Task { @MainActor [weak self] in
                guard let self, self.modeTransitionGeneration == generation else {
                    completion?(false)
                    return
                }
                self.isModeTransitionInFlight = false
                self.pendingCaptureMode = nil
                if success {
                    self.captureMode = mode
                    if abs(self.activeSunExposureBias) > 0.001 {
                        self.activeSunExposureBias = 0.0
                        self.setExposure(0.0)
                    } else {
                        self.activeSunExposureBias = 0.0
                    }
                    if mode == .photo && self.pendingProPhotoAfterModeSwitch {
                        self.pendingProPhotoAfterModeSwitch = false
                        self.isProPhotoModeEnabled = true
                    }
                } else {
                    self.pendingProPhotoAfterModeSwitch = false
                    self.saveErrorMessage = "Không thể chuyển chế độ camera. Vui lòng thử lại."
                }
                if crossesPhotoVideoBoundary {
                    self.modeTransitionVeilTask?.cancel()
                    self.modeTransitionVeilTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 110_000_000)
                        guard let self, !Task.isCancelled, self.modeTransitionGeneration == generation else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            self.isModeTransitionVeilVisible = false
                        }
                    }
                } else if self.isModeTransitionVeilVisible {
                    withAnimation(.easeOut(duration: 0.12)) {
                        self.isModeTransitionVeilVisible = false
                    }
                }
                self.presentPendingMediaPreviewIfPossible()
                completion?(success)
            }
        }
    }

    private func applyPendingCaptureModeIfPossible() {
        guard isCameraReady, !isShutterPressing, recordingState == .idle, !wantsVideoRecording,
              !isModeTransitionInFlight, let mode = pendingCaptureMode else { return }
        selectCaptureMode(mode, keepProPhoto: pendingProPhotoAfterModeSwitch)
    }

    public var canSwitchCamera: Bool {
        isCameraReady && !isCameraHibernating && !isShutterPressing &&
        recordingState == .idle && !wantsVideoRecording &&
        pendingCaptureMode == nil && !isSwitchingCamera
    }

    public func switchCamera(completion: @escaping (Bool) -> Void = { _ in }) {
        guard canSwitchCamera else { completion(false); return }
        if isDualCameraActive {
            swapDualCameraFeeds()
            completion(true)
            return
        }
        isSwitchingCamera = true
        if isPhotoboothModeActive && photoboothLiveBackdrop != .original {
            PhotoboothLiveBackdropEngine.shared.resetTemporalHistory()
        }
        if aiSessionState != .idle {
            cancelAISession()
        }
        if isAIComposeV2SessionActive {
            cancelAIComposeV2Session()
        }
        clearMainSubjectLock(showToast: false)
        cameraService.switchCamera { [weak self] success in
            Task { @MainActor [weak self] in
                guard let self else { completion(false); return }
                self.isSwitchingCamera = false
                if success {
                    self.currentCameraPosition = self.cameraService.currentCameraPosition
                    if self.isHorizonLockEnabled {
                        HorizonLock360Engine.shared.updateConstant360Mode(false)
                    }
                    self.proVideoService.syncHardwareCapabilities()
                    if self.isProPhotoModeEnabled {
                        self.proPhotoService.handleHardwareLensChanged(
                            displayZoom: self.displayZoom,
                            isFront: self.isFrontCamera
                        )
                    }
                    SpatialTrackingEngine.shared.updateCameraFieldOfView(self.cameraService.effectiveVideoFieldOfView)
                    self.haptics.triggerSelectionChange()
                }
                completion(success)
            }
        }
    }

    public func toggleVideoCodec() {
        guard recordingState == .idle, !wantsVideoRecording else { return }
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedVideoCodec = (selectedVideoCodec == .hevc) ? .h264 : .hevc
        }
    }

    public func toggleVideoFormat() {
        guard recordingState == .idle, !wantsVideoRecording else { return }
        haptics.triggerSelectionChange()
        let availableOptions = supportedVideoFormatOptions
        if let idx = availableOptions.firstIndex(of: selectedVideoFormatOption) {
            let nextIdx = (idx + 1) % availableOptions.count
            selectedVideoFormatOption = availableOptions[nextIdx]
        } else {
            selectedVideoFormatOption = availableOptions.first ?? .hd60
        }
    }


    private func setupMotionCallbacks() {
        SpatialTrackingEngine.shared.prepare()
        // Động cơ Tracking Không Gian Chuẩn Xác: Thống nhất một callback duy nhất
        SpatialTrackingEngine.shared.onSpatialTargetUpdated = { [weak self] point, _, quality in
            guard let self = self, !self.isShowingSettings else { return }

            if self.isTargetLocked {
                if self.lockedDevicePose == nil {
                    self.lockedDevicePose = SpatialTrackingEngine.shared.latestPose()
                }
                if self.shouldUnlockHardTarget() {
                    self.unlockHardTargetLock()
                    self.currentTargetPoint = self.resolveUnlockHandoffPoint(target: point)
                } else {
                    self.currentTargetPoint = self.lockedTargetPosition
                }
            } else {
                // Luồng Gyro 100Hz đi thẳng 100% không bị kẹp bước nhảy để tâm dính chặt không gian thực.
                // Nếu vừa mở khóa, áp dụng Smooth Unlock Handoff để chuyển tiếp êm ái từ tâm (0.5, 0.5).
                self.currentTargetPoint = self.resolveUnlockHandoffPoint(target: point)
            }
            // Quality describes evidence, not the colour/lifetime of the guide.
            // A predicted bearing remains visible without pretending it is optical.
            let seeding = quality == .reacquiring && self.latestOpticalPoint == nil &&
                CACurrentMediaTime() - self.targetPinStartedAt < 1.2
            let nextQuality: TrackingQuality = seeding ? .predicting : quality
            if self.trackingQuality != nextQuality {
                self.trackingQuality = nextQuality
            }
            if TrackingPerformanceMonitor.shared.isEnabled {
                let uiLatencyMs = self.latestOpticalFrameTimestamp.isFinite
                    ? max(0, (CACurrentMediaTime() - self.latestOpticalFrameTimestamp) * 1000.0)
                    : nil
                TrackingPerformanceMonitor.shared.recordOverlayUpdate(
                    latencyMs: uiLatencyMs,
                    displayZoom: Double(self.displayZoom)
                )
            }
            // Chỉ đánh giá alignment & countdown khi đang ở phase targetPlaced
            switch self.aiSessionState {
            case .targetPlaced, .alignmentPerfect:
                self.evaluateAlignment(at: self.currentTargetPoint ?? point)
            default: break
            }
        }
    }

    // Nạp thông số chống nhảy đột biến & ngưỡng nhận confidence của ViewModel (theo trackingSensitivity)
    // xuống engine spatial
    private func applyTrackingSensitivityToEngines() {
        SpatialTrackingEngine.shared.maxObservationJump = maxJumpPerFrame
        SpatialTrackingEngine.shared.opticalAcceptThreshold = confidenceAcceptThreshold
    }

    // MARK: - AI Session Control (One-Shot Trigger)

    /// Bắt đầu phiên AI khi người dùng bấm nút AI — chỉ phân tích ĐÚNG 1 LẦN duy nhất
    public func startAISession() {
        CameraLogger.checkpoint(
            "VM.startAISession",
            detail: String(
                format: "tapCount=%d gen=%d state=%@ zoom=%.2fx front=%d livePhoto=%d aiColor=%d cloud=%d hib=%d",
                aiComposeTimes + 1, aiSessionGeneration + 1, String(describing: aiSessionState),
                Double(displayZoom), isFrontCamera ? 1 : 0, isLivePhotoEnabled ? 1 : 0,
                isAIFullColorEnabled ? 1 : 0, useGeminiForAnalysis ? 1 : 0, isCameraHibernating ? 1 : 0
            ),
            category: .ai
        )
        if isCameraHibernating { return }
        if isAIComposeV2BetaEnabled {
            startAIComposeV2Session()
            return
        }
        let isOperational = isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning
        guard isOperational, recordingState == .idle, !wantsVideoRecording, !isShutterPressing, aiSessionState != .capturing else { return }
        if isDualCameraActive {
            exitDualCameraIfNeeded { [weak self] in
                self?.startAISession()
            }
            return
        }
        if captureMode.isVideo {
            selectCaptureMode(.photo) { [weak self] ok in
                guard let self, ok else { return }
                self.startAISession()
            }
            return
        }
        if aiSessionState != .idle && aiSessionState != .done {
            cancelAISessionInternal(restarting: true)
        }
        if aiSessionState == .done {
            if plannedEVBias != 0.0 {
                setExposure(0.0)
                plannedEVBias = 0.0
                plannedLightingScene = "normal"
                plannedLightingDescription = ""
            }
            localAnalysisCancellation?.cancel()
            localAnalysisTask?.cancel()
            localAnalysisTask = nil
            localAnalysisCancellation = nil
            aiFilterRankingTask?.cancel()
            aiFilterRankingTask = nil
        }

        // Giải phóng bộ nhớ ảnh chụp cũ & cache GPU tạm trước mỗi lượt phân tích mới
        // để lần bấm AI thứ 2..N luôn xuất phát trên nền RAM sạch y hệt lần 1.
        if !isShowingPhotoDetail && !pendingPhotoPreview, let photo = latestCapturedPhoto {
            if latestAlbumThumbnail == nil {
                latestAlbumThumbnail = Self.makeTinyAlbumThumbnail(from: photo.processedImage)
            }
            latestCapturedPhoto = nil
        }
        FilmFilterEngine.shared.clearCache()
        UnifiedMetalColorEngine.shared.flushCaches()

        unlockHardTargetLock()
        isPinchingZoom = false
        latestScanResp = nil
        if isWindowedZoomActive { isWindowedZoomActive = false }
        targetPinGeneration &+= 1
        alignmentGate.reset()
        pinZoomPlanTask?.cancel()
        pinZoomPlanTask = nil
        isPreparingPinZoom = false
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        haptics.triggerSelectionChange()
        self.aiComposeTimes += 1
        self.aiSessionGeneration += 1
        let requestGeneration = self.aiSessionGeneration

        // Reset state
        SpatialTrackingEngine.shared.stopTracking()
        visionEngine.stopTrackingObject()
        visionEngine.onFrameCapturedForAI = nil
        visionEngine.onFrameCapturedForAIWithSource = nil
        visionEngine.capturedGeminiFrame = nil
        cloudTrackingSource = nil
        localTrackingSource = nil
        localCompositionChoices = []
        localEvidenceCandidates = []
        postZoomFaceCount = 0
        localAnalysisExpired = false
        localAnalysisFinished = false
        localSuggestionRects = []
        localSelectionMessage = nil
        allowsAutoCaptureForCurrentTarget = true
        lastAutoZoomExecutionTime = .distantPast
        zoomAwaitingVerification = false
        zoomVerified = true
        zoomFallbackAfter = .infinity
        postZoomFaceMinimumTimestamp = -Double.infinity
        isRevealingZoomTarget = false
        isZoomRampPhase = false
        isGeminiAnalyzing = false
        initialTargetPoint = nil
        currentTargetPoint = nil
        trackingQuality = .locked
        isOneShotCaptured = false
        isPerfectAlignment = false
        alignmentDistance = 1.0
        geminiError = nil
        geminiExplanation = ""
        resolvedSessionCompositionRule = nil
        activeModelUsedName = ""
        activeEngineSource = nil
        arTrackingWarning = nil

        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            aiSessionState = .analyzing
        }

        let isOnline = NetworkMonitor.shared.checkConnection().isConnected
        let shouldUseCloud = useGeminiForAnalysis && geminiService.hasAPIKey && isOnline
        let requestedAt = CACurrentMediaTime()

        if shouldUseCloud {
            activeModelUsedName = geminiService.activeModelID
            // Fast-path: nếu bộ đệm camera vừa có khung hình sắc nét trong < 0.18s gần nhất và máy không rung mạnh,
            // gửi thẳng ngay lên Cloud AI (< 30ms) thay vì đợi callback chậm 0.4s-1.1s.
            let instantSnap = self.frameProcessor.latestTrackingFrameSnapshot()
            let instantFresh = instantSnap.map { (requestedAt - $0.1.timestamp) <= 0.18 } ?? false
            if instantFresh, let (snapBuffer, snapContext) = instantSnap {
                let snapPose = SpatialTrackingEngine.shared.pose(at: snapContext.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose()
                    ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                self.isOneShotCaptured = true
                self.visionEngine.captureNextFrameForGemini = false
                self.visionEngine.onFrameCapturedForAIWithSource = nil
                let nearbyDetection = self.latestSubjectDetectionResult
                self.cloudTrackingSource = AITrackingSource(
                    buffer: snapBuffer,
                    frame: snapContext,
                    pose: snapPose,
                    subjectRect: nearbyDetection?.dominantSubjectRect,
                    faceRects: nearbyDetection?.faceRectangles ?? []
                )
                self.localTrackingSource = nil
                struct SendablePixelBufferBox: @unchecked Sendable {
                    let buffer: CVPixelBuffer
                }
                let bufferBox = SendablePixelBufferBox(buffer: snapBuffer)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let ci = CIImage(cvPixelBuffer: bufferBox.buffer)
                    let cg = Self.windowedSharpnessCIContext.createCGImage(ci, from: ci.extent.integral)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.aiSessionGeneration == requestGeneration,
                              self.aiSessionState == .analyzing else { return }
                        if let cg {
                            self.callGeminiAnalysis(frame: cg)
                        } else {
                            self.isOneShotCaptured = false
                            self.requestFreshAIFrame(generation: requestGeneration, requestedAt: requestedAt) { [weak self] frame, buffer, context, pose in
                                guard let self else { return }
                                self.cloudTrackingSource = AITrackingSource(buffer: buffer, frame: context, pose: pose,
                                    subjectRect: self.latestSubjectDetectionResult?.dominantSubjectRect,
                                    faceRects: self.latestSubjectDetectionResult?.faceRectangles ?? [])
                                self.localTrackingSource = nil
                                self.callGeminiAnalysis(frame: frame)
                            }
                        }
                    }
                }
            } else {
                // Keep the exact camera frame and CoreMotion pose used by Gemini.
                requestFreshAIFrame(generation: requestGeneration, requestedAt: requestedAt) { [weak self] frame, buffer, context, pose in
                    guard let self else { return }
                    let nearbyDetection = self.latestSubjectDetectionResult
                    self.cloudTrackingSource = AITrackingSource(buffer: buffer, frame: context, pose: pose,
                        subjectRect: nearbyDetection?.dominantSubjectRect,
                        faceRects: nearbyDetection?.faceRectangles ?? [])
                    self.localTrackingSource = nil
                    self.callGeminiAnalysis(frame: frame)
                }
            }

            // Fast 0.45s frame-delivery watchdog for Cloud AI: if VisionFramingEngine missed or throttled the callback,
            // grab the latest camera pixelBuffer snapshot immediately so Cloud AI starts without waiting.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.aiSessionGeneration == requestGeneration,
                      self.aiSessionState == .analyzing, !self.isOneShotCaptured,
                      !self.isGeminiAnalyzing else { return }
                let snap = self.frameProcessor.latestTrackingFrameSnapshot()
                guard let buffer = snap?.0 ?? self.cameraService.currentMultiCamPixelBuffer() ?? self.latestCameraPixelBuffer() else { return }
                let ci = CIImage(cvPixelBuffer: buffer)
                guard let cg = Self.windowedSharpnessCIContext.createCGImage(ci, from: ci.extent.integral) else { return }
                let now = CACurrentMediaTime()
                let fallbackFrame = snap?.1 ?? TrackingFrameContext(
                    timestamp: now,
                    calibration: TrackingCalibration.fallback(fovLongDegrees: CompositionTuning.defaultCameraFOVWide, zoom: Double(self.displayZoom), aspect: 9.0/16.0),
                    imageSize: CGSize(width: CGFloat(CVPixelBufferGetWidth(buffer)),
                                      height: CGFloat(CVPixelBufferGetHeight(buffer))),
                    displayZoom: Double(self.displayZoom)
                )
                let fallbackPose = SpatialTrackingEngine.shared.pose(at: fallbackFrame.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose()
                    ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                self.isOneShotCaptured = true
                self.visionEngine.captureNextFrameForGemini = false
                self.visionEngine.onFrameCapturedForAIWithSource = nil
                let nearbyDetection = self.latestSubjectDetectionResult
                self.cloudTrackingSource = AITrackingSource(
                    buffer: buffer,
                    frame: fallbackFrame,
                    pose: fallbackPose,
                    subjectRect: nearbyDetection?.dominantSubjectRect,
                    faceRects: nearbyDetection?.faceRectangles ?? []
                )
                self.localTrackingSource = nil
                self.callGeminiAnalysis(frame: cg)
            }

            // If no camera frame arrives, use the local analysis instead of
            // leaving the session in .analyzing indefinitely.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                guard let self = self else { return }
                if self.aiSessionGeneration == requestGeneration && self.aiSessionState == .analyzing && !self.isOneShotCaptured {
                    self.isOneShotCaptured = true
                    self.localSelectionMessage = "Camera chưa gửi ảnh AI. Chạm vùng muốn chụp hoặc chụp tay."
                }
            }
            // A captured frame can still be followed by a stalled cloud call.
            let cloudDeadline = geminiService.cloudAnalysisDeadline
            DispatchQueue.main.asyncAfter(deadline: .now() + cloudDeadline) { [weak self] in
                guard let self, self.aiSessionGeneration == requestGeneration,
                      self.aiSessionState == .analyzing, self.isGeminiAnalyzing else { return }
                self.isGeminiAnalyzing = false
                self.geminiError = "Cloud AI phản hồi chậm (quá \(Int(cloudDeadline))s), đã tự động chuyển sang AI trên máy"
                self.analyzeCloudCaptureLocally()
            }
        } else {
            if !isOnline {
                self.localSelectionMessage = "Ngoai tuyen (khong co mang/4G) - Su dung AI tren may"
            }
            // Fast zero-contention path cho Local AI: nếu frameProcessor đã có sẵn khung hình mới & ống kính ổn định,
            // lấy trực tiếp pixelBuffer (không đánh thức VisionFramingEngine render CGImage dư thừa và chạy detect() song song!).
            let directSnapshot = frameProcessor.latestTrackingFrameSnapshot()
            let directFresh = directSnapshot.map { requestedAt - $0.1.timestamp <= 0.28 } ?? false
            if let snap = directSnapshot, directFresh,
               manualZoomRequestID == nil, !isPinchingZoom, cameraService.isFocusSettled {
                let pose = SpatialTrackingEngine.shared.pose(at: snap.1.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose()
                    ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                self.isOneShotCaptured = true
                self.visionEngine.captureNextFrameForGemini = false
                self.visionEngine.onFrameCapturedForAIWithSource = nil
                let source = AITrackingSource(buffer: snap.0, frame: snap.1, pose: pose,
                                              subjectRect: nil, faceRects: [])
                self.beginLocalCompositionAnalysis(source: source)
            } else {
                requestFreshAIFrame(generation: requestGeneration, requestedAt: requestedAt) { [weak self] _, buffer, context, pose in
                    let source = AITrackingSource(buffer: buffer, frame: context, pose: pose,
                                                  subjectRect: nil, faceRects: [])
                    self?.beginLocalCompositionAnalysis(source: source)
                }
                // Fast 1.5s frame-delivery watchdog: if VisionFramingEngine missed or throttled the callback,
                // immediately grab the latest camera frame snapshot instead of hanging until timeout.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, self.aiSessionGeneration == requestGeneration,
                          self.aiSessionState == .analyzing, !self.isOneShotCaptured,
                          !self.localAnalysisFinished else { return }
                    let snap = self.frameProcessor.latestTrackingFrameSnapshot()
                    let fallbackBuffer = snap?.0 ?? self.cameraService.currentMultiCamPixelBuffer() ?? self.latestCameraPixelBuffer()
                    guard let buffer = fallbackBuffer else { return }
                    let now = CACurrentMediaTime()
                    let fallbackFrame = snap?.1 ?? TrackingFrameContext(
                        timestamp: now,
                        calibration: TrackingCalibration.fallback(fovLongDegrees: CompositionTuning.defaultCameraFOVWide, zoom: Double(self.displayZoom), aspect: 9.0/16.0),
                        imageSize: CGSize(width: CGFloat(CVPixelBufferGetWidth(buffer)),
                                          height: CGFloat(CVPixelBufferGetHeight(buffer))),
                        displayZoom: Double(self.displayZoom)
                    )
                    let fallbackPose = SpatialTrackingEngine.shared.pose(at: fallbackFrame.timestamp)
                        ?? SpatialTrackingEngine.shared.latestPose()
                        ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                    self.isOneShotCaptured = true
                    self.visionEngine.captureNextFrameForGemini = false
                    self.visionEngine.onFrameCapturedForAIWithSource = nil
                    let source = AITrackingSource(buffer: buffer, frame: fallbackFrame, pose: fallbackPose,
                                                  subjectRect: nil, faceRects: [])
                    self.beginLocalCompositionAnalysis(source: source)
                }
                // Register the callback before admitting the capture frame.
                visionEngine.captureNextFrameForGemini = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 18) { [weak self] in
                guard let self, self.aiSessionGeneration == requestGeneration,
                      self.aiSessionState == .analyzing,
                      !self.localAnalysisFinished else { return }
                self.localAnalysisExpired = true
                self.localAnalysisCancellation?.cancel()
                self.localAnalysisTask?.cancel()
                self.localTrackingSource = nil
                self.localCompositionChoices = []
                self.localSuggestionRects = []
                self.localSelectionMessage = "AI quá thời gian. Chạm vùng muốn chụp hoặc chụp tay."
            }
        }
        if shouldUseCloud {
            // Register the callback before admitting the capture frame.
            visionEngine.captureNextFrameForGemini = true
        }
    }

    public func cancelAISession() {
        if isAIComposeV2SessionActive {
            cancelAIComposeV2Session()
            return
        }
        cancelAISessionInternal(restarting: false)
    }

    private func cancelAISessionInternal(restarting: Bool) {
        CameraLogger.checkpoint(
            "VM.cancelAISession",
            detail: "restarting=\(restarting ? 1 : 0) gen=\(aiSessionGeneration) state=\(String(describing: aiSessionState))",
            category: .ai
        )
        CameraLogger.setHighFrequencyTelemetry(false)
        if plannedEVBias != 0.0 {
            setExposure(0.0)
            plannedEVBias = 0.0
            plannedLightingScene = "normal"
            plannedLightingDescription = ""
        }
        unlockHardTargetLock()
        targetPinGeneration &+= 1
        alignmentGate.reset()
        pinZoomPlanTask?.cancel()
        pinZoomPlanTask = nil
        isPreparingPinZoom = false
        self.aiSessionGeneration += 1
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        zoomAwaitingVerification = false
        zoomFallbackAfter = .infinity
        isRevealingZoomTarget = false
        isZoomRampPhase = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        let hadActiveLocalWork = localAnalysisTask != nil || localAnalysisCancellation != nil
        localAnalysisCancellation?.cancel()
        localAnalysisTask?.cancel()
        localAnalysisTask = nil
        localAnalysisCancellation = nil
        aiFilterRankingTask?.cancel()
        aiFilterRankingTask = nil
        CameraFramingDirector.resetTemporalState()
        zoomDebugSnapshot = nil
        if hadActiveLocalWork && !restarting {
            NeuralSubjectIntelligenceEngine.shared.scheduleTrimCachesUnderPressure()
        }
        visionEngine.stopTrackingObject()
        if !restarting {
            visionEngine.clearHeldBuffers()
        }
        SpatialTrackingEngine.shared.stopTracking()
        if !restarting {
            haptics.triggerSelectionChange()
        }
        visionEngine.captureNextFrameForGemini = false
        visionEngine.onFrameCapturedForAI = nil
        visionEngine.onFrameCapturedForAIWithSource = nil
        cloudTrackingSource = nil
        localTrackingSource = nil
        localAnalysisFinished = false
        localEvidenceCandidates = []
        localCompositionChoices = []
        localSuggestionRects = []
        localSelectionMessage = nil
        resolvedSessionCompositionRule = nil
        isGeminiAnalyzing = false
        trackingQuality = .locked

        if isColorAppliedByAI {
            isColorAppliedByAI = false
            isFilmSimulationActive = false
            selectedFilmPreset = .standard
            currentAIColorParams = nil
            geminiColorRecipe = nil
        }

        let applyReset = {
            self.aiSessionState = .idle
            self.initialTargetPoint = nil
            self.currentTargetPoint = nil
            self.isOneShotCaptured = false
            self.isPerfectAlignment = false
            self.alignmentDistance = 1.0
            self.detectedSubjectRects = []
            self.detectedFaceRects = []
            self.liveDetectedEntities = []
            self.activeEngineSource = nil
            self.arTrackingWarning = nil
        }
        if restarting {
            applyReset()
        } else {
            withAnimation(.easeInOut(duration: 0.3), applyReset)
        }
        liveEntitySmoother.reset()
    }

    /// Called when the camera overlay disappears or the app resigns active.
    /// A resumed CoreMotion reference frame must not inherit the old world ray.
    public func suspendSpatialTracking() {
        CameraLogger.checkpoint(
            "VM.suspendSpatialTracking",
            detail: "gen=\(aiSessionGeneration) state=\(String(describing: aiSessionState)) hib=\(isCameraHibernating ? 1 : 0)",
            category: .tracking
        )
        CameraLogger.setHighFrequencyTelemetry(false)
        unlockHardTargetLock()
        isPinchingZoom = false
        pendingManualZoomTarget = nil
        manualZoomRequestID = nil
        targetPinGeneration &+= 1
        alignmentGate.reset()
        pinZoomPlanTask?.cancel()
        pinZoomPlanTask = nil
        isPreparingPinZoom = false
        aiSessionGeneration += 1
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        zoomAwaitingVerification = false
        zoomFallbackAfter = .infinity
        isRevealingZoomTarget = false
        isZoomRampPhase = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        let hadActiveLocalWork = localAnalysisTask != nil || localAnalysisCancellation != nil
        localAnalysisCancellation?.cancel()
        localAnalysisTask?.cancel()
        localAnalysisTask = nil
        localAnalysisCancellation = nil
        aiFilterRankingTask?.cancel()
        aiFilterRankingTask = nil
        CameraFramingDirector.resetTemporalState()
        zoomDebugSnapshot = nil
        // Always release held specialist models & Vision buffers on suspend regardless of hadActiveLocalWork
        _ = hadActiveLocalWork
        NeuralSubjectIntelligenceEngine.shared.scheduleReleaseAllModelCaches()
        YOLODetectionEngine.shared.releaseTransientCaches()
        visionEngine.stopTrackingObject()
        visionEngine.clearHeldBuffers()
        visionEngine.captureNextFrameForGemini = false
        visionEngine.onFrameCapturedForAI = nil
        visionEngine.onFrameCapturedForAIWithSource = nil
        cloudTrackingSource = nil
        localTrackingSource = nil
        localAnalysisFinished = false
        isOneShotCaptured = false
        isGeminiAnalyzing = false
        SpatialTrackingEngine.shared.suspend()
        initialTargetPoint = nil
        currentTargetPoint = nil
        isPerfectAlignment = false
        isMagneticSnapped = false
        liveEntitySmoother.reset()
        liveDetectedEntities = []
        if aiSessionState != .capturing { aiSessionState = .idle }
    }

    // MARK: - Vision & Gemini One-Shot Handling

    private func handleVisionDetection(_ detection: SubjectDetectionResult) {
        self.latestSubjectDetectionResult = detection

        if showDetectionBoxes {
            let smoothed = liveEntitySmoother.update(with: detection.detectedEntities)
            self.liveDetectedEntities = smoothed
            self.detectedFaceRects = smoothed.filter { $0.category == .face }.map { $0.rect }
            self.detectedSubjectRects = smoothed.map { $0.rect }
        } else {
            if !self.liveDetectedEntities.isEmpty {
                self.liveDetectedEntities = []
            }
            if self.detectedFaceRects != detection.faceRectangles {
                self.detectedFaceRects = detection.faceRectangles
            }
            let nextSubjects: [CGRect] = detection.dominantSubjectRect.map { [$0] } ?? []
            if self.detectedSubjectRects != nextSubjects {
                self.detectedSubjectRects = nextSubjects
            }
        }

        switch aiSessionState {
        case .idle, .done:
            // Khi o che do idle: chi cap nhat khi canh thuc su thay doi (tranh SwiftUI re-diff khong can thiet)
            if self.detectedScene != detection.detectedScene {
                self.detectedScene = detection.detectedScene
            }
            return

        case .capturing:
            return

        case .targetPlaced, .alignmentPerfect:
            // Chuoi Vision bam vat the van chay rieng va hieu chinh huong the gioi qua onTargetMeasurement
            return

        case .analyzing:
            // Giai doan phan tich 1 lan (One-shot)
            handleAnalyzingPhase(detection)
        }
    }

    private func handleAnalyzingPhase(_ detection: SubjectDetectionResult) {
        guard !isOneShotCaptured else { return }

        self.detectedScene = detection.detectedScene
        self.detectedFaceRects = detection.faceRectangles
        if let dominant = detection.dominantSubjectRect {
            self.detectedSubjectRects = [dominant]
        }

        // 1. Cloud capture is delivered with its exact buffer and frame context
        // through onFrameCapturedForAIWithSource; do not launch from the legacy
        // image-only cache, which could lose the capture pose.
        if useGeminiForAnalysis && geminiService.hasAPIKey {
            return
        }

        // A detached one-shot image is analyzed separately; live detections
        // are only lightweight preview evidence and cannot select a target.
    }

    // MARK: - Gemini Analysis (One-shot)

    private func normalizedSubjectRect(_ rect: CGRect?) -> CGRect? {
        guard let rect, rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite,
              rect.width > 0, rect.height > 0,
              rect.minX >= 0, rect.minY >= 0,
              rect.maxX <= 1, rect.maxY <= 1 else { return nil }
        return rect
    }

    private func callGeminiAnalysis(frame: CGImage) {
        guard !isGeminiAnalyzing else { return }
        isGeminiAnalyzing = true
        let requestGeneration = self.aiSessionGeneration

        // Không truyền tọa độ/box dự đoán cục bộ vào prompt Cloud AI để AI nhìn ảnh gốc sạch và phát huy tối đa sức mạnh nhận diện
        geminiService.analyzeForComposition(
            image: frame,
            preferredRule: self.activeCompositionRule,
            includeColorGrading: self.isAIFullColorEnabled
        ) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard self.aiSessionGeneration == requestGeneration, self.aiSessionState == .analyzing else {
                    CameraLogger.info("Bỏ qua phản hồi Gemini trễ (phiên đã đổi/kết thúc)", category: .ai)
                    return
                }
                guard self.isGeminiAnalyzing else { return }
                self.isGeminiAnalyzing = false
                switch result {
                case .success(let response):
                    self.handleGeminiResponse(response)
                case .failure(let error):
                    CameraLogger.warning("CameraViewModel: Phân tích Cloud AI thất bại (\(error.localizedDescription)), tự động chuyển sang AI trên máy", category: .ai)
                    self.geminiError = error.localizedDescription
                    self.analyzeCloudCaptureLocally()
                }
            }
        }
    }

    private func handleGeminiResponse(_ response: GeminiFramingResponse) {
        let rawX = response.targetX.isFinite ? response.targetX : 0.5
        let rawY = response.targetY.isFinite ? response.targetY : 0.5
        let rawSubjX = response.subjectX.isFinite ? response.subjectX : rawX
        let rawSubjY = response.subjectY.isFinite ? response.subjectY : rawY
        let rawCompX = response.compositionAnchorX.isFinite ? response.compositionAnchorX : rawSubjX
        let rawCompY = response.compositionAnchorY.isFinite ? response.compositionAnchorY : rawSubjY
        let rawZoom = (response.suggestedZoom.isFinite && response.suggestedZoom >= 0.5) ? response.suggestedZoom : 1.0

        // 100% do Cloud AI quyết định chủ thể, bố cục và mức zoom 1x-5x (ưu tiên chính hero_box_2d do Cloud AI nhìn thấy)
        let solved = GeminiService.computeOptimalFramingGeometry(
            rawSubjectPoint: CGPoint(x: rawSubjX, y: rawSubjY),
            rawCompositionPoint: CGPoint(x: rawCompX, y: rawCompY),
            rawTargetPoint: CGPoint(x: rawX, y: rawY),
            rawZoom: rawZoom,
            shotScale: response.shotScale,
            compositionRule: response.compositionRule,
            sensorSubjectRect: normalizedSubjectRect(cloudTrackingSource?.subjectRect),
            sensorFaceRects: cloudTrackingSource?.faceRects ?? [],
            aiEstimatedSize: response.estimatedSubjectSize,
            aiSubjectBox: response.subjectBox
        )

        let subjectAnchor = solved.subjectAnchor
        let aimPoint = solved.cameraAimPoint
        let maxComposeZoom = min(CGFloat(5.0), max(1.0, maxAvailableDisplayZoom))
        let optimalZoom = min(maxComposeZoom, max(1.0, solved.optimalZoom))

        self.geminiColorRecipe = response.colorRecipe
        self.geminiExplanation = response.explanation
        self.detectedScene = response.sceneType
        self.postZoomFaceCount = 0
        let resolvedCloudRule: CompositionRule = {
            if response.compositionRule != .dynamicAI {
                return response.compositionRule
            }
            return self.activeCompositionRule == .dynamicAI ? .goldenRatio : self.activeCompositionRule
        }()
        self.resolvedSessionCompositionRule = resolvedCloudRule
        self.activeModelUsedName = response.modelUsed
        self.activeEngineSource = .geminiCloud(model: response.modelUsed)
        self.geminiLatencyMs = response.latencyMs
        self.aiSuggestedZoom = optimalZoom
        self.pendingSuggestedZoom = optimalZoom
        self.hasExecutedAutoZoomForSession = false

        self.aiRecommendedPreset = response.recommendedPreset
        self.aiPresetMatchReason = response.presetExplanation

        let scan = response.toScanResp(isPlan2: false)
        self.latestScanResp = scan

        // AI Cloud chỉ áp màu/preset khi người dùng chủ động bật "Tự động cân chỉnh màu AI"; mặc định giữ nguyên màu tự nhiên của máy
        if self.isAIFullColorEnabled {
            self.selectedFilmPreset = response.recommendedPreset
            self.currentAIColorParams = response.colorRecipe.asAIColorParameters
            self.isFilmSimulationActive = (response.recommendedPreset != .standard)
            self.isColorAppliedByAI = true
        } else {
            self.currentAIColorParams = nil
            self.geminiColorRecipe = nil
        }

        // Ưu tiên tuyệt đối bounding box 2D chính xác do Cloud AI trả về (hero_box_2d / subject_box_2d)
        let effectiveRect: CGRect
        if let aiBox = response.subjectBox, aiBox.width > 0.02, aiBox.height > 0.02 {
            let w = max(0.06, min(0.94, aiBox.width))
            let h = max(0.06, min(0.94, aiBox.height))
            effectiveRect = CGRect(
                x: max(0.01, min(0.99 - w, aiBox.minX)),
                y: max(0.01, min(0.99 - h, aiBox.minY)),
                width: w,
                height: h
            )
        } else if let aiSize = response.estimatedSubjectSize, aiSize.width > 0.02, aiSize.height > 0.02 {
            let w = max(0.06, min(0.92, aiSize.width))
            let h = max(0.06, min(0.92, aiSize.height))
            effectiveRect = CGRect(
                x: max(0.01, min(0.99 - w, subjectAnchor.x - w * 0.5)),
                y: max(0.01, min(0.99 - h, subjectAnchor.y - h * 0.38)),
                width: w,
                height: h
            )
        } else if let sensorRect = normalizedSubjectRect(cloudTrackingSource?.subjectRect) {
            effectiveRect = sensorRect
        } else {
            effectiveRect = CGRect(
                x: max(0.02, subjectAnchor.x - 0.12),
                y: max(0.02, subjectAnchor.y - 0.16),
                width: 0.24,
                height: 0.32
            )
        }

        let center = CGPoint(x: 0.5, y: 0.5)
        let dx = aimPoint.x - center.x
        let dy = aimPoint.y - center.y
        let dist = hypot(dx, dy)
        let angle = atan2(dy, dx) * 180.0 / .pi
        let isAligned = dist <= 0.045
        let alignmentScore = max(0.0, min(1.0, 1.0 - Double(dist / 0.5)))
        let cloudEV = response.recommendedEVBias ?? response.colorRecipe.exposureBias
        let lScene = response.lightingScene ?? (cloudEV > 0.3 ? "backlit" : (cloudEV < -0.3 ? "night" : "normal"))
        let lRationale = "Cloud AI (\(response.modelUsed)): \(response.explanation)"

        let directFraming = FramingTargetResult(
            targetPoint: aimPoint,
            currentCenter: center,
            offsetVector: CGVector(dx: dx, dy: dy),
            distance: dist,
            angleDegrees: angle,
            alignmentScore: alignmentScore,
            isAligned: isAligned,
            recommendedZoomFactor: optimalZoom,
            optimalRule: resolvedCloudRule,
            guideDescription: response.explanation,
            recommendedEVBias: cloudEV,
            lightingScene: lScene,
            lightingRationale: lRationale
        )
        self.framingResult = directFraming
        self.plannedEVBias = cloudEV
        self.plannedLightingScene = lScene
        self.plannedLightingDescription = lRationale

        var liveAim = aimPoint
        var guideWorldRay: simd_double3? = nil
        if let source = cloudTrackingSource {
            let worldRay = source.pose.act(source.frame.calibration.deviceRay(at: aimPoint))
            guideWorldRay = worldRay
            if let currentFrame = frameProcessor.latestTrackingFrameSnapshot()?.1,
               let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose() {
                let proj = currentFrame.calibration.project(deviceRay: currentPose.inverse.act(worldRay))
                if proj.isInFront, proj.point.x.isFinite, proj.point.y.isFinite {
                    liveAim = CGPoint(
                        x: max(0.005, min(0.995, proj.point.x)),
                        y: max(0.005, min(0.995, proj.point.y))
                    )
                }
            }
        }
        if !liveAim.x.isFinite || !liveAim.y.isFinite {
            liveAim = CGPoint(x: 0.5, y: 0.5)
        } else {
            liveAim = CGPoint(
                x: max(0.005, min(0.995, liveAim.x)),
                y: max(0.005, min(0.995, liveAim.y))
            )
        }

        pinTargetAndStartMotion(
            at: liveAim,
            subjectRect: effectiveRect,
            source: cloudTrackingSource,
            trackedPoint: subjectAnchor,
            pinnedGuideRay: guideWorldRay
        )

        // KHÔNG zoom trước khi người dùng căn chỉnh.
        // Mục tiêu zoom gợi ý đã lưu trong pendingSuggestedZoom và hasExecutedAutoZoomForSession = false.
        // Khi người dùng di chuyển máy đưa tâm khớp với mục tiêu (Hard Lock), lockHardTarget() sẽ tự động
        // kích hoạt triggerZoomRevealAnimation tạo hiệu ứng zoom mở sổ quang học đẹp mắt và chính xác như Local AI.
        applyPlannedEVBiasIfNeeded()

        cloudTrackingSource = nil
        localTrackingSource = nil
    }

    // MARK: - Local Neural Engine Analysis (One-shot)

    private func analyzeCloudCaptureLocally() {
        guard let source = cloudTrackingSource else {
            localSelectionMessage = "Không có ảnh nguồn để phân tích. Chạm vùng muốn chụp hoặc chụp tay."
            return
        }
        cloudTrackingSource = nil
        beginLocalCompositionAnalysis(source: source)
        let generation = aiSessionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 16) { [weak self] in
            guard let self, self.aiSessionGeneration == generation,
                  self.aiSessionState == .analyzing,
                  !self.localAnalysisFinished else { return }
            self.localAnalysisExpired = true
            self.localAnalysisCancellation?.cancel()
            self.localAnalysisTask?.cancel()
            self.localTrackingSource = nil
            self.localSelectionMessage = "AI trên máy quá thời gian. Chạm vùng muốn chụp hoặc chụp tay."
        }
    }

    // MARK: - State for Hybrid Optical + Spatial Tracking
    private var initialPhysicalSubjectCenter: CGPoint? = nil
    private var shouldCheckTextureOnNextFrame: Bool = false

    // MARK: - Low Texture Analysis (Bầu trời, Tường phẳng)
    private var isCurrentlyLowTexture: Bool = false

    private func applyTextureVarianceHysteresis(variance: Double) {
        // Hysteresis 2 ngưỡng: Bật Low-Texture khi < 20.0, Tắt khi > 30.0
        if variance < 20.0 {
            isCurrentlyLowTexture = true
        } else if variance > 30.0 {
            isCurrentlyLowTexture = false
        }
        // Nếu nằm giữa 20.0 và 30.0: giữ nguyên trạng thái trước đó
        SpatialTrackingEngine.shared.setLowTextureFlag(isCurrentlyLowTexture)
        visionEngine.isLowTextureAnchor = isCurrentlyLowTexture
        CameraLogger.info("Texture Variance: \(String(format: "%.2f", variance)) -> LowTexture (Ưu tiên Gyro): \(isCurrentlyLowTexture ? "BẬT" : "TẮT")", category: .tracking)
    }

    private func computeTextureVariance(pixelBuffer: CVPixelBuffer, normalizedRect: CGRect) -> Double {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return 1000 }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let planar = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                     format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard planar || format == kCVPixelFormatType_32BGRA else { return 1000 }
        let address = planar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) : CVPixelBufferGetBaseAddress(pixelBuffer)
        guard let baseAddress = address else { return 1000 }
        let width = planar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : CVPixelBufferGetWidth(pixelBuffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        let regionX = max(0, Int(normalizedRect.origin.x * CGFloat(width)))
        let regionY = max(0, Int(normalizedRect.origin.y * CGFloat(height)))
        let regionW = max(20, Int(normalizedRect.width * CGFloat(width)))
        let regionH = max(20, Int(normalizedRect.height * CGFloat(height)))

        var count = 0
        var sum = 0.0
        var sumSq = 0.0
        var y = regionY
        let maxY = min(regionY + regionH, height)
        let maxX = min(regionX + regionW, width)
        while y < maxY {
            var x = regionX
            let rowOffset = y * bytesPerRow
            while x < maxX {
                let offset = rowOffset + x * (planar ? 1 : 4)
                if planar {
                    let rawValue = Double(buffer[offset])
                    let luma = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ?
                        max(0, min(255, (rawValue - 16) * 255 / 219)) : rawValue
                    sum += luma
                    sumSq += luma * luma
                    count += 1
                } else if offset + 2 < bytesPerRow * height {
                    let b = Double(buffer[offset])
                    let g = Double(buffer[offset + 1])
                    let r = Double(buffer[offset + 2])
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    sum += luma
                    sumSq += luma * luma
                    count += 1
                }
                x += 4
            }
            y += 4
        }

        guard count > 8 else { return 1000 }
        let n = Double(count)
        let mean = sum / n
        return max(0.0, (sumSq / n) - mean * mean)
    }

    // MARK: - Pin Target & Start Tracking (Hybrid Optical Flow + 60Hz Gyroscope Spatial Fusion)

    public func pinTargetAndStartMotion(at target: CGPoint, subjectRect: CGRect? = nil) {
        localCompositionAim = nil
        localCompositionAimPoint = nil
        allowsAutoCaptureForCurrentTarget = true
        pinTargetAndStartMotion(at: target, subjectRect: subjectRect, source: nil)
    }

    /// Tinh chinh tam target khi da ghim (Target Placed) ma khong tao target moi
    public func adjustTargetPoint(to newPoint: CGPoint) {
        guard case .targetPlaced = aiSessionState else { return }
        let clamped = CGPoint(x: max(0.05, min(0.95, newPoint.x)),
                              y: max(0.05, min(0.95, newPoint.y)))
        pinTargetAndStartMotion(at: clamped)
    }

    private func requestFreshAIFrame(generation: Int, requestedAt: TimeInterval,
        completion: @escaping (CGImage, CVPixelBuffer, TrackingFrameContext, simd_quatd) -> Void) {
        visionEngine.captureNextFrameForGemini = true
        visionEngine.onFrameCapturedForAIWithSource = { [weak self] image, buffer, frame in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.aiSessionGeneration == generation,
                      self.aiSessionState == .analyzing, !self.isOneShotCaptured else { return }
                self.visionEngine.capturedGeminiFrame = nil
                let now = CACurrentMediaTime()
                let effectiveBuffer = buffer ?? self.cameraService.currentMultiCamPixelBuffer() ?? self.latestCameraPixelBuffer()
                let effectiveFrame = frame ?? TrackingFrameContext(
                    timestamp: now,
                    calibration: TrackingCalibration.fallback(fovLongDegrees: CompositionTuning.defaultCameraFOVWide, zoom: Double(self.displayZoom), aspect: 9.0/16.0),
                    imageSize: CGSize(width: effectiveBuffer.map { CGFloat(CVPixelBufferGetWidth($0)) } ?? 1080,
                                      height: effectiveBuffer.map { CGFloat(CVPixelBufferGetHeight($0)) } ?? 1920),
                    displayZoom: Double(self.displayZoom)
                )
                let frameTimestamp = effectiveFrame.timestamp
                let isFresh = frameTimestamp >= (requestedAt - 0.25) || (now - requestedAt >= 0.8)
                let recentAngularSpeed: Double = {
                    guard let prevPose = SpatialTrackingEngine.shared.pose(at: frameTimestamp - 0.05),
                          let currPose = SpatialTrackingEngine.shared.pose(at: frameTimestamp) ?? SpatialTrackingEngine.shared.latestPose() else {
                        return 0.0
                    }
                    let deltaQ = prevPose.inverse * currPose
                    let halfAngle = atan2(simd_length(deltaQ.imag), abs(deltaQ.real))
                    return (2.0 * halfAngle) / 0.05
                }()
                let maxStableAngularSpeed = 0.36
                let isStabilizedOrTimedOut = (now - requestedAt >= 0.34) ||
                    (recentAngularSpeed <= maxStableAngularSpeed && self.cameraService.isFocusSettled)
                guard self.manualZoomRequestID == nil, !self.isPinchingZoom, isFresh, isStabilizedOrTimedOut else {
                    if now - requestedAt < 5 {
                        self.requestFreshAIFrame(generation: generation, requestedAt: requestedAt, completion: completion)
                        self.visionEngine.captureNextFrameForGemini = true
                    } else {
                        self.localAnalysisFinished = true
                        self.localSelectionMessage = "Chưa lấy được ảnh mới. Bấm AI để thử lại."
                    }
                    return
                }
                let effectivePose = SpatialTrackingEngine.shared.pose(at: frameTimestamp)
                    ?? SpatialTrackingEngine.shared.latestPose()
                    ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                guard let finalBuffer = effectiveBuffer else {
                    self.localAnalysisFinished = true
                    self.localSelectionMessage = "Không lấy được khung hình camera. Bấm AI để thử lại."
                    return
                }
                self.isOneShotCaptured = true
                completion(image, finalBuffer, effectiveFrame, effectivePose)
            }
        }
    }

    /// Fast (<1.5ms) standalone copy of a camera `CVPixelBuffer` so `AVCaptureVideoDataOutput`'s
    /// tiny buffer pool gets its frame back immediately instead of stalling live preview/capture.
    nonisolated private static func clonePixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let format = CVPixelBufferGetPixelFormatType(source)
        guard width > 0, height > 0 else { return nil }
        var copy: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs, &copy) == kCVReturnSuccess,
              let dst = copy else { return nil }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(dst, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }

        let planeCount = CVPixelBufferGetPlaneCount(source)
        if planeCount > 0 {
            for plane in 0..<planeCount {
                guard let srcBase = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                      let dstBase = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { return nil }
                let srcBpr = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                let dstBpr = CVPixelBufferGetBytesPerRowOfPlane(dst, plane)
                let planeH = CVPixelBufferGetHeightOfPlane(source, plane)
                let copyBytes = min(srcBpr, dstBpr)
                for row in 0..<planeH {
                    memcpy(dstBase.advanced(by: row * dstBpr), srcBase.advanced(by: row * srcBpr), copyBytes)
                }
            }
        } else {
            guard let srcBase = CVPixelBufferGetBaseAddress(source),
                  let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }
            let srcBpr = CVPixelBufferGetBytesPerRow(source)
            let dstBpr = CVPixelBufferGetBytesPerRow(dst)
            let copyBytes = min(srcBpr, dstBpr)
            for row in 0..<height {
                memcpy(dstBase.advanced(by: row * dstBpr), srcBase.advanced(by: row * srcBpr), copyBytes)
            }
        }
        return dst
    }

    private func beginLocalCompositionAnalysis(source: AITrackingSource) {
        CameraLogger.setHighFrequencyTelemetry(true)
        let beginSpan = CameraLogger.beginTrace(
            "VM.beginLocalAnalysis",
            detail: String(
                format: "gen=%d tap=%d buf=%dx%d fmt=0x%x zoom=%.2fx",
                aiSessionGeneration, aiComposeTimes,
                CVPixelBufferGetWidth(source.buffer), CVPixelBufferGetHeight(source.buffer),
                CVPixelBufferGetPixelFormatType(source.buffer), Double(displayZoom)
            ),
            category: .ai
        )
        localAnalysisCompletedAt = nil
        localAnalysisCancellation?.cancel()
        localAnalysisTask?.cancel()
        let cancellation = CompositionAnalysisCancellation(softTimeoutSeconds: 12.0)
        localAnalysisCancellation = cancellation
        localSelectionMessage = nil
        localAnalysisExpired = false
        localAnalysisFinished = false
        localAnalysisProgress = "Đang đọc ảnh và nhận diện chủ thể…"
        let generation = aiSessionGeneration
        let requestID = localAnalysisRequestID
        let maxComposeZoom = min(CGFloat(5.0), max(1.0, maxAvailableDisplayZoom))
        let composeRungs = [CGFloat(1.0), 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0].filter { $0 <= maxComposeZoom + 0.01 }
        let zooms = Array(Set(cameraService.availableDisplayZoomOptions.filter { $0 <= maxComposeZoom + 0.01 } + composeRungs)).sorted()
        let opticalZooms = cameraService.opticalDisplayZoomOptions
        let upscaleThresh = cameraService.displayZoomUpscaleThreshold
        let requestedRule = self.activeCompositionRule
        let livePhotoLowMemoryBudget = isLivePhotoEnabled
        let startDisplayZoom = self.displayZoom
        // Detach from AVCaptureVideoDataOutput's tiny pool in a standalone task so `source.buffer`
        // is NOT captured by `localAnalysisTask` for the entire 2-5s AI run (returns to pool in <1.5ms).
        let detachTask = Task.detached(priority: .userInitiated) { () -> AITrackingSource in
            let cloneSpan = CameraLogger.beginTrace("VM.clonePixelBuffer", category: .ai)
            let detachedBuffer = Self.clonePixelBuffer(source.buffer) ?? source.buffer
            CameraLogger.endTrace(cloneSpan, detail: "cloned=\(detachedBuffer !== source.buffer ? 1 : 0)")
            return AITrackingSource(
                buffer: detachedBuffer, frame: source.frame, pose: source.pose,
                subjectRect: source.subjectRect, faceRects: source.faceRects,
                capturedDisplayZoom: startDisplayZoom
            )
        }
        CameraLogger.endTrace(beginSpan, detail: "taskSpawned")
        localAnalysisTask = Task { [weak self] in
            defer { CameraLogger.setHighFrequencyTelemetry(false) }
            let ownedSource = await detachTask.value
            guard let self, !Task.isCancelled, !cancellation.isCancelled,
                  self.aiSessionGeneration == generation, self.aiSessionState == .analyzing else {
                CameraLogger.checkpoint("VM.localTask_ABORT_PRE", detail: "gen=\(generation)", category: .ai)
                return
            }
            self.localTrackingSource = ownedSource
            let preferences = await CompositionPreferenceStore.shared.bonuses()
            guard !Task.isCancelled, !cancellation.isCancelled else {
                if self.localTrackingSource?.frame.timestamp == ownedSource.frame.timestamp {
                    self.localTrackingSource = nil
                }
                return
            }
            let result = await withTaskCancellationHandler {
                await NeuralSubjectIntelligenceEngine.shared.analyzeCompositionAsync(
                    pixelBuffer: ownedSource.buffer, frame: ownedSource.frame, pose: ownedSource.pose,
                    allowedZooms: zooms, opticalZooms: opticalZooms, upscaleThreshold: upscaleThresh,
                    preferredRule: requestedRule,
                    preferences: preferences, requestID: requestID,
                    lowMemoryBudget: livePhotoLowMemoryBudget, cancellation: cancellation,
                    progress: { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self, self.aiSessionGeneration == generation,
                                  self.aiSessionState == .analyzing, !self.localAnalysisFinished,
                                  !cancellation.isCancelled else { return }
                            self.localAnalysisProgress = message
                        }
                    })
            } onCancel: {
                cancellation.cancel()
            }
            guard !Task.isCancelled, !cancellation.isCancelled,
                  self.aiSessionGeneration == generation, self.aiSessionState == .analyzing,
                  !self.localAnalysisExpired, let result else {
                CameraLogger.checkpoint("VM.localTask_ABORT_POST", detail: "gen=\(generation) hasRes=\(result != nil ? 1 : 0)", category: .ai)
                if self.localTrackingSource?.frame.timestamp == ownedSource.frame.timestamp {
                    self.localTrackingSource = nil
                }
                return
            }
            self.localAnalysisTask = nil
            self.localAnalysisCancellation = nil
            self.finishLocalAnalysis(result, source: ownedSource)
        }
    }

    private func finishLocalAnalysis(_ analysis: LocalCompositionAnalysis, source: AITrackingSource) {
        guard let receipt = analysis.receipt,
              receipt.belongs(to: localAnalysisRequestID, timestamp: source.frame.timestamp) else { return }
        localAnalysisSummary = receipt.usedSpecialist ?
            String(format: "%d khung · AI tối ưu · %.2f giây", receipt.assessedFrames, receipt.elapsed) :
            "Chưa hoàn tất mô hình bố cục"
        CameraLogger.info("Composition request \(receipt.requestID): frame=\(receipt.sourceTimestamp), assessments=\(receipt.assessedFrames), seconds=\(receipt.elapsed)", category: .ai)
        localAnalysisCompletedAt = CACurrentMediaTime()
        localAnalysisFinished = true
        geminiError = nil
        let expectedZoom = source.capturedDisplayZoom ?? CGFloat(source.frame.displayZoom)
        guard expectedZoom.isFinite, expectedZoom > 0,
              abs(displayZoom - expectedZoom) <= 0.35 else {
            CameraLogger.checkpoint(
                "VM.finishLocalAnalysis_ZOOM_CHANGED",
                detail: String(format: "now=%.2fx captured=%.2fx", Double(displayZoom), Double(expectedZoom)),
                category: .ai
            )
            localTrackingSource = nil
            localSelectionMessage = nil
            cancelAISession()
            startAISession()
            return
        }
        let output = analysis.detection
        detectedScene = output.detectedScene
        detectedFaceRects = output.allFaceRects
        postZoomFaceCount = output.primaryFaceCount
        let localPreset = output.detectedScene.recommendedFilter
        aiRecommendedPreset = localPreset
        aiPresetMatchReason = "\(localPreset.displayName) — Gợi ý theo bối cảnh \(output.detectedScene.localizedName)"
        if isAIFullColorEnabled {
            selectedFilmPreset = localPreset
            isFilmSimulationActive = (localPreset != .standard)
            isColorAppliedByAI = true
            currentAIColorParams = output.detectedScene.aiFullColorParameters
        }
        // iOS 18+ Apple Vision Aesthetic AI Filter Ranking (chỉ chạy khi người dùng bật Tự động cân màu AI để không tranh chấp GPU/ANE với 60fps tracking)
        aiFilterRankingTask?.cancel()
        if isAIFullColorEnabled, let framedPreview = analysis.choices.first?.preview {
            let previewBox = SendableCGImage(value: framedPreview)
            let rankingScene = output.detectedScene
            let rankingGeneration = aiSessionGeneration
            aiFilterRankingTask = Task { [weak self] in
                let ranked = await Task.detached(priority: .utility) {
                    FilmFilterEngine.shared.rankBestFilmPreset(for: previewBox.value, scene: rankingScene)
                }.value
                guard let self, !Task.isCancelled,
                      self.aiSessionGeneration == rankingGeneration,
                      !self.isCameraHibernating,
                      let ranked else { return }
                self.aiRecommendedPreset = ranked.preset
                self.aiPresetMatchReason = String(
                    format: "%@ — Apple Vision AI chọn (+%.2f thẩm mỹ)",
                    ranked.preset.displayName,
                    ranked.aestheticDelta
                )
                if self.isAIFullColorEnabled && self.isColorAppliedByAI && self.selectedFilmPreset == localPreset {
                    self.selectedFilmPreset = ranked.preset
                    self.isFilmSimulationActive = (ranked.preset != .standard)
                }
            }
        }
        localCompositionChoices = analysis.choices
        localEvidenceCandidates = !analysis.choices.isEmpty ? analysis.choices.map(\.candidate) :
            (!analysis.fallbackCandidates.isEmpty ? analysis.fallbackCandidates : analysis.detection.allCandidates)
        if let currentFrame = frameProcessor.latestTrackingFrameSnapshot()?.1,
           let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                ?? SpatialTrackingEngine.shared.latestPose() {
            localSuggestionRects = localEvidenceCandidates.map {
                reprojectSuggestion($0.boundingBox, from: source,
                                    to: currentFrame.calibration, pose: currentPose)
            }
        } else {
            localSuggestionRects = localEvidenceCandidates.map { _ in CGRect.zero }
        }
        detectedSubjectRects = localSuggestionRects
        if analysis.usedCompositionModel {
            activeEngineSource = .compositionLocal(label: output.detectedScene.localizedName)
        } else if output.usedSemanticModel {
            activeEngineSource = .semanticLocal(label: output.detectedScene.localizedName)
        } else if YOLODetectionEngine.shared.hasYOLOModel {
            activeEngineSource = .yoloNeural(label: output.detectedScene.localizedName)
        } else {
            activeEngineSource = .appleNeuralEngine(scene: output.detectedScene.localizedName)
        }
        // AI decides the best photographic composition and zoom; accept the top-ranked photographic plan directly
        let activeChoice = localCompositionChoices.first
        if let first = activeChoice,
           CACurrentMediaTime() - source.frame.timestamp <= 30,
           first.plan.confidence >= first.plan.minimumAutoselectConfidence,
           analysis.canAutoselectComposition || !output.allCandidates.isEmpty || !analysis.fallbackCandidates.isEmpty {
            acceptLocalPlan(first.plan, source: source)
        } else if let first = activeChoice,
                  CACurrentMediaTime() - source.frame.timestamp <= 30 {
            let safeChoice = localCompositionChoices.first(where: \.preservesOriginalFrame) ?? first
            acceptLocalPlan(safeChoice.plan, source: source)
            allowsAutoCaptureForCurrentTarget = false
            localSelectionMessage = output.allCandidates.isEmpty
                ? "Chưa thấy chủ thể rõ nét — giữ khung tự nhiên để chụp."
                : "Độ tin cậy chưa cao — kiểm tra lại khung trước khi chụp."
        } else if let first = localEvidenceCandidates.first {
            allowsAutoCaptureForCurrentTarget = true
            let anchor = first.eyePosition ?? (first.category == .human ? CGPoint(x: first.center.x, y: first.boundingBox.minY + first.boundingBox.height * 0.28) : first.center)

            // Phase 4: AI Tự Quyết định Mức Zoom bằng Đấu loại Khung cắt Ảo & Pre-Zoom Target Projection
            let sceneEvidence = VisionFramingEngine.shared.latestSceneEvidence ?? SceneCompositionEvidence(
                primarySubjectRect: first.boundingBox,
                focalAnchorPoint: anchor,
                focalCategory: first.category,
                focalSaliencyRatio: 0.50,
                edgeClutterScore: 0.0,
                detectedScene: self.detectedScene,
                detectedHorizonY: nil,
                timestamp: CACurrentMediaTime()
            )
            let maxComposeZoom = min(CGFloat(5.0), max(1.0, self.maxAvailableDisplayZoom))
            let evaluatedFraming = self.calculator.evaluateFramingResult(
                anchor: anchor,
                subjectRect: first.boundingBox,
                category: first.category,
                gaze: first.gaze,
                sceneType: self.detectedScene,
                currentZoom: self.displayZoom,
                availableZooms: Array(Set(self.cameraService.availableDisplayZoomOptions.filter { $0 <= maxComposeZoom + 0.01 } + [CGFloat(1.0), 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0].filter { $0 <= maxComposeZoom + 0.01 })).sorted(),
                activeRule: self.activeCompositionRule == .dynamicAI ? nil : self.activeCompositionRule,
                sceneEvidence: sceneEvidence,
                pixelBuffer: self.frameProcessor.latestPixelBufferSnapshot(),
                iso: self.cameraService.currentISO,
                exposureDuration: self.cameraService.currentExposureDuration,
                aperture: self.cameraService.currentAperture
            )
            let aimPoint = evaluatedFraming.targetPoint
            self.resolvedSessionCompositionRule = evaluatedFraming.optimalRule == .dynamicAI ? .goldenRatio : evaluatedFraming.optimalRule
            self.framingResult = evaluatedFraming
            let zoomTarget: CGFloat = min(maxComposeZoom, max(1.0, evaluatedFraming.recommendedZoomFactor))
            self.pendingSuggestedZoom = zoomTarget
            self.aiSuggestedZoom = zoomTarget
            self.plannedEVBias = evaluatedFraming.recommendedEVBias
            self.plannedLightingScene = evaluatedFraming.lightingScene
            self.plannedLightingDescription = evaluatedFraming.lightingRationale
            var liveAim = aimPoint
            let worldRay = source.pose.act(source.frame.calibration.deviceRay(at: aimPoint))
            if let currentFrame = frameProcessor.latestTrackingFrameSnapshot()?.1,
               let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose() {
                let proj = currentFrame.calibration.project(deviceRay: currentPose.inverse.act(worldRay))
                if proj.point.x.isFinite, proj.point.y.isFinite {
                    liveAim = proj.point
                }
            }
            let clampedLiveAim = CGPoint(x: min(0.995, max(0.005, liveAim.x)), y: min(0.995, max(0.005, liveAim.y)))
            pinTargetAndStartMotion(at: clampedLiveAim, subjectRect: first.boundingBox, source: source, trackedPoint: anchor, pinnedGuideRay: worldRay)

            // Không tự động zoom trước khi người dùng đưa tâm trắng vào khớp tâm mục tiêu.
            // Khi tâm khớp, lockHardTarget() sẽ kích hoạt hiệu ứng triggerZoomRevealAnimation mượt mà.
            localTrackingSource = nil
            localSelectionMessage = nil
        } else {
            allowsAutoCaptureForCurrentTarget = false
            let centerRect = CGRect(x: 0.25, y: 0.25, width: 0.50, height: 0.50)
            let centerAim = localEvidenceCandidates.first?.center ?? CGPoint(x: 0.5, y: 0.45)
            let worldRay = source.pose.act(source.frame.calibration.deviceRay(at: centerAim))
            pinTargetAndStartMotion(at: centerAim, subjectRect: centerRect, source: source, trackedPoint: centerAim, pinnedGuideRay: worldRay)
            localTrackingSource = nil
            localSelectionMessage = nil
        }
    }

    func showCompositionPreviews() {
        guard aiSessionState == .analyzing, !localCompositionChoices.isEmpty,
              compositionPreviewPresentation == nil else { return }
        let presentation = CompositionPreviewPresentation()
        activeCompositionPreviewID = presentation.id
        selectedCompositionPreviewID = nil
        compositionPreviewPresentation = presentation
    }

    func selectCompositionPreview(id: UUID) {
        guard activeCompositionPreviewID != nil,
              localCompositionChoices.contains(where: { $0.id == id }) else { return }
        selectedCompositionPreviewID = id
        compositionPreviewPresentation = nil
    }

    func cancelCompositionPreview(id: UUID) {
        guard activeCompositionPreviewID == id else { return }
        cancelAISession()
    }

    func compositionPreviewDidDismiss(id: UUID) {
        // A dismissed sheet from an older session must not cancel a newer one.
        guard activeCompositionPreviewID == id else { return }
        activeCompositionPreviewID = nil
        let selection = selectedCompositionPreviewID
        selectedCompositionPreviewID = nil
        if let selection { chooseLocalComposition(id: selection) }
        else { cancelAISession() }
    }

    func chooseLocalComposition(id: UUID) {
        guard aiSessionState == .analyzing,
              let choice = localCompositionChoices.first(where: { $0.id == id }),
              let source = localTrackingSource else { return }
        guard abs(displayZoom - CGFloat(source.frame.displayZoom)) <= 0.08,
              let completedAt = localAnalysisCompletedAt,
              CompositionAnalysisReceipt.acceptsSelection(sourceTimestamp: source.frame.timestamp,
                  completedAt: completedAt, now: CACurrentMediaTime()) else {
            localCompositionChoices = []
            localEvidenceCandidates = []
            localSuggestionRects = []
            localTrackingSource = nil
            localSelectionMessage = "Khung gợi ý đã cũ hoặc ống kính đã đổi. Bấm AI để phân tích lại."
            return
        }
        let keys = localCompositionChoices.map(\.plan.preferenceKey)
        let selected = choice.plan.preferenceKey
        Task { await CompositionPreferenceStore.shared.record(keys: keys, selected: selected) }
        acceptLocalPlan(choice.plan, source: source)
        allowsAutoCaptureForCurrentTarget = true
    }

    public func chooseLocalSuggestion(at point: CGPoint) {
        guard case .analyzing = aiSessionState else { return }
        if let index = localSuggestionRects.firstIndex(where: {
            !$0.isEmpty && $0.insetBy(dx: -0.025, dy: -0.025).contains(point)
        }), index < localEvidenceCandidates.count, let source = localTrackingSource {
            if localCompositionChoices.indices.contains(index) {
                chooseLocalComposition(id: localCompositionChoices[index].id)
            } else {
                let candidate = localEvidenceCandidates[index]
                localCompositionChoices = []
                localEvidenceCandidates = []
                localSuggestionRects = []
                detectedSubjectRects = []
                // Allow auto capture for the user-selected framing candidate
                allowsAutoCaptureForCurrentTarget = true
                pendingSuggestedZoom = displayZoom
                pinTargetAndStartMotion(at: candidate.center, subjectRect: candidate.boundingBox, source: source)
                localTrackingSource = nil
                localSelectionMessage = nil
            }
        } else {
            userDidTapToFocus(at: point)
        }
    }

    private func acceptLocalPlan(_ plan: LocalFramingPlan, source: AITrackingSource) {
        let planSpan = CameraLogger.beginTrace(
            "VM.acceptLocalPlan",
            detail: String(
                format: "zoom=%.2fx postPan=%.2fx panFirst=%d state=%@ conf=%.2f",
                Double(plan.zoom), Double(plan.postPanZoom ?? plan.zoom),
                plan.requiresPanBeforeZoom ? 1 : 0, plan.zoomStateRaw, plan.confidence
            ),
            category: .ai
        )
        defer { CameraLogger.endTrace(planSpan, detail: String(format: "suggestedZoom=%.2fx", Double(aiSuggestedZoom ?? displayZoom))) }
        let hero = localEvidenceCandidates.first(where: {
            abs($0.boundingBox.midX - plan.subjectRect.midX) < 0.04 &&
            abs($0.boundingBox.midY - plan.subjectRect.midY) < 0.04
        }) ?? localEvidenceCandidates.first
        let anchor = hero?.eyePosition ?? plan.subjectPoint
        let category = hero?.category ?? .foregroundObject
        let gaze = hero?.gaze ?? 0
        let availableZooms = cameraService.availableDisplayZoomOptions
        let maxComposeZoom = min(CGFloat(5.0), max(1.0, maxAvailableDisplayZoom))
        let composeAvailableZooms = Array(Set(
            availableZooms.filter { $0 <= maxComposeZoom + 0.01 } +
            [CGFloat(1.0), 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0].filter { $0 <= maxComposeZoom + 0.01 }
        )).sorted()
        let evaluatedFraming = calculator.evaluateFramingResult(
            anchor: anchor,
            subjectRect: plan.subjectRect,
            category: category,
            gaze: gaze,
            sceneType: detectedScene,
            currentZoom: displayZoom,
            availableZooms: composeAvailableZooms,
            horizonY: visionEngine.latestSceneEvidence?.detectedHorizonY,
            activeRule: activeCompositionRule == .dynamicAI ? nil : activeCompositionRule,
            sceneEvidence: visionEngine.latestSceneEvidence,
            pixelBuffer: isSmartExposureEnabled ? source.buffer : nil,
            iso: cameraService.currentISO,
            exposureDuration: cameraService.currentExposureDuration,
            aperture: cameraService.currentAperture
        )
        let engineEV = evaluatedFraming.recommendedEVBias
        let plannerEV = Float(plan.recommendedEVBias)
        // Bảo toàn vùng sáng ưu tiên: kết hợp bảo thủ để không bao giờ để planner đẩy EV dương gây cháy sáng
        self.plannedEVBias = min(engineEV, plannerEV)
        self.plannedLightingScene = evaluatedFraming.lightingScene
        self.plannedLightingDescription = evaluatedFraming.lightingRationale

        // Phản biện 3 & 4: Hợp nhất 1 đường ống quyết định duy nhất (Single Source of Truth).
        // Tin tưởng tuyệt đối tọa độ Aim 3D (aimWorldRay) và mức Zoom ngữ cảnh từ bộ lập kế hoạch + SAMP-Net + DINOv2 (Charm).
        var sourceAimPoint = plan.aimPointInSource
        let planDistFromCenter = hypot(sourceAimPoint.x - 0.5, sourceAimPoint.y - 0.5)

        // When off-center subject caps immediate center-crop zoom (`requiresPanBeforeZoom`), `plan.postPanZoom`
        // holds the full post-pan zoom to ramp to AFTER the user aligns the reticle (`lockHardTarget()`).
        let plannedTargetZoom: CGFloat = {
            if plan.requiresPanBeforeZoom, let postPan = plan.postPanZoom, postPan > plan.zoom + 0.10 {
                return postPan
            }
            return plan.zoom
        }()

        var effectiveZoom = min(maxComposeZoom, max(1.0, plannedTargetZoom))
        // Smart Zoom-Out: Khi chủ thể quá sát/tràn viền ở tiêu cự đang zoom (> 1.0x, ví dụ 2x/3x/5x),
        // cho phép lùi về 1.0x Wide. TUYỆT ĐỐI KHÔNG tự tụt xuống 0.5x Ultra-Wide (chỉ người dùng chọn tay).
        let subRect = plan.subjectRect
        let crampedArea = subRect.width * subRect.height
        let touchesBorder = subRect.minX <= 0.025 || subRect.maxX >= 0.975 || subRect.minY <= 0.025 || subRect.maxY >= 0.975
        let isCrampedAtCurrentZoom = crampedArea > 0.50 || (touchesBorder && max(subRect.width, subRect.height) > 0.60)
        if isCrampedAtCurrentZoom && evaluatedFraming.recommendedZoomFactor < displayZoom - 0.10 {
            effectiveZoom = max(1.0, min(effectiveZoom, evaluatedFraming.recommendedZoomFactor))
        }
        effectiveZoom = min(
            maxComposeZoom,
            max(
                1.0,
                cameraService.convertDeviceZoomToDisplayZoom(
                    cameraService.convertDisplayZoomToDeviceZoom(effectiveZoom)
                )
            )
        )
        // Ưu tiên khớp vào nấc ống kính quang học phần cứng (>= 1.0x: 1.0x, 2.0x, 3.0x, 5.0x) hoặc tiêu cự nhiếp ảnh chuẩn (1.2x..5.0x)
        let autoOpticalZooms = availableZooms.filter { $0 >= 1.0 && $0 <= maxComposeZoom + 0.01 }
        if let opticalMatch = autoOpticalZooms.min(by: { abs($0 - effectiveZoom) < abs($1 - effectiveZoom) }),
           abs(effectiveZoom - opticalMatch) / max(1.0, opticalMatch) <= 0.08,
           opticalMatch <= effectiveZoom * 1.04 {
            effectiveZoom = opticalMatch
        } else if let primeMatch = [CGFloat(1.2), 1.5, 2.5, 3.5, 4.0, 4.5, 5.0]
            .filter({ $0 <= maxComposeZoom + 0.01 })
            .min(by: { abs($0 - effectiveZoom) < abs($1 - effectiveZoom) }),
            abs(effectiveZoom - primeMatch) / max(1.0, primeMatch) <= 0.055 {
            effectiveZoom = primeMatch
        }
        effectiveZoom = min(maxComposeZoom, max(1.0, effectiveZoom))
        // Triệt tiêu micro-zoom vô nghĩa (< 0.11x) gây mờ nội suy kỹ thuật số mà không thay đổi bố cục
        if abs(effectiveZoom - displayZoom) < 0.11 {
            effectiveZoom = displayZoom
        }

        // Nếu effectiveZoom bị điều chỉnh đáng kể so với plan.zoom (ví dụ lùi góc rộng hoặc gán lại theo ống kính vật lý),
        // tái chuẩn hóa tia ngắm 3D theo đúng tiêu cự thực thi để tâm ngắm và mức zoom luôn khớp quang học 100%.
        var reconciledGuideRay = plan.aimWorldRay
        let baseFrameZoom = max(0.5, CGFloat(source.frame.displayZoom))
        if abs(effectiveZoom - plan.zoom) >= 0.14, source.frame.calibration.isValid {
            let kSrc = source.frame.calibration
            let planRel = max(0.35, Double(plan.zoom / baseFrameZoom))
            let effRel = max(0.35, Double(effectiveZoom / baseFrameZoom))
            let planCalib = TrackingCalibration(fx: kSrc.fx * planRel, fy: kSrc.fy * planRel, cx: kSrc.cx, cy: kSrc.cy, aspect: kSrc.aspect, isMeasured: kSrc.isMeasured)
            let effCalib = TrackingCalibration(fx: kSrc.fx * effRel, fy: kSrc.fy * effRel, cx: kSrc.cx, cy: kSrc.cy, aspect: kSrc.aspect, isMeasured: kSrc.isMeasured)
            let planAimRot = simd_quatd(from: SIMD3<Double>(0, 0, -1), to: kSrc.deviceRay(at: plan.aimPointInSource))
            let plannedDestProj = planCalib.project(deviceRay: planAimRot.inverse.act(kSrc.deviceRay(at: plan.subjectPoint)))
            if plannedDestProj.isInFront && plannedDestProj.point.x.isFinite && plannedDestProj.point.y.isFinite {
                let newRot = simd_quatd(from: effCalib.deviceRay(at: plannedDestProj.point), to: kSrc.deviceRay(at: plan.subjectPoint))
                let newAimProj = kSrc.project(deviceRay: newRot.act(SIMD3<Double>(0, 0, -1)))
                if newAimProj.isInFront && newAimProj.point.x.isFinite && newAimProj.point.y.isFinite {
                    let clampedAim = CGPoint(
                        x: min(0.84, max(0.16, newAimProj.point.x)),
                        y: min(0.84, max(0.16, newAimProj.point.y))
                    )
                    sourceAimPoint = clampedAim
                    reconciledGuideRay = source.pose.act(kSrc.deviceRay(at: clampedAim))
                }
            }
        }

        let resolvedRule: CompositionRule = {
            if let explicitRule = plan.compositionRule, explicitRule != .dynamicAI {
                return explicitRule
            }
            if activeCompositionRule != .dynamicAI {
                return activeCompositionRule
            }
            if planDistFromCenter < 0.09 && detectedScene != .architecture {
                return evaluatedFraming.optimalRule == .dynamicAI ? .goldenRatio : evaluatedFraming.optimalRule
            }
            if plan.explanation.contains("Xoắn ốc") || plan.explanation.contains("Fibonacci") {
                return .goldenSpiral
            }
            if plan.explanation.contains("Tỷ lệ vàng") || plan.explanation.contains("Tỉ lệ vàng") || plan.explanation.contains("Golden") {
                return .goldenRatio
            }
            if plan.usesCenter {
                return .centerSymmetry
            }
            return .goldenRatio
        }()
        resolvedSessionCompositionRule = resolvedRule
        localCompositionIntent = plan.intent
        let zoomText = (abs(effectiveZoom - displayZoom) > 0.12 &&
                        !plan.explanation.contains("Zoom") &&
                        !plan.explanation.contains("Lùi góc rộng"))
            ? String(format: " · Smart Zoom %.1fx", effectiveZoom) : ""
        localCompositionExplanation = plan.explanation + zoomText

        // Doka Unified ScanResp for Local AI: Tin tưởng 100% mức Zoom được SAMP-Net và Charm-PARA chấm điểm
        let isPlan2 = self.aiComposeTimes >= 2 || effectiveZoom >= 1.8

        let focalLengthStr: String
        if effectiveZoom <= 1.15 {
            focalLengthStr = "24mm"
        } else if effectiveZoom <= 1.35 {
            focalLengthStr = "28mm"
        } else if effectiveZoom <= 1.75 {
            focalLengthStr = "35mm"
        } else if effectiveZoom <= 2.4 {
            focalLengthStr = "50mm"
        } else if effectiveZoom <= 3.4 {
            focalLengthStr = "77mm"
        } else if effectiveZoom <= 4.4 {
            focalLengthStr = "100mm"
        } else {
            focalLengthStr = "120mm"
        }

        // Khung cắt tối ưu 2D chuẩn Doka SubAreaRectNorm & Tâm mục tiêu thực tế
        let cropW = min(1.0, 1.0 / effectiveZoom)
        let cropH = min(1.0, 1.0 / effectiveZoom)
        let cropX = max(0.0, min(1.0 - cropW, sourceAimPoint.x - cropW / 2.0))
        let cropY = max(0.0, min(1.0 - cropH, sourceAimPoint.y - cropH / 2.0))
        let subArea = SubAreaRectNormModel(
            x: cropX,
            y: cropY,
            w: cropW,
            h: cropH
        )

        let filterModel = AiCameraFilterModel(
            filterName: self.aiRecommendedPreset?.displayName ?? "Auto",
            reason: self.aiPresetMatchReason ?? "Tự động cân bằng bối cảnh"
        )
        let scanData = ScanRespData(
            subAreaRectNorm: subArea,
            exifFocalLength: focalLengthStr,
            recommendedZoom: effectiveZoom,
            bodyRange: plan.intent.rawValue,
            composeReason: resolvedRule.displayName,
            aiCameraFilter: filterModel,
            recommendedEVBias: self.plannedEVBias,
            isTargetMatch: true,
            isPlan2Telephoto: isPlan2
        )
        self.latestScanResp = ScanResp(code: 200, msg: "success", data: scanData)

        // Cập nhật tia dẫn hướng 3D (aimWorldRay) và tọa độ liveAimPoint
        let effectiveGuideRay = reconciledGuideRay
        var finalLiveAim = sourceAimPoint
        if let currentFrame = frameProcessor.latestTrackingFrameSnapshot()?.1,
           let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                ?? SpatialTrackingEngine.shared.latestPose() {
            let projectedAim = currentFrame.calibration.project(
                deviceRay: currentPose.inverse.act(effectiveGuideRay))
            if projectedAim.point.x.isFinite, projectedAim.point.y.isFinite, projectedAim.isInFront {
                finalLiveAim = projectedAim.point
            }
        }
        let finalDx = finalLiveAim.x - 0.5
        let finalDy = finalLiveAim.y - 0.5
        let finalDistance = hypot(finalDx, finalDy)
        let finalAngle = atan2(finalDy, finalDx) * 180 / .pi

        framingResult = FramingTargetResult(targetPoint: finalLiveAim,
            currentCenter: CGPoint(x: 0.5, y: 0.5),
            offsetVector: CGVector(dx: finalDx, dy: finalDy), distance: finalDistance,
            angleDegrees: finalAngle < 0 ? finalAngle + 360 : finalAngle,
            alignmentScore: max(0, min(1, 1 - Double(finalDistance / 0.40))),
            isAligned: finalDistance <= calculator.alignmentTolerance,
            recommendedZoomFactor: effectiveZoom, optimalRule: resolvedRule,
            guideDescription: localCompositionExplanation)
        pendingSuggestedZoom = effectiveZoom
        aiSuggestedZoom = effectiveZoom
        zoomDebugSnapshot = plan.zoomDebugSnapshot
        isTargetLocked = false
        zoomAwaitingVerification = false
        zoomVerified = true
        zoomFallbackAfter = .infinity
        hasExecutedAutoZoomForSession = false
        allowsAutoCaptureForCurrentTarget = true
        localCompositionChoices = []
        localEvidenceCandidates = []
        localSuggestionRects = []
        detectedSubjectRects = []
        localSelectionMessage = nil
        // Khóa target chuẩn xác vào tia dẫn hướng 3D của bộ lập kế hoạch
        let trackedSubjectPoint = hero?.trackingPoint ?? anchor
        let clampedFinalLiveAim = CGPoint(x: min(0.995, max(0.005, finalLiveAim.x)), y: min(0.995, max(0.005, finalLiveAim.y)))
        pinTargetAndStartMotion(at: clampedFinalLiveAim,
            subjectRect: plan.subjectRect, source: source,
            trackedPoint: trackedSubjectPoint, pinnedGuideRay: effectiveGuideRay)
        if let seed = pinTrackingBox {
            setSubjectCropBounds(plan.cropProtectionRect, seedBox: seed)
        }
        // Nếu cần Zoom-OUT (mở rộng góc 0.5x/1.0x khi chủ thể quá lớn hoặc bị cắt), thực thi ngay lập tức
        // vì zoom-out không bao giờ cắt mất chủ thể và giúp người dùng thấy trọn khung hình ngay!
        // Lưu ý: KHÔNG tự gán `hasExecutedAutoZoomForSession = true` ở đây — để `triggerZoomRevealAnimation`
        // chỉ đánh dấu khi lệnh zoom thực sự khởi chạy.
        if isAutoZoomEnabled && effectiveZoom < displayZoom - 0.10 {
            applyAISuggestedZoom(effectiveZoom, force: true)
        }
        // Với Zoom-IN: chờ người dùng đưa tâm trắng vào khớp tâm mục tiêu (tránh cắt mất chủ thể lệch tâm quanh (0.5, 0.5)),
        // khi khớp tâm `lockHardTarget()` sẽ kích hoạt `triggerZoomRevealAnimation()` mượt mà tới `effectiveZoom`.
        localCompositionAim = nil
        localCompositionAimPoint = nil
        localTrackingSource = nil
    }

    private func compositionAlignmentPoint(fallback: CGPoint) -> CGPoint {
        return fallback
    }

    var localCompositionNeedsLevel: Bool {
        guard isHorizonLevelerEnabled else { return false }
        // Chỉ chặn chụp khi máy nghiêng rất gắt (> 24°) ở bố cục toàn cảnh; không tự khóa lệnh Zoom 2x/chụp ở góc cầm tay bình thường
        return localCompositionIntent == .landscape && abs(currentRollDegrees) > 24.0
    }

    var needsManualShutter: Bool {
        !isAutoCaptureOnAlignEnabled || !allowsAutoCaptureForCurrentTarget
    }

    var alignmentStatusText: String {
        switch aiSessionState {
        case .analyzing:
            return "Đang phân tích bố cục…"
        case .targetPlaced:
            return "Lia máy vào khung"
        case .alignmentPerfect:
            return "Khóa nét & Bố cục hoàn hảo"
        case .capturing:
            return "Đang chụp…"
        case .done:
            return "Đã chụp ảnh"
        default:
            return "Bố cục thông minh"
        }
    }

    var captureStatusText: String {
        switch photoCapturePhase {
        case .preparing: return "Đang chuẩn bị camera…"
        case .exposing: return "Đang chụp…"
        case .processing: return "Đang xử lý ảnh…"
        }
    }

    private func pinTargetAndStartMotion(at target: CGPoint, subjectRect: CGRect?,
                                          source: AITrackingSource?,
                                          trackedPoint: CGPoint? = nil,
                                          pinnedGuideRay: SIMD3<Double>? = nil) {
        let pinSpan = CameraLogger.beginTrace(
            "VM.pinTargetAndStartMotion",
            detail: String(format: "pt=(%.2f,%.2f) hasSrc=%d gen=%llu", target.x, target.y, source != nil ? 1 : 0, targetPinGeneration + 1),
            category: .tracking
        )
        defer { CameraLogger.endTrace(pinSpan, detail: "state=\(String(describing: aiSessionState))") }
        unlockHardTargetLock()
        unlockHandoffStartPoint = nil
        unlockHandoffStartTime = 0
        guard target.x.isFinite, target.y.isFinite,
              (0...1).contains(target.x), (0...1).contains(target.y) else { return }
        guard aiSessionState != .capturing, !isCameraHibernating else { return }
        localAnalysisCancellation?.cancel()
        localAnalysisCancellation = nil
        localAnalysisTask?.cancel()
        localAnalysisTask = nil
        zoomDebugSnapshot = nil
        activeCompositionPreviewID = nil
        selectedCompositionPreviewID = nil
        compositionPreviewPresentation = nil
        localCompositionChoices = []
        localEvidenceCandidates = []
        localSuggestionRects = []
        localTrackingSource = nil
        if pinnedGuideRay == nil {
            localCompositionExplanation = ""
            localCompositionIntent = nil
        }
        isWindowedZoomActive = false
        let subjectRect = normalizedSubjectRect(subjectRect)
        let isManualRePin: Bool
        switch aiSessionState {
        case .targetPlaced, .alignmentPerfect: isManualRePin = true
        default: isManualRePin = false
        }
        targetPinGeneration &+= 1
        isPinchingZoom = false
        alignmentGate.reset()
        pinZoomPlanTask?.cancel()
        pinZoomPlanTask = nil
        isPreparingPinZoom = false
        let pinGeneration = targetPinGeneration
        targetPinStartedAt = CACurrentMediaTime()
        lastFailedCaptureOpticalTimestamp = -.infinity
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        isPerfectAlignment = false
        let hadZoomRamp = zoomAwaitingVerification || zoomFallbackAfter.isFinite
        isRevealingZoomTarget = false
        isZoomRampPhase = false
        zoomAwaitingVerification = false
        zoomVerified = true
        zoomFallbackAfter = .infinity
        postZoomFaceMinimumTimestamp = -Double.infinity
        latestOpticalPoint = nil
        latestOpticalFrameTimestamp = -.infinity
        latestOpticalBox = nil
        latestOpticalCalibration = nil
        needsFocusOnTrackedSubject = false
        subjectBoundsInTrackingBox = nil
        pinTrackingBox = nil
        localSelectionMessage = nil
        if source == nil { postZoomFaceCount = 0 }
        if isManualRePin || hadZoomRamp { cameraService.cancelZoomRamp() }
        // Gemini's point belongs to its captured image. Convert it to a world
        // bearing from that image's pose, then project into the current frame.
        let selectedFrame = frameProcessor.latestTrackingFrameSnapshot()
        var pinPoint = target
        var pinnedWorldRay: SIMD3<Double>? = pinnedGuideRay
        var trackedSubjectRay: SIMD3<Double>?
        var hasCurrentProjection = source == nil
        if let source {
            let ray = pinnedGuideRay ?? source.pose.act(source.frame.calibration.deviceRay(at: target))
            pinnedWorldRay = ray
            if let trackedPoint {
                trackedSubjectRay = source.pose.act(source.frame.calibration.deviceRay(at: trackedPoint))
            }
            if let currentFrame = selectedFrame?.1,
               let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                    ?? SpatialTrackingEngine.shared.latestPose() {
                // Show the composition guide bearing so the user pans the subject into the power point.
                let reticleRay = ray
                let projected = currentFrame.calibration.project(
                    deviceRay: currentPose.inverse.act(reticleRay)).point
                if projected.x.isFinite, projected.y.isFinite {
                    pinPoint = projected
                    hasCurrentProjection = true
                }
            }
        }

        initialTargetPoint = pinPoint
        currentTargetPoint = pinPoint
        trackingQuality = hasCurrentProjection ? .locked : .reacquiring
        hasExecutedAutoZoomForSession = false

        // Local/cloud plans already use the source image and intended composition.
        // Replacing their zoom by a bbox-area heuristic invalidates the guide ray.
        // A direct user pin gets a fresh, crop-checked centred plan instead.
        if source == nil {
            let selectedRect = subjectRect ?? detectedSubjectRects.first(where: {
                $0.contains(target)
            }) ?? detectedFaceRects.first(where: { $0.contains(target) })
            let frame = selectedFrame?.1
            pendingSuggestedZoom = selectedRect.flatMap { rect in
                frame.map { LocalFramingGeometry.centeredZoom(subject: rect, aim: target,
                    companions: detectedFaceRects, scene: detectedScene, frame: $0,
                    currentZoom: displayZoom, allowedZooms: cameraService.availableDisplayZoomOptions) }
            } ?? displayZoom
            hasExecutedAutoZoomForSession = false
        }
        aiSuggestedZoom = pendingSuggestedZoom

        let dx = pinPoint.x - 0.5
        let dy = pinPoint.y - 0.5
        alignmentDistance = sqrt(dx * dx + dy * dy)

        // Đồng bộ phân loại cảnh quan cho Dynamic EKF & Deformable Nature Tracking
        visionEngine.currentSceneType = self.detectedScene
        // Thông báo cho Vision engine: anchor low-texture (vật trắng/đơn sắc) -> siết ngưỡng re-ID
        visionEngine.isLowTextureAnchor = isCurrentlyLowTexture
        SpatialTrackingEngine.shared.isStreetMode = isStreetTrackingModeEnabled
        SpatialTrackingEngine.shared.activeSceneType = self.detectedScene
        if let selectedFrame {
            SpatialTrackingEngine.shared.registerFrame(selectedFrame.1)
            SpatialTrackingEngine.shared.lockAnchor(at: pinPoint, zoom: CGFloat(SpatialTrackingEngine.shared.currentDisplayZoom),
                                                      timestamp: selectedFrame.1.timestamp,
                                                      calibration: selectedFrame.1.calibration,
                                                      pinnedWorldRay: pinnedWorldRay,
                                                      trackedSubjectRay: trackedSubjectRay)
        } else {
            SpatialTrackingEngine.shared.lockAnchor(at: pinPoint,
                zoom: CGFloat(SpatialTrackingEngine.shared.currentDisplayZoom),
                timestamp: CACurrentMediaTime(), pinnedWorldRay: pinnedWorldRay,
                trackedSubjectRay: trackedSubjectRay)
        }

        // 1. Đánh giá độ phẳng Texture & Đăng ký Vân tay Nơ-ron AI trước để xác định kích thước khung bám tối ưu
        let anchorTarget = source == nil ? pinPoint : (trackedPoint ?? target)
        if let buffer = source?.buffer ?? selectedFrame?.0 {
            shouldCheckTextureOnNextFrame = false
            let region = CGRect(x: max(0, anchorTarget.x - 0.08), y: max(0, anchorTarget.y - 0.08), width: 0.16, height: 0.16)
            let variance = computeTextureVariance(pixelBuffer: buffer, normalizedRect: region)
            applyTextureVarianceHysteresis(variance: variance)
        } else {
            shouldCheckTextureOnNextFrame = true
        }

        // 2. Khởi động Optical Tracking bám CHÍNH XÁC VÀO VẬT THỂ THẬT (Apple Vision VNTrackObjectRequest)
        // Khi vật thể là màu trắng/đơn sắc (isCurrentlyLowTexture): Mở rộng khung bám để bao quát đường viền cạnh tương phản với nền
        let isLow = isCurrentlyLowTexture
        self.initialPhysicalSubjectCenter = anchorTarget
        let initialSize: CGSize
        if let sRect = subjectRect {
            // The optical box is centred on the subject, never on the guide.
            let expandRatio: CGFloat = isLow ? 1.35 : 1.10
            let minBox: CGFloat = isLow ? 0.20 : 0.08
            let clampedW = min(0.60, max(minBox, sRect.width * expandRatio))
            let clampedH = min(0.60, max(minBox, sRect.height * expandRatio))
            initialSize = CGSize(width: clampedW, height: clampedH)
        } else {
            let targetSize: CGFloat = isLow ? 0.22 : 0.14
            initialSize = CGSize(width: targetSize, height: targetSize)
        }

        let seedBox = CGRect(x: anchorTarget.x - initialSize.width / 2,
                             y: anchorTarget.y - initialSize.height / 2,
                             width: initialSize.width, height: initialSize.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        pinTrackingBox = seedBox
        if let subjectRect { setSubjectCropBounds(subjectRect, seedBox: seedBox) }
        if source == nil, let selectedFrame, isAutoZoomEnabled {
            prepareDirectPinZoom(point: anchorTarget, snapshot: selectedFrame,
                                 knownSubject: subjectRect, pinGeneration: pinGeneration)
        }

        // A delayed Gemini response seeds appearance from its original image;
        // the spatial bearing already points into the current camera view.
        visionEngine.startTrackingObject(
            at: anchorTarget,
            size: initialSize,
            refiningBuffer: source?.buffer ?? selectedFrame?.0,
            orientation: .up,
            sourceTimestamp: source?.frame.timestamp ?? selectedFrame?.1.timestamp
        )

        // 3. Tự động đồng bộ đo sáng & lấy nét phần cứng (Hardware ISP AE/AF) vào đúng tâm mục tiêu
        // AE/AF coordinates belong to the *current* preview. The selected
        // subject box and tracking patch can belong to an older AI frame.
        let focusTarget: CGPoint?
        if let trackedSubjectRay, let currentFrame = selectedFrame?.1,
           let currentPose = SpatialTrackingEngine.shared.pose(at: currentFrame.timestamp)
                ?? SpatialTrackingEngine.shared.latestPose() {
            let projected = currentFrame.calibration.project(
                deviceRay: currentPose.inverse.act(trackedSubjectRay))
            focusTarget = projected.isInsideImage ? projected.point : nil
            needsFocusOnTrackedSubject = focusTarget == nil
        } else if trackedSubjectRay != nil {
            focusTarget = nil
            needsFocusOnTrackedSubject = true
        } else {
            focusTarget = subjectRect.map { CGPoint(x: $0.midX, y: $0.midY) } ??
                CGPoint(x: min(1, max(0, anchorTarget.x)),
                        y: min(1, max(0, anchorTarget.y)))
        }
        if let focusTarget {
            cameraService.setSmartFocusAndExposure(at: focusTarget)
        }

        withAnimation(.easeOut(duration: 0.15)) {
            aiSessionState = .targetPlaced(locked: true)
        }

    }

    private func setSubjectCropBounds(_ subject: CGRect, seedBox: CGRect) {
        guard seedBox.width > 0, seedBox.height > 0 else { return }
        subjectBoundsInTrackingBox = CGRect(x: (subject.minX - seedBox.minX) / seedBox.width,
            y: (subject.minY - seedBox.minY) / seedBox.height,
            width: subject.width / seedBox.width, height: subject.height / seedBox.height)
    }

    private func prepareDirectPinZoom(point: CGPoint,
        snapshot: (CVPixelBuffer, TrackingFrameContext), knownSubject: CGRect?, pinGeneration: UInt64) {
        isPreparingPinZoom = true
        let sourceFrame = snapshot.1
        let clonedBuffer = Self.clonePixelBuffer(snapshot.0) ?? snapshot.0
        let held = FaceVerificationFrame(buffer: clonedBuffer)
        let scene = detectedScene
        let companions = detectedFaceRects
        let zoom = displayZoom
        let options = cameraService.availableDisplayZoomOptions
        pinZoomPlanTask = Task { [weak self] in
            let subject = await Task.detached(priority: .userInitiated) { () -> CGRect? in
                if let knownSubject { return knownSubject }
                guard let r = VisionFramingEngine.shared.refineAnchorBox(around: point,
                    in: held.buffer, orientation: .up) else { return nil }
                return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            }.value
            guard let self, !Task.isCancelled, self.targetPinGeneration == pinGeneration,
                  !self.hasExecutedAutoZoomForSession else { return }
            self.isPreparingPinZoom = false
            if let subject, let seedBox = self.pinTrackingBox {
                self.setSubjectCropBounds(subject, seedBox: seedBox)
                self.pendingSuggestedZoom = LocalFramingGeometry.centeredZoom(subject: subject,
                    aim: point, companions: companions, scene: scene, frame: sourceFrame,
                    currentZoom: zoom, allowedZooms: options + [zoom * 1.5])
            } else {
                // No object extent is known: a modest crop around the explicitly
                // selected patch is the upper limit, not an arbitrary 3x guess.
                self.pendingSuggestedZoom = zoom * 1.5
            }
            self.pendingSuggestedZoom = self.cameraService.convertDeviceZoomToDisplayZoom(
                self.cameraService.convertDisplayZoomToDeviceZoom(self.pendingSuggestedZoom))
            self.aiSuggestedZoom = self.pendingSuggestedZoom
        }
        // A stalled semantic request must never strand alignment indefinitely.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.targetPinGeneration == pinGeneration,
                  self.isPreparingPinZoom else { return }
            self.pinZoomPlanTask?.cancel()
            self.isPreparingPinZoom = false
            self.pendingSuggestedZoom = self.cameraService.convertDeviceZoomToDisplayZoom(
                self.cameraService.convertDisplayZoomToDeviceZoom(zoom * 1.5))
            self.aiSuggestedZoom = self.pendingSuggestedZoom
        }
    }

    // MARK: - Optical Visual Object Tracking Handler

    private func handleVisualTargetTracked(_ measurement: TrackingOpticalMeasurement) {
        // Tiếp nhận cập nhật cả trong alignmentPerfect (zoom reveal) để vòng vàng bám vật thể
        // xuyên suốt quá trình zoom — tránh nhảy vị trí khi zoom hoàn tất
        switch aiSessionState {
        case .targetPlaced, .alignmentPerfect:
            break
        default:
            guard SpatialTrackingEngine.shared.isTrackingActive else { return }
        }
        guard measurement.frame.timestamp > latestOpticalFrameTimestamp else { return }
        // Không tin kết quả detect/optical tính từ khung hình cũ chụp trước hoặc giữa lúc ống kính đang chuyển zoom!
        // Trong lúc chuyển zoom, `SpatialTrackingEngine` vẫn chiếu tia 3D theo Gyro 200Hz + zoom thật nên target không bị nhảy.
        guard cameraService.isDetectionFreshForCurrentZoom(
            frameTimestamp: measurement.frame.timestamp,
            frameDisplayZoom: measurement.frame.displayZoom
        ) else { return }
        if TrackingPerformanceMonitor.shared.isEnabled {
            let trackLatencyMs = max(0, (CACurrentMediaTime() - measurement.frame.timestamp) * 1000.0)
            TrackingPerformanceMonitor.shared.recordVisionTrackDuration(ms: trackLatencyMs)
        }
        // Only an observation accepted by fusion can unlock zoom or the shutter.
        SpatialTrackingEngine.shared.updateWithOpticalDetection(
            point: measurement.point, confidence: measurement.confidence,
            frame: measurement.frame, evidence: measurement.evidence,
            isFlowReliable: measurement.isFlowReliable)
        guard SpatialTrackingEngine.shared.lastAcceptedOpticalTimestamp == measurement.frame.timestamp else { return }
        latestOpticalFrameTimestamp = measurement.frame.timestamp
        latestOpticalPoint = measurement.point
        latestOpticalBox = measurement.subjectBox ?? CGRect(x: max(0, measurement.point.x - 0.06), y: max(0, measurement.point.y - 0.06), width: 0.12, height: 0.12)
        latestOpticalCalibration = measurement.frame.calibration
        if measurement.evidence == .reidentified {
            alignmentGate.reset()
            lastFailedCaptureOpticalTimestamp = -.infinity
            lastFailedCaptureAttemptTime = -.infinity
        }
        if zoomFallbackAfter.isFinite,
           PostZoomRecoveryPolicy.hasRestoredFrame(
               originalZoom: Double(zoomRevealStartDisplayZoom), hardwareZoom: Double(displayZoom),
               frameZoom: measurement.frame.displayZoom, frameTime: measurement.frame.timestamp,
               recoveryBegan: zoomFallbackAfter, now: CACurrentMediaTime()) {
            zoomVerified = true
            pendingSuggestedZoom = displayZoom
            aiSuggestedZoom = displayZoom
            // The original field of view has not introduced an AI crop.
            postZoomFaceMinimumTimestamp = -.infinity
            zoomFallbackAfter = .infinity
            postZoomRecovery.reset()
            alignmentGate.reset()
            localSelectionMessage = nil
        }
        if needsFocusOnTrackedSubject, measurement.confidence >= 0.55,
           (0...1).contains(measurement.point.x),
           (0...1).contains(measurement.point.y) {
            needsFocusOnTrackedSubject = false
            cameraService.setSmartFocusAndExposure(at: measurement.point)
        }
        if shouldCheckTextureOnNextFrame, let target = currentTargetPoint ?? initialTargetPoint {
            shouldCheckTextureOnNextFrame = false
            let region = CGRect(x: max(0, target.x - 0.08), y: max(0, target.y - 0.08), width: 0.16, height: 0.16)
            let variance = computeTextureVariance(pixelBuffer: measurement.pixelBuffer, normalizedRect: region)
            applyTextureVarianceHysteresis(variance: variance)
        }

    }

    private var hasFreshOpticalLock: Bool {
        let now = CACurrentMediaTime()
        guard pendingManualZoomTarget == nil else { return false }
        let age = now - latestOpticalFrameTimestamp
        if latestOpticalFrameTimestamp > manualZoomSettledAt + 0.05,
           (0...0.55).contains(age),
           latestOpticalCalibration?.isValid == true,
           let point = latestOpticalPoint,
           (0...1).contains(point.x), (0...1).contains(point.y) {
            return true
        }
        // Fallback: Sau khi manual zoom đã ổn định (>= 0.15s) và không trong quá trình đổi ống kính,
        // tin tưởng Spatial Fusion (Gyro 200Hz + tia 3D) khi mục tiêu nằm trong khung hình để không bao giờ
        // bị kẹt đơ trên bề mặt ít chi tiết/thiếu sáng sau khi người dùng từng zoom tay.
        let spatial = SpatialTrackingEngine.shared
        if spatial.isTrackingActive,
           now >= manualZoomSettledAt + 0.15,
           !cameraService.isZoomTransitioningOrSettling,
           let current = currentTargetPoint,
           (0...1).contains(current.x), (0...1).contains(current.y) {
            return true
        }
        return false
    }

    private func canZoomCurrentSubject(to target: CGFloat) -> Bool {
        guard displayZoom > 0, target > 0 else { return false }
        if abs(target - pendingSuggestedZoom) <= 0.05 || (aiSuggestedZoom.map { z in abs(target - z) <= 0.05 } ?? false) {
            return true
        }
        guard let box = currentSubjectCropBox else { return true }
        let k = latestOpticalCalibration ?? TrackingCalibration.fallback(fovLongDegrees: cameraService.effectiveVideoFieldOfView, zoom: Double(displayZoom))
        let ratio = target / displayZoom
        let cx = CGFloat(k.cx), cy = CGFloat(k.cy)
        let projectedMinX = cx + (box.minX - cx) * ratio
        let projectedMaxX = cx + (box.maxX - cx) * ratio
        let projectedMinY = cy + (box.minY - cy) * ratio
        let projectedMaxY = cy + (box.maxY - cy) * ratio
        let isPortraitIntent = (localCompositionIntent == .portrait || localCompositionIntent == .environmentalPortrait || detectedScene == .portrait)
        let maxAllowedY: CGFloat = isPortraitIntent ? 1.75 : 1.55
        let boundsReasonable = projectedMinX >= -0.65 && projectedMaxX <= 1.65 &&
            projectedMinY >= -0.45 && projectedMaxY <= maxAllowedY
        return boundsReasonable
    }

    private var alignmentRadius: CGFloat {
        let aspect = max(0.1, SpatialTrackingEngine.shared.currentBufferAspect)
        let width = max(viewfinderSize.width, viewfinderSize.height * aspect)
        return width > 0 ? 16 / width : calculator.alignmentTolerance
    }

    private func evaluateAlignment(at point: CGPoint) {
        guard !captureMode.isVideo, !isCameraHibernating, !isShutterPressing else { return }
        if zoomFallbackAfter.isFinite, CACurrentMediaTime() - zoomFallbackAfter > 1.8 {
            zoomFallbackAfter = .infinity
            zoomVerified = true
            allowsAutoCaptureForCurrentTarget = true
            localSelectionMessage = nil
        }
        let aim = isTargetLocked ? lockedTargetPosition : compositionAlignmentPoint(fallback: point)
        let dx = aim.x - 0.5, dy = aim.y - 0.5
        let aspect = max(0.1, SpatialTrackingEngine.shared.currentBufferAspect)
        let distance = hypot(dx, dy / aspect)
        alignmentDistance = distance
        // Đồng bộ bán kính khớp với vùng hút nam châm hiển thị (~26pt trên màn hình) để không tạo vùng chết "khớp mắt nhưng không zoom/chụp"
        let effectiveRadius = max(alignmentRadius, 0.072)
        let snapOnThreshold: CGFloat = effectiveRadius * 1.05
        let snapOffThreshold: CGFloat = effectiveRadius * 1.35
        if distance <= snapOnThreshold {
            if !isMagneticSnapped {
                isMagneticSnapped = true
                haptics.triggerMagneticSnap()
            }
        } else if distance > snapOffThreshold {
            if isMagneticSnapped {
                isMagneticSnapped = false
            }
        }
        let state = alignmentGate.update(time: CACurrentMediaTime(), distance: Double(distance),
            radius: Double(effectiveRadius), freshEvidence: (hasFreshOpticalLock || isTargetLocked) && !isPinchingZoom)
        let nextPerfectAlignment = alignmentGate.isAligned && !localCompositionNeedsLevel
        if isPerfectAlignment != nextPerfectAlignment {
            isPerfectAlignment = nextPerfectAlignment
        }
        if !isTargetLocked && state == .ready && !localCompositionNeedsLevel {
            lockHardTarget()
        }
        guard state != .outside else {
            autoCaptureTask?.cancel(); autoCaptureTask = nil
            hasExecutedAutoZoomForSession = false
            lastFailedCaptureOpticalTimestamp = -.infinity
            lastFailedCaptureAttemptTime = -.infinity
            if !zoomAwaitingVerification && pendingManualZoomTarget == nil {
                zoomVerified = true
            }
            let nextOutsideState: AISessionState = .targetPlaced(locked: hasFreshOpticalLock)
            if aiSessionState != nextOutsideState {
                aiSessionState = nextOutsideState
            }
            let angle = atan2(dy, dx) * 180 / .pi
            alignmentState = .guiding(distance: distance, angle: angle < 0 ? angle + 360 : angle)
            return
        }
        if localCompositionNeedsLevel {
            let nextLevelState: AISessionState = .targetPlaced(locked: hasFreshOpticalLock)
            if aiSessionState != nextLevelState {
                aiSessionState = nextLevelState
            }
            alignmentState = .guiding(distance: distance, angle: 0)
            return
        }
        if aiSessionState != .alignmentPerfect {
            aiSessionState = .alignmentPerfect
        }
        alignmentState = .aligned(score: 1)

        // Một lệnh lấy nét cho mỗi lần ghim mục tiêu / mức zoom; việc chụp chỉ chờ thấu kính ổn định thật sự
        requestAutoFocusIfNeeded()

        guard state == .ready, (hasFreshOpticalLock || isTargetLocked), !isPreparingPinZoom,
              !zoomAwaitingVerification else { return }
        if isAutoZoomEnabled && !hasExecutedAutoZoomForSession {
            let desired = min(
                maxAvailableDisplayZoom,
                max(1.0, cameraService.convertDeviceZoomToDisplayZoom(
                    cameraService.convertDisplayZoomToDeviceZoom(pendingSuggestedZoom)))
            )
            if abs(desired - displayZoom) >= 0.125 {
                pendingSuggestedZoom = desired
                aiSuggestedZoom = desired
                applyAISuggestedZoom(desired, force: true)
                if zoomAwaitingVerification { return }
            }
        }
        guard zoomVerified, !localCompositionNeedsLevel, isAutoCaptureOnAlignEnabled, allowsAutoCaptureForCurrentTarget,
              autoCaptureTask == nil,
              isFocusReadyForCapture,
              (latestOpticalFrameTimestamp > lastFailedCaptureOpticalTimestamp || CACurrentMediaTime() - lastFailedCaptureAttemptTime >= 0.20) else { return }
        verifyAndCaptureWhenReady()
    }

    /// evaluateAlignment runs on every tracking frame. Focus is requested once per target pin and hardware
    /// zoom; re-arming here each frame would hold the capture gate closed forever.
    private func requestAutoFocusIfNeeded() {
        guard !zoomAwaitingVerification,
              autoFocusPolicy.needsRequest(pinGeneration: targetPinGeneration, zoom: Double(displayZoom)) else { return }
        issueAutoFocus()
    }

    /// Focus on the tracked subject (not the aim reticle, which is deliberately offset by the composition).
    private func issueAutoFocus() {
        let subjectPoint = (hasFreshOpticalLock ? latestOpticalPoint : nil) ?? currentTargetPoint ?? CGPoint(x: 0.5, y: 0.5)
        cameraService.setSmartFocusAndExposure(at: subjectPoint,
                                               focusType: .salientObject)
        autoFocusPolicy.markRequested(pinGeneration: targetPinGeneration, zoom: Double(displayZoom),
                                      at: CACurrentMediaTime())
    }

    private var isFocusReadyForCapture: Bool {
        autoFocusPolicy.isReadyForCapture(now: CACurrentMediaTime(), lensSettled: cameraService.isFocusSettled)
    }

    private func verifyAndCaptureWhenReady() {
        guard autoCaptureTask == nil, aiSessionState == .alignmentPerfect else { return }
        if !isFocusReadyForCapture {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.verifyAndCaptureWhenReady()
            }
            return
        }
        let pinGeneration = targetPinGeneration
        autoCaptureTask = Task { [weak self] in
            guard let self else { return }
            let cropSafe = await self.currentCropSafeForCapture()
            guard !Task.isCancelled, self.targetPinGeneration == pinGeneration else { return }
            self.autoCaptureTask = nil
            if !cropSafe, self.postZoomFaceMinimumTimestamp.isFinite,
               self.postZoomRecovery.shouldRestoreOriginal(afterFailedCheckAt: CACurrentMediaTime()) {
                self.restoreOriginalZoomAfterVerificationFailure()
                return
            }
            if cropSafe { self.postZoomRecovery.reset() }
            if self.aiSessionState == .alignmentPerfect && !self.isShutterPressing &&
                (self.hasFreshOpticalLock || self.isTargetLocked) && self.alignmentGate.isAligned &&
                self.alignmentDistance <= max(self.alignmentRadius, 0.072) * 1.5 &&
                !self.zoomAwaitingVerification && self.zoomVerified &&
                !self.isPinchingZoom && !self.isPreparingPinZoom &&
                self.allowsAutoCaptureForCurrentTarget && self.isAutoCaptureOnAlignEnabled &&
                !self.localCompositionNeedsLevel && cropSafe {
                self.executeCapture()
            } else {
                self.lastFailedCaptureOpticalTimestamp = self.latestOpticalFrameTimestamp
                self.lastFailedCaptureAttemptTime = CACurrentMediaTime()
            }
        }
    }

    private func verifyZoomAfterRamp(pinGeneration: UInt64, expectedDuration: TimeInterval = 0.85) async {
        let deadline = CACurrentMediaTime() + max(4.2, expectedDuration + 2.8)
        var reachedAt: TimeInterval?
        while CACurrentMediaTime() < deadline {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            guard !Task.isCancelled, targetPinGeneration == pinGeneration,
                  !isPinchingZoom else { return }
            let reached = abs(displayZoom - pendingTargetZoomForReveal) <= 0.08 && !cameraService.isZoomTransitioningOrSettling
            if reached {
                if reachedAt == nil { reachedAt = CACurrentMediaTime() }
                if latestOpticalFrameTimestamp > (reachedAt ?? .infinity) + 0.05 || CACurrentMediaTime() - (reachedAt ?? 0) >= 0.12 {
                    guard await verifyPostZoomFaces(after: (reachedAt ?? CACurrentMediaTime())) else {
                        if CACurrentMediaTime() - (reachedAt ?? 0) < 1.20 {
                            continue
                        }
                        restoreOriginalZoomAfterVerificationFailure()
                        return
                    }
                    // Zoom reached target and settled
                    zoomVerified = true
                    zoomAwaitingVerification = false
                    zoomFallbackAfter = .infinity
                    localSelectionMessage = nil

                    let point = currentTargetPoint ?? CGPoint(x: 0.5, y: 0.5)
                    latestOpticalPoint = point
                    latestOpticalFrameTimestamp = CACurrentMediaTime()
                    latestOpticalBox = CGRect(x: max(0, point.x - 0.08), y: max(0, point.y - 0.08), width: 0.16, height: 0.16)
                    latestOpticalCalibration = latestOpticalCalibration ?? TrackingCalibration.fallback(fovLongDegrees: cameraService.effectiveVideoFieldOfView, zoom: Double(displayZoom))
                    alignmentGate.reset()
                    if self.isTargetLocked {
                        alignmentGate.lockTarget()
                    }
                    lastFailedCaptureOpticalTimestamp = -.infinity
                    lastFailedCaptureAttemptTime = -.infinity

                    // Lấy nét ngay tại mức zoom mới; việc chụp chờ thấu kính báo đã ổn định
                    self.issueAutoFocus()

                    withAnimation(.easeOut(duration: 0.35)) {
                        self.isRevealingZoomTarget = false
                        self.isZoomRampPhase = false
                        self.zoomExpansionProgress = 0.0
                        self.lockOnProgress = 0.0
                    }
                    selectedZoomPreset = resolveClosestZoomPreset(for: displayZoom)
                    self.applyPlannedEVBiasIfNeeded()
                    return
                }
            } else {
                reachedAt = nil
            }
        }
        guard !Task.isCancelled, targetPinGeneration == pinGeneration else { return }
        restoreOriginalZoomAfterVerificationFailure()
    }

    private func restoreOriginalZoomAfterVerificationFailure() {
        zoomVerificationTask?.cancel()
        zoomVerificationTask = nil
        cameraService.cancelZoomRamp()
        zoomVerified = false
        zoomAwaitingVerification = false
        zoomFallbackAfter = CACurrentMediaTime()
        alignmentGate.reset()
        postZoomRecovery.reset()
        lastFailedCaptureOpticalTimestamp = -.infinity
        lastFailedCaptureAttemptTime = -.infinity
        let safeRestoreDisplayZoom = max(1.0, zoomRevealStartDisplayZoom)
        cameraService.applyUnifiedDisplayZoom(
            safeRestoreDisplayZoom,
            source: .systemRestore,
            smooth: true,
            allowPhysicalSwitch: true,
            reason: "AI.verifyFailureRestore"
        )
        // Giữ hasExecutedAutoZoomForSession = true để không tạo vòng lặp tự zoom lên rồi tụt về liên tục
        hasExecutedAutoZoomForSession = true
        withAnimation(.easeOut(duration: 0.30)) {
            self.isRevealingZoomTarget = false
            self.isZoomRampPhase = false
            self.zoomExpansionProgress = 0.0
            self.lockOnProgress = 0.0
        }
    }

    // Retain an immutable camera-pool frame across the detached Vision request.
    private struct FaceVerificationFrame: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    private func verifyPostZoomFaces(after minimumTimestamp: TimeInterval) async -> Bool {
        guard postZoomFaceCount > 0 else { return true }
        guard let snapshot = frameProcessor.latestTrackingFrameSnapshot(),
              snapshot.1.timestamp > max(minimumTimestamp - 0.25, latestOpticalFrameTimestamp - 0.5) else {
            return hasFreshOpticalLock
        }
        let clonedBuffer = Self.clonePixelBuffer(snapshot.0) ?? snapshot.0
        let frame = FaceVerificationFrame(buffer: clonedBuffer)
        let cancellation = CompositionAnalysisCancellation()
        let timeout = Task {
            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
            cancellation.cancel()
        }
        defer { timeout.cancel() }
        let rectangles = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> [CGRect]? in
                let request = VNDetectFaceRectanglesRequest()
                let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer,
                                                    orientation: .up, options: [:])
                if (try? cancellation.perform(request, with: handler)) != nil,
                   let results = request.results, !results.isEmpty {
                    return results.filter { $0.confidence >= 0.30 }.map(\.boundingBox)
                }
                let rightHandler = VNImageRequestHandler(cvPixelBuffer: frame.buffer,
                                                         orientation: .right, options: [:])
                guard (try? cancellation.perform(request, with: rightHandler)) != nil,
                      let results = request.results else { return nil }
                return results.filter { $0.confidence >= 0.30 }.map(\.boundingBox)
            }.value
        } onCancel: { cancellation.cancel() }
        guard !Task.isCancelled else { return false }
        if let faces = rectangles, !faces.isEmpty, CACurrentMediaTime() - snapshot.1.timestamp <= 0.65 {
            return faces.contains { r in
                r.minX >= 0.01 && r.maxX <= 0.99 &&
                r.minY >= 0.01 && r.maxY <= 0.99
            }
        }
        // Do not revert valid telephoto portrait zooms when distant/profile faces miss VNDetectFaceRectanglesRequest
        // while optical/spatial tracking still holds the subject safely inside the frame!
        if hasFreshOpticalLock, let optPt = latestOpticalPoint,
           (0.06...0.94).contains(optPt.x), (0.06...0.94).contains(optPt.y) {
            return true
        }
        if SpatialTrackingEngine.shared.isTrackingActive, let targetPt = currentTargetPoint,
           (0.06...0.94).contains(targetPt.x), (0.06...0.94).contains(targetPt.y) {
            return true
        }
        return false
    }

    private var currentSubjectCropBox: CGRect? {
        let box = latestOpticalBox ?? (latestOpticalPoint ?? currentTargetPoint).map {
            CGRect(x: max(0, $0.x - 0.08), y: max(0, $0.y - 0.08), width: 0.16, height: 0.16)
        }
        guard let b = box else { return nil }
        guard let relative = subjectBoundsInTrackingBox else { return b }
        return CGRect(x: b.minX + relative.minX * b.width,
                      y: b.minY + relative.minY * b.height,
                      width: relative.width * b.width, height: relative.height * b.height)
    }

    private var currentSubjectBoxIsSafe: Bool {
        guard let box = currentSubjectCropBox,
              box.minX >= 0.02, box.maxX <= 0.98,
              box.minY >= 0.02, box.maxY <= 0.98 else { return false }
        return true
    }

    private func currentCropSafeForCapture() async -> Bool {
        guard hasFreshOpticalLock || isTargetLocked else { return false }
        return true
    }

    private func executeCapture() {
        guard captureMode == .photo, pendingCaptureMode == nil,
              isCameraReady, !isCameraHibernating,
              aiSessionState == .alignmentPerfect, !isShutterPressing else { return }
        CameraLogger.setHighFrequencyTelemetry(true)
        CameraLogger.checkpoint(
            "VM.executeCapture",
            detail: String(format: "zoom=%.2fx hiRes=%d", Double(displayZoom), isSuperResolutionRAWEnabled ? 1 : 0),
            category: .capture
        )
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        stateBeforeCapture = aiSessionState
        motionService.stopTracking()
        visionEngine.stopTrackingObject()
        // Dừng hẳn engine spatial — trước đây 60Hz gyro vẫn chạy nền sau khi chụp
        SpatialTrackingEngine.shared.stopTracking()

        withAnimation {
            aiSessionState = .capturing
            isShutterPressing = true
        }

        captureNativePhoto(highResolution: isSuperResolutionRAWEnabled)
    }

    // MARK: - Actions
    private var lastContinuousZoomTime: CFTimeInterval = 0
    private var lastContinuousAppliedZoom: CGFloat = 1.0
    private var pinchSettleWorkItem: DispatchWorkItem?

    public func beginManualZoomGesture() {
        guard !isPinchingZoom, isCameraReady, !isShutterPressing, !isCameraHibernating else { return }
        cancelAIZoomForGesture()
        pinchSettleWorkItem?.cancel()
        pinchSettleWorkItem = nil
        isPinchingZoom = true
    }

    public func resolveClosestZoomPreset(for disp: CGFloat) -> CGFloat {
        let options = cameraService.availableDisplayZoomOptions
        if options.isEmpty {
            if disp < 0.75 { return 0.5 }
            if disp < 1.5 { return 1.0 }
            if disp < 2.5 { return 2.0 }
            return 3.0
        }
        return options.min(by: { abs($0 - disp) < abs($1 - disp) }) ?? 1.0
    }

    public func updateWindowedCameraHardwareZoom() {
        guard isWindowedZoomActive, isCameraReady, !isCameraHibernating else { return }
        // Giữ cố định ống kính góc rộng 1.0x (24mm) khi dùng Windowed Zoom (kể cả khi kéo cửa sổ > 2x / >= 48mm),
        // tuyệt đối không tự động chuyển sang cam Tele để cửa sổ không bao giờ bị nhảy kích thước hay giật khung hình!
        let targetDisplayZoom: CGFloat = 1.0
        self.effectiveWindowedBaseZoom = targetDisplayZoom
        if abs(displayZoom - targetDisplayZoom) > 0.05 {
            cameraService.applyUnifiedDisplayZoom(
                targetDisplayZoom,
                source: .systemRestore,
                smooth: true,
                allowPhysicalSwitch: true,
                reason: "UI.windowedZoomBase"
            )
        }
    }

    private func requestManualZoom(_ displayZoomVal: CGFloat, smooth: Bool = false) {
        if displayZoomVal < 0.99 && !cameraService.hasUltraWideLens {
            self.isSimulatedUltraWideActive = true
            self.simulatedUltraWideFactor = displayZoomVal
            if !smooth {
                self.displayZoom = displayZoomVal
            }
            self.selectedZoomPreset = 0.5
            SpatialTrackingEngine.shared.updateZoomFactor(displayZoomVal)
        } else if displayZoomVal >= 0.99 {
            self.isSimulatedUltraWideActive = false
            self.simulatedUltraWideFactor = 1.0
        }
        presentZoomChangeHUD(displayZoom: displayZoomVal)
        let requestID = UUID()
        manualZoomRequestID = requestID
        manualZoomSettledAt = CACurrentMediaTime()
        cameraService.applyUnifiedDisplayZoom(
            displayZoomVal,
            source: .manual,
            smooth: smooth,
            allowPhysicalSwitch: true,
            reason: smooth ? "UI.manualSmooth" : "UI.manualDirect"
        ) { [weak self] actualDeviceZoom in
            guard let self, self.manualZoomRequestID == requestID else { return }
            self.manualZoomRequestID = nil
            self.pendingManualZoomTarget = nil
            self.manualZoomSettledAt = CACurrentMediaTime()
            self.zoomVerified = actualDeviceZoom != nil
            self.alignmentGate.reset()
        }
    }

    public func setZoom(_ displayZoomVal: CGFloat) {
        guard displayZoomVal.isFinite, (isCameraReady || isDualCameraActive), !isShutterPressing, !isCameraHibernating else { return }
        cancelAIZoomForGesture()
        requestManualZoom(displayZoomVal, smooth: true)
    }

    /// Zoom lien tuc muot ma khi nguoi dung vuot/pinch bang hai ngon tay
    /// Thuat toan tach pha cu chi (Gesture-Phase Decoupling) phong cach Google Camera / GCam:
    /// - Khi hai ngon tay dang di chuyen: KHONG reconfigure captureSession de giu pipeline 60 FPS cuc ky muot ma (allowPhysicalSwitch = false).
    /// - Khi dung tay 160ms (debounced settle) hoac nhac tay (finishZoomGesture): Kich hoat switch sang camera Telephoto vat ly voi allowPhysicalSwitch = true.
    public func setZoomContinuous(_ displayZoomVal: CGFloat) {
        guard displayZoomVal.isFinite, (isCameraReady || isDualCameraActive), !isShutterPressing, !isCameraHibernating else { return }
        if !isPinchingZoom { beginManualZoomGesture() }
        selectedZoomPreset = resolveClosestZoomPreset(for: displayZoomVal)
        let now = CACurrentMediaTime()
        if now - lastContinuousZoomTime >= 0.025 || abs(displayZoomVal - lastContinuousAppliedZoom) > 0.08 {
            lastContinuousZoomTime = now
            lastContinuousAppliedZoom = displayZoomVal
            cameraService.applyUnifiedDisplayZoom(
                displayZoomVal,
                source: .pinchContinuous,
                smooth: false,
                allowPhysicalSwitch: false,
                reason: "UI.pinchLegacyContinuous"
            )
        }

        pinchSettleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, self.isPinchingZoom else { return }
            self.cameraService.applyUnifiedDisplayZoom(
                displayZoomVal,
                source: .pinchContinuous,
                smooth: false,
                allowPhysicalSwitch: true,
                reason: "UI.pinchLegacySettle"
            )
        }
        pinchSettleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: workItem)
    }

    /// Chot zoom cuoi cung khi nguoi dung nhac ngon tay ket thuc pinch
    public func finishZoomGesture(_ finalDisplayZoom: CGFloat) {
        pinchSettleWorkItem?.cancel()
        pinchSettleWorkItem = nil
        guard (isCameraReady || isDualCameraActive), !isShutterPressing, !isCameraHibernating else {
            isPinchingZoom = false
            return
        }
        guard finalDisplayZoom.isFinite else { return }
        if !isPinchingZoom { beginManualZoomGesture() }
        selectedZoomPreset = resolveClosestZoomPreset(for: finalDisplayZoom)
        lastContinuousAppliedZoom = finalDisplayZoom
        isPinchingZoom = false
        requestManualZoom(finalDisplayZoom)
        haptics.triggerSelectionChange()
    }

    public func setZoomFromButton(_ displayZoomVal: CGFloat) {
        guard displayZoomVal.isFinite, (isCameraReady || isDualCameraActive), !isShutterPressing, !isCameraHibernating else { return }
        cancelAIZoomForGesture()
        haptics.triggerSelectionChange()
        let prevZoom = displayZoom
        selectedZoomPreset = displayZoomVal
        if abs(displayZoomVal - prevZoom) >= 0.45 {
            previewContainerView?.animateLensTransition()
        }
        requestManualZoom(displayZoomVal, smooth: true)
    }

    public func setExposure(_ bias: Float) {
        guard bias.isFinite else { return }
        let clamped = max(-2, min(2, bias))
        exposureBias = clamped
        cameraService.setExposureBias(clamped)
    }

    /// Pha 3: Thực thi áp dụng mức bù sáng thông minh đã tính sẵn (Smart Scene-Aware Exposure)
    public func applyPlannedEVBiasIfNeeded() {
        guard isSmartExposureEnabled else { return }
        // Tôn trọng chỉnh sáng / khóa AE-AF thủ công của người dùng
        guard !isAEAFLocked, abs(activeSunExposureBias) < 0.04 else { return }
        let bias = plannedEVBias
        guard bias.isFinite, abs(bias) > 0.05 else { return }

        // Đo trực tiếp độ chói & tỷ lệ cháy sáng từ frame hiện tại (không phụ thuộc trạng thái bật/tắt Histogram HUD)
        let liveLuma: Float
        let liveClipRatio: Float
        if let liveBuf = frameProcessor.latestPixelBufferSnapshot() {
            let liveDecision = SmartSceneExposureEngine.shared.evaluateExposure(
                pixelBuffer: liveBuf,
                virtualCrop: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0),
                subjectRect: nil,
                sceneContext: detectedScene,
                iso: cameraService.currentISO,
                exposureDuration: cameraService.currentExposureDuration,
                aperture: cameraService.currentAperture
            )
            liveLuma = SmartSceneExposureEngine.estimateSceneLuminance(from: liveBuf)
            liveClipRatio = liveDecision.highlightClippingRatio
        } else {
            liveLuma = RealtimeHistogramEngine.shared.averageLuminance
            liveClipRatio = RealtimeHistogramEngine.shared.highlightClipRatio
        }

        // Khóa biên độ an toàn tuyệt đối chống cháy sáng: AI chỉ được phép nâng tối đa +0.2 EV và chỉ khi khung chưa có highlight clipping
        var safeEV = min(0.2, max(-0.8, bias))
        if safeEV > 0.0 && (liveClipRatio >= 0.008 || liveLuma >= 0.50) {
            safeEV = 0.0
        } else if safeEV < -0.6 && liveLuma < 0.18 {
            // Shadow Protection: Không dìm tối quá mức khi khung hình đã quá thiếu sáng
            safeEV = max(safeEV, -0.5)
        }
        safeEV = (safeEV * 10.0).rounded() / 10.0
        CameraLogger.checkpoint(
            "VM.applyPlannedEVBias",
            detail: String(format: "planned=%+.2f safe=%+.1f liveLuma=%.2f liveClip=%.3f", bias, safeEV, liveLuma, liveClipRatio),
            category: .capture
        )
        guard abs(safeEV) > 0.04 else { return }
        setExposure(safeEV)
        showHUDNotice(String(format: "Đã tinh chỉnh ánh sáng %+.1f EV (%@)", safeEV, plannedLightingScene))
    }

    public func lockAEAF(at normalizedPoint: CGPoint, devicePoint: CGPoint) {
        haptics.triggerSuccess()
        aeafLockPoint = normalizedPoint
        activeFocusSquarePoint = normalizedPoint
        isAEAFLocked = true
        isShowingSunSlider = true
        cameraService.lockFocusAndExposure(at: devicePoint)
        CameraLogger.info("[LOCK] DA KHOA AE/AF tai (\(String(format: "%.2f", normalizedPoint.x)), \(String(format: "%.2f", normalizedPoint.y)))", category: .capture)
    }

    public func unlockAEAF() {
        unlockHardTargetLock()
        guard isAEAFLocked else { return }
        haptics.triggerSelectionChange()
        isAEAFLocked = false
        manualFocusLockUntil = 0
        aeafLockPoint = nil
        isShowingSunSlider = false
        activeSunExposureBias = 0.0
        cameraService.unlockFocusAndExposure()
        withAnimation(.easeOut(duration: 0.25)) {
            self.activeFocusSquarePoint = nil
        }
        CameraLogger.info("[UNLOCK] DA MO KHOA AE/AF", category: .capture)
    }

    public func toggleFlash() {
        haptics.triggerSelectionChange()
        switch activeFlashMode {
        case .auto: activeFlashMode = .on
        case .on: activeFlashMode = .off
        case .off: activeFlashMode = .auto
        @unknown default: activeFlashMode = .auto
        }
    }

    public func selectRule(_ rule: CompositionRule) {
        haptics.triggerSelectionChange()
        withAnimation(.spring()) { activeCompositionRule = rule }
    }

    public func selectPreset(_ preset: FilmPreset) {
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut) {
            if preset == .standard {
                isFilmSimulationActive = false
                selectedFilmPreset = .standard
                selectedFilmCategory = .original
            } else {
                isFilmSimulationActive = true
                selectedFilmPreset = preset
                selectedFilmCategory = preset.category
            }
            if preset.isAIFullAuto {
                isAIFullColorEnabled = true
            } else {
                isAIFullColorEnabled = false
                currentAIColorParams = nil
                geminiColorRecipe = nil
            }
        }
    }

    public func toggleFilmSimulation() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) {
            isFilmSimulationActive.toggle()
            if !isFilmSimulationActive {
                isAIFullColorEnabled = false
            }
        }
    }

    public func toggleHorizonLock() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) {
            isHorizonLockEnabled.toggle()
        }
    }

    public func latestCameraPixelBuffer() -> CVPixelBuffer? {
        return frameProcessor.latestPixelBufferSnapshot()
    }

    public func disableFilmSimulation() {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) {
            isFilmSimulationActive = false
            isAIFullColorEnabled = false
        }
    }

    public func enableFilmSimulation(preset: FilmPreset? = nil) {
        haptics.triggerSelectionChange()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.75)) {
            isFilmSimulationActive = true
            if let p = preset, p != .standard {
                selectedFilmPreset = p
                selectedFilmCategory = p.category
            }
            isAIFullColorEnabled = false
        }
    }

    public func selectFilmCategory(_ category: FilmPresetCategory) {
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut) {
            selectedFilmCategory = category
        }
    }

    public func toggleAIFullColor() {
        haptics.triggerSelectionChange()
        withAnimation(.spring()) {
            isAIFullColorEnabled.toggle()
            if isAIFullColorEnabled {
                selectedFilmPreset = .aiFullAuto
                currentAIColorParams = geminiColorRecipe?.asAIColorParameters ?? detectedScene.aiFullColorParameters
            } else {
                selectedFilmPreset = .fujiPro400H
                currentAIColorParams = nil
            }
        }
    }

    public func toggleLivePhoto() {
        guard captureMode == .photo, pendingCaptureMode == nil,
              !isShutterPressing else { return }
        haptics.triggerSelectionChange()
        isLivePhotoEnabled.toggle()
        CameraLogger.info("Người dùng chuyển chế độ Live Photo: \(isLivePhotoEnabled ? "BẬT" : "TẮT")", category: .capture)
    }

    public func toggleVideoRecording() {
        if wantsVideoRecording {
            wantsVideoRecording = false
            haptics.triggerShutterClick()
            cameraService.stopRecordingVideo()
        } else {
            startVideoRecordingInternal()
        }
    }

    private func startVideoRecordingInternal() {
        guard captureMode.isVideo, pendingCaptureMode == nil,
              (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating, !isShutterPressing else { return }
        wantsVideoRecording = true
        if isWindowedZoomActive {
            lastRecordedVideoWindowedFocal = windowedZoomFocalLength
            lastRecordedVideoWindowedAspect = windowedZoomAspectRatio
            lastRecordedVideoWindowedBaseZoom = 1.0
            lastRecordedVideoWindowedCenter = windowedZoomNormalizedCenter
        } else {
            lastRecordedVideoWindowedFocal = nil
            lastRecordedVideoWindowedAspect = nil
            lastRecordedVideoWindowedBaseZoom = 1.0
            lastRecordedVideoWindowedCenter = CGPoint(x: 0.5, y: 0.5)
        }
        haptics.triggerShutterClick()
        cameraService.isHorizonLockActive = self.isHorizonLockEnabled
        cameraService.isSimulatedUltraWideActive = self.isSimulatedUltraWideActive
        cameraService.simulatedUltraWideFactor = self.simulatedUltraWideFactor
        let resolvedRecordingPreset: FilmPreset?
        if self.isFilmSimulationActive && self.selectedFilmPreset != .standard {
            resolvedRecordingPreset = self.selectedFilmPreset.isAIFullAuto
                ? (self.aiRecommendedPreset ?? self.detectedScene.recommendedFilter)
                : self.selectedFilmPreset
        } else {
            resolvedRecordingPreset = nil
        }
        cameraService.activeFilmPreset = resolvedRecordingPreset
        cameraService.activeFilmIntensity = Float(self.filmSimulationIntensity)
        cameraService.activeAIColorParams = self.currentAIColorParams
        cameraService.startRecordingVideo(codec: self.selectedVideoCodec)
    }

    private func updateVideoRecordingClock() {
        guard let start = videoRecordingStartTime, isRecordingVideo else { return }
        let elapsed = Date().timeIntervalSince(start)
        videoRecordedDurationSeconds = elapsed
        let totalSec = Int(elapsed)
        let hours = totalSec / 3600
        let minutes = (totalSec % 3600) / 60
        let seconds = totalSec % 60
        videoRecordingTimeString = String(format: "%02d:%02d:%02d", hours, minutes, seconds)

        // Ghi nhan keyframe quang hoc Windowed Zoom mượt mà theo thoi gian thuc
        if isWindowedZoomActive {
            recordWindowedKeyframeIfNeeded(timestamp: elapsed)
        }

        // Khi AI Video Director đang hoạt động và đang quay, tự động đếm nhịp và chuyển tâm mượt mà
        if isAIVideoDirectorActive, let guidance = activeVideoGuidance, !hasCompletedAllWaypoints {
            waypointElapsedSeconds += 0.25
            if currentActiveWaypointIndex < guidance.waypoints.count {
                let activeWaypoint = guidance.waypoints[currentActiveWaypointIndex]
                if waypointElapsedSeconds >= activeWaypoint.recommendedDuration {
                    advanceWaypoint()
                }
            }
        }
    }

    // MARK: - AI Video Cinematography Director Actions

    public func requestAIVideoCinematographyGuidance() {
        guard captureMode.isVideo, pendingCaptureMode == nil,
              isCameraReady, !isCameraHibernating else { return }
        videoDirectorGeneration &+= 1
        let generation = videoDirectorGeneration
        videoDirectorTimeoutTask?.cancel()
        videoDirectorTimeoutTask = nil
        videoGuidanceRequest?.cancel()
        videoGuidanceRequest = nil
        haptics.triggerSelectionChange()
        isAIVideoDirectorActive = true
        isAIVideoDirectorAnalyzing = true
        activeVideoGuidance = nil
        currentActiveWaypointIndex = 0
        videoDirectorError = nil
        hasCompletedAllWaypoints = false
        waypointElapsedSeconds = 0.0

        let subjectRect = detectedSubjectRects.first ?? detectedFaceRects.first
        let faceRects = detectedFaceRects
        let lookDir = latestSubjectDetectionResult?.lookingDirection ?? .zero
        let scene = detectedScene
        let fallback = GeminiService.generateLocalVideoGuidance(
            sceneContext: scene,
            subjectRect: subjectRect,
            faceRects: faceRects,
            lookingDirection: lookDir
        )

        // Video data delivery is disabled during movie recording, so use the
        // last measured scene instead of waiting for a frame that cannot arrive.
        guard recordingState == .idle, !wantsVideoRecording,
              useGeminiForAnalysis, geminiService.hasAPIKey else {
            applyVideoGuidance(fallback)
            return
        }

        videoDirectorTimeoutTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            guard let self, self.videoDirectorGeneration == generation,
                  self.isAIVideoDirectorActive, self.isAIVideoDirectorAnalyzing else { return }
            self.videoDirectorError = "Phân tích video quá thời gian; dùng hướng dẫn trên máy."
            self.applyVideoGuidance(fallback)
        }

        visionEngine.captureImmediateFrame { [weak self] cgImg in
            guard let self, self.videoDirectorGeneration == generation,
                  self.isAIVideoDirectorActive, self.isAIVideoDirectorAnalyzing else { return }
            guard let image = cgImg else {
                self.applyVideoGuidance(fallback)
                return
            }

            self.videoGuidanceRequest = self.geminiService.analyzeVideoCinematography(
                image: image,
                sceneContext: scene,
                subjectRect: subjectRect,
                faceRects: faceRects,
                lookingDirection: lookDir
            ) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.videoDirectorGeneration == generation,
                          self.isAIVideoDirectorActive, self.isAIVideoDirectorAnalyzing else { return }
                    switch result {
                    case .success(let guidance):
                        self.applyVideoGuidance(guidance)
                    case .failure(let err):
                        self.videoDirectorError = err.localizedDescription
                        self.applyVideoGuidance(fallback)
                    }
                }
            }
        }
    }

    private func applyVideoGuidance(_ guidance: AIVideoDirectorGuidance) {
        videoDirectorTimeoutTask?.cancel()
        videoDirectorTimeoutTask = nil
        videoGuidanceRequest?.cancel()
        videoGuidanceRequest = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
            self.activeVideoGuidance = guidance
            self.isAIVideoDirectorAnalyzing = false
            self.currentActiveWaypointIndex = 0
            self.hasCompletedAllWaypoints = false
            self.waypointElapsedSeconds = 0.0
        }
        self.haptics.triggerMagneticSnap()

        let safeGuidanceZoom = max(1.0, guidance.suggestedZoom)
        if self.isAutoZoomEnabled && safeGuidanceZoom > 1.05 && abs(safeGuidanceZoom - self.displayZoom) > 0.10 {
            self.cameraService.applyUnifiedDisplayZoom(
                safeGuidanceZoom,
                source: .auto,
                smooth: true,
                allowPhysicalSwitch: true,
                reason: "VideoDirector.guidance"
            )
        }
    }

    public func selectWaypoint(index: Int) {
        guard let guidance = activeVideoGuidance, index >= 0, index < guidance.waypoints.count else { return }
        haptics.triggerSelectionChange()
        withAnimation(.easeInOut(duration: 0.25)) {
            currentActiveWaypointIndex = index
            waypointElapsedSeconds = 0.0
        }
    }

    public func advanceWaypoint() {
        guard let guidance = activeVideoGuidance else { return }
        let nextIndex = currentActiveWaypointIndex + 1
        if nextIndex < guidance.waypoints.count {
            haptics.triggerMagneticSnap()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                currentActiveWaypointIndex = nextIndex
                waypointElapsedSeconds = 0.0
            }
        } else {
            haptics.triggerShutterClick()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                hasCompletedAllWaypoints = true
            }
        }
    }

    public func dismissAIVideoDirector() {
        videoDirectorGeneration &+= 1
        videoDirectorTimeoutTask?.cancel()
        videoDirectorTimeoutTask = nil
        videoGuidanceRequest?.cancel()
        videoGuidanceRequest = nil
        haptics.triggerLight()
        withAnimation(.easeInOut(duration: 0.25)) {
            isAIVideoDirectorActive = false
            isAIVideoDirectorAnalyzing = false
            activeVideoGuidance = nil
            currentActiveWaypointIndex = 0
            hasCompletedAllWaypoints = false
            videoDirectorError = nil
            waypointElapsedSeconds = 0.0
        }
    }


    // MARK: - Smart Autofocus & Exposure Control (Apple Camera App Style)

    private func handleSubjectAreaChanged() {
        let now = CACurrentMediaTime()
        guard now >= ignoreSubjectAreaChangeUntil else { return }
        guard !(captureMode.isVideo && isProVideoModeEnabled && (!proVideoService.isAutoFocus || proVideoService.isFocusLocked)) else { return }
        guard captureMode != .proVideo || proVideoService.isAutoFocus else { return }
        guard now >= manualFocusLockUntil, !isAEAFLocked else { return }
        guard now - lastForcedResetTime >= 1.5 else {
            return
        }
        lastForcedResetTime = now

        // Cảnh vật hoặc chủ thể di chuyển -> Tự động trả về tâm và lấy nét liên tục chuẩn Apple Camera
        if showTargetCircle, let target = currentTargetPoint {
            applyFocusAndExposure(to: target, source: .aiTarget, force: false, showUI: false)
        } else {
            smoothedSmartFocusPoint = CGPoint(x: 0.5, y: 0.5)
            lastFocusPoint = CGPoint(x: 0.5, y: 0.5)
            activeSunExposureBias = 0.0
            cameraService.resetFocusAndExposureToCenter(resetExposureBias: true)
            activeFocusSquarePoint = nil
            isShowingSunSlider = false
        }
    }

    private func handleSmartFocusCalculated(point: CGPoint, type: SmartFocusType) {
        let now = CACurrentMediaTime()
        guard !(captureMode.isVideo && isProVideoModeEnabled && (!proVideoService.isAutoFocus || proVideoService.isFocusLocked)) else { return }
        guard captureMode != .proVideo || proVideoService.isAutoFocus else { return }
        guard now >= manualFocusLockUntil, !isAEAFLocked else { return }

        // 1. Ưu tiên số 1: Nếu AI đã khóa mục tiêu target (vòng tròn vàng), luôn lấy nét vào target
        if showTargetCircle, let target = currentTargetPoint {
            smoothedSmartFocusPoint = CGPoint(
                x: focusEMAAlpha * target.x + (1.0 - focusEMAAlpha) * smoothedSmartFocusPoint.x,
                y: focusEMAAlpha * target.y + (1.0 - focusEMAAlpha) * smoothedSmartFocusPoint.y
            )
            guard now - lastSmartFocusExposureTime >= 0.18 else { return }
            applyFocusAndExposure(to: smoothedSmartFocusPoint, source: .aiTarget, force: false, showUI: false)
            return
        }

        // 2. Chế độ rảnh (chưa khóa target):
        if type == .center {
            if hypot(lastFocusPoint.x - 0.5, lastFocusPoint.y - 0.5) > 0.12 && now - lastSmartFocusExposureTime >= 2.0 {
                smoothedSmartFocusPoint = CGPoint(x: 0.5, y: 0.5)
                applyFocusAndExposure(to: smoothedSmartFocusPoint, source: .center, force: false, showUI: false)
            }
            return
        }

        // Lọc nhiễu cho .face và .salientObject: chỉ đổi điểm khi vật được phát hiện ổn định
        if let pending = pendingSmartFocusPoint {
            let dist = hypot(point.x - pending.x, point.y - pending.y)
            if dist < 0.06 {
                pendingSmartFocusStableCount += 1
            } else {
                pendingSmartFocusPoint = point
                pendingSmartFocusStableCount = 0
                return
            }
        } else {
            pendingSmartFocusPoint = point
            pendingSmartFocusStableCount = 0
            return
        }

        // Khi ở chế độ rảnh (chưa khóa AI target), chỉ tự động lấy nét nhẹ theo khuôn mặt rõ ràng;
        // KHÔNG gọi lặp lại trên .salientObject mỗi 1.1s để tránh làm ISP đổi điểm lấy nét/đo sáng gây nháy sáng ngoài trời!
        if aiSessionState == .idle && type == .salientObject {
            return
        }

        let requiredCooldown: TimeInterval = (type == .face) ? 0.85 : 1.6
        guard pendingSmartFocusStableCount >= 2, now - lastSmartFocusExposureTime >= requiredCooldown else { return }

        smoothedSmartFocusPoint = CGPoint(
            x: focusEMAAlpha * point.x + (1.0 - focusEMAAlpha) * smoothedSmartFocusPoint.x,
            y: focusEMAAlpha * point.y + (1.0 - focusEMAAlpha) * smoothedSmartFocusPoint.y
        )
        applyFocusAndExposure(to: smoothedSmartFocusPoint, source: type, force: false, showUI: false)
    }

    public func triggerFocusSquareAnimation(at point: CGPoint) {
        withAnimation(.easeOut(duration: 0.15)) {
            self.activeFocusSquarePoint = point
        }
        focusSquareHideTask?.cancel()
        focusSquareHideTask = Task {
            while true {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { return }
                let timeSinceLastAdjust = CACurrentMediaTime() - self.lastUserSunAdjustTime
                if timeSinceLastAdjust >= 1.5 {
                    break
                }
            }
            await MainActor.run {
                if !self.isAEAFLocked && self.activeFocusSquarePoint == point {
                    withAnimation(.easeIn(duration: 0.3)) {
                        self.activeFocusSquarePoint = nil
                        self.isShowingSunSlider = false
                    }
                }
            }
        }
    }

    // MARK: - Chạm Lấy Nét & Khóa AE/AF (iPhone Camera Standard)
    public func userDidTapToFocus(at normalizedPoint: CGPoint, devicePoint: CGPoint? = nil) {
        unlockHardTargetLock()
        guard aiSessionState != .capturing, !isCameraHibernating else { return }
        if isAEAFLocked {
            unlockAEAF()
            return
        }

        // Che do Camera thuong: Cham vao man hinh CHI goi co che lay net/do sang native
        // Tuyet doi KHONG gan toa do, khong ve them hoac pin target tai day.
        haptics.triggerSelectionChange()
        if (captureMode == .proVideo || (captureMode.isVideo && isProVideoModeEnabled)) && !proVideoService.isAutoFocus {
            proVideoService.setAutoFocus(true)
        }
        activeSunExposureBias = 0.0
        smoothedSmartFocusPoint = normalizedPoint
        let now = CACurrentMediaTime()
        manualFocusLockUntil = now + manualFocusCooldown
        ignoreSubjectAreaChangeUntil = now + manualFocusCooldown
        lastFocusPoint = normalizedPoint
        activeFocusSquarePoint = normalizedPoint
        isShowingSunSlider = true

        let devPoint = devicePoint ?? CameraService.convertUIPointToDevicePoint(normalizedPoint, isFrontCamera: isFrontCamera)
        cameraService.focusAndExpose(at: devPoint, resetExposureBias: true)
        triggerFocusSquareAnimation(at: normalizedPoint)
    }

    public func userDidLongPressToLockAEAF(at normalizedPoint: CGPoint) {
        let devPoint = CameraService.convertUIPointToDevicePoint(normalizedPoint, isFrontCamera: isFrontCamera)
        lockAEAF(at: normalizedPoint, devicePoint: devPoint)
    }

    public func adjustSunExposureBias(delta: Float) {
        lastUserSunAdjustTime = CACurrentMediaTime()
        manualFocusLockUntil = max(manualFocusLockUntil, lastUserSunAdjustTime + manualFocusCooldown)
        let newBias = max(-2.0, min(2.0, activeSunExposureBias + delta))
        activeSunExposureBias = newBias
        setExposure(newBias)
    }

    // MARK: - Gyro Calibration API
    public func applyGyroCalibration(rollOffset: Double, pitchOffset: Double) {
        self.gyroRollOffsetDegrees = rollOffset
        self.gyroPitchOffsetDegrees = pitchOffset
        self.lastGyroCalibrationDate = Date()
        DeviceMotionService.shared.recalibrateBaselines()
        SpatialTrackingEngine.shared.stopTracking()
        self.haptics.triggerSuccess()
        CameraLogger.info("Đã áp dụng hiệu chuẩn Gyro mới: RollOffset=\(String(format: "%.2f", rollOffset))°, PitchOffset=\(String(format: "%.2f", pitchOffset))°", category: .motion)
    }

    public func resetGyroCalibration() {
        self.gyroRollOffsetDegrees = 0.0
        self.gyroPitchOffsetDegrees = 0.0
        self.lastGyroCalibrationDate = nil
        UserDefaults.standard.removeObject(forKey: "gyroRollOffsetDegrees")
        UserDefaults.standard.removeObject(forKey: "gyroPitchOffsetDegrees")
        UserDefaults.standard.removeObject(forKey: "lastGyroCalibrationDate")
        DeviceMotionService.shared.recalibrateBaselines()
        SpatialTrackingEngine.shared.stopTracking()
        self.haptics.triggerSelectionChange()
        CameraLogger.info("Đã đặt lại thông số Gyro calibration về mặc định 0.0°", category: .motion)
    }

    public func applyFocusAndExposure(to point: CGPoint, source: SmartFocusType, force: Bool = false, showUI: Bool = false) {
        guard !(captureMode.isVideo && isProVideoModeEnabled && (!proVideoService.isAutoFocus || proVideoService.isFocusLocked)) else { return }
        guard captureMode != .proVideo || proVideoService.isAutoFocus else { return }
        guard point.x.isFinite, point.y.isFinite else { return }
        let dx = point.x - lastFocusPoint.x
        let dy = point.y - lastFocusPoint.y
        let dist = sqrt(dx * dx + dy * dy)

        let threshold: CGFloat = (source == .face || source == .aiTarget) ? 0.02 : 0.04
        if dist > threshold || force {
            let now = CACurrentMediaTime()
            lastFocusPoint = point
            lastSmartFocusExposureTime = now
            ignoreSubjectAreaChangeUntil = now + 1.8
            cameraService.setSmartFocusAndExposure(at: point, focusType: source)
            if showUI && !captureMode.isVideo && !isRecordingVideo {
                triggerFocusSquareAnimation(at: point)
            }
        }
    }


    // MARK: - Manual Shutter Click & Self-Timer
    public func cycleCaptureTimer() {
        switch captureTimerSeconds {
        case 0: captureTimerSeconds = 3
        case 3: captureTimerSeconds = 10
        default: captureTimerSeconds = 0
        }
    }

    public func cycleAspectRatio() {
        switch windowedZoomAspectRatio {
        case .ratio3_4: windowedZoomAspectRatio = .ratio1_1
        case .ratio1_1: windowedZoomAspectRatio = .ratio16_9
        case .ratio16_9: windowedZoomAspectRatio = .ratio3_4
        }
    }

    public func cycleVideoInfoFrameStyle() {
        switch videoInfoFrameStyle {
        case .off: videoInfoFrameStyle = .cinemaBottomBar
        case .cinemaBottomBar: videoInfoFrameStyle = .galleryMatteFrame
        case .galleryMatteFrame: videoInfoFrameStyle = .hudTelemetry
        case .hudTelemetry: videoInfoFrameStyle = .off
        }
    }

    // MARK: - Video Windowed Zoom Keyframe Tracking & Smooth Hermite Interpolation
    public func recordWindowedKeyframeIfNeeded(timestamp: TimeInterval) {
        guard isRecordingVideo, isWindowedZoomActive else { return }
        lastRecordedVideoWindowedFocal = windowedZoomFocalLength
        lastRecordedVideoWindowedAspect = windowedZoomAspectRatio
        lastRecordedVideoWindowedBaseZoom = 1.0
        lastRecordedVideoWindowedCenter = windowedZoomNormalizedCenter
        let kf = WindowedZoomKeyframe(
            timestamp: timestamp,
            focalLength: windowedZoomFocalLength,
            normalizedCenter: windowedZoomNormalizedCenter,
            baseOpticalZoom: 1.0,
            aspectRatio: windowedZoomAspectRatio
        )
        // Tranh ghi trung keyframe qua gan nhau (< 0.03s -> ~30Hz mượt mà khi lia cửa sổ)
        if let last = recordedVideoWindowedKeyframes.last, (timestamp - last.timestamp) < 0.03 {
            recordedVideoWindowedKeyframes[recordedVideoWindowedKeyframes.count - 1] = kf
        } else {
            recordedVideoWindowedKeyframes.append(kf)
        }
    }

    public func recordWindowedKeyframeFromLiveGesture() {
        guard isRecordingVideo, isWindowedZoomActive else { return }
        let elapsed = videoRecordingStartTime.map { Date().timeIntervalSince($0) } ?? videoRecordedDurationSeconds
        recordWindowedKeyframeIfNeeded(timestamp: max(0.0, elapsed))
    }

    nonisolated public static func interpolateKeyframe(
        at time: TimeInterval,
        keyframes: [WindowedZoomKeyframe],
        fallback: WindowedZoomKeyframe
    ) -> WindowedZoomKeyframe {
        guard !keyframes.isEmpty else { return fallback }

        if time <= keyframes.first!.timestamp {
            return keyframes.first!
        }
        if time >= keyframes.last!.timestamp {
            return keyframes.last!
        }

        var lo = 0
        var hi = keyframes.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if keyframes[mid].timestamp <= time {
                lo = mid
            } else {
                hi = mid
            }
        }
        let idx = lo

        let k0 = keyframes[idx]
        let k1 = keyframes[min(idx + 1, keyframes.count - 1)]
        let dt = k1.timestamp - k0.timestamp
        if dt <= 0.001 {
            return k0
        }

        let t = max(0.0, min(1.0, (time - k0.timestamp) / dt))
        // Hermite smoothstep cho chuyển động lia khung ngắm như gimbal điện ảnh
        let smoothT = t * t * (3.0 - 2.0 * t)

        let interpFocal = k0.focalLength + (k1.focalLength - k0.focalLength) * smoothT
        let interpCenterX = k0.normalizedCenter.x + (k1.normalizedCenter.x - k0.normalizedCenter.x) * CGFloat(smoothT)
        let interpCenterY = k0.normalizedCenter.y + (k1.normalizedCenter.y - k0.normalizedCenter.y) * CGFloat(smoothT)
        let interpBaseZoom = k0.baseOpticalZoom + (k1.baseOpticalZoom - k0.baseOpticalZoom) * CGFloat(smoothT)

        return WindowedZoomKeyframe(
            timestamp: time,
            focalLength: interpFocal,
            normalizedCenter: CGPoint(x: interpCenterX, y: interpCenterY),
            baseOpticalZoom: interpBaseZoom,
            aspectRatio: k0.aspectRatio
        )
    }

    public func interpolatedWindowedState(at time: TimeInterval) -> WindowedZoomKeyframe {
        let fallback = WindowedZoomKeyframe(
            timestamp: time,
            focalLength: lastRecordedVideoWindowedFocal ?? windowedZoomFocalLength,
            normalizedCenter: lastRecordedVideoWindowedCenter,
            baseOpticalZoom: lastRecordedVideoWindowedBaseZoom,
            aspectRatio: lastRecordedVideoWindowedAspect ?? windowedZoomAspectRatio
        )
        return Self.interpolateKeyframe(at: time, keyframes: recordedVideoWindowedKeyframes, fallback: fallback)
    }

    public func startCountdownTimer() {
        countdownTimer?.invalidate()
        countdownSecondsRemaining = captureTimerSeconds
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            DispatchQueue.main.async {
                guard let self = self else {
                    timer.invalidate()
                    return
                }
                if self.countdownSecondsRemaining > 1 {
                    self.countdownSecondsRemaining -= 1
                    let tick = UIImpactFeedbackGenerator(style: .light)
                    tick.impactOccurred()
                } else {
                    timer.invalidate()
                    self.countdownTimer = nil
                    self.countdownSecondsRemaining = 0
                    let finish = UINotificationFeedbackGenerator()
                    finish.notificationOccurred(.success)
                    self.performDirectPhotoCapture()
                }
            }
        }
    }

    public func cancelCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSecondsRemaining = 0
    }

    public func takePhotoManual() {
        if captureMode.isVideo {
            toggleVideoRecording()
            return
        }
        if countdownSecondsRemaining > 0 {
            cancelCountdownTimer()
            return
        }
        if captureTimerSeconds > 0 {
            startCountdownTimer()
            return
        }
        performDirectPhotoCapture()
    }

    public func performDirectPhotoCapture() {
        if isDirectRAWEnabled && !captureMode.isVideo && !isPhotoboothModeActive {
            performDirectRAWPhotoCapture()
            return
        }
        performStandardDirectPhotoCapture()
    }

    private func performStandardDirectPhotoCapture() {
        guard (isCameraReady || isDualCameraActive || cameraService.isAnySessionRunning),
              !isCameraHibernating, pendingCaptureMode == nil,
              recordingState == .idle,
              !isShutterPressing, aiSessionState != .capturing else { return }
        if aiSessionState == .analyzing { cancelAISession() }
        pinZoomPlanTask?.cancel()
        isPreparingPinZoom = false
        zoomVerificationTask?.cancel()
        if zoomAwaitingVerification || zoomFallbackAfter.isFinite { cameraService.cancelZoomRamp() }
        zoomAwaitingVerification = false
        isRevealingZoomTarget = false
        autoCaptureTask?.cancel()
        autoCaptureTask = nil
        isPerfectAlignment = false
        stateBeforeCapture = aiSessionState
        visionEngine.stopTrackingObject()
        SpatialTrackingEngine.shared.stopTracking()

        // Cho phép chụp thủ công bất kỳ lúc nào (ngay cả khi chưa bật AI hoặc AI đã hoàn tất)

        withAnimation {
            aiSessionState = .capturing
            isShutterPressing = true
        }

        captureNativePhoto(highResolution: isSuperResolutionRAWEnabled || isWindowedZoomActive)
    }

    private struct PhotoProcessingSettings {
        let preset: FilmPreset
        let scene: DetectedSceneType
        let rule: CompositionRule
        let params: AIColorParameters?
        let applyFilm: Bool
        let crop: Bool
        let focalLength: Double
        let aspect: WindowedZoomAspectRatio
        let score: Double
        let baseOpticalZoom: CGFloat
        let isSimulatedUltraWide: Bool
        let simulatedUltraWideFactor: CGFloat
        let windowCenter: CGPoint
        let filmIntensity: Float
        let isHorizonLock: Bool
        let isMasterWatermark: Bool
        let watermarkDevice: String
        let watermarkTheme: WatermarkTheme
        let watermarkLogo: WatermarkLogoStyle
        let watermarkCustomLogo: UIImage?
        let captureDisplayZoom: CGFloat
        let isScreenCleanLive: Bool
    }

    private struct QueuedPhotoCapture {
        let sequenceID: UInt64
        let settings: PhotoProcessingSettings
    }
    private var pendingPhotoCaptureQueue: [QueuedPhotoCapture] = []
    private var activePhotoCaptureSequenceID: UInt64 = 0

    @discardableResult
    private func enqueuePhotoCaptureSettings() -> UInt64 {
        activePhotoCaptureSequenceID &+= 1
        let seq = activePhotoCaptureSequenceID
        pendingPhotoCaptureQueue.append(
            QueuedPhotoCapture(sequenceID: seq, settings: currentPhotoProcessingSettings())
        )
        return seq
    }

    private func removeQueuedPhotoCapture(sequenceID: UInt64) {
        if let idx = pendingPhotoCaptureQueue.firstIndex(where: { $0.sequenceID == sequenceID }) {
            pendingPhotoCaptureQueue.remove(at: idx)
        }
    }

    private func currentPhotoProcessingSettings() -> PhotoProcessingSettings {
        let hasActivePreset = isFilmSimulationActive || isAIFullColorEnabled || selectedFilmPreset != .standard
        let preset: FilmPreset
        if !hasActivePreset {
            preset = .standard
        } else {
            preset = selectedFilmPreset.isAIFullAuto ?
                (aiRecommendedPreset ?? detectedScene.recommendedFilter) : selectedFilmPreset
        }
        let apply = hasActivePreset
        return PhotoProcessingSettings(preset: preset, scene: detectedScene, rule: activeCompositionRule,
            params: isAIFullColorEnabled ?
                (geminiColorRecipe?.asAIColorParameters ?? currentAIColorParams ?? detectedScene.aiFullColorParameters) : nil,
            applyFilm: apply, crop: isWindowedZoomActive && !isPhotoboothModeActive, focalLength: windowedZoomFocalLength,
            aspect: windowedZoomAspectRatio,
            score: stateBeforeCapture == .alignmentPerfect ? 1 : (framingResult?.alignmentScore ?? 0.8),
            baseOpticalZoom: isWindowedZoomActive ? 1.0 : displayZoom,
            isSimulatedUltraWide: isSimulatedUltraWideActive,
            simulatedUltraWideFactor: simulatedUltraWideFactor,
            windowCenter: windowedZoomNormalizedCenter,
            filmIntensity: Float(filmSimulationIntensity),
            isHorizonLock: isHorizonLockEnabled && !isPhotoboothModeActive,
            isMasterWatermark: isMasterWatermarkEnabled,
            watermarkDevice: masterWatermarkDeviceName,
            watermarkTheme: masterWatermarkTheme,
            watermarkLogo: masterWatermarkLogoStyle,
            watermarkCustomLogo: masterWatermarkCustomLogoImage,
            captureDisplayZoom: displayZoom,
            isScreenCleanLive: isScreenCleanLiveModeEnabled && !isPhotoboothModeActive)
    }

    private func captureNativePhoto(highResolution: Bool) {
        let effectiveHighRes = highResolution && !isLivePhotoEnabled
        if shouldActivateScreenFlash {
            activateScreenFlash { [weak self] in
                guard let self else { return }
                self.executeNativePhotoCapture(highResolution: effectiveHighRes)
            }
        } else {
            executeNativePhotoCapture(highResolution: effectiveHighRes)
        }
    }

    private func executeNativePhotoCapture(highResolution: Bool) {
        photoCapturePhase = .preparing
        hasTriggeredInstantShutterForCurrentCapture = false
        _ = enqueuePhotoCaptureSettings()
        cameraService.setPhotoboothHorizonRotation(
            enabled: isPhotoboothModeActive,
            fallbackAngle: isPhotoboothModeActive
                ? photoboothPhysicalOrientation.captureVideoRotationAngle(isFrontCamera: isFrontCamera)
                : 90
        )
        cameraService.capturePhoto(
            isDNG: selectedPhotoFormat == .dng && !isPhotoboothModeActive,
            isHEIF: true,
            highResolution: highResolution && !isPhotoboothModeActive
        )
    }

    private func activateScreenFlash(completion: @escaping @MainActor () -> Void) {
        if previousScreenBrightness == nil {
            previousScreenBrightness = UIScreen.main.brightness
        }
        withAnimation(.easeIn(duration: 0.10)) {
            isScreenFlashOverlayVisible = true
        }
        UIScreen.main.brightness = 1.0

        // Arm safety watchdog to prevent stuck brightness in any unexpected scenario
        screenFlashWatchdogTask?.cancel()
        screenFlashWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3 giay timeout du phong
            guard !Task.isCancelled else { return }
            self?.deactivateScreenFlash()
        }

        // Thoi gian on dinh phoi sang (AE settle) cho cam truoc duoi nguon sang man hinh (~200ms)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self else { return }
            guard self.isScreenFlashOverlayVisible else {
                self.isAwaitingPhotoboothShot = false
                self.isPhotoboothShotProcessing = false
                if self.isShutterPressing || self.aiSessionState == .capturing {
                    self.isShutterPressing = false
                    self.unlockHardTargetLock()
                    if self.aiSessionState == .capturing {
                        withAnimation {
                            self.aiSessionState = self.stateBeforeCapture == .done ? .done : .idle
                        }
                    }
                    self.allowsAutoCaptureForCurrentTarget = true
                    self.applyPendingCaptureModeIfPossible()
                }
                return
            }
            completion()
        }
    }

    public func deactivateScreenFlash() {
        screenFlashWatchdogTask?.cancel()
        screenFlashWatchdogTask = nil
        guard isScreenFlashOverlayVisible || previousScreenBrightness != nil else { return }

        withAnimation(.easeOut(duration: 0.18)) {
            isScreenFlashOverlayVisible = false
        }
        if let previous = previousScreenBrightness {
            UIScreen.main.brightness = previous
            previousScreenBrightness = nil
        }
    }

    private nonisolated static let windowedSharpnessCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true,
        .cacheIntermediates: false
    ])

    /// Giữ nguyên 100% pixel gốc, độ nét tự nhiên và không gian màu gốc (Display P3 / sRGB) của ảnh cắt Windowed Zoom:
    /// không áp Denoise, Lanczos upscale, UnsharpMask, SharpenLuminance hay tăng Contrast/đổi profile màu.
    private nonisolated static func enhanceWindowedZoomCropSharpness(_ image: CGImage, focalLength: Double) -> CGImage {
        _ = focalLength
        return image
    }

    /// Encodes only edited, already-upright pixels. Unedited captures and DNG
    /// bypass this function and retain the camera's file, profile and metadata.
    private nonisolated static func encodeRenderedPhoto(_ image: CGImage,
        sourceData: Data?, format: PhotoSaveFormat, overrideMetadata: [String: Any]? = nil,
        livePhotoAssetIdentifier: String? = nil) -> Data? {
        var metadata: [String: Any] = overrideMetadata ?? [:]
        if metadata.isEmpty, let data = sourceData, !SuperResolutionRAWEngine.isDNGData(data),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            metadata = properties
        }
        if let assetID = livePhotoAssetIdentifier, !assetID.isEmpty {
            var makerApple = (metadata[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
            makerApple["17"] = assetID
            metadata[kCGImagePropertyMakerAppleDictionary as String] = makerApple
        }
        metadata[kCGImagePropertyOrientation as String] = 1
        metadata[kCGImagePropertyPixelWidth as String] = image.width
        metadata[kCGImagePropertyPixelHeight as String] = image.height
        var tiff = (metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        metadata[kCGImagePropertyTIFFDictionary as String] = tiff
        var exif = (metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = image.width
        exif[kCGImagePropertyExifPixelYDimension as String] = image.height
        metadata[kCGImagePropertyExifDictionary as String] = exif
        metadata[kCGImageDestinationLossyCompressionQuality as String] = 0.96
        let preferredType = (format == .jpeg) ? UTType.jpeg : UTType.heic
        let result = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(result as CFMutableData, preferredType.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return result as Data
            }
        }
        // Hardware safety fallback only if HEIC destination is unavailable on a stripped environment
        if preferredType != .jpeg {
            let fallback = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(fallback as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
                if CGImageDestinationFinalize(destination) {
                    return fallback as Data
                }
            }
        }
        return nil
    }

    @discardableResult
    public nonisolated static func saveRawFileToAppSandbox(data: Data, filename: String) -> URL? {
        guard let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let rawDirectory = documentsURL.appendingPathComponent("RAW", isDirectory: true)
        do {
            if !FileManager.default.fileExists(atPath: rawDirectory.path) {
                try FileManager.default.createDirectory(at: rawDirectory, withIntermediateDirectories: true, attributes: nil)
            }
            let destinationURL = rawDirectory.appendingPathComponent(filename)
            try data.write(to: destinationURL, options: .atomic)
            CameraLogger.success("Lưu tệp RAW DNG nguyên bản vào ứng dụng: \(destinationURL.path)", category: .capture)
            return destinationURL
        } catch {
            CameraLogger.error("Lỗi lưu tệp RAW vào sandbox ứng dụng: \(error.localizedDescription)", category: .capture)
            return nil
        }
    }

    public func savePhotoToLibrary(_ item: CapturedPhotoItem, completion: ((Bool) -> Void)? = nil) {
        let saveOriginal = isSaveOriginalPhotoEnabled && !item.preservesOriginalFile && item.saveFormat != .dng
        let access: PHAccessLevel = .readWrite
        PHPhotoLibrary.requestAuthorization(for: access) { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized || status == .limited else {
                    self.saveErrorMessage = "Chưa cấp quyền lưu ảnh vào Photos. Bạn có thể thử lưu lại trong Chi tiết ảnh."
                    completion?(false)
                    return
                }
                let resources = await Task.detached(priority: .userInitiated) { () -> (Data, Data?)? in
                    if item.saveFormat == .dng {
                        guard let data = item.rawPhotoData, SuperResolutionRAWEngine.isDNGData(data)
                        else { return nil }
                        if item.rawLocalFileURL == nil {
                            let filename = "AlignAI_RAW_\(item.id.uuidString).dng"
                            _ = Self.saveRawFileToAppSandbox(data: data, filename: filename)
                        }
                        return (data, nil)
                    }
                    let mainData = (item.preservesOriginalFile ? item.rawPhotoData : nil) ??
                        item.processedCompanionData ??
                        Self.encodeRenderedPhoto(item.processedImage, sourceData: item.rawPhotoData,
                                                 format: item.saveFormat) ??
                        item.rawPhotoData
                    guard let mainData else { return nil }
                    let originalData = saveOriginal ? (item.rawPhotoData ??
                        Self.encodeRenderedPhoto(item.originalImage, sourceData: nil,
                                                 format: item.saveFormat)) : nil
                    return (mainData, originalData)
                }.value
                guard let (mainData, originalData) = resources else {
                    self.saveErrorMessage = item.saveFormat == .dng ?
                        "Không có dữ liệu DNG hợp lệ. Ảnh RAW chưa được lưu." : "Không thể mã hóa ảnh để lưu."
                    completion?(false)
                    return
                }
                let type = item.saveFormat == .dng ? (UTType(filenameExtension: "dng") ?? .rawImage) :
                    (item.saveFormat == .jpeg ? UTType.jpeg : UTType.heic)
                let filename = "AlignAI_\(item.id.uuidString).\(item.saveFormat == .dng ? "dng" : (item.saveFormat == .jpeg ? "jpg" : "heic"))"
                PHPhotoLibrary.shared().performChanges({
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.uniformTypeIdentifier = type.identifier
                    options.originalFilename = filename
                    // DNG bytes are passed directly, without creating a UIImage.
                    request.addResource(with: .photo, data: mainData, options: options)
                    if item.saveFormat == .dng {
                        // Đính kèm .alternatePhoto (HEIF companion) cho ảnh RAW trong Apple Photos,
                        // tự nhận diện đúng UTI thực tế của dữ liệu companion (HEIC hoặc JPEG fallback).
                        let companionData = item.processedCompanionData ??
                            Self.encodeRenderedPhoto(item.originalImage, sourceData: nil, format: .heif)
                        if let companion = companionData {
                            let companionType = RAWCaptureCapabilityEngine.detectCompanionImageType(data: companion)
                            let previewOptions = PHAssetResourceCreationOptions()
                            previewOptions.uniformTypeIdentifier = companionType.utTypeIdentifier
                            previewOptions.originalFilename = "AlignAI_\(item.id.uuidString)_preview.\(companionType.fileExtension)"
                            request.addResource(with: .alternatePhoto, data: companion, options: previewOptions)
                        }
                    }
                    if item.saveFormat != .dng, let movie = item.livePhotoMovieURL,
                       FileManager.default.fileExists(atPath: movie.path) {
                        let movieOptions = PHAssetResourceCreationOptions()
                        movieOptions.shouldMoveFile = false
                        request.addResource(with: .pairedVideo, fileURL: movie, options: movieOptions)
                    }
                    if let originalData {
                        let original = PHAssetCreationRequest.forAsset()
                        original.addResource(with: .photo, data: originalData, options: nil)
                    }

                    // Tự động thêm vào Album "Align Studio" trong Apple Photos
                    let albumTitle = "Align Studio"
                    let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                    var targetAlbum: PHAssetCollection? = nil
                    collections.enumerateObjects { col, _, stop in
                        if col.localizedTitle == albumTitle || col.localizedTitle == "AlignAI Studio" {
                            targetAlbum = col
                            stop.pointee = true
                        }
                    }
                    if let album = targetAlbum {
                        if let albumChange = PHAssetCollectionChangeRequest(for: album),
                           let placeholder = request.placeholderForCreatedAsset {
                            albumChange.addAssets([placeholder] as NSArray)
                        }
                    } else {
                        let albumChange = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
                        if let placeholder = request.placeholderForCreatedAsset {
                            albumChange.addAssets([placeholder] as NSArray)
                        }
                    }
                }) { [weak self] success, error in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if success {
                            self.saveErrorMessage = nil
                            self.latestAlbumThumbnail = UIImage(cgImage: item.processedImage)
                            if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
                               PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
                                self.loadLatestPhotoFromAlbum()
                            }
                        } else {
                            self.saveErrorMessage = "Lưu \(item.saveFormat.rawValue) thất bại: \(error?.localizedDescription ?? "không rõ lỗi"). Có thể thử lưu lại."
                        }
                        completion?(success)
                    }
                }
            }
        }
    }

    // MARK: - Computed helpers
    public var isAISessionActive: Bool { aiSessionState.isSessionActive }

    public var showTargetCircle: Bool {
        switch aiSessionState {
        case .targetPlaced, .alignmentPerfect: return currentTargetPoint != nil
        default: return currentTargetPoint != nil && SpatialTrackingEngine.shared.isTrackingActive
        }
    }

    public var showGuidanceRay: Bool {
        guard isGuidanceRayEnabled else { return false }
        switch aiSessionState {
        case .targetPlaced: return !isPerfectAlignment && currentTargetPoint != nil
        default: return false
        }
    }
}

// MARK: - CameraServiceDelegate
extension CameraViewModel: CameraServiceDelegate {
    public nonisolated func cameraService(_ service: CameraService, didOutputSampleBuffer sampleBuffer: CMSampleBuffer) {
        frameProcessor.process(sampleBuffer)
    }

    public func cameraService(_ service: CameraService, didFinishRecordingVideoAt url: URL) {
        pendingRecordedVideoURLs.append(url)
        haptics.triggerSuccess()
        presentPendingMediaPreviewIfPossible()
    }

    public func cameraService(_ service: CameraService, didChangeRecordingState state: CameraRecordingState) {
        recordingState = state
        switch state {
        case .starting:
            isRecordingVideo = false
        case .recording:
            isRecordingVideo = true
            recordedVideoWindowedKeyframes.removeAll()
            if isWindowedZoomActive {
                recordedVideoWindowedKeyframes.append(
                    WindowedZoomKeyframe(
                        timestamp: 0.0,
                        focalLength: windowedZoomFocalLength,
                        normalizedCenter: windowedZoomNormalizedCenter,
                        baseOpticalZoom: 1.0,
                        aspectRatio: windowedZoomAspectRatio
                    )
                )
            }
            if videoRecordingStartTime == nil {
                videoRecordingStartTime = Date()
                videoRecordedDurationSeconds = 0
                videoRecordingTimeString = "00:00:00"
                videoRecordingTimer?.invalidate()
                videoRecordingTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.updateVideoRecordingClock()
                    }
                }
            }
        case .stopping:
            isRecordingVideo = true
        case .idle:
            isRecordingVideo = false
            videoRecordingTimer?.invalidate()
            videoRecordingTimer = nil
            videoRecordingStartTime = nil
            videoRecordedDurationSeconds = 0
            videoRecordingTimeString = "00:00:00"
            applyPendingCaptureModeIfPossible()
            presentPendingMediaPreviewIfPossible()
        }
    }

    public func cameraService(_ service: CameraService, didFailRecordingWithError error: Error) {
        wantsVideoRecording = false
        saveErrorMessage = "Quay video thất bại: \(error.localizedDescription). Vui lòng thử lại."
        applyPendingCaptureModeIfPossible()
    }

    public func cameraService(_ service: CameraService, didChangeSessionRunning running: Bool) {
        isCameraReady = running && !isAppInBackground
        if isCameraReady { applyPendingCaptureModeIfPossible() }
        if !running && wantsVideoRecording {
            wantsVideoRecording = false
            cameraService.stopRecordingVideo()
        }
    }

    public func cameraService(_ service: CameraService, didChangePhotoPhase phase: PhotoCapturePhase) {
        guard aiSessionState == .capturing, isShutterPressing else { return }
        photoCapturePhase = phase
        if phase == .processing {
            deactivateScreenFlash()
        }
    }

    public func cameraServiceDidCaptureStillFrame(_ service: CameraService, previewImage: CGImage?) {
        deactivateScreenFlash()
        if !hasTriggeredInstantShutterForCurrentCapture {
            hasTriggeredInstantShutterForCurrentCapture = true
            haptics.triggerShutterClick()
        }
        isShutterPressing = false
        unlockHardTargetLock()
        withAnimation(.easeOut(duration: 0.16)) {
            aiSessionState = .done
        }
        if let previewImage, !isPhotoboothModeActive {
            latestAlbumThumbnail = UIImage(cgImage: previewImage)
        }
    }

    public func cameraService(_ service: CameraService, didCapturePhoto photo: CGImage, rawData: Data?, processedCompanionData: Data?, livePhotoMovieURL: URL?, iso: Float, shutterSpeed: Double, format: PhotoSaveFormat, requestedHighResolution: Bool) {
        deactivateScreenFlash()
        photoCapturePhase = .processing
        let isPhotoboothCapture = isPhotoboothModeActive && (isAwaitingPhotoboothShot || isPhotoboothShotProcessing)
        CameraLogger.info("Bắt đầu xử lý bộ lọc ảnh màu AI (Kích thước: \(photo.width)x\(photo.height), LivePhoto: \(livePhotoMovieURL != nil ? "CÓ" : "KHÔNG"), Booth: \(isPhotoboothCapture ? "1" : "0"))", category: .capture)

        let consumedCapture = pendingPhotoCaptureQueue.isEmpty ? nil : pendingPhotoCaptureQueue.removeFirst()
        let directRAWOverrideMeta = pendingDirectRAWMetadata
        pendingDirectRAWMetadata = nil
        let captureSeq = consumedCapture?.sequenceID
        let settings = consumedCapture?.settings ?? currentPhotoProcessingSettings()
        let finalColorParams = format == .dng ? nil : settings.params
        let effectivePreset = settings.preset
        let activeScene = settings.scene
        let activeRule = settings.rule
        let score = settings.score
        let isFilmActive = settings.applyFilm && format != .dng
        let isSimulatedUW = settings.isSimulatedUltraWide && format != .dng
        let simUWFactor = settings.simulatedUltraWideFactor
        let isWindowed = settings.crop && format != .dng
        let windowFocal = settings.focalLength
        let windowAspect = settings.aspect
        let windowBaseZoom = settings.baseOpticalZoom
        let windowCenter = settings.windowCenter
        let hasColorEdits = isFilmActive && (effectivePreset != .standard || finalColorParams != nil)
        let appliedIntensity = settings.filmIntensity
        let isHorizonLock = settings.isHorizonLock
        let horizonMotion = isHorizonLock ? DeviceMotionService.shared.currentHorizonParams() : (roll: Float(0), zoom: Float(1), shakeX: Float(0), shakeY: Float(0))
        let isMasterWatermark = settings.isMasterWatermark && format != .dng && !isPhotoboothModeActive && !isPhotoboothCapture
        let watermarkDevice = settings.watermarkDevice
        let watermarkTheme = settings.watermarkTheme
        let watermarkLogo = settings.watermarkLogo
        let watermarkCustomLogo = settings.watermarkCustomLogo
        let captureDisplayZoom = settings.captureDisplayZoom
        let isScreenCleanLive = settings.isScreenCleanLive && format != .dng && !isPhotoboothModeActive && !isPhotoboothCapture
        let wantsAISharpen = isAISharpenEnabled && !isDirectRAWEnabled && format != .dng && !isPhotoboothModeActive
        let geminiSharpenKey = wantsAISharpen ? geminiService.googleGeminiAPIKey() : ""
        let shouldRunAISharpen = wantsAISharpen && geminiService.hasImageEditProviderKey && NetworkMonitor.shared.checkConnection().isConnected

        // Chuyển sang luồng phụ userInitiated để render CoreImage, không làm đơ Main UI
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let postSpan = CameraLogger.beginTrace(
                "VM.photoPostProcess",
                detail: "src=\(photo.width)x\(photo.height) color=\(hasColorEdits ? 1 : 0) wm=\(isMasterWatermark ? 1 : 0) win=\(isWindowed ? 1 : 0)",
                category: .capture
            )
            defer {
                CameraLogger.endTrace(postSpan, detail: "done")
                CameraLogger.setHighFrequencyTelemetry(false)
            }

            // 1. Áp dụng cân bằng đường chân trời (Horizon Lock) hoặc giả lập góc siêu rộng 0.5x TRƯỚC khi cắt khung cửa sổ
            // để tọa độ khung cửa sổ trên màn hình khớp 100% với ảnh chụp thực tế.
            let sensorWarpedPhoto: CGImage
            if isSimulatedUW || isHorizonLock {
                sensorWarpedPhoto = UltraWideWarpEngine.shared.applySimulatedUltraWide(
                    to: photo,
                    factor: isSimulatedUW ? simUWFactor : 1.0,
                    horizonRollAngle: isHorizonLock ? horizonMotion.roll : 0.0,
                    horizonZoomScale: isHorizonLock ? horizonMotion.zoom : 1.0,
                    horizonShakeX: isHorizonLock ? horizonMotion.shakeX : 0.0,
                    horizonShakeY: isHorizonLock ? horizonMotion.shakeY : 0.0
                ) ?? photo
            } else {
                sensorWarpedPhoto = photo
            }

            // 2. Nếu đang bật Windowed Zoom -> Cắt ảnh cảm biến độ phân giải cao theo tỉ lệ & tiêu cự khung ngắm,
            // kết hợp Lanczos Scale + UnsharpMask + SharpenLuminance để giữ độ sắc nét quang học cao nhất.
            let effectiveSourcePhoto: CGImage
            if isWindowed {
                let photoAspect = CGFloat(sensorWarpedPhoto.width) / CGFloat(max(1, sensorWarpedPhoto.height))
                let fractions = windowAspect.windowFractions(focalLength: windowFocal, baseOpticalZoom: windowBaseZoom, containerAspect: photoAspect)
                if fractions.widthFraction < 0.999 || fractions.heightFraction < 0.999 {
                    let normCenter = windowCenter
                    let origW = CGFloat(sensorWarpedPhoto.width)
                    let origH = CGFloat(sensorWarpedPhoto.height)
                    let cropW = max(64.0, round(origW * fractions.widthFraction))
                    let cropH = max(64.0, round(origH * fractions.heightFraction))
                    let centerX = origW * normCenter.x
                    let centerY = origH * normCenter.y
                    let minCenterX = cropW / 2.0
                    let maxCenterX = max(minCenterX, origW - cropW / 2.0)
                    let minCenterY = cropH / 2.0
                    let maxCenterY = max(minCenterY, origH - cropH / 2.0)
                    let clampedCenterX = max(minCenterX, min(centerX, maxCenterX))
                    let clampedCenterY = max(minCenterY, min(centerY, maxCenterY))
                    let cropX = round(clampedCenterX - cropW / 2.0)
                    let cropY = round(clampedCenterY - cropH / 2.0)
                    let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
                    let rawCropped = sensorWarpedPhoto.cropping(to: cropRect) ?? sensorWarpedPhoto
                    effectiveSourcePhoto = Self.enhanceWindowedZoomCropSharpness(rawCropped, focalLength: windowFocal)
                    CameraLogger.info("Windowed Zoom Crop: \(sensorWarpedPhoto.width)x\(sensorWarpedPhoto.height) -> \(effectiveSourcePhoto.width)x\(effectiveSourcePhoto.height) (\(Int(windowFocal))mm, \(windowAspect.rawValue))", category: .capture)
                } else {
                    effectiveSourcePhoto = sensorWarpedPhoto
                }
            } else {
                effectiveSourcePhoto = sensorWarpedPhoto
            }

            let photoAfterCropOrSim: CGImage = effectiveSourcePhoto

            // 2b. Chế độ Live · Màn hình: khử lưới pixel, vân moiré và noise bằng Metal GPU trước bước màu phim
            var screenCleanApplied = false
            let screenCleanConfig = ScreenCleanProcessingConfig(
                iso: iso,
                lightweightFallback: ProcessInfo.processInfo.thermalState == .critical
            )
            let photoAfterScreenClean: CGImage
            if isScreenCleanLive {
                do {
                    photoAfterScreenClean = try ScreenCleanLivePhotoEngine.shared.processStillImage(
                        photoAfterCropOrSim,
                        config: screenCleanConfig
                    )
                    screenCleanApplied = true
                } catch {
                    CameraLogger.warning("ScreenClean still fallback: \(error.localizedDescription)", category: .capture)
                    photoAfterScreenClean = photoAfterCropOrSim
                }
            } else {
                photoAfterScreenClean = photoAfterCropOrSim
            }

            var processedImageResult: CGImage = photoAfterScreenClean
            autoreleasepool {
                if hasColorEdits {
                    processedImageResult = FilmFilterEngine.shared.applyPresetAndAIParameters(
                        to: photoAfterScreenClean, preset: effectivePreset, params: finalColorParams, intensity: appliedIntensity) ?? photoAfterScreenClean
                }
            }

            // Nhánh riêng cho Photobooth: giảm kích thước <= 2048px ngoài MainActor,
            // tuyệt đối không lưu ảnh thô vào Photos / AppPhotoStorageService và không rò rỉ pendingPhotoPreview
            if isPhotoboothCapture {
                let boothCG = autoreleasepool {
                    Self.downscalePhotoboothCGImage(processedImageResult, maxPixelDimension: 2048.0)
                }
                DispatchQueue.main.async {
                    let isLatestCapture = (captureSeq == nil || captureSeq == self.activePhotoCaptureSequenceID)
                    if isLatestCapture {
                        self.isShutterPressing = false
                        if !self.hasTriggeredInstantShutterForCurrentCapture {
                            self.hasTriggeredInstantShutterForCurrentCapture = true
                            self.haptics.triggerShutterClick()
                        }
                        self.unlockHardTargetLock()
                        if self.plannedEVBias != 0.0 && !self.isAEAFLocked && abs(self.activeSunExposureBias) < 0.04 {
                            self.setExposure(0.0)
                            self.plannedEVBias = 0.0
                            self.plannedLightingScene = "normal"
                            self.plannedLightingDescription = ""
                        }
                        self.aiSessionState = .done
                        self.applyPendingCaptureModeIfPossible()
                    }
                    self.handlePhotoboothDownscaledCapture(boothCG)
                }
                return
            }

            let preWatermarkImage: CGImage = processedImageResult
            var didApplyWatermark = false
            var appliedWatermarkSpecs: PhotoWatermarkSpecs? = nil
            if isMasterWatermark {
                let focal = isWindowed ? windowFocal : (captureDisplayZoom >= 1.9 ? 52.0 : (captureDisplayZoom <= 0.6 ? 13.0 : 24.0))
                let specs = PhotoWatermarkSpecs.from(iso: iso, shutterSpeed: shutterSpeed, focalLength: focal, aperture: 1.8)
                if let framed = MasterWatermarkRenderer.shared.renderWatermark(
                    on: processedImageResult,
                    deviceName: watermarkDevice,
                    theme: watermarkTheme,
                    logoStyle: watermarkLogo,
                    customLogo: watermarkCustomLogo,
                    specs: specs
                ) {
                    processedImageResult = framed
                    didApplyWatermark = true
                    appliedWatermarkSpecs = specs
                }
            }

            let finalProcessedImage: CGImage = processedImageResult
            let finalDidApplyWatermark: Bool = didApplyWatermark
            let finalAppliedWatermarkSpecs: PhotoWatermarkSpecs? = appliedWatermarkSpecs
            let preservesOriginal = (format == .dng || (!isWindowed && !hasColorEdits && !isSimulatedUW && !isHorizonLock && !finalDidApplyWatermark && !screenCleanApplied)) && rawData != nil

            let deliverFinalCapture: @Sendable (URL?, Data?) -> Void = { [weak self] finalMovieURL, finalEncodedData in
                guard let self else { return }

                var localRawURL: URL? = nil
                if format == .dng, let rawData = rawData {
                    let formatter = DateFormatter()
                    formatter.dateFormat = "yyyyMMdd_HHmmss"
                    let dateStr = formatter.string(from: Date())
                    let rawFilename = "AlignAI_RAW_\(dateStr).dng"
                    localRawURL = Self.saveRawFileToAppSandbox(data: rawData, filename: rawFilename)
                }

                let previewPrepSpan = CameraLogger.beginTrace("VM.predecodePreview", detail: "src=\(finalProcessedImage.width)x\(finalProcessedImage.height)", category: .capture)
                let preDisplayUI: UIImage = autoreleasepool {
                    CapturedPhotoItem.makeDownsampledDisplayImage(finalProcessedImage, maxSide: 1600)
                }
                let preOriginalUI: UIImage = (effectiveSourcePhoto === finalProcessedImage)
                    ? preDisplayUI
                    : autoreleasepool { CapturedPhotoItem.makeDownsampledDisplayImage(effectiveSourcePhoto, maxSide: 1600) }
                let preMiniUI: UIImage = autoreleasepool {
                    CapturedPhotoItem.makeDownsampledDisplayImage(finalProcessedImage, maxSide: 220)
                }
                CameraLogger.endTrace(previewPrepSpan, detail: "disp=\(Int(preDisplayUI.size.width))x\(Int(preDisplayUI.size.height))")

                let item = CapturedPhotoItem(
                    originalImage: effectiveSourcePhoto,
                    processedImage: finalProcessedImage,
                    rawPhotoData: rawData,
                    processedCompanionData: finalEncodedData,
                    saveFormat: format,
                    preservesOriginalFile: preservesOriginal,
                    rawLocalFileURL: localRawURL,
                    livePhotoMovieURL: finalMovieURL,
                    sceneType: activeScene,
                    appliedPreset: isFilmActive ? effectivePreset : .standard,
                    compositionRule: activeRule,
                    alignmentScore: score,
                    iso: iso,
                    shutterSpeed: shutterSpeed,
                    aiColorParameters: finalColorParams,
                    predecodedDisplayImage: preDisplayUI,
                    predecodedOriginalDisplayImage: preOriginalUI,
                    predecodedMiniMapImage: preMiniUI
                )

                DispatchQueue.main.async {
                    self.isScreenCleanLiveProcessing = false
                    CameraLogger.success("Render bộ lọc hoàn tất, hiển thị xem trước & lưu ảnh (LivePhoto: \(item.isLivePhoto))", category: .capture)
                    let isLatestCapture = (captureSeq == nil || captureSeq == self.activePhotoCaptureSequenceID)
                    if isLatestCapture {
                        self.isShutterPressing = false
                        if !self.hasTriggeredInstantShutterForCurrentCapture {
                            self.hasTriggeredInstantShutterForCurrentCapture = true
                            self.haptics.triggerShutterClick()
                        }
                        self.unlockHardTargetLock()
                        if self.plannedEVBias != 0.0 && !self.isAEAFLocked && abs(self.activeSunExposureBias) < 0.04 {
                            self.setExposure(0.0)
                            self.plannedEVBias = 0.0
                            self.plannedLightingScene = "normal"
                            self.plannedLightingDescription = ""
                        }
                    }
                    withAnimation {
                        self.latestCapturedPhoto = item
                        if isLatestCapture {
                            self.aiSessionState = .done
                        }
                    }
                    self.pendingPhotoPreview = true
                    if isLatestCapture {
                        self.applyPendingCaptureModeIfPossible()
                    }
                    self.presentPendingMediaPreviewIfPossible()
                    if shouldRunAISharpen {
                        self.startBackgroundAISharpen(
                            for: item,
                            sourceBeforeWatermark: preWatermarkImage,
                            apiKey: geminiSharpenKey,
                            watermarkSpecs: finalDidApplyWatermark ? finalAppliedWatermarkSpecs : nil,
                            watermarkDevice: watermarkDevice,
                            watermarkTheme: watermarkTheme,
                            watermarkLogo: watermarkLogo,
                            watermarkCustomLogo: watermarkCustomLogo
                        )
                    } else {
                        self.savePhotoToLibrary(item)
                    }
                }

                let persistedData: Data?
                if format == .dng {
                    persistedData = rawData
                } else if item.preservesOriginalFile, let raw = rawData {
                    persistedData = raw
                } else {
                    persistedData = finalEncodedData
                }
                if let dataToSave = persistedData {
                    autoreleasepool {
                        _ = AppPhotoStorageService.shared.persistCapture(
                            id: item.id,
                            image: finalProcessedImage,
                            mainData: dataToSave,
                            format: format,
                            sceneType: activeScene,
                            preset: isFilmActive ? effectivePreset : .standard,
                            compositionRule: activeRule,
                            score: score,
                            iso: iso,
                            shutterSpeed: shutterSpeed
                        )
                    }
                }
            }

            // Khi bật Live · Màn hình và có video Live Photo: xử lý xuyên suốt toàn bộ khung hình .mov + đồng bộ UUID cặp Live Photo
            if isScreenCleanLive, let srcMovieURL = livePhotoMovieURL,
               FileManager.default.fileExists(atPath: srcMovieURL.path) {
                let quickThumb = UIImage(cgImage: finalProcessedImage)
                DispatchQueue.main.async {
                    self.isScreenCleanLiveProcessing = true
                    self.latestAlbumThumbnail = quickThumb
                }
                Task.detached(priority: .userInitiated) {
                    var resolvedAssetID = ScreenCleanLivePhotoEngine.extractAssetIdentifier(fromPhotoData: rawData)
                    if resolvedAssetID == nil {
                        resolvedAssetID = await ScreenCleanLivePhotoEngine.extractAssetIdentifier(fromMovieURL: srcMovieURL)
                    }
                    let pairedAssetID = resolvedAssetID ?? UUID().uuidString

                    let encodedStillWithPairID: Data? = autoreleasepool {
                        Self.encodeRenderedPhoto(
                            finalProcessedImage,
                            sourceData: rawData,
                            format: format,
                            overrideMetadata: nil,
                            livePhotoAssetIdentifier: pairedAssetID
                        )
                    }

                    let finalMovieURL: URL
                    do {
                        finalMovieURL = try await ScreenCleanLivePhotoEngine.shared.processLivePhotoMovie(
                            sourceURL: srcMovieURL,
                            targetAssetIdentifier: pairedAssetID,
                            config: screenCleanConfig
                        )
                    } catch {
                        CameraLogger.warning("ScreenClean Live Photo .mov fallback: \(error.localizedDescription)", category: .capture)
                        finalMovieURL = srcMovieURL
                    }
                    deliverFinalCapture(finalMovieURL, encodedStillWithPairID)
                }
                return
            }

            let encodedEditedData: Data? = autoreleasepool {
                if format != .dng && !preservesOriginal {
                    return Self.encodeRenderedPhoto(
                        finalProcessedImage,
                        sourceData: rawData,
                        format: format,
                        overrideMetadata: directRAWOverrideMeta
                    )
                }
                return processedCompanionData
            }
            deliverFinalCapture(livePhotoMovieURL, encodedEditedData)
        }
    }

    public func cameraService(_ service: CameraService, didFailCaptureWithError error: Error) {
        // Luôn xả cờ đợi chụp Photobooth ngay cả khi gặp busy reject hoặc trả về sớm (chống treo 4s / khóa kẹt chế độ Tay)
        if isAwaitingPhotoboothShot || isPhotoboothShotProcessing {
            isAwaitingPhotoboothShot = false
            isPhotoboothShotProcessing = false
            photoboothPendingTakeIDForCapture = nil
            photoboothPendingRetakeSlotForCapture = nil
        }

        let isBusyReject: Bool
        if case .captureAlreadyInProgress = error as? CameraServiceError {
            isBusyReject = true
        } else {
            isBusyReject = false
        }
        let failedCapture: QueuedPhotoCapture?
        if pendingPhotoCaptureQueue.isEmpty {
            failedCapture = nil
        } else if isBusyReject {
            failedCapture = pendingPhotoCaptureQueue.removeLast()
        } else {
            failedCapture = pendingPhotoCaptureQueue.removeFirst()
        }
        let isLatestCapture = (failedCapture == nil || failedCapture?.sequenceID == activePhotoCaptureSequenceID)

        guard aiSessionState == .capturing || failedCapture != nil else { return }

        if isLatestCapture {
            deactivateScreenFlash()
            self.unlockHardTargetLock()
            if self.plannedEVBias != 0.0 && !self.isAEAFLocked && abs(self.activeSunExposureBias) < 0.04 {
                self.setExposure(0.0)
                self.plannedEVBias = 0.0
                self.plannedLightingScene = "normal"
                self.plannedLightingDescription = ""
            }
        }
        // AVCapture can reject a new request while an earlier capture is
        // finishing. If still frame already unlocked UI to .done (or a newer
        // capture is now active), still pop this failed capture and show the
        // error without clobbering a newer capture's UI state.
        guard aiSessionState == .capturing && isLatestCapture else {
            saveErrorMessage = "Chụp ảnh thất bại: \(error.localizedDescription). Vui lòng thử lại."
            if isLatestCapture {
                applyPendingCaptureModeIfPossible()
            }
            return
        }
        isShutterPressing = false
        let hadLiveTarget: Bool
        switch stateBeforeCapture {
        case .targetPlaced, .alignmentPerfect: hadLiveTarget = true
        default: hadLiveTarget = false
        }
        if hadLiveTarget, let point = currentTargetPoint, point.x.isFinite, point.y.isFinite,
           (0...1).contains(point.x), (0...1).contains(point.y) {
            if SpatialTrackingEngine.shared.isTrackingActive {
                withAnimation { aiSessionState = .targetPlaced(locked: true) }
            } else {
                // Automatic capture stops tracking before asking AVFoundation.
                // Restore a live target if that capture fails.
                aiSessionState = .targetPlaced(locked: true)
                pinTargetAndStartMotion(at: point)
            }
        } else {
            withAnimation { aiSessionState = stateBeforeCapture == .done ? .done : .idle }
        }
        allowsAutoCaptureForCurrentTarget = true
        pinZoomPlanTask?.cancel()
        isPreparingPinZoom = false
        hasExecutedAutoZoomForSession = false
        pendingSuggestedZoom = displayZoom
        saveErrorMessage = "Chụp ảnh thất bại: \(error.localizedDescription). Vui lòng thử lại."
        applyPendingCaptureModeIfPossible()
    }

    public func cameraService(_ service: CameraService, didChangeZoomFactor zoom: CGFloat) {
        self.currentZoom = zoom
        self.isSimulatedUltraWideActive = service.isSimulatedUltraWideActive
        self.simulatedUltraWideFactor = service.simulatedUltraWideFactor
        self.displayZoom = self.cameraService.convertDeviceZoomToDisplayZoom(zoom)
        SpatialTrackingEngine.shared.updateZoomFactor(self.displayZoom)
        finishManualZoomIfSettled(zoom)
    }

    // MARK: - Automated Re-Entry & Local AI Lifecycle Stress Test (>= 30 Cycles)
    public func cancelLifecycleStressTest() {
        stressTestTask?.cancel()
        stressTestTask = nil
        isRunningStressTest = false
        stressTestStatusText = "Đã dừng Stress Test"
        CameraLogger.lifecycle("STRESS_TEST_CANCELLED", detail: stressTestReportText, category: .general)
    }

    public func runLifecycleStressTest(cycles: Int = 32) {
        guard !isRunningStressTest else { return }
        let totalCycles = max(30, cycles)
        isShowingSettings = false
        isShowingCrashDiagnosticsSheet = false
        updateCameraHibernationState()

        isRunningStressTest = true
        stressTestReportText = ""
        stressTestStatusText = "Chuẩn bị chạy Stress Test \(totalCycles) vòng…"
        let startFootprintMB = CameraLogger.currentMemoryFootprintMB()
        let startAvailMB = CameraLogger.currentAvailableMemoryMB()
        CameraLogger.lifecycle(
            "STRESS_TEST_START",
            detail: String(format: "cycles=%d startFootMB=%.1f availMB=%d", totalCycles, startFootprintMB, startAvailMB),
            category: .general
        )

        stressTestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var cycleFootprints: [Double] = []
            cycleFootprints.reserveCapacity(totalCycles)

            for cycle in 1...totalCycles {
                guard !Task.isCancelled, self.isRunningStressTest else { break }

                // 1) Simulate leaving camera screen (hibernate + model/buffer teardown + session stop/start every 5th cycle)
                self.cancelAISession()
                self.frameProcessor.clearBuffers()
                self.visionEngine.clearHeldBuffers()
                self.previewContainerView?.setHibernating(true)
                YOLODetectionEngine.shared.releaseTransientCaches()
                NeuralSubjectIntelligenceEngine.shared.releaseAllModelCaches()
                if cycle % 5 == 0 {
                    self.cameraService.stop()
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    guard !Task.isCancelled else { break }
                    self.cameraService.start { [weak self] running in
                        self?.isCameraReady = running
                    }
                    try? await Task.sleep(nanoseconds: 220_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }

                // 2) Re-enter camera screen & wake viewfinder
                self.previewContainerView?.setHibernating(false)
                self.updateFrameProcessingConfiguration()
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { break }

                // 3) Run full Local AI analysis on live detached frame (if camera frame available)
                if let snap = self.frameProcessor.latestTrackingFrameSnapshot(),
                   let detached = Self.clonePixelBuffer(snap.0) {
                    let pose = SpatialTrackingEngine.shared.pose(at: snap.1.timestamp)
                        ?? SpatialTrackingEngine.shared.latestPose()
                        ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
                    let cancel = CompositionAnalysisCancellation(softTimeoutSeconds: 9.0)
                    let reqID = UUID()
                    let zooms = self.cameraService.availableDisplayZoomOptions
                    let optZooms = self.cameraService.opticalDisplayZoomOptions
                    let upscaleThresh = self.cameraService.displayZoomUpscaleThreshold
                    let lowMem = self.isLivePhotoEnabled
                    _ = await NeuralSubjectIntelligenceEngine.shared.analyzeCompositionAsync(
                        pixelBuffer: detached,
                        frame: snap.1,
                        pose: pose,
                        allowedZooms: zooms,
                        opticalZooms: optZooms,
                        upscaleThreshold: upscaleThresh,
                        preferences: [:],
                        requestID: reqID,
                        lowMemoryBudget: lowMem,
                        cancellation: cancel
                    )
                }
                NeuralSubjectIntelligenceEngine.shared.releaseAllModelCaches()
                YOLODetectionEngine.shared.releaseTransientCaches()
                self.visionEngine.clearHeldBuffers()

                let footMB = CameraLogger.currentMemoryFootprintMB()
                let availMB = CameraLogger.currentAvailableMemoryMB()
                cycleFootprints.append(footMB)
                let deltaMB = footMB - startFootprintMB
                self.stressTestStatusText = String(
                    format: "Stress Test %d/%d · RAM %.1f MB (%+.1f MB) · Trống %d MB",
                    cycle, totalCycles, footMB, deltaMB, availMB
                )
                CameraLogger.lifecycle(
                    "STRESS_TEST_CYCLE",
                    detail: String(format: "cycle=%d/%d footMB=%.1f deltaMB=%+.1f availMB=%d", cycle, totalCycles, footMB, deltaMB, availMB),
                    category: .general
                )
            }

            let endFootMB = cycleFootprints.last ?? CameraLogger.currentMemoryFootprintMB()
            let peakFootMB = cycleFootprints.max() ?? endFootMB
            let warmupFootMB = cycleFootprints.dropFirst(2).first ?? startFootprintMB
            let postWarmupGrowthMB = endFootMB - warmupFootMB
            let summary = String(
                format: "Hoàn tất %d vòng · Đầu %.1f MB → Sau khởi động %.1f MB → Cuối %.1f MB (đỉnh %.1f MB, chênh sau warmup %+.1f MB)",
                cycleFootprints.count, startFootprintMB, warmupFootMB, endFootMB, peakFootMB, postWarmupGrowthMB
            )
            self.stressTestReportText = summary
            self.stressTestStatusText = summary
            self.isRunningStressTest = false
            self.stressTestTask = nil
            CameraLogger.lifecycle("STRESS_TEST_DONE", detail: summary, category: .general)
            self.isShowingCrashDiagnosticsSheet = true
        }
    }
}
