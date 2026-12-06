//
//  NativeAIEditCompositorBridge.swift
//  AISmartFramingCamera
//
//  Zero-bridging-header C-ABI Swift bindings + safe CoreGraphics helpers for
//  NativeAIEditCompositor.cpp (Smart Context Crop + 5-Layer Surgical Registration
//  & 4-Level Multi-Band Laplacian Pyramid Compositing).
//

import Foundation
import CoreGraphics

// MARK: - C-ABI Layout-Exact Structs

@frozen
public struct NAECSmartCropPlanC: Sendable, Equatable {
    public var cropX: Int32
    public var cropY: Int32
    public var cropW: Int32
    public var cropH: Int32
    public var sendW: Int32
    public var sendH: Int32
    public var maskCoverageFrac: Float
    public var maskCenterNormX: Float
    public var maskCenterNormY: Float

    public static let zero = NAECSmartCropPlanC(
        cropX: 0, cropY: 0, cropW: 0, cropH: 0,
        sendW: 0, sendH: 0, maskCoverageFrac: 0,
        maskCenterNormX: 0.5, maskCenterNormY: 0.5
    )

    public var cropRectPx: CGRect {
        CGRect(x: Int(cropX), y: Int(cropY), width: Int(cropW), height: Int(cropH))
    }
}

@frozen
public struct NAECCompositeParamsC: Sendable {
    public var minRingNCC: Float
    public var maxShiftFrac: Float
    public var maxScaleDeviation: Float
    public var featherRadiusPx: Int32
    public var enableAlignment: Int32
    public var enableColorMatch: Int32
    public var enableGrainMatch: Int32
    public var isEraseMode: Int32

    public init(
        minRingNCC: Float = 0.40,
        maxShiftFrac: Float = 0.08,
        maxScaleDeviation: Float = 0.12,
        featherRadiusPx: Int32 = 0,
        enableAlignment: Bool = true,
        enableColorMatch: Bool = true,
        enableGrainMatch: Bool = true,
        isEraseMode: Bool = false
    ) {
        self.minRingNCC = minRingNCC
        self.maxShiftFrac = maxShiftFrac
        self.maxScaleDeviation = maxScaleDeviation
        self.featherRadiusPx = featherRadiusPx
        self.enableAlignment = enableAlignment ? 1 : 0
        self.enableColorMatch = enableColorMatch ? 1 : 0
        self.enableGrainMatch = enableGrainMatch ? 1 : 0
        self.isEraseMode = isEraseMode ? 1 : 0
    }
}

@frozen
public struct NAECDiagnosticsC: Sendable, Equatable {
    public var ringNCC: Float
    public var shiftX: Float
    public var shiftY: Float
    public var scaleX: Float
    public var scaleY: Float
    public var boundaryColorDeltaY: Float
    public var passedGate: Int32
    public var elapsedMs: Float

    public static let zero = NAECDiagnosticsC(
        ringNCC: 0, shiftX: 0, shiftY: 0,
        scaleX: 1, scaleY: 1, boundaryColorDeltaY: 0,
        passedGate: 0, elapsedMs: 0
    )
}

@frozen
public struct NAECInsideMaskMetricsC: Sendable, Equatable {
    public var insideNCC: Float
    public var insideMAD: Float
    public var insideP90Diff: Float
    public var origInsideStd: Float
    public var didNotErase: Int32

    public static let zero = NAECInsideMaskMetricsC(
        insideNCC: 0, insideMAD: 0, insideP90Diff: 0,
        origInsideStd: 0, didNotErase: 0
    )
}

// MARK: - @_silgen_name Declarations (NativeAIEditCompositor.cpp)

@_silgen_name("naec_compute_smart_crop")
public func naec_compute_smart_crop(
    _ maskAlpha: UnsafePointer<UInt8>,
    _ imgWidth: Int32,
    _ imgHeight: Int32,
    _ maskStride: Int32,
    _ maxAISide: Int32,
    _ outPlan: UnsafeMutablePointer<NAECSmartCropPlanC>
) -> Int32

@_silgen_name("naec_align_and_composite_patch_bgra")
public func naec_align_and_composite_patch_bgra(
    _ origCropBGRA: UnsafePointer<UInt8>,
    _ cropWidth: Int32,
    _ cropHeight: Int32,
    _ origStride: Int32,
    _ maskAlpha: UnsafePointer<UInt8>,
    _ maskStride: Int32,
    _ aiResultBGRA: UnsafePointer<UInt8>,
    _ aiWidth: Int32,
    _ aiHeight: Int32,
    _ aiStride: Int32,
    _ params: UnsafePointer<NAECCompositeParamsC>,
    _ dstCropBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32,
    _ outDiag: UnsafeMutablePointer<NAECDiagnosticsC>?
) -> Int32

@_silgen_name("naec_prefill_erase_hole_bgra")
public func naec_prefill_erase_hole_bgra(
    _ origCropBGRA: UnsafePointer<UInt8>,
    _ cropWidth: Int32,
    _ cropHeight: Int32,
    _ origStride: Int32,
    _ maskAlpha: UnsafePointer<UInt8>,
    _ maskStride: Int32,
    _ dilatePx: Int32,
    _ dstCropBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32
) -> Int32

@_silgen_name("naec_measure_inside_mask_change_bgra")
public func naec_measure_inside_mask_change_bgra(
    _ origCropBGRA: UnsafePointer<UInt8>,
    _ editedCropBGRA: UnsafePointer<UInt8>,
    _ cropWidth: Int32,
    _ cropHeight: Int32,
    _ origStride: Int32,
    _ editedStride: Int32,
    _ maskAlpha: UnsafePointer<UInt8>,
    _ maskStride: Int32,
    _ outMetrics: UnsafeMutablePointer<NAECInsideMaskMetricsC>
) -> Int32

// MARK: - High-Level Swift Bridge for Darkroom AI Brush Erase & Edit

public enum NativeAIEditCompositorBridge {
    private static let bgraBitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    public struct PreparedBrushEditJob: @unchecked Sendable {
        public let plan: NAECSmartCropPlanC
        public let fullResCropCG: CGImage
        public let cropMaskAlpha: Data
        public let sendCleanCropCG: CGImage
        public let sendMaskGuideCG: CGImage
        /// Compact crop with translucent red mask + bright red outline so Vision LLM sees BOTH object & exact selection.
        public let sendVisionGuideCG: CGImage
        /// Harmonic boundary-diffused pre-erased crop where the masked object is ALREADY physically eliminated.
        public let sendPrefilledEraseCG: CGImage
    }

    /// Rasterizes normalized `[PhotoAIBrushStroke]` (top-left origin) into an 8-bit grayscale mask buffer
    /// where row 0 is the TOP row of the image (0 = keep original, 255 = edit region).
    public static func rasterizeMaskAlpha(
        strokes: [PhotoAIBrushStroke],
        width: Int,
        height: Int
    ) -> Data? {
        guard width >= 16, height >= 16, !strokes.isEmpty else { return nil }
        var maskData = Data(count: width * height)
        let graySpace = CGColorSpaceCreateDeviceGray()

        let drewOK = maskData.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: graySpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }

            // Flip CTM so y=0 corresponds to the TOP of the photo (matching SwiftUI stroke points 1:1)
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1.0, y: -1.0)
            ctx.setFillColor(gray: 0.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let shortSide = CGFloat(min(width, height))

            for stroke in strokes where !stroke.points.isEmpty {
                let diameter = max(4.0, stroke.normalizedRadius * 2.0 * shortSide)
                let colorVal: CGFloat = stroke.isEraser ? 0.0 : 1.0
                ctx.setStrokeColor(gray: colorVal, alpha: 1.0)
                ctx.setFillColor(gray: colorVal, alpha: 1.0)
                ctx.setLineWidth(diameter)

                if stroke.points.count == 1 {
                    let pt = CGPoint(x: stroke.points[0].x * CGFloat(width), y: stroke.points[0].y * CGFloat(height))
                    let r = diameter * 0.5
                    ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: diameter, height: diameter))
                } else {
                    ctx.beginPath()
                    let first = CGPoint(x: stroke.points[0].x * CGFloat(width), y: stroke.points[0].y * CGFloat(height))
                    ctx.move(to: first)
                    for i in 1..<stroke.points.count {
                        let prev = CGPoint(x: stroke.points[i - 1].x * CGFloat(width), y: stroke.points[i - 1].y * CGFloat(height))
                        let curr = CGPoint(x: stroke.points[i].x * CGFloat(width), y: stroke.points[i].y * CGFloat(height))
                        let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                        ctx.addQuadCurve(to: mid, control: prev)
                    }
                    if let lastRaw = stroke.points.last {
                        ctx.addLine(to: CGPoint(x: lastRaw.x * CGFloat(width), y: lastRaw.y * CGFloat(height)))
                    }
                    ctx.strokePath()
                }
            }
            return true
        }

        return drewOK ? maskData : nil
    }

    /// Prepares a compact Context-Aware Smart Crop + binary mask guide image ready to send to AI.
    /// Operates strictly on the local crop so 48MP photos stay fast and well within iPhone XS RAM.
    public static func prepareSmartCropJob(
        sourceImage: CGImage,
        strokes: [PhotoAIBrushStroke],
        maxAISide: Int = 1024
    ) -> PreparedBrushEditJob? {
        let imgW = sourceImage.width
        let imgH = sourceImage.height
        guard imgW >= 16, imgH >= 16 else { return nil }

        // Compute smart crop plan on a lightweight <= 1024px mask grid first (avoids allocating a 48MB mask!)
        let planMax = 1024
        let longest = max(imgW, imgH)
        let planScale: CGFloat = longest > planMax ? (CGFloat(planMax) / CGFloat(longest)) : 1.0
        let maskPlanW = max(16, Int((CGFloat(imgW) * planScale).rounded()))
        let maskPlanH = max(16, Int((CGFloat(imgH) * planScale).rounded()))

        guard let planMaskData = rasterizeMaskAlpha(strokes: strokes, width: maskPlanW, height: maskPlanH) else {
            return nil
        }

        var smallPlan = NAECSmartCropPlanC.zero
        let okPlan: Int32 = planMaskData.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return naec_compute_smart_crop(
                ptr,
                Int32(maskPlanW),
                Int32(maskPlanH),
                Int32(maskPlanW),
                Int32(maxAISide),
                &smallPlan
            )
        }
        guard okPlan == 1, smallPlan.cropW >= 16, smallPlan.cropH >= 16 else { return nil }

        // Map crop rect cleanly back to full-resolution source pixel coordinates
        let invScaleX = CGFloat(imgW) / CGFloat(maskPlanW)
        let invScaleY = CGFloat(imgH) / CGFloat(maskPlanH)
        let fullX = max(0, min(imgW - 16, Int((CGFloat(smallPlan.cropX) * invScaleX).rounded(.down))))
        let fullY = max(0, min(imgH - 16, Int((CGFloat(smallPlan.cropY) * invScaleY).rounded(.down))))
        let fullW = max(16, min(imgW - fullX, Int((CGFloat(smallPlan.cropW) * invScaleX).rounded(.up))))
        let fullH = max(16, min(imgH - fullY, Int((CGFloat(smallPlan.cropH) * invScaleY).rounded(.up))))

        // Cap full-res crop working dimension to 2048px per side on extreme 48MP whole-image brush selections
        // (keeps peak RAM < 24MB on iPhone XS; small/medium masks remain 100% native 1:1 sensor pixels!)
        let fullCropRect = CGRect(x: fullX, y: fullY, width: fullW, height: fullH)
        guard let rawFullCrop = sourceImage.cropping(to: fullCropRect) else { return nil }

        // Re-map strokes into crop-local normalized coordinates [0, 1] x [0, 1]
        let cropNormX = CGFloat(fullX) / CGFloat(imgW)
        let cropNormY = CGFloat(fullY) / CGFloat(imgH)
        let cropNormW = CGFloat(fullW) / CGFloat(imgW)
        let cropNormH = CGFloat(fullH) / CGFloat(imgH)
        let shortRatio = CGFloat(min(imgW, imgH)) / CGFloat(max(1, min(fullW, fullH)))

        let localStrokes: [PhotoAIBrushStroke] = strokes.map { s in
            let localPts = s.points.map { pt in
                CGPoint(
                    x: (pt.x - cropNormX) / max(1e-5, cropNormW),
                    y: (pt.y - cropNormY) / max(1e-5, cropNormH)
                )
            }
            return PhotoAIBrushStroke(
                id: s.id,
                points: localPts,
                normalizedRadius: min(0.45, s.normalizedRadius * shortRatio),
                isEraser: s.isEraser
            )
        }

        // Work resolution for surgical compositing (native 1:1 up to 2048px max side)
        let workMax = 2048
        let cropLongest = max(fullW, fullH)
        let workCropCG: CGImage
        if cropLongest > workMax {
            let s = CGFloat(workMax) / CGFloat(cropLongest)
            let tw = max(16, Int((CGFloat(fullW) * s).rounded()))
            let th = max(16, Int((CGFloat(fullH) * s).rounded()))
            workCropCG = resizeCGImage(rawFullCrop, width: tw, height: th) ?? rawFullCrop
        } else {
            workCropCG = rawFullCrop
        }

        guard let workMaskData = rasterizeMaskAlpha(strokes: localStrokes, width: workCropCG.width, height: workCropCG.height) else {
            return nil
        }

        let sendW = Int(smallPlan.sendW)
        let sendH = Int(smallPlan.sendH)
        guard let sendCleanCG = resizeCGImage(workCropCG, width: sendW, height: sendH),
              let sendMaskData = rasterizeMaskAlpha(strokes: localStrokes, width: sendW, height: sendH),
              let sendMaskCG = makeRGBMaskGuideCGImage(fromAlpha: sendMaskData, width: sendW, height: sendH) else {
            return nil
        }

        // Build translucent-red visual guide for fast Vision semantic grounding (<= 384px)
        let visionGuideCG = makeRedOverlayGuideCGImage(from: sendCleanCG, maskAlpha: sendMaskData) ?? sendCleanCG
        // Build harmonic pre-erased input crop (C++20 coarse-to-fine Laplacian boundary fill, ~3ms)
        let prefilledEraseCG = makeHarmonicPrefillCGImage(from: sendCleanCG, maskAlpha: sendMaskData) ?? sendCleanCG

        let fullPlan = NAECSmartCropPlanC(
            cropX: Int32(fullX),
            cropY: Int32(fullY),
            cropW: Int32(fullW),
            cropH: Int32(fullH),
            sendW: Int32(sendW),
            sendH: Int32(sendH),
            maskCoverageFrac: smallPlan.maskCoverageFrac,
            maskCenterNormX: smallPlan.maskCenterNormX,
            maskCenterNormY: smallPlan.maskCenterNormY
        )

        return PreparedBrushEditJob(
            plan: fullPlan,
            fullResCropCG: workCropCG,
            cropMaskAlpha: workMaskData,
            sendCleanCropCG: sendCleanCG,
            sendMaskGuideCG: sendMaskCG,
            sendVisionGuideCG: visionGuideCG,
            sendPrefilledEraseCG: prefilledEraseCG
        )
    }

    /// Runs the 5-Layer C++20 Surgical Registration & 4-Level Multi-Band Laplacian Pyramid Compositor.
    public static func alignAndCompositePatch(
        job: PreparedBrushEditJob,
        aiReturnedImage: CGImage,
        isEraseMode: Bool
    ) -> (patchImage: CGImage, diagnostics: NAECDiagnosticsC)? {
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: job.fullResCropCG)
        let cropW = job.fullResCropCG.width
        let cropH = job.fullResCropCG.height
        guard let origBGRA = extractTightBGRA(from: job.fullResCropCG, colorSpace: cs),
              let aiBGRA = extractTightBGRA(from: aiReturnedImage, colorSpace: cs) else {
            return nil
        }

        let dstStride = cropW * 4
        var dstData = Data(count: dstStride * cropH)
        var params = NAECCompositeParamsC(
            minRingNCC: 0.38,
            maxShiftFrac: 0.08,
            maxScaleDeviation: 0.12,
            featherRadiusPx: 0,
            enableAlignment: true,
            enableColorMatch: true,
            enableGrainMatch: true,
            isEraseMode: isEraseMode
        )
        var diag = NAECDiagnosticsC.zero

        let ok: Int32 = origBGRA.withUnsafeBytes { origRaw in
            job.cropMaskAlpha.withUnsafeBytes { maskRaw in
                aiBGRA.withUnsafeBytes { aiRaw in
                    dstData.withUnsafeMutableBytes { dstRaw in
                        guard let oPtr = origRaw.bindMemory(to: UInt8.self).baseAddress,
                              let mPtr = maskRaw.bindMemory(to: UInt8.self).baseAddress,
                              let aPtr = aiRaw.bindMemory(to: UInt8.self).baseAddress,
                              let dPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                            return 0
                        }
                        return naec_align_and_composite_patch_bgra(
                            oPtr,
                            Int32(cropW),
                            Int32(cropH),
                            Int32(cropW * 4),
                            mPtr,
                            Int32(cropW),
                            aPtr,
                            Int32(aiReturnedImage.width),
                            Int32(aiReturnedImage.height),
                            Int32(aiReturnedImage.width * 4),
                            &params,
                            dPtr,
                            Int32(dstStride),
                            &diag
                        )
                    }
                }
            }
        }

        guard ok == 1,
              let provider = CGDataProvider(data: dstData as CFData),
              let outCG = CGImage(
                width: cropW,
                height: cropH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: dstStride,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        return (outCG, diag)
    }

    /// Measures objective pixel difference strictly inside the user's brush mask between original crop
    /// and a composited AI patch to catch AI no-op responses where the object stayed un-erased.
    public static func measureInsideMaskChange(
        job: PreparedBrushEditJob,
        compositedPatch: CGImage
    ) -> NAECInsideMaskMetricsC? {
        let cropW = job.fullResCropCG.width
        let cropH = job.fullResCropCG.height
        guard compositedPatch.width == cropW, compositedPatch.height == cropH else { return nil }
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: job.fullResCropCG)
        guard let origBGRA = extractTightBGRA(from: job.fullResCropCG, colorSpace: cs),
              let editBGRA = extractTightBGRA(from: compositedPatch, colorSpace: cs) else {
            return nil
        }
        var metrics = NAECInsideMaskMetricsC.zero
        let ok: Int32 = origBGRA.withUnsafeBytes { oRaw in
            editBGRA.withUnsafeBytes { eRaw in
                job.cropMaskAlpha.withUnsafeBytes { mRaw in
                    guard let oPtr = oRaw.bindMemory(to: UInt8.self).baseAddress,
                          let ePtr = eRaw.bindMemory(to: UInt8.self).baseAddress,
                          let mPtr = mRaw.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return naec_measure_inside_mask_change_bgra(
                        oPtr,
                        ePtr,
                        Int32(cropW),
                        Int32(cropH),
                        Int32(cropW * 4),
                        Int32(cropW * 4),
                        mPtr,
                        Int32(cropW),
                        &metrics
                    )
                }
            }
        }
        return ok == 1 ? metrics : nil
    }

    /// Stamps an ordered array of lightweight `PhotoAIEditPatch` layers onto any target resolution
    /// (1440px interactive proxy OR full 12MP/48MP export CGImage) in exact top-left pixel coordinates.
    public static func applyPatches(
        _ patches: [PhotoAIEditPatch],
        onto baseImage: CGImage
    ) -> CGImage {
        guard !patches.isEmpty else { return baseImage }
        let dstW = baseImage.width
        let dstH = baseImage.height
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: baseImage)
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: cs,
            bitmapInfo: bgraBitmapInfo
        ) else {
            return baseImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))

        for patch in patches {
            guard patch.targetPhotoSize.width > 1, patch.targetPhotoSize.height > 1 else { continue }
            let sx = CGFloat(dstW) / patch.targetPhotoSize.width
            let sy = CGFloat(dstH) / patch.targetPhotoSize.height
            let rectTopLeft = CGRect(
                x: patch.cropRectPx.origin.x * sx,
                y: patch.cropRectPx.origin.y * sy,
                width: patch.cropRectPx.width * sx,
                height: patch.cropRectPx.height * sy
            )
            // Convert top-left rect to CGContext bottom-left origin
            let drawRect = CGRect(
                x: rectTopLeft.origin.x,
                y: CGFloat(dstH) - rectTopLeft.origin.y - rectTopLeft.height,
                width: rectTopLeft.width,
                height: rectTopLeft.height
            )
            ctx.draw(patch.patchImage, in: drawRect)
        }
        return ctx.makeImage() ?? baseImage
    }

    // MARK: - Private CoreGraphics Utilities

    private static func extractTightBGRA(from image: CGImage, colorSpace: CGColorSpace) -> Data? {
        let w = image.width
        let h = image.height
        let stride = w * 4
        var data = Data(count: stride * h)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: stride,
                    space: colorSpace,
                    bitmapInfo: bgraBitmapInfo
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    private static func resizeCGImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: bgraBitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func makeRGBMaskGuideCGImage(fromAlpha alpha: Data, width: Int, height: Int) -> CGImage? {
        let stride = width * 4
        var bgra = Data(count: stride * height)
        alpha.withUnsafeBytes { srcRaw in
            bgra.withUnsafeMutableBytes { dstRaw in
                guard let sPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                let count = width * height
                for i in 0..<count {
                    let v: UInt8 = sPtr[i] > 16 ? 255 : 0
                    let p = i * 4
                    dPtr[p + 0] = v
                    dPtr[p + 1] = v
                    dPtr[p + 2] = v
                    dPtr[p + 3] = 255
                }
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: bgra as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: stride,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func makeHarmonicPrefillCGImage(from cleanCG: CGImage, maskAlpha: Data) -> CGImage? {
        let w = cleanCG.width
        let h = cleanCG.height
        guard maskAlpha.count == w * h else { return nil }
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: cleanCG)
        guard let srcBGRA = extractTightBGRA(from: cleanCG, colorSpace: cs) else { return nil }
        let stride = w * 4
        var dstBGRA = Data(count: stride * h)
        let ok: Int32 = srcBGRA.withUnsafeBytes { sRaw in
            maskAlpha.withUnsafeBytes { mRaw in
                dstBGRA.withUnsafeMutableBytes { dRaw in
                    guard let sPtr = sRaw.bindMemory(to: UInt8.self).baseAddress,
                          let mPtr = mRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dPtr = dRaw.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return naec_prefill_erase_hole_bgra(
                        sPtr, Int32(w), Int32(h), Int32(stride),
                        mPtr, Int32(w),
                        0,
                        dPtr, Int32(stride)
                    )
                }
            }
        }
        guard ok == 1,
              let provider = CGDataProvider(data: dstBGRA as CFData) else {
            return nil
        }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: stride,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Creates a visual red-tinted overlay + crisp crimson border strictly around the painted brush mask
    /// so Stage 1 Vision LLM can see BOTH the exact object underneath and the exact brushed boundary.
    private static func makeRedOverlayGuideCGImage(from cleanCG: CGImage, maskAlpha: Data) -> CGImage? {
        let w = cleanCG.width
        let h = cleanCG.height
        guard maskAlpha.count == w * h else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard var bgra = extractTightBGRA(from: cleanCG, colorSpace: cs) else { return nil }
        let stride = w * 4
        let borderThickness = max(2, min(w, h) / 140)

        maskAlpha.withUnsafeBytes { mRaw in
            bgra.withUnsafeMutableBytes { dstRaw in
                guard let mPtr = mRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }

                for y in 0..<h {
                    let rowOff = y * w
                    for x in 0..<w {
                        let idx = rowOff + x
                        guard mPtr[idx] > 24 else { continue }
                        var isBorder = false
                        let yMin = max(0, y - borderThickness)
                        let yMax = min(h - 1, y + borderThickness)
                        let xMin = max(0, x - borderThickness)
                        let xMax = min(w - 1, x + borderThickness)
                        if mPtr[yMin * w + x] <= 24 || mPtr[yMax * w + x] <= 24 ||
                           mPtr[rowOff + xMin] <= 24 || mPtr[rowOff + xMax] <= 24 {
                            isBorder = true
                        }
                        let p = idx * 4
                        if isBorder {
                            dPtr[p + 0] = 44
                            dPtr[p + 1] = 24
                            dPtr[p + 2] = 255
                            dPtr[p + 3] = 255
                        } else {
                            // 34% translucent bright crimson tint (keeps object texture clearly readable!)
                            let ob = Float(dPtr[p + 0])
                            let og = Float(dPtr[p + 1])
                            let or = Float(dPtr[p + 2])
                            dPtr[p + 0] = UInt8(min(255, max(0, Int((ob * 0.66 + 48.0 * 0.34).rounded()))))
                            dPtr[p + 1] = UInt8(min(255, max(0, Int((og * 0.66 + 30.0 * 0.34).rounded()))))
                            dPtr[p + 2] = UInt8(min(255, max(0, Int((or * 0.66 + 255.0 * 0.34).rounded()))))
                            dPtr[p + 3] = 255
                        }
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: bgra as CFData),
              let fullGuide = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: stride,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }

        // Downsample to <= 384px for ultra-fast (~1.2s) Vision LLM semantic identification
        let longest = max(w, h)
        if longest > 384 {
            let s = CGFloat(384) / CGFloat(longest)
            let tw = max(32, Int((CGFloat(w) * s).rounded()))
            let th = max(32, Int((CGFloat(h) * s).rounded()))
            return resizeCGImage(fullGuide, width: tw, height: th) ?? fullGuide
        }
        return fullGuide
    }
}
