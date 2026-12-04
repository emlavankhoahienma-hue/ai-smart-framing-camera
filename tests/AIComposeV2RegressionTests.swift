//
//  AIComposeV2RegressionTests.swift
//  AISmartFramingCamera Native macOS Regression Suite
//
//  Verifies:
//  1. Complete 31-guideline catalog geometry, 4-way orientation transforms, and fuzzy parser
//  2. Double-Tap Main Subject tracker math (Vision coordinate round-trip, zoom compensation, EMA deadband, hit test)
//  2b. C2 Magnetic Reticle Well smoothness, zero seam jump, and outward pan release
//  2c. Multi-Subject Live Detection (Faces + Pets + Objects zero-flicker TTL)
//  3. Align Optical Rangefinder live alignment telemetry, edge-clip recovery cues, zero robotic pan spam, readiness gate
//  4. AIComposeV2GeometryAnalyzer real pixel feature extraction on rendered structural scenes
//  5. AIComposeV2Engine end-to-end decision integrity, Main Subject lock priority, multi-focal 1.0x–5.0x & style configs
//  6. AIComposeV2CloudProtocol prompt builder, Gemini 3.6/3.8 thought filtering, 0..1000 multi-shot crop/zoom/anchor
//     validation, anti-clip safety, robotic note sanitization, and focal-counterpart synthesis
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
        print("=== AI Compose 2 (Local & Cloud), Main Subject & 31-Guideline Regression Suite ===")
        test31GuidelinesGeometry()
        testMainSubjectTrackerMath()
        testMagneticReticleWellSmoothnessAndRelease()
        testLiveMultiSubjectTrackerFacesPetsObjects()
        testFocalOpticsAndEditorialAlignment()
        testGeometryAnalyzerOnSyntheticScenes()
        testAIComposeV2EngineEndToEnd()
        testAIComposeV2CloudProtocolAndValidator()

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

        let centered = CGRect(x: 0.40, y: 0.40, width: 0.20, height: 0.20)
        let zoomed = MainSubjectTrackerMath.scaleRectAroundCenter(centered, zoomRatio: 2.0)
        check(abs(zoomed.width - 0.40) < 1e-5 && abs(zoomed.midX - 0.50) < 1e-5,
              "2.0x zoom compensation doubles box width around screen center")

        let jittered = CGRect(x: 0.4008, y: 0.4009, width: 0.2005, height: 0.2004)
        let afterJitter = MainSubjectTrackerMath.smoothRect(current: centered, target: jittered)
        check(afterJitter == centered, "Micro-jitter within deadband does not move box")

        let moved = CGRect(x: 0.55, y: 0.40, width: 0.20, height: 0.20)
        let afterMove = MainSubjectTrackerMath.smoothRect(current: centered, target: moved)
        check(afterMove.minX > centered.minX + 0.05 && afterMove.minX < moved.minX,
              "Deliberate pan moves box smoothly toward target")

        check(MainSubjectTrackerMath.isPointInsidePaddedRect(CGPoint(x: 0.36, y: 0.50), rect: centered),
              "Tap just outside box edge hits padded deselect zone")
        check(!MainSubjectTrackerMath.isPointInsidePaddedRect(CGPoint(x: 0.85, y: 0.85), rect: centered),
              "Tap far away is outside padded zone (triggers switch)")

        let bigRoom = CGRect(x: 0.05, y: 0.05, width: 0.90, height: 0.90)
        let smallBag = CGRect(x: 0.30, y: 0.40, width: 0.20, height: 0.22)
        let chosen = MainSubjectTrackerMath.bestCandidateContaining(
            tapPoint: CGPoint(x: 0.40, y: 0.50),
            candidates: [(bigRoom, "room"), (smallBag, "handbag")]
        )
        check(chosen?.label == "handbag", "Tightest candidate containing double-tap point wins over huge background box")
    }

    // MARK: - 2b. C2 Magnetic Reticle Well (Zero Discontinuity & Outward Pan Release)

    private static func testMagneticReticleWellSmoothnessAndRelease() {
        var prevR: CGFloat = 0
        var maxSlope: CGFloat = 0
        let step: CGFloat = 0.25
        var r: CGFloat = step
        while r <= 40.0 {
            let mapped = MagneticReticleWell.mappedRadius(rawDistance: r, outwardSpeedPtsPerSec: 0)
            let slope = (mapped - prevR) / step
            check(mapped >= prevR - 1e-6, "Magnetic well is strictly monotonic at r=\(r)")
            if slope > maxSlope { maxSlope = slope }
            prevR = mapped
            r += step
        }
        check(maxSlope <= 1.20, "C2 magnetic well has ultra-gentle peak slope (got \(String(format: "%.3f", Double(maxSlope)))x <= 1.20x)")

        let atSeam = MagneticReticleWell.mappedRadius(rawDistance: MagneticReticleWell.outerWellRadius, outwardSpeedPtsPerSec: 0)
        check(abs(atSeam - MagneticReticleWell.outerWellRadius) < 1e-5, "Exact seam continuity at r=20pt")

        let stuck = MagneticReticleWell.mappedRadius(rawDistance: 10.0, outwardSpeedPtsPerSec: 0)
        let released = MagneticReticleWell.mappedRadius(rawDistance: 10.0, outwardSpeedPtsPerSec: 125.0)
        check(stuck < 9.3, "Gently pulls when steady close to center (10pt -> \(String(format: "%.2f", Double(stuck)))pt)")
        check(abs(released - 10.0) < 1e-4, "Deliberate outward pan releases magnetic pull completely")

        check(MagneticReticleWell.evaluateLocked(rawDistance: 10.0, wasLocked: false, isAligned: false, isSnapped: false, isDocked: false),
              "Locks when entering <= 10.5pt")
        check(!MagneticReticleWell.evaluateLocked(rawDistance: 12.0, wasLocked: false, isAligned: false, isSnapped: false, isDocked: false),
              "Does not lock prematurely at 12pt when approaching")
        check(MagneticReticleWell.evaluateLocked(rawDistance: 12.0, wasLocked: true, isAligned: false, isSnapped: false, isDocked: false),
              "Holds lock cleanly inside 13pt exit hysteresis")
        check(!MagneticReticleWell.evaluateLocked(rawDistance: 9.0, wasLocked: true, isAligned: false, isSnapped: false, isDocked: false, outwardSpeedPtsPerSec: 110.0),
              "Fast deliberate pan-away unlocks immediately")
    }

    // MARK: - 2c. Multi-Subject Live Detection (Faces + Pets + Objects Zero Flicker)

    private static func testLiveMultiSubjectTrackerFacesPetsObjects() {
        let tracker = LiveMultiSubjectTracker(maxVisibleBoxes: 4, ttlSeconds: 0.85)
        let face = LiveSubjectBox(rect: CGRect(x: 0.38, y: 0.20, width: 0.14, height: 0.16), kind: .face, label: "Khuôn mặt", confidence: 0.92, lastSeen: 1.0)
        let human = LiveSubjectBox(rect: CGRect(x: 0.28, y: 0.16, width: 0.34, height: 0.72), kind: .human, label: "Người", confidence: 0.88, lastSeen: 1.0)
        let cat = LiveSubjectBox(rect: CGRect(x: 0.08, y: 0.56, width: 0.18, height: 0.22), kind: .animal, label: "Mèo", confidence: 0.85, lastSeen: 1.0)
        let bag = LiveSubjectBox(rect: CGRect(x: 0.70, y: 0.52, width: 0.20, height: 0.24), kind: .object, label: "Túi", confidence: 0.78, lastSeen: 1.0)

        let t1 = tracker.update(detections: [face, human, cat, bag], includedKinds: [.face, .animal, .human, .object], timestamp: 1.0)
        check(t1.count == 4, "Preserves up to 4 distinct subjects simultaneously (got \(t1.count))")
        check(t1.contains(where: { $0.kind == .face }), "Preserves Face box even inside overlapping Human box")
        check(t1.contains(where: { $0.kind == .animal && $0.label == "Mèo" }), "Preserves Animal box")
        check(t1.contains(where: { $0.kind == .object && $0.label == "Túi" }), "Preserves Object box")

        let t2 = tracker.update(detections: [face, cat], includedKinds: [.face, .animal], timestamp: 1.15)
        check(t2.count == 4, "Fast pass keeps recent YOLO object boxes alive without flickering (got \(t2.count))")

        let t3 = tracker.update(detections: [face], includedKinds: [.face, .animal], timestamp: 2.05)
        check(t3.count == 1 && t3.first?.kind == .face, "Expired boxes cleanly prune after 0.85s TTL")
    }

    // MARK: - 3. Focal-Length Optics & Calm Optical Rangefinder Telemetry

    private static func testFocalOpticsAndEditorialAlignment() {
        check(AIComposeV2FocalOptics.focalLengthMM(for: 1.0) == 24, "1.0x maps to 24mm")
        check(AIComposeV2FocalOptics.focalLengthMM(for: 1.5) == 35, "1.5x maps to 35mm")
        check(AIComposeV2FocalOptics.focalLengthMM(for: 2.0) == 50, "2.0x maps to 50mm")
        check(AIComposeV2FocalOptics.focalLengthMM(for: 3.0) == 77, "3.0x maps to 77mm")
        check(AIComposeV2FocalOptics.focalLengthMM(for: 5.0) == 120, "5.0x maps to 120mm")
        check(AIComposeV2FocalOptics.cleanZoomStop(1.94) == 2.0, "Snaps 1.94x cleanly to 2.0x prime stop")
        check(AIComposeV2FocalOptics.compactFocalChip(2.0) == "50mm · 2x", "Formats crisp focal chip '50mm · 2x'")

        let bag = AIComposeV2Subject(
            rect: CGRect(x: 0.01, y: 0.35, width: 0.26, height: 0.34),
            rawLabel: "handbag",
            displayNameVietnamese: "Túi",
            confidence: 0.92
        )
        let editorialNote = "Gọn nền rối, nổi rõ chủ thể"
        let plan = AIComposeV2Plan(
            guideline: .oneThirdVertical,
            orientation: .normal,
            subject: bag,
            targetAnchor: CGPoint(x: 1.0 / 3.0, y: 0.50),
            idealCropRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            recommendedZoom: 1.0,
            styleTagVietnamese: "1/3 Dọc · 24mm",
            initialCoachingText: editorialNote,
            gaicScore: 0.8, sampScore: 0.8, charmScore: 0.8, geometryScore: 0.8, compositeScore: 0.8
        )

        // Left clipped bag -> calm recovery note, never aligned
        let clipLeft = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.008, y: 0.35, width: 0.26, height: 0.34),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(clipLeft.clippedEdges.contains(.left), "Detects left edge clip")
        check(clipLeft.instruction.contains("Mở rộng trái"), "Left-clipped subject gives calm left recovery note (got: \(clipLeft.instruction))")
        check(!clipLeft.isAligned, "Clipped subject is never marked aligned")

        // Right clipped -> right recovery note
        let clipRight = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.74, y: 0.35, width: 0.255, height: 0.34),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(clipRight.instruction.contains("Mở rộng phải"), "Right-clipped subject gives calm right recovery note")

        // Unclipped off-target -> preserves calm editorial insight (NO robotic "dịch máy sang trái/phải" overwrite!)
        let unaligned = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.52, y: 0.36, width: 0.24, height: 0.28),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(unaligned.instruction == editorialNote, "Preserves calm editorial insight instead of robotic pan text (got: \(unaligned.instruction))")
        check(abs(unaligned.liveSubjectAnchor.x - 0.64) < 1e-4, "Publishes exact live subject anchor for Rangefinder crosshair")

        // Bottom-clipped inanimate object MUST NOT say "cắt chân"
        let clippedDish = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: CGRect(x: 0.32, y: 0.64, width: 0.34, height: 0.35),
            plan: plan, currentZoom: 1.0, rollDegrees: 0, alignedHoldDuration: 0
        )
        check(!clippedDish.instruction.contains("chân"),
              "Bottom-clipped inanimate object uses natural phrasing, never 'chân' (got: \(clippedDish.instruction))")

        // Aligned onto 1/3 vertical line: short hold = not yet ready, >= 0.35s hold = ready!
        let alignedRect = CGRect(x: 0.21, y: 0.36, width: 0.24, height: 0.28)
        let briefHold = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: alignedRect, plan: plan, currentZoom: 1.0, rollDegrees: 0.4, alignedHoldDuration: 0.12
        )
        check(briefHold.isAligned && !briefHold.isReadyToCapture, "Brief 0.12s alignment holds before ready")

        let steadyHold = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: alignedRect, plan: plan, currentZoom: 1.0, rollDegrees: 0.4, alignedHoldDuration: 0.42
        )
        check(steadyHold.isAligned && steadyHold.isReadyToCapture, "Steady 0.42s alignment transitions to ReadyToCapture")
        check(steadyHold.instruction.contains("Đã khớp"), "Ready state emits calm capture cue (got: \(steadyHold.instruction))")

        // Pre-zoom Leica Brightline crop preview alignment parity (2.0x crop centered at [0.25..0.75])
        let cropPlan = AIComposeV2Plan(
            guideline: .oneThirdVertical,
            orientation: .normal,
            subject: bag,
            targetAnchor: CGPoint(x: 1.0 / 3.0, y: 0.50),
            idealCropRect: CGRect(x: 0.25, y: 0.25, width: 0.50, height: 0.50),
            recommendedZoom: 2.0,
            styleTagVietnamese: "Bán thân 50mm",
            initialCoachingText: "Gọn nền rối",
            gaicScore: 0.85, sampScore: 0.85, charmScore: 0.85, geometryScore: 0.85, compositeScore: 0.85
        )
        // Subject center at (0.25 + 0.333*0.50, 0.25 + 0.50*0.50) = (0.4167, 0.50) -> exact 1/3 inside crop preview!
        let preZoomAlignedRect = CGRect(x: 0.3167, y: 0.40, width: 0.20, height: 0.20)
        let preZoomEval = AIComposeV2Engine.evaluateLiveCoaching(
            liveSubjectRect: preZoomAlignedRect, plan: cropPlan, currentZoom: 1.0, rollDegrees: 0.0, alignedHoldDuration: 0.40
        )
        check(preZoomEval.isAligned && preZoomEval.needsZoomAction,
              "Pre-zoom brightline crop preview locks accurately when subject aligns inside idealCropRect")
        check(preZoomEval.instruction.contains("50mm"),
              "Pre-zoom aligned ready cue offers focal-length chip hint (got: \(preZoomEval.instruction))")
    }

    // MARK: - 4. Geometry Analyzer on Rendered Structural Scenes

    private static func testGeometryAnalyzerOnSyntheticScenes() {
        if let horizonImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.86, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(gray: 0.22, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.67))
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: horizonImg, subjectRect: nil)
            check(sig.horizontalLineEnergy > 0.65, "Horizon scene exhibits high horizontal energy")
            if let hy = sig.dominantHorizonY {
                check(abs(hy - 0.33) < 0.08, "Detected dominant horizon Y near 0.33 (got \(String(format: "%.2f", hy)))")
            } else {
                check(false, "Expected non-nil dominantHorizonY on clean 1/3 horizon scene")
            }
        }

        if let diagImg = makeTestImage(width: 240, height: 240, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(CGColor(gray: 0.92, alpha: 1))
            ctx.setLineWidth(8)
            for offset in stride(from: -180.0, through: 180.0, by: 36.0) {
                ctx.move(to: CGPoint(x: offset, y: h))
                ctx.addLine(to: CGPoint(x: w + offset, y: 0))
            }
            ctx.strokePath()
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: diagImg, subjectRect: nil)
            check(sig.diagonalBackslashEnergy > sig.diagonalSlashEnergy * 2.0, "Backslash diagonal scene has dominant backslash energy")
        }

        if let corridorImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.20, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(CGColor(gray: 0.94, alpha: 1))
            ctx.setLineWidth(5)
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
            check(sig.symmetryScore >= 0.78, "Symmetric corridor achieves high symmetryScore")
            check(sig.convergingStrength >= 0.32, "Converging corridor achieves meaningful convergingStrength")
        }

        if let portalImg = makeTestImage(width: 240, height: 320, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.06, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(gray: 0.88, alpha: 1))
            ctx.fill(CGRect(x: w * 0.24, y: h * 0.22, width: w * 0.52, height: h * 0.56))
        }) {
            let sig = AIComposeV2GeometryAnalyzer.analyze(cgImage: portalImg, subjectRect: nil)
            check(sig.frameInFrameScore >= 0.35, "Doorway portal scene triggers Frame-in-Frame score")
        }
    }

    // MARK: - 5. End-to-End Local AIComposeV2Engine Verification (Configs + Multi-Focal)

    private static func testAIComposeV2EngineEndToEnd() {
        guard let img = makeTestImage(width: 300, height: 400, draw: { ctx, w, h in
            ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(red: 0.14, green: 0.12, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: h * 0.32, width: w * 0.28, height: h * 0.36))
        }) else {
            check(false, "Failed to render synthetic test image")
            return
        }

        // Test A: Locked clipped Main Subject priority & anti-clip zoom safety
        let lockedClipped = CGRect(x: 0.005, y: 0.32, width: 0.28, height: 0.36)
        if let res = AIComposeV2Engine.shared.analyze(
            cgImage: img,
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: lockedClipped,
            config: AIComposeV2Config(engineMode: .localOnly, framingStyle: .editorial)
        ) {
            check(res.primaryPlan.subject.isUserLocked, "User double-tapped Main Subject flag preserved")
            check(abs(res.primaryPlan.subject.rect.midX - lockedClipped.midX) < 0.02, "Locked subject rect preserved")
            check(res.primaryPlan.recommendedZoom == 1.0, "Never zooms tighter on an edge-clipped subject")
            check(res.primaryPlan.initialCoachingText.contains("Mở rộng trái"),
                  "Clipped left subject gives calm recovery cue (got: \(res.primaryPlan.initialCoachingText))")
            check(!res.primaryPlan.styleTagVietnamese.isEmpty, "Primary plan carries compact style tag")
        } else {
            check(false, "AIComposeV2Engine.analyze returned nil on locked-subject image")
        }

        // Test B: Distant tiny subject with Portrait-Tele style -> explores telephoto zoom + contrasting focal alternative!
        let tinyBox = CGRect(x: 0.44, y: 0.42, width: 0.12, height: 0.14)
        if let resTiny = AIComposeV2Engine.shared.analyze(
            cgImage: img,
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: tinyBox,
            config: AIComposeV2Config(engineMode: .localOnly, framingStyle: .portraitTele)
        ) {
            let zooms = resTiny.allPlans.map(\.recommendedZoom)
            check(zooms.allSatisfy { $0 >= 1.0 && $0 <= 5.0 }, "All recommended zooms strictly inside [1.0, 5.0]")
            let hasTeleOption = zooms.contains(where: { $0 >= 1.5 })
            check(hasTeleOption, "Tiny unclipped subject under Portrait-Tele produces at least one >= 1.5x telephoto framing (got \(zooms))")
            let minZ = zooms.min() ?? 1.0
            let maxZ = zooms.max() ?? 1.0
            check((maxZ - minZ) >= 0.45, "Multi-shot options include genuinely contrasting focal lengths (min=\(minZ)x max=\(maxZ)x)")
        } else {
            check(false, "AIComposeV2Engine.analyze returned nil on tiny-subject image")
        }
    }

    // MARK: - 6. Dedicated Cloud AI Compose 2 Protocol, Thought-Filtering & 0..1000 Validation

    private static func testAIComposeV2CloudProtocolAndValidator() {
        // A. Prompt builder includes dedicated framingStyle, locked 0..1000 box, and grounding hints
        let grounding = AIComposeV2QuickGrounding(
            primarySubjectRect: CGRect(x: 0.30, y: 0.20, width: 0.25, height: 0.55),
            primaryFocusPoint: CGPoint(x: 0.42, y: 0.32),
            isPortrait: true,
            gazeDirectionX: 0.45,
            labelVietnamese: "Người",
            horizonAngleDegrees: 3.4
        )
        let prompt = AIComposeV2CloudProtocol.buildPrompt(
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: nil,
            preferredGuideline: nil,
            config: AIComposeV2Config(engineMode: .cloudPreferred, framingStyle: .portraitTele),
            grounding: grounding
        )
        check(prompt.contains("Portrait & Telephoto"), "Prompt adapts to dedicated portraitTele style")
        check(prompt.contains("0..1000"), "Prompt enforces native 0..1000 coordinate scale")
        check(prompt.contains("ON-DEVICE VISION HINT") && prompt.contains("facing viewer-right"), "Prompt injects local Vision gaze grounding")
        check(prompt.contains("HORIZON SENSOR HINT"), "Prompt injects horizon tilt hint")

        // B. Gemini 3.6/3.8 `thought: true` part filtering
        let mockGeminiPayload = """
        {
          "candidates": [{
            "content": {
              "parts": [
                {"thought": true, "text": "Let me think about composition..."},
                {"text": "{\\"subject_vi\\":\\"Chân dung\\",\\"is_portrait\\":true,\\"subject_box_1000\\":[180,280,760,580],\\"focus_point_1000\\":[300,420],\\"clipped_edges\\":[],\\"shots\\":[{\\"guideline\\":\\"one_third_vertical\\",\\"orientation\\":\\"normal\\",\\"crop_1000\\":[120,180,620,680],\\"pan_shift_1000\\":[0,0],\\"style_tag_vi\\":\\"Bán thân 50mm\\",\\"note_vi\\":\\"Gọn nền rối, nổi ánh mắt\\"},{\\"guideline\\":\\"golden_spiral\\",\\"orientation\\":\\"flip_h\\",\\"crop_1000\\":[0,0,1000,1000],\\"pan_shift_1000\\":[0,-60],\\"style_tag_vi\\":\\"Toàn cảnh 24mm\\",\\"note_vi\\":\\"Dịch máy sang trái và nâng lên nhẹ\\"}]}"}
              ]
            }
          }]
        }
        """.data(using: .utf8)!
        let extracted = AIComposeV2CloudProtocol.extractGeminiResponseText(from: mockGeminiPayload)
        check(extracted != nil && !(extracted?.contains("Let me think") ?? true), "Filters out Gemini 3.6/3.8 internal thought parts cleanly")

        // C. Multi-shot 0..1000 geometric validation + robotic note sanitization
        if let rawText = extracted,
           let parsed = AIComposeV2CloudProtocol.parseCloudJSON(
               rawText: rawText,
               currentZoom: 1.0,
               maxZoom: 5.0,
               lockedMainSubjectRect: nil,
               grounding: grounding,
               modelID: "gemini-3.6-flash",
               elapsedMs: 1420
           ) {
            check(parsed.isCloudOriginated, "Marks Cloud result cleanly")
            check(parsed.allPlans.count == 2, "Preserves both contrasting Cloud shots (got \(parsed.allPlans.count))")
            let s1 = parsed.primaryPlan
            check(s1.guideline == .oneThirdVertical, "Parses Shot 1 guideline exactly")
            check(s1.recommendedZoom == 2.0, "Derives exact 2.0x (50mm) optical zoom from 500-span crop_1000 (got \(s1.recommendedZoom))")
            check(s1.styleTagVietnamese == "Bán thân 50mm", "Preserves Shot 1 editorial style tag")
            check(s1.initialCoachingText == "Gọn nền rối, nổi ánh mắt", "Preserves Shot 1 natural Vietnamese insight")
            check(abs(s1.idealCropRect.width - s1.idealCropRect.height) < 1e-4, "Enforces uniform aspect ratio on idealCropRect")

            let s2 = parsed.alternativePlans[0]
            check(s2.guideline == .goldenSpiral && s2.orientation == .flipHorizontal, "Parses Shot 2 Golden Spiral + flip_h orientation")
            check(s2.recommendedZoom == 1.0, "Shot 2 contrasts cleanly at 1.0x wide")
            check(!s2.initialCoachingText.lowercased().contains("dịch máy sang"),
                  "Sanitizer strips robotic 'Dịch máy sang trái' from third-party Cloud responses (got: \(s2.initialCoachingText))")
        } else {
            check(false, "Failed to parse valid multi-shot Cloud JSON payload")
        }

        // D. Clipped-edge anti-zoom iron law in Cloud validator + pan_shift_1000 sign
        let clippedCloudJSON = """
        {
          "subject_vi": "Túi",
          "is_portrait": false,
          "subject_box_1000": [320, 5, 680, 260],
          "focus_point_1000": [500, 130],
          "clipped_edges": ["left"],
          "shots": [{
            "guideline": "one_third_vertical",
            "orientation": "normal",
            "crop_1000": [200, 0, 700, 500],
            "pan_shift_1000": [0, -180],
            "style_tag_vi": "Lấy trọn 24mm",
            "note_vi": "Mở rộng trái lấy trọn túi"
          }]
        }
        """
        if let clippedRes = AIComposeV2CloudProtocol.parseCloudJSON(
            rawText: clippedCloudJSON,
            currentZoom: 1.0,
            maxZoom: 5.0,
            lockedMainSubjectRect: nil,
            modelID: "gemini-3.5-flash-lite",
            elapsedMs: 950
        ) {
            check(clippedRes.primaryPlan.recommendedZoom == 1.0,
                  "Cloud validator blocks tighter zoom on clipped-edge subject even if model suggested 2.0x crop")
            check(clippedRes.primaryPlan.targetAnchor.x > 0.25,
                  "pan_shift_1000 dx=-180 (pan left) shifts target anchor rightward into safe frame (got x=\(clippedRes.primaryPlan.targetAnchor.x))")
            check(!clippedRes.alternativePlans.isEmpty,
                  "Automatically synthesizes a contrasting alternative when Cloud only returns 1 shot")
        } else {
            check(false, "Failed to parse clipped-edge Cloud JSON")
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
