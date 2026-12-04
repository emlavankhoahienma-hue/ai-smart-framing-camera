//
//  AIComposeV2SceneClassifier.swift
//  AISmartFramingCamera
//
//  12-Genre Photographic Scene Classifier & Subject Relationship Analyzer for AI Compose 2.
//  Fuses Apple Vision entities (faces, gaze yaw, bodies, animals), OpenWorld YOLOE detections,
//  DepthAnythingV2 separation, and C++20 NativeComposeV2Vision (connected line segments, RANSAC VP,
//  horizon confidence, CIE L*a*b* directional lighting, Arnheim mass, and border clutter) into a
//  unified `AIComposeV2SceneUnderstanding` consumed by both Local ShotArchitect & Cloud Prompts.
//

import Foundation
import CoreGraphics

/// Structured entity perception payload produced before genre classification.
public struct AIComposeV2PerceivedEntities: Sendable {
    public let primarySubject: AIComposeV2Subject?
    public let allSubjects: [AIComposeV2Subject]
    public let faceCount: Int
    public let humanCount: Int
    public let animalCount: Int
    public let userLockedRect: CGRect?

    public init(
        primarySubject: AIComposeV2Subject?,
        allSubjects: [AIComposeV2Subject],
        faceCount: Int,
        humanCount: Int,
        animalCount: Int,
        userLockedRect: CGRect?
    ) {
        self.primarySubject = primarySubject
        self.allSubjects = allSubjects
        self.faceCount = faceCount
        self.humanCount = humanCount
        self.animalCount = animalCount
        self.userLockedRect = userLockedRect
    }
}

/// Complete scene intelligence snapshot consumed by `AIComposeV2ShotArchitect` and `AIComposeV2CloudPrompts`.
public struct AIComposeV2SceneUnderstanding: Sendable {
    public let genre: AIComposeV2Genre
    public let heroSubject: AIComposeV2Subject
    public let companionSubjects: [AIComposeV2Subject]
    public let edgeDistractors: [AIComposeV2Subject]
    /// Union bounding box covering all companion people when `genre == .groupPortrait` so nobody gets sliced.
    public let groupBoundingRect: CGRect?
    public let signature: AIComposeV2SceneSignature
    public let lighting: AIComposeV2LightingProfile
    public let clutteredBorders: AIComposeV2EdgeClip
    public let recommendedFocalBand: ClosedRange<CGFloat>
    public let prefersHorizonLocking: Bool
    public let hasStrongPerspective: Bool
    public let hasNaturalPortal: Bool
    public let isMinimalistCanvas: Bool
    /// Compact English telemetry line injected into Cloud prompts (grounded in real sensor/C++20 metrics).
    public let cloudGroundingSummary: String

    public init(
        genre: AIComposeV2Genre,
        heroSubject: AIComposeV2Subject,
        companionSubjects: [AIComposeV2Subject],
        edgeDistractors: [AIComposeV2Subject],
        groupBoundingRect: CGRect?,
        signature: AIComposeV2SceneSignature,
        lighting: AIComposeV2LightingProfile,
        clutteredBorders: AIComposeV2EdgeClip,
        recommendedFocalBand: ClosedRange<CGFloat>,
        prefersHorizonLocking: Bool,
        hasStrongPerspective: Bool,
        hasNaturalPortal: Bool,
        isMinimalistCanvas: Bool,
        cloudGroundingSummary: String
    ) {
        self.genre = genre
        self.heroSubject = heroSubject
        self.companionSubjects = companionSubjects
        self.edgeDistractors = edgeDistractors
        self.groupBoundingRect = groupBoundingRect
        self.signature = signature
        self.lighting = lighting
        self.clutteredBorders = clutteredBorders
        self.recommendedFocalBand = recommendedFocalBand
        self.prefersHorizonLocking = prefersHorizonLocking
        self.hasStrongPerspective = hasStrongPerspective
        self.hasNaturalPortal = hasNaturalPortal
        self.isMinimalistCanvas = isMinimalistCanvas
        self.cloudGroundingSummary = cloudGroundingSummary
    }
}

public enum AIComposeV2SceneClassifier {
    // MARK: - Primary Classification Entry Point

    public static func classify(
        entities: AIComposeV2PerceivedEntities,
        nativeVision: NCV2SceneAnalysisC,
        horizonAngleDegrees: Double
    ) -> AIComposeV2SceneUnderstanding {
        let signature = AIComposeV2SceneSignature.fromNative(
            nativeVision,
            horizonAngleDegrees: horizonAngleDegrees
        )
        let lighting = signature.lighting

        // 1. Resolve hero subject (User Lock > Strongest Perceived Entity > Geometric Scene Focal Point)
        let hero = entities.primarySubject ?? synthesizeSceneFocalSubject(from: signature)

        // 2. Separate companions (belong with hero in a group shot) vs distracting edge bystanders/clutter
        let (companions, distractors) = partitionSecondarySubjects(
            hero: hero,
            allSubjects: entities.allSubjects,
            userLocked: entities.userLockedRect != nil
        )

        // 3. Compute group union bounding box if 2+ coherent portraits are present and user did not single-lock one
        let groupRect: CGRect? = {
            guard entities.userLockedRect == nil, hero.isPortrait else { return nil }
            let portraitCompanions = companions.filter(\.isPortrait)
            guard !portraitCompanions.isEmpty else { return nil }
            var union = hero.rect
            for c in portraitCompanions {
                union = union.union(c.rect)
            }
            let clamped = MainSubjectTrackerMath.clampNormalizedRect(union)
            // Only form a group hull if people genuinely fit together (not opposite edge passersby)
            guard clamped.width <= 0.90 else { return nil }
            return clamped
        }()

        // 4. Identify cluttered border zones using open-space deficit + edge distractors
        var cluttered: AIComposeV2EdgeClip = []
        if signature.openSpaceLeft < 0.34 { cluttered.insert(.left) }
        if signature.openSpaceRight < 0.34 { cluttered.insert(.right) }
        if signature.openSpaceTop < 0.30 { cluttered.insert(.top) }
        if signature.openSpaceBottom < 0.30 { cluttered.insert(.bottom) }
        for d in distractors {
            if d.rect.midX < 0.22 { cluttered.insert(.left) }
            if d.rect.midX > 0.78 { cluttered.insert(.right) }
            if d.rect.midY < 0.20 { cluttered.insert(.top) }
            if d.rect.midY > 0.80 { cluttered.insert(.bottom) }
        }

        // 5. Structural geometry flags (calibrated against C++20 noise-filtered connected line segments)
        let hasStrongPerspective = signature.convergingStrength >= 0.30 && signature.convergingPoint != nil
        let hasNaturalPortal = signature.frameInFrameScore >= 0.34
        let hasHorizon = signature.dominantHorizonY != nil && signature.horizonConfidence >= 0.34
        let meanOpenSpace = (signature.openSpaceLeft + signature.openSpaceRight + signature.openSpaceTop + signature.openSpaceBottom) * 0.25
        let isMinimalistCanvas = meanOpenSpace >= 0.68 && signature.borderClutterScore <= 0.22 && lighting.figureGroundDeltaE >= 0.28

        // 6. Classify into 1 of 12 photographic genres
        let genre = determineGenre(
            hero: hero,
            groupRect: groupRect,
            signature: signature,
            lighting: lighting,
            hasStrongPerspective: hasStrongPerspective,
            hasNaturalPortal: hasNaturalPortal,
            hasHorizon: hasHorizon,
            isMinimalistCanvas: isMinimalistCanvas
        )

        // 7. Determine genre-authentic prime focal range
        let focalBand = recommendedFocalBand(for: genre, hero: hero, signature: signature)

        // 8. Build concise grounded English summary for Cloud prompts
        let summary = buildCloudGroundingSummary(
            genre: genre,
            hero: hero,
            groupRect: groupRect,
            signature: signature,
            lighting: lighting,
            clutteredBorders: cluttered
        )

        return AIComposeV2SceneUnderstanding(
            genre: genre,
            heroSubject: hero,
            companionSubjects: companions,
            edgeDistractors: distractors,
            groupBoundingRect: groupRect,
            signature: signature,
            lighting: lighting,
            clutteredBorders: cluttered,
            recommendedFocalBand: focalBand,
            prefersHorizonLocking: genre.isHorizonSensitive || hasHorizon,
            hasStrongPerspective: hasStrongPerspective,
            hasNaturalPortal: hasNaturalPortal,
            isMinimalistCanvas: isMinimalistCanvas,
            cloudGroundingSummary: summary
        )
    }

    // MARK: - Genre Decision Logic

    private static func determineGenre(
        hero: AIComposeV2Subject,
        groupRect: CGRect?,
        signature: AIComposeV2SceneSignature,
        lighting: AIComposeV2LightingProfile,
        hasStrongPerspective: Bool,
        hasNaturalPortal: Bool,
        hasHorizon: Bool,
        isMinimalistCanvas: Bool
    ) -> AIComposeV2Genre {
        let lowerRaw = hero.rawLabel.lowercased()
        let lowerVN = hero.displayNameVietnamese.lowercased()
        let isGenericBlob = (lowerRaw == "scene" || lowerRaw == "foreground_instance" || lowerRaw == "salient_object")

        // Portrait family takes top priority when a person/face is the hero
        if hero.isPortrait {
            if groupRect != nil {
                return .groupPortrait
            }
            // Distinguish close/half-body portrait vs environmental/full-body portrait
            if hero.area >= 0.24 || (hero.rect.height >= 0.56 && hero.rect.width >= 0.34) {
                return .portraitCloseup
            }
            return .portraitFullBody
        }

        // Pet / Animal photography
        if hero.isAnimal || lowerRaw.contains("cat") || lowerRaw.contains("dog") || lowerRaw.contains("bird") {
            return .petAnimal
        }

        // Culinary / Food & Drinks
        if isFoodOrBeverage(rawLabel: lowerRaw, vnLabel: lowerVN) {
            return .foodCulinary
        }

        // Natural Frame-in-Frame portal (doorway, arch, window)
        if hasNaturalPortal && signature.frameInFrameScore >= 0.42 {
            return .framedPortal
        }

        // Architecture & strong geometric lines
        if isArchitectureLabel(rawLabel: lowerRaw, vnLabel: lowerVN) {
            return .architectureGeometry
        }

        // Product / Still-Life object (explicit non-generic small-to-medium object)
        if !isGenericBlob && isProductOrStillLife(rawLabel: lowerRaw, vnLabel: lowerVN) && hero.area <= 0.48 {
            return .productObject
        }

        // Street / Corridor leading lines & vanishing point
        if hasStrongPerspective && (signature.detectedSegmentCount >= 8 || signature.convergingStrength >= 0.42) {
            return .streetPerspective
        }

        // Architectural geometry even without explicit building label (strong vertical + horizontal + symmetry)
        let orthoEnergy = signature.verticalLineEnergy + signature.horizontalLineEnergy
        if isGenericBlob && signature.detectedSegmentCount >= 10 && orthoEnergy >= 0.58 &&
           (signature.symmetryScore >= 0.58 || signature.verticalLineEnergy >= 0.34) {
            return .architectureGeometry
        }

        // Landscape & Horizon (clear sky/ground or sea/sky horizon line)
        if hasHorizon && (isGenericBlob || hero.area > 0.38 || signature.horizontalLineEnergy >= 0.32) {
            return .landscapeHorizon
        }

        // Minimalist isolated subject on clean negative space
        if !isGenericBlob && isMinimalistCanvas && hero.area >= 0.04 && hero.area <= 0.34 && lighting.figureGroundDeltaE >= 0.30 {
            return .minimalistCenter
        }

        // Named standalone object fallback
        if !isGenericBlob && hero.area >= 0.03 && hero.area <= 0.42 {
            return .productObject
        }

        return .generalScene
    }

    private static func partitionSecondarySubjects(
        hero: AIComposeV2Subject,
        allSubjects: [AIComposeV2Subject],
        userLocked: Bool
    ) -> (companions: [AIComposeV2Subject], distractors: [AIComposeV2Subject]) {
        var companions: [AIComposeV2Subject] = []
        var distractors: [AIComposeV2Subject] = []

        for other in allSubjects {
            if other == hero { continue }
            // Skip duplicate overlapping detections of the hero itself
            let inter = hero.rect.intersection(other.rect)
            if !inter.isNull {
                let interArea = Double(inter.width * inter.height)
                let minArea = max(1e-5, min(hero.area, other.area))
                if interArea / minArea > 0.48 { continue }
            }

            if !userLocked && hero.isPortrait && other.isPortrait {
                // Companion check: similar scale (within 2.3x height) and not clipped at far outer edge
                let hRatio = max(hero.rect.height, other.rect.height) / max(0.01, min(hero.rect.height, other.rect.height))
                let horizontalGap = abs(hero.rect.midX - other.rect.midX)
                let isEdgeCutBystander = !other.clippedEdges.isEmpty && other.area < hero.area * 0.45
                if hRatio <= 2.35 && horizontalGap <= 0.56 && !isEdgeCutBystander {
                    companions.append(other)
                    continue
                }
            }

            // Peripheral objects or far-smaller bystanders near borders are distractors we prefer to crop cleanly out
            let nearEdge = other.rect.minX < 0.14 || other.rect.maxX > 0.86 || other.rect.minY < 0.12 || other.rect.maxY > 0.88
            if nearEdge || other.area < hero.area * 0.55 {
                distractors.append(other)
            }
        }
        return (companions, distractors)
    }

    private static func synthesizeSceneFocalSubject(from sig: AIComposeV2SceneSignature) -> AIComposeV2Subject {
        let focal: CGPoint = {
            if let vp = sig.convergingPoint, sig.convergingStrength >= 0.25 {
                return vp
            }
            if let hY = sig.dominantHorizonY {
                return CGPoint(x: sig.visualCenterOfMass.x, y: CGFloat(hY))
            }
            return sig.visualCenterOfMass
        }()
        let rect = MainSubjectTrackerMath.clampNormalizedRect(CGRect(
            x: focal.x - 0.16,
            y: focal.y - 0.14,
            width: 0.32,
            height: 0.28
        ))
        return AIComposeV2Subject(
            rect: rect,
            visualAnchor: focal,
            rawLabel: "scene",
            displayNameVietnamese: "Khung cảnh",
            confidence: 0.58
        )
    }

    private static func recommendedFocalBand(
        for genre: AIComposeV2Genre,
        hero: AIComposeV2Subject,
        signature: AIComposeV2SceneSignature
    ) -> ClosedRange<CGFloat> {
        switch genre {
        case .portraitCloseup:
            return hero.area < 0.22 ? 2.0...3.5 : 1.5...2.5
        case .portraitFullBody:
            return hero.area < 0.14 ? 1.5...3.0 : 1.0...2.0
        case .groupPortrait:
            return 1.0...1.5
        case .petAnimal:
            return hero.area < 0.16 ? 2.0...3.5 : 1.3...2.5
        case .foodCulinary:
            return hero.area < 0.20 ? 1.5...2.5 : 1.0...2.0
        case .architectureGeometry:
            return signature.borderClutterScore > 0.32 ? 1.0...2.0 : 1.0...1.5
        case .streetPerspective:
            return 1.0...2.0
        case .landscapeHorizon:
            return 1.0...1.5
        case .productObject:
            return hero.area < 0.18 ? 1.8...3.0 : 1.3...2.2
        case .minimalistCenter:
            return hero.area < 0.12 ? 1.5...3.0 : 1.0...2.0
        case .framedPortal:
            return 1.0...1.8
        case .generalScene:
            return signature.borderClutterScore > 0.30 ? 1.3...2.5 : 1.0...2.0
        }
    }

    // MARK: - Grounded Summary Builder for Cloud Vision

    private static func buildCloudGroundingSummary(
        genre: AIComposeV2Genre,
        hero: AIComposeV2Subject,
        groupRect: CGRect?,
        signature: AIComposeV2SceneSignature,
        lighting: AIComposeV2LightingProfile,
        clutteredBorders: AIComposeV2EdgeClip
    ) -> String {
        var parts: [String] = []
        parts.append("Genre=\(genre.promptEnglishName)")
        parts.append("Lighting=\(lighting.character.promptDescription) (luma=\(String(format: "%.2f", lighting.meanLuminance)), deltaE=\(String(format: "%.2f", lighting.figureGroundDeltaE)))")

        if let grp = groupRect {
            parts.append("GroupHull=[\(Int((grp.minY * 1000).rounded())), \(Int((grp.minX * 1000).rounded())), \(Int((grp.maxY * 1000).rounded())), \(Int((grp.maxX * 1000).rounded()))]")
        }
        if let vp = signature.convergingPoint, signature.convergingStrength >= 0.26 {
            parts.append("VanishingPoint=[\(Int((vp.y * 1000).rounded())), \(Int((vp.x * 1000).rounded()))] strength=\(String(format: "%.2f", signature.convergingStrength))")
        }
        if let hY = signature.dominantHorizonY, signature.horizonConfidence >= 0.30 {
            parts.append("HorizonY=\(Int((hY * 1000).rounded())) tilt=\(String(format: "%.1fdeg", signature.horizonAngleDegrees))")
        } else if abs(signature.horizonAngleDegrees) > 2.5 {
            parts.append("Tilt=\(String(format: "%.1fdeg", signature.horizonAngleDegrees))")
        }
        if signature.symmetryScore >= 0.62 {
            parts.append("Symmetry=\(String(format: "%.2f", signature.symmetryScore))")
        }
        if signature.frameInFrameScore >= 0.32 {
            parts.append("PortalFrame=\(String(format: "%.2f", signature.frameInFrameScore))")
        }
        if signature.sCurveScore >= 0.30 {
            parts.append("SCurve=\(String(format: "%.2f", signature.sCurveScore))")
        }
        var clutterSides: [String] = []
        if clutteredBorders.contains(.left) { clutterSides.append("left") }
        if clutteredBorders.contains(.right) { clutterSides.append("right") }
        if clutteredBorders.contains(.top) { clutterSides.append("top") }
        if clutteredBorders.contains(.bottom) { clutterSides.append("bottom") }
        if !clutterSides.isEmpty {
            parts.append("BusyBorders=\(clutterSides.joined(separator: "+")) (clutter=\(String(format: "%.2f", signature.borderClutterScore)))")
        }
        if abs(hero.gazeDirectionX) > 0.14 {
            parts.append("Gaze=\(hero.gazeDirectionX > 0 ? "looking-right" : "looking-left")")
        }
        return parts.joined(separator: " | ")
    }

    // MARK: - Label Taxonomy Helpers

    private static func isFoodOrBeverage(rawLabel: String, vnLabel: String) -> Bool {
        let tokens = ["food", "dish", "cake", "pizza", "bowl", "plate", "cup", "mug", "coffee",
                      "glass", "drink", "meal", "burger", "noodle", "sushi", "dessert", "fruit", "bread"]
        return tokens.contains(where: { rawLabel.contains($0) }) ||
               vnLabel == "món ăn" || vnLabel == "ly nước"
    }

    private static func isArchitectureLabel(rawLabel: String, vnLabel: String) -> Bool {
        let tokens = ["building", "tower", "house", "bridge", "arch", "temple", "church", "facade", "stair", "corridor"]
        return tokens.contains(where: { rawLabel.contains($0) }) || vnLabel == "kiến trúc"
    }

    private static func isProductOrStillLife(rawLabel: String, vnLabel: String) -> Bool {
        let tokens = ["bottle", "phone", "laptop", "camera", "watch", "bag", "handbag", "shoe", "sneaker",
                      "book", "flower", "vase", "lamp", "chair", "clock", "hat", "perfume", "toy", "car", "motorcycle"]
        return tokens.contains(where: { rawLabel.contains($0) }) ||
               vnLabel == "chai" || vnLabel == "túi" || vnLabel == "thiết bị" ||
               vnLabel == "hoa lá" || vnLabel == "sách" || vnLabel == "phụ kiện" || vnLabel == "đồ vật"
    }
}
