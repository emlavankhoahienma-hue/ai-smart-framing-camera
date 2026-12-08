import Foundation
import AVFoundation
import Combine
import QuartzCore

/// UI-facing state for professional cinema video controls.
///
/// All `AVCaptureDevice` reads and writes cross the serialized boundary provided by
/// `CameraService.scheduleDeviceConfiguration`. Uses Leading + Trailing 33 Hz hardware
/// coalescing so scrubbing ISO, Shutter, EV, WB, or Manual Focus Pull during live 4K60
/// video updates fluidly without ever starving updates or dropping frames.
public final class ProVideoManualControlsService: ObservableObject {
    public static let shared = ProVideoManualControlsService()

    // MARK: - Lifecycle

    @Published public private(set) var isActive: Bool = false

    // MARK: - Exposure

    @Published public var isAutoISO = true
    @Published public var currentISO: Float = 100
    @Published public var minISO: Float = 32
    @Published public var maxISO: Float = 3200

    /// Reciprocal seconds: 60 represents 1/60 s, 120 represents 1/120 s (180° at 60fps).
    @Published public var isAutoShutter = true
    @Published public var currentShutterSpeed: Double = 60
    @Published public var minShutterSpeed: Double = 24
    @Published public var maxShutterSpeed: Double = 8000
    @Published public var isShutter180Locked: Bool = false

    @Published public var isAutoEV = true
    @Published public var currentEVBias: Float = 0
    @Published public var minEVBias: Float = -2
    @Published public var maxEVBias: Float = 2
    @Published public var hardwareLensAperture: Float = 1.8

    @Published public var isExposureLocked: Bool = false
    @Published public var isExposureLockSupported: Bool = true
    @Published public var isCustomExposureSupported: Bool = true

    // MARK: - White balance

    @Published public var isAutoWB = true
    @Published public var currentKelvin: Float = 5600
    @Published public var currentTint: Float = 0
    @Published public var isWhiteBalanceLocked: Bool = false
    @Published public var isHardwareCustomWBSupported: Bool = true
    @Published public var isWhiteBalanceLockSupported: Bool = true
    public var onSoftwareWhiteBalanceChanged: ((ProPhotoSoftwareWBGrade) -> Void)?

    // MARK: - Lens focus & Cinema A/B Rack Focus Pull

    @Published public var isAutoFocus = true
    @Published public var currentLensPosition: Float = 0.5
    @Published public var isManualFocusSupported = false
    @Published public var isFocusLocked: Bool = false
    @Published public var isFocusLockSupported: Bool = true
    @Published public var focusPointA: Float? = nil
    @Published public var focusPointB: Float? = nil
    @Published public private(set) var isRackFocusRunning: Bool = false
    @Published public var rackFocusDurationSeconds: Double = 1.6

    // MARK: - Live sensor readouts

    @Published public var measuredLiveISO: Float = 100
    @Published public var measuredLiveShutterSpeed: Double = 60
    @Published public var measuredLiveKelvin: Float = 5600
    @Published public var measuredLiveTint: Float = 0
    @Published public var measuredLiveLensPosition: Float = 0.5
    @Published public var measuredExposureTargetOffset: Float = 0

    // Leading + Trailing 33 Hz Hardware Coalescing (NEVER starves drag updates!)
    private static let hardwareMinInterval: CFTimeInterval = 0.028
    private var lastExposureDispatchAt: CFTimeInterval = 0
    private var lastEVDispatchAt: CFTimeInterval = 0
    private var lastWBDispatchAt: CFTimeInterval = 0
    private var lastFocusDispatchAt: CFTimeInterval = 0

    private var pendingExposureWorkItem: DispatchWorkItem?
    private var pendingEVWorkItem: DispatchWorkItem?
    private var pendingWBWorkItem: DispatchWorkItem?
    private var pendingFocusWorkItem: DispatchWorkItem?
    private var telemetryTimer: Timer?
    private var rackFocusTimer: Timer?

    private init() {}

    public var hasAnyManualOverride: Bool {
        !isAutoISO
            || !isAutoShutter
            || abs(currentEVBias) >= 0.05
            || !isAutoWB
            || isWhiteBalanceLocked
            || !isAutoFocus
            || isExposureLocked
            || isFocusLocked
    }

    public static let standardCinemaShutters: [Double] = [24, 48, 50, 60, 100, 120, 240, 500, 1000, 2000]
    public static let standardCinemaISOs: [Float] = [50, 100, 200, 400, 800, 1600, 3200]
    public static let standardWBPresets: [(kelvin: Float, label: String)] = [
        (3200, "3200K"),
        (4300, "4300K"),
        (5600, "5600K"),
        (6500, "6500K"),
        (7500, "7500K")
    ]

    public var supportedCinemaShutters: [Double] {
        let filtered = Self.standardCinemaShutters.filter { $0 >= minShutterSpeed * 0.95 && $0 <= maxShutterSpeed * 1.05 }
        return filtered.isEmpty ? [minShutterSpeed, maxShutterSpeed] : filtered
    }

    public var supportedCinemaISOs: [Float] {
        let filtered = Self.standardCinemaISOs.filter { $0 >= minISO - 1 && $0 <= maxISO + 1 }
        return filtered.isEmpty ? [minISO, maxISO] : filtered
    }

    /// 180° cinema shutter rule: shutter denominator = 2 × active FPS (24→1/48, 30→1/60, 60→1/120).
    public func recommended180Shutter(forFPS fps: Double) -> Double {
        let safeFPS = (fps.isFinite && fps >= 12) ? fps : 30.0
        let target = (safeFPS * 2.0).rounded()
        return Self.clamp(target, lower: minShutterSpeed, upper: maxShutterSpeed, fallback: 60)
    }

    public func apply180DegreeShutter(forFPS fps: Double) {
        let speed = recommended180Shutter(forFPS: fps)
        isShutter180Locked = true
        setManualShutterSpeed(speed, preserve180Flag: true)
    }

    public func activate(activeFPS: Double) {
        isActive = true
        syncHardwareCapabilities()
        if isShutter180Locked {
            apply180DegreeShutter(forFPS: activeFPS)
        }
        startTelemetryTimer()
    }

    public func deactivateAndResetToAuto() {
        isActive = false
        stopTelemetryTimer()
        cancelRackFocus()
        isShutter180Locked = false
        resetToFullAuto()
    }

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        let timer = Timer(timeInterval: 0.30, repeats: true) { [weak self] _ in
            self?.pollLiveTelemetry()
        }
        RunLoop.main.add(timer, forMode: .common)
        telemetryTimer = timer
    }

    private func stopTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    private func pollLiveTelemetry() {
        guard isActive else { return }
        CameraService.shared.scheduleDeviceConfiguration { [weak self] camera in
            let offset = Self.clamp(camera.exposureTargetOffset, lower: -6, upper: 6, fallback: 0)
            let supportsCustomWB = !camera.isVirtualDevice && camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported
            var liveK: Float? = nil
            var liveT: Float? = nil
            if supportsCustomWB {
                let gains = camera.deviceWhiteBalanceGains
                if gains.redGain >= 1.0 && gains.greenGain >= 1.0 && gains.blueGain >= 1.0 &&
                   gains.redGain <= camera.maxWhiteBalanceGain &&
                   gains.greenGain <= camera.maxWhiteBalanceGain &&
                   gains.blueGain <= camera.maxWhiteBalanceGain {
                    let tt = camera.temperatureAndTintValues(for: gains)
                    if tt.temperature.isFinite && tt.tint.isFinite {
                        liveK = Self.clamp(tt.temperature, lower: 2500, upper: 9000, fallback: 5600)
                        liveT = Self.clamp(tt.tint, lower: -50, upper: 50, fallback: 0)
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.isActive else { return }
                self.measuredExposureTargetOffset = offset
                if let liveK, let liveT {
                    self.measuredLiveKelvin = liveK
                    self.measuredLiveTint = liveT
                    if self.isAutoWB {
                        self.currentKelvin = liveK
                        self.currentTint = liveT
                    }
                }
            }
        }
    }

    // MARK: - Hardware capabilities

    public func syncHardwareCapabilities() {
        CameraService.shared.scheduleDeviceConfiguration { [weak self] camera in
            let format = camera.activeFormat
            let hardwareMinISO = Self.finite(format.minISO, fallback: 32)
            let hardwareMaxISO = Self.finite(format.maxISO, fallback: 3200)
            let minISO = max(25, min(hardwareMinISO, hardwareMaxISO))
            let maxISO = max(minISO, min(6400, hardwareMaxISO))

            let minDuration = CMTimeGetSeconds(format.minExposureDuration)
            let maxDuration = CMTimeGetSeconds(format.maxExposureDuration)
            let maxShutter = minDuration.isFinite && minDuration > 0
                ? min(8000, max(1, (1 / minDuration).rounded()))
                : 8000
            let minShutter = maxDuration.isFinite && maxDuration > 0
                ? max(24, min(maxShutter, (1 / maxDuration).rounded()))
                : 24

            let deviceMinEV = Self.finite(camera.minExposureTargetBias, fallback: -2)
            let deviceMaxEV = Self.finite(camera.maxExposureTargetBias, fallback: 2)
            let minEV = max(-2, min(deviceMinEV, deviceMaxEV))
            let maxEV = max(minEV, min(2, deviceMaxEV))
            let aperture = camera.lensAperture.isFinite && camera.lensAperture > 0 ? camera.lensAperture : 1.8
            let supportsManualFocus = camera.isLockingFocusWithCustomLensPositionSupported
            let supportsExpLock = camera.isExposureModeSupported(.locked)
            let supportsCustomExp = camera.isExposureModeSupported(.custom)
            let supportsFocusLock = camera.isFocusModeSupported(.locked)
            let supportsWBLock = camera.isWhiteBalanceModeSupported(.locked)
            let supportsCustomWB = !camera.isVirtualDevice
                && camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported
                && supportsWBLock
                && camera.maxWhiteBalanceGain.isFinite
                && camera.maxWhiteBalanceGain >= 1.01
            let lensPosition = Self.clamp(camera.lensPosition, lower: 0, upper: 1, fallback: 0.5)

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.minISO = minISO
                self.maxISO = maxISO
                self.minShutterSpeed = minShutter
                self.maxShutterSpeed = maxShutter
                self.minEVBias = minEV
                self.maxEVBias = maxEV
                self.hardwareLensAperture = aperture
                self.isManualFocusSupported = supportsManualFocus
                self.isExposureLockSupported = supportsExpLock
                self.isCustomExposureSupported = supportsCustomExp
                self.isFocusLockSupported = supportsFocusLock
                self.isWhiteBalanceLockSupported = supportsWBLock
                self.isHardwareCustomWBSupported = supportsCustomWB
                self.measuredLiveLensPosition = lensPosition
                if self.isAutoFocus {
                    self.currentLensPosition = lensPosition
                }
                let apertureText = String(format: "%.1f", aperture)
                CameraLogger.info(
                    "ProVideo hardware: ISO \(Int(minISO))-\(Int(maxISO)) | Shutter 1/\(Int(maxShutter))-1/\(Int(minShutter)) | f/\(apertureText) | MF \(supportsManualFocus) | HW-WB \(supportsCustomWB)",
                    category: .capture
                )
            }
        }
    }

    public func updateLiveMeasurements(iso: Float, shutterDuration: Double, lensPosition: Float) {
        let safeISO = Self.finite(iso, fallback: measuredLiveISO)
        let speed = shutterDuration.isFinite && shutterDuration > 0
            ? 1 / shutterDuration
            : measuredLiveShutterSpeed
        measuredLiveISO = safeISO
        measuredLiveShutterSpeed = Self.finite(speed, fallback: 60)
        measuredLiveLensPosition = Self.clamp(lensPosition, lower: 0, upper: 1, fallback: measuredLiveLensPosition)
        if isAutoFocus {
            currentLensPosition = measuredLiveLensPosition
        }
    }

    // MARK: - ISO and shutter (Leading + Trailing 33 Hz Hardware Coalescing)

    public func setAutoISO(_ isAuto: Bool) {
        isAutoISO = isAuto
        isExposureLocked = false
        if isAuto && isAutoShutter {
            restoreContinuousAutoExposure()
        } else {
            if !isAuto {
                currentISO = Self.clamp(measuredLiveISO, lower: minISO, upper: maxISO, fallback: currentISO)
            }
            applyExposureSettings()
        }
    }

    public func setManualISO(_ iso: Float) {
        guard isCustomExposureSupported else { return }
        currentISO = Self.clamp(iso, lower: minISO, upper: maxISO, fallback: currentISO)
        isAutoISO = false
        isExposureLocked = false
        applyExposureSettings()
    }

    public func setAutoShutter(_ isAuto: Bool) {
        isAutoShutter = isAuto
        isExposureLocked = false
        if isAuto {
            isShutter180Locked = false
        }
        if isAuto && isAutoISO {
            restoreContinuousAutoExposure()
        } else {
            if !isAuto {
                currentShutterSpeed = Self.clamp(measuredLiveShutterSpeed, lower: minShutterSpeed, upper: maxShutterSpeed, fallback: currentShutterSpeed)
            }
            applyExposureSettings()
        }
    }

    public func setManualShutterSpeed(_ speed: Double, preserve180Flag: Bool = false) {
        guard isCustomExposureSupported else { return }
        if !preserve180Flag {
            isShutter180Locked = false
        }
        currentShutterSpeed = Self.clamp(
            speed,
            lower: minShutterSpeed,
            upper: maxShutterSpeed,
            fallback: currentShutterSpeed
        )
        isAutoShutter = false
        isExposureLocked = false
        applyExposureSettings()
    }

    public func toggleExposureLock() {
        guard isExposureLockSupported else { return }
        let nextLocked = !isExposureLocked
        isExposureLocked = nextLocked
        if !nextLocked {
            if !isAutoISO || !isAutoShutter {
                applyExposureSettings()
            } else {
                restoreContinuousAutoExposure()
            }
            return
        }
        pendingExposureWorkItem?.cancel()
        CameraService.shared.scheduleDeviceConfiguration { camera in
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.isExposureModeSupported(.locked) {
                    camera.exposureMode = .locked
                }
            } catch {
                CameraLogger.error("ProVideo: Lỗi khóa AE-L", error: error, category: .capture)
            }
        }
    }

    private func applyExposureSettings() {
        pendingExposureWorkItem?.cancel()
        let autoISO = isAutoISO
        let autoShutter = isAutoShutter
        let requestedISO = currentISO
        let requestedShutter = currentShutterSpeed

        let now = CACurrentMediaTime()
        let elapsed = now - lastExposureDispatchAt
        let delay: TimeInterval = (elapsed >= Self.hardwareMinInterval) ? 0.0 : (Self.hardwareMinInterval - elapsed)
        if delay <= 0.0001 {
            lastExposureDispatchAt = now
        }

        pendingExposureWorkItem = CameraService.shared.scheduleDeviceConfiguration(after: delay) { [weak self] camera in
            if delay > 0.0001 {
                DispatchQueue.main.async { self?.lastExposureDispatchAt = CACurrentMediaTime() }
            }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }

                if autoISO && autoShutter {
                    if camera.isExposureModeSupported(.continuousAutoExposure) {
                        camera.exposureMode = .continuousAutoExposure
                    }
                    return
                }
                guard camera.isExposureModeSupported(.custom) else { return }

                let targetISO = autoISO
                    ? Self.clamp(camera.iso, lower: camera.activeFormat.minISO, upper: camera.activeFormat.maxISO, fallback: camera.activeFormat.minISO)
                    : Self.clamp(requestedISO, lower: camera.activeFormat.minISO, upper: camera.activeFormat.maxISO, fallback: camera.activeFormat.minISO)

                let targetDuration: CMTime
                if autoShutter {
                    let currentDur = camera.exposureDuration
                    if currentDur.isValid && !currentDur.isIndefinite && currentDur.seconds.isFinite && currentDur.seconds > 0 {
                        targetDuration = max(camera.activeFormat.minExposureDuration, min(currentDur, camera.activeFormat.maxExposureDuration))
                    } else {
                        targetDuration = AVCaptureDevice.currentExposureDuration
                    }
                } else {
                    let reciprocal = Self.clamp(requestedShutter, lower: 1, upper: 1_000_000, fallback: 60)
                    let requestedDuration = CMTime(seconds: 1 / reciprocal, preferredTimescale: 1_000_000)
                    targetDuration = max(camera.activeFormat.minExposureDuration, min(requestedDuration, camera.activeFormat.maxExposureDuration))
                }
                camera.setExposureModeCustom(duration: targetDuration, iso: targetISO, completionHandler: nil)
            } catch {
                CameraLogger.error("ProVideo: Lỗi áp dụng custom exposure", error: error, category: .capture)
            }
        }
    }

    private func restoreContinuousAutoExposure() {
        pendingExposureWorkItem?.cancel()
        CameraService.shared.scheduleDeviceConfiguration { camera in
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
            } catch {
                CameraLogger.error("ProVideo: Lỗi khôi phục auto exposure", error: error, category: .capture)
            }
        }
    }

    // MARK: - Exposure compensation

    public func setAutoEV(_ isAuto: Bool) {
        isAutoEV = isAuto
        if isAuto {
            setManualEVBias(0)
            isAutoEV = true
        }
    }

    public func setManualEVBias(_ bias: Float) {
        let clamped = Self.clamp(bias, lower: minEVBias, upper: maxEVBias, fallback: currentEVBias)
        currentEVBias = clamped
        isAutoEV = abs(clamped) < 0.001
        isExposureLocked = false

        let needsRestoreAE = !isAutoISO || !isAutoShutter
        if needsRestoreAE {
            isAutoISO = true
            isAutoShutter = true
            isShutter180Locked = false
        }

        pendingEVWorkItem?.cancel()
        let now = CACurrentMediaTime()
        let elapsed = now - lastEVDispatchAt
        let delay: TimeInterval = (elapsed >= Self.hardwareMinInterval) ? 0.0 : (Self.hardwareMinInterval - elapsed)
        if delay <= 0.0001 {
            lastEVDispatchAt = now
        }

        pendingEVWorkItem = CameraService.shared.scheduleDeviceConfiguration(after: delay) { [weak self] camera in
            if delay > 0.0001 {
                DispatchQueue.main.async { self?.lastEVDispatchAt = CACurrentMediaTime() }
            }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if needsRestoreAE && camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                let hwClamped = Self.clamp(clamped, lower: camera.minExposureTargetBias, upper: camera.maxExposureTargetBias, fallback: 0)
                camera.setExposureTargetBias(hwClamped, completionHandler: nil)
            } catch {
                CameraLogger.error("ProVideo: Lỗi chỉnh EV Bias", error: error, category: .capture)
            }
        }
    }

    // MARK: - White balance (Hardware ISP + Safe Virtual-Camera GPU WB Fallback)

    private func publishSoftwareWB(_ grade: ProPhotoSoftwareWBGrade) {
        FilmFilterEngine.shared.activeSoftwareWhiteBalance = grade
        onSoftwareWhiteBalanceChanged?(grade)
    }

    public func setAutoWB(_ isAuto: Bool) {
        isAutoWB = isAuto
        if isAuto {
            isWhiteBalanceLocked = false
            publishSoftwareWB(.inactive)
            restoreContinuousAutoWhiteBalance()
        } else {
            applyWhiteBalanceSettings()
        }
    }

    public func setManualWhiteBalance(kelvin: Float, tint: Float? = nil) {
        currentKelvin = Self.clamp(kelvin, lower: 2500, upper: 9000, fallback: currentKelvin)
        if let tint {
            currentTint = Self.clamp(tint, lower: -50, upper: 50, fallback: currentTint)
        }
        isAutoWB = false
        applyWhiteBalanceSettings()
    }

    public func setManualTint(_ tint: Float) {
        currentTint = Self.clamp(tint, lower: -50, upper: 50, fallback: currentTint)
        isAutoWB = false
        applyWhiteBalanceSettings()
    }

    public func toggleWhiteBalanceLock() {
        guard isWhiteBalanceLockSupported else { return }
        let nextLocked = !isWhiteBalanceLocked
        isWhiteBalanceLocked = nextLocked
        if !nextLocked && isAutoWB {
            restoreContinuousAutoWhiteBalance()
            return
        }
        if nextLocked {
            CameraService.shared.scheduleDeviceConfiguration { camera in
                guard camera.isWhiteBalanceModeSupported(.locked) else { return }
                do {
                    try camera.lockForConfiguration()
                    defer { camera.unlockForConfiguration() }
                    camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                } catch {
                    CameraLogger.error("ProVideo: Lỗi khóa AWB-L", error: error, category: .capture)
                }
            }
        }
    }

    private func applyWhiteBalanceSettings() {
        pendingWBWorkItem?.cancel()
        guard !isAutoWB else {
            publishSoftwareWB(.inactive)
            restoreContinuousAutoWhiteBalance()
            return
        }
        let kelvin = currentKelvin
        let tint = currentTint

        if !isHardwareCustomWBSupported {
            publishSoftwareWB(ProPhotoSoftwareWBGrade(isActive: true, kelvin: kelvin, tint: tint))
            if !isWhiteBalanceLocked && isWhiteBalanceLockSupported {
                isWhiteBalanceLocked = true
                CameraService.shared.scheduleDeviceConfiguration { camera in
                    guard camera.isWhiteBalanceModeSupported(.locked), camera.whiteBalanceMode != .locked else { return }
                    do {
                        try camera.lockForConfiguration()
                        defer { camera.unlockForConfiguration() }
                        camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                    } catch {
                        CameraLogger.error("ProVideo: Lỗi khóa AWB an toàn", error: error, category: .capture)
                    }
                }
            }
            return
        }

        publishSoftwareWB(.inactive)
        let now = CACurrentMediaTime()
        let elapsed = now - lastWBDispatchAt
        let delay: TimeInterval = (elapsed >= Self.hardwareMinInterval) ? 0.0 : (Self.hardwareMinInterval - elapsed)
        if delay <= 0.0001 {
            lastWBDispatchAt = now
        }

        pendingWBWorkItem = CameraService.shared.scheduleDeviceConfiguration(after: delay) { [weak self] camera in
            if delay > 0.0001 {
                DispatchQueue.main.async { self?.lastWBDispatchAt = CACurrentMediaTime() }
            }
            guard !camera.isVirtualDevice,
                  camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                  camera.isWhiteBalanceModeSupported(.locked),
                  camera.maxWhiteBalanceGain.isFinite,
                  camera.maxWhiteBalanceGain >= 1.01 else {
                if camera.isWhiteBalanceModeSupported(.locked) {
                    do {
                        try camera.lockForConfiguration()
                        defer { camera.unlockForConfiguration() }
                        camera.setWhiteBalanceModeLocked(with: AVCaptureDevice.currentWhiteBalanceGains, completionHandler: nil)
                    } catch {
                        CameraLogger.error("ProVideo: Lỗi khóa AWB an toàn", error: error, category: .capture)
                    }
                }
                DispatchQueue.main.async {
                    self?.isHardwareCustomWBSupported = false
                    self?.isWhiteBalanceLocked = true
                    self?.publishSoftwareWB(ProPhotoSoftwareWBGrade(isActive: true, kelvin: kelvin, tint: tint))
                }
                return
            }
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: tint)
            var gains = camera.deviceWhiteBalanceGains(for: values)
            let maxGain = max(1.001, Self.finite(camera.maxWhiteBalanceGain, fallback: 1.001) - 0.001)
            gains.redGain = Self.clamp(gains.redGain, lower: 1.001, upper: maxGain, fallback: 1.001)
            gains.greenGain = Self.clamp(gains.greenGain, lower: 1.001, upper: maxGain, fallback: 1.001)
            gains.blueGain = Self.clamp(gains.blueGain, lower: 1.001, upper: maxGain, fallback: 1.001)

            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } catch {
                CameraLogger.error("ProVideo: Lỗi khóa white balance", error: error, category: .capture)
            }
        }
    }

    private func restoreContinuousAutoWhiteBalance() {
        pendingWBWorkItem?.cancel()
        CameraService.shared.scheduleDeviceConfiguration { camera in
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    camera.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            } catch {
                CameraLogger.error("ProVideo: Lỗi khôi phục auto white balance", error: error, category: .capture)
            }
        }
    }

    // MARK: - Manual lens focus & Cinema A/B Rack Focus Pull

    public func setAutoFocus(_ isAuto: Bool) {
        cancelRackFocus()
        isAutoFocus = isAuto
        isFocusLocked = false
        pendingFocusWorkItem?.cancel()
        if isAuto {
            CameraService.shared.restoreContinuousAutoFocus()
        } else {
            setManualFocus(measuredLiveLensPosition)
        }
    }

    public func toggleFocusLock() {
        guard isFocusLockSupported else { return }
        cancelRackFocus()
        let nextLocked = !isFocusLocked
        isFocusLocked = nextLocked
        if !nextLocked {
            if !isAutoFocus {
                setManualFocus(currentLensPosition)
            } else {
                CameraService.shared.restoreContinuousAutoFocus()
            }
            return
        }
        pendingFocusWorkItem?.cancel()
        CameraService.shared.scheduleDeviceConfiguration { camera in
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.isFocusModeSupported(.locked) {
                    camera.focusMode = .locked
                }
            } catch {
                CameraLogger.error("ProVideo: Lỗi khóa AF-L", error: error, category: .capture)
            }
        }
    }

    public func setManualFocus(_ lensPosition: Float, cancelRack: Bool = true) {
        guard isManualFocusSupported else { return }
        if cancelRack { cancelRackFocus() }
        let clamped = Self.clamp(lensPosition, lower: 0, upper: 1, fallback: currentLensPosition)
        currentLensPosition = clamped
        isAutoFocus = false
        isFocusLocked = false
        pendingFocusWorkItem?.cancel()

        let now = CACurrentMediaTime()
        let elapsed = now - lastFocusDispatchAt
        let delay: TimeInterval = (elapsed >= Self.hardwareMinInterval) ? 0.0 : (Self.hardwareMinInterval - elapsed)
        if delay <= 0.0001 {
            lastFocusDispatchAt = now
        }

        pendingFocusWorkItem = CameraService.shared.scheduleDeviceConfiguration(after: delay) { [weak self] camera in
            if delay > 0.0001 {
                DispatchQueue.main.async { self?.lastFocusDispatchAt = CACurrentMediaTime() }
            }
            guard camera.isLockingFocusWithCustomLensPositionSupported else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
            } catch {
                CameraLogger.error("ProVideo: Lỗi điều khiển manual focus", error: error, category: .capture)
            }
        }
    }

    /// Marks current focus plane as Point A or Point B for smooth cinematic rack focus pulls during recording.
    public func markFocusPointA() {
        guard isManualFocusSupported else { return }
        let pos = isAutoFocus ? measuredLiveLensPosition : currentLensPosition
        focusPointA = Self.clamp(pos, lower: 0, upper: 1, fallback: 0.25)
    }

    public func markFocusPointB() {
        guard isManualFocusSupported else { return }
        let pos = isAutoFocus ? measuredLiveLensPosition : currentLensPosition
        focusPointB = Self.clamp(pos, lower: 0, upper: 1, fallback: 0.85)
    }

    /// Smooth cubic ease-in-out automated cinema focus pull to target lens position.
    public func rackFocus(to target: Float, duration: Double? = nil) {
        guard isManualFocusSupported else { return }
        cancelRackFocus()
        let startPos = isAutoFocus ? measuredLiveLensPosition : currentLensPosition
        let endPos = Self.clamp(target, lower: 0, upper: 1, fallback: startPos)
        let dur = max(0.35, min(5.0, duration ?? rackFocusDurationSeconds))
        if abs(endPos - startPos) < 0.008 {
            setManualFocus(endPos)
            return
        }

        isRackFocusRunning = true
        let startTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 35.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let elapsed = CACurrentMediaTime() - startTime
            let rawT = min(1.0, max(0.0, elapsed / dur))
            // Smooth cubic S-curve easing (natural cinema follow-focus motor feel)
            let eased = rawT < 0.5
                ? (4.0 * rawT * rawT * rawT)
                : (1.0 - pow(-2.0 * rawT + 2.0, 3.0) * 0.5)
            let nextPos = startPos + (endPos - startPos) * Float(eased)
            self.setManualFocus(nextPos, cancelRack: false)
            if rawT >= 1.0 {
                t.invalidate()
                self.rackFocusTimer = nil
                self.isRackFocusRunning = false
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rackFocusTimer = timer
    }

    public func cancelRackFocus() {
        rackFocusTimer?.invalidate()
        rackFocusTimer = nil
        if isRackFocusRunning {
            isRackFocusRunning = false
        }
    }

    // MARK: - Reset

    public func resetToFullAuto() {
        cancelRackFocus()
        pendingExposureWorkItem?.cancel()
        pendingEVWorkItem?.cancel()
        pendingWBWorkItem?.cancel()
        pendingFocusWorkItem?.cancel()
        isAutoISO = true
        isAutoShutter = true
        isShutter180Locked = false
        isAutoEV = true
        currentEVBias = 0
        isExposureLocked = false
        isAutoWB = true
        isWhiteBalanceLocked = false
        isAutoFocus = true
        isFocusLocked = false
        publishSoftwareWB(.inactive)

        restoreContinuousAutoExposure()
        restoreContinuousAutoWhiteBalance()
        CameraService.shared.restoreContinuousAutoFocus()
        CameraService.shared.setExposureBias(0)
        CameraLogger.info("ProVideo: Đã khôi phục exposure, WB và focus về Auto", category: .capture)
    }

    // MARK: - Numeric safety

    private static func finite(_ value: Float, fallback: Float) -> Float {
        value.isFinite ? value : fallback
    }

    private static func finite(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? value : fallback
    }

    private static func clamp(_ value: Float, lower: Float, upper: Float, fallback: Float) -> Float {
        let safeLower = lower.isFinite ? lower : fallback
        let safeUpper = upper.isFinite ? max(safeLower, upper) : max(safeLower, fallback)
        let safeValue = value.isFinite ? value : fallback
        return max(safeLower, min(safeValue, safeUpper))
    }

    private static func clamp(_ value: Double, lower: Double, upper: Double, fallback: Double) -> Double {
        let safeLower = lower.isFinite ? lower : fallback
        let safeUpper = upper.isFinite ? max(safeLower, upper) : max(safeLower, fallback)
        let safeValue = value.isFinite ? value : fallback
        return max(safeLower, min(safeValue, safeUpper))
    }
}
