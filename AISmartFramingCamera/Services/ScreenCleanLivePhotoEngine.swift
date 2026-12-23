//
//  ScreenCleanLivePhotoEngine.swift
//  AISmartFramingCamera
//

import Foundation
import Metal
import CoreGraphics
import CoreVideo
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import simd

// MARK: - 5-Tap Photobooth vs 6-Tap Screen-Clean Live Photo State Machine

public enum PhotoTabMultiTapAction: Equatable, Sendable {
    case none
    case hintPhotobooth(remaining: Int)
    case schedulePhotoboothOrAwaitSixth
    case triggerScreenCleanLiveToggle
}

public struct PhotoTabMultiTapStateMachine: Equatable, Sendable {
    public static let interTapWindow: TimeInterval = 1.45
    public static let fifthTapSettleWindow: TimeInterval = 0.38

    public private(set) var tapCount: Int = 0
    public private(set) var lastTapTime: TimeInterval = -100.0
    public private(set) var isAwaitingSixthTap: Bool = false

    public init() {}

    public mutating func reset() {
        tapCount = 0
        isAwaitingSixthTap = false
    }

    public mutating func registerTap(at now: TimeInterval) -> PhotoTabMultiTapAction {
        if now - lastTapTime <= Self.interTapWindow {
            tapCount += 1
        } else {
            tapCount = 1
            isAwaitingSixthTap = false
        }
        lastTapTime = now

        if tapCount >= 6 {
            tapCount = 0
            isAwaitingSixthTap = false
            return .triggerScreenCleanLiveToggle
        }
        if tapCount == 5 {
            isAwaitingSixthTap = true
            return .schedulePhotoboothOrAwaitSixth
        }
        if tapCount >= 3 {
            return .hintPhotobooth(remaining: 5 - tapCount)
        }
        return .none
    }

    public mutating func commitPendingFifthTapIfStillWaiting() -> Bool {
        guard isAwaitingSixthTap && tapCount == 5 else { return false }
        tapCount = 0
        isAwaitingSixthTap = false
        return true
    }
}

// MARK: - Configuration & Diagnostics

public struct ScreenCleanProcessingConfig: Equatable, Sendable {
    public var iso: Float
    public var gridBoost: Float
    public var casStrength: Float
    public var ditherAmplitude: Float
    public var temporalMaxAlpha: Float
    public var lightweightFallback: Bool

    public init(
        iso: Float = 200.0,
        gridBoost: Float = 1.05,
        casStrength: Float = 0.72,
        ditherAmplitude: Float = 0.0045,
        temporalMaxAlpha: Float = 0.40,
        lightweightFallback: Bool = false
    ) {
        self.iso = iso
        self.gridBoost = gridBoost
        self.casStrength = casStrength
        self.ditherAmplitude = ditherAmplitude
        self.temporalMaxAlpha = temporalMaxAlpha
        self.lightweightFallback = lightweightFallback
    }

    public var normalizedISOStrength: Float {
        let clampedISO = max(50.0, min(3200.0, iso.isFinite ? iso : 200.0))
        let logVal = log2(clampedISO / 50.0) / 6.0 // 50 -> 0.0, 3200 -> 1.0
        return max(0.0, min(1.0, logVal))
    }
}

public enum ScreenCleanEngineError: LocalizedError {
    case metalUnavailable
    case pipelineCompilationFailed(String)
    case invalidImageDimensions
    case missingVideoTrack
    case readerWriterSetupFailed(String)
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable: return "Metal GPU không khả dụng cho xử lý khử màn hình."
        case .pipelineCompilationFailed(let fn): return "Không khởi tạo được shader \(fn)."
        case .invalidImageDimensions: return "Kích thước ảnh không hợp lệ."
        case .missingVideoTrack: return "Không tìm thấy track video trong Live Photo."
        case .readerWriterSetupFailed(let msg): return "Lỗi khởi tạo bộ ghi Live Photo: \(msg)"
        case .exportFailed(let msg): return "Lỗi xuất Live Photo đã khử màn hình: \(msg)"
        }
    }
}

// MARK: - Metal Uniforms (1:1 Byte Layout with ScreenCleanMetalShaders.metal)

private struct SCCommonUniformsMetal {
    var width: UInt32
    var height: UInt32
    var scaleFactor: Float
    var isoStrength: Float
    var gridBoost: Float
    var casStrength: Float
    var ditherAmplitude: Float
    var isStill: UInt32
    var frameIndex: UInt32
    var temporalMaxAlpha: Float
    var pad0: UInt32 = 0
    var pad1: Float = 0
}

private struct SCDownsampleUniformsMetal {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
}

private struct SCChromaLevelUniformsMetal {
    var width: UInt32
    var height: UInt32
    var sigmaSpatial: Float
    var sigmaLuma: Float
    var sigmaChroma: Float
    var deadZoneBase: Float
    var deadZoneGrid: Float
    var coarseBlend: Float
    var hasCoarse: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

private struct SCTileMatchUniformsMetal {
    var width: UInt32
    var height: UInt32
    var tileSize: UInt32
    var numTilesX: UInt32
    var numTilesY: UInt32
    var searchRadius: Int32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
}

private struct SCTileMotionMetal {
    var dx: Float
    var dy: Float
    var sad: Float
    var lumaBias: Float
}

// MARK: - ScreenCleanLivePhotoEngine (Lazy Zero-Idle Metal Pipeline for Still + Live Photo .mov)

public final class ScreenCleanLivePhotoEngine: @unchecked Sendable {
    public static let shared = ScreenCleanLivePhotoEngine()

    private let stateLock = NSLock()
    private let gpuSerialQueue = DispatchQueue(label: "com.aismartframing.screenclean.gpu", qos: .userInitiated)

    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var textureCache: CVMetalTextureCache?
    private var isInitialized: Bool = false

    private var convertDetectPipeline: MTLComputePipelineState?
    private var downsamplePipeline: MTLComputePipelineState?
    private var smoothGridPipeline: MTLComputePipelineState?
    private var chromaCrossBilateralPipeline: MTLComputePipelineState?
    private var tensorRawPipeline: MTLComputePipelineState?
    private var tensorSolvePipeline: MTLComputePipelineState?
    private var anisotropicLumaPipeline: MTLComputePipelineState?
    private var tileMatchPipeline: MTLComputePipelineState?
    private var temporalAccumPipeline: MTLComputePipelineState?
    private var casOutputPipeline: MTLComputePipelineState?

    private init() {}

    public func releaseAllResources() {
        stateLock.lock()
        defer { stateLock.unlock() }
        convertDetectPipeline = nil
        downsamplePipeline = nil
        smoothGridPipeline = nil
        chromaCrossBilateralPipeline = nil
        tensorRawPipeline = nil
        tensorSolvePipeline = nil
        anisotropicLumaPipeline = nil
        tileMatchPipeline = nil
        temporalAccumPipeline = nil
        casOutputPipeline = nil
        textureCache = nil
        commandQueue = nil
        device = nil
        isInitialized = false
    }

    private func ensureInitialized(customLibrary: MTLLibrary? = nil) throws -> (MTLDevice, MTLCommandQueue) {
        stateLock.lock()
        defer { stateLock.unlock() }

        if isInitialized, let dev = device, let queue = commandQueue, casOutputPipeline != nil {
            return (dev, queue)
        }

        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            throw ScreenCleanEngineError.metalUnavailable
        }

        var lib: MTLLibrary? = customLibrary
        if lib == nil, let testPath = ProcessInfo.processInfo.environment["SC_TEST_METALLIB"], !testPath.isEmpty {
            lib = try? dev.makeLibrary(URL: URL(fileURLWithPath: testPath))
        }
        if lib == nil {
            lib = dev.makeDefaultLibrary() ?? (try? dev.makeDefaultLibrary(bundle: Bundle.main))
        }
        guard let library = lib else {
            throw ScreenCleanEngineError.pipelineCompilationFailed("defaultLibrary")
        }

        func makePipe(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw ScreenCleanEngineError.pipelineCompilationFailed(name)
            }
            return try dev.makeComputePipelineState(function: fn)
        }

        self.convertDetectPipeline = try makePipe("scConvertAndDetectGridKernel")
        self.downsamplePipeline = try makePipe("scDownsample2x2Kernel")
        self.smoothGridPipeline = try makePipe("scSmoothGridMaskKernel")
        self.chromaCrossBilateralPipeline = try makePipe("scChromaCrossBilateralKernel")
        self.tensorRawPipeline = try makePipe("scStructureTensorRawKernel")
        self.tensorSolvePipeline = try makePipe("scStructureTensorSolveKernel")
        self.anisotropicLumaPipeline = try makePipe("scAnisotropicLumaCleanKernel")
        self.tileMatchPipeline = try makePipe("scTemporalTileBlockMatchKernel")
        self.temporalAccumPipeline = try makePipe("scTemporalClampedAccumKernel")
        self.casOutputPipeline = try makePipe("scBandLimitedCASOutputKernel")

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
        self.textureCache = cache
        self.device = dev
        self.commandQueue = queue
        self.isInitialized = true
        return (dev, queue)
    }

    // MARK: - Working Texture Bundle (Allocated per job, released immediately via ARC)

    private final class WorkingBuffers: @unchecked Sendable {
        let width: Int
        let height: Int
        let halfW: Int
        let halfH: Int
        let quarterW: Int
        let quarterH: Int
        let eighthW: Int
        let eighthH: Int

        let yccFull: MTLTexture
        let yccHalf: MTLTexture
        let yccQuarter: MTLTexture
        let yccEighth: MTLTexture
        let smoothMaskQuarter: MTLTexture

        let chromaCleanEighth: MTLTexture
        let chromaCleanQuarter: MTLTexture
        let chromaCleanHalf: MTLTexture
        let chromaCleanFull: MTLTexture

        let tensorRaw: MTLTexture
        let tensorFeatures: MTLTexture
        let cleanLumaFull: MTLTexture

        // Temporal buffers (allocated only when enableTemporal == true)
        var historyTexA: MTLTexture?
        var historyTexB: MTLTexture?
        var prevQuarterTex: MTLTexture?
        var tileMotionBuffer: MTLBuffer?
        var tileMatchUniforms: SCTileMatchUniformsMetal?
        var activeHistoryIndex: Int = 0

        init?(device: MTLDevice, width: Int, height: Int, enableTemporal: Bool) {
            self.width = width
            self.height = height
            self.halfW = max(2, (width + 1) / 2)
            self.halfH = max(2, (height + 1) / 2)
            self.quarterW = max(2, (halfW + 1) / 2)
            self.quarterH = max(2, (halfH + 1) / 2)
            self.eighthW = max(2, (quarterW + 1) / 2)
            self.eighthH = max(2, (quarterH + 1) / 2)

            func makeRGBA16(_ w: Int, _ h: Int) -> MTLTexture? {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false
                )
                desc.storageMode = .private
                desc.usage = [.shaderRead, .shaderWrite]
                return device.makeTexture(descriptor: desc)
            }

            guard let yccFull = makeRGBA16(width, height),
                  let yccHalf = makeRGBA16(halfW, halfH),
                  let yccQuarter = makeRGBA16(quarterW, quarterH),
                  let yccEighth = makeRGBA16(eighthW, eighthH),
                  let smoothMaskQuarter = makeRGBA16(quarterW, quarterH),
                  let chromaCleanEighth = makeRGBA16(eighthW, eighthH),
                  let chromaCleanQuarter = makeRGBA16(quarterW, quarterH),
                  let chromaCleanHalf = makeRGBA16(halfW, halfH),
                  let chromaCleanFull = makeRGBA16(width, height),
                  let tensorRaw = makeRGBA16(width, height),
                  let tensorFeatures = makeRGBA16(width, height),
                  let cleanLumaFull = makeRGBA16(width, height) else {
                return nil
            }

            self.yccFull = yccFull
            self.yccHalf = yccHalf
            self.yccQuarter = yccQuarter
            self.yccEighth = yccEighth
            self.smoothMaskQuarter = smoothMaskQuarter
            self.chromaCleanEighth = chromaCleanEighth
            self.chromaCleanQuarter = chromaCleanQuarter
            self.chromaCleanHalf = chromaCleanHalf
            self.chromaCleanFull = chromaCleanFull
            self.tensorRaw = tensorRaw
            self.tensorFeatures = tensorFeatures
            self.cleanLumaFull = cleanLumaFull

            if enableTemporal {
                guard let histA = makeRGBA16(width, height),
                      let histB = makeRGBA16(width, height),
                      let prevQ = makeRGBA16(quarterW, quarterH) else {
                    return nil
                }
                let tileSize: UInt32 = 16
                let numTilesX = max(1, (UInt32(quarterW) + tileSize - 1) / tileSize)
                let numTilesY = max(1, (UInt32(quarterH) + tileSize - 1) / tileSize)
                let motionBytes = Int(numTilesX * numTilesY) * MemoryLayout<SCTileMotionMetal>.stride
                guard let buf = device.makeBuffer(length: max(64, motionBytes), options: .storageModePrivate) else {
                    return nil
                }
                self.historyTexA = histA
                self.historyTexB = histB
                self.prevQuarterTex = prevQ
                self.tileMotionBuffer = buf
                self.tileMatchUniforms = SCTileMatchUniformsMetal(
                    width: UInt32(quarterW),
                    height: UInt32(quarterH),
                    tileSize: tileSize,
                    numTilesX: numTilesX,
                    numTilesY: numTilesY,
                    searchRadius: 4
                )
            }
        }
    }

    private func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let tw = max(1, min(16, pipeline.threadExecutionWidth))
        let th = max(1, min(16, pipeline.maxTotalThreadsPerThreadgroup / tw))
        let groups = MTLSize(
            width: (width + tw - 1) / tw,
            height: (height + th - 1) / th,
            depth: 1
        )
        encoder.setComputePipelineState(pipeline)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func encodeFullPipeline(
        commandBuffer: MTLCommandBuffer,
        srcTex: MTLTexture,
        dstTex: MTLTexture,
        buffers: WorkingBuffers,
        config: ScreenCleanProcessingConfig,
        isStill: Bool,
        frameIndex: UInt32
    ) {
        guard let pConvert = convertDetectPipeline,
              let pDown = downsamplePipeline,
              let pSmoothMask = smoothGridPipeline,
              let pChroma = chromaCrossBilateralPipeline,
              let pTensorRaw = tensorRawPipeline,
              let pTensorSolve = tensorSolvePipeline,
              let pAniso = anisotropicLumaPipeline,
              let pCAS = casOutputPipeline,
              let enc = commandBuffer.makeComputeCommandEncoder() else {
            return
        }

        let shortSide = Float(min(buffers.width, buffers.height))
        let scaleFactor = max(0.75, min(3.2, shortSide / 1080.0))
        let effectiveBoost = config.lightweightFallback ? (config.gridBoost * 0.72) : config.gridBoost

        var common = SCCommonUniformsMetal(
            width: UInt32(buffers.width),
            height: UInt32(buffers.height),
            scaleFactor: scaleFactor,
            isoStrength: config.normalizedISOStrength,
            gridBoost: effectiveBoost,
            casStrength: config.casStrength,
            ditherAmplitude: config.ditherAmplitude,
            isStill: isStill ? 1 : 0,
            frameIndex: frameIndex,
            temporalMaxAlpha: config.lightweightFallback ? 0.0 : config.temporalMaxAlpha
        )

        // Stage 0 & 1: RGB -> YCbCr + Grid Confidence
        enc.setTexture(srcTex, index: 0)
        enc.setTexture(buffers.yccFull, index: 1)
        enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pConvert, width: buffers.width, height: buffers.height)

        // Build 1/2, 1/4, 1/8 pyramid
        func encodeDown(_ src: MTLTexture, _ dst: MTLTexture, _ sw: Int, _ sh: Int, _ dw: Int, _ dh: Int) {
            var du = SCDownsampleUniformsMetal(
                srcWidth: UInt32(sw), srcHeight: UInt32(sh),
                dstWidth: UInt32(dw), dstHeight: UInt32(dh)
            )
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBytes(&du, length: MemoryLayout<SCDownsampleUniformsMetal>.stride, index: 0)
            dispatch2D(encoder: enc, pipeline: pDown, width: dw, height: dh)
        }
        encodeDown(buffers.yccFull, buffers.yccHalf, buffers.width, buffers.height, buffers.halfW, buffers.halfH)
        encodeDown(buffers.yccHalf, buffers.yccQuarter, buffers.halfW, buffers.halfH, buffers.quarterW, buffers.quarterH)
        encodeDown(buffers.yccQuarter, buffers.yccEighth, buffers.quarterW, buffers.quarterH, buffers.eighthW, buffers.eighthH)

        // Smooth coherent screen-grid mask at 1/4 res
        enc.setTexture(buffers.yccQuarter, index: 0)
        enc.setTexture(buffers.smoothMaskQuarter, index: 1)
        dispatch2D(encoder: enc, pipeline: pSmoothMask, width: buffers.quarterW, height: buffers.quarterH)

        // Stage 2: Bottom-up 3-level Chroma Cross-Bilateral Demoire
        func encodeChromaLevel(
            curr: MTLTexture,
            coarse: MTLTexture,
            outTex: MTLTexture,
            w: Int,
            h: Int,
            sigmaS: Float,
            sigmaY: Float,
            sigmaC: Float,
            dzBase: Float,
            dzGrid: Float,
            coarseBlend: Float,
            hasCoarse: Bool
        ) {
            var cu = SCChromaLevelUniformsMetal(
                width: UInt32(w),
                height: UInt32(h),
                sigmaSpatial: sigmaS,
                sigmaLuma: sigmaY,
                sigmaChroma: sigmaC,
                deadZoneBase: dzBase,
                deadZoneGrid: dzGrid,
                coarseBlend: coarseBlend,
                hasCoarse: hasCoarse ? 1 : 0
            )
            enc.setTexture(curr, index: 0)
            enc.setTexture(coarse, index: 1)
            enc.setTexture(buffers.smoothMaskQuarter, index: 2)
            enc.setTexture(outTex, index: 3)
            enc.setBytes(&cu, length: MemoryLayout<SCChromaLevelUniformsMetal>.stride, index: 0)
            dispatch2D(encoder: enc, pipeline: pChroma, width: w, height: h)
        }

        encodeChromaLevel(
            curr: buffers.yccEighth, coarse: buffers.yccEighth, outTex: buffers.chromaCleanEighth,
            w: buffers.eighthW, h: buffers.eighthH,
            sigmaS: 2.2, sigmaY: 0.095, sigmaC: 0.085,
            dzBase: 0.025, dzGrid: 0.105, coarseBlend: 0.0, hasCoarse: false
        )
        encodeChromaLevel(
            curr: buffers.yccQuarter, coarse: buffers.chromaCleanEighth, outTex: buffers.chromaCleanQuarter,
            w: buffers.quarterW, h: buffers.quarterH,
            sigmaS: 1.9, sigmaY: 0.080, sigmaC: 0.072,
            dzBase: 0.022, dzGrid: 0.095, coarseBlend: 0.72, hasCoarse: true
        )
        encodeChromaLevel(
            curr: buffers.yccHalf, coarse: buffers.chromaCleanQuarter, outTex: buffers.chromaCleanHalf,
            w: buffers.halfW, h: buffers.halfH,
            sigmaS: 1.65, sigmaY: 0.068, sigmaC: 0.062,
            dzBase: 0.018, dzGrid: 0.085, coarseBlend: 0.68, hasCoarse: true
        )
        encodeChromaLevel(
            curr: buffers.yccFull, coarse: buffers.chromaCleanHalf, outTex: buffers.chromaCleanFull,
            w: buffers.width, h: buffers.height,
            sigmaS: 1.45, sigmaY: 0.055, sigmaC: 0.055,
            dzBase: 0.015, dzGrid: 0.075, coarseBlend: 0.62, hasCoarse: true
        )

        // Stage 3a: Structure Tensor (macro gradients + coherence + Harris cornerness)
        enc.setTexture(buffers.chromaCleanFull, index: 0)
        enc.setTexture(buffers.tensorRaw, index: 1)
        enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pTensorRaw, width: buffers.width, height: buffers.height)

        enc.setTexture(buffers.tensorRaw, index: 0)
        enc.setTexture(buffers.tensorFeatures, index: 1)
        enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pTensorSolve, width: buffers.width, height: buffers.height)

        // Stage 3b: Anisotropic Edge-Tangent Luma De-Pixelation
        enc.setTexture(buffers.chromaCleanFull, index: 0)
        enc.setTexture(buffers.tensorRaw, index: 1)
        enc.setTexture(buffers.tensorFeatures, index: 2)
        enc.setTexture(buffers.cleanLumaFull, index: 3)
        enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pAniso, width: buffers.width, height: buffers.height)

        // Stage 4: Optional Motion-Aligned Clamped Temporal Denoise (Live Photo .mov)
        var finalYCCSource = buffers.cleanLumaFull
        if !isStill,
           !config.lightweightFallback,
           let pTileMatch = tileMatchPipeline,
           let pTemporal = temporalAccumPipeline,
           let histA = buffers.historyTexA,
           let histB = buffers.historyTexB,
           let prevQ = buffers.prevQuarterTex,
           let motionBuf = buffers.tileMotionBuffer,
           var tileU = buffers.tileMatchUniforms {
            let prevHist = (buffers.activeHistoryIndex == 0) ? histA : histB
            let currHist = (buffers.activeHistoryIndex == 0) ? histB : histA

            if frameIndex > 0 {
                enc.setTexture(buffers.yccQuarter, index: 0)
                enc.setTexture(prevQ, index: 1)
                enc.setBuffer(motionBuf, offset: 0, index: 0)
                enc.setBytes(&tileU, length: MemoryLayout<SCTileMatchUniformsMetal>.stride, index: 1)
                dispatch2D(
                    encoder: enc,
                    pipeline: pTileMatch,
                    width: Int(tileU.numTilesX),
                    height: Int(tileU.numTilesY)
                )
            }

            enc.setTexture(buffers.cleanLumaFull, index: 0)
            enc.setTexture(prevHist, index: 1)
            enc.setTexture(currHist, index: 2)
            enc.setBuffer(motionBuf, offset: 0, index: 0)
            enc.setBytes(&tileU, length: MemoryLayout<SCTileMatchUniformsMetal>.stride, index: 1)
            enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 2)
            dispatch2D(encoder: enc, pipeline: pTemporal, width: buffers.width, height: buffers.height)

            finalYCCSource = currHist
            buffers.activeHistoryIndex = (buffers.activeHistoryIndex == 0) ? 1 : 0
        }

        // Stage 5: Band-Limited CAS + Organic Dither -> RGB/BGRA
        enc.setTexture(finalYCCSource, index: 0)
        enc.setTexture(buffers.tensorFeatures, index: 1)
        enc.setTexture(dstTex, index: 2)
        enc.setBytes(&common, length: MemoryLayout<SCCommonUniformsMetal>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pCAS, width: buffers.width, height: buffers.height)
        enc.endEncoding()

        // Snapshot quarter-res luma for next video frame's tile alignment
        if !isStill, !config.lightweightFallback, let prevQ = buffers.prevQuarterTex,
           let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.copy(
                from: buffers.yccQuarter,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: buffers.quarterW, height: buffers.quarterH, depth: 1),
                to: prevQ,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
        }
    }

    // MARK: - Public Still Image Processing

    public func processStillImage(
        _ cgImage: CGImage,
        config: ScreenCleanProcessingConfig = ScreenCleanProcessingConfig(),
        customLibrary: MTLLibrary? = nil
    ) throws -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 8, height >= 8 else {
            throw ScreenCleanEngineError.invalidImageDimensions
        }

        return try gpuSerialQueue.sync {
            let (dev, queue) = try ensureInitialized(customLibrary: customLibrary)

            let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapColorSpace = colorSpace.model == .rgb ? colorSpace : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let bytesPerRow = width * 4
            var rgbaBytes = [UInt8](repeating: 0, count: height * bytesPerRow)

            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let ctx = CGContext(
                data: &rgbaBytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: bitmapColorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw ScreenCleanEngineError.invalidImageDimensions
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            let ioDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
            )
            ioDesc.storageMode = .shared
            ioDesc.usage = [.shaderRead]
            guard let srcTex = dev.makeTexture(descriptor: ioDesc) else {
                throw ScreenCleanEngineError.metalUnavailable
            }
            rgbaBytes.withUnsafeBytes { raw in
                if let ptr = raw.baseAddress {
                    srcTex.replace(
                        region: MTLRegionMake2D(0, 0, width, height),
                        mipmapLevel: 0,
                        withBytes: ptr,
                        bytesPerRow: bytesPerRow
                    )
                }
            }

            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
            )
            outDesc.storageMode = .shared
            outDesc.usage = [.shaderWrite]
            guard let dstTex = dev.makeTexture(descriptor: outDesc),
                  let buffers = WorkingBuffers(device: dev, width: width, height: height, enableTemporal: false),
                  let cmd = queue.makeCommandBuffer() else {
                throw ScreenCleanEngineError.metalUnavailable
            }

            encodeFullPipeline(
                commandBuffer: cmd,
                srcTex: srcTex,
                dstTex: dstTex,
                buffers: buffers,
                config: config,
                isStill: true,
                frameIndex: 0
            )
            cmd.commit()
            cmd.waitUntilCompleted()
            if let err = cmd.error {
                throw ScreenCleanEngineError.exportFailed(err.localizedDescription)
            }

            var outBytes = [UInt8](repeating: 0, count: height * bytesPerRow)
            outBytes.withUnsafeMutableBytes { raw in
                if let ptr = raw.baseAddress {
                    dstTex.getBytes(ptr, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                }
            }

            let outData = Data(outBytes)
            guard let provider = CGDataProvider(data: outData as CFData),
                  let resultCG = CGImage(
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bitsPerPixel: 32,
                    bytesPerRow: bytesPerRow,
                    space: bitmapColorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                  ) else {
                throw ScreenCleanEngineError.exportFailed("Không dựng được CGImage đầu ra")
            }
            return resultCG
        }
    }

    // MARK: - Live Photo Metadata Helpers

    public static func extractAssetIdentifier(fromPhotoData data: Data?) -> String? {
        guard let data,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let makerApple = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any],
              let id = makerApple["17"] as? String,
              !id.isEmpty else {
            return nil
        }
        return id
    }

    public static func extractAssetIdentifier(fromMovieURL url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items {
            if item.identifier == .quickTimeMetadataContentIdentifier ||
               (item.key as? String) == AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue {
                if let str = try? await item.load(.stringValue), !str.isEmpty {
                    return str
                }
            }
        }
        return nil
    }

    private static func hasStillImageTimeIdentifier(in formatDescriptions: [CMFormatDescription]) -> Bool {
        for desc in formatDescriptions {
            if let ids = CMMetadataFormatDescriptionGetIdentifiers(desc) as? [String] {
                if ids.contains(where: { $0.contains("still-image-time") }) {
                    return true
                }
            }
        }
        return false
    }

    private static func makeStillImageTimeFormatDescription() -> CMFormatDescription? {
        let spec: NSDictionary = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var desc: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &desc
        )
        return status == noErr ? desc : nil
    }

    // MARK: - Public Live Photo .mov End-to-End Processing (Preserves Content ID + still-image-time + Audio)

    public func processLivePhotoMovie(
        sourceURL: URL,
        targetAssetIdentifier: String,
        config: ScreenCleanProcessingConfig = ScreenCleanProcessingConfig(),
        customLibrary: MTLLibrary? = nil
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ScreenCleanEngineError.missingVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = try await videoTrack.load(.nominalFrameRate)
        let estimatedBitrate = try await videoTrack.load(.estimatedDataRate)
        let durationCM = try await asset.load(.duration)
        let existingFileMeta = (try? await asset.load(.metadata)) ?? []
        let videoFormatDescs = (try? await videoTrack.load(.formatDescriptions)) ?? []

        let width = max(2, Int(abs(naturalSize.width)) & ~1)
        let height = max(2, Int(abs(naturalSize.height)) & ~1)

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let audioTrack = audioTracks.first
        let audioFormatHint = try? await audioTrack?.load(.formatDescriptions).first

        let metadataTracks = (try? await asset.loadTracks(withMediaType: .metadata)) ?? []
        var passthroughMetaSpecs: [(track: AVAssetTrack, formatHint: CMFormatDescription?)] = []
        var foundStillImageTimeTrack = false
        for mTrack in metadataTracks {
            let descs = (try? await mTrack.load(.formatDescriptions)) ?? []
            if Self.hasStillImageTimeIdentifier(in: descs) {
                foundStillImageTimeTrack = true
            }
            passthroughMetaSpecs.append((mTrack, descs.first))
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("screenclean_livephoto_\(UUID().uuidString).mov")
        try? FileManager.default.removeItem(at: outputURL)

        let colorProps = Self.extractColorProperties(from: videoFormatDescs.first)
        let (dev, queue) = try ensureInitialized(customLibrary: customLibrary)

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw ScreenCleanEngineError.readerWriterSetupFailed(error.localizedDescription)
        }

        // Preserve existing file metadata and enforce matching com.apple.quicktime.content.identifier
        var writerMetadata: [AVMetadataItem] = existingFileMeta.filter { item in
            let isContentID = item.identifier == .quickTimeMetadataContentIdentifier ||
                (item.key as? String) == AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue
            return !isContentID
        }
        let contentIDItem = AVMutableMetadataItem()
        contentIDItem.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue as NSString
        contentIDItem.keySpace = .quickTimeMetadata
        contentIDItem.value = targetAssetIdentifier as NSString
        contentIDItem.dataType = "com.apple.metadata.datatype.UTF-8"
        writerMetadata.append(contentIDItem)
        writer.metadata = writerMetadata

        // Video reader output (32BGRA Metal-compatible)
        let readerVideoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerVideoSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw ScreenCleanEngineError.readerWriterSetupFailed("Không thêm được video reader output")
        }
        reader.add(videoOutput)

        // Video writer input (HEVC high-bitrate preserving orientation & color primaries)
        let targetFPS = nominalFPS > 0 ? max(15, Int(round(Double(nominalFPS)))) : 30
        let minBitrate = (width * height >= 1_000_000) ? 10_000_000 : 2_500_000
        let targetBitrate = max(Int(estimatedBitrate * 1.15), minBitrate)
        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoExpectedSourceFrameRateKey: targetFPS,
            AVVideoMaxKeyFrameIntervalKey: targetFPS
        ]
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compressionProps
        ]
        if !colorProps.isEmpty {
            videoSettings[AVVideoColorPropertiesKey] = colorProps
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = preferredTransform
        guard writer.canAdd(videoInput) else {
            throw ScreenCleanEngineError.readerWriterSetupFailed("Không thêm được video writer input")
        }
        writer.add(videoInput)

        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttrs
        )

        // Audio passthrough
        var audioPair: (AVAssetReaderTrackOutput, AVAssetWriterInput)? = nil
        if let aTrack = audioTrack {
            let aOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: nil)
            aOut.alwaysCopiesSampleData = false
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormatHint)
            aIn.expectsMediaDataInRealTime = false
            if reader.canAdd(aOut) && writer.canAdd(aIn) {
                reader.add(aOut)
                writer.add(aIn)
                audioPair = (aOut, aIn)
            }
        }

        // Timed metadata tracks passthrough (keeps original com.apple.quicktime.still-image-time bit-for-bit)
        var metaPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        var copiedStillImageTimeTrack = false
        for spec in passthroughMetaSpecs {
            let mOut = AVAssetReaderTrackOutput(track: spec.track, outputSettings: nil)
            mOut.alwaysCopiesSampleData = false
            let mIn = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: spec.formatHint)
            mIn.expectsMediaDataInRealTime = false
            if reader.canAdd(mOut) && writer.canAdd(mIn) {
                reader.add(mOut)
                writer.add(mIn)
                metaPairs.append((mOut, mIn))
                if let hint = spec.formatHint, Self.hasStillImageTimeIdentifier(in: [hint]) {
                    copiedStillImageTimeTrack = true
                }
            }
        }

        // Fallback synthesized still-image-time track if source .mov lacked one
        var syntheticStillAdaptor: AVAssetWriterInputMetadataAdaptor? = nil
        var syntheticStillInput: AVAssetWriterInput? = nil
        if (!foundStillImageTimeTrack || !copiedStillImageTimeTrack),
           let desc = Self.makeStillImageTimeFormatDescription() {
            let sIn = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
            sIn.expectsMediaDataInRealTime = false
            if writer.canAdd(sIn) {
                writer.add(sIn)
                syntheticStillInput = sIn
                syntheticStillAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: sIn)
            }
        }

        guard reader.startReading() else {
            throw ScreenCleanEngineError.exportFailed(reader.error?.localizedDescription ?? "Không đọc được video Live Photo")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw ScreenCleanEngineError.exportFailed(writer.error?.localizedDescription ?? "Không bắt đầu được writer Live Photo")
        }
        writer.startSession(atSourceTime: .zero)

        // Write synthesized still-image-time marker once if fallback was needed
        if let sAdaptor = syntheticStillAdaptor, let sIn = syntheticStillInput {
            let midSec = max(0.0, (durationCM.seconds.isFinite ? durationCM.seconds : 1.0) * 0.5)
            let markerTime = CMTime(seconds: midSec, preferredTimescale: 600)
            let item = AVMutableMetadataItem()
            item.key = "com.apple.quicktime.still-image-time" as NSString
            item.keySpace = .quickTimeMetadata
            item.value = Int8(0) as NSNumber
            item.dataType = kCMMetadataBaseDataType_SInt8 as String
            let group = AVTimedMetadataGroup(
                items: [item],
                timeRange: CMTimeRange(start: markerTime, duration: CMTime(value: 1, timescale: 600))
            )
            _ = sAdaptor.append(group)
            sIn.markAsFinished()
        }

        let workBuffers = WorkingBuffers(
            device: dev,
            width: width,
            height: height,
            enableTemporal: !config.lightweightFallback
        )
        guard let buffers = workBuffers else {
            reader.cancelReading()
            writer.cancelWriting()
            throw ScreenCleanEngineError.metalUnavailable
        }

        final class PumpStateBox: @unchecked Sendable {
            let reader: AVAssetReader
            let writer: AVAssetWriter
            let videoOutput: AVAssetReaderTrackOutput
            let videoInput: AVAssetWriterInput
            let pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor
            let audioPair: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
            let metaPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)]
            let buffers: WorkingBuffers
            let commandQueue: MTLCommandQueue

            let lock = NSLock()
            var firstError: Error? = nil
            var videoDone = false
            var frameIdx: UInt32 = 0
            var audioDone = false
            var metaDone: [Bool]

            init(
                reader: AVAssetReader,
                writer: AVAssetWriter,
                videoOutput: AVAssetReaderTrackOutput,
                videoInput: AVAssetWriterInput,
                pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor,
                audioPair: (AVAssetReaderTrackOutput, AVAssetWriterInput)?,
                metaPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)],
                buffers: WorkingBuffers,
                commandQueue: MTLCommandQueue
            ) {
                self.reader = reader
                self.writer = writer
                self.videoOutput = videoOutput
                self.videoInput = videoInput
                self.pixelAdaptor = pixelAdaptor
                self.audioPair = audioPair
                self.metaPairs = metaPairs
                self.buffers = buffers
                self.commandQueue = commandQueue
                self.metaDone = Array(repeating: false, count: metaPairs.count)
            }

            func recordError(_ err: Error) {
                lock.lock()
                if firstError == nil { firstError = err }
                lock.unlock()
            }

            func capturedError() -> Error? {
                lock.lock()
                defer { lock.unlock() }
                return firstError
            }
        }

        let pumpState = PumpStateBox(
            reader: reader,
            writer: writer,
            videoOutput: videoOutput,
            videoInput: videoInput,
            pixelAdaptor: pixelAdaptor,
            audioPair: audioPair,
            metaPairs: metaPairs,
            buffers: buffers,
            commandQueue: queue
        )

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()

            // Video GPU processing loop on serial GPU queue
            group.enter()
            pumpState.videoInput.requestMediaDataWhenReady(on: self.gpuSerialQueue) { [weak self] in
                guard let self, !pumpState.videoDone else { return }
                while pumpState.videoInput.isReadyForMoreMediaData {
                    var finishedLoop = false
                    autoreleasepool {
                        guard let sample = pumpState.videoOutput.copyNextSampleBuffer() else {
                            pumpState.videoDone = true
                            pumpState.videoInput.markAsFinished()
                            finishedLoop = true
                            group.leave()
                            return
                        }
                        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                        guard let srcPB = CMSampleBufferGetImageBuffer(sample),
                              let pool = pumpState.pixelAdaptor.pixelBufferPool else {
                            return
                        }
                        var dstPBOut: CVPixelBuffer? = nil
                        let pbStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstPBOut)
                        guard pbStatus == kCVReturnSuccess, let dstPB = dstPBOut else {
                            pumpState.recordError(ScreenCleanEngineError.exportFailed("Không cấp phát được CVPixelBuffer đầu ra"))
                            pumpState.videoDone = true
                            pumpState.videoInput.markAsFinished()
                            finishedLoop = true
                            group.leave()
                            return
                        }

                        guard let cache = self.textureCache,
                              let srcCVTex = self.makeBGRA8Texture(from: srcPB, cache: cache),
                              let dstCVTex = self.makeBGRA8Texture(from: dstPB, cache: cache),
                              let srcTex = CVMetalTextureGetTexture(srcCVTex),
                              let dstTex = CVMetalTextureGetTexture(dstCVTex),
                              let cmd = pumpState.commandQueue.makeCommandBuffer() else {
                            pumpState.recordError(ScreenCleanEngineError.metalUnavailable)
                            pumpState.videoDone = true
                            pumpState.videoInput.markAsFinished()
                            finishedLoop = true
                            group.leave()
                            return
                        }

                        self.encodeFullPipeline(
                            commandBuffer: cmd,
                            srcTex: srcTex,
                            dstTex: dstTex,
                            buffers: pumpState.buffers,
                            config: config,
                            isStill: false,
                            frameIndex: pumpState.frameIdx
                        )
                        cmd.commit()
                        cmd.waitUntilCompleted()
                        pumpState.frameIdx &+= 1

                        if let cmdErr = cmd.error {
                            pumpState.recordError(ScreenCleanEngineError.exportFailed(cmdErr.localizedDescription))
                            pumpState.videoDone = true
                            pumpState.videoInput.markAsFinished()
                            finishedLoop = true
                            group.leave()
                            return
                        }

                        if !pumpState.pixelAdaptor.append(dstPB, withPresentationTime: pts) {
                            pumpState.recordError(pumpState.writer.error ?? ScreenCleanEngineError.exportFailed("Ghi frame Live Photo thất bại"))
                            pumpState.videoDone = true
                            pumpState.videoInput.markAsFinished()
                            finishedLoop = true
                            group.leave()
                            return
                        }
                        _ = srcCVTex
                        _ = dstCVTex
                    }
                    if finishedLoop { break }
                }
            }

            // Audio passthrough pump
            if pumpState.audioPair != nil {
                group.enter()
                let aQueue = DispatchQueue(label: "com.aismartframing.screenclean.audio", qos: .userInitiated)
                pumpState.audioPair?.1.requestMediaDataWhenReady(on: aQueue) {
                    guard !pumpState.audioDone, let (aOut, aIn) = pumpState.audioPair else { return }
                    while aIn.isReadyForMoreMediaData {
                        if let sample = aOut.copyNextSampleBuffer() {
                            if !aIn.append(sample) {
                                pumpState.audioDone = true
                                aIn.markAsFinished()
                                group.leave()
                                break
                            }
                        } else {
                            pumpState.audioDone = true
                            aIn.markAsFinished()
                            group.leave()
                            break
                        }
                    }
                }
            }

            // Metadata tracks passthrough pumps
            for idx in 0..<pumpState.metaPairs.count {
                group.enter()
                let mQueue = DispatchQueue(label: "com.aismartframing.screenclean.meta.\(idx)", qos: .userInitiated)
                pumpState.metaPairs[idx].1.requestMediaDataWhenReady(on: mQueue) {
                    guard !pumpState.metaDone[idx] else { return }
                    let (mOut, mIn) = pumpState.metaPairs[idx]
                    while mIn.isReadyForMoreMediaData {
                        if let sample = mOut.copyNextSampleBuffer() {
                            if !mIn.append(sample) {
                                pumpState.metaDone[idx] = true
                                mIn.markAsFinished()
                                group.leave()
                                break
                            }
                        } else {
                            pumpState.metaDone[idx] = true
                            mIn.markAsFinished()
                            group.leave()
                            break
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                if let cache = self.textureCache {
                    CVMetalTextureCacheFlush(cache, 0)
                }
                if let captured = pumpState.capturedError() {
                    pumpState.reader.cancelReading()
                    pumpState.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: outputURL)
                    continuation.resume(throwing: captured)
                    return
                }
                pumpState.writer.finishWriting {
                    if pumpState.writer.status == .completed {
                        continuation.resume(returning: ())
                    } else {
                        try? FileManager.default.removeItem(at: outputURL)
                        continuation.resume(
                            throwing: pumpState.writer.error ?? ScreenCleanEngineError.exportFailed("Trạng thái writer: \(pumpState.writer.status.rawValue)")
                        )
                    }
                }
            }
        }

        return outputURL
    }

    private func makeBGRA8Texture(from pixelBuffer: CVPixelBuffer, cache: CVMetalTextureCache) -> CVMetalTexture? {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        var cvTex: CVMetalTexture? = nil
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            w,
            h,
            0,
            &cvTex
        )
        return status == kCVReturnSuccess ? cvTex : nil
    }

    private static func extractColorProperties(from formatDescription: CMFormatDescription?) -> [String: Any] {
        guard let desc = formatDescription,
              let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] else {
            return [:]
        }
        var props: [String: Any] = [:]
        if let primaries = extensions[kCVImageBufferColorPrimariesKey as String] as? String {
            props[AVVideoColorPrimariesKey] = primaries
        }
        if let transfer = extensions[kCVImageBufferTransferFunctionKey as String] as? String {
            props[AVVideoTransferFunctionKey] = transfer
        }
        if let matrix = extensions[kCVImageBufferYCbCrMatrixKey as String] as? String {
            props[AVVideoYCbCrMatrixKey] = matrix
        }
        return (props.count == 3) ? props : [:]
    }
}
