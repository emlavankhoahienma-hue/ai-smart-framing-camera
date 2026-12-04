//
//  AIComposeV2Models.swift
//  AISmartFramingCamera
//
//  Isolated data models, dedicated configuration, focal-length math, C2 magnetic well,
//  and high-frequency overlay state for Align Studio's redesigned AI Compose 2.
//  Zero UIKit dependencies so both iOS Release builds and macOS CLI benchmark suites compile cleanly.
//

import Foundation
import CoreGraphics
import CoreVideo
#if canImport(Combine)
import Combine
#endif

/// Sendable transfer wrapper for forwarding a live `CVPixelBuffer` to background AI Compose 2 analysis.
public struct AIComposeV2PixelBufferBox: @unchecked Sendable {
    public let value: CVPixelBuffer
    public init(_ value: CVPixelBuffer) { self.value = value }
}

// MARK: - Dedicated AI Compose 2 Configuration (100% Independent from AI Compose 1)

public enum AIComposeV2EngineMode: String, CaseIterable, Identifiable, Sendable {
    case hybridAuto = "hybrid_auto"
    case localOnly = "local_only"
    case cloudPreferred = "cloud_preferred"

    public var id: String { rawValue }

    public var titleVietnamese: String {
        switch self {
        case .hybridAuto: return "Tự động (Cloud + Cục bộ)"
        case .localOnly: return "Chỉ AI cục bộ (Offline)"
        case .cloudPreferred: return "Ưu tiên Cloud Vision"
        }
    }

    public var shortLabel: String {
        switch self {
        case .hybridAuto: return "Tự động"
        case .localOnly: return "Cục bộ"
        case .cloudPreferred: return "Cloud"
        }
    }
}

public enum AIComposeV2FramingStyle: String, CaseIterable, Identifiable, Sendable {
    case editorial = "editorial"
    case portraitTele = "portrait_tele"
    case geometric = "geometric"

    public var id: String { rawValue }

    public var titleVietnamese: String {
        switch self {
        case .editorial: return "Cân bằng"
        case .portraitTele: return "Chân dung & Tele"
        case .geometric: return "Hình học sáng tạo"
        }
    }

    public var subtitleVietnamese: String {
        switch self {
        case .editorial: return "Tự cân bằng giữa toàn cảnh và tiêu cự nén nền theo bối cảnh thật"
        case .portraitTele: return "Ưu tiên nén nền 50–85mm, chừa hướng nhìn và tách gọn chủ thể"
        case .geometric: return "Ưu tiên xoắn ốc vàng, đường dẫn, khung lồng và đối xứng ấn tượng"
        }
    }
}

public struct AIComposeV2Config: Sendable, Equatable {
    public var engineMode: AIComposeV2EngineMode
    public var framingStyle: AIComposeV2FramingStyle
    public var autoOpticalZoom: Bool
    /// Empty string means inherit active provider model + automatic verified fallback chain.
    public var preferredCloudModelID: String

    public init(
        engineMode: AIComposeV2EngineMode = .hybridAuto,
        framingStyle: AIComposeV2FramingStyle = .editorial,
        autoOpticalZoom: Bool = false,
        preferredCloudModelID: String = ""
    ) {
        self.engineMode = engineMode
        self.framingStyle = framingStyle
        self.autoOpticalZoom = autoOpticalZoom
        self.preferredCloudModelID = preferredCloudModelID
    }

    public static let `default` = AIComposeV2Config()
}

// MARK: - Photographic Focal-Length Optics Helper (24mm iPhone Wide Equivalent)

public enum AIComposeV2FocalOptics {
    /// Clean optical focal-length stops (1.0x = 24mm main wide lens on iPhone).
    public static let standardStops: [CGFloat] = [1.0, 1.3, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]

    /// Maps optical zoom factor (`1.0x..5.0x`) to classic 35mm-equivalent focal length label.
    public static func focalLengthMM(for zoom: CGFloat) -> Int {
        let clamped = max(1.0, min(5.0, zoom))
        let rawMM = Double(clamped) * 24.0
        // Snap well-known photographic prime lenses cleanly
        if abs(clamped - 1.0) < 0.08 { return 24 }
        if abs(clamped - 1.2) < 0.08 { return 28 }
        if abs(clamped - 1.5) < 0.10 { return 35 }
        if abs(clamped - 2.0) < 0.12 { return 50 }
        if abs(clamped - 2.5) < 0.12 { return 60 }
        if abs(clamped - 3.0) < 0.14 { return 77 }
        if abs(clamped - 3.5) < 0.15 { return 85 }
        if abs(clamped - 4.0) < 0.16 { return 100 }
        if abs(clamped - 5.0) < 0.18 { return 120 }
        return Int((rawMM / 5.0).rounded() * 5.0)
    }

    /// Quantizes continuous zoom to a clean, intentional photographic step (`1.0x`, `1.2x`, `1.5x`, `2.0x`...).
    public static func cleanZoomStop(_ rawZoom: CGFloat, maxZoom: CGFloat = 5.0) -> CGFloat {
        let safeMax = max(1.0, min(5.0, maxZoom))
        let clamped = max(1.0, min(safeMax, rawZoom.isFinite ? rawZoom : 1.0))
        if clamped < 1.12 { return 1.0 }
        // Snap within 0.09x of classic prime stops so UI shows intentional 1.5x / 2.0x / 3.0x instead of 1.93x
        for stop in standardStops where stop <= safeMax + 0.01 {
            if abs(clamped - stop) <= 0.09 {
                return min(safeMax, stop)
            }
        }
        return min(safeMax, (clamped * 10.0).rounded() / 10.0)
    }

    public static func compactFocalChip(_ zoom: CGFloat) -> String {
        let z = cleanZoomStop(zoom)
        let mm = focalLengthMM(for: z)
        if abs(z - z.rounded()) < 0.05 {
            return "\(mm)mm · \(Int(z.rounded()))x"
        }
        return String(format: "%dmm · %.1fx", mm, Double(z))
    }

    public static func shortZoomTag(_ zoom: CGFloat) -> String {
        let z = cleanZoomStop(zoom)
        if abs(z - z.rounded()) < 0.05 {
            return "\(Int(z.rounded()))x"
        }
        return String(format: "%.1fx", Double(z))
    }
}

// MARK: - C2-Continuous Velocity-Aware Magnetic Target Well (Zero Step Discontinuity, Outward Pan Release)

public enum MagneticReticleWell {
    /// Only starts gently pulling once the indicator enters within 20pt of the target center.
    public static let outerWellRadius: CGFloat = 20.0
    public static let lockEnterRadius: CGFloat = 10.5
    public static let lockExitRadius: CGFloat = 13.0
    public static let basePullStrength: CGFloat = 0.62

    /// Pure C2-continuous quartic radial mapping on [0, outerWellRadius]:
    ///   g(u) = u * (1 - k * (1 - u)^3), u = r / R
    public static func mappedRadius(
        rawDistance: CGFloat,
        outwardSpeedPtsPerSec: CGFloat = 0.0
    ) -> CGFloat {
        guard rawDistance.isFinite, rawDistance > 0 else { return 0 }
        guard rawDistance < outerWellRadius else { return rawDistance }

        let releaseFactor: CGFloat = {
            guard outwardSpeedPtsPerSec > 35.0 else { return 1.0 }
            let t = min(1.0, max(0.0, (outwardSpeedPtsPerSec - 35.0) / 85.0))
            return 1.0 - t * t * (3.0 - 2.0 * t)
        }()

        let u = min(1.0, max(0.0, rawDistance / outerWellRadius))
        let oneMinusU = 1.0 - u
        let kEff = basePullStrength * releaseFactor
        let radialScale = 1.0 - kEff * oneMinusU * oneMinusU * oneMinusU
        return rawDistance * radialScale
    }

    /// Maps raw target screen point through the C2 magnetic well around `screenCenter`.
    public static func evaluatePoint(
        rawTarget: CGPoint,
        screenCenter: CGPoint,
        outwardSpeedPtsPerSec: CGFloat = 0.0
    ) -> CGPoint {
        let dx = rawTarget.x - screenCenter.x
        let dy = rawTarget.y - screenCenter.y
        let rawDist = hypot(dx, dy)
        guard rawDist > 1e-4, rawDist < outerWellRadius else { return rawTarget }
        let mappedR = mappedRadius(rawDistance: rawDist, outwardSpeedPtsPerSec: outwardSpeedPtsPerSec)
        let ratio = mappedR / rawDist
        return CGPoint(x: screenCenter.x + dx * ratio, y: screenCenter.y + dy * ratio)
    }

    /// Hysteretic lock evaluation preventing color/state flicker near lock threshold.
    public static func evaluateLocked(
        rawDistance: CGFloat,
        wasLocked: Bool,
        isAligned: Bool,
        isSnapped: Bool,
        isDocked: Bool,
        outwardSpeedPtsPerSec: CGFloat = 0.0
    ) -> Bool {
        guard !isDocked else { return false }
        if outwardSpeedPtsPerSec > 95.0 && rawDistance > 6.5 {
            return false
        }
        let radiusThreshold = wasLocked ? lockExitRadius : lockEnterRadius
        if rawDistance <= radiusThreshold {
            return true
        }
        return (isAligned || isSnapped) && rawDistance <= lockExitRadius + 3.0
    }
}

// MARK: - Edge Clipping Flags

public struct AIComposeV2EdgeClip: OptionSet, Sendable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left   = AIComposeV2EdgeClip(rawValue: 1 << 0)
    public static let right  = AIComposeV2EdgeClip(rawValue: 1 << 1)
    public static let top    = AIComposeV2EdgeClip(rawValue: 1 << 2)
    public static let bottom = AIComposeV2EdgeClip(rawValue: 1 << 3)

    /// Detects whether a normalized subject rect `[0, 1]` touches or is clipped by any frame border.
    public static func detect(for rect: CGRect, margin: CGFloat = 0.028) -> AIComposeV2EdgeClip {
        var flags: AIComposeV2EdgeClip = []
        if rect.minX <= margin && rect.width < 0.88 { flags.insert(.left) }
        if rect.maxX >= (1.0 - margin) && rect.width < 0.88 { flags.insert(.right) }
        if rect.minY <= margin && rect.height < 0.88 { flags.insert(.top) }
        if rect.maxY >= (1.0 - margin) && rect.height < 0.88 { flags.insert(.bottom) }
        return flags
    }
}

// MARK: - Subject Descriptor

public struct AIComposeV2Subject: Sendable, Equatable {
    /// Upright top-left normalized `[0, 1] x [0, 1]` bounding box.
    public let rect: CGRect
    /// Focal visual anchor inside the subject (dominant eye-line for portraits, optical center for objects).
    public let visualAnchor: CGPoint
    public let rawLabel: String
    public let displayNameVietnamese: String
    public let confidence: Double
    public let isUserLocked: Bool
    public let isPortrait: Bool
    public let isAnimal: Bool
    /// Estimated horizontal facing/gaze direction (`-1` = looking left, `+1` = looking right, `0` = neutral).
    public let gazeDirectionX: Double
    public let clippedEdges: AIComposeV2EdgeClip

    public var area: Double { Double(max(0, rect.width) * max(0, rect.height)) }
    public var aspectRatio: Double { Double(rect.width / max(0.001, rect.height)) }

    public init(
        rect: CGRect,
        visualAnchor: CGPoint? = nil,
        rawLabel: String,
        displayNameVietnamese: String,
        confidence: Double,
        isUserLocked: Bool = false,
        isPortrait: Bool = false,
        isAnimal: Bool = false,
        gazeDirectionX: Double = 0.0,
        clippedEdges: AIComposeV2EdgeClip? = nil
    ) {
        self.rect = rect
        let defaultAnchor = isPortrait
            ? CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.28)
            : CGPoint(x: rect.midX, y: rect.midY)
        self.visualAnchor = visualAnchor ?? defaultAnchor
        self.rawLabel = rawLabel
        self.displayNameVietnamese = displayNameVietnamese
        self.confidence = confidence
        self.isUserLocked = isUserLocked
        self.isPortrait = isPortrait
        self.isAnimal = isAnimal
        self.gazeDirectionX = gazeDirectionX
        self.clippedEdges = clippedEdges ?? AIComposeV2EdgeClip.detect(for: rect)
    }
}

// MARK: - Extracted Scene Geometry Signature

public struct AIComposeV2SceneSignature: Sendable, Equatable {
    public let horizonAngleDegrees: Double
    public let dominantHorizonY: Double?
    public let horizontalLineEnergy: Double
    public let verticalLineEnergy: Double
    public let diagonalBackslashEnergy: Double   // `\`
    public let diagonalSlashEnergy: Double       // `/`
    public let convergingPoint: CGPoint?
    public let convergingStrength: Double
    public let radialStrength: Double
    public let frameInFrameScore: Double
    public let sCurveScore: Double
    public let symmetryScore: Double
    public let depthSeparation: Double
    public let openSpaceLeft: Double
    public let openSpaceRight: Double
    public let openSpaceTop: Double
    public let openSpaceBottom: Double
    public let borderClutterScore: Double

    public static let neutral = AIComposeV2SceneSignature(
        horizonAngleDegrees: 0,
        dominantHorizonY: nil,
        horizontalLineEnergy: 0.25,
        verticalLineEnergy: 0.25,
        diagonalBackslashEnergy: 0.15,
        diagonalSlashEnergy: 0.15,
        convergingPoint: nil,
        convergingStrength: 0.0,
        radialStrength: 0.0,
        frameInFrameScore: 0.0,
        sCurveScore: 0.0,
        symmetryScore: 0.35,
        depthSeparation: 0.30,
        openSpaceLeft: 0.50,
        openSpaceRight: 0.50,
        openSpaceTop: 0.50,
        openSpaceBottom: 0.50,
        borderClutterScore: 0.25
    )
}

// MARK: - Composition Plan & Result

public struct AIComposeV2Plan: Sendable, Equatable, Identifiable {
    public let id: String
    public let guideline: CompositionGuideline
    public let orientation: CompositionGuidelineOrientation
    public let subject: AIComposeV2Subject
    /// Target normalized coordinate `[0, 1]` inside the final viewfinder where `subject.visualAnchor` should align.
    public let targetAnchor: CGPoint
    /// Ideal uniform-aspect crop viewport inside the original captured frame (`[0, 1] x [0, 1]`).
    public let idealCropRect: CGRect
    /// Recommended optical zoom strictly clamped to `1.0 ... 5.0`.
    public let recommendedZoom: CGFloat
    /// Short 2–3 word shot-intent pill label (e.g. "Bán thân 50mm", "Toàn cảnh 24mm", "Tele 77mm").
    public let styleTagVietnamese: String
    /// Calm editorial Vietnamese note explaining WHY this framing works (4–8 words, zero robotic pan spam).
    public let initialCoachingText: String
    public let gaicScore: Double
    public let sampScore: Double
    public let charmScore: Double
    public let geometryScore: Double
    public let compositeScore: Double
    public let sourceTag: String

    /// Convenience 35mm-equivalent focal length in millimeters (`24`, `35`, `50`, `77`, `120`...).
    public var focalLengthMM: Int {
        AIComposeV2FocalOptics.focalLengthMM(for: recommendedZoom)
    }

    public init(
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal,
        subject: AIComposeV2Subject,
        targetAnchor: CGPoint,
        idealCropRect: CGRect,
        recommendedZoom: CGFloat,
        styleTagVietnamese: String = "",
        initialCoachingText: String,
        gaicScore: Double,
        sampScore: Double,
        charmScore: Double,
        geometryScore: Double,
        compositeScore: Double,
        sourceTag: String = "on-device"
    ) {
        let cleanZoom = AIComposeV2FocalOptics.cleanZoomStop(recommendedZoom)
        self.id = "\(guideline.rawValue)_\(orientation.rawValue)_\(Int((cleanZoom * 10).rounded()))_\(sourceTag)"
        self.guideline = guideline
        self.orientation = orientation
        self.subject = subject
        self.targetAnchor = targetAnchor
        self.idealCropRect = idealCropRect
        self.recommendedZoom = cleanZoom
        if styleTagVietnamese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let mm = AIComposeV2FocalOptics.focalLengthMM(for: cleanZoom)
            self.styleTagVietnamese = "\(guideline.shortLabel) · \(mm)mm"
        } else {
            self.styleTagVietnamese = styleTagVietnamese
        }
        self.initialCoachingText = initialCoachingText
        self.gaicScore = gaicScore
        self.sampScore = sampScore
        self.charmScore = charmScore
        self.geometryScore = geometryScore
        self.compositeScore = compositeScore
        self.sourceTag = sourceTag
    }
}

public struct AIComposeV2Result: Sendable {
    public let primaryPlan: AIComposeV2Plan
    public let alternativePlans: [AIComposeV2Plan]
    public let sceneSignature: AIComposeV2SceneSignature
    public let analysisDurationMs: Double
    public let usedModels: [String]

    public var allPlans: [AIComposeV2Plan] {
        [primaryPlan] + alternativePlans
    }

    public var isCloudOriginated: Bool {
        primaryPlan.sourceTag.hasPrefix("cloud:")
    }
}

// MARK: - Live Optical Alignment Telemetry (Drives Split-Crosshair Rangefinder)

public struct AIComposeV2CoachingUpdate: Sendable, Equatable {
    public let instruction: String
    public let alignmentProgress: Double
    public let alignmentError: Double
    public let isAligned: Bool
    public let isReadyToCapture: Bool
    public let clippedEdges: AIComposeV2EdgeClip
    public let needsZoomAction: Bool
    public let recommendedZoom: CGFloat
    /// Live subject focal point in normalized `[0, 1]` viewfinder coordinates (drives Rangefinder diamond).
    public let liveSubjectAnchor: CGPoint
    /// Residual camera roll error in degrees (`abs > 4.2` triggers subtle horizon hint).
    public let rollDegrees: Double

    public init(
        instruction: String,
        alignmentProgress: Double,
        alignmentError: Double,
        isAligned: Bool,
        isReadyToCapture: Bool,
        clippedEdges: AIComposeV2EdgeClip,
        needsZoomAction: Bool,
        recommendedZoom: CGFloat,
        liveSubjectAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
        rollDegrees: Double = 0.0
    ) {
        self.instruction = instruction
        self.alignmentProgress = alignmentProgress
        self.alignmentError = alignmentError
        self.isAligned = isAligned
        self.isReadyToCapture = isReadyToCapture
        self.clippedEdges = clippedEdges
        self.needsZoomAction = needsZoomAction
        self.recommendedZoom = recommendedZoom
        self.liveSubjectAnchor = liveSubjectAnchor
        self.rollDegrees = rollDegrees
    }
}

public enum AIComposeV2SessionPhase: Equatable, Sendable {
    case idle
    case analyzing
    case guiding
    case ready
}

// MARK: - Isolated High-Frequency Overlay State (Zero CameraMainView Redraws)

#if canImport(Combine)
@MainActor
public final class AIComposeV2OverlayState: ObservableObject {
    @Published public private(set) var phase: AIComposeV2SessionPhase = .idle
    @Published public private(set) var plans: [AIComposeV2Plan] = []
    @Published public private(set) var activePlanIndex: Int = 0
    @Published public private(set) var trackedSubjectRect: CGRect? = nil
    @Published public private(set) var coaching: AIComposeV2CoachingUpdate? = nil
    @Published public private(set) var hasAppliedRecommendedZoom: Bool = false
    @Published public private(set) var isCloudResult: Bool = false

    public init() {}

    public var isActive: Bool { phase != .idle }

    public var activePlan: AIComposeV2Plan? {
        guard activePlanIndex >= 0, activePlanIndex < plans.count else { return plans.first }
        return plans[activePlanIndex]
    }

    public func beginAnalyzing() {
        self.phase = .analyzing
        self.plans = []
        self.activePlanIndex = 0
        self.trackedSubjectRect = nil
        self.coaching = nil
        self.hasAppliedRecommendedZoom = false
        self.isCloudResult = false
    }

    public func presentResult(_ result: AIComposeV2Result, initialZoom: CGFloat) {
        let all = result.allPlans
        self.plans = all
        self.activePlanIndex = 0
        self.isCloudResult = result.isCloudOriginated
        applyPlanState(result.primaryPlan, currentZoom: initialZoom)
    }

    public func selectPlan(at index: Int, currentZoom: CGFloat) {
        guard index >= 0, index < plans.count else { return }
        activePlanIndex = index
        applyPlanState(plans[index], currentZoom: currentZoom)
    }

    public func cycleAlternativePlan(currentZoom: CGFloat) {
        guard plans.count > 1 else { return }
        selectPlan(at: (activePlanIndex + 1) % plans.count, currentZoom: currentZoom)
    }

    private func applyPlanState(_ plan: AIComposeV2Plan, currentZoom: CGFloat) {
        self.trackedSubjectRect = plan.subject.rect
        self.hasAppliedRecommendedZoom = abs(plan.recommendedZoom - currentZoom) < 0.18
        let isPreviewingCrop = !self.hasAppliedRecommendedZoom && plan.idealCropRect.width < 0.93 && plan.idealCropRect.height < 0.93
        let anchorInFrame: CGPoint = isPreviewingCrop
            ? CGPoint(
                x: (plan.subject.visualAnchor.x - plan.idealCropRect.minX) / max(0.01, plan.idealCropRect.width),
                y: (plan.subject.visualAnchor.y - plan.idealCropRect.minY) / max(0.01, plan.idealCropRect.height)
            )
            : plan.subject.visualAnchor
        let anchorDist = Double(hypot(plan.targetAnchor.x - anchorInFrame.x, plan.targetAnchor.y - anchorInFrame.y))
        let alreadyAligned = anchorDist <= 0.068 && plan.subject.clippedEdges.isEmpty
        self.coaching = AIComposeV2CoachingUpdate(
            instruction: plan.initialCoachingText,
            alignmentProgress: alreadyAligned ? 0.96 : max(0.15, min(0.90, 1.0 - anchorDist / 0.34)),
            alignmentError: anchorDist,
            isAligned: alreadyAligned,
            isReadyToCapture: false,
            clippedEdges: plan.subject.clippedEdges,
            needsZoomAction: !self.hasAppliedRecommendedZoom,
            recommendedZoom: plan.recommendedZoom,
            liveSubjectAnchor: plan.subject.visualAnchor,
            rollDegrees: 0
        )
        self.phase = .guiding
    }

    public func markZoomApplied() {
        hasAppliedRecommendedZoom = true
    }

    public func updateLiveTracking(rect: CGRect, update: AIComposeV2CoachingUpdate) {
        guard phase == .guiding || phase == .ready else { return }
        let smoothed = MainSubjectTrackerMath.smoothRect(current: trackedSubjectRect, target: rect)
        if smoothed != trackedSubjectRect {
            trackedSubjectRect = smoothed
        }
        if coaching != update {
            coaching = update
        }
        let nextPhase: AIComposeV2SessionPhase = update.isReadyToCapture ? .ready : .guiding
        if phase != nextPhase {
            phase = nextPhase
        }
    }

    public func reset() {
        guard phase != .idle || !plans.isEmpty || trackedSubjectRect != nil else { return }
        phase = .idle
        plans = []
        activePlanIndex = 0
        trackedSubjectRect = nil
        coaching = nil
        hasAppliedRecommendedZoom = false
        isCloudResult = false
    }
}
#endif
