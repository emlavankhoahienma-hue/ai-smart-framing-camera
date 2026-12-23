//
//  ScreenCleanAlgorithmRegressionTests.swift
//  AISmartFramingCamera Tests
//

import Foundation
import Metal
import CoreGraphics
import CoreVideo
import AVFoundation
import ImageIO

@main
struct ScreenCleanAlgorithmRegressionRunner {
    static var passed = 0
    static var failed = 0

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passed += 1
            print("[PASS] \(message)")
        } else {
            failed += 1
            print("[FAIL] \(message)")
        }
    }

    static func main() async {
        print("=== ScreenClean Live Photo Regression Suite ===")

        testMultiTapStateMachine()
        testStillScreenCleanMetalQuality()
        await testLivePhotoMoviePipelineAndMetadata()

        print("=== Summary: \(passed) passed, \(failed) failed ===")
        if failed > 0 {
            exit(1)
        }
    }

    // MARK: - 1. 5-Tap Photobooth vs 6-Tap Screen-Clean State Machine

    static func testMultiTapStateMachine() {
        var sm = PhotoTabMultiTapStateMachine()

        check(sm.registerTap(at: 10.0) == .none, "Tap 1 returns .none")
        check(sm.registerTap(at: 10.2) == .none, "Tap 2 returns .none")
        check(sm.registerTap(at: 10.4) == .hintPhotobooth(remaining: 2), "Tap 3 hints 2 remaining")
        check(sm.registerTap(at: 10.6) == .hintPhotobooth(remaining: 1), "Tap 4 hints 1 remaining")
        check(sm.registerTap(at: 10.8) == .schedulePhotoboothOrAwaitSixth, "Tap 5 schedules settle window")
        check(sm.commitPendingFifthTapIfStillWaiting(), "Settle expiry commits Photobooth on 5 taps")
        check(!sm.commitPendingFifthTapIfStillWaiting(), "Second commit is idempotent false")

        // Rapid 6 taps cancels Photobooth and toggles Screen-Clean Live Photo
        var sm6 = PhotoTabMultiTapStateMachine()
        for i in 0..<4 {
            _ = sm6.registerTap(at: 20.0 + Double(i) * 0.15)
        }
        check(sm6.registerTap(at: 20.6) == .schedulePhotoboothOrAwaitSixth, "5th tap in 6-tap sequence awaits 6th")
        check(sm6.registerTap(at: 20.75) == .triggerScreenCleanLiveToggle, "6th tap within window triggers Screen-Clean Live toggle")
        check(!sm6.commitPendingFifthTapIfStillWaiting(), "6th tap cancels pending 5th tap Photobooth commit")

        // Timeout resets sequence cleanly
        var smTimeout = PhotoTabMultiTapStateMachine()
        _ = smTimeout.registerTap(at: 30.0)
        _ = smTimeout.registerTap(at: 30.2)
        _ = smTimeout.registerTap(at: 30.4)
        check(smTimeout.registerTap(at: 33.0) == .none, "Gap > 1.45s resets tap sequence to 1")
        check(smTimeout.tapCount == 1, "Tap count after timeout reset equals 1")
    }

    // MARK: - Synthetic Low-Res Screen Generator

    static func makeSyntheticScreenPixels(width: Int, height: Int, seed: UInt32, shiftX: Int = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)

        func hash01(_ x: Int, _ y: Int, _ s: UInt32) -> Float {
            var v = UInt32(bitPattern: Int32(x &* 374761393 &+ y &* 668265263)) ^ (s &* 1274126177)
            v = (v ^ (v >> 13)) &* 1274126177
            v = v ^ (v >> 16)
            return Float(v & 0xFFFF) / 65535.0 - 0.5
        }

        for y in 0..<height {
            for x in 0..<width {
                let sx = x + shiftX
                var r: Float = 0.52
                var g: Float = 0.52
                var b: Float = 0.52

                // Right half: bold dark-on-light UI text bars + crisp red/blue UI badges
                if sx >= width / 2 + 12 && sx < width - 16 && y >= 24 && y < height - 24 {
                    r = 0.88; g = 0.88; b = 0.88
                    // Crisp dark vertical strokes (width 5px)
                    let inStroke = ((sx - (width / 2 + 24)) % 22) >= 0 && ((sx - (width / 2 + 24)) % 22) < 5
                        && y >= 48 && y < 120
                    if inStroke {
                        r = 0.08; g = 0.08; b = 0.08
                    }
                    // Pure saturated red & blue badges to verify channel integrity and zero color bleed
                    if sx >= width / 2 + 24 && sx < width / 2 + 72 && y >= 150 && y < 200 {
                        r = 0.90; g = 0.12; b = 0.12
                    } else if sx >= width / 2 + 90 && sx < width / 2 + 138 && y >= 150 && y < 200 {
                        r = 0.12; g = 0.22; b = 0.90
                    }
                } else {
                    // Left half: photographed low-res LCD panel with black-matrix pixel grid + rainbow moire + sensor noise
                    let gridX: Float = (sx % 3 == 0) ? -0.15 : 0.075
                    let gridY: Float = (y % 3 == 0) ? -0.13 : 0.065
                    let subR: Float = (sx % 3 == 0) ? 0.08 : -0.04
                    let subG: Float = (sx % 3 == 1) ? 0.08 : -0.04
                    let subB: Float = (sx % 3 == 2) ? 0.08 : -0.04

                    // Low-frequency wavy rainbow moire (wavelength ~26px)
                    let wave = sin(Float(sx) * 0.24 + Float(y) * 0.11)
                    let moireR =  0.11 * wave
                    let moireG = -0.07 * wave
                    let moireB = -0.10 * cos(Float(sx) * 0.22 - Float(y) * 0.13)

                    let n = hash01(x, y, seed) * 0.09
                    r = 0.52 + gridX + gridY + subR + moireR + n
                    g = 0.52 + gridX + gridY + subG + moireG + n
                    b = 0.52 + gridX + gridY + subB + moireB + n
                }

                let idx = (y * width + x) * 4
                bytes[idx + 0] = UInt8(max(0, min(255, Int(round(r * 255.0)))))
                bytes[idx + 1] = UInt8(max(0, min(255, Int(round(g * 255.0)))))
                bytes[idx + 2] = UInt8(max(0, min(255, Int(round(b * 255.0)))))
                bytes[idx + 3] = 255
            }
        }
        return bytes
    }

    static func makeCGImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func extractRGBA(from image: CGImage) -> [UInt8] {
        let w = image.width
        let h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        if let ctx = CGContext(
            data: &bytes, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo
        ) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    static func regionStats(rgba: [UInt8], width: Int, rect: (x0: Int, y0: Int, x1: Int, y1: Int)) -> (lumaStd: Double, chromaEnergy: Double, meanR: Double, meanG: Double, meanB: Double) {
        var sumY = 0.0, sumY2 = 0.0, sumChroma = 0.0
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var count = 0.0
        for y in rect.y0..<rect.y1 {
            for x in rect.x0..<rect.x1 {
                let idx = (y * width + x) * 4
                let r = Double(rgba[idx]) / 255.0
                let g = Double(rgba[idx + 1]) / 255.0
                let b = Double(rgba[idx + 2]) / 255.0
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                sumY += luma
                sumY2 += luma * luma
                sumChroma += abs(r - g) + abs(g - b) + abs(r - b)
                sumR += r; sumG += g; sumB += b
                count += 1.0
            }
        }
        let meanY = sumY / max(1.0, count)
        let variance = max(0.0, (sumY2 / max(1.0, count)) - meanY * meanY)
        return (sqrt(variance), sumChroma / max(1.0, count), sumR / max(1.0, count), sumG / max(1.0, count), sumB / max(1.0, count))
    }

    // MARK: - 2. Still Image Metal Quality Regression

    static func testStillScreenCleanMetalQuality() {
        let w = 384, h = 256
        let srcRGBA = makeSyntheticScreenPixels(width: w, height: h, seed: 42)
        guard let srcCG = makeCGImage(rgba: srcRGBA, width: w, height: h) else {
            check(false, "Create synthetic CGImage")
            return
        }

        let cfg = ScreenCleanProcessingConfig(iso: 640)
        do {
            let outCG = try ScreenCleanLivePhotoEngine.shared.processStillImage(srcCG, config: cfg)
            check(outCG.width == w && outCG.height == h, "Still output preserves exact dimensions")

            let outRGBA = extractRGBA(from: outCG)

            // Zone A: noisy LCD pixel grid + rainbow moire patch (left interior)
            let screenRect = (x0: 24, y0: 24, x1: w / 2 - 20, y1: h - 24)
            let beforeScreen = regionStats(rgba: srcRGBA, width: w, rect: screenRect)
            let afterScreen = regionStats(rgba: outRGBA, width: w, rect: screenRect)

            let lumaDrop = 1.0 - (afterScreen.lumaStd / max(1e-6, beforeScreen.lumaStd))
            let chromaDrop = 1.0 - (afterScreen.chromaEnergy / max(1e-6, beforeScreen.chromaEnergy))
            print(String(format: "  [Metric] Screen grid lumaStd: %.4f -> %.4f (drop %.1f%%)", beforeScreen.lumaStd, afterScreen.lumaStd, lumaDrop * 100))
            print(String(format: "  [Metric] Moire chromaEnergy:  %.4f -> %.4f (drop %.1f%%)", beforeScreen.chromaEnergy, afterScreen.chromaEnergy, chromaDrop * 100))

            check(lumaDrop >= 0.45, "Pixel-grid + noise luma std reduced >= 45% (got \(String(format: "%.1f%%", lumaDrop * 100)))")
            check(chromaDrop >= 0.55, "Rainbow chroma moire reduced >= 55% (got \(String(format: "%.1f%%", chromaDrop * 100)))")

            // Zone B: crisp text bar contrast retention (anti-mush check)
            let strokeX = w / 2 + 26
            let bgX = w / 2 + 34
            var srcContrast = 0.0
            var outContrast = 0.0
            for y in 60..<108 {
                let sStroke = Double(srcRGBA[(y * w + strokeX) * 4]) / 255.0
                let sBg = Double(srcRGBA[(y * w + bgX) * 4]) / 255.0
                let oStroke = Double(outRGBA[(y * w + strokeX) * 4]) / 255.0
                let oBg = Double(outRGBA[(y * w + bgX) * 4]) / 255.0
                srcContrast += (sBg - sStroke)
                outContrast += (oBg - oStroke)
            }
            let contrastRetained = outContrast / max(1e-6, srcContrast)
            print(String(format: "  [Metric] Text contrast retention: %.1f%%", contrastRetained * 100))
            check(contrastRetained >= 0.85, "Text stroke contrast retained >= 85% (not mushy, got \(String(format: "%.1f%%", contrastRetained * 100)))")

            // Color channel integrity check (catches any accidental R<->B swap)
            let redBadge = regionStats(rgba: outRGBA, width: w, rect: (x0: w / 2 + 34, y0: 160, x1: w / 2 + 62, y1: 190))
            let blueBadge = regionStats(rgba: outRGBA, width: w, rect: (x0: w / 2 + 100, y0: 160, x1: w / 2 + 128, y1: 190))
            check(redBadge.meanR > redBadge.meanB + 0.50, "Red badge stays red (no R/B swap)")
            check(blueBadge.meanB > blueBadge.meanR + 0.50, "Blue badge stays blue (no R/B swap)")
        } catch {
            check(false, "processStillImage threw error: \(error)")
        }
    }

    // MARK: - 3. Live Photo .mov GPU + Temporal Pipeline & Metadata Pairing Regression

    static func writeSyntheticLivePhotoMovie(url: URL, width: Int, height: Int, frameCount: Int, contentID: String) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let idItem = AVMutableMetadataItem()
        idItem.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue as NSString
        idItem.keySpace = .quickTimeMetadata
        idItem.value = contentID as NSString
        idItem.dataType = "com.apple.metadata.datatype.UTF-8"
        writer.metadata = [idItem]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )

        // Authentic timed metadata track for com.apple.quicktime.still-image-time
        let spec: NSDictionary = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var metaDesc: CMFormatDescription?
        _ = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &metaDesc
        )
        var metaAdaptor: AVAssetWriterInputMetadataAdaptor?
        var metaInput: AVAssetWriterInput?
        if let desc = metaDesc {
            let mIn = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
            mIn.expectsMediaDataInRealTime = false
            writer.add(mIn)
            metaInput = mIn
            metaAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: mIn)
        }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        if let mAd = metaAdaptor, let mIn = metaInput {
            let mItem = AVMutableMetadataItem()
            mItem.key = "com.apple.quicktime.still-image-time" as NSString
            mItem.keySpace = .quickTimeMetadata
            mItem.value = Int8(0) as NSNumber
            mItem.dataType = kCMMetadataBaseDataType_SInt8 as String
            let grp = AVTimedMetadataGroup(
                items: [mItem],
                timeRange: CMTimeRange(start: CMTime(value: 120, timescale: 600), duration: CMTime(value: 20, timescale: 600))
            )
            _ = mAd.append(grp)
            mIn.markAsFinished()
        }

        for f in 0..<frameCount {
            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { continue }
            var pbOut: CVPixelBuffer?
            _ = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut)
            guard let pb = pbOut else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            let rgba = makeSyntheticScreenPixels(width: width, height: height, seed: UInt32(100 + f))
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let dst = base.assumingMemoryBound(to: UInt8.self)
                let dstStride = CVPixelBufferGetBytesPerRow(pb)
                for y in 0..<height {
                    for x in 0..<width {
                        let sIdx = (y * width + x) * 4
                        let dIdx = y * dstStride + x * 4
                        // 32BGRA memory layout
                        dst[dIdx + 0] = rgba[sIdx + 2]
                        dst[dIdx + 1] = rgba[sIdx + 1]
                        dst[dIdx + 2] = rgba[sIdx + 0]
                        dst[dIdx + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            let pts = CMTime(value: Int64(f * 20), timescale: 600)
            _ = adaptor.append(pb, withPresentationTime: pts)
        }
        videoInput.markAsFinished()
        await writer.finishWriting()
    }

    static func decodeFirstAndLastFrameRGBA(url: URL) async throws -> (count: Int, first: [UInt8], last: [UInt8], w: Int, h: Int) {
        let asset = AVURLAsset(url: url)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            return (0, [], [], 0, 0)
        }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(out)
        reader.startReading()

        var count = 0
        var first: [UInt8] = []
        var last: [UInt8] = []
        var fw = 0, fh = 0
        while let sample = out.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let w = CVPixelBufferGetWidth(pb)
                let h = CVPixelBufferGetHeight(pb)
                fw = w; fh = h
                var rgba = [UInt8](repeating: 255, count: w * h * 4)
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let src = base.assumingMemoryBound(to: UInt8.self)
                    let stride = CVPixelBufferGetBytesPerRow(pb)
                    for y in 0..<h {
                        for x in 0..<w {
                            let sIdx = y * stride + x * 4
                            let dIdx = (y * w + x) * 4
                            rgba[dIdx + 0] = src[sIdx + 2]
                            rgba[dIdx + 1] = src[sIdx + 1]
                            rgba[dIdx + 2] = src[sIdx + 0]
                            rgba[dIdx + 3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                if count == 0 { first = rgba }
                last = rgba
                count += 1
            }
        }
        return (count, first, last, fw, fh)
    }

    static func testLivePhotoMoviePipelineAndMetadata() async {
        let tmpDir = FileManager.default.temporaryDirectory
        let srcURL = tmpDir.appendingPathComponent("sc_test_src_\(UUID().uuidString).mov")
        let targetID = "ALIGN-LIVE-PAIR-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: srcURL) }

        do {
            try await writeSyntheticLivePhotoMovie(url: srcURL, width: 320, height: 240, frameCount: 10, contentID: "ORIGINAL-ID")
            let cleanedURL = try await ScreenCleanLivePhotoEngine.shared.processLivePhotoMovie(
                sourceURL: srcURL,
                targetAssetIdentifier: targetID,
                config: ScreenCleanProcessingConfig(iso: 800)
            )
            defer { try? FileManager.default.removeItem(at: cleanedURL) }

            let extractedID = await ScreenCleanLivePhotoEngine.extractAssetIdentifier(fromMovieURL: cleanedURL)
            check(extractedID == targetID, "Output Live Photo .mov preserves exact paired content.identifier")

            let outAsset = AVURLAsset(url: cleanedURL)
            let metaTracks = (try? await outAsset.loadTracks(withMediaType: .metadata)) ?? []
            var hasStillImageTime = false
            for mTrack in metaTracks {
                let descs = (try? await mTrack.load(.formatDescriptions)) ?? []
                for d in descs {
                    if let ids = CMMetadataFormatDescriptionGetIdentifiers(d) as? [String],
                       ids.contains(where: { $0.contains("still-image-time") }) {
                        hasStillImageTime = true
                    }
                }
            }
            check(hasStillImageTime, "Output Live Photo .mov preserves com.apple.quicktime.still-image-time track")

            let srcDecoded = try await decodeFirstAndLastFrameRGBA(url: srcURL)
            let outDecoded = try await decodeFirstAndLastFrameRGBA(url: cleanedURL)
            check(outDecoded.count == 10 && outDecoded.w == 320 && outDecoded.h == 240, "Output .mov preserves exact frame count (10) & dimensions (320x240)")

            let screenRect = (x0: 20, y0: 20, x1: 140, y1: 220)
            let srcStats = regionStats(rgba: srcDecoded.last, width: 320, rect: screenRect)
            let outStats = regionStats(rgba: outDecoded.last, width: 320, rect: screenRect)
            let movLumaDrop = 1.0 - (outStats.lumaStd / max(1e-6, srcStats.lumaStd))
            let movChromaDrop = 1.0 - (outStats.chromaEnergy / max(1e-6, srcStats.chromaEnergy))
            print(String(format: "  [Metric] Live .mov frame 9 lumaStd: %.4f -> %.4f (drop %.1f%%)", srcStats.lumaStd, outStats.lumaStd, movLumaDrop * 100))
            print(String(format: "  [Metric] Live .mov frame 9 chroma:  %.4f -> %.4f (drop %.1f%%)", srcStats.chromaEnergy, outStats.chromaEnergy, movChromaDrop * 100))

            check(movLumaDrop >= 0.45, "Live Photo .mov temporal+spatial luma noise/grid dropped >= 45%")
            check(movChromaDrop >= 0.55, "Live Photo .mov rainbow moire dropped >= 55%")

            // Check R/B channel fidelity on BGRA video round-trip (catches any BGRA double-swap bug!)
            let redBadge = regionStats(rgba: outDecoded.last, width: 320, rect: (x0: 192, y0: 158, x1: 224, y1: 192))
            let blueBadge = regionStats(rgba: outDecoded.last, width: 320, rect: (x0: 258, y0: 158, x1: 290, y1: 192))
            check(redBadge.meanR > redBadge.meanB + 0.45, "Live Photo .mov red badge stays red (exact BGRA fidelity)")
            check(blueBadge.meanB > blueBadge.meanR + 0.45, "Live Photo .mov blue badge stays blue (exact BGRA fidelity)")
        } catch {
            check(false, "processLivePhotoMovie threw error: \(error)")
        }
    }
}
