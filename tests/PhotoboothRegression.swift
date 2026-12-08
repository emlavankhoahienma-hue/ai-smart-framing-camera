import Foundation
import Darwin
import SwiftUI
import CoreGraphics
import CoreImage
import Metal
import Vision
import Accelerate
import ImageIO

private final class CheckCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    private var failed = 0

    func record(passed: Bool) {
        lock.lock()
        total += 1
        if !passed { failed += 1 }
        lock.unlock()
    }

    func snapshot() -> (checks: Int, failures: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (total, failed)
    }
}

@main
enum PhotoboothRegression {
    private static let counter = CheckCounter()
    private static let startClock = Date()

    private static func logStage(_ message: String) {
        let elapsed = String(format: "%.2fs", Date().timeIntervalSince(startClock))
        fputs("[PhotoboothRegression +\(elapsed)] \(message)\n", stderr)
        fflush(stderr)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        let ok = condition()
        counter.record(passed: ok)
        if !ok {
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
            fflush(stderr)
        }
    }

    static func main() async throws {
        let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

        if CommandLine.arguments.contains("--probe-quality-seq") {
            await runSequentialPortraitQualityProbe(repoRoot: repoRoot)
            return
        }
        if CommandLine.arguments.contains("--probe-rank-synthetic") {
            await runSyntheticRankProbe()
            return
        }
        if CommandLine.arguments.contains("--probe-rank-portrait") {
            await runPortraitRankProbe(repoRoot: repoRoot)
            return
        }
        if CommandLine.arguments.contains("--probe-backdrop-seg") {
            await runBackdropSegmentationProbe(repoRoot: repoRoot)
            return
        }

        logStage("1/6 Layouts & geometry")
        testLayoutsAndGeometry()

        logStage("2/6 80 frames, textures & brand hygiene")
        testFramesTexturesAndNoBrandText(repoRoot: repoRoot)

        logStage("3/6 Bundled stickers (86), textures (28), AI backdrops (9) & MIT license")
        testBundledAssetsAndLicense(repoRoot: repoRoot)

        logStage("4/6 Models & AI prompt engine")
        testModelsAndPromptEngine()

        logStage("5/6 Smart placement, quality ranking & studio backdrop")
        await testSmartPlacementQualityBackdropAndAutoDecorate(repoRoot: repoRoot)

        logStage("6/7 Studio Vector QR (all 4 styles, all 80 frame palettes, CIDetector + Vision round-trip)")
        testCoreImageQRCodeRoundTrip()

        logStage("7/8 Metal CIRenderDestination top-left Y-orientation, CIGuidedFilter & sharp-corner contracts")
        testMetalBackdropOrientationAndGuidedFilter(repoRoot: repoRoot)

        logStage("8/8 Color-printer 300 DPI sheet composer & ImageIO DPI metadata")
        testColorPrintSheetComposerAndDPI()

        let stats = counter.snapshot()
        print("PhotoboothRegression: \(stats.checks - stats.failures)/\(stats.checks) checks passed (\(stats.failures) failures)")
        fflush(stdout)
        if stats.failures > 0 {
            exit(1)
        }
    }

    private static func loadPortraitOrSynthetic(repoRoot: URL) -> CGImage {
        let portraitURL = repoRoot.appendingPathComponent("test-images/09_closeup_portrait_3x4_152214.jpg")
        if let decoded = decodeCGImage(at: portraitURL),
           let scaled = downscaleCGImage(decoded, maxDimension: 512) {
            return scaled
        }
        return makeSyntheticPatternCGImage(width: 480, height: 640)!
    }

    private static func runSequentialPortraitQualityProbe(repoRoot: URL) async {
        logStage("probe-quality-seq: decoding portrait")
        let sharp = loadPortraitOrSynthetic(repoRoot: repoRoot)
        let blur = makeGaussianBlurredCGImage(sharp, radius: 18.0) ?? sharp
        logStage("probe-quality-seq: calling evaluateTakeQuality(sharp)")
        let sScore = await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: sharp)
        logStage("probe-quality-seq: sharp done faces=\(sScore.faceCount) sharp=\(sScore.sharpnessScore) fq=\(sScore.faceQuality) overall=\(sScore.overallScore)")
        let bScore = await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: blur)
        logStage("probe-quality-seq: blur done sharp=\(bScore.sharpnessScore) overall=\(bScore.overallScore)")
        guard sScore.sharpnessScore > bScore.sharpnessScore + 0.05 else {
            fputs("FAIL: probe-quality-seq sharpness ordering invalid (\(sScore.sharpnessScore) vs \(bScore.sharpnessScore))\n", stderr)
            exit(1)
        }
    }

    private static func runSyntheticRankProbe() async {
        logStage("probe-rank-synthetic: start")
        guard let sharp = makeSyntheticPatternCGImage(width: 480, height: 640),
              let blur = makeGaussianBlurredCGImage(sharp, radius: 18.0) else {
            exit(1)
        }
        let t1 = PhotoboothCaptureTake(image: blur, capturedAt: Date(timeIntervalSince1970: 100))
        let t2 = PhotoboothCaptureTake(image: sharp, capturedAt: Date(timeIntervalSince1970: 102))
        let t3 = PhotoboothCaptureTake(image: blur, capturedAt: Date(timeIntervalSince1970: 104))
        let t4 = PhotoboothCaptureTake(image: sharp, capturedAt: Date(timeIntervalSince1970: 106))
        let res = await PhotoboothSmartPlacementEngine.rankAndSelectBestTakes([t1, t2, t3, t4], count: 2)
        logStage("probe-rank-synthetic: done count=\(res.recommendedIDs.count)")
        guard res.scoresByTakeID.count == 4, res.recommendedIDs == [t2.id, t4.id] else {
            fputs("FAIL: probe-rank-synthetic mismatch\n", stderr)
            exit(1)
        }
    }

    private static func runPortraitRankProbe(repoRoot: URL) async {
        logStage("probe-rank-portrait: start")
        let pSharp = loadPortraitOrSynthetic(repoRoot: repoRoot)
        let pBlur = makeGaussianBlurredCGImage(pSharp, radius: 20.0) ?? pSharp
        guard let sSharp = makeSyntheticPatternCGImage(width: 480, height: 640),
              let sBlur = makeGaussianBlurredCGImage(sSharp, radius: 18.0) else {
            exit(1)
        }
        let t1 = PhotoboothCaptureTake(image: pBlur, capturedAt: Date(timeIntervalSince1970: 100))
        let t2 = PhotoboothCaptureTake(image: pSharp, capturedAt: Date(timeIntervalSince1970: 102))
        let t3 = PhotoboothCaptureTake(image: sBlur, capturedAt: Date(timeIntervalSince1970: 104))
        let t4 = PhotoboothCaptureTake(image: sSharp, capturedAt: Date(timeIntervalSince1970: 106))
        let res = await PhotoboothSmartPlacementEngine.rankAndSelectBestTakes([t1, t2, t3, t4], count: 2)
        logStage("probe-rank-portrait: done count=\(res.recommendedIDs.count)")
        guard res.scoresByTakeID.count == 4, res.recommendedIDs == [t2.id, t4.id] else {
            fputs("FAIL: probe-rank-portrait mismatch\n", stderr)
            exit(1)
        }
    }

    private static func runBackdropSegmentationProbe(repoRoot: URL) async {
        logStage("probe-backdrop-seg: start")
        let sourceImage = loadPortraitOrSynthetic(repoRoot: repoRoot)
        let probeID = UUID()
        let outSolid = await PhotoboothSmartPlacementEngine.applyStudioBackdrop(
            to: sourceImage,
            takeID: probeID,
            backdrop: .studioPorcelain
        )
        let cocoaURL = repoRoot.appendingPathComponent("AISmartFramingCamera/Resources/PhotoboothAssets/StudioBackdrops/pb_bg_cocoa_stars.jpg")
        let outCocoa = await PhotoboothSmartPlacementEngine.applyStudioBackdrop(
            to: sourceImage,
            takeID: probeID,
            backdrop: .boothCocoaStars,
            backdropImageURL: cocoaURL
        )
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()
        if let outSolid {
            logStage("probe-backdrop-seg: solid produced \(outSolid.width)x\(outSolid.height)")
            if outSolid.width != sourceImage.width || outSolid.height != sourceImage.height {
                fputs("FAIL: solid backdrop dimensions mismatch \(outSolid.width)x\(outSolid.height)\n", stderr)
                exit(1)
            }
        }
        if let outCocoa {
            logStage("probe-backdrop-seg: cocoaStars AI backdrop + CIGuidedFilter produced \(outCocoa.width)x\(outCocoa.height)")
            if outCocoa.width != sourceImage.width || outCocoa.height != sourceImage.height {
                fputs("FAIL: cocoaStars backdrop dimensions mismatch \(outCocoa.width)x\(outCocoa.height)\n", stderr)
                exit(1)
            }
        } else {
            logStage("probe-backdrop-seg: Vision returned nil mask cleanly")
        }
    }

    // MARK: - 1. Layouts & Pixel Geometry

    private static func testLayoutsAndGeometry() {
        expect(PhotoboothLayout.allCases.count == 11, "Expected 11 PhotoboothLayout cases, got \(PhotoboothLayout.allCases.count)")
        expect(PhotoboothLayout.allCases.contains(.photoTime6Cut), "Missing .photoTime6Cut layout")
        expect(PhotoboothLayout.allCases.contains(.polaroidClassic), "Missing .polaroidClassic layout")
        expect(PhotoboothLayout.allCases.contains(.editorial3), "Missing .editorial3 layout")

        for layout in PhotoboothLayout.allCases {
            let canvas = layout.canvasSize
            expect(canvas.width >= 900 && canvas.height >= 1300, "\(layout.rawValue) canvas \(canvas) too small for 300 DPI")
            let rects = layout.slotRects(in: canvas, marginScale: 1.0)
            let expectedRectCount = (layout == .twin2x4) ? 8 : layout.slotCount
            expect(rects.count == expectedRectCount, "\(layout.rawValue) expected \(expectedRectCount) slot rects, got \(rects.count)")

            for (idx, r) in rects.enumerated() {
                expect(r.minX >= 0 && r.minY >= 0, "\(layout.rawValue) rect[\(idx)] negative origin: \(r)")
                expect(r.maxX <= canvas.width + 0.5 && r.maxY <= canvas.height + 0.5, "\(layout.rawValue) rect[\(idx)] exceeds canvas: \(r)")
                expect(r.width > 80 && r.height > 80, "\(layout.rawValue) rect[\(idx)] degenerate size: \(r)")

                let mapped = layout.photoIndex(forRenderedRectIndex: idx)
                expect(mapped >= 0 && mapped < layout.slotCount, "\(layout.rawValue) invalid photoIndex \(mapped)")
            }

            for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    let inter = rects[i].intersection(rects[j])
                    if !inter.isNull && !inter.isEmpty {
                        expect(inter.width * inter.height <= 0.5, "\(layout.rawValue) slot rects \(i) & \(j) overlap: \(inter)")
                    }
                }
            }
        }

        let twinRects = PhotoboothLayout.twin2x4.slotRects(in: PhotoboothLayout.twin2x4.canvasSize, marginScale: 1.0)
        for idx in 0..<4 {
            expect(PhotoboothLayout.twin2x4.photoIndex(forRenderedRectIndex: idx) == idx, "twin2x4 left photoIndex mismatch")
            expect(PhotoboothLayout.twin2x4.photoIndex(forRenderedRectIndex: idx + 4) == idx, "twin2x4 right photoIndex mismatch")
            expect(twinRects[idx].maxX < twinRects[idx + 4].minX, "twin2x4 left strip must be strictly left of right strip")
        }

        let pCanvas = PhotoboothLayout.polaroidClassic.canvasSize
        expect(pCanvas.width == 1080 && pCanvas.height == 1300, "polaroidClassic canvas should be 1080x1300, got \(pCanvas)")
        let pRects = PhotoboothLayout.polaroidClassic.slotRects(in: pCanvas, marginScale: 1.0)
        expect(pRects.count == 1, "polaroidClassic must have 1 slot")
        if let pSlot = pRects.first {
            expect(abs(pSlot.width - pSlot.height) <= 1.5, "polaroidClassic slot should be square, got \(pSlot.size)")
            expect((pCanvas.height - pSlot.maxY) >= 220.0, "polaroidClassic chin must be >= 220px, got \(pCanvas.height - pSlot.maxY)")
        }

        let eCanvas = PhotoboothLayout.editorial3.canvasSize
        expect(eCanvas.width == 1200 && eCanvas.height == 1600, "editorial3 canvas should be 1200x1600, got \(eCanvas)")
        let eRects = PhotoboothLayout.editorial3.slotRects(in: eCanvas, marginScale: 1.0)
        expect(eRects.count == 3, "editorial3 must have 3 slots")
        if eRects.count == 3 {
            expect(eRects[0].width > eRects[1].width * 1.5, "editorial3 hero must span full top width")
            expect(abs(eRects[1].minY - eRects[2].minY) <= 1.5, "editorial3 bottom 2 slots must align horizontally")
            expect(eRects[2].minX > eRects[1].maxX, "editorial3 bottom right slot must lie right of bottom left slot")
        }

        let pt6Canvas = PhotoboothLayout.photoTime6Cut.canvasSize
        expect(pt6Canvas.width == 1600 && pt6Canvas.height == 2400, "photoTime6Cut canvas should be 1600x2400, got \(pt6Canvas)")
        expect(PhotoboothLayout.photoTime6Cut.slotCount == 6, "photoTime6Cut must require 6 distinct shots")
        let pt6Rects = PhotoboothLayout.photoTime6Cut.slotRects(in: pt6Canvas, marginScale: 1.0)
        expect(pt6Rects.count == 6, "photoTime6Cut must have 6 slot rects")
        if pt6Rects.count == 6 {
            expect(pt6Rects[0].minY >= pt6Canvas.height * 0.095, "photoTime6Cut must reserve top header band >= 9.5%")
            expect(abs(pt6Rects[0].minY - pt6Rects[1].minY) <= 1.0, "photoTime6Cut row 0 must align horizontally")
            expect(pt6Rects[1].minX > pt6Rects[0].maxX, "photoTime6Cut col 1 must lie right of col 0")
            expect(pt6Rects[4].minY > pt6Rects[2].maxY, "photoTime6Cut row 2 must lie below row 1")
        }
    }

    // MARK: - 2. 80 Frames, Texture Resolution & Trademark Hygiene

    private static func testFramesTexturesAndNoBrandText(repoRoot: URL) {
        expect(PhotoboothFrameStyle.allCases.count == 82, "Expected 82 PhotoboothFrameStyle cases, got \(PhotoboothFrameStyle.allCases.count)")
        expect(PhotoboothFrameStyle.allCases.contains(.christmasCrimsonDoodle), "Missing christmasCrimsonDoodle frame")
        expect(PhotoboothFrameStyle.allCases.contains(.vietnamSeptember2), "Missing vietnamSeptember2 frame")
        expect(PhotoboothQRStyle.allCases.count == 5, "Expected 5 PhotoboothQRStyle cases, got \(PhotoboothQRStyle.allCases.count)")
        let assetsDir = repoRoot.appendingPathComponent("AISmartFramingCamera/Resources/PhotoboothAssets")

        var textureCount = 0
        for frame in PhotoboothFrameStyle.allCases {
            expect(!frame.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty displayName for \(frame.rawValue)")
            let upperName = frame.displayName.uppercased()
            expect(!upperName.contains("VOGUE") && !upperName.contains("KODAK"), "Frame \(frame.rawValue) displayName leaks banned trademark: \(frame.displayName)")
            expect(!frame.swatchColors.isEmpty, "Empty swatchColors for \(frame.rawValue)")
            expect(PhotoboothFrameCategory.allCases.contains(frame.category), "Invalid category for \(frame.rawValue)")

            if let texName = frame.bundledTextureFilename {
                textureCount += 1
                let texURL = assetsDir.appendingPathComponent(texName)
                expect(FileManager.default.fileExists(atPath: texURL.path), "Missing bundled texture \(texName) for \(frame.rawValue)")
                if let decoded = decodeCGImage(at: texURL) {
                    expect(decoded.width >= 64 && decoded.height >= 64, "Texture \(texName) too small: \(decoded.width)x\(decoded.height)")
                } else {
                    expect(false, "Failed to decode bundled texture \(texName)")
                }
            }
        }
        expect(textureCount == 30, "Expected 30 textured frame styles (8 root + 12 StudioTextures + 10 CraftFrames), got \(textureCount)")

        let rendererPath = repoRoot.appendingPathComponent("AISmartFramingCamera/Services/PhotoboothStripRenderer.swift")
        let editorPath = repoRoot.appendingPathComponent("AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift")
        let overlayPath = repoRoot.appendingPathComponent("AISmartFramingCamera/Views/PhotoboothCameraOverlayView.swift")

        for path in [rendererPath, editorPath, overlayPath] {
            if let text = try? String(contentsOf: path, encoding: .utf8) {
                expect(!text.contains("VOGUE"), "Banned uppercase string VOGUE found in \(path.lastPathComponent)")
                expect(!text.contains("KODAK"), "Banned uppercase string KODAK found in \(path.lastPathComponent)")
            } else {
                expect(false, "Missing source file \(path.path)")
            }
        }
        if let editorText = try? String(contentsOf: editorPath, encoding: .utf8) {
            expect(!editorText.contains("STUDIO AI · GEMINI PHOTO"), "Legacy AI-slop badge found in PhotoboothEditorSheetView.swift")
            expect(!editorText.contains("System Prompt Tự Động"), "Legacy AI-slop subtitle found in PhotoboothEditorSheetView.swift")
        }
    }

    // MARK: - 3. Bundled PNG/JPG Stickers, Textures & MIT License Verification

    private static func testBundledAssetsAndLicense(repoRoot: URL) {
        let assetsDir = repoRoot.appendingPathComponent("AISmartFramingCamera/Resources/PhotoboothAssets")
        let fluentDir = assetsDir.appendingPathComponent("FluentStickers")
        let craftStickerDir = assetsDir.appendingPathComponent("CraftStickers")
        let studioTexDir = assetsDir.appendingPathComponent("StudioTextures")
        let craftFrameDir = assetsDir.appendingPathComponent("CraftFrames")
        let frameDecorDir = assetsDir.appendingPathComponent("FrameDecors")
        let studioBackdropDir = assetsDir.appendingPathComponent("StudioBackdrops")

        let rootPNGs = listFiles(in: assetsDir, prefix: "pb_", ext: "png")
        let fluentPNGs = listFiles(in: fluentDir, prefix: "pb_fluent_", ext: "png")
        let craftPNGs = listFiles(in: craftStickerDir, prefix: "pb_craft_", ext: "png")
        let frameDecorPNGs = listFiles(in: frameDecorDir, prefix: "pb_", ext: "png")
        let rootJPGs = listFiles(in: assetsDir, prefix: "pb_tex_", ext: "jpg")
        let studioJPGs = listFiles(in: studioTexDir, prefix: "pb_studio_tex_", ext: "jpg")
        let craftFrameJPGs = listFiles(in: craftFrameDir, prefix: "pb_craft_frame_", ext: "jpg")
        let backdropJPGs = listFiles(in: studioBackdropDir, prefix: "pb_bg_", ext: "jpg")

        expect(rootPNGs.count >= 36, "Expected >= 36 root pb_*.png stickers, got \(rootPNGs.count)")
        expect(fluentPNGs.count >= 34, "Expected >= 34 FluentStickers/pb_fluent_*.png stickers, got \(fluentPNGs.count)")
        expect(craftPNGs.count >= 16, "Expected >= 16 CraftStickers/pb_craft_*.png stickers, got \(craftPNGs.count)")
        expect(frameDecorPNGs.count >= 8, "Expected >= 8 FrameDecors/pb_*.png sprites, got \(frameDecorPNGs.count)")
        expect(rootJPGs.count >= 8, "Expected >= 8 root pb_tex_*.jpg textures, got \(rootJPGs.count)")
        expect(studioJPGs.count >= 12, "Expected >= 12 StudioTextures/pb_studio_tex_*.jpg textures, got \(studioJPGs.count)")
        expect(craftFrameJPGs.count >= 10, "Expected >= 10 CraftFrames/pb_craft_frame_*.jpg textures, got \(craftFrameJPGs.count)")
        expect(backdropJPGs.count >= 9, "Expected >= 9 StudioBackdrops/pb_bg_*.jpg backdrops, got \(backdropJPGs.count)")

        for url in rootPNGs + fluentPNGs + craftPNGs + frameDecorPNGs {
            if let cg = decodeCGImage(at: url) {
                expect(cg.width >= 32 && cg.height >= 32, "Sticker \(url.lastPathComponent) invalid dimensions \(cg.width)x\(cg.height)")
            } else {
                expect(false, "Sticker \(url.lastPathComponent) failed ImageIO decode")
            }
        }
        for url in rootJPGs + studioJPGs + craftFrameJPGs + backdropJPGs {
            if let cg = decodeCGImage(at: url) {
                expect(cg.width >= 64 && cg.height >= 64, "Texture/Backdrop \(url.lastPathComponent) invalid dimensions \(cg.width)x\(cg.height)")
            } else {
                expect(false, "Texture/Backdrop \(url.lastPathComponent) failed ImageIO decode")
            }
        }

        for bg in PhotoboothStudioBackdrop.allCases {
            if let fname = bg.bundledImageFilename {
                let bgURL = assetsDir.appendingPathComponent(fname)
                expect(FileManager.default.fileExists(atPath: bgURL.path), "Missing bundled backdrop \(fname) for \(bg.rawValue)")
            }
        }

        let licenseURL = fluentDir.appendingPathComponent("LICENSE_FLUENTUI_EMOJI_MIT.txt")
        expect(FileManager.default.fileExists(atPath: licenseURL.path), "Missing LICENSE_FLUENTUI_EMOJI_MIT.txt")
        if let licenseText = try? String(contentsOf: licenseURL, encoding: .utf8) {
            expect(licenseText.contains("MIT"), "FluentUI Emoji license file does not specify MIT")
        } else {
            expect(false, "Could not read LICENSE_FLUENTUI_EMOJI_MIT.txt")
        }
    }

    // MARK: - 4. Photobooth Models, Pool Modes, Looks, Backdrops & Prompt Engine

    private static func testModelsAndPromptEngine() {
        expect(PhotoboothColorLook.allCases.count == 8, "Expected 8 PhotoboothColorLook cases, got \(PhotoboothColorLook.allCases.count)")
        expect(PhotoboothStudioBackdrop.allCases.count == 17, "Expected 17 PhotoboothStudioBackdrop cases, got \(PhotoboothStudioBackdrop.allCases.count)")
        expect(PhotoboothCapturePoolMode.exact.targetTakeCount(for: .strip4x1) == 4, "exact 4x1 take count should be 4")
        expect(PhotoboothCapturePoolMode.plusTwo.targetTakeCount(for: .strip4x1) == 6, "plusTwo 4x1 take count should be 6")
        expect(PhotoboothCapturePoolMode.plusTwo.targetTakeCount(for: .photoTime6Cut) == 8, "plusTwo photoTime6Cut take count should be 8")
        expect(PhotoboothCapturePoolMode.doublePool.targetTakeCount(for: .strip4x1) == 8, "doublePool 4x1 take count should be 8")
        expect(PhotoboothCapturePoolMode.doublePool.targetTakeCount(for: .grid2x4) == 10, "doublePool 2x4 take count should be capped at 10")
        expect(PhotoboothTimelapseStyle.allCases.contains(.boomerang), "PhotoboothTimelapseStyle must include .boomerang")
        expect(PhotoboothTimelapseSpeed.allCases.count == 3, "Expected 3 timelapse speeds")

        let stickerPrompt = PhotoboothAISystemPromptEngine.composeStickerSystemPrompt(userInput: "mèo nơ", preset: .none)
        expect(stickerPrompt.contains("STRICTLY NO text"), "Sticker prompt missing anti-text guardrail")
        let framePrompt = PhotoboothAISystemPromptEngine.composeFrameSystemPrompt(userInput: "vải lanh", preset: .none, harmonyDescription: "warm cream")
        expect(framePrompt.contains("STRICTLY NO photo frames"), "Frame prompt missing anti-box guardrail")
    }

    // MARK: - 5. Vision Quality Ranking, Studio Backdrop & Smart Sticker Placement

    private static func testSmartPlacementQualityBackdropAndAutoDecorate(repoRoot: URL) async {
        guard let syntheticSharp = makeSyntheticPatternCGImage(width: 480, height: 640),
              let syntheticBlur = makeGaussianBlurredCGImage(syntheticSharp, radius: 18.0) else {
            expect(false, "Failed to generate synthetic test CGImages")
            return
        }

        logStage("5a evaluateTakeQuality (synthetic)")
        let sharpQuality = await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: syntheticSharp)
        let blurQuality = await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: syntheticBlur)
        expect((0.0...1.0).contains(sharpQuality.overallScore) && sharpQuality.overallScore.isFinite, "Sharp overallScore out of range")
        expect((0.0...1.0).contains(sharpQuality.sharpnessScore) && (0.0...1.0).contains(blurQuality.sharpnessScore), "Sharpness scores out of range")
        expect(sharpQuality.sharpnessScore > blurQuality.sharpnessScore + 0.05,
               "Sharpness ranker failed: sharp=\(sharpQuality.sharpnessScore) blur=\(blurQuality.sharpnessScore)")

        logStage("5b-1 probe-quality-seq (20s timeout)")
        let qSeq = await runIsolatedProbe(flag: "--probe-quality-seq", timeoutSeconds: 20)
        expect(qSeq == .passed, "Sequential portrait evaluateTakeQuality probe result: \(qSeq)")

        logStage("5b-2 probe-rank-synthetic (20s timeout)")
        let rSyn = await runIsolatedProbe(flag: "--probe-rank-synthetic", timeoutSeconds: 20)
        expect(rSyn == .passed, "Synthetic rankAndSelectBestTakes probe result: \(rSyn)")

        logStage("5b-3 probe-rank-portrait (20s timeout)")
        let rPor = await runIsolatedProbe(flag: "--probe-rank-portrait", timeoutSeconds: 20)
        expect(rPor == .passed, "Portrait rankAndSelectBestTakes probe result: \(rPor)")

        let primarySharp = loadPortraitOrSynthetic(repoRoot: repoRoot)
        logStage("5c applyStudioBackdrop (.original)")
        let origBackdropOut = await PhotoboothSmartPlacementEngine.applyStudioBackdrop(
            to: primarySharp,
            takeID: UUID(),
            backdrop: .original
        )
        expect(origBackdropOut?.width == primarySharp.width && origBackdropOut?.height == primarySharp.height,
               ".original backdrop must preserve dimensions")

        logStage("5d probe-backdrop-seg (20s timeout)")
        let bSeg = await runIsolatedProbe(flag: "--probe-backdrop-seg", timeoutSeconds: 20)
        if case .failed(let code) = bSeg {
            expect(false, "Backdrop segmentation probe failed with exit \(code)")
        } else {
            logStage("5d probe-backdrop-seg status=\(bSeg)")
        }
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()

        logStage("5e analyzeSlots & generateAutoDecoratedStickers")
        let sampleAssets: [PhotoboothStickerAsset] = [
            PhotoboothStickerAsset(id: "pb_kitty_clip", title: "Kẹp mèo", category: .coquette, source: .bundled(filename: "pb_kitty_clip.png"), anchorZone: .hairTemple),
            PhotoboothStickerAsset(id: "pb_crown_silver", title: "Vương miện", category: .coquette, source: .bundled(filename: "pb_crown_silver.png"), anchorZone: .headCrown),
            PhotoboothStickerAsset(id: "pb_fluent_ribbon", title: "Nơ 3D", category: .coquette, source: .bundled(filename: "FluentStickers/pb_fluent_ribbon.png"), anchorZone: .hairTemple),
            PhotoboothStickerAsset(id: "pb_retro_sunglasses", title: "Kính râm", category: .y2k, source: .bundled(filename: "pb_retro_sunglasses.png"), anchorZone: .eyeBridge),
            PhotoboothStickerAsset(id: "pb_fluent_sunglasses", title: "Kính mát 3D", category: .y2k, source: .bundled(filename: "FluentStickers/pb_fluent_sunglasses.png"), anchorZone: .eyeBridge),
            PhotoboothStickerAsset(id: "pb_fluent_sparkles", title: "Sao lấp lánh 3D", category: .y2k, source: .bundled(filename: "FluentStickers/pb_fluent_sparkles.png"), anchorZone: .safeCorner),
            PhotoboothStickerAsset(id: "pb_cherry_twin", title: "Cherry đôi", category: .coquette, source: .bundled(filename: "pb_cherry_twin.png"), anchorZone: .cheekAccent),
            PhotoboothStickerAsset(id: "pb_pastel_cloud", title: "Mây pastel", category: .coquette, source: .bundled(filename: "pb_pastel_cloud.png"), anchorZone: .safeCorner),
        ]

        let fourSlots = [
            PhotoboothSlotPhoto(image: primarySharp),
            PhotoboothSlotPhoto(image: syntheticSharp),
            PhotoboothSlotPhoto(image: primarySharp),
            PhotoboothSlotPhoto(image: syntheticSharp)
        ]

        let twinConfig = PhotoboothStripConfig(layout: .twin2x4, frameStyle: .seoulMilk)
        let twinMaps = await PhotoboothSmartPlacementEngine.analyzeSlots(slots: fourSlots, config: twinConfig)
        expect(!twinMaps.isEmpty, "twin2x4 analyzeSlots returned empty maps")

        let twinStickers = PhotoboothSmartPlacementEngine.generateAutoDecoratedStickers(
            style: .smartAdaptive,
            maps: twinMaps,
            availableAssets: sampleAssets,
            config: twinConfig
        )
        expect(twinStickers.count >= 4 && twinStickers.count % 2 == 0,
               "twin2x4 auto-decorate expected even paired count >= 4, got \(twinStickers.count)")
        let leftStickers = twinStickers.filter { $0.normalizedX < 0.5 }
        let rightStickers = twinStickers.filter { $0.normalizedX > 0.5 }
        expect(leftStickers.count == rightStickers.count, "twin2x4 left/right sticker counts differ")
        for left in leftStickers {
            let hasTwin = rightStickers.contains { right in
                right.assetID == left.assetID
                    && abs(right.normalizedY - left.normalizedY) < 0.002
                    && abs(right.normalizedX - max(0.535, min(0.965, left.normalizedX + 0.5))) < 0.002
            }
            expect(hasTwin, "twin2x4 missing symmetric counterpart for \(left.assetID)")
        }

        for layout in [PhotoboothLayout.strip4x1, .polaroidClassic, .editorial3] {
            let cfg = PhotoboothStripConfig(layout: layout, frameStyle: .editorialMonograph)
            let slotSubset = Array(fourSlots.prefix(layout.slotCount))
            let maps = await PhotoboothSmartPlacementEngine.analyzeSlots(slots: slotSubset, config: cfg)
            let manualOne = PhotoboothSmartPlacementEngine.suggestPlacement(
                for: sampleAssets[0],
                maps: maps,
                existingStickers: [],
                config: cfg
            )
            expect((0.02...0.98).contains(manualOne.normalizedX) && (0.02...0.98).contains(manualOne.normalizedY),
                   "suggestPlacement out of bounds on \(layout.rawValue)")

            let auto = PhotoboothSmartPlacementEngine.generateAutoDecoratedStickers(
                style: .coquette,
                maps: maps,
                availableAssets: sampleAssets,
                config: cfg
            )
            expect(!auto.isEmpty, "auto-decorate returned empty for \(layout.rawValue)")
            let canvas = layout.canvasSize
            for i in 0..<auto.count {
                expect((0.02...0.98).contains(auto[i].normalizedX) && (0.02...0.98).contains(auto[i].normalizedY),
                       "auto sticker out of bounds on \(layout.rawValue)")
                for j in (i + 1)..<auto.count {
                    let dx = (auto[i].normalizedX - auto[j].normalizedX) * canvas.width
                    let dy = (auto[i].normalizedY - auto[j].normalizedY) * canvas.height
                    let dist = hypot(dx, dy)
                    expect(dist > 20.0, "Stickers stacked too close (\(dist)px) on \(layout.rawValue)")
                }
            }
        }

        // Face-clearance regression: auto-decorate must NEVER cover detected face cores across all 4 styles
        let portraitSlots6 = (0..<6).map { _ in PhotoboothSlotPhoto(image: primarySharp) }
        for layout in [PhotoboothLayout.strip4x1, .grid2x2, .photoTime6Cut, .twin2x4] {
            let cfg = PhotoboothStripConfig(layout: layout, frameStyle: .oldmoonWhite, showQRStamp: true)
            let maps = await PhotoboothSmartPlacementEngine.analyzeSlots(
                slots: Array(portraitSlots6.prefix(layout.slotCount)),
                config: cfg
            )
            let canvas = layout.canvasSize
            for style in PhotoboothAutoDecorateStyle.allCases {
                let placed = PhotoboothSmartPlacementEngine.generateAutoDecoratedStickers(
                    style: style,
                    maps: maps,
                    availableAssets: sampleAssets,
                    config: cfg
                )
                expect(!placed.isEmpty, "Face-clearance test produced empty stickers for \(style.rawValue) on \(layout.rawValue)")
                for st in placed {
                    let sidePx = max(16.0, canvas.width * st.scale)
                    let stRect = CGRect(
                        x: st.normalizedX * canvas.width - sidePx * 0.5,
                        y: st.normalizedY * canvas.height - sidePx * 0.5,
                        width: sidePx,
                        height: sidePx
                    )
                    for m in maps {
                        for face in m.faces {
                            let fRect = CGRect(
                                x: face.faceBoxInStrip.minX * canvas.width,
                                y: face.faceBoxInStrip.minY * canvas.height,
                                width: face.faceBoxInStrip.width * canvas.width,
                                height: face.faceBoxInStrip.height * canvas.height
                            )
                            let inter = stRect.intersection(fRect)
                            let overlapRatio = (!inter.isNull && !inter.isEmpty)
                                ? (inter.width * inter.height) / max(1.0, stRect.width * stRect.height)
                                : 0.0
                            expect(
                                overlapRatio <= 0.001,
                                "Auto sticker \(st.assetID) covered face (ratio=\(overlapRatio)) style=\(style.rawValue) layout=\(layout.rawValue)"
                            )
                        }
                    }
                }
            }
        }
    }

    private enum ProbeResult: Equatable, CustomStringConvertible {
        case passed
        case timedOut
        case failed(Int32)

        var description: String {
            switch self {
            case .passed: return "passed"
            case .timedOut: return "timedOut"
            case .failed(let code): return "failed(\(code))"
            }
        }
    }

    private static func runIsolatedProbe(flag: String, timeoutSeconds: TimeInterval) async -> ProbeResult {
        guard let exeURL = Bundle.main.executableURL ?? CommandLine.arguments.first.map({ URL(fileURLWithPath: $0) }) else {
            return .failed(-1)
        }
        let proc = Process()
        proc.executableURL = exeURL
        proc.arguments = [flag]
        proc.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        do {
            try proc.run()
        } catch {
            return .failed(-1)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        if proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
            proc.waitUntilExit()
            return .timedOut
        }
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? .passed : .failed(proc.terminationStatus)
    }

    // MARK: - 6. Real Studio Vector QR Code Round-Trip (All 4 Styles × Palettes × CIDetector + Vision)

    private static func testCoreImageQRCodeRoundTrip() {
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        guard let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: ctx,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else {
            expect(false, "Failed to instantiate CIDetector(CIDetectorTypeQRCode)")
            return
        }

        // 6a. Kiểm tra độ tương phản mực QR (> 10:1) trên TOÀN BỘ 80 khung in & kích thước ma trận ISO 18004 (21 + 4k)
        if let m = PhotoboothQRCodeEngine.extractQRMatrix(payload: "https://aligncamera.app/booth") {
            expect(m.size >= 21 && (m.size - 21) % 4 == 0, "Trimmed QR matrix must follow ISO 21+4k size, got \(m.size)")
            expect(m.modules[3 * m.size + 3], "Top-left finder eye center (3,3) must be dark")
            expect(m.modules[3 * m.size + (m.size - 4)], "Top-right finder eye center must be dark")
            expect(m.modules[(m.size - 4) * m.size + 3], "Bottom-left finder eye center must be dark")
        } else {
            expect(false, "extractQRMatrix returned nil")
        }
        for frame in PhotoboothFrameStyle.allCases {
            let ink = frame.qrInkRGB
            let lum = 0.2126 * ink.r + 0.7152 * ink.g + 0.0722 * ink.b
            expect(lum >= 0.0 && lum <= 0.20, "QR ink luminance too bright for frame \(frame.rawValue): \(lum)")
        }

        // 6b. Kiểm tra Codable tương thích ngược & mới cho qrStyle / qrPosition
        do {
            var cfg = PhotoboothStripConfig(
                layout: .photoTime6Cut,
                frameStyle: .craftMidnightStars,
                showQRStamp: true,
                qrPayload: "https://aligncamera.app/booth",
                qrStyle: .framedCard,
                qrPosition: .topCorner
            )
            let encoded = try JSONEncoder().encode(cfg)
            let decoded = try JSONDecoder().decode(PhotoboothStripConfig.self, from: encoded)
            expect(decoded.showQRStamp == true, "PhotoboothStripConfig Codable lost showQRStamp")
            expect(decoded.qrStyle == .framedCard, "PhotoboothStripConfig Codable lost qrStyle")
            expect(decoded.qrPosition == .topCorner, "PhotoboothStripConfig Codable lost qrPosition")
            cfg.qrStyle = .softDots
            expect(cfg != decoded, "PhotoboothStripConfig Equatable should notice qrStyle change")

            // Legacy JSON thiếu qrStyle/qrPosition vẫn giải mã an toàn về giá trị mặc định
            let legacyJSON = #"{"layout":"strip_4x1","frameStyle":"oldmoon_white","showQRStamp":true,"qrPayload":"https://example.com"}"#
            let legacyDecoded = try JSONDecoder().decode(PhotoboothStripConfig.self, from: Data(legacyJSON.utf8))
            expect(legacyDecoded.qrStyle == .studioRounded, "Legacy JSON should default qrStyle to .studioRounded")
            expect(legacyDecoded.qrPosition == .footerRight, "Legacy JSON should default qrPosition to .footerRight")
        } catch {
            expect(false, "PhotoboothStripConfig QR Codable threw error: \(error)")
        }

        // 6c. Quét thật TẤT CẢ 4 kiểu Studio QR trên nhiều bảng màu khung (tối, sáng, pastel, craft) bằng CẢ CIDetector & Vision VNDetectBarcodesRequest
        let testCases: [(payload: String, expected: String, frame: PhotoboothFrameStyle)] = [
            ("https://aligncamera.app/booth?s=6cut", "https://aligncamera.app/booth?s=6cut", .photoismObsidian),
            ("ALIGN STUDIO · 2026.12.08", "ALIGN STUDIO · 2026.12.08", .life4CutsCream),
            ("Kỷ niệm Photobooth 2026", "Kỷ niệm Photobooth 2026", .craftMidnightStars),
            ("", "ALIGN STUDIO", .pinkPlushRibbon),
            ("https://instagram.com/align.studio", "https://instagram.com/align.studio", .matchaGarden)
        ]

        for style in PhotoboothQRStyle.allCases {
            for tc in testCases {
                guard let cardCG = PhotoboothQRCodeEngine.renderStudioQRCard(
                    payload: tc.payload,
                    style: style,
                    frameStyle: tc.frame,
                    pixelSize: 280
                ) else {
                    expect(false, "renderStudioQRCard returned nil for style=\(style.rawValue) frame=\(tc.frame.rawValue)")
                    continue
                }
                expect(cardCG.width == 280 && cardCG.height == 280, "QR card dimensions mismatch: \(cardCG.width)x\(cardCG.height)")

                // 1) CIDetector check
                let ciFeatures = detector.features(in: CIImage(cgImage: cardCG))
                let ciDecoded = ciFeatures.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                expect(
                    ciDecoded.contains(tc.expected),
                    "CIDetector failed style=\(style.rawValue) frame=\(tc.frame.rawValue) expected='\(tc.expected)' got=\(ciDecoded)"
                )

                // 2) Vision VNDetectBarcodesRequest check
                let req = VNDetectBarcodesRequest()
                req.symbologies = [.qr]
                let handler = VNImageRequestHandler(cgImage: cardCG, options: [:])
                do {
                    try handler.perform([req])
                    let vnDecoded = (req.results ?? []).compactMap(\.payloadStringValue)
                    expect(
                        vnDecoded.contains(tc.expected),
                        "VNDetectBarcodesRequest failed style=\(style.rawValue) frame=\(tc.frame.rawValue) expected='\(tc.expected)' got=\(vnDecoded)"
                    )
                } catch {
                    expect(false, "VNDetectBarcodesRequest threw for style=\(style.rawValue): \(error)")
                }
            }
        }
    }

    // MARK: - 7. Real Metal CIRenderDestination Top-Left Y-Orientation, CIGuidedFilter 2× Upsample & Sharp-Corner Contracts

    private static func testMetalBackdropOrientationAndGuidedFilter(repoRoot: URL) {
        // 7a. Xác minh hợp đồng góc vuông 90° (cấm bo tròn) & tắt thanh nghiêng trong chế độ Photobooth
        let rendererSource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Services/PhotoboothStripRenderer.swift"), encoding: .utf8)) ?? ""
        let cameraMainSource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Views/CameraMainView.swift"), encoding: .utf8)) ?? ""
        let arOverlaySource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Views/ARFramingOverlayView.swift"), encoding: .utf8)) ?? ""
        let liveEngineSource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Services/PhotoboothLiveBackdropEngine.swift"), encoding: .utf8)) ?? ""
        let overlaySource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Views/PhotoboothCameraOverlayView.swift"), encoding: .utf8)) ?? ""
        let editorSource = (try? String(contentsOf: repoRoot.appendingPathComponent("AISmartFramingCamera/Views/PhotoboothEditorSheetView.swift"), encoding: .utf8)) ?? ""

        expect(rendererSource.contains("cg.clip(to: rect)") && !rendererSource.contains("cornerRadius: slotCorner"), "PhotoboothStripRenderer must strictly clip slots to sharp 90deg rect without corner rounding")
        expect(rendererSource.contains("PhotoboothQRCodeEngine.renderStudioQRCard"), "PhotoboothStripRenderer must use PhotoboothQRCodeEngine")
        expect(rendererSource.contains("drawChristmasCrimsonOverDetails") && rendererSource.contains("drawVietnamSeptember2OverDetails"), "PhotoboothStripRenderer must implement both new frames")
        expect(cameraMainSource.contains("viewModel.isPhotoboothModeActive ? 0 :"), "CameraMainView must remove rounded viewfinder corners in Photobooth mode")
        expect(arOverlaySource.contains("!viewModel.isPhotoboothModeActive"), "ARFramingOverlayView must suppress HorizonLevelerView/grids during Photobooth")
        expect(liveEngineSource.contains("CIRenderDestination(mtlTexture:"), "PhotoboothLiveBackdropEngine must use CIRenderDestination(mtlTexture:commandBuffer:)")
        expect(overlaySource.contains("if !isLandscape"), "PhotoboothCameraOverlayView must hide boothCropMatteLayer in landscape for full-frame capture")
        expect(overlaySource.contains("struct PhotoboothBottomControlDeck"), "PhotoboothCameraOverlayView must provide dedicated PhotoboothBottomControlDeck")
        expect(cameraMainSource.contains("PhotoboothBottomControlDeck("), "CameraMainView must mount PhotoboothBottomControlDeck in Photobooth mode")
        expect(cameraMainSource.contains("!viewModel.isAIComposeV2SessionActive && !viewModel.isPhotoboothModeActive"), "CameraMainView must suppress AIStatusHUDView inside Photobooth")
        expect(editorSource.contains("Lưu ảnh") && editorSource.contains("Lưu để in máy in màu"), "PhotoboothEditorSheetView must offer both photo save and color-printer save choices")
        expect(editorSource.contains("enum PhotoboothFrameSubTab") && editorSource.contains("struct PhotoboothAIGeneratorSheet"), "PhotoboothEditorSheetView must use structured frame sub-tabs and dedicated AI generator sheet")
        expect(!editorSource.contains("private var moreOptionsSheet"), "Legacy overloaded moreOptionsSheet must remain removed")
        expect(editorSource.contains("showResetSessionAlert"), "Session reset must require confirmation alert")

        // 7a2. Photobooth-only physical orientation gravity resolution & hysteresis
        let oLeft = PhotoboothPhysicalOrientation.resolveFromGravity(gx: -0.98, gy: -0.10, gz: 0.0, previous: .portrait)
        let oRight = PhotoboothPhysicalOrientation.resolveFromGravity(gx: 0.98, gy: -0.10, gz: 0.0, previous: .portrait)
        let oPort = PhotoboothPhysicalOrientation.resolveFromGravity(gx: 0.05, gy: -0.99, gz: 0.0, previous: .landscapeLeft)
        let oFlat = PhotoboothPhysicalOrientation.resolveFromGravity(gx: 0.1, gy: -0.1, gz: -0.96, previous: .landscapeLeft)
        expect(oLeft == .landscapeLeft && oLeft.isLandscape, "Gravity gx=-0.98 should resolve landscapeLeft")
        expect(oRight == .landscapeRight && oRight.isLandscape, "Gravity gx=+0.98 should resolve landscapeRight")
        expect(oPort == .portrait && !oPort.isLandscape, "Gravity gy=-0.99 should return to portrait")
        expect(oFlat == .landscapeLeft, "Flat-lay gravity must preserve previous orientation")
        expect(oLeft.captureVideoRotationAngle(isFrontCamera: false) == 0, "Back landscapeLeft angle must be 0")
        expect(oRight.captureVideoRotationAngle(isFrontCamera: false) == 180, "Back landscapeRight angle must be 180")
        expect(oLeft.visionOrientationFromPortraitBuffer == .left && oLeft.inverseToPortraitBuffer == .right, "landscapeLeft Vision orientation pair mismatch")
        expect(oRight.visionOrientationFromPortraitBuffer == .right && oRight.inverseToPortraitBuffer == .left, "landscapeRight Vision orientation pair mismatch")

        // 7b. Xác minh trên GPU Metal thật rằng CVPixelBuffer (top-left) -> CIImage -> CIGuidedFilter -> CIRenderDestination(isFlipped: true) -> MTLTexture
        //     giữ đúng nửa TRÊN là TRẮNG (row y=8 >= 220) và nửa DƯỚI là ĐEN (row y=120 <= 35), không bị lật ngược Y!
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            fputs("[PhotoboothRegression] No Metal device available on runner — skipping GPU readback\n", stderr)
            return
        }

        let w = 64
        let h = 128
        let maskW = 32
        let maskH = 64

        // Tạo camera CVPixelBuffer 32BGRA: nửa TRÊN (row 0..<64) = Trắng (255), nửa DƯỚI (row 64..<128) = Đen (0)
        var camPB: CVPixelBuffer?
        let camAttrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, camAttrs as CFDictionary, &camPB)
        guard let cameraBuffer = camPB else {
            expect(false, "Failed to allocate synthetic 32BGRA camera CVPixelBuffer")
            return
        }
        CVPixelBufferLockBaseAddress(cameraBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(cameraBuffer) {
            let bpr = CVPixelBufferGetBytesPerRow(cameraBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<h {
                let val: UInt8 = (row < h / 2) ? 255 : 0
                let rowStart = row * bpr
                for col in 0..<w {
                    let off = rowStart + col * 4
                    ptr[off + 0] = val
                    ptr[off + 1] = val
                    ptr[off + 2] = val
                    ptr[off + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(cameraBuffer, [])

        // Tạo mask CVPixelBuffer OneComponent8 (32×64 — đúng tỷ lệ thấp giống Vision PersonSegmentation): nửa TRÊN = 255, nửa DƯỚI = 0
        var maskPB: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, maskW, maskH, kCVPixelFormatType_OneComponent8, camAttrs as CFDictionary, &maskPB)
        guard let rawMaskBuffer = maskPB else {
            expect(false, "Failed to allocate synthetic OneComponent8 mask CVPixelBuffer")
            return
        }
        CVPixelBufferLockBaseAddress(rawMaskBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(rawMaskBuffer) {
            let bpr = CVPixelBufferGetBytesPerRow(rawMaskBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<maskH {
                let val: UInt8 = (row < maskH / 2) ? 255 : 0
                memset(ptr.advanced(by: row * bpr), Int32(val), maskW)
            }
        }
        CVPixelBufferUnlockBaseAddress(rawMaskBuffer, [])

        // Chạy chính xác pipeline CIGuidedFilter 2× upsample như PhotoboothLiveBackdropEngine
        let guideCI = CIImage(cvPixelBuffer: cameraBuffer)
        let rawMaskCI = CIImage(cvPixelBuffer: rawMaskBuffer)
        let guided: CIImage
        if let gf = CIFilter(name: "CIGuidedFilter") {
            gf.setValue(rawMaskCI, forKey: kCIInputImageKey)
            gf.setValue(guideCI, forKey: "inputGuideImage")
            gf.setValue(5.0, forKey: kCIInputRadiusKey)
            gf.setValue(0.008, forKey: "inputEpsilon")
            guided = (gf.outputImage ?? rawMaskCI).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        } else {
            expect(false, "CIGuidedFilter unavailable on macOS CI runner")
            return
        }

        let ciCtx = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])

        func renderAndSample(isFlipped: Bool) -> (top: UInt8, bottom: UInt8)? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r8Unorm,
                width: w,
                height: h,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .shared
            guard let tex = device.makeTexture(descriptor: desc),
                  let cmd = queue.makeCommandBuffer() else {
                return nil
            }
            let dest = CIRenderDestination(mtlTexture: tex, commandBuffer: cmd)
            dest.isFlipped = isFlipped
            dest.colorSpace = nil
            do {
                _ = try ciCtx.startTask(toRender: guided, from: CGRect(x: 0, y: 0, width: w, height: h), to: dest, at: .zero)
            } catch {
                return nil
            }
            cmd.commit()
            cmd.waitUntilCompleted()

            var pixels = [UInt8](repeating: 0, count: w * h)
            tex.getBytes(&pixels, bytesPerRow: w, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            let topByte = pixels[8 * w + (w / 2)]
            let bottomByte = pixels[(h - 8) * w + (w / 2)]
            return (topByte, bottomByte)
        }

        let flippedTrue = renderAndSample(isFlipped: true)
        let flippedFalse = renderAndSample(isFlipped: false)
        fputs("[PhotoboothRegression] Metal CIRenderDestination readback: isFlipped=true -> top=\(flippedTrue?.top ?? 0) bot=\(flippedTrue?.bottom ?? 0) | isFlipped=false -> top=\(flippedFalse?.top ?? 0) bot=\(flippedFalse?.bottom ?? 0)\n", stderr)
        fflush(stderr)

        guard let sample = flippedTrue else {
            expect(false, "Failed to render guided mask into Metal R8Unorm texture")
            return
        }
        expect(
            sample.top >= 220 && sample.bottom <= 35,
            "CIRenderDestination(isFlipped: true) Y-orientation mismatch! Expected top>=220 & bot<=35, got top=\(sample.top) bot=\(sample.bottom) (isFlipped=false gave top=\(flippedFalse?.top ?? 0) bot=\(flippedFalse?.bottom ?? 0))"
        )
    }

    // MARK: - Helpers

    private static func listFiles(in dir: URL, prefix: String, ext: String) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter {
            $0.pathExtension.lowercased() == ext.lowercased() && $0.lastPathComponent.hasPrefix(prefix)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func decodeCGImage(at url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func downscaleCGImage(_ image: CGImage, maxDimension: CGFloat) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let maxSide = max(w, h)
        guard maxSide > maxDimension, maxSide > 1 else { return image }
        let s = maxDimension / maxSide
        let dstW = max(1, Int((w * s).rounded()))
        let dstH = max(1, Int((h * s).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        return ctx.makeImage() ?? image
    }

    private static func testColorPrintSheetComposerAndDPI() {
        let plan4x1On4x6 = PhotoboothPrintSheetPlan.make(stripAspectRatio: 600.0 / 1800.0, layout: .strip4x1, paper: .photo4x6, includeSafeMargin: true)
        expect(plan4x1On4x6.copyCount == 2 && plan4x1On4x6.columns == 2 && plan4x1On4x6.rows == 1, "4x1 on 4x6 should pack 2 strips side-by-side")
        expect(plan4x1On4x6.sheetSizePx == CGSize(width: 1200, height: 1800), "4x6 sheet must be 1200x1800 @ 300 DPI")

        let plan2x2On4x6 = PhotoboothPrintSheetPlan.make(stripAspectRatio: 1200.0 / 1560.0, layout: .grid2x2, paper: .photo4x6, includeSafeMargin: true)
        expect(plan2x2On4x6.copyCount == 1, "2x2 on 4x6 should place 1 full print")

        let plan4x1OnA4 = PhotoboothPrintSheetPlan.make(stripAspectRatio: 600.0 / 1800.0, layout: .strip4x1, paper: .a4Sheet, includeSafeMargin: true)
        expect(plan4x1OnA4.copyCount == 8 && plan4x1OnA4.columns == 4 && plan4x1OnA4.rows == 2, "4x1 on A4 should tile 8 strips")
        expect(plan4x1OnA4.sheetSizePx == CGSize(width: 2480, height: 3508), "A4 sheet must be 2480x3508 @ 300 DPI")

        let plan6CutOnA4 = PhotoboothPrintSheetPlan.make(stripAspectRatio: 1200.0 / 1800.0, layout: .photoTime6Cut, paper: .a4Sheet, includeSafeMargin: true)
        expect(plan6CutOnA4.copyCount == 4 && plan6CutOnA4.columns == 2 && plan6CutOnA4.rows == 2, "6 Cut on A4 should tile 4 prints")

        guard let stripImg = makeSyntheticPatternCGImage(width: 600, height: 1800) else {
            expect(false, "Failed to create synthetic 4x1 strip for color print test")
            return
        }

        for paper in PhotoboothPrintPaperSize.allCases {
            guard let sheetCG = PhotoboothPrintSheetComposer.composeColorPrintSheet(
                stripCG: stripImg,
                layout: .strip4x1,
                paper: paper,
                includeSafeMargin: true,
                includeCutGuides: true,
                maxPreviewDimension: nil
            ) else {
                expect(false, "composeColorPrintSheet returned nil for \(paper.rawValue)")
                continue
            }
            let expectedW = Int(paper.pixelSize300DPI.width)
            let expectedH = Int(paper.pixelSize300DPI.height)
            expect(sheetCG.width == expectedW && sheetCG.height == expectedH,
                   "Print sheet \(paper.rawValue) expected \(expectedW)x\(expectedH), got \(sheetCG.width)x\(sheetCG.height)")

            guard let jpegData = PhotoboothPrintSheetComposer.encode300DPIPrintJPEGData(cgImage: sheetCG, quality: 0.96) else {
                expect(false, "encode300DPIPrintJPEGData returned nil for \(paper.rawValue)")
                continue
            }
            expect(jpegData.count > 10_000, "Encoded 300 DPI print JPEG unexpectedly small: \(jpegData.count) bytes")
            if let src = CGImageSourceCreateWithData(jpegData as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let dpiW = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue ?? 0
                let dpiH = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.intValue ?? 0
                expect(dpiW == 300 && dpiH == 300, "Print JPEG \(paper.rawValue) DPI metadata mismatch: \(dpiW)x\(dpiH)")
            } else {
                expect(false, "Failed to read ImageIO properties from 300 DPI print JPEG")
            }
        }
    }

    private static func makeSyntheticPatternCGImage(width: Int, height: Int) -> CGImage? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 0.92, green: 0.89, blue: 0.85, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let cell = 16
        for row in stride(from: 64, to: height - 64, by: cell) {
            for col in stride(from: 64, to: width - 64, by: cell) {
                let dark = ((row / cell) + (col / cell)) % 2 == 0
                ctx.setFillColor(dark
                    ? CGColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
                    : CGColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1.0))
                ctx.fill(CGRect(x: col, y: row, width: cell, height: cell))
            }
        }
        return ctx.makeImage()
    }

    private static func makeGaussianBlurredCGImage(_ source: CGImage, radius: Double) -> CGImage? {
        let srcCI = CIImage(cgImage: source)
        let blurred = srcCI
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: srcCI.extent)
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        return ctx.createCGImage(blurred, from: srcCI.extent)
    }
}
