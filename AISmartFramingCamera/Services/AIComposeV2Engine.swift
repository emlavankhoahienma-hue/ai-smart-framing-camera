//
//  AIComposeV2Engine.swift
//  AISmartFramingCamera
//
//  Redesigned 4-stage AI Compose 2 On-Device Engine (Align Studio Signature).
//  Strictly isolated from AI Compose 1 (zero edits to any AI Compose 1 file).
//  Key architectural upgrades:
//    - Calibrated 31-guideline geometry scoring (fixes Triangle/V noise bias on portraits & neutral scenes).
//    - Real multi-focal optical zoom synthesis (24mm 1x -> 120mm 5x prime stops) without artificial zoom suppression.
//    - Guaranteed 3 genuinely distinct shots: Best Editorial + Contrasting Focal Counterpart + Creative Geometry.
//    - Dedicated `AIComposeV2Config` (Editorial / Portrait-Tele / Creative Geometric).
//    - Calm editorial Vietnamese photography notes (zero robotic "dịch máy sang trái/phải/lên/xuống" ping-pong;
//      2D aim is handled visually at 60/120fps by Align's Split-Crosshair Rangefinder).
//

import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Fast (~12ms) on-device Vision grounding snapshot shared with `AIComposeV2CloudAdvisor`
/// so Cloud Vision benefits from Apple Vision face/gaze/animal/horizon accuracy without marking up the JPEG.
public struct AIComposeV2QuickGrounding: Sendable {
    public let primarySubjectRect: CGRect?
    public let primaryFocusPoint: CGPoint?
    public let isPortrait: Bool
    public let gazeDirectionX: Double
    public let labelVietnamese: String?
    public let horizonAngleDegrees: Double

    public static let empty = AIComposeV2QuickGrounding(
        primarySubjectRect: nil,
        primaryFocusPoint: nil,
        isPortrait: false,
        gazeDirectionX: 0,
        labelVietnamese: nil,
        horizonAngleDegrees: 0
    )
}

public final class AIComposeV2Engine: @unchecked Sendable {
    public static let shared = AIComposeV2Engine()
    private let depthRenderer = CompositionImageRenderer()

    public init() {}

    // MARK: - Fast Vision Grounding Helper (~12ms, 0 CoreML RAM)

    public func extractQuickGrounding(cgImage: CGImage) -> AIComposeV2QuickGrounding {
        let vision = detectNativeVisionEntities(cgImage: cgImage)
        let horizonDeg = detectQuickHorizonDegrees(cgImage: cgImage)

        if let body = vision.humans.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            let matchedFace = vision.faces.first {
                body.insetBy(dx: -0.05, dy: -0.05).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
            }
            let focus = matchedFace?.eyeAnchor ?? CGPoint(x: body.midX, y: body.minY + body.height * 0.26)
            return AIComposeV2QuickGrounding(
                primarySubjectRect: body,
                primaryFocusPoint: focus,
                isPortrait: true,
                gazeDirectionX: matchedFace?.gazeX ?? 0,
                labelVietnamese: "Người",
                horizonAngleDegrees: horizonDeg
            )
        }
        if let face = vision.faces.max(by: { ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height) }) {
            let expanded = MainSubjectTrackerMath.clampNormalizedRect(CGRect(
                x: face.rect.minX - face.rect.width * 0.32,
                y: face.rect.minY - face.rect.height * 0.24,
                width: face.rect.width * 1.64,
                height: face.rect.height * 2.10
            ))
            return AIComposeV2QuickGrounding(
                primarySubjectRect: expanded,
                primaryFocusPoint: face.eyeAnchor,
                isPortrait: true,
                gazeDirectionX: face.gazeX,
                labelVietnamese: "Chân dung",
                horizonAngleDegrees: horizonDeg
            )
        }
        if let animal = vision.animals.max(by: { ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height) }) {
            return AIComposeV2QuickGrounding(
                primarySubjectRect: animal.rect,
                primaryFocusPoint: CGPoint(x: animal.rect.midX, y: animal.rect.minY + animal.rect.height * 0.36),
                isPortrait: false,
                gazeDirectionX: 0,
                labelVietnamese: Self.localizedObjectName(animal.label),
                horizonAngleDegrees: horizonDeg
            )
        }
        return AIComposeV2QuickGrounding(
            primarySubjectRect: nil,
            primaryFocusPoint: nil,
            isPortrait: false,
            gazeDirectionX: 0,
            labelVietnamese: nil,
            horizonAngleDegrees: horizonDeg
        )
    }

    // MARK: - Main Entry Point (Upright CVPixelBuffer or CGImage)

    public func analyze(
        pixelBuffer: CVPixelBuffer? = nil,
        cgImage inputCGImage: CGImage? = nil,
        currentZoom: CGFloat = 1.0,
        maxZoom: CGFloat = 5.0,
        lockedMainSubjectRect: CGRect? = nil,
        preferredGuideline: CompositionGuideline? = nil,
        config: AIComposeV2Config = .default,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> AIComposeV2Result? {
        let startTime = Self.monotonicTime()
        let cancellation = CompositionAnalysisCancellation(softTimeoutSeconds: 2.8)
        if isCancelled() {
            cancellation.cancel()
            return nil
        }

        let resolvedCGImage: CGImage?
        let ciImage: CIImage
        if let cg = inputCGImage {
            resolvedCGImage = cg
            ciImage = CIImage(cgImage: cg)
        } else if let pb = pixelBuffer {
            ciImage = CIImage(cvPixelBuffer: pb)
            resolvedCGImage = Self.makeUprightAnalysisCGImage(from: ciImage, maxSide: 768)
        } else {
            return nil
        }
        guard let cgImage = resolvedCGImage else { return nil }

        let safeCurrentZoom = max(1.0, min(5.0, currentZoom))
        let safeMaxZoom = max(safeCurrentZoom, min(5.0, maxZoom))
        var usedModels: [String] = []

        // ------------------------------------------------------------------
        // STAGE 1: Subject Perception (User Double-Tap Lock > OpenWorld + Vision)
        // ------------------------------------------------------------------
        let (heroSubject, stage1Models) = perceivePrimarySubject(
            pixelBuffer: pixelBuffer,
            cgImage: cgImage,
            lockedMainSubjectRect: lockedMainSubjectRect,
            cancellation: cancellation
        )
        usedModels.append(contentsOf: stage1Models)
        if isCancelled() || cancellation.isCancelled { return nil }

        // ------------------------------------------------------------------
        // STAGE 2: DepthAnythingV2 + Scene Geometry Signature
        // ------------------------------------------------------------------
        let depthGrid: [Double]? = depthRenderer.estimateMonocularDepth(
            image: ciImage,
            side: 64,
            cancellation: cancellation
        )
        if depthGrid != nil {
            usedModels.append("DepthAnythingV2SmallF16")
        }
        if isCancelled() || cancellation.isCancelled { return nil }

        let signature = AIComposeV2GeometryAnalyzer.analyze(
            cgImage: cgImage,
            subjectRect: heroSubject?.rect,
            depthGrid: depthGrid,
            depthSide: 64
        )
        usedModels.append("GeometryAnalyzer")

        let effectiveSubject = heroSubject ?? synthesizeFallbackSceneSubject(from: signature)

        // ------------------------------------------------------------------
        // STAGE 3: Calibrated 31-Guideline x Prime Focal Length Synthesis
        //          + Single-pass GAIC + Diverse Top-6 SAMP & Charm Rerank
        // ------------------------------------------------------------------
        let rawCandidates = synthesizeCandidates(
            subject: effectiveSubject,
            signature: signature,
            currentZoom: safeCurrentZoom,
            maxZoom: safeMaxZoom,
            preferredGuideline: preferredGuideline,
            style: config.framingStyle
        )
        guard !rawCandidates.isEmpty else { return nil }

        let rankedPlans = scoreAndRankCandidates(
            rawCandidates,
            ciImage: ciImage,
            cgImage: cgImage,
            subject: effectiveSubject,
            signature: signature,
            currentZoom: safeCurrentZoom,
            style: config.framingStyle,
            cancellation: cancellation,
            usedModels: &usedModels
        )
        guard let best = rankedPlans.first else { return nil }

        // Select 2 GENUINELY CONTRASTING alternatives:
        //   Alt #1: Contrasting focal length (Wide <-> Telephoto isolation, >= 0.45x difference) if unclipped
        //   Alt #2: Distinct geometric category (e.g. Golden Ratio / Diagonal / Frame / Depth)
        var alternatives: [AIComposeV2Plan] = []
        var usedIDs: Set<String> = [best.id]
        var seenGuidelines: Set<CompositionGuideline> = [best.guideline]

        if effectiveSubject.clippedEdges.isEmpty {
            let wantsTighter = best.recommendedZoom < 1.45
            if let focalCounterpart = rankedPlans.dropFirst().first(where: { cand in
                guard !usedIDs.contains(cand.id) else { return false }
                let deltaZ = cand.recommendedZoom - best.recommendedZoom
                if wantsTighter {
                    return deltaZ >= 0.45 && cand.recommendedZoom >= 1.5
                } else {
                    return deltaZ <= -0.45 && cand.recommendedZoom <= 1.35
                }
            }) {
                alternatives.append(focalCounterpart)
                usedIDs.insert(focalCounterpart.id)
                seenGuidelines.insert(focalCounterpart.guideline)
            }
        }

        // Fill up to 2 alternatives preferring distinct composition categories first, then distinct guidelines
        var usedCategories = Set(([best] + alternatives).map { $0.guideline.category })
        for plan in rankedPlans.dropFirst() where alternatives.count < 2 {
            if !usedIDs.contains(plan.id) &&
               !seenGuidelines.contains(plan.guideline) &&
               !usedCategories.contains(plan.guideline.category) {
                alternatives.append(plan)
                usedIDs.insert(plan.id)
                seenGuidelines.insert(plan.guideline)
                usedCategories.insert(plan.guideline.category)
            }
        }
        for plan in rankedPlans.dropFirst() where alternatives.count < 2 {
            if !usedIDs.contains(plan.id) && !seenGuidelines.contains(plan.guideline) {
                alternatives.append(plan)
                usedIDs.insert(plan.id)
                seenGuidelines.insert(plan.guideline)
            }
        }

        // Proactively release heavy one-shot CoreML models after planning
        depthRenderer.releaseDepthModel()
        OpenWorldSubjectDetector.shared.releaseCachedModel()
        CharmPhotographicModel.clearCache()
        PhotographicCompositionModel.clearCache()
        _ = CompositionMemoryBudget.trimForReserve()

        let elapsedMs = max(0.1, (Self.monotonicTime() - startTime) * 1000.0)
        return AIComposeV2Result(
            primaryPlan: best,
            alternativePlans: alternatives,
            sceneSignature: signature,
            analysisDurationMs: elapsedMs,
            usedModels: Array(NSOrderedSet(array: usedModels).compactMap { $0 as? String })
        )
    }

    // MARK: - Stage 1: Subject Perception

    private func perceivePrimarySubject(
        pixelBuffer: CVPixelBuffer?,
        cgImage: CGImage,
        lockedMainSubjectRect: CGRect?,
        cancellation: CompositionAnalysisCancellation
    ) -> (AIComposeV2Subject?, [String]) {
        var models: [String] = []
        let visionContext = detectNativeVisionEntities(cgImage: cgImage)
        models.append("AppleVisionEntities")

        if let rawLocked = lockedMainSubjectRect {
            let lockedRect = MainSubjectTrackerMath.clampNormalizedRect(rawLocked)
            var matchedFace: (rect: CGRect, gazeX: Double, eyeAnchor: CGPoint)? = nil
            for face in visionContext.faces {
                if intersectionOverUnion(lockedRect, face.rect) >= 0.15 || lockedRect.contains(CGPoint(x: face.rect.midX, y: face.rect.midY)) {
                    matchedFace = face
                    break
                }
            }
            var label = "subject"
            var vnName = "Chủ thể"
            let isPortrait = matchedFace != nil
            var isAnimal = false
            if isPortrait {
                label = "person"
                vnName = "Chân dung"
            } else if let animal = visionContext.animals.first(where: { intersectionOverUnion(lockedRect, $0.rect) >= 0.25 }) {
                label = animal.label
                vnName = Self.localizedObjectName(animal.label)
                isAnimal = true
            } else if let pb = pixelBuffer {
                let openWorld = OpenWorldSubjectDetector.shared.detect(
                    pixelBuffer: pb,
                    orientation: .up,
                    cancellation: cancellation,
                    preferSequential: true
                )
                if !openWorld.isEmpty { models.append("OpenWorldPhotoYOLOE") }
                if let match = openWorld.max(by: {
                    intersectionOverUnion(lockedRect, $0.boundingBox) < intersectionOverUnion(lockedRect, $1.boundingBox)
                }), intersectionOverUnion(lockedRect, match.boundingBox) >= 0.28 {
                    label = match.label
                    vnName = Self.localizedObjectName(match.label)
                }
            }

            let anchor = matchedFace?.eyeAnchor ?? (
                isPortrait
                    ? CGPoint(x: lockedRect.midX, y: lockedRect.minY + lockedRect.height * 0.28)
                    : CGPoint(x: lockedRect.midX, y: lockedRect.midY)
            )
            let subject = AIComposeV2Subject(
                rect: lockedRect,
                visualAnchor: anchor,
                rawLabel: label,
                displayNameVietnamese: vnName,
                confidence: 0.99,
                isUserLocked: true,
                isPortrait: isPortrait,
                isAnimal: isAnimal,
                gazeDirectionX: matchedFace?.gazeX ?? 0.0
            )
            return (subject, models)
        }

        var openWorldDetections: [DirectorDetection] = []
        if let pb = pixelBuffer {
            openWorldDetections = OpenWorldSubjectDetector.shared.detect(
                pixelBuffer: pb,
                orientation: .up,
                cancellation: cancellation,
                preferSequential: true
            )
            if !openWorldDetections.isEmpty { models.append("OpenWorldPhotoYOLOE") }
        } else if let tempPB = Self.makePixelBuffer(from: cgImage) {
            openWorldDetections = OpenWorldSubjectDetector.shared.detect(
                pixelBuffer: tempPB,
                orientation: .up,
                cancellation: cancellation,
                preferSequential: true
            )
            if !openWorldDetections.isEmpty { models.append("OpenWorldPhotoYOLOE") }
        }

        var candidates: [(subject: AIComposeV2Subject, prominence: Double)] = []

        for body in visionContext.humans {
            let matchingFace = visionContext.faces.first {
                body.insetBy(dx: -0.05, dy: -0.05).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
            }
            let anchor = matchingFace?.eyeAnchor ?? CGPoint(x: body.midX, y: body.minY + body.height * 0.25)
            let subj = AIComposeV2Subject(
                rect: body,
                visualAnchor: anchor,
                rawLabel: "person",
                displayNameVietnamese: "Người",
                confidence: matchingFace != nil ? 0.94 : 0.84,
                isPortrait: true,
                gazeDirectionX: matchingFace?.gazeX ?? 0.0
            )
            candidates.append((subj, subjectProminence(subj) + (matchingFace != nil ? 0.34 : 0.20)))
        }

        for face in visionContext.faces {
            let alreadyCovered = candidates.contains {
                $0.subject.isPortrait && $0.subject.rect.insetBy(dx: -0.04, dy: -0.04).contains(CGPoint(x: face.rect.midX, y: face.rect.midY))
            }
            guard !alreadyCovered else { continue }
            let expandedPortrait = MainSubjectTrackerMath.clampNormalizedRect(CGRect(
                x: face.rect.minX - face.rect.width * 0.32,
                y: face.rect.minY - face.rect.height * 0.24,
                width: face.rect.width * 1.64,
                height: face.rect.height * 2.10
            ))
            let subj = AIComposeV2Subject(
                rect: expandedPortrait,
                visualAnchor: face.eyeAnchor,
                rawLabel: "person",
                displayNameVietnamese: "Chân dung",
                confidence: 0.95,
                isPortrait: true,
                gazeDirectionX: face.gazeX
            )
            candidates.append((subj, subjectProminence(subj) + 0.38))
        }

        for animal in visionContext.animals {
            let subj = AIComposeV2Subject(
                rect: animal.rect,
                visualAnchor: CGPoint(x: animal.rect.midX, y: animal.rect.minY + animal.rect.height * 0.36),
                rawLabel: animal.label,
                displayNameVietnamese: Self.localizedObjectName(animal.label),
                confidence: Double(animal.confidence),
                isAnimal: true
            )
            candidates.append((subj, subjectProminence(subj) + 0.26))
        }

        for det in openWorldDetections {
            let r = MainSubjectTrackerMath.clampNormalizedRect(det.boundingBox)
            let area = Double(r.width * r.height)
            guard area >= 0.008 && area <= 0.82 else { continue }
            let lower = det.label.lowercased()
            let isPerson = lower.contains("person") || lower.contains("human") || lower.contains("man") || lower.contains("woman")
            if isPerson && candidates.contains(where: { $0.subject.isPortrait && intersectionOverUnion($0.subject.rect, r) > 0.42 }) {
                continue
            }
            let name = Self.localizedObjectName(det.label)
            let subj = AIComposeV2Subject(
                rect: r,
                visualAnchor: det.anchor ?? CGPoint(x: r.midX, y: r.midY),
                rawLabel: det.label,
                displayNameVietnamese: name,
                confidence: det.confidence,
                isPortrait: isPerson
            )
            let isGenericMask = (det.domain == .foregroundMask)
            let giantBlobPenalty: Double = (isGenericMask && area > 0.42) ? -0.32 : 0.0
            let labelBonus: Double = isGenericMask ? (0.04 + giantBlobPenalty) : 0.22
            candidates.append((subj, subjectProminence(subj) + labelBonus))
        }

        OpenWorldSubjectDetector.shared.releaseCachedModel()

        if candidates.isEmpty, let salientRect = detectSalientSubjectRect(cgImage: cgImage) {
            let subj = AIComposeV2Subject(
                rect: salientRect,
                rawLabel: "salient_object",
                displayNameVietnamese: "Chủ thể",
                confidence: 0.62
            )
            candidates.append((subj, subjectProminence(subj)))
        }

        let best = candidates.max(by: { $0.prominence < $1.prominence })?.subject
        return (best, models)
    }

    private func subjectProminence(_ s: AIComposeV2Subject) -> Double {
        let idealAreaScore: Double = {
            if s.area < 0.010 { return s.area / 0.010 * 0.45 }
            if s.area <= 0.36 { return 0.70 + 0.30 * min(1.0, s.area / 0.18) }
            return max(0.18, 1.0 - (s.area - 0.36) * 1.65)
        }()
        let centerDist = hypot(Double(s.rect.midX) - 0.5, Double(s.rect.midY) - 0.5)
        let centerScore = max(0.0, 1.0 - centerDist * 1.25)
        let unclippedBonus: Double = s.clippedEdges.isEmpty ? 0.07 : 0.0
        return 0.46 * s.confidence + 0.30 * idealAreaScore + 0.17 * centerScore + unclippedBonus
    }

    private func synthesizeFallbackSceneSubject(from sig: AIComposeV2SceneSignature) -> AIComposeV2Subject {
        let focal = sig.convergingPoint ?? CGPoint(x: 0.5, y: CGFloat(sig.dominantHorizonY ?? 0.5))
        let r = MainSubjectTrackerMath.clampNormalizedRect(CGRect(
            x: focal.x - 0.16,
            y: focal.y - 0.14,
            width: 0.32,
            height: 0.28
        ))
        return AIComposeV2Subject(
            rect: r,
            visualAnchor: focal,
            rawLabel: "scene",
            displayNameVietnamese: "Khung cảnh",
            confidence: 0.55
        )
    }

    // MARK: - Stage 3A: Calibrated 31-Guideline x Prime Focal Length Synthesis

    private struct CandidateSpec {
        let guideline: CompositionGuideline
        let orientation: CompositionGuidelineOrientation
        let targetAnchor: CGPoint
        let idealCropRect: CGRect
        let recommendedZoom: CGFloat
        let geometryPrior: Double
    }

    private func synthesizeCandidates(
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        preferredGuideline: CompositionGuideline?,
        style: AIComposeV2FramingStyle
    ) -> [CandidateSpec] {
        var guidelinePriors: [(guideline: CompositionGuideline, orientation: CompositionGuidelineOrientation, prior: Double)] = []
        let geomBoost: Double = (style == .geometric) ? 0.10 : 0.0
        let portraitStyleBoost: Double = (style == .portraitTele) ? 0.08 : 0.0

        func add(_ g: CompositionGuideline, _ orient: CompositionGuidelineOrientation = .normal, _ prior: Double) {
            guidelinePriors.append((g, orient, max(0.05, min(1.0, prior))))
        }

        let subjCenter = subject.visualAnchor
        let isVerticalSubject = subject.aspectRatio < 0.85 || subject.isPortrait
        let isWideSubject = subject.aspectRatio > 1.22
        let isFoodOrDish = subject.displayNameVietnamese == "Món ăn" || subject.displayNameVietnamese == "Ly nước"
        let isGenericLargeForeground = (subject.rawLabel == "foreground_instance" || subject.rawLabel == "salient_object") && subject.area > 0.34
        let isPureScene = subject.rawLabel == "scene" || isGenericLargeForeground

        // --- A. Vertical Single-Line, Phi Grid & Golden Spiral (Strong for Portraits, People, Pets, Products) ---
        let preferLeftThird = (subject.gazeDirectionX > 0.10)
            || (subject.clippedEdges.contains(.left))
            || (subjCenter.x < 0.47 && signature.openSpaceRight >= signature.openSpaceLeft - 0.08)
        let preferRightThird = (subject.gazeDirectionX < -0.10)
            || (subject.clippedEdges.contains(.right))
            || (subjCenter.x > 0.53 && signature.openSpaceLeft >= signature.openSpaceRight - 0.08)

        if preferLeftThird && !isPureScene {
            let boost = (subject.gazeDirectionX > 0.10 ? 0.20 : 0.0)
                + (subject.clippedEdges.contains(.left) ? 0.14 : 0.0)
                + (signature.openSpaceRight * 0.14)
                + (isVerticalSubject ? 0.12 : 0.06)
                + portraitStyleBoost
            add(.oneThirdVertical, .normal, 0.58 + boost)
            add(.goldenSpiral, .flipHorizontal, 0.56 + boost * 0.88 + geomBoost)
            add(.phiGrid, .normal, 0.56 + boost * 0.72)
        }
        if preferRightThird && !isPureScene {
            let boost = (subject.gazeDirectionX < -0.10 ? 0.20 : 0.0)
                + (subject.clippedEdges.contains(.right) ? 0.14 : 0.0)
                + (signature.openSpaceLeft * 0.14)
                + (isVerticalSubject ? 0.12 : 0.06)
                + portraitStyleBoost
            add(.twoThirdsVertical, .normal, 0.58 + boost)
            add(.goldenSpiral, .normal, 0.56 + boost * 0.88 + geomBoost)
            add(.phiGrid, .normal, 0.56 + boost * 0.72)
        }

        // Close-up portraits also shine on upper 1/3 horizontal eye-line or balanced Center Vertical
        if subject.isPortrait && subject.area >= 0.15 {
            add(.oneThirdHorizontal, .normal, 0.62 + portraitStyleBoost)
            add(.phiGrid, .normal, 0.64 + portraitStyleBoost * 0.6)
            if abs(subject.gazeDirectionX) < 0.14 && abs(Double(subjCenter.x) - 0.5) < 0.15 {
                add(.centerVertical, .normal, 0.63 + signature.symmetryScore * 0.18 + portraitStyleBoost)
            }
        }

        // Center Vertical / Cross / Circle / Diamond — for genuine symmetry, food, or isolated center heroes
        let centerProximity = max(0.0, 1.0 - abs(Double(subjCenter.x) - 0.5) * 3.0)
        if !isPureScene && (signature.symmetryScore >= 0.60 || (centerProximity >= 0.65 && subject.area < 0.42 && abs(subject.gazeDirectionX) < 0.14)) {
            let symPrior = 0.42 + signature.symmetryScore * 0.30 + centerProximity * 0.14
            if isFoodOrDish {
                add(.circle, .normal, symPrior + 0.18 + geomBoost * 0.5)
                add(.goldenSpiral, .normal, symPrior + 0.14 + geomBoost)
            } else {
                add(.centerVertical, .normal, symPrior + (isVerticalSubject ? 0.08 : 0.02))
                if subject.area >= 0.08 && subject.area <= 0.45 && signature.depthSeparation >= 0.38 {
                    add(.circle, .normal, symPrior + 0.10 + geomBoost)
                }
            }
            if signature.horizontalLineEnergy >= 0.25 && signature.verticalLineEnergy >= 0.25 {
                add(.cross, .normal, symPrior + 0.05 + geomBoost * 0.5)
            }
        } else if isFoodOrDish {
            add(.circle, .normal, 0.66 + geomBoost * 0.5)
            add(.goldenSpiral, .normal, 0.64 + geomBoost)
            add(.phiGrid, .normal, 0.62)
        }

        // --- B. Horizontal Bands (Landscapes, Horizons, Wide Subjects) ---
        if let hY = signature.dominantHorizonY {
            let sceneBoost: Double = isPureScene ? 0.18 : 0.06
            if hY < 0.44 {
                add(.oneThirdHorizontal, .normal, 0.64 + signature.horizontalLineEnergy * 0.28 + sceneBoost)
            } else if hY > 0.56 {
                add(.twoThirdsHorizontal, .normal, 0.64 + signature.horizontalLineEnergy * 0.28 + sceneBoost)
            } else {
                add(.centerHorizontal, .normal, 0.58 + signature.symmetryScore * 0.30 + sceneBoost)
            }
            add(.horizontalThirds, .normal, 0.56 + signature.horizontalLineEnergy * 0.24 + sceneBoost * 0.7)
        } else if isWideSubject || isPureScene {
            let hRule: CompositionGuideline = signature.openSpaceTop >= signature.openSpaceBottom
                ? .twoThirdsHorizontal
                : .oneThirdHorizontal
            add(hRule, .normal, 0.60 + signature.horizontalLineEnergy * 0.26)
            add(.phiGrid, .normal, 0.60 + signature.openSpaceTop * 0.12)
        }

        // --- C. Diagonals & Triangles (Calibrated — NO fake Triangle/V spam on random edge texture!) ---
        let maxDiag = max(signature.diagonalBackslashEnergy, signature.diagonalSlashEnergy)
        let diagAsymmetry = abs(signature.diagonalSlashEnergy - signature.diagonalBackslashEnergy)
        if maxDiag >= 0.25 && diagAsymmetry >= 0.05 {
            if signature.diagonalSlashEnergy >= signature.diagonalBackslashEnergy {
                add(.goldenTriangle, .normal, 0.50 + maxDiag * 0.52 + geomBoost)
                add(.diagonalBottomLeft, .normal, 0.48 + maxDiag * 0.46 + geomBoost)
                add(.baroqueDiagonal, .normal, 0.46 + maxDiag * 0.44 + geomBoost)
            } else {
                add(.goldenTriangle, .flipHorizontal, 0.50 + maxDiag * 0.52 + geomBoost)
                add(.diagonalTopLeft, .normal, 0.48 + maxDiag * 0.46 + geomBoost)
                add(.harmoniousTriangle, .flipHorizontal, 0.46 + maxDiag * 0.42 + geomBoost)
            }
        }
        // Triangle / V requires genuinely strong bilateral diagonals (>= 0.24 each) and is suppressed on close-up portraits
        let isCloseupPortrait = subject.isPortrait && subject.area > 0.14
        if !isCloseupPortrait &&
           signature.diagonalBackslashEnergy >= 0.24 &&
           signature.diagonalSlashEnergy >= 0.24 {
            let excess = (signature.diagonalBackslashEnergy - 0.22) + (signature.diagonalSlashEnergy - 0.22)
            add(.triangleV, .normal, 0.48 + excess * 0.65 + geomBoost * 0.7)
            if signature.symmetryScore >= 0.55 {
                add(.xDiagonal, .normal, 0.46 + signature.symmetryScore * 0.30 + geomBoost)
            }
        }

        // --- D. Converging Lines & Radial Depth ---
        if signature.convergingStrength >= 0.28, let vp = signature.convergingPoint {
            add(.convergingLines, .normal, 0.60 + signature.convergingStrength * 0.40 + geomBoost)
            add(Self.matchingRadialGuideline(for: vp), .normal, 0.54 + signature.radialStrength * 0.40 + geomBoost)
        } else if signature.radialStrength >= 0.38, let vp = signature.convergingPoint {
            add(Self.matchingRadialGuideline(for: vp), .normal, 0.54 + signature.radialStrength * 0.38 + geomBoost)
        }

        // --- E. Frame in Frame, L-Arrangement, S-Curve ---
        if signature.frameInFrameScore >= 0.28 {
            add(.frameInFrame, .normal, 0.60 + signature.frameInFrameScore * 0.42 + geomBoost)
        }
        if signature.sCurveScore >= 0.26 {
            add(.compoundCurve, .normal, 0.58 + signature.sCurveScore * 0.40 + geomBoost)
        }
        if !isPureScene && ((subjCenter.x < 0.44 && subjCenter.y > 0.50) || (subjCenter.x > 0.56 && subjCenter.y > 0.50)) {
            let orient: CompositionGuidelineOrientation = subjCenter.x > 0.5 ? .flipHorizontal : .normal
            add(.lArrangement, orient, 0.54 + signature.verticalLineEnergy * 0.18 + signature.horizontalLineEnergy * 0.18 + geomBoost * 0.5)
        }

        // --- F. Universal Editorial Baselines (Phi Grid & Rule of Thirds) ---
        add(.phiGrid, .normal, 0.58 + signature.depthSeparation * 0.14)
        add(.ruleOfThirds, .normal, 0.54 + (isPureScene ? 0.10 : 0.04))

        if let pref = preferredGuideline, pref.isVisible {
            add(pref, .normal, 0.92)
        }

        var bestByGuideline: [CompositionGuideline: (CompositionGuidelineOrientation, Double)] = [:]
        for item in guidelinePriors {
            if let existing = bestByGuideline[item.guideline] {
                if item.prior > existing.1 {
                    bestByGuideline[item.guideline] = (item.orientation, item.prior)
                }
            } else {
                bestByGuideline[item.guideline] = (item.orientation, item.prior)
            }
        }
        let topGuidelines = bestByGuideline
            .map { (guideline: $0.key, orientation: $0.value.0, prior: $0.value.1) }
            .sorted { $0.prior > $1.prior }
            .prefix(10)

        // 2. Build intentional photographic prime zoom stops strictly within [1.0, 5.0]
        let zoomRungs = buildZoomRungs(
            subject: subject,
            signature: signature,
            currentZoom: currentZoom,
            maxZoom: maxZoom,
            style: style
        )

        var candidates: [CandidateSpec] = []
        candidates.reserveCapacity(topGuidelines.count * zoomRungs.count)

        for entry in topGuidelines {
            let targetAnchor = chooseBestAnchor(
                for: entry.guideline,
                orientation: entry.orientation,
                subject: subject,
                signature: signature
            )
            for z in zoomRungs {
                let relZoom = max(1.0, z / max(1.0, currentZoom))
                let crop = computeCropRect(
                    subjectAnchor: subject.visualAnchor,
                    targetAnchor: targetAnchor,
                    subjectRect: subject.rect,
                    relativeZoom: relZoom
                )
                let projectedRect = projectSubject(subject.rect, into: crop)
                let projectedClips = AIComposeV2EdgeClip.detect(for: projectedRect, margin: 0.018)
                let clipPenalty: Double = projectedClips.isEmpty ? 0.0 : 0.16
                let projArea = Double(projectedRect.width * projectedRect.height)
                let fillBonus = subjectFillUtility(area: projArea, isPortrait: subject.isPortrait, style: style)
                let projectedAnchor = CGPoint(
                    x: projectedRect.midX,
                    y: subject.isPortrait ? projectedRect.minY + projectedRect.height * 0.28 : projectedRect.midY
                )
                let alignErr = CompositionGuidelineGeometry.alignmentError(
                    subjectAnchor: projectedAnchor,
                    guideline: entry.guideline,
                    orientation: entry.orientation
                )
                let alignBonus = max(0.0, 1.0 - alignErr * 4.0) * 0.22

                let geomScore = max(0.05, min(1.0, entry.prior * 0.58 + fillBonus * 0.26 + alignBonus - clipPenalty))
                candidates.append(CandidateSpec(
                    guideline: entry.guideline,
                    orientation: entry.orientation,
                    targetAnchor: targetAnchor,
                    idealCropRect: crop,
                    recommendedZoom: AIComposeV2FocalOptics.cleanZoomStop(z, maxZoom: maxZoom),
                    geometryPrior: geomScore
                ))
            }
        }
        return candidates
    }

    private func buildZoomRungs(
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        style: AIComposeV2FramingStyle
    ) -> [CGFloat] {
        var rungs: [CGFloat] = [AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)]

        // Anti-clip iron rule: never zoom tighter if the subject is clipped at any border or already fills frame
        guard subject.clippedEdges.isEmpty,
              subject.area < 0.44,
              subject.rect.width < 0.78,
              subject.rect.height < 0.80 else {
            return rungs
        }

        let targetArea: Double = {
            switch style {
            case .portraitTele: return subject.isPortrait ? 0.38 : 0.30
            case .editorial:    return subject.isPortrait ? 0.32 : 0.25
            case .geometric:    return subject.isPortrait ? 0.28 : 0.22
            }
        }()
        let idealScale = sqrt(targetArea / max(0.010, subject.area))
        let maxSafeScaleW = 0.78 / max(0.05, Double(subject.rect.width))
        let maxSafeScaleH = 0.80 / max(0.05, Double(subject.rect.height))
        let maxSafeScale = min(maxSafeScaleW, maxSafeScaleH)

        // Include prime optical focal stops (35mm 1.5x, 50mm 2.0x, 60mm 2.5x, 77mm 3.0x, 96mm 4.0x, 120mm 5.0x)
        let idealAbs = AIComposeV2FocalOptics.cleanZoomStop(
            currentZoom * CGFloat(min(idealScale, maxSafeScale)),
            maxZoom: maxZoom
        )
        if idealAbs > currentZoom + 0.18 && !rungs.contains(where: { abs($0 - idealAbs) < 0.16 }) {
            rungs.append(idealAbs)
        }

        let primeStops: [CGFloat] = [1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]
        for stop in primeStops where stop > currentZoom + 0.18 && stop <= maxZoom {
            let rel = Double(stop / max(1.0, currentZoom))
            guard rel <= maxSafeScale * 1.03 else { continue }
            if !rungs.contains(where: { abs($0 - stop) < 0.22 }) {
                rungs.append(stop)
            }
            if rungs.count >= 5 { break }
        }

        // If scene has border clutter or medium-sized subject, ensure at least 1.5x (35mm) or 2.0x (50mm) is evaluated
        if rungs.count == 1 && (signature.borderClutterScore > 0.24 || style == .portraitTele) && maxSafeScale >= 1.35 {
            let candidateStop = AIComposeV2FocalOptics.cleanZoomStop(
                min(maxZoom, currentZoom * CGFloat(min(1.5, maxSafeScale))),
                maxZoom: maxZoom
            )
            if candidateStop > currentZoom + 0.18 {
                rungs.append(candidateStop)
            }
        }
        return rungs.sorted()
    }

    private func chooseBestAnchor(
        for guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation,
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature
    ) -> CGPoint {
        let spec = CompositionGuidelineGeometry.spec(for: guideline, orientation: orientation)
        guard !spec.anchors.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        if spec.anchors.count == 1 { return spec.anchors[0] }
        return spec.anchors.min { a, b in
            anchorCost(a, subject: subject, signature: signature) < anchorCost(b, subject: subject, signature: signature)
        } ?? spec.anchors[0]
    }

    private func anchorCost(
        _ anchor: CGPoint,
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature
    ) -> Double {
        var cost = Double(hypot(anchor.x - subject.visualAnchor.x, anchor.y - subject.visualAnchor.y))
        if subject.gazeDirectionX > 0.14 && anchor.x > 0.52 { cost += 0.34 }
        if subject.gazeDirectionX < -0.14 && anchor.x < 0.48 { cost += 0.34 }
        if subject.isPortrait && anchor.y > 0.54 { cost += 0.28 }
        if anchor.x < 0.42 { cost -= signature.openSpaceRight * 0.11 }
        if anchor.x > 0.58 { cost -= signature.openSpaceLeft * 0.11 }
        return cost
    }

    private func computeCropRect(
        subjectAnchor: CGPoint,
        targetAnchor: CGPoint,
        subjectRect: CGRect,
        relativeZoom: CGFloat
    ) -> CGRect {
        let z = max(1.0, relativeZoom)
        let cropW = 1.0 / z
        let cropH = 1.0 / z
        var cropX = subjectAnchor.x - targetAnchor.x * cropW
        var cropY = subjectAnchor.y - targetAnchor.y * cropH
        cropX = max(0.0, min(1.0 - cropW, cropX))
        cropY = max(0.0, min(1.0 - cropH, cropY))

        if subjectRect.width <= cropW * 0.94 {
            if subjectRect.minX < cropX { cropX = max(0.0, subjectRect.minX - 0.015) }
            if subjectRect.maxX > cropX + cropW { cropX = min(1.0 - cropW, subjectRect.maxX - cropW + 0.015) }
        }
        if subjectRect.height <= cropH * 0.94 {
            if subjectRect.minY < cropY { cropY = max(0.0, subjectRect.minY - 0.015) }
            if subjectRect.maxY > cropY + cropH { cropY = min(1.0 - cropH, subjectRect.maxY - cropH + 0.015) }
        }
        return CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
    }

    private func projectSubject(_ rect: CGRect, into crop: CGRect) -> CGRect {
        let w = max(0.001, crop.width)
        let h = max(0.001, crop.height)
        return CGRect(
            x: (rect.minX - crop.minX) / w,
            y: (rect.minY - crop.minY) / h,
            width: rect.width / w,
            height: rect.height / h
        )
    }

    private func subjectFillUtility(area: Double, isPortrait: Bool, style: AIComposeV2FramingStyle) -> Double {
        let ideal: Double = {
            switch style {
            case .portraitTele: return isPortrait ? 0.36 : 0.28
            case .editorial:    return isPortrait ? 0.30 : 0.24
            case .geometric:    return isPortrait ? 0.26 : 0.20
            }
        }()
        let sigma = isPortrait ? 0.22 : 0.19
        let diff = area - ideal
        return exp(-(diff * diff) / (2.0 * sigma * sigma))
    }

    // MARK: - Stage 3B: Neural Scoring (1-Pass GAIC + Diverse Multi-Focal Top-6 SAMP & Charm)

    private func scoreAndRankCandidates(
        _ candidates: [CandidateSpec],
        ciImage: CIImage,
        cgImage: CGImage,
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature,
        currentZoom: CGFloat,
        style: AIComposeV2FramingStyle,
        cancellation: CompositionAnalysisCancellation,
        usedModels: inout [String]
    ) -> [AIComposeV2Plan] {
        var gaicScores = [Double](repeating: 0.55, count: candidates.count)
        if let gaicURL = GAICCompositionModel.defaultModelURL(),
           let gaic = GAICCompositionModel.cachedOrLoad(url: gaicURL) {
            let boxes = candidates.map(\.idealCropRect)
            if let mos = gaic.assessMOS(image: ciImage, boxes: boxes, cancellation: cancellation),
               mos.count == candidates.count {
                usedModels.append("GAICCompositionScorer")
                for i in 0..<mos.count {
                    gaicScores[i] = max(0.0, min(1.0, (mos[i] - 1.0) / 4.0))
                }
            }
        }

        // Balanced optical-zoom calibration (removes old artificial zoom suppression!)
        let benefitsFromTele = subject.clippedEdges.isEmpty && (
            subject.area < 0.18 ||
            signature.borderClutterScore > 0.26 ||
            (style == .portraitTele && subject.area < 0.28)
        )

        var prelimOrder: [(index: Int, prelim: Double)] = []
        prelimOrder.reserveCapacity(candidates.count)
        for i in 0..<candidates.count {
            let c = candidates[i]
            let relZoom = Double(c.recommendedZoom / max(1.0, currentZoom))
            let zoomAdj: Double = {
                if benefitsFromTele && relZoom >= 1.35 {
                    let styleExtra = (style == .portraitTele) ? 0.035 : 0.015
                    return min(0.075, (relZoom - 1.0) * 0.028 + styleExtra)
                }
                if !benefitsFromTele && relZoom > 1.25 {
                    return -min(0.030, (relZoom - 1.0) * 0.010)
                }
                return 0.0
            }()
            let prelim = 0.52 * gaicScores[i] + 0.48 * c.geometryPrior + zoomAdj
            prelimOrder.append((i, prelim))
        }
        prelimOrder.sort { $0.prelim > $1.prelim }

        // Pick top-6 candidates guaranteeing BOTH distinct guidelines AND distinct focal bands (wide vs tele)
        var deepIndices: [Int] = []
        var seenGuidelines: Set<CompositionGuideline> = []
        for entry in prelimOrder {
            let g = candidates[entry.index].guideline
            if !seenGuidelines.contains(g) {
                seenGuidelines.insert(g)
                deepIndices.append(entry.index)
                if deepIndices.count >= 4 { break }
            }
        }
        // Explicitly ensure at least 1 strong tele candidate (>= 1.5x) and 1 strong wide candidate (<= 1.35x) enter SAMP+Charm
        let hasTeleInDeep = deepIndices.contains { candidates[$0].recommendedZoom >= 1.5 }
        let hasWideInDeep = deepIndices.contains { candidates[$0].recommendedZoom <= 1.35 }
        if !hasTeleInDeep, let bestTele = prelimOrder.first(where: { candidates[$0.index].recommendedZoom >= 1.5 && !deepIndices.contains($0.index) }) {
            deepIndices.append(bestTele.index)
        }
        if !hasWideInDeep, let bestWide = prelimOrder.first(where: { candidates[$0.index].recommendedZoom <= 1.35 && !deepIndices.contains($0.index) }) {
            deepIndices.append(bestWide.index)
        }

        var sampScores = [Int: Double]()
        var charmScores = [Int: Double]()

        if let sampURL = CompositionResourceLocator.url(forResource: "SAMPComposition", withExtension: "mlmodelc"),
           let samp = PhotographicCompositionModel.cachedOrLoad(url: sampURL) {
            var ranSAMP = false
            for idx in deepIndices where !cancellation.isCancelled {
                autoreleasepool {
                    if let cropCG = Self.cropCGImage(cgImage, normalizedRect: candidates[idx].idealCropRect, maxSide: 320),
                       let res = samp.assess(cropCG, cancellation: cancellation) {
                        sampScores[idx] = max(0.0, min(1.0, (res.mean - 1.0) / 4.0))
                        ranSAMP = true
                    }
                }
            }
            if ranSAMP { usedModels.append("SAMPComposition") }
        }

        if let charmURL = CompositionResourceLocator.url(forResource: "CharmAesthetics", withExtension: "mlmodelc"),
           let posURL = CompositionResourceLocator.url(forResource: "CharmPositionEmbedding", withExtension: "bin"),
           let charm = CharmPhotographicModel.cachedOrLoad(url: charmURL, positionURL: posURL) {
            var ranCharm = false
            for idx in deepIndices where !cancellation.isCancelled {
                autoreleasepool {
                    if let cropCG = Self.cropCGImage(cgImage, normalizedRect: candidates[idx].idealCropRect, maxSide: 448),
                       let res = charm.assess(cropCG, cancellation: cancellation) {
                        charmScores[idx] = max(0.0, min(1.0, (res.mean - 1.0) / 4.0))
                        ranCharm = true
                    }
                }
            }
            if ranCharm { usedModels.append("CharmAesthetics") }
        }

        var plans: [AIComposeV2Plan] = []
        plans.reserveCapacity(deepIndices.count)
        for idx in deepIndices {
            let c = candidates[idx]
            let gScore = gaicScores[idx]
            let sScore = sampScores[idx] ?? gScore
            let chScore = charmScores[idx] ?? gScore
            let relZoom = Double(c.recommendedZoom / max(1.0, currentZoom))
            let zoomAdj: Double = benefitsFromTele && relZoom >= 1.35
                ? min(0.055, (relZoom - 1.0) * 0.022 + (style == .portraitTele ? 0.025 : 0.0))
                : (relZoom > 1.35 ? -min(0.024, (relZoom - 1.0) * 0.008) : 0.0)
            let composite = 0.32 * gScore + 0.24 * sScore + 0.22 * chScore + 0.22 * c.geometryPrior + zoomAdj

            let styleTag = Self.composeStyleTag(
                subject: subject,
                guideline: c.guideline,
                recommendedZoom: c.recommendedZoom
            )
            let editorialNote = Self.composeEditorialInsight(
                subject: subject,
                guideline: c.guideline,
                targetAnchor: c.targetAnchor,
                currentZoom: currentZoom,
                recommendedZoom: c.recommendedZoom,
                signature: signature
            )

            plans.append(AIComposeV2Plan(
                guideline: c.guideline,
                orientation: c.orientation,
                subject: subject,
                targetAnchor: c.targetAnchor,
                idealCropRect: c.idealCropRect,
                recommendedZoom: c.recommendedZoom,
                styleTagVietnamese: styleTag,
                initialCoachingText: editorialNote,
                gaicScore: gScore,
                sampScore: sScore,
                charmScore: chScore,
                geometryScore: c.geometryPrior,
                compositeScore: composite,
                sourceTag: "on-device"
            ))
        }

        return plans.sorted { $0.compositeScore > $1.compositeScore }
    }

    // MARK: - Stage 4: Calm Optical Alignment Telemetry (Zero Robotic Pan-Text Ping-Pong)

    /// Evaluates live alignment for Align Studio's Split-Crosshair Rangefinder at 60/120fps.
    /// Visual 2D direction is shown by the live Rangefinder crosshair & diamond; the short text note stays calm
    /// and photographic instead of oscillating between "sang trái / sang phải / nâng lên / hạ xuống".
    public static func evaluateLiveCoaching(
        liveSubjectRect: CGRect,
        plan: AIComposeV2Plan,
        currentZoom: CGFloat,
        rollDegrees: Double,
        alignedHoldDuration: TimeInterval
    ) -> AIComposeV2CoachingUpdate {
        let clipped = AIComposeV2EdgeClip.detect(for: liveSubjectRect)
        let liveAnchor = plan.subject.isPortrait
            ? CGPoint(x: liveSubjectRect.midX, y: liveSubjectRect.minY + liveSubjectRect.height * 0.28)
            : CGPoint(x: liveSubjectRect.midX, y: liveSubjectRect.midY)

        let needsZoom = abs(plan.recommendedZoom - currentZoom) >= 0.22
        let isPreviewingCrop = needsZoom && plan.idealCropRect.width < 0.93 && plan.idealCropRect.height < 0.93
        // When previewing a tighter focal length inside the Leica Brightline window, evaluate alignment
        // relative to `idealCropRect` so visual crosshair position and alignment score stay 100% in lockstep!
        let anchorInActiveFrame: CGPoint = {
            guard isPreviewingCrop else { return liveAnchor }
            return CGPoint(
                x: (liveAnchor.x - plan.idealCropRect.minX) / max(0.01, plan.idealCropRect.width),
                y: (liveAnchor.y - plan.idealCropRect.minY) / max(0.01, plan.idealCropRect.height)
            )
        }()

        let anchorDist = Double(hypot(plan.targetAnchor.x - anchorInActiveFrame.x, plan.targetAnchor.y - anchorInActiveFrame.y))
        let guideErr = CompositionGuidelineGeometry.alignmentError(
            subjectAnchor: anchorInActiveFrame,
            guideline: plan.guideline,
            orientation: plan.orientation
        )
        let effectiveErr = min(anchorDist, guideErr * 0.60 + anchorDist * 0.40)
        let progress = max(0.0, min(1.0, 1.0 - effectiveErr / 0.34))

        let rollPenalty = abs(rollDegrees) > 4.5 && (
            plan.guideline == .oneThirdHorizontal || plan.guideline == .twoThirdsHorizontal ||
            plan.guideline == .centerHorizontal || plan.guideline == .centerVertical
        )
        let isAligned = effectiveErr <= 0.068 && clipped.isEmpty && !rollPenalty
        let isReady = isAligned && alignedHoldDuration >= 0.35

        let instruction: String
        if isReady {
            instruction = needsZoom
                ? "Đã khớp · Thử \(AIComposeV2FocalOptics.compactFocalChip(plan.recommendedZoom))"
                : "Đã khớp bố cục · Bấm chụp"
        } else if isAligned {
            instruction = "Giữ yên máy…"
        } else if !clipped.isEmpty {
            instruction = conciseClipNote(clipped: clipped, subject: plan.subject)
        } else if rollPenalty {
            instruction = "Cân thẳng đường chân trời"
        } else {
            // Preserve the photographer's calm editorial insight (Cloud or Local) — zero robotic pan spam!
            instruction = plan.initialCoachingText
        }

        return AIComposeV2CoachingUpdate(
            instruction: instruction,
            alignmentProgress: isAligned ? max(0.92, progress) : progress,
            alignmentError: effectiveErr,
            isAligned: isAligned,
            isReadyToCapture: isReady,
            clippedEdges: clipped,
            needsZoomAction: needsZoom,
            recommendedZoom: plan.recommendedZoom,
            liveSubjectAnchor: liveAnchor,
            rollDegrees: rollDegrees
        )
    }

    // MARK: - Editorial Shot Tags & Calm Vietnamese Insights

    public static func composeStyleTag(
        subject: AIComposeV2Subject,
        guideline: CompositionGuideline,
        recommendedZoom: CGFloat
    ) -> String {
        let mm = AIComposeV2FocalOptics.focalLengthMM(for: recommendedZoom)
        if recommendedZoom >= 2.8 {
            return "Tele \(mm)mm"
        }
        if recommendedZoom >= 1.8 {
            return subject.isPortrait ? "Bán thân \(mm)mm" : "Cận \(mm)mm"
        }
        if recommendedZoom >= 1.35 {
            return "Gọn \(mm)mm"
        }
        switch guideline {
        case .goldenSpiral: return "Xoắn ốc \(mm)mm"
        case .frameInFrame: return "Khung lồng \(mm)mm"
        case .convergingLines, .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "Chiều sâu \(mm)mm"
        case .centerVertical, .centerHorizontal, .cross, .circle:
            return "Đối xứng \(mm)mm"
        case .oneThirdHorizontal, .twoThirdsHorizontal, .horizontalThirds:
            return "Toàn cảnh \(mm)mm"
        default:
            return "\(guideline.shortLabel) · \(mm)mm"
        }
    }

    public static func composeEditorialInsight(
        subject: AIComposeV2Subject,
        guideline: CompositionGuideline,
        targetAnchor: CGPoint,
        currentZoom: CGFloat,
        recommendedZoom: CGFloat,
        signature: AIComposeV2SceneSignature
    ) -> String {
        if !subject.clippedEdges.isEmpty {
            return conciseClipNote(clipped: subject.clippedEdges, subject: subject)
        }
        let mm = AIComposeV2FocalOptics.focalLengthMM(for: recommendedZoom)
        let nameLower = subject.displayNameVietnamese.lowercased()
        let dist = Double(hypot(targetAnchor.x - subject.visualAnchor.x, targetAnchor.y - subject.visualAnchor.y))

        if recommendedZoom >= currentZoom + 0.45 {
            if subject.isPortrait {
                return "Khung \(mm)mm gọn nền, nổi rõ \(nameLower)"
            }
            if signature.borderClutterScore > 0.25 {
                return "Cắt gọn viền rối ở tiêu cự \(mm)mm"
            }
            return "Tách rõ \(nameLower) ở tiêu cự \(mm)mm"
        }

        if dist <= 0.065 && abs(signature.horizonAngleDegrees) < 3.5 {
            return "Bố cục đã cân bằng · Khớp tâm để chụp"
        }

        if subject.isPortrait && abs(subject.gazeDirectionX) > 0.14 {
            return "Chừa khoảng thở theo hướng nhìn"
        }

        switch guideline {
        case .convergingLines, .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "Dẫn ánh nhìn theo chiều sâu phối cảnh"
        case .frameInFrame:
            return "Đóng khung tự nhiên làm nổi \(nameLower)"
        case .goldenSpiral:
            return "Dẫn mắt tự nhiên vào tâm xoắn ốc vàng"
        case .circle:
            return "Cô lập \(nameLower) gọn giữa khung hình"
        case .centerVertical, .centerHorizontal, .cross:
            return "Nhấn bố cục đối xứng tối giản"
        case .oneThirdHorizontal, .twoThirdsHorizontal, .horizontalThirds:
            return "Chia tầng trời đất cân bằng thoáng mắt"
        case .compoundCurve:
            return "Ôm theo đường cong dẫn mắt mềm mại"
        default:
            return "Đặt \(nameLower) vào \(shortVietnameseGuidePhrase(guideline))"
        }
    }

    /// Backwards-compatible wrapper used by existing regression tests.
    public static func composeCoachingSentence(
        subject: AIComposeV2Subject,
        guideline: CompositionGuideline,
        targetAnchor: CGPoint,
        currentZoom: CGFloat,
        recommendedZoom: CGFloat,
        rollDegrees: Double,
        isAligned: Bool
    ) -> String {
        if isAligned {
            return "Đã khớp bố cục · Bấm chụp"
        }
        if !subject.clippedEdges.isEmpty {
            return conciseClipNote(clipped: subject.clippedEdges, subject: subject)
        }
        if abs(rollDegrees) > 4.5 {
            return "Cân thẳng đường chân trời"
        }
        return composeEditorialInsight(
            subject: subject,
            guideline: guideline,
            targetAnchor: targetAnchor,
            currentZoom: currentZoom,
            recommendedZoom: recommendedZoom,
            signature: .neutral
        )
    }

    /// Replaces robotic directional-command sentences if returned by a third-party Cloud model.
    public static func sanitizeEditorialNote(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let lower = trimmed.lowercased()
        let roboticPatterns = [
            "dịch máy sang", "di chuyển máy sang", "nâng máy lên", "hạ máy xuống",
            "kéo máy sang", "đưa máy lên", "đưa máy xuống", "pan left", "pan right", "tilt up", "tilt down"
        ]
        if roboticPatterns.contains(where: { lower.contains($0) }) {
            return fallback
        }
        return String(trimmed.prefix(56))
    }

    private static func conciseClipNote(clipped: AIComposeV2EdgeClip, subject: AIComposeV2Subject) -> String {
        let nameLower = subject.displayNameVietnamese.lowercased()
        if clipped.contains(.left) { return "Mở rộng trái lấy trọn \(nameLower)" }
        if clipped.contains(.right) { return "Mở rộng phải lấy trọn \(nameLower)" }
        if clipped.contains(.top) { return "Lấy thêm khoảng trên cho \(nameLower)" }
        if clipped.contains(.bottom) {
            return (subject.isPortrait || subject.isAnimal)
                ? "Lấy trọn phần chân \(nameLower)"
                : "Lấy trọn phần dưới \(nameLower)"
        }
        return "Lấy trọn \(nameLower) vào khung"
    }

    private static func shortVietnameseGuidePhrase(_ g: CompositionGuideline) -> String {
        switch g {
        case .oneThirdVertical: return "trục dọc 1/3 trái"
        case .twoThirdsVertical: return "trục dọc 2/3 phải"
        case .centerVertical: return "trục đối xứng giữa"
        case .centerHorizontal: return "trục ngang giữa"
        case .oneThirdHorizontal: return "đường ngang 1/3 trên"
        case .twoThirdsHorizontal: return "đường ngang 2/3 dưới"
        case .verticalThirds: return "hai trục dọc 1/3"
        case .horizontalThirds: return "hai đường ngang 1/3"
        case .ruleOfThirds: return "điểm giao 1/3"
        case .phiGrid: return "điểm tỷ lệ vàng"
        case .goldenSpiral: return "tâm xoắn ốc vàng"
        case .goldenTriangle: return "tam giác vàng"
        case .harmoniousTriangle: return "tam giác hài hòa"
        case .baroqueDiagonal: return "đường chéo Baroque"
        case .diagonalTopLeft, .diagonalBottomLeft: return "đường chéo chính"
        case .triangleV: return "khối tam giác chữ V"
        case .xDiagonal: return "tâm giao chéo X"
        case .cross: return "tâm chữ thập"
        case .grid4x4: return "lưới 4×4"
        case .circle: return "vòng tròn tâm"
        case .frameInFrame: return "khung lồng trung tâm"
        case .diamond: return "khung hình thoi"
        case .lArrangement: return "bố cục chữ L"
        case .convergingLines: return "điểm hội tụ phối cảnh"
        case .radialCenter, .radialUpperLeft, .radialUpperRight, .radialLowerLeft, .radialLowerRight:
            return "tâm tia hội tụ"
        case .compoundCurve: return "đường cong chữ S"
        case .off: return "khung hình"
        }
    }

    // MARK: - Vision & Image Utilities

    private struct NativeVisionEntities {
        var faces: [(rect: CGRect, gazeX: Double, eyeAnchor: CGPoint)] = []
        var humans: [CGRect] = []
        var animals: [(rect: CGRect, label: String, confidence: Float)] = []
    }

    private func detectNativeVisionEntities(cgImage: CGImage) -> NativeVisionEntities {
        var out = NativeVisionEntities()
        let faceReq = VNDetectFaceLandmarksRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([faceReq, humanReq, animalReq])

        if let faces = faceReq.results {
            for face in faces where face.confidence >= 0.45 {
                let rect = MainSubjectTrackerMath.fromVisionRect(face.boundingBox)
                let yawVal = face.yaw?.doubleValue ?? 0.0
                let gazeX = max(-1.0, min(1.0, yawVal * 1.45))
                let eyeAnchor = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.36)
                out.faces.append((rect, gazeX, eyeAnchor))
            }
        }
        if let humans = humanReq.results {
            for h in humans where h.confidence >= 0.50 {
                out.humans.append(MainSubjectTrackerMath.fromVisionRect(h.boundingBox))
            }
        }
        if let animals = animalReq.results {
            for a in animals where a.confidence >= 0.45 {
                let label = a.labels.first?.identifier ?? "animal"
                out.animals.append((MainSubjectTrackerMath.fromVisionRect(a.boundingBox), label, a.confidence))
            }
        }
        return out
    }

    private func detectQuickHorizonDegrees(cgImage: CGImage) -> Double {
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        guard (try? handler.perform([req])) != nil,
              let obs = req.results?.first,
              obs.confidence >= 0.45 else {
            return 0.0
        }
        let deg = Double(obs.angle) * 180.0 / .pi
        return deg.isFinite ? max(-25.0, min(25.0, deg)) : 0.0
    }

    private func detectSalientSubjectRect(cgImage: CGImage) -> CGRect? {
        let objReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([objReq])
        if let first = objReq.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence }) {
            let rect = MainSubjectTrackerMath.fromVisionRect(first.boundingBox)
            let area = rect.width * rect.height
            if area >= 0.02 && area <= 0.80 { return rect }
        }
        let attReq = VNGenerateAttentionBasedSaliencyImageRequest()
        try? handler.perform([attReq])
        if let first = attReq.results?.first?.salientObjects?.first {
            let rect = MainSubjectTrackerMath.fromVisionRect(first.boundingBox)
            let area = rect.width * rect.height
            if area >= 0.02 && area <= 0.80 { return rect }
        }
        return nil
    }

    private static func matchingRadialGuideline(for vp: CGPoint) -> CompositionGuideline {
        if hypot(vp.x - 0.5, vp.y - 0.5) < 0.16 { return .radialCenter }
        if vp.x < 0.5 && vp.y < 0.5 { return .radialUpperLeft }
        if vp.x >= 0.5 && vp.y < 0.5 { return .radialUpperRight }
        if vp.x < 0.5 && vp.y >= 0.5 { return .radialLowerLeft }
        return .radialLowerRight
    }

    private func intersectionOverUnion(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let unionArea = Double(a.width * a.height + b.width * b.height) - interArea
        return unionArea > 1e-6 ? interArea / unionArea : 0
    }

    public static func localizedObjectName(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("person") || lower.contains("human") || lower.contains("woman") || lower.contains("man") { return "Người" }
        if lower.contains("handbag") || lower.contains("bag") || lower.contains("backpack") || lower.contains("purse") { return "Túi" }
        if lower.contains("cat") { return "Mèo" }
        if lower.contains("dog") { return "Chó" }
        if lower.contains("bird") { return "Chim" }
        if lower.contains("cup") || lower.contains("mug") || lower.contains("coffee") || lower.contains("glass") { return "Ly nước" }
        if lower.contains("bottle") { return "Chai" }
        if lower.contains("food") || lower.contains("dish") || lower.contains("cake") || lower.contains("pizza") || lower.contains("bowl") || lower.contains("plate") { return "Món ăn" }
        if lower.contains("flower") || lower.contains("plant") || lower.contains("tree") || lower.contains("leaf") { return "Hoa lá" }
        if lower.contains("car") || lower.contains("motorcycle") || lower.contains("bicycle") || lower.contains("bus") { return "Xe" }
        if lower.contains("building") || lower.contains("tower") || lower.contains("house") || lower.contains("bridge") { return "Kiến trúc" }
        if lower.contains("phone") || lower.contains("laptop") || lower.contains("camera") || lower.contains("watch") { return "Thiết bị" }
        if lower.contains("chair") || lower.contains("table") || lower.contains("sofa") || lower.contains("lamp") { return "Đồ vật" }
        if lower.contains("shoe") || lower.contains("sneaker") || lower.contains("hat") { return "Phụ kiện" }
        if lower.contains("book") { return "Sách" }
        return "Chủ thể"
    }

    private static func makeUprightAnalysisCGImage(from ciImage: CIImage, maxSide: CGFloat) -> CGImage? {
        let extent = ciImage.extent
        guard extent.width > 4, extent.height > 4 else { return nil }
        let scale = min(1.0, maxSide / max(extent.width, extent.height))
        let scaled = scale < 0.999 ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ciImage
        let cs = CGColorSpaceCreateDeviceRGB()
        return CompositionImageRenderer.createSharedCGImage(scaled, from: scaled.extent, colorSpace: cs)
    }

    private static func cropCGImage(_ image: CGImage, normalizedRect: CGRect, maxSide: Int) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let pxRect = CGRect(
            x: max(0, min(w - 4, normalizedRect.minX * w)),
            y: max(0, min(h - 4, normalizedRect.minY * h)),
            width: max(4, min(w, normalizedRect.width * w)),
            height: max(4, min(h, normalizedRect.height * h))
        ).integral
        guard let cropped = image.cropping(to: pxRect) else { return nil }
        let cw = cropped.width
        let ch = cropped.height
        let largest = max(cw, ch)
        if largest <= maxSide { return cropped }
        let ratio = CGFloat(maxSide) / CGFloat(largest)
        let outW = max(8, Int((CGFloat(cw) * ratio).rounded()))
        let outH = max(8, Int((CGFloat(ch) * ratio).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return cropped }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage() ?? cropped
    }

    private static func makePixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        let w = min(640, cgImage.width)
        let h = max(8, Int((CGFloat(cgImage.height) * CGFloat(w) / CGFloat(max(1, cgImage.width))).rounded()))
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let buffer = pb,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buffer
    }

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
