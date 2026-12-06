//
//  AIComposeV2CloudAdvisor.swift
//  AISmartFramingCamera
//
//  Next-Gen Hybrid-Grounded Cloud AI Compose 2 Vision Advisor — 100% isolated from AI Compose 1.
//  Upgrades:
//    1. Dedicated genre/lighting/CV grounded prompt library (`AIComposeV2CloudPrompts`) with
//       exact 0..1000 `subject_box_1000`, `focus_point_1000`, `crop_1000`, and `aim_point_1000`.
//    2. C++20 Vision Lab O(1) SAT post-verification: scores Cloud's proposed crop + 4 gentle micro-nudges
//       (±3.5%) to eliminate accidental bright/busy edge slivers while preserving Cloud's exact artistic intent.
//    3. Exact 3D `worldAimPoint` synthesis for rock-solid aiming on `NativeComposeV2Director`.
//    4. Gemini 3.5/3.6/3.8 `thinkingConfig`, thought-part filtering, and multi-provider normalization.
//    5. Built-in 1-tap `runConnectionSelfTest(config:)` for real on-device diagnostics in Settings.
//

import Foundation
import CoreGraphics
#if canImport(QuartzCore)
import QuartzCore
#endif

// MARK: - Pure Cross-Platform Cloud Protocol, Extraction & Geometric Validation (Unit-Tested on macOS CI + iOS)

public enum AIComposeV2CloudProtocol {
    /// Delegates to `AIComposeV2CloudPrompts` while keeping public call-site compatibility.
    public static func buildPrompt(
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?,
        config: AIComposeV2Config = .default,
        grounding: AIComposeV2QuickGrounding = .empty
    ) -> String {
        AIComposeV2CloudPrompts.buildPrompt(
            currentZoom: currentZoom,
            maxZoom: maxZoom,
            lockedMainSubjectRect: lockedMainSubjectRect,
            preferredGuideline: preferredGuideline,
            config: config,
            grounding: grounding
        )
    }

    /// Extracts clean non-thought text from Google Gemini `generateContent` JSON response.
    public static func extractGeminiResponseText(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return nil
        }
        let nonThought = parts.compactMap { part -> String? in
            if let isThought = part["thought"] as? Bool, isThought { return nil }
            return part["text"] as? String
        }
        let joined = nonThought.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    /// Extracts text from Anthropic Messages API response.
    public static func extractAnthropicResponseText(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            return nil
        }
        let joined = content.compactMap { part -> String? in
            guard (part["type"] as? String) != "thinking" else { return nil }
            return part["text"] as? String
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    /// Extracts text from OpenAI-compatible Chat Completions response (Groq, OpenRouter, OpenAI, Pollinations, xAI, DeepSeek).
    public static func extractOpenAIResponseText(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            return nil
        }
        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let blocks = message["content"] as? [[String: Any]] {
            let joined = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// Parses, geometrically verifies, and C++20-SAT post-refines Cloud AI Compose 2 JSON.
    public static func parseCloudJSON(
        rawText: String,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        grounding: AIComposeV2QuickGrounding = .empty,
        modelID: String,
        elapsedMs: Double
    ) -> AIComposeV2Result? {
        guard let start = rawText.firstIndex(of: "{"),
              let end = rawText.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let jsonString = String(rawText[start...end])
        guard let jsonData = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        let safeCurrentZoom = max(1.0, min(5.0, currentZoom))
        let safeMaxZoom = max(safeCurrentZoom, min(5.0, maxZoom))

        // 1. Parse hero subject box (User Double-Tap Lock > Cloud 0..1000 > Local Grounding > Fallback)
        let rawLabel = ((obj["subject_vi"] as? String) ?? (obj["subject_label_vi"] as? String) ?? grounding.labelVietnamese ?? "Chủ thể")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = rawLabel.isEmpty ? "Chủ thể" : String(rawLabel.prefix(18))
        let lowerLabel = safeLabel.lowercased()
        let isPortrait = (obj["is_portrait"] as? Bool)
            ?? (grounding.isPortrait || lowerLabel.contains("người") || lowerLabel.contains("chân dung") || lowerLabel.contains("mẫu"))

        let subjectRect: CGRect = {
            if let locked = lockedMainSubjectRect {
                return MainSubjectTrackerMath.clampNormalizedRect(locked)
            }
            if let box1000 = parseYMinXMinYMaxXMax(obj["subject_box_1000"]) {
                return box1000
            }
            if let boxXYWH = obj["subject_box"] as? [Any], boxXYWH.count >= 4 {
                let vals = boxXYWH.compactMap { ($0 as? NSNumber)?.doubleValue }
                if vals.count >= 4 {
                    let scale = vals.max() ?? 1.0 > 1.5 ? 1000.0 : 1.0
                    return MainSubjectTrackerMath.clampNormalizedRect(CGRect(
                        x: vals[0] / scale, y: vals[1] / scale,
                        width: vals[2] / scale, height: vals[3] / scale
                    ))
                }
            }
            if let gRect = grounding.primarySubjectRect {
                return MainSubjectTrackerMath.clampNormalizedRect(gRect)
            }
            return CGRect(x: 0.30, y: 0.28, width: 0.40, height: 0.42)
        }()

        let focusPoint: CGPoint = {
            if lockedMainSubjectRect != nil, let gFocus = grounding.primaryFocusPoint, subjectRect.contains(gFocus) {
                return gFocus
            }
            if let fp = parseYXPoint(obj["focus_point_1000"]),
               subjectRect.insetBy(dx: -0.06, dy: -0.06).contains(fp) {
                return fp
            }
            if isPortrait {
                return CGPoint(x: subjectRect.midX, y: subjectRect.minY + subjectRect.height * 0.28)
            }
            return CGPoint(x: subjectRect.midX, y: subjectRect.midY)
        }()

        var clipped = AIComposeV2EdgeClip.detect(for: subjectRect)
        if let cloudClips = obj["clipped_edges"] as? [String] {
            for c in cloudClips {
                switch c.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
                case "left":   clipped.insert(.left)
                case "right":  clipped.insert(.right)
                case "top":    clipped.insert(.top)
                case "bottom": clipped.insert(.bottom)
                default: break
                }
            }
        }

        let subject = AIComposeV2Subject(
            rect: subjectRect,
            visualAnchor: focusPoint,
            rawLabel: "cloud_subject",
            displayNameVietnamese: safeLabel,
            confidence: 0.94,
            isUserLocked: lockedMainSubjectRect != nil,
            isPortrait: isPortrait,
            isAnimal: lowerLabel.contains("mèo") || lowerLabel.contains("chó") || lowerLabel.contains("chim"),
            gazeDirectionX: grounding.gazeDirectionX,
            clippedEdges: clipped
        )

        let resolvedGenre = grounding.understanding?.genre
            ?? (isPortrait ? (subject.area >= 0.24 ? .portraitCloseup : .portraitFullBody) : .generalScene)

        // 2. Parse multi-shot array (`shots: [...]`) with geometric validation + C++20 SAT post-scoring
        var parsedPlans: [AIComposeV2Plan] = []
        if let shots = obj["shots"] as? [[String: Any]], !shots.isEmpty {
            for (idx, shot) in shots.prefix(3).enumerated() {
                if let plan = buildValidatedShotPlan(
                    shot: shot,
                    rankIndex: idx,
                    subject: subject,
                    genre: resolvedGenre,
                    grounding: grounding,
                    currentZoom: safeCurrentZoom,
                    maxZoom: safeMaxZoom,
                    modelID: modelID
                ) {
                    parsedPlans.append(plan)
                }
            }
        }

        // Legacy single-shot fallback support
        if parsedPlans.isEmpty {
            let legacyShot: [String: Any] = [
                "guideline": (obj["guideline"] as? String) ?? "phi_grid",
                "orientation": (obj["orientation"] as? String) ?? "normal",
                "recommended_zoom": obj["recommended_zoom"] ?? Double(safeCurrentZoom),
                "target_anchor": obj["target_anchor"] as Any,
                "note_vi": (obj["note_vi"] as? String) ?? (obj["coaching_vi"] as? String) ?? ""
            ]
            if let primary = buildValidatedShotPlan(
                shot: legacyShot,
                rankIndex: 0,
                subject: subject,
                genre: resolvedGenre,
                grounding: grounding,
                currentZoom: safeCurrentZoom,
                maxZoom: safeMaxZoom,
                modelID: modelID
            ) {
                parsedPlans.append(primary)
            }
        }

        guard let primary = parsedPlans.first else { return nil }

        // Guarantee at least 2 genuinely contrasting photographic choices (Wide <-> Tele counterpart)
        var alternatives = Array(parsedPlans.dropFirst())
        if alternatives.isEmpty {
            if let synthesizedAlt = synthesizeContrastingCloudAlternative(
                primary: primary,
                subject: subject,
                genre: resolvedGenre,
                currentZoom: safeCurrentZoom,
                maxZoom: safeMaxZoom,
                modelID: modelID
            ) {
                alternatives.append(synthesizedAlt)
            }
        }

        let sceneSig = grounding.understanding?.signature ?? AIComposeV2SceneSignature(
            horizonAngleDegrees: grounding.horizonAngleDegrees,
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
            depthSeparation: 0.35,
            openSpaceLeft: 0.5,
            openSpaceRight: 0.5,
            openSpaceTop: 0.5,
            openSpaceBottom: 0.5,
            borderClutterScore: 0.25
        )

        var models = ["Cloud:\(modelID)"]
        if grounding.visionLab != nil {
            models.append("NativeComposeV2VisionLab")
        }

        return AIComposeV2Result(
            primaryPlan: primary,
            alternativePlans: alternatives,
            sceneSignature: sceneSig,
            genre: resolvedGenre,
            analysisDurationMs: elapsedMs,
            usedModels: models
        )
    }

    // MARK: - Shot Geometric Validator + C++20 Vision Lab SAT Border-Cleanliness Refinement

    private static func buildValidatedShotPlan(
        shot: [String: Any],
        rankIndex: Int,
        subject: AIComposeV2Subject,
        genre: AIComposeV2Genre,
        grounding: AIComposeV2QuickGrounding,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        modelID: String
    ) -> AIComposeV2Plan? {
        let rawGuide = (shot["guideline"] as? String) ?? "phi_grid"
        let guideline = CompositionGuideline.match(from: rawGuide)
        let orientation = parseOrientation((shot["orientation"] as? String) ?? "normal")

        let parsedCrop = parseYMinXMinYMaxXMax(shot["crop_1000"])
        let parsedAim = parseYXPoint(shot["aim_point_1000"])
        let panShift = parseSignedYXShift(shot["pan_shift_1000"])
        let groupRect = grounding.understanding?.groupBoundingRect

        let resolvedZoom: CGFloat
        var uniformCrop: CGRect

        if !subject.clippedEdges.isEmpty {
            resolvedZoom = AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)
            uniformCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
        } else if let rawCrop = parsedCrop {
            let rawSpan = max(rawCrop.width, rawCrop.height)
            let safeMinSpan = 1.0 / max(1.0, maxZoom / max(1.0, currentZoom))
            let subjectMinSpan: CGFloat = {
                if let grp = groupRect {
                    return max(grp.width, grp.height) * 1.12
                }
                if subject.isPortrait {
                    return max(subject.rect.width * 1.15, subject.rect.height * 0.52)
                }
                return max(subject.rect.width, subject.rect.height) * 1.14
            }()
            let span = max(min(1.0, max(safeMinSpan, subjectMinSpan)), min(1.0, rawSpan))
            let cx = max(span * 0.5, min(1.0 - span * 0.5, rawCrop.midX))
            let cy = max(span * 0.5, min(1.0 - span * 0.5, rawCrop.midY))
            var rect = CGRect(x: cx - span * 0.5, y: cy - span * 0.5, width: span, height: span)

            let protect = groupRect ?? subject.rect
            if protect.width <= span * 0.94 {
                if protect.minX < rect.minX { rect.origin.x = max(0, protect.minX - 0.015) }
                if protect.maxX > rect.maxX { rect.origin.x = min(1 - span, protect.maxX - span + 0.015) }
            }
            if subject.isPortrait && groupRect == nil {
                let minTop = max(0, subject.rect.minY - 0.02)
                if minTop < rect.minY { rect.origin.y = minTop }
                if subject.visualAnchor.y > rect.maxY - span * 0.18 {
                    rect.origin.y = min(1 - span, subject.visualAnchor.y - span * 0.55)
                }
            } else if protect.height <= span * 0.94 {
                if protect.minY < rect.minY { rect.origin.y = max(0, protect.minY - 0.015) }
                if protect.maxY > rect.maxY { rect.origin.y = min(1 - span, protect.maxY - span + 0.015) }
            }

            let rawZoom = currentZoom / max(0.2, span)
            resolvedZoom = AIComposeV2FocalOptics.cleanZoomStop(rawZoom, maxZoom: maxZoom)
            let finalSpan = currentZoom / max(currentZoom, resolvedZoom)
            let fx = max(0, min(1 - finalSpan, rect.midX - finalSpan * 0.5))
            let fy = max(0, min(1 - finalSpan, rect.midY - finalSpan * 0.5))
            uniformCrop = CGRect(x: fx, y: fy, width: finalSpan, height: finalSpan)
        } else {
            let rawZ = (shot["recommended_zoom"] as? NSNumber)?.doubleValue ?? Double(currentZoom)
            resolvedZoom = AIComposeV2FocalOptics.cleanZoomStop(CGFloat(rawZ), maxZoom: maxZoom)
            let span = currentZoom / max(currentZoom, resolvedZoom)
            let anchor = CompositionGuidelineGeometry.nearestAnchor(to: subject.visualAnchor, guideline: guideline, orientation: orientation)
            let cx = max(0, min(1 - span, subject.visualAnchor.x - anchor.x * span))
            let cy = max(0, min(1 - span, subject.visualAnchor.y - anchor.y * span))
            uniformCrop = CGRect(x: cx, y: cy, width: span, height: span)
        }

        // C++20 Vision Lab O(1) SAT post-verification: gently nudge away bright/busy edge slivers
        // without changing Cloud's zoom or cutting the subject!
        var opticalScore = 0.78
        if let lab = grounding.visionLab, uniformCrop.width < 0.93 && uniformCrop.height < 0.93 {
            let d = uniformCrop.width * 0.035
            let variants: [CGRect] = [
                uniformCrop,
                clampedCropShift(uniformCrop, dx: d, dy: 0, subject: subject, groupRect: groupRect),
                clampedCropShift(uniformCrop, dx: -d, dy: 0, subject: subject, groupRect: groupRect),
                clampedCropShift(uniformCrop, dx: 0, dy: d, subject: subject, groupRect: groupRect),
                clampedCropShift(uniformCrop, dx: 0, dy: -d, subject: subject, groupRect: groupRect)
            ]
            let scores = lab.scoreCrops(variants, subjectRect: subject.rect)
            if let base = scores.first {
                opticalScore = Double(base.overallOpticalScore)
                var bestIdx = 0
                var bestVal = base.overallOpticalScore
                for i in 1..<scores.count {
                    // Only nudge if it improves optical cleanliness meaningfully (+0.035+)
                    if scores[i].overallOpticalScore > bestVal + 0.035 {
                        bestVal = scores[i].overallOpticalScore
                        bestIdx = i
                    }
                }
                uniformCrop = variants[bestIdx]
                opticalScore = Double(bestVal)
            }
        }

        // Derive exact `targetAnchor` in final viewfinder space directly from `uniformCrop` + `panShift`
        let derivedAnchor: CGPoint = {
            if uniformCrop.width < 0.96 {
                let u = (subject.visualAnchor.x - uniformCrop.minX) / max(0.01, uniformCrop.width)
                let v = (subject.visualAnchor.y - uniformCrop.minY) / max(0.01, uniformCrop.height)
                let cropAnchor = CGPoint(x: max(0.14, min(0.86, u)), y: max(0.14, min(0.86, v)))
                let nearest = CompositionGuidelineGeometry.nearestAnchor(to: cropAnchor, guideline: guideline, orientation: orientation)
                if hypot(nearest.x - cropAnchor.x, nearest.y - cropAnchor.y) <= 0.065 {
                    return nearest
                }
                return cropAnchor
            }
            if abs(panShift.x) > 0.01 || abs(panShift.y) > 0.01 {
                return CGPoint(
                    x: max(0.16, min(0.84, subject.visualAnchor.x - panShift.x)),
                    y: max(0.16, min(0.84, subject.visualAnchor.y - panShift.y))
                )
            }
            if let pt = shot["target_anchor"] as? [Any], pt.count >= 2 {
                let vals = pt.compactMap { ($0 as? NSNumber)?.doubleValue }
                if vals.count >= 2 {
                    let s = max(vals[0], vals[1]) > 1.5 ? 1000.0 : 1.0
                    return CGPoint(x: max(0.14, min(0.86, vals[0] / s)), y: max(0.14, min(0.86, vals[1] / s)))
                }
            }
            return CompositionGuidelineGeometry.nearestAnchor(
                to: subject.visualAnchor,
                guideline: guideline,
                orientation: orientation
            )
        }()

        // Derive exact 3D world aim point in original captured frame (cross-checking explicit `aim_point_1000`)
        let geometricAim = AIComposeV2Plan.deriveWorldAimPoint(
            subjectAnchor: subject.visualAnchor,
            targetAnchor: derivedAnchor,
            idealCropRect: uniformCrop,
            clippedEdges: subject.clippedEdges
        )
        let worldAimPoint: CGPoint = {
            if let explicitAim = parsedAim,
               subject.clippedEdges.isEmpty,
               hypot(explicitAim.x - geometricAim.x, explicitAim.y - geometricAim.y) <= 0.16 {
                return CGPoint(
                    x: max(0.06, min(0.94, explicitAim.x)),
                    y: max(0.06, min(0.94, explicitAim.y))
                )
            }
            return geometricAim
        }()

        let defaultTag = AIComposeV2LiveCoach.composeStyleTag(
            subject: subject,
            genre: genre,
            guideline: guideline,
            recommendedZoom: resolvedZoom
        )
        let rawTag = ((shot["style_tag_vi"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let styleTag = rawTag.isEmpty ? defaultTag : String(rawTag.prefix(20))

        let fallbackNote = AIComposeV2LiveCoach.composeEditorialInsight(
            subject: subject,
            genre: genre,
            guideline: guideline,
            targetAnchor: derivedAnchor,
            currentZoom: currentZoom,
            recommendedZoom: resolvedZoom,
            signature: grounding.understanding?.signature ?? .neutral
        )
        let rawNote = (shot["note_vi"] as? String) ?? (shot["coaching_vi"] as? String) ?? ""
        let cleanNote = AIComposeV2Engine.sanitizeEditorialNote(rawNote, fallback: fallbackNote)

        let shotRole: AIComposeV2ShotRole = rankIndex == 0
            ? .editorialPrimary
            : (rankIndex == 1 ? .focalCounterpart : .creativeGeometry)

        let baseScore = max(0.72, 0.90 - Double(rankIndex) * 0.06)
        return AIComposeV2Plan(
            guideline: guideline,
            orientation: orientation,
            subject: subject,
            targetAnchor: derivedAnchor,
            worldAimPoint: worldAimPoint,
            idealCropRect: uniformCrop,
            recommendedZoom: resolvedZoom,
            styleTagVietnamese: styleTag,
            initialCoachingText: cleanNote,
            genre: genre,
            shotRole: shotRole,
            opticalScore: opticalScore,
            gaicScore: baseScore,
            sampScore: baseScore,
            charmScore: baseScore,
            geometryScore: baseScore + 0.02,
            compositeScore: baseScore,
            sourceTag: "cloud:\(modelID)"
        )
    }

    private static func clampedCropShift(
        _ crop: CGRect,
        dx: CGFloat,
        dy: CGFloat,
        subject: AIComposeV2Subject,
        groupRect: CGRect?
    ) -> CGRect {
        let protect = groupRect ?? subject.rect
        var nx = max(0, min(1 - crop.width, crop.minX + dx))
        var ny = max(0, min(1 - crop.height, crop.minY + dy))
        if protect.width <= crop.width * 0.92 {
            if protect.minX < nx + 0.015 { nx = max(0, protect.minX - 0.015) }
            if protect.maxX > nx + crop.width - 0.015 { nx = min(1 - crop.width, protect.maxX - crop.width + 0.015) }
        }
        if (!subject.isPortrait || groupRect != nil) && protect.height <= crop.height * 0.92 {
            if protect.minY < ny + 0.015 { ny = max(0, protect.minY - 0.015) }
            if protect.maxY > ny + crop.height - 0.015 { ny = min(1 - crop.height, protect.maxY - crop.height + 0.015) }
        }
        return CGRect(x: nx, y: ny, width: crop.width, height: crop.height)
    }

    private static func synthesizeContrastingCloudAlternative(
        primary: AIComposeV2Plan,
        subject: AIComposeV2Subject,
        genre: AIComposeV2Genre,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        modelID: String
    ) -> AIComposeV2Plan? {
        let altGuideline: CompositionGuideline = {
            if primary.guideline == .phiGrid { return subject.isPortrait ? .oneThirdVertical : .goldenSpiral }
            return .phiGrid
        }()
        let altZoom: CGFloat = {
            guard subject.clippedEdges.isEmpty else { return currentZoom }
            if primary.recommendedZoom < 1.45 && subject.rect.width < 0.56 && subject.rect.height < 0.62 {
                let maxSafe = min(0.76 / max(0.05, subject.rect.width), 0.78 / max(0.05, subject.rect.height))
                return AIComposeV2FocalOptics.cleanZoomStop(min(maxZoom, currentZoom * min(2.0, maxSafe)), maxZoom: maxZoom)
            }
            return AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)
        }()
        let span = currentZoom / max(currentZoom, altZoom)
        let anchor = CompositionGuidelineGeometry.nearestAnchor(to: subject.visualAnchor, guideline: altGuideline)
        let cropX = max(0, min(1 - span, subject.visualAnchor.x - anchor.x * span))
        let cropY = max(0, min(1 - span, subject.visualAnchor.y - anchor.y * span))
        let crop = CGRect(x: cropX, y: cropY, width: span, height: span)
        let tag = AIComposeV2LiveCoach.composeStyleTag(subject: subject, genre: genre, guideline: altGuideline, recommendedZoom: altZoom)
        let note = AIComposeV2LiveCoach.composeEditorialInsight(
            subject: subject,
            genre: genre,
            guideline: altGuideline,
            targetAnchor: anchor,
            currentZoom: currentZoom,
            recommendedZoom: altZoom,
            signature: .neutral
        )
        return AIComposeV2Plan(
            guideline: altGuideline,
            orientation: .normal,
            subject: subject,
            targetAnchor: anchor,
            idealCropRect: crop,
            recommendedZoom: altZoom,
            styleTagVietnamese: tag,
            initialCoachingText: note,
            genre: genre,
            shotRole: .focalCounterpart,
            opticalScore: 0.78,
            gaicScore: 0.80,
            sampScore: 0.80,
            charmScore: 0.80,
            geometryScore: 0.82,
            compositeScore: 0.81,
            sourceTag: "cloud:\(modelID)"
        )
    }

    // MARK: - Coordinate Parsers (Supports Both 0..1000 & 0..1 Gracefully)

    private static func parseYMinXMinYMaxXMax(_ raw: Any?) -> CGRect? {
        guard let arr = raw as? [Any], arr.count >= 4 else { return nil }
        let vals = arr.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard vals.count >= 4 else { return nil }
        let scale = (vals.max() ?? 1.0) > 1.5 ? 1000.0 : 1.0
        let y0 = max(0.0, min(1.0, vals[0] / scale))
        let x0 = max(0.0, min(1.0, vals[1] / scale))
        let y1 = max(0.0, min(1.0, vals[2] / scale))
        let x1 = max(0.0, min(1.0, vals[3] / scale))
        let w = x1 - x0
        let h = y1 - y0
        guard w >= 0.04, h >= 0.04 else { return nil }
        return MainSubjectTrackerMath.clampNormalizedRect(CGRect(x: x0, y: y0, width: w, height: h))
    }

    private static func parseYXPoint(_ raw: Any?) -> CGPoint? {
        guard let arr = raw as? [Any], arr.count >= 2 else { return nil }
        let vals = arr.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard vals.count >= 2 else { return nil }
        let scale = (vals.max() ?? 1.0) > 1.5 ? 1000.0 : 1.0
        let y = max(0.02, min(0.98, vals[0] / scale))
        let x = max(0.02, min(0.98, vals[1] / scale))
        return CGPoint(x: x, y: y)
    }

    private static func parseSignedYXShift(_ raw: Any?) -> CGPoint {
        guard let arr = raw as? [Any], arr.count >= 2 else { return .zero }
        let vals = arr.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard vals.count >= 2 else { return .zero }
        let maxAbs = max(abs(vals[0]), abs(vals[1]))
        let scale = maxAbs > 1.5 ? 1000.0 : 1.0
        let dy = max(-0.26, min(0.26, vals[0] / scale))
        let dx = max(-0.26, min(0.26, vals[1] / scale))
        return CGPoint(x: dx, y: dy)
    }

    public static func parseOrientation(_ raw: String) -> CompositionGuidelineOrientation {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "flip_h", "fliph", "flip_horizontal", "mirror": return .flipHorizontal
        case "flip_v", "flipv", "flip_vertical": return .flipVertical
        case "rot_180", "rotate_180", "180": return .rotate180
        default: return .normal
        }
    }
}

// MARK: - Live iOS Multi-Provider Cloud Network Advisor + Built-In Settings Self-Test

#if canImport(UIKit)
public final class AIComposeV2CloudAdvisor: @unchecked Sendable {
    public static let shared = AIComposeV2CloudAdvisor()

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 9.0
        config.timeoutIntervalForResource = 12.0
        self.session = URLSession(configuration: config)
    }

    /// Requests a multi-shot V2 editorial framing plan grounded with Vision + C++20 Vision Lab telemetry.
    /// Returns `nil` cleanly on offline / auth / quota failure so caller falls back seamlessly to local AI Compose 2.
    public func analyze(
        cgImage: CGImage,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?,
        config: AIComposeV2Config = .default
    ) async -> AIComposeV2Result? {
        guard NetworkMonitor.shared.checkConnection().isConnected else { return nil }
        let snapshot = await MainActor.run { () -> (hasKey: Bool, apiKey: String, provider: AICloudProvider, customEndpoint: String, customModelName: String, selectedModel: AIVisionModel) in
            let gemini = GeminiService.shared
            return (
                gemini.hasAPIKey,
                gemini.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                gemini.selectedProvider,
                gemini.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines),
                gemini.customModelName,
                gemini.selectedModel
            )
        }
        guard snapshot.hasKey, !snapshot.apiKey.isEmpty else { return nil }
        let apiKey = snapshot.apiKey
        let provider = snapshot.provider
        let customEndpoint = snapshot.customEndpoint
        let startTime = Self.monotonicTime()

        // 1. Run instant (~18ms) Apple Vision + C++20 Vision Lab grounding (0 CoreML RAM, clean JPEG)
        let grounding = AIComposeV2Engine.shared.extractQuickGrounding(
            cgImage: cgImage,
            lockedMainSubjectRect: lockedMainSubjectRect
        )

        // 2. Encode crisp 1280px clean JPEG (zero drawn overlay clutter)
        guard let jpegData = GeminiService.prepareImageForAnalysis(
            cgImage,
            maxDimension: 1280,
            compressionQuality: 0.85
        ) else {
            return nil
        }

        let base64 = jpegData.base64EncodedString()
        let prompt = AIComposeV2CloudProtocol.buildPrompt(
            currentZoom: currentZoom,
            maxZoom: min(5.0, maxZoom),
            lockedMainSubjectRect: lockedMainSubjectRect,
            preferredGuideline: preferredGuideline,
            config: config,
            grounding: grounding
        )

        // 3. Build verified normalized fallback chain
        let overrideModel = config.preferredCloudModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCustom = overrideModel.isEmpty ? snapshot.customModelName : overrideModel
        let rawChain = AIVisionModel.fallbackChain(
            selected: snapshot.selectedModel,
            customModelName: effectiveCustom,
            provider: provider
        )
        let healthyFirst = rawChain.filter { GeminiService.isModelHealthy($0) }
        let candidateModels = Array((healthyFirst.isEmpty ? rawChain : healthyFirst).prefix(3))

        for candidateModel in candidateModels {
            if Task.isCancelled { return nil }
            guard let request = buildURLRequest(
                provider: provider,
                modelID: candidateModel,
                apiKey: apiKey,
                customEndpoint: customEndpoint,
                base64JPEG: base64,
                prompt: prompt
            ) else {
                continue
            }

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { continue }

                if (200...299).contains(http.statusCode) {
                    let rawText: String? = {
                        switch provider {
                        case .googleGemini: return AIComposeV2CloudProtocol.extractGeminiResponseText(from: data)
                        case .anthropic:    return AIComposeV2CloudProtocol.extractAnthropicResponseText(from: data)
                        default:            return AIComposeV2CloudProtocol.extractOpenAIResponseText(from: data)
                        }
                    }()
                    let elapsedMs = max(1.0, (Self.monotonicTime() - startTime) * 1000.0)
                    if let rawText,
                       let parsed = AIComposeV2CloudProtocol.parseCloudJSON(
                           rawText: rawText,
                           currentZoom: currentZoom,
                           maxZoom: min(5.0, maxZoom),
                           lockedMainSubjectRect: lockedMainSubjectRect,
                           grounding: grounding,
                           modelID: candidateModel,
                           elapsedMs: elapsedMs
                       ) {
                        GeminiService.recordModelSuccess(candidateModel, latencyMs: Int(elapsedMs))
                        return parsed
                    }
                    continue
                }

                if http.statusCode == 401 || http.statusCode == 403 {
                    return nil
                }
                if http.statusCode == 404 || http.statusCode == 429 || http.statusCode >= 500 {
                    GeminiService.recordModelFailure(candidateModel, statusCode: http.statusCode, errorMsg: "HTTP \(http.statusCode)")
                }
            } catch {
                if Task.isCancelled { return nil }
                continue
            }
        }
        return nil
    }

    /// Lightweight 1-tap Cloud Vision health check invoked from `AIComposeV2SettingsView`.
    /// Sends a minimal text-only JSON ping to verify API key, active provider, resolved model, and round-trip latency.
    public func runConnectionSelfTest(config: AIComposeV2Config) async -> AIComposeV2CloudDiagnosticResult {
        let snapshot = await MainActor.run { () -> (hasKey: Bool, apiKey: String, provider: AICloudProvider, customEndpoint: String, customModelName: String, selectedModel: AIVisionModel) in
            let gemini = GeminiService.shared
            return (
                gemini.hasAPIKey,
                gemini.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                gemini.selectedProvider,
                gemini.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines),
                gemini.customModelName,
                gemini.selectedModel
            )
        }
        let provider = snapshot.provider
        let providerName = provider.displayName

        guard NetworkMonitor.shared.checkConnection().isConnected else {
            return AIComposeV2CloudDiagnosticResult(
                success: false,
                providerName: providerName,
                modelID: "-",
                httpStatus: 0,
                latencyMs: 0,
                messageVietnamese: "Không có kết nối mạng (AI sẽ tự chạy cục bộ)"
            )
        }
        let apiKey = snapshot.apiKey
        guard snapshot.hasKey, !apiKey.isEmpty else {
            return AIComposeV2CloudDiagnosticResult(
                success: false,
                providerName: providerName,
                modelID: "-",
                httpStatus: 0,
                latencyMs: 0,
                messageVietnamese: "Chưa nhập API Key trong mục AI Cloud"
            )
        }

        let overrideModel = config.preferredCloudModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCustom = overrideModel.isEmpty ? snapshot.customModelName : overrideModel
        let chain = AIVisionModel.fallbackChain(
            selected: snapshot.selectedModel,
            customModelName: effectiveCustom,
            provider: provider
        )
        let targetModel = chain.first ?? provider.defaultModelID
        let customEndpoint = snapshot.customEndpoint
        let start = Self.monotonicTime()

        guard let request = buildPingRequest(
            provider: provider,
            modelID: targetModel,
            apiKey: apiKey,
            customEndpoint: customEndpoint
        ) else {
            return AIComposeV2CloudDiagnosticResult(
                success: false,
                providerName: providerName,
                modelID: targetModel,
                httpStatus: 0,
                latencyMs: 0,
                messageVietnamese: "Endpoint Cloud không hợp lệ"
            )
        }

        do {
            let (data, response) = try await session.data(for: request)
            let latency = max(1, Int(((Self.monotonicTime() - start) * 1000.0).rounded()))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(status) {
                return AIComposeV2CloudDiagnosticResult(
                    success: true,
                    providerName: providerName,
                    modelID: targetModel,
                    httpStatus: status,
                    latencyMs: latency,
                    messageVietnamese: "Kết nối tốt · \(targetModel) · \(latency)ms"
                )
            }
            if status == 401 || status == 403 {
                return AIComposeV2CloudDiagnosticResult(
                    success: false,
                    providerName: providerName,
                    modelID: targetModel,
                    httpStatus: status,
                    latencyMs: latency,
                    messageVietnamese: "API Key không hợp lệ hoặc hết hạn (HTTP \(status))"
                )
            }
            if status == 429 {
                return AIComposeV2CloudDiagnosticResult(
                    success: false,
                    providerName: providerName,
                    modelID: targetModel,
                    httpStatus: status,
                    latencyMs: latency,
                    messageVietnamese: "Hết hạn mức tạm thời (HTTP 429) · Thử lại sau"
                )
            }
            if status == 404 {
                return AIComposeV2CloudDiagnosticResult(
                    success: false,
                    providerName: providerName,
                    modelID: targetModel,
                    httpStatus: status,
                    latencyMs: latency,
                    messageVietnamese: "Model '\(targetModel)' không tồn tại (HTTP 404)"
                )
            }
            _ = data
            return AIComposeV2CloudDiagnosticResult(
                success: false,
                providerName: providerName,
                modelID: targetModel,
                httpStatus: status,
                latencyMs: latency,
                messageVietnamese: "Lỗi phản hồi Cloud (HTTP \(status))"
            )
        } catch {
            let latency = max(1, Int(((Self.monotonicTime() - start) * 1000.0).rounded()))
            return AIComposeV2CloudDiagnosticResult(
                success: false,
                providerName: providerName,
                modelID: targetModel,
                httpStatus: 0,
                latencyMs: latency,
                messageVietnamese: "Hết thời gian kết nối (\(latency)ms)"
            )
        }
    }

    // MARK: - Multi-Provider Request Builders

    private func buildURLRequest(
        provider: AICloudProvider,
        modelID: String,
        apiKey: String,
        customEndpoint: String,
        base64JPEG: String,
        prompt: String
    ) -> URLRequest? {
        switch provider {
        case .googleGemini:
            let finalModel = normalizeGeminiModelID(modelID)
            guard let encodedModel = finalModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  !encodedModel.isEmpty,
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                return nil
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            var genConfig: [String: Any] = [
                "temperature": 0.25,
                "maxOutputTokens": 960,
                "responseMimeType": "application/json"
            ]
            if let thinkLevel = GeminiService.thinkingLevel(for: finalModel) {
                genConfig["thinkingConfig"] = ["thinkingLevel": thinkLevel]
            }
            let body: [String: Any] = [
                "contents": [[
                    "parts": [
                        ["text": prompt],
                        ["inline_data": ["mime_type": "image/jpeg", "data": base64JPEG]]
                    ]
                ]],
                "generationConfig": genConfig
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        case .anthropic:
            guard let url = URL(string: provider.defaultChatCompletionsURL) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "max_tokens": 960,
                "temperature": 0.25,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": base64JPEG]],
                        ["type": "text", "text": prompt]
                    ]
                ]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        default:
            let urlStr = (provider == .custom && !customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ? normalizedCustomEndpoint(customEndpoint)
                : provider.defaultChatCompletionsURL
            guard let url = URL(string: urlStr) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "temperature": 0.25,
                "max_tokens": 960,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64JPEG)"]]
                    ]
                ]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req
        }
    }

    private func buildPingRequest(
        provider: AICloudProvider,
        modelID: String,
        apiKey: String,
        customEndpoint: String
    ) -> URLRequest? {
        let pingText = "Reply ONLY with JSON: {\"ok\":true}"
        switch provider {
        case .googleGemini:
            let finalModel = normalizeGeminiModelID(modelID)
            guard let encodedModel = finalModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  !encodedModel.isEmpty,
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                return nil
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            var genConfig: [String: Any] = ["maxOutputTokens": 24, "responseMimeType": "application/json"]
            if let thinkLevel = GeminiService.thinkingLevel(for: finalModel) {
                genConfig["thinkingConfig"] = ["thinkingLevel": thinkLevel]
            }
            let body: [String: Any] = [
                "contents": [["parts": [["text": pingText]]]],
                "generationConfig": genConfig
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        case .anthropic:
            guard let url = URL(string: provider.defaultChatCompletionsURL) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "max_tokens": 24,
                "messages": [["role": "user", "content": pingText]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        default:
            let urlStr = (provider == .custom && !customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ? normalizedCustomEndpoint(customEndpoint)
                : provider.defaultChatCompletionsURL
            guard let url = URL(string: urlStr) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "max_tokens": 24,
                "messages": [["role": "user", "content": pingText]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req
        }
    }

    private func normalizedCustomEndpoint(_ raw: String) -> String {
        let custom = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom.hasSuffix("/chat/completions") || custom.hasSuffix("/messages") {
            return custom
        }
        return custom.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
    }

    private func normalizeGeminiModelID(_ modelID: String) -> String {
        let cleanModel = modelID
            .replacingOccurrences(of: "models/", with: "")
            .replacingOccurrences(of: "google/", with: "")
            .replacingOccurrences(of: ":free", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanModel.isEmpty || cleanModel == "auto") ? "gemini-3.5-flash-lite" : cleanModel
    }

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
#endif
