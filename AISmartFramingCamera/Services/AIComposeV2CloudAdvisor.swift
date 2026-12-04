//
//  AIComposeV2CloudAdvisor.swift
//  AISmartFramingCamera
//
//  Redesigned Cloud AI Compose 2 Vision Advisor — 100% isolated from AI Compose 1 (`GeminiService.swift`).
//  Fixes every critical failure of the previous Cloud v2 path:
//    1. Proper model normalization & multi-model fallback chain (no more `models/auto` 404!).
//    2. Gemini 3.5/3.6/3.8 `thinkingConfig` (`MINIMAL`/`LOW`), `maxOutputTokens: 900`, and `thought` part filtering.
//    3. Native `0..1000` `[ymin, xmin, ymax, xmax]` spatial grounding + uniform-aspect `crop_1000` per shot,
//       deriving optical zoom (`1.0x..5.0x`) and `targetAnchor` mathematically with zero directional hallucination.
//    4. Injects instant (~12ms) local Apple Vision face/gaze/horizon grounding into the text prompt while keeping
//       the uploaded 1280px JPEG 100% clean (zero drawn boxes/grid lines).
//    5. Returns 2–3 genuinely contrasting editorial shots (e.g. tight 50–77mm tele vs wide 24mm storytelling)
//       with short natural Vietnamese photographic notes (robotic "dịch máy sang trái/phải" text strictly stripped).
//

import Foundation
import CoreGraphics
#if canImport(QuartzCore)
import QuartzCore
#endif

// MARK: - Pure Cross-Platform Cloud Prompt, Extraction & Geometric Validation (Unit-Tested on macOS CI + iOS)

public enum AIComposeV2CloudProtocol {
    /// Dedicated AI Compose 2 Master Photographer prompt (completely independent of AI Compose 1).
    public static func buildPrompt(
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?,
        config: AIComposeV2Config = .default,
        grounding: AIComposeV2QuickGrounding = .empty
    ) -> String {
        let validIDs = CompositionGuideline.allVisibleCases.map(\.rawValue).joined(separator: ", ")

        let styleDirective: String = {
            switch config.framingStyle {
            case .editorial:
                return "STYLE: Editorial Balanced — pick the single strongest magazine framing (wide context or tight tele compression depending on real clutter and distance)."
            case .portraitTele:
                return "STYLE: Portrait & Telephoto Compression — strongly favor clean 1.8x–3.5x (50mm–85mm) background isolation, eye-line upper-third placement, and generous gaze looking room when subject is unclipped."
            case .geometric:
                return "STYLE: Creative Architectural & Geometric — actively look for Golden Spiral, Golden Triangle, Frame-in-Frame, Converging Lines, S-Curve, Circle, and bold symmetry."
            }
        }()

        var hints: [String] = []
        if let rect = lockedMainSubjectRect {
            let ymin = Int((rect.minY * 1000).rounded())
            let xmin = Int((rect.minX * 1000).rounded())
            let ymax = Int((rect.maxY * 1000).rounded())
            let xmax = Int((rect.maxX * 1000).rounded())
            hints.append("USER LOCKED HERO SUBJECT (MANDATORY — keep this exact subject as primary): [ymin=\(ymin), xmin=\(xmin), ymax=\(ymax), xmax=\(xmax)] in 0..1000 scale.")
        } else if let gRect = grounding.primarySubjectRect {
            let ymin = Int((gRect.minY * 1000).rounded())
            let xmin = Int((gRect.minX * 1000).rounded())
            let ymax = Int((gRect.maxY * 1000).rounded())
            let xmax = Int((gRect.maxX * 1000).rounded())
            let gazeHint: String = grounding.gazeDirectionX > 0.14
                ? ", facing viewer-right (leave looking room on right)"
                : (grounding.gazeDirectionX < -0.14 ? ", facing viewer-left (leave looking room on left)" : "")
            let name = grounding.labelVietnamese ?? "subject"
            hints.append("ON-DEVICE VISION HINT (verify visually, override if a stronger story hero exists): detected '\(name)' near [\(ymin), \(xmin), \(ymax), \(xmax)]\(gazeHint).")
        }
        if abs(grounding.horizonAngleDegrees) > 2.5 {
            hints.append(String(format: "HORIZON SENSOR HINT: frame is currently tilted by %.1f deg.", grounding.horizonAngleDegrees))
        }
        if let pref = preferredGuideline, pref.isVisible {
            hints.append("USER ACTIVE GUIDELINE: '\(pref.rawValue)' — prefer it for Shot 1 if visually natural, otherwise offer a stronger composition.")
        }
        let hintBlock = hints.isEmpty ? "" : ("\n" + hints.joined(separator: "\n"))

        return """
        You are Align Studio's Master Editorial Photographer & Cinematographer evaluating a live iPhone viewfinder frame.
        Current optical zoom: \(String(format: "%.1fx", Double(currentZoom))) | Allowed optical zoom: 1.0x–\(String(format: "%.1fx", Double(maxZoom))).
        \(styleDirective)\(hintBlock)

        COORDINATE SYSTEM (STRICT 0..1000 INTEGER SCALE):
        - Origin is TOP-LEFT: y=0 top, x=0 left, y=1000 bottom, x=1000 right.
        - Boxes use [ymin, xmin, ymax, xmax]. Points use [y, x].
        - Every shot's `crop_1000` represents the EXACT finished photograph inside this frame with the SAME aspect ratio (i.e. normalized span `ymax - ymin == xmax - xmin`, so optical zoom = `1000 / span`):
          * 1.0x full frame (24mm): [0, 0, 1000, 1000]
          * 1.5x street crop (35mm): span ~667
          * 2.0x portrait crop (50mm): span ~500
          * 3.0x telephoto isolation (77mm): span ~333
          * 4.0x–5.0x distant detail (96–120mm): span 200–250
        - ANTI-CLIPPING LAW: If the hero subject is cut off by a frame border (`clipped_edges` non-empty), DO NOT zoom tighter; set `crop_1000` to [0, 0, 1000, 1000] and set `pan_shift_1000: [dy, dx]` (-240..+240) toward the clipped border to recover the whole subject.
        - If the current 1.0x framing is already clean and balanced, set `pan_shift_1000: [0, 0]` honestly!

        PHOTOGRAPHIC CRAFT RULES:
        1. Choose exact `guideline` IDs from these 31 geometries matching what ACTUALLY exists inside `crop_1000` (NEVER default lazily to `rule_of_thirds` or `triangle_v`!):
           [\(validIDs)]
        2. Set `orientation` to `"normal"`, `"flip_h"`, `"flip_v"`, or `"rot_180"` so asymmetric guides (golden_spiral, golden_triangle, l_arrangement, compound_curve) flow naturally with the scene.
        3. Design 2 to 3 GENUINELY CONTRASTING shots in `shots`:
           - Shot 1: Single strongest editorial frame (boldly use 1.5x–4.0x whenever distant subject or cluttered background improves dramatically!).
           - Shot 2: Contrasting focal length (if Shot 1 is wide <=1.4x and subject is unclipped, make Shot 2 a crisp tight tele crop 1.8x–3.5x; if Shot 1 is tight >=1.7x, make Shot 2 a clean wide storytelling 1.0x–1.3x frame).
           - Shot 3 (optional): Distinct geometric structure from another category.
        4. `style_tag_vi`: ultra-short 2–3 word Vietnamese label (e.g. "Bán thân 50mm", "Toàn cảnh 24mm", "Tele 77mm", "Xoắn ốc 35mm").
        5. `note_vi`: calm, natural Vietnamese editorial insight (4–8 words MAX). NEVER write robotic camera commands like "dịch máy sang trái/phải" or "nâng máy lên/hạ xuống" (the live optical crosshair shows 2D aim visually!). Write why the shot looks great, e.g.:
           "Gọn nền rối, nổi rõ chủ thể" | "Chừa khoảng thở theo hướng nhìn" | "Tận dụng đường dẫn chiều sâu" | "Mở rộng trái lấy trọn chủ thể" | "Bố cục cân bằng, ánh sáng đẹp".

        Return STRICT JSON ONLY (no markdown, no prose outside JSON):
        {
          "subject_vi": "<1-2 word Vietnamese noun>",
          "is_portrait": true,
          "subject_box_1000": [ymin, xmin, ymax, xmax],
          "focus_point_1000": [fy, fx],
          "clipped_edges": [],
          "shots": [
            {
              "guideline": "<exact id from 31 list>",
              "orientation": "normal",
              "crop_1000": [ymin, xmin, ymax, xmax],
              "pan_shift_1000": [0, 0],
              "style_tag_vi": "<2-3 words>",
              "note_vi": "<4-8 words editorial Vietnamese insight>"
            }
          ]
        }
        """
    }

    /// Extracts clean non-thought text from Google Gemini `generateContent` JSON response.
    public static func extractGeminiResponseText(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return nil
        }
        // Filter out Gemini 3.6/3.8 internal thinking parts (`"thought": true`) so JSON parsing stays clean!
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

    /// Parses and geometrically verifies Cloud AI Compose 2 JSON (supports new multi-shot `0..1000` schema + legacy fallback).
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

        // 2. Parse multi-shot array (`shots: [...]`) with full geometric validation
        var parsedPlans: [AIComposeV2Plan] = []
        if let shots = obj["shots"] as? [[String: Any]], !shots.isEmpty {
            for (idx, shot) in shots.prefix(3).enumerated() {
                if let plan = buildValidatedShotPlan(
                    shot: shot,
                    rankIndex: idx,
                    subject: subject,
                    currentZoom: safeCurrentZoom,
                    maxZoom: safeMaxZoom,
                    modelID: modelID
                ) {
                    parsedPlans.append(plan)
                }
            }
        }

        // Legacy single-shot fallback support (if a third-party OpenRouter/Groq model responds with flat keys)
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
                currentZoom: safeCurrentZoom,
                maxZoom: safeMaxZoom,
                modelID: modelID
            ) {
                parsedPlans.append(primary)
            }
        }

        guard let primary = parsedPlans.first else { return nil }

        // Guarantee at least 2 genuinely contrasting photographic choices (Wide <-> Tele counterpart) if Cloud returned only 1 shot
        var alternatives = Array(parsedPlans.dropFirst())
        if alternatives.isEmpty {
            if let synthesizedAlt = synthesizeContrastingCloudAlternative(
                primary: primary,
                subject: subject,
                currentZoom: safeCurrentZoom,
                maxZoom: safeMaxZoom,
                modelID: modelID
            ) {
                alternatives.append(synthesizedAlt)
            }
        }

        let sceneSig = AIComposeV2SceneSignature(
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

        return AIComposeV2Result(
            primaryPlan: primary,
            alternativePlans: alternatives,
            sceneSignature: sceneSig,
            analysisDurationMs: elapsedMs,
            usedModels: ["Cloud:\(modelID)"]
        )
    }

    // MARK: - Shot Geometric Validator

    private static func buildValidatedShotPlan(
        shot: [String: Any],
        rankIndex: Int,
        subject: AIComposeV2Subject,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        modelID: String
    ) -> AIComposeV2Plan? {
        let rawGuide = (shot["guideline"] as? String) ?? "phi_grid"
        let guideline = CompositionGuideline.match(from: rawGuide)
        let orientation = parseOrientation((shot["orientation"] as? String) ?? "normal")

        // Determine uniform-aspect crop & optical zoom cleanly from `crop_1000` (or `recommended_zoom`)
        let parsedCrop = parseYMinXMinYMaxXMax(shot["crop_1000"])
        let panShift = parseSignedYXShift(shot["pan_shift_1000"])

        let resolvedZoom: CGFloat
        let uniformCrop: CGRect

        if !subject.clippedEdges.isEmpty {
            // Iron anti-clipping rule: never zoom tighter on an edge-clipped subject
            resolvedZoom = AIComposeV2FocalOptics.cleanZoomStop(currentZoom, maxZoom: maxZoom)
            uniformCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
        } else if let rawCrop = parsedCrop {
            // Normalize to uniform aspect ratio (`cropSize = max(w, h)`) so zoom maps 1:1 to optical lens FOV.
            // Portraits deliberately allow half-body / bust framing (requiring shoulder width + eye focus, not feet!),
            // whereas inanimate objects & animals keep their full bounding box inside the crop.
            let rawSpan = max(rawCrop.width, rawCrop.height)
            let safeMinSpan = 1.0 / max(1.0, maxZoom / max(1.0, currentZoom))
            let subjectMinSpan: CGFloat = subject.isPortrait
                ? max(subject.rect.width * 1.15, subject.rect.height * 0.52)
                : max(subject.rect.width, subject.rect.height) * 1.14
            let span = max(min(1.0, max(safeMinSpan, subjectMinSpan)), min(1.0, rawSpan))
            let cx = max(span * 0.5, min(1.0 - span * 0.5, rawCrop.midX))
            let cy = max(span * 0.5, min(1.0 - span * 0.5, rawCrop.midY))
            var rect = CGRect(x: cx - span * 0.5, y: cy - span * 0.5, width: span, height: span)

            // Keep horizontal subject width unclipped; vertically keep full object or portrait head/eyes + headroom
            if subject.rect.width <= span * 0.94 {
                if subject.rect.minX < rect.minX { rect.origin.x = max(0, subject.rect.minX - 0.015) }
                if subject.rect.maxX > rect.maxX { rect.origin.x = min(1 - span, subject.rect.maxX - span + 0.015) }
            }
            if subject.isPortrait {
                let minTop = max(0, subject.rect.minY - 0.02)
                if minTop < rect.minY { rect.origin.y = minTop }
                if subject.visualAnchor.y > rect.maxY - span * 0.18 {
                    rect.origin.y = min(1 - span, subject.visualAnchor.y - span * 0.55)
                }
            } else if subject.rect.height <= span * 0.94 {
                if subject.rect.minY < rect.minY { rect.origin.y = max(0, subject.rect.minY - 0.015) }
                if subject.rect.maxY > rect.maxY { rect.origin.y = min(1 - span, subject.rect.maxY - span + 0.015) }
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

        // Derive exact `targetAnchor` in final viewfinder space directly from `uniformCrop` + `panShift`!
        let derivedAnchor: CGPoint = {
            if uniformCrop.width < 0.96 {
                // Where subject sits inside the chosen crop window:
                let u = (subject.visualAnchor.x - uniformCrop.minX) / max(0.01, uniformCrop.width)
                let v = (subject.visualAnchor.y - uniformCrop.minY) / max(0.01, uniformCrop.height)
                let cropAnchor = CGPoint(x: max(0.14, min(0.86, u)), y: max(0.14, min(0.86, v)))
                // Snap lightly onto the chosen guideline if very close (< 0.065), else preserve exact crop intent
                let nearest = CompositionGuidelineGeometry.nearestAnchor(to: cropAnchor, guideline: guideline, orientation: orientation)
                if hypot(nearest.x - cropAnchor.x, nearest.y - cropAnchor.y) <= 0.065 {
                    return nearest
                }
                return cropAnchor
            }
            // Full-frame 1.0x shot: apply `panShift` (panning camera right by +dx moves subject left by -dx)
            if abs(panShift.x) > 0.01 || abs(panShift.y) > 0.01 {
                let shifted = CGPoint(
                    x: max(0.16, min(0.84, subject.visualAnchor.x - panShift.x)),
                    y: max(0.16, min(0.84, subject.visualAnchor.y - panShift.y))
                )
                return shifted
            }
            // Explicit target_anchor fallback (legacy)
            if let pt = shot["target_anchor"] as? [Any], pt.count >= 2 {
                let vals = pt.compactMap { ($0 as? NSNumber)?.doubleValue }
                if vals.count >= 2 {
                    let s = max(vals[0], vals[1]) > 1.5 ? 1000.0 : 1.0
                    return CGPoint(x: max(0.14, min(0.86, vals[0] / s)), y: max(0.14, min(0.86, vals[1] / s)))
                }
            }
            // Snap cleanly to the nearest true anchor on the chosen guideline
            return CompositionGuidelineGeometry.nearestAnchor(
                to: subject.visualAnchor,
                guideline: guideline,
                orientation: orientation
            )
        }()

        let defaultTag = AIComposeV2Engine.composeStyleTag(
            subject: subject,
            guideline: guideline,
            recommendedZoom: resolvedZoom
        )
        let rawTag = ((shot["style_tag_vi"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let styleTag = rawTag.isEmpty ? defaultTag : String(rawTag.prefix(20))

        let fallbackNote = AIComposeV2Engine.composeEditorialInsight(
            subject: subject,
            guideline: guideline,
            targetAnchor: derivedAnchor,
            currentZoom: currentZoom,
            recommendedZoom: resolvedZoom,
            signature: .neutral
        )
        let rawNote = (shot["note_vi"] as? String) ?? (shot["coaching_vi"] as? String) ?? ""
        let cleanNote = AIComposeV2Engine.sanitizeEditorialNote(rawNote, fallback: fallbackNote)

        let baseScore = max(0.72, 0.90 - Double(rankIndex) * 0.06)
        return AIComposeV2Plan(
            guideline: guideline,
            orientation: orientation,
            subject: subject,
            targetAnchor: derivedAnchor,
            idealCropRect: uniformCrop,
            recommendedZoom: resolvedZoom,
            styleTagVietnamese: styleTag,
            initialCoachingText: cleanNote,
            gaicScore: baseScore,
            sampScore: baseScore,
            charmScore: baseScore,
            geometryScore: baseScore + 0.02,
            compositeScore: baseScore,
            sourceTag: "cloud:\(modelID)"
        )
    }

    private static func synthesizeContrastingCloudAlternative(
        primary: AIComposeV2Plan,
        subject: AIComposeV2Subject,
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
        let tag = AIComposeV2Engine.composeStyleTag(subject: subject, guideline: altGuideline, recommendedZoom: altZoom)
        let note = AIComposeV2Engine.composeEditorialInsight(
            subject: subject,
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

// MARK: - Live iOS Multi-Provider Cloud Network Advisor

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

    /// Requests a multi-shot V2 editorial framing plan from the user's configured Cloud Vision provider
    /// using full model normalization, `thinkingConfig`, local Vision grounding, and automatic model rotation.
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
        let gemini = GeminiService.shared
        guard gemini.hasAPIKey else { return nil }
        let apiKey = gemini.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }

        let provider = gemini.selectedProvider
        let customEndpoint = gemini.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let startTime = Self.monotonicTime()

        // 1. Run instant (~12ms) local Vision grounding (face/gaze/animal/horizon) without marking the JPEG
        let grounding = AIComposeV2Engine.shared.extractQuickGrounding(cgImage: cgImage)

        // 2. Encode crisp 1280px clean JPEG (zero overlay clutter)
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

        // 3. Build verified normalized fallback chain (fixes old `models/auto` 404 bug!)
        let overrideModel = config.preferredCloudModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCustom = overrideModel.isEmpty ? gemini.customModelName : overrideModel
        let rawChain = AIVisionModel.fallbackChain(
            selected: gemini.selectedModel,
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

                // Stop immediately on invalid API key (401/403) instead of burning fallback calls
                if http.statusCode == 401 || http.statusCode == 403 {
                    return nil
                }
                // Rotate cleanly to next healthy model on 404/429/5xx
            } catch {
                if Task.isCancelled { return nil }
                continue
            }
        }
        return nil
    }

    // MARK: - Multi-Provider Request Builder (With Gemini 3.5/3.6/3.8 `thinkingConfig`)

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
            let cleanModel = modelID
                .replacingOccurrences(of: "models/", with: "")
                .replacingOccurrences(of: "google/", with: "")
                .replacingOccurrences(of: ":free", with: "")
            let finalModel = cleanModel.isEmpty || cleanModel == "auto" ? "gemini-3.5-flash-lite" : cleanModel
            var comps = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(finalModel):generateContent")
            comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
            guard let url = comps?.url else { return nil }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            var genConfig: [String: Any] = [
                "temperature": 0.25,
                "maxOutputTokens": 900,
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
                "max_tokens": 900,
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
            let urlStr = (provider == .custom && !customEndpoint.isEmpty)
                ? customEndpoint
                : provider.defaultChatCompletionsURL
            guard let url = URL(string: urlStr) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "temperature": 0.25,
                "max_tokens": 900,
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

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
#endif
