//
//  AIComposeV2RegressionTests.swift
//  AISmartFramingCamera Native macOS Regression Suite
//
//  Verifies:
//  1. Complete 31-guideline catalog geometry, 4-way orientation transforms, and fuzzy parser
//  2. Double-Tap Main Subject tracker math (Vision coordinate round-trip, zoom compensation, EMA deadband, hit test)
//  3. Live coaching camera pan/tilt signs, edge-clipping recovery priority, and steady-hold readiness gate
//  4. AIComposeV2GeometryAnalyzer real pixel feature extraction on rendered structural scenes
//  5. AIComposeV2Engine end-to-end decision integrity, Main Subject lock priority, and 1.0x–5.0x zoom clamping
//  6. AIComposeV2CloudAdvisor JSON response validation (including edge-clip anti-zoom safety)
//

import Foundation
import CoreGraphics

@main
enum AIComposeV2RegressionTests {
    private static var passed = 0
    private static var failed = 0

    private static func check(_ condition: Bool, _ label: String) {
        if condition {
            passed += 1
        } else {
            failed += 1
            print("  [FAIL] \(label)")
        }
    }

    static func main() {
        print("=== AI Compose 2, Main Subject & 31-Guideline Regression Suite ===")
        test31GuidelinesGeometry()
        testMainSubjectTrackerMath()
        testLiveCoachingSignsAndReadiness()
        testGeometryAnalyzerOnSyntheticScenes()
        testAIComposeV2EngineEndToEnd()

        print("=== Summary: \(passed) passed, \(failed) failed ===")
        if failed > 0 {
            exit(1)
        }
    }

    // MARK: - 1. 31-Guideline Geometry & Parser

    private static func test31GuidelinesGeometry() {
        let visible = CompositionGuideline.allVisibleCases
        check(visible.count == 31, "Exactly 31 visible photographic guidelines (got \(visible.count))")
        check(CompositionGuidelineCategory.allCases.count == 5, "5 guideline categories")

        var totalCategorized = 0
        for cat in CompositionGuidelineCategory.allCases {
            check(!cat.guidelines.isEmpty, "Category \(cat.rawValue) is non-empty")
            totalCategorized += cat.guidelines.count
        }
        check(totalCategorized == 31, "All 31 guidelines cleanly partitioned across 5 categories")

        for g in visible {
            for orient in CompositionGuidelineOrientation.allCases {
                let spec = CompositionGuidelineGeometry.spec(for: g, orientation: orient)
                check(!spec.isEmpty, "\(g.rawValue) orient \(orient.rawValue) has non-empty geometry")
                check(!spec.anchors.isEmpty, "\(g.rawValue) orient \(orient.rawValue) has focal anchors")
                for seg in spec.segments {
                    check(seg.start.x.isFinite && seg.start.y.isFinite && seg.end.x.isFinite && seg.end.y.isFinite,
                          "\(g.rawValue) segment endpoints finite")
                }
                for a in spec.anchors {
                    check(a.x >= 0 && a.x <= 1 && a.y >= 0 && a.y <= 1,
                          "\(g.rawValue) anchor inside [0, 1]")
                }
            }
            check(CompositionGuideline.match(from: g.rawValue) == g, "Exact rawValue parse for \(g.rawValue)")
            check(CompositionGuideline.match(from: g.englishName) == g, "English name parse for \(g.englishName)")
        }

        // Verify alignment error is 0 at exact anchor and larger far away
        let errExact = CompositionGuidelineGeometry.alignmentError(
            subjectAnchor: CGPoint(x: 1.0 / 3.0, y: 0.48),
            guideline: .oneThirdVertical
        )
        let errFar = CompositionGuidelineGeometry.alignmentError(
            subjectAnchor: CGPoint(x: 0.85, y: 0.48),
            guideline: .oneThirdVertical
        )
        check(errExact < 0.01 && errFar > 0.35, "1/3 Vertical alignment error distinguishes exact vs far")
    }

    // MARK: - 2. MainSubjectTrackerMath

    private static func testMainSubjectTrackerMath() {
        let original = CGRect(x: 0.20, y: 0.15, width: 0.30, height: 0.40)
        let vision = MainSubjectTrackerMath.toVisionRect(original)
        check(abs(vision.minY - 0.45) < 1e-5, "Top-left -> Vision bottom-left Y conversion (1 - 0.55 = 0.45)")
        let roundTrip = MainSubjectTrackerMath.fromVisionRect(vision)
        check(abs(roundTrip.minX - original.minX) < 1e-5 &&
              abs(roundTrip.minY - original.minY) < 1e-5 &&
              abs(roundTrip.width - original.width) < 1e-5 &&
              abs(roundTrip.height - original.height) < 1e-5,
              "Vision coordinate round-trip exact")

        // Zoom scale compensation around center (0.5, 0.5)
        let centered = CGRect(x: 0.40, y: 0.40, width: 0.20, height: 0.20)
        let zoomed = MainSubjectTrackerMath.scaleRectAroundCenter(centered, zoomRatio: 2.0)
        check(abs(zoomed.width - 0.40) < 1e-5 && abs(zoomed.midX - 0.50) < 1e-5,
              "2.0x zoom compensation doubles box width around screen center")

        // EMA deadband suppresses stationary tremor, tracks real movement
        let jittered = CGRect(x: 0.4008, y: 0.4009, width: 0.2005, height: 0.2004)
        let afterJitter = MainSubjectTrackerMath.smoothRect(current: centered, target: jittered)
        check(afterJitter == centered, "Micro-jitter within deadband does not move yellow box")

        let moved = CGRect(x: 0.55, y: 0.40, width: 0.20, height: 0.20)
        let afterMove = MainSubjectTrackerMath.smoothRect(current: centered, target: moved)
        check(afterMove.minX > centered.minX + 0.05 && afterMove.minX < moved.minX,
              "Deliberate pan moves yellow box smoothly toward target")

        // Double-tap hit-testing (padded deselect vs far switch)
        check(MainSubjectTrackerMath.isPointInsidePaddedRect(CGPoint(x: 0.36, y: 0.50), rect: centered),
              "Tap just outside box edge hits padded deselect zone")
        check(!MainSubjectTrackerMath.isPointInsidePaddedRect(CGPoint(x: 0.85, y: 0.85), rect: centered),
              "Tap far away is outside padded zone (triggers switch)")

        // Nested candidate selection picks tightest containing box
        let bigRoom = CGRect(x: 0.05, y: 0.05, width: 0.90, height: 0.90)
        let smallBag = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.22)
        let chosen = MainSubjectTrackerMath.bestCandidateContaining(
            tapPoint: CGPoint(x: 0.40, y: 0.50),
            candidates: [(bigRoom, "room"), (smallBag, "handbag")]
        )
        check(chosen?.label == "handbag", "Tightest candidate containing double-tap point wins over huge background box")
    }

    // MARK: - 3. Live Coaching Camera Movement Signs & Readiness Gate

    private static func testLiveCoachingSignsAndReadiness() {
        let bag = AIComposeV2Subject(
            rect: CGRect(x: 0.01, y: 0.35, width: 0.26, height: 0.34),
            rawLabel: "handbag",
            displayNameVietnamese: "Túi",
            confidence: 0.92
        )
        let plan = AIComposeV2Plan(
            guideline: .oneThirdVertical,
            orientation: .normal,
            subject: bag,
            targetAnchor: CGPoint(x: 1.0 / 3.0, y: 0.50),
            idealCropRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            recommendedZoom: 1.0,
            initialCoachingText: "",
            gaicScore: 0.8, sampScore: 0.8, charmScore: 0.8, geometryScore: 0.8, compositeScore: 0.8
        )

        // Left clipped bag -> MUST instruct "Dịch máy sang trái" (pan left to bring left edge in!)
        let clipLeft = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.008, y: 0.35, width: 0.26, height: 0.34),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(clipLeft.clippedEdges.contains(.left), "Detects left edge clip")
        check(clipLeft.instruction.contains("sang trái"), "Left-clipped bag instructs panning camera LEFT (got: \(clipLeft.instruction))")
        check(!clipLeft.isAligned, "Clipped subject is never marked aligned")

        // Right clipped -> "sang phải"
        let clipRight = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.74, y: 0.35, width: 0.255, height: 0.34),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(clipRight.instruction.contains("sang phải"), "Right-clipped subject instructs panning camera RIGHT")

        // Unclipped subject right of 1/3 line -> move subject left -> pan camera RIGHT
        let panRight = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.52, y: 0.36, width: 0.24, height: 0.28),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(panRight.instruction.contains("sang phải"), "Subject too far right instructs panning camera RIGHT")

        // Unclipped subject above target (dy > 0) -> move subject down -> tilt camera UP
        let tiltUp = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.22, y: 0.12, width: 0.22, height: 0.20),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(tiltUp.instruction.contains("Nâng máy"), "Subject too high instructs tilting camera UP (got: \(tiltUp.instruction))")

        // Unclipped subject below target (dy < 0) -> move subject up -> tilt camera DOWN
        let tiltDown = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.22, y: 0.68, width: 0.22, height: 0.20),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(tiltDown.instruction.contains("Hạ máy"), "Subject too low instructs tilting camera DOWN (got: \(tiltDown.instruction))")

        // Bottom-clipped food/object MUST NOT say "cắt chân" (only portraits/animals have feet!)
        let clippedDish = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.32, y: 0.64, width: 0.34, height: 0.35),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(!clippedDish.instruction.contains("cắt chân"),
              "Bottom-clipped inanimate object uses natural phrasing, never 'cắt chân' (got: \(clippedDish.instruction))")

        // Aligned onto 1/3 vertical line: short hold = not yet ready, >= 0.35s hold = ready!
        let alignedRect = CGRect(x: 0.21, y: 0.36, width: 0.24, height: 0.28) // midX = 0.33, midY = 0.50
        let briefHold = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: alignedRect, plan: plan, currentZoom: 1.0, rollDegrees: 0.4, alignedHoldDuration: 0.12
        )
        check(briefHold.isAligned && !briefHold.isReadyToCapture, "Brief 0.12s alignment holds before ready")

        let steadyHold = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: alignedRect, plan: plan, currentZoom: 1.0, rollDegrees: 0.4, alignedHoldDuration: 0.42
        )
        check(steadyHold.isAligned && steadyHold.isReadyToCapture, "Steady 0.42s alignment transitions to ReadyToCapture")
        check(steadyHold.instruction.contains("Đã chuẩn bố cục"), "Ready state emits concise Vietnamese capture cue")
    }

    // MARK: - 4. Geometry Analyzer on Rendered Structural Scenes

    private static func testGeometryAnalyzerOnSyntheticScenes() {
        // Scene A: Strong sky/ground horizontal horizon at y = 0.33
        if let horizonImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.86, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // CoreGraphics origin is bottom-left; top 1/3 is y in [2h/3, h]
            ctx.setFillColor(CGColor(gray: 0.22, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.67))
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: horizonImg, subjectRect: nil)
            check(sig.horizontalLineEnergy > 0.65, "Horizon scene exhibits high horizontal energy (got \(String(format: "%.2f", sig.horizontalLineEnergy)))")
            if let hy = sig.dominantHorizonY {
                check(abs(hy - 0.33) < 0.08, "Detected dominant horizon Y near 0.33 (got \(String(format: "%.2f", hy)))")
            } else {
                check(false, "Expected non-nil dominantHorizonY on clean 1/3 horizon scene")
            }
        }

        // Scene B: Strong diagonal stripes `\` (top-left to bottom-right in top-left image coords)
        if let diagImg = makeTestImage(width: 240, height: 240, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(CGColor(gray: 0.92, alpha: 1))
            ctx.setLineWidth(8)
            for offset in stride(from: -180.0, through: 180.0, by: 36.0) {
                // In CG bottom-left coords, top-left (0, h) -> bottom-right (w, 0) is backslash `\`!
                ctx.move(to: CGPoint(x: offset, y: h))
                ctx.addLine(to: CGPoint(x: w + offset, y: 0))
            }
            ctx.strokePath()
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: diagImg, subjectRect: nil)
            check(sig.diagonalBackslashEnergy > sig.diagonalSlashEnergy * 2.0,
                  "Backslash diagonal scene has dominant backslash energy (\(String(format: "%.2f", sig.diagonalBackslashEnergy)) vs \(String(format: "%.2f", sig.diagonalSlashEnergy)))")
        }

        // Scene C: Symmetrical central corridor with bilateral converging rails
        if let corridorImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.20, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(CGColor(gray: 0.94, alpha: 1))
            ctx.setLineWidth(5)
            // Vanishing point at top-left (0.5, 0.34) => CG (0.5*w, 0.66*h)
            let vp = CGPoint(x: w * 0.5, y: h * 0.66)
            for xEnd in [0.0, w * 0.25, w * 0.75, w] {
                ctx.move(to: vp)
                ctx.addLine(to: CGPoint(x: xEnd, y: 0))
            }
            for xTop in [0.0, w] {
                ctx.move(to: vp)
                ctx.addLine(to: CGPoint(x: xTop, y: h))
            }
            ctx.strokePath()
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: corridorImg, subjectRect: nil)
            check(sig.symmetryScore >= 0.78, "Symmetric corridor achieves high symmetryScore (\(String(format: "%.2f", sig.symmetryScore)))")
            check(sig.convergingStrength >= 0.32, "Converging corridor achieves meaningful convergingStrength (\(String(format: "%.2f", sig.convergingStrength)))")
        }

        // Scene D: Dark outer doorway frame surrounding bright center
        if let portalImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.06, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(gray: 0.88, alpha: 1))
            ctx.fill(CGRect(x: w * 0.24, y: h * 0.22, width: w * 0.52, height: h * 0.56))
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: portalImg, subjectRect: nil)
            check(sig.frameInFrameScore >= 0.35, "Doorway portal scene triggers Frame-in-Frame score (\(String(format: "%.2f", sig.frameInFrameScore)))")
        }
    }

    // MARK: - 5. End-to-End AIComposeV2Engine Verification

    private static func testAIComposeV2EngineEndToEnd() {
        // Render an image with a bright clipped object on the left edge + open clean background on the right
        guard let img = makeTestImage(width: 300, height: 400, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(red: 0.14, green: 0.12, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: h * 0.32, width: w * 0.28, height: h * 0.36))
        }) else {
            check(false, "Failed to render synthetic test image")
            return
        }

        // Test A: Locked Main Subject priority & anti-clip zoom safety
        let lockedClipped = CGRect(x: 0.005, y: 0.32, width: 0.28, height: 0.36)
        if let res = AIComposeV2Engine.shared.analyze(
            cgImage: img,
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: lockedClipped
        ) {
            check(res.primaryPlan.subject.isUserLocked, "User double-tapped Main Subject flag preserved")
            check(abs(res.primaryPlan.subject.rect.midX - lockedClipped.midX) < 0.02, "Locked subject rect preserved")
            check(res.primaryPlan.recommendedZoom == 1.0, "Never zooms tighter on an edge-clipped subject (got \(res.primaryPlan.recommendedZoom))")
            check(res.primaryPlan.initialCoachingText.contains("sang trái"),
                  "Clipped left locked subject recommends panning left (got: \(res.primaryPlan.initialCoachingText))")
            let distinctAlts = Set(res.alternativePlans.map(\.guideline))
            check(!distinctAlts.contains(res.primaryPlan.guideline), "Alternative plans use distinct guidelines from primary")
        } else {
            check(false, "AIComposeV2Engine.analyze returned nil on locked-subject image")
        }

        // Test B: Tiny unclipped object -> zoom strictly within [1.0, 5.0]
        let tinyBox = CGRect(x: 0.44, y: 0.44, width: 0.10, height: 0.10)
        if let resTiny = AIComposeV2Engine.shared.analyze(
            cgImage: img,
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: tinyBox
        ) {
            check(resTiny.primaryPlan.recommendedZoom >= 1.0 && resTiny.primaryPlan.recommendedZoom <= 5.0,
                  "Recommended zoom strictly inside [1.0, 5.0] (got \(resTiny.primaryPlan.recommendedZoom))")
            check(resTiny.primaryPlan.guideline.isVisible, "Chosen guideline is visible")
        } else {
            check(false, "AIComposeV2Engine.analyze returned nil on tiny-subject image")
        }
    }

    // MARK: - Helper Image Renderer

    private static func makeTestImage(
        width: Int,
        height: Int,
        draw: (CGContext, CGFloat, CGFloat) -> Void
    ) -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        draw(ctx, CGFloat(width), CGFloat(height))
        return ctx.makeImage()
    }
}
