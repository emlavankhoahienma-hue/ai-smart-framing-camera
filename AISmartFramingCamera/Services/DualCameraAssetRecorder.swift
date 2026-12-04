import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import Metal
import QuartzCore
import UIKit

// MARK: - Dual Camera PIP Corner
public enum DualCameraPIPCorner: String, CaseIterable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing
}

// MARK: - Dual Camera PIP Video & Photo Compositor / Asset Recorder
public final class DualCameraAssetRecorder: @unchecked Sendable {
    public static let shared = DualCameraAssetRecorder()

    private let recordQueue = DispatchQueue(label: "com.alignai.camera.dualRecordQueue", qos: .userInitiated)
    private var hasCreatedCIContext = false
    private lazy var ciContext: CIContext = {
        hasCreatedCIContext = true
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .priorityRequestLow: false,
            .cacheIntermediates: false
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    private struct CachedPIPMaskEntry {
        let width: Int
        let height: Int
        let innerMask: CIImage?
        let outerBorder: CIImage?
    }
    private static let maskCacheLock = NSLock()
    private static var cachedPIPMask: CachedPIPMaskEntry? = nil

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var videoAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?

    private var currentOutputURL: URL?
    private var isRecordingInternal = false
    private var sessionStartTime: CMTime?
    private var lastVideoPTS: CMTime?
    private var pixelBufferPool: CVPixelBufferPool?
    private var isEncodingFrame = false

    private let stateLock = NSLock()
    public var pipCorner: DualCameraPIPCorner = .topTrailing
    public var pipScale: CGFloat = 1.0
    public var isSwapped: Bool = false

    public var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isRecordingInternal
    }

    public init() {}

    // MARK: - Start Recording
    public func startRecording(
        outputURL: URL,
        dimensions: CMVideoDimensions = CMVideoDimensions(width: 1080, height: 1920),
        codec: VideoCodec = .hevc,
        corner: DualCameraPIPCorner = .topTrailing,
        scale: CGFloat = 1.0,
        completion: @escaping (Bool) -> Void
    ) {
        recordQueue.async { [weak self] in
            guard let self else {
                completion(false)
                return
            }

            self.stateLock.lock()
            if self.isRecordingInternal {
                self.stateLock.unlock()
                completion(false)
                return
            }
            self.pipCorner = corner
            self.pipScale = scale
            self.sessionStartTime = nil
            self.lastVideoPTS = nil
            self.currentOutputURL = outputURL
            self.stateLock.unlock()

            // Xóa file cũ nếu tồn tại
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try? FileManager.default.removeItem(at: outputURL)
            }

            do {
                let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
                let width = Int(dimensions.width)
                let height = Int(dimensions.height)

                // 1. Cấu hình Video Output (1080x1920 @ 30fps)
                let canHEVC = writer.canApply(outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc], forMediaType: .video)
                let videoCodecType: AVVideoCodecType = (codec == .hevc && canHEVC) ? .hevc : .h264
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: videoCodecType,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 14_000_000,
                        AVVideoExpectedSourceFrameRateKey: 30,
                        AVVideoMaxKeyFrameIntervalKey: 30
                    ]
                ]

                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true

                let sourcePixelBufferAttributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ]
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: vInput,
                    sourcePixelBufferAttributes: sourcePixelBufferAttributes
                )

                guard writer.canAdd(vInput) else {
                    CameraLogger.error("DualCameraAssetRecorder: Không thể add video input", category: .capture)
                    completion(false)
                    return
                }
                writer.add(vInput)

                // 2. Cấu hình Audio Output (AAC 44.1kHz stereo)
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 44100.0,
                    AVEncoderBitRateKey: 128000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true

                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    self.audioInput = aInput
                } else {
                    self.audioInput = nil
                }

                guard writer.startWriting() else {
                    CameraLogger.error("DualCameraAssetRecorder: startWriting thất bại: \(String(describing: writer.error))", category: .capture)
                    completion(false)
                    return
                }

                self.assetWriter = writer
                self.videoInput = vInput
                self.videoAdaptor = adaptor

                self.stateLock.lock()
                self.isRecordingInternal = true
                self.stateLock.unlock()

                CameraLogger.success("DualCameraAssetRecorder: Đã bắt đầu ghi video Dual Camera (PIP) tại \(outputURL.lastPathComponent)", category: .capture)
                completion(true)
            } catch {
                CameraLogger.error("DualCameraAssetRecorder: Khởi tạo AVAssetWriter thất bại", error: error, category: .capture)
                completion(false)
            }
        }
    }

    // MARK: - Append Video Pixel Buffer (Composited PIP)
    public func appendBackPixelBuffer(_ backBuffer: CVPixelBuffer, frontBuffer: CVPixelBuffer?, pts: CMTime) {
        guard isRecording else { return }

        // Backpressure: neu frame truoc chua render xong thi bo frame nay, tranh nghen pool buffer cua camera
        stateLock.lock()
        if isEncodingFrame {
            stateLock.unlock()
            return
        }
        isEncodingFrame = true
        stateLock.unlock()

        recordQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.isEncodingFrame = false
                self.stateLock.unlock()
            }
            guard let writer = self.assetWriter, let vInput = self.videoInput, let adaptor = self.videoAdaptor else { return }
            guard writer.status == .writing, vInput.isReadyForMoreMediaData else { return }

            self.stateLock.lock()
            if self.sessionStartTime == nil {
                self.sessionStartTime = pts
                writer.startSession(atSourceTime: pts)
            }
            if let last = self.lastVideoPTS, pts <= last {
                self.stateLock.unlock()
                return
            }
            self.lastVideoPTS = pts
            let corner = self.pipCorner
            let scaleMultiplier = self.pipScale
            let swapped = self.isSwapped
            self.stateLock.unlock()

            let primaryBuffer: CVPixelBuffer
            let overlayBuffer: CVPixelBuffer?
            if swapped, let frontBuffer {
                primaryBuffer = frontBuffer
                overlayBuffer = backBuffer
            } else {
                primaryBuffer = backBuffer
                overlayBuffer = frontBuffer
            }

            var targetBuffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool ?? self.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &targetBuffer)
            }
            let inWidth = CVPixelBufferGetWidth(primaryBuffer)
            let inHeight = CVPixelBufferGetHeight(primaryBuffer)
            guard inWidth > 0, inHeight > 0 else { return }

            if targetBuffer == nil {
                let attrs: [CFString: Any] = [
                    kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_32BGRA),
                    kCVPixelBufferWidthKey: inWidth,
                    kCVPixelBufferHeightKey: inHeight,
                    kCVPixelBufferMetalCompatibilityKey: true,
                    kCVPixelBufferIOSurfacePropertiesKey: [:]
                ]
                CVPixelBufferCreate(kCFAllocatorDefault, inWidth, inHeight, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &targetBuffer)
            }
            guard let outBuffer = targetBuffer else { return }
            let outWidth = CVPixelBufferGetWidth(outBuffer)
            let outHeight = CVPixelBufferGetHeight(outBuffer)
            guard outWidth > 0, outHeight > 0 else { return }

            let rawMainCI = CIImage(cvPixelBuffer: primaryBuffer)
            let bExt = rawMainCI.extent
            let normalizedMain: CIImage
            if bExt.width > 0 && bExt.height > 0 && (Int(bExt.width) != outWidth || Int(bExt.height) != outHeight || bExt.minX != 0 || bExt.minY != 0) {
                let sx = CGFloat(outWidth) / bExt.width
                let sy = CGFloat(outHeight) / bExt.height
                let s = max(sx, sy)
                let ox = (CGFloat(outWidth) - bExt.width * s) / 2.0
                let oy = (CGFloat(outHeight) - bExt.height * s) / 2.0
                normalizedMain = rawMainCI
                    .transformed(by: CGAffineTransform(translationX: -bExt.minX, y: -bExt.minY)
                        .concatenating(CGAffineTransform(scaleX: s, y: s))
                        .concatenating(CGAffineTransform(translationX: ox, y: oy)))
                    .cropped(to: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
            } else {
                normalizedMain = rawMainCI
            }

            let finalCI: CIImage
            if let overlayBuffer {
                let pipCI = CIImage(cvPixelBuffer: overlayBuffer)
                finalCI = Self.compositePIP(
                    frontCI: pipCI,
                    over: normalizedMain,
                    canvasWidth: CGFloat(outWidth),
                    canvasHeight: CGFloat(outHeight),
                    corner: corner,
                    scaleMultiplier: scaleMultiplier
                )
            } else {
                finalCI = normalizedMain
            }

            self.ciContext.render(finalCI, to: outBuffer)
            adaptor.append(outBuffer, withPresentationTime: pts)
        }
    }

    // MARK: - Append Audio Buffer
    public func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }

        recordQueue.async { [weak self] in
            guard let self, let writer = self.assetWriter, let aInput = self.audioInput else { return }
            guard writer.status == .writing, aInput.isReadyForMoreMediaData else { return }

            self.stateLock.lock()
            let hasStarted = self.sessionStartTime != nil
            self.stateLock.unlock()

            guard hasStarted else { return }
            aInput.append(sampleBuffer)
        }
    }

    // MARK: - Stop Recording
    public func stopRecording(completion: @escaping (URL?, Error?) -> Void) {
        recordQueue.async { [weak self] in
            guard let self else {
                completion(nil, nil)
                return
            }

            self.stateLock.lock()
            guard self.isRecordingInternal, let writer = self.assetWriter else {
                self.stateLock.unlock()
                completion(nil, nil)
                return
            }
            self.isRecordingInternal = false
            let outURL = self.currentOutputURL
            let hasSessionStarted = self.sessionStartTime != nil
            self.stateLock.unlock()

            guard hasSessionStarted else {
                writer.cancelWriting()
                self.stateLock.lock()
                self.assetWriter = nil
                self.videoInput = nil
                self.videoAdaptor = nil
                self.audioInput = nil
                self.sessionStartTime = nil
                self.lastVideoPTS = nil
                self.currentOutputURL = nil
                self.stateLock.unlock()
                if self.hasCreatedCIContext { self.ciContext.clearCaches() }
                completion(nil, nil)
                return
            }

            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            // Detach active writer references synchronously on recordQueue before async finishWriting
            // so a subsequent startRecording() cannot have its new writer wiped by this completion.
            self.stateLock.lock()
            self.assetWriter = nil
            self.videoInput = nil
            self.videoAdaptor = nil
            self.audioInput = nil
            self.sessionStartTime = nil
            self.lastVideoPTS = nil
            self.currentOutputURL = nil
            self.stateLock.unlock()

            writer.finishWriting { [weak self] in
                if let self {
                    self.recordQueue.async { [weak self] in
                        guard let self, self.hasCreatedCIContext, !self.isRecording else { return }
                        self.ciContext.clearCaches()
                    }
                }

                if writer.status == .failed {
                    CameraLogger.error("DualCameraAssetRecorder: Ghi video thất bại: \(String(describing: writer.error))", category: .capture)
                    completion(nil, writer.error)
                } else {
                    CameraLogger.success("DualCameraAssetRecorder: Đã xuất video Dual Camera hoàn chỉnh: \(outURL?.path ?? "")", category: .capture)
                    completion(outURL, nil)
                }
            }
        }
    }

    public func clearCaches() {
        Self.maskCacheLock.lock()
        Self.cachedPIPMask = nil
        Self.maskCacheLock.unlock()
        recordQueue.async { [weak self] in
            guard let self, self.hasCreatedCIContext, !self.isRecording else { return }
            self.ciContext.clearCaches()
        }
    }

    // MARK: - PIP Static Compositor for Photos and Frames
    public static func compositePIP(
        frontCI: CIImage,
        over backCI: CIImage,
        canvasWidth: CGFloat,
        canvasHeight: CGFloat,
        corner: DualCameraPIPCorner,
        scaleMultiplier: CGFloat = 1.0
    ) -> CIImage {
        let fExtent = frontCI.extent
        guard fExtent.width > 0, fExtent.height > 0 else { return backCI }

        // Kích thước PIP: Chiếm 28% chiều rộng khung hình chính (nhân tỉ lệ scaleMultiplier), tỉ lệ 3:4 chuẩn chân dung
        let basePipWidth = round(canvasWidth * 0.28)
        let clampedScale = max(0.75, min(1.8, scaleMultiplier))
        let pipWidth = round(basePipWidth * clampedScale)
        let pipHeight = round(pipWidth * (4.0 / 3.0))
        let margin: CGFloat = round(canvasWidth * 0.035)

        // Tính tọa độ điểm neo theo góc người dùng đã chọn (CoreImage: gốc (0,0) ở góc dưới-trái)
        let targetX: CGFloat
        let targetY: CGFloat
        switch corner {
        case .topLeading:
            targetX = margin
            targetY = canvasHeight - margin - pipHeight
        case .topTrailing:
            targetX = canvasWidth - margin - pipWidth
            targetY = canvasHeight - margin - pipHeight
        case .bottomLeading:
            targetX = margin
            targetY = margin + round(canvasHeight * 0.07) // Cách đáy để tránh thanh điều khiển
        case .bottomTrailing:
            targetX = canvasWidth - margin - pipWidth
            targetY = margin + round(canvasHeight * 0.07)
        }

        // Chuẩn hóa gốc tọa độ (0,0) trước khi scale và crop cam trước vừa khít khung PIP
        let normalizedFront = frontCI.transformed(by: CGAffineTransform(translationX: -fExtent.minX, y: -fExtent.minY))
        let scaleX = pipWidth / fExtent.width
        let scaleY = pipHeight / fExtent.height
        let scale = max(scaleX, scaleY)
        let scaledW = fExtent.width * scale
        let scaledH = fExtent.height * scale
        let offsetX = (pipWidth - scaledW) / 2.0
        let offsetY = (pipHeight - scaledH) / 2.0

        let scaledFront = normalizedFront
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(translationX: offsetX, y: offsetY)))
            .cropped(to: CGRect(x: 0, y: 0, width: pipWidth, height: pipHeight))

        // Bo tròn góc PIP + viền tinh tế dùng cache theo kích thước (chỉ khởi tạo 1 lần thay vì 60 filter/giây!)
        let pipWInt = max(1, Int(pipWidth))
        let pipHInt = max(1, Int(pipHeight))
        let (innerMask, outerBorder) = cachedMasks(width: pipWInt, height: pipHInt)

        let maskedFront: CIImage
        if let mask = innerMask,
           let blendFilter = CIFilter(name: "CIBlendWithAlphaMask") {
            blendFilter.setValue(scaledFront, forKey: kCIInputImageKey)
            blendFilter.setValue(outerBorder ?? CIImage.empty(), forKey: kCIInputBackgroundImageKey)
            blendFilter.setValue(mask, forKey: kCIInputMaskImageKey)
            maskedFront = blendFilter.outputImage ?? scaledFront
        } else {
            maskedFront = scaledFront
        }

        // Đặt PIP vào vị trí mong muốn trên canvas
        let positionedFront = maskedFront.transformed(by: CGAffineTransform(translationX: targetX, y: targetY))

        // Lồng ghép lên trên ảnh nền camera chính
        return positionedFront.composited(over: backCI).cropped(to: CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
    }

    /// Center-crops a CIImage cleanly to `targetAspect` (width / height) anchored at (0, 0) for WYSIWYG 3:4 Dual Cam photo capture.
    public static func cropCenterToAspect(_ image: CIImage, targetAspect: CGFloat) -> CIImage {
        let ext = image.extent
        guard ext.width > 1, ext.height > 1, targetAspect > 0.1 else { return image }
        let currentAspect = ext.width / ext.height
        let cropRect: CGRect
        if abs(currentAspect - targetAspect) < 0.01 {
            cropRect = ext
        } else if currentAspect > targetAspect {
            let newW = round(ext.height * targetAspect)
            let dx = floor((ext.width - newW) * 0.5)
            cropRect = CGRect(x: ext.minX + dx, y: ext.minY, width: newW, height: ext.height)
        } else {
            let newH = round(ext.width / targetAspect)
            let dy = floor((ext.height - newH) * 0.5)
            cropRect = CGRect(x: ext.minX, y: ext.minY + dy, width: ext.width, height: newH)
        }
        return image
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
    }

    private static func cachedMasks(width: Int, height: Int) -> (CIImage?, CIImage?) {
        maskCacheLock.lock()
        if let entry = cachedPIPMask, entry.width == width, entry.height == height {
            maskCacheLock.unlock()
            return (entry.innerMask, entry.outerBorder)
        }
        maskCacheLock.unlock()

        let pipWidth = CGFloat(width)
        let pipHeight = CGFloat(height)
        let cornerRadius: CGFloat = max(14.0, round(pipWidth * 0.065))
        let borderWidth: CGFloat = max(2.0, round(pipWidth * 0.010))
        let innerRect = CGRect(x: borderWidth, y: borderWidth, width: max(1, pipWidth - borderWidth * 2), height: max(1, pipHeight - borderWidth * 2))
        let outerRect = CGRect(x: 0, y: 0, width: pipWidth, height: pipHeight)

        let innerMask = createRoundedRectMask(rect: innerRect, cornerRadius: max(8.0, cornerRadius - borderWidth))
        let outerBorder = createRoundedRectMask(rect: outerRect, cornerRadius: cornerRadius, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.72))

        maskCacheLock.lock()
        cachedPIPMask = CachedPIPMaskEntry(width: width, height: height, innerMask: innerMask, outerBorder: outerBorder)
        maskCacheLock.unlock()
        return (innerMask, outerBorder)
    }

    private static func createRoundedRectMask(rect: CGRect, cornerRadius: CGFloat, color: CIColor = .white) -> CIImage? {
        guard let filter = CIFilter(name: "CIRoundedRectangleGenerator") else { return nil }
        filter.setValue(CIVector(cgRect: rect), forKey: "inputExtent")
        filter.setValue(cornerRadius, forKey: "inputRadius")
        filter.setValue(color, forKey: "inputColor")
        return filter.outputImage
    }
}

// MARK: - Effect Video Asset Recorder (Horizon Lock 360°, Simulated Ultra-Wide 0.5x, Film Presets)
public final class EffectVideoAssetRecorder: @unchecked Sendable {
    public static let shared = EffectVideoAssetRecorder()

    private let recordQueue = DispatchQueue(label: "com.alignai.camera.effectRecordQueue", qos: .userInitiated)
    private let writerAppendQueue = DispatchQueue(label: "com.alignai.camera.effectWriterAppendQueue", qos: .userInitiated)
    private let inflightSemaphore = DispatchSemaphore(value: 2)
    private let inflightGroup = DispatchGroup()
    private lazy var videoCommandQueue: MTLCommandQueue? = UnifiedMetalColorEngine.shared.device?.makeCommandQueue()
    private var scratchBGRATexture: MTLTexture?
    private var hasCreatedCIContext = false
    private lazy var ciContext: CIContext = {
        hasCreatedCIContext = true
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .priorityRequestLow: false,
            .cacheIntermediates: false
        ]
        if let mtlDevice = UnifiedMetalColorEngine.shared.device {
            return CIContext(mtlDevice: mtlDevice, options: options)
        }
        return CIContext(options: options)
    }()

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var videoAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?

    private var currentOutputURL: URL?
    private var isRecordingInternal = false
    private var sessionStartTime: CMTime?
    private var lastVideoPTS: CMTime?
    private var lastSubmittedPTS: CMTime?
    private var recordedFrameCount: Int = 0
    private var activeTargetDimensions = CMVideoDimensions(width: 1080, height: 1920)
    private var activeTargetFPS: Double = 30.0
    private var activeOutputPixelFormat: OSType = kCVPixelFormatType_32BGRA
    private var pixelBufferPool: CVPixelBufferPool?
    private var frameSeedCounter: UInt32 = 0

    private let stateLock = NSLock()
    public var isHorizonLock: Bool = false
    public var isSimulatedUW: Bool = false
    public var simulatedFactor: CGFloat = 0.5
    public var filmPreset: FilmPreset? = nil
    public var filmIntensity: Float = 1.0
    public var aiColorParams: AIColorParameters? = nil

    public var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isRecordingInternal
    }

    public init() {}

    /// Computes bitrate appropriate for resolution, frame rate, and codec so 4K 60fps retains full detail without VideoToolbox stalls.
    public static func recommendedBitrate(width: Int, height: Int, fps: Double, codec: VideoCodec) -> Int {
        let is4K = (width >= 2160 || height >= 2160)
        let isHighFPS = fps >= 45.0
        switch (is4K, isHighFPS, codec == .hevc) {
        case (true, true, true):   return 52_000_000
        case (true, true, false):  return 68_000_000
        case (true, false, true):  return 36_000_000
        case (true, false, false): return 48_000_000
        case (false, true, true):  return 20_000_000
        case (false, true, false): return 26_000_000
        case (false, false, true): return 14_000_000
        case (false, false, false): return 18_000_000
        }
    }

    // MARK: - Start Recording
    public func startRecording(
        outputURL: URL,
        dimensions: CMVideoDimensions = CMVideoDimensions(width: 1080, height: 1920),
        fps: Double = 30.0,
        codec: VideoCodec = .hevc,
        completion: @escaping (Bool) -> Void
    ) {
        recordQueue.async { [weak self] in
            guard let self else {
                completion(false)
                return
            }

            self.stateLock.lock()
            if self.isRecordingInternal {
                self.stateLock.unlock()
                completion(false)
                return
            }
            self.sessionStartTime = nil
            self.lastVideoPTS = nil
            self.lastSubmittedPTS = nil
            self.recordedFrameCount = 0
            self.frameSeedCounter = 0
            self.currentOutputURL = outputURL
            self.activeTargetDimensions = dimensions
            self.activeTargetFPS = max(1.0, fps.isFinite ? fps : 30.0)
            self.stateLock.unlock()

            if FileManager.default.fileExists(atPath: outputURL.path) {
                try? FileManager.default.removeItem(at: outputURL)
            }

            do {
                let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
                let width = max(2, Int(dimensions.width) & ~1)
                let height = max(2, Int(dimensions.height) & ~1)
                let safeFPS = max(1, Int(round(self.activeTargetFPS)))

                let canHEVC = writer.canApply(outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc], forMediaType: .video)
                let videoCodecType: AVVideoCodecType = (codec == .hevc && canHEVC) ? .hevc : .h264
                let effectiveCodec: VideoCodec = (videoCodecType == .hevc) ? .hevc : .h264
                let bitrate = Self.recommendedBitrate(width: width, height: height, fps: self.activeTargetFPS, codec: effectiveCodec)
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: videoCodecType,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoColorPropertiesKey: [
                        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                    ],
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: bitrate,
                        AVVideoExpectedSourceFrameRateKey: safeFPS,
                        AVVideoMaxKeyFrameIntervalKey: safeFPS,
                        AVVideoAllowFrameReorderingKey: false
                    ]
                ]

                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true

                // Native NV12 (420v) output uses 2.67x less RAM & zero VideoToolbox BGRA->YUV conversion stall at 4K 60fps
                let useYUVOutput = UnifiedMetalColorEngine.shared.isVideoYUVOutputReady && self.videoCommandQueue != nil
                let pixelFormat: OSType = useYUVOutput ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
                let sourcePixelBufferAttributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat),
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ]
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: vInput,
                    sourcePixelBufferAttributes: sourcePixelBufferAttributes
                )

                guard writer.canAdd(vInput) else {
                    CameraLogger.error("EffectVideoAssetRecorder: Khong the add video input", category: .capture)
                    completion(false)
                    return
                }
                writer.add(vInput)

                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 44100.0,
                    AVEncoderBitRateKey: 128000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true

                let resolvedAudioInput: AVAssetWriterInput?
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    resolvedAudioInput = aInput
                } else {
                    resolvedAudioInput = nil
                }

                guard writer.startWriting() else {
                    CameraLogger.error("EffectVideoAssetRecorder: startWriting that bai: \(String(describing: writer.error))", category: .capture)
                    completion(false)
                    return
                }

                self.writerAppendQueue.sync {
                    self.assetWriter = writer
                    self.videoInput = vInput
                    self.videoAdaptor = adaptor
                    self.audioInput = resolvedAudioInput
                    self.sessionStartTime = nil
                    self.lastVideoPTS = nil
                    self.recordedFrameCount = 0
                    self.activeOutputPixelFormat = pixelFormat
                }

                self.stateLock.lock()
                self.isRecordingInternal = true
                self.stateLock.unlock()

                CameraLogger.success("EffectVideoAssetRecorder: Bat dau ghi \(width)x\(height) @ \(safeFPS)fps (\(useYUVOutput ? "Metal-420v" : "CI-BGRA"), \(bitrate / 1_000_000)Mbps) tai \(outputURL.lastPathComponent)", category: .capture)
                completion(true)
            } catch {
                CameraLogger.error("EffectVideoAssetRecorder: Khoi tao AVAssetWriter that bai", error: error, category: .capture)
                completion(false)
            }
        }
    }

    // MARK: - Append Video Pixel Buffer (Pipelined Zero-Copy Metal 4K 60fps Path + CI Fallback)
    public func appendVideoPixelBuffer(_ videoBuffer: CVPixelBuffer, pts: CMTime) {
        guard isRecording else { return }

        // Non-blocking 2-frame inflight pipeline: overlaps GPU shading of frame N+1 with VideoToolbox encoding of frame N
        // so 4K 60fps never collapses to 30fps while capping peak memory strictly to 2 frames.
        guard inflightSemaphore.wait(timeout: .now()) == .success else { return }

        let sem = self.inflightSemaphore
        let grp = self.inflightGroup
        grp.enter()
        recordQueue.async { [weak self] in
            var handedOffToGPU = false
            defer {
                if !handedOffToGPU {
                    sem.signal()
                    grp.leave()
                }
            }
            guard let self else { return }

            self.stateLock.lock()
            let recordingNow = self.isRecordingInternal
            if !recordingNow {
                self.stateLock.unlock()
                return
            }
            if let lastSub = self.lastSubmittedPTS, pts <= lastSub {
                self.stateLock.unlock()
                return
            }
            self.lastSubmittedPTS = pts
            let isHL = self.isHorizonLock
            let simUW = self.isSimulatedUW
            let simFactor = self.simulatedFactor
            let preset = self.filmPreset
            let intensity = self.filmIntensity
            let aiParams = self.aiColorParams
            let targetDims = self.activeTargetDimensions
            let outFmt = self.activeOutputPixelFormat
            self.frameSeedCounter &+= 1
            let frameSeed = Float(self.frameSeedCounter % 997) * 0.0137
            self.stateLock.unlock()

            let writerState: (AVAssetWriter, AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor)? = self.writerAppendQueue.sync {
                guard let w = self.assetWriter, let vi = self.videoInput, let ad = self.videoAdaptor else { return nil }
                return (w, vi, ad)
            }
            guard let (writer, vInput, adaptor) = writerState else { return }
            guard writer.status == .writing, vInput.isReadyForMoreMediaData else { return }

            var targetBuffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool ?? self.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &targetBuffer)
            }
            let outW = max(2, Int(targetDims.width) & ~1)
            let outH = max(2, Int(targetDims.height) & ~1)
            if targetBuffer == nil {
                let attrs: [CFString: Any] = [
                    kCVPixelBufferPixelFormatTypeKey: Int(outFmt),
                    kCVPixelBufferWidthKey: outW,
                    kCVPixelBufferHeightKey: outH,
                    kCVPixelBufferMetalCompatibilityKey: true,
                    kCVPixelBufferIOSurfacePropertiesKey: [:]
                ]
                CVPixelBufferCreate(kCFAllocatorDefault, outW, outH, outFmt, attrs as CFDictionary, &targetBuffer)
            }
            guard let outBuffer = targetBuffer else { return }

            // Fast Path: Single-Pass Direct Metal Compute (Zero CoreImage, Zero CPU Copy, < 2ms @ 4K on Apple Silicon)
            if UnifiedMetalColorEngine.shared.isReady,
               let cmdQueue = self.videoCommandQueue,
               let cmdBuffer = cmdQueue.makeCommandBuffer() {
                var renderParams = UnifiedColorRenderParams()
                let effectivePreset = preset ?? .standard
                let hasRealFilm = effectivePreset != .standard && effectivePreset != .proColorGrade && effectivePreset != .aiFullAuto && intensity > 0.002
                renderParams.preset = effectivePreset
                renderParams.isFilmActive = hasRealFilm
                renderParams.filmIntensity = intensity
                renderParams.softwareWB = FilmFilterEngine.shared.activeSoftwareWhiteBalance
                renderParams.filmTuning = FilmFilterEngine.shared.activeFilmTuning
                renderParams.photographicStyle = FilmFilterEngine.shared.activePhotographicStyle
                renderParams.lightLeak = FilmFilterEngine.shared.activeLightLeak
                renderParams.setAIParameters(aiParams)
                renderParams.isVideoAspectFit = false
                renderParams.simulatedUltraWideFactor = simUW ? Float(simFactor) : 1.0
                renderParams.isHorizonLock = isHL
                if isHL {
                    let motion = HorizonLock360Engine.shared.currentRenderParams(
                        srcWidth: CVPixelBufferGetWidth(videoBuffer),
                        srcHeight: CVPixelBufferGetHeight(videoBuffer),
                        dstWidth: outW,
                        dstHeight: outH,
                        isVideoAspectFit: false
                    )
                    renderParams.horizonRoll = motion.rollRadians
                    renderParams.horizonZoom = motion.zoomScale
                    renderParams.horizonShakeX = motion.shakeNormX
                    renderParams.horizonShakeY = motion.shakeNormY
                }
                renderParams.frameSeed = frameSeed

                if UnifiedMetalColorEngine.shared.encodeVideoFrame(
                    inputPixelBuffer: videoBuffer,
                    outputPixelBuffer: outBuffer,
                    commandBuffer: cmdBuffer,
                    params: renderParams,
                    scratchBGRATexture: &self.scratchBGRATexture
                ) {
                    handedOffToGPU = true
                    cmdBuffer.addCompletedHandler { [weak self] cb in
                        _ = videoBuffer
                        guard let self else {
                            sem.signal()
                            grp.leave()
                            return
                        }
                        self.writerAppendQueue.async {
                            defer {
                                sem.signal()
                                grp.leave()
                            }
                            guard cb.status == .completed,
                                  let w = self.assetWriter,
                                  let vi = self.videoInput,
                                  let ad = self.videoAdaptor,
                                  w.status == .writing else { return }
                            if self.sessionStartTime == nil {
                                self.sessionStartTime = pts
                                w.startSession(atSourceTime: pts)
                            }
                            if let last = self.lastVideoPTS, pts <= last { return }
                            guard vi.isReadyForMoreMediaData else { return }
                            if ad.append(outBuffer, withPresentationTime: pts) {
                                self.lastVideoPTS = pts
                                self.recordedFrameCount += 1
                            }
                        }
                    }
                    cmdBuffer.commit()
                    return
                }
            }

            // Fallback Path (only if Metal compute is unavailable on legacy/simulator hardware)
            let outWidth = CVPixelBufferGetWidth(outBuffer)
            let outHeight = CVPixelBufferGetHeight(outBuffer)
            guard outWidth > 0, outHeight > 0 else { return }

            let rawCI = CIImage(cvPixelBuffer: videoBuffer)
            let bExt = rawCI.extent
            guard bExt.width > 0, bExt.height > 0 else { return }

            let targetSize = CGSize(width: CGFloat(outWidth), height: CGFloat(outHeight))
            let sx = targetSize.width / bExt.width
            let sy = targetSize.height / bExt.height
            let scale = max(sx, sy)

            var frameCI: CIImage
            if isHL {
                let motionParams = HorizonLock360Engine.shared.currentRenderParams(
                    srcWidth: Int(bExt.width),
                    srcHeight: Int(bExt.height),
                    dstWidth: outWidth,
                    dstHeight: outHeight,
                    isVideoAspectFit: false
                )
                let rollAngle = CGFloat(-motionParams.rollRadians)
                let zoomFactor = CGFloat(motionParams.zoomScale)
                let totalScale = scale * zoomFactor
                let shakeOffsetX = CGFloat(motionParams.shakeNormX) * targetSize.width
                let shakeOffsetY = CGFloat(motionParams.shakeNormY) * targetSize.height

                let horizonTransform = CGAffineTransform(translationX: -bExt.midX, y: -bExt.midY)
                    .concatenating(CGAffineTransform(rotationAngle: rollAngle))
                    .concatenating(CGAffineTransform(scaleX: totalScale, y: totalScale))
                    .concatenating(CGAffineTransform(translationX: (targetSize.width / 2.0) + shakeOffsetX,
                                                     y: (targetSize.height / 2.0) + shakeOffsetY))
                let transformed = rawCI.transformed(by: horizonTransform)
                let bgBlack = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: targetSize))
                frameCI = transformed.composited(over: bgBlack).cropped(to: CGRect(origin: .zero, size: targetSize))
            } else {
                let ox = (targetSize.width - bExt.width * scale) / 2.0
                let oy = (targetSize.height - bExt.height * scale) / 2.0
                let transform = CGAffineTransform(translationX: -bExt.minX, y: -bExt.minY)
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: ox, y: oy))
                frameCI = rawCI.transformed(by: transform).cropped(to: CGRect(origin: .zero, size: targetSize))
            }

            if simUW {
                frameCI = UltraWideWarpEngine.live.applySimulatedUltraWide(to: frameCI, factor: simFactor)
            }

            if let p = preset, p != .standard {
                var filtered = FilmFilterEngine.shared.applyPreset(to: frameCI, preset: p, intensity: intensity, isRealtimePreview: true) ?? frameCI
                if let ai = aiParams {
                    filtered = FilmFilterEngine.shared.applyAIColorParameters(to: filtered, params: ai) ?? filtered
                }
                frameCI = filtered
            }

            self.ciContext.render(frameCI, to: outBuffer)
            self.writerAppendQueue.sync {
                guard let w = self.assetWriter, let vi = self.videoInput, let ad = self.videoAdaptor, w.status == .writing else { return }
                if self.sessionStartTime == nil {
                    self.sessionStartTime = pts
                    w.startSession(atSourceTime: pts)
                }
                if let last = self.lastVideoPTS, pts <= last { return }
                if vi.isReadyForMoreMediaData, ad.append(outBuffer, withPresentationTime: pts) {
                    self.lastVideoPTS = pts
                    self.recordedFrameCount += 1
                }
            }
        }
    }

    // MARK: - Append Audio Buffer
    public func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording else { return }

        writerAppendQueue.async { [weak self] in
            guard let self, let writer = self.assetWriter, let aInput = self.audioInput else { return }
            guard writer.status == .writing, aInput.isReadyForMoreMediaData else { return }
            guard self.sessionStartTime != nil else { return }
            aInput.append(sampleBuffer)
        }
    }

    // MARK: - Stop Recording
    public func stopRecording(completion: @escaping (URL?, Error?) -> Void) {
        stateLock.lock()
        guard isRecordingInternal else {
            stateLock.unlock()
            completion(nil, nil)
            return
        }
        isRecordingInternal = false
        let outURL = currentOutputURL
        stateLock.unlock()

        recordQueue.async { [weak self] in
            guard let self else {
                completion(nil, nil)
                return
            }
            // Wait cleanly for all <= 2 in-flight GPU frames to finish rendering & appending in strict FIFO order
            self.inflightGroup.wait()
            self.scratchBGRATexture = nil
            UnifiedMetalColorEngine.shared.flushVideoCaches()

            self.writerAppendQueue.async { [weak self] in
                guard let self else {
                    completion(nil, nil)
                    return
                }
                guard let writer = self.assetWriter else {
                    completion(nil, nil)
                    return
                }

                let hasSessionStarted = self.sessionStartTime != nil
                let totalFrames = self.recordedFrameCount
                let startPTS = self.sessionStartTime
                let endPTS = self.lastVideoPTS
                let dims = self.activeTargetDimensions

                guard hasSessionStarted else {
                    writer.cancelWriting()
                    self.assetWriter = nil
                    self.videoInput = nil
                    self.videoAdaptor = nil
                    self.audioInput = nil
                    self.sessionStartTime = nil
                    self.lastVideoPTS = nil
                    self.lastSubmittedPTS = nil
                    self.currentOutputURL = nil
                    self.recordQueue.async {
                        if self.hasCreatedCIContext { self.ciContext.clearCaches() }
                    }
                    completion(nil, nil)
                    return
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()

                // Detach writer references synchronously on writerAppendQueue before async finishWriting
                // so a subsequent startRecording() cannot have its new writer wiped by this completion.
                self.assetWriter = nil
                self.videoInput = nil
                self.videoAdaptor = nil
                self.audioInput = nil
                self.sessionStartTime = nil
                self.lastVideoPTS = nil
                self.recordedFrameCount = 0
                self.stateLock.lock()
                self.lastSubmittedPTS = nil
                self.currentOutputURL = nil
                self.stateLock.unlock()

                writer.finishWriting { [weak self] in
                    if let self {
                        self.recordQueue.async { [weak self] in
                            guard let self, self.hasCreatedCIContext, !self.isRecording else { return }
                            self.ciContext.clearCaches()
                        }
                    }

                    if writer.status == .failed {
                        CameraLogger.error("EffectVideoAssetRecorder: Ghi video that bai: \(String(describing: writer.error))", category: .capture)
                        completion(nil, writer.error)
                    } else {
                        let durSec: Double
                        if let s = startPTS, let e = endPTS {
                            durSec = max(0.01, CMTimeGetSeconds(CMTimeSubtract(e, s)))
                        } else {
                            durSec = 0.01
                        }
                        let avgFPS = Double(max(0, totalFrames - 1)) / durSec
                        CameraLogger.success("EffectVideoAssetRecorder: Da xuat video Effect \(dims.width)x\(dims.height) @ \(String(format: "%.1f", avgFPS))fps (\(totalFrames) frames): \(outURL?.path ?? "")", category: .capture)
                        completion(outURL, nil)
                    }
                }
            }
        }
    }

    public func clearCaches() {
        recordQueue.async { [weak self] in
            guard let self, !self.isRecording else { return }
            self.scratchBGRATexture = nil
            UnifiedMetalColorEngine.shared.flushVideoCaches()
            if self.hasCreatedCIContext {
                self.ciContext.clearCaches()
            }
        }
    }
}

