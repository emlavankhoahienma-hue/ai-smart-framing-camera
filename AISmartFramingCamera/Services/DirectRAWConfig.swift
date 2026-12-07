//
//  DirectRAWConfig.swift
//  AISmartFramingCamera
//
//  LMC 8.4 / GCam-inspired XML Configuration Model for Direct RAW Computational Photography.
//  Every single parameter is wired directly into the C++20 + Metal Bayer RAW 8-stage pipeline
//  (Capture EV/Burst, Noise Modeler, Frequency-Domain Wiener Merge, Split Luma/Chroma Denoise,
//  3-Scale Frequency Sharpening with Noise Floor & Halo Clamp, Laplacian Local Tone Mapping,
//  5-Point Monotonic Tone Curve, Camera Color Science CCT/CCM & 3D .cube LUT).
//

import Foundation

public struct DirectRAWCaptureConfig: Codable, Equatable, Sendable {
    public var frameCount: Int                  // 4...16
    public var exposureBiasEV: Float            // -2.0...0.5 (negative preserves highlights)
    public var minHandheldShutterSeconds: Double // 1/2000...1/4
    public var highlightRecoveryFrames: Int     // 0...3 (extra short-shutter frames for bright highlight protection)
    public var saveMergedLinearDNG: Bool        // export 16-bit merged Linear DNG alongside HEIF/JPEG

    public init(
        frameCount: Int = 8,
        exposureBiasEV: Float = -0.60,
        minHandheldShutterSeconds: Double = 1.0 / 30.0,
        highlightRecoveryFrames: Int = 1,
        saveMergedLinearDNG: Bool = false
    ) {
        self.frameCount = frameCount
        self.exposureBiasEV = exposureBiasEV
        self.minHandheldShutterSeconds = minHandheldShutterSeconds
        self.highlightRecoveryFrames = highlightRecoveryFrames
        self.saveMergedLinearDNG = saveMergedLinearDNG
    }

    public mutating func clamp() {
        frameCount = max(4, min(16, frameCount))
        exposureBiasEV = exposureBiasEV.isFinite ? max(-2.0, min(0.5, exposureBiasEV)) : -0.60
        minHandheldShutterSeconds = minHandheldShutterSeconds.isFinite
            ? max(1.0 / 2000.0, min(0.25, minHandheldShutterSeconds))
            : (1.0 / 30.0)
        highlightRecoveryFrames = max(0, min(3, highlightRecoveryFrames))
    }
}

public struct DirectRAWMergeConfig: Codable, Equatable, Sendable {
    public var noiseModelAlphaScale: Float      // 0.25...3.0 (scales DNG Shot Noise S)
    public var noiseModelBetaScale: Float       // 0.25...3.0 (scales DNG Read Noise R)
    public var temporalMergeStrength: Float     // 0.30...4.0 (Wiener frequency shrinkage factor c)
    public var ghostRejectionStrictness: Float  // 0.20...2.5 (higher rejects moving objects tighter)
    public var sabreDetailAccumulation: Float   // 0.0...1.0 (sub-pixel multi-frame detail accumulation)
    public var spatialPreMergeDenoise: Float    // 0.0...1.0 (optional in-DFT spatial high-freq damping; 0 = pure temporal)

    public init(
        noiseModelAlphaScale: Float = 1.0,
        noiseModelBetaScale: Float = 1.0,
        temporalMergeStrength: Float = 1.35,
        ghostRejectionStrictness: Float = 1.05,
        sabreDetailAccumulation: Float = 0.70,
        spatialPreMergeDenoise: Float = 0.0
    ) {
        self.noiseModelAlphaScale = noiseModelAlphaScale
        self.noiseModelBetaScale = noiseModelBetaScale
        self.temporalMergeStrength = temporalMergeStrength
        self.ghostRejectionStrictness = ghostRejectionStrictness
        self.sabreDetailAccumulation = sabreDetailAccumulation
        self.spatialPreMergeDenoise = spatialPreMergeDenoise
    }

    public mutating func clamp() {
        noiseModelAlphaScale = Self.clampFloat(noiseModelAlphaScale, 0.25, 3.0, 1.0)
        noiseModelBetaScale = Self.clampFloat(noiseModelBetaScale, 0.25, 3.0, 1.0)
        temporalMergeStrength = Self.clampFloat(temporalMergeStrength, 0.30, 4.0, 1.35)
        ghostRejectionStrictness = Self.clampFloat(ghostRejectionStrictness, 0.20, 2.5, 1.05)
        sabreDetailAccumulation = Self.clampFloat(sabreDetailAccumulation, 0.0, 1.0, 0.70)
        spatialPreMergeDenoise = Self.clampFloat(spatialPreMergeDenoise, 0.0, 1.0, 0.0)
    }

    private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float, _ fallback: Float) -> Float {
        v.isFinite ? max(lo, min(hi, v)) : fallback
    }
}

public struct DirectRAWDenoiseConfig: Codable, Equatable, Sendable {
    public var chromaDenoiseStrength: Float     // 0.0...1.5 (strong chroma cleanup)
    public var chromaDenoiseRadius: Float       // 1.0...4.0
    public var lumaDenoiseStrength: Float       // 0.0...1.0 (kept LOW in crisp LMC configs to keep natural detail!)
    public var lumaEdgePreserve: Float          // 0.2...2.5
    public var preserveFineGrain: Float         // 0.0...1.0 (protects natural micro-grain & fine fibers)

    public init(
        chromaDenoiseStrength: Float = 0.75,
        chromaDenoiseRadius: Float = 2.5,
        lumaDenoiseStrength: Float = 0.12,
        lumaEdgePreserve: Float = 1.30,
        preserveFineGrain: Float = 0.40
    ) {
        self.chromaDenoiseStrength = chromaDenoiseStrength
        self.chromaDenoiseRadius = chromaDenoiseRadius
        self.lumaDenoiseStrength = lumaDenoiseStrength
        self.lumaEdgePreserve = lumaEdgePreserve
        self.preserveFineGrain = preserveFineGrain
    }

    public mutating func clamp() {
        chromaDenoiseStrength = Self.clampFloat(chromaDenoiseStrength, 0.0, 1.5, 0.75)
        chromaDenoiseRadius = Self.clampFloat(chromaDenoiseRadius, 1.0, 4.0, 2.5)
        lumaDenoiseStrength = Self.clampFloat(lumaDenoiseStrength, 0.0, 1.0, 0.12)
        lumaEdgePreserve = Self.clampFloat(lumaEdgePreserve, 0.2, 2.5, 1.30)
        preserveFineGrain = Self.clampFloat(preserveFineGrain, 0.0, 1.0, 0.40)
    }

    private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float, _ fallback: Float) -> Float {
        v.isFinite ? max(lo, min(hi, v)) : fallback
    }
}

public struct DirectRAWSharpenConfig: Codable, Equatable, Sendable {
    public var sharpnessFine: Float             // 0.0...2.0 (1px micro edges: hair, lashes, text)
    public var sharpnessMedium: Float           // 0.0...2.0 (2-3px surface structure)
    public var microContrast: Float             // 0.0...1.5 (5-8px local clarity / 3D pop)
    public var sharpenNoiseThreshold: Float     // 0.0...0.08 (soft coring floor for sky/skin)
    public var haloClampLimit: Float            // 0.005...0.15 (strict asymmetric overshoot limit)

    public init(
        sharpnessFine: Float = 0.55,
        sharpnessMedium: Float = 0.28,
        microContrast: Float = 0.22,
        sharpenNoiseThreshold: Float = 0.0085,
        haloClampLimit: Float = 0.042
    ) {
        self.sharpnessFine = sharpnessFine
        self.sharpnessMedium = sharpnessMedium
        self.microContrast = microContrast
        self.sharpenNoiseThreshold = sharpenNoiseThreshold
        self.haloClampLimit = haloClampLimit
    }

    public mutating func clamp() {
        sharpnessFine = Self.clampFloat(sharpnessFine, 0.0, 2.0, 0.55)
        sharpnessMedium = Self.clampFloat(sharpnessMedium, 0.0, 2.0, 0.28)
        microContrast = Self.clampFloat(microContrast, 0.0, 1.5, 0.22)
        sharpenNoiseThreshold = Self.clampFloat(sharpenNoiseThreshold, 0.0, 0.08, 0.0085)
        haloClampLimit = Self.clampFloat(haloClampLimit, 0.005, 0.15, 0.042)
    }

    private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float, _ fallback: Float) -> Float {
        v.isFinite ? max(lo, min(hi, v)) : fallback
    }
}

public struct DirectRAWToneConfig: Codable, Equatable, Sendable {
    public var shadowLift: Float                // 0.0...1.5 (Laplacian Exposure Fusion shadow pull)
    public var highlightCompression: Float      // 0.0...1.5 (shoulder roll-off protecting bright skies)
    public var localContrast: Float             // 0.0...1.5 (multi-scale local contrast without halo)
    public var blackPoint: Float                // -0.05...0.08
    public var midtoneGamma: Float              // 0.75...1.35
    public var curveShadows: Float              // -0.35...0.35 (x=0.15)
    public var curveDarks: Float                // -0.35...0.35 (x=0.32)
    public var curveMidtones: Float             // -0.35...0.35 (x=0.50)
    public var curveLights: Float               // -0.35...0.35 (x=0.72)
    public var curveHighlights: Float           // -0.35...0.35 (x=0.90)

    public init(
        shadowLift: Float = 0.46,
        highlightCompression: Float = 0.58,
        localContrast: Float = 0.34,
        blackPoint: Float = 0.006,
        midtoneGamma: Float = 1.00,
        curveShadows: Float = 0.02,
        curveDarks: Float = 0.00,
        curveMidtones: Float = 0.02,
        curveLights: Float = 0.02,
        curveHighlights: Float = -0.03
    ) {
        self.shadowLift = shadowLift
        self.highlightCompression = highlightCompression
        self.localContrast = localContrast
        self.blackPoint = blackPoint
        self.midtoneGamma = midtoneGamma
        self.curveShadows = curveShadows
        self.curveDarks = curveDarks
        self.curveMidtones = curveMidtones
        self.curveLights = curveLights
        self.curveHighlights = curveHighlights
    }

    public mutating func clamp() {
        shadowLift = Self.clampFloat(shadowLift, 0.0, 1.5, 0.46)
        highlightCompression = Self.clampFloat(highlightCompression, 0.0, 1.5, 0.58)
        localContrast = Self.clampFloat(localContrast, 0.0, 1.5, 0.34)
        blackPoint = Self.clampFloat(blackPoint, -0.05, 0.08, 0.006)
        midtoneGamma = Self.clampFloat(midtoneGamma, 0.75, 1.35, 1.00)
        curveShadows = Self.clampFloat(curveShadows, -0.35, 0.35, 0.02)
        curveDarks = Self.clampFloat(curveDarks, -0.35, 0.35, 0.00)
        curveMidtones = Self.clampFloat(curveMidtones, -0.35, 0.35, 0.02)
        curveLights = Self.clampFloat(curveLights, -0.35, 0.35, 0.02)
        curveHighlights = Self.clampFloat(curveHighlights, -0.35, 0.35, -0.03)
    }

    private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float, _ fallback: Float) -> Float {
        v.isFinite ? max(lo, min(hi, v)) : fallback
    }
}

public struct DirectRAWColorConfig: Codable, Equatable, Sendable {
    public var wbTemperatureShift: Float        // -1500...1500 K offset relative to camera AsShotNeutral
    public var wbTintShift: Float               // -50...50 (green <-> magenta)
    public var saturation: Float                // 0.5...1.6
    public var vibrance: Float                  // -0.5...0.8
    public var redGain: Float                   // 0.75...1.25
    public var greenGain: Float                 // 0.75...1.25
    public var blueGain: Float                  // 0.75...1.25
    public var lutFileName: String              // optional .cube file inside Documents/DirectRAWConfigs/LUTs/
    public var lutIntensity: Float              // 0.0...1.0

    public init(
        wbTemperatureShift: Float = 0.0,
        wbTintShift: Float = 0.0,
        saturation: Float = 1.04,
        vibrance: Float = 0.10,
        redGain: Float = 1.0,
        greenGain: Float = 1.0,
        blueGain: Float = 1.0,
        lutFileName: String = "",
        lutIntensity: Float = 0.0
    ) {
        self.wbTemperatureShift = wbTemperatureShift
        self.wbTintShift = wbTintShift
        self.saturation = saturation
        self.vibrance = vibrance
        self.redGain = redGain
        self.greenGain = greenGain
        self.blueGain = blueGain
        self.lutFileName = lutFileName
        self.lutIntensity = lutIntensity
    }

    public mutating func clamp() {
        wbTemperatureShift = Self.clampFloat(wbTemperatureShift, -1500.0, 1500.0, 0.0)
        wbTintShift = Self.clampFloat(wbTintShift, -50.0, 50.0, 0.0)
        saturation = Self.clampFloat(saturation, 0.5, 1.6, 1.04)
        vibrance = Self.clampFloat(vibrance, -0.5, 0.8, 0.10)
        redGain = Self.clampFloat(redGain, 0.75, 1.25, 1.0)
        greenGain = Self.clampFloat(greenGain, 0.75, 1.25, 1.0)
        blueGain = Self.clampFloat(blueGain, 0.75, 1.25, 1.0)
        lutFileName = lutFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        lutIntensity = Self.clampFloat(lutIntensity, 0.0, 1.0, 0.0)
    }

    private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float, _ fallback: Float) -> Float {
        v.isFinite ? max(lo, min(hi, v)) : fallback
    }
}

public struct DirectRAWConfig: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public var id: String
    public var name: String
    public var author: String
    public var notes: String
    public var schemaVersion: Int
    public var isBuiltIn: Bool

    public var capture: DirectRAWCaptureConfig
    public var merge: DirectRAWMergeConfig
    public var denoise: DirectRAWDenoiseConfig
    public var sharpen: DirectRAWSharpenConfig
    public var tone: DirectRAWToneConfig
    public var color: DirectRAWColorConfig

    public init(
        id: String = UUID().uuidString,
        name: String = "Tùy chỉnh",
        author: String = "Người dùng",
        notes: String = "",
        schemaVersion: Int = DirectRAWConfig.currentSchemaVersion,
        isBuiltIn: Bool = false,
        capture: DirectRAWCaptureConfig = DirectRAWCaptureConfig(),
        merge: DirectRAWMergeConfig = DirectRAWMergeConfig(),
        denoise: DirectRAWDenoiseConfig = DirectRAWDenoiseConfig(),
        sharpen: DirectRAWSharpenConfig = DirectRAWSharpenConfig(),
        tone: DirectRAWToneConfig = DirectRAWToneConfig(),
        color: DirectRAWColorConfig = DirectRAWColorConfig()
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.notes = notes
        self.schemaVersion = schemaVersion
        self.isBuiltIn = isBuiltIn
        self.capture = capture
        self.merge = merge
        self.denoise = denoise
        self.sharpen = sharpen
        self.tone = tone
        self.color = color
        self.clampAll()
    }

    public mutating func clampAll() {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        id = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmedName.isEmpty ? "Cấu hình RAW" : String(trimmedName.prefix(64))
        author = String(author.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        notes = String(notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        schemaVersion = max(1, schemaVersion)
        capture.clamp()
        merge.clamp()
        denoise.clamp()
        sharpen.clamp()
        tone.clamp()
        color.clamp()
    }

    // MARK: - 4 Curated Built-In Presets (LMC 8.4 / Optical Camera Philosophy)

    public static let daylightCrisp = DirectRAWConfig(
        id: "builtin.daylight_crisp",
        name: "Ban ngày sắc nét",
        author: "Align Studio",
        notes: "Giữ vùng sáng trời mây, khử sạch nhiễu màu, giữ nguyên hạt mịn và chi tiết sâu không viền halo.",
        isBuiltIn: true,
        capture: DirectRAWCaptureConfig(
            frameCount: 8,
            exposureBiasEV: -0.65,
            minHandheldShutterSeconds: 1.0 / 60.0,
            highlightRecoveryFrames: 1,
            saveMergedLinearDNG: false
        ),
        merge: DirectRAWMergeConfig(
            noiseModelAlphaScale: 1.00,
            noiseModelBetaScale: 1.00,
            temporalMergeStrength: 1.35,
            ghostRejectionStrictness: 1.15,
            sabreDetailAccumulation: 0.78,
            spatialPreMergeDenoise: 0.00
        ),
        denoise: DirectRAWDenoiseConfig(
            chromaDenoiseStrength: 0.76,
            chromaDenoiseRadius: 2.50,
            lumaDenoiseStrength: 0.08,
            lumaEdgePreserve: 1.45,
            preserveFineGrain: 0.55
        ),
        sharpen: DirectRAWSharpenConfig(
            sharpnessFine: 0.62,
            sharpnessMedium: 0.30,
            microContrast: 0.24,
            sharpenNoiseThreshold: 0.0075,
            haloClampLimit: 0.040
        ),
        tone: DirectRAWToneConfig(
            shadowLift: 0.46,
            highlightCompression: 0.62,
            localContrast: 0.34,
            blackPoint: 0.007,
            midtoneGamma: 1.00,
            curveShadows: 0.02,
            curveDarks: 0.00,
            curveMidtones: 0.02,
            curveLights: 0.02,
            curveHighlights: -0.03
        ),
        color: DirectRAWColorConfig(
            wbTemperatureShift: 0.0,
            wbTintShift: 0.0,
            saturation: 1.05,
            vibrance: 0.10,
            redGain: 1.00,
            greenGain: 1.00,
            blueGain: 1.00
        )
    )

    public static let naturalCamera = DirectRAWConfig(
        id: "builtin.natural_camera",
        name: "Tự nhiên máy ảnh",
        author: "Align Studio",
        notes: "Chất ảnh trung tính như máy ảnh ống kính rời, độ nét dịu quang học, không kéo tương phản gắt.",
        isBuiltIn: true,
        capture: DirectRAWCaptureConfig(
            frameCount: 8,
            exposureBiasEV: -0.45,
            minHandheldShutterSeconds: 1.0 / 45.0,
            highlightRecoveryFrames: 1,
            saveMergedLinearDNG: false
        ),
        merge: DirectRAWMergeConfig(
            noiseModelAlphaScale: 0.95,
            noiseModelBetaScale: 0.95,
            temporalMergeStrength: 1.20,
            ghostRejectionStrictness: 1.05,
            sabreDetailAccumulation: 0.62,
            spatialPreMergeDenoise: 0.00
        ),
        denoise: DirectRAWDenoiseConfig(
            chromaDenoiseStrength: 0.68,
            chromaDenoiseRadius: 2.25,
            lumaDenoiseStrength: 0.04,
            lumaEdgePreserve: 1.60,
            preserveFineGrain: 0.72
        ),
        sharpen: DirectRAWSharpenConfig(
            sharpnessFine: 0.26,
            sharpnessMedium: 0.14,
            microContrast: 0.12,
            sharpenNoiseThreshold: 0.0095,
            haloClampLimit: 0.028
        ),
        tone: DirectRAWToneConfig(
            shadowLift: 0.32,
            highlightCompression: 0.48,
            localContrast: 0.20,
            blackPoint: 0.004,
            midtoneGamma: 0.99,
            curveShadows: 0.01,
            curveDarks: -0.01,
            curveMidtones: 0.00,
            curveLights: 0.01,
            curveHighlights: -0.02
        ),
        color: DirectRAWColorConfig(
            wbTemperatureShift: 0.0,
            wbTintShift: 0.0,
            saturation: 1.00,
            vibrance: 0.04,
            redGain: 1.00,
            greenGain: 1.00,
            blueGain: 1.00
        )
    )

    public static let nightClean = DirectRAWConfig(
        id: "builtin.night_clean",
        name: "Chụp đêm sạch nhiễu",
        author: "Align Studio",
        notes: "Gộp 12 khung hình ở vùng sáng yếu, triệt nhiễu màu mạnh, kéo tối sạch và chống cháy bảng đèn.",
        isBuiltIn: true,
        capture: DirectRAWCaptureConfig(
            frameCount: 12,
            exposureBiasEV: -0.35,
            minHandheldShutterSeconds: 1.0 / 12.0,
            highlightRecoveryFrames: 2,
            saveMergedLinearDNG: false
        ),
        merge: DirectRAWMergeConfig(
            noiseModelAlphaScale: 1.28,
            noiseModelBetaScale: 1.35,
            temporalMergeStrength: 2.15,
            ghostRejectionStrictness: 1.10,
            sabreDetailAccumulation: 0.45,
            spatialPreMergeDenoise: 0.18
        ),
        denoise: DirectRAWDenoiseConfig(
            chromaDenoiseStrength: 1.05,
            chromaDenoiseRadius: 3.20,
            lumaDenoiseStrength: 0.28,
            lumaEdgePreserve: 1.15,
            preserveFineGrain: 0.25
        ),
        sharpen: DirectRAWSharpenConfig(
            sharpnessFine: 0.42,
            sharpnessMedium: 0.24,
            microContrast: 0.20,
            sharpenNoiseThreshold: 0.0160,
            haloClampLimit: 0.036
        ),
        tone: DirectRAWToneConfig(
            shadowLift: 0.78,
            highlightCompression: 0.82,
            localContrast: 0.36,
            blackPoint: 0.010,
            midtoneGamma: 1.05,
            curveShadows: 0.06,
            curveDarks: 0.03,
            curveMidtones: 0.02,
            curveLights: 0.00,
            curveHighlights: -0.06
        ),
        color: DirectRAWColorConfig(
            wbTemperatureShift: -80.0,
            wbTintShift: 0.0,
            saturation: 1.04,
            vibrance: 0.12,
            redGain: 1.00,
            greenGain: 1.00,
            blueGain: 1.01
        )
    )

    public static let portraitGentle = DirectRAWConfig(
        id: "builtin.portrait_gentle",
        name: "Chân dung dịu da",
        author: "Align Studio",
        notes: "Giữ nét mắt & sợi tóc tự nhiên, làm dịu vi hạt vùng da, tông màu ấm hài hòa.",
        isBuiltIn: true,
        capture: DirectRAWCaptureConfig(
            frameCount: 8,
            exposureBiasEV: -0.45,
            minHandheldShutterSeconds: 1.0 / 50.0,
            highlightRecoveryFrames: 1,
            saveMergedLinearDNG: false
        ),
        merge: DirectRAWMergeConfig(
            noiseModelAlphaScale: 1.05,
            noiseModelBetaScale: 1.05,
            temporalMergeStrength: 1.45,
            ghostRejectionStrictness: 1.25,
            sabreDetailAccumulation: 0.52,
            spatialPreMergeDenoise: 0.06
        ),
        denoise: DirectRAWDenoiseConfig(
            chromaDenoiseStrength: 0.85,
            chromaDenoiseRadius: 2.80,
            lumaDenoiseStrength: 0.20,
            lumaEdgePreserve: 1.35,
            preserveFineGrain: 0.32
        ),
        sharpen: DirectRAWSharpenConfig(
            sharpnessFine: 0.32,
            sharpnessMedium: 0.14,
            microContrast: 0.12,
            sharpenNoiseThreshold: 0.0120,
            haloClampLimit: 0.026
        ),
        tone: DirectRAWToneConfig(
            shadowLift: 0.42,
            highlightCompression: 0.50,
            localContrast: 0.18,
            blackPoint: 0.003,
            midtoneGamma: 1.02,
            curveShadows: 0.03,
            curveDarks: 0.02,
            curveMidtones: 0.02,
            curveLights: 0.01,
            curveHighlights: -0.02
        ),
        color: DirectRAWColorConfig(
            wbTemperatureShift: 120.0,
            wbTintShift: 2.0,
            saturation: 1.01,
            vibrance: 0.06,
            redGain: 1.01,
            greenGain: 1.00,
            blueGain: 0.99
        )
    )

    public static let builtInPresets: [DirectRAWConfig] = [
        .daylightCrisp,
        .naturalCamera,
        .nightClean,
        .portraitGentle
    ]
}

// MARK: - Deterministic Human-Readable XML Serializer & Native XMLParser Deserializer

public enum DirectRAWConfigXMLError: LocalizedError, Equatable {
    case invalidUTF8
    case malformedXML(String)
    case missingRootElement

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "File XML không phải định dạng UTF-8 hợp lệ."
        case .malformedXML(let detail):
            return "Lỗi cú pháp XML: \(detail)"
        case .missingRootElement:
            return "File XML thiếu thẻ gốc <direct_raw_config>."
        }
    }
}

public enum DirectRAWConfigXMLCodec {
    public static func encodeToString(_ config: DirectRAWConfig) -> String {
        var c = config
        c.clampAll()

        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }
        func f2(_ v: Float) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v) }
        func f3(_ v: Float) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), v) }
        func f4(_ v: Float) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v) }
        func d6(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <direct_raw_config version="\(c.schemaVersion)">
          <meta>
            <id>\(esc(c.id))</id>
            <name>\(esc(c.name))</name>
            <author>\(esc(c.author))</author>
            <notes>\(esc(c.notes))</notes>
          </meta>
          <capture frame_count="\(c.capture.frameCount)" exposure_bias_ev="\(f2(c.capture.exposureBiasEV))" min_shutter_s="\(d6(c.capture.minHandheldShutterSeconds))" highlight_recovery_frames="\(c.capture.highlightRecoveryFrames)" save_merged_dng="\(c.capture.saveMergedLinearDNG ? "true" : "false")" />
          <merge noise_alpha_scale="\(f2(c.merge.noiseModelAlphaScale))" noise_beta_scale="\(f2(c.merge.noiseModelBetaScale))" temporal_strength="\(f2(c.merge.temporalMergeStrength))" ghost_rejection="\(f2(c.merge.ghostRejectionStrictness))" sabre_detail="\(f2(c.merge.sabreDetailAccumulation))" spatial_pre_denoise="\(f2(c.merge.spatialPreMergeDenoise))" />
          <denoise chroma_strength="\(f2(c.denoise.chromaDenoiseStrength))" chroma_radius="\(f2(c.denoise.chromaDenoiseRadius))" luma_strength="\(f2(c.denoise.lumaDenoiseStrength))" luma_edge_preserve="\(f2(c.denoise.lumaEdgePreserve))" preserve_fine_grain="\(f2(c.denoise.preserveFineGrain))" />
          <sharpen fine="\(f2(c.sharpen.sharpnessFine))" medium="\(f2(c.sharpen.sharpnessMedium))" micro_contrast="\(f2(c.sharpen.microContrast))" noise_threshold="\(f4(c.sharpen.sharpenNoiseThreshold))" halo_clamp="\(f3(c.sharpen.haloClampLimit))" />
          <tone shadow_lift="\(f2(c.tone.shadowLift))" highlight_compression="\(f2(c.tone.highlightCompression))" local_contrast="\(f2(c.tone.localContrast))" black_point="\(f3(c.tone.blackPoint))" midtone_gamma="\(f2(c.tone.midtoneGamma))" curve_shadows="\(f2(c.tone.curveShadows))" curve_darks="\(f2(c.tone.curveDarks))" curve_midtones="\(f2(c.tone.curveMidtones))" curve_lights="\(f2(c.tone.curveLights))" curve_highlights="\(f2(c.tone.curveHighlights))" />
          <color wb_temp_shift="\(f2(c.color.wbTemperatureShift))" wb_tint_shift="\(f2(c.color.wbTintShift))" saturation="\(f2(c.color.saturation))" vibrance="\(f2(c.color.vibrance))" red_gain="\(f3(c.color.redGain))" green_gain="\(f3(c.color.greenGain))" blue_gain="\(f3(c.color.blueGain))" lut_file="\(esc(c.color.lutFileName))" lut_intensity="\(f2(c.color.lutIntensity))" />
        </direct_raw_config>
        """
    }

    public static func encodeToData(_ config: DirectRAWConfig) -> Data {
        Data(encodeToString(config).utf8)
    }

    public static func decode(from data: Data, forceCustomID: Bool = false) throws -> DirectRAWConfig {
        guard !data.isEmpty else {
            throw DirectRAWConfigXMLError.missingRootElement
        }
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false // XXE hardening!

        guard parser.parse() else {
            let msg = delegate.parseError?.localizedDescription ?? parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw DirectRAWConfigXMLError.malformedXML(msg)
        }
        guard delegate.sawRoot else {
            throw DirectRAWConfigXMLError.missingRootElement
        }

        var result = delegate.config
        if forceCustomID || result.id.hasPrefix("builtin.") {
            result.id = "custom.\(UUID().uuidString.lowercased())"
        }
        result.isBuiltIn = false
        result.clampAll()
        return result
    }

    public static func decode(from string: String, forceCustomID: Bool = false) throws -> DirectRAWConfig {
        guard let data = string.data(using: .utf8) else {
            throw DirectRAWConfigXMLError.invalidUTF8
        }
        return try decode(from: data, forceCustomID: forceCustomID)
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var config = DirectRAWConfig.daylightCrisp
        var sawRoot = false
        var parseError: Error?
        private var currentElement: String = ""
        private var currentText: String = ""

        override init() {
            super.init()
            config.isBuiltIn = false
        }

        private func parseInt(_ attrs: [String: String], _ key: String, _ fallback: Int) -> Int {
            guard let raw = attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines), let v = Int(raw) else { return fallback }
            return v
        }

        private func parseFloat(_ attrs: [String: String], _ key: String, _ fallback: Float) -> Float {
            guard let raw = attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines), let v = Float(raw), v.isFinite else { return fallback }
            return v
        }

        private func parseDouble(_ attrs: [String: String], _ key: String, _ fallback: Double) -> Double {
            guard let raw = attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines), let v = Double(raw), v.isFinite else { return fallback }
            return v
        }

        private func parseBool(_ attrs: [String: String], _ key: String, _ fallback: Bool) -> Bool {
            guard let raw = attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return fallback }
            if raw == "true" || raw == "1" || raw == "yes" { return true }
            if raw == "false" || raw == "0" || raw == "no" { return false }
            return fallback
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            currentElement = elementName.lowercased()
            currentText = ""

            switch currentElement {
            case "direct_raw_config":
                sawRoot = true
                config.schemaVersion = parseInt(attributeDict, "version", DirectRAWConfig.currentSchemaVersion)
            case "capture":
                config.capture.frameCount = parseInt(attributeDict, "frame_count", config.capture.frameCount)
                config.capture.exposureBiasEV = parseFloat(attributeDict, "exposure_bias_ev", config.capture.exposureBiasEV)
                config.capture.minHandheldShutterSeconds = parseDouble(attributeDict, "min_shutter_s", config.capture.minHandheldShutterSeconds)
                config.capture.highlightRecoveryFrames = parseInt(attributeDict, "highlight_recovery_frames", config.capture.highlightRecoveryFrames)
                config.capture.saveMergedLinearDNG = parseBool(attributeDict, "save_merged_dng", config.capture.saveMergedLinearDNG)
            case "merge":
                config.merge.noiseModelAlphaScale = parseFloat(attributeDict, "noise_alpha_scale", config.merge.noiseModelAlphaScale)
                config.merge.noiseModelBetaScale = parseFloat(attributeDict, "noise_beta_scale", config.merge.noiseModelBetaScale)
                config.merge.temporalMergeStrength = parseFloat(attributeDict, "temporal_strength", config.merge.temporalMergeStrength)
                config.merge.ghostRejectionStrictness = parseFloat(attributeDict, "ghost_rejection", config.merge.ghostRejectionStrictness)
                config.merge.sabreDetailAccumulation = parseFloat(attributeDict, "sabre_detail", config.merge.sabreDetailAccumulation)
                config.merge.spatialPreMergeDenoise = parseFloat(attributeDict, "spatial_pre_denoise", config.merge.spatialPreMergeDenoise)
            case "denoise":
                config.denoise.chromaDenoiseStrength = parseFloat(attributeDict, "chroma_strength", config.denoise.chromaDenoiseStrength)
                config.denoise.chromaDenoiseRadius = parseFloat(attributeDict, "chroma_radius", config.denoise.chromaDenoiseRadius)
                config.denoise.lumaDenoiseStrength = parseFloat(attributeDict, "luma_strength", config.denoise.lumaDenoiseStrength)
                config.denoise.lumaEdgePreserve = parseFloat(attributeDict, "luma_edge_preserve", config.denoise.lumaEdgePreserve)
                config.denoise.preserveFineGrain = parseFloat(attributeDict, "preserve_fine_grain", config.denoise.preserveFineGrain)
            case "sharpen":
                config.sharpen.sharpnessFine = parseFloat(attributeDict, "fine", config.sharpen.sharpnessFine)
                config.sharpen.sharpnessMedium = parseFloat(attributeDict, "medium", config.sharpen.sharpnessMedium)
                config.sharpen.microContrast = parseFloat(attributeDict, "micro_contrast", config.sharpen.microContrast)
                config.sharpen.sharpenNoiseThreshold = parseFloat(attributeDict, "noise_threshold", config.sharpen.sharpenNoiseThreshold)
                config.sharpen.haloClampLimit = parseFloat(attributeDict, "halo_clamp", config.sharpen.haloClampLimit)
            case "tone":
                config.tone.shadowLift = parseFloat(attributeDict, "shadow_lift", config.tone.shadowLift)
                config.tone.highlightCompression = parseFloat(attributeDict, "highlight_compression", config.tone.highlightCompression)
                config.tone.localContrast = parseFloat(attributeDict, "local_contrast", config.tone.localContrast)
                config.tone.blackPoint = parseFloat(attributeDict, "black_point", config.tone.blackPoint)
                config.tone.midtoneGamma = parseFloat(attributeDict, "midtone_gamma", config.tone.midtoneGamma)
                config.tone.curveShadows = parseFloat(attributeDict, "curve_shadows", config.tone.curveShadows)
                config.tone.curveDarks = parseFloat(attributeDict, "curve_darks", config.tone.curveDarks)
                config.tone.curveMidtones = parseFloat(attributeDict, "curve_midtones", config.tone.curveMidtones)
                config.tone.curveLights = parseFloat(attributeDict, "curve_lights", config.tone.curveLights)
                config.tone.curveHighlights = parseFloat(attributeDict, "curve_highlights", config.tone.curveHighlights)
            case "color":
                config.color.wbTemperatureShift = parseFloat(attributeDict, "wb_temp_shift", config.color.wbTemperatureShift)
                config.color.wbTintShift = parseFloat(attributeDict, "wb_tint_shift", config.color.wbTintShift)
                config.color.saturation = parseFloat(attributeDict, "saturation", config.color.saturation)
                config.color.vibrance = parseFloat(attributeDict, "vibrance", config.color.vibrance)
                config.color.redGain = parseFloat(attributeDict, "red_gain", config.color.redGain)
                config.color.greenGain = parseFloat(attributeDict, "green_gain", config.color.greenGain)
                config.color.blueGain = parseFloat(attributeDict, "blue_gain", config.color.blueGain)
                config.color.lutFileName = attributeDict["lut_file"] ?? ""
                config.color.lutIntensity = parseFloat(attributeDict, "lut_intensity", config.color.lutIntensity)
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName.lowercased() {
            case "id":
                if !trimmed.isEmpty { config.id = trimmed }
            case "name":
                if !trimmed.isEmpty { config.name = trimmed }
            case "author":
                config.author = trimmed
            case "notes":
                config.notes = trimmed
            default:
                break
            }
            currentText = ""
            currentElement = ""
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            self.parseError = parseError
        }
    }
}
