import Foundation

/// Explicit, composable reasons why the camera viewfinder is currently obscured or paused.
/// Every overlay or system lifecycle source owns its own bit so nested sheets/covers and
/// Control Center / App Switcher peeks can never overwrite or race each other.
public struct CameraFreezeReason: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    // MARK: System Lifecycle
    public static let appBackground        = CameraFreezeReason(rawValue: 1 << 0)
    public static let sceneInactive        = CameraFreezeReason(rawValue: 1 << 1)
    public static let permissionGate       = CameraFreezeReason(rawValue: 1 << 2)

    // MARK: Full-Screen Opaque Covers (escalate SoftFreeze -> DeepFreeze after debounce)
    public static let gallery              = CameraFreezeReason(rawValue: 1 << 3)
    public static let photoDetail          = CameraFreezeReason(rawValue: 1 << 4)
    public static let videoPreview         = CameraFreezeReason(rawValue: 1 << 5)
    public static let photoboothEditor     = CameraFreezeReason(rawValue: 1 << 6)
    public static let settings             = CameraFreezeReason(rawValue: 1 << 7)
    public static let crashDiagnostics     = CameraFreezeReason(rawValue: 1 << 8)
    public static let gyroCalibration      = CameraFreezeReason(rawValue: 1 << 9)

    // MARK: Partial / Quick Sheets (stay in SoftFreeze for instant 0ms resume)
    public static let qrDetail             = CameraFreezeReason(rawValue: 1 << 10)
    public static let qrMultiList          = CameraFreezeReason(rawValue: 1 << 11)
    public static let compositionPreview   = CameraFreezeReason(rawValue: 1 << 12)
    public static let compositionRule      = CameraFreezeReason(rawValue: 1 << 13)
    public static let masterWatermarkConfig = CameraFreezeReason(rawValue: 1 << 14)

    public static let immediateDeepReasons: CameraFreezeReason = [
        .appBackground,
        .permissionGate
    ]

    public static let fullScreenCoverReasons: CameraFreezeReason = [
        .gallery,
        .photoDetail,
        .videoPreview,
        .photoboothEditor,
        .settings,
        .crashDiagnostics,
        .gyroCalibration
    ]

    public static let partialSheetReasons: CameraFreezeReason = [
        .qrDetail,
        .qrMultiList,
        .compositionPreview,
        .compositionRule,
        .masterWatermarkConfig
    ]

    public static let photoEditorReasons: CameraFreezeReason = [
        .gallery,
        .photoDetail
    ]

    public static let photoboothEditorReasons: CameraFreezeReason = [
        .photoboothEditor
    ]

    public var debugSummary: String {
        if isEmpty { return "none" }
        var tags: [String] = []
        if contains(.appBackground) { tags.append("bg") }
        if contains(.sceneInactive) { tags.append("inactive") }
        if contains(.permissionGate) { tags.append("perm") }
        if contains(.gallery) { tags.append("gallery") }
        if contains(.photoDetail) { tags.append("photo") }
        if contains(.videoPreview) { tags.append("video") }
        if contains(.photoboothEditor) { tags.append("booth") }
        if contains(.settings) { tags.append("settings") }
        if contains(.crashDiagnostics) { tags.append("diag") }
        if contains(.gyroCalibration) { tags.append("gyro") }
        if contains(.qrDetail) { tags.append("qr") }
        if contains(.qrMultiList) { tags.append("qrList") }
        if contains(.compositionPreview) { tags.append("compPrev") }
        if contains(.compositionRule) { tags.append("compRule") }
        if contains(.masterWatermarkConfig) { tags.append("watermark") }
        return tags.joined(separator: ",")
    }
}

/// 3-tier camera freeze state:
/// - `active`: Live viewfinder, full hardware capture & analyzers.
/// - `softFreeze`: 0ms CPU/GPU/telemetry pause (MTKView, Vision/YOLO/QR/Histogram, ProPhoto, 29Hz main-thread stats);
///   AVCaptureSession remains warm for instant 0ms resume on quick Control Center peeks or partial sheets.
/// - `deepFreeze`: Full hardware stop (AVCaptureSession / MultiCam stopped, 200Hz CoreMotion suspended,
///   mic/audio route released, camera-side caches & CoreML models flushed).
public enum CameraFreezeTier: Int, Equatable, Comparable, Sendable {
    case active = 0
    case softFreeze = 1
    case deepFreeze = 2

    public static func < (lhs: CameraFreezeTier, rhs: CameraFreezeTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .active: return "active"
        case .softFreeze: return "softFreeze"
        case .deepFreeze: return "deepFreeze"
        }
    }
}

/// Critical hardware camera work that must not be torn down mid-flight by transient `.sceneInactive`
/// (e.g. Control Center / Notification Center pull-down while recording 4K60 video or capturing a photo).
public struct CameraFreezeActiveWork: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let recordingVideo = CameraFreezeActiveWork(rawValue: 1 << 0)
    public static let capturingPhoto = CameraFreezeActiveWork(rawValue: 1 << 1)
}

/// Context-aware memory flush scope so opening Photo/Photobooth Editor never evicts
/// the very darkroom/sticker caches that the editor is about to use.
public enum CameraFreezeCacheFlushScope: Equatable, Sendable {
    case none
    case cameraOnly
    case cameraAndPhotoEditor
    case allIncludingEditors
}

/// Deterministic output describing every side-effect the ViewModel/CameraService should perform
/// for a state update. Pure value type for 100% reproducible unit testing.
public struct CameraFreezeDecision: Equatable, Sendable {
    public let previousTier: CameraFreezeTier
    public let currentTier: CameraFreezeTier
    public let epoch: UInt64
    public let activeReasons: CameraFreezeReason
    public let activeWork: CameraFreezeActiveWork
    public let isHardwareSessionSuspended: Bool
    public let shouldSuspendHardwareSession: Bool
    public let shouldResumeHardwareSession: Bool
    public let mustStopRecording: Bool
    public let shouldCancelAISession: Bool
    public let shouldSuspendMotionAndTracking: Bool
    public let keepHorizonGyroRunning: Bool
    public let shouldSuppressCameraTelemetry: Bool
    public let shouldPauseMetalAndAnalyzers: Bool
    public let shouldShowFrozenVeil: Bool
    public let cacheFlushScope: CameraFreezeCacheFlushScope
    public let nextEscalationDelay: TimeInterval?

    public var tierChanged: Bool { previousTier != currentTier }
}

/// Deterministic, lock-free state machine (owned by `@MainActor` in production, exercised directly
/// with synthetic timestamps in `tests/CameraFreezeLifecycleRegression.swift`).
public struct CameraFreezeStateMachine: Sendable {
    public let fullScreenEscalationDelay: TimeInterval
    public let inactiveEscalationDelay: TimeInterval

    public private(set) var reasons: CameraFreezeReason = []
    public private(set) var activeWork: CameraFreezeActiveWork = []
    public private(set) var currentTier: CameraFreezeTier = .active
    public private(set) var epoch: UInt64 = 0
    public private(set) var isHardwareSessionSuspended: Bool = false

    private var fullScreenEnteredAt: TimeInterval? = nil
    private var inactiveEnteredAt: TimeInterval? = nil
    private var didFlushEditorsForBackground: Bool = false

    public init(
        fullScreenEscalationDelay: TimeInterval = 0.30,
        inactiveEscalationDelay: TimeInterval = 2.20
    ) {
        self.fullScreenEscalationDelay = max(0.0, fullScreenEscalationDelay)
        self.inactiveEscalationDelay = max(0.0, inactiveEscalationDelay)
    }

    @discardableResult
    public mutating func setReason(
        _ reason: CameraFreezeReason,
        active: Bool,
        now: TimeInterval
    ) -> CameraFreezeDecision {
        if active {
            reasons.insert(reason)
        } else {
            reasons.remove(reason)
        }
        return evaluate(now: now)
    }

    @discardableResult
    public mutating func setReasons(
        _ newReasons: CameraFreezeReason,
        now: TimeInterval
    ) -> CameraFreezeDecision {
        reasons = newReasons
        return evaluate(now: now)
    }

    @discardableResult
    public mutating func setActiveWork(
        _ newWork: CameraFreezeActiveWork,
        now: TimeInterval
    ) -> CameraFreezeDecision {
        activeWork = newWork
        return evaluate(now: now)
    }

    @discardableResult
    public mutating func handleEscalationTimerFired(now: TimeInterval) -> CameraFreezeDecision {
        evaluate(now: now)
    }

    /// Reconciles active reasons, active work guards, and elapsed grace periods into an exact tier decision.
    @discardableResult
    public mutating func evaluate(now: TimeInterval) -> CameraFreezeDecision {
        let safeNow = now.isFinite ? now : 0.0
        let prevTier = currentTier
        let wasSuspended = isHardwareSessionSuspended

        let hasBackground = reasons.contains(.appBackground)
        let hasPermissionGate = reasons.contains(.permissionGate)
        let hasFullScreenCover = !reasons.intersection(.fullScreenCoverReasons).isEmpty
        let hasInactive = reasons.contains(.sceneInactive)
        let hasPartialSheet = !reasons.intersection(.partialSheetReasons).isEmpty

        let isRecording = activeWork.contains(.recordingVideo)
        let isCapturing = activeWork.contains(.capturingPhoto)

        // Track grace window origins without resetting when sibling full-screen covers swap
        // (e.g., Gallery -> PhotoDetail -> Gallery keeps original fullScreenEnteredAt intact!).
        if hasFullScreenCover {
            if fullScreenEnteredAt == nil { fullScreenEnteredAt = safeNow }
        } else {
            fullScreenEnteredAt = nil
        }

        if hasInactive {
            if inactiveEnteredAt == nil { inactiveEnteredAt = safeNow }
        } else {
            inactiveEnteredAt = nil
        }

        // Background MUST stop recording safely because iOS itself revokes camera hardware.
        // Full-screen cover opened programmatically during recording also finalizes recording cleanly.
        // Crucially, `.sceneInactive` (Control Center / Notification Center pull-down) NEVER stops recording!
        let mustStopRecording = isRecording && (hasBackground || hasFullScreenCover)

        // Determine desired tier and next escalation deadline
        var desiredTier: CameraFreezeTier = .active
        var nextDelay: TimeInterval? = nil

        if hasBackground || hasPermissionGate {
            desiredTier = .deepFreeze
        } else if hasFullScreenCover {
            if isCapturing {
                // Never abort an in-flight photo/UltraSharp capture mid-shutter; hold SoftFreeze until capture completes.
                desiredTier = .softFreeze
                nextDelay = nil
            } else if wasSuspended {
                // Already in DeepFreeze (e.g. swapping Gallery <-> PhotoDetail): stay DeepFreeze with zero bounce.
                desiredTier = .deepFreeze
            } else {
                let elapsed = max(0.0, safeNow - (fullScreenEnteredAt ?? safeNow))
                if elapsed + 1e-4 >= fullScreenEscalationDelay {
                    desiredTier = .deepFreeze
                } else {
                    desiredTier = .softFreeze
                    nextDelay = max(0.01, fullScreenEscalationDelay - elapsed)
                }
            }
        } else if hasInactive {
            if isRecording || isCapturing {
                // Control Center / Notification Center pulled down during active recording or photo capture:
                // Stay in SoftFreeze (suppress non-essential UI telemetry only), NEVER escalate to DeepFreeze!
                desiredTier = .softFreeze
                nextDelay = nil
            } else if wasSuspended {
                // Already DeepFrozen (e.g., returning from background into lockscreen/inactive peek):
                // Keep hardware stopped until scene genuinely becomes `.active`!
                desiredTier = .deepFreeze
            } else {
                let elapsed = max(0.0, safeNow - (inactiveEnteredAt ?? safeNow))
                if elapsed + 1e-4 >= inactiveEscalationDelay {
                    desiredTier = .deepFreeze
                } else {
                    desiredTier = .softFreeze
                    nextDelay = max(0.01, inactiveEscalationDelay - elapsed)
                }
            }
        } else if hasPartialSheet {
            // Quick partial sheets: keep Tier 1 SoftFreeze (or stay suspended if already DeepFrozen until dismissed).
            desiredTier = wasSuspended ? .deepFreeze : .softFreeze
        } else {
            desiredTier = .active
        }

        // Hardware session lifecycle invariant:
        // - Suspends ONLY when entering `.deepFreeze`.
        // - Resumes ONLY when returning to `.active` (never cold-starts hardware while still obscured/inactive!).
        let shouldSuspendHardware: Bool
        let shouldResumeHardware: Bool
        if desiredTier == .deepFreeze {
            shouldSuspendHardware = !wasSuspended
            shouldResumeHardware = false
            isHardwareSessionSuspended = true
        } else if desiredTier == .active {
            shouldSuspendHardware = false
            shouldResumeHardware = wasSuspended
            isHardwareSessionSuspended = false
        } else {
            // `.softFreeze`: keep current hardware running state untouched
            shouldSuspendHardware = false
            shouldResumeHardware = false
        }

        if desiredTier != prevTier || shouldSuspendHardware || shouldResumeHardware {
            epoch &+= 1
        }
        currentTier = desiredTier

        // Keep Horizon Lock gyro running if Control Center is pulled down mid-recording
        let keepHorizonGyro = isRecording && !hasBackground && !hasFullScreenCover

        // Cancel AI session when entering DeepFreeze or opening an opaque full-screen cover;
        // preserve AI target across brief (<2.2s) Control Center peeks!
        let shouldCancelAI = (desiredTier == .deepFreeze) || hasFullScreenCover

        // Suspend 200Hz CoreMotion & SpatialTracking whenever entering DeepFreeze
        // (and pause non-recording horizon leveler in SoftFreeze)
        let shouldSuspendMotion = (desiredTier == .deepFreeze)

        // Context-aware cache flush scope on entering DeepFreeze (or transitioning into `.appBackground` once)
        if !hasBackground {
            didFlushEditorsForBackground = false
        }
        let flushScope: CameraFreezeCacheFlushScope
        if hasBackground && !didFlushEditorsForBackground {
            didFlushEditorsForBackground = true
            flushScope = .allIncludingEditors
        } else if shouldSuspendHardware {
            if !reasons.intersection(.photoEditorReasons).isEmpty || !reasons.intersection(.photoboothEditorReasons).isEmpty {
                flushScope = .cameraOnly
            } else {
                flushScope = .cameraAndPhotoEditor
            }
        } else {
            flushScope = .none
        }

        // During active video recording in `.sceneInactive`, keep camera preview/video capture alive
        // without flashing a frozen veil over an active recording notification peek.
        let isRecordingDuringInactive = isRecording && desiredTier == .softFreeze && hasInactive && !hasFullScreenCover
        let showVeil = (desiredTier != .active) && !isRecordingDuringInactive

        return CameraFreezeDecision(
            previousTier: prevTier,
            currentTier: desiredTier,
            epoch: epoch,
            activeReasons: reasons,
            activeWork: activeWork,
            isHardwareSessionSuspended: isHardwareSessionSuspended,
            shouldSuspendHardwareSession: shouldSuspendHardware,
            shouldResumeHardwareSession: shouldResumeHardware,
            mustStopRecording: mustStopRecording,
            shouldCancelAISession: shouldCancelAI,
            shouldSuspendMotionAndTracking: shouldSuspendMotion,
            keepHorizonGyroRunning: keepHorizonGyro,
            shouldSuppressCameraTelemetry: desiredTier != .active,
            shouldPauseMetalAndAnalyzers: desiredTier != .active,
            shouldShowFrozenVeil: showVeil,
            cacheFlushScope: flushScope,
            nextEscalationDelay: nextDelay
        )
    }
}
