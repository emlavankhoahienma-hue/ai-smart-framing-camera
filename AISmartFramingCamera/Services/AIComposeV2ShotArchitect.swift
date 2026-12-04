//
//  AIComposeV2ShotArchitect.swift
//  AISmartFramingCamera
//
//  Computational Photography Shot Synthesis & Optical Crop Optimizer for AI Compose 2.
//  Upgrades local composition planning to editorial-grade craftsmanship:
//    1. Classical Portrait Anatomy Cut-Line Engine (Full-body, Mid-thigh, Waist-up, Tight Bust)
//       preserving headroom, gaze looking-room, and strictly avoiding awkward joint/chin cuts.
//    2. Group Portrait Integrity Solver (never slices companion people).
//    3. Calibrated 12-Genre x 31-Guideline Affinity Matrix powered by C++20 noise-filtered
//       connected line segments, RANSAC vanishing point, CIE L*a*b* lighting, and Depth portals.
//    4. Distraction-Elimination Crop Refinement: scores 120–220 candidate crops in O(1) via
//       C++20 NativeComposeV2VisionLab 6-channel Summed-Area Tables to slice away cluttered borders
//       and maximize CIE L*a*b* figure-ground contrast & Arnheim visual equilibrium.
//    5. Exact 3D `worldAimPoint` derivation & guaranteed 3 contrasting editorial shot roles.
//

import Foundation
import CoreGraphics

/// Evaluated candidate framing specification prior to final neural (GAIC/SAMP/Charm) fusion.
public struct AIComposeV2ShotCandidate: Sendable {
    public let guideline: CompositionGuideline
    public let orientation: CompositionGuidelineOrientation
    public let targetAnchor: CGPoint
    public let worldAimPoint: CGPoint
    public let idealCropRect: CGRect
    public let recommendedZoom: CGFloat
    public let shotRoleHint: AIComposeV2ShotRole
    public let portraitCutLabel: String?
    public let geometryPrior: Double
    public let opticalScore: Double
    public let borderCleanliness: Double
    public let figureGroundPop: Double
    public let visualBalance: Double
    public let combinedStructuralPrior: Double
}

public enum AIComposeV2ShotArchitect {
    // MARK: - Classical Portrait Shot Templates (Relative to Subject Rect)

    private struct PortraitFramingTemplate {
        let nameVietnamese: String
        let targetZoomRange: ClosedRange<CGFloat>
        /// Vertical span ratio of the full body rect kept inside the crop (`1.0` = full body, `0.58` = waist-up).
        let verticalBodyCoverage: CGFloat
        /// Preferred eye-line Y position inside the final viewfinder (`0.26..0.38`).
        let idealEyeLineY: CGFloat
        let roleHint: AIComposeV2ShotRole
    }

    private static let portraitTemplates: [PortraitFramingTemplate] = [
        PortraitFramingTemplate(nameVietnamese: "Toàn thân", targetZoomRange: 1.0...1.5, verticalBodyCoverage: 1.00, idealEyeLineY: 0.28, roleHint: .editorialPrimary),
        PortraitFramingTemplate(nameVietnamese: "Trung cảnh", targetZoomRange: 1.5...2.2, verticalBodyCoverage: 0.72, idealEyeLineY: 0.30, roleHint: .focalCounterpart),
        PortraitFramingTemplate(nameVietnamese: "Bán thân", targetZoomRange: 2.0...3.0, verticalBodyCoverage: 0.56, idealEyeLineY: 0.32, roleHint: .focalCounterpart),
        PortraitFramingTemplate(nameVietnamese: "Cận chân dung", targetZoomRange: 2.5...3.8, verticalBodyCoverage: 0.42, idealEyeLineY: 0.34, roleHint: .focalCounterpart)
    ]

    // MARK: - Candidate Synthesis + O(1) C++20 SAT Optical Refinement

    public static func buildCandidates(
        understanding: AIComposeV2SceneUnderstanding,
        visionLab: NativeComposeV2VisionLab?,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        preferredGuideline: CompositionGuideline?,
        style: AIComposeV2FramingStyle
    ) -> [AIComposeV2ShotCandidate] {
        let subject = understanding.heroSubject
        let safeCurrentZoom = max(1.0, min(5.0, currentZoom))
        let safeMaxZoom = max(safeCurrentZoom, min(5.0, maxZoom))

        // 1. Score all 31 composition guidelines using the 12-genre calibrated affinity matrix
        let topGuidelines = rankGuidelinesForScene(
            understanding: understanding,
            preferredGuideline: preferredGuideline,
            style: style
        )

        // 2. Build intentional photographic prime zoom stops respecting anti-clipping & group integrity
        let zoomRungs = buildPrimeZoomRungs(
            understanding: understanding,
            currentZoom: safeCurrentZoom,
            maxZoom: safeMaxZoom,
            style: style
        )

        // 3. Generate base crops + micro-shifted distraction-elimination variants
        struct DraftCandidate {
            let guideline: CompositionGuideline
            let orientation: CompositionGuidelineOrientation
            let targetAnchor: CGPoint
            let cropRect: CGRect
            let recommendedZoom: CGFloat
            let roleHint: AIComposeV2ShotRole
            let portraitCutLabel: String?
            let basePrior: Double
        }

        var drafts: [DraftCandidate] = []
        drafts.reserveCapacity(topGuidelines.count * zoomRungs.count * 2)

        let protectionRect = understanding.groupBoundingRect ?? subject.rect

        for entry in topGuidelines {
            let targetAnchor = chooseBestAnchor(
                for: entry.guideline,
                orientation: entry.orientation,
                understanding: understanding
            )

            for z in zoomRungs {
                let cleanZ = AIComposeV2FocalOptics.cleanZoomStop(z, maxZoom: safeMaxZoom)
                let relZoom = max(1.0, cleanZ / safeCurrentZoom)

                // Compute primary crop obeying portrait anatomy OR full-object / group integrity
                let (primaryCrop, cutLabel) = computeAnatomicallySafeCrop(
                    understanding: understanding,
                    protectionRect: protectionRect,
                    targetAnchor: targetAnchor,
                    relativeZoom: relZoom,
                    recommendedZoom: cleanZ
                )

                let basePrior = evaluateGeometryPrior(
                    entryPrior: entry.prior,
                    guideline: entry.guideline,
                    orientation: entry.orientation,
                    crop: primaryCrop,
                    understanding: understanding,
                    protectionRect: protectionRect,
                    style: style
                )

                let roleHint: AIComposeV2ShotRole = {
                    if entry.isCreativeGeometry { return .creativeGeometry }
                    return cleanZ >= 1.75 ? .focalCounterpart : .editorialPrimary
                }()

                drafts.append(DraftCandidate(
                    guideline: entry.guideline,
                    orientation: entry.orientation,
                    targetAnchor: targetAnchor,
                    cropRect: primaryCrop,
                    recommendedZoom: cleanZ,
                    roleHint: roleHint,
                    portraitCutLabel: cutLabel,
                    basePrior: basePrior
                ))

                // If zooming tighter (`relZoom >= 1.25`) AND cluttered borders exist, also generate
                // a distraction-elimination micro-shifted crop nudged AWAY from the busy edge!
                if relZoom >= 1.25 && !understanding.clutteredBorders.isEmpty && primaryCrop.width < 0.90 {
                    if let nudged = buildDistractionAvoidanceCrop(
                        baseCrop: primaryCrop,
                        protectionRect: protectionRect,
                        subject: subject,
                        clutteredBorders: understanding.clutteredBorders,
                        distractors: understanding.edgeDistractors
                    ) {
                        let nudgedPrior = evaluateGeometryPrior(
                            entryPrior: entry.prior,
                            guideline: entry.guideline,
                            orientation: entry.orientation,
                            crop: nudged,
                            understanding: understanding,
                            protectionRect: protectionRect,
                            style: style
                        )
                        drafts.append(DraftCandidate(
                            guideline: entry.guideline,
                            orientation: entry.orientation,
                            targetAnchor: targetAnchor,
                            cropRect: nudged,
                            recommendedZoom: cleanZ,
                            roleHint: roleHint,
                            portraitCutLabel: cutLabel,
                            basePrior: nudgedPrior
                        ))
                    }
                }
            }
        }

        guard !drafts.isEmpty else { return [] }

        // 4. Batch-evaluate ALL candidate crops in O(1) via C++20 6-channel Summed-Area Tables!
        let satScores: [NCV2CropScoreC] = {
            if let lab = visionLab {
                return lab.scoreCrops(drafts.map(\.cropRect), subjectRect: subject.rect)
            }
            return Array(repeating: .neutral, count: drafts.count)
        }()

        // 5. Deduplicate per (guideline, zoom) keeping the optically cleanest crop variant,
        //    and compute exact 3D `worldAimPoint` for rock-solid aiming!
        var bestByKey: [String: AIComposeV2ShotCandidate] = [:]
        bestByKey.reserveCapacity(drafts.count)

        for i in 0..<drafts.count {
            let d = drafts[i]
            let sat = satScores[i]

            // Reward crops that visibly eliminate edge distractors
            let distractorClearanceBonus: Double = {
                guard !understanding.edgeDistractors.isEmpty, d.cropRect.width < 0.92 else { return 0.0 }
                var excluded = 0
                for dist in understanding.edgeDistractors {
                    let inter = d.cropRect.intersection(dist.rect)
                    let overlapFrac = inter.isNull ? 0.0 : Double(inter.width * inter.height) / max(1e-5, dist.area)
                    if overlapFrac < 0.18 { excluded += 1 }
                }
                return min(0.08, Double(excluded) * 0.04)
            }()

            let optical = Double(sat.overallOpticalScore)
            let combined = max(
                0.05,
                min(1.0, d.basePrior * 0.66 + optical * 0.34 + distractorClearanceBonus)
            )

            // Derive exact targetAnchor inside crop & exact 3D worldAimPoint
            let refinedAnchor: CGPoint = {
                if d.cropRect.width < 0.96 && d.cropRect.height < 0.96 {
                    let u = (subject.visualAnchor.x - d.cropRect.minX) / max(0.01, d.cropRect.width)
                    let v = (subject.visualAnchor.y - d.cropRect.minY) / max(0.01, d.cropRect.height)
                    let inside = CGPoint(x: max(0.12, min(0.88, u)), y: max(0.12, min(0.88, v)))
                    if hypot(inside.x - d.targetAnchor.x, inside.y - d.targetAnchor.y) <= 0.075 {
                        return d.targetAnchor
                    }
                    return inside
                }
                return d.targetAnchor
            }()

            let worldAim = AIComposeV2Plan.deriveWorldAimPoint(
                subjectAnchor: subject.visualAnchor,
                targetAnchor: refinedAnchor,
                idealCropRect: d.cropRect,
                clippedEdges: subject.clippedEdges
            )

            let candidate = AIComposeV2ShotCandidate(
                guideline: d.guideline,
                orientation: d.orientation,
                targetAnchor: refinedAnchor,
                worldAimPoint: worldAim,
                idealCropRect: d.cropRect,
                recommendedZoom: d.recommendedZoom,
                shotRoleHint: d.roleHint,
                portraitCutLabel: d.portraitCutLabel,
                geometryPrior: d.basePrior,
                opticalScore: optical,
                borderCleanliness: Double(sat.borderCleanliness),
                figureGroundPop: Double(sat.figureGroundPop),
                visualBalance: Double(sat.visualBalance),
                combinedStructuralPrior: combined
            )

            let key = "\(d.guideline.rawValue)_\(d.orientation.rawValue)_\(Int((d.recommendedZoom * 10).rounded()))"
            if let existing = bestByKey[key] {
                if candidate.combinedStructuralPrior > existing.combinedStructuralPrior {
                    bestByKey[key] = candidate
                }
            } else {
                bestByKey[key] = candidate
            }
        }

        return bestByKey.values.sorted { $0.combinedStructuralPrior > $1.combinedStructuralPrior }
    }

    // MARK: - Select 3 Genuinely Contrasting Editorial Plans

    public static func selectContrastingPlans(
        from rankedPlans: [AIComposeV2Plan],
        understanding: AIComposeV2SceneUnderstanding
    ) -> (primary: AIComposeV2Plan, alternatives: [AIComposeV2Plan])? {
        guard let primary = rankedPlans.first else { return nil }

        var alternatives: [AIComposeV2Plan] = []
        var usedIDs: Set<String> = [primary.id]
        var seenGuidelines: Set<CompositionGuideline> = [primary.guideline]

        // Slot 2 (Focal Counterpart): contrast Wide (<= 1.4x) <-> Tight Tele (>= 1.5x) when unclipped
        if understanding.heroSubject.clippedEdges.isEmpty {
            let primaryIsWide = primary.recommendedZoom < 1.45
            if let focalAlt = rankedPlans.dropFirst().first(where: { cand in
                guard !usedIDs.contains(cand.id) else { return false }
                let dz = cand.recommendedZoom - primary.recommendedZoom
                if primaryIsWide {
                    return dz >= 0.45 && cand.recommendedZoom >= 1.5
                } else {
                    return dz <= -0.45 && cand.recommendedZoom <= 1.35
                }
            }) {
                alternatives.append(withRole(focalAlt, role: .focalCounterpart))
                usedIDs.insert(focalAlt.id)
                seenGuidelines.insert(focalAlt.guideline)
            }
        }

        // Slot 3 (Creative Geometry): distinct composition category from primary + alt1
        var usedCategories = Set(([primary] + alternatives).map { $0.guideline.category })
        for cand in rankedPlans.dropFirst() where alternatives.count < 2 {
            if !usedIDs.contains(cand.id) &&
               !seenGuidelines.contains(cand.guideline) &&
               !usedCategories.contains(cand.guideline.category) {
                alternatives.append(withRole(cand, role: .creativeGeometry))
                usedIDs.insert(cand.id)
                seenGuidelines.insert(cand.guideline)
                usedCategories.insert(cand.guideline.category)
            }
        }

        // Fallback fill if all remaining candidates share a category
        for cand in rankedPlans.dropFirst() where alternatives.count < 2 {
            if !usedIDs.contains(cand.id) && !seenGuidelines.contains(cand.guideline) {
                alternatives.append(withRole(cand, role: .creativeGeometry))
                usedIDs.insert(cand.id)
                seenGuidelines.insert(cand.guideline)
            }
        }

        return (withRole(primary, role: .editorialPrimary), alternatives)
    }

    private static func withRole(_ plan: AIComposeV2Plan, role: AIComposeV2ShotRole) -> AIComposeV2Plan {
        guard plan.shotRole != role else { return plan }
        return AIComposeV2Plan(
            guideline: plan.guideline,
            orientation: plan.orientation,
            subject: plan.subject,
            targetAnchor: plan.targetAnchor,
            worldAimPoint: plan.worldAimPoint,
            idealCropRect: plan.idealCropRect,
            recommendedZoom: plan.recommendedZoom,
            styleTagVietnamese: plan.styleTagVietnamese,
            initialCoachingText: plan.initialCoachingText,
            genre: plan.genre,
            shotRole: role,
            opticalScore: plan.opticalScore,
            gaicScore: plan.gaicScore,
            sampScore: plan.sampScore,
            charmScore: plan.charmScore,
            geometryScore: plan.geometryScore,
            compositeScore: plan.compositeScore,
            sourceTag: plan.sourceTag
        )
    }

    // MARK: - 12-Genre x 31-Guideline Affinity Engine (Noise-Filtered by C++20 Connected Segments)

    private struct GuidelineCandidate {
        let guideline: CompositionGuideline
        let orientation: CompositionGuidelineOrientation
        let prior: Double
        let isCreativeGeometry: Bool
    }

    private static func rankGuidelinesForScene(
        understanding: AIComposeV2SceneUnderstanding,
        preferredGuideline: CompositionGuideline?,
        style: AIComposeV2FramingStyle
    ) -> [GuidelineCandidate] {
        let subject = understanding.heroSubject
        let sig = understanding.signature
        let lighting = understanding.lighting
        let genre = understanding.genre

        let geomBoost: Double = (style == .geometric) ? 0.11 : 0.0
        let teleBoost: Double = (style == .portraitTele) ? 0.09 : 0.0

        var entries: [GuidelineCandidate] = []
        func add(_ g: CompositionGuideline, _ orient: CompositionGuidelineOrientation = .normal, _ prior: Double, creative: Bool = false) {
            entries.append(GuidelineCandidate(
                guideline: g,
                orientation: orient,
                prior: max(0.05, min(1.0, prior)),
                isCreativeGeometry: creative
            ))
        }

        let subjCenter = subject.visualAnchor
        let isVerticalSubject = subject.aspectRatio < 0.85 || subject.isPortrait
        let isPureScene = (genre == .landscapeHorizon || genre == .architectureGeometry || genre == .streetPerspective || subject.rawLabel == "scene")

        // Directional gaze + light-direction looking room:
        // Prefer placing subject so gaze AND directional light open naturally into negative space!
        let lightBiasRight = lighting.lightDirectionX > 0.25 ? 0.06 : 0.0
        let lightBiasLeft = lighting.lightDirectionX < -0.25 ? 0.06 : 0.0

        let preferLeftThird = (subject.gazeDirectionX > 0.10)
            || subject.clippedEdges.contains(.left)
            || (subjCenter.x < 0.47 && sig.openSpaceRight >= sig.openSpaceLeft - 0.07)
        let preferRightThird = (subject.gazeDirectionX < -0.10)
            || subject.clippedEdges.contains(.right)
            || (subjCenter.x > 0.53 && sig.openSpaceLeft >= sig.openSpaceRight - 0.07)

        // --- Genre-Specialized Core Affinity ---
        switch genre {
        case .portraitCloseup, .portraitFullBody:
            if preferLeftThird {
                let boost = (subject.gazeDirectionX > 0.10 ? 0.20 : 0.0) + sig.openSpaceRight * 0.14 + lightBiasRight + teleBoost
                add(.oneThirdVertical, .normal, 0.64 + boost)
                add(.goldenSpiral, .flipHorizontal, 0.58 + boost * 0.86 + geomBoost, creative: true)
                add(.phiGrid, .normal, 0.62 + boost * 0.72)
            }
            if preferRightThird {
                let boost = (subject.gazeDirectionX < -0.10 ? 0.20 : 0.0) + sig.openSpaceLeft * 0.14 + lightBiasLeft + teleBoost
                add(.twoThirdsVertical, .normal, 0.64 + boost)
                add(.goldenSpiral, .normal, 0.58 + boost * 0.86 + geomBoost, creative: true)
                add(.phiGrid, .normal, 0.62 + boost * 0.72)
            }
            if genre == .portraitCloseup {
                add(.oneThirdHorizontal, .normal, 0.66 + teleBoost)
                add(.phiGrid, .normal, 0.68 + teleBoost * 0.7)
            }
            if abs(subject.gazeDirectionX) < 0.15 && abs(Double(subjCenter.x) - 0.5) < 0.16 {
                add(.centerVertical, .normal, 0.64 + sig.symmetryScore * 0.18 + teleBoost)
            }

        case .groupPortrait:
            add(.horizontalThirds, .normal, 0.68)
            add(.oneThirdHorizontal, .normal, 0.66)
            add(.centerVertical, .normal, 0.65 + sig.symmetryScore * 0.16)
            add(.phiGrid, .normal, 0.64)
            add(.ruleOfThirds, .normal, 0.62)

        case .petAnimal:
            if preferLeftThird { add(.oneThirdVertical, .normal, 0.66 + teleBoost) }
            if preferRightThird { add(.twoThirdsVertical, .normal, 0.66 + teleBoost) }
            add(.phiGrid, .normal, 0.66 + sig.depthSeparation * 0.12)
            add(.goldenSpiral, subjCenter.x < 0.5 ? .flipHorizontal : .normal, 0.60 + geomBoost, creative: true)
            if abs(Double(subjCenter.x) - 0.5) < 0.15 {
                add(.circle, .normal, 0.62 + sig.depthSeparation * 0.16 + geomBoost, creative: true)
            }

        case .foodCulinary:
            add(.circle, .normal, 0.72 + geomBoost * 0.5, creative: true)
            add(.goldenSpiral, subjCenter.x < 0.5 ? .flipHorizontal : .normal, 0.68 + geomBoost, creative: true)
            add(.phiGrid, .normal, 0.66)
            add(.cross, .normal, 0.60 + sig.symmetryScore * 0.18, creative: true)
            add(.diamond, .normal, 0.54 + sig.symmetryScore * 0.18 + geomBoost, creative: true)

        case .architectureGeometry:
            if sig.symmetryScore >= 0.52 {
                add(.centerVertical, .normal, 0.70 + sig.symmetryScore * 0.24)
                add(.cross, .normal, 0.66 + sig.symmetryScore * 0.22 + geomBoost, creative: true)
                add(.grid4x4, .normal, 0.62 + sig.verticalLineEnergy * 0.22 + geomBoost, creative: true)
            }
            add(.verticalThirds, .normal, 0.62 + sig.verticalLineEnergy * 0.24)
            add(.phiGrid, .normal, 0.60 + sig.horizontalLineEnergy * 0.16)

        case .streetPerspective:
            if let vp = sig.convergingPoint {
                add(.convergingLines, .normal, 0.72 + sig.convergingStrength * 0.26 + geomBoost, creative: true)
                add(matchingRadialGuideline(for: vp), .normal, 0.64 + sig.radialStrength * 0.28 + geomBoost, creative: true)
            }
            add(.phiGrid, .normal, 0.60 + sig.depthSeparation * 0.14)
            add(.oneThirdVertical, .normal, 0.58 + sig.verticalLineEnergy * 0.14)

        case .landscapeHorizon:
            if let hY = sig.dominantHorizonY {
                if hY < 0.44 {
                    add(.oneThirdHorizontal, .normal, 0.74 + sig.horizonConfidence * 0.20)
                } else if hY > 0.56 {
                    add(.twoThirdsHorizontal, .normal, 0.74 + sig.horizonConfidence * 0.20)
                } else {
                    add(.centerHorizontal, .normal, 0.68 + sig.symmetryScore * 0.26)
                }
            }
            add(.horizontalThirds, .normal, 0.66 + sig.horizontalLineEnergy * 0.20)
            add(.phiGrid, .normal, 0.62)

        case .productObject:
            if preferLeftThird { add(.oneThirdVertical, .normal, 0.64 + sig.openSpaceRight * 0.14) }
            if preferRightThird { add(.twoThirdsVertical, .normal, 0.64 + sig.openSpaceLeft * 0.14) }
            add(.phiGrid, .normal, 0.66 + lighting.figureGroundDeltaE * 0.14)
            add(.circle, .normal, 0.62 + sig.depthSeparation * 0.18 + geomBoost, creative: true)
            add(.goldenSpiral, subjCenter.x < 0.5 ? .flipHorizontal : .normal, 0.60 + geomBoost, creative: true)

        case .minimalistCenter:
            add(.centerVertical, .normal, 0.72 + sig.symmetryScore * 0.18)
            add(.circle, .normal, 0.70 + lighting.figureGroundDeltaE * 0.18 + geomBoost, creative: true)
            add(.phiGrid, .normal, 0.64)
            add(.goldenSpiral, subjCenter.x < 0.5 ? .flipHorizontal : .normal, 0.60 + geomBoost, creative: true)

        case .framedPortal:
            add(.frameInFrame, .normal, 0.76 + sig.frameInFrameScore * 0.22 + geomBoost, creative: true)
            add(.centerVertical, .normal, 0.64 + sig.symmetryScore * 0.20)
            add(.phiGrid, .normal, 0.60)

        case .generalScene:
            if preferLeftThird { add(.oneThirdVertical, .normal, 0.60 + sig.openSpaceRight * 0.14 + (isVerticalSubject ? 0.08 : 0.0)) }
            if preferRightThird { add(.twoThirdsVertical, .normal, 0.60 + sig.openSpaceLeft * 0.14 + (isVerticalSubject ? 0.08 : 0.0)) }
            add(.phiGrid, .normal, 0.62 + sig.depthSeparation * 0.12)
            add(.ruleOfThirds, .normal, 0.58)
            if sig.symmetryScore >= 0.58 {
                add(.centerVertical, .normal, 0.60 + sig.symmetryScore * 0.22)
            }
        }

        // --- Universal Structural Boosts (strictly gated on C++20 verified geometry!) ---

        // True Horizon support across non-landscape genres
        if genre != .landscapeHorizon, let hY = sig.dominantHorizonY, sig.horizonConfidence >= 0.36 {
            let hGuide: CompositionGuideline = hY < 0.44 ? .oneThirdHorizontal : (hY > 0.56 ? .twoThirdsHorizontal : .centerHorizontal)
            add(hGuide, .normal, 0.58 + sig.horizonConfidence * 0.22)
        }

        // True Connected Diagonals (requires >= 2 real PCA-linear diagonal segments from C++20 Vision Lab!)
        let maxDiag = max(sig.diagonalBackslashEnergy, sig.diagonalSlashEnergy)
        let diagAsym = abs(sig.diagonalSlashEnergy - sig.diagonalBackslashEnergy)
        let hasVerifiedDiagonals = sig.strongDiagonalCount >= 2 || (sig.detectedSegmentCount == 0 && maxDiag >= 0.26)
        if hasVerifiedDiagonals && maxDiag >= 0.24 && diagAsym >= 0.05 {
            if sig.diagonalSlashEnergy >= sig.diagonalBackslashEnergy {
                add(.goldenTriangle, .normal, 0.54 + maxDiag * 0.48 + geomBoost, creative: true)
                add(.diagonalBottomLeft, .normal, 0.50 + maxDiag * 0.44 + geomBoost, creative: true)
                add(.baroqueDiagonal, .normal, 0.48 + maxDiag * 0.42 + geomBoost, creative: true)
            } else {
                add(.goldenTriangle, .flipHorizontal, 0.54 + maxDiag * 0.48 + geomBoost, creative: true)
                add(.diagonalTopLeft, .normal, 0.50 + maxDiag * 0.44 + geomBoost, creative: true)
                add(.harmoniousTriangle, .flipHorizontal, 0.48 + maxDiag * 0.40 + geomBoost, creative: true)
            }
        }

        // True Bilateral Triangle / V / X-Diagonal (strictly suppressed on close-up portraits!)
        if genre != .portraitCloseup && hasVerifiedDiagonals &&
           sig.diagonalBackslashEnergy >= 0.24 && sig.diagonalSlashEnergy >= 0.24 {
            let excess = (sig.diagonalBackslashEnergy - 0.22) + (sig.diagonalSlashEnergy - 0.22)
            add(.triangleV, .normal, 0.50 + excess * 0.62 + geomBoost * 0.8, creative: true)
            if sig.symmetryScore >= 0.55 {
                add(.xDiagonal, .normal, 0.48 + sig.symmetryScore * 0.28 + geomBoost, creative: true)
            }
        }

        // Converging Lines & Radial Hubs
        if understanding.hasStrongPerspective, let vp = sig.convergingPoint {
            add(.convergingLines, .normal, 0.64 + sig.convergingStrength * 0.34 + geomBoost, creative: true)
            add(matchingRadialGuideline(for: vp), .normal, 0.56 + sig.radialStrength * 0.36 + geomBoost, creative: true)
        }

        // Frame in Frame & S-Curve & L-Arrangement
        if sig.frameInFrameScore >= 0.30 {
            add(.frameInFrame, .normal, 0.62 + sig.frameInFrameScore * 0.36 + geomBoost, creative: true)
        }
        if sig.sCurveScore >= 0.28 {
            add(.compoundCurve, .normal, 0.60 + sig.sCurveScore * 0.36 + geomBoost, creative: true)
        }
        if !isPureScene && ((subjCenter.x < 0.44 && subjCenter.y > 0.50) || (subjCenter.x > 0.56 && subjCenter.y > 0.50)) {
            let orient: CompositionGuidelineOrientation = subjCenter.x > 0.5 ? .flipHorizontal : .normal
            add(.lArrangement, orient, 0.54 + sig.verticalLineEnergy * 0.16 + sig.horizontalLineEnergy * 0.16 + geomBoost * 0.6, creative: true)
        }

        // Universal fallbacks so candidate pool is never empty
        add(.phiGrid, .normal, 0.58 + sig.depthSeparation * 0.12)
        add(.ruleOfThirds, .normal, 0.53)

        // Respect user's explicit active viewfinder guideline if selected
        if let pref = preferredGuideline, pref.isVisible {
            add(pref, .normal, 0.92)
        }

        // Deduplicate keeping highest prior per guideline, return top 11
        var bestByGuideline: [CompositionGuideline: GuidelineCandidate] = [:]
        for item in entries {
            if let existing = bestByGuideline[item.guideline] {
                if item.prior > existing.prior {
                    bestByGuideline[item.guideline] = item
                }
            } else {
                bestByGuideline[item.guideline] = item
            }
        }
        return Array(bestByGuideline.values.sorted { $0.prior > $1.prior }.prefix(11))
    }

    // MARK: - Prime Optical Zoom Rung Synthesis

    private static func buildPrimeZoomRungs(
        understanding: AIComposeV2SceneUnderstanding,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        style: AIComposeV2FramingStyle
    ) -> [CGFloat] {
        let subject = understanding.heroSubject
        let sig = understanding.signature
        let protectionRect = understanding.groupBoundingRect ?? subject.rect
        var rungs: [CGFloat] = [AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)]

        // Iron Anti-Clipping Rule: NEVER zoom tighter if subject or group is already touching frame edge!
        let protectionClips = AIComposeV2EdgeClip.detect(for: protectionRect)
        guard subject.clippedEdges.isEmpty, protectionClips.isEmpty else {
            return rungs
        }

        // Portraits allow intentional half-body / waist-up telephoto framing even when full-body height is tall,
        // as long as shoulder width comfortably fits inside the lens!
        let allowPortraitHalfBody = understanding.genre == .portraitFullBody || understanding.genre == .portraitCloseup
        let maxSafeScaleW = 0.80 / max(0.05, Double(protectionRect.width))
        let maxSafeScaleH = allowPortraitHalfBody
            ? (0.82 / max(0.05, Double(protectionRect.height) * 0.54))
            : (0.80 / max(0.05, Double(protectionRect.height)))
        let maxSafeScale = min(maxSafeScaleW, maxSafeScaleH)

        guard maxSafeScale >= 1.24 else { return rungs }

        let targetArea: Double = {
            switch style {
            case .portraitTele: return subject.isPortrait ? 0.40 : 0.30
            case .editorial:    return subject.isPortrait ? 0.34 : 0.25
            case .geometric:    return subject.isPortrait ? 0.28 : 0.22
            }
        }()
        let idealScale = sqrt(targetArea / max(0.010, Double(protectionRect.width * protectionRect.height)))
        let idealAbs = AIComposeV2FocalOptics.cleanZoomStop(
            currentZoom * CGFloat(min(idealScale, maxSafeScale)),
            maxZoom: maxZoom
        )
        if idealAbs > currentZoom + 0.18 && !rungs.contains(where: { abs($0 - idealAbs) < 0.16 }) {
            rungs.append(idealAbs)
        }

        // Genre-preferred prime focal stops
        let band = understanding.recommendedFocalBand
        let candidateStops: [CGFloat] = [1.3, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0]
        for stop in candidateStops where stop > currentZoom + 0.18 && stop <= maxZoom {
            let rel = Double(stop / max(1.0, currentZoom))
            guard rel <= maxSafeScale * 1.04 else { continue }
            // Keep stops inside or near the genre's natural focal band (or when border clutter warrants tele)
            if stop <= band.upperBound + 0.55 || sig.borderClutterScore > 0.28 || style == .portraitTele {
                if !rungs.contains(where: { abs($0 - stop) < 0.22 }) {
                    rungs.append(stop)
                }
            }
            if rungs.count >= 5 { break }
        }
        return rungs.sorted()
    }

    // MARK: - Anatomical Portrait & Group-Safe Crop Computation

    private static func computeAnatomicallySafeCrop(
        understanding: AIComposeV2SceneUnderstanding,
        protectionRect: CGRect,
        targetAnchor: CGPoint,
        relativeZoom: CGFloat,
        recommendedZoom: CGFloat
    ) -> (crop: CGRect, portraitCutLabel: String?) {
        let z = max(1.0, relativeZoom)
        let cropW = 1.0 / z
        let cropH = 1.0 / z
        let subject = understanding.heroSubject

        // Group portrait: center whole group hull with balanced headroom
        if let grp = understanding.groupBoundingRect {
            var cropX = grp.midX - cropW * 0.5
            var cropY = (grp.minY + grp.height * 0.38) - targetAnchor.y * cropH
            cropX = max(0.0, min(1.0 - cropW, cropX))
            cropY = max(0.0, min(1.0 - cropH, cropY))
            if grp.width <= cropW * 0.94 {
                if grp.minX < cropX { cropX = max(0.0, grp.minX - 0.02) }
                if grp.maxX > cropX + cropW { cropX = min(1.0 - cropW, grp.maxX - cropW + 0.02) }
            }
            if grp.height <= cropH * 0.94 {
                if grp.minY < cropY { cropY = max(0.0, grp.minY - 0.025) }
                if grp.maxY > cropY + cropH { cropY = min(1.0 - cropH, grp.maxY - cropH + 0.02) }
            }
            return (CGRect(x: cropX, y: cropY, width: cropW, height: cropH), nil)
        }

        // Single portrait with intentional classical cut-line safety
        if subject.isPortrait && z >= 1.25 {
            let matchedTemplate = portraitTemplates.first(where: { $0.targetZoomRange.contains(recommendedZoom) })
                ?? portraitTemplates[1]
            let idealEyeY = min(targetAnchor.y, matchedTemplate.idealEyeLineY + 0.04)

            var cropX = subject.visualAnchor.x - targetAnchor.x * cropW
            // Bias horizontal crop slightly to give extra breathing room in gaze direction
            if abs(subject.gazeDirectionX) > 0.14 {
                cropX += CGFloat(subject.gazeDirectionX) * cropW * 0.06
            }
            var cropY = subject.visualAnchor.y - idealEyeY * cropH
            cropX = max(0.0, min(1.0 - cropW, cropX))
            cropY = max(0.0, min(1.0 - cropH, cropY))

            // Never clip shoulders horizontally if they fit
            if subject.rect.width <= cropW * 0.92 {
                if subject.rect.minX < cropX { cropX = max(0.0, subject.rect.minX - 0.02) }
                if subject.rect.maxX > cropX + cropW { cropX = min(1.0 - cropW, subject.rect.maxX - cropW + 0.02) }
            }
            // Guarantee generous crown headroom (never slice top of head!)
            let minHeadTop = max(0.0, subject.rect.minY - cropH * 0.06)
            if cropY > minHeadTop {
                cropY = minHeadTop
            }
            // Anti-awkward-joint-cut check: avoid landing bottom cut directly at neck/chin (0.28..0.38)
            // or knees/ankles (0.72..0.82, 0.90..0.96) of full body rect
            let bottomFraction = (cropY + cropH - subject.rect.minY) / max(0.05, subject.rect.height)
            if bottomFraction > 0.72 && bottomFraction < 0.82 && (cropY - 0.04) >= 0.0 {
                // Shift slightly up toward mid-thigh instead of cutting right through the knees
                cropY = max(0.0, min(minHeadTop, cropY - 0.04))
            } else if bottomFraction > 0.90 && bottomFraction < 0.97 && (subject.rect.maxY + 0.02 - cropH) >= 0.0 {
                // Pull slightly down to keep feet intact instead of amputating ankles
                cropY = max(0.0, min(1.0 - cropH, subject.rect.maxY + 0.02 - cropH))
            }
            let finalCutName = bottomFraction < 0.48 ? "Cận mặt" : (bottomFraction < 0.66 ? "Bán thân" : (bottomFraction < 0.88 ? "Trung cảnh" : "Toàn thân"))
            return (CGRect(x: cropX, y: cropY, width: cropW, height: cropH), finalCutName)
        }

        // Standard full-object / scene crop keeping protectionRect completely unclipped
        var cropX = subject.visualAnchor.x - targetAnchor.x * cropW
        var cropY = subject.visualAnchor.y - targetAnchor.y * cropH
        cropX = max(0.0, min(1.0 - cropW, cropX))
        cropY = max(0.0, min(1.0 - cropH, cropY))

        if protectionRect.width <= cropW * 0.94 {
            if protectionRect.minX < cropX { cropX = max(0.0, protectionRect.minX - 0.018) }
            if protectionRect.maxX > cropX + cropW { cropX = min(1.0 - cropW, protectionRect.maxX - cropW + 0.018) }
        }
        if protectionRect.height <= cropH * 0.94 {
            if protectionRect.minY < cropY { cropY = max(0.0, protectionRect.minY - 0.018) }
            if protectionRect.maxY > cropY + cropH { cropY = min(1.0 - cropH, protectionRect.maxY - cropH + 0.018) }
        }
        return (CGRect(x: cropX, y: cropY, width: cropW, height: cropH), nil)
    }

    private static func buildDistractionAvoidanceCrop(
        baseCrop: CGRect,
        protectionRect: CGRect,
        subject: AIComposeV2Subject,
        clutteredBorders: AIComposeV2EdgeClip,
        distractors: [AIComposeV2Subject]
    ) -> CGRect? {
        var shiftX: CGFloat = 0
        var shiftY: CGFloat = 0
        let stepX = baseCrop.width * 0.09
        let stepY = baseCrop.height * 0.09

        if clutteredBorders.contains(.left) && !clutteredBorders.contains(.right) { shiftX += stepX }
        if clutteredBorders.contains(.right) && !clutteredBorders.contains(.left) { shiftX -= stepX }
        if clutteredBorders.contains(.top) && !clutteredBorders.contains(.bottom) { shiftY += stepY }
        if clutteredBorders.contains(.bottom) && !clutteredBorders.contains(.top) { shiftY -= stepY }

        for d in distractors {
            let inter = baseCrop.intersection(d.rect)
            guard !inter.isNull, inter.width > 0.02, inter.height > 0.02 else { continue }
            if d.rect.midX < subject.rect.midX { shiftX += stepX * 0.65 } else { shiftX -= stepX * 0.65 }
        }

        guard abs(shiftX) > 0.012 || abs(shiftY) > 0.012 else { return nil }
        var nx = max(0.0, min(1.0 - baseCrop.width, baseCrop.minX + shiftX))
        var ny = max(0.0, min(1.0 - baseCrop.height, baseCrop.minY + shiftY))

        // Ensure hero/group stays safely inside the nudged crop!
        if protectionRect.width <= baseCrop.width * 0.92 {
            if protectionRect.minX < nx + 0.015 { nx = max(0.0, protectionRect.minX - 0.015) }
            if protectionRect.maxX > nx + baseCrop.width - 0.015 { nx = min(1.0 - baseCrop.width, protectionRect.maxX - baseCrop.width + 0.015) }
        }
        if !subject.isPortrait && protectionRect.height <= baseCrop.height * 0.92 {
            if protectionRect.minY < ny + 0.015 { ny = max(0.0, protectionRect.minY - 0.015) }
            if protectionRect.maxY > ny + baseCrop.height - 0.015 { ny = min(1.0 - baseCrop.height, protectionRect.maxY - baseCrop.height + 0.015) }
        }

        let nudged = CGRect(x: nx, y: ny, width: baseCrop.width, height: baseCrop.height)
        if hypot(nudged.minX - baseCrop.minX, nudged.minY - baseCrop.minY) < 0.012 {
            return nil
        }
        return nudged
    }

    // MARK: - Anchor Selection & Geometry Scoring

    private static func chooseBestAnchor(
        for guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation,
        understanding: AIComposeV2SceneUnderstanding
    ) -> CGPoint {
        let spec = CompositionGuidelineGeometry.spec(for: guideline, orientation: orientation)
        guard !spec.anchors.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        if spec.anchors.count == 1 { return spec.anchors[0] }
        return spec.anchors.min { a, b in
            anchorCost(a, understanding: understanding) < anchorCost(b, understanding: understanding)
        } ?? spec.anchors[0]
    }

    private static func anchorCost(_ anchor: CGPoint, understanding: AIComposeV2SceneUnderstanding) -> Double {
        let subject = understanding.heroSubject
        let sig = understanding.signature
        var cost = Double(hypot(anchor.x - subject.visualAnchor.x, anchor.y - subject.visualAnchor.y))
        if subject.gazeDirectionX > 0.14 && anchor.x > 0.52 { cost += 0.36 }
        if subject.gazeDirectionX < -0.14 && anchor.x < 0.48 { cost += 0.36 }
        if subject.isPortrait && anchor.y > 0.52 { cost += 0.30 }
        if anchor.x < 0.42 { cost -= sig.openSpaceRight * 0.12 }
        if anchor.x > 0.58 { cost -= sig.openSpaceLeft * 0.12 }
        // Slight lighting harmony: place hero opposite harsh highlight glare
        if understanding.lighting.lightDirectionX > 0.35 && anchor.x > 0.56 { cost += 0.06 }
        if understanding.lighting.lightDirectionX < -0.35 && anchor.x < 0.44 { cost += 0.06 }
        return cost
    }

    private static func evaluateGeometryPrior(
        entryPrior: Double,
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation,
        crop: CGRect,
        understanding: AIComposeV2SceneUnderstanding,
        protectionRect: CGRect,
        style: AIComposeV2FramingStyle
    ) -> Double {
        let subject = understanding.heroSubject
        let w = max(0.001, crop.width)
        let h = max(0.001, crop.height)
        let projectedSubj = CGRect(
            x: (subject.rect.minX - crop.minX) / w,
            y: (subject.rect.minY - crop.minY) / h,
            width: subject.rect.width / w,
            height: subject.rect.height / h
        )
        let projectedProtection = CGRect(
            x: (protectionRect.minX - crop.minX) / w,
            y: (protectionRect.minY - crop.minY) / h,
            width: protectionRect.width / w,
            height: protectionRect.height / h
        )

        var clips = AIComposeV2EdgeClip.detect(for: projectedProtection, margin: 0.016)
        // Intentional half-body portrait crops are permitted to crop below the waist (bottom edge only!)
        if subject.isPortrait && understanding.groupBoundingRect == nil && crop.width < 0.85 {
            clips.remove(.bottom)
        }
        let clipPenalty: Double = clips.isEmpty ? 0.0 : 0.18

        let projArea = Double(max(0, min(1, projectedSubj.maxX) - max(0, projectedSubj.minX)) *
                              max(0, min(1, projectedSubj.maxY) - max(0, projectedSubj.minY)))
        let idealFill: Double = {
            switch style {
            case .portraitTele: return subject.isPortrait ? 0.38 : 0.28
            case .editorial:    return subject.isPortrait ? 0.32 : 0.24
            case .geometric:    return subject.isPortrait ? 0.26 : 0.20
            }
        }()
        let sigma = subject.isPortrait ? 0.23 : 0.19
        let fillDiff = projArea - idealFill
        let fillBonus = exp(-(fillDiff * fillDiff) / (2.0 * sigma * sigma))

        let projectedAnchor = CGPoint(
            x: (subject.visualAnchor.x - crop.minX) / w,
            y: (subject.visualAnchor.y - crop.minY) / h
        )
        let alignErr = CompositionGuidelineGeometry.alignmentError(
            subjectAnchor: projectedAnchor,
            guideline: guideline,
            orientation: orientation
        )
        let alignBonus = max(0.0, 1.0 - alignErr * 4.0) * 0.22

        return max(0.05, min(1.0, entryPrior * 0.56 + fillBonus * 0.26 + alignBonus - clipPenalty))
    }

    private static func matchingRadialGuideline(for vp: CGPoint) -> CompositionGuideline {
        if hypot(vp.x - 0.5, vp.y - 0.5) < 0.16 { return .radialCenter }
        if vp.x < 0.5 && vp.y < 0.5 { return .radialUpperLeft }
        if vp.x >= 0.5 && vp.y < 0.5 { return .radialUpperRight }
        if vp.x < 0.5 && vp.y >= 0.5 { return .radialLowerLeft }
        return .radialLowerRight
    }
}
