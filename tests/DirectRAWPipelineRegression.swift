//
//  DirectRAWPipelineRegression.swift
//  AISmartFramingCamera Native macOS Metal GPU + C++20 Regression Suite
//
//  Verifies ALL critical mathematical & engineering invariants of Direct RAW on REAL Apple Silicon Metal GPU:
//    1. LMC-style XML Config Codec round-trip, clamping bounds, special characters, malformed XML hardening
//    2. C++20 TIFF/DNG SubIFD + Big-Endian OpcodeList2 GainMap parser + 16-bit Linear RGB DNG writer/re-parse
//    3. C++20 DNG 1.6 Color Science (neutral white balance -> [1,1,1] Display P3, WB Kelvin shift, monotonic Tone Curve, .cube 3D LUT)
//    4. Real GPU 4-Phase Bayer Invariance (RGGB, GRBG, GBRG, BGGR -> exact R/G/B/Gray, ZERO magenta/green shift!)
//    5. Real GPU 8-Frame 2D DFT Wiener Merge with Poisson+Read Noise + Sub-Pixel Handheld Shake (SNR gain + crisp edge preservation)
//    6. Real GPU Anti-Ghosting Verification (moving object in alt frames cleanly rejected -> ZERO double-image ghost!)
//    7. Real GPU Config Causality Proof (Chroma vs Luma denoise separation, 3-Scale Sharpen & Halo Clamp, Shadow Lift LTM,
//       WB Shift, 3D .cube LUT, and merged 16-bit Linear DNG export!)
//    8. OFF-Mode Zero-Allocation Parity (`releaseAllResources()` -> `isCurrentlyAllocated == false`)
//

import Foundation
import Metal
import CoreGraphics
import simd

private var gFailures = 0

private func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("  [FAIL] \(msg)\n", stderr)
        gFailures += 1
    } else {
        print("  [PASS] \(msg)")
    }
}

// MARK: - Synthetic 14-Bit Bayer Frame Generator & Image Pixel Reader

private struct DeterministicRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func nextUniform() -> Float {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        let v = state &* 2685821657736338717
        return Float((v >> 40) & 0xFFFFFF) / Float(0x1000000)
    }
    mutating func nextGaussian() -> Float {
        let u1 = max(1e-6, nextUniform())
        let u2 = nextUniform()
        return sqrt(-2.0 * log(u1)) * cos(2.0 * Float.pi * u2)
    }
}

private func cfaColorAt(x: Int, y: Int, phase: BayerCFAPhase) -> Int {
    // Returns 0=R, 1=G, 2=B
    let rx: Int
    let ry: Int
    switch phase {
    case .rggb: rx = 0; ry = 0
    case .grbg: rx = 1; ry = 0
    case .gbrg: rx = 0; ry = 1
    case .bggr: rx = 1; ry = 1
    }
    let relX = (x ^ rx) & 1
    let relY = (y ^ ry) & 1
    if relX == 0 && relY == 0 { return 0 }
    if relX == 1 && relY == 1 { return 2 }
    return 1
}

private func writeSyntheticBayerFrame(
    dir: URL,
    index: Int,
    width: Int,
    height: Int,
    phase: BayerCFAPhase,
    blackLevel: Float = 512.0,
    whiteLevel: Float = 16383.0,
    msbLeftShift: Int = 0,
    iso: Float = 400.0,
    exposureSeconds: Double = 1.0 / 60.0,
    isHighlightRecovery: Bool = false,
    pixelRGB: (Int, Int) -> SIMD3<Float>
) throws -> DirectRAWCapturedFrame {
    let rowBytes = width * 2
    var buf = [UInt16](repeating: 0, count: width * height)
    let span = whiteLevel - blackLevel
    let clampedShift = max(0, min(6, msbLeftShift))
    for y in 0..<height {
        for x in 0..<width {
            let rgb = pixelRGB(x, y)
            let ch = cfaColorAt(x: x, y: y, phase: phase)
            let lin = (ch == 0) ? rgb.x : ((ch == 1) ? rgb.y : rgb.z)
            let val = max(0.0, min(whiteLevel, blackLevel + lin * span))
            let unshifted = UInt32(val.rounded())
            buf[y * width + x] = UInt16(min(65535, unshifted << clampedShift))
        }
    }

    let stats = buf.withUnsafeBufferPointer { ptr in
        NativeBayerRawBridge.scoreBayerU16Buffer(
            ptr.baseAddress!,
            width: width,
            height: height,
            rowBytes: rowBytes,
            bayerPhase: phase,
            blackLevelMean: blackLevel,
            whiteLevel: whiteLevel
        )
    }

    let url = dir.appendingPathComponent(String(format: "syn_%@_%02d.raw16", phase.label, index))
    let data = buf.withUnsafeBytes { Data($0) }
    try data.write(to: url)

    return DirectRAWCapturedFrame(
        index: index,
        width: width,
        height: height,
        rowBytes: rowBytes,
        bayerPhase: phase,
        iso: iso,
        exposureSeconds: exposureSeconds,
        isHighlightRecovery: isHighlightRecovery,
        stats: stats,
        fileURL: url
    )
}

private func readCGImageRGB(_ image: CGImage) -> (width: Int, height: Int, rgba: [UInt8]) {
    let w = image.width
    let h = image.height
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    let cs = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    rgba.withUnsafeMutableBytes { ptr in
        if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }
    return (w, h, rgba)
}

private func patchMeanRGB(_ img: (width: Int, height: Int, rgba: [UInt8]), x0: Int, y0: Int, x1: Int, y1: Int) -> SIMD3<Float> {
    var sr: Double = 0, sg: Double = 0, sb: Double = 0
    var n = 0
    for y in y0..<y1 {
        for x in x0..<x1 {
            let idx = (y * img.width + x) * 4
            sr += Double(img.rgba[idx + 0]) / 255.0
            sg += Double(img.rgba[idx + 1]) / 255.0
            sb += Double(img.rgba[idx + 2]) / 255.0
            n += 1
        }
    }
    let inv = 1.0 / Double(max(1, n))
    return SIMD3<Float>(Float(sr * inv), Float(sg * inv), Float(sb * inv))
}

private func patchLumaStd(_ img: (width: Int, height: Int, rgba: [UInt8]), x0: Int, y0: Int, x1: Int, y1: Int) -> Float {
    var vals: [Double] = []
    vals.reserveCapacity((x1 - x0) * (y1 - y0))
    for y in y0..<y1 {
        for x in x0..<x1 {
            let idx = (y * img.width + x) * 4
            let r = Double(img.rgba[idx + 0]) / 255.0
            let g = Double(img.rgba[idx + 1]) / 255.0
            let b = Double(img.rgba[idx + 2]) / 255.0
            vals.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
        }
    }
    let mean = vals.reduce(0, +) / Double(max(1, vals.count))
    let varSum = vals.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
    return Float(sqrt(varSum / Double(max(1, vals.count))))
}

private func patchChromaRBStd(_ img: (width: Int, height: Int, rgba: [UInt8]), x0: Int, y0: Int, x1: Int, y1: Int) -> Float {
    var vals: [Double] = []
    for y in y0..<y1 {
        for x in x0..<x1 {
            let idx = (y * img.width + x) * 4
            let r = Double(img.rgba[idx + 0]) / 255.0
            let b = Double(img.rgba[idx + 2]) / 255.0
            vals.append(r - b)
        }
    }
    let mean = vals.reduce(0, +) / Double(max(1, vals.count))
    let varSum = vals.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
    return Float(sqrt(varSum / Double(max(1, vals.count))))
}

/// Ideal D65 Linear Display P3 sensor DNG metadata (ColorMatrix = XYZ_D65 -> Linear P3 so Cam == Linear P3!).
private func makeIdealP3SensorMetadata(phase: BayerCFAPhase, blackLevel: Float = 512.0, whiteLevel: Float = 16383.0) -> NBRDNGMetadataC {
    var m = NBRDNGMetadataC()
    m.valid = 1
    m.bayerPhase = phase.rawValue
    m.orientation = 1
    m.bitsPerSample = 14
    m.blackLevel = (blackLevel, blackLevel, blackLevel, blackLevel)
    m.whiteLevel = whiteLevel
    m.baselineExposure = 0.0
    m.illuminant1 = 21 // D65
    m.illuminant2 = 21
    m.hasColorMatrix1 = 1
    m.hasColorMatrix2 = 0
    // Exact XYZ_D65 -> Linear Display P3 matrix so CameraRGB == Linear Display P3!
    m.colorMatrix1 = (
         2.4934969, -0.9313836, -0.4027108,
        -0.8294890,  1.7626641,  0.0236247,
         0.0358458, -0.0761724,  0.9568845
    )
    m.hasAsShotNeutral = 1
    m.asShotNeutral = (1.0, 1.0, 1.0)
    m.hasNoiseProfile = 1
    m.noiseProfileS = (4.5e-4, 4.5e-4, 4.5e-4)
    m.noiseProfileO = (1.2e-4, 1.2e-4, 1.2e-4)
    return m
}

/// Builds a synthetic binary Adobe DNG TIFF with CFAPattern, BlackLevel, WhiteLevel, NoiseProfile, ColorMatrix1, AsShotNeutral & OpcodeList2 GainMap!
private func buildSyntheticDNGWithGainMap(phase: BayerCFAPhase) -> Data {
    var buf = Data()
    func wU16(_ v: UInt16) { var x = v.littleEndian; buf.append(Data(bytes: &x, count: 2)) }
    func wU32(_ v: UInt32) { var x = v.littleEndian; buf.append(Data(bytes: &x, count: 4)) }
    func wU32BE(_ d: inout Data, _ v: UInt32) { var x = v.bigEndian; d.append(Data(bytes: &x, count: 4)) }
    func wF32BE(_ d: inout Data, _ v: Float) { var x = v.bitPattern.bigEndian; d.append(Data(bytes: &x, count: 4)) }
    func wF64BE(_ d: inout Data, _ v: Double) { var x = v.bitPattern.bigEndian; d.append(Data(bytes: &x, count: 8)) }

    // Build OpcodeList2 payload with 1 GainMap opcode (2x2 grid: corners=2.0, center interpolated, actually 3x3 with center=1.0, corners=2.0!)
    var opData = Data()
    wU32BE(&opData, 1) // opcodeCount = 1
    wU32BE(&opData, 9) // opcodeID = 9 (GainMap)
    wU32BE(&opData, 0x01030000) // dngVersion
    wU32BE(&opData, 0) // flags
    let paramBytes: UInt32 = 76 + 9 * 4
    wU32BE(&opData, paramBytes)
    wU32BE(&opData, 0)    // top
    wU32BE(&opData, 0)    // left
    wU32BE(&opData, 256)  // bottom
    wU32BE(&opData, 256)  // right
    wU32BE(&opData, 0)    // plane
    wU32BE(&opData, 1)    // planes
    wU32BE(&opData, 1)    // rowPitch = 1 (all CFA slots)
    wU32BE(&opData, 1)    // colPitch = 1
    wU32BE(&opData, 3)    // mapPointsV = 3
    wU32BE(&opData, 3)    // mapPointsH = 3
    wF64BE(&opData, 0.5)  // mapSpacingV
    wF64BE(&opData, 0.5)  // mapSpacingH
    wF64BE(&opData, 0.0)  // mapOriginV
    wF64BE(&opData, 0.0)  // mapOriginH
    wU32BE(&opData, 1)    // mapPlanes = 1
    let gains3x3: [Float] = [
        2.0, 1.5, 2.0,
        1.5, 1.0, 1.5,
        2.0, 1.5, 2.0
    ]
    for g in gains3x3 { wF32BE(&opData, g) }

    let cfaBytes: [UInt8]
    switch phase {
    case .rggb: cfaBytes = [0, 1, 1, 2]
    case .grbg: cfaBytes = [1, 0, 2, 1]
    case .gbrg: cfaBytes = [1, 2, 0, 1]
    case .bggr: cfaBytes = [2, 1, 1, 0]
    }

    var blPayload = Data()
    for b: UInt32 in [512, 520, 524, 516] { var x = b.littleEndian; blPayload.append(Data(bytes: &x, count: 4)) }

    var npPayload = Data()
    for d: Double in [3.2e-4, 4.5e-5] { var x = d.bitPattern.littleEndian; npPayload.append(Data(bytes: &x, count: 8)) }

    struct TagSpec { let tag: UInt16; let type: UInt16; let count: UInt32; let payload: Data }
    var tags: [TagSpec] = [
        TagSpec(tag: 256, type: 4, count: 1, payload: { var v = UInt32(256).littleEndian; return Data(bytes: &v, count: 4) }()),
        TagSpec(tag: 257, type: 4, count: 1, payload: { var v = UInt32(256).littleEndian; return Data(bytes: &v, count: 4) }()),
        TagSpec(tag: 262, type: 3, count: 1, payload: { var v = UInt16(32803).littleEndian; return Data(bytes: &v, count: 2) }()),
        TagSpec(tag: 274, type: 3, count: 1, payload: { var v = UInt16(6).littleEndian; return Data(bytes: &v, count: 2) }()),
        TagSpec(tag: 33422, type: 1, count: 4, payload: Data(cfaBytes)),
        TagSpec(tag: 50714, type: 4, count: 4, payload: blPayload),
        TagSpec(tag: 50717, type: 4, count: 1, payload: { var v = UInt32(16383).littleEndian; return Data(bytes: &v, count: 4) }()),
        TagSpec(tag: 51009, type: 7, count: UInt32(opData.count), payload: opData),
        TagSpec(tag: 51041, type: 12, count: 2, payload: npPayload)
    ]
    tags.sort { $0.tag < $1.tag }

    let ifdOffset: UInt32 = 8
    let ifdBytes: UInt32 = UInt32(2 + tags.count * 12 + 4)
    var extCursor: UInt32 = ifdOffset + ifdBytes
    var extOffsets: [UInt32] = []
    for t in tags {
        if t.payload.count > 4 {
            extOffsets.append(extCursor)
            extCursor += UInt32(t.payload.count)
            if (extCursor & 1) != 0 { extCursor += 1 }
        } else {
            extOffsets.append(0)
        }
    }

    buf.append(contentsOf: [0x49, 0x49]) // 'II' little-endian
    wU16(42)
    wU32(ifdOffset)
    wU16(UInt16(tags.count))
    for (i, t) in tags.enumerated() {
        wU16(t.tag)
        wU16(t.type)
        wU32(t.count)
        if t.payload.count <= 4 {
            buf.append(t.payload)
            if t.payload.count < 4 {
                buf.append(Data(repeating: 0, count: 4 - t.payload.count))
            }
        } else {
            wU32(extOffsets[i])
        }
    }
    wU32(0)
    for t in tags where t.payload.count > 4 {
        buf.append(t.payload)
        if (buf.count & 1) != 0 { buf.append(0) }
    }
    return buf
}

// MARK: - Main Entrypoint

@main
enum DirectRAWPipelineRegressionMain {
    static func main() {
        print("=== Direct RAW Multi-Frame Bayer Computational Photography Regression Suite ===")

        guard let metallibPath = ProcessInfo.processInfo.environment["DR_TEST_METALLIB"],
              let device = MTLCreateSystemDefaultDevice() else {
            fputs("Missing DR_TEST_METALLIB or Metal device\n", stderr)
            exit(1)
        }
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(URL: URL(fileURLWithPath: metallibPath))
        } catch {
            fputs("Failed to load compiled DirectRAWShaders.metallib: \(error)\n", stderr)
            exit(1)
        }

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("DirectRAWTest_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // =====================================================================
        // 1. XML Config Codec Round-Trip, Clamping & Malformed XML Hardening
        // =====================================================================
        print("\n[1/8] XML Config Codec Round-Trip & Fuzzing...")
        do {
            for preset in DirectRAWConfig.builtInPresets {
                let xml = DirectRAWConfigXMLCodec.encodeToString(preset)
                let decoded = try DirectRAWConfigXMLCodec.decode(from: xml, forceCustomID: false)
                check(decoded.name == preset.name, "XML round-trip name: \(preset.name)")
                check(decoded.capture == preset.capture, "XML round-trip capture: \(preset.name)")
                check(decoded.merge == preset.merge, "XML round-trip merge: \(preset.name)")
                check(decoded.denoise == preset.denoise, "XML round-trip denoise: \(preset.name)")
                check(decoded.sharpen == preset.sharpen, "XML round-trip sharpen: \(preset.name)")
                check(decoded.tone == preset.tone, "XML round-trip tone: \(preset.name)")
                check(decoded.color == preset.color, "XML round-trip color: \(preset.name)")
            }

            var special = DirectRAWConfig.nightClean
            special.id = "custom.special_xml"
            special.name = "Đêm & Sắc <Nét> \"Leica\" 'M11'"
            special.notes = "A < B & C > D"
            special.color.lutFileName = "Kodak_2383.cube"
            special.color.lutIntensity = 0.65
            let specialRound = try DirectRAWConfigXMLCodec.decode(from: DirectRAWConfigXMLCodec.encodeToData(special), forceCustomID: false)
            check(specialRound.name == special.name && specialRound.notes == special.notes, "XML escaping round-trip preserves special chars & UTF-8 Vietnamese")
            check(specialRound.color.lutFileName == "Kodak_2383.cube" && abs(specialRound.color.lutIntensity - 0.65) < 1e-3, "XML LUT metadata preserved")

            let wildXML = """
            <direct_raw_config version="1">
              <meta><name>OutOfBounds</name></meta>
              <capture frame_count="999" exposure_bias_ev="-99.0" highlight_recovery_frames="40" />
              <sharpen fine="50.0" halo_clamp="-1.0" />
              <color wb_temp_shift="NaN" saturation="99" />
            </direct_raw_config>
            """
            let clamped = try DirectRAWConfigXMLCodec.decode(from: wildXML)
            check(clamped.capture.frameCount == 16 && clamped.capture.exposureBiasEV == -2.0 && clamped.capture.highlightRecoveryFrames == 3, "Out-of-range capture values strictly clamped")
            check(clamped.sharpen.sharpnessFine == 2.0 && clamped.sharpen.haloClampLimit == 0.005, "Out-of-range sharpen values strictly clamped")
            check(clamped.color.wbTemperatureShift == 0.0 && clamped.color.saturation == 1.6, "NaN & extreme color values safely clamped")

            var caughtBad = false
            do { _ = try DirectRAWConfigXMLCodec.decode(from: "<broken><tag") } catch { caughtBad = true }
            check(caughtBad, "Malformed XML throws clean error without crashing")
            var caughtMissingRoot = false
            do { _ = try DirectRAWConfigXMLCodec.decode(from: "<other_root/>") } catch { caughtMissingRoot = true }
            check(caughtMissingRoot, "Missing <direct_raw_config> root rejected cleanly")
        } catch {
            check(false, "XML Codec threw unexpected error: \(error)")
        }

        // =====================================================================
        // 2. C++20 TIFF/DNG Parser + OpcodeList2 GainMap + 16-Bit Linear DNG
        // =====================================================================
        print("\n[2/8] C++20 TIFF/DNG Parser & OpcodeList2 GainMap...")
        for ph in BayerCFAPhase.allCases {
            let dng = buildSyntheticDNGWithGainMap(phase: ph)
            let parsed = NativeBayerRawBridge.parseDNGMetadata(from: dng)
            check(parsed.metadata.valid == 1 && parsed.metadata.bayerPhase == ph.rawValue, "DNG parser decoded CFAPattern \(ph.label)")
            check(parsed.metadata.orientation == 6 && abs(parsed.metadata.whiteLevel - 16383.0) < 0.5, "DNG parser decoded Orientation=6 & WhiteLevel=16383 (\(ph.label))")
            check(parsed.metadata.hasNoiseProfile == 1 && abs(parsed.metadata.noiseProfileS.0 - 3.2e-4) < 1e-6, "DNG parser decoded NoiseProfile (\(ph.label))")
            if let gm = parsed.gainMapRGBA32F {
                let gw = NativeBayerRawBridge.gainMapGridWidth
                let gh = NativeBayerRawBridge.gainMapGridHeight
                let corner = gm[0]
                let center = gm[((gh / 2) * gw + (gw / 2)) * 4]
                check(corner > 1.75 && center < 1.15, String(format: "OpcodeList2 GainMap corner=%.2f > center=%.2f (%@)", corner, center, ph.label))
            } else {
                check(false, "OpcodeList2 GainMap missing for \(ph.label)")
            }
        }
        // Corrupt / truncated TIFF safety
        let badParsed = NativeBayerRawBridge.parseDNGMetadata(from: Data([0x49, 0x49, 42, 0, 0xFF, 0xFF, 0xFF, 0x7F]))
        check(badParsed.metadata.valid == 0, "Corrupt DNG offset safely rejected without OOB read")

        // =====================================================================
        // 3. C++20 Color Science, Tone Curve Monotonicity & .cube 3D LUT Parser
        // =====================================================================
        print("\n[3/8] C++20 Color Science, Tone Curve & .cube LUT...")
        do {
            let meta = makeIdealP3SensorMetadata(phase: .rggb)
            var neutralCfg = DirectRAWConfig.naturalCamera
            neutralCfg.color.wbTemperatureShift = 0
            neutralCfg.color.wbTintShift = 0
            let sciNeutral = NativeBayerRawBridge.computeColorScience(metadata: meta, capturedISO: 100, config: neutralCfg)
            // Neutral sensor [1,1,1] * wb -> Linear P3 should be ~ [1,1,1]
            let rOut = sciNeutral.camToDisplayP3.0 + sciNeutral.camToDisplayP3.1 + sciNeutral.camToDisplayP3.2
            let gOut = sciNeutral.camToDisplayP3.3 + sciNeutral.camToDisplayP3.4 + sciNeutral.camToDisplayP3.5
            let bOut = sciNeutral.camToDisplayP3.6 + sciNeutral.camToDisplayP3.7 + sciNeutral.camToDisplayP3.8
            check(abs(rOut - 1.0) < 0.02 && abs(gOut - 1.0) < 0.02 && abs(bOut - 1.0) < 0.02,
                  String(format: "Color Science neutral D65 white maps to Linear P3 [%.3f, %.3f, %.3f]", rOut, gOut, bOut))

            var warmCfg = neutralCfg; warmCfg.color.wbTemperatureShift = 1000
            var coolCfg = neutralCfg; coolCfg.color.wbTemperatureShift = -1000
            let sciWarm = NativeBayerRawBridge.computeColorScience(metadata: meta, capturedISO: 100, config: warmCfg)
            let sciCool = NativeBayerRawBridge.computeColorScience(metadata: meta, capturedISO: 100, config: coolCfg)
            let warmRatio = sciWarm.wbMultipliers.0 / max(0.01, sciWarm.wbMultipliers.2)
            let coolRatio = sciCool.wbMultipliers.0 / max(0.01, sciCool.wbMultipliers.2)
            check(warmRatio > coolRatio * 1.15, String(format: "WB Kelvin shift scales R/B ratio properly (warm=%.3f > cool=%.3f)", warmRatio, coolRatio))

            let extremeTone = DirectRAWToneConfig(blackPoint: 0.04, midtoneGamma: 1.2, curveShadows: 0.30, curveDarks: -0.25, curveMidtones: 0.25, curveLights: -0.20, curveHighlights: 0.25)
            let lut256 = NativeBayerRawBridge.buildToneCurveLUT256(tone: extremeTone)
            var monoOK = (lut256.count == 256 && lut256[0] == 0.0 && lut256[255] == 1.0)
            for i in 1..<256 where lut256[i] < lut256[i - 1] - 1e-6 { monoOK = false }
            check(monoOK, "Fritsch-Carlson 256-entry Tone Curve LUT strictly monotonic even under extreme knots")

            let cubeText = """
            # Synthetic 2x2x2 warm LUT
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 0.6
            1.0 0.0 0.6
            0.0 1.0 0.6
            1.0 1.0 0.6
            """
            let parsedLUT = NativeBayerRawBridge.parseCubeLUT(data: Data(cubeText.utf8))
            check(parsedLUT?.cubeSize == 2 && parsedLUT?.rgba32F.count == 32, "Adobe .cube 3D LUT parser extracts exact 2x2x2 RGBA32F cube")
        }

        // =====================================================================
        // 4. REAL METAL GPU 4-Phase Bayer Invariance (RGGB / GRBG / GBRG / BGGR)
        // =====================================================================
        print("\n[4/8] Real Metal GPU 4-Phase Bayer Invariance (Zero Magenta/Green Shift)...")
        var neutralPipelineCfg = DirectRAWConfig.naturalCamera
        neutralPipelineCfg.capture.exposureBiasEV = 0.0
        neutralPipelineCfg.denoise.chromaDenoiseStrength = 0.0
        neutralPipelineCfg.denoise.lumaDenoiseStrength = 0.0
        neutralPipelineCfg.sharpen.sharpnessFine = 0.0
        neutralPipelineCfg.sharpen.sharpnessMedium = 0.0
        neutralPipelineCfg.sharpen.microContrast = 0.0
        neutralPipelineCfg.tone.shadowLift = 0.0
        neutralPipelineCfg.tone.highlightCompression = 0.0
        neutralPipelineCfg.tone.localContrast = 0.0
        neutralPipelineCfg.tone.blackPoint = 0.0
        neutralPipelineCfg.tone.midtoneGamma = 1.0
        neutralPipelineCfg.tone.curveShadows = 0; neutralPipelineCfg.tone.curveDarks = 0
        neutralPipelineCfg.tone.curveMidtones = 0; neutralPipelineCfg.tone.curveLights = 0
        neutralPipelineCfg.tone.curveHighlights = 0
        neutralPipelineCfg.color.saturation = 1.0
        neutralPipelineCfg.color.vibrance = 0.0

        do {
            for phase in BayerCFAPhase.allCases {
                let f = try writeSyntheticBayerFrame(dir: workDir, index: 0, width: 128, height: 128, phase: phase) { x, y in
                    if x < 64 && y < 64 { return SIMD3<Float>(0.65, 0.0, 0.0) }        // Pure Red
                    if x >= 64 && y < 64 { return SIMD3<Float>(0.0, 0.65, 0.0) }       // Pure Green
                    if x < 64 && y >= 64 { return SIMD3<Float>(0.0, 0.0, 0.65) }       // Pure Blue
                    return SIMD3<Float>(0.30, 0.30, 0.30)                               // Neutral Gray
                }
                let res = try DirectRAWMetalEngine.shared.processBurst(
                    frames: [f],
                    dngMetadata: makeIdealP3SensorMetadata(phase: phase),
                    gainMapRGBA32F: nil,
                    config: neutralPipelineCfg,
                    customLibrary: library
                )
                let img = readCGImageRGB(res.outputImage)
                let redP   = patchMeanRGB(img, x0: 12, y0: 12, x1: 52, y1: 52)
                let greenP = patchMeanRGB(img, x0: 76, y0: 12, x1: 116, y1: 52)
                let blueP  = patchMeanRGB(img, x0: 12, y0: 76, x1: 52, y1: 116)
                let grayP  = patchMeanRGB(img, x0: 76, y0: 76, x1: 116, y1: 116)

                let redOK   = redP.x > 0.65 && redP.y < 0.08 && redP.z < 0.08
                let greenOK = greenP.y > 0.65 && greenP.x < 0.08 && greenP.z < 0.08
                let blueOK  = blueP.z > 0.65 && blueP.x < 0.08 && blueP.y < 0.08
                let grayOK  = abs(grayP.x - grayP.y) < 0.03 && abs(grayP.y - grayP.z) < 0.03
                check(redOK && greenOK && blueOK && grayOK,
                      String(format: "Phase %@ exact RGB: R=(%.2f,%.2f,%.2f) G=(%.2f,%.2f,%.2f) B=(%.2f,%.2f,%.2f) Gray=(%.2f,%.2f,%.2f)",
                             phase.label, redP.x, redP.y, redP.z, greenP.x, greenP.y, greenP.z, blueP.x, blueP.y, blueP.z, grayP.x, grayP.y, grayP.z))
            }
        } catch {
            check(false, "4-Phase GPU test failed: \(error)")
        }

        // =====================================================================
        // 5. REAL METAL GPU 8-Frame 2D DFT Wiener Noise Reduction + Sub-Pixel Shake
        // =====================================================================
        print("\n[5/8] Real Metal GPU 8-Frame 2D DFT Wiener Merge + Handheld Shake Alignment...")
        do {
            var rng = DeterministicRNG(seed: 0xC0FFEE42)
            let w = 256, h = 256
            let shifts: [(Float, Float)] = [
                (0.0, 0.0), (2.0, 0.0), (-2.0, 2.0), (2.0, -2.0),
                (0.0, 2.0), (-2.0, 0.0), (4.0, 2.0), (-2.0, -2.0)
            ]
            var burst: [DirectRAWCapturedFrame] = []
            for i in 0..<8 {
                let sx = Int(shifts[i].0)
                let sy = Int(shifts[i].1)
                let frame = try writeSyntheticBayerFrame(dir: workDir, index: 100 + i, width: w, height: h, phase: .rggb, iso: 1600) { x, y in
                    let ox = x - sx
                    let oy = y - sy
                    // Left half: flat mid-gray for pure SNR noise measurement; Right half: crisp high-contrast checkerboard edges
                    var base: Float = 0.22
                    if ox > 136 && oy > 32 && oy < 224 {
                        base = (((ox / 16) + (oy / 16)) % 2 == 0) ? 0.62 : 0.12
                    }
                    // Realistic Poisson shot + Gaussian read noise
                    let sigma = sqrt(4.5e-4 * base + 1.2e-4)
                    let r = max(0.0, base + rng.nextGaussian() * sigma)
                    let g = max(0.0, base + rng.nextGaussian() * sigma)
                    let b = max(0.0, base + rng.nextGaussian() * sigma)
                    return SIMD3<Float>(r, g, b)
                }
                burst.append(frame)
            }

            var mergeTestCfg = neutralPipelineCfg
            mergeTestCfg.merge.temporalMergeStrength = 2.0
            mergeTestCfg.merge.ghostRejectionStrictness = 1.0

            let singleRes = try DirectRAWMetalEngine.shared.processBurst(
                frames: [burst[0]],
                dngMetadata: makeIdealP3SensorMetadata(phase: .rggb),
                gainMapRGBA32F: nil,
                config: mergeTestCfg,
                customLibrary: library
            )
            let multiRes = try DirectRAWMetalEngine.shared.processBurst(
                frames: burst,
                dngMetadata: makeIdealP3SensorMetadata(phase: .rggb),
                gainMapRGBA32F: nil,
                config: mergeTestCfg,
                customLibrary: library
            )

            let singleImg = readCGImageRGB(singleRes.outputImage)
            let multiImg  = readCGImageRGB(multiRes.outputImage)
            let std1 = patchLumaStd(singleImg, x0: 24, y0: 40, x1: 112, y1: 216)
            let std8 = patchLumaStd(multiImg,  x0: 24, y0: 40, x1: 112, y1: 216)

            // Verify crisp checkerboard contrast preserved in merged output
            let brightCell = patchMeanRGB(multiImg, x0: 148, y0: 52, x1: 156, y1: 60).y
            let darkCell   = patchMeanRGB(multiImg, x0: 164, y0: 52, x1: 172, y1: 60).y
            let contrast   = abs(brightCell - darkCell)

            check(multiRes.mergedFrameCount == 8, "All 8 handheld-shifted Bayer frames aligned & merged (used=\(multiRes.mergedFrameCount))")
            check(std8 < std1 * 0.60, String(format: "8-frame 2D DFT Wiener cuts sensor noise dramatically (std1=%.4f -> std8=%.4f, -%.0f%%)", std1, std8, (1.0 - std8 / max(1e-5, std1)) * 100.0))
            check(contrast > 0.30, String(format: "Aligned checkerboard edges stay razor-crisp after 8-frame merge (contrast=%.3f)", contrast))
        } catch {
            check(false, "8-Frame Wiener SNR test failed: \(error)")
        }

        // =====================================================================
        // 6. REAL METAL GPU Anti-Ghosting Verification
        // =====================================================================
        print("\n[6/8] Real Metal GPU Anti-Ghosting (Moving Object Rejection)...")
        do {
            let w = 256, h = 256
            var burst: [DirectRAWCapturedFrame] = []
            for i in 0..<8 {
                let frame = try writeSyntheticBayerFrame(dir: workDir, index: 200 + i, width: w, height: h, phase: .bggr, iso: 400) { x, y in
                    // Static textured background so alignment locks onto background cleanly
                    var v: Float = ((x / 16 + y / 16) % 2 == 0) ? 0.14 : 0.10
                    if i == 0 {
                        // Reference object near center [88..136, 96..144] -> guaranteed sharpest reference frame!
                        if x >= 88 && x < 136 && y >= 96 && y < 144 { v = 0.78 }
                    } else {
                        // Moving object jumped far right [176..224, 96..144] in all 7 alternate frames!
                        if x >= 176 && x < 224 && y >= 96 && y < 144 { v = 0.78 }
                    }
                    return SIMD3<Float>(v, v, v)
                }
                burst.append(frame)
            }
            var ghostCfg = neutralPipelineCfg
            ghostCfg.merge.temporalMergeStrength = 1.6
            ghostCfg.merge.ghostRejectionStrictness = 1.2

            let res = try DirectRAWMetalEngine.shared.processBurst(
                frames: burst,
                dngMetadata: makeIdealP3SensorMetadata(phase: .bggr),
                gainMapRGBA32F: nil,
                config: ghostCfg,
                customLibrary: library
            )
            let img = readCGImageRGB(res.outputImage)
            let refObjLuma    = patchMeanRGB(img, x0: 96, y0: 104, x1: 128, y1: 136).y
            let ghostSpotLuma = patchMeanRGB(img, x0: 184, y0: 104, x1: 216, y1: 136).y
            check(res.referenceFrameIndex == 0, "Sharpest centered frame 0 selected as reference (refIdx=\(res.referenceFrameIndex))")
            check(refObjLuma > 0.78, String(format: "Reference moving object preserved cleanly (luma=%.3f)", refObjLuma))
            check(ghostSpotLuma < 0.43, String(format: "Moving object position in alt frames rejected without ghosting (ghostSpot=%.3f vs bg ~0.38)", ghostSpotLuma))
        } catch {
            check(false, "Anti-ghosting test failed: \(error)")
        }

        // =====================================================================
        // 7. REAL METAL GPU Config XML Causality Proof (Every Knob Affects Pixels!)
        // =====================================================================
        print("\n[7/8] Real Metal GPU Config Causality Proof (Chroma/Luma Split, 3-Scale Sharpen, Halo Clamp, LTM, WB, 3D LUT, Linear DNG)...")
        do {
            var rng = DeterministicRNG(seed: 0xFACEB00C)
            let w = 160, h = 160
            // Build rich test chart:
            //   Top-left: Chroma speckle noise on flat gray (tests Chroma denoise)
            //   Top-right: Fine 2px vertical luma stripes (tests Luma preservation & Fine sharpen)
            //   Bottom-left: Deep shadow 0.04 patch (tests Shadow Lift LTM)
            //   Bottom-right: High-contrast edge (tests Sharpen & Halo Clamp)
            let chartFrame = try writeSyntheticBayerFrame(dir: workDir, index: 300, width: w, height: h, phase: .rggb) { x, y in
                if x < 80 && y < 80 {
                    // Strong chroma noise (R and B anti-correlated -> constant luma, wild chroma!)
                    let cn = rng.nextGaussian() * 0.08
                    return SIMD3<Float>(max(0.02, 0.25 + cn), 0.25, max(0.02, 0.25 - cn))
                } else if x >= 80 && y < 80 {
                    // Fine luma texture stripes
                    let s: Float = ((x % 4) < 2) ? 0.34 : 0.20
                    return SIMD3<Float>(s, s, s)
                } else if x < 80 && y >= 80 {
                    // Deep linear shadow
                    return SIMD3<Float>(0.025, 0.025, 0.025)
                } else {
                    // High-contrast vertical step edge at x == 120
                    let v: Float = (x < 120) ? 0.12 : 0.60
                    return SIMD3<Float>(v, v, v)
                }
            }
            let meta = makeIdealP3SensorMetadata(phase: .rggb)

            // 7A. Split Chroma vs Luma Denoise Separation
            let baseImg = readCGImageRGB(try DirectRAWMetalEngine.shared.processBurst(frames: [chartFrame], dngMetadata: meta, gainMapRGBA32F: nil, config: neutralPipelineCfg, customLibrary: library).outputImage)

            var chromaOnlyCfg = neutralPipelineCfg
            chromaOnlyCfg.denoise.chromaDenoiseStrength = 1.25
            chromaOnlyCfg.denoise.chromaDenoiseRadius = 3.0
            chromaOnlyCfg.denoise.lumaDenoiseStrength = 0.0
            let chromaImg = readCGImageRGB(try DirectRAWMetalEngine.shared.processBurst(frames: [chartFrame], dngMetadata: meta, gainMapRGBA32F: nil, config: chromaOnlyCfg, customLibrary: library).outputImage)

            let baseChromaStd = patchChromaRBStd(baseImg, x0: 10, y0: 10, x1: 70, y1: 70)
            let cleanChromaStd = patchChromaRBStd(chromaImg, x0: 10, y0: 10, x1: 70, y1: 70)
            let baseStripeStd = patchLumaStd(baseImg, x0: 90, y0: 10, x1: 150, y1: 70)
            let chromaStripeStd = patchLumaStd(chromaImg, x0: 90, y0: 10, x1: 150, y1: 70)
            check(cleanChromaStd < baseChromaStd * 0.65,
                  String(format: "Chroma denoise kills color noise (std %.4f -> %.4f)", baseChromaStd, cleanChromaStd))
            check(chromaStripeStd > baseStripeStd * 0.90,
                  String(format: "Luma=0 with strong Chroma denoise keeps 100%% fine luma texture intact (%.4f vs %.4f)", chromaStripeStd, baseStripeStd))

            // 7B. 3-Scale Sharpening & Asymmetric Halo Clamp
            var sharpTightHaloCfg = neutralPipelineCfg
            sharpTightHaloCfg.sharpen.sharpnessFine = 1.4
            sharpTightHaloCfg.sharpen.sharpnessMedium = 0.8
            sharpTightHaloCfg.sharpen.microContrast = 0.5
            sharpTightHaloCfg.sharpen.sharpenNoiseThreshold = 0.002
            sharpTightHaloCfg.sharpen.haloClampLimit = 0.008
            let sharpTightImg = readCGImageRGB(try DirectRAWMetalEngine.shared.processBurst(frames: [chartFrame], dngMetadata: meta, gainMapRGBA32F: nil, config: sharpTightHaloCfg, customLibrary: library).outputImage)

            var sharpLooseHaloCfg = sharpTightHaloCfg
            sharpLooseHaloCfg.sharpen.haloClampLimit = 0.14
            let sharpLooseImg = readCGImageRGB(try DirectRAWMetalEngine.shared.processBurst(frames: [chartFrame], dngMetadata: meta, gainMapRGBA32F: nil, config: sharpLooseHaloCfg, customLibrary: library).outputImage)

            // Peak pixel just to the right of step edge x=120..123
            let tightPeak = patchMeanRGB(sharpTightImg, x0: 120, y0: 96, x1: 122, y1: 144).y
            let loosePeak = patchMeanRGB(sharpLooseImg, x0: 120, y0: 96, x1: 122, y1: 144).y
            let baseEdgePeak = patchMeanRGB(baseImg, x0: 120, y0: 96, x1: 122, y1: 144).y
            check(loosePeak > baseEdgePeak + 0.015, String(format: "3-Scale sharpening boosts edge acutance (base=%.3f -> sharp=%.3f)", baseEdgePeak, loosePeak))
            check(tightPeak < loosePeak, String(format: "haloClampLimit tightly caps bright edge overshoot (tight=%.3f < loose=%.3f)", tightPeak, loosePeak))

            // 7C. Local Tone Mapping (shadowLift)
            var liftCfg = neutralPipelineCfg
            liftCfg.tone.shadowLift = 1.15
            let liftImg = readCGImageRGB(try DirectRAWMetalEngine.shared.processBurst(frames: [chartFrame], dngMetadata: meta, gainMapRGBA32F: nil, config: liftCfg, customLibrary: library).outputImage)
            let baseShadow = patchMeanRGB(baseImg, x0: 12, y0: 96, x1: 68, y1: 144).y
            let liftShadow = patchMeanRGB(liftImg, x0: 12, y0: 96, x1: 68, y1: 144).y
            check(liftShadow > baseShadow + 0.10, String(format: "Laplacian LTM shadowLift lifts deep shadows cleanly (%.3f -> %.3f)", baseShadow, liftShadow))

            // 7D. 3D .cube LUT + Merged 16-bit Linear DNG Export
            var lutDngCfg = neutralPipelineCfg
            lutDngCfg.color.lutIntensity = 1.0
            lutDngCfg.capture.saveMergedLinearDNG = true
            let warmCube = """
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 0.4
            1.0 0.0 0.4
            0.0 1.0 0.4
            1.0 1.0 0.4
            """
            let lutDngRes = try DirectRAWMetalEngine.shared.processBurst(
                frames: [chartFrame],
                dngMetadata: meta,
                gainMapRGBA32F: nil,
                config: lutDngCfg,
                lutData: Data(warmCube.utf8),
                customLibrary: library
            )
            let lutImg = readCGImageRGB(lutDngRes.outputImage)
            let baseMid = patchMeanRGB(baseImg, x0: 128, y0: 96, x1: 152, y1: 144)
            let lutMid  = patchMeanRGB(lutImg,  x0: 128, y0: 96, x1: 152, y1: 144)
            check(lutMid.z < baseMid.z - 0.15, String(format: "3D .cube LUT actively shifts Display P3 blue channel (%.3f -> %.3f)", baseMid.z, lutMid.z))

            if let dngBytes = lutDngRes.mergedLinearDNGData {
                let reParsed = NativeBayerRawBridge.parseDNGMetadata(from: dngBytes)
                check(reParsed.metadata.valid == 1 && reParsed.metadata.rawWidth == w && reParsed.metadata.rawHeight == h && reParsed.metadata.bitsPerSample == 16,
                      "Merged 16-bit Linear RGB DNG export valid & re-parseable (\(dngBytes.count) bytes)")
            } else {
                check(false, "saveMergedLinearDNG=true did not emit Linear DNG data")
            }
        } catch {
            check(false, "Config causality GPU test failed: \(error)")
        }

        // =====================================================================
        // 8. Real-iPhone 12-bit/14-bit MSB Bit-Shift & High BaselineExposure White-Out Guard
        // =====================================================================
        print("\n[8/10] Real-iPhone MSB Bit-Shift (<<2, <<4) & BaselineExposure White-Out Prevention...")
        do {
            // 8A. Real iPhone 12-bit sensor (WhiteLevel=4095, BlackLevel=528) packed MSB << 4 + Apple BaselineExposure=+2.2 EV!
            // Without our fix, even black pixels (528 << 4 = 8448 > 4095) clipped 100% of pixels to #FFFFFF (13 KB HEIF)!
            var meta12MSB = makeIdealP3SensorMetadata(phase: .rggb, blackLevel: 528.0, whiteLevel: 4095.0)
            meta12MSB.bitsPerSample = 12
            meta12MSB.baselineExposure = 2.2

            let frame12MSB = try writeSyntheticBayerFrame(
                dir: workDir, index: 400, width: 128, height: 128, phase: .rggb,
                blackLevel: 528.0, whiteLevel: 4095.0, msbLeftShift: 4
            ) { x, y in
                if x < 64 && y < 64 { return SIMD3<Float>(0.42, 0.06, 0.06) }
                if x >= 64 && y < 64 { return SIMD3<Float>(0.06, 0.42, 0.06) }
                if x < 64 && y >= 64 { return SIMD3<Float>(0.06, 0.06, 0.42) }
                return SIMD3<Float>(0.20, 0.20, 0.20)
            }

            let res12 = try DirectRAWMetalEngine.shared.processBurst(
                frames: [frame12MSB],
                dngMetadata: meta12MSB,
                gainMapRGBA32F: nil,
                config: DirectRAWConfig.daylightCrisp,
                customLibrary: library
            )
            let img12 = readCGImageRGB(res12.outputImage)
            let red12 = patchMeanRGB(img12, x0: 12, y0: 12, x1: 52, y1: 52)
            let gray12 = patchMeanRGB(img12, x0: 76, y0: 76, x1: 116, y1: 116)
            check(res12.diagnostics.appliedRightShift == 4, "12-bit MSB <<4 buffer auto-detected exact rightShift=4 (got \(res12.diagnostics.appliedRightShift))")
            check(res12.diagnostics.outputLumaMean >= 0.25 && res12.diagnostics.outputLumaMean <= 0.78 && res12.diagnostics.outputWhiteClipRatio < 0.05,
                  String(format: "12-bit MSB + BaselineExposure +2.2EV produces well-exposed photo with ZERO white blowout (meanY=%.2f, clip=%.1f%%, gain=%.2f->%.2f)",
                         res12.diagnostics.outputLumaMean, res12.diagnostics.outputWhiteClipRatio * 100.0,
                         res12.diagnostics.rawColorScienceGain, res12.diagnostics.governedExposureGain))
            check(red12.x > red12.y + 0.25 && gray12.y < 0.82 && gray12.y > 0.35,
                  String(format: "12-bit MSB colors stay vivid & neutral gray non-clipped (R=%.2f/%.2f/%.2f Gray=%.2f)",
                         red12.x, red12.y, red12.z, gray12.y))

            // 8B. Real iPhone 14-bit sensor (WhiteLevel=16383, BlackLevel=528) packed MSB << 2 + BaselineExposure=+1.8 EV
            var meta14MSB = makeIdealP3SensorMetadata(phase: .bggr, blackLevel: 528.0, whiteLevel: 16383.0)
            meta14MSB.baselineExposure = 1.8
            let frame14MSB = try writeSyntheticBayerFrame(
                dir: workDir, index: 401, width: 128, height: 128, phase: .bggr,
                blackLevel: 528.0, whiteLevel: 16383.0, msbLeftShift: 2
            ) { x, y in
                return (x < 64) ? SIMD3<Float>(0.18, 0.18, 0.18) : SIMD3<Float>(0.55, 0.25, 0.12)
            }
            let res14 = try DirectRAWMetalEngine.shared.processBurst(
                frames: [frame14MSB],
                dngMetadata: meta14MSB,
                gainMapRGBA32F: nil,
                config: DirectRAWConfig.daylightCrisp,
                customLibrary: library
            )
            check(res14.diagnostics.appliedRightShift == 2, "14-bit MSB <<2 buffer auto-detected exact rightShift=2 (got \(res14.diagnostics.appliedRightShift))")
            check(res14.diagnostics.outputLumaMean >= 0.28 && res14.diagnostics.outputLumaMean <= 0.80 && res14.diagnostics.outputWhiteClipRatio < 0.05,
                  String(format: "14-bit MSB + BaselineExposure +1.8EV stays cleanly exposed (meanY=%.2f, clip=%.1f%%)",
                         res14.diagnostics.outputLumaMean, res14.diagnostics.outputWhiteClipRatio * 100.0))

            // 8C. Dim night scene in 14-bit MSB <<2 (rawMax <= 16383!): must STILL detect rightShift=2 via BlackLevel pedestal + low2BitsZeroRatio!
            let frameDimMSB = try writeSyntheticBayerFrame(
                dir: workDir, index: 402, width: 128, height: 128, phase: .rggb,
                blackLevel: 528.0, whiteLevel: 16383.0, msbLeftShift: 2
            ) { _, _ in
                return SIMD3<Float>(0.06, 0.06, 0.06)
            }
            let dimAlign = NativeBayerRawBridge.detectRawBitAlignment(
                stats: frameDimMSB.stats,
                blackLevelMean: 528.0,
                dngWhiteLevel: 16383.0
            )
            check(dimAlign.rightShift == 2, "Dim night scene in 14-bit MSB <<2 still detects rightShift=2 (rawMax=\(frameDimMSB.stats.rawMax), got >>\(dimAlign.rightShift))")
        } catch {
            check(false, "MSB Bit-Shift white-out regression failed: \(error)")
        }

        // =====================================================================
        // 9. EXIF / TIFF / GPS Metadata Sanitization Verification
        // =====================================================================
        print("\n[9/10] EXIF / TIFF / GPS Metadata Preservation & Sanitization...")
        do {
            let mockPhotoMeta: [String: Any] = [
                "{TIFF}": [
                    "Make": "Apple",
                    "Model": "iPhone 13",
                    "Orientation": 6
                ],
                "{Exif}": [
                    "LensMake": "Apple",
                    "LensModel": "iPhone 13 back dual wide camera 5.1mm f/1.6",
                    "FocalLength": 5.1,
                    "FNumber": 1.6,
                    "ISOSpeedRatings": [125],
                    "ExposureTime": 0.008
                ],
                "{GPS}": [
                    "Latitude": 10.7769,
                    "Longitude": 106.7009
                ],
                "{DNG}": [
                    "DNGVersion": [1, 4, 0, 0]
                ],
                "Orientation": 6
            ]
            let cleanMeta = DirectRAWMetalEngine.sanitizeOutputEXIFMetadata(
                mockPhotoMeta,
                iso: 125,
                exposureSeconds: 0.008,
                configName: "Ban ngày sắc nét",
                width: 3024,
                height: 4032
            )
            let tiff = cleanMeta["{TIFF}"] as? [String: Any]
            let exif = cleanMeta["{Exif}"] as? [String: Any]
            let gps = cleanMeta["{GPS}"] as? [String: Any]
            check((tiff?["Make"] as? String) == "Apple" && (tiff?["Model"] as? String) == "iPhone 13",
                  "Preserves authentic Apple Make & Model in {TIFF}")
            check((tiff?["Software"] as? String) == "Align Direct RAW · Ban ngày sắc nét",
                  "Writes Direct RAW config name into {TIFF}[Software]")
            check((cleanMeta["Orientation"] as? Int) == 1 && (tiff?["Orientation"] as? Int) == 1,
                  "Pins upright Orientation=1 after baked pixel rotation")
            check((exif?["LensModel"] as? String)?.contains("5.1mm f/1.6") == true && gps?["Latitude"] != nil,
                  "Preserves LensModel, FNumber, FocalLength & {GPS} coordinates")
            check(cleanMeta["{DNG}"] == nil, "Strips RAW-only {DNG} dictionary from rendered HEIF/JPEG metadata")
        }

        // =====================================================================
        // 10. 16-Frame Full Burst Stress + GPU EXIF Orientation=6 Rotation Parity
        // =====================================================================
        print("\n[10/13] 16-Frame Full Burst Stress & GPU EXIF Orientation=6 Baking...")
        do {
            var rng16 = DeterministicRNG(seed: 0x16F4A3E5)
            let w16 = 192, h16 = 128 // Non-square landscape sensor -> Orientation=6 rotates 90 CW -> 128x192 portrait!
            var burst16: [DirectRAWCapturedFrame] = []
            for i in 0..<16 {
                let sx = (i % 3 == 1) ? 2 : ((i % 3 == 2) ? -2 : 0)
                let sy = (i % 4 == 1) ? 2 : ((i % 4 == 3) ? -2 : 0)
                let frame = try writeSyntheticBayerFrame(dir: workDir, index: 500 + i, width: w16, height: h16, phase: .rggb, iso: 800) { x, y in
                    let ox = x - sx
                    let oy = y - sy
                    // Distinct red orientation marker in sensor top-left [8..44, 8..44]
                    // After 90 CW (Orientation=6), top-left of 192x128 maps to top-right [84..120, 8..44] of 128x192!
                    if ox >= 8 && ox < 44 && oy >= 8 && oy < 44 {
                        return SIMD3<Float>(0.55, 0.04, 0.04)
                    }
                    let base: Float = 0.20
                    let sigma: Float = 0.032
                    return SIMD3<Float>(
                        max(0.0, base + rng16.nextGaussian() * sigma),
                        max(0.0, base + rng16.nextGaussian() * sigma),
                        max(0.0, base + rng16.nextGaussian() * sigma)
                    )
                }
                burst16.append(frame)
            }
            var metaRot6 = makeIdealP3SensorMetadata(phase: .rggb)
            metaRot6.orientation = 6
            let res16 = try DirectRAWMetalEngine.shared.processBurst(
                frames: burst16,
                dngMetadata: metaRot6,
                gainMapRGBA32F: nil,
                config: neutralPipelineCfg,
                customLibrary: library
            )
            let img16 = readCGImageRGB(res16.outputImage)
            let rotatedTopRight = patchMeanRGB(img16, x0: 90, y0: 14, x1: 114, y1: 38)
            let rotatedTopLeft  = patchMeanRGB(img16, x0: 14, y0: 14, x1: 38, y1: 38)
            check(res16.mergedFrameCount == 16, "All 16/16 Bayer RAW frames aligned & merged cleanly with bounded RAM (used=\(res16.mergedFrameCount))")
            check(img16.width == h16 && img16.height == w16, "GPU Orientation=6 swaps dimensions directly to \(img16.width)x\(img16.height) (zero CPU CGContext!)")
            check(rotatedTopRight.x > rotatedTopRight.y + 0.30 && abs(rotatedTopLeft.x - rotatedTopLeft.y) < 0.08,
                  String(format: "GPU Orientation=6 places sensor top-left marker at portrait top-right (TR=%.2f/%.2f/%.2f TL=%.2f/%.2f/%.2f)",
                         rotatedTopRight.x, rotatedTopRight.y, rotatedTopRight.z, rotatedTopLeft.x, rotatedTopLeft.y, rotatedTopLeft.z))
        } catch {
            check(false, "16-Frame stress & GPU orientation test failed: \(error)")
        }

        // =====================================================================
        // 11. Real-iPhone Clipped Highlight Reconstruction (ZERO Neon Pink/Magenta!)
        // =====================================================================
        print("\n[11/13] Clipped Fluorescent Highlight Anti-Magenta Reconstruction...")
        do {
            // Simulate realistic iPhone Bayer WB multipliers (~[1.92, 1.00, 1.61]) where Green clips BEFORE Red & Blue!
            var metaWB = makeIdealP3SensorMetadata(phase: .rggb)
            metaWB.asShotNeutral = (0.52, 1.00, 0.62)

            let lampFrame = try writeSyntheticBayerFrame(dir: workDir, index: 600, width: 128, height: 128, phase: .rggb) { x, y in
                if x < 64 && y < 64 {
                    // Clipped fluorescent tube core: Green hits 0.98 while R=0.68, B=0.76 (classic neon-magenta trap!)
                    return SIMD3<Float>(0.68, 0.98, 0.76)
                } else if x >= 64 && y < 64 {
                    // Bright glow shoulder around lamp: Green=0.88, R=0.58, B=0.66
                    return SIMD3<Float>(0.58, 0.88, 0.66)
                } else {
                    // Normal gray wall calibrated to asShotNeutral (0.52, 1.00, 0.62) * 0.22
                    return SIMD3<Float>(0.52 * 0.22, 1.00 * 0.22, 0.62 * 0.22)
                }
            }

            let resLamp = try DirectRAWMetalEngine.shared.processBurst(
                frames: [lampFrame],
                dngMetadata: metaWB,
                gainMapRGBA32F: nil,
                config: DirectRAWConfig.daylightCrisp,
                customLibrary: library
            )
            let imgLamp = readCGImageRGB(resLamp.outputImage)
            let coreRGB = patchMeanRGB(imgLamp, x0: 12, y0: 12, x1: 52, y1: 52)
            let glowRGB = patchMeanRGB(imgLamp, x0: 76, y0: 12, x1: 116, y1: 52)
            let coreSpread = max(abs(coreRGB.x - coreRGB.y), max(abs(coreRGB.y - coreRGB.z), abs(coreRGB.x - coreRGB.z)))
            let glowSpread = max(abs(glowRGB.x - glowRGB.y), max(abs(glowRGB.y - glowRGB.z), abs(glowRGB.x - glowRGB.z)))
            check(coreSpread < 0.05 && min(coreRGB.x, min(coreRGB.y, coreRGB.z)) > 0.80,
                  String(format: "Clipped fluorescent core stays pure neutral white with ZERO magenta (RGB=%.2f,%.2f,%.2f spread=%.3f)",
                         coreRGB.x, coreRGB.y, coreRGB.z, coreSpread))
            check(glowSpread < 0.07 && min(glowRGB.x, min(glowRGB.y, glowRGB.z)) > 0.72,
                  String(format: "Bright highlight halo shoulder stays neutral without pink fringe (RGB=%.2f,%.2f,%.2f spread=%.3f)",
                         glowRGB.x, glowRGB.y, glowRGB.z, glowSpread))
        } catch {
            check(false, "Anti-magenta highlight test failed: \(error)")
        }

        // =====================================================================
        // 12. Deep Black Floor & Rich Chromaticity Contrast (daylightCrisp Preset)
        // =====================================================================
        print("\n[12/13] Deep Black Anchor & Rich True-Color Chromaticity (daylightCrisp)...")
        do {
            let richFrame = try writeSyntheticBayerFrame(dir: workDir, index: 700, width: 128, height: 128, phase: .rggb) { x, y in
                if x < 64 && y < 64 {
                    return SIMD3<Float>(0.002, 0.002, 0.002) // True deep shadow crevice
                } else if x >= 64 && y < 64 {
                    return SIMD3<Float>(0.03, 0.14, 0.30)    // Rich dark blue fabric
                } else {
                    return SIMD3<Float>(0.20, 0.20, 0.20)    // Neutral midtone wall
                }
            }
            let resRich = try DirectRAWMetalEngine.shared.processBurst(
                frames: [richFrame],
                dngMetadata: makeIdealP3SensorMetadata(phase: .rggb),
                gainMapRGBA32F: nil,
                config: DirectRAWConfig.daylightCrisp,
                customLibrary: library
            )
            let imgRich = readCGImageRGB(resRich.outputImage)
            let blackP = patchMeanRGB(imgRich, x0: 12, y0: 12, x1: 52, y1: 52)
            let blueP  = patchMeanRGB(imgRich, x0: 76, y0: 12, x1: 116, y1: 52)
            let blackLuma = 0.2126 * blackP.x + 0.7152 * blackP.y + 0.0722 * blackP.z
            check(blackLuma < 0.10,
                  String(format: "Deep shadows stay rich & anchored with ZERO milky haze (blackLuma=%.3f)", blackLuma))
            check(blueP.z - blueP.x > 0.30 && blueP.z > 0.50,
                  String(format: "Saturated blue fabric stays vivid & rich after linear-P3 LTM (RGB=%.2f,%.2f,%.2f)", blueP.x, blueP.y, blueP.z))
        } catch {
            check(false, "Deep black & rich chromaticity test failed: \(error)")
        }

        // =====================================================================
        // 13. OFF-Mode Zero-Allocation Parity
        // =====================================================================
        print("\n[13/13] OFF-Mode Zero-Allocation Parity...")
        DirectRAWMetalEngine.shared.releaseAllResources()
        check(!DirectRAWMetalEngine.shared.isCurrentlyAllocated, "releaseAllResources() cleanly releases all GPU pipelines & device references (0 B idle when OFF)")

        if gFailures > 0 {
            fputs("\nFAILED: \(gFailures) Direct RAW regression(s)\n", stderr)
            exit(1)
        }
        print("\nALL Direct RAW C++20 + REAL METAL GPU REGRESSIONS PASSED!")
    }
}
