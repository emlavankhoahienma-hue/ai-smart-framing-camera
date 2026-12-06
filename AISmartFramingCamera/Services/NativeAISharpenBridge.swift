//
//  NativeAISharpenBridge.swift
//  AISmartFramingCamera
//
//  Zero-bridging-header C-ABI Swift bindings + safe RAII wrappers for NativeAISharpenCore.cpp:
//    1. nas_fuse_ai_detail_bgra    (Tier-1 Gemini Image-to-Image -> Full-Res Detail Fusion)
//    2. nas_optical_restore_bgra   (Tier-2 Gemini-Guided Tiled Optical Deconvolution & Restoration)
//    3. nas_reveal_*               (60 FPS Monochrome Optical Edge-Priority Reveal Compositor)
//
//  Preserves original Display P3 / sRGB colorSpace and avoids redundant full-res buffer copies.
//

import Foundation
import CoreGraphics

// MARK: - Blur Type Constants (Matches NASBlurType in NativeAISharpenCore.h)

public let NASBlurTypeNone: Int32 = 0
public let NASBlurTypeDefocus: Int32 = 1
public let NASBlurTypeMotion: Int32 = 2
public let NASBlurTypeSoftLens: Int32 = 3
public let NASBlurTypeMixed: Int32 = 4

// MARK: - C-ABI Layout-Exact Structs

@frozen
public struct NASNormBoxC: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float

    public static let zero = NASNormBoxC(x: 0, y: 0, w: 0, h: 0)

    public init(x: Float, y: Float, w: Float, h: Float) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

@frozen
public struct NASFusionParamsC: Sendable {
    public var detailStrength: Float
    public var hallucinationGateMinNCC: Float
    public var hallucinationGateFullNCC: Float
    public var maxLumaDelta: Float
    public var maxHaloOvershoot: Float
    public var noiseFloor: Float
    public var skinBoxCount: Int32
    public var skinBoxes: (NASNormBoxC, NASNormBoxC, NASNormBoxC, NASNormBoxC)

    public init(
        detailStrength: Float = 0.92,
        hallucinationGateMinNCC: Float = 0.36,
        hallucinationGateFullNCC: Float = 0.68,
        maxLumaDelta: Float = 0.16,
        maxHaloOvershoot: Float = 0.055,
        noiseFloor: Float = 0.014,
        skinBoxes: [NASNormBoxC] = []
    ) {
        self.detailStrength = detailStrength
        self.hallucinationGateMinNCC = hallucinationGateMinNCC
        self.hallucinationGateFullNCC = hallucinationGateFullNCC
        self.maxLumaDelta = maxLumaDelta
        self.maxHaloOvershoot = maxHaloOvershoot
        self.noiseFloor = noiseFloor
        self.skinBoxCount = Int32(min(skinBoxes.count, 4))
        self.skinBoxes = (
            skinBoxes.count > 0 ? skinBoxes[0] : .zero,
            skinBoxes.count > 1 ? skinBoxes[1] : .zero,
            skinBoxes.count > 2 ? skinBoxes[2] : .zero,
            skinBoxes.count > 3 ? skinBoxes[3] : .zero
        )
    }
}

@frozen
public struct NASRestoreParamsC: Sendable {
    public var blurType: Int32
    public var blurSeverity: Float
    public var defocusRadiusPx: Float
    public var motionAngleDeg: Float
    public var motionLengthPx: Float
    public var noiseLevel: Float
    public var detailGain: Float
    public var microContrast: Float
    public var hasSkin: Int32
    public var skinBoxCount: Int32
    public var skinBoxes: (NASNormBoxC, NASNormBoxC, NASNormBoxC, NASNormBoxC)
    public var focusBoxCount: Int32
    public var focusBoxes: (NASNormBoxC, NASNormBoxC, NASNormBoxC, NASNormBoxC)

    public init(
        blurType: Int32 = NASBlurTypeSoftLens,
        blurSeverity: Float = 0.35,
        defocusRadiusPx: Float = 0.85,
        motionAngleDeg: Float = 0.0,
        motionLengthPx: Float = 0.0,
        noiseLevel: Float = 0.20,
        detailGain: Float = 0.55,
        microContrast: Float = 0.30,
        hasSkin: Bool = false,
        skinBoxes: [NASNormBoxC] = [],
        focusBoxes: [NASNormBoxC] = []
    ) {
        self.blurType = blurType
        self.blurSeverity = blurSeverity
        self.defocusRadiusPx = defocusRadiusPx
        self.motionAngleDeg = motionAngleDeg
        self.motionLengthPx = motionLengthPx
        self.noiseLevel = noiseLevel
        self.detailGain = detailGain
        self.microContrast = microContrast
        self.hasSkin = hasSkin ? 1 : 0
        self.skinBoxCount = Int32(min(skinBoxes.count, 4))
        self.skinBoxes = (
            skinBoxes.count > 0 ? skinBoxes[0] : .zero,
            skinBoxes.count > 1 ? skinBoxes[1] : .zero,
            skinBoxes.count > 2 ? skinBoxes[2] : .zero,
            skinBoxes.count > 3 ? skinBoxes[3] : .zero
        )
        self.focusBoxCount = Int32(min(focusBoxes.count, 4))
        self.focusBoxes = (
            focusBoxes.count > 0 ? focusBoxes[0] : .zero,
            focusBoxes.count > 1 ? focusBoxes[1] : .zero,
            focusBoxes.count > 2 ? focusBoxes[2] : .zero,
            focusBoxes.count > 3 ? focusBoxes[3] : .zero
        )
    }
}

@frozen
public struct NASMetricsC: Sendable, Equatable {
    public var inputSharpness: Float
    public var outputSharpness: Float
    public var sharpnessGainRatio: Float
    public var meanCoherence: Float
    public var rejectedHallucinationFrac: Float
    public var meanChromaDrift: Float
    public var elapsedMs: Float

    public static let zero = NASMetricsC(
        inputSharpness: 0,
        outputSharpness: 0,
        sharpnessGainRatio: 1,
        meanCoherence: 1,
        rejectedHallucinationFrac: 0,
        meanChromaDrift: 0,
        elapsedMs: 0
    )
}

// MARK: - @_silgen_name Declarations (NativeAISharpenCore.cpp)

@_silgen_name("nas_fuse_ai_detail_bgra")
public func nas_fuse_ai_detail_bgra(
    _ origBGRA: UnsafePointer<UInt8>,
    _ origWidth: Int32,
    _ origHeight: Int32,
    _ origStride: Int32,
    _ aiBGRA: UnsafePointer<UInt8>,
    _ aiWidth: Int32,
    _ aiHeight: Int32,
    _ aiStride: Int32,
    _ params: UnsafePointer<NASFusionParamsC>,
    _ dstBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32,
    _ outMetrics: UnsafeMutablePointer<NASMetricsC>?
) -> Int32

@_silgen_name("nas_optical_restore_bgra")
public func nas_optical_restore_bgra(
    _ srcBGRA: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ srcStride: Int32,
    _ params: UnsafePointer<NASRestoreParamsC>,
    _ dstBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32,
    _ outMetrics: UnsafeMutablePointer<NASMetricsC>?
) -> Int32

@_silgen_name("nas_reveal_create")
public func nas_reveal_create(
    _ origBGRA: UnsafePointer<UInt8>,
    _ sharpBGRA: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ stride: Int32,
    _ focalX: Float,
    _ focalY: Float
) -> UnsafeMutableRawPointer?

@_silgen_name("nas_reveal_render_frame")
public func nas_reveal_render_frame(
    _ ctx: UnsafeRawPointer?,
    _ progress: Float,
    _ dstBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32
) -> Int32

@_silgen_name("nas_reveal_destroy")
public func nas_reveal_destroy(_ ctx: UnsafeMutableRawPointer?)

@_silgen_name("nas_mask_dust_create")
public func nas_mask_dust_create(
    _ origBGRA: UnsafePointer<UInt8>,
    _ maskAlpha: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ bgraStride: Int32,
    _ maskStride: Int32
) -> UnsafeMutableRawPointer?

@_silgen_name("nas_mask_dust_set_target")
public func nas_mask_dust_set_target(
    _ ctx: UnsafeMutableRawPointer?,
    _ editedBGRA: UnsafePointer<UInt8>,
    _ editedStride: Int32
) -> Int32

@_silgen_name("nas_mask_dust_render_waiting")
public func nas_mask_dust_render_waiting(
    _ ctx: UnsafeRawPointer?,
    _ timeSec: Float,
    _ dstBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32
) -> Int32

@_silgen_name("nas_mask_dust_render_resolve")
public func nas_mask_dust_render_resolve(
    _ ctx: UnsafeRawPointer?,
    _ progress: Float,
    _ timeSec: Float,
    _ dstBGRA: UnsafeMutablePointer<UInt8>,
    _ dstStride: Int32
) -> Int32

@_silgen_name("nas_mask_dust_destroy")
public func nas_mask_dust_destroy(_ ctx: UnsafeMutableRawPointer?)

// MARK: - High-Level Swift Bridge Helpers

public enum NativeAISharpenBridge {
    private static let bgraBitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    /// Preserves Display P3 or other RGB output-capable color spaces from the original iPhone capture.
    public static func preferredRGBColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb, cs.supportsOutput {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    private struct ExtractedBGRA {
        let data: Data
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let colorSpace: CGColorSpace
    }

    private static func extractBGRA(
        from image: CGImage,
        targetWidth: Int? = nil,
        targetHeight: Int? = nil,
        colorSpace: CGColorSpace? = nil,
        requireTightStride: Bool = false
    ) -> ExtractedBGRA? {
        let dstW = targetWidth ?? image.width
        let dstH = targetHeight ?? image.height
        guard dstW >= 8, dstH >= 8 else { return nil }
        let cs = colorSpace ?? preferredRGBColorSpace(for: image)

        // Fast zero-render path when source is already matching-dimension BGRA8 premultiplied/opaque
        if dstW == image.width,
           dstH == image.height,
           image.bitsPerComponent == 8,
           image.bitsPerPixel == 32,
           image.bitmapInfo.contains(.byteOrder32Little),
           (image.alphaInfo == .premultipliedFirst || image.alphaInfo == .noneSkipFirst),
           (!requireTightStride || image.bytesPerRow == dstW * 4),
           let provider = image.dataProvider,
           let cfData = provider.data {
            let stride = image.bytesPerRow
            let needed = stride * dstH
            if CFDataGetLength(cfData) >= needed {
                return ExtractedBGRA(
                    data: cfData as Data,
                    width: dstW,
                    height: dstH,
                    bytesPerRow: stride,
                    colorSpace: cs
                )
            }
        }

        let bytesPerRow = dstW * 4
        var buffer = Data(count: bytesPerRow * dstH)
        let drewOK = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            guard let ctx = CGContext(
                data: base,
                width: dstW,
                height: dstH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: cs,
                bitmapInfo: bgraBitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return true
        }
        guard drewOK else { return nil }
        return ExtractedBGRA(
            data: buffer,
            width: dstW,
            height: dstH,
            bytesPerRow: bytesPerRow,
            colorSpace: cs
        )
    }

    private static func makeCGImage(
        fromBGRA data: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Tier-1: Fuse AI-sharpened detail (typically ~1K) onto full-resolution original CGImage.
    public static func fuseAIDetail(
        original: CGImage,
        aiEnhanced: CGImage,
        params: NASFusionParamsC = NASFusionParamsC()
    ) -> (image: CGImage, metrics: NASMetricsC)? {
        let cs = preferredRGBColorSpace(for: original)
        guard let origBuf = extractBGRA(from: original, colorSpace: cs),
              let aiBuf = extractBGRA(from: aiEnhanced, colorSpace: cs) else {
            return nil
        }

        let dstStride = origBuf.width * 4
        var dstData = Data(count: dstStride * origBuf.height)
        var localParams = params
        var metrics = NASMetricsC.zero

        let status: Int32 = origBuf.data.withUnsafeBytes { origRaw in
            aiBuf.data.withUnsafeBytes { aiRaw in
                dstData.withUnsafeMutableBytes { dstRaw in
                    guard let origPtr = origRaw.bindMemory(to: UInt8.self).baseAddress,
                          let aiPtr = aiRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return nas_fuse_ai_detail_bgra(
                        origPtr,
                        Int32(origBuf.width),
                        Int32(origBuf.height),
                        Int32(origBuf.bytesPerRow),
                        aiPtr,
                        Int32(aiBuf.width),
                        Int32(aiBuf.height),
                        Int32(aiBuf.bytesPerRow),
                        &localParams,
                        dstPtr,
                        Int32(dstStride),
                        &metrics
                    )
                }
            }
        }

        guard status == 1,
              let outCG = makeCGImage(
                fromBGRA: dstData,
                width: origBuf.width,
                height: origBuf.height,
                bytesPerRow: dstStride,
                colorSpace: cs
              ) else {
            return nil
        }
        return (outCG, metrics)
    }

    /// Tier-2: Gemini-guided tiled C++20 optical deconvolution & multi-scale restoration.
    public static func opticalRestore(
        original: CGImage,
        params: NASRestoreParamsC
    ) -> (image: CGImage, metrics: NASMetricsC)? {
        let cs = preferredRGBColorSpace(for: original)
        guard let srcBuf = extractBGRA(from: original, colorSpace: cs) else {
            return nil
        }

        let dstStride = srcBuf.width * 4
        var dstData = Data(count: dstStride * srcBuf.height)
        var localParams = params
        var metrics = NASMetricsC.zero

        let status: Int32 = srcBuf.data.withUnsafeBytes { srcRaw in
            dstData.withUnsafeMutableBytes { dstRaw in
                guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return nas_optical_restore_bgra(
                    srcPtr,
                    Int32(srcBuf.width),
                    Int32(srcBuf.height),
                    Int32(srcBuf.bytesPerRow),
                    &localParams,
                    dstPtr,
                    Int32(dstStride),
                    &metrics
                )
            }
        }

        guard status == 1,
              let outCG = makeCGImage(
                fromBGRA: dstData,
                width: srcBuf.width,
                height: srcBuf.height,
                bytesPerRow: dstStride,
                colorSpace: cs
              ) else {
            return nil
        }
        return (outCG, metrics)
    }

    // Internal helper exposed for NativeOpticalRevealSession
    fileprivate static func extractMatchingRevealPair(
        original: CGImage,
        sharpened: CGImage,
        maxSide: Int
    ) -> (orig: Data, sharp: Data, width: Int, height: Int, stride: Int, colorSpace: CGColorSpace)? {
        let cs = preferredRGBColorSpace(for: sharpened)
        let srcW = original.width
        let srcH = original.height
        guard srcW >= 8, srcH >= 8 else { return nil }

        let longest = max(srcW, srcH)
        let targetW: Int
        let targetH: Int
        if longest > maxSide {
            let scale = Double(maxSide) / Double(longest)
            targetW = max(8, Int((Double(srcW) * scale).rounded()))
            targetH = max(8, Int((Double(srcH) * scale).rounded()))
        } else {
            targetW = srcW
            targetH = srcH
        }

        guard let o = extractBGRA(from: original, targetWidth: targetW, targetHeight: targetH, colorSpace: cs, requireTightStride: true),
              let s = extractBGRA(from: sharpened, targetWidth: targetW, targetHeight: targetH, colorSpace: cs, requireTightStride: true),
              o.bytesPerRow == s.bytesPerRow else {
            return nil
        }
        return (o.data, s.data, targetW, targetH, o.bytesPerRow, cs)
    }
}

// MARK: - RAII 60 FPS Monochrome Optical Reveal Session

public final class NativeOpticalRevealSession {
    private var handle: UnsafeMutableRawPointer?
    public let width: Int
    public let height: Int
    private let rowBytes: Int
    private let colorSpace: CGColorSpace
    private static let bgraBitmapInfo = CGBitmapInfo(
        rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    public init?(
        original: CGImage,
        sharpened: CGImage,
        focalPoint: CGPoint = CGPoint(x: 0.5, y: 0.45),
        maxProxySide: Int = 1080
    ) {
        guard let pair = NativeAISharpenBridge.extractMatchingRevealPair(
            original: original,
            sharpened: sharpened,
            maxSide: maxProxySide
        ) else {
            return nil
        }

        let createdHandle: UnsafeMutableRawPointer? = pair.orig.withUnsafeBytes { origRaw in
            pair.sharp.withUnsafeBytes { sharpRaw in
                guard let oPtr = origRaw.bindMemory(to: UInt8.self).baseAddress,
                      let sPtr = sharpRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return nil
                }
                return nas_reveal_create(
                    oPtr,
                    sPtr,
                    Int32(pair.width),
                    Int32(pair.height),
                    Int32(pair.stride),
                    Float(focalPoint.x),
                    Float(focalPoint.y)
                )
            }
        }

        guard let createdHandle else { return nil }
        self.handle = createdHandle
        self.width = pair.width
        self.height = pair.height
        self.rowBytes = pair.width * 4
        self.colorSpace = pair.colorSpace
    }

    public func renderFrame(progress: Float) -> CGImage? {
        guard let handle else { return nil }
        var frameData = Data(count: rowBytes * height)
        let ok: Int32 = frameData.withUnsafeMutableBytes { rawBuf in
            guard let dstPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return nas_reveal_render_frame(handle, progress, dstPtr, Int32(rowBytes))
        }
        guard ok == 1, let provider = CGDataProvider(data: frameData as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: Self.bgraBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func invalidate() {
        if let h = handle {
            nas_reveal_destroy(h)
            handle = nil
        }
    }

    deinit {
        invalidate()
    }
}

// MARK: - RAII 60 FPS Monochrome Dust-to-Focus Dissolve Session (AI Brush Erase / Edit)

public final class NativeMaskDustSession {
    private var handle: UnsafeMutableRawPointer?
    public let width: Int
    public let height: Int
    private let rowBytes: Int
    private let colorSpace: CGColorSpace
    private static let bgraBitmapInfo = CGBitmapInfo(
        rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    public init?(
        original: CGImage,
        maskAlpha: Data,
        maskWidth: Int,
        maskHeight: Int
    ) {
        guard maskWidth >= 8, maskHeight >= 8, maskAlpha.count >= maskWidth * maskHeight else {
            return nil
        }
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: original)
        let rowBytes = maskWidth * 4
        var origBuf = Data(count: rowBytes * maskHeight)
        let okDraw = origBuf.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: maskWidth,
                    height: maskHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: rowBytes,
                    space: cs,
                    bitmapInfo: Self.bgraBitmapInfo.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(original, in: CGRect(x: 0, y: 0, width: maskWidth, height: maskHeight))
            return true
        }
        guard okDraw else { return nil }

        let created: UnsafeMutableRawPointer? = origBuf.withUnsafeBytes { oRaw in
            maskAlpha.withUnsafeBytes { mRaw in
                guard let oPtr = oRaw.bindMemory(to: UInt8.self).baseAddress,
                      let mPtr = mRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return nil
                }
                return nas_mask_dust_create(
                    oPtr,
                    mPtr,
                    Int32(maskWidth),
                    Int32(maskHeight),
                    Int32(rowBytes),
                    Int32(maskWidth)
                )
            }
        }
        guard let created else { return nil }
        self.handle = created
        self.width = maskWidth
        self.height = maskHeight
        self.rowBytes = rowBytes
        self.colorSpace = cs
    }

    @discardableResult
    public func setTargetImage(_ edited: CGImage) -> Bool {
        guard let handle else { return false }
        var editedBuf = Data(count: rowBytes * height)
        let okDraw = editedBuf.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: rowBytes,
                    space: colorSpace,
                    bitmapInfo: Self.bgraBitmapInfo.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(edited, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard okDraw else { return false }
        return editedBuf.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            return nas_mask_dust_set_target(handle, ptr, Int32(rowBytes)) == 1
        }
    }

    public func renderWaitingFrame(timeSec: Float) -> CGImage? {
        guard let handle else { return nil }
        var frameData = Data(count: rowBytes * height)
        let ok: Int32 = frameData.withUnsafeMutableBytes { raw in
            guard let dst = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return nas_mask_dust_render_waiting(handle, timeSec, dst, Int32(rowBytes))
        }
        guard ok == 1, let provider = CGDataProvider(data: frameData as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: Self.bgraBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func renderResolveFrame(progress: Float, timeSec: Float) -> CGImage? {
        guard let handle else { return nil }
        var frameData = Data(count: rowBytes * height)
        let ok: Int32 = frameData.withUnsafeMutableBytes { raw in
            guard let dst = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return nas_mask_dust_render_resolve(handle, progress, timeSec, dst, Int32(rowBytes))
        }
        guard ok == 1, let provider = CGDataProvider(data: frameData as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: Self.bgraBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func invalidate() {
        if let h = handle {
            nas_mask_dust_destroy(h)
            handle = nil
        }
    }

    deinit {
        invalidate()
    }
}
