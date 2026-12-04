//
//  AIComposeV2CloudPrompts.swift
//  AISmartFramingCamera
//
//  Dedicated Master Photographer Prompt Architecture for AI Compose 2 Cloud Vision.
//  100% isolated from AI Compose 1 (`GeminiService.swift`).
//  Features:
//    - Genre-specialized photographic craft instructions across all 12 scene genres
//      (portrait anatomy, group hull protection, culinary overhead/45deg, architecture symmetry,
//      landscape horizon 1/3-2/3, street vanishing point, pet eye-level, minimalist negative space).
//    - Grounded sensor/CV telemetry injection (Apple Vision face/gaze/group + C++20 Vision Lab
//      CIE L*a*b* directional lighting, RANSAC vanishing point, horizon tilt, busy border zones)
//      while keeping the uploaded JPEG 100% pristine (zero drawn overlay boxes).
//    - Strict 0..1000 integer spatial contract (`subject_box_1000`, `focus_point_1000`, `crop_1000`,
//      `aim_point_1000`, `pan_shift_1000`) eliminating directional text hallucination completely.
//

import Foundation
import CoreGraphics

public enum AIComposeV2CloudPrompts {
    /// Builds the complete genre- and style-calibrated Master Editorial Photographer prompt for AI Compose 2.
    public static func buildPrompt(
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?,
        config: AIComposeV2Config = .default,
        grounding: AIComposeV2QuickGrounding = .empty
    ) -> String {
        let validIDs = CompositionGuideline.allVisibleCases.map(\.rawValue).joined(separator: ", ")
        let genre = grounding.understanding?.genre ?? (grounding.isPortrait ? .portraitFullBody : .generalScene)

        let styleDirective = styleBlock(for: config.framingStyle)
        let genreCraft = genreDirective(for: genre)
        let groundingBlock = telemetryBlock(
            lockedMainSubjectRect: lockedMainSubjectRect,
            preferredGuideline: preferredGuideline,
            grounding: grounding
        )

        return """
        You are Align Studio's Master Editorial Photographer & Optical Cinematographer evaluating a live iPhone camera viewfinder frame.
        Current optical zoom: \(String(format: "%.1fx", Double(currentZoom))) (24mm eq. = 1.0x) | Allowed optical zoom: 1.0x–\(String(format: "%.1fx", Double(maxZoom))).
        \(styleDirective)
        \(genreCraft)\(groundingBlock)

        COORDINATE SYSTEM (STRICT 0..1000 INTEGER SCALE — TOP-LEFT ORIGIN):
        - y=0 top, x=0 left, y=1000 bottom, x=1000 right.
        - Boxes: [ymin, xmin, ymax, xmax]. Points: [y, x].
        - Every shot's `crop_1000` is the EXACT final photograph inside this frame keeping the SAME aspect ratio (span = ymax - ymin == xmax - xmin; optical zoom = 1000 / span):
          * 1.0x full frame (24mm): [0, 0, 1000, 1000]
          * 1.5x classic street (35mm): span ~667
          * 2.0x editorial portrait (50mm): span ~500
          * 3.0x telephoto isolation (77mm): span ~333
          * 4.0x–5.0x detail compression (96–120mm): span 200–250
        - `aim_point_1000`: [ay, ax] is the EXACT 3D world point in this current frame that the photographer should aim the CENTER of their camera at!
          * For a zoomed crop (`span < 960`), `aim_point_1000` MUST equal the center of `crop_1000` (`[(ymin+ymax)/2, (xmin+xmax)/2]`).
          * For a full-frame `1.0x` re-composition, `aim_point_1000` equals `[500 + pan_dy, 500 + pan_dx]`.
        - ANTI-CLIPPING LAW: If the hero subject (or group) is cut off at a frame border (`clipped_edges` non-empty), NEVER zoom tighter; set `crop_1000` to `[0, 0, 1000, 1000]` and set `pan_shift_1000: [dy, dx]` (-240..+240) toward the clipped border so the whole subject enters the frame cleanly.
        - HONESTY LAW: If the current 1.0x frame is already strong and well-balanced, set `pan_shift_1000: [0, 0]` and `aim_point_1000: [500, 500]` instead of inventing fake camera movement!

        PHOTOGRAPHIC CRAFT STANDARDS:
        1. Choose exact `guideline` IDs from these 31 geometries matching REAL structure visible inside `crop_1000` (NEVER default lazily to `rule_of_thirds` or `triangle_v`!):
           [\(validIDs)]
        2. Set `orientation` to `"normal"`, `"flip_h"`, `"flip_v"`, or `"rot_180"` so asymmetric guides (`golden_spiral`, `golden_triangle`, `l_arrangement`, `compound_curve`) match real visual flow.
        3. Design 2 to 3 GENUINELY CONTRASTING shots in `shots`:
           - Shot 1 (`editorialPrimary`): Single strongest magazine-grade shot (boldly crop to 1.5x–4.0x whenever distant subject or cluttered borders improve cleanly!).
           - Shot 2 (`focalCounterpart`): Contrasting focal length (if Shot 1 is wide <=1.4x and subject is unclipped, design a tight telephoto 1.8x–3.5x isolation; if Shot 1 is tight >=1.7x, design a clean wide 1.0x–1.3x environmental storytelling frame).
           - Shot 3 (`creativeGeometry`): Distinct geometric composition family (e.g., Golden Spiral, Converging Lines, Frame-in-Frame, Symmetry, Circle, or Diagonal).
        4. `style_tag_vi`: ultra-short 2–3 word Vietnamese chip label (e.g. "Bán thân 50mm", "Toàn cảnh 24mm", "Tele 77mm", "Xoắn ốc 35mm", "Đối xứng 24mm").
        5. `note_vi`: calm, authentic Vietnamese photography insight (4–8 words MAX). STRICTLY FORBIDDEN: robotic directional text like "dịch máy sang trái/phải", "nâng máy lên", "hạ máy xuống" (our 3D optical aim reticle handles 2D aiming smoothly!). Explain WHY the shot works, e.g.:
           "Khung 50mm gọn nền, nổi rõ chủ thể" | "Chừa khoảng thở theo hướng nhìn" | "Tận dụng đường dẫn chiều sâu" | "Ánh sáng xiên đẹp, tách gọn chủ thể" | "Mở rộng trái lấy trọn chủ thể".

        Return STRICT JSON ONLY (zero markdown fences, zero prose outside JSON):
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
              "aim_point_1000": [ay, ax],
              "pan_shift_1000": [0, 0],
              "style_tag_vi": "<2-3 words>",
              "note_vi": "<4-8 words editorial Vietnamese insight>"
            }
          ]
        }
        """
    }

    // MARK: - Style & Genre Specialized Directives

    private static func styleBlock(for style: AIComposeV2FramingStyle) -> String {
        switch style {
        case .editorial:
            return "STYLE: Editorial Balanced — select the single strongest magazine photograph (environmental wide or tight telephoto compression based on real clutter, distance, and lighting)."
        case .portraitTele:
            return "STYLE: Portrait & Telephoto Compression — prioritize clean 1.8x–3.5x (50mm–85mm) background isolation, eye-line upper-third placement, generous gaze looking room, and classical portrait cut lines."
        case .geometric:
            return "STYLE: Creative Architectural & Geometric — actively seek Golden Spiral, Golden Triangle, Frame-in-Frame, Converging Lines, S-Curve, Circle, and bold structural symmetry."
        }
    }

    private static func genreDirective(for genre: AIComposeV2Genre) -> String {
        switch genre {
        case .portraitCloseup, .portraitFullBody:
            return "GENRE CRAFT (Portrait): Place eyes near upper 1/3 (y ~260–340), leave generous looking room in gaze direction, keep crown headroom (6–12%), and NEVER amputate right at chin, neck, knees, or ankles (prefer clean full-body, mid-thigh, waist-up, or tight bust cuts)."
        case .groupPortrait:
            return "GENRE CRAFT (Group Portrait): Keep EVERY companion inside the crop with balanced left/right breathing room — NEVER zoom in and slice a companion person out of the frame."
        case .petAnimal:
            return "GENRE CRAFT (Pet/Animal): Focus sharply on eyes/head, leave extra space in the animal's facing direction, and use 1.5x–3.0x compression if floor/room edges are cluttered."
        case .foodCulinary:
            return "GENRE CRAFT (Culinary): Eliminate messy table edges/cutlery clutter via clean 1.5x–2.5x crops, favoring `circle`, `golden_spiral`, `phi_grid`, or clean tabletop symmetry."
        case .architectureGeometry:
            return "GENRE CRAFT (Architecture): Respect vertical & horizontal alignment, emphasize bilateral symmetry (`center_vertical`, `cross`, `grid_4x4`) or clean perspective convergence without awkward cropped roofs/pillars."
        case .streetPerspective:
            return "GENRE CRAFT (Street Perspective): Anchor the real vanishing point cleanly with `converging_lines` or matching `radial_*` guide and preserve leading depth lines."
        case .landscapeHorizon:
            return "GENRE CRAFT (Landscape): Place the dominant horizon cleanly on upper 1/3 (`one_third_horizontal`), lower 1/3 (`two_thirds_horizontal`), or mirrored center (`center_horizontal`) depending on sky vs foreground drama."
        case .productObject:
            return "GENRE CRAFT (Product/Still-Life): Keep the entire object 100% unclipped, eliminate distracting background corners, and emphasize figure-ground tonal contrast."
        case .minimalistCenter:
            return "GENRE CRAFT (Minimalist): Honor clean negative space (`center_vertical`, `circle`, or asymmetric `golden_spiral`) — do not over-crop away the breathing canvas."
        case .framedPortal:
            return "GENRE CRAFT (Natural Frame-in-Frame): Keep the surrounding doorway/window/arch borders symmetrical around the inner hero using `frame_in_frame`."
        case .generalScene:
            return "GENRE CRAFT (Editorial Scene): Identify the clear story hero, slice away distracting edge clutter, and balance visual weight with clean negative space."
        }
    }

    private static func telemetryBlock(
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?,
        grounding: AIComposeV2QuickGrounding
    ) -> String {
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

        if let summary = grounding.understanding?.cloudGroundingSummary, !summary.isEmpty {
            hints.append("OPTICAL & LIGHTING TELEMETRY: \(summary).")
        } else if abs(grounding.horizonAngleDegrees) > 2.5 {
            hints.append(String(format: "HORIZON SENSOR HINT: frame is currently tilted by %.1f deg.", grounding.horizonAngleDegrees))
        }

        if let pref = preferredGuideline, pref.isVisible {
            hints.append("USER ACTIVE GUIDELINE: '\(pref.rawValue)' — prefer it for Shot 1 if visually natural, otherwise offer a stronger composition.")
        }
        return hints.isEmpty ? "" : ("\n" + hints.joined(separator: "\n"))
    }
}
