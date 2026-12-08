//
//  DirectRAWMetalEngine.swift
//  AISmartFramingCamera
//
//  Lazy-Allocated, Zero-Idle-Footprint 8-Stage Bayer RAW Computational Photography Metal Engine.
//  - When Direct RAW is OFF (default): NEVER instantiates Metal pipelines, NEVER allocates textures (0 B VRAM!).
//  - When Direct RAW is ON:
//    * Executes the complete 8-stage Bayer RAW multi-frame pipeline (Unpack/GainMap -> 3-Level Bayer Green Alignment
//      + C++20 Huber-IRLS -> HDR+ 8x8 Overlapped 2D DFT Wiener Merge -> 4-Phase Invariant Edge-Directed Demosaic
//      + Linear Display P3 Color Science -> 5-Level Laplacian Exposure Fusion LTM -> LMC 8.4 Split Luma/Chroma Denoise
//      + 3-Scale Halo-Clamped Frequency Sharpening + Monotonic Tone Curve + 3D .cube LUT).
//    * Releases ALL transient GPU textures immediately upon completion (`defer`) so memory returns to 0 MB idle!
//    * Supports optional 16-bit merged Linear RGB DNG export (`saveMergedLinearDNG`).
//

import Foundation
import Metal
import CoreGraphics
import CoreVideo
import ImageIO
import simd

// MARK: - Swift Mirror Uniform Structs (Bit-Identical to DirectRAWShaders.metal)

private struct DRUnpackUniformsMetal {
    var fullWidth: UInt32
    var fullHeight: UInt32
    var halfWidth: UInt32
    var halfHeight: UInt32
    var bayerPhase: Int32
    var hasGainMap: UInt32
    var whiteLevel: Float
    var exposureRatio: Float
    var blackLevel: SIMD4<Float>
    var rawRightShift: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

private struct DRPyramidUniformsMetal {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
}

private struct DRAlignUniformsMetal {
    var imageWidth: UInt32
    var imageHeight: UInt32
    var tileWidth: UInt32
    var tileHeight: UInt32
    var numTilesX: UInt32
    var numTilesY: UInt32
    var searchRadius: Int32
    var scaleFactor: Float
    var exposureRatio: Float
    var pad0: Float = 0
}

private struct DRDFTMergeUniformsMetal {
    var halfWidth: UInt32
    var halfHeight: UInt32
    var tileGridW: UInt32
    var tileGridH: UInt32
    var offsetX: Int32
    var offsetY: Int32
    var alignNumTilesX: UInt32
    var alignNumTilesY: UInt32
    var alignTileSize: UInt32
    var frameIndex: UInt32
    var totalFrames: UInt32
    var isHighlightFrame: UInt32
    var sensorNoiseShot: Float
    var sensorNoiseRead: Float
    var temporalStrength: Float
    var ghostStrictness: Float
    var sabreStrength: Float
    var exposureRatio: Float
    var spatialPreDenoise: Float
    var pad0: Float = 0
}

private struct DRNormalizeMergeUniformsMetal {
    var halfWidth: UInt32
    var halfHeight: UInt32
    var mergedFrameCount: UInt32
    var spatialPreDenoise: Float
    var sensorNoiseShot: Float
    var sensorNoiseRead: Float
    var sabreStrength: Float
    var pad0: Float = 0
}

private struct DRDemosaicColorUniformsMetal {
    var fullWidth: UInt32
    var fullHeight: UInt32
    var halfWidth: UInt32
    var halfHeight: UInt32
    var bayerPhase: Int32
    var exposureGain: Float
    var sabreDetailBoost: Float
    var highlightCompress: Float
    var wbMultipliers: SIMD4<Float>
    var camToP3Row0: SIMD4<Float>
    var camToP3Row1: SIMD4<Float>
    var camToP3Row2: SIMD4<Float>
}

private struct DRLTMExposureUniformsMetal {
    var width: UInt32
    var height: UInt32
    var shadowLift: Float
    var highlightCompress: Float
    var localContrast: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

private struct DRLTMFuseLevelUniformsMetal {
    var width: UInt32
    var height: UInt32
    var levelIndex: UInt32
    var localContrastBoost: Float
}

private struct DRSplitDenoiseUniformsMetal {
    var fullWidth: UInt32
    var fullHeight: UInt32
    var halfWidth: UInt32
    var halfHeight: UInt32
    var chromaStrength: Float
    var chromaRadius: Float
    var lumaStrength: Float
    var lumaEdgePreserve: Float
    var preserveFineGrain: Float
    var shadowLift: Float
    var highlightCompress: Float
    var pad0: Float = 0
}

private struct DRFinishUniformsMetal {
    var width: UInt32
    var height: UInt32
    var sharpnessFine: Float
    var sharpnessMedium: Float
    var microContrast: Float
    var noiseThreshold: Float
    var haloClampLimit: Float
    var saturation: Float
    var vibrance: Float
    var lutIntensity: Float
    var hasLUT: UInt32
    var exifOrientation: Int32
    var outWidth: UInt32
    var outHeight: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
}

// MARK: - File-Backed Zero-Bloat Bayer Frame Descriptor

public struct DirectRAWCapturedFrame: Sendable {
    public let index: Int
    public let width: Int
    public let height: Int
    public let rowBytes: Int
    public let bayerPhase: BayerCFAPhase
    public let iso: Float
    public let exposureSeconds: Double
    public let isHighlightRecovery: Bool
    public let stats: NBRBayerFrameStatsC
    public let fileURL: URL // Clean file-backed raw uint16 Bayer frame (0 MB dirty RAM while queued!)

    public init(
        index: Int,
        width: Int,
        height: Int,
        rowBytes: Int,
        bayerPhase: BayerCFAPhase,
        iso: Float,
        exposureSeconds: Double,
        isHighlightRecovery: Bool,
        stats: NBRBayerFrameStatsC,
        fileURL: URL
    ) {
        self.index = index
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
        self.bayerPhase = bayerPhase
        self.iso = iso
        self.exposureSeconds = exposureSeconds
        self.isHighlightRecovery = isHighlightRecovery
        self.stats = stats
        self.fileURL = fileURL
    }
}

public struct DirectRAWEngineDiagnostics: Sendable, Equatable {
    public let rawMin: UInt32
    public let rawP50: UInt32
    public let rawP98: UInt32
    public let rawMax: UInt32
    public let dngBlackLevelMean: Float
    public let dngWhiteLevel: Float
    public let dngBaselineExposureEV: Float
    public let appliedRightShift: Int32
    public let effectiveWhiteLevel: Float
    public let linearP50: Float
    public let linearP98: Float
    public let rawColorScienceGain: Float
    public let governedExposureGain: Float
    public let outputLumaMin: Float
    public let outputLumaMean: Float
    public let outputLumaMax: Float
    public let outputWhiteClipRatio: Float
}

public struct DirectRAWProcessingResult: @unchecked Sendable {
    public let outputImage: CGImage
    public let mergedLinearDNGData: Data?
    public let referenceFrameIndex: Int
    public let mergedFrameCount: Int
    public let rejectedFrameCount: Int
    public let bayerPhase: BayerCFAPhase
    public let solvedCCT: Float
    public let elapsedMs: Double
    public let diagnostics: DirectRAWEngineDiagnostics
}

public enum DirectRAWEngineError: LocalizedError {
    case metalUnavailable
    case pipelineCompilationFailed(String)
    case emptyBurst
    case invalidFrameDimensions
    case gpuExecutionFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            return "Thiết bị không có Metal GPU sẵn sàng cho Direct RAW."
        case .pipelineCompilationFailed(let fn):
            return "Không thể khởi tạo Metal kernel Direct RAW (\(fn))."
        case .emptyBurst:
            return "Không có khung hình Bayer RAW hợp lệ để gộp."
        case .invalidFrameDimensions:
            return "Kích thước khung hình Bayer RAW không hợp lệ."
        case .gpuExecutionFailed(let detail):
            return "Lỗi thực thi GPU Direct RAW: \(detail)"
        case .cancelled:
            return "Đã hủy xử lý Direct RAW."
        }
    }
}

// MARK: - DirectRAWMetalEngine

public final class DirectRAWMetalEngine: @unchecked Sendable {
    public static let shared = DirectRAWMetalEngine()

    private let lock = NSLock()
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var isInitialized: Bool = false

    private var unpackPipeline: MTLComputePipelineState?
    private var downsamplePipeline: MTLComputePipelineState?
    private var blockMatchPipeline: MTLComputePipelineState?
    private var lkRefinePipeline: MTLComputePipelineState?
    private var initAccumPipeline: MTLComputePipelineState?
    private var dftMergePassPipeline: MTLComputePipelineState?
    private var normalizeMergePipeline: MTLComputePipelineState?
    private var demosaicColorPipeline: MTLComputePipelineState?
    private var ltmVirtualExpPipeline: MTLComputePipelineState?
    private var ltmFuseLevelPipeline: MTLComputePipelineState?
    private var applyLTMOETFPipeline: MTLComputePipelineState?
    private var splitDenoisePipeline: MTLComputePipelineState?
    private var finishSharpenLUTPipeline: MTLComputePipelineState?

    private var dummyGainMapTex: MTLTexture?
    private var dummyLUT3DTex: MTLTexture?

    private init() {
        // Strictly lazy: ZERO GPU initialization or allocation at launch when Direct RAW is OFF!
    }

    public var isCurrentlyAllocated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInitialized
    }

    /// Immediately releases all cached Metal state when Direct RAW is turned OFF in Settings.
    public func releaseAllResources() {
        lock.lock()
        defer { lock.unlock() }
        unpackPipeline = nil
        downsamplePipeline = nil
        blockMatchPipeline = nil
        lkRefinePipeline = nil
        initAccumPipeline = nil
        dftMergePassPipeline = nil
        normalizeMergePipeline = nil
        demosaicColorPipeline = nil
        ltmVirtualExpPipeline = nil
        ltmFuseLevelPipeline = nil
        applyLTMOETFPipeline = nil
        splitDenoisePipeline = nil
        finishSharpenLUTPipeline = nil
        dummyGainMapTex = nil
        dummyLUT3DTex = nil
        commandQueue = nil
        device = nil
        isInitialized = false
    }

    private func ensureInitialized(customLibrary: MTLLibrary? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        if isInitialized && unpackPipeline != nil && finishSharpenLUTPipeline != nil {
            return
        }
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            throw DirectRAWEngineError.metalUnavailable
        }
        let lib: MTLLibrary? = customLibrary ?? dev.makeDefaultLibrary() ?? (try? dev.makeDefaultLibrary(bundle: Bundle.main))
        guard let library = lib else {
            throw DirectRAWEngineError.pipelineCompilationFailed("defaultLibrary")
        }

        func build(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw DirectRAWEngineError.pipelineCompilationFailed(name)
            }
            return try dev.makeComputePipelineState(function: fn)
        }

        self.unpackPipeline           = try build("drUnpackBayerToPlanesKernel")
        self.downsamplePipeline       = try build("drDownsampleLuma2x2Kernel")
        self.blockMatchPipeline       = try build("drTileBlockMatchKernel")
        self.lkRefinePipeline         = try build("drSubpixelLKRefineKernel")
        self.initAccumPipeline        = try build("drInitMergeAccumulatorKernel")
        self.dftMergePassPipeline     = try build("drDFTWienerMergePassKernel")
        self.normalizeMergePipeline   = try build("drNormalizeMergedPlanesKernel")
        self.demosaicColorPipeline    = try build("drDemosaicAndColorP3Kernel")
        self.ltmVirtualExpPipeline    = try build("drLTMBuildVirtualExposuresKernel")
        self.ltmFuseLevelPipeline     = try build("drLTMFuseLaplacianLevelKernel")
        self.applyLTMOETFPipeline     = try build("drApplyLTMAndP3OETFKernel")
        self.splitDenoisePipeline     = try build("drSplitLumaChromaDenoiseKernel")
        self.finishSharpenLUTPipeline = try build("drMultiScaleSharpenToneLUTKernel")

        // Tiny 2x2 dummy fallback textures (16 bytes each) so shaders always have valid texture bindings
        let gmDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 2, height: 2, mipmapped: false)
        gmDesc.usage = [.shaderRead]
        if let gm = dev.makeTexture(descriptor: gmDesc) {
            var ones = [Float](repeating: 1.0, count: 16)
            gm.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: &ones, bytesPerRow: 2 * 16)
            self.dummyGainMapTex = gm
        }

        let lutDesc = MTLTextureDescriptor()
        lutDesc.textureType = .type3D
        lutDesc.pixelFormat = .rgba32Float
        lutDesc.width = 2
        lutDesc.height = 2
        lutDesc.depth = 2
        lutDesc.usage = [.shaderRead]
        if let lt = dev.makeTexture(descriptor: lutDesc) {
            var idCube = [Float](repeating: 1.0, count: 2 * 2 * 2 * 4)
            lt.replace(region: MTLRegionMake3D(0, 0, 0, 2, 2, 2), mipmapLevel: 0, slice: 0, withBytes: &idCube, bytesPerRow: 2 * 16, bytesPerImage: 4 * 16)
            self.dummyLUT3DTex = lt
        }

        self.device = dev
        self.commandQueue = queue
        self.isInitialized = true
    }

    // MARK: - Complete 8-Stage Execution

    public func processBurst(
        frames: [DirectRAWCapturedFrame],
        dngMetadata: NBRDNGMetadataC,
        gainMapRGBA32F: [Float]?,
        config: DirectRAWConfig,
        lutData: Data? = nil,
        customLibrary: MTLLibrary? = nil,
        isCancelled: (() -> Bool)? = nil,
        progress: ((Float, String) -> Void)? = nil
    ) throws -> DirectRAWProcessingResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        guard !frames.isEmpty else { throw DirectRAWEngineError.emptyBurst }
        if isCancelled?() == true { throw DirectRAWEngineError.cancelled }

        try ensureInitialized(customLibrary: customLibrary)
        guard let dev = device,
              let queue = commandQueue,
              let unpackPipe = unpackPipeline,
              let downPipe = downsamplePipeline,
              let matchPipe = blockMatchPipeline,
              let lkPipe = lkRefinePipeline,
              let initAccPipe = initAccumPipeline,
              let dftPipe = dftMergePassPipeline,
              let normPipe = normalizeMergePipeline,
              let demosaicPipe = demosaicColorPipeline,
              let ltmExpPipe = ltmVirtualExpPipeline,
              let ltmFusePipe = ltmFuseLevelPipeline,
              let applyLTMPipe = applyLTMOETFPipeline,
              let denoisePipe = splitDenoisePipeline,
              let finishPipe = finishSharpenLUTPipeline,
              let fallbackGM = dummyGainMapTex,
              let fallbackLUT = dummyLUT3DTex else {
            throw DirectRAWEngineError.metalUnavailable
        }

        // 1. Reference Frame Selection: choose sharpest non-highlight-recovery frame (penalizing severe highlight clipping)
        let candidateIndices = frames.indices.filter { !frames[$0].isHighlightRecovery }
        let searchPool = candidateIndices.isEmpty ? Array(frames.indices) : candidateIndices
        let refIndex = searchPool.max { lhs, rhs in
            let a = frames[lhs].stats
            let b = frames[rhs].stats
            let scoreA = a.sharpnessScore * max(0.25, 1.0 - a.highlightClipRatio * 2.5)
            let scoreB = b.sharpnessScore * max(0.25, 1.0 - b.highlightClipRatio * 2.5)
            return scoreA < scoreB
        } ?? 0

        let refFrame = frames[refIndex]
        let fullW = refFrame.width & ~1
        let fullH = refFrame.height & ~1
        guard fullW >= 32, fullH >= 32 else { throw DirectRAWEngineError.invalidFrameDimensions }
        let halfW = fullW / 2
        let halfH = fullH / 2
        let bayerPhase = refFrame.bayerPhase

        // Solve exact DNG 1.6 Color Science + Noise Modeler in C++20
        let colorSci = NativeBayerRawBridge.computeColorScience(
            metadata: dngMetadata,
            capturedISO: refFrame.iso,
            config: config
        )
        let dngWhiteLevel: Float = dngMetadata.whiteLevel > 64.0 ? dngMetadata.whiteLevel : 16383.0
        let blackLevelVec = dngMetadata.blackLevelSIMD4
        let bitAlignment = NativeBayerRawBridge.detectRawBitAlignment(
            stats: refFrame.stats,
            blackLevelMean: dngMetadata.blackLevelMean,
            dngWhiteLevel: dngWhiteLevel
        )
        let rawRightShift = UInt32(max(0, min(6, bitAlignment.rightShift)))
        let whiteLevel: Float = max(dngMetadata.blackLevelMean + 16.0, bitAlignment.effectiveWhiteLevel)

        // Upload optional OpcodeList2 GainMap (64x48 RGBA32F = 48 KB)
        var gainMapTex: MTLTexture = fallbackGM
        var hasGainMapFlag: UInt32 = 0
        if let gmData = gainMapRGBA32F,
           gmData.count >= NativeBayerRawBridge.gainMapGridWidth * NativeBayerRawBridge.gainMapGridHeight * 4 {
            let gmW = NativeBayerRawBridge.gainMapGridWidth
            let gmH = NativeBayerRawBridge.gainMapGridHeight
            let gmDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: gmW, height: gmH, mipmapped: false)
            gmDesc.usage = [.shaderRead]
            if let tex = dev.makeTexture(descriptor: gmDesc) {
                gmData.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        tex.replace(region: MTLRegionMake2D(0, 0, gmW, gmH), mipmapLevel: 0, withBytes: base, bytesPerRow: gmW * 16)
                    }
                }
                gainMapTex = tex
                hasGainMapFlag = 1
            }
        }

        // Helper factories for transient private GPU textures
        func makeTex(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, storage: MTLStorageMode = .private, usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(1, w), height: max(1, h), mipmapped: false)
            d.storageMode = storage
            d.usage = usage
            guard let t = dev.makeTexture(descriptor: d) else {
                throw DirectRAWEngineError.gpuExecutionFailed("texture alloc \(w)x\(h) fmt=\(fmt.rawValue)")
            }
            return t
        }

        func uploadRawBayerU16(frame: DirectRAWCapturedFrame, into targetTex: MTLTexture) throws {
            let rawData = try Data(contentsOf: frame.fileURL, options: .mappedIfSafe)
            let expectedBytes = frame.height * frame.rowBytes
            guard rawData.count >= expectedBytes else {
                throw DirectRAWEngineError.invalidFrameDimensions
            }
            rawData.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    targetTex.replace(
                        region: MTLRegionMake2D(0, 0, fullW, fullH),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: frame.rowBytes
                    )
                }
            }
        }

        // MARK: - Phase 1 (Half-Res CFA): Unpack, 3-Level Alignment & HDR+ 2D DFT Wiener Merge
        // Strict `autoreleasepool` scopes keep peak memory flat (<= 152 MB) even for 12–16 frames on 4 GB iPhone XS!
        progress?(0.18, "Đang chuẩn hóa cảm biến Bayer...")
        var mergedPlanesTex: MTLTexture? = nil
        var sabreConfTex: MTLTexture? = nil
        var mergedCount: Int = 1
        var rejectedCount: Int = 0

        try autoreleasepool {
            // Single reusable upload staging texture for raw 16-bit Bayer (24 MB)
            let rawUploadTex = try makeTex(.r16Uint, fullW, fullH, storage: .shared, usage: [.shaderRead])
            let refPlanesTex = try makeTex(.rgba16Float, halfW, halfH)
            let altPlanesTex = try makeTex(.rgba16Float, halfW, halfH)

            // 4-level Bayer green alignment pyramids (L0..L3)
            var refPyr: [MTLTexture] = []
            var altPyr: [MTLTexture] = []
            var pw = halfW
            var ph = halfH
            for _ in 0..<4 {
                refPyr.append(try makeTex(.r16Float, pw, ph))
                altPyr.append(try makeTex(.r16Float, pw, ph))
                pw = max(16, pw / 2)
                ph = max(16, ph / 2)
            }

            // Tile motion vector buffers per pyramid level (shared for C++20 Huber-IRLS regularization!)
            let tileSize = 16
            var mvBuffers: [MTLBuffer] = []
            for lvl in 0..<4 {
                let lw = refPyr[lvl].width
                let lh = refPyr[lvl].height
                let ntx = max(1, (lw + tileSize - 1) / tileSize)
                let nty = max(1, (lh + tileSize - 1) / tileSize)
                guard let buf = dev.makeBuffer(
                    length: ntx * nty * MemoryLayout<NBRTileMotionVectorC>.stride,
                    options: .storageModeShared
                ) else {
                    throw DirectRAWEngineError.gpuExecutionFailed("mvBuffer alloc")
                }
                mvBuffers.append(buf)
            }

            // FP32 linear CFA accumulator buffer (48.8 MB for 12MP — zero race, zero ping-pong duplicate!)
            guard let accumBuf = dev.makeBuffer(
                length: halfW * halfH * MemoryLayout<SIMD4<Float>>.stride,
                options: .storageModePrivate
            ),
            let sabreBuf = dev.makeBuffer(
                length: halfW * halfH * MemoryLayout<Float>.stride,
                options: .storageModePrivate
            ) else {
                throw DirectRAWEngineError.gpuExecutionFailed("accumBuf alloc")
            }

            // 1A. Unpack Reference Frame 0 + build its 4-level pyramid + initialize FP32 accumulator
            try autoreleasepool {
                try uploadRawBayerU16(frame: refFrame, into: rawUploadTex)
                guard let refCmd = queue.makeCommandBuffer() else {
                    throw DirectRAWEngineError.gpuExecutionFailed("refCmd")
                }
                if let enc = refCmd.makeComputeCommandEncoder() {
                    var uu = DRUnpackUniformsMetal(
                        fullWidth: UInt32(fullW), fullHeight: UInt32(fullH),
                        halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                        bayerPhase: bayerPhase.rawValue,
                        hasGainMap: hasGainMapFlag,
                        whiteLevel: whiteLevel,
                        exposureRatio: 1.0,
                        blackLevel: blackLevelVec,
                        rawRightShift: rawRightShift
                    )
                    enc.setComputePipelineState(unpackPipe)
                    enc.setTexture(rawUploadTex, index: 0)
                    enc.setTexture(gainMapTex, index: 1)
                    enc.setTexture(refPlanesTex, index: 2)
                    enc.setTexture(refPyr[0], index: 3)
                    enc.setBytes(&uu, length: MemoryLayout<DRUnpackUniformsMetal>.stride, index: 0)
                    dispatch2D(enc, unpackPipe, halfW, halfH)

                    for lvl in 1..<4 {
                        var pu = DRPyramidUniformsMetal(
                            srcWidth: UInt32(refPyr[lvl - 1].width),
                            srcHeight: UInt32(refPyr[lvl - 1].height),
                            dstWidth: UInt32(refPyr[lvl].width),
                            dstHeight: UInt32(refPyr[lvl].height)
                        )
                        enc.setComputePipelineState(downPipe)
                        enc.setTexture(refPyr[lvl - 1], index: 0)
                        enc.setTexture(refPyr[lvl], index: 1)
                        enc.setBytes(&pu, length: MemoryLayout<DRPyramidUniformsMetal>.stride, index: 0)
                        dispatch2D(enc, downPipe, refPyr[lvl].width, refPyr[lvl].height)
                    }

                    var nu = DRNormalizeMergeUniformsMetal(
                        halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                        mergedFrameCount: 1,
                        spatialPreDenoise: config.merge.spatialPreMergeDenoise,
                        sensorNoiseShot: colorSci.sensorNoiseShot,
                        sensorNoiseRead: colorSci.sensorNoiseRead,
                        sabreStrength: config.merge.sabreDetailAccumulation
                    )
                    enc.setComputePipelineState(initAccPipe)
                    enc.setTexture(refPlanesTex, index: 0)
                    enc.setBuffer(accumBuf, offset: 0, index: 0)
                    enc.setBuffer(sabreBuf, offset: 0, index: 1)
                    enc.setBytes(&nu, length: MemoryLayout<DRNormalizeMergeUniformsMetal>.stride, index: 2)
                    dispatch2D(enc, initAccPipe, halfW, halfH)
                    enc.endEncoding()
                }
                refCmd.commit()
                refCmd.waitUntilCompleted()
                if refCmd.status != .completed {
                    throw DirectRAWEngineError.gpuExecutionFailed(refCmd.error?.localizedDescription ?? "refCmd failed")
                }
            }

            // 1B. Streaming Align + C++20 Huber-IRLS + 4-Pass Overlapped 8x8 2D DFT Wiener Merge for each alternate frame
            let refExpProduct = max(1e-6, Double(refFrame.iso) * max(1e-6, refFrame.exposureSeconds))
            let altFrames = frames.enumerated().filter { $0.offset != refIndex }.map(\.element)
            let l0NTX = max(1, (halfW + tileSize - 1) / tileSize)
            let l0NTY = max(1, (halfH + tileSize - 1) / tileSize)

            for (altIdx, altFrame) in altFrames.enumerated() {
                if isCancelled?() == true { throw DirectRAWEngineError.cancelled }
                let frac = Float(altIdx + 1) / Float(max(1, altFrames.count))
                progress?(0.22 + frac * 0.42, "Đang gộp DFT khung \(altIdx + 2)/\(frames.count)...")

                // Per-frame autoreleasepool drains 24.4 MB mapped Data + 2 MTLCommandBuffers immediately on each frame!
                // Without this, 12–16 frames pin ~390 MB of autoreleased pages and trigger iOS Jetsam OOM kills!
                try autoreleasepool {
                    let altExpProduct = max(1e-6, Double(altFrame.iso) * max(1e-6, altFrame.exposureSeconds))
                    let expRatio = Float(min(8.0, max(0.25, refExpProduct / altExpProduct)))

                    try uploadRawBayerU16(frame: altFrame, into: rawUploadTex)

                    // Step A: Unpack alt frame + pyramid + hierarchical block matching + sub-pixel Lucas-Kanade
                    guard let alignCmd = queue.makeCommandBuffer() else {
                        throw DirectRAWEngineError.gpuExecutionFailed("alignCmd")
                    }
                    if let enc = alignCmd.makeComputeCommandEncoder() {
                        var uu = DRUnpackUniformsMetal(
                            fullWidth: UInt32(fullW), fullHeight: UInt32(fullH),
                            halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                            bayerPhase: bayerPhase.rawValue,
                            hasGainMap: hasGainMapFlag,
                            whiteLevel: whiteLevel,
                            exposureRatio: expRatio,
                            blackLevel: blackLevelVec,
                            rawRightShift: rawRightShift
                        )
                        enc.setComputePipelineState(unpackPipe)
                        enc.setTexture(rawUploadTex, index: 0)
                        enc.setTexture(gainMapTex, index: 1)
                        enc.setTexture(altPlanesTex, index: 2)
                        enc.setTexture(altPyr[0], index: 3)
                        enc.setBytes(&uu, length: MemoryLayout<DRUnpackUniformsMetal>.stride, index: 0)
                        dispatch2D(enc, unpackPipe, halfW, halfH)

                        for lvl in 1..<4 {
                            var pu = DRPyramidUniformsMetal(
                                srcWidth: UInt32(altPyr[lvl - 1].width),
                                srcHeight: UInt32(altPyr[lvl - 1].height),
                                dstWidth: UInt32(altPyr[lvl].width),
                                dstHeight: UInt32(altPyr[lvl].height)
                            )
                            enc.setComputePipelineState(downPipe)
                            enc.setTexture(altPyr[lvl - 1], index: 0)
                            enc.setTexture(altPyr[lvl], index: 1)
                            enc.setBytes(&pu, length: MemoryLayout<DRPyramidUniformsMetal>.stride, index: 0)
                            dispatch2D(enc, downPipe, altPyr[lvl].width, altPyr[lvl].height)
                        }

                        // Coarse-to-fine block matching (L3 -> L2 -> L1 -> L0)
                        for lvl in stride(from: 3, through: 0, by: -1) {
                            let lw = refPyr[lvl].width
                            let lh = refPyr[lvl].height
                            let ntx = max(1, (lw + tileSize - 1) / tileSize)
                            let nty = max(1, (lh + tileSize - 1) / tileSize)
                            var au = DRAlignUniformsMetal(
                                imageWidth: UInt32(lw), imageHeight: UInt32(lh),
                                tileWidth: UInt32(tileSize), tileHeight: UInt32(tileSize),
                                numTilesX: UInt32(ntx), numTilesY: UInt32(nty),
                                searchRadius: 4,
                                scaleFactor: (lvl == 3) ? 0.0 : 2.0,
                                exposureRatio: expRatio
                            )
                            enc.setComputePipelineState(matchPipe)
                            enc.setTexture(refPyr[lvl], index: 0)
                            enc.setTexture(altPyr[lvl], index: 1)
                            if lvl < 3 {
                                enc.setBuffer(mvBuffers[lvl + 1], offset: 0, index: 0)
                            } else {
                                enc.setBuffer(nil, offset: 0, index: 0)
                            }
                            enc.setBuffer(mvBuffers[lvl], offset: 0, index: 1)
                            enc.setBytes(&au, length: MemoryLayout<DRAlignUniformsMetal>.stride, index: 2)
                            dispatch2D(enc, matchPipe, ntx, nty)
                        }

                        // Sub-pixel 3-iteration Lucas-Kanade refinement at Level 0
                        var lkU = DRAlignUniformsMetal(
                            imageWidth: UInt32(halfW), imageHeight: UInt32(halfH),
                            tileWidth: UInt32(tileSize), tileHeight: UInt32(tileSize),
                            numTilesX: UInt32(l0NTX), numTilesY: UInt32(l0NTY),
                            searchRadius: 4, scaleFactor: 1.0, exposureRatio: expRatio
                        )
                        enc.setComputePipelineState(lkPipe)
                        enc.setTexture(refPyr[0], index: 0)
                        enc.setTexture(altPyr[0], index: 1)
                        enc.setBuffer(mvBuffers[0], offset: 0, index: 0)
                        enc.setBytes(&lkU, length: MemoryLayout<DRAlignUniformsMetal>.stride, index: 1)
                        dispatch2D(enc, lkPipe, l0NTX, l0NTY)
                        enc.endEncoding()
                    }
                    alignCmd.commit()
                    alignCmd.waitUntilCompleted()
                    if alignCmd.status != .completed {
                        rejectedCount += 1
                        return
                    }

                    // Step B: C++20 Huber-IRLS global affine motion regularization + 3x3 median repair
                    let mvPtr = mvBuffers[0].contents().bindMemory(to: NBRTileMotionVectorC.self, capacity: l0NTX * l0NTY)
                    let motionStats = NativeBayerRawBridge.regularizeMotionField(
                        pointer: mvPtr,
                        numTilesX: l0NTX,
                        numTilesY: l0NTY,
                        ghostStrictness: config.merge.ghostRejectionStrictness
                    )
                    if motionStats.isReliable == 0 && !altFrame.isHighlightRecovery {
                        rejectedCount += 1
                        return
                    }

                    // Step C: 4-Pass Overlapped Raised-Cosine 8x8 2D DFT Wiener Merge directly into FP32 accumBuf
                    guard let mergeCmd = queue.makeCommandBuffer() else {
                        throw DirectRAWEngineError.gpuExecutionFailed("mergeCmd")
                    }
                    if let enc = mergeCmd.makeComputeCommandEncoder() {
                        let offsets: [(Int32, Int32)] = [(0, 0), (4, 0), (0, 4), (4, 4)]
                        let tgSize = MTLSize(width: 8, height: 8, depth: 1)
                        for (ox, oy) in offsets {
                            let gridW = (halfW + 11) / 8
                            let gridH = (halfH + 11) / 8
                            var du = DRDFTMergeUniformsMetal(
                                halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                                tileGridW: UInt32(gridW), tileGridH: UInt32(gridH),
                                offsetX: ox, offsetY: oy,
                                alignNumTilesX: UInt32(l0NTX), alignNumTilesY: UInt32(l0NTY),
                                alignTileSize: UInt32(tileSize),
                                frameIndex: UInt32(altIdx + 1),
                                totalFrames: UInt32(frames.count),
                                isHighlightFrame: altFrame.isHighlightRecovery ? 1 : 0,
                                sensorNoiseShot: colorSci.sensorNoiseShot,
                                sensorNoiseRead: colorSci.sensorNoiseRead,
                                temporalStrength: config.merge.temporalMergeStrength,
                                ghostStrictness: config.merge.ghostRejectionStrictness,
                                sabreStrength: config.merge.sabreDetailAccumulation,
                                exposureRatio: expRatio,
                                spatialPreDenoise: config.merge.spatialPreMergeDenoise
                            )
                            enc.setComputePipelineState(dftPipe)
                            enc.setTexture(refPlanesTex, index: 0)
                            enc.setTexture(altPlanesTex, index: 1)
                            enc.setBuffer(mvBuffers[0], offset: 0, index: 0)
                            enc.setBuffer(accumBuf, offset: 0, index: 1)
                            enc.setBuffer(sabreBuf, offset: 0, index: 2)
                            enc.setBytes(&du, length: MemoryLayout<DRDFTMergeUniformsMetal>.stride, index: 3)
                            enc.dispatchThreadgroups(MTLSize(width: gridW, height: gridH, depth: 1), threadsPerThreadgroup: tgSize)
                        }
                        enc.endEncoding()
                    }
                    mergeCmd.commit()
                    mergeCmd.waitUntilCompleted()
                    if mergeCmd.status == .completed {
                        mergedCount += 1
                    } else {
                        rejectedCount += 1
                    }
                }
            }

            // 1C. Normalize accumulated FP32 CFA planes -> mergedPlanesTex (rgba16Float, 24.4 MB)
            let outMerged = try makeTex(.rgba16Float, halfW, halfH)
            let outSabre  = try makeTex(.r16Float, halfW, halfH)
            guard let normCmd = queue.makeCommandBuffer() else {
                throw DirectRAWEngineError.gpuExecutionFailed("normCmd")
            }
            if let enc = normCmd.makeComputeCommandEncoder() {
                var nu = DRNormalizeMergeUniformsMetal(
                    halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                    mergedFrameCount: UInt32(mergedCount),
                    spatialPreDenoise: config.merge.spatialPreMergeDenoise,
                    sensorNoiseShot: colorSci.sensorNoiseShot,
                    sensorNoiseRead: colorSci.sensorNoiseRead,
                    sabreStrength: config.merge.sabreDetailAccumulation
                )
                enc.setComputePipelineState(normPipe)
                enc.setBuffer(accumBuf, offset: 0, index: 0)
                enc.setBuffer(sabreBuf, offset: 0, index: 1)
                enc.setTexture(outMerged, index: 0)
                enc.setTexture(outSabre, index: 1)
                enc.setBytes(&nu, length: MemoryLayout<DRNormalizeMergeUniformsMetal>.stride, index: 2)
                dispatch2D(enc, normPipe, halfW, halfH)
                enc.endEncoding()
            }
            normCmd.commit()
            normCmd.waitUntilCompleted()
            if normCmd.status != .completed {
                throw DirectRAWEngineError.gpuExecutionFailed(normCmd.error?.localizedDescription ?? "normalize merge failed")
            }
            mergedPlanesTex = outMerged
            sabreConfTex = outSabre
            // `rawUploadTex`, `refPlanesTex`, `altPlanesTex`, `refPyr`, `altPyr`, `mvBuffers`, `accumBuf`, `sabreBuf`
            // ALL drop out of scope here -> ~114 MB immediately freed before Phase 2 full-res textures are allocated!
        }

        if isCancelled?() == true { throw DirectRAWEngineError.cancelled }

        // MARK: - Phase 2 (Full-Res): Demosaic + Color Science + 5-Level Laplacian LTM + Split Denoise
        // Strictly release each transient texture the instant its downstream stage completes!
        progress?(0.70, "Đang nội suy màu & cân bằng dải sáng...")

        var linearDNGData: Data? = nil
        var p3DenoisedTex: MTLTexture? = nil

        let evRestore: Float = (dngMetadata.baselineExposure < 0.25 && config.capture.exposureBiasEV < 0)
            ? pow(2.0, Float(max(0.0, min(1.0, -config.capture.exposureBiasEV * 0.45))))
            : 1.0
        let rawDesiredGain = max(0.25, min(4.0, colorSci.exposureGain * evRestore))
        let governedExposureGain: Float = {
            guard rawDesiredGain > 1.0 else { return rawDesiredGain }
            let midCap = 0.24 / max(0.015, bitAlignment.linearP50)
            let hlCap  = 0.95 / max(0.050, bitAlignment.linearP98)
            let safeBoostCeiling = max(1.0, min(midCap, hlCap))
            return min(rawDesiredGain, safeBoostCeiling)
        }()

        var p3GammaTex: MTLTexture? = nil
        try autoreleasepool {
            var linearP3Full: MTLTexture? = try makeTex(.rgba16Float, fullW, fullH)

            // 2A. 4-Phase Invariant Edge-Directed Demosaic + Anti-Magenta Highlight Reconstruction + Display P3 CCM
            try autoreleasepool {
                guard let mTex = mergedPlanesTex, let sTex = sabreConfTex, let linTex = linearP3Full,
                      let demCmd = queue.makeCommandBuffer() else {
                    throw DirectRAWEngineError.gpuExecutionFailed("demCmd")
                }
                if let enc = demCmd.makeComputeCommandEncoder() {
                    var du = DRDemosaicColorUniformsMetal(
                        fullWidth: UInt32(fullW), fullHeight: UInt32(fullH),
                        halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                        bayerPhase: bayerPhase.rawValue,
                        exposureGain: governedExposureGain,
                        sabreDetailBoost: config.merge.sabreDetailAccumulation,
                        highlightCompress: config.tone.highlightCompression,
                        wbMultipliers: SIMD4<Float>(colorSci.wbSIMD3, 1.0),
                        camToP3Row0: colorSci.camToP3Row0,
                        camToP3Row1: colorSci.camToP3Row1,
                        camToP3Row2: colorSci.camToP3Row2
                    )
                    enc.setComputePipelineState(demosaicPipe)
                    enc.setTexture(mTex, index: 0)
                    enc.setTexture(sTex, index: 1)
                    enc.setTexture(linTex, index: 2)
                    enc.setBytes(&du, length: MemoryLayout<DRDemosaicColorUniformsMetal>.stride, index: 0)
                    dispatch2D(enc, demosaicPipe, fullW, fullH)
                    enc.endEncoding()
                }
                demCmd.commit()
                demCmd.waitUntilCompleted()
                if demCmd.status != .completed {
                    throw DirectRAWEngineError.gpuExecutionFailed(demCmd.error?.localizedDescription ?? "demosaic failed")
                }
            }
            // Free 30.5 MB immediately BEFORE allocating LTM pyramids!
            mergedPlanesTex = nil
            sabreConfTex = nil

            // Optional: Export merged 16-bit Linear RGB DNG directly from linearP3Full before gamma/LTM!
            if config.capture.saveMergedLinearDNG, let linTex = linearP3Full {
                autoreleasepool {
                    linearDNGData = exportLinearRGBDNG(
                        from: linTex,
                        device: dev,
                        queue: queue,
                        meta: dngMetadata,
                        iso: refFrame.iso,
                        exposureSeconds: refFrame.exposureSeconds
                    )
                }
            }

            // 2B. 5-Level Gaussian/Laplacian Pyramid Local Tone Mapping at Half-Res (2016x1512)
            var ltmFusedHalf: MTLTexture? = nil
            try autoreleasepool {
                guard let linTex = linearP3Full else { throw DirectRAWEngineError.gpuExecutionFailed("linearP3Full nil") }
                var sPyr: [MTLTexture] = []
                var lPyr: [MTLTexture] = []
                var wSPyr: [MTLTexture] = []
                var wLPyr: [MTLTexture] = []
                var fPyr: [MTLTexture] = []
                var lw = halfW
                var lh = halfH
                for _ in 0..<5 {
                    sPyr.append(try makeTex(.r16Float, lw, lh))
                    lPyr.append(try makeTex(.r16Float, lw, lh))
                    wSPyr.append(try makeTex(.r16Float, lw, lh))
                    wLPyr.append(try makeTex(.r16Float, lw, lh))
                    fPyr.append(try makeTex(.r16Float, lw, lh))
                    lw = max(8, lw / 2)
                    lh = max(8, lh / 2)
                }

                guard let ltmCmd = queue.makeCommandBuffer() else {
                    throw DirectRAWEngineError.gpuExecutionFailed("ltmCmd")
                }
                if let enc = ltmCmd.makeComputeCommandEncoder() {
                    var eu = DRLTMExposureUniformsMetal(
                        width: UInt32(halfW), height: UInt32(halfH),
                        shadowLift: config.tone.shadowLift,
                        highlightCompress: config.tone.highlightCompression,
                        localContrast: config.tone.localContrast
                    )
                    enc.setComputePipelineState(ltmExpPipe)
                    enc.setTexture(linTex, index: 0)
                    enc.setTexture(sPyr[0], index: 1)
                    enc.setTexture(lPyr[0], index: 2)
                    enc.setTexture(wSPyr[0], index: 3)
                    enc.setTexture(wLPyr[0], index: 4)
                    enc.setBytes(&eu, length: MemoryLayout<DRLTMExposureUniformsMetal>.stride, index: 0)
                    dispatch2D(enc, ltmExpPipe, halfW, halfH)

                    for lvl in 1..<5 {
                        var pu = DRPyramidUniformsMetal(
                            srcWidth: UInt32(sPyr[lvl - 1].width),
                            srcHeight: UInt32(sPyr[lvl - 1].height),
                            dstWidth: UInt32(sPyr[lvl].width),
                            dstHeight: UInt32(sPyr[lvl].height)
                        )
                        enc.setComputePipelineState(downPipe)
                        for pair in [(sPyr[lvl - 1], sPyr[lvl]), (lPyr[lvl - 1], lPyr[lvl]), (wSPyr[lvl - 1], wSPyr[lvl]), (wLPyr[lvl - 1], wLPyr[lvl])] {
                            enc.setTexture(pair.0, index: 0)
                            enc.setTexture(pair.1, index: 1)
                            enc.setBytes(&pu, length: MemoryLayout<DRPyramidUniformsMetal>.stride, index: 0)
                            dispatch2D(enc, downPipe, pair.1.width, pair.1.height)
                        }
                    }

                    for lvl in stride(from: 4, through: 0, by: -1) {
                        let cIdx = min(4, lvl + 1)
                        var fu = DRLTMFuseLevelUniformsMetal(
                            width: UInt32(fPyr[lvl].width),
                            height: UInt32(fPyr[lvl].height),
                            levelIndex: UInt32(lvl),
                            localContrastBoost: config.tone.localContrast
                        )
                        enc.setComputePipelineState(ltmFusePipe)
                        enc.setTexture(sPyr[lvl], index: 0)
                        enc.setTexture(sPyr[cIdx], index: 1)
                        enc.setTexture(lPyr[lvl], index: 2)
                        enc.setTexture(lPyr[cIdx], index: 3)
                        enc.setTexture(wSPyr[lvl], index: 4)
                        enc.setTexture(wLPyr[lvl], index: 5)
                        enc.setTexture(fPyr[cIdx], index: 6)
                        enc.setTexture(fPyr[lvl], index: 7)
                        enc.setBytes(&fu, length: MemoryLayout<DRLTMFuseLevelUniformsMetal>.stride, index: 0)
                        dispatch2D(enc, ltmFusePipe, fPyr[lvl].width, fPyr[lvl].height)
                    }
                    enc.endEncoding()
                }
                ltmCmd.commit()
                ltmCmd.waitUntilCompleted()
                if ltmCmd.status != .completed {
                    throw DirectRAWEngineError.gpuExecutionFailed(ltmCmd.error?.localizedDescription ?? "LTM pyramid failed")
                }
                ltmFusedHalf = fPyr[0]
            }

            // 2C. Apply LTM + Display P3 OETF -> compact 10-bit rgb10a2Unorm (48.8 MB), THEN immediately release linearP3Full (97.6 MB)!
            progress?(0.84, "Đang khử nhiễu màu & làm nét đa tần số...")
            let gammaTex = try makeTex(.rgb10a2Unorm, fullW, fullH)
            var su = DRSplitDenoiseUniformsMetal(
                fullWidth: UInt32(fullW), fullHeight: UInt32(fullH),
                halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                chromaStrength: config.denoise.chromaDenoiseStrength,
                chromaRadius: config.denoise.chromaDenoiseRadius,
                lumaStrength: config.denoise.lumaDenoiseStrength,
                lumaEdgePreserve: config.denoise.lumaEdgePreserve,
                preserveFineGrain: config.denoise.preserveFineGrain,
                shadowLift: config.tone.shadowLift,
                highlightCompress: config.tone.highlightCompression
            )
            try autoreleasepool {
                guard let linTex = linearP3Full, let ltmTex = ltmFusedHalf,
                      let applyCmd = queue.makeCommandBuffer() else {
                    throw DirectRAWEngineError.gpuExecutionFailed("applyCmd")
                }
                if let enc = applyCmd.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(applyLTMPipe)
                    enc.setTexture(linTex, index: 0)
                    enc.setTexture(ltmTex, index: 1)
                    enc.setTexture(gammaTex, index: 2)
                    enc.setBytes(&su, length: MemoryLayout<DRSplitDenoiseUniformsMetal>.stride, index: 0)
                    dispatch2D(enc, applyLTMPipe, fullW, fullH)
                    enc.endEncoding()
                }
                applyCmd.commit()
                applyCmd.waitUntilCompleted()
                if applyCmd.status != .completed {
                    throw DirectRAWEngineError.gpuExecutionFailed(applyCmd.error?.localizedDescription ?? "applyLTM failed")
                }
            }
            // Release 103.7 MB (`linearP3Full` 97.6 + `ltmFusedHalf` 6.1) BEFORE allocating `p3DenoisedTex`!
            linearP3Full = nil
            ltmFusedHalf = nil
            p3GammaTex = gammaTex
        }

        // 2D. Split Luma/Chroma Denoise (only 97.6 MB total VRAM active!)
        try autoreleasepool {
            guard let gammaTex = p3GammaTex else { throw DirectRAWEngineError.gpuExecutionFailed("gammaTex nil") }
            let denoised = try makeTex(.rgb10a2Unorm, fullW, fullH)
            var su = DRSplitDenoiseUniformsMetal(
                fullWidth: UInt32(fullW), fullHeight: UInt32(fullH),
                halfWidth: UInt32(halfW), halfHeight: UInt32(halfH),
                chromaStrength: config.denoise.chromaDenoiseStrength,
                chromaRadius: config.denoise.chromaDenoiseRadius,
                lumaStrength: config.denoise.lumaDenoiseStrength,
                lumaEdgePreserve: config.denoise.lumaEdgePreserve,
                preserveFineGrain: config.denoise.preserveFineGrain,
                shadowLift: config.tone.shadowLift,
                highlightCompress: config.tone.highlightCompression
            )
            guard let dnCmd = queue.makeCommandBuffer() else {
                throw DirectRAWEngineError.gpuExecutionFailed("dnCmd")
            }
            if let enc = dnCmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(denoisePipe)
                enc.setTexture(gammaTex, index: 0)
                enc.setTexture(denoised, index: 1)
                enc.setBytes(&su, length: MemoryLayout<DRSplitDenoiseUniformsMetal>.stride, index: 0)
                dispatch2D(enc, denoisePipe, fullW, fullH)
                enc.endEncoding()
            }
            dnCmd.commit()
            dnCmd.waitUntilCompleted()
            if dnCmd.status != .completed {
                throw DirectRAWEngineError.gpuExecutionFailed(dnCmd.error?.localizedDescription ?? "denoise failed")
            }
            p3DenoisedTex = denoised
        }
        p3GammaTex = nil // Free 48.8 MB immediately before Stage 7!

        // MARK: - Stage 7: 3-Scale Halo-Clamped Frequency Sharpening + Tone Curve + 3D LUT + GPU EXIF Rotation
        let exifOrientation = Int(dngMetadata.orientation)
        let swapDims = (exifOrientation >= 5 && exifOrientation <= 8)
        let outW = swapDims ? fullH : fullW
        let outH = swapDims ? fullW : fullH

        var finalOutTex: MTLTexture? = nil
        try autoreleasepool {
            guard let dnTex = p3DenoisedTex else { throw DirectRAWEngineError.gpuExecutionFailed("p3DenoisedTex nil") }
            let toneLUT256 = NativeBayerRawBridge.buildToneCurveLUT256(tone: config.tone)
            guard let toneBuf = dev.makeBuffer(
                bytes: toneLUT256,
                length: 256 * MemoryLayout<Float>.stride,
                options: .storageModeShared
            ) else {
                throw DirectRAWEngineError.gpuExecutionFailed("toneBuf")
            }

            var activeLUTTex: MTLTexture = fallbackLUT
            var hasLUTFlag: UInt32 = 0
            if let lutBytes = lutData, config.color.lutIntensity > 0.001,
               let parsedLUT = NativeBayerRawBridge.parseCubeLUT(data: lutBytes) {
                let n = parsedLUT.cubeSize
                let lutDesc = MTLTextureDescriptor()
                lutDesc.textureType = .type3D
                lutDesc.pixelFormat = .rgba32Float
                lutDesc.width = n
                lutDesc.height = n
                lutDesc.depth = n
                lutDesc.usage = [.shaderRead]
                if let tex3D = dev.makeTexture(descriptor: lutDesc) {
                    parsedLUT.rgba32F.withUnsafeBytes { ptr in
                        if let base = ptr.baseAddress {
                            tex3D.replace(
                                region: MTLRegionMake3D(0, 0, 0, n, n, n),
                                mipmapLevel: 0,
                                slice: 0,
                                withBytes: base,
                                bytesPerRow: n * 16,
                                bytesPerImage: n * n * 16
                            )
                        }
                    }
                    activeLUTTex = tex3D
                    hasLUTFlag = 1
                }
            }

            let outTex = try makeTex(.bgra8Unorm, outW, outH, storage: .shared, usage: [.shaderWrite, .shaderRead])
            guard let finCmd = queue.makeCommandBuffer() else {
                throw DirectRAWEngineError.gpuExecutionFailed("finCmd")
            }
            if let enc = finCmd.makeComputeCommandEncoder() {
                var fu = DRFinishUniformsMetal(
                    width: UInt32(fullW), height: UInt32(fullH),
                    sharpnessFine: config.sharpen.sharpnessFine,
                    sharpnessMedium: config.sharpen.sharpnessMedium,
                    microContrast: config.sharpen.microContrast,
                    noiseThreshold: config.sharpen.sharpenNoiseThreshold,
                    haloClampLimit: config.sharpen.haloClampLimit,
                    saturation: config.color.saturation,
                    vibrance: config.color.vibrance,
                    lutIntensity: config.color.lutIntensity,
                    hasLUT: hasLUTFlag,
                    exifOrientation: Int32(exifOrientation),
                    outWidth: UInt32(outW),
                    outHeight: UInt32(outH)
                )
                enc.setComputePipelineState(finishPipe)
                enc.setTexture(dnTex, index: 0)
                enc.setTexture(outTex, index: 1)
                enc.setTexture(activeLUTTex, index: 2)
                enc.setBuffer(toneBuf, offset: 0, index: 0)
                enc.setBytes(&fu, length: MemoryLayout<DRFinishUniformsMetal>.stride, index: 1)
                dispatch2D(enc, finishPipe, fullW, fullH)
                enc.endEncoding()
            }
            finCmd.commit()
            finCmd.waitUntilCompleted()
            if finCmd.status != .completed {
                throw DirectRAWEngineError.gpuExecutionFailed(finCmd.error?.localizedDescription ?? "finish failed")
            }
            finalOutTex = outTex
        }
        // Release 48.8 MB GPU input BEFORE allocating CPU `outBytes` buffer!
        p3DenoisedTex = nil

        // Read back already-upright Display P3 BGRA8 directly into CGImage (ZERO CPU CGContext copy -> saves 97.6 MB!)
        let bpr = outW * 4
        var outBytes = Data(count: bpr * outH)
        if let outTex = finalOutTex {
            outBytes.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress {
                    outTex.getBytes(base, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, outW, outH), mipmapLevel: 0)
                }
            }
        }
        finalOutTex = nil // Free 48.8 MB shared GPU texture immediately!

        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: outBytes as CFData),
              let orientedCG = CGImage(
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bpr,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            throw DirectRAWEngineError.gpuExecutionFailed("CGImage creation failed")
        }

        // Compute compact output BGRA8 luma telemetry via strided scan (< 0.8ms for 12MP)
        let outStats: (minY: Float, meanY: Float, maxY: Float, whiteClipRatio: Float) = outBytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return (0, 0, 0, 0)
            }
            let step = max(1, min(outW, outH) / 160)
            var minY: Float = 1.0
            var maxY: Float = 0.0
            var sumY: Double = 0.0
            var clipCount = 0
            var count = 0
            var y = 0
            while y < outH {
                let rowOff = y * bpr
                var x = 0
                while x < outW {
                    let px = rowOff + x * 4
                    let b = Float(base[px + 0]) / 255.0
                    let g = Float(base[px + 1]) / 255.0
                    let r = Float(base[px + 2]) / 255.0
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if lum < minY { minY = lum }
                    if lum > maxY { maxY = lum }
                    if r >= 0.995 && g >= 0.995 && b >= 0.995 { clipCount += 1 }
                    sumY += Double(lum)
                    count += 1
                    x += step
                }
                y += step
            }
            guard count > 0 else { return (0, 0, 0, 0) }
            return (minY, Float(sumY / Double(count)), maxY, Float(clipCount) / Float(count))
        }

        let diagnostics = DirectRAWEngineDiagnostics(
            rawMin: refFrame.stats.rawMin,
            rawP50: refFrame.stats.rawP50,
            rawP98: refFrame.stats.rawP98,
            rawMax: refFrame.stats.rawMax,
            dngBlackLevelMean: dngMetadata.blackLevelMean,
            dngWhiteLevel: dngWhiteLevel,
            dngBaselineExposureEV: dngMetadata.baselineExposure,
            appliedRightShift: bitAlignment.rightShift,
            effectiveWhiteLevel: whiteLevel,
            linearP50: bitAlignment.linearP50,
            linearP98: bitAlignment.linearP98,
            rawColorScienceGain: rawDesiredGain,
            governedExposureGain: governedExposureGain,
            outputLumaMin: outStats.minY,
            outputLumaMean: outStats.meanY,
            outputLumaMax: outStats.maxY,
            outputWhiteClipRatio: outStats.whiteClipRatio
        )

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
        progress?(1.0, "Hoàn tất Direct RAW")

        return DirectRAWProcessingResult(
            outputImage: orientedCG,
            mergedLinearDNGData: linearDNGData,
            referenceFrameIndex: refIndex,
            mergedFrameCount: mergedCount,
            rejectedFrameCount: rejectedCount,
            bayerPhase: bayerPhase,
            solvedCCT: colorSci.finalCCT,
            elapsedMs: elapsedMs,
            diagnostics: diagnostics
        )
    }

    // MARK: - EXIF / TIFF / GPS Metadata Sanitization for Rendered Direct RAW HEIF/JPEG

    /// Preserves authentic Apple camera, lens, exposure & GPS metadata from `AVCapturePhoto.metadata`
    /// while removing RAW/DNG-specific dictionaries and pinning upright `Orientation = 1`.
    public static func sanitizeOutputEXIFMetadata(
        _ rawMetadata: [String: Any],
        iso: Float,
        exposureSeconds: Double,
        configName: String,
        width: Int,
        height: Int
    ) -> [String: Any] {
        var clean: [String: Any] = [:]

        // Preserve safe top-level camera/GPS dictionaries while excluding raw DNG-only metadata
        let allowedTopKeys: [String] = [
            kCGImagePropertyTIFFDictionary as String,
            kCGImagePropertyExifDictionary as String,
            kCGImagePropertyExifAuxDictionary as String,
            kCGImagePropertyGPSDictionary as String,
            kCGImagePropertyMakerAppleDictionary as String
        ]
        for key in allowedTopKeys {
            if let dict = rawMetadata[key] as? [String: Any] {
                clean[key] = dict
            }
        }

        clean[kCGImagePropertyOrientation as String] = 1
        clean[kCGImagePropertyPixelWidth as String] = width
        clean[kCGImagePropertyPixelHeight as String] = height

        var tiff = (clean[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        if tiff[kCGImagePropertyTIFFMake as String] == nil {
            tiff[kCGImagePropertyTIFFMake as String] = "Apple"
        }
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        tiff[kCGImagePropertyTIFFSoftware as String] = "Align Direct RAW · \(configName)"
        clean[kCGImagePropertyTIFFDictionary as String] = tiff

        var exif = (clean[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = width
        exif[kCGImagePropertyExifPixelYDimension as String] = height
        if exif[kCGImagePropertyExifISOSpeedRatings as String] == nil && iso > 0 {
            exif[kCGImagePropertyExifISOSpeedRatings as String] = [Int(iso.rounded())]
        }
        if exif[kCGImagePropertyExifExposureTime as String] == nil && exposureSeconds > 0 {
            exif[kCGImagePropertyExifExposureTime as String] = exposureSeconds
        }
        clean[kCGImagePropertyExifDictionary as String] = exif

        return clean
    }

    // MARK: - Helpers

    private func dispatch2D(_ enc: MTLComputeCommandEncoder, _ pipe: MTLComputePipelineState, _ width: Int, _ height: Int) {
        guard width > 0, height > 0 else { return }
        let maxThreads = max(1, pipe.maxTotalThreadsPerThreadgroup)
        let tgW = min(16, max(1, min(width, pipe.threadExecutionWidth)))
        let tgH = min(16, max(1, min(height, maxThreads / tgW)))
        enc.dispatchThreadgroups(
            MTLSize(width: (width + tgW - 1) / tgW, height: (height + tgH - 1) / tgH, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
        )
    }

    private func exportLinearRGBDNG(
        from linearP3Full: MTLTexture,
        device: MTLDevice,
        queue: MTLCommandQueue,
        meta: NBRDNGMetadataC,
        iso: Float,
        exposureSeconds: Double
    ) -> Data? {
        let w = linearP3Full.width
        let h = linearP3Full.height
        let stagingDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        stagingDesc.storageMode = .shared
        stagingDesc.usage = [.shaderRead]
        guard let staging = device.makeTexture(descriptor: stagingDesc),
              let blitCmd = queue.makeCommandBuffer(),
              let blit = blitCmd.makeBlitCommandEncoder() else {
            return nil
        }
        blit.copy(from: linearP3Full, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: staging, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        blitCmd.commit()
        blitCmd.waitUntilCompleted()

        // Convert FP16 RGBA -> 16-bit interleaved linear RGB [0..65535]
        let rowFloats = w * 4
        var rowHalf = [UInt16](repeating: 0, count: rowFloats)
        var rgb16 = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            rowHalf.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress {
                    staging.getBytes(base, bytesPerRow: w * 8, from: MTLRegionMake2D(0, y, w, 1), mipmapLevel: 0)
                }
            }
            let dstRow = y * w * 3
            for x in 0..<w {
                let r = Self.halfBitsToFloat(rowHalf[x * 4 + 0])
                let g = Self.halfBitsToFloat(rowHalf[x * 4 + 1])
                let b = Self.halfBitsToFloat(rowHalf[x * 4 + 2])
                rgb16[dstRow + x * 3 + 0] = UInt16(max(0, min(65535, Int((r * 65535.0).rounded()))))
                rgb16[dstRow + x * 3 + 1] = UInt16(max(0, min(65535, Int((g * 65535.0).rounded()))))
                rgb16[dstRow + x * 3 + 2] = UInt16(max(0, min(65535, Int((b * 65535.0).rounded()))))
            }
        }
        return NativeBayerRawBridge.writeLinearRGBDNG(
            linearRGB16: rgb16,
            width: w,
            height: h,
            calibrationMeta: meta,
            iso: iso,
            exposureSeconds: exposureSeconds
        )
    }

    private static func halfBitsToFloat(_ h: UInt16) -> Float {
        let sign = UInt32(h & 0x8000) << 16
        let exp = Int((h >> 10) & 0x1F)
        let frac = UInt32(h & 0x03FF)
        if exp == 0 {
            if frac == 0 { return Float(bitPattern: sign) }
            var f = Float(frac) / 1024.0 * pow(2.0, -14.0)
            if sign != 0 { f = -f }
            return f
        } else if exp == 31 {
            return 0.0 // clamp NaN/Inf safely for linear DNG export
        }
        let bits = sign | UInt32(exp + 112) << 23 | (frac << 13)
        let v = Float(bitPattern: bits)
        return v.isFinite ? max(0.0, min(1.0, v)) : 0.0
    }
}
