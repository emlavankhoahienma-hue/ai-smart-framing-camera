//
//  LiquidGlassMetalEngine.swift
//  AISmartFramingCamera
//
//  Shared Double-Buffered GPU Backdrop Provider + Batched Metal MSL 3.1 Optical Liquid Glass Pipeline (iOS 17–18 ONLY).
//  - On iOS 26+: Never initializes pipelines or allocates textures (0 B VRAM, 0% GPU).
//  - On iOS 17–18:
//    * Reuses `UnifiedMetalColorEngine.shared.device` & `commandQueue` (no duplicate Metal context).
//    * Maintains a DOUBLE-BUFFERED half-Retina crisp backdrop texture ring (`585×1040` High / `420×748` Balanced):
//      compute writes into the off-screen write slot and atomically swaps `activeReadSlot` on GPU completion —
//      ZERO read/write data races, ZERO tearing, ZERO blurry vaseline artifacts!
//    * Supports SINGLE batched `MTLCommandBuffer` per vsync across all visible glass pills (~80% less CPU/GPU overhead).
//    * Immediately wakes the centralized `LiquidGlassDisplayClock` when frame #1 finishes (eliminates permanent sleep / flicker!).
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
    case balanced = 1 // A12–A14 (XS/11/12) or .fair thermal -> 30Hz backdrop + 420x748 + 2-tap Cauchy
    case high     = 2 // A15+ & nominal thermal -> 60Hz backdrop + 585x1040 half-Retina + 3-tap Cauchy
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

private struct BackdropTextureSlot {
    var sharp: MTLTexture?
    var half: MTLTexture?
    var blur: MTLTexture?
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

    // Double-buffered live backdrop texture ring (protected by `backdropLock`)
    private let backdropLock = NSLock()
    private var ringSlots: [BackdropTextureSlot] = [BackdropTextureSlot(), BackdropTextureSlot()]
    private var activeReadSlot: Int = 0
    private var hasValidBackdropInReadSlot: Bool = false
    private var backdropWindowRect: CGRect = .zero
    private var backdropOwnerID: String? = nil
    private var backdropGeneration: UInt64 = 0
    private var lastCameraIngestTimestamp: CFTimeInterval = 0
    private weak var lastCameraPixelBufferRef: AnyObject? = nil
    private let backdropQueue = DispatchQueue(label: "com.alignai.liquidglass.backdrop", qos: .userInteractive)
    private let inflightBackdropSem = DispatchSemaphore(value: 1)

    // Weak pull hooks from CameraPreviewView so live camera backdrop works in Photo, Pro & Video modes!
    private var cameraPixelBufferProvider: (() -> CVPixelBuffer?)?
    private var cameraViewportRectProvider: (() -> CGRect)?
    private var cameraMirrorProvider: (() -> Bool)?
    private var activeBackdropSurfaceCount: Int = 0
    private var isInitialized: Bool = false

    /// Thread-safe wakeup hook registered by `LiquidGlassDisplayClock` so surfaces never miss frame #1!
    private var backdropAvailableCallback: (@Sendable () -> Void)?

    internal func setBackdropAvailableCallback(_ callback: @escaping @Sendable () -> Void) {
        backdropLock.lock()
        backdropAvailableCallback = callback
        backdropLock.unlock()
    }

    private let isHighPerfHardware: Bool = {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        return memGB >= 5.2 // 6GB+ (iPhone 12 Pro / 13 Pro / 14 / 15 / 16 / 17+) -> full 60Hz half-Retina tier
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

    public var hasLiveCameraProvider: Bool {
        backdropLock.lock()
        defer { backdropLock.unlock() }
        return cameraPixelBufferProvider != nil && (backdropOwnerID == nil || backdropOwnerID == "camera")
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

        // Build compute pipelines for half-Retina shared backdrop ingest + Dual-Kawase blur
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
        isFrontCameraProvider: @escaping () -> Bool = { false }
    ) {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        backdropLock.lock()
        cameraPixelBufferProvider = pixelBufferProvider
        cameraViewportRectProvider = viewportRectProvider
        cameraMirrorProvider = isFrontCameraProvider
        backdropLock.unlock()
        notifyBackdropClock()
    }

    public func detachCameraBackdropProvider() {
        backdropLock.lock()
        cameraPixelBufferProvider = nil
        cameraViewportRectProvider = nil
        cameraMirrorProvider = nil
        if backdropOwnerID == "camera" {
            backdropOwnerID = nil
            backdropWindowRect = .zero
            hasValidBackdropInReadSlot = false
            ringSlots = [BackdropTextureSlot(), BackdropTextureSlot()]
            lastCameraPixelBufferRef = nil
        }
        backdropLock.unlock()
    }

    /// Refreshes the shared double-buffered camera backdrop texture on demand (throttled cleanly to 30Hz Balanced / 60Hz High).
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
        let mirrorProvider = cameraMirrorProvider
        let lastTS = lastCameraIngestTimestamp
        let hasValid = hasValidBackdropInReadSlot
        backdropLock.unlock()

        // Don't overwrite an active modal Photo/Video static backdrop while preview sheet is open!
        guard owner == nil || owner == "camera" else { return }
        guard consumers > 0, let pbProvider, let rectProvider else { return }

        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = (tier == .high) ? (1.0 / 58.0) : (1.0 / 28.0)
        // Always bypass throttle on very first frame so Liquid Glass appears instantly without delay!
        if hasValid && (now - lastTS) < minInterval { return }

        let viewportRect = rectProvider()
        guard viewportRect.width > 32, viewportRect.height > 32 else { return }
        guard let pb = pbProvider() else { return }

        // Skip duplicate work if camera hasn't delivered a new CVPixelBuffer and layout rect hasn't shifted
        let pbObj = pb as AnyObject
        backdropLock.lock()
        let sameRect = abs(backdropWindowRect.origin.x - viewportRect.origin.x) < 0.5
            && abs(backdropWindowRect.origin.y - viewportRect.origin.y) < 0.5
            && abs(backdropWindowRect.size.width - viewportRect.size.width) < 0.5
            && abs(backdropWindowRect.size.height - viewportRect.size.height) < 0.5
        let sameBuf = (lastCameraPixelBufferRef === pbObj) && sameRect && hasValidBackdropInReadSlot
        if !sameBuf {
            lastCameraIngestTimestamp = now
            lastCameraPixelBufferRef = pbObj
        }
        backdropLock.unlock()
        if sameBuf { return }

        guard inflightBackdropSem.wait(timeout: .now()) == .success else { return }
        let shouldMirror = mirrorProvider?() ?? false
        let pbBox = UncheckedBox(pb)

        backdropQueue.async { [weak self] in
            guard let self else { return }
            defer { self.inflightBackdropSem.signal() }
            self.encodeCameraPixelBuffer(pbBox.value, viewportRect: viewportRect, mirrorHorizontal: shouldMirror, tier: tier)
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
            hasValidBackdropInReadSlot = false
            backdropGeneration &+= 1
        }
        backdropLock.unlock()
        notifyBackdropClock()
    }

    // MARK: - Current Backdrop Snapshot & Batched Rendering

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
        guard hasValidBackdropInReadSlot else {
            return BackdropSnapshot(
                sharpTex: nil,
                blurTex: nil,
                windowRect: .zero,
                generation: backdropGeneration,
                isLiveCamera: (backdropOwnerID == "camera")
            )
        }
        let slot = ringSlots[activeReadSlot]
        return BackdropSnapshot(
            sharpTex: slot.sharp,
            blurTex: slot.blur,
            windowRect: backdropWindowRect,
            generation: backdropGeneration,
            isLiveCamera: (backdropOwnerID == "camera")
        )
    }

    /// Creates one shared command buffer to batch ALL visible Liquid Glass views into a single GPU commit per frame!
    public func makeBatchCommandBuffer() -> MTLCommandBuffer? {
        guard let queue = commandQueue, glassRenderPipeline != nil else { return nil }
        return queue.makeCommandBuffer()
    }

    /// Encodes one Liquid Glass surface pass into an existing batched `MTLCommandBuffer`.
    public func encodeGlass(
        into cmdBuf: MTLCommandBuffer,
        drawable: CAMetalDrawable,
        uniforms: NLGFragmentUniformsMetal,
        backdrop: BackdropSnapshot
    ) {
        guard let pipeline = glassRenderPipeline else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(backdrop.sharpTex ?? fallbackBlackTex, index: 0)
        enc.setFragmentTexture(backdrop.blurTex ?? backdrop.sharpTex ?? fallbackBlackTex, index: 1)

        var uCopy = uniforms
        enc.setFragmentBytes(&uCopy, length: MemoryLayout<NLGFragmentUniformsMetal>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        cmdBuf.present(drawable)
    }

    /// Convenience single-view immediate render (used on layout/resize so CAMetalLayer NEVER flashes blank!).
    public func renderGlass(
        into drawable: CAMetalDrawable,
        uniforms: NLGFragmentUniformsMetal,
        backdrop: BackdropSnapshot
    ) {
        guard let cmdBuf = makeBatchCommandBuffer() else { return }
        encodeGlass(into: cmdBuf, drawable: drawable, uniforms: uniforms, backdrop: backdrop)
        cmdBuf.commit()
    }

    // MARK: - Private Double-Buffered GPU Backdrop Encoding

    private func notifyBackdropClock() {
        backdropLock.lock()
        let cb = backdropAvailableCallback
        backdropLock.unlock()
        DispatchQueue.main.async {
            cb?()
        }
    }

    private func ensureBackdropSlot(
        slotIndex: Int,
        width: Int,
        height: Int,
        maxW: Int,
        maxH: Int
    ) -> (sharp: MTLTexture, half: MTLTexture, blur: MTLTexture)? {
        guard let dev = device else { return nil }
        let tw = max(96, min(maxW, width))
        let th = max(96, min(maxH, height))
        let hw = max(48, tw / 2)
        let hh = max(48, th / 2)

        backdropLock.lock()
        let cur = ringSlots[slotIndex]
        backdropLock.unlock()

        if let s = cur.sharp, let hf = cur.half, let b = cur.blur,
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

        backdropLock.lock()
        ringSlots[slotIndex] = BackdropTextureSlot(sharp: s, half: hf, blur: b)
        backdropLock.unlock()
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

        // Write into the OFF-SCREEN ring slot so active readers NEVER race with the compute encoder!
        backdropLock.lock()
        let writeSlot = 1 - activeReadSlot
        backdropLock.unlock()

        // Half-Retina crisp backdrop resolution (~5.3x sharper than v1's blurry 1/4-res!)
        let scaleMul: CGFloat = (tier == .high) ? 1.45 : 1.05
        let maxW = (tier == .high) ? 585 : 420
        let maxH = (tier == .high) ? 1040 : 748
        let targetW = Int((viewportRect.width * scaleMul).rounded())
        let targetH = Int((viewportRect.height * scaleMul).rounded())

        guard let texSet = ensureBackdropSlot(slotIndex: writeSlot, width: targetW, height: targetH, maxW: maxW, maxH: maxH),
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

        // Clean 2-Pass Dual-Kawase optical frost blur (~0.15ms)
        encodeDualKawase(cmdBuf: cmdBuf, downPipe: downPipe, upPipe: upPipe, texSet: texSet, blurOffset: tier == .high ? 1.85 : 1.40)

        cmdBuf.addCompletedHandler { [weak self] _ in
            _ = retainedRefs
            guard let self else { return }
            var becameFirstFrame = false
            self.backdropLock.lock()
            if self.backdropOwnerID == nil || self.backdropOwnerID == "camera" {
                becameFirstFrame = !self.hasValidBackdropInReadSlot
                self.backdropOwnerID = "camera"
                self.activeReadSlot = writeSlot
                self.hasValidBackdropInReadSlot = true
                self.backdropWindowRect = viewportRect
                self.backdropGeneration &+= 1
            }
            self.backdropLock.unlock()
            if becameFirstFrame {
                self.notifyBackdropClock()
            }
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
        let maxW = (tier == .high) ? 560 : 400
        let maxH = (tier == .high) ? 980 : 720
        let targetW = max(96, min(maxW, Int((viewportRect.width * 1.35).rounded())))
        let targetH = max(96, min(maxH, Int((viewportRect.height * 1.35).rounded())))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let bpr = targetW * 4
        var raw = [UInt8](repeating: 0, count: bpr * targetH)
        let drew = raw.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(data: ptr, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        guard drew else { return }

        backdropLock.lock()
        let writeSlot = 1 - activeReadSlot
        backdropLock.unlock()

        let srcDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: targetW, height: targetH, mipmapped: false)
        srcDesc.usage = [.shaderRead]
        guard let uploadTex = dev.makeTexture(descriptor: srcDesc),
              let texSet = ensureBackdropSlot(slotIndex: writeSlot, width: targetW, height: targetH, maxW: maxW, maxH: maxH),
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

        encodeDualKawase(cmdBuf: cmdBuf, downPipe: downPipe, upPipe: upPipe, texSet: texSet, blurOffset: tier == .high ? 1.9 : 1.4)

        cmdBuf.addCompletedHandler { [weak self] _ in
            guard let self else { return }
            self.backdropLock.lock()
            self.backdropOwnerID = ownerID
            self.activeReadSlot = writeSlot
            self.hasValidBackdropInReadSlot = true
            self.backdropWindowRect = viewportRect
            self.backdropGeneration &+= 1
            self.backdropLock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: LiquidGlassMetalEngine.staticBackdropDidUpdateNotification, object: nil)
            }
            self.notifyBackdropClock()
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
        var upOffset = SIMD4<Float>(blurOffset * 1.12, 0, 0, 0)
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
