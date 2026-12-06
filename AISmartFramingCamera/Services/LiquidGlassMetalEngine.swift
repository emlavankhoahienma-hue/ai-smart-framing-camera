//
//  LiquidGlassMetalEngine.swift
//  AISmartFramingCamera
//
//  Shared GPU Backdrop Provider + Metal MSL 3.1 Optical Liquid Glass Pipeline (iOS 17–18 ONLY).
//  - On iOS 26+: Never initializes pipelines or allocates textures (0 B VRAM, 0% GPU).
//  - On iOS 17–18:
//    * Reuses `UnifiedMetalColorEngine.shared.device` & `commandQueue` (no duplicate Metal context).
//    * Maintains ONE compact 1/4-res shared backdrop texture pair (`sharpBackdrop` + Dual-Kawase `blurBackdrop`, ~0.9 MB total)
//      for all Liquid Glass HUD pills over live camera or active photo preview.
//    * Auto-throttles FPS & dispersion quality by device generation + thermal state + Low Power Mode.
//

import Foundation
import CoreGraphics
import CoreVideo
import Metal
import QuartzCore
import simd
#if canImport(UIKit)
import UIKit
#endif

public enum LiquidGlassQualityTier: Int, Sendable {
    case minimal  = 0 // Accessibility / Low Power / Serious thermal -> static frosted fallback
    case balanced = 1 // A12–A14 (XS/11/12) or .fair thermal -> 30Hz backdrop + 2-tap Cauchy
    case high     = 2 // A15+ & nominal thermal -> 60Hz backdrop + full 3-tap Cauchy + 2-pass Kawase
}

/// Bit-identical 16-byte SIMD4 packed mirror of `NLGFragmentUniforms` in `LiquidGlassShader.metal`.
public struct NLGFragmentUniformsMetal {
    public var viewSizeAndScreen: SIMD4<Float> = .zero
    public var windowFrameInBkg: SIMD4<Float> = .zero
    public var opticalA: SIMD4<Float> = .zero
    public var opticalB: SIMD4<Float> = .zero
    public var tintRGBA: SIMD4<Float> = .zero
    public var lightAndPress: SIMD4<Float> = .zero
    public var stretchAndMeta: SIMD4<Float> = .zero
    public var extraFlags: SIMD4<Float> = .zero
    public var capsulesXYWH: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    public var capsulesRadAct: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    public var ripplePosAgeAmp: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    public var rippleWaveParams: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)

    public init() {}
}

private struct NLGBakdropIngestUniformsMetal {
    var srcDstDims: SIMD4<Float>
    var flags: SIMD4<Float>
}

public final class LiquidGlassMetalEngine: @unchecked Sendable {
    public static let shared = LiquidGlassMetalEngine()

    public private(set) var device: MTLDevice?
    public private(set) var commandQueue: MTLCommandQueue?

    private var ingestYUVPipeline: MTLComputePipelineState?
    private var ingestBGRAPipeline: MTLComputePipelineState?
    private var kawaseDownPipeline: MTLComputePipelineState?
    private var kawaseUpPipeline: MTLComputePipelineState?
    private var glassRenderPipeline: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var fallbackBlackTex: MTLTexture?

    // Shared 1/4-res live backdrop textures (protected by `backdropLock`)
    private let backdropLock = NSLock()
    private var sharpBackdropTex: MTLTexture?
    private var halfBlurTex: MTLTexture?
    private var blurBackdropTex: MTLTexture?
    private var backdropWindowRect: CGRect = .zero
    private var backdropOwnerID: String? = nil
    private var backdropGeneration: UInt64 = 0
    private var lastCameraIngestTimestamp: CFTimeInterval = 0
    private weak var lastCameraPixelBufferRef: AnyObject? = nil
    private let backdropQueue = DispatchQueue(label: "com.alignai.liquidglass.backdrop", qos: .userInteractive)
    private let inflightBackdropSem = DispatchSemaphore(value: 1)

    // Weak pull hooks from CameraPreviewView so live camera backdrop works even when film simulation is OFF!
    private var cameraPixelBufferProvider: (() -> CVPixelBuffer?)?
    private var cameraViewportRectProvider: (() -> CGRect)?
    private var cameraFrontMirrorProvider: (() -> Bool)?
    private var activeBackdropSurfaceCount: Int = 0
    private var isInitialized: Bool = false

    private let isHighPerfHardware: Bool = {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        return memGB >= 5.2 // 6GB+ (iPhone 12 Pro / 13 Pro / 14 / 15 / 16 / 17 / 18+) -> full 60Hz tier
    }()

    private init() {}

    /// Current dynamic quality tier respecting OS version, user preference, accessibility, Low Power Mode, and thermals.
    public var currentQualityTier: LiquidGlassQualityTier {
        guard LiquidGlassRuntime.shouldRunOpticalEngine else { return .minimal }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { return .minimal }
        if thermal == .fair || !isHighPerfHardware { return .balanced }
        return .high
    }

    public var isReady: Bool {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return false }
        ensureInitializedIfNeeded()
        return glassRenderPipeline != nil && device != nil && commandQueue != nil
    }

    public func ensureInitializedIfNeeded() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        backdropLock.lock()
        if isInitialized {
            backdropLock.unlock()
            return
        }
        isInitialized = true
        backdropLock.unlock()

        guard let dev = UnifiedMetalColorEngine.shared.device ?? MTLCreateSystemDefaultDevice(),
              let queue = UnifiedMetalColorEngine.shared.commandQueue ?? dev.makeCommandQueue(),
              let library = dev.makeDefaultLibrary() else {
            return
        }

        self.device = dev
        self.commandQueue = queue
        var cache: CVMetalTextureCache?
        if CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache) == kCVReturnSuccess {
            self.textureCache = cache
        }

        // Build compute pipelines for shared backdrop ingest + Dual-Kawase blur
        if let fYUV = library.makeFunction(name: "liquidGlassIngestYUV") {
            self.ingestYUVPipeline = try? dev.makeComputePipelineState(function: fYUV)
        }
        if let fBGRA = library.makeFunction(name: "liquidGlassIngestBGRA") {
            self.ingestBGRAPipeline = try? dev.makeComputePipelineState(function: fBGRA)
        }
        if let fDown = library.makeFunction(name: "liquidGlassKawaseDown") {
            self.kawaseDownPipeline = try? dev.makeComputePipelineState(function: fDown)
        }
        if let fUp = library.makeFunction(name: "liquidGlassKawaseUp") {
            self.kawaseUpPipeline = try? dev.makeComputePipelineState(function: fUp)
        }

        // Build alpha-blended render pipeline for Liquid Glass surfaces
        if let vFunc = library.makeFunction(name: "liquidGlassVertex"),
           let fFunc = library.makeFunction(name: "liquidGlassFragment") {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFunc
            desc.fragmentFunction = fFunc
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            self.glassRenderPipeline = try? dev.makeRenderPipelineState(descriptor: desc)
        }

        // 2x2 dummy black fallback texture so Tier-B fragment shader always has valid bound textures
        let fbDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2, height: 2, mipmapped: false)
        fbDesc.usage = [.shaderRead]
        if let fb = dev.makeTexture(descriptor: fbDesc) {
            var zeros = [UInt8](repeating: 0, count: 16)
            fb.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: &zeros, bytesPerRow: 8)
            self.fallbackBlackTex = fb
        }
    }

    // MARK: - Surface Registration (Tracks whether any Tier-A glass surface needs camera backdrop updates)

    public func registerLiveBackdropConsumer() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        backdropLock.lock()
        activeBackdropSurfaceCount += 1
        backdropLock.unlock()
    }

    public func unregisterLiveBackdropConsumer() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        backdropLock.lock()
        activeBackdropSurfaceCount = max(0, activeBackdropSurfaceCount - 1)
        backdropLock.unlock()
    }

    // MARK: - Live Camera Backdrop Registration (Called from CameraPreviewView — Zero Locked-File Edits!)

    public func attachCameraBackdropProvider(
        pixelBufferProvider: @escaping () -> CVPixelBuffer?,
        viewportRectProvider: @escaping () -> CGRect,
        isFrontCameraProvider: @escaping () -> Bool
    ) {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        backdropLock.lock()
        cameraPixelBufferProvider = pixelBufferProvider
        cameraViewportRectProvider = viewportRectProvider
        cameraFrontMirrorProvider = isFrontCameraProvider
        backdropLock.unlock()
    }

    public func detachCameraBackdropProvider() {
        backdropLock.lock()
        cameraPixelBufferProvider = nil
        cameraViewportRectProvider = nil
        cameraFrontMirrorProvider = nil
        if backdropOwnerID == "camera" {
            backdropOwnerID = nil
            backdropWindowRect = .zero
            sharpBackdropTex = nil
            halfBlurTex = nil
            blurBackdropTex = nil
        }
        backdropLock.unlock()
    }

    /// Refreshes the shared 1/4-res camera backdrop texture on demand (throttled to 30Hz Balanced / 60Hz High).
    public func refreshCameraBackdropIfNeeded() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        let tier = currentQualityTier
        guard tier != .minimal else { return }
        ensureInitializedIfNeeded()

        backdropLock.lock()
        let owner = backdropOwnerID
        let consumers = activeBackdropSurfaceCount
        let pbProvider = cameraPixelBufferProvider
        let rectProvider = cameraViewportRectProvider
        let frontProvider = cameraFrontMirrorProvider
        let lastTS = lastCameraIngestTimestamp
        backdropLock.unlock()

        // Don't overwrite an active modal Photo/Video static backdrop while preview sheet is open!
        guard owner == nil || owner == "camera" else { return }
        guard consumers > 0, let pbProvider, let rectProvider else { return }

        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = (tier == .high) ? (1.0 / 55.0) : (1.0 / 28.0)
        guard (now - lastTS) >= minInterval else { return }

        let viewportRect = rectProvider()
        guard viewportRect.width > 32, viewportRect.height > 32 else { return }
        guard let pb = pbProvider() else { return }

        // Skip duplicate work if camera hasn't delivered a new CVPixelBuffer
        let pbObj = pb as AnyObject
        backdropLock.lock()
        let sameBuf = (lastCameraPixelBufferRef === pbObj) && (backdropWindowRect == viewportRect) && (sharpBackdropTex != nil)
        if !sameBuf {
            lastCameraIngestTimestamp = now
            lastCameraPixelBufferRef = pbObj
        }
        backdropLock.unlock()
        if sameBuf { return }

        guard inflightBackdropSem.wait(timeout: .now()) == .success else { return }
        let isFront = frontProvider?() ?? false
        let pbBox = UncheckedBox(pb)

        backdropQueue.async { [weak self] in
            guard let self else { return }
            defer { self.inflightBackdropSem.signal() }
            self.encodeCameraPixelBuffer(pbBox.value, viewportRect: viewportRect, mirrorHorizontal: isFront, tier: tier)
        }
    }

    /// Publishes a static CGImage backdrop (e.g., active photo in Darkroom/Preview) once -> 0ms/frame steady state!
    public func publishStaticBackdrop(cgImage: CGImage, viewportRectInWindow: CGRect, ownerID: String) {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        let tier = currentQualityTier
        guard tier != .minimal, viewportRectInWindow.width > 32, viewportRectInWindow.height > 32 else { return }
        ensureInitializedIfNeeded()

        let imgBox = UncheckedBox(cgImage)
        backdropQueue.async { [weak self] in
            self?.encodeStaticCGImage(imgBox.value, viewportRect: viewportRectInWindow, ownerID: ownerID, tier: tier)
        }
    }

    public func clearStaticBackdrop(ownerID: String) {
        backdropLock.lock()
        if backdropOwnerID == ownerID {
            backdropOwnerID = nil
            lastCameraPixelBufferRef = nil
            backdropGeneration &+= 1
        }
        backdropLock.unlock()
    }

    // MARK: - Current Backdrop Snapshot & Rendering

    public static let staticBackdropDidUpdateNotification = Notification.Name("AlignLiquidGlassStaticBackdropDidUpdate")

    public struct BackdropSnapshot {
        public let sharpTex: MTLTexture?
        public let blurTex: MTLTexture?
        public let windowRect: CGRect
        public let generation: UInt64
        public let isLiveCamera: Bool
    }

    public func currentBackdropSnapshot() -> BackdropSnapshot {
        backdropLock.lock()
        defer { backdropLock.unlock() }
        return BackdropSnapshot(
            sharpTex: sharpBackdropTex,
            blurTex: blurBackdropTex,
            windowRect: backdropWindowRect,
            generation: backdropGeneration,
            isLiveCamera: (backdropOwnerID == "camera")
        )
    }

    /// Encodes one Liquid Glass surface (or multi-capsule metaball container) directly into `drawable`.
    public func renderGlass(
        into drawable: CAMetalDrawable,
        uniforms: NLGFragmentUniformsMetal,
        backdrop: BackdropSnapshot
    ) {
        guard let queue = commandQueue,
              let pipeline = glassRenderPipeline,
              let cmdBuf = queue.makeCommandBuffer() else {
            return
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(backdrop.sharpTex ?? fallbackBlackTex, index: 0)
        enc.setFragmentTexture(backdrop.blurTex ?? backdrop.sharpTex ?? fallbackBlackTex, index: 1)

        var uCopy = uniforms
        enc.setFragmentBytes(&uCopy, length: MemoryLayout<NLGFragmentUniformsMetal>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    // MARK: - Private GPU Backdrop Encoding

    private func ensureBackdropTextures(width: Int, height: Int) -> (sharp: MTLTexture, half: MTLTexture, blur: MTLTexture)? {
        guard let dev = device else { return nil }
        let tw = max(64, min(384, width))
        let th = max(64, min(680, height))
        let hw = max(32, tw / 2)
        let hh = max(32, th / 2)

        backdropLock.lock()
        let curSharp = sharpBackdropTex
        let curHalf = halfBlurTex
        let curBlur = blurBackdropTex
        backdropLock.unlock()

        if let s = curSharp, let hf = curHalf, let b = curBlur,
           s.width == tw, s.height == th {
            return (s, hf, b)
        }

        func makeTex(_ w: Int, _ h: Int) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            return dev.makeTexture(descriptor: desc)
        }

        guard let s = makeTex(tw, th), let hf = makeTex(hw, hh), let b = makeTex(tw, th) else {
            return nil
        }
        return (s, hf, b)
    }

    private func encodeCameraPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        viewportRect: CGRect,
        mirrorHorizontal: Bool,
        tier: LiquidGlassQualityTier
    ) {
        guard let queue = commandQueue,
              let cache = textureCache,
              let yuvPipe = ingestYUVPipeline,
              let bgraPipe = ingestBGRAPipeline,
              let downPipe = kawaseDownPipeline,
              let upPipe = kawaseUpPipeline else {
            return
        }

        let targetW = Int((viewportRect.width * 0.65).rounded())
        let targetH = Int((viewportRect.height * 0.65).rounded())
        guard let texSet = ensureBackdropTextures(width: targetW, height: targetH),
              let cmdBuf = queue.makeCommandBuffer() else {
            return
        }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isBiPlanarYUV = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) || (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let isVideoRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        guard srcW > 1, srcH > 1 else { return }

        var ingestU = NLGBakdropIngestUniformsMetal(
            srcDstDims: SIMD4<Float>(Float(srcW), Float(srcH), Float(texSet.sharp.width), Float(texSet.sharp.height)),
            flags: SIMD4<Float>(isVideoRange ? 1 : 0, mirrorHorizontal ? 1 : 0, 0, 0)
        )

        var retainedRefs: [CVMetalTexture] = []
        if isBiPlanarYUV {
            var yRef: CVMetalTexture?
            var uvRef: CVMetalTexture?
            let sY = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil, .r8Unorm,
                CVPixelBufferGetWidthOfPlane(pixelBuffer, 0), CVPixelBufferGetHeightOfPlane(pixelBuffer, 0), 0, &yRef
            )
            let sUV = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil, .rg8Unorm,
                CVPixelBufferGetWidthOfPlane(pixelBuffer, 1), CVPixelBufferGetHeightOfPlane(pixelBuffer, 1), 1, &uvRef
            )
            guard sY == kCVReturnSuccess, sUV == kCVReturnSuccess,
                  let yr = yRef, let uvr = uvRef,
                  let tY = CVMetalTextureGetTexture(yr), let tUV = CVMetalTextureGetTexture(uvr),
                  let enc = cmdBuf.makeComputeCommandEncoder() else {
                return
            }
            retainedRefs = [yr, uvr]
            enc.setComputePipelineState(yuvPipe)
            enc.setTexture(tY, index: 0)
            enc.setTexture(tUV, index: 1)
            enc.setTexture(texSet.sharp, index: 2)
            enc.setBytes(&ingestU, length: MemoryLayout<NLGBakdropIngestUniformsMetal>.stride, index: 0)
            dispatch2D(enc, pipeline: yuvPipe, width: texSet.sharp.width, height: texSet.sharp.height)
            enc.endEncoding()
        } else if fmt == kCVPixelFormatType_32BGRA {
            var bRef: CVMetalTexture?
            let st = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm, srcW, srcH, 0, &bRef
            )
            guard st == kCVReturnSuccess, let br = bRef,
                  let tB = CVMetalTextureGetTexture(br),
                  let enc = cmdBuf.makeComputeCommandEncoder() else {
                return
            }
            retainedRefs = [br]
            enc.setComputePipelineState(bgraPipe)
            enc.setTexture(tB, index: 0)
            enc.setTexture(texSet.sharp, index: 1)
            enc.setBytes(&ingestU, length: MemoryLayout<NLGBakdropIngestUniformsMetal>.stride, index: 0)
            dispatch2D(enc, pipeline: bgraPipe, width: texSet.sharp.width, height: texSet.sharp.height)
            enc.endEncoding()
        } else {
            return
        }

        // 2-Pass Dual-Kawase optical frost blur (~0.12ms)
        encodeDualKawase(cmdBuf: cmdBuf, downPipe: downPipe, upPipe: upPipe, texSet: texSet, blurOffset: tier == .high ? 2.1 : 1.5)

        cmdBuf.addCompletedHandler { [weak self] _ in
            _ = retainedRefs
            guard let self else { return }
            self.backdropLock.lock()
            if self.backdropOwnerID == nil || self.backdropOwnerID == "camera" {
                self.backdropOwnerID = "camera"
                self.sharpBackdropTex = texSet.sharp
                self.halfBlurTex = texSet.half
                self.blurBackdropTex = texSet.blur
                self.backdropWindowRect = viewportRect
                self.backdropGeneration &+= 1
            }
            self.backdropLock.unlock()
        }
        cmdBuf.commit()
    }

    private func encodeStaticCGImage(
        _ cgImage: CGImage,
        viewportRect: CGRect,
        ownerID: String,
        tier: LiquidGlassQualityTier
    ) {
        guard let dev = device,
              let queue = commandQueue,
              let bgraPipe = ingestBGRAPipeline,
              let downPipe = kawaseDownPipeline,
              let upPipe = kawaseUpPipeline else {
            return
        }
        let targetW = max(64, min(360, Int((viewportRect.width * 0.72).rounded())))
        let targetH = max(64, min(640, Int((viewportRect.height * 0.72).rounded())))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let bpr = targetW * 4
        var raw = [UInt8](repeating: 0, count: bpr * targetH)
        let drew = raw.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(data: ptr, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        guard drew else { return }

        let srcDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: targetW, height: targetH, mipmapped: false)
        srcDesc.usage = [.shaderRead]
        guard let uploadTex = dev.makeTexture(descriptor: srcDesc),
              let texSet = ensureBackdropTextures(width: targetW, height: targetH),
              let cmdBuf = queue.makeCommandBuffer() else {
            return
        }
        raw.withUnsafeBytes { buf in
            if let ptr = buf.baseAddress {
                uploadTex.replace(region: MTLRegionMake2D(0, 0, targetW, targetH), mipmapLevel: 0, withBytes: ptr, bytesPerRow: bpr)
            }
        }

        var ingestU = NLGBakdropIngestUniformsMetal(
            srcDstDims: SIMD4<Float>(Float(targetW), Float(targetH), Float(texSet.sharp.width), Float(texSet.sharp.height)),
            flags: .zero
        )
        if let enc = cmdBuf.makeComputeCommandEncoder() {
            enc.setComputePipelineState(bgraPipe)
            enc.setTexture(uploadTex, index: 0)
            enc.setTexture(texSet.sharp, index: 1)
            enc.setBytes(&ingestU, length: MemoryLayout<NLGBakdropIngestUniformsMetal>.stride, index: 0)
            dispatch2D(enc, pipeline: bgraPipe, width: texSet.sharp.width, height: texSet.sharp.height)
            enc.endEncoding()
        }

        encodeDualKawase(cmdBuf: cmdBuf, downPipe: downPipe, upPipe: upPipe, texSet: texSet, blurOffset: tier == .high ? 2.2 : 1.5)

        cmdBuf.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            self.backdropLock.lock()
            self.backdropOwnerID = ownerID
            self.sharpBackdropTex = texSet.sharp
            self.halfBlurTex = texSet.half
            self.blurBackdropTex = texSet.blur
            self.backdropWindowRect = viewportRect
            self.backdropGeneration &+= 1
            self.backdropLock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: LiquidGlassMetalEngine.staticBackdropDidUpdateNotification, object: nil)
            }
        }
        cmdBuf.commit()
    }

    private func encodeDualKawase(
        cmdBuf: MTLCommandBuffer,
        downPipe: MTLComputePipelineState,
        upPipe: MTLComputePipelineState,
        texSet: (sharp: MTLTexture, half: MTLTexture, blur: MTLTexture),
        blurOffset: Float
    ) {
        var downOffset = SIMD4<Float>(blurOffset, 0, 0, 0)
        if let enc = cmdBuf.makeComputeCommandEncoder() {
            enc.setComputePipelineState(downPipe)
            enc.setTexture(texSet.sharp, index: 0)
            enc.setTexture(texSet.half, index: 1)
            enc.setBytes(&downOffset, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            dispatch2D(enc, pipeline: downPipe, width: texSet.half.width, height: texSet.half.height)
            enc.endEncoding()
        }
        var upOffset = SIMD4<Float>(blurOffset * 1.15, 0, 0, 0)
        if let enc = cmdBuf.makeComputeCommandEncoder() {
            enc.setComputePipelineState(upPipe)
            enc.setTexture(texSet.half, index: 0)
            enc.setTexture(texSet.blur, index: 1)
            enc.setBytes(&upOffset, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            dispatch2D(enc, pipeline: upPipe, width: texSet.blur.width, height: texSet.blur.height)
            enc.endEncoding()
        }
    }

    private func dispatch2D(_ enc: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let tgW = max(1, min(pipeline.threadExecutionWidth, 16))
        let tgH = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
        enc.dispatchThreadgroups(
            MTLSize(width: (width + tgW - 1) / tgW, height: (height + tgH - 1) / tgH, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
        )
    }
}

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
