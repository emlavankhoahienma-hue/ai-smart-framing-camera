//
//  AIComposeV2Engine.swift
//  AISmartFramingCamera
//
//  Next-Gen 4-Stage AI Compose 2 On-Device Engine (Align Studio Optical Director).
//  Strictly isolated from AI Compose 1 (zero edits to any AI Compose 1 file).
//  Pipeline:
//    Stage 1: Multi-Entity Perception (User Double-Tap Lock > Apple Vision Faces/Gaze/Bodies/Animals
//             + OpenWorld YOLOE) retaining ALL subjects for group integrity & distractor detection.
//    Stage 2: DepthAnythingV2 + C++20 `NativeComposeV2VisionLab` (CIE L*a*b* directional lighting,
//             noise-filtered connected line segments, RANSAC vanishing point, 6-channel SAT integral maps).
//    Stage 3: `AIComposeV2SceneClassifier` (12 genres) -> `AIComposeV2ShotArchitect` (portrait anatomy
//             cut-lines + O(1) SAT distraction-elimination crops + exact 3D `worldAimPoint`) ->
//             1-Pass GAIC + Top-6 SAMP & Charm neural fusion -> 3 Contrasting Editorial Shot Roles.
//    Stage 4: Live 120Hz `AIComposeV2LiveCoach` + `AIComposeV2DirectorService` integration.
//

import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Fast (~18ms) on-device Vision + C++20 Vision Lab grounding snapshot shared with `AIComposeV2CloudAdvisor`
/// so Cloud Vision benefits from real face/gaze/group/lighting/VP/horizon telemetry AND O(1) C++20 crop
/// post-scoring without drawing any markings onto the uploaded JPEG.
public struct AIComposeV2QuickGrounding: Sendable {
    public let primarySubjectRect: CGRect?
    public let primaryFocusPoint: CGPoint?
    public let isPortrait: Bool
    public let gazeDirectionX: Double
    public let labelVietnamese: String?
    public let horizonAngleDegrees: Double
    public let understanding: AIComposeV2SceneUnderstanding?
    public let visionLab: NativeComposeV2VisionLab?

    public init(
        primarySubjectRect: CGRect?,
        primaryFocusPoint: CGPoint?,
        isPortrait: Bool,
        gazeDirectionX: Double,
        labelVietnamese: String?,
        horizonAngleDegrees: Double,
        understanding: AIComposeV2SceneUnderstanding? = nil,
        visionLab: NativeComposeV2VisionLab? = nil
    ) {
        self.primarySubjectRect = primarySubjectRect
        self.primaryFocusPoint = primaryFocusPoint
        self.isPortrait = isPortrait
        self.gazeDirectionX = gazeDirectionX
        self.labelVietnamese = labelVietnamese
        self.horizonAngleDegrees = horizonAngleDegrees
        self.understanding = understanding
        self.visionLab = visionLab
    }

    public static let empty = AIComposeV2QuickGrounding(
        primarySubjectRect: nil,
        primaryFocusPoint: nil,
        isPortrait: false,
        gazeDirectionX: 0,
        labelVietnamese: nil,
        horizonAngleDegrees: 0,
        understanding: nil,
        visionLab: nil
    )
}

public final class AIComposeV2Engine: @unchecked Sendable {
    public static let shared = AIComposeV2Engine()
    private let analyzeLock = NSLock()
    private let depthRenderer = CompositionImageRenderer()

    public init() {}

    // MARK: - Fast Vision + C++20 Vision Lab Grounding Helper (~18ms, 0 CoreML RAM)

    public func extractQuickGrounding(
        cgImage: CGImage,
        lockedMainSubjectRect: CGRect? = nil
    ) -> AIComposeV2QuickGrounding {
        let vision = detectNativeVisionEntities(cgImage: cgImage)
        let entities = assembleEntities(
            visionContext: vision,
            openWorldDetections: [],
            lockedMainSubjectRect: lockedMainSubjectRect,
            cgImage: cgImage
        )
        let labBundle = AIComposeV2GeometryAnalyzer.analyzeWithVisionLab(
            cgImage: cgImage,
            subjectRect: entities.primarySubject?.rect,
            depthGrid: nil,
            depthSide: 0
        )
        let understanding = AIComposeV2SceneClassifier.classify(
            entities: entities,
            nativeVision: labBundle.nativeAnalysis,
            horizonAngleDegrees: labBundle.signature.horizonAngleDegrees
        )

        let hero = entities.primarySubject
        return AIComposeV2QuickGrounding(
            primarySubjectRect: hero?.rect,
            primaryFocusPoint: hero?.visualAnchor,
            isPortrait: hero?.isPortrait ?? false,
            gazeDirectionX: hero?.gazeDirectionX ?? 0,
            labelVietnamese: hero?.displayNameVietnamese,
            horizonAngleDegrees: labBundle.signature.horizonAngleDegrees,
            understanding: understanding,
            visionLab: labBundle.lab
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
        analyzeLock.lock()
        defer { analyzeLock.unlock() }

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

        // Always release heavy one-shot CoreML models even on cancellation or early return.
        defer {
            depthRenderer.releaseDepthModel()
            OpenWorldSubjectDetector.shared.releaseCachedModel()
            GAICCompositionModel.clearCache()
            CharmPhotographicModel.clearCache()
            PhotographicCompositionModel.clearCache()
            _ = CompositionMemoryBudget.trimForReserve()
        }

        let safeCurrentZoom = max(1.0, min(5.0, currentZoom))
        let safeMaxZoom = max(safeCurrentZoom, min(5.0, maxZoom))
        var usedModels: [String] = []

        // ------------------------------------------------------------------
        // STAGE 1: Multi-Entity Perception (User Lock > Apple Vision + OpenWorld)
        // ------------------------------------------------------------------
        let (entities, stage1Models) = perceiveAllEntities(
            pixelBuffer: pixelBuffer,
            cgImage: cgImage,
            lockedMainSubjectRect: lockedMainSubjectRect,
            cancellation: cancellation
        )
        usedModels.append(contentsOf: stage1Models)
        if isCancelled() || cancellation.isCancelled { return nil }

        // ------------------------------------------------------------------
        // STAGE 2: DepthAnythingV2 + C++20 Vision Lab (CIE Lab + LSD + VP + 6-Ch SAT)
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

        let labBundle = AIComposeV2GeometryAnalyzer.analyzeWithVisionLab(
            cgImage: cgImage,
            subjectRect: entities.primarySubject?.rect,
            depthGrid: depthGrid,
            depthSide: 64
        )
        usedModels.append("NativeComposeV2VisionLab")

        let understanding = AIComposeV2SceneClassifier.classify(
            entities: entities,
            nativeVision: labBundle.nativeAnalysis,
            horizonAngleDegrees: labBundle.signature.horizonAngleDegrees
        )

        // ------------------------------------------------------------------
        // STAGE 3: ShotArchitect (12-Genre x 31-Guideline x O(1) SAT Refinement)
        //          + Single-Pass GAIC + Diverse Top-6 SAMP & Charm Neural Fusion
        // ------------------------------------------------------------------
        let shotCandidates = AIComposeV2ShotArchitect.buildCandidates(
            understanding: understanding,
            visionLab: labBundle.lab,
            currentZoom: safeCurrentZoom,
            maxZoom: safeMaxZoom,
            preferredGuideline: preferredGuideline,
            style: config.framingStyle
        )
        guard !shotCandidates.isEmpty else { return nil }

        let rankedPlans = scoreAndRankCandidates(
            shotCandidates,
            understanding: understanding,
            ciImage: ciImage,
            cgImage: cgImage,
            currentZoom: safeCurrentZoom,
            style: config.framingStyle,
            cancellation: cancellation,
            usedModels: &usedModels
        )

        guard let selection = AIComposeV2ShotArchitect.selectContrastingPlans(
            from: rankedPlans,
            understanding: understanding
        ) else {
            return nil
        }

        let elapsedMs = max(0.1, (Self.monotonicTime() - startTime) * 1000.0)
        return AIComposeV2Result(
            primaryPlan: selection.primary,
            alternativePlans: selection.alternatives,
            sceneSignature: understanding.signature,
            genre: understanding.genre,
            analysisDurationMs: elapsedMs,
            usedModels: Array(NSOrderedSet(array: usedModels).compactMap { $0 as? String })
        )
    }

    // MARK: - Stage 1: Multi-Entity Perception

    private func perceiveAllEntities(
        pixelBuffer: CVPixelBuffer?,
        cgImage: CGImage,
        lockedMainSubjectRect: CGRect?,
        cancellation: CompositionAnalysisCancellation
    ) -> (AIComposeV2PerceivedEntities, [String]) {
        var models: [String] = []
        let visionContext = detectNativeVisionEntities(cgImage: cgImage)
        models.append("AppleVisionEntities")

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
        OpenWorldSubjectDetector.shared.releaseCachedModel()

        let entities = assembleEntities(
            visionContext: visionContext,
            openWorldDetections: openWorldDetections,
            lockedMainSubjectRect: lockedMainSubjectRect,
            cgImage: cgImage
        )
        return (entities, models)
    }

    private func assembleEntities(
        visionContext: NativeVisionEntities,
        openWorldDetections: [DirectorDetection],
        lockedMainSubjectRect: CGRect?,
        cgImage: CGImage
    ) -> AIComposeV2PerceivedEntities {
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

        // User Double-Tap Lock overrides automatic hero selection while preserving secondary detections!
        if let rawLocked = lockedMainSubjectRect {
            let lockedRect = MainSubjectTrackerMath.clampNormalizedRect(rawLocked)
            let matchedFace = visionContext.faces.first {
                intersectionOverUnion(lockedRect, $0.rect) >= 0.15 ||
                lockedRect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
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
            } else if let match = openWorldDetections.max(by: {
                intersectionOverUnion(lockedRect, $0.boundingBox) < intersectionOverUnion(lockedRect, $1.boundingBox)
            }), intersectionOverUnion(lockedRect, match.boundingBox) >= 0.28 {
                label = match.label
                vnName = Self.localizedObjectName(match.label)
            }

            let anchor = matchedFace?.eyeAnchor ?? (
                isPortrait
                    ? CGPoint(x: lockedRect.midX, y: lockedRect.minY + lockedRect.height * 0.28)
                    : CGPoint(x: lockedRect.midX, y: lockedRect.midY)
            )
            let lockedHero = AIComposeV2Subject(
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
            let allSubjs = [lockedHero] + candidates.map(\.subject)
            return AIComposeV2PerceivedEntities(
                primarySubject: lockedHero,
                allSubjects: allSubjs,
                faceCount: visionContext.faces.count,
                humanCount: visionContext.humans.count,
                animalCount: visionContext.animals.count,
                userLockedRect: lockedRect
            )
        }

        if candidates.isEmpty, let salientRect = detectSalientSubjectRect(cgImage: cgImage) {
            let subj = AIComposeV2Subject(
                rect: salientRect,
                rawLabel: "salient_object",
                displayNameVietnamese: "Chủ thể",
                confidence: 0.62
            )
            candidates.append((subj, subjectProminence(subj)))
        }

        let sorted = candidates.sorted { $0.prominence > $1.prominence }.map(\.subject)
        return AIComposeV2PerceivedEntities(
            primarySubject: sorted.first,
            allSubjects: sorted,
            faceCount: visionContext.faces.count,
            humanCount: visionContext.humans.count,
            animalCount: visionContext.animals.count,
            userLockedRect: nil
        )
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

    // MARK: - Stage 3B: Neural Scoring (1-Pass GAIC + Diverse Top-6 SAMP & Charm + C++20 Optical SAT)

    private func scoreAndRankCandidates(
        _ candidates: [AIComposeV2ShotCandidate],
        understanding: AIComposeV2SceneUnderstanding,
        ciImage: CIImage,
        cgImage: CGImage,
        currentZoom: CGFloat,
        style: AIComposeV2FramingStyle,
        cancellation: CompositionAnalysisCancellation,
        usedModels: inout [String]
    ) -> [AIComposeV2Plan] {
        let subject = understanding.heroSubject
        let signature = understanding.signature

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

        let benefitsFromTele = subject.clippedEdges.isEmpty && understanding.groupBoundingRect == nil && (
            subject.area < 0.18 ||
            signature.borderClutterScore > 0.26 ||
            !understanding.edgeDistractors.isEmpty ||
            (style == .portraitTele && subject.area < 0.30)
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
            let prelim = 0.46 * gaicScores[i] + 0.34 * c.geometryPrior + 0.20 * c.opticalScore + zoomAdj
            prelimOrder.append((i, prelim))
        }
        prelimOrder.sort { $0.prelim > $1.prelim }

        // Select diverse Top-6 guaranteeing distinct guidelines + wide & tele representation for SAMP + Charm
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
            let composite = 0.28 * gScore + 0.22 * sScore + 0.20 * chScore + 0.16 * c.geometryPrior + 0.14 * c.opticalScore + zoomAdj

            let styleTag = AIComposeV2LiveCoach.composeStyleTag(
                subject: subject,
                genre: understanding.genre,
                guideline: c.guideline,
                recommendedZoom: c.recommendedZoom,
                portraitCutLabel: c.portraitCutLabel
            )
            let editorialNote = AIComposeV2LiveCoach.composeEditorialInsight(
                subject: subject,
                genre: understanding.genre,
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
                worldAimPoint: c.worldAimPoint,
                idealCropRect: c.idealCropRect,
                recommendedZoom: c.recommendedZoom,
                styleTagVietnamese: styleTag,
                initialCoachingText: editorialNote,
                genre: understanding.genre,
                shotRole: c.shotRoleHint,
                opticalScore: c.opticalScore,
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

    // MARK: - Stage 4: Backwards-Compatible Coaching Helpers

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

        let horizonSensitive = plan.genre.isHorizonSensitive || AIComposeV2LiveCoach.isHorizonSensitiveGuideline(plan.guideline)
        let rollPenalty = abs(rollDegrees) > 4.5 && horizonSensitive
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
            instruction = AIComposeV2LiveCoach.conciseClipNote(clipped: clipped, subject: plan.subject)
        } else if rollPenalty {
            instruction = "Cân thẳng đường chân trời"
        } else {
            instruction = plan.initialCoachingText
        }

        let liveAim = CGPoint(
            x: max(0.04, min(0.96, 0.5 + (liveAnchor.x - plan.targetAnchor.x))),
            y: max(0.04, min(0.96, 0.5 + (liveAnchor.y - plan.targetAnchor.y)))
        )
        let breakdown = AIComposeV2ScoreBreakdown(
            alignmentScore: Int((progress * 100.0).rounded()),
            horizonScore: max(40, Int((100.0 - abs(rollDegrees) * 6.0).rounded())),
            borderCleanScore: Int((plan.opticalScore * 100.0).rounded()),
            framingScore: Int((plan.compositeScore * 100.0).rounded()),
            exposureScore: 84
        )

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
            rollDegrees: rollDegrees,
            filteredAimPoint: liveAim,
            rawAimPoint: liveAim,
            isAimOnScreen: true,
            aimErrorDegrees: effectiveErr * 45.0,
            alignPhase: isReady ? .ready : (isAligned ? .locked : .approaching),
            scoreBreakdown: breakdown,
            isVisualVerified: true,
            visualConfidence: 0.85
        )
    }

    public static func composeStyleTag(
        subject: AIComposeV2Subject,
        guideline: CompositionGuideline,
        recommendedZoom: CGFloat
    ) -> String {
        AIComposeV2LiveCoach.composeStyleTag(
            subject: subject,
            genre: subject.isPortrait ? .portraitFullBody : .generalScene,
            guideline: guideline,
            recommendedZoom: recommendedZoom
        )
    }

    public static func composeEditorialInsight(
        subject: AIComposeV2Subject,
        guideline: CompositionGuideline,
        targetAnchor: CGPoint,
        currentZoom: CGFloat,
        recommendedZoom: CGFloat,
        signature: AIComposeV2SceneSignature
    ) -> String {
        AIComposeV2LiveCoach.composeEditorialInsight(
            subject: subject,
            genre: subject.isPortrait ? .portraitFullBody : .generalScene,
            guideline: guideline,
            targetAnchor: targetAnchor,
            currentZoom: currentZoom,
            recommendedZoom: recommendedZoom,
            signature: signature
        )
    }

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
            return AIComposeV2LiveCoach.conciseClipNote(clipped: subject.clippedEdges, subject: subject)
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
