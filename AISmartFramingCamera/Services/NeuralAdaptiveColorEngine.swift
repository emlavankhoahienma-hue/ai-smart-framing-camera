import CoreGraphics
import CoreML
import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Fast 128px Image Photometric Telemetry (Pure CoreGraphics + Foundation, < 0.5 ms)

public struct AdaptiveColorTelemetry: Equatable, Sendable {
    public let meanLuminance: Double
    public let p05Luminance: Double
    public let p50Luminance: Double
    public let p95Luminance: Double
    public let shadowCrushFraction: Double
    public let highlightClipFraction: Double
    /// Positive = photo is too warm/yellow-red; Negative = photo is too cool/blue.
    public let warmthCast: Double
    /// Positive = photo has green cast; Negative = photo has magenta cast.
    public let tintCast: Double
    public let meanSaturation: Double
    public let skinToneFraction: Double

    public static let neutral = AdaptiveColorTelemetry(
        meanLuminance: 0.48,
        p05Luminance: 0.08,
        p50Luminance: 0.46,
        p95Luminance: 0.88,
        shadowCrushFraction: 0.02,
        highlightClipFraction: 0.01,
        warmthCast: 0.0,
        tintCast: 0.0,
        meanSaturation: 0.30,
        skinToneFraction: 0.0
    )

    public init(
        meanLuminance: Double,
        p05Luminance: Double,
        p50Luminance: Double,
        p95Luminance: Double,
        shadowCrushFraction: Double,
        highlightClipFraction: Double,
        warmthCast: Double,
        tintCast: Double,
        meanSaturation: Double,
        skinToneFraction: Double
    ) {
        self.meanLuminance = meanLuminance
        self.p05Luminance = p05Luminance
        self.p50Luminance = p50Luminance
        self.p95Luminance = p95Luminance
        self.shadowCrushFraction = shadowCrushFraction
        self.highlightClipFraction = highlightClipFraction
        self.warmthCast = warmthCast
        self.tintCast = tintCast
        self.meanSaturation = meanSaturation
        self.skinToneFraction = skinToneFraction
    }

    public static func analyze(cgImage: CGImage, maxSampleSide: Int = 128) -> AdaptiveColorTelemetry {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 2, srcH >= 2 else { return .neutral }

        let scale = min(1.0, Double(maxSampleSide) / Double(max(srcW, srcH)))
        let w = max(16, Int(round(Double(srcW) * scale)))
        let h = max(16, Int(round(Double(srcH) * scale)))
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: h * bytesPerRow)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return .neutral
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let total = w * h
        guard total > 0 else { return .neutral }

        var lumaHist = [Int](repeating: 0, count: 256)
        var lumaSum = 0.0
        var satSum = 0.0
        var shadowCrush = 0
        var highlightClip = 0
        var skinCount = 0

        // Gray-world accumulator weighted toward midtone near-neutral pixels (avoids saturated foliage/sky fooling WB!)
        var wbWeightSum = 0.0
        var wbRSum = 0.0
        var wbGSum = 0.0
        var wbBSum = 0.0

        for i in 0..<total {
            let off = i * 4
            let r = Double(raw[off]) / 255.0
            let g = Double(raw[off + 1]) / 255.0
            let b = Double(raw[off + 2]) / 255.0

            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let bin = max(0, min(255, Int((luma * 255.0).rounded())))
            lumaHist[bin] += 1
            lumaSum += luma

            if luma < 0.035 { shadowCrush += 1 }
            if luma > 0.965 { highlightClip += 1 }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0.0
            satSum += sat

            // YCbCr skin-tone cluster detector (protects portraits from aggressive WB desaturation)
            let cb = 128.0 - 37.797 * r - 74.203 * g + 112.0 * b
            let cr = 128.0 + 112.0 * r - 93.786 * g - 18.214 * b
            if luma > 0.14 && luma < 0.90 && cb >= 77.0 && cb <= 127.0 && cr >= 133.0 && cr <= 173.0 {
                skinCount += 1
            }

            // Smooth saturation-weighted Gray-World WB accumulator:
            // Keeps strong indoor tungsten/fluorescent casts (sat up to ~0.58) visible while suppressing pure neon colors.
            if luma >= 0.08 && luma <= 0.92 && sat <= 0.62 {
                let weight = exp(-(sat * sat) / (2.0 * 0.34 * 0.34))
                wbWeightSum += weight
                wbRSum += r * weight
                wbGSum += g * weight
                wbBSum += b * weight
            }
        }

        func percentile(_ fraction: Double) -> Double {
            let target = Int(Double(total) * fraction)
            var acc = 0
            for bin in 0..<256 {
                acc += lumaHist[bin]
                if acc >= target {
                    return Double(bin) / 255.0
                }
            }
            return 1.0
        }

        let warmthCast: Double
        let tintCast: Double
        if wbWeightSum > Double(total) * 0.04 {
            let avgR = max(0.02, wbRSum / wbWeightSum)
            let avgG = max(0.02, wbGSum / wbWeightSum)
            let avgB = max(0.02, wbBSum / wbWeightSum)
            // Log chromaticity cast clamped safely
            warmthCast = max(-0.45, min(0.45, log2(avgR / avgB) * 0.55))
            tintCast = max(-0.35, min(0.35, log2(avgG / sqrt(avgR * avgB)) * 0.65))
        } else {
            warmthCast = 0.0
            tintCast = 0.0
        }

        return AdaptiveColorTelemetry(
            meanLuminance: lumaSum / Double(total),
            p05Luminance: percentile(0.05),
            p50Luminance: percentile(0.50),
            p95Luminance: percentile(0.95),
            shadowCrushFraction: Double(shadowCrush) / Double(total),
            highlightClipFraction: Double(highlightClip) / Double(total),
            warmthCast: warmthCast,
            tintCast: tintCast,
            meanSaturation: satSum / Double(total),
            skinToneFraction: Double(skinCount) / Double(total)
        )
    }
}

// MARK: - Per-Photo Neural + Photometric 3D Color Cube Result

public struct NeuralAdaptiveColorProfile: Equatable, Sendable {
    public let cubeDimension: Int
    /// Full-strength 33x33x33 RGBA32F sRGB 3D LUT ready for `CIColorCubeWithColorSpace`.
    public let fullStrengthCubeData: Data
    public let usedNeuralCoreML: Bool
    public let basisWeights: [Float]
    public let telemetry: AdaptiveColorTelemetry
    public let engineSummary: String

    public init(
        cubeDimension: Int,
        fullStrengthCubeData: Data,
        usedNeuralCoreML: Bool,
        basisWeights: [Float],
        telemetry: AdaptiveColorTelemetry,
        engineSummary: String
    ) {
        self.cubeDimension = cubeDimension
        self.fullStrengthCubeData = fullStrengthCubeData
        self.usedNeuralCoreML = usedNeuralCoreML
        self.basisWeights = basisWeights
        self.telemetry = telemetry
        self.engineSummary = engineSummary
    }

    /// Blends smoothly between Identity 3D LUT (`intensity == 0`) and full Neural 3D LUT (`intensity == 1`) in < 0.35 ms.
    public func blendedCubeData(intensity: Double) -> Data {
        let t = Float(max(0.0, min(1.0, intensity)))
        if t >= 0.995 { return fullStrengthCubeData }

        let dim = cubeDimension
        let entryCount = dim * dim * dim
        let expectedBytes = entryCount * 4 * MemoryLayout<Float32>.size
        guard fullStrengthCubeData.count == expectedBytes else { return fullStrengthCubeData }

        var out = [Float32](repeating: 0, count: entryCount * 4)
        let invStep = 1.0 / Float(max(1, dim - 1))
        let oneMinusT = 1.0 - t

        fullStrengthCubeData.withUnsafeBytes { rawBuf in
            var idx = 0
            for bi in 0..<dim {
                let idB = Float(bi) * invStep
                for gi in 0..<dim {
                    let idG = Float(gi) * invStep
                    for ri in 0..<dim {
                        let idR = Float(ri) * invStep
                        let sR = rawBuf.loadUnaligned(fromByteOffset: idx * 4, as: Float32.self)
                        let sG = rawBuf.loadUnaligned(fromByteOffset: (idx + 1) * 4, as: Float32.self)
                        let sB = rawBuf.loadUnaligned(fromByteOffset: (idx + 2) * 4, as: Float32.self)
                        out[idx] = idR * oneMinusT + sR * t
                        out[idx + 1] = idG * oneMinusT + sG * t
                        out[idx + 2] = idB * oneMinusT + sB * t
                        out[idx + 3] = 1.0
                        idx += 4
                    }
                }
            }
        }
        return Data(bytes: out, count: out.count * MemoryLayout<Float32>.size)
    }
}

// MARK: - Lightweight CVPR 2020 Image-Adaptive-3DLUT Neural Colorist + Photometric Guard

public final class NeuralAdaptiveColorEngine: @unchecked Sendable {
    public static let shared = NeuralAdaptiveColorEngine()

    public static let lutDimension: Int = 33
    private static let basisMagic: UInt32 = 0x544C4433 // "3DLT"
    private static let basisCount: Int = 3

    private let lock = NSLock()
    private var classifierModel: MLModel?
    /// Packed basis LUTs in Float32 `[lutIdx * 33^3 * 3 + entry * 3 + c]` (exact CIColorCube spatial order).
    private var basisLUTsFloat32: [Float]?
    private var didAttemptLoad: Bool = false
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.releaseModelMemory()
        }
        #endif
    }

    deinit {
        if let obs = memoryWarningObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public func releaseModelMemory() {
        lock.lock()
        classifierModel = nil
        basisLUTsFloat32 = nil
        didAttemptLoad = false
        lock.unlock()
    }

    /// Analyzes a photo and synthesizes an image-adaptive 33x33x33 sRGB 3D Color Cube.
    /// Uses CVPR 2020 Image-Adaptive-3DLUT CoreML (MIT-Adobe FiveK Expert C, ~1.2 MB) when bundled,
    /// fused with real pixel telemetry exposure/WB/skin-tone safety, and gracefully falls back to
    /// deterministic photometric 3D LUT synthesis when weights are absent.
    public func analyze(cgImage: CGImage, resourceDirectory: URL? = nil) -> NeuralAdaptiveColorProfile {
        let telemetry = AdaptiveColorTelemetry.analyze(cgImage: cgImage)
        ensureLoadedIfPossible(resourceDirectory: resourceDirectory)

        lock.lock()
        let model = classifierModel
        let basis = basisLUTsFloat32
        lock.unlock()

        if let model, let basis, let weights = predictBasisWeights(model: model, cgImage: cgImage) {
            let cubeData = synthesizeNeuralPlusPhotometricCube(
                basis: basis,
                weights: weights,
                telemetry: telemetry
            )
            return NeuralAdaptiveColorProfile(
                cubeDimension: Self.lutDimension,
                fullStrengthCubeData: cubeData,
                usedNeuralCoreML: true,
                basisWeights: weights,
                telemetry: telemetry,
                engineSummary: "Neural 3D-LUT · FiveK"
            )
        }

        let fallbackCube = buildPhotometricAdaptiveCube(telemetry: telemetry)
        return NeuralAdaptiveColorProfile(
            cubeDimension: Self.lutDimension,
            fullStrengthCubeData: fallbackCube,
            usedNeuralCoreML: false,
            basisWeights: [],
            telemetry: telemetry,
            engineSummary: "Cân màu Quang học AI"
        )
    }

    // MARK: - CoreML + Binary Basis Loading

    private func ensureLoadedIfPossible(resourceDirectory: URL?) {
        lock.lock()
        if classifierModel != nil && basisLUTsFloat32 != nil {
            lock.unlock()
            return
        }
        if didAttemptLoad && resourceDirectory == nil {
            lock.unlock()
            return
        }
        didAttemptLoad = true
        lock.unlock()

        let searchDirs = candidateResourceDirectories(explicit: resourceDirectory)
        var modelURL: URL?
        var basisURL: URL?

        for dir in searchDirs {
            let m = dir.appendingPathComponent("Adaptive3DLUTClassifier.mlmodelc")
            let b = dir.appendingPathComponent("Adaptive3DLUTBasis.bin")
            if modelURL == nil, FileManager.default.fileExists(atPath: m.path) {
                modelURL = m
            }
            if basisURL == nil, FileManager.default.fileExists(atPath: b.path) {
                basisURL = b
            }
        }
        if modelURL == nil {
            modelURL = Bundle.main.url(forResource: "Adaptive3DLUTClassifier", withExtension: "mlmodelc")
        }
        if basisURL == nil {
            basisURL = Bundle.main.url(forResource: "Adaptive3DLUTBasis", withExtension: "bin")
        }

        guard let finalModelURL = modelURL, let finalBasisURL = basisURL,
              let loadedBasis = Self.loadBasisBinary(from: finalBasisURL) else {
            return
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let loadedModel = try? MLModel(contentsOf: finalModelURL, configuration: config) else {
            return
        }

        lock.lock()
        classifierModel = loadedModel
        basisLUTsFloat32 = loadedBasis
        lock.unlock()
    }

    private func candidateResourceDirectories(explicit: URL?) -> [URL] {
        var dirs: [URL] = []
        if let explicit { dirs.append(explicit) }
        if let envDir = ProcessInfo.processInfo.environment["AI_COMPOSE_RESOURCE_DIR"], !envDir.isEmpty {
            dirs.append(URL(fileURLWithPath: envDir, isDirectory: true))
        }
        if let bundleRes = Bundle.main.resourceURL {
            dirs.append(bundleRes)
        }
        return dirs
    }

    public static func loadBasisBinary(from url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url), data.count > 32 else { return nil }
        return decodeBasisBinary(data)
    }

    /// Decodes the 32-byte `'3DLT'` header + FP16 payload into contiguous Float32 `[3 * 33^3 * 3]`.
    public static func decodeBasisBinary(_ data: Data) -> [Float]? {
        guard data.count >= 32 else { return nil }
        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian }
        let version = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian }
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian })
        let dim = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian })
        let channels = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian })
        let scalarBytes = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self).littleEndian })

        guard magic == basisMagic, version == 1, count == basisCount, dim == lutDimension,
              channels == 3, scalarBytes == 2 else {
            return nil
        }

        let floatCount = count * dim * dim * dim * channels
        let expectedBytes = 32 + floatCount * 2
        guard data.count == expectedBytes else { return nil }

        var floats = [Float](repeating: 0, count: floatCount)
        data.withUnsafeBytes { rawBuf in
            for i in 0..<floatCount {
                let bits = UInt16(littleEndian: rawBuf.loadUnaligned(fromByteOffset: 32 + i * 2, as: UInt16.self))
                floats[i] = float16BitsToFloat32(bits)
            }
        }
        return floats
    }

    @inline(__always)
    private static func float16BitsToFloat32(_ bits: UInt16) -> Float {
        #if arch(arm64)
        return Float(Float16(bitPattern: bits))
        #else
        let sign = UInt32(bits >> 15) << 31
        let exp = Int((bits >> 10) & 0x1F)
        let frac = UInt32(bits & 0x03FF)
        if exp == 0 {
            if frac == 0 { return Float(bitPattern: sign) }
            var f = frac
            var e = -14
            while (f & 0x0400) == 0 {
                f <<= 1
                e -= 1
            }
            f &= 0x03FF
            let bits32 = sign | (UInt32(e + 127) << 23) | (f << 13)
            return Float(bitPattern: bits32)
        } else if exp == 31 {
            let bits32 = sign | 0x7F80_0000 | (frac << 13)
            return Float(bitPattern: bits32)
        } else {
            let bits32 = sign | (UInt32(exp - 15 + 127) << 23) | (frac << 13)
            return Float(bitPattern: bits32)
        }
        #endif
    }

    // MARK: - CoreML Inference (256x256 sRGB -> 3 Basis Weights)

    private func predictBasisWeights(model: MLModel, cgImage: CGImage) -> [Float]? {
        let side = 256
        let bytesPerRow = side * 4
        var rgba = [UInt8](repeating: 0, count: side * bytesPerRow)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: &rgba,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        guard let inputArray = try? MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32) else {
            return nil
        }
        let planeStride = side * side
        let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let inv255: Float32 = 1.0 / 255.0
        for p in 0..<planeStride {
            let off = p * 4
            ptr[p] = Float32(rgba[off]) * inv255
            ptr[planeStride + p] = Float32(rgba[off + 1]) * inv255
            ptr[2 * planeStride + p] = Float32(rgba[off + 2]) * inv255
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: inputArray)]),
              let out = try? model.prediction(from: provider) else {
            return nil
        }
        let outArray = out.featureValue(for: "lut_weights")?.multiArrayValue
            ?? out.featureNames.compactMap { out.featureValue(for: $0)?.multiArrayValue }.first
        guard let weightsArr = outArray, weightsArr.count >= 3 else { return nil }

        let w0 = weightsArr[0].floatValue
        let w1 = weightsArr[1].floatValue
        let w2 = weightsArr[2].floatValue
        guard w0.isFinite, w1.isFinite, w2.isFinite,
              abs(w0) < 10.0, abs(w1) < 10.0, abs(w2) < 10.0 else {
            return nil
        }
        return [w0, w1, w2]
    }

    // MARK: - 33x33x33 3D Color Cube Synthesis (Neural Fusion + Photometric Safety Guard)

    public func synthesizeNeuralPlusPhotometricCube(
        basis: [Float],
        weights: [Float],
        telemetry: AdaptiveColorTelemetry
    ) -> Data {
        let dim = Self.lutDimension
        let entries = dim * dim * dim
        let stridePerLUT = entries * 3
        guard basis.count == Self.basisCount * stridePerLUT, weights.count >= 3 else {
            return buildPhotometricAdaptiveCube(telemetry: telemetry)
        }

        let w0 = weights[0]
        let w1 = weights[1]
        let w2 = weights[2]

        // Gentle photometric stabilization layer on top of Neural FiveK LUT:
        // Protects already-bright highlights & neutralizes extreme indoor WB cast without breaking skin tones.
        let wbStrength = max(0.18, 0.42 * (1.0 - min(0.70, telemetry.skinToneFraction * 2.0)))
        let wbWarmGainR = Float(pow(2.0, -telemetry.warmthCast * wbStrength * 0.42))
        let wbWarmGainB = Float(pow(2.0, telemetry.warmthCast * wbStrength * 0.42))
        let wbTintGainG = Float(pow(2.0, -telemetry.tintCast * wbStrength * 0.30))

        // Highlight headroom guard: if photo is already near clipping, blend top luminance softly back toward identity
        let highKeyGuard = Float(max(0.0, min(0.55, (telemetry.p95Luminance - 0.88) * 4.5)))
        let invStep = 1.0 / Float(dim - 1)

        var out = [Float32](repeating: 0, count: entries * 4)
        var entryIdx = 0
        for bi in 0..<dim {
            let idB = Float(bi) * invStep
            for gi in 0..<dim {
                let idG = Float(gi) * invStep
                for ri in 0..<dim {
                    let idR = Float(ri) * invStep
                    let baseOff = entryIdx * 3

                    var r = w0 * basis[baseOff] + w1 * basis[stridePerLUT + baseOff] + w2 * basis[2 * stridePerLUT + baseOff]
                    var g = w0 * basis[baseOff + 1] + w1 * basis[stridePerLUT + baseOff + 1] + w2 * basis[2 * stridePerLUT + baseOff + 1]
                    var b = w0 * basis[baseOff + 2] + w1 * basis[stridePerLUT + baseOff + 2] + w2 * basis[2 * stridePerLUT + baseOff + 2]

                    r *= wbWarmGainR
                    g *= wbTintGainG
                    b *= wbWarmGainB

                    if highKeyGuard > 0.01 {
                        let idLuma = 0.2126 * idR + 0.7152 * idG + 0.0722 * idB
                        if idLuma > 0.78 {
                            let roll = highKeyGuard * min(1.0, (idLuma - 0.78) / 0.22)
                            r = r * (1.0 - roll) + idR * roll
                            g = g * (1.0 - roll) + idG * roll
                            b = b * (1.0 - roll) + idB * roll
                        }
                    }

                    let outOff = entryIdx * 4
                    out[outOff] = max(0.0, min(1.0, r))
                    out[outOff + 1] = max(0.0, min(1.0, g))
                    out[outOff + 2] = max(0.0, min(1.0, b))
                    out[outOff + 3] = 1.0
                    entryIdx += 1
                }
            }
        }
        return Data(bytes: out, count: out.count * MemoryLayout<Float32>.size)
    }

    /// Pure-Foundation deterministic 33x33x33 photometric 3D Color Cube fallback derived from real image telemetry.
    public func buildPhotometricAdaptiveCube(telemetry: AdaptiveColorTelemetry) -> Data {
        let dim = Self.lutDimension
        let entries = dim * dim * dim
        let invStep = 1.0 / Double(dim - 1)

        // 1. Target midtone exposure recovery (gentle, highlight-safe)
        let targetMidtone = 0.47
        let rawMidDelta = targetMidtone - telemetry.p50Luminance
        let maxLift = telemetry.highlightClipFraction > 0.06 ? 0.14 : 0.34
        let midShift = max(-0.26, min(maxLift, rawMidDelta * 0.68))
        let gammaPower = pow(2.0, -midShift * 1.15)

        // 2. Dynamic range S-curve punch if photo is flat/hazy (damped on underexposed low-key shots so shadows aren't re-crushed)
        let dynamicSpan = max(0.15, telemetry.p95Luminance - telemetry.p05Luminance)
        let lowKeyDamp = max(0.0, min(1.0, (telemetry.p50Luminance - 0.22) / 0.22))
        let contrastPunch = max(0.0, min(0.24, (0.78 - dynamicSpan) * 0.48)) * lowKeyDamp

        // 3. Shadow lift if heavily crushed
        let shadowLift = telemetry.shadowCrushFraction > 0.08 ? min(0.065, telemetry.shadowCrushFraction * 0.28) : 0.0

        // 4. Gentle Gray-World WB neutralization with skin-tone protection
        let wbStrength = max(0.20, 0.58 * (1.0 - min(0.72, telemetry.skinToneFraction * 2.2)))
        let gainR = pow(2.0, -telemetry.warmthCast * wbStrength * 0.55)
        let gainB = pow(2.0, telemetry.warmthCast * wbStrength * 0.55)
        let gainG = pow(2.0, -telemetry.tintCast * wbStrength * 0.40)

        // 5. Saturation-aware vibrance boost (lifts dull photos without oversaturating already-vivid shots)
        let vibranceBoost = max(-0.04, min(0.22, (0.36 - telemetry.meanSaturation) * 0.65))

        var out = [Float32](repeating: 0, count: entries * 4)
        var idx = 0
        for bi in 0..<dim {
            let b0 = Double(bi) * invStep
            for gi in 0..<dim {
                let g0 = Double(gi) * invStep
                for ri in 0..<dim {
                    let r0 = Double(ri) * invStep

                    // Apply WB gains + exposure gamma
                    var r = pow(max(0.0, min(1.0, r0 * gainR)), gammaPower)
                    var g = pow(max(0.0, min(1.0, g0 * gainG)), gammaPower)
                    var b = pow(max(0.0, min(1.0, b0 * gainB)), gammaPower)

                    // Apply subtle shadow lift + smooth filmic S-curve
                    func shapeTone(_ x: Double) -> Double {
                        var v = x + shadowLift * pow(1.0 - x, 2.6)
                        if contrastPunch > 0.005 {
                            let s = v * v * (3.0 - 2.0 * v)
                            v = v * (1.0 - contrastPunch) + s * contrastPunch
                        }
                        return max(0.0, min(1.0, v))
                    }
                    r = shapeTone(r)
                    g = shapeTone(g)
                    b = shapeTone(b)

                    // Saturation-protected vibrance
                    if abs(vibranceBoost) > 0.005 {
                        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        let maxC = max(r, max(g, b))
                        let minC = min(r, min(g, b))
                        let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0.0
                        let scale = 1.0 + vibranceBoost * (1.0 - sat * 0.75)
                        r = max(0.0, min(1.0, luma + (r - luma) * scale))
                        g = max(0.0, min(1.0, luma + (g - luma) * scale))
                        b = max(0.0, min(1.0, luma + (b - luma) * scale))
                    }

                    out[idx] = Float32(r)
                    out[idx + 1] = Float32(g)
                    out[idx + 2] = Float32(b)
                    out[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        return Data(bytes: out, count: out.count * MemoryLayout<Float32>.size)
    }
}
