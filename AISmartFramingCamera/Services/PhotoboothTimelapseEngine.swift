import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import CoreVideo
import ImageIO
import UIKit

/// Bộ ghi khung hình hậu trường tốc độ cao (~18 FPS, độ nét 460px, bộ đệm 120 khung/ô + hỗ trợ khóa theo `takeID: UUID`)
/// để tạo Video Photobooth 30 FPS (1.25x · 1.5x · 2x · Boomerang) siêu mượt, không giữ `CVPixelBuffer` của camera qua hàng đợi async và không chạm vào CameraService bị khóa.
public final class PhotoboothTimelapseRecorder: @unchecked Sendable {
    public static let shared = PhotoboothTimelapseRecorder()

    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "com.alignai.photobooth.timelapse.capture", qos: .userInitiated)
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true,
        .cacheIntermediates: false
    ])

    private var framesBySlot: [Int: [PhotoboothTimelapseClipFrame]] = [:]
    private var framesByTakeID: [UUID: [PhotoboothTimelapseClipFrame]] = [:]
    private var maxFramesPerSlot: Int = 120
    private var lastCaptureTime: CFTimeInterval = 0
    private var isSamplingBusy: Bool = false
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.trimForMemoryWarning()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func resetAll() {
        lock.withLock {
            framesBySlot.removeAll()
            framesByTakeID.removeAll()
            lastCaptureTime = 0
        }
        workQueue.async { [weak self] in
            self?.ciContext.clearCaches()
        }
    }

    public func clearSlot(_ slotIndex: Int) {
        lock.withLock {
            framesBySlot[slotIndex] = []
        }
    }

    public func clearTake(_ id: UUID) {
        lock.withLock {
            _ = framesByTakeID.removeValue(forKey: id)
        }
    }

    /// Giảm một nửa mật độ khung hình đệm khi hệ thống cảnh báo RAM thấp (luôn giữ khung đầu & cuối mượt mà).
    public func trimForMemoryWarning() {
        lock.withLock {
            for (slot, frames) in framesBySlot where frames.count > 12 {
                framesBySlot[slot] = Self.thinFramesByHalf(frames)
            }
            for (takeID, frames) in framesByTakeID where frames.count > 12 {
                framesByTakeID[takeID] = Self.thinFramesByHalf(frames)
            }
        }
        workQueue.async { [weak self] in
            self?.ciContext.clearCaches()
        }
    }

    private static func thinFramesByHalf(_ frames: [PhotoboothTimelapseClipFrame]) -> [PhotoboothTimelapseClipFrame] {
        guard frames.count > 2 else { return frames }
        var kept: [PhotoboothTimelapseClipFrame] = []
        kept.reserveCapacity((frames.count / 2) + 2)
        for idx in frames.indices {
            if idx == 0 || idx == frames.count - 1 || idx % 2 == 0 {
                kept.append(frames[idx])
            }
        }
        return kept
    }

    public func totalRecordedFrameCount() -> Int {
        lock.withLock {
            let slotTotal = framesBySlot.values.reduce(0) { $0 + $1.count }
            let takeTotal = framesByTakeID.values.reduce(0) { $0 + $1.count }
            return max(slotTotal, takeTotal)
        }
    }

    public func snapshotFramesBySlot() -> [Int: [PhotoboothTimelapseClipFrame]] {
        lock.withLock { framesBySlot }
    }

    /// Lấy bản sao khung hình đã ghi theo danh sách `takeID` đang gán vào từng ô (tự động fallback sang `slotIndex` nếu chưa có clip theo `takeID`).
    public func snapshotFrames(for takeIDs: [UUID?]) -> [Int: [PhotoboothTimelapseClipFrame]] {
        lock.withLock {
            var resolved: [Int: [PhotoboothTimelapseClipFrame]] = [:]
            for (slotIdx, takeID) in takeIDs.enumerated() {
                if let takeID, let takeFrames = framesByTakeID[takeID], !takeFrames.isEmpty {
                    resolved[slotIdx] = takeFrames
                } else if let slotFrames = framesBySlot[slotIdx], !slotFrames.isEmpty {
                    resolved[slotIdx] = slotFrames
                }
            }
            return resolved
        }
    }

    public func snapshotDecodedImagesBySlot() -> [Int: [CGImage]] {
        // Không giữ mảng CGImage RGBA chưa nén trong RAM; exporter giải mã từng khung theo nhu cầu từ JPEG chất lượng cao.
        [:]
    }

    /// Ghi khung hình gắn trực tiếp với `takeID: UUID` cho luồng chọn ảnh sau chụp (Take Pool).
    public func recordFrame(
        takeID: UUID,
        pixelBuffer: CVPixelBuffer,
        slotIndex: Int = 0,
        activeFilmPreset: FilmPreset = .standard,
        filmIntensity: Float = 1.0,
        isFilmActive: Bool = false,
        photographicStyle: PhotographicStyleState? = nil
    ) {
        samplePixelBufferIfDue(
            pixelBuffer,
            slotIndex: slotIndex,
            activeFilmPreset: activeFilmPreset,
            filmIntensity: filmIntensity,
            isFilmActive: isFilmActive,
            takeID: takeID,
            photographicStyle: photographicStyle
        )
    }

    /// Lấy mẫu 1 khung từ `CVPixelBuffer` đang phát live (throttle >= 55ms ~18 FPS).
    /// Sao chép `CVPixelBuffer` đồng bộ trước khi đẩy sang `workQueue` để trả buffer về pool AVFoundation tức thì (không bao giờ giữ buffer camera qua async).
    public func samplePixelBufferIfDue(
        _ pixelBuffer: CVPixelBuffer,
        slotIndex: Int,
        activeFilmPreset: FilmPreset,
        filmIntensity: Float,
        isFilmActive: Bool,
        takeID: UUID? = nil,
        photographicStyle: PhotographicStyleState? = nil,
        orientation: PhotoboothPhysicalOrientation = .portrait
    ) {
        let now = CACurrentMediaTime()
        let shouldProceed: Bool = lock.withLock {
            if isSamplingBusy || (now - lastCaptureTime) < 0.055 {
                return false
            }
            lastCaptureTime = now
            isSamplingBusy = true
            return true
        }
        guard shouldProceed else { return }

        // Chụp snapshot PhotographicStyle trước khi rời luồng gọi (không đọc shared state không đồng bộ trong workQueue)
        let resolvedPhotoStyle = photographicStyle ?? FilmFilterEngine.shared.activePhotographicStyle

        // Sao chép byte thô sang CVPixelBuffer độc lập đồng bộ (<1ms) để giải phóng ngay CVPixelBuffer gốc của AVFoundation
        guard let ownedCopy = Self.clonePixelBufferSynchronously(pixelBuffer) else {
            lock.withLock { isSamplingBusy = false }
            return
        }

        struct OwnedPixelBufferBox: @unchecked Sendable {
            let buffer: CVPixelBuffer
        }
        let box = OwnedPixelBufferBox(buffer: ownedCopy)

        workQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock { self.isSamplingBusy = false }
            }

            autoreleasepool {
                var ci = CIImage(cvPixelBuffer: box.buffer)
                if orientation != .portrait {
                    ci = ci.oriented(orientation.visionOrientationFromPortraitBuffer)
                }
                let extent = ci.extent
                guard extent.width > 32, extent.height > 32 else { return }

                let targetMaxW: CGFloat = 460.0
                if extent.width > targetMaxW {
                    let s = targetMaxW / extent.width
                    ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
                }

                // Chỉ chạy filter khi người dùng thật sự bật màu phim hoặc Photographic Style
                if isFilmActive && activeFilmPreset != .standard {
                    if let graded = FilmFilterEngine.shared.applyPreset(
                        to: ci,
                        preset: activeFilmPreset,
                        intensity: filmIntensity,
                        isRealtimePreview: true
                    ) {
                        ci = graded
                    }
                } else if !resolvedPhotoStyle.isIdentity {
                    ci = FilmFilterEngine.shared.applyPhotographicStyle(
                        to: ci,
                        style: resolvedPhotoStyle
                    )
                }

                guard let cg = self.ciContext.createCGImage(ci, from: ci.extent.integral),
                      let jpegData = Self.encodeFastJPEG(cg, quality: 0.88),
                      !jpegData.isEmpty else { return }

                let clipFrame = PhotoboothTimelapseClipFrame(
                    slotIndex: slotIndex,
                    timestamp: now,
                    jpegData: jpegData,
                    takeID: takeID
                )

                self.lock.withLock {
                    var arr = self.framesBySlot[slotIndex] ?? []
                    arr.append(clipFrame)
                    if arr.count > self.maxFramesPerSlot {
                        arr.removeFirst(arr.count - self.maxFramesPerSlot)
                    }
                    self.framesBySlot[slotIndex] = arr

                    if let takeID {
                        var takeArr = self.framesByTakeID[takeID] ?? []
                        takeArr.append(clipFrame)
                        if takeArr.count > self.maxFramesPerSlot {
                            takeArr.removeFirst(takeArr.count - self.maxFramesPerSlot)
                        }
                        self.framesByTakeID[takeID] = takeArr
                    }
                }
            }
        }
    }

    /// Sao chép nhanh (<1ms) `CVPixelBuffer` của camera (hỗ trợ cả planar YUV420 và single-plane BGRA) để không giữ buffer của AVFoundation qua hàng đợi async.
    private static func clonePixelBufferSynchronously(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let format = CVPixelBufferGetPixelFormatType(source)
        guard width > 32, height > 32 else { return nil }

        var copyOut: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs, &copyOut) == kCVReturnSuccess,
              let dst = copyOut else { return nil }

        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(dst, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }

        let planeCount = CVPixelBufferGetPlaneCount(source)
        if planeCount > 0 {
            for plane in 0..<planeCount {
                guard let srcBase = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                      let dstBase = CVPixelBufferGetBaseAddressOfPlane(dst, plane) else { return nil }
                let srcBpr = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                let dstBpr = CVPixelBufferGetBytesPerRowOfPlane(dst, plane)
                let planeH = CVPixelBufferGetHeightOfPlane(source, plane)
                let copyBytes = min(srcBpr, dstBpr)
                if srcBpr == dstBpr {
                    memcpy(dstBase, srcBase, srcBpr * planeH)
                } else {
                    for row in 0..<planeH {
                        memcpy(dstBase.advanced(by: row * dstBpr), srcBase.advanced(by: row * srcBpr), copyBytes)
                    }
                }
            }
        } else {
            guard let srcBase = CVPixelBufferGetBaseAddress(source),
                  let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }
            let srcBpr = CVPixelBufferGetBytesPerRow(source)
            let dstBpr = CVPixelBufferGetBytesPerRow(dst)
            let copyBytes = min(srcBpr, dstBpr)
            if srcBpr == dstBpr {
                memcpy(dstBase, srcBase, srcBpr * height)
            } else {
                for row in 0..<height {
                    memcpy(dstBase.advanced(by: row * dstBpr), srcBase.advanced(by: row * srcBpr), copyBytes)
                }
            }
        }
        return dst
    }

    private static func encodeFastJPEG(_ cgImage: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
        }
        return data as Data
    }
}

/// Bộ kết xuất Video Tua Hậu Trường & Boomerang Photobooth chuẩn dọc 9:16 HD sắc nét (720×1280 · 30 FPS · H.264 MP4)
/// hỗ trợ hủy tác vụ có cấu trúc (`Task.checkCancellation`), đồng bộ hoàn toàn lớp khung/viền/chất giấy/bộ màu/căn khung với bản in tĩnh.
public enum PhotoboothTimelapseExporter {
    public enum ExportError: LocalizedError {
        case noPhotosAvailable
        case writerInitializationFailed(String)
        case pixelBufferPoolUnavailable
        case writerFinalizationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noPhotosAvailable:
                return "Cần ít nhất 1 khung ảnh để tạo video."
            case .writerInitializationFailed(let detail):
                return "Không khởi tạo được bộ xuất video MP4: \(detail)"
            case .pixelBufferPoolUnavailable:
                return "Không cấp phát được bộ đệm khung hình video."
            case .writerFinalizationFailed(let detail):
                return "Hoàn tất video thất bại: \(detail)"
            }
        }
    }

    private struct SlotTransform: Sendable {
        let mirrored: Bool
        let cropOffsetX: CGFloat
        let cropOffsetY: CGFloat
        let zoomScale: CGFloat
    }

    private struct RenderJobSnapshot: @unchecked Sendable {
        let layout: PhotoboothLayout
        let slotRectsInStrip: [CGRect]
        let stripCanvasSize: CGSize
        let stripCornerRadiusRatio: CGFloat
        let usesLightInk: Bool
        let backdropTopColor: UIColor
        let backdropBottomColor: UIColor
        let frameBackgroundCG: CGImage
        let frameOverDetailsCG: CGImage?
        let stickersOverlayCG: CGImage?
        let finalSlotCGs: [CGImage?]
        let slotTransforms: [SlotTransform]
        let recordedFramesBySlot: [Int: [PhotoboothTimelapseClipFrame]]
        let preDecodedImagesBySlot: [Int: [CGImage]]
        let colorLook: PhotoboothColorLook
        let colorLookIntensity: Double
        let style: PhotoboothTimelapseStyle
        let speed: PhotoboothTimelapseSpeed
    }

    @MainActor
    public static func exportTimelapseVideo(
        slots: [PhotoboothSlotPhoto?],
        config: PhotoboothStripConfig,
        stickers: [PlacedPhotoboothSticker],
        assetManager: PhotoboothAssetManager,
        recordedFramesBySlot: [Int: [PhotoboothTimelapseClipFrame]],
        style: PhotoboothTimelapseStyle,
        speed: PhotoboothTimelapseSpeed,
        progressHandler: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let filledCount = slots.prefix(config.layout.slotCount).compactMap { $0 }.count
        guard filledCount > 0 else {
            throw ExportError.noPhotosAvailable
        }

        // 720×1280 @ 30 FPS: khớp đồng bộ tần số quét màn hình iPhone 60Hz/120Hz (không giật 3:2 pulldown), giữ nguyên độ nét cao
        let outW: CGFloat = 720
        let outH: CGFloat = 1280
        let stripAspect = config.layout.aspectRatio
        let maxStripW = outW * 0.82
        let maxStripH = outH * 0.87
        let stripW = min(maxStripW, maxStripH * stripAspect)
        let stripH = stripW / max(0.2, stripAspect)
        let stripRenderSize = CGSize(width: round(stripW), height: round(stripH))
        let slotRects = config.layout.slotRects(in: stripRenderSize, marginScale: config.marginScale)

        guard let frameBgCG = PhotoboothStripRenderer.renderFrameBackgroundAndFooter(
            config: config,
            assetManager: assetManager,
            canvasSize: stripRenderSize
        ) else {
            throw ExportError.writerInitializationFailed("Không vẽ được khung nền Photobooth.")
        }

        let frameOverDetailsCG = PhotoboothStripRenderer.renderFrameOverDetailsOverlay(
            config: config,
            canvasSize: stripRenderSize,
            assetManager: assetManager
        )

        let stickersCG = PhotoboothStripRenderer.renderStickersOverlay(
            stickers: stickers,
            assetManager: assetManager,
            canvasSize: stripRenderSize
        )

        let swatchCols = config.frameStyle.swatchColors
        let topUI = swatchCols.first.map { UIColor($0) } ?? UIColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1.0)
        let botUI = swatchCols.last.map { UIColor($0) } ?? UIColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.0)

        let slotCount = config.layout.slotCount
        var finalCGs: [CGImage?] = Array(repeating: nil, count: slotCount)
        var transforms: [SlotTransform] = Array(
            repeating: SlotTransform(mirrored: false, cropOffsetX: 0, cropOffsetY: 0, zoomScale: 1.0),
            count: slotCount
        )
        var takeIDs: [UUID?] = Array(repeating: nil, count: slotCount)

        for i in 0..<slotCount {
            if i < slots.count, let s = slots[i] {
                finalCGs[i] = s.displayImage
                transforms[i] = SlotTransform(
                    mirrored: s.isMirrored,
                    cropOffsetX: s.cropOffsetX,
                    cropOffsetY: s.cropOffsetY,
                    zoomScale: s.zoomScale
                )
                takeIDs[i] = s.takeID
            }
        }

        // Hợp nhất clip theo `takeID` (ưu tiên cho luồng Take Pool) với `recordedFramesBySlot` được truyền vào
        let takeResolvedFrames = PhotoboothTimelapseRecorder.shared.snapshotFrames(for: takeIDs)
        var mergedFramesBySlot = recordedFramesBySlot
        for i in 0..<slotCount {
            let existingEmpty = (mergedFramesBySlot[i]?.isEmpty ?? true)
            if existingEmpty || takeIDs[i] != nil,
               let takeFrames = takeResolvedFrames[i],
               !takeFrames.isEmpty {
                mergedFramesBySlot[i] = takeFrames
            }
        }

        let preDecoded = PhotoboothTimelapseRecorder.shared.snapshotDecodedImagesBySlot()

        let snapshot = RenderJobSnapshot(
            layout: config.layout,
            slotRectsInStrip: slotRects,
            stripCanvasSize: stripRenderSize,
            stripCornerRadiusRatio: config.slotCornerRadiusRatio,
            usesLightInk: config.frameStyle.usesLightInk,
            backdropTopColor: darkenedBackdropColor(topUI),
            backdropBottomColor: darkenedBackdropColor(botUI),
            frameBackgroundCG: frameBgCG,
            frameOverDetailsCG: frameOverDetailsCG,
            stickersOverlayCG: stickersCG,
            finalSlotCGs: finalCGs,
            slotTransforms: transforms,
            recordedFramesBySlot: mergedFramesBySlot,
            preDecodedImagesBySlot: preDecoded,
            colorLook: config.colorLook,
            colorLookIntensity: config.colorLookIntensity,
            style: style,
            speed: speed
        )

        // Sử dụng withTaskCancellationHandler để khi người dùng chuyển nhanh Style/Speed, tác vụ xuất AVAssetWriter cũ bị hủy tức thì và dọn sạch file tạm
        let workerTask = Task.detached(priority: .userInitiated) {
            try await renderMP4OffMainThread(
                snapshot: snapshot,
                outW: Int(outW),
                outH: Int(outH),
                progressHandler: progressHandler
            )
        }
        return try await withTaskCancellationHandler {
            try await workerTask.value
        } onCancel: {
            workerTask.cancel()
        }
    }

    private static func darkenedBackdropColor(_ color: UIColor) -> UIColor {
        var r: CGFloat = 0.1, g: CGFloat = 0.1, b: CGFloat = 0.12, a: CGFloat = 1.0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: 0.04 + r * 0.22, green: 0.04 + g * 0.22, blue: 0.05 + b * 0.22, alpha: 1.0)
    }

    // MARK: - Hardware H.264 MP4 Rendering (Off-Main-Thread, Cancellable, 30 FPS Smooth Interpolation + Boomerang)

    private static func renderMP4OffMainThread(
        snapshot: RenderJobSnapshot,
        outW: Int,
        outH: Int,
        progressHandler: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlignAI_BoothTimelapse_\(UUID().uuidString.prefix(8)).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
        } catch {
            throw ExportError.writerInitializationFailed(error.localizedDescription)
        }

        let fps: Int32 = 30
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_800_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outW,
            kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pixelAttrs)

        guard writer.canAdd(input) else {
            throw ExportError.writerInitializationFailed("Không gắn được track video vào AVAssetWriter.")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw ExportError.writerInitializationFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        var didCompleteSuccessfully = false
        defer {
            if !didCompleteSuccessfully {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                try? FileManager.default.removeItem(at: outputURL)
            }
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw ExportError.pixelBufferPoolUnavailable
        }

        let slotCount = snapshot.layout.slotCount
        let maxSlotRenderSide: CGFloat = {
            if snapshot.style == .btsReelsReveal {
                return CGFloat(outH)
            }
            let maxRectSide = snapshot.slotRectsInStrip.reduce(CGFloat(280)) { acc, r in
                max(acc, max(r.width, r.height))
            }
            return min(CGFloat(outH), max(360, maxRectSide * 1.45))
        }()

        // Tiền thu nhỏ ảnh chụp gốc & áp bộ màu 1 lần duy nhất
        let shouldGrade = (snapshot.colorLook != .original && snapshot.colorLookIntensity > 0.005)
        var preScaledFinalCGs: [CGImage?] = Array(repeating: nil, count: slotCount)
        for idx in 0..<slotCount {
            try Task.checkCancellation()
            if let raw = snapshot.finalSlotCGs[idx] {
                let scaled = prescaleCGImageIfNeeded(raw, maxSide: maxSlotRenderSide)
                preScaledFinalCGs[idx] = shouldGrade
                    ? PhotoboothColorGradingEngine.apply(look: snapshot.colorLook, intensity: snapshot.colorLookIntensity, to: scaled)
                    : scaled
            }
        }

        // Giải mã theo nhu cầu (cache trượt tối đa 2 khung/ô) để giữ đỉnh RAM thấp ngay cả với 8 ô × 120 khung
        final class LazySlotClip {
            private let preDecoded: [CGImage]
            private let jpegFrames: [PhotoboothTimelapseClipFrame]
            private let fallback: CGImage?
            private let colorLook: PhotoboothColorLook
            private let colorLookIntensity: Double
            private var cachedIndexA: Int = -1
            private var cachedImageA: CGImage?
            private var cachedIndexB: Int = -1
            private var cachedImageB: CGImage?

            init(
                preDecoded: [CGImage],
                jpegFrames: [PhotoboothTimelapseClipFrame],
                fallback: CGImage?,
                colorLook: PhotoboothColorLook,
                colorLookIntensity: Double
            ) {
                self.preDecoded = preDecoded
                self.jpegFrames = jpegFrames
                self.fallback = fallback
                self.colorLook = colorLook
                self.colorLookIntensity = colorLookIntensity
            }

            var count: Int {
                if !preDecoded.isEmpty { return preDecoded.count }
                if !jpegFrames.isEmpty { return jpegFrames.count }
                return fallback != nil ? 1 : 0
            }

            var isEmpty: Bool { count == 0 }

            func frame(at index: Int) -> CGImage? {
                if !preDecoded.isEmpty {
                    let clamped = max(0, min(preDecoded.count - 1, index))
                    return preDecoded[clamped]
                }
                if !jpegFrames.isEmpty {
                    let clamped = max(0, min(jpegFrames.count - 1, index))
                    if clamped == cachedIndexA, let img = cachedImageA { return img }
                    if clamped == cachedIndexB, let img = cachedImageB { return img }
                    let decoded: CGImage? = autoreleasepool {
                        guard let raw = UIImage(data: jpegFrames[clamped].jpegData)?.cgImage else { return nil }
                        if colorLook != .original && colorLookIntensity > 0.005 {
                            return PhotoboothColorGradingEngine.apply(look: colorLook, intensity: colorLookIntensity, to: raw)
                        }
                        return raw
                    }
                    if let decoded {
                        cachedIndexA = cachedIndexB
                        cachedImageA = cachedImageB
                        cachedIndexB = clamped
                        cachedImageB = decoded
                        return decoded
                    }
                    return fallback
                }
                return fallback
            }

            func releaseCache() {
                cachedIndexA = -1
                cachedImageA = nil
                cachedIndexB = -1
                cachedImageB = nil
            }
        }

        let slotClips: [LazySlotClip] = (0..<slotCount).map { idx in
            LazySlotClip(
                preDecoded: snapshot.preDecodedImagesBySlot[idx] ?? [],
                jpegFrames: snapshot.recordedFramesBySlot[idx] ?? [],
                fallback: preScaledFinalCGs[idx],
                colorLook: snapshot.colorLook,
                colorLookIntensity: snapshot.colorLookIntensity
            )
        }

        let usesStripLayoutThroughout = (snapshot.style == .movingStrip || snapshot.style == .boomerang)

        // Nhịp tua mượt ở 30 FPS theo đúng 3 tùy chọn tốc độ (1.25x · 1.5x · 2x)
        let baseMotionFrames: Int = {
            switch snapshot.speed {
            case .x1_25: return 64
            case .x1_5:  return 52
            case .x2:    return 40
            }
        }()
        let framesPerSlotMotion: Int = slotCount >= 7 ? max(24, Int(round(Double(baseMotionFrames) * 0.74))) : baseMotionFrames
        let flashFrames = 3
        let postSnapHoldFrames = 6
        let simultaneousLoopFrames = (snapshot.style == .movingStrip) ? 48 : 0
        let boomerangCycleFrames: Int = {
            switch snapshot.speed {
            case .x1_25: return 54
            case .x1_5:  return 44
            case .x2:    return 34
            }
        }()
        let boomerangCycles = (snapshot.style == .boomerang) ? 3 : 0
        let finalHeroHoldFrames = (snapshot.style == .boomerang) ? 36 : 54

        let stripOriginX = (CGFloat(outW) - snapshot.stripCanvasSize.width) * 0.5
        let stripOriginY = (CGFloat(outH) - snapshot.stripCanvasSize.height) * 0.5
        let stripFrameInOut = CGRect(origin: CGPoint(x: stripOriginX, y: stripOriginY), size: snapshot.stripCanvasSize)
        let slotCorner = snapshot.stripCornerRadiusRatio > 0.0005
            ? (min(snapshot.stripCanvasSize.width, snapshot.stripCanvasSize.height) * snapshot.stripCornerRadiusRatio)
            : 0.0

        // Vẽ sẵn nền tĩnh 9:16 có bóng đổ dưới dải ảnh (tái sử dụng cho mọi frame)
        let staticBackdropCG = buildBackdropCanvas(
            outW: outW,
            outH: outH,
            topColor: snapshot.backdropTopColor,
            bottomColor: snapshot.backdropBottomColor,
            stripFrame: stripFrameInOut,
            frameBackgroundCG: snapshot.frameBackgroundCG,
            includeStripBase: usesStripLayoutThroughout
        )

        let totalEstimatedFrames: Int = {
            if snapshot.style == .boomerang {
                return max(1, boomerangCycles * boomerangCycleFrames + finalHeroHoldFrames)
            }
            let perSlot = framesPerSlotMotion + flashFrames + postSnapHoldFrames
            return max(1, slotCount * perSlot + simultaneousLoopFrames + finalHeroHoldFrames)
        }()

        var frameCursor: Int64 = 0
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        func appendFrame(_ drawBlock: (CGContext) -> Void) async throws {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else {
                    throw ExportError.writerFinalizationFailed(writer.error?.localizedDescription ?? "writer stopped (status=\(writer.status.rawValue))")
                }
                try await Task.sleep(nanoseconds: 2_500_000)
            }
            try Task.checkCancellation()
            guard writer.status == .writing else {
                throw ExportError.writerFinalizationFailed(writer.error?.localizedDescription ?? "writer stopped (status=\(writer.status.rawValue))")
            }
            var pxBufOut: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pxBufOut)
            guard status == kCVReturnSuccess, let pxBuf = pxBufOut else {
                throw ExportError.pixelBufferPoolUnavailable
            }

            CVPixelBufferLockBaseAddress(pxBuf, [])
            defer { CVPixelBufferUnlockBaseAddress(pxBuf, []) }

            if let base = CVPixelBufferGetBaseAddress(pxBuf),
               let cg = CGContext(
                   data: base,
                   width: outW,
                   height: outH,
                   bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pxBuf),
                   space: colorSpace,
                   bitmapInfo: bitmapInfo
               ) {
                cg.translateBy(x: 0, y: CGFloat(outH))
                cg.scaleBy(x: 1.0, y: -1.0)
                cg.interpolationQuality = .high
                drawBlock(cg)
            }

            let pts = CMTime(value: frameCursor, timescale: fps)
            guard adaptor.append(pxBuf, withPresentationTime: pts) else {
                throw ExportError.writerFinalizationFailed(writer.error?.localizedDescription ?? "adaptor.append failed at frame \(frameCursor)")
            }
            frameCursor += 1

            if frameCursor % 6 == 0 || Int(frameCursor) >= totalEstimatedFrames {
                let pct = min(0.98, Double(frameCursor) / Double(max(1, totalEstimatedFrames)))
                await progressHandler(pct)
            }
        }

        // Helper vẽ 1 ô ảnh đơn lẻ với nội suy mượt giữa 2 frame liên tiếp + áp đầy đủ căn khung (cropOffsetX/Y, zoomScale)
        func drawInterpolatedClipSlot(
            cg: CGContext,
            clip: LazySlotClip,
            fallbackImage: CGImage?,
            progress: Double,
            dstRect: CGRect,
            extraZoom: CGFloat,
            transform: SlotTransform,
            cycleLengthForInterp: Int
        ) {
            cg.saveGState()
            if slotCorner > 0.5 {
                let clipPath = CGPath(roundedRect: dstRect, cornerWidth: slotCorner, cornerHeight: slotCorner, transform: nil)
                cg.addPath(clipPath)
                cg.clip()
            } else {
                cg.clip(to: dstRect)
            }

            let combinedZoom = transform.zoomScale * extraZoom
            if clip.count > 1 {
                let exactPos = max(0.0, min(Double(clip.count - 1), progress * Double(clip.count - 1)))
                let idx0 = min(clip.count - 1, Int(floor(exactPos)))
                let idx1 = min(clip.count - 1, idx0 + 1)
                let frac = CGFloat(exactPos - Double(idx0))

                if let img0 = clip.frame(at: idx0) ?? fallbackImage {
                    drawAspectFillUpright(
                        img0,
                        in: dstRect,
                        zoom: combinedZoom,
                        mirrored: transform.mirrored,
                        cropOffsetX: transform.cropOffsetX,
                        cropOffsetY: transform.cropOffsetY,
                        cg: cg
                    )
                }
                if idx1 != idx0 && clip.count < cycleLengthForInterp && frac > 0.06 && frac < 0.94,
                   let img1 = clip.frame(at: idx1) {
                    cg.setAlpha(frac)
                    drawAspectFillUpright(
                        img1,
                        in: dstRect,
                        zoom: combinedZoom,
                        mirrored: transform.mirrored,
                        cropOffsetX: transform.cropOffsetX,
                        cropOffsetY: transform.cropOffsetY,
                        cg: cg
                    )
                    cg.setAlpha(1.0)
                }
            } else if let single = clip.frame(at: 0) ?? fallbackImage {
                drawAspectFillUpright(
                    single,
                    in: dstRect,
                    zoom: combinedZoom,
                    mirrored: transform.mirrored,
                    cropOffsetX: transform.cropOffsetX,
                    cropOffsetY: transform.cropOffsetY,
                    cg: cg
                )
            } else {
                let placeholder = snapshot.usesLightInk ? UIColor(white: 0.14, alpha: 1.0) : UIColor(white: 0.90, alpha: 1.0)
                cg.setFillColor(placeholder.cgColor)
                cg.fill(dstRect)
            }
            cg.restoreGState()
        }

        // Helper vẽ lớp phủ chi tiết khung (viền, dấu proof, họa tiết, chất giấy) + sticker lên trên các ô video
        func drawStripForegroundOverlays(cg: CGContext, includeStickers: Bool) {
            if let overCG = snapshot.frameOverDetailsCG {
                drawCGImageUpright(overCG, in: stripFrameInOut, cg: cg)
            }
            if includeStickers, let stOverlay = snapshot.stickersOverlayCG {
                drawCGImageUpright(stOverlay, in: stripFrameInOut, cg: cg)
            }
        }

        // Helper vẽ dải ảnh tổng hợp
        func drawStripComposite(
            cg: CGContext,
            slotImages: [CGImage?],
            zoomFactors: [CGFloat],
            flashSlotIndex: Int?,
            flashAlpha: CGFloat,
            stripScale: CGFloat = 1.0,
            includeOverlays: Bool = true,
            includeStickers: Bool = true
        ) {
            let fullRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
            if let bg = staticBackdropCG, abs(stripScale - 1.0) < 0.001 && usesStripLayoutThroughout {
                drawCGImageUpright(bg, in: fullRect, cg: cg)
            } else {
                drawGradient(cg: cg, rect: fullRect, top: snapshot.backdropTopColor, bottom: snapshot.backdropBottomColor)
                cg.saveGState()
                if abs(stripScale - 1.0) > 0.001 {
                    cg.translateBy(x: fullRect.midX, y: fullRect.midY)
                    cg.scaleBy(x: stripScale, y: stripScale)
                    cg.translateBy(x: -fullRect.midX, y: -fullRect.midY)
                }
                cg.setShadow(offset: CGSize(width: 0, height: 14), blur: 26, color: UIColor.black.withAlphaComponent(0.52).cgColor)
                drawCGImageUpright(snapshot.frameBackgroundCG, in: stripFrameInOut, cg: cg)
                cg.restoreGState()
            }

            cg.saveGState()
            if abs(stripScale - 1.0) > 0.001 {
                cg.translateBy(x: fullRect.midX, y: fullRect.midY)
                cg.scaleBy(x: stripScale, y: stripScale)
                cg.translateBy(x: -fullRect.midX, y: -fullRect.midY)
            }

            for rectIdx in 0..<snapshot.slotRectsInStrip.count {
                let photoIdx = snapshot.layout.photoIndex(forRenderedRectIndex: rectIdx)
                let localSlot = snapshot.slotRectsInStrip[rectIdx]
                let dst = localSlot.offsetBy(dx: stripFrameInOut.minX, dy: stripFrameInOut.minY)

                cg.saveGState()
                if slotCorner > 0.5 {
                    let clip = CGPath(roundedRect: dst, cornerWidth: slotCorner, cornerHeight: slotCorner, transform: nil)
                    cg.addPath(clip)
                    cg.clip()
                } else {
                    cg.clip(to: dst)
                }

                if photoIdx < slotImages.count, let img = slotImages[photoIdx] {
                    let extraZ = photoIdx < zoomFactors.count ? zoomFactors[photoIdx] : 1.0
                    let tr = photoIdx < snapshot.slotTransforms.count
                        ? snapshot.slotTransforms[photoIdx]
                        : SlotTransform(mirrored: false, cropOffsetX: 0, cropOffsetY: 0, zoomScale: 1.0)
                    drawAspectFillUpright(
                        img,
                        in: dst,
                        zoom: tr.zoomScale * extraZ,
                        mirrored: tr.mirrored,
                        cropOffsetX: tr.cropOffsetX,
                        cropOffsetY: tr.cropOffsetY,
                        cg: cg
                    )
                } else {
                    let placeholder = snapshot.usesLightInk ? UIColor(white: 0.14, alpha: 1.0) : UIColor(white: 0.90, alpha: 1.0)
                    cg.setFillColor(placeholder.cgColor)
                    cg.fill(dst)
                }

                if flashSlotIndex == photoIdx && flashAlpha > 0.01 {
                    cg.setFillColor(UIColor.white.withAlphaComponent(flashAlpha).cgColor)
                    cg.fill(dst)
                }
                cg.restoreGState()
            }

            if includeOverlays {
                drawStripForegroundOverlays(cg: cg, includeStickers: includeStickers)
            }

            cg.restoreGState()
        }

        // Helper tạo sẵn 1 khung ảnh phẳng để blit tức thì
        func bakeStaticCompositeFrame(_ drawBlock: (CGContext) -> Void) -> CGImage? {
            guard let cg = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            cg.translateBy(x: 0, y: CGFloat(outH))
            cg.scaleBy(x: 1.0, y: -1.0)
            cg.interpolationQuality = .high
            drawBlock(cg)
            return cg.makeImage()
        }

        let fullCanvasRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))

        if snapshot.style == .boomerang {
            // MARK: - Boomerang Ping-Pong Multi-Slot Loop ([0 -> 1 -> 0] mượt 30 FPS trên toàn bộ ô cùng lúc)
            let emptyStripCanvasCG = bakeStaticCompositeFrame { cg in
                drawStripComposite(
                    cg: cg,
                    slotImages: Array(repeating: nil, count: slotCount),
                    zoomFactors: Array(repeating: 1.0, count: slotCount),
                    flashSlotIndex: nil,
                    flashAlpha: 0,
                    stripScale: 1.0,
                    includeOverlays: false,
                    includeStickers: false
                )
            }

            let totalLoopFrames = boomerangCycles * boomerangCycleFrames
            for f in 0..<totalLoopFrames {
                let cyclePhase = Double(f % boomerangCycleFrames) / Double(max(1, boomerangCycleFrames))
                // Sóng tam giác ping-pong mượt: 0 -> 1 (nửa đầu) rồi 1 -> 0 (nửa sau) với easing nhẹ ở hai đầu đảo chiều
                let rawTriangle = cyclePhase <= 0.5 ? (cyclePhase * 2.0) : (2.0 - cyclePhase * 2.0)
                let pingPongT = 0.5 - 0.5 * cos(rawTriangle * .pi)

                try await appendFrame { cg in
                    if let bg = emptyStripCanvasCG {
                        drawCGImageUpright(bg, in: fullCanvasRect, cg: cg)
                    } else if let fallbackBg = staticBackdropCG {
                        drawCGImageUpright(fallbackBg, in: fullCanvasRect, cg: cg)
                    }
                    for rectIdx in 0..<snapshot.slotRectsInStrip.count {
                        let photoIdx = snapshot.layout.photoIndex(forRenderedRectIndex: rectIdx)
                        let dst = snapshot.slotRectsInStrip[rectIdx].offsetBy(dx: stripFrameInOut.minX, dy: stripFrameInOut.minY)
                        let clip = slotClips[photoIdx]
                        let tr = photoIdx < snapshot.slotTransforms.count
                            ? snapshot.slotTransforms[photoIdx]
                            : SlotTransform(mirrored: false, cropOffsetX: 0, cropOffsetY: 0, zoomScale: 1.0)
                        let extraZ: CGFloat = clip.count > 1 ? 1.0 : (1.0 + CGFloat(pingPongT) * 0.045)
                        drawInterpolatedClipSlot(
                            cg: cg,
                            clip: clip,
                            fallbackImage: preScaledFinalCGs[photoIdx],
                            progress: pingPongT,
                            dstRect: dst,
                            extraZoom: extraZ,
                            transform: tr,
                            cycleLengthForInterp: max(2, boomerangCycleFrames / 2)
                        )
                    }
                    drawStripForegroundOverlays(cg: cg, includeStickers: true)
                }
            }
            slotClips.forEach { $0.releaseCache() }
        } else {
            // MARK: - Render Phase 1: Từng ô ảnh chuyển động tạo dáng mượt 30 FPS (Pre-Baked Slot Base Canvas)
            for activeSlot in 0..<slotCount {
                let clip = slotClips[activeSlot]
                let isStaticOnly = clip.count <= 1
                let activeTransform = activeSlot < snapshot.slotTransforms.count
                    ? snapshot.slotTransforms[activeSlot]
                    : SlotTransform(mirrored: false, cropOffsetX: 0, cropOffsetY: 0, zoomScale: 1.0)

                let slotBaseCanvasCG: CGImage? = (snapshot.style == .movingStrip) ? bakeStaticCompositeFrame { cg in
                    var staticSlotImgs: [CGImage?] = Array(repeating: nil, count: slotCount)
                    for prev in 0..<activeSlot {
                        staticSlotImgs[prev] = preScaledFinalCGs[prev]
                    }
                    drawStripComposite(
                        cg: cg,
                        slotImages: staticSlotImgs,
                        zoomFactors: Array(repeating: 1.0, count: slotCount),
                        flashSlotIndex: nil,
                        flashAlpha: 0,
                        stripScale: 1.0,
                        includeOverlays: false,
                        includeStickers: false
                    )
                } : nil

                let activeDstRects: [CGRect] = snapshot.slotRectsInStrip.enumerated().compactMap { rectIdx, localSlot in
                    guard snapshot.layout.photoIndex(forRenderedRectIndex: rectIdx) == activeSlot else { return nil }
                    return localSlot.offsetBy(dx: stripFrameInOut.minX, dy: stripFrameInOut.minY)
                }

                for f in 0..<framesPerSlotMotion {
                    let progress = Double(f) / Double(max(1, framesPerSlotMotion - 1))
                    let motionZoom: CGFloat = isStaticOnly ? (1.07 - CGFloat(progress) * 0.07) : 1.0

                    try await appendFrame { cg in
                        if snapshot.style == .movingStrip {
                            if let baseCG = slotBaseCanvasCG {
                                drawCGImageUpright(baseCG, in: fullCanvasRect, cg: cg)
                                for dst in activeDstRects {
                                    drawInterpolatedClipSlot(
                                        cg: cg,
                                        clip: clip,
                                        fallbackImage: preScaledFinalCGs[activeSlot],
                                        progress: progress,
                                        dstRect: dst,
                                        extraZoom: motionZoom,
                                        transform: activeTransform,
                                        cycleLengthForInterp: framesPerSlotMotion
                                    )
                                }
                                drawStripForegroundOverlays(cg: cg, includeStickers: true)
                            } else {
                                let clipIdx = min(max(0, clip.count - 1), Int(round(progress * Double(max(0, clip.count - 1)))))
                                var slotImgs: [CGImage?] = Array(repeating: nil, count: slotCount)
                                var zooms: [CGFloat] = Array(repeating: 1.0, count: slotCount)
                                for prev in 0..<activeSlot {
                                    slotImgs[prev] = preScaledFinalCGs[prev]
                                }
                                slotImgs[activeSlot] = clip.isEmpty ? preScaledFinalCGs[activeSlot] : (clip.frame(at: clipIdx) ?? preScaledFinalCGs[activeSlot])
                                zooms[activeSlot] = motionZoom
                                drawStripComposite(cg: cg, slotImages: slotImgs, zoomFactors: zooms, flashSlotIndex: nil, flashAlpha: 0)
                            }
                        } else {
                            drawInterpolatedClipSlot(
                                cg: cg,
                                clip: clip,
                                fallbackImage: preScaledFinalCGs[activeSlot],
                                progress: progress,
                                dstRect: fullCanvasRect,
                                extraZoom: motionZoom,
                                transform: activeTransform,
                                cycleLengthForInterp: framesPerSlotMotion
                            )
                            drawReelsRecBadge(cg: cg, outW: CGFloat(outW), slotIndex: activeSlot + 1, totalSlots: slotCount)
                        }
                    }
                }

                let postHoldBaked = bakeStaticCompositeFrame { cg in
                    if snapshot.style == .movingStrip {
                        var slotImgs: [CGImage?] = Array(repeating: nil, count: slotCount)
                        for prev in 0...activeSlot {
                            slotImgs[prev] = preScaledFinalCGs[prev]
                        }
                        drawStripComposite(cg: cg, slotImages: slotImgs, zoomFactors: Array(repeating: 1.0, count: slotCount), flashSlotIndex: nil, flashAlpha: 0)
                    } else {
                        if let img = preScaledFinalCGs[activeSlot] {
                            drawAspectFillUpright(
                                img,
                                in: fullCanvasRect,
                                zoom: activeTransform.zoomScale,
                                mirrored: activeTransform.mirrored,
                                cropOffsetX: activeTransform.cropOffsetX,
                                cropOffsetY: activeTransform.cropOffsetY,
                                cg: cg
                            )
                        }
                        drawReelsRecBadge(cg: cg, outW: CGFloat(outW), slotIndex: activeSlot + 1, totalSlots: slotCount)
                    }
                }

                for fl in 0..<flashFrames {
                    let alpha = CGFloat(1.0 - Double(fl) / Double(flashFrames)) * 0.90
                    try await appendFrame { cg in
                        if let baked = postHoldBaked {
                            drawCGImageUpright(baked, in: fullCanvasRect, cg: cg)
                        }
                        cg.setFillColor(UIColor.white.withAlphaComponent(alpha).cgColor)
                        if snapshot.style == .movingStrip {
                            for dst in activeDstRects {
                                cg.fill(dst)
                            }
                        } else {
                            cg.fill(fullCanvasRect)
                        }
                    }
                }

                for _ in 0..<postSnapHoldFrames {
                    try await appendFrame { cg in
                        if let baked = postHoldBaked {
                            drawCGImageUpright(baked, in: fullCanvasRect, cg: cg)
                        }
                    }
                }
                clip.releaseCache()
            }

            // MARK: - Render Phase 2: Tất cả các ô cùng chuyển động đồng bộ 30 FPS (Chữ ký Life4Cuts)
            let allSlotsEmptyBackgroundCG: CGImage? = (simultaneousLoopFrames > 0) ? bakeStaticCompositeFrame { cg in
                drawStripComposite(
                    cg: cg,
                    slotImages: Array(repeating: nil, count: slotCount),
                    zoomFactors: Array(repeating: 1.0, count: slotCount),
                    flashSlotIndex: nil,
                    flashAlpha: 0,
                    stripScale: 1.0,
                    includeOverlays: false,
                    includeStickers: false
                )
            } : nil

            for f in 0..<simultaneousLoopFrames {
                let t = Double(f) / Double(max(1, simultaneousLoopFrames - 1))
                try await appendFrame { cg in
                    if let bg = allSlotsEmptyBackgroundCG {
                        drawCGImageUpright(bg, in: fullCanvasRect, cg: cg)
                        for rectIdx in 0..<snapshot.slotRectsInStrip.count {
                            let photoIdx = snapshot.layout.photoIndex(forRenderedRectIndex: rectIdx)
                            let dst = snapshot.slotRectsInStrip[rectIdx].offsetBy(dx: stripFrameInOut.minX, dy: stripFrameInOut.minY)
                            let clip = slotClips[photoIdx]
                            let tr = photoIdx < snapshot.slotTransforms.count
                                ? snapshot.slotTransforms[photoIdx]
                                : SlotTransform(mirrored: false, cropOffsetX: 0, cropOffsetY: 0, zoomScale: 1.0)
                            let z: CGFloat = clip.count > 1 ? 1.0 : (1.0 + CGFloat(sin(t * .pi)) * 0.035)
                            drawInterpolatedClipSlot(
                                cg: cg,
                                clip: clip,
                                fallbackImage: preScaledFinalCGs[photoIdx],
                                progress: t,
                                dstRect: dst,
                                extraZoom: z,
                                transform: tr,
                                cycleLengthForInterp: simultaneousLoopFrames
                            )
                        }
                        drawStripForegroundOverlays(cg: cg, includeStickers: true)
                    } else {
                        var slotImgs: [CGImage?] = Array(repeating: nil, count: slotCount)
                        var zooms: [CGFloat] = Array(repeating: 1.0, count: slotCount)
                        for idx in 0..<slotCount {
                            let clip = slotClips[idx]
                            if clip.count > 1 {
                                let cIdx = min(clip.count - 1, Int(round(t * Double(clip.count - 1))))
                                slotImgs[idx] = clip.frame(at: cIdx) ?? preScaledFinalCGs[idx]
                            } else {
                                slotImgs[idx] = preScaledFinalCGs[idx]
                                zooms[idx] = 1.0 + CGFloat(sin(t * .pi)) * 0.035
                            }
                        }
                        drawStripComposite(cg: cg, slotImages: slotImgs, zoomFactors: zooms, flashSlotIndex: nil, flashAlpha: 0)
                    }
                }
            }
            slotClips.forEach { $0.releaseCache() }
        }

        // MARK: - Render Phase 3: Lật ảnh & giữ bản in Photobooth hoàn chỉnh sắc nét
        let finalHeroBaked = bakeStaticCompositeFrame { cg in
            drawStripComposite(
                cg: cg,
                slotImages: preScaledFinalCGs,
                zoomFactors: Array(repeating: 1.0, count: slotCount),
                flashSlotIndex: nil,
                flashAlpha: 0,
                stripScale: 1.0
            )
        }
        for f in 0..<finalHeroHoldFrames {
            let revealT = min(1.0, Double(f) / 14.0)
            let eased = 1.0 - pow(1.0 - revealT, 3.0)
            let scale = (snapshot.style == .btsReelsReveal) ? CGFloat(0.91 + 0.09 * eased) : 1.0
            try await appendFrame { cg in
                if abs(scale - 1.0) < 0.001, let baked = finalHeroBaked {
                    drawCGImageUpright(baked, in: fullCanvasRect, cg: cg)
                } else {
                    drawStripComposite(
                        cg: cg,
                        slotImages: preScaledFinalCGs,
                        zoomFactors: Array(repeating: 1.0, count: slotCount),
                        flashSlotIndex: nil,
                        flashAlpha: 0,
                        stripScale: scale
                    )
                }
            }
        }

        try Task.checkCancellation()
        input.markAsFinished()
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw ExportError.writerFinalizationFailed(writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)")
        }

        didCompleteSuccessfully = true
        await progressHandler(1.0)
        return outputURL
    }

    // MARK: - CoreGraphics Drawing & Pre-Scaling Primitives

    private static func prescaleCGImageIfNeeded(_ img: CGImage, maxSide: CGFloat) -> CGImage {
        let w = CGFloat(max(1, img.width))
        let h = CGFloat(max(1, img.height))
        let longest = max(w, h)
        guard longest > maxSide * 1.15 else { return img }
        let ratio = maxSide / longest
        let nw = max(2, Int(round(w * ratio)))
        let nh = max(2, Int(round(h * ratio)))
        let cs = CGColorSpaceCreateDeviceRGB()
        let bi = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: bi) else {
            return img
        }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? img
    }

    private static func buildBackdropCanvas(
        outW: Int,
        outH: Int,
        topColor: UIColor,
        bottomColor: UIColor,
        stripFrame: CGRect,
        frameBackgroundCG: CGImage,
        includeStripBase: Bool
    ) -> CGImage? {
        let size = CGSize(width: outW, height: outH)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { uikitCtx in
            let cg = uikitCtx.cgContext
            drawGradient(cg: cg, rect: CGRect(origin: .zero, size: size), top: topColor, bottom: bottomColor)
            if includeStripBase {
                cg.saveGState()
                cg.setShadow(offset: CGSize(width: 0, height: 14), blur: 26, color: UIColor.black.withAlphaComponent(0.52).cgColor)
                UIImage(cgImage: frameBackgroundCG).draw(in: stripFrame)
                cg.restoreGState()
            }
        }
        return img.cgImage
    }

    private static func drawGradient(cg: CGContext, rect: CGRect, top: UIColor, bottom: UIColor) {
        let cols = [top.cgColor, bottom.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: [0.0, 1.0]) {
            cg.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        } else {
            cg.setFillColor(top.cgColor)
            cg.fill(rect)
        }
    }

    private static func drawCGImageUpright(_ img: CGImage, in rect: CGRect, cg: CGContext) {
        cg.saveGState()
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1.0, y: -1.0)
        cg.draw(img, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        cg.restoreGState()
    }

    private static func drawAspectFillUpright(
        _ img: CGImage,
        in targetRect: CGRect,
        zoom: CGFloat,
        mirrored: Bool,
        cropOffsetX: CGFloat = 0,
        cropOffsetY: CGFloat = 0,
        cg: CGContext
    ) {
        let srcW = CGFloat(max(1, img.width))
        let srcH = CGFloat(max(1, img.height))
        let clampedZoom = max(1.0, min(2.2, zoom))
        let scale = max(targetRect.width / srcW, targetRect.height / srcH) * clampedZoom
        let drawW = srcW * scale
        let drawH = srcH * scale

        let maxShiftX = max(0.0, (drawW - targetRect.width) * 0.5)
        let maxShiftY = max(0.0, (drawH - targetRect.height) * 0.5)
        let clampedX = min(1.0, max(-1.0, cropOffsetX))
        let clampedY = min(1.0, max(-1.0, cropOffsetY))
        let effectiveOffX = mirrored ? -clampedX : clampedX

        let drawX = targetRect.midX - drawW * 0.5 + effectiveOffX * maxShiftX
        let drawY = targetRect.midY - drawH * 0.5 + clampedY * maxShiftY

        cg.saveGState()
        if mirrored {
            cg.translateBy(x: targetRect.midX, y: 0)
            cg.scaleBy(x: -1.0, y: 1.0)
            cg.translateBy(x: -targetRect.midX, y: 0)
        }
        cg.translateBy(x: drawX, y: drawY + drawH)
        cg.scaleBy(x: 1.0, y: -1.0)
        cg.draw(img, in: CGRect(x: 0, y: 0, width: drawW, height: drawH))
        cg.restoreGState()
    }

    private static func drawReelsRecBadge(cg: CGContext, outW: CGFloat, slotIndex: Int, totalSlots: Int) {
        let safeSlots = max(1, totalSlots)
        let pillW: CGFloat = min(outW - 56, max(160, 44 + CGFloat(safeSlots) * 20))
        let pillRect = CGRect(x: 28, y: 48, width: pillW, height: 36)
        cg.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
        cg.addPath(path)
        cg.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)
        cg.fillPath()

        cg.setFillColor(UIColor(red: 0.96, green: 0.24, blue: 0.24, alpha: 1.0).cgColor)
        cg.fillEllipse(in: CGRect(x: pillRect.minX + 13, y: pillRect.midY - 4.5, width: 9, height: 9))

        let startX = pillRect.minX + 32
        let gap: CGFloat = safeSlots > 5 ? 4.5 : 6.0
        let availW = pillRect.width - 46
        let dotW: CGFloat = max(8, (availW - gap * CGFloat(safeSlots - 1)) / CGFloat(safeSlots))
        let dotY = pillRect.midY - 3.5
        for i in 0..<safeSlots {
            let x = startX + CGFloat(i) * (dotW + gap)
            let isDone = (i + 1) <= slotIndex
            cg.setFillColor((isDone ? UIColor.white : UIColor.white.withAlphaComponent(0.28)).cgColor)
            let bar = CGPath(roundedRect: CGRect(x: x, y: dotY, width: dotW, height: 7), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            cg.addPath(bar)
            cg.fillPath()
        }
        cg.restoreGState()
    }
}
