import Foundation

/// Runtime hardware capability tier for DNG RAW still capture across all iPhones (iPhone XS -> iPhone 18 Pro Max+).
/// Determined strictly from live AVFoundation capabilities (zero brittle device-identifier tables).
public enum RAWCaptureModeTier: String, Equatable, Sendable {
    /// Pro iPhones (12 Pro -> 18 Pro Max+): Apple ProRAW enabled on virtual multi-camera (12MP & 48MP).
    case appleProRAW
    /// Non-Pro / pre-ProRAW rear iPhones (XS, XS Max, XR, SE 2/3, 11, 11 Pro, 12-18 non-Pro):
    /// Pure 12-bit Bayer RAW via physical single lens (strictly clamped <= 12MP by Apple AVFoundation).
    case bayerRAWPhysical
    /// Front TrueDepth camera (all iPhones), Dual-Cam PIP, Video mode, or non-RAW sensor/lens:
    /// Graceful high-quality HEIF fallback (shutter never blocks or throws dead-end error).
    case unsupportedFallbackHEIF

    public var shortBadgeLabel: String {
        switch self {
        case .appleProRAW: return "ProRAW"
        case .bayerRAWPhysical: return "RAW"
        case .unsupportedFallbackHEIF: return "RAW→HEIF"
        }
    }

    public var supportsDNGCapture: Bool {
        self != .unsupportedFallbackHEIF
    }

    public var supportsHighRes48MPDNG: Bool {
        self == .appleProRAW
    }
}

/// Target physical or virtual camera device resolved by `RAWCaptureCapabilityEngine`.
public enum RAWPhysicalLensPreference: String, Equatable, Sendable {
    case virtualMultiCam
    case physicalWide
    case physicalTelephoto
    case physicalUltraWide
    case keepCurrent
}

/// Cross-platform pixel dimensions value type (mirrors `CMVideoDimensions` without CoreMedia dependency for macOS/iOS tests).
public struct RAWPixelDimensions: Equatable, Hashable, Sendable {
    public let width: Int32
    public let height: Int32

    public init(width: Int32, height: Int32) {
        self.width = width
        self.height = height
    }

    public var pixelCount: Int64 {
        Int64(max(0, width)) * Int64(max(0, height))
    }

    public var megapixels: Int {
        Int((Double(pixelCount) / 1_000_000.0).rounded())
    }

    public var isValid: Bool {
        width > 0 && height > 0
    }

    public static let fallback12MP = RAWPixelDimensions(width: 4032, height: 3024)
}

/// Snapshot of current AVFoundation device + photoOutput hardware state.
public struct RAWHardwareSnapshot: Equatable, Sendable {
    public let isFrontCamera: Bool
    public let isDualCameraActive: Bool
    public let isVideoMode: Bool
    public let isActiveCameraVirtualMultiCam: Bool
    public let isAppleProRAWSupportedOnVirtual: Bool
    public let isAppleProRAWSupportedOnCurrentOutput: Bool
    public let isAppleProRAWEnabled: Bool
    public let availableProRAWFormats: [UInt32]
    public let availableBayerRAWFormats: [UInt32]
    public let hasVirtualMultiCam: Bool
    public let hasPhysicalWide: Bool
    public let hasPhysicalTelephoto: Bool
    public let hasPhysicalUltraWide: Bool
    public let physicalUltraWideSupportsBayerRAW: Bool
    public let requestedDisplayZoom: Double
    public let telephotoOpticalDisplayZoom: Double?
    public let supportedMaxDimensions: [RAWPixelDimensions]
    public let photoOutputMaxDimensions: RAWPixelDimensions
    public let wantsHighResolution: Bool
    public let availablePhotoCodecsContainHEVC: Bool
    public let availableProcessedFileTypesContainHEIC: Bool

    public init(
        isFrontCamera: Bool,
        isDualCameraActive: Bool,
        isVideoMode: Bool,
        isActiveCameraVirtualMultiCam: Bool,
        isAppleProRAWSupportedOnVirtual: Bool,
        isAppleProRAWSupportedOnCurrentOutput: Bool,
        isAppleProRAWEnabled: Bool,
        availableProRAWFormats: [UInt32],
        availableBayerRAWFormats: [UInt32],
        hasVirtualMultiCam: Bool,
        hasPhysicalWide: Bool,
        hasPhysicalTelephoto: Bool,
        hasPhysicalUltraWide: Bool,
        physicalUltraWideSupportsBayerRAW: Bool,
        requestedDisplayZoom: Double,
        telephotoOpticalDisplayZoom: Double?,
        supportedMaxDimensions: [RAWPixelDimensions],
        photoOutputMaxDimensions: RAWPixelDimensions,
        wantsHighResolution: Bool,
        availablePhotoCodecsContainHEVC: Bool,
        availableProcessedFileTypesContainHEIC: Bool
    ) {
        self.isFrontCamera = isFrontCamera
        self.isDualCameraActive = isDualCameraActive
        self.isVideoMode = isVideoMode
        self.isActiveCameraVirtualMultiCam = isActiveCameraVirtualMultiCam
        self.isAppleProRAWSupportedOnVirtual = isAppleProRAWSupportedOnVirtual
        self.isAppleProRAWSupportedOnCurrentOutput = isAppleProRAWSupportedOnCurrentOutput
        self.isAppleProRAWEnabled = isAppleProRAWEnabled
        self.availableProRAWFormats = availableProRAWFormats
        self.availableBayerRAWFormats = availableBayerRAWFormats
        self.hasVirtualMultiCam = hasVirtualMultiCam
        self.hasPhysicalWide = hasPhysicalWide
        self.hasPhysicalTelephoto = hasPhysicalTelephoto
        self.hasPhysicalUltraWide = hasPhysicalUltraWide
        self.physicalUltraWideSupportsBayerRAW = physicalUltraWideSupportsBayerRAW
        self.requestedDisplayZoom = requestedDisplayZoom
        self.telephotoOpticalDisplayZoom = telephotoOpticalDisplayZoom
        self.supportedMaxDimensions = supportedMaxDimensions
        self.photoOutputMaxDimensions = photoOutputMaxDimensions
        self.wantsHighResolution = wantsHighResolution
        self.availablePhotoCodecsContainHEVC = availablePhotoCodecsContainHEVC
        self.availableProcessedFileTypesContainHEIC = availableProcessedFileTypesContainHEIC
    }
}

/// Actionable session-preparation plan when toggling DNG <-> HEIF or switching cameras/lenses.
public struct RAWSessionPreparationPlan: Equatable, Sendable {
    public let tier: RAWCaptureModeTier
    public let shouldEnableAppleProRAW: Bool
    public let shouldDisableLivePhoto: Bool
    public let targetLens: RAWPhysicalLensPreference
    public let requiresLensSwitch: Bool
    public let statusNotice: String?

    public init(
        tier: RAWCaptureModeTier,
        shouldEnableAppleProRAW: Bool,
        shouldDisableLivePhoto: Bool,
        targetLens: RAWPhysicalLensPreference,
        requiresLensSwitch: Bool,
        statusNotice: String?
    ) {
        self.tier = tier
        self.shouldEnableAppleProRAW = shouldEnableAppleProRAW
        self.shouldDisableLivePhoto = shouldDisableLivePhoto
        self.targetLens = targetLens
        self.requiresLensSwitch = requiresLensSwitch
        self.statusNotice = statusNotice
    }
}

/// Actionable shutter-time capture plan for `CameraService.capturePhoto`.
public struct RAWShutterCapturePlan: Equatable, Sendable {
    public let tier: RAWCaptureModeTier
    public let willCaptureDNG: Bool
    public let didFallbackFromRAWToHEIF: Bool
    public let selectedRawPixelFormat: UInt32?
    public let isProRAWFormat: Bool
    public let resolvedPhotoDimensions: RAWPixelDimensions
    public let usesHEVCCodec: Bool
    public let companionUsesHEIF: Bool
    public let fallbackNotice: String?

    public init(
        tier: RAWCaptureModeTier,
        willCaptureDNG: Bool,
        didFallbackFromRAWToHEIF: Bool,
        selectedRawPixelFormat: UInt32?,
        isProRAWFormat: Bool,
        resolvedPhotoDimensions: RAWPixelDimensions,
        usesHEVCCodec: Bool,
        companionUsesHEIF: Bool,
        fallbackNotice: String?
    ) {
        self.tier = tier
        self.willCaptureDNG = willCaptureDNG
        self.didFallbackFromRAWToHEIF = didFallbackFromRAWToHEIF
        self.selectedRawPixelFormat = selectedRawPixelFormat
        self.isProRAWFormat = isProRAWFormat
        self.resolvedPhotoDimensions = resolvedPhotoDimensions
        self.usesHEVCCodec = usesHEVCCodec
        self.companionUsesHEIF = companionUsesHEIF
        self.fallbackNotice = fallbackNotice
    }
}

/// Companion image file metadata detected from actual encoded bytes.
public struct CompanionImageTypeInfo: Equatable, Sendable {
    public let utTypeIdentifier: String
    public let fileExtension: String

    public init(utTypeIdentifier: String, fileExtension: String) {
        self.utTypeIdentifier = utTypeIdentifier
        self.fileExtension = fileExtension
    }
}

/// Pure, deterministic RAW capture resolver supporting iPhone XS through iPhone 18 Pro Max+.
public enum RAWCaptureCapabilityEngine {
    /// Apple AVFoundation limits 12-bit Bayer RAW to ~12MP (4032x3024 = 12,192,768 px) even on 48MP non-Pro sensors
    /// (iPhone 15 / 16 / 17 / 18 non-Pro). Passing 48MP `maxPhotoDimensions` with Bayer RAW throws NSInvalidArgumentException.
    public static let maxBayerRAWPixelCount: Int64 = 13_000_000

    /// Resolves how `AVCaptureSession` and `AVCapturePhotoOutput` should be configured when `wantsDNG` changes
    /// or after camera switch / photo-mode entry.
    public static func resolveSessionPreparation(
        snapshot: RAWHardwareSnapshot,
        wantsDNG: Bool
    ) -> RAWSessionPreparationPlan {
        // Leaving RAW -> HEIF: restore virtual multi-cam (if available on rear camera) and disable ProRAW.
        if !wantsDNG {
            let shouldRestoreVirtual = !snapshot.isFrontCamera && !snapshot.isDualCameraActive
                && !snapshot.isVideoMode && snapshot.hasVirtualMultiCam && !snapshot.isActiveCameraVirtualMultiCam
            return RAWSessionPreparationPlan(
                tier: .unsupportedFallbackHEIF,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: false,
                targetLens: shouldRestoreVirtual ? .virtualMultiCam : .keepCurrent,
                requiresLensSwitch: shouldRestoreVirtual,
                statusNotice: nil
            )
        }

        // Front TrueDepth / Dual-Cam PIP / Video mode never support RAW DNG on iOS hardware.
        if snapshot.isVideoMode {
            return RAWSessionPreparationPlan(
                tier: .unsupportedFallbackHEIF,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: false,
                targetLens: .keepCurrent,
                requiresLensSwitch: false,
                statusNotice: "Chế độ Video không chụp RAW DNG."
            )
        }
        if snapshot.isDualCameraActive {
            return RAWSessionPreparationPlan(
                tier: .unsupportedFallbackHEIF,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: false,
                targetLens: .keepCurrent,
                requiresLensSwitch: false,
                statusNotice: "Dual Cam không hỗ trợ RAW DNG — ảnh sẽ lưu ở định dạng HEIF."
            )
        }
        if snapshot.isFrontCamera {
            return RAWSessionPreparationPlan(
                tier: .unsupportedFallbackHEIF,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: false,
                targetLens: .keepCurrent,
                requiresLensSwitch: false,
                statusNotice: "Camera trước không hỗ trợ RAW DNG — ảnh sẽ tự động lưu HEIF chất lượng cao."
            )
        }

        // Tier 1: Apple ProRAW (iPhone 12 Pro -> iPhone 18 Pro Max+).
        // Keep/restore full virtual multi-camera so 0.5x/1x/2x/3x/5x + 48MP ProRAW all work seamlessly!
        if snapshot.isAppleProRAWSupportedOnCurrentOutput || snapshot.isAppleProRAWSupportedOnVirtual {
            let needVirtual = snapshot.hasVirtualMultiCam && !snapshot.isActiveCameraVirtualMultiCam
            return RAWSessionPreparationPlan(
                tier: .appleProRAW,
                shouldEnableAppleProRAW: true,
                shouldDisableLivePhoto: true,
                targetLens: needVirtual ? .virtualMultiCam : .keepCurrent,
                requiresLensSwitch: needVirtual,
                statusNotice: nil
            )
        }

        // Tier 2: Non-Pro / Pre-ProRAW Rear Cameras (iPhone XS, XS Max, XR, SE 2/3, 11, 11 Pro, 12-18 non-Pro).
        // Virtual multi-camera NEVER exposes Bayer RAW formats; we MUST bind a physical single rear lens!
        let preferredPhysical = selectPhysicalBayerLens(snapshot: snapshot)
        var notice: String? = nil
        if snapshot.requestedDisplayZoom < 0.85 && snapshot.hasPhysicalUltraWide && !snapshot.physicalUltraWideSupportsBayerRAW {
            notice = "Ống kính 0.5x trên máy này không hỗ trợ Bayer RAW — đã chuyển sang ống kính chính 1x để chụp DNG."
        }

        if snapshot.isActiveCameraVirtualMultiCam {
            if preferredPhysical != .keepCurrent {
                return RAWSessionPreparationPlan(
                    tier: .bayerRAWPhysical,
                    shouldEnableAppleProRAW: false,
                    shouldDisableLivePhoto: true,
                    targetLens: preferredPhysical,
                    requiresLensSwitch: true,
                    statusNotice: notice
                )
            }
            // No physical fallback available -> safe HEIF fallback
            return RAWSessionPreparationPlan(
                tier: .unsupportedFallbackHEIF,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: false,
                targetLens: .keepCurrent,
                requiresLensSwitch: false,
                statusNotice: "Camera hiện tại không hỗ trợ RAW DNG — sẽ tự động lưu HEIF."
            )
        }

        // Already on a physical rear single camera.
        if !snapshot.availableBayerRAWFormats.isEmpty {
            return RAWSessionPreparationPlan(
                tier: .bayerRAWPhysical,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: true,
                targetLens: .keepCurrent,
                requiresLensSwitch: false,
                statusNotice: notice
            )
        }

        // Current physical lens (e.g. non-RAW Ultra-Wide) lacks Bayer RAW -> switch to physical Wide if available!
        if snapshot.hasPhysicalWide {
            return RAWSessionPreparationPlan(
                tier: .bayerRAWPhysical,
                shouldEnableAppleProRAW: false,
                shouldDisableLivePhoto: true,
                targetLens: .physicalWide,
                requiresLensSwitch: true,
                statusNotice: notice ?? "Ống kính này không hỗ trợ RAW — đã chuyển sang ống kính chính 1x."
            )
        }

        return RAWSessionPreparationPlan(
            tier: .unsupportedFallbackHEIF,
            shouldEnableAppleProRAW: false,
            shouldDisableLivePhoto: false,
            targetLens: .keepCurrent,
            requiresLensSwitch: false,
            statusNotice: "Thiết bị này không hỗ trợ RAW DNG — ảnh sẽ lưu ở định dạng HEIF."
        )
    }

    /// Selects the physical single rear lens matching current display zoom for Bayer RAW capture.
    public static func selectPhysicalBayerLens(snapshot: RAWHardwareSnapshot) -> RAWPhysicalLensPreference {
        if snapshot.requestedDisplayZoom < 0.85,
           snapshot.hasPhysicalUltraWide,
           snapshot.physicalUltraWideSupportsBayerRAW {
            return .physicalUltraWide
        }
        if let teleZoom = snapshot.telephotoOpticalDisplayZoom,
           snapshot.hasPhysicalTelephoto,
           snapshot.requestedDisplayZoom >= (teleZoom - 0.15) {
            return .physicalTelephoto
        }
        if snapshot.hasPhysicalWide {
            return .physicalWide
        }
        if snapshot.hasPhysicalTelephoto {
            return .physicalTelephoto
        }
        return .keepCurrent
    }

    /// Resolves exact shutter-time `AVCapturePhotoSettings` parameters.
    /// Guarantees:
    /// 1. Standard non-DNG capture ALWAYS prefers HEIF (`.hevc`).
    /// 2. DNG on ProRAW-enabled Pro iPhones selects ProRAW pixel format & unlocks 48MP when `wantsHighResolution`.
    /// 3. DNG on Bayer RAW iPhones (XS -> 18 non-Pro) strictly clamps dimensions <= 12MP to prevent 48MP Bayer crash.
    /// 4. Unsupported cameras (Front, Dual Cam, non-RAW lens) gracefully fall back to high-quality HEIF (zero shutter failure!).
    public static func resolveShutterCapturePlan(
        snapshot: RAWHardwareSnapshot,
        wantsDNG: Bool
    ) -> RAWShutterCapturePlan {
        let usesHEVC = snapshot.availablePhotoCodecsContainHEVC
        let companionHEIF = snapshot.availablePhotoCodecsContainHEVC && snapshot.availableProcessedFileTypesContainHEIC

        if !wantsDNG {
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: false,
                isProRAW: false,
                wantsHighResolution: snapshot.wantsHighResolution
            )
            return RAWShutterCapturePlan(
                tier: .unsupportedFallbackHEIF,
                willCaptureDNG: false,
                didFallbackFromRAWToHEIF: false,
                selectedRawPixelFormat: nil,
                isProRAWFormat: false,
                resolvedPhotoDimensions: dims,
                usesHEVCCodec: usesHEVC,
                companionUsesHEIF: companionHEIF,
                fallbackNotice: nil
            )
        }

        // Front / Dual Cam / Video -> graceful HEIF fallback with honest explanation
        if snapshot.isFrontCamera || snapshot.isDualCameraActive || snapshot.isVideoMode {
            let reason: String
            if snapshot.isFrontCamera {
                reason = "Camera trước không hỗ trợ RAW DNG — đã chụp HEIF chất lượng cao"
            } else if snapshot.isDualCameraActive {
                reason = "Dual Cam không hỗ trợ RAW DNG — đã chụp HEIF chất lượng cao"
            } else {
                reason = "Chế độ hiện tại không hỗ trợ RAW DNG — đã chụp HEIF"
            }
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: false,
                isProRAW: false,
                wantsHighResolution: snapshot.wantsHighResolution
            )
            return RAWShutterCapturePlan(
                tier: .unsupportedFallbackHEIF,
                willCaptureDNG: false,
                didFallbackFromRAWToHEIF: true,
                selectedRawPixelFormat: nil,
                isProRAWFormat: false,
                resolvedPhotoDimensions: dims,
                usesHEVCCodec: usesHEVC,
                companionUsesHEIF: companionHEIF,
                fallbackNotice: reason
            )
        }

        // Tier 1: Apple ProRAW enabled and format advertised (12 Pro -> 18 Pro Max+)
        if snapshot.isAppleProRAWEnabled, let proFmt = snapshot.availableProRAWFormats.first {
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: true,
                isProRAW: true,
                wantsHighResolution: snapshot.wantsHighResolution
            )
            return RAWShutterCapturePlan(
                tier: .appleProRAW,
                willCaptureDNG: true,
                didFallbackFromRAWToHEIF: false,
                selectedRawPixelFormat: proFmt,
                isProRAWFormat: true,
                resolvedPhotoDimensions: dims,
                usesHEVCCodec: usesHEVC,
                companionUsesHEIF: companionHEIF,
                fallbackNotice: nil
            )
        }

        // Tier 2: Pure 12-bit Bayer RAW on physical lens (XS -> 18 non-Pro, or ProRAW fallback)
        if let bayerFmt = snapshot.availableBayerRAWFormats.first {
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: true,
                isProRAW: false,
                wantsHighResolution: snapshot.wantsHighResolution
            )
            return RAWShutterCapturePlan(
                tier: .bayerRAWPhysical,
                willCaptureDNG: true,
                didFallbackFromRAWToHEIF: false,
                selectedRawPixelFormat: bayerFmt,
                isProRAWFormat: false,
                resolvedPhotoDimensions: dims,
                usesHEVCCodec: usesHEVC,
                companionUsesHEIF: companionHEIF,
                fallbackNotice: nil
            )
        }

        // Secondary fallback if output still advertised ProRAW even with flag transitioning
        if let proFmt = snapshot.availableProRAWFormats.first {
            let dims = selectMaxDimensions(
                supported: snapshot.supportedMaxDimensions,
                outputCap: snapshot.photoOutputMaxDimensions,
                isDNG: true,
                isProRAW: true,
                wantsHighResolution: snapshot.wantsHighResolution
            )
            return RAWShutterCapturePlan(
                tier: .appleProRAW,
                willCaptureDNG: true,
                didFallbackFromRAWToHEIF: false,
                selectedRawPixelFormat: proFmt,
                isProRAWFormat: true,
                resolvedPhotoDimensions: dims,
                usesHEVCCodec: usesHEVC,
                companionUsesHEIF: companionHEIF,
                fallbackNotice: nil
            )
        }

        // Tier 3: Hardware truly does not advertise any RAW format on active lens -> graceful HEIF capture!
        let dims = selectMaxDimensions(
            supported: snapshot.supportedMaxDimensions,
            outputCap: snapshot.photoOutputMaxDimensions,
            isDNG: false,
            isProRAW: false,
            wantsHighResolution: snapshot.wantsHighResolution
        )
        return RAWShutterCapturePlan(
            tier: .unsupportedFallbackHEIF,
            willCaptureDNG: false,
            didFallbackFromRAWToHEIF: true,
            selectedRawPixelFormat: nil,
            isProRAWFormat: false,
            resolvedPhotoDimensions: dims,
            usesHEVCCodec: usesHEVC,
            companionUsesHEIF: companionHEIF,
            fallbackNotice: "Ống kính hiện tại không hỗ trợ RAW DNG — đã tự động chụp HEIF chất lượng cao"
        )
    }

    /// Computes safe `AVCapturePhotoSettings.maxPhotoDimensions`:
    /// - Bayer RAW: ALWAYS strictly <= 12MP (`<= 13_000_000` px) to avoid `NSInvalidArgumentException` on 48MP non-Pro sensors.
    /// - ProRAW + `wantsHighResolution`: largest supported dimension up to `outputCap` (unlocks 48MP on 14 Pro -> 18 Pro Max!).
    /// - HEIF + `wantsHighResolution`: largest supported dimension up to `outputCap` (24MP / 48MP!).
    /// - Standard 12MP capture: largest <= 12MP (or smallest supported), clamped to `outputCap`.
    public static func selectMaxDimensions(
        supported: [RAWPixelDimensions],
        outputCap: RAWPixelDimensions,
        isDNG: Bool,
        isProRAW: Bool,
        wantsHighResolution: Bool
    ) -> RAWPixelDimensions {
        let validSorted = supported
            .filter { $0.isValid }
            .sorted { $0.pixelCount < $1.pixelCount }

        let chosen: RAWPixelDimensions
        if validSorted.isEmpty {
            chosen = outputCap.isValid ? outputCap : .fallback12MP
        } else if isDNG && !isProRAW {
            // Bayer RAW strict hardware ceiling (~12MP): NEVER allow 24MP/48MP!
            let bayerSafe = validSorted.filter { $0.pixelCount <= maxBayerRAWPixelCount }
            chosen = bayerSafe.last ?? validSorted.first!
        } else if wantsHighResolution {
            chosen = validSorted.last!
        } else {
            let standard12 = validSorted.filter { $0.pixelCount <= maxBayerRAWPixelCount }
            chosen = standard12.last ?? validSorted.first!
        }

        // Clamp strictly within `photoOutput.maxPhotoDimensions` (AVFoundation requirement)
        if outputCap.isValid && (chosen.width > outputCap.width || chosen.height > outputCap.height) {
            if isDNG && !isProRAW {
                let cappedBayer = validSorted.filter {
                    $0.pixelCount <= maxBayerRAWPixelCount &&
                    $0.width <= outputCap.width &&
                    $0.height <= outputCap.height
                }
                return cappedBayer.last ?? (outputCap.pixelCount <= maxBayerRAWPixelCount ? outputCap : .fallback12MP)
            }
            let capped = validSorted.filter { $0.width <= outputCap.width && $0.height <= outputCap.height }
            return capped.last ?? outputCap
        }
        return chosen
    }

    /// Inspects real container header bytes so Photos `.alternatePhoto` UTI always matches actual encoded bytes
    /// (prevents mislabeling HEIC companion bytes as `public.jpeg` or vice versa).
    public static func detectCompanionImageType(data: Data) -> CompanionImageTypeInfo {
        if data.count >= 12 {
            // ISO BMFF / HEIF box header: bytes [4..7] == "ftyp"
            let b4 = data[data.startIndex + 4]
            let b5 = data[data.startIndex + 5]
            let b6 = data[data.startIndex + 6]
            let b7 = data[data.startIndex + 7]
            if b4 == 0x66 && b5 == 0x74 && b6 == 0x79 && b7 == 0x70 { // "ftyp"
                return CompanionImageTypeInfo(utTypeIdentifier: "public.heic", fileExtension: "heic")
            }
        }
        if data.count >= 3 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF {
                return CompanionImageTypeInfo(utTypeIdentifier: "public.jpeg", fileExtension: "jpg")
            }
        }
        return CompanionImageTypeInfo(utTypeIdentifier: "public.heic", fileExtension: "heic")
    }
}
