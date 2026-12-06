//
//  NativeComposeV2Bridge.swift
//  AISmartFramingCamera
//
//  Zero-bridging-header C-ABI Swift bindings + safe RAII wrappers for AI Compose 2's
//  two native C++20 cores:
//    1. NativeComposeV2Director.cpp (3D S^2 World-Locked Optical Director + 200Hz SLERP + ESKF + Multi-Cue Verifier)
//    2. NativeComposeV2Vision.cpp   (CIE Lab Lighting + Connected Line Segments + RANSAC VP + O(1) SAT Crop Lab)
//  Compiles cleanly on both iOS Release (arm64) and macOS CLI native CI test suites.
//

import Foundation
import CoreGraphics
import CoreVideo

// MARK: - Align Phase Constants (Matches NCV2AlignPhase in NativeComposeV2Director.h)

public let NCV2AlignPhaseIdle: Int32 = 0
public let NCV2AlignPhaseOffscreen: Int32 = 1
public let NCV2AlignPhaseApproaching: Int32 = 2
public let NCV2AlignPhaseFineTuning: Int32 = 3
public let NCV2AlignPhaseLocked: Int32 = 4
public let NCV2AlignPhaseReady: Int32 = 5

// MARK: - C-ABI Layout-Exact Structs (Director)

@frozen
public struct NCV2DirectorStateC: Sendable, Equatable {
    public var rawAimX: Float
    public var rawAimY: Float
    public var filteredAimX: Float
    public var filteredAimY: Float
    public var subjectAnchorX: Float
    public var subjectAnchorY: Float
    public var subjectBoxX: Float
    public var subjectBoxY: Float
    public var subjectBoxW: Float
    public var subjectBoxH: Float
    public var aimErrorNorm: Float
    public var aimErrorDegrees: Float
    public var cameraAngularSpeedDegPerSec: Float
    public var outwardSpeedNormPerSec: Float
    public var visualConfidence: Float
    public var visualPSR: Float
    public var colorSimilarity: Float
    public var alignedHoldSec: Float
    public var alignmentScore: Float
    public var isAimInFront: Int32
    public var isAimOnScreen: Int32
    public var isVisualVerified: Int32
    public var alignPhase: Int32

    public static let idle = NCV2DirectorStateC(
        rawAimX: 0.5, rawAimY: 0.5,
        filteredAimX: 0.5, filteredAimY: 0.5,
        subjectAnchorX: 0.5, subjectAnchorY: 0.5,
        subjectBoxX: 0.35, subjectBoxY: 0.35, subjectBoxW: 0.30, subjectBoxH: 0.30,
        aimErrorNorm: 0, aimErrorDegrees: 0,
        cameraAngularSpeedDegPerSec: 0, outwardSpeedNormPerSec: 0,
        visualConfidence: 0, visualPSR: 0, colorSimilarity: 0,
        alignedHoldSec: 0, alignmentScore: 0,
        isAimInFront: 1, isAimOnScreen: 1, isVisualVerified: 0,
        alignPhase: NCV2AlignPhaseIdle
    )

    public var subjectRect: CGRect {
        let w = CGFloat(max(0.04, min(0.96, subjectBoxW)))
        let h = CGFloat(max(0.04, min(0.96, subjectBoxH)))
        let x = CGFloat(max(0.0, min(1.0 - Float(w), subjectBoxX)))
        let y = CGFloat(max(0.0, min(1.0 - Float(h), subjectBoxY)))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public var filteredAimPoint: CGPoint {
        CGPoint(x: CGFloat(filteredAimX), y: CGFloat(filteredAimY))
    }

    public var rawAimPoint: CGPoint {
        CGPoint(x: CGFloat(rawAimX), y: CGFloat(rawAimY))
    }

    public var subjectAnchorPoint: CGPoint {
        CGPoint(x: CGFloat(subjectAnchorX), y: CGFloat(subjectAnchorY))
    }
}

@frozen
public struct NCV2OpticsCalibrationC: Sendable, Equatable {
    public var fovLongDegrees: Double
    public var aspectWidthOverHeight: Double
    public var displayZoom: Double
    public var cx: Double
    public var cy: Double

    public init(
        fovLongDegrees: Double = 68.0,
        aspectWidthOverHeight: Double = 0.75,
        displayZoom: Double = 1.0,
        cx: Double = 0.5,
        cy: Double = 0.5
    ) {
        self.fovLongDegrees = fovLongDegrees
        self.aspectWidthOverHeight = aspectWidthOverHeight
        self.displayZoom = displayZoom
        self.cx = cx
        self.cy = cy
    }
}

// MARK: - C-ABI Layout-Exact Structs (Vision Lab)

@frozen
public struct NCV2SceneAnalysisC: Sendable, Equatable {
    public var horizontalLineEnergy: Float
    public var verticalLineEnergy: Float
    public var diagonalBackslashEnergy: Float
    public var diagonalSlashEnergy: Float
    public var detectedSegmentCount: Int32
    public var strongDiagonalCount: Int32
    public var dominantHorizonY: Float
    public var horizonConfidence: Float
    public var vanishingPointX: Float
    public var vanishingPointY: Float
    public var convergingStrength: Float
    public var radialStrength: Float
    public var symmetryScore: Float
    public var frameInFrameScore: Float
    public var sCurveScore: Float
    public var depthSeparation: Float
    public var openSpaceLeft: Float
    public var openSpaceRight: Float
    public var openSpaceTop: Float
    public var openSpaceBottom: Float
    public var borderClutterScore: Float
    public var meanLuminance: Float
    public var dynamicRangeContrast: Float
    public var colorVibrance: Float
    public var warmCoolBalance: Float
    public var lightDirectionX: Float
    public var lightDirectionY: Float
    public var lightingDramaticScore: Float
    public var figureGroundDeltaE: Float
    public var visualCenterOfMassX: Float
    public var visualCenterOfMassY: Float
    public var visualBalanceScore: Float
    public var highlightClipRatio: Float
    public var shadowCrushRatio: Float

    public static let neutral = NCV2SceneAnalysisC(
        horizontalLineEnergy: 0.25, verticalLineEnergy: 0.25,
        diagonalBackslashEnergy: 0.12, diagonalSlashEnergy: 0.12,
        detectedSegmentCount: 0, strongDiagonalCount: 0,
        dominantHorizonY: -1.0, horizonConfidence: 0.0,
        vanishingPointX: -1.0, vanishingPointY: -1.0,
        convergingStrength: 0.0, radialStrength: 0.0,
        symmetryScore: 0.35, frameInFrameScore: 0.0,
        sCurveScore: 0.0, depthSeparation: 0.30,
        openSpaceLeft: 0.50, openSpaceRight: 0.50,
        openSpaceTop: 0.50, openSpaceBottom: 0.50,
        borderClutterScore: 0.25,
        meanLuminance: 0.50, dynamicRangeContrast: 0.45,
        colorVibrance: 0.40, warmCoolBalance: 0.0,
        lightDirectionX: 0.0, lightDirectionY: -0.2,
        lightingDramaticScore: 0.20, figureGroundDeltaE: 0.35,
        visualCenterOfMassX: 0.50, visualCenterOfMassY: 0.50,
        visualBalanceScore: 0.65, highlightClipRatio: 0.01,
        shadowCrushRatio: 0.02
    )
}

@frozen
public struct NCV2CropQueryC: Sendable, Equatable {
    public var cropX: Float
    public var cropY: Float
    public var cropW: Float
    public var cropH: Float

    public init(rect: CGRect) {
        self.cropX = Float(rect.minX)
        self.cropY = Float(rect.minY)
        self.cropW = Float(rect.width)
        self.cropH = Float(rect.height)
    }

    public init(cropX: Float, cropY: Float, cropW: Float, cropH: Float) {
        self.cropX = cropX
        self.cropY = cropY
        self.cropW = cropW
        self.cropH = cropH
    }
}

@frozen
public struct NCV2CropScoreC: Sendable, Equatable {
    public var borderCleanliness: Float
    public var figureGroundPop: Float
    public var visualBalance: Float
    public var breathingRoom: Float
    public var lightingCoherence: Float
    public var overallOpticalScore: Float

    public static let neutral = NCV2CropScoreC(
        borderCleanliness: 0.65,
        figureGroundPop: 0.55,
        visualBalance: 0.65,
        breathingRoom: 0.60,
        lightingCoherence: 0.70,
        overallOpticalScore: 0.64
    )
}

@frozen
public struct NCV2LiveFrameMetricsC: Sendable, Equatable {
    public var borderCleanliness: Float
    public var visualBalance: Float
    public var exposureQuality: Float
    public var sharpnessScore: Float
    public var liveAestheticScore: Float

    public static let neutral = NCV2LiveFrameMetricsC(
        borderCleanliness: 0.72,
        visualBalance: 0.70,
        exposureQuality: 0.78,
        sharpnessScore: 0.70,
        liveAestheticScore: 0.72
    )
}

// MARK: - @_silgen_name Declarations (NativeComposeV2Director.cpp)

@_silgen_name("ncv2_director_create")
public func ncv2_director_create() -> UnsafeMutableRawPointer?

@_silgen_name("ncv2_director_destroy")
public func ncv2_director_destroy(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("ncv2_director_reset")
public func ncv2_director_reset(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("ncv2_director_push_pose")
public func ncv2_director_push_pose(
    _ handle: UnsafeMutableRawPointer?,
    _ qw: Double,
    _ qx: Double,
    _ qy: Double,
    _ qz: Double,
    _ timestampSec: Double
)

@_silgen_name("ncv2_director_set_optics")
public func ncv2_director_set_optics(
    _ handle: UnsafeMutableRawPointer?,
    _ fovLongDegrees: Double,
    _ aspectWidthOverHeight: Double,
    _ displayZoom: Double
)

@_silgen_name("ncv2_director_anchor_shot")
public func ncv2_director_anchor_shot(
    _ handle: UnsafeMutableRawPointer?,
    _ captureTimestampSec: Double,
    _ captureOptics: NCV2OpticsCalibrationC,
    _ aimX: Float,
    _ aimY: Float,
    _ subjAnchorX: Float,
    _ subjAnchorY: Float,
    _ subjBoxX: Float,
    _ subjBoxY: Float,
    _ subjBoxW: Float,
    _ subjBoxH: Float,
    _ targetAnchorX: Float,
    _ targetAnchorY: Float,
    _ recommendedZoom: Float,
    _ rgb160: UnsafePointer<UInt8>?,
    _ imgW: Int32,
    _ imgH: Int32
) -> Bool

@_silgen_name("ncv2_director_switch_plan")
public func ncv2_director_switch_plan(
    _ handle: UnsafeMutableRawPointer?,
    _ captureTimestampSec: Double,
    _ captureOptics: NCV2OpticsCalibrationC,
    _ aimX: Float,
    _ aimY: Float,
    _ targetAnchorX: Float,
    _ targetAnchorY: Float,
    _ recommendedZoom: Float
) -> Bool

@_silgen_name("ncv2_director_evaluate")
public func ncv2_director_evaluate(
    _ handle: UnsafeMutableRawPointer?,
    _ nowTimestampSec: Double,
    _ horizonRollErrorDeg: Float,
    _ horizonSensitive: Bool
) -> NCV2DirectorStateC

@_silgen_name("ncv2_director_update_visual_rgb")
public func ncv2_director_update_visual_rgb(
    _ handle: UnsafeMutableRawPointer?,
    _ rgb160: UnsafePointer<UInt8>?,
    _ imgW: Int32,
    _ imgH: Int32,
    _ frameTimestampSec: Double,
    _ frameOptics: NCV2OpticsCalibrationC,
    _ horizonRollErrorDeg: Float,
    _ horizonSensitive: Bool
) -> NCV2DirectorStateC

@_silgen_name("ncv2_director_fuse_semantic_observation")
public func ncv2_director_fuse_semantic_observation(
    _ handle: UnsafeMutableRawPointer?,
    _ obsAnchorX: Float,
    _ obsAnchorY: Float,
    _ obsW: Float,
    _ obsH: Float,
    _ confidence: Float,
    _ frameTimestampSec: Double,
    _ frameOptics: NCV2OpticsCalibrationC
)

@_silgen_name("ncv2_downsample_nv12_to_rgb")
public func ncv2_downsample_nv12_to_rgb(
    _ srcY: UnsafePointer<UInt8>,
    _ yStride: Int32,
    _ srcUV: UnsafePointer<UInt8>,
    _ uvStride: Int32,
    _ srcW: Int32,
    _ srcH: Int32,
    _ dstRGB: UnsafeMutablePointer<UInt8>,
    _ dstW: Int32,
    _ dstH: Int32
)

@_silgen_name("ncv2_downsample_bgra_to_rgb")
public func ncv2_downsample_bgra_to_rgb(
    _ srcBGRA: UnsafePointer<UInt8>,
    _ srcStride: Int32,
    _ srcW: Int32,
    _ srcH: Int32,
    _ dstRGB: UnsafeMutablePointer<UInt8>,
    _ dstW: Int32,
    _ dstH: Int32
)

// MARK: - @_silgen_name Declarations (NativeComposeV2Vision.cpp)

@_silgen_name("ncv2_vision_create")
public func ncv2_vision_create() -> UnsafeMutableRawPointer?

@_silgen_name("ncv2_vision_destroy")
public func ncv2_vision_destroy(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("ncv2_vision_analyze_scene")
public func ncv2_vision_analyze_scene(
    _ handle: UnsafeMutableRawPointer?,
    _ rgb24: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ depthGrid: UnsafePointer<Float>?,
    _ depthSide: Int32,
    _ hasSubjectRect: Bool,
    _ subjX: Float,
    _ subjY: Float,
    _ subjW: Float,
    _ subjH: Float
) -> NCV2SceneAnalysisC

@_silgen_name("ncv2_vision_score_crops")
public func ncv2_vision_score_crops(
    _ handle: UnsafeMutableRawPointer?,
    _ hasSubjectRect: Bool,
    _ subjX: Float,
    _ subjY: Float,
    _ subjW: Float,
    _ subjH: Float,
    _ queries: UnsafePointer<NCV2CropQueryC>,
    _ outScores: UnsafeMutablePointer<NCV2CropScoreC>,
    _ count: Int32
)

@_silgen_name("ncv2_vision_live_frame_metrics")
public func ncv2_vision_live_frame_metrics(
    _ rgb24: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ hasSubjectRect: Bool,
    _ subjX: Float,
    _ subjY: Float,
    _ subjW: Float,
    _ subjH: Float
) -> NCV2LiveFrameMetricsC

// MARK: - Safe RAII Swift Wrapper for C++20 Vision Lab

public final class NativeComposeV2VisionLab: @unchecked Sendable {
    private var handle: UnsafeMutableRawPointer?
    private let lock = NSLock()
    private var hasAnalyzed: Bool = false

    public init() {
        self.handle = ncv2_vision_create()
    }

    deinit {
        if let h = handle {
            ncv2_vision_destroy(h)
            handle = nil
        }
    }

    /// Runs full C++20 CIE Lab + Connected Line Segments + RANSAC VP + Horizon + Arnheim Mass analysis
    /// and populates internal 6-channel Summed-Area Tables for subsequent O(1) crop scoring.
    public func analyzeScene(
        rgb24: [UInt8],
        width: Int,
        height: Int,
        depthGrid: [Double]? = nil,
        depthSide: Int = 64,
        subjectRect: CGRect? = nil
    ) -> NCV2SceneAnalysisC {
        guard width >= 24, height >= 24, rgb24.count >= width * height * 3 else {
            return .neutral
        }
        lock.lock()
        defer { lock.unlock() }
        guard let h = handle else { return .neutral }

        let hasSubj = subjectRect != nil
        let sx = Float(subjectRect?.minX ?? 0)
        let sy = Float(subjectRect?.minY ?? 0)
        let sw = Float(subjectRect?.width ?? 0)
        let sh = Float(subjectRect?.height ?? 0)

        let result: NCV2SceneAnalysisC = rgb24.withUnsafeBufferPointer { rgbPtr in
            guard let base = rgbPtr.baseAddress else { return .neutral }
            if let d = depthGrid, d.count == depthSide * depthSide, depthSide >= 8 {
                let fDepth = d.map { Float($0) }
                return fDepth.withUnsafeBufferPointer { dPtr in
                    ncv2_vision_analyze_scene(
                        h, base, Int32(width), Int32(height),
                        dPtr.baseAddress, Int32(depthSide),
                        hasSubj, sx, sy, sw, sh
                    )
                }
            }
            return ncv2_vision_analyze_scene(
                h, base, Int32(width), Int32(height),
                nil, 0,
                hasSubj, sx, sy, sw, sh
            )
        }
        hasAnalyzed = true
        return result
    }

    /// Evaluates a batch of candidate crop rectangles in O(1) per crop using precomputed integral images.
    public func scoreCrops(
        _ crops: [CGRect],
        subjectRect: CGRect?
    ) -> [NCV2CropScoreC] {
        guard !crops.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let h = handle, hasAnalyzed else {
            return Array(repeating: .neutral, count: crops.count)
        }

        let queries = crops.map { NCV2CropQueryC(rect: $0) }
        var scores = Array(repeating: NCV2CropScoreC.neutral, count: crops.count)
        let hasSubj = subjectRect != nil
        let sx = Float(subjectRect?.minX ?? 0)
        let sy = Float(subjectRect?.minY ?? 0)
        let sw = Float(subjectRect?.width ?? 0)
        let sh = Float(subjectRect?.height ?? 0)

        queries.withUnsafeBufferPointer { qPtr in
            scores.withUnsafeMutableBufferPointer { sPtr in
                guard let qb = qPtr.baseAddress, let sb = sPtr.baseAddress else { return }
                ncv2_vision_score_crops(h, hasSubj, sx, sy, sw, sh, qb, sb, Int32(crops.count))
            }
        }
        return scores
    }

    /// Ultra-fast (< 0.35ms) real-time viewfinder frame aesthetic telemetry.
    public static func evaluateLiveFrame(
        rgb24: [UInt8],
        width: Int,
        height: Int,
        subjectRect: CGRect? = nil
    ) -> NCV2LiveFrameMetricsC {
        guard width >= 24, height >= 24, rgb24.count >= width * height * 3 else {
            return .neutral
        }
        let hasSubj = subjectRect != nil
        let sx = Float(subjectRect?.minX ?? 0)
        let sy = Float(subjectRect?.minY ?? 0)
        let sw = Float(subjectRect?.width ?? 0)
        let sh = Float(subjectRect?.height ?? 0)
        return rgb24.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return .neutral }
            return ncv2_vision_live_frame_metrics(base, Int32(width), Int32(height), hasSubj, sx, sy, sw, sh)
        }
    }
}

// MARK: - Zero-Copy / Reusable RGB24 Extractors (CVPixelBuffer & CGImage)

public enum NativeComposeV2RGBExtractor {
    /// Extracts downsampled upright RGB24 bytes directly from a `CVPixelBuffer` (NV12 or BGRA)
    /// into a caller-reused `[UInt8]` buffer using C++20 SIMD-friendly kernels (zero per-frame heap churn).
    @discardableResult
    public static func extract(
        from pixelBuffer: CVPixelBuffer,
        into dstRGB: inout [UInt8],
        dstWidth: Int,
        dstHeight: Int
    ) -> Bool {
        guard dstWidth >= 16, dstHeight >= 16 else { return false }
        guard dstWidth > 0, dstHeight > 0 else { return false }
        let required = dstWidth * dstHeight * 3
        if dstRGB.count != required {
            dstRGB = [UInt8](repeating: 0, count: required)
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return false
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isNV12 = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        if isNV12 && planeCount >= 2 {
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            let srcW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let srcH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            guard srcW > 0, srcH > 0, yStride >= srcW, uvStride >= ((srcW + 1) / 2) * 2 else {
                return false
            }
            dstRGB.withUnsafeMutableBufferPointer { outBuf in
                guard let outPtr = outBuf.baseAddress else { return }
                ncv2_downsample_nv12_to_rgb(
                    yBase, Int32(yStride),
                    uvBase, Int32(uvStride),
                    Int32(srcW), Int32(srcH),
                    outPtr, Int32(dstWidth), Int32(dstHeight)
                )
            }
            return true
        } else if fmt == kCVPixelFormatType_32BGRA {
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            guard srcW > 0, srcH > 0, stride >= srcW * 4 else {
                return false
            }
            dstRGB.withUnsafeMutableBufferPointer { outBuf in
                guard let outPtr = outBuf.baseAddress else { return }
                ncv2_downsample_bgra_to_rgb(
                    base, Int32(stride),
                    Int32(srcW), Int32(srcH),
                    outPtr, Int32(dstWidth), Int32(dstHeight)
                )
            }
            return true
        }
        return false
    }

    /// Extracts upright RGB24 bytes from a `CGImage` scaled to `maxSide` on its longest axis while preserving aspect ratio.
    public static func extract(
        from cgImage: CGImage,
        maxSide: Int = 224
    ) -> (rgb: [UInt8], width: Int, height: Int)? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 8, srcH >= 8 else { return nil }
        let longest = max(srcW, srcH)
        let scale = min(1.0, Double(max(32, maxSide)) / Double(longest))
        let outW = max(24, Int((Double(srcW) * scale).rounded()))
        let outH = max(24, Int((Double(srcH) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: outW * outH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: outW * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            return true
        }
        guard drew else { return nil }

        var rgb = [UInt8](repeating: 0, count: outW * outH * 3)
        let pixelCount = outW * outH
        for i in 0..<pixelCount {
            let s = i * 4
            let d = i * 3
            rgb[d] = rgba[s]
            rgb[d + 1] = rgba[s + 1]
            rgb[d + 2] = rgba[s + 2]
        }
        return (rgb, outW, outH)
    }
}
