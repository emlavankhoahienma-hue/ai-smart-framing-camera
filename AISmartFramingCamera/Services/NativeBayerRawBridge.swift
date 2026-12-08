//
//  NativeBayerRawBridge.swift
//  AISmartFramingCamera
//
//  Direct @_silgen_name C-ABI Swift bridge into `NativeBayerDNGParser.cpp` and `NativeBayerRawCore.cpp`.
//  Zero bridging-header dependencies; bit-identical C struct layouts verified at runtime & CI.
//

import Foundation
import CoreVideo
import simd

public enum BayerCFAPhase: Int32, Sendable, Equatable, CaseIterable {
    case rggb = 0
    case grbg = 1
    case gbrg = 2
    case bggr = 3

    /// Cross-verify / derive Bayer phase directly from Apple CoreVideo Bayer pixel format OSType.
    /// Supports official `kCVPixelFormatType_14Bayer_*` SDK constants plus forward-compatible FourCC prefix inspection.
    public static func from(pixelFormat: OSType) -> BayerCFAPhase? {
        switch pixelFormat {
        case kCVPixelFormatType_14Bayer_RGGB:
            return .rggb
        case kCVPixelFormatType_14Bayer_GRBG:
            return .grbg
        case kCVPixelFormatType_14Bayer_GBRG:
            return .gbrg
        case kCVPixelFormatType_14Bayer_BGGR:
            return .bggr
        default:
            // Forward-compatible FourCC prefix check (e.g. 'rgg4', 'grb4', 'gbr4', 'bgg4', or future 10/12/16-bit variants)
            let b0 = UInt8((pixelFormat >> 24) & 0xFF)
            let b1 = UInt8((pixelFormat >> 16) & 0xFF)
            let b2 = UInt8((pixelFormat >> 8) & 0xFF)
            let prefix = String(bytes: [b0, b1, b2], encoding: .ascii)?.lowercased()
            switch prefix {
            case "rgg": return .rggb
            case "grb": return .grbg
            case "gbr": return .gbrg
            case "bgg": return .bggr
            default: return nil
            }
        }
    }

    public static func defaultWhiteLevel(for pixelFormat: OSType) -> Float {
        switch pixelFormat {
        case kCVPixelFormatType_14Bayer_RGGB,
             kCVPixelFormatType_14Bayer_GRBG,
             kCVPixelFormatType_14Bayer_GBRG,
             kCVPixelFormatType_14Bayer_BGGR:
            return 16383.0 // 14-bit Apple Bayer RAW
        default:
            let lastChar = UInt8(pixelFormat & 0xFF)
            switch lastChar {
            case UInt8(ascii: "0"): return 1023.0  // 10-bit
            case UInt8(ascii: "2"): return 4095.0  // 12-bit
            case UInt8(ascii: "6"): return 65535.0 // 16-bit
            default: return 16383.0
            }
        }
    }

    public var label: String {
        switch self {
        case .rggb: return "RGGB"
        case .grbg: return "GRBG"
        case .gbrg: return "GBRG"
        case .bggr: return "BGGR"
        }
    }

    public static func fourCCString(for pixelFormat: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((pixelFormat >> 24) & 0xFF),
            UInt8((pixelFormat >> 16) & 0xFF),
            UInt8((pixelFormat >> 8) & 0xFF),
            UInt8(pixelFormat & 0xFF)
        ]
        let ascii = bytes.map { (32...126).contains($0) ? $0 : UInt8(ascii: "?") }
        return String(bytes: ascii, encoding: .ascii) ?? String(format: "0x%08X", pixelFormat)
    }
}

/// Bit-identical C layout mirror of `NBRDNGMetadata` in `NativeBayerDNGParser.h`.
public struct NBRDNGMetadataC: Sendable {
    public var valid: Int32 = 0
    public var bayerPhase: Int32 = -1
    public var orientation: Int32 = 1
    public var bitsPerSample: Int32 = 14
    public var rawWidth: Int32 = 0
    public var rawHeight: Int32 = 0
    public var activeAreaTop: Int32 = 0
    public var activeAreaLeft: Int32 = 0
    public var activeAreaBottom: Int32 = 0
    public var activeAreaRight: Int32 = 0

    public var blackLevel: (Float, Float, Float, Float) = (0, 0, 0, 0)
    public var whiteLevel: Float = 16383.0
    public var baselineExposure: Float = 0.0

    public var illuminant1: Int32 = 17
    public var illuminant2: Int32 = 21
    public var hasColorMatrix1: Int32 = 0
    public var hasColorMatrix2: Int32 = 0
    public var hasForwardMatrix1: Int32 = 0
    public var hasForwardMatrix2: Int32 = 0
    public var colorMatrix1: (Float, Float, Float, Float, Float, Float, Float, Float, Float) = (1, 0, 0, 0, 1, 0, 0, 0, 1)
    public var colorMatrix2: (Float, Float, Float, Float, Float, Float, Float, Float, Float) = (1, 0, 0, 0, 1, 0, 0, 0, 1)
    public var forwardMatrix1: (Float, Float, Float, Float, Float, Float, Float, Float, Float) = (1, 0, 0, 0, 1, 0, 0, 0, 1)
    public var forwardMatrix2: (Float, Float, Float, Float, Float, Float, Float, Float, Float) = (1, 0, 0, 0, 1, 0, 0, 0, 1)

    public var hasAsShotNeutral: Int32 = 0
    public var asShotNeutral: (Float, Float, Float) = (0.55, 1.0, 0.65)

    public var hasNoiseProfile: Int32 = 0
    public var noiseProfileS: (Double, Double, Double) = (0, 0, 0)
    public var noiseProfileO: (Double, Double, Double) = (0, 0, 0)

    public var hasGainMap: Int32 = 0
    public var gainMapWidth: Int32 = 0
    public var gainMapHeight: Int32 = 0

    public init() {}

    public var blackLevelMean: Float {
        (blackLevel.0 + blackLevel.1 + blackLevel.2 + blackLevel.3) * 0.25
    }

    public var blackLevelSIMD4: SIMD4<Float> {
        SIMD4<Float>(blackLevel.0, blackLevel.1, blackLevel.2, blackLevel.3)
    }
}

/// Bit-identical C layout mirror of `NBRBayerFrameStats` in `NativeBayerRawCore.h`.
public struct NBRBayerFrameStatsC: Sendable {
    public var sharpnessScore: Float = 0
    public var meanNormalizedLuma: Float = 0
    public var highlightClipRatio: Float = 0
    public var shadowRatio: Float = 0
    public var rawMin: UInt32 = 0
    public var rawP01: UInt32 = 0
    public var rawP50: UInt32 = 0
    public var rawP98: UInt32 = 0
    public var rawMax: UInt32 = 0
    public var low2BitsZeroRatio: Float = 0
    public var low4BitsZeroRatio: Float = 0
    public init() {}
}

/// Bit-identical C layout mirror of `NBRRawBitAlignment` in `NativeBayerRawCore.h`.
public struct NBRRawBitAlignmentC: Sendable {
    public var rightShift: Int32 = 0
    public var effectiveWhiteLevel: Float = 16383.0
    public var linearP50: Float = 0.18
    public var linearP98: Float = 0.75
    public init() {}
}

/// Bit-identical C layout mirror of `NBRColorScienceResult` in `NativeBayerRawCore.h`.
public struct NBRColorScienceResultC: Sendable {
    public var wbMultipliers: (Float, Float, Float) = (1, 1, 1)
    public var camToDisplayP3: (Float, Float, Float, Float, Float, Float, Float, Float, Float) = (1, 0, 0, 0, 1, 0, 0, 0, 1)
    public var estimatedCCT: Float = 5500
    public var finalCCT: Float = 5500
    public var exposureGain: Float = 1.0
    public var sensorNoiseShot: Float = 2.2e-5
    public var sensorNoiseRead: Float = 1.6e-6
    public init() {}

    public var wbSIMD3: SIMD3<Float> {
        SIMD3<Float>(wbMultipliers.0, wbMultipliers.1, wbMultipliers.2)
    }

    public var camToP3Row0: SIMD4<Float> { SIMD4<Float>(camToDisplayP3.0, camToDisplayP3.1, camToDisplayP3.2, 0) }
    public var camToP3Row1: SIMD4<Float> { SIMD4<Float>(camToDisplayP3.3, camToDisplayP3.4, camToDisplayP3.5, 0) }
    public var camToP3Row2: SIMD4<Float> { SIMD4<Float>(camToDisplayP3.6, camToDisplayP3.7, camToDisplayP3.8, 0) }
}

/// Bit-identical C layout mirror of `NBRTileMotionVector` in `NativeBayerRawCore.h` and `DRTileMotionVector` in MSL.
public struct NBRTileMotionVectorC: Sendable {
    public var dx: Float = 0
    public var dy: Float = 0
    public var sadError: Float = 0
    public var isInvalid: UInt32 = 0
    public init() {}
}

/// Bit-identical C layout mirror of `NBRMotionFieldSummary` in `NativeBayerRawCore.h`.
public struct NBRMotionFieldSummaryC: Sendable {
    public var validTileRatio: Float = 0
    public var meanSAD: Float = 0
    public var globalShiftX: Float = 0
    public var globalShiftY: Float = 0
    public var isReliable: Int32 = 0
    public init() {}
}

// MARK: - Direct @_silgen_name C-ABI Declarations

@_silgen_name("nbr_parse_dng_metadata")
private func c_nbr_parse_dng_metadata(
    _ dngBytes: UnsafePointer<UInt8>?,
    _ byteLength: Int64,
    _ outMeta: UnsafeMutablePointer<NBRDNGMetadataC>?,
    _ outGainMapRGBA32F: UnsafeMutablePointer<Float>?,
    _ gainMapW: Int32,
    _ gainMapH: Int32
) -> Int32

@_silgen_name("nbr_write_linear_rgb_dng")
private func c_nbr_write_linear_rgb_dng(
    _ linearRGB16: UnsafePointer<UInt16>?,
    _ width: Int32,
    _ height: Int32,
    _ calibrationMeta: UnsafePointer<NBRDNGMetadataC>?,
    _ isoValue: Float,
    _ exposureTimeSeconds: Double,
    _ outBuffer: UnsafeMutablePointer<UInt8>?,
    _ outBufferCapacity: Int64
) -> Int64

@_silgen_name("nbr_score_bayer_frame_u16")
private func c_nbr_score_bayer_frame_u16(
    _ rawBase: UnsafePointer<UInt16>?,
    _ width: Int32,
    _ height: Int32,
    _ rowBytes: Int32,
    _ bayerPhase: Int32,
    _ blackLevelMean: Float,
    _ whiteLevel: Float,
    _ outStats: UnsafeMutablePointer<NBRBayerFrameStatsC>?
)

@_silgen_name("nbr_detect_raw_bit_alignment")
private func c_nbr_detect_raw_bit_alignment(
    _ stats: UnsafePointer<NBRBayerFrameStatsC>?,
    _ blackLevelMean: Float,
    _ dngWhiteLevel: Float,
    _ outAlignment: UnsafeMutablePointer<NBRRawBitAlignmentC>?
)

@_silgen_name("nbr_compute_color_science")
private func c_nbr_compute_color_science(
    _ meta: UnsafePointer<NBRDNGMetadataC>?,
    _ capturedISO: Float,
    _ wbTempShiftKelvin: Float,
    _ wbTintShift: Float,
    _ redGain: Float,
    _ greenGain: Float,
    _ blueGain: Float,
    _ noiseAlphaScale: Float,
    _ noiseBetaScale: Float,
    _ outColor: UnsafeMutablePointer<NBRColorScienceResultC>?
)

@_silgen_name("nbr_regularize_bayer_motion_field")
private func c_nbr_regularize_bayer_motion_field(
    _ tileVectors: UnsafeMutablePointer<NBRTileMotionVectorC>?,
    _ numTilesX: Int32,
    _ numTilesY: Int32,
    _ ghostStrictness: Float,
    _ outSummary: UnsafeMutablePointer<NBRMotionFieldSummaryC>?
)

@_silgen_name("nbr_build_tone_curve_lut256")
private func c_nbr_build_tone_curve_lut256(
    _ blackPoint: Float,
    _ midtoneGamma: Float,
    _ curveShadows: Float,
    _ curveDarks: Float,
    _ curveMidtones: Float,
    _ curveLights: Float,
    _ curveHighlights: Float,
    _ outLUT256: UnsafeMutablePointer<Float>?
)

@_silgen_name("nbr_parse_cube_lut")
private func c_nbr_parse_cube_lut(
    _ cubeBytes: UnsafePointer<UInt8>?,
    _ byteLength: Int64,
    _ outCubeSize: UnsafeMutablePointer<Int32>?,
    _ outRGBA32F: UnsafeMutablePointer<Float>?,
    _ outFloatCapacity: Int64
) -> Int32

// MARK: - High-Level Safe Swift Facade

public enum NativeBayerRawBridge {
    public static let gainMapGridWidth: Int = 64
    public static let gainMapGridHeight: Int = 48

    public struct ParsedDNG: Sendable {
        public let metadata: NBRDNGMetadataC
        public let gainMapRGBA32F: [Float]? // length = gainMapGridWidth * gainMapGridHeight * 4 when present
    }

    public static func parseDNGMetadata(from dngData: Data) -> ParsedDNG {
        var meta = NBRDNGMetadataC()
        var gainMap = [Float](repeating: 1.0, count: gainMapGridWidth * gainMapGridHeight * 4)
        let ok: Int32 = dngData.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return gainMap.withUnsafeMutableBufferPointer { gmPtr in
                c_nbr_parse_dng_metadata(
                    ptr,
                    Int64(dngData.count),
                    &meta,
                    gmPtr.baseAddress,
                    Int32(gainMapGridWidth),
                    Int32(gainMapGridHeight)
                )
            }
        }
        let hasGM = (ok != 0 && meta.hasGainMap != 0)
        return ParsedDNG(metadata: meta, gainMapRGBA32F: hasGM ? gainMap : nil)
    }

    public static func scoreBayerPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        bayerPhase: BayerCFAPhase,
        blackLevelMean: Float,
        whiteLevel: Float
    ) -> NBRBayerFrameStatsC {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        var stats = NBRBayerFrameStatsC()
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return stats }
        let w = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let h = Int32(CVPixelBufferGetHeight(pixelBuffer))
        let bpr = Int32(CVPixelBufferGetBytesPerRow(pixelBuffer))
        let u16Ptr = base.assumingMemoryBound(to: UInt16.self)
        c_nbr_score_bayer_frame_u16(u16Ptr, w, h, bpr, bayerPhase.rawValue, blackLevelMean, whiteLevel, &stats)
        return stats
    }

    public static func scoreBayerU16Buffer(
        _ buffer: UnsafePointer<UInt16>,
        width: Int,
        height: Int,
        rowBytes: Int,
        bayerPhase: BayerCFAPhase,
        blackLevelMean: Float,
        whiteLevel: Float
    ) -> NBRBayerFrameStatsC {
        var stats = NBRBayerFrameStatsC()
        c_nbr_score_bayer_frame_u16(
            buffer,
            Int32(width),
            Int32(height),
            Int32(rowBytes),
            bayerPhase.rawValue,
            blackLevelMean,
            whiteLevel,
            &stats
        )
        return stats
    }

    public static func detectRawBitAlignment(
        stats: NBRBayerFrameStatsC,
        blackLevelMean: Float,
        dngWhiteLevel: Float
    ) -> NBRRawBitAlignmentC {
        var s = stats
        var out = NBRRawBitAlignmentC()
        c_nbr_detect_raw_bit_alignment(&s, blackLevelMean, dngWhiteLevel, &out)
        return out
    }

    public static func computeColorScience(
        metadata: NBRDNGMetadataC,
        capturedISO: Float,
        config: DirectRAWConfig
    ) -> NBRColorScienceResultC {
        var m = metadata
        var out = NBRColorScienceResultC()
        c_nbr_compute_color_science(
            &m,
            capturedISO,
            config.color.wbTemperatureShift,
            config.color.wbTintShift,
            config.color.redGain,
            config.color.greenGain,
            config.color.blueGain,
            config.merge.noiseModelAlphaScale,
            config.merge.noiseModelBetaScale,
            &out
        )
        return out
    }

    public static func regularizeMotionField(
        pointer: UnsafeMutablePointer<NBRTileMotionVectorC>,
        numTilesX: Int,
        numTilesY: Int,
        ghostStrictness: Float
    ) -> NBRMotionFieldSummaryC {
        var summary = NBRMotionFieldSummaryC()
        c_nbr_regularize_bayer_motion_field(pointer, Int32(numTilesX), Int32(numTilesY), ghostStrictness, &summary)
        return summary
    }

    public static func buildToneCurveLUT256(tone: DirectRAWToneConfig) -> [Float] {
        var lut = [Float](repeating: 0, count: 256)
        lut.withUnsafeMutableBufferPointer { ptr in
            c_nbr_build_tone_curve_lut256(
                tone.blackPoint,
                tone.midtoneGamma,
                tone.curveShadows,
                tone.curveDarks,
                tone.curveMidtones,
                tone.curveLights,
                tone.curveHighlights,
                ptr.baseAddress
            )
        }
        return lut
    }

    public static func parseCubeLUT(data: Data) -> (cubeSize: Int, rgba32F: [Float])? {
        var cubeSize: Int32 = 0
        let probed: Int32 = data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return c_nbr_parse_cube_lut(ptr, Int64(data.count), &cubeSize, nil, 0)
        }
        guard probed != 0, cubeSize >= 2, cubeSize <= 65 else { return nil }
        let n = Int(cubeSize)
        var rgba = [Float](repeating: 0, count: n * n * n * 4)
        let ok: Int32 = data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return rgba.withUnsafeMutableBufferPointer { outPtr in
                c_nbr_parse_cube_lut(ptr, Int64(data.count), &cubeSize, outPtr.baseAddress, Int64(outPtr.count))
            }
        }
        guard ok != 0 else { return nil }
        return (n, rgba)
    }

    public static func writeLinearRGBDNG(
        linearRGB16: [UInt16],
        width: Int,
        height: Int,
        calibrationMeta: NBRDNGMetadataC,
        iso: Float,
        exposureSeconds: Double
    ) -> Data? {
        guard linearRGB16.count >= width * height * 3 else { return nil }
        var meta = calibrationMeta
        let requiredBytes: Int64 = linearRGB16.withUnsafeBufferPointer { src in
            c_nbr_write_linear_rgb_dng(src.baseAddress, Int32(width), Int32(height), &meta, iso, exposureSeconds, nil, 0)
        }
        guard requiredBytes > 0 else { return nil }
        var data = Data(count: Int(requiredBytes))
        let written: Int64 = data.withUnsafeMutableBytes { dst in
            guard let dstPtr = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return linearRGB16.withUnsafeBufferPointer { src in
                c_nbr_write_linear_rgb_dng(
                    src.baseAddress, Int32(width), Int32(height),
                    &meta, iso, exposureSeconds,
                    dstPtr, requiredBytes
                )
            }
        }
        return (written == requiredBytes) ? data : nil
    }
}
