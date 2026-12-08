import Foundation
import SwiftUI
import CoreGraphics
import CoreImage
import Vision
import Accelerate
import ImageIO

private final class AsyncResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T?

    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private func runSync<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
    let box = AsyncResultBox<T>()
    let sem = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
        let value = await operation()
        box.set(value)
        sem.signal()
    }
    sem.wait()
    guard let result = box.get() else {
        fatalError("Async task finished without producing a result")
    }
    return result
}

@main
enum PhotoboothRegression {
    private static var failures = 0
    private static var checks = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        checks += 1
        if !condition() {
            failures += 1
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
        }
    }

    static func main() throws {
        let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

        testLayoutsAndGeometry()
        testFramesTexturesAndNoBrandText(repoRoot: repoRoot)
        testBundledAssetsAndLicense(repoRoot: repoRoot)
        testModelsAndPromptEngine()
        testSmartPlacementQualityBackdropAndAutoDecorate(repoRoot: repoRoot)
        testCoreImageQRCodeRoundTrip()

        print("PhotoboothRegression: \(checks - failures)/\(checks) checks passed (\(failures) failures)")
        if failures > 0 {
            exit(1)
        }
    }

    // MARK: - 1. Layouts & Pixel Geometry

    private static func testLayoutsAndGeometry() {
        expect(PhotoboothLayout.allCases.count == 10, "Expected 10 PhotoboothLayout cases, got \(PhotoboothLayout.allCases.count)")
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

            // Pairwise overlap guard across all rendered rects
            for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    let inter = rects[i].intersection(rects[j])
                    if !inter.isNull && !inter.isEmpty {
                        expect(inter.width * inter.height <= 0.5, "\(layout.rawValue) slot rects \(i) & \(j) overlap: \(inter)")
                    }
                }
            }
        }

        // Verify twin2x4 repeats photoIndex 0..3 across left and right strips
        let twinRects = PhotoboothLayout.twin2x4.slotRects(in: PhotoboothLayout.twin2x4.canvasSize, marginScale: 1.0)
        for idx in 0..<4 {
            expect(PhotoboothLayout.twin2x4.photoIndex(forRenderedRectIndex: idx) == idx, "twin2x4 left photoIndex mismatch")
            expect(PhotoboothLayout.twin2x4.photoIndex(forRenderedRectIndex: idx + 4) == idx, "twin2x4 right photoIndex mismatch")
            expect(twinRects[idx].maxX < twinRects[idx + 4].minX, "twin2x4 left strip must be strictly left of right strip")
        }

        // Verify polaroidClassic: 1080x1300, square photo, >=220px signature chin
        let pCanvas = PhotoboothLayout.polaroidClassic.canvasSize
        expect(pCanvas.width == 1080 && pCanvas.height == 1300, "polaroidClassic canvas should be 1080x1300, got \(pCanvas)")
        let pRects = PhotoboothLayout.polaroidClassic.slotRects(in: pCanvas, marginScale: 1.0)
        expect(pRects.count == 1, "polaroidClassic must have 1 slot")
        if let pSlot = pRects.first {
            expect(abs(pSlot.width - pSlot.height) <= 1.5, "polaroidClassic slot should be square, got \(pSlot.size)")
            expect((pCanvas.height - pSlot.maxY) >= 220.0, "polaroidClassic chin must be >= 220px, got \(pCanvas.height - pSlot.maxY)")
        }

        // Verify editorial3: 1200x1600, 1 wide hero top + 2 side-by-side bottom
        let eCanvas = PhotoboothLayout.editorial3.canvasSize
        expect(eCanvas.width == 1200 && eCanvas.height == 1600, "editorial3 canvas should be 1200x1600, got \(eCanvas)")
        let eRects = PhotoboothLayout.editorial3.slotRects(in: eCanvas, marginScale: 1.0)
        expect(eRects.count == 3, "editorial3 must have 3 slots")
        if eRects.count == 3 {
            expect(eRects[0].width > eRects[1].width * 1.5, "editorial3 hero must span full top width")
            expect(abs(eRects[1].minY - eRects[2].minY) <= 1.5, "editorial3 bottom 2 slots must align horizontally")
            expect(eRects[2].minX > eRects[1].maxX, "editorial3 bottom right slot must lie right of bottom left slot")
        }
    }

    // MARK: - 2. 72 Frames, Texture Resolution & Trademark Hygiene

    private static func testFramesTexturesAndNoBrandText(repoRoot: URL) {
        expect(PhotoboothFrameStyle.allCases.count == 72, "Expected 72 PhotoboothFrameStyle cases, got \(PhotoboothFrameStyle.allCases.count)")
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
        expect(textureCount == 20, "Expected 20 textured frame styles (8 root + 12 StudioTextures), got \(textureCount)")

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
        let studioTexDir = assetsDir.appendingPathComponent("StudioTextures")

        let rootPNGs = listFiles(in: assetsDir, prefix: "pb_", ext: "png")
        let fluentPNGs = listFiles(in: fluentDir, prefix: "pb_fluent_", ext: "png")
        let rootJPGs = listFiles(in: assetsDir, prefix: "pb_tex_", ext: "jpg")
        let studioJPGs = listFiles(in: studioTexDir, prefix: "pb_studio_tex_", ext: "jpg")

        expect(rootPNGs.count >= 36, "Expected >= 36 root pb_*.png stickers, got \(rootPNGs.count)")
        expect(fluentPNGs.count >= 34, "Expected >= 34 FluentStickers/pb_fluent_*.png stickers, got \(fluentPNGs.count)")
        expect(rootJPGs.count >= 8, "Expected >= 8 root pb_tex_*.jpg textures, got \(rootJPGs.count)")
        expect(studioJPGs.count >= 12, "Expected >= 12 StudioTextures/pb_studio_tex_*.jpg textures, got \(studioJPGs.count)")

        for url in rootPNGs + fluentPNGs {
            if let cg = decodeCGImage(at: url) {
                expect(cg.width >= 32 && cg.height >= 32, "Sticker \(url.lastPathComponent) invalid dimensions \(cg.width)x\(cg.height)")
            } else {
                expect(false, "Sticker \(url.lastPathComponent) failed ImageIO decode")
            }
        }
        for url in rootJPGs + studioJPGs {
            if let cg = decodeCGImage(at: url) {
                expect(cg.width >= 64 && cg.height >= 64, "Texture \(url.lastPathComponent) invalid dimensions \(cg.width)x\(cg.height)")
            } else {
                expect(false, "Texture \(url.lastPathComponent) failed ImageIO decode")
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
        expect(PhotoboothStudioBackdrop.allCases.count == 8, "Expected 8 PhotoboothStudioBackdrop cases, got \(PhotoboothStudioBackdrop.allCases.count)")
        expect(PhotoboothCapturePoolMode.exact.targetTakeCount(for: .strip4x1) == 4, "exact 4x1 take count should be 4")
        expect(PhotoboothCapturePoolMode.plusTwo.targetTakeCount(for: .strip4x1) == 6, "plusTwo 4x1 take count should be 6")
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

    private static func testSmartPlacementQualityBackdropAndAutoDecorate(repoRoot: URL) {
        guard let syntheticSharp = makeSyntheticPatternCGImage(width: 640, height: 800),
              let syntheticBlur = makeGaussianBlurredCGImage(syntheticSharp, radius: 18.0) else {
            expect(false, "Failed to generate synthetic test CGImages")
            return
        }

        let sharpQuality = runSync { await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: syntheticSharp) }
        let blurQuality = runSync { await PhotoboothSmartPlacementEngine.evaluateTakeQuality(image: syntheticBlur) }

        expect((0.0...1.0).contains(sharpQuality.overallScore) && sharpQuality.overallScore.isFinite, "Sharp overallScore out of range")
        expect((0.0...1.0).contains(sharpQuality.sharpnessScore) && (0.0...1.0).contains(blurQuality.sharpnessScore), "Sharpness scores out of range")
        expect(sharpQuality.sharpnessScore > blurQuality.sharpnessScore + 0.05,
               "Sharpness ranker failed: sharp=\(sharpQuality.sharpnessScore) blur=\(blurQuality.sharpnessScore)")

        // Optional real portrait check using repo's bundled test-images
        let portraitURL = repoRoot.appendingPathComponent("test-images/09_closeup_portrait_3x4_152214.jpg")
        let primarySharp: CGImage = decodeCGImage(at: portraitURL) ?? syntheticSharp
        let primaryBlur: CGImage = makeGaussianBlurredCGImage(primarySharp, radius: 20.0) ?? syntheticBlur

        let takeBlurA = PhotoboothCaptureTake(image: primaryBlur, capturedAt: Date(timeIntervalSince1970: 100))
        let takeSharpA = PhotoboothCaptureTake(image: primarySharp, capturedAt: Date(timeIntervalSince1970: 102))
        let takeBlurB = PhotoboothCaptureTake(image: syntheticBlur, capturedAt: Date(timeIntervalSince1970: 104))
        let takeSharpB = PhotoboothCaptureTake(image: syntheticSharp, capturedAt: Date(timeIntervalSince1970: 106))

        let ranking = runSync {
            await PhotoboothSmartPlacementEngine.rankAndSelectBestTakes([takeBlurA, takeSharpA, takeBlurB, takeSharpB], count: 2)
        }
        expect(ranking.scoresByTakeID.count == 4, "Expected 4 quality scores, got \(ranking.scoresByTakeID.count)")
        expect(ranking.recommendedIDs.count == 2, "Expected 2 recommended IDs, got \(ranking.recommendedIDs.count)")
        expect(ranking.recommendedIDs == [takeSharpA.id, takeSharpB.id],
               "Expected sharp takes in chronological order [sharpA, sharpB], got \(ranking.recommendedIDs)")

        // Studio backdrop passthrough (.original) & segmentation smoke check (.studioPorcelain)
        let origBackdropOut = runSync {
            await PhotoboothSmartPlacementEngine.applyStudioBackdrop(to: primarySharp, takeID: takeSharpA.id, backdrop: .original)
        }
        expect(origBackdropOut?.width == primarySharp.width && origBackdropOut?.height == primarySharp.height,
               ".original backdrop must preserve dimensions")

        let porcelainOut = runSync {
            await PhotoboothSmartPlacementEngine.applyStudioBackdrop(to: primarySharp, takeID: takeSharpA.id, backdrop: .studioPorcelain)
        }
        if let porcelainOut {
            expect(porcelainOut.width == primarySharp.width && porcelainOut.height == primarySharp.height,
                   ".studioPorcelain output dimensions mismatch")
        }
        PhotoboothSmartPlacementEngine.clearBackdropMaskCache()

        // Smart placement, twin2x4 symmetry & collision avoidance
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
        let twinMaps = runSync {
            await PhotoboothSmartPlacementEngine.analyzeSlots(slots: fourSlots, config: twinConfig)
        }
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

        // Verify bounds & collision separation across strip4x1, polaroidClassic, editorial3
        for layout in [PhotoboothLayout.strip4x1, .polaroidClassic, .editorial3] {
            let cfg = PhotoboothStripConfig(layout: layout, frameStyle: .editorialMonograph)
            let slotSubset = Array(fourSlots.prefix(layout.slotCount))
            let maps = runSync {
                await PhotoboothSmartPlacementEngine.analyzeSlots(slots: slotSubset, config: cfg)
            }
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
    }

    // MARK: - 6. Real CIQRCodeGenerator Round-Trip Verification

    private static func testCoreImageQRCodeRoundTrip() {
        let payload = "https://aligncamera.app/booth"
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = payload.data(using: .utf8) else {
            expect(false, "Failed to create CIQRCodeGenerator")
            return
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let rawCI = filter.outputImage else {
            expect(false, "CIQRCodeGenerator produced nil outputImage")
            return
        }

        let targetSide: CGFloat = 180.0
        let scale = targetSide / max(1.0, rawCI.extent.width)
        let scaledCI = rawCI
            .transformed(by: CGAffineTransform(translationX: -rawCI.extent.minX, y: -rawCI.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        guard let qrCG = ctx.createCGImage(scaledCI, from: scaledCI.extent) else {
            expect(false, "Failed to rasterize CIQRCodeGenerator CGImage")
            return
        }

        // Composite onto white 220x220 quiet-zone card so CIDetector reliably reads Finder patterns
        let cardSize = 220
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil,
            width: cardSize,
            height: cardSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            expect(false, "Failed to allocate QR bitmap context")
            return
        }
        cg.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: cardSize, height: cardSize))
        cg.interpolationQuality = .none
        cg.draw(qrCG, in: CGRect(x: 20, y: 20, width: 180, height: 180))

        guard let cardCG = cg.makeImage(),
              let detector = CIDetector(
                  ofType: CIDetectorTypeQRCode,
                  context: ctx,
                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
              ) else {
            expect(false, "Failed to instantiate CIDetector(CIDetectorTypeQRCode)")
            return
        }

        let features = detector.features(in: CIImage(cgImage: cardCG))
        let decodedMessages = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        expect(decodedMessages.contains(payload), "Expected decoded QR payload '\(payload)', got \(decodedMessages)")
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

        // Crisp high-frequency edge pattern across ROI for deterministic vImage Laplacian & Sobel scoring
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
