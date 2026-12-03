//
//  AIComposeV2Engine.swift
//  AISmartFramingCamera
//
//  Brand-new 4-stage AI Compose 2 (Beta) composition & zoom (1.0x–5.0x) engine.
//  Strictly isolated from AI Compose 1 (zero edits to any AI Compose 1 file).
//  Cherry-picks the strongest existing on-device CoreML models read-only under CompositionMemoryBudget:
//    Stage 1: User Double-Tap Main Subject (priority #1) + OpenWorldPhotoYOLOE + ForegroundInstanceMask
//             + Native Apple Vision Face Landmarks (gaze yaw), Human, Animal, Objectness/Attention Saliency
//    Stage 2: DepthAnythingV2SmallF16 (foreground separation & depth portals) + AIComposeV2GeometryAnalyzer
//    Stage 3: 31-Guideline Geometry-First Candidate Synthesis x Zoom (1.0x–5.0x)
//             -> Single-pass GAICCompositionScorer (256 crops)
//             -> Top-4 distinct guideline rerank with SAMPComposition + CharmAesthetics (DINOv2-small)
//    Stage 4: Zero-neural-cost Real-Time Coaching Engine (live pan/tilt/clipping/zoom/alignment feedback)
//

import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision
#if canImport(QuartzCore)
import QuartzCore
#endif

public final class AIComposeV2Engine: @unchecked Sendable {
    public static let shared = AIComposeV2Engine()
    private let depthRenderer = CompositionImageRenderer()

    public init() {}

    // MARK: - Main Entry Point (Upright CVPixelBuffer or CGImage)

    /// Runs the full 4-stage AI Compose 2 pipeline on an upright frame.
    /// Safe to invoke on background QoS `.userInitiated`; manages `CompositionMemoryBudget` cleanly.
    public func analyze(
        pixelBuffer: CVPixelBuffer? = nil,
        cgImage inputCGImage: CGImage? = nil,
        currentZoom: CGFloat = 1.0,
        maxZoom: CGFloat = 5.0,
        lockedMainSubjectRect: CGRect? = nil,
        preferredGuideline: CompositionGuideline? = nil,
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
        // STAGE 3: 31-Guideline Candidate Synthesis x Zoom (1.0x–5.0x)
        //          + Single-pass GAIC + Top-4 SAMP & Charm Rerank
        // ------------------------------------------------------------------
        let rawCandidates = synthesizeCandidates(
            subject: effectiveSubject,
            signature: signature,
            currentZoom: safeCurrentZoom,
            maxZoom: safeMaxZoom,
            preferredGuideline: preferredGuideline
        )
        guard !rawCandidates.isEmpty else { return nil }

        let rankedPlans = scoreAndRankCandidates(
            rawCandidates,
            ciImage: ciImage,
            cgImage: cgImage,
            subject: effectiveSubject,
            signature: signature,
            currentZoom: safeCurrentZoom,
            cancellation: cancellation,
            usedModels: &usedModels
        )
        guard let best = rankedPlans.first else { return nil }

        // Select up to 2 runner-up plans from DISTINCT guidelines so tapping the top pill gives genuinely different ideas
        var alternatives: [AIComposeV2Plan] = []
        var seenGuidelines: Set<CompositionGuideline> = [best.guideline]
        for plan in rankedPlans.dropFirst() {
            if !seenGuidelines.contains(plan.guideline) {
                seenGuidelines.insert(plan.guideline)
                alternatives.append(plan)
                if alternatives.count >= 2 { break }
            }
        }

        // Proactively release heavy one-shot CoreML models after planning so live 20Hz tracking
        // and subsequent photo capture / Live Photo have maximum clean RAM headroom on 4–8GB iPhones.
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

        // Native Apple Vision Face Landmarks (gaze yaw!), Human, Animal (0 extra CoreML RAM, ~12ms)
        let visionContext = detectNativeVisionEntities(cgImage: cgImage)
        models.append("AppleVisionEntities")

        // If user explicitly double-tapped to lock Main Subject, honor that box as #1 priority!
        if let rawLocked = lockedMainSubjectRect {
            let lockedRect = MainSubjectTrackerMath.clampNormalizedRect(rawLocked)
            // Enrich label & portrait/gaze metadata if a face or OpenWorld box overlaps cleanly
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
                vnName = "Chủ thể"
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

        // Open-vocabulary subject + foreground instance detection (handles bags, cups, products, etc.)
        var openWorldDetections: [DirectorDetection] = []
        if let pb = pixelBuffer {
            openWorldDetections = OpenWorldSubjectDetector.shared.detect(
                pixelBuffer: pb,
                orientation: .up,
                cancellation: cancellation,
                preferSequential: true
            )
            if !openWorldDetections.isEmpty {
                models.append("OpenWorldPhotoYOLOE")
            }
        } else if let tempPB = Self.makePixelBuffer(from: cgImage) {
            openWorldDetections = OpenWorldSubjectDetector.shared.detect(
                pixelBuffer: tempPB,
                orientation: .up,
                cancellation: cancellation,
                preferSequential: true
            )
            if !openWorldDetections.isEmpty {
                models.append("OpenWorldPhotoYOLOE")
            }
        }

        // Build unified candidate list & score prominence (semantic class + size + centrality + portrait bonus)
        var candidates: [(subject: AIComposeV2Subject, prominence: Double)] = []

        // 1. Human bodies / portraits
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
            let prom = subjectProminence(subj) + (matchingFace != nil ? 0.34 : 0.20)
            candidates.append((subj, prom))
        }

        // Standalone close-up faces (if no body box captured them)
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

        // 2. Animals / Pets
        for animal in visionContext.animals {
            let subj = AIComposeV2Subject(
                rect: animal.rect,
                rawLabel: animal.label,
                displayNameVietnamese: Self.localizedObjectName(animal.label),
                confidence: Double(animal.confidence),
                isAnimal: true
            )
            candidates.append((subj, subjectProminence(subj) + 0.26))
        }

        // 3. OpenWorld YOLOE & Foreground Instance Masks
        for det in openWorldDetections {
            let r = MainSubjectTrackerMath.clampNormalizedRect(det.boundingBox)
            let area = Double(r.width * r.height)
            guard area >= 0.008 && area <= 0.82 else { continue }
            // Skip duplicate person boxes already covered by Vision Face+Body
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
            // Named open-world object strongly outranks generic foreground blobs (especially huge
            // foreground masks covering >42% of landscape terrain!)
            let isGenericMask = (det.domain == .foregroundMask)
            let giantBlobPenalty: Double = (isGenericMask && area > 0.42) ? -0.32 : 0.0
            let labelBonus: Double = isGenericMask ? (0.04 + giantBlobPenalty) : 0.22
            candidates.append((subj, subjectProminence(subj) + labelBonus))
        }

        // Release OpenWorld YOLOE immediately after Stage 1 so Stage 2 (DepthAnythingV2) and
        // Stage 3 (GAIC + SAMP + Charm) never overlap its weights in RAM.
        OpenWorldSubjectDetector.shared.releaseCachedModel()

        // 4. Fallback Apple Vision Objectness Saliency if nothing concrete was found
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
            // Penalize huge background/terrain blobs (> 45% area) so tight real objects win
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

    // MARK: - Stage 3A: Diverse 31-Guideline x Multi-Scale Zoom Candidate Synthesis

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
        preferredGuideline: CompositionGuideline?
    ) -> [CandidateSpec] {
        // 1. Score geometric affinity across the 31 guidelines (prevents blind Rule-of-Thirds collapse!)
        var guidelinePriors: [(guideline: CompositionGuideline, orientation: CompositionGuidelineOrientation, prior: Double)] = []

        func add(_ g: CompositionGuideline, _ orient: CompositionGuidelineOrientation = .normal, _ prior: Double) {
            guidelinePriors.append((g, orient, max(0.05, min(1.0, prior))))
        }

        let subjCenter = subject.visualAnchor
        let isVerticalSubject = subject.aspectRatio < 0.85 || subject.isPortrait
        let isWideSubject = subject.aspectRatio > 1.22
        let isFoodOrDish = subject.displayNameVietnamese == "Món ăn" || subject.displayNameVietnamese == "Ly nước"
        let isGenericLargeForeground = (subject.rawLabel == "foreground_instance" || subject.rawLabel == "salient_object") && subject.area > 0.34
        let isPureScene = subject.rawLabel == "scene" || isGenericLargeForeground

        // --- A. Vertical Single-Line & Golden Spiral Rules (1/3 Vertical, 2/3 Vertical, Golden Spiral) ---
        let preferLeftThird = (subject.gazeDirectionX > 0.12)
            || (subject.clippedEdges.contains(.left))
            || (subjCenter.x < 0.46 && signature.openSpaceRight >= signature.openSpaceLeft - 0.08)
        let preferRightThird = (subject.gazeDirectionX < -0.12)
            || (subject.clippedEdges.contains(.right))
            || (subjCenter.x > 0.54 && signature.openSpaceLeft >= signature.openSpaceRight - 0.08)

        if preferLeftThird && !isPureScene {
            let boost = (subject.gazeDirectionX > 0.12 ? 0.18 : 0.0)
                + (subject.clippedEdges.contains(.left) ? 0.14 : 0.0)
                + (signature.openSpaceRight * 0.14)
                + (isVerticalSubject ? 0.10 : 0.05)
            add(.oneThirdVertical, .normal, 0.54 + boost)
            add(.goldenSpiral, .flipHorizontal, 0.52 + boost * 0.85)
        }
        if preferRightThird && !isPureScene {
            let boost = (subject.gazeDirectionX < -0.12 ? 0.18 : 0.0)
                + (subject.clippedEdges.contains(.right) ? 0.14 : 0.0)
                + (signature.openSpaceLeft * 0.14)
                + (isVerticalSubject ? 0.10 : 0.05)
            add(.twoThirdsVertical, .normal, 0.54 + boost)
            add(.goldenSpiral, .normal, 0.52 + boost * 0.85)
        }

        // Center Vertical / Cross / Circle / Diamond — reserved for genuine symmetry or tight centered heroes
        // (never auto-inflated for wide landscapes or huge generic blobs!)
        let centerProximity = max(0.0, 1.0 - abs(Double(subjCenter.x) - 0.5) * 3.2)
        if !isPureScene && (signature.symmetryScore >= 0.64 || (centerProximity >= 0.68 && subject.area < 0.38 && abs(subject.gazeDirectionX) < 0.12)) {
            let symPrior = 0.36 + signature.symmetryScore * 0.30 + centerProximity * 0.14
            if isFoodOrDish {
                add(.circle, .normal, symPrior + 0.18)
                add(.goldenSpiral, .normal, symPrior + 0.12)
            } else {
                add(.centerVertical, .normal, symPrior + (isVerticalSubject ? 0.06 : 0.0))
                if subject.area >= 0.10 && subject.area <= 0.45 && signature.depthSeparation >= 0.40 {
                    add(.circle, .normal, symPrior + 0.10)
                }
            }
            if signature.horizontalLineEnergy >= 0.25 && signature.verticalLineEnergy >= 0.25 {
                add(.cross, .normal, symPrior + 0.04)
            }
        } else if isFoodOrDish {
            add(.circle, .normal, 0.60)
            add(.goldenSpiral, .normal, 0.58)
            add(.phiGrid, .normal, 0.58)
        }

        // --- B. Horizontal Bands (Landscapes, Horizons, Wide Subjects) ---
        if let hY = signature.dominantHorizonY {
            let sceneBoost: Double = isPureScene ? 0.14 : 0.04
            if hY < 0.44 {
                add(.oneThirdHorizontal, .normal, 0.62 + signature.horizontalLineEnergy * 0.28 + sceneBoost)
            } else if hY > 0.56 {
                add(.twoThirdsHorizontal, .normal, 0.62 + signature.horizontalLineEnergy * 0.28 + sceneBoost)
            } else {
                add(.centerHorizontal, .normal, 0.56 + signature.symmetryScore * 0.30 + sceneBoost)
            }
            add(.horizontalThirds, .normal, 0.54 + signature.horizontalLineEnergy * 0.24 + sceneBoost * 0.7)
        } else if isWideSubject || isPureScene {
            let hRule: CompositionGuideline = signature.openSpaceTop >= signature.openSpaceBottom
                ? .twoThirdsHorizontal
                : .oneThirdHorizontal
            add(hRule, .normal, 0.56 + signature.horizontalLineEnergy * 0.26)
            add(.phiGrid, .normal, 0.56 + signature.openSpaceTop * 0.12)
        }

        // --- C. Diagonals & Triangles ---
        let maxDiag = max(signature.diagonalBackslashEnergy, signature.diagonalSlashEnergy)
        if maxDiag >= 0.20 {
            if signature.diagonalSlashEnergy >= signature.diagonalBackslashEnergy {
                add(.goldenTriangle, .normal, 0.52 + maxDiag * 0.52)
                add(.diagonalBottomLeft, .normal, 0.48 + maxDiag * 0.48)
                add(.baroqueDiagonal, .normal, 0.46 + maxDiag * 0.46)
            } else {
                add(.goldenTriangle, .flipHorizontal, 0.52 + maxDiag * 0.52)
                add(.diagonalTopLeft, .normal, 0.48 + maxDiag * 0.48)
                add(.harmoniousTriangle, .flipHorizontal, 0.46 + maxDiag * 0.44)
            }
        }
        if signature.diagonalBackslashEnergy >= 0.16 && signature.diagonalSlashEnergy >= 0.16 {
            add(.triangleV, .normal, 0.50 + (signature.diagonalBackslashEnergy + signature.diagonalSlashEnergy) * 0.46)
            add(.xDiagonal, .normal, 0.46 + signature.symmetryScore * 0.32)
        }

        // --- D. Converging Lines & Radial Depth ---
        if signature.convergingStrength >= 0.30, let vp = signature.convergingPoint {
            add(.convergingLines, .normal, 0.56 + signature.convergingStrength * 0.42)
            let radialGuide = Self.matchingRadialGuideline(for: vp)
            add(radialGuide, .normal, 0.52 + signature.radialStrength * 0.42)
        } else if signature.radialStrength >= 0.38, let vp = signature.convergingPoint {
            add(Self.matchingRadialGuideline(for: vp), .normal, 0.52 + signature.radialStrength * 0.40)
        }

        // --- E. Frame in Frame, L-Arrangement, S-Curve ---
        if signature.frameInFrameScore >= 0.30 {
            add(.frameInFrame, .normal, 0.56 + signature.frameInFrameScore * 0.44)
        }
        if signature.sCurveScore >= 0.28 {
            add(.compoundCurve, .normal, 0.54 + signature.sCurveScore * 0.42)
        }
        if !isPureScene && ((subjCenter.x < 0.44 && subjCenter.y > 0.50) || (subjCenter.x > 0.56 && subjCenter.y > 0.50)) {
            let orient: CompositionGuidelineOrientation = subjCenter.x > 0.5 ? .flipHorizontal : .normal
            add(.lArrangement, orient, 0.54 + signature.verticalLineEnergy * 0.18 + signature.horizontalLineEnergy * 0.18)
        }

        // --- F. Balanced Universal Baselines (Phi Grid & Rule of Thirds) ---
        add(.phiGrid, .normal, 0.54 + signature.depthSeparation * 0.14)
        add(.ruleOfThirds, .normal, 0.50 + (isPureScene ? 0.08 : 0.04))

        // If user explicitly chose a specific guideline in the picker, honor it with a strong prior
        if let pref = preferredGuideline, pref.isVisible {
            add(pref, .normal, 0.92)
        }

        // Deduplicate keeping highest prior per guideline, keep top 10 distinct guidelines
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

        // 2. Build zoom rungs strictly within [1.0, 5.0]
        let zoomRungs = buildZoomRungs(
            subject: subject,
            signature: signature,
            currentZoom: currentZoom,
            maxZoom: maxZoom
        )

        // 3. Synthesize concrete crop windows & target anchors for every (guideline, zoom) pair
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
                // Compute how cleanly the subject fits inside this crop window without edge cut
                let projectedRect = projectSubject(subject.rect, into: crop)
                let projectedClips = AIComposeV2EdgeClip.detect(for: projectedRect, margin: 0.018)
                let clipPenalty: Double = projectedClips.isEmpty ? 0.0 : 0.14
                let projArea = Double(projectedRect.width * projectedRect.height)
                let fillBonus = subjectFillUtility(area: projArea, isPortrait: subject.isPortrait)
                let alignErr = CompositionGuidelineGeometry.alignmentError(
                    subjectAnchor: CGPoint(x: projectedRect.midX, y: subject.isPortrait ? projectedRect.minY + projectedRect.height * 0.28 : projectedRect.midY),
                    guideline: entry.guideline,
                    orientation: entry.orientation
                )
                let alignBonus = max(0.0, 1.0 - alignErr * 4.0) * 0.22

                let geomScore = max(0.05, min(1.0, entry.prior * 0.62 + fillBonus * 0.24 + alignBonus - clipPenalty))
                candidates.append(CandidateSpec(
                    guideline: entry.guideline,
                    orientation: entry.orientation,
                    targetAnchor: targetAnchor,
                    idealCropRect: crop,
                    recommendedZoom: z,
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
        maxZoom: CGFloat
    ) -> [CGFloat] {
        var rungs: [CGFloat] = [currentZoom]

        // Anti-clip rule: if subject is currently clipped at any border OR already large (> 36% area),
        // keep current zoom so the photographer pans to recover the full subject instead of zooming tighter!
        guard subject.clippedEdges.isEmpty,
              subject.area < 0.34,
              subject.rect.width < 0.72,
              subject.rect.height < 0.76 else {
            return rungs
        }

        // Compute ideal linear scale factor targeting ~22%–32% subject fill (portraits slightly tighter)
        let targetArea = subject.isPortrait ? 0.28 : 0.22
        let idealScale = sqrt(targetArea / max(0.012, subject.area))
        let maxSafeScaleW = 0.72 / max(0.05, Double(subject.rect.width))
        let maxSafeScaleH = 0.76 / max(0.05, Double(subject.rect.height))
        let cappedRelScale = min(idealScale, min(maxSafeScaleW, maxSafeScaleH))

        let standardRungs: [CGFloat] = [1.2, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]
        let idealAbsZoom = currentZoom * CGFloat(cappedRelScale)
        if idealAbsZoom > currentZoom + 0.18 && idealAbsZoom <= maxZoom {
            let rounded = (idealAbsZoom * 10.0).rounded() / 10.0
            rungs.append(max(1.0, min(maxZoom, rounded)))
        }

        for r in standardRungs where r > currentZoom + 0.15 && r <= maxZoom {
            let rel = Double(r / max(1.0, currentZoom))
            // Keep only zoom levels that don't overflow the subject outside the frame
            guard rel <= min(maxSafeScaleW, maxSafeScaleH) * 1.04 else { continue }
            if !rungs.contains(where: { abs($0 - r) < 0.18 }) {
                rungs.append(r)
            }
            if rungs.count >= 5 { break }
        }
        // If border clutter is high and subject is small, ensure at least 1.5x or 2.0x is tested
        if rungs.count == 1 && signature.borderClutterScore > 0.35 && subject.area < 0.16 {
            let z = min(maxZoom, max(currentZoom * 1.4, 1.5))
            if z > currentZoom + 0.15 { rungs.append((z * 10).rounded() / 10) }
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

        // Score each anchor on the guideline by: proximity to current position + looking room + open breathing space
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
        // Looking room: if person faces right (+1), prefer anchor on left half (x < 0.45)
        if subject.gazeDirectionX > 0.14 && anchor.x > 0.52 { cost += 0.32 }
        if subject.gazeDirectionX < -0.14 && anchor.x < 0.48 { cost += 0.32 }
        // Portraits generally look strongest with eye-line in upper third (y ~ 0.30–0.44)
        if subject.isPortrait && anchor.y > 0.56 { cost += 0.25 }
        // Reward leaving open space opposite the subject
        if anchor.x < 0.42 { cost -= signature.openSpaceRight * 0.10 }
        if anchor.x > 0.58 { cost -= signature.openSpaceLeft * 0.10 }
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
        // Place `subjectAnchor` at `targetAnchor` inside `[cropX, cropX + cropW]`
        var cropX = subjectAnchor.x - targetAnchor.x * cropW
        var cropY = subjectAnchor.y - targetAnchor.y * cropH
        cropX = max(0.0, min(1.0 - cropW, cropX))
        cropY = max(0.0, min(1.0 - cropH, cropY))

        // Gently shift crop inside `[0, 1]` to avoid slicing through the subject if possible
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

    private func subjectFillUtility(area: Double, isPortrait: Bool) -> Double {
        let ideal = isPortrait ? 0.28 : 0.22
        let sigma = isPortrait ? 0.22 : 0.19
        let diff = area - ideal
        return exp(-(diff * diff) / (2.0 * sigma * sigma))
    }

    // MARK: - Stage 3B: Neural Scoring (1-Pass GAIC + Top-4 SAMP & Charm)

    private func scoreAndRankCandidates(
        _ candidates: [CandidateSpec],
        ciImage: CIImage,
        cgImage: CGImage,
        subject: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature,
        currentZoom: CGFloat,
        cancellation: CompositionAnalysisCancellation,
        usedModels: inout [String]
    ) -> [AIComposeV2Plan] {
        // 1. Single-pass GAIC evaluation across all candidate crop windows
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

        // Preliminary ranking combining GAIC + Geometry Prior
        var prelimOrder: [(index: Int, prelim: Double)] = []
        prelimOrder.reserveCapacity(candidates.count)
        let needsZoomRelief = subject.clippedEdges.isEmpty && subject.area < 0.11
        for i in 0..<candidates.count {
            let c = candidates[i]
            let relZoom = Double(c.recommendedZoom / max(1.0, currentZoom))
            // Only lightly regularize zoom on already well-sized subjects; reward sensible zoom
            // when the subject is genuinely tiny/distant (< 11% frame area)!
            let zoomAdj: Double = needsZoomRelief
                ? (relZoom > 1.15 ? min(0.055, (relZoom - 1.0) * 0.024) : 0.0)
                : (relZoom > 1.05 ? -min(0.055, (relZoom - 1.0) * 0.015) : 0.0)
            let prelim = 0.52 * gaicScores[i] + 0.48 * c.geometryPrior + zoomAdj
            prelimOrder.append((i, prelim))
        }
        prelimOrder.sort { $0.prelim > $1.prelim }

        // Pick top 4 candidates from DISTINCT guidelines for deep SAMP + Charm aesthetic reranking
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

        var sampScores = [Int: Double]()
        var charmScores = [Int: Double]()

        // Load SAMP once, score top-4 distinct guidelines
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

        // Load Charm (DINOv2-small) once, score top-4 distinct guidelines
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

        // Assemble final ranked plans
        var plans: [AIComposeV2Plan] = []
        plans.reserveCapacity(deepIndices.count)
        for idx in deepIndices {
            let c = candidates[idx]
            let gScore = gaicScores[idx]
            let sScore = sampScores[idx] ?? gScore
            let chScore = charmScores[idx] ?? gScore
            let relZoom = Double(c.recommendedZoom / max(1.0, currentZoom))
            let zoomAdj: Double = needsZoomRelief
                ? (relZoom > 1.15 ? min(0.045, (relZoom - 1.0) * 0.018) : 0.0)
                : (relZoom > 1.05 ? -min(0.045, (relZoom - 1.0) * 0.014) : 0.0)
            let composite = 0.32 * gScore + 0.24 * sScore + 0.22 * chScore + 0.22 * c.geometryPrior + zoomAdj

            let coachingText = Self.composeCoachingSentence(
                subject: subject,
                guideline: c.guideline,
                targetAnchor: c.targetAnchor,
                currentZoom: currentZoom,
                recommendedZoom: c.recommendedZoom,
                rollDegrees: signature.horizonAngleDegrees,
                isAligned: false
            )

            plans.append(AIComposeV2Plan(
                guideline: c.guideline,
                orientation: c.orientation,
                subject: subject,
                targetAnchor: c.targetAnchor,
                idealCropRect: c.idealCropRect,
                recommendedZoom: c.recommendedZoom,
                initialCoachingText: coachingText,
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

    // MARK: - Stage 4: Zero-Cost Real-Time Coaching Engine (Pure Math, 20Hz)

    /// Evaluates live alignment & produces crisp natural Vietnamese camera coaching instructions.
    /// Sign convention (verified):
    ///   - `dx = target.x - current.x > 0` (subject must move right in frame) -> Pan camera LEFT (`Dịch máy sang trái`).
    ///   - `dx = target.x - current.x < 0` (subject must move left in frame)  -> Pan camera RIGHT (`Dịch máy sang phải`).
    ///   - `dy = target.y - current.y > 0` (subject must move down in frame)  -> Tilt camera UP (`Nâng máy lên nhẹ`).
    ///   - `dy = target.y - current.y < 0` (subject must move up in frame)    -> Tilt camera DOWN (`Hạ máy xuống nhẹ`).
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

        let anchorDist = Double(hypot(plan.targetAnchor.x - liveAnchor.x, plan.targetAnchor.y - liveAnchor.y))
        let guideErr = CompositionGuidelineGeometry.alignmentError(
            subjectAnchor: liveAnchor,
            guideline: plan.guideline,
            orientation: plan.orientation
        )
        let effectiveErr = min(anchorDist, guideErr * 0.65 + anchorDist * 0.35)
        let progress = max(0.0, min(1.0, 1.0 - effectiveErr / 0.34))

        let rollPenalty = abs(rollDegrees) > 4.2 && (
            plan.guideline == .oneThirdHorizontal || plan.guideline == .twoThirdsHorizontal ||
            plan.guideline == .centerHorizontal || plan.guideline == .centerVertical
        )
        let needsZoom = abs(plan.recommendedZoom - currentZoom) >= 0.25
        let isAligned = effectiveErr <= 0.068 && clipped.isEmpty && !rollPenalty
        let isReady = isAligned && alignedHoldDuration >= 0.35

        let liveSubject = AIComposeV2Subject(
            rect: liveSubjectRect,
            visualAnchor: liveAnchor,
            rawLabel: plan.subject.rawLabel,
            displayNameVietnamese: plan.subject.displayNameVietnamese,
            confidence: plan.subject.confidence,
            isUserLocked: plan.subject.isUserLocked,
            isPortrait: plan.subject.isPortrait,
            isAnimal: plan.subject.isAnimal,
            gazeDirectionX: plan.subject.gazeDirectionX,
            clippedEdges: clipped
        )

        let instruction: String
        if isReady {
            instruction = needsZoom
                ? String(format: "Đã chuẩn bố cục · Chạm Zoom %.1fx hoặc bấm chụp", Double(plan.recommendedZoom))
                : "Đã chuẩn bố cục · Bấm chụp"
        } else if isAligned {
            instruction = "Giữ yên máy…"
        } else {
            instruction = composeCoachingSentence(
                subject: liveSubject,
                guideline: plan.guideline,
                targetAnchor: plan.targetAnchor,
                currentZoom: currentZoom,
                recommendedZoom: plan.recommendedZoom,
                rollDegrees: rollDegrees,
                isAligned: false
            )
        }

        return AIComposeV2CoachingUpdate(
            instruction: instruction,
            alignmentProgress: isAligned ? max(0.92, progress) : progress,
            alignmentError: effectiveErr,
            isAligned: isAligned,
            isReadyToCapture: isReady,
            clippedEdges: clipped,
            needsZoomAction: needsZoom,
            recommendedZoom: plan.recommendedZoom
        )
    }

    /// Generates concise, natural Vietnamese photography coaching text (max 1–2 short clauses).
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
            return "Đã chuẩn bố cục · Bấm chụp"
        }

        let nameLower = subject.displayNameVietnamese.lowercased()
        let guidePhrase = shortVietnameseGuidePhrase(guideline)
        let dx = targetAnchor.x - subject.visualAnchor.x
        let dy = targetAnchor.y - subject.visualAnchor.y

        // 1. Edge clipping takes top priority (e.g. bag cut off on left edge -> pan left to include full bag!)
        if subject.clippedEdges.contains(.left) {
            return "Dịch máy sang trái để lấy trọn \(nameLower) và đặt vào \(guidePhrase)."
        }
        if subject.clippedEdges.contains(.right) {
            return "Dịch máy sang phải để lấy trọn \(nameLower) và đặt vào \(guidePhrase)."
        }
        if subject.clippedEdges.contains(.top) {
            return "Nâng máy lên nhẹ để lấy trọn \(nameLower) theo \(guidePhrase)."
        }
        if subject.clippedEdges.contains(.bottom) {
            if subject.isPortrait || subject.isAnimal {
                return "Hạ máy xuống nhẹ để không cắt chân \(nameLower) theo \(guidePhrase)."
            }
            return "Hạ máy xuống nhẹ để lấy trọn phần dưới \(nameLower) theo \(guidePhrase)."
        }

        // 2. Primary pan / tilt directional instruction
        let absX = abs(dx)
        let absY = abs(dy)
        if absX > 0.055 || absY > 0.055 {
            if absX >= absY * 1.25 {
                let dir = dx > 0 ? "Dịch máy sang trái" : "Dịch máy sang phải"
                return "\(dir) để đặt \(nameLower) vào \(guidePhrase)."
            } else if absY >= absX * 1.25 {
                let dir = dy > 0 ? "Nâng máy lên nhẹ" : "Hạ máy xuống nhẹ"
                return "\(dir) để căn \(nameLower) theo \(guidePhrase)."
            } else {
                let hDir = dx > 0 ? "sang trái" : "sang phải"
                let vDir = dy > 0 ? "nâng lên" : "hạ xuống"
                return "Dịch máy \(hDir) và \(vDir) nhẹ theo \(guidePhrase)."
            }
        }

        // 3. Horizon level refinement
        if abs(rollDegrees) > 4.2 {
            return "Xoay nhẹ máy cho thẳng đường chân trời."
        }

        // 4. Zoom suggestion (1.0x–5.0x)
        if recommendedZoom > currentZoom + 0.25 {
            return String(format: "Phóng %.1fx để %@ nổi bật trên %@.", Double(recommendedZoom), nameLower, guidePhrase)
        }

        return "Căn nhẹ \(nameLower) khớp \(guidePhrase)."
    }

    private static func shortVietnameseGuidePhrase(_ g: CompositionGuideline) -> String {
        switch g {
        case .oneThirdVertical: return "đường dọc 1/3 trái"
        case .twoThirdsVertical: return "đường dọc 2/3 phải"
        case .centerVertical: return "trục dọc giữa"
        case .centerHorizontal: return "trục ngang giữa"
        case .oneThirdHorizontal: return "đường ngang 1/3 trên"
        case .twoThirdsHorizontal: return "đường ngang 2/3 dưới"
        case .verticalThirds: return "hai đường dọc 1/3"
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
        case .circle: return "vòng tròn trung tâm"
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
                // Positive Vision yaw = person turned to viewer's right; clamp to [-1, 1]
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
            if area >= 0.02 && area <= 0.80 {
                return rect
            }
        }
        let attReq = VNGenerateAttentionBasedSaliencyImageRequest()
        try? handler.perform([attReq])
        if let first = attReq.results?.first?.salientObjects?.first {
            let rect = MainSubjectTrackerMath.fromVisionRect(first.boundingBox)
            let area = rect.width * rect.height
            if area >= 0.02 && area <= 0.80 {
                return rect
            }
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
