//
//  AIComposeV2Models.swift
//  AISmartFramingCamera
//
//  Isolated data models & high-frequency overlay state for AI Compose 2 (Beta).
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

// MARK: - C2-Continuous Velocity-Aware Magnetic Target Well (Zero Step Discontinuity, Outward Pan Release)

public enum MagneticReticleWell {
    /// Only starts gently pulling once the dot enters within 20pt of the ring center.
    public static let outerWellRadius: CGFloat = 20.0
    public static let lockEnterRadius: CGFloat = 10.5
    public static let lockExitRadius: CGFloat = 13.0
    public static let basePullStrength: CGFloat = 0.62

    /// Pure C2-continuous quartic radial mapping on [0, outerWellRadius]:
    ///   g(u) = u * (1 - k * (1 - u)^3), u = r / R
    /// Guaranteed properties:
    ///   - Zero jump discontinuity everywhere (g(0)=0, g(1)=1)
    ///   - Exact C2 boundary seam at r == outerWellRadius (g'(1)=1, g''(1)=0)
    ///   - Gentle tremor damping in center (g'(0)=0.38x) and low peak slope (1.155x at u=0.5)
    ///   - Automatic smooth release (`outwardSpeedPtsPerSec > 35`) so deliberate pan away never tugs back.
    public static func mappedRadius(
        rawDistance: CGFloat,
        outwardSpeedPtsPerSec: CGFloat = 0.0
    ) -> CGFloat {
        guard rawDistance.isFinite, rawDistance > 0 else { return 0 }
        guard rawDistance < outerWellRadius else { return rawDistance }

        // Smoothly release magnetic attraction when user intentionally pans outward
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
        // Fast deliberate escape immediately unlocks so the user never feels stuck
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
        // Only flag edge clipping if the object does not span the entire axis (e.g. full-width ground/horizon)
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
    /// Focal visual anchor inside the subject (upper eye-line for portraits, center of mass for objects).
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
    /// Dominant strong horizontal band in `[0.15, 0.85]` if detected.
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
    /// Target normalized coordinate `[0, 1]` where `subject.visualAnchor` should align.
    public let targetAnchor: CGPoint
    /// Ideal crop viewport in the original source image (`[0, 1] x [0, 1]`).
    public let idealCropRect: CGRect
    /// Recommended optical zoom strictly clamped to `1.0 ... 5.0`.
    public let recommendedZoom: CGFloat
    public let initialCoachingText: String
    public let gaicScore: Double
    public let sampScore: Double
    public let charmScore: Double
    public let geometryScore: Double
    public let compositeScore: Double
    public let sourceTag: String

    public init(
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal,
        subject: AIComposeV2Subject,
        targetAnchor: CGPoint,
        idealCropRect: CGRect,
        recommendedZoom: CGFloat,
        initialCoachingText: String,
        gaicScore: Double,
        sampScore: Double,
        charmScore: Double,
        geometryScore: Double,
        compositeScore: Double,
        sourceTag: String = "on-device"
    ) {
        self.id = "\(guideline.rawValue)_\(orientation.rawValue)_\(Int((recommendedZoom * 10).rounded()))"
        self.guideline = guideline
        self.orientation = orientation
        self.subject = subject
        self.targetAnchor = targetAnchor
        self.idealCropRect = idealCropRect
        self.recommendedZoom = max(1.0, min(5.0, recommendedZoom))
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
}

// MARK: - Live Coaching State

public struct AIComposeV2CoachingUpdate: Sendable, Equatable {
    public let instruction: String
    public let alignmentProgress: Double
    public let alignmentError: Double
    public let isAligned: Bool
    public let isReadyToCapture: Bool
    public let clippedEdges: AIComposeV2EdgeClip
    public let needsZoomAction: Bool
    public let recommendedZoom: CGFloat

    public init(
        instruction: String,
        alignmentProgress: Double,
        alignmentError: Double,
        isAligned: Bool,
        isReadyToCapture: Bool,
        clippedEdges: AIComposeV2EdgeClip,
        needsZoomAction: Bool,
        recommendedZoom: CGFloat
    ) {
        self.instruction = instruction
        self.alignmentProgress = alignmentProgress
        self.alignmentError = alignmentError
        self.isAligned = isAligned
        self.isReadyToCapture = isReadyToCapture
        self.clippedEdges = clippedEdges
        self.needsZoomAction = needsZoomAction
        self.recommendedZoom = recommendedZoom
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
    }

    public func presentResult(_ result: AIComposeV2Result, initialZoom: CGFloat) {
        let all = result.allPlans
        self.plans = all
        self.activePlanIndex = 0
        self.trackedSubjectRect = result.primaryPlan.subject.rect
        self.hasAppliedRecommendedZoom = abs(result.primaryPlan.recommendedZoom - initialZoom) < 0.22
        self.coaching = AIComposeV2CoachingUpdate(
            instruction: result.primaryPlan.initialCoachingText,
            alignmentProgress: 0.2,
            alignmentError: 0.25,
            isAligned: false,
            isReadyToCapture: false,
            clippedEdges: result.primaryPlan.subject.clippedEdges,
            needsZoomAction: !self.hasAppliedRecommendedZoom,
            recommendedZoom: result.primaryPlan.recommendedZoom
        )
        self.phase = .guiding
    }

    public func cycleAlternativePlan(currentZoom: CGFloat) {
        guard plans.count > 1 else { return }
        activePlanIndex = (activePlanIndex + 1) % plans.count
        if let plan = activePlan {
            hasAppliedRecommendedZoom = abs(plan.recommendedZoom - currentZoom) < 0.22
            coaching = AIComposeV2CoachingUpdate(
                instruction: plan.initialCoachingText,
                alignmentProgress: 0.2,
                alignmentError: 0.25,
                isAligned: false,
                isReadyToCapture: false,
                clippedEdges: plan.subject.clippedEdges,
                needsZoomAction: !hasAppliedRecommendedZoom,
                recommendedZoom: plan.recommendedZoom
            )
            phase = .guiding
        }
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
    }
}
#endif
