//
//  AIComposeV2Models.swift
//  AISmartFramingCamera
//
//  Isolated data models, dedicated configuration, photographic genre taxonomy, CIE Lab lighting profile,
//  focal-length optics math, C2 magnetic well, 3D world-locked alignment telemetry, live 0..100 score
//  breakdown, and high-frequency overlay state for Align Studio's Next-Gen AI Compose 2.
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
    /// Displays the subtle live 0–100 Composition Score ring inside the bottom Director Dock.
    public var showLiveScoreMeter: Bool

    public init(
        engineMode: AIComposeV2EngineMode = .hybridAuto,
        framingStyle: AIComposeV2FramingStyle = .editorial,
        autoOpticalZoom: Bool = false,
        preferredCloudModelID: String = "",
        showLiveScoreMeter: Bool = true
    ) {
        self.engineMode = engineMode
        self.framingStyle = framingStyle
        self.autoOpticalZoom = autoOpticalZoom
        self.preferredCloudModelID = preferredCloudModelID
        self.showLiveScoreMeter = showLiveScoreMeter
    }

    public static let `default` = AIComposeV2Config()
}

// MARK: - 12 Photographic Genres, Shot Roles & CIE Lab Lighting Profile

public enum AIComposeV2Genre: String, CaseIterable, Sendable, Equatable {
    case portraitCloseup = "portrait_closeup"
    case portraitFullBody = "portrait_full_body"
    case groupPortrait = "group_portrait"
    case petAnimal = "pet_animal"
    case foodCulinary = "food_culinary"
    case architectureGeometry = "architecture_geometry"
    case streetPerspective = "street_perspective"
    case landscapeHorizon = "landscape_horizon"
    case productObject = "product_object"
    case minimalistCenter = "minimalist_center"
    case framedPortal = "framed_portal"
    case generalScene = "general_scene"

    public var titleVietnamese: String {
        switch self {
        case .portraitCloseup: return "Chân dung cận"
        case .portraitFullBody: return "Chân dung toàn thân"
        case .groupPortrait: return "Chụp nhóm"
        case .petAnimal: return "Thú cưng"
        case .foodCulinary: return "Ẩm thực"
        case .architectureGeometry: return "Kiến trúc"
        case .streetPerspective: return "Đường phố"
        case .landscapeHorizon: return "Phong cảnh"
        case .productObject: return "Sản phẩm"
        case .minimalistCenter: return "Tối giản"
        case .framedPortal: return "Khung lồng"
        case .generalScene: return "Đời thường"
        }
    }

    public var promptEnglishName: String {
        switch self {
        case .portraitCloseup: return "Close-up / Half-body Portrait"
        case .portraitFullBody: return "Environmental / Full-body Portrait"
        case .groupPortrait: return "Group Portrait (2+ people)"
        case .petAnimal: return "Pet / Animal Photography"
        case .foodCulinary: return "Food & Beverage Culinary"
        case .architectureGeometry: return "Architecture & Geometric Lines"
        case .streetPerspective: return "Street Leading-Lines & Perspective"
        case .landscapeHorizon: return "Landscape & Horizon"
        case .productObject: return "Product / Still-Life Object"
        case .minimalistCenter: return "Minimalist Isolated Subject"
        case .framedPortal: return "Natural Frame-in-Frame Portal"
        case .generalScene: return "Everyday Editorial Scene"
        }
    }

    public var isPortraitFamily: Bool {
        self == .portraitCloseup || self == .portraitFullBody || self == .groupPortrait
    }

    public var isHorizonSensitive: Bool {
        self == .landscapeHorizon || self == .architectureGeometry || self == .streetPerspective
    }
}

public enum AIComposeV2ShotRole: String, Sendable, Equatable {
    case editorialPrimary = "editorial_primary"
    case focalCounterpart = "focal_counterpart"
    case creativeGeometry = "creative_geometry"
}

public enum AIComposeV2LightingCharacter: String, Sendable, Equatable {
    case balanced = "balanced"
    case sideLitLeft = "side_lit_left"
    case sideLitRight = "side_lit_right"
    case topLit = "top_lit"
    case backLit = "back_lit"
    case lowKey = "low_key"
    case highKey = "high_key"

    public var promptDescription: String {
        switch self {
        case .balanced: return "Balanced ambient light"
        case .sideLitLeft: return "Directional side light from left"
        case .sideLitRight: return "Directional side light from right"
        case .topLit: return "Overhead directional light"
        case .backLit: return "High-contrast backlit / bright background"
        case .lowKey: return "Moody low-key lighting"
        case .highKey: return "Bright airy high-key lighting"
        }
    }
}

public struct AIComposeV2LightingProfile: Sendable, Equatable {
    public let character: AIComposeV2LightingCharacter
    public let meanLuminance: Double
    public let dynamicRangeContrast: Double
    public let colorVibrance: Double
    public let warmCoolBalance: Double       // -1 cool .. +1 warm
    public let lightDirectionX: Double       // -1 left .. +1 right
    public let lightDirectionY: Double       // -1 top .. +1 bottom
    public let dramaticScore: Double
    public let figureGroundDeltaE: Double
    public let highlightClipRatio: Double
    public let shadowCrushRatio: Double

    public init(
        character: AIComposeV2LightingCharacter = .balanced,
        meanLuminance: Double = 0.50,
        dynamicRangeContrast: Double = 0.45,
        colorVibrance: Double = 0.40,
        warmCoolBalance: Double = 0.0,
        lightDirectionX: Double = 0.0,
        lightDirectionY: Double = -0.2,
        dramaticScore: Double = 0.20,
        figureGroundDeltaE: Double = 0.35,
        highlightClipRatio: Double = 0.01,
        shadowCrushRatio: Double = 0.02
    ) {
        self.character = character
        self.meanLuminance = meanLuminance
        self.dynamicRangeContrast = dynamicRangeContrast
        self.colorVibrance = colorVibrance
        self.warmCoolBalance = warmCoolBalance
        self.lightDirectionX = lightDirectionX
        self.lightDirectionY = lightDirectionY
        self.dramaticScore = dramaticScore
        self.figureGroundDeltaE = figureGroundDeltaE
        self.highlightClipRatio = highlightClipRatio
        self.shadowCrushRatio = shadowCrushRatio
    }

    public static let neutral = AIComposeV2LightingProfile()

    public static func classify(from analysis: NCV2SceneAnalysisC) -> AIComposeV2LightingProfile {
        let luma = Double(analysis.meanLuminance)
        let dramatic = Double(analysis.lightingDramaticScore)
        let lx = Double(analysis.lightDirectionX)
        let ly = Double(analysis.lightDirectionY)
        let hiClip = Double(analysis.highlightClipRatio)
        let shCrush = Double(analysis.shadowCrushRatio)

        let char: AIComposeV2LightingCharacter
        if hiClip > 0.14 && luma > 0.52 && shCrush > 0.05 {
            char = .backLit
        } else if luma < 0.28 && shCrush > 0.16 {
            char = .lowKey
        } else if luma > 0.74 && shCrush < 0.03 {
            char = .highKey
        } else if dramatic > 0.32 && abs(lx) > 0.28 {
            char = lx < 0 ? .sideLitLeft : .sideLitRight
        } else if dramatic > 0.30 && ly < -0.32 {
            char = .topLit
        } else {
            char = .balanced
        }

        return AIComposeV2LightingProfile(
            character: char,
            meanLuminance: luma,
            dynamicRangeContrast: Double(analysis.dynamicRangeContrast),
            colorVibrance: Double(analysis.colorVibrance),
            warmCoolBalance: Double(analysis.warmCoolBalance),
            lightDirectionX: lx,
            lightDirectionY: ly,
            dramaticScore: dramatic,
            figureGroundDeltaE: Double(analysis.figureGroundDeltaE),
            highlightClipRatio: hiClip,
            shadowCrushRatio: shCrush
        )
    }
}

// MARK: - Live Alignment Phase & 0..100 Composition Score Breakdown

public enum AIComposeV2AlignmentPhase: Int, Sendable, Equatable {
    case idle = 0
    case offscreen = 1
    case approaching = 2
    case fineTuning = 3
    case locked = 4
    case ready = 5

    public init(nativePhase: Int32) {
        self = AIComposeV2AlignmentPhase(rawValue: Int(nativePhase)) ?? .idle
    }

    public var isSettled: Bool {
        self == .locked || self == .ready
    }
}

public struct AIComposeV2ScoreBreakdown: Sendable, Equatable {
    public let alignmentScore: Int      // 0..100
    public let horizonScore: Int        // 0..100
    public let borderCleanScore: Int    // 0..100
    public let framingScore: Int        // 0..100
    public let exposureScore: Int       // 0..100
    public let totalScore: Int          // 0..100

    public init(
        alignmentScore: Int = 70,
        horizonScore: Int = 92,
        borderCleanScore: Int = 75,
        framingScore: Int = 78,
        exposureScore: Int = 82,
        totalScore: Int? = nil
    ) {
        let a = max(0, min(100, alignmentScore))
        let h = max(0, min(100, horizonScore))
        let b = max(0, min(100, borderCleanScore))
        let f = max(0, min(100, framingScore))
        let e = max(0, min(100, exposureScore))
        self.alignmentScore = a
        self.horizonScore = h
        self.borderCleanScore = b
        self.framingScore = f
        self.exposureScore = e
        if let explicit = totalScore {
            self.totalScore = max(0, min(100, explicit))
        } else {
            let weighted = Double(a) * 0.44 + Double(f) * 0.22 + Double(b) * 0.14 + Double(h) * 0.12 + Double(e) * 0.08
            self.totalScore = max(0, min(100, Int(weighted.rounded())))
        }
    }

    public static let neutral = AIComposeV2ScoreBreakdown(
        alignmentScore: 72,
        horizonScore: 95,
        borderCleanScore: 75,
        framingScore: 78,
        exposureScore: 80
    )
}

/// Result returned by the 1-tap Cloud Vision self-test diagnostic in `AIComposeV2SettingsView`.
public struct AIComposeV2CloudDiagnosticResult: Sendable, Equatable {
    public let success: Bool
    public let providerName: String
    public let modelID: String
    public let httpStatus: Int
    public let latencyMs: Int
    public let messageVietnamese: String

    public init(
        success: Bool,
        providerName: String,
        modelID: String,
        httpStatus: Int,
        latencyMs: Int,
        messageVietnamese: String
    ) {
        self.success = success
        self.providerName = providerName
        self.modelID = modelID
        self.httpStatus = httpStatus
        self.latencyMs = latencyMs
        self.messageVietnamese = messageVietnamese
    }
}

// MARK: - Photographic Focal-Length Optics Helper (24mm iPhone Wide Equivalent)

public enum AIComposeV2FocalOptics {
    /// Clean optical focal-length stops (1.0x = 24mm main wide lens on iPhone).
    public static let standardStops: [CGFloat] = [1.0, 1.3, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]

    /// Maps optical zoom factor (`1.0x..5.0x`) to classic 35mm-equivalent focal length label.
    public static func focalLengthMM(for zoom: CGFloat) -> Int {
        let clamped = max(1.0, min(5.0, zoom))
        let rawMM = Double(clamped) * 24.0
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

// MARK: - Extracted Scene Geometry & CIE Lab Signature

public struct AIComposeV2SceneSignature: Sendable, Equatable {
    public let horizonAngleDegrees: Double
    public let dominantHorizonY: Double?
    public let horizonConfidence: Double
    public let horizontalLineEnergy: Double
    public let verticalLineEnergy: Double
    public let diagonalBackslashEnergy: Double   // `\`
    public let diagonalSlashEnergy: Double       // `/`
    public let detectedSegmentCount: Int
    public let strongDiagonalCount: Int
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
    public let visualCenterOfMass: CGPoint
    public let visualBalanceScore: Double
    public let lighting: AIComposeV2LightingProfile

    public init(
        horizonAngleDegrees: Double,
        dominantHorizonY: Double?,
        horizonConfidence: Double = 0.0,
        horizontalLineEnergy: Double,
        verticalLineEnergy: Double,
        diagonalBackslashEnergy: Double,
        diagonalSlashEnergy: Double,
        detectedSegmentCount: Int = 0,
        strongDiagonalCount: Int = 0,
        convergingPoint: CGPoint?,
        convergingStrength: Double,
        radialStrength: Double,
        frameInFrameScore: Double,
        sCurveScore: Double,
        symmetryScore: Double,
        depthSeparation: Double,
        openSpaceLeft: Double,
        openSpaceRight: Double,
        openSpaceTop: Double,
        openSpaceBottom: Double,
        borderClutterScore: Double,
        visualCenterOfMass: CGPoint = CGPoint(x: 0.5, y: 0.5),
        visualBalanceScore: Double = 0.65,
        lighting: AIComposeV2LightingProfile = .neutral
    ) {
        self.horizonAngleDegrees = horizonAngleDegrees
        self.dominantHorizonY = dominantHorizonY
        self.horizonConfidence = horizonConfidence
        self.horizontalLineEnergy = horizontalLineEnergy
        self.verticalLineEnergy = verticalLineEnergy
        self.diagonalBackslashEnergy = diagonalBackslashEnergy
        self.diagonalSlashEnergy = diagonalSlashEnergy
        self.detectedSegmentCount = detectedSegmentCount
        self.strongDiagonalCount = strongDiagonalCount
        self.convergingPoint = convergingPoint
        self.convergingStrength = convergingStrength
        self.radialStrength = radialStrength
        self.frameInFrameScore = frameInFrameScore
        self.sCurveScore = sCurveScore
        self.symmetryScore = symmetryScore
        self.depthSeparation = depthSeparation
        self.openSpaceLeft = openSpaceLeft
        self.openSpaceRight = openSpaceRight
        self.openSpaceTop = openSpaceTop
        self.openSpaceBottom = openSpaceBottom
        self.borderClutterScore = borderClutterScore
        self.visualCenterOfMass = visualCenterOfMass
        self.visualBalanceScore = visualBalanceScore
        self.lighting = lighting
    }

    public static let neutral = AIComposeV2SceneSignature(
        horizonAngleDegrees: 0,
        dominantHorizonY: nil,
        horizonConfidence: 0.0,
        horizontalLineEnergy: 0.25,
        verticalLineEnergy: 0.25,
        diagonalBackslashEnergy: 0.15,
        diagonalSlashEnergy: 0.15,
        detectedSegmentCount: 0,
        strongDiagonalCount: 0,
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

    public static func fromNative(
        _ native: NCV2SceneAnalysisC,
        horizonAngleDegrees: Double
    ) -> AIComposeV2SceneSignature {
        let horizonY: Double? = native.dominantHorizonY >= 0.08 && native.dominantHorizonY <= 0.92
            ? Double(native.dominantHorizonY)
            : nil
        let vp: CGPoint? = (native.vanishingPointX >= 0.05 && native.vanishingPointX <= 0.95 &&
                            native.vanishingPointY >= 0.05 && native.vanishingPointY <= 0.95)
            ? CGPoint(x: CGFloat(native.vanishingPointX), y: CGFloat(native.vanishingPointY))
            : nil

        return AIComposeV2SceneSignature(
            horizonAngleDegrees: horizonAngleDegrees,
            dominantHorizonY: horizonY,
            horizonConfidence: Double(native.horizonConfidence),
            horizontalLineEnergy: Double(native.horizontalLineEnergy),
            verticalLineEnergy: Double(native.verticalLineEnergy),
            diagonalBackslashEnergy: Double(native.diagonalBackslashEnergy),
            diagonalSlashEnergy: Double(native.diagonalSlashEnergy),
            detectedSegmentCount: Int(native.detectedSegmentCount),
            strongDiagonalCount: Int(native.strongDiagonalCount),
            convergingPoint: vp,
            convergingStrength: Double(native.convergingStrength),
            radialStrength: Double(native.radialStrength),
            frameInFrameScore: Double(native.frameInFrameScore),
            sCurveScore: Double(native.sCurveScore),
            symmetryScore: Double(native.symmetryScore),
            depthSeparation: Double(native.depthSeparation),
            openSpaceLeft: Double(native.openSpaceLeft),
            openSpaceRight: Double(native.openSpaceRight),
            openSpaceTop: Double(native.openSpaceTop),
            openSpaceBottom: Double(native.openSpaceBottom),
            borderClutterScore: Double(native.borderClutterScore),
            visualCenterOfMass: CGPoint(
                x: CGFloat(max(0.05, min(0.95, native.visualCenterOfMassX))),
                y: CGFloat(max(0.05, min(0.95, native.visualCenterOfMassY)))
            ),
            visualBalanceScore: Double(native.visualBalanceScore),
            lighting: AIComposeV2LightingProfile.classify(from: native)
        )
    }
}

// MARK: - Composition Plan & Result

public struct AIComposeV2Plan: Sendable, Equatable, Identifiable {
    public let id: String
    public let guideline: CompositionGuideline
    public let orientation: CompositionGuidelineOrientation
    public let subject: AIComposeV2Subject
    /// Target normalized coordinate `[0, 1]` inside the final viewfinder where `subject.visualAnchor` should align.
    public let targetAnchor: CGPoint
    /// Exact normalized coordinate `[0, 1]` in the captured frame where the camera's optical center must aim
    /// (anchored directly on the 3D sphere S^2 by `NativeComposeV2Director` so the target NEVER runs away!).
    public let worldAimPoint: CGPoint
    /// Ideal uniform-aspect crop viewport inside the original captured frame (`[0, 1] x [0, 1]`).
    public let idealCropRect: CGRect
    /// Recommended optical zoom strictly clamped to `1.0 ... 5.0`.
    public let recommendedZoom: CGFloat
    /// Short 2–3 word shot-intent pill label (e.g. "Bán thân 50mm", "Toàn cảnh 24mm", "Tele 77mm").
    public let styleTagVietnamese: String
    /// Calm editorial Vietnamese note explaining WHY this framing works (4–8 words, zero robotic pan spam).
    public let initialCoachingText: String
    public let genre: AIComposeV2Genre
    public let shotRole: AIComposeV2ShotRole
    public let opticalScore: Double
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

    /// Computes exact normalized world aim point in the original captured frame:
    /// - For a tighter optical crop (`idealCropRect.width < 0.96`), aiming camera center at `idealCropRect`'s
    ///   midpoint centers the exact target photograph both before and after optical zoom.
    /// - For a full-frame `1.0x` re-composition, moving `subject.visualAnchor` to `targetAnchor` requires
    ///   aiming camera center at `0.5 + (subjectAnchor - targetAnchor)`.
    public static func deriveWorldAimPoint(
        subjectAnchor: CGPoint,
        targetAnchor: CGPoint,
        idealCropRect: CGRect,
        clippedEdges: AIComposeV2EdgeClip = []
    ) -> CGPoint {
        if idealCropRect.width < 0.96 && idealCropRect.height < 0.96 {
            return CGPoint(
                x: max(0.06, min(0.94, idealCropRect.midX)),
                y: max(0.06, min(0.94, idealCropRect.midY))
            )
        }
        var aimX = 0.5 + (subjectAnchor.x - targetAnchor.x)
        var aimY = 0.5 + (subjectAnchor.y - targetAnchor.y)
        // If subject is clipped at an edge, bias aim explicitly toward the clipped border to recover it
        if clippedEdges.contains(.left) && aimX > 0.44 { aimX = min(aimX, 0.36) }
        if clippedEdges.contains(.right) && aimX < 0.56 { aimX = max(aimX, 0.64) }
        if clippedEdges.contains(.top) && aimY > 0.44 { aimY = min(aimY, 0.36) }
        if clippedEdges.contains(.bottom) && aimY < 0.56 { aimY = max(aimY, 0.64) }
        return CGPoint(
            x: max(0.08, min(0.92, aimX)),
            y: max(0.08, min(0.92, aimY))
        )
    }

    public init(
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal,
        subject: AIComposeV2Subject,
        targetAnchor: CGPoint,
        worldAimPoint: CGPoint? = nil,
        idealCropRect: CGRect,
        recommendedZoom: CGFloat,
        styleTagVietnamese: String = "",
        initialCoachingText: String,
        genre: AIComposeV2Genre = .generalScene,
        shotRole: AIComposeV2ShotRole = .editorialPrimary,
        opticalScore: Double = 0.70,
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
        self.worldAimPoint = worldAimPoint ?? Self.deriveWorldAimPoint(
            subjectAnchor: subject.visualAnchor,
            targetAnchor: targetAnchor,
            idealCropRect: idealCropRect,
            clippedEdges: subject.clippedEdges
        )
        self.idealCropRect = idealCropRect
        self.recommendedZoom = cleanZoom
        if styleTagVietnamese.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let mm = AIComposeV2FocalOptics.focalLengthMM(for: cleanZoom)
            self.styleTagVietnamese = "\(guideline.shortLabel) · \(mm)mm"
        } else {
            self.styleTagVietnamese = styleTagVietnamese
        }
        self.initialCoachingText = initialCoachingText
        self.genre = genre
        self.shotRole = shotRole
        self.opticalScore = max(0.0, min(1.0, opticalScore))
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
    public let genre: AIComposeV2Genre
    public let analysisDurationMs: Double
    public let usedModels: [String]

    public init(
        primaryPlan: AIComposeV2Plan,
        alternativePlans: [AIComposeV2Plan],
        sceneSignature: AIComposeV2SceneSignature,
        genre: AIComposeV2Genre? = nil,
        analysisDurationMs: Double,
        usedModels: [String]
    ) {
        self.primaryPlan = primaryPlan
        self.alternativePlans = alternativePlans
        self.sceneSignature = sceneSignature
        self.genre = genre ?? primaryPlan.genre
        self.analysisDurationMs = analysisDurationMs
        self.usedModels = usedModels
    }

    public var allPlans: [AIComposeV2Plan] {
        [primaryPlan] + alternativePlans
    }

    public var isCloudOriginated: Bool {
        primaryPlan.sourceTag.hasPrefix("cloud:")
    }
}

// MARK: - Live 3D Optical Alignment Telemetry (Drives Full-Screen Unobstructed Align Optical Director)

public struct AIComposeV2CoachingUpdate: Sendable, Equatable {
    public let instruction: String
    public let alignmentProgress: Double
    public let alignmentError: Double
    public let isAligned: Bool
    public let isReadyToCapture: Bool
    public let clippedEdges: AIComposeV2EdgeClip
    public let needsZoomAction: Bool
    public let recommendedZoom: CGFloat
    /// Live subject focal point in normalized `[0, 1]` viewfinder coordinates.
    public let liveSubjectAnchor: CGPoint
    /// Residual camera roll error in degrees (`abs > 3.5` triggers micro horizon tick on horizon shots).
    public let rollDegrees: Double
    /// 120Hz tremor-filtered + C2 magnetic-cushioned 3D world-locked aim point in `[0, 1]` upright space.
    public let filteredAimPoint: CGPoint
    /// Unfiltered 3D world-locked aim point in `[0, 1]` upright space.
    public let rawAimPoint: CGPoint
    /// True while the 3D aim ray projects inside the live viewfinder bounds.
    public let isAimOnScreen: Bool
    /// True 3D angular separation in degrees between camera optical center and world-locked aim ray.
    public let aimErrorDegrees: Double
    /// Hysteretic director alignment state.
    public let alignPhase: AIComposeV2AlignmentPhase
    /// Live 0–100 Composition Score Meter breakdown.
    public let scoreBreakdown: AIComposeV2ScoreBreakdown
    /// True if the last 15Hz multi-cue visual check (ZNCC+PSR+Color+HOG) confirmed subject lock.
    public let isVisualVerified: Bool
    public let visualConfidence: Double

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
        rollDegrees: Double = 0.0,
        filteredAimPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
        rawAimPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
        isAimOnScreen: Bool = true,
        aimErrorDegrees: Double = 0.0,
        alignPhase: AIComposeV2AlignmentPhase = .approaching,
        scoreBreakdown: AIComposeV2ScoreBreakdown = .neutral,
        isVisualVerified: Bool = false,
        visualConfidence: Double = 0.0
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
        self.filteredAimPoint = filteredAimPoint
        self.rawAimPoint = rawAimPoint
        self.isAimOnScreen = isAimOnScreen
        self.aimErrorDegrees = aimErrorDegrees
        self.alignPhase = alignPhase
        self.scoreBreakdown = scoreBreakdown
        self.isVisualVerified = isVisualVerified
        self.visualConfidence = visualConfidence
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
    public private(set) var phase: AIComposeV2SessionPhase = .idle
    @Published public private(set) var plans: [AIComposeV2Plan] = []
    @Published public private(set) var activePlanIndex: Int = 0
    public private(set) var trackedSubjectRect: CGRect? = nil
    public private(set) var coaching: AIComposeV2CoachingUpdate? = nil
    @Published public private(set) var hasAppliedRecommendedZoom: Bool = false
    @Published public private(set) var isCloudResult: Bool = false
    @Published public private(set) var sceneGenre: AIComposeV2Genre = .generalScene
    @Published public var showLiveScoreMeter: Bool = true

    public init() {}

    public var isActive: Bool { phase != .idle }

    public var activePlan: AIComposeV2Plan? {
        guard activePlanIndex >= 0, activePlanIndex < plans.count else { return plans.first }
        return plans[activePlanIndex]
    }

    public func beginAnalyzing(showLiveScoreMeter: Bool = true) {
        objectWillChange.send()
        self.phase = .analyzing
        self.plans = []
        self.activePlanIndex = 0
        self.trackedSubjectRect = nil
        self.coaching = nil
        self.hasAppliedRecommendedZoom = false
        self.isCloudResult = false
        self.sceneGenre = .generalScene
        self.showLiveScoreMeter = showLiveScoreMeter
    }

    public func presentResult(_ result: AIComposeV2Result, initialZoom: CGFloat) {
        objectWillChange.send()
        let all = result.allPlans
        self.plans = all
        self.activePlanIndex = 0
        self.isCloudResult = result.isCloudOriginated
        self.sceneGenre = result.genre
        applyPlanState(result.primaryPlan, currentZoom: initialZoom)
    }

    public func selectPlan(at index: Int, currentZoom: CGFloat) {
        guard index >= 0, index < plans.count else { return }
        objectWillChange.send()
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
        let aimDist = Double(hypot(plan.worldAimPoint.x - 0.5, plan.worldAimPoint.y - 0.5))
        let alreadyAligned = aimDist <= 0.045 && plan.subject.clippedEdges.isEmpty
        let alignScore = Int((max(0.0, min(1.0, 1.0 - aimDist / 0.34)) * 100.0).rounded())
        let framingScore = Int((max(0.45, min(1.0, plan.compositeScore)) * 100.0).rounded())
        let initialBreakdown = AIComposeV2ScoreBreakdown(
            alignmentScore: alreadyAligned ? max(92, alignScore) : alignScore,
            horizonScore: 95,
            borderCleanScore: Int((plan.opticalScore * 100.0).rounded()),
            framingScore: framingScore,
            exposureScore: 84
        )
        self.coaching = AIComposeV2CoachingUpdate(
            instruction: plan.initialCoachingText,
            alignmentProgress: alreadyAligned ? 0.96 : max(0.15, min(0.90, 1.0 - aimDist / 0.34)),
            alignmentError: aimDist,
            isAligned: alreadyAligned,
            isReadyToCapture: false,
            clippedEdges: plan.subject.clippedEdges,
            needsZoomAction: !self.hasAppliedRecommendedZoom,
            recommendedZoom: plan.recommendedZoom,
            liveSubjectAnchor: plan.subject.visualAnchor,
            rollDegrees: 0,
            filteredAimPoint: plan.worldAimPoint,
            rawAimPoint: plan.worldAimPoint,
            isAimOnScreen: true,
            aimErrorDegrees: aimDist * 45.0,
            alignPhase: alreadyAligned ? .locked : .approaching,
            scoreBreakdown: initialBreakdown,
            isVisualVerified: true,
            visualConfidence: 0.90
        )
        self.phase = .guiding
    }

    public func markZoomApplied() {
        hasAppliedRecommendedZoom = true
    }

    /// Publishes high-frequency 120Hz 3D Optical Director state updates directly into the isolated overlay
    /// using a single coalesced `objectWillChange` emission gated by perceptual delta thresholds.
    public func updateLiveDirector(rect: CGRect, update: AIComposeV2CoachingUpdate) {
        guard phase == .guiding || phase == .ready else { return }
        let nextPhase: AIComposeV2SessionPhase = update.isReadyToCapture ? .ready : .guiding
        let phaseChanged = (phase != nextPhase)
        let rectChanged: Bool = {
            guard let prev = trackedSubjectRect else { return true }
            return abs(prev.origin.x - rect.origin.x) > 0.0015
                || abs(prev.origin.y - rect.origin.y) > 0.0015
                || abs(prev.size.width - rect.size.width) > 0.0015
                || abs(prev.size.height - rect.size.height) > 0.0015
        }()
        let coachingChanged: Bool = {
            guard let prev = coaching else { return true }
            return prev.alignPhase != update.alignPhase
                || prev.isReadyToCapture != update.isReadyToCapture
                || prev.isAligned != update.isAligned
                || prev.isAimOnScreen != update.isAimOnScreen
                || prev.needsZoomAction != update.needsZoomAction
                || prev.isVisualVerified != update.isVisualVerified
                || prev.clippedEdges != update.clippedEdges
                || prev.instruction != update.instruction
                || prev.scoreBreakdown != update.scoreBreakdown
                || abs(prev.filteredAimPoint.x - update.filteredAimPoint.x) > 0.0008
                || abs(prev.filteredAimPoint.y - update.filteredAimPoint.y) > 0.0008
                || abs(prev.rollDegrees - update.rollDegrees) > 0.12
                || abs(prev.alignmentProgress - update.alignmentProgress) > 0.005
                || abs(prev.recommendedZoom - update.recommendedZoom) > 0.02
        }()
        guard phaseChanged || rectChanged || coachingChanged else { return }
        objectWillChange.send()
        if rectChanged { trackedSubjectRect = rect }
        if coachingChanged { coaching = update }
        if phaseChanged { phase = nextPhase }
    }

    /// Legacy compatibility shim preserved for callers updating from 2D rects.
    public func updateLiveTracking(rect: CGRect, update: AIComposeV2CoachingUpdate) {
        updateLiveDirector(rect: rect, update: update)
    }

    public func reset() {
        guard phase != .idle || !plans.isEmpty || trackedSubjectRect != nil else { return }
        objectWillChange.send()
        phase = .idle
        plans = []
        activePlanIndex = 0
        trackedSubjectRect = nil
        coaching = nil
        hasAppliedRecommendedZoom = false
        isCloudResult = false
        sceneGenre = .generalScene
    }
}
#endif
