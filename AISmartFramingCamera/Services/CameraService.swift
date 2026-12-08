import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import QuartzCore
import ImageIO
import Photos

public protocol CameraServiceDelegate: AnyObject {
    func cameraService(_ service: CameraService, didOutputSampleBuffer sampleBuffer: CMSampleBuffer)
    @MainActor
    func cameraService(_ service: CameraService, didCapturePhoto photo: CGImage, rawData: Data?, processedCompanionData: Data?, livePhotoMovieURL: URL?, iso: Float, shutterSpeed: Double, format: PhotoSaveFormat, requestedHighResolution: Bool)
    @MainActor
    func cameraService(_ service: CameraService, didFailCaptureWithError error: Error)
    @MainActor
    func cameraService(_ service: CameraService, didChangePhotoPhase phase: PhotoCapturePhase)
    @MainActor
    func cameraServiceDidCaptureStillFrame(_ service: CameraService, previewImage: CGImage?)
    @MainActor
    func cameraService(_ service: CameraService, didFinishRecordingVideoAt url: URL)
    @MainActor
    func cameraService(_ service: CameraService, didChangeZoomFactor zoom: CGFloat)
    @MainActor
    func cameraService(_ service: CameraService, didChangeRecordingState state: CameraRecordingState)
    @MainActor
    func cameraService(_ service: CameraService, didFailRecordingWithError error: Error)
    @MainActor
    func cameraService(_ service: CameraService, didChangeSessionRunning isRunning: Bool)
}

public extension CameraServiceDelegate {
    @MainActor
    func cameraService(_ service: CameraService, didFailCaptureWithError error: Error) {}
    @MainActor
    func cameraServiceDidCaptureStillFrame(_ service: CameraService, previewImage: CGImage?) {}
    @MainActor
    func cameraService(_ service: CameraService, didFinishRecordingVideoAt url: URL) {}
    @MainActor
    func cameraService(_ service: CameraService, didChangeZoomFactor zoom: CGFloat) {}
    @MainActor
    func cameraService(_ service: CameraService, didChangeRecordingState state: CameraRecordingState) {}
    @MainActor
    func cameraService(_ service: CameraService, didFailRecordingWithError error: Error) {}
    @MainActor
    func cameraService(_ service: CameraService, didChangeSessionRunning isRunning: Bool) {}
}

public enum CameraRecordingState: Equatable {
    case idle
    case starting
    case recording
    case stopping
}

public enum PhotoCapturePhase: Sendable {
    case preparing, exposing, processing
}

public struct LiveCameraStats {
    public var iso: Float
    public var shutterSpeedString: String
    public var exposureDurationSeconds: Double
    public var lensPosition: Float

    public init(iso: Float, shutterSpeedString: String, exposureDurationSeconds: Double, lensPosition: Float) {
        self.iso = iso
        self.shutterSpeedString = shutterSpeedString
        self.exposureDurationSeconds = exposureDurationSeconds
        self.lensPosition = lensPosition
    }
}

public enum CameraServiceError: LocalizedError {
    case captureAlreadyInProgress
    case photoProcessingFailed
    case rawUnavailable
    case cameraNotReady
    case captureTimedOut
    case recordingUnavailable
    case recordingInterrupted

    public var errorDescription: String? {
        switch self {
        case .captureAlreadyInProgress:
            return "A photo capture is already in progress."
        case .rawUnavailable:
            return "Camera hiện tại không hỗ trợ DNG. Chọn camera sau hỗ trợ RAW hoặc đổi định dạng."
        case .cameraNotReady:
            return "Camera chưa sẵn sàng chụp ảnh."
        case .captureTimedOut:
            return "Camera mất quá nhiều thời gian để trả ảnh."
        case .photoProcessingFailed:
            return "The camera returned photo data that could not be decoded."
        case .recordingUnavailable:
            return "Camera chưa sẵn sàng quay video."
        case .recordingInterrupted:
            return "Phiên quay video đã bị gián đoạn."
        }
    }
}

public final class CameraService: NSObject {
    public static let shared = CameraService()

    public weak var delegate: CameraServiceDelegate?
    public var onLiveCameraStatsUpdated: ((LiveCameraStats) -> Void)?
    public var onAudioLevelsUpdated: ((Float, Float) -> Void)?

    // Core AVFoundation objects
    public let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.alignai.camera.sessionQueue", qos: .userInteractive)
    private let videoDataQueue = DispatchQueue(label: "com.alignai.camera.videoDataQueue", qos: .userInteractive)
    private let audioDataQueue = DispatchQueue(label: "com.alignai.camera.audioDataQueue", qos: .userInitiated)
    private let audioSessionQueue = DispatchQueue(label: "com.alignai.camera.audioSessionQueue", qos: .userInitiated)
    private let photoProcessingQueue = DispatchQueue(label: "com.alignai.camera.photoProcessingQueue", qos: .userInitiated)
    private var lastConfiguredAudioPosition: AVCaptureDevice.Position? = nil
    private var isAudioSessionPreparedForVideo: Bool = false

    private var activeCamera: AVCaptureDevice?
    private var wideCameraDevice: AVCaptureDevice?
    private var telephotoCameraDevice: AVCaptureDevice?
    private var ultraWideCameraDevice: AVCaptureDevice?
    private var multiCameraDevice: AVCaptureDevice?
    private var wantsDNGPhotoMode: Bool = false
    private var wantsDirectBayerRAWMode: Bool = false
    public private(set) var activeDirectRAWStatus: DirectRAWSessionStatus = .inactive
    public var onDirectRAWStatusUpdated: ((DirectRAWSessionStatus) -> Void)?
    private var activeDirectRAWBurstController: DirectRAWBurstController?
    private var rearVirtualSupportsAppleProRAW: Bool = false
    private var cachedUltraWideSupportsBayerRAW: Bool? = nil
    public private(set) var activeRAWCaptureTier: RAWCaptureModeTier = .unsupportedFallbackHEIF
    public var onRAWCapabilityUpdated: ((RAWCaptureModeTier, String?) -> Void)?
    public var onRAWFallbackToHEIFNotice: ((String) -> Void)?
    private var zoomObservation: NSKeyValueObservation?
    private var constituentObservation: NSKeyValueObservation?
    public var onLiveZoomFactorChanged: ((CGFloat) -> Void)?
    public var onSelectedVideoFormatFallback: ((VideoFormatOption) -> Void)?
    private var videoDeviceInput: AVCaptureDeviceInput?
    private var audioDeviceInput: AVCaptureDeviceInput?
    private var isAudioInputDisabledForCall = false
    private var isVideoDataOutputInFullResEffectMode = false
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieFileOutput = AVCaptureMovieFileOutput()
    private let sharedPhotoContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastAudioMeterUpdateTime: CFTimeInterval = 0

    // Freeze / Telemetry Gate State (thread-safe across main, sessionQueue & videoDataQueue)
    private let freezeStateLock = NSLock()
    private var isTelemetrySuppressedFlag: Bool = false
    private var awaitingFirstFrameAfterResumeFlag: Bool = false
    private var latestFreezeCommandEpoch: UInt64 = 0
    private var wasMultiCamSuspendedForFreeze: Bool = false
    public var onFirstFreshFrameAfterResume: (() -> Void)?

    // State
    public private(set) var isSessionRunning = false
    public var isAnySessionRunning: Bool {
        if isDualCameraActive {
            return multiCamSession?.isRunning == true
        } else {
            return captureSession.isRunning && !captureSession.isInterrupted
        }
    }
    public private(set) var currentZoom: CGFloat = 1.0
    public private(set) var minZoom: CGFloat = 1.0
    public private(set) var maxZoom: CGFloat = 10.0
    public private(set) var currentCameraPosition: AVCaptureDevice.Position = .back
    public var isFrontCamera: Bool { currentCameraPosition == .front }

    // Virtual Multi-Camera Mapping (Apple Camera App style: 0.5x, 1x, 2x, 3x/5x)
    public private(set) var displayMultiplier: CGFloat = 1.0
    public private(set) var hasUltraWideLens: Bool = false
    public var isSimulatedUltraWideActive: Bool = false
    public var isHorizonLockActive: Bool = false
    public var activeFilmPreset: FilmPreset? = nil
    public var activeFilmIntensity: Float = 1.0
    public var activeAIColorParams: AIColorParameters? = nil
    public var simulatedUltraWideFactor: CGFloat = 1.0
    public private(set) var availableDisplayZoomOptions: [CGFloat] = [0.5, 1.0, 2.0, 3.0]
    public private(set) var defaultDisplayZoom: CGFloat = 1.0

    // Optical Telephoto Lens Hardware Tracking
    public private(set) var hasPhysicalTelephotoLens: Bool = false
    public private(set) var telephotoOpticalDisplayZoom: CGFloat? = nil
    public private(set) var telephotoOpticalDeviceZoom: CGFloat? = nil

    // MARK: - Dual Concurrent Camera (AVCaptureMultiCamSession)
    public static var isDualCameraSupported: Bool {
        AVCaptureMultiCamSession.isMultiCamSupported
    }
    public private(set) var isDualCameraActive: Bool = false
    public private(set) var multiCamSession: AVCaptureMultiCamSession?
    public private(set) var multiCamPrimaryPreviewLayer: AVCaptureVideoPreviewLayer?
    public private(set) var secondaryPreviewLayer: AVCaptureVideoPreviewLayer?
    private let multiCamPhotoOutput = AVCapturePhotoOutput()
    private let multiCamVideoDataOutput = AVCaptureVideoDataOutput()
    private let frontMultiCamVideoDataOutput = AVCaptureVideoDataOutput()
    private let frontVideoDataQueue = DispatchQueue(label: "com.alignai.camera.frontVideoDataQueue", qos: .userInteractive)
    private let multiCamFrameLock = NSLock()
    private var latestMultiCamPixelBuffer: CVPixelBuffer?
    private var latestFrontMultiCamPixelBuffer: CVPixelBuffer?
    public var currentDualCameraPIPCorner: DualCameraPIPCorner = .topTrailing
    public var currentDualCameraPIPScale: CGFloat = 1.0
    public var isDualCameraSwapped: Bool = false
    private var isMultiCamAudioAttached: Bool = false
    private var secondaryDeviceInput: AVCaptureDeviceInput?
    private var secondaryCameraDevice: AVCaptureDevice?
    private var savedSingleSessionCamera: AVCaptureDevice?
    private var savedPrimaryActiveFormat: AVCaptureDevice.Format?
    public var onDualCameraStateChanged: ((Bool) -> Void)?
    private var photoboothRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var photoboothRotationDeviceID: String?
    private var photoboothHorizonRotationEnabled: Bool = false
    private var photoboothFallbackRotationAngle: CGFloat = 90

    // MARK: - Intelligent Optical Lens State Machine (Hysteresis & Google Pixel-style Switching)
    public enum OpticalLensTarget: Equatable {
        case wide
        case telephoto
    }

    public private(set) var currentOpticalLensTarget: OpticalLensTarget = .wide

    /// Thuat toan xac dinh muc tieu ong kinh quang hoc dua tren nguyen ly Tre Luong Nguong (Hysteresis Band)
    /// Ngan ngua hoan toan hien tuong rung giat (chattering/hunting) khi zoom xoay quanh nguong 2.0x
    public func resolveOpticalLensTarget(for displayZoom: CGFloat) -> OpticalLensTarget {
        guard hasPhysicalTelephotoLens, telephotoCameraDevice != nil else { return .wide }
        let teleOptical = telephotoOpticalDisplayZoom ?? 2.0

        // Nguong kich hoat Telephoto: zoom dat tu nguong quang hoc tro len (>= 1.98x)
        let teleSwitchInThreshold = teleOptical - 0.02
        // Nguong tra ve Wide: zoom giam han xuong duoi dai tre (< 1.65x)
        let wideSwitchBackThreshold = max(1.0, teleOptical - 0.35)

        switch currentOpticalLensTarget {
        case .wide:
            if displayZoom >= teleSwitchInThreshold {
                return .telephoto
            }
            return .wide
        case .telephoto:
            if displayZoom < wideSwitchBackThreshold {
                return .wide
            }
            return .telephoto
        }
    }

    public var telephotoThresholdDeviceZoom: CGFloat? {
        guard hasPhysicalTelephotoLens, let teleDevice = telephotoOpticalDeviceZoom else { return nil }
        return teleDevice
    }

    // MARK: - Single Zoom Owner (Unified Display Zoom, Audit Log & Smooth Logarithmic Animator)
    private let zoomStateLock = NSLock()
    private let zoomController = ZoomTransitionController()
    private var smoothZoomDisplayLink: CADisplayLink?
    private var smoothZoomDisplayLinkProxy: SmoothZoomDisplayLinkProxy?
    private var zoomTickInFlight: Bool = false
    private var pendingSmoothZoomCompletion: (@MainActor (CGFloat?) -> Void)?

    private static let smoothZoomDurationDefaultsKey = "alignai_debug_smooth_zoom_duration_v1"

    /// Thời lượng chuẩn (giây) cho thay đổi 1 octave (1x → 2x) của hiệu ứng zoom mượt thang logarit.
    /// Mặc định 0.85s (trong dải 0.6–1.2s chuẩn Camera gốc), có thể chỉnh trực tiếp bằng thanh trượt ẩn ở chế độ Debug.
    public var smoothZoomBaseDuration: TimeInterval {
        get {
            zoomStateLock.withLock { zoomController.animationProfile.baseOneOctaveDuration }
        }
        set {
            let clamped = max(
                ZoomAnimationProfile.minConfigurableDuration,
                min(ZoomAnimationProfile.maxConfigurableDuration, newValue.isFinite ? newValue : ZoomAnimationProfile.defaultOneOctaveDuration)
            )
            zoomStateLock.withLock {
                zoomController.animationProfile.baseOneOctaveDuration = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Self.smoothZoomDurationDefaultsKey)
        }
    }

    /// Ước lượng chính xác thời lượng chuyển zoom mượt (giây) để đồng bộ khung reveal UI với phần cứng.
    public func estimatedSmoothZoomDuration(from startDisplayZoom: CGFloat, to targetDisplayZoom: CGFloat) -> TimeInterval {
        zoomStateLock.withLock {
            zoomController.animationProfile.duration(from: startDisplayZoom, to: targetDisplayZoom)
        }
    }

    public var isZoomTransitioningOrSettling: Bool {
        zoomStateLock.withLock { !zoomController.isSettled(at: CACurrentMediaTime()) }
    }

    public func isDetectionFreshForCurrentZoom(frameTimestamp: TimeInterval, frameDisplayZoom: Double? = nil) -> Bool {
        zoomStateLock.withLock {
            zoomController.isDetectionFreshForCurrentZoom(
                frameTimestamp: frameTimestamp,
                frameDisplayZoom: frameDisplayZoom,
                at: CACurrentMediaTime()
            )
        }
    }

    public func zoomAuditLogSummary(maxLines: Int = 80) -> String {
        zoomStateLock.withLock { zoomController.formattedAuditSummary(maxLines: maxLines) }
    }

    private func buildCurrentZoomHardwareConfig(for device: AVCaptureDevice? = nil) -> ZoomHardwareConfig {
        let cam = device ?? activeCamera
        let isTele = (cam?.deviceType == .builtInTelephotoCamera)
        let maxDev = isDualCameraActive
            ? min(maxZoom, cam?.activeFormat.videoMaxZoomFactor ?? maxZoom)
            : maxZoom
        return ZoomHardwareConfig(
            displayMultiplier: displayMultiplier,
            minDeviceZoom: minZoom,
            maxDeviceZoom: max(minZoom, maxDev),
            hasPhysicalUltraWide: hasUltraWideLens,
            allowsSimulatedUltraWide: UltraWideWarpEngine.live.isSupported,
            isDualCameraActive: isDualCameraActive,
            isFrontCamera: currentCameraPosition == .front,
            isStandaloneTelephoto: isTele,
            telephotoOpticalDisplayZoom: telephotoOpticalDisplayZoom ?? 2.0,
            opticalSwitchoverDisplayZooms: opticalDisplayZoomOptions,
            maxDisplayZoomCap: 10.0
        )
    }

    /// SINGLE authoritative display -> hardware device zoom conversion chokepoint.
    public func convertDisplayZoomToDeviceZoom(_ displayZoom: CGFloat) -> CGFloat {
        let cfg = buildCurrentZoomHardwareConfig()
        return DisplayDeviceZoomMapper.deviceZoom(forDisplayZoom: displayZoom, config: cfg)
    }

    /// SINGLE authoritative hardware device -> display zoom conversion chokepoint.
    public func convertDeviceZoomToDisplayZoom(_ deviceZoom: CGFloat) -> CGFloat {
        let cfg = buildCurrentZoomHardwareConfig()
        let sim: CGFloat? = (!hasUltraWideLens && isSimulatedUltraWideActive) ? simulatedUltraWideFactor : nil
        return DisplayDeviceZoomMapper.displayZoom(forDeviceZoom: deviceZoom, config: cfg, simulatedUltraWideFactor: sim)
    }

    /// SINGLE hardware write chokepoint for `camera.videoZoomFactor`.
    /// Caller MUST hold `camera.lockForConfiguration()` on `sessionQueue`.
    @discardableResult
    private func commitDeviceZoomUnlocked(
        on camera: AVCaptureDevice,
        targetDeviceZoom: CGFloat,
        displayZoom: CGFloat,
        source: ZoomCommandSource,
        reason: String,
        logToFile: Bool = true
    ) -> CGFloat {
        let oldDev = camera.videoZoomFactor
        let minAllowed = max(1.0, camera.minAvailableVideoZoomFactor)
        let formatMax = camera.activeFormat.videoMaxZoomFactor
        let maxAllowed = max(minAllowed, min(camera.maxAvailableVideoZoomFactor, min(formatMax, max(self.maxZoom, minAllowed))))
        let clampedDev = max(minAllowed, min(targetDeviceZoom.isFinite ? targetDeviceZoom : minAllowed, maxAllowed))
        if camera.isRampingVideoZoom {
            camera.cancelVideoZoomRamp()
        }
        camera.videoZoomFactor = clampedDev
        let actualDev = camera.videoZoomFactor
        self.currentZoom = actualDev
        if logToFile {
            let oldDisp = self.convertDeviceZoomToDisplayZoom(oldDev)
            let actualDisp = self.convertDeviceZoomToDisplayZoom(actualDev)
            CameraLogger.info(
                String(
                    format: "ZOOM_WRITE [%@] disp=%.2fx->%.2fx (req=%.2fx) dev=%.2f->%.2f mult=%.1f reason=%@",
                    source.rawValue, Double(oldDisp), Double(actualDisp), Double(displayZoom),
                    Double(oldDev), Double(actualDev), Double(self.displayMultiplier), reason
                ),
                category: .capture
            )
        }
        return actualDev
    }

    /// Central KVO observer handler: suppresses transient AVFoundation `1.0` resets during format/preset reconfig
    /// and prevents KVO jitter from fighting an active smooth `CADisplayLink` ramp.
    private func handleExternalZoomKVO(_ rawDeviceZoom: CGFloat) {
        let acceptedDisplay: CGFloat? = zoomStateLock.withLock {
            zoomController.handleExternalHardwareZoomObservation(rawDeviceZoom, at: CACurrentMediaTime())
        }
        guard acceptedDisplay != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onLiveZoomFactorChanged?(rawDeviceZoom)
        }
    }

    private func startSmoothZoomDisplayLink() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.smoothZoomDisplayLink != nil { return }
            let proxy = SmoothZoomDisplayLinkProxy(owner: self)
            let link = CADisplayLink(target: proxy, selector: #selector(SmoothZoomDisplayLinkProxy.tick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
            }
            link.add(to: .main, forMode: .common)
            self.smoothZoomDisplayLinkProxy = proxy
            self.smoothZoomDisplayLink = link
        }
    }

    private func stopSmoothZoomDisplayLink() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.smoothZoomDisplayLink?.invalidate()
            self.smoothZoomDisplayLink = nil
            self.smoothZoomDisplayLinkProxy = nil
        }
    }

    fileprivate func handleSmoothZoomDisplayLinkTick() {
        let tickDecision: (step: ZoomStepOutput, shouldRun: Bool) = zoomStateLock.withLock {
            guard zoomController.isTransitioning else {
                return (zoomController.step(at: CACurrentMediaTime()), false)
            }
            if zoomTickInFlight {
                return (
                    ZoomStepOutput(
                        isAnimating: true,
                        didFinishThisStep: false,
                        displayZoom: zoomController.currentDisplayZoom,
                        deviceZoom: zoomController.currentDeviceZoom,
                        progress: 0,
                        source: zoomController.activeSource
                    ),
                    false
                )
            }
            zoomTickInFlight = true
            let step = zoomController.step(at: CACurrentMediaTime())
            return (step, true)
        }

        if !tickDecision.shouldRun {
            if !tickDecision.step.isAnimating {
                stopSmoothZoomDisplayLink()
            }
            return
        }

        let step = tickDecision.step
        sessionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.zoomStateLock.withLock { self.zoomTickInFlight = false }
            }
            guard !self.isPhotoCaptureInFlight, let camera = self.activeCamera else {
                self.zoomStateLock.withLock {
                    self.zoomController.cancelActiveTransition(at: CACurrentMediaTime(), reason: "smoothTick.cameraUnavailable")
                }
                self.stopSmoothZoomDisplayLink()
                let pending = self.zoomStateLock.withLock { () -> (@MainActor (CGFloat?) -> Void)? in
                    let cb = self.pendingSmoothZoomCompletion
                    self.pendingSmoothZoomCompletion = nil
                    return cb
                }
                if let pending {
                    DispatchQueue.main.async { pending(nil) }
                }
                return
            }

            let simUW = DisplayDeviceZoomMapper.usesSimulatedUltraWide(
                displayZoom: step.displayZoom,
                source: step.source,
                config: self.buildCurrentZoomHardwareConfig(for: camera)
            )
            self.isSimulatedUltraWideActive = simUW
            self.simulatedUltraWideFactor = simUW ? step.displayZoom : 1.0

            var actualDev = self.currentZoom
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.deviceType == .builtInTripleCamera || camera.deviceType == .builtInDualCamera || camera.deviceType == .builtInDualWideCamera {
                    self.configureConstituentDeviceSwitching(for: camera)
                }
                actualDev = self.commitDeviceZoomUnlocked(
                    on: camera,
                    targetDeviceZoom: step.deviceZoom,
                    displayZoom: step.displayZoom,
                    source: step.source,
                    reason: step.didFinishThisStep ? "smoothRamp.finish" : "smoothRamp.tick",
                    logToFile: step.didFinishThisStep
                )
            } catch {
                CameraLogger.error("CameraService: Loi cap nhat tick zoom muot", error: error, category: .capture)
            }

            let finished = step.didFinishThisStep || !step.isAnimating
            let completionToCall: (@MainActor (CGFloat?) -> Void)? = finished
                ? self.zoomStateLock.withLock {
                    let cb = self.pendingSmoothZoomCompletion
                    self.pendingSmoothZoomCompletion = nil
                    return cb
                }
                : nil
            if finished {
                self.stopSmoothZoomDisplayLink()
            }
            let reportedDev = actualDev
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onLiveZoomFactorChanged?(reportedDev)
                if finished {
                    self.delegate?.cameraService(self, didChangeZoomFactor: reportedDev)
                    completionToCall?(reportedDev)
                }
            }
        }
    }

    /// True physical optical lens switchover rungs in display zoom units (never includes simulated 0.5x or digital-only steps).
    public var opticalDisplayZoomOptions: [CGFloat] {
        var rungs: [CGFloat] = [1.0]
        if hasUltraWideLens {
            rungs.append(0.5)
        }
        if hasPhysicalTelephotoLens, let tele = telephotoOpticalDisplayZoom, tele > 1.05 {
            rungs.append(tele)
        }
        return Array(Set(rungs)).sorted()
    }

    /// Hardware sensor upscale threshold in display zoom units (above this threshold frames require digital upscaling).
    public var displayZoomUpscaleThreshold: CGFloat {
        let opticalMax = opticalDisplayZoomOptions.max() ?? 1.0
        guard let rawThresh = activeCamera?.activeFormat.videoZoomFactorUpscaleThreshold,
              rawThresh.isFinite, rawThresh > 0.5 else {
            return max(2.4, opticalMax * 1.35)
        }
        let disp = convertDeviceZoomToDisplayZoom(rawThresh)
        return max(opticalMax, min(6.0, disp.isFinite ? disp : max(2.4, opticalMax * 1.35)))
    }

    public private(set) var flashMode: AVCaptureDevice.FlashMode = .auto
    public private(set) var isLivePhotoMode = false
    public private(set) var selectedVideoFormatOption: VideoFormatOption = .hd60
    public private(set) var selectedVideoCodec: VideoCodec = .hevc
    public private(set) var currentCaptureMode: CameraCaptureMode = .photo

    /// Goc nhin ngang cua dinh dang camera hien tai (do)
    public var currentVideoFieldOfView: Double? {
        if let fov = activeCamera?.activeFormat.videoFieldOfView, fov > 0 {
            return Double(fov)
        }
        return nil
    }

    /// Goc nhin hieu dung videoFieldOfView dua tren camera vat ly dang active hoac fallback theo loai ong kinh
    public var effectiveVideoFieldOfView: Double {
        if let fov = currentVideoFieldOfView {
            return fov
        }
        if currentCameraPosition == .front {
            return CompositionTuning.defaultCameraFOVFront
        }
        if let deviceType = activeCamera?.deviceType {
            if deviceType == .builtInUltraWideCamera {
                return CompositionTuning.defaultCameraFOVRearUltraWide
            } else if deviceType == .builtInTelephotoCamera {
                return CompositionTuning.defaultCameraFOVTelephoto
            }
        }
        return CompositionTuning.defaultCameraFOVWide
    }

    // Callback thong bao do phan giai va FPS video phan cung
    public var onActiveVideoFormatChanged: ((String) -> Void)?

    public static func findCandidateVideoFormats(for camera: AVCaptureDevice, option: VideoFormatOption) -> [AVCaptureDevice.Format] {
        let targetWidth = option.width
        let targetHeight = option.height
        let targetFPS = option.fps
        let matched = camera.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let maxDim = max(dims.width, dims.height)
            let minDim = min(dims.width, dims.height)
            let matchesRes = (minDim == targetHeight && maxDim == targetWidth) ||
                             (minDim >= targetHeight && maxDim >= targetWidth && targetWidth >= 3840)
            guard matchesRes else { return false }
            return format.videoSupportedFrameRateRanges.contains { range in
                range.minFrameRate <= (targetFPS + 1.5) && range.maxFrameRate >= (targetFPS - 1.5)
            }
        }
        return matched.sorted { f1, f2 in
            // Ưu tiên góc nhìn rộng nhất (videoFieldOfView lớn nhất) để tránh các format bị crop tâm 1.4x-1.6x
            if abs(f1.videoFieldOfView - f2.videoFieldOfView) > 0.5 {
                return f1.videoFieldOfView > f2.videoFieldOfView
            }
            if f1.isVideoBinned != f2.isVideoBinned {
                return f1.isVideoBinned
            }
            return false
        }
    }

    public func isVideoFormatSupportedByHardware(_ option: VideoFormatOption) -> Bool {
        if let camera = activeCamera {
            let candidates = Self.findCandidateVideoFormats(for: camera, option: option)
            if !candidates.isEmpty { return true }
        }
        if currentCameraPosition == .back,
           let wideCam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) {
            let wideCandidates = Self.findCandidateVideoFormats(for: wideCam, option: option)
            if !wideCandidates.isEmpty { return true }
        }
        return false
    }

    public var supportedVideoFormatOptions: [VideoFormatOption] {
        guard let _ = activeCamera else { return VideoFormatOption.allCases }
        let supported = VideoFormatOption.allCases.filter { isVideoFormatSupportedByHardware($0) }
        return supported.isEmpty ? [.hd30] : supported
    }

    // All capture state belongs to sessionQueue. RAW and its processed preview
    // are delivered separately and may arrive in either order.
    private struct PhotoRequest {
        let id: Int64
        let format: PhotoSaveFormat
        let highResolution: Bool
        let isLivePhoto: Bool
        var fileData: Data?
        var processedData: Data?
        var preview: CGImage?
        var movieURL: URL?
        var iso: Float = 100
        var shutter: Double = 1.0 / 125.0
        var error: Error?
        var failureReported = false
        var stillDelivered = false
        var didNotifyStillCaptured = false
    }
    private var pendingPhoto: PhotoRequest?
    private var inFlightPhotoRequests: [Int64: PhotoRequest] = [:]
    private var lastStatsUpdateTime: TimeInterval = 0
    private var lastPublishedISO: Float = -1
    private var lastPublishedShutterString: String = ""
    private var lastPublishedLensPosition: Float = -1
    private var isPhotoCaptureInFlight = false
    private var desiredCaptureMode: CameraCaptureMode = .photo
    private var pendingModeCompletion: ((Bool) -> Void)?
    private var recordingState: CameraRecordingState = .idle
    private var wantsRecording = false
    private var recordingStopCommandIssued = false
    private var recordingURL: URL?
    private var recordingInterruptionError: Error?
    private var wantsSessionRunning = false
    private var pendingVideoFormatChange = false
    private var appliedVideoFormatOption: VideoFormatOption?

    private var notificationObservers: [NSObjectProtocol] = []
    private var multiCamNotificationObservers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        let savedDuration = UserDefaults.standard.double(forKey: Self.smoothZoomDurationDefaultsKey)
        if savedDuration >= ZoomAnimationProfile.minConfigurableDuration && savedDuration <= ZoomAnimationProfile.maxConfigurableDuration {
            zoomStateLock.withLock {
                zoomController.animationProfile.baseOneOctaveDuration = savedDuration
            }
        }
        CameraLogger.registerZoomAuditProvider { [weak self] in
            self?.zoomAuditLogSummary(maxLines: 80) ?? "(CameraService chưa khởi tạo)"
        }
    }

    // Called only from sessionQueue. Delegate notifications are serialized on main.
    private func publishRecordingState(_ state: CameraRecordingState, force: Bool = false) {
        guard recordingState != state || force else { return }
        recordingState = state
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.cameraService(self, didChangeRecordingState: state)
        }
    }

    private func publishSessionRunning(_ running: Bool, force: Bool = false) {
        if !force {
            guard isSessionRunning != running else { return }
        }
        isSessionRunning = running
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.cameraService(self, didChangeSessionRunning: running)
        }
    }

    private func reportRecordingFailure(_ error: Error) {
        self.videoDataOutput.connection(with: .video)?.isEnabled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.cameraService(self, didFailRecordingWithError: error)
        }
    }

    private func completePendingMode(_ success: Bool) {
        guard let completion = pendingModeCompletion else { return }
        pendingModeCompletion = nil
        DispatchQueue.main.async { completion(success) }
    }

    deinit {
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        multiCamNotificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        zoomObservation?.invalidate()
        constituentObservation?.invalidate()
        smoothZoomDisplayLink?.invalidate()
        smoothZoomDisplayLink = nil
        smoothZoomDisplayLinkProxy = nil
    }

    private func configureConstituentDeviceSwitching(for camera: AVCaptureDevice) {
        if #available(iOS 15.0, *) {
            if camera.activePrimaryConstituentDeviceSwitchingBehavior != .unsupported {
                camera.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
                CameraLogger.info("CameraService: Da kich hoat .auto constituent switching cho telephoto", category: .capture)
            }
        }
    }

    /// Runs all direct `AVCaptureDevice` access on the camera session queue.
    /// UI-facing services use this boundary instead of reading mutable hardware state cross-thread.
    @discardableResult
    public func scheduleDeviceConfiguration(
        after delay: TimeInterval = 0,
        operation: @escaping (AVCaptureDevice) -> Void
    ) -> DispatchWorkItem {
        let workItem = DispatchWorkItem { [weak self] in
            guard let camera = self?.activeCamera else { return }
            operation(camera)
        }
        let safeDelay = delay.isFinite ? max(0, delay) : 0
        sessionQueue.asyncAfter(deadline: .now() + safeDelay, execute: workItem)
        return workItem
    }

    /// Configure while the session is stopped: intrinsics describe each
    /// captured image, rather than a commanded zoom the lens has not reached.
    private func configureTrackingConnection(_ connection: AVCaptureConnection) {
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
        if !captureSession.isRunning && connection.isCameraIntrinsicMatrixDeliverySupported {
            connection.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
    }

    /// An explicit user re-pin cancels an earlier AI lens ramp at its current
    /// physical zoom. Configuration and the actual zoom read share sessionQueue.
    public func cancelZoomRamp() {
        let pending = zoomStateLock.withLock { () -> (@MainActor (CGFloat?) -> Void)? in
            zoomController.cancelActiveTransition(at: CACurrentMediaTime(), reason: "cancelZoomRamp")
            let cb = pendingSmoothZoomCompletion
            pendingSmoothZoomCompletion = nil
            return cb
        }
        stopSmoothZoomDisplayLink()
        sessionQueue.async { [weak self] in
            guard let self, let camera = self.activeCamera else {
                if let pending { DispatchQueue.main.async { pending(nil) } }
                return
            }
            do {
                try camera.lockForConfiguration()
                if camera.isRampingVideoZoom {
                    camera.cancelVideoZoomRamp()
                }
                let zoom = camera.videoZoomFactor
                camera.unlockForConfiguration()
                self.currentZoom = zoom
                DispatchQueue.main.async { [weak self] in
                    self?.onLiveZoomFactorChanged?(zoom)
                    pending?(zoom)
                }
            } catch {
                CameraLogger.error("Không thể dừng AI zoom khi đặt lại mục tiêu", error: error, category: .capture)
                if let pending { DispatchQueue.main.async { pending(nil) } }
            }
        }
    }

    // MARK: - Session Setup
    public func setupSession(completion: @escaping (Bool) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            if self.videoDeviceInput != nil {
                DispatchQueue.main.async { completion(true) }
                return
            }
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .photo

            let deviceDiscovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .builtInTripleCamera,
                    .builtInDualCamera,
                    .builtInDualWideCamera,
                    .builtInWideAngleCamera
                ],
                mediaType: .video,
                position: .back
            )

            guard let camera = deviceDiscovery.devices.first else {
                self.captureSession.commitConfiguration()
                DispatchQueue.main.async { completion(false) }
                return
            }

            self.activeCamera = camera
            self.currentCameraPosition = .back
            self.wideCameraDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            self.ultraWideCameraDevice = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
            let teleDiscovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTelephotoCamera],
                mediaType: .video,
                position: .back
            )
            self.telephotoCameraDevice = teleDiscovery.devices.first ?? AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
            self.multiCameraDevice = (camera.deviceType != .builtInWideAngleCamera && camera.deviceType != .builtInTelephotoCamera) ? camera : AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera],
                mediaType: .video,
                position: .back
            ).devices.first
            self.zoomStateLock.withLock {
                _ = self.zoomController.beginCameraReconfiguration(reason: "setupSession", at: CACurrentMediaTime())
            }
            self.zoomObservation?.invalidate()
            self.zoomObservation = camera.observe(\.videoZoomFactor, options: [.new]) { [weak self] _, change in
                guard let newValue = change.newValue else { return }
                self?.handleExternalZoomKVO(newValue)
            }
            if #available(iOS 15.0, *) {
                self.constituentObservation?.invalidate()
                self.constituentObservation = camera.observe(\.activePrimaryConstituent, options: [.initial, .new]) { _, change in
                    if let device = change.newValue as? AVCaptureDevice {
                        CameraLogger.info("CameraService: Cam vat ly hoat dong: \(device.localizedName)", category: .capture)
                    }
                }
            }
            self.minZoom = camera.minAvailableVideoZoomFactor
            self.maxZoom = min(camera.maxAvailableVideoZoomFactor, 10.0)

            // Cau hinh ty le zoom chuan phong cach Apple Camera App
            let switchFactors = camera.virtualDeviceSwitchOverVideoZoomFactors
            if camera.deviceType == .builtInTripleCamera, let firstSwitch = switchFactors.first {
                let wideBase = CGFloat(firstSwitch.doubleValue)
                self.displayMultiplier = wideBase
                self.hasUltraWideLens = true
                self.defaultDisplayZoom = 1.0

                var options: [CGFloat] = [0.5, 1.0, 2.0]
                if switchFactors.count >= 2 {
                    let teleDeviceZoom = CGFloat(switchFactors[1].doubleValue)
                    let teleDisplay = round((teleDeviceZoom / wideBase) * 10) / 10
                    self.telephotoOpticalDeviceZoom = teleDeviceZoom
                    self.telephotoOpticalDisplayZoom = teleDisplay
                    self.hasPhysicalTelephotoLens = true
                    if !options.contains(teleDisplay) {
                        options.append(teleDisplay)
                    }
                }
                if self.maxZoom >= wideBase * 3.0 && !options.contains(3.0) {
                    options.append(3.0)
                }
                if self.maxZoom >= wideBase * 5.0 && !options.contains(5.0) {
                    options.append(5.0)
                }
                options = options.filter { ($0 * wideBase) <= self.maxZoom && $0 <= 10.0 }
                self.availableDisplayZoomOptions = Array(Set(options)).sorted()
                CameraLogger.info("CameraService: Khoi tao Triple Camera Apple (Wide Base: \(wideBase), Tele Options: \(options))", category: .capture)
            } else if camera.deviceType == .builtInDualCamera, let teleSwitch = switchFactors.first {
                let teleZoom = CGFloat(teleSwitch.doubleValue)
                self.telephotoOpticalDeviceZoom = teleZoom
                self.telephotoOpticalDisplayZoom = teleZoom
                self.hasPhysicalTelephotoLens = true
                self.displayMultiplier = 1.0
                self.hasUltraWideLens = false
                self.defaultDisplayZoom = 1.0
                var options: [CGFloat] = [0.5, 1.0, teleZoom]
                if self.maxZoom >= 3.0 && !options.contains(3.0) { options.append(3.0) }
                if self.maxZoom >= 5.0 && !options.contains(5.0) { options.append(5.0) }
                options = options.filter { $0 <= self.maxZoom && $0 <= 10.0 }
                self.availableDisplayZoomOptions = Array(Set(options)).sorted()
                CameraLogger.info("CameraService: Khoi tao Dual Camera Wide+Tele (Tele Zoom: \(teleZoom), Options: \(options))", category: .capture)
            } else if camera.deviceType == .builtInDualWideCamera, let firstSwitch = switchFactors.first {
                let wideBase = CGFloat(firstSwitch.doubleValue)
                self.displayMultiplier = wideBase
                self.hasUltraWideLens = true
                self.defaultDisplayZoom = 1.0
                var options: [CGFloat] = [0.5, 1.0, 2.0]
                if self.maxZoom >= wideBase * 3.0 && !options.contains(3.0) { options.append(3.0) }
                if self.maxZoom >= wideBase * 5.0 && !options.contains(5.0) { options.append(5.0) }
                options = options.filter { ($0 * wideBase) <= self.maxZoom && $0 <= 10.0 }
                self.availableDisplayZoomOptions = Array(Set(options)).sorted()
                CameraLogger.info("CameraService: Khoi tao Dual Wide Camera (Wide Base: \(wideBase), Options: \(options))", category: .capture)
            } else {
                self.displayMultiplier = 1.0
                self.hasUltraWideLens = false
                self.defaultDisplayZoom = 1.0
                var options: [CGFloat] = [0.5, 1.0, 2.0]
                if self.maxZoom >= 3.0 && !options.contains(3.0) { options.append(3.0) }
                if self.maxZoom >= 5.0 && !options.contains(5.0) { options.append(5.0) }
                options = options.filter { $0 <= self.maxZoom && $0 <= 10.0 }
                self.availableDisplayZoomOptions = Array(Set(options)).sorted()
            }

            if self.telephotoCameraDevice != nil {
                self.hasPhysicalTelephotoLens = true
                if self.telephotoOpticalDisplayZoom == nil {
                    self.telephotoOpticalDisplayZoom = 2.0
                    self.telephotoOpticalDeviceZoom = 2.0
                }
            }

            if self.hasPhysicalTelephotoLens, let teleOptical = self.telephotoOpticalDisplayZoom, !self.availableDisplayZoomOptions.contains(teleOptical) {
                self.availableDisplayZoomOptions.append(teleOptical)
                self.availableDisplayZoomOptions.sort()
            }

            // Dat muc zoom khoi dong mac dinh la 1.0x (Cam bien chinh Wide sac net chuan xac)
            let initialCfg = self.buildCurrentZoomHardwareConfig(for: camera)
            let initialRestored = self.zoomStateLock.withLock {
                self.zoomController.endCameraReconfiguration(
                    newConfig: initialCfg,
                    overrideDisplayZoom: 1.0,
                    reason: "setupSession.init",
                    at: CACurrentMediaTime()
                )
            }
            let initialDeviceZoom = initialRestored.deviceZoom
            self.currentZoom = initialDeviceZoom

            do {
                try camera.lockForConfiguration()
                self.configureConstituentDeviceSwitching(for: camera)
                _ = self.commitDeviceZoomUnlocked(
                    on: camera,
                    targetDeviceZoom: initialDeviceZoom,
                    displayZoom: 1.0,
                    source: .lensInit,
                    reason: "setupSession.preCommit",
                    logToFile: false
                )
                if camera.activeFormat.isVideoHDRSupported {
                    camera.automaticallyAdjustsVideoHDREnabled = true
                }
                if camera.activeFormat.supportedColorSpaces.contains(.P3_D65) {
                    camera.activeColorSpace = .P3_D65
                    CameraLogger.info("CameraService: Da kich hoat Apple Wide Color P3 (.P3_D65) cho Live View va Chup anh", category: .capture)
                }
                if camera.isLowLightBoostSupported {
                    camera.automaticallyEnablesLowLightBoostWhenAvailable = false
                }
                // Viewfinder khong bao gio duoc xuong duoi 30fps trong nha
                let previewFloor = CMTime(value: 1, timescale: 30)
                if camera.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 30 }),
                   CMTimeCompare(camera.activeVideoMaxFrameDuration, previewFloor) > 0 {
                    camera.activeVideoMaxFrameDuration = previewFloor
                }
                camera.unlockForConfiguration()
            } catch {
                CameraLogger.error("Khong the bat HDR/LowLightBoost/P3/Zoom/Constituent", error: error, category: .capture)
            }

            do {
                let videoInput = try AVCaptureDeviceInput(device: camera)
                if self.captureSession.canAddInput(videoInput) {
                    self.captureSession.addInput(videoInput)
                    self.videoDeviceInput = videoInput
                }

                // Audio input va Audio data output chi them vao session khi o che do Video
                // (O che do Chup anh khong can microphone de tranh tuyet doi xung dot voi cuoc goi dien / VoIP)
                if self.desiredCaptureMode.isVideo {
                    self.addAudioInputAndOutputInternal()
                    self.configureAudioSessionForStereoCapture()
                }

                // Video Data Output for Real-time Vision
                if self.captureSession.canAddOutput(self.videoDataOutput) {
                    self.captureSession.addOutput(self.videoDataOutput)
                    self.videoDataOutput.alwaysDiscardsLateVideoFrames = true
                    self.videoDataOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
                    ]
                    // Dat SAU videoSettings de khong bi reset ve buffer 4K
                    self.videoDataOutput.automaticallyConfiguresOutputBufferDimensions = false
                    self.videoDataOutput.deliversPreviewSizedOutputBuffers = true
                    if let connection = self.videoDataOutput.connection(with: .video) {
                        self.configureTrackingConnection(connection)
                        if connection.isVideoRotationAngleSupported(90) {
                            connection.videoRotationAngle = 90
                        }
                    }
                    self.videoDataOutput.setSampleBufferDelegate(self, queue: self.videoDataQueue)
                }

                // Photo Output
                if self.captureSession.canAddOutput(self.photoOutput) {
                    self.captureSession.addOutput(self.photoOutput)
                    self.photoOutput.maxPhotoQualityPrioritization = .quality
                    if self.isVirtualMultiCameraDevice(camera) {
                        self.rearVirtualSupportsAppleProRAW = self.photoOutput.isAppleProRAWSupported
                    }
                    let enableProRAWNow = self.wantsDNGPhotoMode && !self.wantsDirectBayerRAWMode && !self.desiredCaptureMode.isVideo && self.photoOutput.isAppleProRAWSupported
                    if self.photoOutput.isLivePhotoCaptureSupported {
                        self.photoOutput.isLivePhotoCaptureEnabled = self.isLivePhotoMode && !self.wantsDNGPhotoMode && !self.wantsDirectBayerRAWMode && !enableProRAWNow
                    }
                    if self.photoOutput.isAppleProRAWSupported {
                        self.photoOutput.isAppleProRAWEnabled = enableProRAWNow
                    }
                    self.updateMaxPhotoDimensions(for: camera)

                    if #available(iOS 17.0, *) {
                        if self.photoOutput.isZeroShutterLagSupported {
                            // Zero Shutter Lag khong tuong thich voi RAW capture tren AVFoundation.
                            // Dat true se khien AVFoundation nem NSInvalidArgumentException va vang app ngay lap tuc.
                            self.photoOutput.isZeroShutterLagEnabled = false
                        }
                        if self.photoOutput.isResponsiveCaptureSupported {
                            self.photoOutput.isResponsiveCaptureEnabled = false
                        }
                        if self.photoOutput.isFastCapturePrioritizationSupported {
                            self.photoOutput.isFastCapturePrioritizationEnabled = false
                        }
                        if self.photoOutput.isAutoDeferredPhotoDeliverySupported {
                            // This app saves full files and does not consume deferred proxies.
                            self.photoOutput.isAutoDeferredPhotoDeliveryEnabled = false
                        }
                    }

                    if self.photoOutput.isLivePhotoCaptureSupported {
                        CameraLogger.lifecycle(
                            "PHOTO_OUTPUT_LIVEPHOTO_CONFIG",
                            detail: "supported=true enabled=\(self.photoOutput.isLivePhotoCaptureEnabled) proRAW=\(self.photoOutput.isAppleProRAWEnabled)",
                            category: .capture
                        )
                    } else {
                        CameraLogger.warning("CameraService: isLivePhotoCaptureSupported = false", category: .capture)
                    }
                    if let connection = self.photoOutput.connection(with: .video) {
                        if connection.isVideoRotationAngleSupported(90) {
                            connection.videoRotationAngle = 90
                        }
                    }
                }

                // Movie Output: Không add sẵn vào session để tránh vô hiệu hoá Live Photo ở chế độ Ảnh
                // (Chỉ add khi người dùng chuyển sang chế độ VIDEO)

                // Initial Continuous Auto Focus & Exposure setup
                try camera.lockForConfiguration()
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                if camera.isSmoothAutoFocusSupported {
                    camera.isSmoothAutoFocusEnabled = true
                }
                camera.isSubjectAreaChangeMonitoringEnabled = true
                camera.unlockForConfiguration()

                // Block-based observers must be retained and removed by token. Removing `self`
                // does not unregister block observers and leaked one set on every reconfiguration.
                self.notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
                self.notificationObservers.removeAll(keepingCapacity: true)

                let subjectAreaObserver = NotificationCenter.default.addObserver(
                    forName: AVCaptureDevice.subjectAreaDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    guard let self = self else { return }
                    if let device = notification.object as? AVCaptureDevice,
                       device == self.activeCamera {
                        self.onSubjectAreaDidChange?()
                    }
                }

                // Session Interruption Observers (Tu dong phuc hoi camera preview khi het gian doan hoac khi co cuoc goi)
                let interruptedObserver = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.wasInterruptedNotification,
                    object: self.captureSession,
                    queue: nil
                ) { [weak self] notification in
                    self?.sessionQueue.async { [weak self] in
                        guard let self else { return }
                        let rawReason = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                        let reason = rawReason.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
                        CameraLogger.warning("CameraService: AVCaptureSession was interrupted. Ly do: \(String(describing: reason)) (raw: \(rawReason ?? -1))", category: .capture)

                        if reason == .audioDeviceInUseByAnotherClient {
                            CameraLogger.warning("CameraService: Micro dang duoc su dung boi cuoc goi (Phone/VoIP/Zalo/Messenger). Go bo audio input de tiep tuc duy tri camera preview va chup anh.", category: .capture)
                            self.isAudioInputDisabledForCall = true
                            if self.recordingState != .idle {
                                self.recordingInterruptionError = CameraServiceError.recordingInterrupted
                                self.stopRecordingInternal()
                            }
                            self.removeAudioInputAndOutputInternal()

                            // Sau khi go bo audioInput, AVFoundation lap tuc huy gian doan cho luong video
                            let stillInterrupted = self.captureSession.isInterrupted
                            let isRunning = self.captureSession.isRunning
                            if !stillInterrupted && isRunning && self.wantsSessionRunning {
                                self.publishSessionRunning(true)
                                return
                            }
                        }

                        self.publishSessionRunning(false)
                        if self.activeDirectRAWBurstController != nil {
                            self.activeDirectRAWBurstController?.cancel()
                        }
                        if self.recordingState != .idle {
                            self.recordingInterruptionError = CameraServiceError.recordingInterrupted
                            self.stopRecordingInternal()
                        }
                    }
                }

                let interruptionEndedObserver = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.interruptionEndedNotification,
                    object: self.captureSession,
                    queue: nil
                ) { [weak self] _ in
                    self?.sessionQueue.async { [weak self] in
                        guard let self else { return }
                        CameraLogger.info("CameraService: AVCaptureSession interruption ended", category: .capture)
                        self.isAudioInputDisabledForCall = false
                        if self.wantsSessionRunning && !self.captureSession.isRunning {
                            self.captureSession.startRunning()
                        }
                        if self.wantsSessionRunning && self.currentCaptureMode.isVideo {
                            self.addAudioInputAndOutputInternal()
                            self.configureAudioSessionForStereoCaptureAsync(cameraPosition: self.currentCameraPosition, force: true)
                        }
                        self.publishSessionRunning(self.wantsSessionRunning && self.captureSession.isRunning && !self.captureSession.isInterrupted)
                    }
                }

                let audioInterruptionObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] notification in
                    guard let userInfo = notification.userInfo,
                          let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                          let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                    self?.sessionQueue.async { [weak self] in
                        guard let self else { return }
                        if type == .began {
                            self.audioSessionQueue.async { [weak self] in
                                self?.isAudioSessionPreparedForVideo = false
                            }
                        } else if type == .ended {
                            CameraLogger.info("CameraService: Cuoc goi ket thuc, phuc hoi san sang cho audio capture", category: .capture)
                            self.isAudioInputDisabledForCall = false
                            if self.wantsSessionRunning && self.currentCaptureMode.isVideo {
                                self.addAudioInputAndOutputInternal()
                                self.configureAudioSessionForStereoCaptureAsync(cameraPosition: self.currentCameraPosition, force: true)
                            }
                        }
                    }
                }

                let runtimeErrorObserver = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.runtimeErrorNotification,
                    object: self.captureSession,
                    queue: nil
                ) { [weak self] notification in
                    let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
                    self?.sessionQueue.async { [weak self] in
                        guard let self else { return }
                        self.publishSessionRunning(false)
                        if self.activeDirectRAWBurstController != nil {
                            self.activeDirectRAWBurstController?.cancel()
                        }
                        if self.recordingState != .idle {
                            self.recordingInterruptionError = error ?? CameraServiceError.recordingInterrupted
                            self.stopRecordingInternal()
                        }
                        if let error {
                            CameraLogger.error("CameraService: session runtime error", error: error, category: .capture)
                        }
                        let isMediaServicesReset = (error as? AVError)?.code == .mediaServicesWereReset
                        if isMediaServicesReset && self.wantsSessionRunning && !self.captureSession.isInterrupted {
                            if !self.captureSession.isRunning { self.captureSession.startRunning() }
                            self.publishSessionRunning(self.captureSession.isRunning)
                        }
                    }
                }
                self.notificationObservers = [subjectAreaObserver, interruptedObserver, interruptionEndedObserver, audioInterruptionObserver, runtimeErrorObserver]

                self.captureSession.commitConfiguration()
                // Re-assert 1.0x display zoom AFTER sessionPreset/input commit because AVFoundation may reset
                // videoZoomFactor to 1.0 (= 0.5x Ultra-Wide on Triple/DualWide) on commitConfiguration().
                let postCommitDeviceZoom = self.convertDisplayZoomToDeviceZoom(1.0)
                if abs(camera.videoZoomFactor - postCommitDeviceZoom) > 0.01 {
                    if let _ = try? camera.lockForConfiguration() {
                        _ = self.commitDeviceZoomUnlocked(
                            on: camera,
                            targetDeviceZoom: postCommitDeviceZoom,
                            displayZoom: 1.0,
                            source: .lensInit,
                            reason: "setupSession.postCommitRestore",
                            logToFile: true
                        )
                        camera.unlockForConfiguration()
                    }
                }
                self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
                DispatchQueue.main.async { completion(true) }
            } catch {
                self.captureSession.commitConfiguration()
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    // MARK: - Start / Stop Session
    public func start(completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            self.wantsSessionRunning = true
            self.setTelemetrySuppressed(false)
            if self.currentCaptureMode.isVideo {
                self.configureAudioSessionForStereoCapture()
            }
            // Neu session dang bi gian doan do audioInput khi dang trong cuoc goi, go bo audioInput de khoi phuc video preview
            if self.captureSession.isInterrupted, self.audioDeviceInput != nil {
                self.removeAudioInputAndOutputInternal()
            }
            if self.videoDeviceInput != nil && !self.captureSession.isRunning && !self.captureSession.isInterrupted {
                CameraLogger.lifecycle("SESSION_START_BEGIN", detail: "pos=\(self.currentCameraPosition == .front ? "front" : "back") mode=\(self.currentCaptureMode.rawValue)", category: .capture)
                self.captureSession.startRunning()
                CameraLogger.lifecycle("SESSION_START_END", detail: "running=\(self.captureSession.isRunning)", category: .capture)
            }
            let running = self.captureSession.isRunning && !self.captureSession.isInterrupted
            self.publishSessionRunning(running)
            if let completion { DispatchQueue.main.async { completion(running) } }
        }
    }

    public func stop() {
        zoomStateLock.withLock {
            zoomController.cancelActiveTransition(at: CACurrentMediaTime(), reason: "CameraService.stop")
            pendingSmoothZoomCompletion = nil
        }
        stopSmoothZoomDisplayLink()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.wantsSessionRunning = false
            if self.recordingState != .idle { self.stopRecordingInternal() }
            if self.isDualCameraActive {
                self.stopDualCamera()
            }
            if self.captureSession.isRunning {
                CameraLogger.lifecycle("SESSION_STOP_BEGIN", category: .capture)
                self.captureSession.stopRunning()
                CameraLogger.lifecycle("SESSION_STOP_END", detail: "running=\(self.captureSession.isRunning)", category: .capture)
            }
            UnifiedMetalColorEngine.shared.flushCaches()
            self.publishSessionRunning(false)
        }
    }

    // MARK: - 3-Tier Freeze Controls (Telemetry Gate & Epoch-Safe Deep Freeze)

    /// Suppresses non-recording 4Hz camera telemetry & 25Hz audio VU meter dispatches to the main thread
    /// during Tier 1 (Soft Freeze) and Tier 2 (Deep Freeze) without disrupting active video recording.
    public func setTelemetrySuppressed(_ suppressed: Bool) {
        freezeStateLock.lock()
        isTelemetrySuppressedFlag = suppressed
        freezeStateLock.unlock()
    }

    /// Arms a one-shot callback fired on the main queue as soon as the first fresh live camera frame arrives
    /// after resuming from freeze (lets UI dissolve the frozen-frame blur veil with 0 black frames).
    public func armFirstFreshFrameNotification() {
        freezeStateLock.lock()
        awaitingFirstFrameAfterResumeFlag = true
        freezeStateLock.unlock()
    }

    /// Epoch-safe Tier 2 Deep Freeze: stops single-cam or MultiCam hardware cleanly on serial `sessionQueue`
    /// without destroying Dual Camera configuration, and optionally deactivates the capture audio route
    /// so gallery/video-editor playback gets clean stereo speaker output.
    public func suspendForDeepFreeze(epoch: UInt64, deactivateAudioSession: Bool) {
        setTelemetrySuppressed(true)
        zoomStateLock.withLock {
            zoomController.cancelActiveTransition(at: CACurrentMediaTime(), reason: "CameraService.suspendForDeepFreeze")
            pendingSmoothZoomCompletion = nil
        }
        stopSmoothZoomDisplayLink()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if epoch < self.latestFreezeCommandEpoch {
                CameraLogger.lifecycle("FREEZE_SUSPEND_STALE", detail: "epoch=\(epoch) latest=\(self.latestFreezeCommandEpoch)", category: .capture)
                return
            }
            self.latestFreezeCommandEpoch = epoch
            self.wantsSessionRunning = false

            if self.recordingState != .idle {
                self.stopRecordingInternal()
            }

            if self.isDualCameraActive, let multiSession = self.multiCamSession {
                if multiSession.isRunning {
                    CameraLogger.lifecycle("MULTICAM_FREEZE_STOP", detail: "epoch=\(epoch)", category: .capture)
                    multiSession.stopRunning()
                }
                self.wasMultiCamSuspendedForFreeze = true
                self.multiCamFrameLock.lock()
                self.latestMultiCamPixelBuffer = nil
                self.latestFrontMultiCamPixelBuffer = nil
                self.multiCamFrameLock.unlock()
            } else if self.captureSession.isRunning {
                CameraLogger.lifecycle("SESSION_FREEZE_STOP", detail: "epoch=\(epoch)", category: .capture)
                self.captureSession.stopRunning()
            }

            if deactivateAudioSession {
                self.audioSessionQueue.async { [weak self] in
                    self?.isAudioSessionPreparedForVideo = false
                    // Only deactivate if our capture session is holding .playAndRecord so we never disrupt
                    // active media playback in PhotoGallery / VideoPreview!
                    let session = AVAudioSession.sharedInstance()
                    if session.category == .playAndRecord {
                        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                    }
                }
            }

            UnifiedMetalColorEngine.shared.flushCaches()
            self.publishSessionRunning(false)
        }
    }

    /// Epoch-safe wakeup from Tier 2 Deep Freeze: FIFO-ordered on `sessionQueue`, restoring either MultiCam
    /// or single-cam capture seamlessly and ignoring superseded epochs from rapid open/close bounces.
    public func resumeFromDeepFreeze(epoch: UInt64, completion: ((Bool) -> Void)? = nil) {
        armFirstFreshFrameNotification()
        sessionQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            if epoch < self.latestFreezeCommandEpoch {
                CameraLogger.lifecycle("FREEZE_RESUME_STALE", detail: "epoch=\(epoch) latest=\(self.latestFreezeCommandEpoch)", category: .capture)
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            self.latestFreezeCommandEpoch = epoch
            self.wantsSessionRunning = true

            if self.isDualCameraActive, let multiSession = self.multiCamSession {
                if self.currentCaptureMode.isVideo {
                    self.configureAudioSessionForStereoCapture()
                }
                if !multiSession.isRunning && !multiSession.isInterrupted {
                    CameraLogger.lifecycle("MULTICAM_FREEZE_START", detail: "epoch=\(epoch)", category: .capture)
                    multiSession.startRunning()
                }
                self.wasMultiCamSuspendedForFreeze = false
                let running = multiSession.isRunning && !multiSession.isInterrupted
                self.setTelemetrySuppressed(false)
                self.publishSessionRunning(running, force: true)
                if let completion { DispatchQueue.main.async { completion(running) } }
                return
            }

            if self.currentCaptureMode.isVideo {
                self.configureAudioSessionForStereoCapture()
            }
            if self.captureSession.isInterrupted, self.audioDeviceInput != nil {
                self.removeAudioInputAndOutputInternal()
            }
            if self.videoDeviceInput != nil && !self.captureSession.isRunning && !self.captureSession.isInterrupted {
                CameraLogger.lifecycle("SESSION_FREEZE_START", detail: "epoch=\(epoch) pos=\(self.currentCameraPosition == .front ? "front" : "back")", category: .capture)
                self.captureSession.startRunning()
            }
            let running = self.captureSession.isRunning && !self.captureSession.isInterrupted
            self.setTelemetrySuppressed(false)
            self.publishSessionRunning(running, force: true)
            if let completion { DispatchQueue.main.async { completion(running) } }
        }
    }

    /// Chọn định dạng MultiCam nhẹ và ổn định nhất (ưu tiên binned 720p/1080p 420v/420f @ 30fps)
    /// để tổng băng thông ISP + hardwareCost luôn dưới ngưỡng 1.0, triệt tiêu hoàn toàn lỗi FigCaptureSession abort (SIGNAL 6).
    private static func selectStableMultiCamFormat(for device: AVCaptureDevice, prefer720p: Bool = false) -> AVCaptureDevice.Format? {
        let multiFormats = device.formats.filter { $0.isMultiCamSupported }
        let yuvFormats = multiFormats.filter {
            let sub = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                   sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        let pool = yuvFormats.isEmpty ? multiFormats : yuvFormats
        let binnedPool = pool.filter { $0.isVideoBinned }
        let candidates = binnedPool.isEmpty ? pool : binnedPool

        let supports30FPS: (AVCaptureDevice.Format) -> Bool = { fmt in
            fmt.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }

        if prefer720p {
            if let f720 = candidates.first(where: {
                let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return d.width == 1280 && d.height == 720 && supports30FPS($0)
            }) { return f720 }
        }

        if let f1080 = candidates.first(where: {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return d.width == 1920 && d.height == 1080 && supports30FPS($0)
        }) { return f1080 }

        if let f720 = candidates.first(where: {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return d.width == 1280 && d.height == 720 && supports30FPS($0)
        }) { return f720 }

        return candidates.first(where: supports30FPS) ?? candidates.first
    }

    /// Khôi phục hoàn toàn input của session đơn sau khi kết thúc MultiCam.
    private func reattachSingleSessionInput() {
        let cameraToRestore = savedSingleSessionCamera ?? multiCameraDevice ?? wideCameraDevice ?? activeCamera
        guard let camera = cameraToRestore else { return }

        if videoDeviceInput == nil {
            videoDeviceInput = try? AVCaptureDeviceInput(device: camera)
        }
        guard let input = videoDeviceInput else { return }

        captureSession.beginConfiguration()
        if !captureSession.inputs.contains(input), captureSession.canAddInput(input) {
            captureSession.addInput(input)
        }
        if let connection = videoDataOutput.connection(with: .video) {
            configureTrackingConnection(connection)
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = currentCameraPosition == .front
            }
        }
        if let connection = movieFileOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if let connection = photoOutput.connection(with: .video) { configurePhotoConnection(connection) }
        captureSession.commitConfiguration()

        activeCamera = camera
        zoomObservation?.invalidate()
        zoomObservation = camera.observe(\.videoZoomFactor, options: [.new]) { [weak self] _, change in
            guard let newValue = change.newValue else { return }
            self?.handleExternalZoomKVO(newValue)
        }
        if #available(iOS 15.0, *) {
            constituentObservation?.invalidate()
            constituentObservation = camera.observe(\.activePrimaryConstituent, options: [.initial, .new]) { _, change in
                if let device = change.newValue as? AVCaptureDevice {
                    CameraLogger.info("CameraService: Cam vat ly hoat dong: \(device.localizedName)", category: .capture)
                }
            }
        }
    }

    /// Hủy cấu hình MultiCam dở dang và khôi phục an toàn session đơn.
    private func abortDualSetup(_ session: AVCaptureMultiCamSession) {
        clearMultiCamNotificationObservers()
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        session.connections.forEach { session.removeConnection($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.inputs.forEach { session.removeInput($0) }
        session.commitConfiguration()

        if let primaryCam = wideCameraDevice, let savedFormat = savedPrimaryActiveFormat {
            do {
                try primaryCam.lockForConfiguration()
                primaryCam.activeFormat = savedFormat
                primaryCam.unlockForConfiguration()
            } catch {
                CameraLogger.error("Lỗi khôi phục activeFormat khi hủy MultiCam", error: error, category: .capture)
            }
        }
        reattachSingleSessionInput()
        if let cam = activeCamera {
            let cfg = buildCurrentZoomHardwareConfig(for: cam)
            let restored = zoomStateLock.withLock {
                zoomController.endCameraReconfiguration(
                    newConfig: cfg,
                    overrideDisplayZoom: defaultDisplayZoom,
                    reason: "abortDualSetup.restore",
                    at: CACurrentMediaTime()
                )
            }
            if let _ = try? cam.lockForConfiguration() {
                _ = commitDeviceZoomUnlocked(
                    on: cam,
                    targetDeviceZoom: restored.deviceZoom,
                    displayZoom: restored.displayZoom,
                    source: .systemRestore,
                    reason: "abortDualSetup.restore",
                    logToFile: true
                )
                cam.unlockForConfiguration()
            }
        }
        savedPrimaryActiveFormat = nil
        savedSingleSessionCamera = nil
        multiCamPrimaryPreviewLayer = nil
        secondaryPreviewLayer = nil
        if wantsSessionRunning && !captureSession.isRunning { captureSession.startRunning() }
        publishSessionRunning(captureSession.isRunning && !captureSession.isInterrupted)
    }

    // MARK: - Dual Concurrent Camera Session Management
    public func startDualCamera(primaryPreviewLayer: AVCaptureVideoPreviewLayer? = nil, completion: @escaping (Bool) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            guard AVCaptureMultiCamSession.isMultiCamSupported else {
                CameraLogger.warning("Thiết bị không hỗ trợ AVCaptureMultiCamSession", category: .capture)
                DispatchQueue.main.async { completion(false) }
                return
            }
            guard !self.isDualCameraActive else {
                DispatchQueue.main.async { completion(true) }
                return
            }

            // 1. Ngắt KVO và giải phóng hoàn toàn AVCaptureDeviceInput của Virtual Triple/Dual Camera
            // khỏi captureSession đơn để nhả hoàn toàn quyền độc chiếm cảm biến góc rộng vật lý.
            self.zoomStateLock.withLock {
                _ = self.zoomController.beginCameraReconfiguration(reason: "startDualCamera", at: CACurrentMediaTime())
            }
            self.zoomObservation?.invalidate()
            self.zoomObservation = nil
            self.constituentObservation?.invalidate()
            self.constituentObservation = nil
            self.isMultiCamAudioAttached = false

            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            self.savedSingleSessionCamera = self.activeCamera
            if let singleInput = self.videoDeviceInput {
                self.captureSession.beginConfiguration()
                if self.captureSession.inputs.contains(singleInput) {
                    self.captureSession.removeInput(singleInput)
                }
                self.captureSession.commitConfiguration()
            }
            // Giải phóng hoàn toàn strong reference tới input của builtInTripleCamera
            self.videoDeviceInput = nil

            // 2. Khởi tạo AVCaptureMultiCamSession và 2 layer preview độc lập chuẩn sessionWithNoConnection
            let multiSession = AVCaptureMultiCamSession()
            let primaryDualLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: multiSession)
            primaryDualLayer.videoGravity = .resizeAspectFill
            let pipLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: multiSession)
            pipLayer.videoGravity = .resizeAspectFill

            multiSession.beginConfiguration()

            // 3. Cấu hình Camera Chính (Physical Back Wide Camera - bắt buộc dùng ống kính đơn vật lý cho MultiCam)
            guard let primaryCamera = self.wideCameraDevice ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
                multiSession.commitConfiguration()
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }
            self.savedPrimaryActiveFormat = primaryCamera.activeFormat

            guard let primaryInput = try? AVCaptureDeviceInput(device: primaryCamera),
                  multiSession.canAddInput(primaryInput) else {
                multiSession.commitConfiguration()
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }
            multiSession.addInputWithNoConnections(primaryInput)
            self.activeCamera = primaryCamera

            // 4. Chọn định dạng Binned MultiCam 1080p/720p @ 30fps SAU khi gắn vào multiSession
            if let bestPrimaryFormat = Self.selectStableMultiCamFormat(for: primaryCamera, prefer720p: false) {
                do {
                    try primaryCamera.lockForConfiguration()
                    primaryCamera.activeFormat = bestPrimaryFormat
                    let fps30 = CMTime(value: 1, timescale: 30)
                    if bestPrimaryFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                        primaryCamera.activeVideoMinFrameDuration = fps30
                        primaryCamera.activeVideoMaxFrameDuration = fps30
                    }
                    let maxAllowedZoom = min(primaryCamera.activeFormat.videoMaxZoomFactor, primaryCamera.maxAvailableVideoZoomFactor)
                    self.minZoom = 1.0
                    self.maxZoom = min(10.0, maxAllowedZoom)
                    let dualCfg = ZoomHardwareConfig(
                        displayMultiplier: 1.0,
                        minDeviceZoom: 1.0,
                        maxDeviceZoom: self.maxZoom,
                        hasPhysicalUltraWide: false,
                        allowsSimulatedUltraWide: false,
                        isDualCameraActive: true,
                        isFrontCamera: false,
                        isStandaloneTelephoto: false,
                        telephotoOpticalDisplayZoom: 2.0,
                        opticalSwitchoverDisplayZooms: [1.0],
                        maxDisplayZoomCap: 10.0
                    )
                    self.zoomStateLock.withLock {
                        _ = self.zoomController.endCameraReconfiguration(
                            newConfig: dualCfg,
                            overrideDisplayZoom: 1.0,
                            reason: "startDualCamera",
                            at: CACurrentMediaTime()
                        )
                    }
                    _ = self.commitDeviceZoomUnlocked(
                        on: primaryCamera,
                        targetDeviceZoom: 1.0,
                        displayZoom: 1.0,
                        source: .lensInit,
                        reason: "startDualCamera.primary",
                        logToFile: true
                    )
                    if primaryCamera.isFocusModeSupported(.continuousAutoFocus) {
                        primaryCamera.focusMode = .continuousAutoFocus
                    }
                    if primaryCamera.isExposureModeSupported(.continuousAutoExposure) {
                        primaryCamera.exposureMode = .continuousAutoExposure
                    }
                    primaryCamera.unlockForConfiguration()
                } catch {
                    CameraLogger.error("Lỗi cấu hình activeFormat cho Primary Camera MultiCam", error: error, category: .capture)
                }
            }

            // 5. Kết nối Primary Video Port tới multiCamVideoDataOutput (phục vụ AI + chụp ảnh nhanh không tốn cổng PhotoOutput)
            self.multiCamVideoDataOutput.alwaysDiscardsLateVideoFrames = true
            self.multiCamVideoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            self.multiCamVideoDataOutput.setSampleBufferDelegate(self, queue: self.videoDataQueue)

            let primaryVideoPort = primaryInput.ports(for: .video, sourceDeviceType: primaryCamera.deviceType, sourceDevicePosition: primaryCamera.position).first
                ?? primaryInput.ports.first(where: { $0.mediaType == .video })

            if let primaryVideoPort, multiSession.canAddOutput(self.multiCamVideoDataOutput) {
                multiSession.addOutputWithNoConnections(self.multiCamVideoDataOutput)
                let dataConn = AVCaptureConnection(inputPorts: [primaryVideoPort], output: self.multiCamVideoDataOutput)
                if multiSession.canAddConnection(dataConn) {
                    multiSession.addConnection(dataConn)
                    if dataConn.isVideoRotationAngleSupported(90) {
                        dataConn.videoRotationAngle = 90
                    }
                    if dataConn.isVideoStabilizationSupported {
                        dataConn.preferredVideoStabilizationMode = .standard
                    }
                }
            }

            // 6. Kết nối Primary Video Port tới primaryDualLayer
            if let primaryVideoPort {
                let primaryLayerConn = AVCaptureConnection(inputPort: primaryVideoPort, videoPreviewLayer: primaryDualLayer)
                if multiSession.canAddConnection(primaryLayerConn) {
                    multiSession.addConnection(primaryLayerConn)
                    if primaryLayerConn.isVideoRotationAngleSupported(90) {
                        primaryLayerConn.videoRotationAngle = 90
                    }
                    if primaryLayerConn.isVideoMirroringSupported {
                        primaryLayerConn.automaticallyAdjustsVideoMirroring = false
                        primaryLayerConn.isVideoMirrored = false
                    }
                }
            }

            // 7. Cấu hình Camera Phụ (Front Wide Camera) cho khung PIP
            guard let frontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) else {
                multiSession.commitConfiguration()
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }

            guard let secondaryInput = try? AVCaptureDeviceInput(device: frontCamera),
                  multiSession.canAddInput(secondaryInput) else {
                multiSession.commitConfiguration()
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }
            multiSession.addInputWithNoConnections(secondaryInput)

            if let bestSecondaryFormat = Self.selectStableMultiCamFormat(for: frontCamera, prefer720p: true) {
                do {
                    try frontCamera.lockForConfiguration()
                    frontCamera.activeFormat = bestSecondaryFormat
                    let fps30 = CMTime(value: 1, timescale: 30)
                    if bestSecondaryFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                        frontCamera.activeVideoMinFrameDuration = fps30
                        frontCamera.activeVideoMaxFrameDuration = fps30
                    }
                    let maxFrontZoom = min(frontCamera.activeFormat.videoMaxZoomFactor, 2.0)
                    frontCamera.videoZoomFactor = max(1.0, min(frontCamera.videoZoomFactor, maxFrontZoom))
                    if frontCamera.isExposureModeSupported(.continuousAutoExposure) {
                        frontCamera.exposureMode = .continuousAutoExposure
                    }
                    frontCamera.unlockForConfiguration()
                } catch {
                    CameraLogger.error("Lỗi cấu hình activeFormat cho Secondary Camera MultiCam", error: error, category: .capture)
                }
            }

            if let frontVideoPort = secondaryInput.ports(for: .video, sourceDeviceType: frontCamera.deviceType, sourceDevicePosition: .front).first
                ?? secondaryInput.ports.first(where: { $0.mediaType == .video }) {
                let pipConnection = AVCaptureConnection(inputPort: frontVideoPort, videoPreviewLayer: pipLayer)
                if multiSession.canAddConnection(pipConnection) {
                    multiSession.addConnection(pipConnection)
                    if pipConnection.isVideoRotationAngleSupported(90) {
                        pipConnection.videoRotationAngle = 90
                    }
                    if pipConnection.isVideoMirroringSupported {
                        pipConnection.automaticallyAdjustsVideoMirroring = false
                        pipConnection.isVideoMirrored = true
                    }
                }

                self.frontMultiCamVideoDataOutput.alwaysDiscardsLateVideoFrames = true
                self.frontMultiCamVideoDataOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
                ]
                self.frontMultiCamVideoDataOutput.setSampleBufferDelegate(self, queue: self.frontVideoDataQueue)

                if multiSession.canAddOutput(self.frontMultiCamVideoDataOutput) {
                    multiSession.addOutputWithNoConnections(self.frontMultiCamVideoDataOutput)
                    let frontDataConn = AVCaptureConnection(inputPorts: [frontVideoPort], output: self.frontMultiCamVideoDataOutput)
                    if multiSession.canAddConnection(frontDataConn) {
                        multiSession.addConnection(frontDataConn)
                        if frontDataConn.isVideoRotationAngleSupported(90) {
                            frontDataConn.videoRotationAngle = 90
                        }
                        if frontDataConn.isVideoMirroringSupported {
                            frontDataConn.automaticallyAdjustsVideoMirroring = false
                            frontDataConn.isVideoMirrored = true
                        }
                    }
                }
            }

            // 8. Chỉ gắn Audio Input/Output cho MultiCam khi ở chế độ Video (giảm tải phần cứng và không bật chấm cam micro khi chụp ảnh!)
            if self.currentCaptureMode.isVideo {
                self.attachAudioToMultiCamWithinOpenConfig(multiSession)
            }

            multiSession.commitConfiguration()

            // Tự động hạ về 720p binned + tắt chống rung nếu phần cứng vượt ngân sách (hỗ trợ mượt trên iPhone XS/11/máy ấm)
            if multiSession.hardwareCost > 1.0 || multiSession.systemPressureCost > 1.0 {
                CameraLogger.warning("MultiCam vượt ngân sách phần cứng ban đầu (hw: \(multiSession.hardwareCost), pressure: \(multiSession.systemPressureCost)) -> hạ sang 720p ổn định", category: .capture)
                multiSession.beginConfiguration()
                if let fallback720 = Self.selectStableMultiCamFormat(for: primaryCamera, prefer720p: true) {
                    if let _ = try? primaryCamera.lockForConfiguration() {
                        primaryCamera.activeFormat = fallback720
                        let fps30 = CMTime(value: 1, timescale: 30)
                        if fallback720.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                            primaryCamera.activeVideoMinFrameDuration = fps30
                            primaryCamera.activeVideoMaxFrameDuration = fps30
                        }
                        primaryCamera.unlockForConfiguration()
                    }
                }
                if let dataConn = self.multiCamVideoDataOutput.connection(with: .video), dataConn.isVideoStabilizationSupported {
                    dataConn.preferredVideoStabilizationMode = .off
                }
                multiSession.commitConfiguration()
            }

            if self.currentCaptureMode.isVideo {
                self.configureAudioSessionForStereoCaptureAsync(cameraPosition: .back)
            }

            guard multiSession.hardwareCost <= 1.0, multiSession.systemPressureCost <= 1.0 else {
                CameraLogger.warning("MultiCam vẫn vượt ngân sách sau khi hạ 720p (hw: \(multiSession.hardwareCost), pressure: \(multiSession.systemPressureCost))", category: .capture)
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }

            multiSession.startRunning()
            guard multiSession.isRunning else {
                CameraLogger.warning("MultiCamSession không khởi chạy được, khôi phục session đơn", category: .capture)
                self.abortDualSetup(multiSession)
                DispatchQueue.main.async { completion(false) }
                return
            }

            self.multiCamSession = multiSession
            self.multiCamPrimaryPreviewLayer = primaryDualLayer
            self.secondaryCameraDevice = frontCamera
            self.secondaryDeviceInput = secondaryInput
            self.secondaryPreviewLayer = pipLayer
            self.isDualCameraActive = true
            self.registerMultiCamNotificationObservers(for: multiSession)
            self.activeRAWCaptureTier = .unsupportedFallbackHEIF
            self.publishSessionRunning(multiSession.isRunning && !multiSession.isInterrupted, force: true)

            let dualNotice = self.wantsDNGPhotoMode ? "Dual Cam không hỗ trợ RAW DNG — ảnh sẽ lưu ở định dạng HEIF." : nil
            DispatchQueue.main.async {
                self.onRAWCapabilityUpdated?(.unsupportedFallbackHEIF, dualNotice)
                self.onDualCameraStateChanged?(true)
                completion(true)
            }
        }
    }

    private func clearMultiCamNotificationObservers() {
        guard !multiCamNotificationObservers.isEmpty else { return }
        multiCamNotificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        multiCamNotificationObservers.removeAll()
    }

    private func registerMultiCamNotificationObservers(for multiSession: AVCaptureMultiCamSession) {
        clearMultiCamNotificationObservers()

        let interruptedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: multiSession,
            queue: nil
        ) { [weak self, weak multiSession] notification in
            self?.sessionQueue.async { [weak self, weak multiSession] in
                guard let self, let multiSession,
                      self.isDualCameraActive, self.multiCamSession === multiSession else { return }
                let rawReason = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                let reason = rawReason.flatMap { AVCaptureSession.InterruptionReason(rawValue: $0) }
                CameraLogger.warning("CameraService: MultiCamSession was interrupted. Ly do: \(String(describing: reason)) (raw: \(rawReason ?? -1))", category: .capture)

                if reason == .audioDeviceInUseByAnotherClient {
                    self.isAudioInputDisabledForCall = true
                    if self.recordingState != .idle {
                        self.recordingInterruptionError = CameraServiceError.recordingInterrupted
                        self.stopRecordingInternal()
                    }
                    self.detachAudioFromMultiCam(multiSession)
                    if !multiSession.isInterrupted && multiSession.isRunning && self.wantsSessionRunning {
                        self.publishSessionRunning(true)
                        return
                    }
                }

                self.publishSessionRunning(false)
                if self.recordingState != .idle {
                    self.recordingInterruptionError = CameraServiceError.recordingInterrupted
                    self.stopRecordingInternal()
                }
            }
        }

        let interruptionEndedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: multiSession,
            queue: nil
        ) { [weak self, weak multiSession] _ in
            self?.sessionQueue.async { [weak self, weak multiSession] in
                guard let self, let multiSession,
                      self.isDualCameraActive, self.multiCamSession === multiSession else { return }
                CameraLogger.info("CameraService: MultiCamSession interruption ended", category: .capture)
                self.isAudioInputDisabledForCall = false
                if self.wantsSessionRunning && !multiSession.isRunning {
                    multiSession.startRunning()
                }
                if self.wantsSessionRunning && self.currentCaptureMode.isVideo && !self.isMultiCamAudioAttached {
                    multiSession.beginConfiguration()
                    self.attachAudioToMultiCamWithinOpenConfig(multiSession)
                    multiSession.commitConfiguration()
                }
                self.publishSessionRunning(self.wantsSessionRunning && multiSession.isRunning && !multiSession.isInterrupted)
            }
        }

        let runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: multiSession,
            queue: nil
        ) { [weak self, weak multiSession] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
            self?.sessionQueue.async { [weak self, weak multiSession] in
                guard let self, let multiSession,
                      self.isDualCameraActive, self.multiCamSession === multiSession else { return }
                self.publishSessionRunning(false)
                if self.recordingState != .idle {
                    self.recordingInterruptionError = error ?? CameraServiceError.recordingInterrupted
                    self.stopRecordingInternal()
                }
                if let error {
                    CameraLogger.error("CameraService: MultiCamSession runtime error", error: error, category: .capture)
                }
                let isMediaServicesReset = (error as? AVError)?.code == .mediaServicesWereReset
                if isMediaServicesReset && self.wantsSessionRunning && !multiSession.isInterrupted {
                    if !multiSession.isRunning { multiSession.startRunning() }
                    self.publishSessionRunning(multiSession.isRunning)
                }
            }
        }

        multiCamNotificationObservers = [interruptedObserver, interruptionEndedObserver, runtimeErrorObserver]
    }

    private func attachAudioToMultiCamWithinOpenConfig(_ multiSession: AVCaptureMultiCamSession) {
        guard !isMultiCamAudioAttached, !isAudioInputDisabledForCall else { return }
        audioDataOutput.setSampleBufferDelegate(self, queue: audioDataQueue)
        if let audioDev = AVCaptureDevice.default(for: .audio),
           let aInput = try? AVCaptureDeviceInput(device: audioDev),
           multiSession.canAddInput(aInput) {
            multiSession.addInputWithNoConnections(aInput)
            if !multiSession.outputs.contains(audioDataOutput), multiSession.canAddOutput(audioDataOutput) {
                multiSession.addOutputWithNoConnections(audioDataOutput)
            }
            if let aPort = aInput.ports.first(where: { $0.mediaType == .audio }) {
                let aConn = AVCaptureConnection(inputPorts: [aPort], output: audioDataOutput)
                if multiSession.canAddConnection(aConn) {
                    multiSession.addConnection(aConn)
                    isMultiCamAudioAttached = true
                }
            }
        }
    }

    private func detachAudioFromMultiCam(_ multiSession: AVCaptureMultiCamSession) {
        guard isMultiCamAudioAttached else { return }
        multiSession.beginConfiguration()
        for conn in multiSession.connections where conn.output === audioDataOutput {
            multiSession.removeConnection(conn)
        }
        if multiSession.outputs.contains(audioDataOutput) {
            multiSession.removeOutput(audioDataOutput)
        }
        for input in multiSession.inputs {
            if let devInput = input as? AVCaptureDeviceInput, devInput.device.hasMediaType(.audio) {
                multiSession.removeInput(devInput)
            }
        }
        multiSession.commitConfiguration()
        audioDataOutput.setSampleBufferDelegate(nil, queue: nil)
        isMultiCamAudioAttached = false
    }

    public func currentMultiCamPixelBuffer() -> CVPixelBuffer? {
        guard isDualCameraActive else { return nil }
        multiCamFrameLock.lock()
        let pb = isDualCameraSwapped ? (latestFrontMultiCamPixelBuffer ?? latestMultiCamPixelBuffer) : latestMultiCamPixelBuffer
        multiCamFrameLock.unlock()
        return pb
    }

    public func stopDualCamera(primaryPreviewLayer: AVCaptureVideoPreviewLayer? = nil, completion: (((Bool) -> Void))? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            guard self.isDualCameraActive, let multiSession = self.multiCamSession else {
                DispatchQueue.main.async { completion?(true) }
                return
            }

            self.clearMultiCamNotificationObservers()

            if multiSession.isRunning {
                multiSession.stopRunning()
            }

            self.frontMultiCamVideoDataOutput.setSampleBufferDelegate(nil, queue: nil)
            self.multiCamVideoDataOutput.setSampleBufferDelegate(nil, queue: nil)

            multiSession.beginConfiguration()
            for connection in multiSession.connections {
                multiSession.removeConnection(connection)
            }
            for output in multiSession.outputs {
                multiSession.removeOutput(output)
            }
            for input in multiSession.inputs {
                multiSession.removeInput(input)
            }
            multiSession.commitConfiguration()

            if let primaryCam = self.wideCameraDevice,
               let savedFormat = self.savedPrimaryActiveFormat {
                do {
                    try primaryCam.lockForConfiguration()
                    primaryCam.activeFormat = savedFormat
                    primaryCam.unlockForConfiguration()
                } catch {
                    CameraLogger.error("Lỗi khôi phục activeFormat sau MultiCam", error: error, category: .capture)
                }
            }

            self.multiCamFrameLock.lock()
            self.latestMultiCamPixelBuffer = nil
            self.latestFrontMultiCamPixelBuffer = nil
            self.multiCamFrameLock.unlock()

            self.multiCamSession = nil
            self.multiCamPrimaryPreviewLayer = nil
            self.secondaryPreviewLayer = nil
            self.secondaryDeviceInput = nil
            self.secondaryCameraDevice = nil
            self.isDualCameraActive = false
            self.isDualCameraSwapped = false
            self.isMultiCamAudioAttached = false
            DualCameraAssetRecorder.shared.isSwapped = false

            self.reattachSingleSessionInput()
            self.savedPrimaryActiveFormat = nil
            self.savedSingleSessionCamera = nil
            self.reconcilePhotoFormatHardwareInternal(emitNotice: false)

            if !self.captureSession.isRunning && self.wantsSessionRunning {
                self.captureSession.startRunning()
            }
            if let cam = self.activeCamera {
                self.minZoom = cam.minAvailableVideoZoomFactor
                self.maxZoom = min(cam.maxAvailableVideoZoomFactor, 10.0)
                let cfg = self.buildCurrentZoomHardwareConfig(for: cam)
                let restored = self.zoomStateLock.withLock {
                    self.zoomController.endCameraReconfiguration(
                        newConfig: cfg,
                        overrideDisplayZoom: self.defaultDisplayZoom,
                        reason: "stopDualCamera.restore",
                        at: CACurrentMediaTime()
                    )
                }
                if let _ = try? cam.lockForConfiguration() {
                    self.configureConstituentDeviceSwitching(for: cam)
                    _ = self.commitDeviceZoomUnlocked(
                        on: cam,
                        targetDeviceZoom: restored.deviceZoom,
                        displayZoom: restored.displayZoom,
                        source: .systemRestore,
                        reason: "stopDualCamera.restore",
                        logToFile: true
                    )
                    cam.unlockForConfiguration()
                }
                let syncedZoom = self.currentZoom
                DispatchQueue.main.async {
                    self.delegate?.cameraService(self, didChangeZoomFactor: syncedZoom)
                }
            }
            self.publishSessionRunning(self.captureSession.isRunning && !self.captureSession.isInterrupted, force: true)
            self.applyCaptureModeIfPossible()

            DispatchQueue.main.async {
                self.onDualCameraStateChanged?(false)
                completion?(true)
            }
        }
    }

    public func currentFrontMultiCamPixelBuffer() -> CVPixelBuffer? {
        multiCamFrameLock.lock()
        defer { multiCamFrameLock.unlock() }
        return latestFrontMultiCamPixelBuffer
    }

    /// Chụp ảnh tức thì từ luồng video MultiCam khi đang bật Dual Camera (lồng ghép PIP cam trước lên cam sau theo góc người dùng đã chọn).
    private func captureDualCameraStill(wantsDNGFallbackNotice: Bool = false) {
        multiCamFrameLock.lock()
        var pixelBuffer = latestMultiCamPixelBuffer
        var frontBuffer = latestFrontMultiCamPixelBuffer
        multiCamFrameLock.unlock()

        if pixelBuffer == nil {
            for _ in 0..<6 {
                usleep(20_000)
                multiCamFrameLock.lock()
                pixelBuffer = latestMultiCamPixelBuffer
                if frontBuffer == nil {
                    frontBuffer = latestFrontMultiCamPixelBuffer
                }
                multiCamFrameLock.unlock()
                if pixelBuffer != nil { break }
            }
        }

        guard let buffer = pixelBuffer else {
            sessionQueue.async { self.isPhotoCaptureInFlight = false }
            DispatchQueue.main.async {
                self.delegate?.cameraService(self, didFailCaptureWithError: CameraServiceError.cameraNotReady)
            }
            return
        }

        isPhotoCaptureInFlight = true
        let camera = activeCamera
        let isoVal = camera?.iso ?? 100
        let expDuration = camera.map { CMTimeGetSeconds($0.exposureDuration) } ?? (1.0 / 60.0)
        let shutterVal = (expDuration.isFinite && expDuration > 0) ? expDuration : (1.0 / 60.0)
        let corner = currentDualCameraPIPCorner
        let pipScale = currentDualCameraPIPScale
        let swapped = isDualCameraSwapped
        let isPhotoAspect3x4 = !currentCaptureMode.isVideo

        DispatchQueue.main.async {
            AudioServicesPlaySystemSound(1108) // Shutter click
            HapticFeedbackService.shared.triggerShutterClick()
            if wantsDNGFallbackNotice {
                self.onRAWFallbackToHEIFNotice?("Dual Cam không hỗ trợ RAW DNG — đã chụp HEIF chất lượng cao")
            }
        }

        photoProcessingQueue.async { [weak self] in
            guard let self else { return }
            let rawMainCI: CIImage
            let rawPipCI: CIImage?
            if swapped, let fBuf = frontBuffer {
                rawMainCI = CIImage(cvPixelBuffer: fBuf)
                rawPipCI = CIImage(cvPixelBuffer: buffer)
            } else {
                rawMainCI = CIImage(cvPixelBuffer: buffer)
                rawPipCI = frontBuffer.map { CIImage(cvPixelBuffer: $0) }
            }

            let mainCI: CIImage = isPhotoAspect3x4
                ? DualCameraAssetRecorder.cropCenterToAspect(rawMainCI, targetAspect: 3.0 / 4.0)
                : rawMainCI
            let rect = mainCI.extent
            guard rect.width > 0, rect.height > 0 else {
                self.sessionQueue.async {
                    self.isPhotoCaptureInFlight = false
                    self.applyCaptureModeIfPossible()
                }
                DispatchQueue.main.async {
                    self.delegate?.cameraService(self, didFailCaptureWithError: CameraServiceError.photoProcessingFailed)
                }
                return
            }

            let finalCI: CIImage
            if let pipCI = rawPipCI {
                finalCI = DualCameraAssetRecorder.compositePIP(
                    frontCI: pipCI,
                    over: mainCI,
                    canvasWidth: rect.width,
                    canvasHeight: rect.height,
                    corner: corner,
                    scaleMultiplier: pipScale
                )
            } else {
                finalCI = mainCI
            }

            guard let cgImage = self.sharedPhotoContext.createCGImage(finalCI, from: rect) else {
                self.sessionQueue.async {
                    self.isPhotoCaptureInFlight = false
                    self.applyCaptureModeIfPossible()
                }
                DispatchQueue.main.async {
                    self.delegate?.cameraService(self, didFailCaptureWithError: CameraServiceError.photoProcessingFailed)
                }
                return
            }

            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()
            let qualityOpts: [CIImageRepresentationOption: Any] = [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.94
            ]
            let heifData = self.sharedPhotoContext.heifRepresentation(
                of: finalCI,
                format: .RGBA8,
                colorSpace: colorSpace,
                options: qualityOpts
            )
            let encodedData: Data?
            let resolvedFormat: PhotoSaveFormat
            if let heifData {
                encodedData = heifData
                resolvedFormat = .heif
            } else {
                encodedData = self.sharedPhotoContext.jpegRepresentation(of: finalCI, colorSpace: colorSpace, options: qualityOpts)
                resolvedFormat = .heif
            }

            self.sessionQueue.async {
                self.isPhotoCaptureInFlight = false
                self.applyCaptureModeIfPossible()
            }
            DispatchQueue.main.async {
                self.delegate?.cameraService(
                    self,
                    didCapturePhoto: cgImage,
                    rawData: encodedData,
                    processedCompanionData: encodedData,
                    livePhotoMovieURL: nil,
                    iso: isoVal,
                    shutterSpeed: shutterVal,
                    format: resolvedFormat,
                    requestedHighResolution: false
                )
            }
        }
    }

    // MARK: - Camera Position (Switch Front / Back)
    public func switchCamera(completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self, !self.isPhotoCaptureInFlight, self.inFlightPhotoRequests.isEmpty, self.recordingState == .idle,
                  !self.movieFileOutput.isRecording, !self.captureSession.isInterrupted,
                  self.videoDeviceInput != nil else {
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            let targetPosition: AVCaptureDevice.Position = (self.currentCameraPosition == .back) ? .front : .back
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: targetPosition == .front ? [.builtInWideAngleCamera] : [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
                mediaType: .video,
                position: targetPosition
            )
            guard let newCamera = discovery.devices.first else {
                CameraLogger.warning("CameraService: Không tìm thấy thiết bị camera cho vị trí \(targetPosition == .front ? "Trước" : "Sau")", category: .capture)
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }

            let restart = self.captureSession.isRunning
            if restart { self.captureSession.stopRunning() }
            self.captureSession.beginConfiguration()
            if let currentInput = self.videoDeviceInput {
                self.captureSession.removeInput(currentInput)
            }
            var didSwitch = false
            do {
                let newInput = try AVCaptureDeviceInput(device: newCamera)
                let factors = newCamera.virtualDeviceSwitchOverVideoZoomFactors
                let wideBase: CGFloat
                if newCamera.deviceType == .builtInTripleCamera || newCamera.deviceType == .builtInDualWideCamera {
                    wideBase = CGFloat(factors.first?.doubleValue ?? 1)
                } else {
                    wideBase = 1.0
                }
                let newMinZoom = newCamera.minAvailableVideoZoomFactor
                let newMaxZoom = max(newMinZoom, min(newCamera.maxAvailableVideoZoomFactor, wideBase * 5))
                self.zoomStateLock.withLock {
                    _ = self.zoomController.beginCameraReconfiguration(reason: "switchCamera", at: CACurrentMediaTime())
                }
                self.stopSmoothZoomDisplayLink()
                try newCamera.lockForConfiguration()
                let initialSwitchDevZoom = min(newMaxZoom, max(newMinZoom, wideBase))
                _ = self.commitDeviceZoomUnlocked(
                    on: newCamera,
                    targetDeviceZoom: initialSwitchDevZoom,
                    displayZoom: 1.0,
                    source: .lensInit,
                    reason: "switchCamera.\(targetPosition == .front ? "front" : "back")",
                    logToFile: true
                )
                if targetPosition == .back {
                    self.configureConstituentDeviceSwitching(for: newCamera)
                }
                if newCamera.isFocusModeSupported(.continuousAutoFocus) {
                    newCamera.focusMode = .continuousAutoFocus
                }
                if newCamera.isExposureModeSupported(.continuousAutoExposure) {
                    newCamera.exposureMode = .continuousAutoExposure
                }
                if newCamera.isSmoothAutoFocusSupported {
                    newCamera.isSmoothAutoFocusEnabled = true
                }
                newCamera.isSubjectAreaChangeMonitoringEnabled = true
                newCamera.unlockForConfiguration()
                if self.captureSession.canAddInput(newInput) {
                    self.captureSession.addInput(newInput)
                    self.videoDeviceInput = newInput
                    self.activeCamera = newCamera
                    self.currentCameraPosition = targetPosition
                    didSwitch = true
                    self.minZoom = newMinZoom
                    self.maxZoom = newMaxZoom
                    self.displayMultiplier = wideBase
                    self.hasUltraWideLens = wideBase > 1
                    self.availableDisplayZoomOptions = [0.5, 1, 2, 3, 5]
                        .filter { $0 * wideBase <= self.maxZoom }
                    self.defaultDisplayZoom = 1.0

                    if targetPosition == .back {
                        self.wideCameraDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                        self.ultraWideCameraDevice = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
                        let teleDiscovery = AVCaptureDevice.DiscoverySession(
                            deviceTypes: [.builtInTelephotoCamera],
                            mediaType: .video,
                            position: .back
                        )
                        self.telephotoCameraDevice = teleDiscovery.devices.first ?? AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
                        self.multiCameraDevice = (newCamera.deviceType != .builtInWideAngleCamera && newCamera.deviceType != .builtInTelephotoCamera) ? newCamera : AVCaptureDevice.DiscoverySession(
                            deviceTypes: [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera],
                            mediaType: .video,
                            position: .back
                        ).devices.first
                        if factors.count >= 2 {
                            let teleDev = CGFloat(factors[1].doubleValue)
                            self.telephotoOpticalDeviceZoom = teleDev
                            self.telephotoOpticalDisplayZoom = round((teleDev / wideBase) * 10) / 10
                            self.hasPhysicalTelephotoLens = true
                        } else if newCamera.deviceType == .builtInDualCamera, let teleSwitch = factors.first {
                            let teleDev = CGFloat(teleSwitch.doubleValue)
                            self.telephotoOpticalDeviceZoom = teleDev
                            self.telephotoOpticalDisplayZoom = teleDev
                            self.hasPhysicalTelephotoLens = true
                        } else {
                            self.hasPhysicalTelephotoLens = self.telephotoCameraDevice != nil
                            if self.hasPhysicalTelephotoLens {
                                self.telephotoOpticalDisplayZoom = 2.0
                                self.telephotoOpticalDeviceZoom = 2.0
                            } else {
                                self.telephotoOpticalDisplayZoom = nil
                                self.telephotoOpticalDeviceZoom = nil
                            }
                        }
                        if self.hasPhysicalTelephotoLens, let teleOptical = self.telephotoOpticalDisplayZoom, !self.availableDisplayZoomOptions.contains(teleOptical) {
                            self.availableDisplayZoomOptions.append(teleOptical)
                            self.availableDisplayZoomOptions.sort()
                        }
                    } else {
                        self.hasPhysicalTelephotoLens = false
                        self.telephotoOpticalDisplayZoom = nil
                        self.telephotoOpticalDeviceZoom = nil
                    }

                    self.zoomObservation?.invalidate()
                    self.zoomObservation = newCamera.observe(\.videoZoomFactor, options: [.new]) { [weak self] _, change in
                        guard let newValue = change.newValue else { return }
                        self?.handleExternalZoomKVO(newValue)
                    }
                    if #available(iOS 15.0, *) {
                        self.constituentObservation?.invalidate()
                        if targetPosition == .back {
                            self.constituentObservation = newCamera.observe(\.activePrimaryConstituent, options: [.initial, .new]) { _, change in
                                if let device = change.newValue as? AVCaptureDevice {
                                    CameraLogger.info("CameraService: Cam vat ly hoat dong: \(device.localizedName)", category: .capture)
                                }
                            }
                        }
                    }

                    if let connection = self.videoDataOutput.connection(with: .video) {
                        self.configureTrackingConnection(connection)
                        if connection.isVideoRotationAngleSupported(90) {
                            connection.videoRotationAngle = 90
                        }
                        if connection.isVideoMirroringSupported {
                            connection.automaticallyAdjustsVideoMirroring = false
                            connection.isVideoMirrored = (targetPosition == .front)
                        }
                    }
                    if let connection = self.photoOutput.connection(with: .video) {
                        self.configurePhotoConnection(connection)
                    }
                    if targetPosition == .back && self.isVirtualMultiCameraDevice(newCamera) {
                        self.rearVirtualSupportsAppleProRAW = self.photoOutput.isAppleProRAWSupported
                    }
                    let enableProRAWOnSwitch = targetPosition == .back && self.wantsDNGPhotoMode && !self.wantsDirectBayerRAWMode && !self.currentCaptureMode.isVideo && self.photoOutput.isAppleProRAWSupported
                    if self.photoOutput.isLivePhotoCaptureSupported {
                        self.photoOutput.isLivePhotoCaptureEnabled = self.isLivePhotoMode && !self.wantsDNGPhotoMode && !self.wantsDirectBayerRAWMode && !enableProRAWOnSwitch && !self.currentCaptureMode.isVideo
                    }
                    if self.photoOutput.isAppleProRAWSupported {
                        self.photoOutput.isAppleProRAWEnabled = enableProRAWOnSwitch
                    }
                    self.updateMaxPhotoDimensions(for: newCamera)
                    let switchCfg = self.buildCurrentZoomHardwareConfig(for: newCamera)
                    let restoredSwitch = self.zoomStateLock.withLock {
                        self.zoomController.endCameraReconfiguration(
                            newConfig: switchCfg,
                            overrideDisplayZoom: 1.0,
                            reason: "switchCamera.done",
                            at: CACurrentMediaTime()
                        )
                    }
                    if abs(newCamera.videoZoomFactor - restoredSwitch.deviceZoom) > 0.01,
                       let _ = try? newCamera.lockForConfiguration() {
                        _ = self.commitDeviceZoomUnlocked(
                            on: newCamera,
                            targetDeviceZoom: restoredSwitch.deviceZoom,
                            displayZoom: restoredSwitch.displayZoom,
                            source: .lensInit,
                            reason: "switchCamera.syncPostAdd",
                            logToFile: false
                        )
                        newCamera.unlockForConfiguration()
                    }
                    let initialZoom = newCamera.videoZoomFactor
                    self.currentZoom = initialZoom
                    DispatchQueue.main.async {
                        self.delegate?.cameraService(self, didChangeZoomFactor: initialZoom)
                    }
                    CameraLogger.info("CameraService: Đã chuyển sang camera \(targetPosition == .front ? "Trước" : "Sau")", category: .capture)
                } else if let currentInput = self.videoDeviceInput {
                    self.captureSession.addInput(currentInput)
                }
            } catch {
                CameraLogger.error("Không thể đổi camera sang \(targetPosition == .front ? "Trước" : "Sau")", error: error, category: .capture)
                if let currentInput = self.videoDeviceInput {
                    self.captureSession.addInput(currentInput)
                }
            }
            self.captureSession.commitConfiguration()
            if !didSwitch {
                let rollbackCfg = self.buildCurrentZoomHardwareConfig()
                self.zoomStateLock.withLock {
                    _ = self.zoomController.endCameraReconfiguration(
                        newConfig: rollbackCfg,
                        overrideDisplayZoom: nil,
                        reason: "switchCamera.rollback",
                        at: CACurrentMediaTime()
                    )
                }
            }
            if didSwitch && self.currentCaptureMode.isVideo {
                self.configureAudioSessionForStereoCapture()
            }
            if didSwitch && self.currentCaptureMode.isVideo {
                self.configureVideoFormatInternal(option: self.selectedVideoFormatOption)
            }
            if didSwitch && !self.currentCaptureMode.isVideo {
                self.reconcilePhotoFormatHardwareInternal(emitNotice: self.wantsDNGPhotoMode)
            }
            if restart { self.captureSession.startRunning() }
            self.publishSessionRunning(self.captureSession.isRunning && !self.captureSession.isInterrupted)
            let success = didSwitch && (!restart || self.captureSession.isRunning)
            if let completion { DispatchQueue.main.async { completion(success) } }
        }
    }

    // MARK: - Unified Single-Owner Zoom Control (Display Units + Logarithmic Ease-In-Out)

    /// Legacy device-unit entrypoint: converts to display zoom and delegates through the SINGLE owner.
    public func setZoomFactor(_ factor: CGFloat, completion: (@MainActor (CGFloat?) -> Void)? = nil) {
        guard factor.isFinite, factor > 0 else {
            CameraLogger.warning("CameraService: Bỏ qua zoom không hữu hạn", category: .capture)
            DispatchQueue.main.async { completion?(nil) }
            return
        }
        let disp = convertDeviceZoomToDisplayZoom(factor)
        applyUnifiedDisplayZoom(
            disp,
            source: .systemRestore,
            smooth: false,
            allowPhysicalSwitch: false,
            reason: "setZoomFactor.legacy",
            completion: completion
        )
    }

    /// Legacy device-unit smooth entrypoint: converts to display zoom and delegates through the SINGLE owner.
    public func smoothZoomFactor(to factor: CGFloat, rate: Float = 2.2) {
        guard factor.isFinite, factor > 0, rate.isFinite, rate > 0 else {
            CameraLogger.warning("CameraService: Bỏ qua zoom/rate không hợp lệ", category: .capture)
            return
        }
        let disp = convertDeviceZoomToDisplayZoom(factor)
        applyUnifiedDisplayZoom(
            disp,
            source: .auto,
            smooth: true,
            allowPhysicalSwitch: true,
            reason: "smoothZoomFactor.legacy"
        )
    }

    /// Backward-compatible display-zoom entrypoint forwarding to the SINGLE zoom owner.
    public func applyDisplayZoomWithPhysicalLensSwitching(
        _ displayZoom: CGFloat,
        smooth: Bool = false,
        rate: Float = 4.5,
        allowPhysicalSwitch: Bool = true,
        completion: (@MainActor (CGFloat?) -> Void)? = nil
    ) {
        let inferredSource: ZoomCommandSource = smooth ? .manual : .pinchContinuous
        applyUnifiedDisplayZoom(
            displayZoom,
            source: inferredSource,
            smooth: smooth,
            allowPhysicalSwitch: allowPhysicalSwitch,
            reason: smooth ? "applyDisplayZoom.smooth" : "applyDisplayZoom.direct",
            completion: completion
        )
    }

    /// SINGLE authoritative zoom command owner for ALL auto, manual, pinch, and restore zoom changes.
    /// - All calculations run in Display Zoom units inside `ZoomTransitionController`.
    /// - Auto-zoom (`.auto`) is strictly floored at `>= 1.0x` (NEVER drops to 0.5x Ultra-Wide automatically).
    /// - Smooth transitions run on a perceptually uniform logarithmic ease-in-out curve synchronized 1:1
    ///   between hardware `videoZoomFactor`, UI indicator, and `SpatialTrackingEngine`.
    public func applyUnifiedDisplayZoom(
        _ displayZoom: CGFloat,
        source: ZoomCommandSource,
        smooth: Bool = true,
        allowPhysicalSwitch: Bool = true,
        reason: String = "unified",
        completion: (@MainActor (CGFloat?) -> Void)? = nil
    ) {
        sessionQueue.async { [weak self] in
            func rejected() { DispatchQueue.main.async { completion?(nil) } }
            guard let self = self, !self.isPhotoCaptureInFlight else {
                rejected()
                return
            }
            guard displayZoom.isFinite, displayZoom > 0 else {
                CameraLogger.warning("CameraService: Bo qua zoom khong hop le (\(reason))", category: .capture)
                rejected()
                return
            }

            // 1. Evaluate guardrails, auto floor (>= 1.0x), switchover hysteresis & smooth curve in ONE place
            let cfg = self.buildCurrentZoomHardwareConfig()
            let now = CACurrentMediaTime()
            let previousPending: (@MainActor (CGFloat?) -> Void)?
            let decision: ZoomCommandDecision
            (decision, previousPending) = self.zoomStateLock.withLock {
                self.zoomController.updateHardwareConfig(cfg)
                let dec = self.zoomController.requestZoom(
                    displayZoom,
                    source: source,
                    smooth: smooth,
                    reason: reason,
                    at: now
                )
                let prev = dec.isAccepted ? self.pendingSmoothZoomCompletion : nil
                if dec.isAccepted {
                    self.pendingSmoothZoomCompletion = (dec.outcome == .acceptedSmooth || dec.outcome == .acceptedRedirectedSmooth) ? completion : nil
                }
                return (dec, prev)
            }

            if let previousPending {
                let cur = self.currentZoom
                DispatchQueue.main.async { previousPending(cur) }
            }

            guard decision.isAccepted else {
                if decision.wasClampedAtAutoFloor || decision.outcome == .rejectedSwitchoverHysteresis || decision.outcome == .rejectedReversalCooldown {
                    CameraLogger.info(
                        String(
                            format: "ZOOM_GUARD [%@] outcome=%@ req=%.2fx cur=%.2fx reason=%@",
                            source.rawValue, decision.outcome.rawValue, Double(displayZoom),
                            Double(self.convertDeviceZoomToDisplayZoom(self.currentZoom)), reason
                        ),
                        category: .capture
                    )
                }
                let cur = self.currentZoom
                DispatchQueue.main.async { completion?(cur) }
                return
            }

            let effectiveTargetDisplay = decision.targetDisplayZoom
            let lockPhysicalBayerRAW = (self.wantsDirectBayerRAWMode || (self.wantsDNGPhotoMode && !self.rearVirtualSupportsAppleProRAW)) && !self.currentCaptureMode.isVideo && !self.isFrontCamera && !self.isDualCameraActive
            self.isSimulatedUltraWideActive = lockPhysicalBayerRAW ? false : decision.usesSimulatedUltraWide
            self.simulatedUltraWideFactor = self.isSimulatedUltraWideActive ? effectiveTargetDisplay : 1.0

            // 2. Physical lens switch (on non-Virtual-MultiCam back cameras OR when non-Pro Bayer RAW requires physical single lens)
            if !self.isDualCameraActive && self.currentCameraPosition == .back {
                let canSwitchDevice = self.recordingState == .idle && !self.movieFileOutput.isRecording && allowPhysicalSwitch
                let targetLens = self.resolveOpticalLensTarget(for: effectiveTargetDisplay)
                self.currentOpticalLensTarget = targetLens

                if lockPhysicalBayerRAW {
                    // Non-Pro Bayer RAW mode (iPhone XS, 11, 11 Pro, 12-18 non-Pro):
                    // Keep session bound to a physical single lens (NEVER switch back to virtual multi-cam which drops Bayer RAW!).
                    let desiredPhysical: AVCaptureDevice?
                    if effectiveTargetDisplay < 0.85,
                       self.cachedUltraWideSupportsBayerRAW == true,
                       let uwCam = self.ultraWideCameraDevice {
                        desiredPhysical = uwCam
                    } else if targetLens == .telephoto, let teleCamera = self.telephotoCameraDevice {
                        desiredPhysical = teleCamera
                    } else {
                        desiredPhysical = self.wideCameraDevice ?? self.telephotoCameraDevice
                    }
                    if let physCam = desiredPhysical, self.activeCamera != physCam && canSwitchDevice {
                        CameraLogger.info("CameraService: Bayer RAW physical lens switch -> \(physCam.localizedName) (\(effectiveTargetDisplay)x)", category: .capture)
                        _ = self.switchInputDeviceInternal(to: physCam, initialDisplayZoom: effectiveTargetDisplay)
                        self.refreshActiveRAWTierOnly()
                        if self.wantsDirectBayerRAWMode {
                            let fmt = self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                                AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                            }
                            if let fmt {
                                let phase = BayerCFAPhase.from(pixelFormat: fmt)?.label ?? "BAYER"
                                self.publishDirectRAWStatus(.activePureBayer(lensName: physCam.localizedName, bayerFormat: phase))
                            } else {
                                self.publishDirectRAWStatus(.fallbackStandard(reason: "Ống kính hiện tại không hỗ trợ Bayer RAW — sẽ dùng chụp chuẩn."))
                            }
                        }
                    }
                } else if let virtualMultiCam = self.multiCameraDevice {
                    if self.activeCamera != virtualMultiCam && canSwitchDevice {
                        let canUseMultiInCurrentMode: Bool = {
                            if self.currentCaptureMode.isVideo {
                                return !Self.findCandidateVideoFormats(for: virtualMultiCam, option: self.selectedVideoFormatOption).isEmpty
                            }
                            return true
                        }()
                        if canUseMultiInCurrentMode {
                            let preserveStart = self.convertDeviceZoomToDisplayZoom(self.currentZoom)
                            if self.switchInputDeviceInternal(to: virtualMultiCam, initialDisplayZoom: smooth ? preserveStart : effectiveTargetDisplay) {
                                if self.currentCaptureMode.isVideo {
                                    self.configureVideoFormatInternal(option: self.selectedVideoFormatOption)
                                }
                            }
                        }
                    }
                } else if targetLens == .telephoto, let teleCamera = self.telephotoCameraDevice {
                    if self.activeCamera != teleCamera && canSwitchDevice {
                        CameraLogger.info("CameraService: Chuyen input session sang camera Telephoto vat ly cho zoom \(effectiveTargetDisplay)x", category: .capture)
                        if self.switchInputDeviceInternal(to: teleCamera, initialDisplayZoom: effectiveTargetDisplay) {
                            if self.currentCaptureMode.isVideo {
                                self.configureVideoFormatInternal(option: self.selectedVideoFormatOption)
                            }
                        }
                    }
                } else {
                    let targetWideCamera: AVCaptureDevice? = {
                        if self.currentCaptureMode.isVideo {
                            let multiSupportsFormat = self.multiCameraDevice.map { !Self.findCandidateVideoFormats(for: $0, option: self.selectedVideoFormatOption).isEmpty } ?? false
                            if let wide = self.wideCameraDevice,
                               !Self.findCandidateVideoFormats(for: wide, option: self.selectedVideoFormatOption).isEmpty &&
                               !multiSupportsFormat {
                                return wide
                            }
                            return self.multiCameraDevice ?? self.wideCameraDevice
                        } else {
                            return self.multiCameraDevice ?? self.wideCameraDevice
                        }
                    }()
                    if let wideCam = targetWideCamera, self.activeCamera != wideCam && canSwitchDevice {
                        CameraLogger.info("CameraService: Chuyen input session tro lai camera Wide/MultiCamera cho zoom \(effectiveTargetDisplay)x", category: .capture)
                        if self.switchInputDeviceInternal(to: wideCam, initialDisplayZoom: effectiveTargetDisplay) {
                            if self.currentCaptureMode.isVideo {
                                self.configureVideoFormatInternal(option: self.selectedVideoFormatOption)
                            }
                        }
                    }
                }
            }

            guard let currentCam = self.activeCamera else {
                rejected()
                return
            }

            // Refresh controller hardware config in case a physical input switch occurred above
            let postSwitchCfg = self.buildCurrentZoomHardwareConfig(for: currentCam)
            self.zoomStateLock.withLock {
                self.zoomController.updateHardwareConfig(postSwitchCfg)
            }

            // 3. Execute: Smooth logarithmic ease-in-out via CADisplayLink OR immediate write through SINGLE chokepoint
            if decision.outcome == .acceptedSmooth || decision.outcome == .acceptedRedirectedSmooth {
                CameraLogger.info(
                    String(
                        format: "ZOOM_RAMP_START [%@] target=%.2fx dur=%.2fs reason=%@",
                        source.rawValue, Double(effectiveTargetDisplay), decision.duration, reason
                    ),
                    category: .capture
                )
                self.startSmoothZoomDisplayLink()
                return
            }

            self.stopSmoothZoomDisplayLink()
            let targetDevZoom = DisplayDeviceZoomMapper.deviceZoom(forDisplayZoom: effectiveTargetDisplay, config: postSwitchCfg)
            do {
                try currentCam.lockForConfiguration()
                defer { currentCam.unlockForConfiguration() }
                if currentCam.deviceType == .builtInTripleCamera || currentCam.deviceType == .builtInDualCamera || currentCam.deviceType == .builtInDualWideCamera {
                    self.configureConstituentDeviceSwitching(for: currentCam)
                }
                let actualDevZoom = self.commitDeviceZoomUnlocked(
                    on: currentCam,
                    targetDeviceZoom: targetDevZoom,
                    displayZoom: effectiveTargetDisplay,
                    source: source,
                    reason: reason,
                    logToFile: source != .pinchContinuous
                )
                DispatchQueue.main.async {
                    self.onLiveZoomFactorChanged?(actualDevZoom)
                    self.delegate?.cameraService(self, didChangeZoomFactor: actualDevZoom)
                    completion?(actualDevZoom)
                }
            } catch {
                CameraLogger.error("CameraService: Loi cai dat zoom (\(reason))", error: error, category: .capture)
                rejected()
            }
        }
    }

    // MARK: - Exposure Bias
    public func setExposure(_ bias: Float) {
        setExposureBias(bias)
    }

    public func setExposureBias(_ bias: Float) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            guard bias.isFinite else {
                CameraLogger.warning("CameraService: Bỏ qua EV không hữu hạn", category: .capture)
                return
            }
            let clamped = max(camera.minExposureTargetBias, min(bias, camera.maxExposureTargetBias))
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.setExposureTargetBias(clamped, completionHandler: nil)
            } catch {
                CameraLogger.error("CameraService: Error setting exposure bias", error: error, category: .capture)
            }
        }
    }

    public var currentISO: Float {
        guard let camera = activeCamera else { return 100.0 }
        let isoVal = camera.iso
        return (isoVal.isFinite && isoVal > 0) ? isoVal : 100.0
    }

    /// True once the lens has stopped hunting. Callers pair this with a bounded timeout.
    public var isFocusSettled: Bool {
        guard let camera = activeCamera else { return true }
        return !camera.isAdjustingFocus
    }

    public var currentExposureDuration: Double {
        guard let camera = activeCamera else { return 0.016 }
        let dur = CMTimeGetSeconds(camera.exposureDuration)
        return (dur.isFinite && dur > 0) ? dur : 0.016
    }

    public var currentAperture: Float {
        guard let camera = activeCamera else { return 1.8 }
        let ap = camera.lensAperture
        return (ap.isFinite && ap > 0) ? ap : 1.8
    }

    public var onSubjectAreaDidChange: (() -> Void)?

    /// Chọn chế độ chống rung phần cứng ISP độ trễ bằng 0 (.standard) để luồng video 4K60/1080p60 luôn mượt tức thì,
    /// tránh bộ đệm lookahead 30-60 frame của .cinematicExtended gây trễ và đơ khung ngắm!
    public func bestVideoStabilizationMode(for camera: AVCaptureDevice?) -> AVCaptureVideoStabilizationMode {
        guard let camera else { return .standard }
        let format = camera.activeFormat
        if format.isVideoStabilizationModeSupported(.standard) {
            return .standard
        } else if format.isVideoStabilizationModeSupported(.auto) {
            return .auto
        }
        return .off
    }

    // MARK: - Smart Focus & Exposure (Apple Camera App Style)

    /// Chuyển đổi tọa độ chuẩn hóa UI (Top-Left 0,0) sang tọa độ AVCaptureDevice sensor (Portrait 0,0)
    public static func convertUIPointToDevicePoint(_ uiPoint: CGPoint, isFrontCamera: Bool = false) -> CGPoint {
        // Trên iOS Portrait: AVCaptureDevice point x = UI y, point y = 1.0 - UI x (sau) hoac UI x (truoc)
        let safeX = uiPoint.x.isFinite ? uiPoint.x : 0.5
        let safeY = uiPoint.y.isFinite ? uiPoint.y : 0.5
        let devX = max(0.01, min(0.99, safeY))
        let devY = max(0.01, min(0.99, isFrontCamera ? safeX : 1.0 - safeX))
        return CGPoint(x: devX, y: devY)
    }

    // MARK: - Manual Lens Focus

    public func setManualFocus(lensPosition: Float) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            guard lensPosition.isFinite else {
                CameraLogger.warning("CameraService: Bỏ qua lens position không hữu hạn", category: .capture)
                return
            }
            guard camera.isLockingFocusWithCustomLensPositionSupported else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.isSubjectAreaChangeMonitoringEnabled = false
                camera.setFocusModeLocked(lensPosition: max(0, min(1, lensPosition)), completionHandler: nil)
            } catch {
                CameraLogger.error("CameraService: Lỗi khóa vị trí lens", error: error, category: .capture)
            }
        }
    }

    public func restoreContinuousAutoFocus() {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                let center = CGPoint(x: 0.5, y: 0.5)
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = center
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = center
                }
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                } else if camera.isFocusModeSupported(.autoFocus) {
                    camera.focusMode = .autoFocus
                }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                if camera.isSmoothAutoFocusSupported {
                    camera.isSmoothAutoFocusEnabled = true
                }
                camera.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                CameraLogger.error("CameraService: Lỗi khôi phục continuous autofocus", error: error, category: .capture)
            }
        }
    }

    /// Thiết lập lấy nét & đo sáng thông minh tự động (Smart Continuous AF/AE)
    /// Giữ nguyên đo sáng ma trận toàn khung (Matrix Metering tại tâm 0.5, 0.5) cho .salientObject/.aiTarget/.center
    /// để bảo vệ bầu trời ngoài trời không bao giờ bị cháy sáng hay nhấp nháy!
    public func setSmartFocusAndExposure(at devicePoint: CGPoint, focusType: SmartFocusType = .salientObject) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            guard camera.focusMode != .locked else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }

                // Chuyển đổi từ Portrait Screen (0..1, gốc trên-trái) sang AVCaptureDevice Sensor (Landscape Right):
                let sensorFocusPoint = self.isFrontCamera
                    ? CGPoint(x: devicePoint.y, y: devicePoint.x)
                    : CGPoint(x: devicePoint.y, y: 1.0 - devicePoint.x)

                let clampedPoint = CGPoint(
                    x: max(0.05, min(0.95, sensorFocusPoint.x)),
                    y: max(0.05, min(0.95, sensorFocusPoint.y))
                )

                if camera.isSmoothAutoFocusSupported && !camera.isSmoothAutoFocusEnabled {
                    camera.isSmoothAutoFocusEnabled = true
                }
                if camera.isFocusPointOfInterestSupported {
                    let focusDelta = hypot(camera.focusPointOfInterest.x - clampedPoint.x, camera.focusPointOfInterest.y - clampedPoint.y)
                    if focusDelta >= 0.02 {
                        camera.focusPointOfInterest = clampedPoint
                    }
                    if camera.isFocusModeSupported(.continuousAutoFocus) && camera.focusMode != .continuousAutoFocus {
                        camera.focusMode = .continuousAutoFocus
                    } else if !camera.isFocusModeSupported(.continuousAutoFocus) && camera.isFocusModeSupported(.autoFocus) && camera.focusMode != .autoFocus {
                        camera.focusMode = .autoFocus
                    }
                }

                // Bảo vệ chống cháy sáng thông minh (Highlight-Clipping Protection EV):
                // Giữ nguyên Matrix Metering tại tâm (0.5, 0.5) cho .salientObject / .aiTarget / .center
                // để không chuyển sang Spot Metering vào chủ thể tối gây tăng sáng đột ngột khi khớp target.
                let exposurePoint: CGPoint
                switch focusType {
                case .face:
                    exposurePoint = CGPoint(x: clampedPoint.x * 0.20 + 0.5 * 0.80, y: clampedPoint.y * 0.20 + 0.5 * 0.80)
                case .salientObject, .aiTarget, .center:
                    exposurePoint = CGPoint(x: 0.5, y: 0.5)
                }
                let clampedExposurePoint = CGPoint(
                    x: max(0.05, min(0.95, exposurePoint.x)),
                    y: max(0.05, min(0.95, exposurePoint.y))
                )
                if camera.isExposurePointOfInterestSupported && camera.exposureMode != .locked {
                    let expDelta = hypot(camera.exposurePointOfInterest.x - clampedExposurePoint.x, camera.exposurePointOfInterest.y - clampedExposurePoint.y)
                    if expDelta >= 0.03 {
                        camera.exposurePointOfInterest = clampedExposurePoint
                    }
                    if camera.isExposureModeSupported(.continuousAutoExposure) && camera.exposureMode != .continuousAutoExposure {
                        camera.exposureMode = .continuousAutoExposure
                    }
                }


            } catch {
                CameraLogger.error("CameraService: Error configuring smart focus & exposure", error: error, category: .capture)
            }
        }
    }

    // MARK: - Focus & Exposure Tap (Người dùng chạm màn hình lấy nét thủ công)
    public func focusAndExpose(at devicePoint: CGPoint, resetExposureBias: Bool = true) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                let clampedPoint = CGPoint(
                    x: max(0.01, min(0.99, devicePoint.x)),
                    y: max(0.01, min(0.99, devicePoint.y))
                )
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = clampedPoint
                }
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                } else if camera.isFocusModeSupported(.autoFocus) {
                    camera.focusMode = .autoFocus
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = clampedPoint
                }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                } else if camera.isExposureModeSupported(.autoExpose) {
                    camera.exposureMode = .autoExpose
                }
                if resetExposureBias {
                    camera.setExposureTargetBias(0.0, completionHandler: nil)
                }
                if camera.isSmoothAutoFocusSupported {
                    camera.isSmoothAutoFocusEnabled = true
                }
                camera.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                CameraLogger.error("CameraService: Error setting focus and exposure", error: error, category: .capture)
            }
        }
    }

    public func resetFocusAndExposureToCenter(resetExposureBias: Bool = true) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                let center = CGPoint(x: 0.5, y: 0.5)
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = center
                }
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = center
                }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                if resetExposureBias {
                    camera.setExposureTargetBias(0.0, completionHandler: nil)
                }
                if camera.isSmoothAutoFocusSupported {
                    camera.isSmoothAutoFocusEnabled = true
                }
                camera.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                CameraLogger.error("CameraService: Error resetting focus/exposure to center", error: error, category: .capture)
            }
        }
    }

    public func lockFocusAndExposure(at devicePoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.isSubjectAreaChangeMonitoringEnabled = false
                let clampedPoint = CGPoint(
                    x: max(0.01, min(0.99, devicePoint.x)),
                    y: max(0.01, min(0.99, devicePoint.y))
                )
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = clampedPoint
                }
                if camera.isFocusModeSupported(.locked) {
                    camera.focusMode = .locked
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = clampedPoint
                }
                if camera.isExposureModeSupported(.locked) {
                    camera.exposureMode = .locked
                }
            } catch {
                CameraLogger.error("CameraService: Error locking AE/AF", error: error, category: .capture)
            }
        }
    }

    public func unlockFocusAndExposure() {
        sessionQueue.async { [weak self] in
            guard let self = self, let camera = self.activeCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                let center = CGPoint(x: 0.5, y: 0.5)
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = center
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = center
                }
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                camera.setExposureTargetBias(0.0, completionHandler: nil)
                if camera.isSmoothAutoFocusSupported {
                    camera.isSmoothAutoFocusEnabled = true
                }
                camera.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                CameraLogger.error("CameraService: Error unlocking AE/AF", error: error, category: .capture)
            }
        }
    }

    // MARK: - Video Recording
    public func startRecordingVideo(codec: VideoCodec? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let codec { self.selectedVideoCodec = codec }
            self.wantsRecording = true
            switch self.recordingState {
            case .idle:
                self.startRecordingInternal()
            case .starting, .recording:
                break
            case .stopping:
                // A stop requested before didStart can still be withdrawn.
                if !self.recordingStopCommandIssued { self.publishRecordingState(.starting) }
            }
        }
    }

    public func setVideoCodec(_ codec: VideoCodec) {
        sessionQueue.async { [weak self] in self?.selectedVideoCodec = codec }
    }

    public func setFlashMode(_ mode: AVCaptureDevice.FlashMode) {
        sessionQueue.async { [weak self] in self?.flashMode = mode }
    }

    public func stopRecordingVideo() {
        sessionQueue.async { [weak self] in
            self?.stopRecordingInternal()
        }
    }

    // All recording intent and hardware transitions run on sessionQueue.
    private func startRecordingInternal() {
        guard wantsRecording, recordingState == .idle else { return }

        if isDualCameraActive {
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("AlignAI_DualVideo_\(UUID().uuidString).mp4")
            recordingURL = outputURL
            recordingInterruptionError = nil
            recordingStopCommandIssued = false
            publishRecordingState(.starting)

            let corner = currentDualCameraPIPCorner
            let pipScale = currentDualCameraPIPScale
            DualCameraAssetRecorder.shared.isSwapped = isDualCameraSwapped
            if let multiSession = self.multiCamSession, !self.isMultiCamAudioAttached {
                multiSession.beginConfiguration()
                self.attachAudioToMultiCamWithinOpenConfig(multiSession)
                multiSession.commitConfiguration()
            }
            DualCameraAssetRecorder.shared.startRecording(outputURL: outputURL, codec: selectedVideoCodec, corner: corner, scale: pipScale) { [weak self] (success: Bool) in
                guard let self else { return }
                self.sessionQueue.async {
                    if success {
                        self.publishRecordingState(.recording)
                    } else {
                        self.wantsRecording = false
                        self.publishRecordingState(.idle, force: true)
                        self.reportRecordingFailure(CameraServiceError.recordingUnavailable)
                    }
                }
            }
            return
        }

        // Luon cau hinh + khoa fps format truoc (ca nhanh Effect) de sensor khong tut xuong 5-15fps
        if appliedVideoFormatOption == nil || appliedVideoFormatOption != selectedVideoFormatOption {
            configureVideoFormatInternal(option: selectedVideoFormatOption)
        }

        let hasUserColorGrade = !FilmFilterEngine.shared.activeSoftwareWhiteBalance.isIdentity
            || !FilmFilterEngine.shared.activeFilmTuning.isIdentity
            || !FilmFilterEngine.shared.activePhotographicStyle.isIdentity
            || !FilmFilterEngine.shared.activeLightLeak.isIdentity
        let isEffectRecording = isHorizonLockActive || isSimulatedUltraWideActive
            || (activeFilmPreset != nil && activeFilmPreset != .standard)
            || hasUserColorGrade
        if isEffectRecording {
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("AlignAI_Video_\(UUID().uuidString).mp4")
            recordingURL = outputURL
            recordingInterruptionError = nil
            recordingStopCommandIssued = false
            publishRecordingState(.starting)

            let effectiveOption = appliedVideoFormatOption ?? selectedVideoFormatOption
            // Giu nguyen do phan giai goc (VD: 2160x3840 4K60) va bat buffer full-resolution 420f tren videoDataOutput
            // cho UnifiedMetalColorEngine xu ly Single-Pass GPU + VideoToolbox 420v khong giam ve 1080p30.
            let rawPortraitWidth = min(effectiveOption.width, effectiveOption.height)
            let rawPortraitHeight = max(effectiveOption.width, effectiveOption.height)
            let portraitWidth = max(2, rawPortraitWidth & ~1)
            let portraitHeight = max(2, rawPortraitHeight & ~1)
            let dims = CMVideoDimensions(width: Int32(portraitWidth), height: Int32(portraitHeight))
            let fps = effectiveOption.fps

            EffectVideoAssetRecorder.shared.isHorizonLock = isHorizonLockActive
            EffectVideoAssetRecorder.shared.isSimulatedUW = isSimulatedUltraWideActive
            EffectVideoAssetRecorder.shared.simulatedFactor = simulatedUltraWideFactor
            EffectVideoAssetRecorder.shared.filmPreset = activeFilmPreset
            EffectVideoAssetRecorder.shared.filmIntensity = activeFilmIntensity
            EffectVideoAssetRecorder.shared.aiColorParams = activeAIColorParams

            configureVideoDataOutputForEffectRecording(useBiPlanarYUV: UnifiedMetalColorEngine.shared.isReady)

            if let camera = self.activeCamera {
                do {
                    try camera.lockForConfiguration()
                    defer { camera.unlockForConfiguration() }
                    if camera.isLowLightBoostSupported {
                        camera.automaticallyEnablesLowLightBoostWhenAvailable = false
                    }
                    if camera.activeFormat.isVideoHDRSupported {
                        camera.automaticallyAdjustsVideoHDREnabled = false
                        camera.isVideoHDREnabled = true
                    }
                    // Khoa lai min/max frame duration SAU commitConfiguration & HDR de sensor khong tut 60fps -> 30fps
                    self.lockCameraFrameRate(for: camera, targetFPS: fps)
                    camera.setExposureTargetBias(0.0, completionHandler: nil)
                } catch {}
            }
            audioDataOutput.connection(with: .audio)?.isEnabled = true

            EffectVideoAssetRecorder.shared.startRecording(
                outputURL: outputURL,
                dimensions: dims,
                fps: fps,
                codec: selectedVideoCodec
            ) { [weak self] (success: Bool) in
                guard let self else { return }
                self.sessionQueue.async {
                    if success {
                        self.publishRecordingState(.recording)
                    } else {
                        self.restoreVideoDataOutputFromEffectRecordingIfNeeded()
                        self.wantsRecording = false
                        self.publishRecordingState(.idle, force: true)
                        self.reportRecordingFailure(CameraServiceError.recordingUnavailable)
                    }
                }
            }
            return
        }

        // Tu dong cau hinh / khoi phuc format neu chua ap dung
        if appliedVideoFormatOption == nil || appliedVideoFormatOption != selectedVideoFormatOption {
            configureVideoFormatInternal(option: selectedVideoFormatOption)
        }

        if !captureSession.outputs.contains(movieFileOutput) && captureSession.canAddOutput(movieFileOutput) {
            captureSession.beginConfiguration()
            captureSession.addOutput(movieFileOutput)
            if let connection = movieFileOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoStabilizationSupported {
                    connection.preferredVideoStabilizationMode = self.bestVideoStabilizationMode(for: activeCamera)
                }
            }
            captureSession.commitConfiguration()
        }

        guard desiredCaptureMode.isVideo, currentCaptureMode.isVideo,
              !isPhotoCaptureInFlight, captureSession.isRunning, !captureSession.isInterrupted,
              captureSession.outputs.contains(movieFileOutput),
              let camera = activeCamera,
              let connection = movieFileOutput.connection(with: .video) else {
            CameraLogger.error("CameraService: Chua san sang quay video (desired: \(desiredCaptureMode.rawValue), current: \(currentCaptureMode.rawValue), running: \(captureSession.isRunning))", category: .capture)
            wantsRecording = false
            publishRecordingState(.idle, force: true)
            reportRecordingFailure(CameraServiceError.recordingUnavailable)
            return
        }

        let effectiveOption = appliedVideoFormatOption ?? selectedVideoFormatOption
        let targetFPS = effectiveOption.fps
        let matchingRange = camera.activeFormat.videoSupportedFrameRateRanges.first(where: {
            $0.minFrameRate <= (targetFPS + 1.5) && $0.maxFrameRate >= (targetFPS - 1.5)
        })
        let validRange = matchingRange ?? camera.activeFormat.videoSupportedFrameRateRanges.first
        do {
            try camera.lockForConfiguration()
            if let range = validRange {
                _ = range
                self.lockCameraFrameRate(for: camera, targetFPS: targetFPS)
            }
            if camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusMode = .continuousAutoFocus
            }
            if camera.isExposureModeSupported(.continuousAutoExposure) {
                camera.exposureMode = .continuousAutoExposure
            }
            if camera.isSmoothAutoFocusSupported {
                camera.isSmoothAutoFocusEnabled = true
            }
            camera.isSubjectAreaChangeMonitoringEnabled = true
            if camera.isLowLightBoostSupported {
                camera.automaticallyEnablesLowLightBoostWhenAvailable = false
            }
            if camera.activeFormat.isVideoHDRSupported {
                camera.automaticallyAdjustsVideoHDREnabled = false
                camera.isVideoHDREnabled = true
            }
            camera.setExposureTargetBias(0.0, completionHandler: nil)
            camera.unlockForConfiguration()
        } catch {
            CameraLogger.error("CameraService: Loi cau hinh camera truoc khi quay", error: error, category: .capture)
        }

        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = self.bestVideoStabilizationMode(for: camera)
        }
        if let videoDataConn = videoDataOutput.connection(with: .video), videoDataConn.isVideoStabilizationSupported {
            videoDataConn.preferredVideoStabilizationMode = .off
        }
        movieFileOutput.movieFragmentInterval = .invalid
        let availableCodecs = movieFileOutput.availableVideoCodecTypes
        let targetCodec: AVVideoCodecType = selectedVideoCodec == .hevc && availableCodecs.contains(.hevc) ? .hevc : .h264
        if availableCodecs.contains(targetCodec) {
            movieFileOutput.setOutputSettings([AVVideoCodecKey: targetCodec], for: connection)
        }

        // Luon giu videoDataOutput bat de man hinh ngam 0.5x, Histogram va AI tracking cap nhat lien tuc trong suot qua trinh quay video
        videoDataOutput.connection(with: .video)?.isEnabled = true
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlignAI_Video_\(UUID().uuidString).mov")
        recordingURL = outputURL
        recordingInterruptionError = nil
        recordingStopCommandIssued = false
        publishRecordingState(.starting)
        movieFileOutput.startRecording(to: outputURL, recordingDelegate: self)
    }

    private func stopRecordingInternal() {
        wantsRecording = false
        if isDualCameraActive {
            publishRecordingState(.stopping)
            DualCameraAssetRecorder.shared.stopRecording { [weak self] (outputURL: URL?, error: Error?) in
                guard let self else { return }
                self.sessionQueue.async {
                    self.publishRecordingState(.idle, force: true)
                    let finishedURL = outputURL ?? self.recordingURL
                    self.recordingURL = nil
                    if let url = finishedURL {
                        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
                           PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
                            PHPhotoLibrary.shared().performChanges({
                                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                            }, completionHandler: nil)
                        }
                        DispatchQueue.main.async {
                            self.delegate?.cameraService(self, didFinishRecordingVideoAt: url)
                        }
                    } else if let error = error {
                        self.reportRecordingFailure(error)
                    }
                }
            }
            return
        }

        if EffectVideoAssetRecorder.shared.isRecording {
            publishRecordingState(.stopping)
            EffectVideoAssetRecorder.shared.stopRecording { [weak self] (outputURL: URL?, error: Error?) in
                guard let self else { return }
                self.sessionQueue.async {
                    self.restoreVideoDataOutputFromEffectRecordingIfNeeded()
                    self.publishRecordingState(.idle, force: true)
                    let finishedURL = outputURL ?? self.recordingURL
                    self.recordingURL = nil
                    if let url = finishedURL {
                        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized ||
                           PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
                            PHPhotoLibrary.shared().performChanges({
                                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                            }, completionHandler: nil)
                        }
                        DispatchQueue.main.async {
                            self.delegate?.cameraService(self, didFinishRecordingVideoAt: url)
                        }
                    } else if let error = error {
                        self.reportRecordingFailure(error)
                    }
                }
            }
            return
        }

        switch recordingState {
        case .idle:
            restoreVideoDataOutputFromEffectRecordingIfNeeded()
        case .starting:
            publishRecordingState(.stopping)
            if movieFileOutput.isRecording {
                recordingStopCommandIssued = true
                movieFileOutput.stopRecording()
            } else {
                restoreVideoDataOutputFromEffectRecordingIfNeeded()
            }
        case .recording:
            publishRecordingState(.stopping)
            if movieFileOutput.isRecording {
                recordingStopCommandIssued = true
                movieFileOutput.stopRecording()
            }
        case .stopping:
            break
        }
    }

    // MARK: - Video Format Dynamic Hardware Control
    public func setVideoFormatOption(_ option: VideoFormatOption) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.selectedVideoFormatOption = option
            let formatStr: String
            if self.recordingState != .idle {
                self.pendingVideoFormatChange = true
                formatStr = "\(option.rawValue) · Se ap dung sau khi quay"
                DispatchQueue.main.async { self.onActiveVideoFormatChanged?(formatStr) }
            } else if self.currentCaptureMode.isVideo {
                self.configureVideoFormatInternal(option: option)
            } else {
                formatStr = "\(option.rawValue) · Se ap dung khi quay video"
                DispatchQueue.main.async { self.onActiveVideoFormatChanged?(formatStr) }
            }
        }
    }

    @discardableResult
    private func switchInputDeviceInternal(
        to newCamera: AVCaptureDevice,
        initialDisplayZoom: CGFloat? = nil,
        managesSessionTransaction: Bool = true
    ) -> Bool {
        guard self.recordingState == .idle, !self.movieFileOutput.isRecording else { return false }
        if self.activeCamera == newCamera { return true }
        let preservedBeforeSwitch: CGFloat
        if managesSessionTransaction {
            preservedBeforeSwitch = self.zoomStateLock.withLock {
                self.zoomController.beginCameraReconfiguration(reason: "switchInputDevice", at: CACurrentMediaTime())
            }
        } else {
            preservedBeforeSwitch = self.convertDeviceZoomToDisplayZoom(self.currentZoom)
        }
        let targetDisplayToRestore = (initialDisplayZoom?.isFinite == true && (initialDisplayZoom ?? 0) > 0)
            ? initialDisplayZoom!
            : preservedBeforeSwitch
        var reconfigEnded = !managesSessionTransaction
        defer {
            if managesSessionTransaction && !reconfigEnded {
                let fallbackCfg = self.buildCurrentZoomHardwareConfig()
                self.zoomStateLock.withLock {
                    _ = self.zoomController.endCameraReconfiguration(
                        newConfig: fallbackCfg,
                        overrideDisplayZoom: nil,
                        reason: "switchInputDevice.rollback",
                        at: CACurrentMediaTime()
                    )
                }
            }
        }
        do {
            let newInput = try AVCaptureDeviceInput(device: newCamera)
            if managesSessionTransaction {
                captureSession.beginConfiguration()
            }
            var configurationCommitted = !managesSessionTransaction
            defer {
                if managesSessionTransaction && !configurationCommitted {
                    captureSession.commitConfiguration()
                }
            }

            let previousInput = self.videoDeviceInput
            let previousCamera = self.activeCamera
            let previousDisplayMultiplier = self.displayMultiplier
            let previousHasUltraWide = self.hasUltraWideLens
            if let oldInput = previousInput {
                captureSession.removeInput(oldInput)
            }
            guard captureSession.canAddInput(newInput) else {
                if let oldInput = previousInput {
                    captureSession.addInput(oldInput)
                }
                if managesSessionTransaction {
                    configurationCommitted = true
                    captureSession.commitConfiguration()
                }
                return false
            }
            captureSession.addInput(newInput)
            self.videoDeviceInput = newInput
            self.activeCamera = newCamera
            self.minZoom = newCamera.minAvailableVideoZoomFactor
            self.maxZoom = min(newCamera.maxAvailableVideoZoomFactor, 10.0)

            // Sync displayMultiplier & Ultra-Wide flag accurately to the newly active device
            // so switching Triple/DualWide <-> physical Wide NEVER divides 1.0 by stale 2.0 (= 0.5x!).
            let switchFactors = newCamera.virtualDeviceSwitchOverVideoZoomFactors
            if (newCamera.deviceType == .builtInTripleCamera || newCamera.deviceType == .builtInDualWideCamera),
               let firstSwitch = switchFactors.first {
                self.displayMultiplier = CGFloat(firstSwitch.doubleValue)
                self.hasUltraWideLens = self.displayMultiplier > 1.0
            } else {
                self.displayMultiplier = 1.0
                self.hasUltraWideLens = false
            }

            self.zoomObservation?.invalidate()
            self.zoomObservation = newCamera.observe(\.videoZoomFactor, options: [.new]) { [weak self] _, change in
                guard let newValue = change.newValue else { return }
                self?.handleExternalZoomKVO(newValue)
            }

            if let connection = videoDataOutput.connection(with: .video) {
                configureTrackingConnection(connection)
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            }
            if let connection = movieFileOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = self.bestVideoStabilizationMode(for: newCamera) }
            }
            if let connection = photoOutput.connection(with: .video) {
                configurePhotoConnection(connection)
            }
            updateMaxPhotoDimensions(for: newCamera)

            if managesSessionTransaction {
                let newCfg = self.buildCurrentZoomHardwareConfig(for: newCamera)
                let restored = self.zoomStateLock.withLock {
                    self.zoomController.endCameraReconfiguration(
                        newConfig: newCfg,
                        overrideDisplayZoom: targetDisplayToRestore,
                        reason: "switchInputDevice.\(newCamera.deviceType.rawValue)",
                        at: CACurrentMediaTime()
                    )
                }
                reconfigEnded = true

                do {
                    try newCamera.lockForConfiguration()
                    defer { newCamera.unlockForConfiguration() }

                    if newCamera.isFocusModeSupported(.continuousAutoFocus) {
                        newCamera.focusMode = .continuousAutoFocus
                    }
                    if newCamera.isExposureModeSupported(.continuousAutoExposure) {
                        newCamera.exposureMode = .continuousAutoExposure
                    }
                    if newCamera.isSmoothAutoFocusSupported {
                        newCamera.isSmoothAutoFocusEnabled = true
                    }
                    if newCamera.activeFormat.supportedColorSpaces.contains(.P3_D65) {
                        newCamera.activeColorSpace = .P3_D65
                    }
                    newCamera.isSubjectAreaChangeMonitoringEnabled = true
                    if newCamera.deviceType == .builtInTripleCamera || newCamera.deviceType == .builtInDualCamera || newCamera.deviceType == .builtInDualWideCamera {
                        self.configureConstituentDeviceSwitching(for: newCamera)
                    }

                    _ = self.commitDeviceZoomUnlocked(
                        on: newCamera,
                        targetDeviceZoom: restored.deviceZoom,
                        displayZoom: restored.displayZoom,
                        source: .systemRestore,
                        reason: "switchInputDevice.restore",
                        logToFile: true
                    )
                } catch {
                    CameraLogger.error("CameraService: Khong the lockForConfiguration cho \(newCamera.localizedName), dang rollback", error: error, category: .capture)
                    captureSession.removeInput(newInput)
                    if let oldInput = previousInput, captureSession.canAddInput(oldInput) {
                        captureSession.addInput(oldInput)
                        self.videoDeviceInput = oldInput
                        self.activeCamera = previousCamera
                        self.displayMultiplier = previousDisplayMultiplier
                        self.hasUltraWideLens = previousHasUltraWide
                    }
                    reconfigEnded = false
                    configurationCommitted = true
                    captureSession.commitConfiguration()
                    return false
                }

                configurationCommitted = true
                captureSession.commitConfiguration()
                // Re-assert restored zoom after commitConfiguration() in case AVFoundation reset videoZoomFactor to 1.0
                if abs(newCamera.videoZoomFactor - restored.deviceZoom) > 0.01,
                   let _ = try? newCamera.lockForConfiguration() {
                    _ = self.commitDeviceZoomUnlocked(
                        on: newCamera,
                        targetDeviceZoom: restored.deviceZoom,
                        displayZoom: restored.displayZoom,
                        source: .systemRestore,
                        reason: "switchInputDevice.postCommitRestore",
                        logToFile: false
                    )
                    newCamera.unlockForConfiguration()
                }
            }

            if newCamera.deviceType == .builtInTelephotoCamera {
                self.currentOpticalLensTarget = .telephoto
            } else {
                self.currentOpticalLensTarget = .wide
            }

            return true
        } catch {
            CameraLogger.error("CameraService: Khong the chuyen sang thiet bi \(newCamera.localizedName)", error: error, category: .capture)
            return false
        }
    }

    @discardableResult
    private func configureVideoFormatInternal(
        option: VideoFormatOption,
        managesSessionTransaction: Bool = true
    ) -> Double? {
        guard !self.isDualCameraActive else {
            CameraLogger.info("CameraService: Bỏ qua configureVideoFormatInternal khi Dual Camera đang kích hoạt", category: .capture)
            return nil
        }
        appliedVideoFormatOption = nil
        guard let currentCamera = self.activeCamera else { return nil }

        var targetCamera = currentCamera
        var effectiveOption = option
        var candidates = Self.findCandidateVideoFormats(for: targetCamera, option: effectiveOption)

        // Neu format khong ho tro tren camera hien tai (nhu 4K60 tren DualCamera cua iPhone XS),
        // nhung camera goc rong vat ly (.builtInWideAngleCamera) co ho tro:
        // Tu dong chuyen input sang camera goc rong vat ly de quay 4K 60FPS muot ma nhat!
        if candidates.isEmpty && currentCameraPosition == .back {
            if let wideCamera = self.wideCameraDevice ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               wideCamera != targetCamera {
                let wideCandidates = Self.findCandidateVideoFormats(for: wideCamera, option: effectiveOption)
                if !wideCandidates.isEmpty {
                    CameraLogger.info("CameraService: Chuyen sang camera goc rong vat ly (.builtInWideAngleCamera) de ho tro \(effectiveOption.rawValue) tren iPhone XS", category: .capture)
                    if switchInputDeviceInternal(to: wideCamera, managesSessionTransaction: managesSessionTransaction) {
                        targetCamera = wideCamera
                        candidates = wideCandidates
                    }
                }
            }
        }

        // Tu dong tim format tot nhat duoc phan cung thiet bi thuc te ho tro
        if candidates.isEmpty {
            let fallbackOrder: [VideoFormatOption]
            switch option {
            case .uhd60: fallbackOrder = [.uhd30, .hd60, .hd30]
            case .uhd30: fallbackOrder = [.hd60, .hd30]
            case .hd60:  fallbackOrder = [.hd30, .uhd30]
            case .hd30:  fallbackOrder = [.hd60, .uhd30]
            }
            if let fallback = fallbackOrder.first(where: { isVideoFormatSupportedByHardware($0) }) {
                CameraLogger.warning("CameraService: Phan cung khong ho tro \(option.rawValue), tu dong chuyen fallback sang \(fallback.rawValue)", category: .capture)
                effectiveOption = fallback
                candidates = Self.findCandidateVideoFormats(for: targetCamera, option: fallback)
                self.selectedVideoFormatOption = fallback
                DispatchQueue.main.async { [weak self] in
                    self?.onSelectedVideoFormatFallback?(fallback)
                }
            }
        }

        let targetWidth = effectiveOption.width
        let targetHeight = effectiveOption.height
        let targetFPS = effectiveOption.fps

        // Chon format phan cung chuan sac net, goc nhin rong nhat (khong crop sensor), YUV 420, khong giat lag
        let preservedDisplayZoom = self.convertDeviceZoomToDisplayZoom(self.currentZoom)
        let selectedFormat = candidates.sorted { f1, f2 in
            let dims1 = CMVideoFormatDescriptionGetDimensions(f1.formatDescription)
            let dims2 = CMVideoFormatDescriptionGetDimensions(f2.formatDescription)
            let exact1 = (min(dims1.width, dims1.height) == targetHeight && max(dims1.width, dims1.height) == targetWidth)
            let exact2 = (min(dims2.width, dims2.height) == targetHeight && max(dims2.width, dims2.height) == targetWidth)
            if exact1 != exact2 { return exact1 }

            let maxFPS1 = f1.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            let maxFPS2 = f2.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            if (maxFPS1 >= (targetFPS - 1.5)) != (maxFPS2 >= (targetFPS - 1.5)) {
                return maxFPS1 >= (targetFPS - 1.5)
            }

            if abs(f1.videoFieldOfView - f2.videoFieldOfView) > 0.5 {
                return f1.videoFieldOfView > f2.videoFieldOfView
            }

            if f1.isVideoBinned != f2.isVideoBinned {
                return f1.isVideoBinned
            }

            let sub1 = CMFormatDescriptionGetMediaSubType(f1.formatDescription)
            let sub2 = CMFormatDescriptionGetMediaSubType(f2.formatDescription)
            let isYUV1 = sub1 == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || sub1 == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let isYUV2 = sub2 == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || sub2 == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            if isYUV1 != isYUV2 { return isYUV1 }

            return false
        }.first

        guard let targetFormat = selectedFormat else {
            CameraLogger.warning("CameraService: Khong tim thay format video phan cung cho \(effectiveOption.rawValue)", category: .capture)
            return nil
        }

        do {
            var effectivePreservedDisplay = preservedDisplayZoom
            var endedZoomReconfig = !managesSessionTransaction
            if managesSessionTransaction {
                let reconfigPreserved = self.zoomStateLock.withLock {
                    self.zoomController.beginCameraReconfiguration(reason: "configureVideoFormat", at: CACurrentMediaTime())
                }
                effectivePreservedDisplay = (preservedDisplayZoom.isFinite && preservedDisplayZoom > 0) ? preservedDisplayZoom : reconfigPreserved
            }
            defer {
                if managesSessionTransaction && !endedZoomReconfig {
                    let fallbackCfg = self.buildCurrentZoomHardwareConfig(for: targetCamera)
                    self.zoomStateLock.withLock {
                        _ = self.zoomController.endCameraReconfiguration(
                            newConfig: fallbackCfg,
                            overrideDisplayZoom: effectivePreservedDisplay,
                            reason: "configureVideoFormat.rollback",
                            at: CACurrentMediaTime()
                        )
                    }
                }
            }

            try targetCamera.lockForConfiguration()
            defer { targetCamera.unlockForConfiguration() }

            let needsSessionReconfig = managesSessionTransaction && ((targetCamera.activeFormat != targetFormat) || (self.captureSession.sessionPreset != .inputPriority))
            var sessionCommitted = false
            if needsSessionReconfig {
                self.captureSession.beginConfiguration()
            }
            defer {
                if needsSessionReconfig && !sessionCommitted {
                    self.captureSession.commitConfiguration()
                }
            }

            if self.captureSession.canSetSessionPreset(.inputPriority) && self.captureSession.sessionPreset != .inputPriority {
                self.captureSession.sessionPreset = .inputPriority
            }
            if targetCamera.activeFormat != targetFormat {
                targetCamera.activeFormat = targetFormat
            }
            self.minZoom = targetCamera.minAvailableVideoZoomFactor
            self.maxZoom = min(targetCamera.maxAvailableVideoZoomFactor, 10.0)

            if managesSessionTransaction {
                let updatedCfg = self.buildCurrentZoomHardwareConfig(for: targetCamera)
                let restored = self.zoomStateLock.withLock {
                    self.zoomController.endCameraReconfiguration(
                        newConfig: updatedCfg,
                        overrideDisplayZoom: effectivePreservedDisplay,
                        reason: "configureVideoFormat.restore",
                        at: CACurrentMediaTime()
                    )
                }
                endedZoomReconfig = true
                let reportedZoom = self.commitDeviceZoomUnlocked(
                    on: targetCamera,
                    targetDeviceZoom: restored.deviceZoom,
                    displayZoom: restored.displayZoom,
                    source: .systemRestore,
                    reason: "configureVideoFormat.restore",
                    logToFile: true
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.onLiveZoomFactorChanged?(reportedZoom)
                    self.delegate?.cameraService(self, didChangeZoomFactor: reportedZoom)
                }
            }

            self.lockCameraFrameRate(for: targetCamera, targetFPS: targetFPS)

            if targetCamera.isFocusModeSupported(.continuousAutoFocus) {
                targetCamera.focusMode = .continuousAutoFocus
            }
            if targetCamera.isExposureModeSupported(.continuousAutoExposure) {
                targetCamera.exposureMode = .continuousAutoExposure
            }
            if targetCamera.isSmoothAutoFocusSupported {
                targetCamera.isSmoothAutoFocusEnabled = true
            }
            targetCamera.isSubjectAreaChangeMonitoringEnabled = true

            if targetCamera.isLowLightBoostSupported {
                targetCamera.automaticallyEnablesLowLightBoostWhenAvailable = false
            }
            if targetCamera.activeFormat.isVideoHDRSupported {
                targetCamera.automaticallyAdjustsVideoHDREnabled = false
                targetCamera.isVideoHDREnabled = true
            }
            if abs(targetCamera.exposureTargetBias) > 0.01 {
                targetCamera.setExposureTargetBias(0.0, completionHandler: nil)
            }

            if needsSessionReconfig {
                sessionCommitted = true
                self.captureSession.commitConfiguration()
                // Khoa lai fps SAU commit de session khong reset frame duration ve range rong (5-15fps)
                self.lockCameraFrameRate(for: targetCamera, targetFPS: targetFPS)
            }

            // Ở chế độ Video, chọn độ phân giải ảnh tĩnh nhẹ nhất của format để ISP không cấp phát bộ đệm 48MP gây lag luồng video 4K60
            let lightVideoPhotoDim = targetFormat.supportedMaxPhotoDimensions.min(by: {
                Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
            })
            if let videoPhotoDim = lightVideoPhotoDim,
               self.captureSession.outputs.contains(self.photoOutput),
               targetCamera.activeFormat.supportedMaxPhotoDimensions.contains(where: { $0.width == videoPhotoDim.width && $0.height == videoPhotoDim.height }) {
                self.photoOutput.maxPhotoDimensions = videoPhotoDim
            }

            appliedVideoFormatOption = effectiveOption
            selectedVideoFormatOption = effectiveOption

            if managesSessionTransaction {
                let formatStr = getActiveVideoResolutionAndFPS()
                DispatchQueue.main.async { [weak self] in
                    self?.onActiveVideoFormatChanged?(formatStr)
                }
            }
            CameraLogger.info("CameraService: Khoa cung phan cung video thanh cong \(effectiveOption.rawValue) @ \(targetFPS) FPS", category: .capture)
            return targetFPS
        } catch {
            CameraLogger.error("CameraService: Loi cau hinh video format \(effectiveOption.rawValue)", error: error, category: .capture)
            return nil
        }
    }

    private func configureVideoDataOutputForEffectRecording(useBiPlanarYUV: Bool) {
        let desiredFormat: OSType = useBiPlanarYUV
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_32BGRA
        captureSession.beginConfiguration()
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(desiredFormat)
        ]
        // Dat SAU videoSettings de yeu cau AVFoundation xuat full-resolution native sensor buffer (VD: 2160x3840 4K60)
        videoDataOutput.automaticallyConfiguresOutputBufferDimensions = false
        videoDataOutput.deliversPreviewSizedOutputBuffers = false
        if let connection = videoDataOutput.connection(with: .video) {
            connection.isEnabled = true
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoStabilizationSupported {
                // Tuyệt đối tắt stabilization trên videoDataOutput để pipeline Metal 4K 60FPS không bị trễ frame
                connection.preferredVideoStabilizationMode = .off
            }
        }
        captureSession.commitConfiguration()
        isVideoDataOutputInFullResEffectMode = true
    }

    private func restoreVideoDataOutputFromEffectRecordingIfNeeded() {
        guard isVideoDataOutputInFullResEffectMode else { return }
        isVideoDataOutputInFullResEffectMode = false
        captureSession.beginConfiguration()
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        // Dat SAU videoSettings de giam lai ve buffer preview nhe khi dung quay
        videoDataOutput.automaticallyConfiguresOutputBufferDimensions = false
        videoDataOutput.deliversPreviewSizedOutputBuffers = true
        if let connection = videoDataOutput.connection(with: .video) {
            connection.isEnabled = true
            configureTrackingConnection(connection)
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
        captureSession.commitConfiguration()

        if currentCaptureMode.isVideo, let camera = activeCamera {
            let targetFPS = (appliedVideoFormatOption ?? selectedVideoFormatOption).fps
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                lockCameraFrameRate(for: camera, targetFPS: targetFPS)
            } catch {}
        }
    }

    /// Khoa CA HAI min/max frame duration = 1/fps. Neu de max duration = 1/2..1/5s thi ISP keo dai
    /// exposure o trong nha va sensor chi xuat 5-15fps. Dong thoi tat low-light-boost tu dong.
    private func lockCameraFrameRate(for camera: AVCaptureDevice, targetFPS: Double) {
        let wanted = max(1.0, targetFPS.isFinite ? targetFPS : 30.0)
        let ranges = camera.activeFormat.videoSupportedFrameRateRanges
        guard let range = ranges.first(where: {
            $0.minFrameRate <= (wanted + 0.5) && $0.maxFrameRate >= (wanted - 0.5)
        }) ?? ranges.first else { return }
        let clamped = min(max(wanted, range.minFrameRate), range.maxFrameRate)
        let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, Int(round(clamped)))))
        if CMTimeCompare(duration, camera.activeVideoMaxFrameDuration) > 0 {
            camera.activeVideoMaxFrameDuration = duration
            camera.activeVideoMinFrameDuration = duration
        } else {
            camera.activeVideoMinFrameDuration = duration
            camera.activeVideoMaxFrameDuration = duration
        }
        if camera.isLowLightBoostSupported {
            camera.automaticallyEnablesLowLightBoostWhenAvailable = false
        }
    }

    private func updateMaxPhotoDimensions(for camera: AVCaptureDevice) {
        guard let maximumPhotoDimensions = camera.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) else { return }
        photoOutput.maxPhotoDimensions = maximumPhotoDimensions
    }

    // MARK: - Capture Mode & Live Photo Dynamic Control
    public func updateCaptureMode(_ mode: CameraCaptureMode, completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            if self.desiredCaptureMode != mode || completion != nil {
                self.completePendingMode(false)
            }
            self.desiredCaptureMode = mode
            if let completion { self.pendingModeCompletion = completion }
            if !mode.isVideo && self.recordingState != .idle {
                self.stopRecordingInternal()
            }
            self.applyCaptureModeIfPossible()
        }
    }

    private func applyCaptureModeIfPossible() {
        if isDualCameraActive {
            currentCaptureMode = desiredCaptureMode
            if let multiSession = self.multiCamSession {
                if desiredCaptureMode.isVideo {
                    if !self.isMultiCamAudioAttached {
                        multiSession.beginConfiguration()
                        self.attachAudioToMultiCamWithinOpenConfig(multiSession)
                        multiSession.commitConfiguration()
                    } else {
                        self.audioDataOutput.setSampleBufferDelegate(self, queue: self.audioDataQueue)
                    }
                    self.configureAudioSessionForStereoCaptureAsync(cameraPosition: self.currentCameraPosition)
                    DispatchQueue.main.async { [weak self] in
                        self?.onActiveVideoFormatChanged?("1080P 30FPS · DUAL PIP")
                    }
                } else {
                    self.detachAudioFromMultiCam(multiSession)
                }
            }
            completePendingMode(true)
            return
        }

        guard !isPhotoCaptureInFlight, inFlightPhotoRequests.isEmpty, recordingState == .idle,
              !movieFileOutput.isRecording, videoDeviceInput != nil else { return }
        let mode = desiredCaptureMode
        if currentCaptureMode == mode {
            if pendingVideoFormatChange && mode.isVideo {
                configureVideoFormatInternal(option: selectedVideoFormatOption)
                pendingVideoFormatChange = false
                let formatStr = appliedVideoFormatOption != nil
                    ? getActiveVideoResolutionAndFPS()
                    : "Khong ho tro \(selectedVideoFormatOption.rawValue) tren camera hien tai"
                DispatchQueue.main.async { [weak self] in self?.onActiveVideoFormatChanged?(formatStr) }
            }
            completePendingMode(true)
            return
        }

        let switchSpan = CameraLogger.beginTrace("MODE_SWITCH", detail: "\(currentCaptureMode.rawValue)->\(mode.rawValue)", category: .capture)

        if mode.isVideo {
            // Single atomic AVCaptureSession transaction for Photo -> Video:
            // batches Live Photo disable + movieFileOutput + audioInput/Output + preset + video format/device switch
            // into ONE hardware commit instead of 3-4 sequential ISP rebuilds.
            let preservedDisplayZoom = self.zoomStateLock.withLock {
                self.zoomController.beginCameraReconfiguration(reason: "applyCaptureMode.video", at: CACurrentMediaTime())
            }
            var canAddMovie = true
            var configuredFPS: Double? = nil

            captureSession.beginConfiguration()
            if photoOutput.isLivePhotoCaptureEnabled { photoOutput.isLivePhotoCaptureEnabled = false }
            if !captureSession.outputs.contains(movieFileOutput) {
                if captureSession.canAddOutput(movieFileOutput) {
                    captureSession.addOutput(movieFileOutput)
                    if let connection = movieFileOutput.connection(with: .video) {
                        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                        if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = self.bestVideoStabilizationMode(for: activeCamera) }
                    }
                } else {
                    canAddMovie = false
                    if photoOutput.isLivePhotoCaptureSupported {
                        photoOutput.isLivePhotoCaptureEnabled = isLivePhotoMode
                    }
                }
            }
            if let videoDataConn = videoDataOutput.connection(with: .video), videoDataConn.isVideoStabilizationSupported {
                videoDataConn.preferredVideoStabilizationMode = .off
            }
            if canAddMovie {
                if captureSession.canSetSessionPreset(.inputPriority) && captureSession.sessionPreset != .inputPriority {
                    captureSession.sessionPreset = .inputPriority
                }
                self.addAudioInputAndOutputInternal(managesSessionTransaction: false)
                configuredFPS = self.configureVideoFormatInternal(
                    option: selectedVideoFormatOption,
                    managesSessionTransaction: false
                )
            }
            captureSession.commitConfiguration()

            guard canAddMovie else {
                let rollbackCfg = self.buildCurrentZoomHardwareConfig()
                self.zoomStateLock.withLock {
                    _ = self.zoomController.endCameraReconfiguration(
                        newConfig: rollbackCfg,
                        overrideDisplayZoom: preservedDisplayZoom,
                        reason: "applyCaptureMode.videoRollback",
                        at: CACurrentMediaTime()
                    )
                }
                desiredCaptureMode = currentCaptureMode
                completePendingMode(false)
                CameraLogger.endTrace(switchSpan, detail: "failed:canAddMovie=false")
                return
            }

            if let camera = self.activeCamera {
                let videoCfg = self.buildCurrentZoomHardwareConfig(for: camera)
                let restoredVideo = self.zoomStateLock.withLock {
                    self.zoomController.endCameraReconfiguration(
                        newConfig: videoCfg,
                        overrideDisplayZoom: preservedDisplayZoom,
                        reason: "applyCaptureMode.videoRestore",
                        at: CACurrentMediaTime()
                    )
                }
                do {
                    try camera.lockForConfiguration()
                    defer { camera.unlockForConfiguration() }
                    self.minZoom = camera.minAvailableVideoZoomFactor
                    self.maxZoom = min(camera.maxAvailableVideoZoomFactor, 10.0)
                    if let targetFPS = configuredFPS {
                        self.lockCameraFrameRate(for: camera, targetFPS: targetFPS)
                    }
                    if camera.isLowLightBoostSupported {
                        camera.automaticallyEnablesLowLightBoostWhenAvailable = false
                    }
                    if abs(camera.exposureTargetBias) > 0.01 {
                        camera.setExposureTargetBias(0.0, completionHandler: nil)
                    }
                    let reportedZoom = self.commitDeviceZoomUnlocked(
                        on: camera,
                        targetDeviceZoom: restoredVideo.deviceZoom,
                        displayZoom: restoredVideo.displayZoom,
                        source: .systemRestore,
                        reason: "applyCaptureMode.videoRestore",
                        logToFile: true
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.onLiveZoomFactorChanged?(reportedZoom)
                        self.delegate?.cameraService(self, didChangeZoomFactor: reportedZoom)
                    }
                } catch {
                    CameraLogger.warning("CameraService: Post-commit video lock error: \(error.localizedDescription)", category: .capture)
                }
            } else {
                let fallbackCfg = self.buildCurrentZoomHardwareConfig()
                self.zoomStateLock.withLock {
                    _ = self.zoomController.endCameraReconfiguration(
                        newConfig: fallbackCfg,
                        overrideDisplayZoom: preservedDisplayZoom,
                        reason: "applyCaptureMode.videoNoCamera",
                        at: CACurrentMediaTime()
                    )
                }
            }

            pendingVideoFormatChange = false
        } else {
            // Single atomic AVCaptureSession transaction for Video -> Photo:
            // batches optional multi-cam restore + audio removal + movieFileOutput removal + Live Photo + .photo preset
            // into ONE hardware commit.
            self.zoomStateLock.withLock {
                _ = self.zoomController.beginCameraReconfiguration(reason: "applyCaptureMode.photo", at: CACurrentMediaTime())
            }
            captureSession.beginConfiguration()
            if currentCameraPosition == .back, activeCamera?.deviceType == .builtInWideAngleCamera {
                let restoredMultiCam: AVCaptureDevice? = self.multiCameraDevice ?? AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera],
                    mediaType: .video,
                    position: .back
                ).devices.first
                if let multiCam = restoredMultiCam, multiCam != activeCamera {
                    CameraLogger.info("CameraService: Khoi phuc multi-camera cho che do Chup anh", category: .capture)
                    _ = switchInputDeviceInternal(
                        to: multiCam,
                        initialDisplayZoom: self.defaultDisplayZoom,
                        managesSessionTransaction: false
                    )
                }
            }

            self.removeAudioInputAndOutputInternal(managesSessionTransaction: false)

            if captureSession.outputs.contains(movieFileOutput) {
                captureSession.removeOutput(movieFileOutput)
            }
            if photoOutput.isLivePhotoCaptureSupported {
                photoOutput.isLivePhotoCaptureEnabled = isLivePhotoMode
            }
            if captureSession.canSetSessionPreset(.photo) && captureSession.sessionPreset != .photo {
                captureSession.sessionPreset = .photo
            }
            if let camera = activeCamera {
                updateMaxPhotoDimensions(for: camera)
            }
            captureSession.commitConfiguration()

            if let camera = activeCamera {
                let photoCfg = self.buildCurrentZoomHardwareConfig(for: camera)
                let restoredPhoto = self.zoomStateLock.withLock {
                    self.zoomController.endCameraReconfiguration(
                        newConfig: photoCfg,
                        overrideDisplayZoom: self.defaultDisplayZoom,
                        reason: "applyCaptureMode.photoRestore",
                        at: CACurrentMediaTime()
                    )
                }
                do {
                    try camera.lockForConfiguration()
                    defer { camera.unlockForConfiguration() }
                    if camera.isFocusModeSupported(.continuousAutoFocus) {
                        camera.focusMode = .continuousAutoFocus
                    }
                    if camera.isExposureModeSupported(.continuousAutoExposure) {
                        camera.exposureMode = .continuousAutoExposure
                    }
                    if camera.isSmoothAutoFocusSupported {
                        camera.isSmoothAutoFocusEnabled = true
                    }
                    if camera.activeFormat.supportedColorSpaces.contains(.P3_D65) {
                        camera.activeColorSpace = .P3_D65
                    }
                    if camera.activeFormat.isVideoHDRSupported {
                        camera.automaticallyAdjustsVideoHDREnabled = true
                    }
                    camera.isSubjectAreaChangeMonitoringEnabled = true
                    self.configureConstituentDeviceSwitching(for: camera)
                    self.minZoom = camera.minAvailableVideoZoomFactor
                    self.maxZoom = min(camera.maxAvailableVideoZoomFactor, 10.0)
                    let syncedZoom = self.commitDeviceZoomUnlocked(
                        on: camera,
                        targetDeviceZoom: restoredPhoto.deviceZoom,
                        displayZoom: restoredPhoto.displayZoom,
                        source: .systemRestore,
                        reason: "applyCaptureMode.photoRestore",
                        logToFile: true
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.onLiveZoomFactorChanged?(syncedZoom)
                        self.delegate?.cameraService(self, didChangeZoomFactor: syncedZoom)
                    }
                } catch {
                    CameraLogger.error("CameraService: Khong the khoi phuc P3 color space", error: error, category: .capture)
                }
            } else {
                let fallbackCfg = self.buildCurrentZoomHardwareConfig()
                self.zoomStateLock.withLock {
                    _ = self.zoomController.endCameraReconfiguration(
                        newConfig: fallbackCfg,
                        overrideDisplayZoom: self.defaultDisplayZoom,
                        reason: "applyCaptureMode.photoNoCamera",
                        at: CACurrentMediaTime()
                    )
                }
            }

            pendingVideoFormatChange = false
            appliedVideoFormatOption = nil
        }

        currentCaptureMode = mode
        if !mode.isVideo {
            self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
        } else if photoOutput.isAppleProRAWSupported && photoOutput.isAppleProRAWEnabled {
            captureSession.beginConfiguration()
            photoOutput.isAppleProRAWEnabled = false
            captureSession.commitConfiguration()
        }
        if mode.isVideo {
            // Configure stereo AVAudioSession asynchronously off sessionQueue so CoreAudio IPC never stalls viewfinder switch
            self.configureAudioSessionForStereoCaptureAsync(cameraPosition: self.currentCameraPosition)
        }
        let formatStr = mode.isVideo && appliedVideoFormatOption == nil
            ? "Khong ho tro \(selectedVideoFormatOption.rawValue) tren camera hien tai"
            : getActiveVideoResolutionAndFPS()
        DispatchQueue.main.async { [weak self] in self?.onActiveVideoFormatChanged?(formatStr) }
        completePendingMode(true)
        CameraLogger.endTrace(switchSpan, detail: "\(mode.rawValue) (\(formatStr))")
        CameraLogger.info("Da chuyen che do: \(mode.rawValue) (\(formatStr))", category: .capture)
    }

    // MARK: - Video Hardware Resolution & Frame Rate Query (Read-Only từ Cài đặt Camera iOS)
    public func getActiveVideoResolutionAndFPS() -> String {
        guard let camera = self.activeCamera else { return "1080P 30FPS" }
        let format = camera.activeFormat
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let width = Int(dims.width)
        let height = Int(dims.height)

        var fps = 30
        let minDuration = camera.activeVideoMinFrameDuration
        if minDuration.value > 0 {
            fps = Int(round(Double(minDuration.timescale) / Double(minDuration.value)))
        }

        let maxDim = max(width, height)
        let minDim = min(width, height)

        if maxDim >= 7680 || minDim >= 4320 {
            return "8K \(fps)FPS"
        } else if maxDim >= 5760 || minDim >= 3240 {
            return "6K \(fps)FPS"
        } else if maxDim >= 3840 || minDim >= 2160 {
            return "4K \(fps)FPS"
        } else if maxDim >= 1920 || minDim >= 1080 {
            return "1080P \(fps)FPS"
        } else if maxDim >= 1280 || minDim >= 720 {
            return "720P \(fps)FPS"
        } else {
            return "\(minDim)P \(fps)FPS"
        }
    }

    public func setLivePhotoCaptureEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isLivePhotoMode = enabled
            guard !self.isPhotoCaptureInFlight, !self.currentCaptureMode.isVideo else { return }
            // Never enable Live Photo while Apple ProRAW / DNG / Direct Bayer RAW mode is active (AVFoundation forbids simultaneous Live Photo + RAW).
            let effectiveEnabled = enabled && !self.wantsDNGPhotoMode && !self.wantsDirectBayerRAWMode && !self.photoOutput.isAppleProRAWEnabled
            if self.photoOutput.isLivePhotoCaptureSupported {
                if self.photoOutput.isLivePhotoCaptureEnabled != effectiveEnabled {
                    self.captureSession.beginConfiguration()
                    self.photoOutput.isLivePhotoCaptureEnabled = effectiveEnabled
                    self.captureSession.commitConfiguration()
                }
                CameraLogger.info("Chế độ Live Photo: \(effectiveEnabled ? "BẬT" : "TẮT") (isLivePhotoCaptureEnabled = \(self.photoOutput.isLivePhotoCaptureEnabled))", category: .capture)
            } else {
                CameraLogger.warning("Thiết bị không hỗ trợ Live Photo ở cấu hình này", category: .capture)
            }
        }
    }

    // MARK: - Dynamic DNG RAW Hardware Engine (iPhone XS -> iPhone 18 Pro Max+)

    private func isVirtualMultiCameraDevice(_ device: AVCaptureDevice?) -> Bool {
        guard let t = device?.deviceType else { return false }
        return t == .builtInTripleCamera || t == .builtInDualCamera || t == .builtInDualWideCamera
    }

    private func buildRAWHardwareSnapshot(wantsHighResolution: Bool) -> RAWHardwareSnapshot {
        let formats = self.photoOutput.availableRawPhotoPixelFormatTypes
        let proRAWFormats = formats.filter { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        let bayerRAWFormats = formats.filter { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let supportedDims: [RAWPixelDimensions] = (self.activeCamera?.activeFormat.supportedMaxPhotoDimensions ?? []).map {
            RAWPixelDimensions(width: $0.width, height: $0.height)
        }
        let outCap = RAWPixelDimensions(
            width: self.photoOutput.maxPhotoDimensions.width,
            height: self.photoOutput.maxPhotoDimensions.height
        )
        let currentDispZoom = Double(self.convertDeviceZoomToDisplayZoom(self.currentZoom))
        return RAWHardwareSnapshot(
            isFrontCamera: self.currentCameraPosition == .front,
            isDualCameraActive: self.isDualCameraActive,
            isVideoMode: self.currentCaptureMode.isVideo,
            isActiveCameraVirtualMultiCam: self.isVirtualMultiCameraDevice(self.activeCamera),
            isAppleProRAWSupportedOnVirtual: self.rearVirtualSupportsAppleProRAW,
            isAppleProRAWSupportedOnCurrentOutput: self.photoOutput.isAppleProRAWSupported,
            isAppleProRAWEnabled: self.photoOutput.isAppleProRAWEnabled,
            availableProRAWFormats: proRAWFormats,
            availableBayerRAWFormats: bayerRAWFormats,
            hasVirtualMultiCam: self.multiCameraDevice != nil,
            hasPhysicalWide: self.wideCameraDevice != nil,
            hasPhysicalTelephoto: self.telephotoCameraDevice != nil,
            hasPhysicalUltraWide: self.ultraWideCameraDevice != nil,
            physicalUltraWideSupportsBayerRAW: self.cachedUltraWideSupportsBayerRAW ?? false,
            requestedDisplayZoom: currentDispZoom,
            telephotoOpticalDisplayZoom: self.telephotoOpticalDisplayZoom.map { Double($0) },
            supportedMaxDimensions: supportedDims,
            photoOutputMaxDimensions: outCap,
            wantsHighResolution: wantsHighResolution,
            availablePhotoCodecsContainHEVC: self.photoOutput.availablePhotoCodecTypes.contains(.hevc),
            availableProcessedFileTypesContainHEIC: self.photoOutput.availablePhotoFileTypes.contains(.heic)
        )
    }

    private func refreshActiveRAWTierOnly() {
        let formats = self.photoOutput.availableRawPhotoPixelFormatTypes
        let hasPro = self.photoOutput.isAppleProRAWEnabled && formats.contains(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
        let hasBayer = formats.contains(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })
        let tier: RAWCaptureModeTier
        if self.isFrontCamera || self.isDualCameraActive || self.currentCaptureMode.isVideo {
            tier = .unsupportedFallbackHEIF
        } else if hasPro {
            tier = .appleProRAW
        } else if hasBayer {
            tier = .bayerRAWPhysical
        } else {
            tier = .unsupportedFallbackHEIF
        }
        self.activeRAWCaptureTier = tier
        DispatchQueue.main.async { [weak self] in
            self?.onRAWCapabilityUpdated?(tier, nil)
        }
    }

    /// Reconciles `AVCaptureSession` lens input, `isAppleProRAWEnabled`, `isLivePhotoCaptureEnabled`,
    /// and `maxPhotoDimensions` whenever user toggles HEIF <-> DNG or changes camera/mode.
    @discardableResult
    private func reconcilePhotoFormatHardwareInternal(emitNotice: Bool) -> String? {
        guard !self.isPhotoCaptureInFlight,
              self.recordingState == .idle,
              !self.movieFileOutput.isRecording else {
            return nil
        }

        if self.videoDeviceInput == nil && !self.isDualCameraActive {
            return nil
        }

        // Direct RAW (Pure Multi-Frame Bayer RAW ISP-Bypass) Branch:
        // Strictly binds a physical single rear lens (NEVER virtual multi-cam, NEVER Apple ProRAW!) on ALL iPhones (XS -> 18 Pro Max+).
        if self.wantsDirectBayerRAWMode {
            if self.isFrontCamera {
                self.publishDirectRAWStatus(.fallbackStandard(reason: "Camera trước không hỗ trợ Bayer RAW — đang dùng chụp chuẩn."))
            } else if self.isDualCameraActive {
                self.publishDirectRAWStatus(.fallbackStandard(reason: "Dual Cam không hỗ trợ Bayer RAW — đang dùng chụp chuẩn."))
            } else if self.currentCaptureMode.isVideo {
                self.publishDirectRAWStatus(.fallbackStandard(reason: "Chế độ Video đang dùng luồng quay chuẩn."))
            } else {
                // Probe physical Ultra-Wide Bayer RAW dynamically once if user is at < 0.85x
                let curDispZoom = Double(self.convertDeviceZoomToDisplayZoom(self.currentZoom))
                if self.cachedUltraWideSupportsBayerRAW == nil,
                   let uwCam = self.ultraWideCameraDevice,
                   curDispZoom < 0.85 {
                    if self.switchInputDeviceInternal(to: uwCam, initialDisplayZoom: 1.0) {
                        self.cachedUltraWideSupportsBayerRAW = self.photoOutput.availableRawPhotoPixelFormatTypes.contains {
                            AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                        }
                    } else {
                        self.cachedUltraWideSupportsBayerRAW = false
                    }
                }

                let desiredDevice: AVCaptureDevice?
                let desiredZoom: CGFloat?
                if curDispZoom < 0.85,
                   self.cachedUltraWideSupportsBayerRAW == true,
                   let uwCam = self.ultraWideCameraDevice {
                    desiredDevice = uwCam
                    desiredZoom = 1.0
                } else if let teleZoom = self.telephotoOpticalDisplayZoom,
                          curDispZoom >= Double(teleZoom) - 0.15,
                          let teleCam = self.telephotoCameraDevice {
                    desiredDevice = teleCam
                    desiredZoom = teleZoom
                } else {
                    desiredDevice = self.wideCameraDevice ?? self.telephotoCameraDevice
                    desiredZoom = max(1.0, CGFloat(curDispZoom))
                }

                // Disable ProRAW & Live Photo strictly BEFORE physical Bayer switch
                if (self.photoOutput.isAppleProRAWSupported && self.photoOutput.isAppleProRAWEnabled) ||
                   (self.photoOutput.isLivePhotoCaptureSupported && self.photoOutput.isLivePhotoCaptureEnabled) {
                    self.captureSession.beginConfiguration()
                    if self.photoOutput.isLivePhotoCaptureSupported && self.photoOutput.isLivePhotoCaptureEnabled {
                        self.photoOutput.isLivePhotoCaptureEnabled = false
                    }
                    if self.photoOutput.isAppleProRAWSupported && self.photoOutput.isAppleProRAWEnabled {
                        self.photoOutput.isAppleProRAWEnabled = false
                    }
                    self.captureSession.commitConfiguration()
                }

                if let targetDev = desiredDevice, self.activeCamera != targetDev {
                    _ = self.switchInputDeviceInternal(to: targetDev, initialDisplayZoom: desiredZoom)
                }

                // Verify pure Bayer RAW is actually available; if Telephoto didn't advertise Bayer RAW, fall back to physical Wide!
                var pureBayerFmt = self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                    AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                }
                if pureBayerFmt == nil, let wide = self.wideCameraDevice, self.activeCamera != wide {
                    _ = self.switchInputDeviceInternal(to: wide, initialDisplayZoom: max(1.0, CGFloat(curDispZoom)))
                    pureBayerFmt = self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                        AVCapturePhotoOutput.isBayerRAWPixelFormat($0) && !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                    }
                }

                if let activeCam = self.activeCamera {
                    self.updateMaxPhotoDimensions(for: activeCam)
                }

                if let fmt = pureBayerFmt, let activeCam = self.activeCamera {
                    let phaseLabel = BayerCFAPhase.from(pixelFormat: fmt)?.label ?? "BAYER"
                    self.activeRAWCaptureTier = .bayerRAWPhysical
                    self.publishDirectRAWStatus(.activePureBayer(lensName: activeCam.localizedName, bayerFormat: phaseLabel))
                    CameraLogger.info(
                        "CameraService: Direct RAW active on physical \(activeCam.localizedName) (\(phaseLabel), proRAW=\(self.photoOutput.isAppleProRAWEnabled))",
                        category: .capture
                    )
                } else {
                    self.publishDirectRAWStatus(.fallbackStandard(reason: "Ống kính hiện tại không hỗ trợ Bayer RAW — sẽ dùng chụp chuẩn."))
                }
                return nil
            }
        } else if self.activeDirectRAWStatus != .inactive {
            self.publishDirectRAWStatus(.inactive)
        }

        // First-time dynamic probe of Ultra-Wide Bayer RAW support when user is zoomed <0.85x on a non-Pro multi-cam
        if self.wantsDNGPhotoMode && !self.isFrontCamera && !self.isDualCameraActive && !self.currentCaptureMode.isVideo &&
           !self.rearVirtualSupportsAppleProRAW && !self.photoOutput.isAppleProRAWSupported &&
           self.cachedUltraWideSupportsBayerRAW == nil,
           let uwCam = self.ultraWideCameraDevice,
           Double(self.convertDeviceZoomToDisplayZoom(self.currentZoom)) < 0.85 {
            if self.switchInputDeviceInternal(to: uwCam, initialDisplayZoom: 1.0) {
                let uwSupportsBayer = self.photoOutput.availableRawPhotoPixelFormatTypes.contains {
                    AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                }
                self.cachedUltraWideSupportsBayerRAW = uwSupportsBayer
                CameraLogger.info("CameraService: Probed physical Ultra-Wide Bayer RAW support = \(uwSupportsBayer)", category: .capture)
            } else {
                self.cachedUltraWideSupportsBayerRAW = false
            }
        }

        let snapshot = self.buildRAWHardwareSnapshot(wantsHighResolution: false)
        let plan = RAWCaptureCapabilityEngine.resolveSessionPreparation(
            snapshot: snapshot,
            wantsDNG: self.wantsDNGPhotoMode
        )

        // 1. Perform virtual <-> physical lens switch if needed (e.g. non-Pro iPhone XS -> 18 Bayer RAW)
        if plan.requiresLensSwitch && !self.isDualCameraActive && !self.currentCaptureMode.isVideo {
            let desiredDevice: AVCaptureDevice?
            let desiredDisplayZoom: CGFloat?
            switch plan.targetLens {
            case .virtualMultiCam:
                desiredDevice = self.multiCameraDevice
                desiredDisplayZoom = nil
            case .physicalWide:
                desiredDevice = self.wideCameraDevice
                desiredDisplayZoom = max(1.0, self.convertDeviceZoomToDisplayZoom(self.currentZoom))
            case .physicalTelephoto:
                desiredDevice = self.telephotoCameraDevice ?? self.wideCameraDevice
                desiredDisplayZoom = self.telephotoOpticalDisplayZoom ?? 2.0
            case .physicalUltraWide:
                desiredDevice = self.ultraWideCameraDevice ?? self.wideCameraDevice
                desiredDisplayZoom = 1.0
            case .keepCurrent:
                desiredDevice = nil
                desiredDisplayZoom = nil
            }

            if let targetDev = desiredDevice, self.activeCamera != targetDev {
                // Before switching away from ProRAW/LivePhoto, disable conflicting flags safely
                if self.photoOutput.isAppleProRAWSupported && self.photoOutput.isAppleProRAWEnabled && !plan.shouldEnableAppleProRAW {
                    self.captureSession.beginConfiguration()
                    self.photoOutput.isAppleProRAWEnabled = false
                    self.captureSession.commitConfiguration()
                }
                _ = self.switchInputDeviceInternal(to: targetDev, initialDisplayZoom: desiredDisplayZoom)
            }
        }

        // 2. Apply `isLivePhotoCaptureEnabled` -> `isAppleProRAWEnabled` -> `updateMaxPhotoDimensions` atomically
        if !self.isDualCameraActive && !self.currentCaptureMode.isVideo, let activeCam = self.activeCamera {
            let canEnableProRAW = plan.shouldEnableAppleProRAW && self.photoOutput.isAppleProRAWSupported
            let desiredLivePhoto = self.isLivePhotoMode && !plan.shouldDisableLivePhoto && !canEnableProRAW && self.photoOutput.isLivePhotoCaptureSupported
            let needsConfig = (self.photoOutput.isAppleProRAWSupported && self.photoOutput.isAppleProRAWEnabled != canEnableProRAW)
                || (self.photoOutput.isLivePhotoCaptureSupported && self.photoOutput.isLivePhotoCaptureEnabled != desiredLivePhoto)

            if needsConfig {
                self.captureSession.beginConfiguration()
                // Order matters on AVFoundation: disable Live Photo BEFORE enabling ProRAW; disable ProRAW BEFORE enabling Live Photo!
                if !desiredLivePhoto && self.photoOutput.isLivePhotoCaptureSupported && self.photoOutput.isLivePhotoCaptureEnabled {
                    self.photoOutput.isLivePhotoCaptureEnabled = false
                }
                if self.photoOutput.isAppleProRAWSupported && !canEnableProRAW && self.photoOutput.isAppleProRAWEnabled {
                    self.photoOutput.isAppleProRAWEnabled = false
                }
                if self.photoOutput.isAppleProRAWSupported && canEnableProRAW && !self.photoOutput.isAppleProRAWEnabled {
                    self.photoOutput.isAppleProRAWEnabled = true
                }
                if desiredLivePhoto && self.photoOutput.isLivePhotoCaptureSupported && !self.photoOutput.isLivePhotoCaptureEnabled {
                    self.photoOutput.isLivePhotoCaptureEnabled = true
                }
                self.updateMaxPhotoDimensions(for: activeCam)
                self.captureSession.commitConfiguration()
            } else {
                self.updateMaxPhotoDimensions(for: activeCam)
            }

            if self.isVirtualMultiCameraDevice(activeCam) {
                self.rearVirtualSupportsAppleProRAW = self.photoOutput.isAppleProRAWSupported
            }
        }

        // 3. Re-verify final live capability after session reconfiguration
        let postFormats = self.photoOutput.availableRawPhotoPixelFormatTypes
        let hasLiveProRAW = self.photoOutput.isAppleProRAWEnabled && postFormats.contains { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        let hasLiveBayer = postFormats.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let finalTier: RAWCaptureModeTier
        if !self.wantsDNGPhotoMode {
            finalTier = self.rearVirtualSupportsAppleProRAW ? .appleProRAW : (self.isFrontCamera || self.isDualCameraActive ? .unsupportedFallbackHEIF : .bayerRAWPhysical)
        } else if self.isFrontCamera || self.isDualCameraActive || self.currentCaptureMode.isVideo {
            finalTier = .unsupportedFallbackHEIF
        } else if hasLiveProRAW {
            finalTier = .appleProRAW
        } else if hasLiveBayer {
            finalTier = .bayerRAWPhysical
        } else {
            finalTier = .unsupportedFallbackHEIF
        }

        self.activeRAWCaptureTier = finalTier
        let noticeToPublish = emitNotice ? plan.statusNotice : nil
        CameraLogger.info(
            "CameraService: RAW hardware reconciled (wantsDNG=\(self.wantsDNGPhotoMode), tier=\(finalTier.rawValue), proRAW=\(self.photoOutput.isAppleProRAWEnabled), rawFmts=\(postFormats.count), cam=\(self.activeCamera?.localizedName ?? "none"))",
            category: .capture
        )
        DispatchQueue.main.async { [weak self] in
            self?.onRAWCapabilityUpdated?(finalTier, noticeToPublish)
        }
        return noticeToPublish
    }

    /// Configures camera hardware for HEIF vs DNG RAW (handles ProRAW on 12 Pro -> 18 Pro Max,
    /// automatic physical single-lens Bayer RAW on XS -> 18 non-Pro, and clean virtual multi-cam restore on HEIF).
    public func setPhotoFormatWantsDNG(_ wantsDNG: Bool, completion: ((RAWCaptureModeTier, String?) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion(.unsupportedFallbackHEIF, nil) } }
                return
            }
            self.wantsDNGPhotoMode = wantsDNG
            let notice = self.reconcilePhotoFormatHardwareInternal(emitNotice: wantsDNG)
            let tier = self.activeRAWCaptureTier
            if let completion {
                DispatchQueue.main.async { completion(tier, notice) }
            }
        }
    }

    // MARK: - Direct RAW (Pure Multi-Frame Bayer RAW ISP-Bypass Session Branch)

    private func publishDirectRAWStatus(_ status: DirectRAWSessionStatus) {
        self.activeDirectRAWStatus = status
        DispatchQueue.main.async { [weak self] in
            self?.onDirectRAWStatusUpdated?(status)
        }
    }

    /// Cleanly toggles the camera session between standard default pipeline (OFF: 0 overhead, original Virtual Multi-Cam)
    /// and pure physical-lens Bayer RAW pipeline (ON: disables ProRAW/LivePhoto, binds physical rear Bayer lens).
    public func setDirectBayerRAWMode(_ enabled: Bool, completion: ((DirectRAWSessionStatus) -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else {
                if let completion { DispatchQueue.main.async { completion(.inactive) } }
                return
            }
            self.wantsDirectBayerRAWMode = enabled
            if !enabled {
                self.activeDirectRAWBurstController?.cancel()
                self.activeDirectRAWBurstController = nil
            }
            _ = self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
            let status = self.activeDirectRAWStatus
            if let completion {
                DispatchQueue.main.async { completion(status) }
            }
        }
    }

    /// Fires a true multi-frame pure Bayer RAW chained bracket capture on `sessionQueue`.
    /// Never uses JPEG/HEIC or Apple ProRAW; cleanly reports `.unsupportedOnActiveLens` on front/dual/unsupported lenses.
    public func captureDirectBayerRAWBurst(
        config: DirectRAWConfig,
        progress: @escaping (Float, String) -> Void,
        completion: @escaping (Result<DirectRAWBurstOutput, Error>) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self else {
                completion(.failure(DirectRAWBurstError.sessionNotReady))
                return
            }
            guard !self.isPhotoCaptureInFlight, self.activeDirectRAWBurstController == nil else {
                completion(.failure(DirectRAWBurstError.captureAlreadyInProgress))
                return
            }
            if self.isFrontCamera {
                completion(.failure(DirectRAWBurstError.unsupportedOnActiveLens("Camera trước không hỗ trợ Bayer RAW")))
                return
            }
            if self.isDualCameraActive {
                completion(.failure(DirectRAWBurstError.unsupportedOnActiveLens("Dual Cam không hỗ trợ Bayer RAW")))
                return
            }
            guard self.captureSession.isRunning && !self.captureSession.isInterrupted && !self.currentCaptureMode.isVideo else {
                completion(.failure(DirectRAWBurstError.sessionNotReady))
                return
            }

            // Ensure session is bound to pure-Bayer physical rear lens before building bracket settings
            if !self.wantsDirectBayerRAWMode || self.isVirtualMultiCameraDevice(self.activeCamera) || self.photoOutput.isAppleProRAWEnabled {
                self.wantsDirectBayerRAWMode = true
                _ = self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
            }

            guard let device = self.activeCamera,
                  let conn = self.photoOutput.connection(with: .video),
                  conn.isActive else {
                completion(.failure(DirectRAWBurstError.sessionNotReady))
                return
            }

            guard let controller = DirectRAWBurstController(
                sessionQueue: self.sessionQueue,
                photoOutput: self.photoOutput,
                device: device,
                config: config,
                orientationRotationAngle: 90
            ) else {
                completion(.failure(DirectRAWBurstError.unsupportedOnActiveLens("Ống kính hiện tại không quảng cáo định dạng Bayer RAW")))
                return
            }

            self.isPhotoCaptureInFlight = true
            self.activeDirectRAWBurstController = controller
            controller.start(
                progress: progress,
                onSessionRelease: { [weak self] in
                    guard let self else { return }
                    self.activeDirectRAWBurstController = nil
                    self.isPhotoCaptureInFlight = false
                    self.applyCaptureModeIfPossible()
                },
                completion: completion
            )
        }
    }

    public func cancelDirectBayerRAWBurst() {
        sessionQueue.async { [weak self] in
            self?.activeDirectRAWBurstController?.cancel()
        }
    }

    public func setPhotoboothHorizonRotation(enabled: Bool, fallbackAngle: CGFloat = 90) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.photoboothHorizonRotationEnabled = enabled
            self.photoboothFallbackRotationAngle = fallbackAngle
            if enabled, let device = self.activeCamera {
                if self.photoboothRotationDeviceID != device.uniqueID || self.photoboothRotationCoordinator == nil {
                    self.photoboothRotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
                    self.photoboothRotationDeviceID = device.uniqueID
                }
            } else if !enabled {
                self.photoboothRotationCoordinator = nil
                self.photoboothRotationDeviceID = nil
            }
        }
    }

    private func resolvedHorizonCaptureRotationAngle(for device: AVCaptureDevice, fallbackAngle: CGFloat) -> CGFloat {
        if photoboothRotationDeviceID != device.uniqueID || photoboothRotationCoordinator == nil {
            photoboothRotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            photoboothRotationDeviceID = device.uniqueID
        }
        if let angle = photoboothRotationCoordinator?.videoRotationAngleForHorizonLevelCapture {
            return angle
        }
        return fallbackAngle
    }

    private func configurePhotoConnection(_ connection: AVCaptureConnection) {
        let targetAngle: CGFloat = {
            if photoboothHorizonRotationEnabled, let device = activeCamera {
                return resolvedHorizonCaptureRotationAngle(for: device, fallbackAngle: photoboothFallbackRotationAngle)
            }
            return 90
        }()
        if connection.isVideoRotationAngleSupported(targetAngle) {
            connection.videoRotationAngle = targetAngle
        } else if connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = currentCameraPosition == .front
        }
    }

    // MARK: - Native photo capture (HEIF default + XS-to-18PM Adaptive DNG RAW)
    public func capturePhoto(isDNG: Bool = false, isHEIF: Bool = true,
                             highResolution: Bool = false) {
        CameraLogger.checkpoint(
            "CAPTURE_TRIGGER",
            detail: "dng=\(isDNG ? 1 : 0) heif=\(isHEIF ? 1 : 0) hiRes=\(highResolution ? 1 : 0) livePhoto=\(isLivePhotoMode ? 1 : 0)",
            category: .capture
        )
        sessionQueue.async { [weak self] in
            guard let self else { return }
            func reject(_ error: Error) {
                DispatchQueue.main.async {
                    self.delegate?.cameraService(self, didFailCaptureWithError: error)
                }
            }
            guard !self.isPhotoCaptureInFlight else {
                reject(CameraServiceError.captureAlreadyInProgress); return
            }
            if self.isDualCameraActive {
                guard self.multiCamSession?.isRunning == true, !self.currentCaptureMode.isVideo else {
                    reject(CameraServiceError.cameraNotReady); return
                }
                self.captureDualCameraStill(wantsDNGFallbackNotice: isDNG)
                return
            }
            let activeOutput = self.photoOutput
            let isRunning = self.captureSession.isRunning && !self.captureSession.isInterrupted

            guard isRunning, !self.currentCaptureMode.isVideo, self.activeCamera != nil,
                  let connection = activeOutput.connection(with: .video),
                  connection.isActive else {
                reject(CameraServiceError.cameraNotReady); return
            }

            // Safety sync: if capturePhoto(isDNG: true) fired before setPhotoFormatWantsDNG finished reconciling,
            // reconcile lens/ProRAW right now before building AVCapturePhotoSettings.
            if isDNG && !self.wantsDNGPhotoMode && self.currentCameraPosition == .back {
                self.wantsDNGPhotoMode = true
                _ = self.reconcilePhotoFormatHardwareInternal(emitNotice: false)
            }

            guard let camera = self.activeCamera,
                  let liveConnection = activeOutput.connection(with: .video),
                  liveConnection.isActive else {
                reject(CameraServiceError.cameraNotReady); return
            }
            self.configurePhotoConnection(liveConnection)

            let snapshot = self.buildRAWHardwareSnapshot(wantsHighResolution: highResolution)
            let plan = RAWCaptureCapabilityEngine.resolveShutterCapturePlan(
                snapshot: snapshot,
                wantsDNG: isDNG
            )

            let settings: AVCapturePhotoSettings
            let actualFormat: PhotoSaveFormat
            let thermal = ProcessInfo.processInfo.thermalState
            let isLiveCapture = (!plan.willCaptureDNG && !highResolution && self.isLivePhotoMode &&
                activeOutput.isLivePhotoCaptureSupported && activeOutput.isLivePhotoCaptureEnabled &&
                thermal != .critical)

            if plan.willCaptureDNG, let rawFormat = plan.selectedRawPixelFormat {
                if plan.companionUsesHEIF {
                    settings = AVCapturePhotoSettings(
                        rawPixelFormatType: rawFormat,
                        rawFileType: .dng,
                        processedFormat: [AVVideoCodecKey: AVVideoCodecType.hevc],
                        processedFileType: .heic
                    )
                } else {
                    settings = AVCapturePhotoSettings(
                        rawPixelFormatType: rawFormat,
                        rawFileType: .dng,
                        processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg],
                        processedFileType: .jpg
                    )
                }
                // Tuyet doi khong goi setPhotoQualityPrioritization tren settings khi chup RAW
                // vi AVFoundation se nem NSInvalidArgumentException: Unsupported when capturing RAW
                actualFormat = .dng
            } else {
                // Standard capture & graceful RAW->HEIF fallback ALWAYS prefer HEIF (.hevc)
                let codec: AVVideoCodecType = plan.usesHEVCCodec ? .hevc : .jpeg
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
                if highResolution && thermal == .nominal {
                    settings.photoQualityPrioritization = activeOutput.maxPhotoQualityPrioritization
                } else if thermal == .serious || thermal == .critical || isLiveCapture {
                    settings.photoQualityPrioritization = .speed
                } else {
                    settings.photoQualityPrioritization = (activeOutput.maxPhotoQualityPrioritization == .speed) ? .speed : .balanced
                }
                if let previewPixelFormat = settings.availablePreviewPhotoPixelFormatTypes.first {
                    settings.previewPhotoFormat = [
                        kCVPixelBufferPixelFormatTypeKey as String: previewPixelFormat,
                        kCVPixelBufferWidthKey as String: 1440,
                        kCVPixelBufferHeightKey as String: 1080
                    ]
                }
                actualFormat = codec == .hevc ? .heif : .jpeg
                if plan.didFallbackFromRAWToHEIF, let notice = plan.fallbackNotice {
                    DispatchQueue.main.async { [weak self] in
                        self?.onRAWFallbackToHEIFNotice?(notice)
                    }
                }
            }

            let dimensions = CMVideoDimensions(
                width: plan.resolvedPhotoDimensions.width,
                height: plan.resolvedPhotoDimensions.height
            )
            settings.maxPhotoDimensions = dimensions

            if plan.willCaptureDNG,
               let thumbnailCodec = settings.availableRawEmbeddedThumbnailPhotoCodecTypes.first(where: { $0 == .jpeg })
                ?? settings.availableRawEmbeddedThumbnailPhotoCodecTypes.first {
                let isLandscape = dimensions.width >= dimensions.height
                let thumbW = isLandscape ? 512 : 384
                let thumbH = isLandscape ? 384 : 512
                settings.rawEmbeddedThumbnailPhotoFormat = [
                    AVVideoCodecKey: thumbnailCodec,
                    AVVideoWidthKey: thumbW,
                    AVVideoHeightKey: thumbH
                ]
            }
            if camera.isFlashAvailable && activeOutput.supportedFlashModes.contains(self.flashMode) {
                settings.flashMode = self.flashMode
            }
            if isLiveCapture {
                settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("livephoto_\(UUID().uuidString).mov")
            }
            let req = PhotoRequest(id: settings.uniqueID, format: actualFormat,
                                   highResolution: highResolution, isLivePhoto: isLiveCapture)
            self.pendingPhoto = req
            self.inFlightPhotoRequests[settings.uniqueID] = req
            self.isPhotoCaptureInFlight = true
            CameraLogger.info(
                "CAPTURE_DISPATCH format=\(actualFormat.rawValue) tier=\(plan.tier.rawValue) proRAW=\(plan.isProRAWFormat ? 1 : 0) dim=\(dimensions.width)x\(dimensions.height) fallbackHEIF=\(plan.didFallbackFromRAWToHEIF ? 1 : 0)",
                category: .capture
            )
            activeOutput.capturePhoto(with: settings, delegate: self)
            let requestID = settings.uniqueID
            self.sessionQueue.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, let existing = self.inFlightPhotoRequests[requestID] ?? (self.pendingPhoto?.id == requestID ? self.pendingPhoto : nil),
                      existing.id == requestID, !existing.failureReported, !existing.stillDelivered else { return }
                self.inFlightPhotoRequests.removeValue(forKey: requestID)
                if self.pendingPhoto?.id == requestID {
                    self.pendingPhoto = nil
                }
                if self.inFlightPhotoRequests.isEmpty {
                    self.isPhotoCaptureInFlight = false
                }
                self.applyCaptureModeIfPossible()
                reject(CameraServiceError.captureTimedOut)
            }
        }
    }

    // MARK: - Dynamic Audio Input & Output Management
    private func addAudioInputAndOutputInternal(managesSessionTransaction: Bool = true) {
        guard audioDeviceInput == nil, !isAudioInputDisabledForCall else { return }
        guard let audioDevice = AVCaptureDevice.default(for: .audio) else { return }
        do {
            let audioInput = try AVCaptureDeviceInput(device: audioDevice)
            if managesSessionTransaction {
                captureSession.beginConfiguration()
            }
            defer {
                if managesSessionTransaction {
                    captureSession.commitConfiguration()
                }
            }
            if captureSession.canAddInput(audioInput) {
                captureSession.addInput(audioInput)
                self.audioDeviceInput = audioInput
                CameraLogger.info("CameraService: Da them audioInput vao captureSession", category: .capture)
            }
            if !captureSession.outputs.contains(audioDataOutput), captureSession.canAddOutput(audioDataOutput) {
                captureSession.addOutput(audioDataOutput)
                audioDataOutput.setSampleBufferDelegate(self, queue: audioDataQueue)
            }
        } catch {
            CameraLogger.warning("CameraService: Khong the them audioInput (co the microphone dang duoc dung boi cuoc goi): \(error.localizedDescription)", category: .capture)
        }
    }

    private func removeAudioInputAndOutputInternal(managesSessionTransaction: Bool = true) {
        guard self.audioDeviceInput != nil || captureSession.outputs.contains(audioDataOutput) else { return }
        if managesSessionTransaction {
            captureSession.beginConfiguration()
        }
        defer {
            if managesSessionTransaction {
                captureSession.commitConfiguration()
            }
        }
        if let audioInput = self.audioDeviceInput {
            if captureSession.inputs.contains(audioInput) {
                captureSession.removeInput(audioInput)
            }
            self.audioDeviceInput = nil
            CameraLogger.info("CameraService: Da go bo audioInput khoi captureSession", category: .capture)
        }
        if captureSession.outputs.contains(audioDataOutput) {
            captureSession.removeOutput(audioDataOutput)
            audioDataOutput.setSampleBufferDelegate(nil, queue: nil)
        }
    }

    // MARK: - Audio Session Configuration for Stereo Multi-Mic Capture
    public func configureAudioSessionForStereoCapture() {
        guard currentCaptureMode.isVideo || desiredCaptureMode.isVideo else { return }
        configureAudioSessionForStereoCaptureAsync(cameraPosition: self.currentCameraPosition, force: false)
    }

    private func configureAudioSessionForStereoCaptureAsync(cameraPosition: AVCaptureDevice.Position, force: Bool = false) {
        audioSessionQueue.async { [weak self] in
            guard let self else { return }
            if !force && self.isAudioSessionPreparedForVideo && self.lastConfiguredAudioPosition == cameraPosition {
                return
            }
            let audioSession = AVAudioSession.sharedInstance()
            do {
                try audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])

                if let builtInMic = audioSession.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try audioSession.setPreferredInput(builtInMic)

                    if let dataSources = builtInMic.dataSources {
                        let targetOrientation: AVAudioSession.Orientation = (cameraPosition == .front) ? .front : .back
                        let stereoDataSource = dataSources.first(where: {
                            $0.orientation == targetOrientation && ($0.supportedPolarPatterns?.contains(.stereo) == true)
                        }) ?? dataSources.first(where: {
                            $0.supportedPolarPatterns?.contains(.stereo) == true
                        })

                        if let stereoDataSource = stereoDataSource {
                            try stereoDataSource.setPreferredPolarPattern(.stereo)
                            try builtInMic.setPreferredDataSource(stereoDataSource)
                        }
                    }
                }

                let maxChannels = audioSession.maximumInputNumberOfChannels
                if maxChannels >= 2 {
                    try audioSession.setPreferredInputNumberOfChannels(2)
                }

                if #available(iOS 14.0, *) {
                    try audioSession.setPreferredInputOrientation(.portrait)
                }

                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
                self.lastConfiguredAudioPosition = cameraPosition
                self.isAudioSessionPreparedForVideo = true
                CameraLogger.info("CameraService: AudioSession configured for stereo capture with \(audioSession.inputNumberOfChannels) channels", category: .capture)
            } catch {
                self.isAudioSessionPreparedForVideo = false
                CameraLogger.warning("CameraService: AudioSession khong the kich hoat doc quyen (co the dang co cuoc goi / nhac nen): \(error.localizedDescription)", category: .capture)
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate
extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        freezeStateLock.lock()
        let telemetrySuppressed = isTelemetrySuppressedFlag
        freezeStateLock.unlock()

        if output == self.audioDataOutput {
            if isDualCameraActive && DualCameraAssetRecorder.shared.isRecording {
                DualCameraAssetRecorder.shared.appendAudioSampleBuffer(sampleBuffer)
            } else if EffectVideoAssetRecorder.shared.isRecording {
                EffectVideoAssetRecorder.shared.appendAudioSampleBuffer(sampleBuffer)
            }
            if !telemetrySuppressed {
                handleAudioSampleBuffer(sampleBuffer, from: connection)
            }
            return
        }

        if output === self.frontMultiCamVideoDataOutput, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            multiCamFrameLock.lock()
            latestFrontMultiCamPixelBuffer = pb
            multiCamFrameLock.unlock()
            return
        }

        var notifyFreshFrame = false
        if output === self.multiCamVideoDataOutput || output === self.videoDataOutput {
            freezeStateLock.lock()
            if awaitingFirstFrameAfterResumeFlag {
                awaitingFirstFrameAfterResumeFlag = false
                notifyFreshFrame = true
            }
            freezeStateLock.unlock()
        }
        if notifyFreshFrame {
            DispatchQueue.main.async { [weak self] in
                self?.onFirstFreshFrameAfterResume?()
            }
        }

        if output === self.multiCamVideoDataOutput, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            multiCamFrameLock.lock()
            latestMultiCamPixelBuffer = pb
            let frontPB = latestFrontMultiCamPixelBuffer
            multiCamFrameLock.unlock()

            if isDualCameraActive && DualCameraAssetRecorder.shared.isRecording {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                DualCameraAssetRecorder.shared.appendBackPixelBuffer(pb, frontBuffer: frontPB, pts: pts)
            }
        }

        if output === self.videoDataOutput, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            TrackingPerformanceMonitor.shared.recordCameraFrameArrival()
            if EffectVideoAssetRecorder.shared.isRecording {
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                EffectVideoAssetRecorder.shared.appendVideoPixelBuffer(pb, pts: pts)
            }
        }

        // Đọc trực tiếp thông số phần cứng atomic trên videoDataQueue (tối đa 4Hz, kèm lọc deadband)
        // Tuyệt đối KHÔNG gọi sessionQueue.async tại đây; tắt hoàn toàn khi camera đang Soft/Deep Freeze.
        if !telemetrySuppressed {
            let now = CACurrentMediaTime()
            if now - lastStatsUpdateTime >= 0.25 {
                lastStatsUpdateTime = now
                if let camera = self.activeCamera {
                    let rawISO = camera.iso
                    let iso = rawISO.isFinite ? rawISO : 100
                    let duration = camera.exposureDuration
                    let rawSeconds = CMTimeGetSeconds(duration)
                    let seconds = rawSeconds.isFinite && rawSeconds > 0 ? rawSeconds : 0
                    let shutterString: String
                    if seconds > 0 {
                        if seconds >= 1.0 {
                            shutterString = String(format: "%.1f s", seconds)
                        } else {
                            let denom = max(1, Int(round(1.0 / seconds)))
                            shutterString = "1/\(denom) s"
                        }
                    } else {
                        shutterString = "1/125 s"
                    }
                    let lensPos = camera.lensPosition.isFinite ? camera.lensPosition : 0.5
                    if abs(iso - self.lastPublishedISO) >= 2.0 ||
                       shutterString != self.lastPublishedShutterString ||
                       abs(lensPos - self.lastPublishedLensPosition) >= 0.015 {
                        self.lastPublishedISO = iso
                        self.lastPublishedShutterString = shutterString
                        self.lastPublishedLensPosition = lensPos
                        let stats = LiveCameraStats(
                            iso: iso,
                            shutterSpeedString: shutterString,
                            exposureDurationSeconds: seconds,
                            lensPosition: lensPos
                        )
                        DispatchQueue.main.async { [weak self] in
                            self?.onLiveCameraStatsUpdated?(stats)
                        }
                    }
                }
            }
        }

        // Deliver sampleBuffer directly to delegate on background queue (prevents main thread stutter)
        self.delegate?.cameraService(self, didOutputSampleBuffer: sampleBuffer)
    }

    private func handleAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastAudioMeterUpdateTime >= 0.04 else { return }
        lastAudioMeterUpdateTime = now

        var leftPower: Float = -60.0
        var rightPower: Float = -60.0

        let channels = connection.audioChannels
        if !channels.isEmpty {
            leftPower = channels[0].averagePowerLevel
            if channels.count > 1 {
                rightPower = channels[1].averagePowerLevel
            } else {
                rightPower = leftPower
            }
        } else {
            let levels = computePcmLevels(from: sampleBuffer)
            leftPower = levels.0
            rightPower = levels.1
        }

        let minDb: Float = -60.0
        let leftNorm = max(0.0, min(1.0, (leftPower - minDb) / (-minDb)))
        let rightNorm = max(0.0, min(1.0, (rightPower - minDb) / (-minDb)))

        DispatchQueue.main.async { [weak self] in
            self?.onAudioLevelsUpdated?(leftNorm, rightNorm)
        }
    }

    private func computePcmLevels(from sampleBuffer: CMSampleBuffer) -> (Float, Float) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return (-60, -60) }
        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset, totalLengthOut: &totalLength, dataPointerOut: &dataPointer) == noErr,
              let dataPointer = dataPointer, totalLength > 0 else {
            return (-60, -60)
        }
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee else {
            return (-60, -60)
        }
        let channelCount = Int(asbd.mChannelsPerFrame)
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            let floatPtr = UnsafeRawPointer(dataPointer).bindMemory(to: Float.self, capacity: totalLength / 4)
            let sampleCount = totalLength / (4 * max(1, channelCount))
            guard sampleCount > 0 else { return (-60, -60) }
            var sumLeft: Float = 0
            var sumRight: Float = 0
            for i in 0..<sampleCount {
                let leftSample = floatPtr[i * channelCount]
                sumLeft += leftSample * leftSample
                if channelCount > 1 {
                    let rightSample = floatPtr[i * channelCount + 1]
                    sumRight += rightSample * rightSample
                }
            }
            let rmsLeft = sqrt(sumLeft / Float(sampleCount))
            let rmsRight = channelCount > 1 ? sqrt(sumRight / Float(sampleCount)) : rmsLeft
            let dbLeft = rmsLeft > 0.0001 ? 20 * log10(rmsLeft) : -60.0
            let dbRight = rmsRight > 0.0001 ? 20 * log10(rmsRight) : -60.0
            return (max(-60, dbLeft), max(-60, dbRight))
        } else if asbd.mBitsPerChannel == 16 {
            let int16Ptr = UnsafeRawPointer(dataPointer).bindMemory(to: Int16.self, capacity: totalLength / 2)
            let sampleCount = totalLength / (2 * max(1, channelCount))
            guard sampleCount > 0 else { return (-60, -60) }
            var sumLeft: Float = 0
            var sumRight: Float = 0
            for i in 0..<sampleCount {
                let leftSample = Float(int16Ptr[i * channelCount]) / 32768.0
                sumLeft += leftSample * leftSample
                if channelCount > 1 {
                    let rightSample = Float(int16Ptr[i * channelCount + 1]) / 32768.0
                    sumRight += rightSample * rightSample
                }
            }
            let rmsLeft = sqrt(sumLeft / Float(sampleCount))
            let rmsRight = channelCount > 1 ? sqrt(sumRight / Float(sampleCount)) : rmsLeft
            let dbLeft = rmsLeft > 0.0001 ? 20 * log10(rmsLeft) : -60.0
            let dbRight = rmsRight > 0.0001 ? 20 * log10(rmsRight) : -60.0
            return (max(-60, dbLeft), max(-60, dbRight))
        }
        return (-60, -60)
    }
}

// MARK: - AVCapturePhotoCaptureDelegate
extension CameraService: AVCapturePhotoCaptureDelegate {
    public func photoOutput(_ output: AVCapturePhotoOutput,
                            willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        publishPhotoPhase(.exposing, requestID: resolvedSettings.uniqueID)
    }

    public func photoOutput(_ output: AVCapturePhotoOutput,
                            didCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        publishPhotoPhase(.processing, requestID: resolvedSettings.uniqueID)
    }

    private func publishPhotoPhase(_ phase: PhotoCapturePhase, requestID: Int64) {
        sessionQueue.async { [weak self] in
            guard let self, let request = self.inFlightPhotoRequests[requestID] ?? (self.pendingPhoto?.id == requestID ? self.pendingPhoto : nil),
                  !request.failureReported else { return }
            DispatchQueue.main.async {
                self.delegate?.cameraService(self, didChangePhotoPhase: phase)
            }
        }
    }

    public func photoOutput(_ output: AVCapturePhotoOutput,
                            didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let uniqueID = photo.resolvedSettings.uniqueID
        let isRaw = photo.isRawPhoto
        let metadata = photo.metadata
        let procSpan = CameraLogger.beginTrace("CAPTURE_DID_FINISH_PHOTO", detail: "id=\(uniqueID) raw=\(isRaw ? 1 : 0) hasErr=\(error != nil ? 1 : 0)", category: .capture)
        let extractedData = (error == nil) ? photo.fileDataRepresentation() : nil
        let previewCG = (error == nil) ? photo.previewCGImageRepresentation() : nil
        CameraLogger.endTrace(procSpan, detail: "bytes=\(extractedData?.count ?? 0) preview=\(previewCG != nil ? 1 : 0)")

        sessionQueue.async { [weak self] in
            guard let self, var request = self.inFlightPhotoRequests[uniqueID] ?? self.pendingPhoto,
                  request.id == photo.resolvedSettings.uniqueID, !request.failureReported else { return }
            if let error {
                request.error = error
            } else if let data = extractedData {
                if isRaw {
                    // No CIRAWFilter, tone map, crop, orientation rewrite or re-encode.
                    request.fileData = data
                    (request.iso, request.shutter) = Self.parseExif(metadata)
                    if request.preview == nil, let cg = previewCG {
                        request.preview = cg
                    }
                } else {
                    if request.format == .dng {
                        request.processedData = data
                        if request.preview == nil, let cg = previewCG {
                            request.preview = cg
                        }
                    } else {
                        request.fileData = data
                        (request.iso, request.shutter) = Self.parseExif(metadata)
                    }
                }
            } else {
                request.error = CameraServiceError.photoProcessingFailed
            }

            let hasMainStillData = (request.fileData != nil) && (request.format != .dng || request.processedData != nil)
            if hasMainStillData && !request.didNotifyStillCaptured {
                request.didNotifyStillCaptured = true
                // Giải phóng ngay cờ bận màn trập khi khung ảnh tĩnh (hoặc cả cặp DNG + ảnh xem trước) đã thu xong,
                // không khóa UI chờ 1.5s-3s đuôi video Live Photo encode khi máy nóng!
                self.isPhotoCaptureInFlight = false
                let fastPreview = previewCG ?? request.preview
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.delegate?.cameraService(self, didChangePhotoPhase: .processing)
                    self.delegate?.cameraServiceDidCaptureStillFrame(self, previewImage: fastPreview)
                }
            }

            // Với ảnh chụp thường (không phải Live Photo và không phải DNG chờ 2 callback),
            // giải mã và trả ảnh NGAY LẬP TỨC tại didFinishProcessingPhoto mà không chờ didFinishCaptureFor!
            if !request.isLivePhoto && request.format != .dng && request.fileData != nil && request.error == nil && !request.stillDelivered {
                request.stillDelivered = true
                self.inFlightPhotoRequests[uniqueID] = request
                if self.pendingPhoto?.id == uniqueID { self.pendingPhoto = request }
                self.decodeAndDeliverPhotoRequest(request)
                return
            }

            // Với Live Photo: giải mã sẵn CGImage trên luồng phụ ngay trong lúc đang quay nốt đuôi video .mov
            if request.isLivePhoto, request.preview == nil, let fileData = request.fileData {
                self.inFlightPhotoRequests[uniqueID] = request
                if self.pendingPhoto?.id == uniqueID { self.pendingPhoto = request }
                self.photoProcessingQueue.async { [weak self] in
                    guard let self else { return }
                    let decoded = autoreleasepool {
                        SuperResolutionRAWEngine.decodeProcessedPhoto(fileData, context: self.sharedPhotoContext)
                    }
                    if let decoded {
                        self.sessionQueue.async { [weak self] in
                            guard let self, var currentReq = self.inFlightPhotoRequests[uniqueID] else { return }
                            if currentReq.preview == nil {
                                currentReq.preview = decoded
                                self.inFlightPhotoRequests[uniqueID] = currentReq
                                if self.pendingPhoto?.id == uniqueID { self.pendingPhoto = currentReq }
                            }
                        }
                    }
                }
                return
            }

            self.inFlightPhotoRequests[uniqueID] = request
            if self.pendingPhoto?.id == uniqueID { self.pendingPhoto = request }
        }
    }

    public func photoOutput(_ output: AVCapturePhotoOutput,
                            didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                            duration: CMTime, photoDisplayTime: CMTime,
                            resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let uniqueID = resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self, var request = self.inFlightPhotoRequests[uniqueID] ?? self.pendingPhoto,
                  request.id == resolvedSettings.uniqueID else { return }
            if error == nil { request.movieURL = outputFileURL }
            else { CameraLogger.warning("Live Photo movie unavailable; keeping the still", category: .capture) }
            self.inFlightPhotoRequests[uniqueID] = request
            if self.pendingPhoto?.id == uniqueID { self.pendingPhoto = request }
        }
    }

    public func photoOutput(_ output: AVCapturePhotoOutput,
                            didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                            error: Error?) {
        let uniqueID = resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self, var request = self.inFlightPhotoRequests.removeValue(forKey: uniqueID) ?? self.pendingPhoto,
                  request.id == resolvedSettings.uniqueID else { return }
            if self.pendingPhoto?.id == uniqueID {
                self.pendingPhoto = nil
            }
            if self.inFlightPhotoRequests.isEmpty {
                self.isPhotoCaptureInFlight = false
            }
            self.applyCaptureModeIfPossible()
            guard !request.failureReported, !request.stillDelivered else { return }
            if let failure = error ?? request.error {
                DispatchQueue.main.async {
                    self.delegate?.cameraService(self, didFailCaptureWithError: failure)
                }
                return
            }
            request.stillDelivered = true
            self.decodeAndDeliverPhotoRequest(request)
        }
    }

    private func decodeAndDeliverPhotoRequest(_ request: PhotoRequest) {
        self.photoProcessingQueue.async { [weak self] in
            guard let self else { return }
            var previewImage = request.preview
            if previewImage == nil, let proc = request.processedData {
                previewImage = autoreleasepool {
                    SuperResolutionRAWEngine.decodeProcessedPhoto(proc, context: self.sharedPhotoContext)
                }
            }
            if previewImage == nil, let fileData = request.fileData {
                if request.format != .dng {
                    previewImage = autoreleasepool {
                        SuperResolutionRAWEngine.decodeProcessedPhoto(fileData, context: self.sharedPhotoContext)
                    }
                }
                if previewImage == nil, let source = CGImageSourceCreateWithData(fileData as CFData, nil) {
                    let thumbOptions = [
                        kCGImageSourceCreateThumbnailWithTransform as String: true,
                        kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                        kCGImageSourceThumbnailMaxPixelSize as String: 2048,
                        kCGImageSourceShouldCacheImmediately as String: false
                    ] as CFDictionary
                    previewImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions)
                }
                if previewImage == nil {
                    previewImage = autoreleasepool {
                        SuperResolutionRAWEngine.decodeProcessedPhoto(fileData, context: self.sharedPhotoContext)
                    }
                }
            }
            guard let image = previewImage, let data = request.fileData else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.delegate?.cameraService(self, didFailCaptureWithError: CameraServiceError.photoProcessingFailed)
                }
                return
            }
            CameraLogger.info("Native photo: \(image.width)x\(image.height), \(request.format.rawValue)", category: .capture)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.cameraService(self, didCapturePhoto: image, rawData: data,
                    processedCompanionData: request.processedData,
                    livePhotoMovieURL: request.movieURL, iso: request.iso, shutterSpeed: request.shutter,
                    format: request.format, requestedHighResolution: request.highResolution)
            }
        }
    }

    // MARK: - Helpers

    fileprivate static func parseExif(_ metadata: [String: Any]) -> (iso: Float, shutter: Double) {
        var isoValue: Float = 100.0
        var shutterSpeed: Double = 0.016
        if let exif = metadata["{Exif}"] as? [String: Any] {
            if let isos = exif["ISOSpeedRatings"] as? [NSNumber], let first = isos.first {
                let parsedISO = first.floatValue
                if parsedISO.isFinite && parsedISO > 0 {
                    isoValue = parsedISO
                }
            }
            if let speed = exif["ExposureTime"] as? NSNumber {
                let parsedShutter = speed.doubleValue
                if parsedShutter.isFinite && parsedShutter > 0 {
                    shutterSpeed = parsedShutter
                }
            }
        }
        return (isoValue, shutterSpeed)
    }

}

// MARK: - AVCaptureFileOutputRecordingDelegate
extension CameraService: AVCaptureFileOutputRecordingDelegate {
    public func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection]) {
        sessionQueue.async { [weak self] in
            guard let self, self.recordingURL == outputFileURL else { return }
            if self.wantsRecording && self.desiredCaptureMode.isVideo &&
                self.captureSession.isRunning && !self.captureSession.isInterrupted &&
                !self.recordingStopCommandIssued {
                self.publishRecordingState(.recording)
            } else {
                self.publishRecordingState(.stopping)
                if self.movieFileOutput.isRecording && !self.recordingStopCommandIssued {
                    self.recordingStopCommandIssued = true
                    self.movieFileOutput.stopRecording()
                }
            }
        }
    }

    public func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        sessionQueue.async { [weak self] in
            guard let self, self.recordingURL == outputFileURL else { return }
            self.recordingURL = nil
            self.recordingStopCommandIssued = false
            self.videoDataOutput.connection(with: .video)?.isEnabled = true
            self.publishRecordingState(.idle)
            let finalError = error ?? self.recordingInterruptionError
            self.recordingInterruptionError = nil
            if let finalError {
                self.wantsRecording = false
                self.reportRecordingFailure(finalError)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.delegate?.cameraService(self, didFinishRecordingVideoAt: outputFileURL)
                }
            }
            self.applyCaptureModeIfPossible()
            if self.wantsRecording { self.startRecordingInternal() }
        }
    }
}

/// Weak CADisplayLink proxy preventing retain cycles during smooth logarithmic zoom animations.
private final class SmoothZoomDisplayLinkProxy: NSObject {
    weak var owner: CameraService?

    init(owner: CameraService) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        owner?.handleSmoothZoomDisplayLinkTick()
    }
}
