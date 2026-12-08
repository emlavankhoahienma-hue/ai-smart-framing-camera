import Foundation
import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreImage
import CoreVideo
import Vision
import simd

// MARK: - 16-Byte Aligned Metal Uniform Structs (Exact Match with PhotoboothBackdropShaders.metal)

private struct PhotoboothMatteRefineUniforms {
    var hasHistory: UInt32
    var stillBlend: Float
    var moveBlend: Float
    var pad: Float = 0.0
}

private struct PhotoboothBackdropCompositeUniforms {
    var camAspectUV: SIMD4<Float>
    var bgAspectUV: SIMD4<Float>
    var lightWrapParams: SIMD4<Float>
    var edgeParams: SIMD4<Float>
}

private struct BackdropFrameBox<T>: @unchecked Sendable {
    let value: T
}

// MARK: - Real-Time Anti-Jaggies Vision + CIGuidedFilter + Metal Studio Backdrop Engine
/// Engine tách nền phông buồng chụp Photobooth theo thời gian thực (Zero-Cost khi tắt):
/// 1. Tách riêng hoàn toàn Vision Neural Engine (drop-frame serial queue) khỏi vòng lặp render Metal 30–60 FPS -> camera KHÔNG bao giờ giật/trễ.
/// 2. Nâng phân giải matte bám chính xác sợi tóc & viền vai bằng Apple `CIGuidedFilter` (guided bởi ảnh RGB camera).
/// 3. Khử răng cưa 3×3 + lọc mượt thời gian thích ứng chuyển động (`photobooth_temporal_matte_refine`) -> đứng yên không rung viền, xoay người không bóng ma.
/// 4. Gọt viền ám màu phòng thật (edge despill) + hòa ánh sáng buồng chụp tự nhiên (`photobooth_backdrop_composite_*`) zero-copy trực tiếp lên `MTKView`.
public final class PhotoboothLiveBackdropEngine: @unchecked Sendable {
    public static let shared = PhotoboothLiveBackdropEngine()

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let refinePipeline: MTLComputePipelineState?
    private let compositeBGRAPipeline: MTLComputePipelineState?
    private let compositeYUVPipeline: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?

    private let visionQueue = DispatchQueue(label: "com.alignai.photobooth.livebackdrop.vision", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "com.alignai.photobooth.livebackdrop.render", qos: .userInteractive)
    private let stateLock = NSLock()
    private let inflightSemaphore = DispatchSemaphore(value: 2)

    private lazy var ciContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ]
        if let queue = commandQueue {
            return CIContext(mtlCommandQueue: queue, options: options)
        }
        if let device = device {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    private let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let linearGrayColorSpace = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()
    private let isLowMemoryDevice: Bool = ProcessInfo.processInfo.physicalMemory < 3_600_000_000

    private var isActive: Bool = false
    private var activeBackdrop: PhotoboothStudioBackdrop = .original
    private var physicalOrientation: PhotoboothPhysicalOrientation = .portrait
    private var latestCameraBuffer: CVPixelBuffer? = nil
    private var pendingVisionBuffer: CVPixelBuffer? = nil
    private var isVisionBusy: Bool = false
    private var hasValidTemporalMatte: Bool = false
    private var mattePingPongIndex: Int = 0
    private var lastMatteSize: (Int, Int) = (0, 0)
    private var lastSubmittedVisionTime: CFTimeInterval = 0

    private var rawGuidedMatteTexture: MTLTexture? = nil
    private var mattePingPongTextures: [MTLTexture?] = [nil, nil]
    private var currentBackdropTexture: MTLTexture? = nil
    private var currentBackdropCachedKey: String = ""
    private var backdropTextureCache: [String: MTLTexture] = [:]

    // Reusable Vision request (accessed strictly on visionQueue)
    private var segmentationRequest: VNGeneratePersonSegmentationRequest? = nil

    public var isMetalReady: Bool {
        device != nil && commandQueue != nil && refinePipeline != nil && compositeBGRAPipeline != nil
    }

    private init() {
        let mtlDevice = UnifiedMetalColorEngine.shared.device ?? MTLCreateSystemDefaultDevice()
        self.device = mtlDevice
        self.commandQueue = UnifiedMetalColorEngine.shared.commandQueue ?? mtlDevice?.makeCommandQueue()

        if let dev = mtlDevice {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
            self.textureCache = cache

            if let lib = dev.makeDefaultLibrary() {
                if let fRefine = lib.makeFunction(name: "photobooth_temporal_matte_refine") {
                    self.refinePipeline = try? dev.makeComputePipelineState(function: fRefine)
                } else {
                    self.refinePipeline = nil
                }
                if let fBGRA = lib.makeFunction(name: "photobooth_backdrop_composite_bgra") {
                    self.compositeBGRAPipeline = try? dev.makeComputePipelineState(function: fBGRA)
                } else {
                    self.compositeBGRAPipeline = nil
                }
                if let fYUV = lib.makeFunction(name: "photobooth_backdrop_composite_yuv") {
                    self.compositeYUVPipeline = try? dev.makeComputePipelineState(function: fYUV)
                } else {
                    self.compositeYUVPipeline = nil
                }
            } else {
                self.refinePipeline = nil
                self.compositeBGRAPipeline = nil
                self.compositeYUVPipeline = nil
            }
        } else {
            self.refinePipeline = nil
            self.compositeBGRAPipeline = nil
            self.compositeYUVPipeline = nil
        }
    }

    // MARK: - Public Control API

    private static func backdropCacheKey(_ backdrop: PhotoboothStudioBackdrop, _ orientation: PhotoboothPhysicalOrientation) -> String {
        "\(backdrop.rawValue)_\(orientation.rawValue)"
    }

    public func setPhysicalOrientation(_ orientation: PhotoboothPhysicalOrientation) {
        var reloadBackdrop: PhotoboothStudioBackdrop? = nil
        stateLock.lock()
        guard physicalOrientation != orientation else {
            stateLock.unlock()
            return
        }
        physicalOrientation = orientation
        hasValidTemporalMatte = false
        if isActive && activeBackdrop != .original {
            let key = Self.backdropCacheKey(activeBackdrop, orientation)
            if let cached = backdropTextureCache[key] {
                currentBackdropTexture = cached
                currentBackdropCachedKey = key
            } else {
                reloadBackdrop = activeBackdrop
            }
        }
        stateLock.unlock()

        if let target = reloadBackdrop {
            loadBackdropTextureAsync(backdrop: target, orientation: orientation)
        }
    }

    public func configure(isActive: Bool, backdrop: PhotoboothStudioBackdrop) {
        let effectiveActive = isActive && backdrop != .original
        var needsBackdropLoad = false
        var needsReset = false
        var targetOrientation: PhotoboothPhysicalOrientation = .portrait

        stateLock.lock()
        let wasActive = self.isActive
        let oldBackdrop = self.activeBackdrop
        targetOrientation = self.physicalOrientation
        self.isActive = effectiveActive
        self.activeBackdrop = effectiveActive ? backdrop : .original

        if !effectiveActive {
            self.pendingVisionBuffer = nil
            self.latestCameraBuffer = nil
            self.hasValidTemporalMatte = false
            needsReset = wasActive
        } else {
            let key = Self.backdropCacheKey(backdrop, targetOrientation)
            if oldBackdrop != backdrop || currentBackdropCachedKey != key || currentBackdropTexture == nil {
                if let cached = backdropTextureCache[key] {
                    currentBackdropTexture = cached
                    currentBackdropCachedKey = key
                } else {
                    needsBackdropLoad = true
                }
            }
        }
        stateLock.unlock()

        if needsReset {
            flushGPUCachesAsync(releaseTextures: false)
        } else if needsBackdropLoad {
            loadBackdropTextureAsync(backdrop: backdrop, orientation: targetOrientation)
        }
    }

    private func loadBackdropTextureAsync(backdrop: PhotoboothStudioBackdrop, orientation: PhotoboothPhysicalOrientation) {
        let key = Self.backdropCacheKey(backdrop, orientation)
        renderQueue.async { [weak self] in
            guard let self else { return }
            guard let tex = self.buildBackdropTexture(for: backdrop, orientation: orientation) else { return }
            self.stateLock.lock()
            if self.backdropTextureCache.count >= 8 {
                self.backdropTextureCache.removeAll(keepingCapacity: true)
            }
            self.backdropTextureCache[key] = tex
            if self.activeBackdrop == backdrop && self.physicalOrientation == orientation {
                self.currentBackdropTexture = tex
                self.currentBackdropCachedKey = key
            }
            self.stateLock.unlock()
        }
    }

    /// Xóa lịch sử matte thời gian khi đổi camera trước/sau hoặc camera vừa mở lại.
    public func resetTemporalHistory() {
        stateLock.lock()
        hasValidTemporalMatte = false
        pendingVisionBuffer = nil
        stateLock.unlock()
    }

    /// Giải phóng triệt để toàn bộ texture GPU & cache khi thoát Photobooth hoặc máy báo thiếu RAM.
    public func releaseResources() {
        stateLock.lock()
        isActive = false
        activeBackdrop = .original
        latestCameraBuffer = nil
        pendingVisionBuffer = nil
        hasValidTemporalMatte = false
        currentBackdropTexture = nil
        currentBackdropCachedKey = ""
        physicalOrientation = .portrait
        backdropTextureCache.removeAll()
        rawGuidedMatteTexture = nil
        mattePingPongTextures = [nil, nil]
        lastMatteSize = (0, 0)
        stateLock.unlock()

        flushGPUCachesAsync(releaseTextures: true)
    }

    private func flushGPUCachesAsync(releaseTextures: Bool) {
        visionQueue.async { [weak self] in
            guard let self else { return }
            if releaseTextures {
                self.segmentationRequest = nil
            }
            self.ciContext.clearCaches()
        }
        renderQueue.async { [weak self] in
            guard let self else { return }
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    // MARK: - Live Video Frame Ingestion (Called on Camera Video Queue — Strictly Non-Blocking < 0.02ms)

    public func submitCameraPixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        guard isActive && activeBackdrop != .original else {
            stateLock.unlock()
            return
        }
        latestCameraBuffer = pixelBuffer
        pendingVisionBuffer = pixelBuffer

        let now = CACurrentMediaTime()
        let thermal = ProcessInfo.processInfo.thermalState
        let minVisionInterval: CFTimeInterval = (thermal == .serious || thermal == .critical || isLowMemoryDevice)
            ? (1.0 / 18.0)
            : (1.0 / 30.0)

        let shouldKickVision = !isVisionBusy && (now - lastSubmittedVisionTime >= minVisionInterval)
        if shouldKickVision {
            isVisionBusy = true
            lastSubmittedVisionTime = now
        }
        stateLock.unlock()

        if shouldKickVision {
            visionQueue.async { [weak self] in
                self?.drainVisionSegmentationLoop()
            }
        }
    }

    // MARK: - Vision + CIGuidedFilter + Temporal Metal Matte Refinement (Serial Background Queue)

    private func drainVisionSegmentationLoop() {
        while true {
            stateLock.lock()
            guard isActive, activeBackdrop != .original, let buffer = pendingVisionBuffer else {
                isVisionBusy = false
                stateLock.unlock()
                return
            }
            pendingVisionBuffer = nil
            stateLock.unlock()

            autoreleasepool {
                self.runGuidedSegmentationStep(pixelBuffer: buffer)
            }

            // Kiểm tra nhanh xem có frame mới hơn đến trong lúc vừa xử lý không
            stateLock.lock()
            let now = CACurrentMediaTime()
            let thermal = ProcessInfo.processInfo.thermalState
            let minInterval: CFTimeInterval = (thermal == .serious || thermal == .critical || isLowMemoryDevice)
                ? (1.0 / 18.0)
                : (1.0 / 30.0)
            if !isActive || activeBackdrop == .original || pendingVisionBuffer == nil || (now - lastSubmittedVisionTime < minInterval) {
                isVisionBusy = false
                stateLock.unlock()
                return
            }
            lastSubmittedVisionTime = now
            stateLock.unlock()
        }
    }

    private func runGuidedSegmentationStep(pixelBuffer: CVPixelBuffer) {
        guard let device = self.device,
              let queue = self.commandQueue,
              let refinePipeline = self.refinePipeline else { return }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        guard srcW >= 32, srcH >= 32 else { return }

        // 1. Vision Neural Engine Person Segmentation: luôn ưu tiên .balanced (512×384 mịn biên tóc)
        // trên mọi máy từ iPhone XS trở lên, chỉ hạ .fast khi nhiệt độ chạm ngưỡng .critical để tránh viền răng cưa khối.
        let request: VNGeneratePersonSegmentationRequest
        if let existing = self.segmentationRequest {
            request = existing
        } else {
            let created = VNGeneratePersonSegmentationRequest()
            created.outputPixelFormat = kCVPixelFormatType_OneComponent8
            self.segmentationRequest = created
            request = created
        }
        let thermal = ProcessInfo.processInfo.thermalState
        let desiredQuality: VNGeneratePersonSegmentationRequest.QualityLevel =
            (thermal == .critical) ? .fast : .balanced
        if request.qualityLevel != desiredQuality {
            request.qualityLevel = desiredQuality
        }

        stateLock.lock()
        let currentOrientation = self.physicalOrientation
        stateLock.unlock()

        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: currentOrientation.visionOrientationFromPortraitBuffer,
            options: [:]
        )
        guard (try? handler.perform([request])) != nil,
              let rawMaskPB = request.results?.first?.pixelBuffer else {
            return
        }

        var rawMaskCI = CIImage(cvPixelBuffer: rawMaskPB, options: [.colorSpace: NSNull()])
        if currentOrientation != .portrait {
            rawMaskCI = rawMaskCI.oriented(currentOrientation.inverseToPortraitBuffer)
        }
        let rawExt = rawMaskCI.extent
        guard rawExt.width > 1, rawExt.height > 1 else { return }

        let normalizedRawMaskCI = rawMaskCI
            .transformed(by: CGAffineTransform(translationX: -rawExt.minX, y: -rawExt.minY))
            .cropped(to: CGRect(x: 0, y: 0, width: rawExt.width, height: rawExt.height))

        let maxGuideSide: CGFloat = (thermal == .serious || thermal == .critical || isLowMemoryDevice) ? 640.0 : 864.0
        let desiredLong = min(maxGuideSide, max(CGFloat(max(srcW, srcH)) * 0.75, max(rawExt.width, rawExt.height) * 1.5))
        let scale = min(1.0, desiredLong / CGFloat(max(srcW, srcH)))
        let matteW = max(Int(ceil(rawExt.width)), (Int(round(CGFloat(srcW) * scale)) / 2) * 2)
        let matteH = max(Int(ceil(rawExt.height)), (Int(round(CGFloat(srcH) * scale)) / 2) * 2)
        let targetBounds = CGRect(x: 0, y: 0, width: matteW, height: matteH)

        let guideCI = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(matteW) / CGFloat(srcW),
                                               y: CGFloat(matteH) / CGFloat(srcH)))
            .cropped(to: targetBounds)

        let guidedMaskCI: CIImage
        if let guided = CIFilter(name: "CIGuidedFilter") {
            guided.setValue(normalizedRawMaskCI, forKey: kCIInputImageKey)
            guided.setValue(guideCI, forKey: "inputGuideImage")
            guided.setValue(Float(5.0), forKey: "inputRadius")
            guided.setValue(Float(0.008), forKey: "inputEpsilon")
            guidedMaskCI = guided.outputImage?.cropped(to: targetBounds) ?? normalizedRawMaskCI
                .transformed(by: CGAffineTransform(scaleX: CGFloat(matteW) / rawExt.width,
                                                   y: CGFloat(matteH) / rawExt.height))
                .cropped(to: targetBounds)
        } else {
            guidedMaskCI = normalizedRawMaskCI
                .transformed(by: CGAffineTransform(scaleX: CGFloat(matteW) / rawExt.width,
                                                   y: CGFloat(matteH) / rawExt.height))
                .cropped(to: targetBounds)
        }

        // 3. Cấp phát bộ 3 texture R8Unorm (rawGuided + 2 ping-pong temporal) nếu kích thước đổi
        stateLock.lock()
        if lastMatteSize != (matteW, matteH) || rawGuidedMatteTexture == nil || mattePingPongTextures[0] == nil || mattePingPongTextures[1] == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r8Unorm,
                width: matteW,
                height: matteH,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            rawGuidedMatteTexture = device.makeTexture(descriptor: desc)
            mattePingPongTextures = [
                device.makeTexture(descriptor: desc),
                device.makeTexture(descriptor: desc)
            ]
            lastMatteSize = (matteW, matteH)
            hasValidTemporalMatte = false
            mattePingPongIndex = 0
        }
        guard let rawTex = rawGuidedMatteTexture,
              let prevTex = mattePingPongTextures[mattePingPongIndex],
              let nextTex = mattePingPongTextures[1 - mattePingPongIndex] else {
            stateLock.unlock()
            return
        }
        let hasHistory = hasValidTemporalMatte
        let nextIndex = 1 - mattePingPongIndex
        stateLock.unlock()

        guard let cmd = queue.makeCommandBuffer() else { return }

        // Render Guided Matte thẳng vào GPU rawTex theo hệ trục Top-Left (isFlipped = true)
        // để khớp tuyệt đối 1:1 với CVMetalTextureCache của camTex (sửa hoàn toàn lỗi lộn ngược mask theo trục Y!)
        let maskDest = CIRenderDestination(mtlTexture: rawTex, commandBuffer: cmd)
        maskDest.isFlipped = true
        maskDest.colorSpace = linearGrayColorSpace
        _ = try? ciContext.startTask(toRender: guidedMaskCI, from: targetBounds, to: maskDest, at: .zero)

        // 4. Chạy kernel chống răng cưa 3×3 + lọc mượt thời gian thích ứng chuyển động
        if let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(refinePipeline)
            enc.setTexture(rawTex, index: 0)
            enc.setTexture(prevTex, index: 1)
            enc.setTexture(nextTex, index: 2)
            var uniforms = PhotoboothMatteRefineUniforms(
                hasHistory: hasHistory ? 1 : 0,
                stillBlend: 0.28,
                moveBlend: 0.86
            )
            enc.setBytes(&uniforms, length: MemoryLayout<PhotoboothMatteRefineUniforms>.stride, index: 0)
            let tgW = min(16, refinePipeline.threadExecutionWidth)
            let tgH = max(1, refinePipeline.maxTotalThreadsPerThreadgroup / tgW)
            let tgSize = MTLSize(width: tgW, height: tgH, depth: 1)
            let grid = MTLSize(
                width: (matteW + tgW - 1) / tgW,
                height: (matteH + tgH - 1) / tgH,
                depth: 1
            )
            enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tgSize)
            enc.endEncoding()
        }

        cmd.addCompletedHandler { [weak self] cb in
            guard let self, cb.status == .completed else { return }
            self.stateLock.lock()
            if self.isActive && self.lastMatteSize == (matteW, matteH) {
                self.mattePingPongIndex = nextIndex
                self.hasValidTemporalMatte = true
            }
            self.stateLock.unlock()
        }
        cmd.commit()
    }

    // MARK: - Real-Time 30–60 FPS Draw Entrypoint (Called by MTKViewDelegate)

    public func drawLiveComposite(into view: MTKView) {
        stateLock.lock()
        let active = isActive
        let backdrop = activeBackdrop
        let camPB = latestCameraBuffer
        let matteTex = hasValidTemporalMatte ? mattePingPongTextures[mattePingPongIndex] : nil
        let bgTex = currentBackdropTexture
        stateLock.unlock()

        guard active, backdrop != .original, let pixelBuffer = camPB else { return }
        guard let bgTexture = bgTex,
              let matteTexture = matteTex,
              let queue = self.commandQueue,
              let cache = self.textureCache,
              let bgraPipe = self.compositeBGRAPipeline else {
            return
        }

        let drawableSize = view.drawableSize
        guard drawableSize.width > 1, drawableSize.height > 1 else { return }
        guard inflightSemaphore.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable else {
            inflightSemaphore.signal()
            return
        }

        let pbBox = BackdropFrameBox(value: pixelBuffer)
        let drawableBox = BackdropFrameBox(value: drawable)
        let matteBox = BackdropFrameBox(value: matteTexture)
        let bgBox = BackdropFrameBox(value: bgTexture)
        let cacheBox = BackdropFrameBox(value: cache)
        let sem = self.inflightSemaphore
        let wrapRGB = backdrop.backdropRGB ?? (0.85, 0.85, 0.85)
        let wrapStrength = backdrop.lightWrapStrength

        renderQueue.async { [weak self] in
            guard let self else {
                sem.signal()
                return
            }
            guard let cmd = queue.makeCommandBuffer() else {
                sem.signal()
                return
            }
            let pb = pbBox.value
            let drw = drawableBox.value
            let mTex = matteBox.value
            let bTex = bgBox.value
            let texCache = cacheBox.value

            let outTex = drw.texture
            let outW = outTex.width
            let outH = outTex.height
            let srcW = CVPixelBufferGetWidth(pb)
            let srcH = CVPixelBufferGetHeight(pb)

            let camUV = Self.aspectFillUV(srcW: srcW, srcH: srcH, dstW: outW, dstH: outH)
            let bgUV = Self.aspectFillUV(srcW: bTex.width, srcH: bTex.height, dstW: outW, dstH: outH)

            let pixFmt = CVPixelBufferGetPixelFormatType(pb)
            let isYUV = (pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                         pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let isVideoRangeYUV: Float = (pixFmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) ? 1.0 : 0.0

            var uniforms = PhotoboothBackdropCompositeUniforms(
                camAspectUV: camUV,
                bgAspectUV: bgUV,
                lightWrapParams: SIMD4<Float>(Float(wrapRGB.0), Float(wrapRGB.1), Float(wrapRGB.2), wrapStrength),
                edgeParams: SIMD4<Float>(0.65, 0.03, 0.95, isVideoRangeYUV)
            )

            var retainedCVTextures: [CVMetalTexture] = []
            var encoded = false

            if !isYUV {
                var cvTexRef: CVMetalTexture?
                let status = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    texCache,
                    pb,
                    nil,
                    .bgra8Unorm,
                    srcW,
                    srcH,
                    0,
                    &cvTexRef
                )
                if status == kCVReturnSuccess,
                   let cvTex = cvTexRef,
                   let camMTLTex = CVMetalTextureGetTexture(cvTex),
                   let enc = cmd.makeComputeCommandEncoder() {
                    retainedCVTextures.append(cvTex)
                    enc.setComputePipelineState(bgraPipe)
                    enc.setTexture(camMTLTex, index: 0)
                    enc.setTexture(mTex, index: 1)
                    enc.setTexture(bTex, index: 2)
                    enc.setTexture(outTex, index: 3)
                    enc.setBytes(&uniforms, length: MemoryLayout<PhotoboothBackdropCompositeUniforms>.stride, index: 0)
                    let tgW = min(16, bgraPipe.threadExecutionWidth)
                    let tgH = max(1, bgraPipe.maxTotalThreadsPerThreadgroup / tgW)
                    enc.dispatchThreadgroups(
                        MTLSize(width: (outW + tgW - 1) / tgW, height: (outH + tgH - 1) / tgH, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
                    )
                    enc.endEncoding()
                    encoded = true
                }
            } else if let yuvPipe = self.compositeYUVPipeline {
                var yRef: CVMetalTexture?
                var uvRef: CVMetalTexture?
                let yW = CVPixelBufferGetWidthOfPlane(pb, 0)
                let yH = CVPixelBufferGetHeightOfPlane(pb, 0)
                let uvW = CVPixelBufferGetWidthOfPlane(pb, 1)
                let uvH = CVPixelBufferGetHeightOfPlane(pb, 1)
                let sY = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, texCache, pb, nil, .r8Unorm, yW, yH, 0, &yRef)
                let sUV = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, texCache, pb, nil, .rg8Unorm, uvW, uvH, 1, &uvRef)
                if sY == kCVReturnSuccess, sUV == kCVReturnSuccess,
                   let cvY = yRef, let cvUV = uvRef,
                   let yTex = CVMetalTextureGetTexture(cvY),
                   let uvTex = CVMetalTextureGetTexture(cvUV),
                   let enc = cmd.makeComputeCommandEncoder() {
                    retainedCVTextures.append(cvY)
                    retainedCVTextures.append(cvUV)
                    enc.setComputePipelineState(yuvPipe)
                    enc.setTexture(yTex, index: 0)
                    enc.setTexture(uvTex, index: 1)
                    enc.setTexture(mTex, index: 2)
                    enc.setTexture(bTex, index: 3)
                    enc.setTexture(outTex, index: 4)
                    enc.setBytes(&uniforms, length: MemoryLayout<PhotoboothBackdropCompositeUniforms>.stride, index: 0)
                    let tgW = min(16, yuvPipe.threadExecutionWidth)
                    let tgH = max(1, yuvPipe.maxTotalThreadsPerThreadgroup / tgW)
                    enc.dispatchThreadgroups(
                        MTLSize(width: (outW + tgW - 1) / tgW, height: (outH + tgH - 1) / tgH, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
                    )
                    enc.endEncoding()
                    encoded = true
                }
            }

            cmd.addCompletedHandler { _ in
                _ = pb
                _ = retainedCVTextures
                sem.signal()
            }

            if encoded {
                cmd.present(drw)
                cmd.commit()
            } else {
                sem.signal()
            }
        }
    }

    // MARK: - Backdrop GPU Texture Builder (Bundled AI Backdrops + Softbox Seamless Paper)

    private func buildBackdropTexture(
        for backdrop: PhotoboothStudioBackdrop,
        orientation: PhotoboothPhysicalOrientation = .portrait
    ) -> MTLTexture? {
        guard let device = self.device,
              let queue = self.commandQueue,
              backdrop != .original else { return nil }

        let targetW = 720
        let targetH = 960
        let targetRect = CGRect(x: 0, y: 0, width: targetW, height: targetH)

        let sourceCI: CIImage
        if let filename = backdrop.bundledImageFilename,
           let path = PhotoboothAssetManager.resolveBundledAssetPath(filename: filename),
           let uiImg = UIImage(contentsOfFile: path),
           let cgImg = uiImg.cgImage {
            var rawCI = CIImage(cgImage: cgImg)
            if orientation != .portrait {
                rawCI = rawCI.oriented(orientation.inverseToPortraitBuffer)
            }
            let ext = rawCI.extent
            let sx = CGFloat(targetW) / max(1.0, ext.width)
            let sy = CGFloat(targetH) / max(1.0, ext.height)
            let fillScale = max(sx, sy)
            let scaledW = ext.width * fillScale
            let scaledH = ext.height * fillScale
            let ox = (CGFloat(targetW) - scaledW) * 0.5
            let oy = (CGFloat(targetH) - scaledH) * 0.5
            sourceCI = rawCI
                .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
                .transformed(by: CGAffineTransform(scaleX: fillScale, y: fillScale))
                .transformed(by: CGAffineTransform(translationX: ox, y: oy))
                .cropped(to: targetRect)
        } else if let rgb = backdrop.backdropRGB {
            let keyStrength = max(0.0, min(1.0, backdrop.keyLightIntensity))
            let lift = keyStrength * 0.42
            let keyR = min(1.0, rgb.0 + (1.0 - rgb.0) * lift)
            let keyG = min(1.0, rgb.1 + (1.0 - rgb.1) * lift)
            let keyB = min(1.0, rgb.2 + (1.0 - rgb.2) * lift)
            let edgeFalloff = 1.0 - (0.09 + keyStrength * 0.18)
            let edgeR = max(0.0, rgb.0 * edgeFalloff)
            let edgeG = max(0.0, rgb.1 * edgeFalloff)
            let edgeB = max(0.0, rgb.2 * edgeFalloff)

            if let radial = CIFilter(name: "CIRadialGradient") {
                radial.setValue(CIVector(x: CGFloat(targetW) * 0.5, y: CGFloat(targetH) * 0.62), forKey: "inputCenter")
                radial.setValue(min(CGFloat(targetW), CGFloat(targetH)) * 0.08, forKey: "inputRadius0")
                radial.setValue(hypot(CGFloat(targetW) * 0.62, CGFloat(targetH) * 0.68), forKey: "inputRadius1")
                radial.setValue(CIColor(red: keyR, green: keyG, blue: keyB, alpha: 1.0), forKey: "inputColor0")
                radial.setValue(CIColor(red: edgeR, green: edgeG, blue: edgeB, alpha: 1.0), forKey: "inputColor1")
                sourceCI = radial.outputImage?.cropped(to: targetRect)
                    ?? CIImage(color: CIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)).cropped(to: targetRect)
            } else {
                sourceCI = CIImage(color: CIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)).cropped(to: targetRect)
            }
        } else {
            return nil
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: targetW,
            height: targetH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc),
              let cmd = queue.makeCommandBuffer() else {
            return nil
        }

        let bgDest = CIRenderDestination(mtlTexture: tex, commandBuffer: cmd)
        bgDest.isFlipped = true
        bgDest.colorSpace = sRGBColorSpace
        _ = try? ciContext.startTask(toRender: sourceCI, from: targetRect, to: bgDest, at: .zero)
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed ? tex : nil
    }

    private static func aspectFillUV(srcW: Int, srcH: Int, dstW: Int, dstH: Int) -> SIMD4<Float> {
        let sw = Float(max(1, srcW))
        let sh = Float(max(1, srcH))
        let dw = Float(max(1, dstW))
        let dh = Float(max(1, dstH))
        let srcAspect = sw / sh
        let dstAspect = dw / dh
        if srcAspect > dstAspect {
            // Source wider than destination -> crop horizontally, keep full height
            let scaleX = dstAspect / srcAspect
            let offsetX = (1.0 - scaleX) * 0.5
            return SIMD4<Float>(scaleX, 1.0, offsetX, 0.0)
        } else {
            // Source taller than destination -> crop vertically, keep full width
            let scaleY = srcAspect / dstAspect
            let offsetY = (1.0 - scaleY) * 0.5
            return SIMD4<Float>(1.0, scaleY, 0.0, offsetY)
        }
    }
}

// MARK: - SwiftUI MTKView Live Studio Backdrop Overlay (Zero-Hit-Test, Aligned 1:1 with CameraPreviewView)

public struct PhotoboothLiveBackdropPreviewView: UIViewRepresentable {
    let backdrop: PhotoboothStudioBackdrop
    let isActive: Bool

    public init(backdrop: PhotoboothStudioBackdrop, isActive: Bool) {
        self.backdrop = backdrop
        self.isActive = isActive
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = UnifiedMetalColorEngine.shared.device ?? MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 30
        view.isPaused = !(isActive && backdrop != .original)
        view.isUserInteractionEnabled = false
        view.delegate = context.coordinator
        PhotoboothLiveBackdropEngine.shared.configure(isActive: isActive, backdrop: backdrop)
        return view
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        let shouldRun = isActive && backdrop != .original
        PhotoboothLiveBackdropEngine.shared.configure(isActive: shouldRun, backdrop: backdrop)
        if uiView.isPaused == shouldRun {
            uiView.isPaused = !shouldRun
        }
    }

    public static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        uiView.isPaused = true
        uiView.delegate = nil
    }

    public final class Coordinator: NSObject, MTKViewDelegate {
        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        public func draw(in view: MTKView) {
            PhotoboothLiveBackdropEngine.shared.drawLiveComposite(into: view)
        }
    }
}
