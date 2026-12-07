//
//  LiquidGlassMetalEngine.swift
//  AISmartFramingCamera
//
//  Shared Double-Buffered GPU Backdrop Provider + Zero-CAMetalLayer Batched Metal Pipeline (v3 Rebuild).
//  - On iOS 26+: Never initializes pipelines or allocates textures (0 B VRAM, 0% GPU).
//  - On iOS 17–18:
//    * Reuses `UnifiedMetalColorEngine.shared.device` & `commandQueue` (no duplicate Metal context).
//    * Epoch-versioned static backdrop ownership (late async `photoPreview` completions can NEVER hijack `"camera"`!).
//    * Token-owned camera backdrop provider (old dismantled `PreviewContainerView` can NEVER wipe a new provider!).
//    * Strict background/foreground Metal lifecycle guard + `CVMetalTextureCacheFlush` + GPU-completion semaphore!
//    * Direct premultiplied rendering into double-buffered `IOSurface`-backed `MTLTexture`s (ZERO `CAMetalLayer`, ZERO `nextDrawable()` timeouts!).
//

import Foundation
import CoreGraphics
import CoreVideo
import Metal
import QuartzCore
import IOSurface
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
    public var renderMetrics: SIMD4<Float> = .zero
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

    var approxBytes: Int {
        var total = 0
        if let s = sharp { total += s.width * s.height * 4 }
        if let h = half  { total += h.width * h.height * 4 }
        if let b = blur  { total += b.width * b.height * 4 }
        return total
    }

    var textureCount: Int {
        (sharp != nil ? 1 : 0) + (half != nil ? 1 : 0) + (blur != nil ? 1 : 0)
    }
}

/// Zero-copy double-buffered IOSurface + MTLTexture pair for one live refractive glass surface (ZERO `CAMetalLayer`!).
public final class LiquidGlassIOSurfacePair: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let totalBytes: Int
    private let surfaces: [IOSurfaceRef]
    private let textures: [MTLTexture]
    private var displayIndex: Int = 0

    public init?(device: MTLDevice, width: Int, height: Int) {
        let w = max(4, width)
        let h = max(4, height)
        let rawBPR = w * 4
        let metalMinAlign = max(16, device.minimumLinearTextureAlignment(for: .bgra8Unorm))
        let alignedMetal = ((rawBPR + metalMinAlign - 1) / metalMinAlign) * metalMinAlign
        let bytesPerRow = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, alignedMetal)
        let allocSize = IOSurfaceAlignProperty(kIOSurfaceAllocSize, bytesPerRow * h)

        let props: [CFString: Any] = [
            kIOSurfaceWidth: w,
            kIOSurfaceHeight: h,
            kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: allocSize
        ]

        let desc = MTLTextureDescriptor()
        desc.textureType = .type2D
        desc.pixelFormat = .bgra8Unorm
        desc.width = w
        desc.height = h
        desc.mipmapLevelCount = 1
        desc.storageMode = .shared
        desc.usage = [.renderTarget, .shaderRead]

        guard let s0 = IOSurfaceCreate(props as CFDictionary),
              let s1 = IOSurfaceCreate(props as CFDictionary),
              let t0 = device.makeTexture(descriptor: desc, iosurface: s0, plane: 0),
              let t1 = device.makeTexture(descriptor: desc, iosurface: s1, plane: 0) else {
            return nil
        }

        self.width = w
        self.height = h
        self.totalBytes = allocSize * 2
        self.surfaces = [s0, s1]
        self.textures = [t0, t1]
        LiquidGlassDiagnostics.shared.trackIOSurfaceDelta(countDelta: 2, bytesDelta: self.totalBytes)
    }

    deinit {
        // Strictly post-GPU-completion (PendingIOSurfaceDraw retains this pair until addCompletedHandler exits).
        // Immediately return physical backing pages to XNU/IOAccelerator -> 0 MB monotonic RAM growth across 35+ re-entries!
        for tex in textures {
            _ = tex.setPurgeableState(.empty)
        }
        for surf in surfaces {
            _ = IOSurfaceSetPurgeable(surf, UInt32(IOSurfacePurgeabilityState.purgeableEmpty.rawValue), nil)
        }
        LiquidGlassDiagnostics.shared.trackIOSurfaceDelta(countDelta: -2, bytesDelta: -totalBytes)
    }

    /// Verifies and restores non-volatile state when popped from `LiquidGlassMetalEngine`'s reuse pool.
    /// Returns `false` if the kernel purged backing pages while idle (caller allocates a fresh pair cleanly).
    public func ensureNonVolatileForReuse() -> Bool {
        let nonVolatileRaw = UInt32(IOSurfacePurgeabilityState([]).rawValue)
        let emptyRaw = UInt32(IOSurfacePurgeabilityState.purgeableEmpty.rawValue)
        for surf in surfaces {
            var oldState: UInt32 = 0
            let kr = IOSurfaceSetPurgeable(surf, nonVolatileRaw, &oldState)
            if kr != KERN_SUCCESS || oldState == emptyRaw {
                return false
            }
        }
        for tex in textures {
            if tex.setPurgeableState(.nonVolatile) == .empty {
                return false
            }
        }
        return true
    }

    /// Returns the off-screen write slot index and its `MTLTexture` (guaranteed untouched by CoreAnimation!).
    public func nextWriteTarget() -> (slotIndex: Int, texture: MTLTexture) {
        let writeIdx = 1 - displayIndex
        return (writeIdx, textures[writeIdx])
    }

    /// Commits the completed write slot as the active display surface for `CALayer.contents`.
    public func promoteToDisplay(slotIndex: Int) -> IOSurfaceRef {
        let clamped = (slotIndex == 0) ? 0 : 1
        displayIndex = clamped
        return surfaces[clamped]
    }

    public var currentDisplaySurface: IOSurfaceRef {
        surfaces[displayIndex]
    }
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
    private var backdropOwnerEpoch: UInt64 = 1
    private var backdropGeneration: UInt64 = 0
    private var lastCameraIngestTimestamp: CFTimeInterval = 0
    private weak var lastCameraPixelBufferRef: AnyObject? = nil
    private var isAppBackgrounded: Bool = false
    private let backdropQueue = DispatchQueue(label: "com.alignai.liquidglass.backdrop", qos: .userInteractive)
    private let inflightBackdropSem = DispatchSemaphore(value: 1)

    // Token-owned camera backdrop provider (old dismantled view can NEVER wipe a newer view's provider!)
    private var cameraProviderToken: UUID? = nil
    private var cameraPixelBufferProvider: (() -> CVPixelBuffer?)?
    private var cameraViewportRectProvider: (() -> CGRect)?
    private var cameraMirrorProvider: (() -> Bool)?
    private var isInitialized: Bool = false

    // Bounded exact-size IOSurface reuse pool: eliminates kernel VM:IOSurface phys_footprint churn across 35+ camera re-entries!
    private let surfacePoolLock = NSLock()
    private var surfacePool: [LiquidGlassIOSurfacePair] = []
    private let maxPooledPairs: Int = 10

    private var backdropAvailableCallback: (@Sendable () -> Void)?

    private init() {
        #if canImport(UIKit)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleMemoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #endif
    }

    @objc private func handleMemoryWarning() {
        drainIOSurfacePool()
        backdropLock.lock()
        let cache = textureCache
        backdropLock.unlock()
        if let cache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        LiquidGlassDiagnostics.shared.trackLifecycleEdge("MEM_WARNING", detail: "drainedIOSurfacePool=1")
    }

    /// Acquires an exact-size double-buffered IOSurface pair from the bounded pool or allocates fresh on cache miss.
    public func acquireIOSurfacePair(width: Int, height: Int) -> LiquidGlassIOSurfacePair? {
        let w = max(4, width)
        let h = max(4, height)
        surfacePoolLock.lock()
        while let idx = surfacePool.lastIndex(where: { $0.width == w && $0.height == h }) {
            let candidate = surfacePool.remove(at: idx)
            surfacePoolLock.unlock()
            if candidate.ensureNonVolatileForReuse() {
                return candidate
            }
            surfacePoolLock.lock()
        }
        surfacePoolLock.unlock()

        guard let dev = device else { return nil }
        return LiquidGlassIOSurfacePair(device: dev, width: w, height: h)
    }

    /// Recycles a double-buffered IOSurface pair strictly AFTER GPU completion & `CALayer.contents = nil`.
    public func recycleIOSurfacePair(_ pair: LiquidGlassIOSurfacePair) {
        surfacePoolLock.lock()
        if surfacePool.contains(where: { $0 === pair }) {
            surfacePoolLock.unlock()
            return
        }
        while surfacePool.count >= maxPooledPairs {
            surfacePool.removeFirst()
        }
        surfacePool.append(pair)
        surfacePoolLock.unlock()
    }

    /// Releases all pooled standby IOSurface pairs immediately (called on memory warning).
    public func drainIOSurfacePool() {
        surfacePoolLock.lock()
        surfacePool.removeAll(keepingCapacity: false)
        surfacePoolLock.unlock()
    }

    internal func setBackdropAvailableCallback(_ callback: @escaping @Sendable () -> Void) {
        backdropLock.lock()
        backdropAvailableCallback = callback
        backdropLock.unlock()
    }

    @objc private func handleWillResignActive() {
        backdropLock.lock()
        isAppBackgrounded = true
        backdropLock.unlock()
    }

    @objc private func handleDidEnterBackground() {
        backdropLock.lock()
        isAppBackgrounded = true
        lastCameraPixelBufferRef = nil
        let cache = textureCache
        backdropLock.unlock()

        if let cache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        LiquidGlassDiagnostics.shared.trackLifecycleEdge("ENTER_BG", detail: "flushedCVTextureCache=1")
    }

    @objc private func handleWillEnterForeground() {
        backdropLock.lock()
        isAppBackgrounded = false
        lastCameraPixelBufferRef = nil
        let cache = textureCache
        backdropLock.unlock()

        if let cache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        LiquidGlassDiagnostics.shared.trackLifecycleEdge("ENTER_FG", detail: "readyForFreshFrames=1")
        notifyBackdropClock()
    }

    @objc private func handleDidBecomeActive() {
        backdropLock.lock()
        isAppBackgrounded = false
        lastCameraPixelBufferRef = nil
        backdropLock.unlock()
        notifyBackdropClock()
    }

    /// Current dynamic quality tier respecting OS version, user preference, accessibility, Low Power Mode, and thermals.
    public var currentQualityTier: LiquidGlassQualityTier {
        let env = LiquidGlassRuntime.evaluateEnvironment()
        switch env.tier {
        case .opticalHigh: return .high
        case .opticalBalanced: return .balanced
        case .nativeIOS26, .fallback: return .minimal
        }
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

    public var isBackgroundedNow: Bool {
        backdropLock.lock()
        defer { backdropLock.unlock() }
        return isAppBackgrounded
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
            LiquidGlassDiagnostics.shared.record(event: "INIT_FAIL", elementID: "engine", detail: "device/queue/defaultLibrary nil")
            return
        }

        self.device = dev
        self.commandQueue = queue
        var cache: CVMetalTextureCache?
        if CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache) == kCVReturnSuccess {
            self.textureCache = cache
        }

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

        // Direct premultiplied single-write pipeline targeting double-buffered IOSurface (blending disabled -> zero edge halo!)
        if let vFunc = library.makeFunction(name: "liquidGlassVertex"),
           let fFunc = library.makeFunction(name: "liquidGlassFragment") {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFunc
            desc.fragmentFunction = fFunc
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = false
            self.glassRenderPipeline = try? dev.makeRenderPipelineState(descriptor: desc)
        }

        let fbDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2, height: 2, mipmapped: false)
        fbDesc.usage = [.shaderRead]
        if let fb = dev.makeTexture(descriptor: fbDesc) {
            var zeros = [UInt8](repeating: 0, count: 16)
            fb.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: &zeros, bytesPerRow: 8)
            self.fallbackBlackTex = fb
        }

        LiquidGlassDiagnostics.shared.record(
            event: "INIT_OK",
            elementID: "engine",
            detail: "yuv=\(ingestYUVPipeline != nil) bgra=\(ingestBGRAPipeline != nil) render=\(glassRenderPipeline != nil)"
        )
    }

    // MARK: - Token-Owned Live Camera Backdrop Provider (Old dismantled view CANNOT wipe a new provider!)

    @discardableResult
    public func attachCameraBackdropProvider(
        pixelBufferProvider: @escaping () -> CVPixelBuffer?,
        viewportRectProvider: @escaping () -> CGRect,
        isFrontCameraProvider: @escaping () -> Bool = { false }
    ) -> UUID {
        let token = UUID()
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return token }
        backdropLock.lock()
        cameraProviderToken = token
        cameraPixelBufferProvider = pixelBufferProvider
        cameraViewportRectProvider = viewportRectProvider
        cameraMirrorProvider = isFrontCameraProvider
        lastCameraPixelBufferRef = nil
        backdropLock.unlock()

        LiquidGlassDiagnostics.shared.trackLifecycleEdge("ENTER_CAMERA", detail: "providerToken=\(token.uuidString.prefix(8))")
        notifyBackdropClock()
        return token
    }

    public func detachCameraBackdropProvider(token: UUID? = nil) {
        backdropLock.lock()
        if let token, cameraProviderToken != token {
            // Stale view dismantling AFTER a newer PreviewContainerView already attached -> ignore safely!
            backdropLock.unlock()
            LiquidGlassDiagnostics.shared.record(
                event: "DETACH_IGNORED",
                elementID: "cameraProvider",
                detail: "staleToken=\(token.uuidString.prefix(8))"
            )
            return
        }
        cameraProviderToken = nil
        cameraPixelBufferProvider = nil
        cameraViewportRectProvider = nil
        cameraMirrorProvider = nil
        if backdropOwnerID == "camera" {
            backdropOwnerID = nil
            backdropOwnerEpoch &+= 1
            backdropWindowRect = .zero
            hasValidBackdropInReadSlot = false
            ringSlots = [BackdropTextureSlot(), BackdropTextureSlot()]
            lastCameraPixelBufferRef = nil
        }
        let cache = textureCache
        backdropLock.unlock()

        if let cache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        LiquidGlassDiagnostics.shared.trackBackdropState(textureCount: 0, bytes: 0, owner: "none")
    }

    /// Refreshes the shared double-buffered camera backdrop texture on demand (called ONCE per vsync by `LiquidGlassDisplayClock`).
    public func refreshCameraBackdropIfNeeded(hasVisibleConsumers: Bool) {
        guard hasVisibleConsumers else { return }
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        guard LiquidGlassRuntime.shouldRunHeavyLiveBackdrop else { return }
        let tier = currentQualityTier
        guard tier != .minimal else { return }
        ensureInitializedIfNeeded()

        backdropLock.lock()
        let bg = isAppBackgrounded
        let owner = backdropOwnerID
        let currentEpoch = backdropOwnerEpoch
        let pbProvider = cameraPixelBufferProvider
        let rectProvider = cameraViewportRectProvider
        let mirrorProvider = cameraMirrorProvider
        let lastTS = lastCameraIngestTimestamp
        let hasValid = hasValidBackdropInReadSlot
        backdropLock.unlock()

        guard !bg else { return }
        guard owner == nil || owner == "camera" else { return }
        guard let pbProvider, let rectProvider else { return }

        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = (tier == .high) ? (1.0 / 58.0) : (1.0 / 28.0)
        if hasValid && (now - lastTS) < minInterval { return }

        let viewportRect = rectProvider()
        guard viewportRect.width > 32, viewportRect.height > 32 else { return }
        guard let pb = pbProvider() else { return }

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
            self.encodeCameraPixelBuffer(
                pbBox.value,
                viewportRect: viewportRect,
                mirrorHorizontal: shouldMirror,
                expectedEpoch: currentEpoch,
                tier: tier
            )
        }
    }

    /// Epoch-versioned static CGImage backdrop (e.g. active photo in Preview/Darkroom).
    /// Returns the claimed epoch; late async completions after `clearStaticBackdrop` are automatically discarded!
    @discardableResult
    public func publishStaticBackdrop(cgImage: CGImage, viewportRectInWindow: CGRect, ownerID: String) -> UInt64 {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return 0 }
        let tier = currentQualityTier
        guard tier != .minimal, viewportRectInWindow.width > 32, viewportRectInWindow.height > 32 else { return 0 }
        ensureInitializedIfNeeded()

        backdropLock.lock()
        backdropOwnerEpoch &+= 1
        let claimedEpoch = backdropOwnerEpoch
        backdropOwnerID = ownerID
        backdropLock.unlock()

        LiquidGlassDiagnostics.shared.record(
            event: "STATIC_BKG_CLAIM",
            elementID: ownerID,
            detail: "epoch=\(claimedEpoch) rect=\(Int(viewportRectInWindow.width))x\(Int(viewportRectInWindow.height))"
        )

        let imgBox = UncheckedBox(cgImage)
        backdropQueue.async { [weak self] in
            self?.encodeStaticCGImage(
                imgBox.value,
                viewportRect: viewportRectInWindow,
                ownerID: ownerID,
                claimedEpoch: claimedEpoch,
                tier: tier
            )
        }
        return claimedEpoch
    }

    public func clearStaticBackdrop(ownerID: String) {
        backdropLock.lock()
        if backdropOwnerID == ownerID {
            backdropOwnerID = nil
            backdropOwnerEpoch &+= 1
            lastCameraPixelBufferRef = nil
            hasValidBackdropInReadSlot = false
            backdropGeneration &+= 1
        }
        let nextEpoch = backdropOwnerEpoch
        backdropLock.unlock()

        LiquidGlassDiagnostics.shared.record(
            event: "STATIC_BKG_CLEAR",
            elementID: ownerID,
            detail: "nextEpoch=\(nextEpoch)"
        )
        LiquidGlassDiagnostics.shared.trackBackdropState(textureCount: 0, bytes: 0, owner: "none")
        notifyBackdropClock()
    }

    // MARK: - Current Backdrop Snapshot & Batched IOSurface Rendering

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

    public func makeBatchCommandBuffer() -> MTLCommandBuffer? {
        guard !isBackgroundedNow, let queue = commandQueue, glassRenderPipeline != nil else { return nil }
        return queue.makeCommandBuffer()
    }

    /// Encodes one Liquid Glass surface pass directly into an off-screen `IOSurface`-backed `MTLTexture`.
    public func encodeGlass(
        into cmdBuf: MTLCommandBuffer,
        targetTexture: MTLTexture,
        uniforms: NLGFragmentUniformsMetal,
        backdrop: BackdropSnapshot
    ) {
        guard let pipeline = glassRenderPipeline else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targetTexture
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

    private func reportBackdropResourceUsage(owner: String, ingestMs: Double? = nil) {
        backdropLock.lock()
        let texCount = ringSlots[0].textureCount + ringSlots[1].textureCount
        let bytes = ringSlots[0].approxBytes + ringSlots[1].approxBytes
        backdropLock.unlock()
        LiquidGlassDiagnostics.shared.trackBackdropState(textureCount: texCount, bytes: bytes, owner: owner, ingestMs: ingestMs)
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
        expectedEpoch: UInt64,
        tier: LiquidGlassQualityTier
    ) {
        var committedWithHandler = false
        defer {
            if !committedWithHandler {
                inflightBackdropSem.signal()
            }
        }

        guard !isBackgroundedNow,
              let queue = commandQueue,
              let cache = textureCache,
              let yuvPipe = ingestYUVPipeline,
              let bgraPipe = ingestBGRAPipeline,
              let downPipe = kawaseDownPipeline,
              let upPipe = kawaseUpPipeline else {
            return
        }

        let startTS = CACurrentMediaTime()

        backdropLock.lock()
        let writeSlot = 1 - activeReadSlot
        let epochOK = (backdropOwnerEpoch == expectedEpoch) && (backdropOwnerID == nil || backdropOwnerID == "camera")
        backdropLock.unlock()
        guard epochOK else { return }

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

        encodeDualKawase(cmdBuf: cmdBuf, downPipe: downPipe, upPipe: upPipe, texSet: texSet, blurOffset: tier == .high ? 1.85 : 1.40)

        // Final background check right before GPU submission!
        guard !isBackgroundedNow else { return }

        let retainedBox = UncheckedBox(retainedRefs)
        committedWithHandler = true
        cmdBuf.addCompletedHandler { [weak self] completedBuf in
            _ = retainedBox.value
            guard let self else { return }
            defer { self.inflightBackdropSem.signal() }

            guard completedBuf.status == .completed, completedBuf.error == nil else {
                let errText = completedBuf.error?.localizedDescription ?? "status=\(completedBuf.status.rawValue)"
                LiquidGlassDiagnostics.shared.trackLifecycleEdge("CMD_ERROR", detail: "backdropCamera \(errText)")
                return
            }

            let elapsedMs = (CACurrentMediaTime() - startTS) * 1000.0
            var becameFirstFrame = false
            self.backdropLock.lock()
            if self.backdropOwnerEpoch == expectedEpoch && (self.backdropOwnerID == nil || self.backdropOwnerID == "camera") {
                becameFirstFrame = !self.hasValidBackdropInReadSlot
                self.backdropOwnerID = "camera"
                self.activeReadSlot = writeSlot
                self.hasValidBackdropInReadSlot = true
                self.backdropWindowRect = viewportRect
                self.backdropGeneration &+= 1
            }
            self.backdropLock.unlock()

            self.reportBackdropResourceUsage(owner: "camera", ingestMs: elapsedMs)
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
        claimedEpoch: UInt64,
        tier: LiquidGlassQualityTier
    ) {
        guard !isBackgroundedNow,
              let dev = device,
              let queue = commandQueue,
              let bgraPipe = ingestBGRAPipeline,
              let downPipe = kawaseDownPipeline,
              let upPipe = kawaseUpPipeline else {
            return
        }

        // Discard early if already superseded by clearStaticBackdrop or newer publish!
        backdropLock.lock()
        let stillOwner = (backdropOwnerEpoch == claimedEpoch)
        let writeSlot = 1 - activeReadSlot
        backdropLock.unlock()
        guard stillOwner else { return }

        let startTS = CACurrentMediaTime()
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
        guard drew, !isBackgroundedNow else { return }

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

        guard !isBackgroundedNow else { return }
        cmdBuf.addCompletedHandler { [weak self] completedBuf in
            guard let self else { return }
            guard completedBuf.status == .completed, completedBuf.error == nil else {
                LiquidGlassDiagnostics.shared.trackLifecycleEdge("CMD_ERROR", detail: "backdropStatic owner=\(ownerID)")
                return
            }
            let elapsedMs = (CACurrentMediaTime() - startTS) * 1000.0
            var accepted = false
            self.backdropLock.lock()
            // EPOCH GUARD: A late async completion from a dismissed preview sheet can NEVER overwrite a newer epoch!
            if self.backdropOwnerEpoch == claimedEpoch {
                self.backdropOwnerID = ownerID
                self.activeReadSlot = writeSlot
                self.hasValidBackdropInReadSlot = true
                self.backdropWindowRect = viewportRect
                self.backdropGeneration &+= 1
                accepted = true
            }
            self.backdropLock.unlock()

            if accepted {
                self.reportBackdropResourceUsage(owner: ownerID, ingestMs: elapsedMs)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: LiquidGlassMetalEngine.staticBackdropDidUpdateNotification, object: nil)
                }
                self.notifyBackdropClock()
            } else {
                LiquidGlassDiagnostics.shared.record(
                    event: "STATIC_BKG_STALE",
                    elementID: ownerID,
                    detail: "discardedStaleEpoch=\(claimedEpoch)"
                )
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
