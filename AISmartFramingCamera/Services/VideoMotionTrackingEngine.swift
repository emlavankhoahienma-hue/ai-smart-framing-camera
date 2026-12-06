import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import Metal
import Vision
#if canImport(UIKit)
import UIKit
#endif

/// Single-Pass NV12 Streaming Video Motion Tracking Orchestrator (Stage 1 MVP):
/// - Decodes source video ONCE forward using 420YpCbCr8BiPlanarFullRange (NV12, ~62% less RAM than BGRA)
/// - Runs Hybrid ANE Detector (YOLO12 + Vision Human/Face + VNRecognizeAnimalsRequest)
/// - Extracts C++20 NEON Global Camera Motion (GMC) + Spatial 3x3 YCbCr/Edge Descriptors directly from NV12 planes
/// - Solves Bidirectional Multi-Anchor Association + Unified L1 Camera Path (Grundmann CVPR 2011) in C++20
/// - Builds Instant Zero-Export Live Preview AVVideoComposition matching HighFidelityVideoExporter 1:1
public final class VideoMotionTrackingEngine: @unchecked Sendable {
    public static let shared = VideoMotionTrackingEngine()

    private let maxDetectionsPerFrame: Int = 12

    private static let previewGPUContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [
                .useSoftwareRenderer: false,
                .priorityRequestLow: false,
                .cacheIntermediates: false
            ])
        }
        return CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
    }()

    private init() {}

    // MARK: - 1. Single-Frame Subject Detection (for Interactive Box Picking & Timeline Scrubbing)

    public func detectSubjects(
        in videoURL: URL,
        at timestamp: Double
    ) async throws -> (subjects: [MotionDetectedSubject], uprightSize: CGSize, duration: Double) {
        let asset = AVURLAsset(url: videoURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw MotionTrackError.missingVideoTrack
        }
        let (naturalSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        let durCM = try await asset.load(.duration)
        let duration = durCM.seconds.isFinite ? max(0.0, durCM.seconds) : 0.0
        guard duration >= 0.4 else {
            throw MotionTrackError.videoTooShort
        }

        let uprightSize = VideoUprightCoordinateMapper.uprightSize(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )
        let clampedTime = max(0.0, min(timestamp, max(0.0, duration - 0.02)))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

        let cmTime = CMTime(seconds: clampedTime, preferredTimescale: 600)
        let cgImage: CGImage
        do {
            cgImage = try await generator.image(at: cmTime).image
        } catch {
            // Fallback cleanly to time zero if exact timestamp keyframe fails
            cgImage = try await generator.image(at: .zero).image
        }

        try Task.checkCancellation()

        let detected = await Task.detached(priority: .userInitiated) { [self] () -> [MotionDetectedSubject] in
            autoreleasepool {
                // 1. iOS 17 Neural Foreground Instance Segmentation (detects arbitrary non-COCO objects: toys, cases, cups, products!)
                let fgBoxes = Self.detectForegroundInstanceBoxes(in: cgImage)

                guard let nv12 = Self.makeCompactNV12Buffer(from: cgImage) else {
                    var fallback = self.runVisionOnlyOnCGImage(cgImage)
                    for (fi, fgBox) in fgBoxes.enumerated() {
                        let covered = fallback.contains { Self.rectIoU($0.boundingBox, fgBox) > 0.35 }
                        if !covered && fallback.count < self.maxDetectionsPerFrame {
                            fallback.append(MotionDetectedSubject(
                                id: "fg_\(fi)",
                                boundingBox: fgBox,
                                headY: nil,
                                category: .object,
                                confidence: 0.78,
                                localIndex: fallback.count,
                                label: "Vật thể"
                            ))
                        }
                    }
                    return fallback
                }

                let rawDets = self.detectHybridOnNV12(
                    pixelBuffer: nv12,
                    cgOrientation: .up,
                    exifCode: 1,
                    allowYOLO: Self.canSafelyRunYOLO(),
                    extractDescriptors: true,
                    extraForegroundBoxes: fgBoxes
                )
                return rawDets.enumerated().map { idx, item in
                    MotionDetectedSubject(
                        id: "pick_\(idx)",
                        boundingBox: item.det.boundingBox,
                        headY: item.det.headY >= 0 ? Double(item.det.headY) : nil,
                        category: MotionSubjectCategory(rawValue: item.det.categoryRaw) ?? .object,
                        confidence: item.det.confidence,
                        localIndex: idx,
                        label: item.det.label,
                        descriptor: item.descriptor
                    )
                }
            }
        }.value

        try Task.checkCancellation()
        return (detected, uprightSize, duration)
    }

    // MARK: - 2. Compact Timeline Filmstrip Thumbnails (< 300 KB total)

    public func generateTimelineThumbnails(
        for videoURL: URL,
        count: Int = 10,
        maxSide: CGFloat = 140
    ) async -> [CGImage] {
        let asset = AVURLAsset(url: videoURL)
        guard let durCM = try? await asset.load(.duration),
              durCM.seconds.isFinite, durCM.seconds >= 0.4 else {
            return []
        }
        let duration = durCM.seconds
        let safeCount = max(2, min(14, count))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        var images: [CGImage] = []
        images.reserveCapacity(safeCount)
        for i in 0..<safeCount {
            if Task.isCancelled { break }
            let frac = safeCount > 1 ? Double(i) / Double(safeCount - 1) : 0.0
            let t = CMTime(seconds: frac * max(0.01, duration - 0.05), preferredTimescale: 600)
            if let cg = try? await gen.image(at: t).image {
                images.append(cg)
            }
        }
        return images
    }

    // MARK: - 3. Single-Pass NV12 Analysis & Track Graph Construction (Zero-OOM)

    public func analyzeAndTrack(
        videoURL: URL,
        anchorTimestamp: Double,
        selectedSubject: MotionDetectedSubject,
        existingGraph: CachedVideoTrackGraph?,
        config: MotionTrackConfig,
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> (graph: CachedVideoTrackGraph, result: VideoMotionTrackResult, elapsedSeconds: Double) {
        let startUptime = ProcessInfo.processInfo.systemUptime
        let cacheKey = MotionTrackSidecarStore.makeCacheKey(for: videoURL)

        // Reuse cached semantic graph ONLY when tracking a semantic person/animal that is already strongly
        // detected across the cached graph. For custom/arbitrary objects (toys, cups, products, dragged boxes),
        // ALWAYS run our dual visual+semantic pass so VNTrackObjectRequest + C++20 ZNCC lock onto that exact target!
        let isSemanticReusableSubject = (selectedSubject.category == .person || selectedSubject.category == .animal)
            && !selectedSubject.id.hasPrefix("custom_")
            && !selectedSubject.id.hasPrefix("fg_")

        let candidateCachedGraph: CachedVideoTrackGraph? = {
            guard isSemanticReusableSubject else { return nil }
            if let cached = existingGraph, cached.assetCacheKey == cacheKey, cached.frameCount > 0 {
                return cached
            }
            if let diskSidecar = MotionTrackSidecarStore.load(forKey: cacheKey), diskSidecar.graph.frameCount > 0 {
                return diskSidecar.graph
            }
            return nil
        }()

        let canReuseCachedGraph: Bool = {
            guard let g = candidateCachedGraph else { return false }
            let fIdx = g.nearestFrameIndex(to: anchorTimestamp)
            let dets = g.detectionsAtFrame(fIdx)
            return dets.contains { Self.rectIoU($0.boundingBox, selectedSubject.boundingBox) >= 0.35 }
        }()

        let graph: CachedVideoTrackGraph
        if canReuseCachedGraph, let cached = candidateCachedGraph {
            progressHandler(0.84, "Đang theo dõi chủ thể...")
            graph = cached
        } else {
            graph = try await buildTrackGraphSinglePassNV12(
                videoURL: videoURL,
                cacheKey: cacheKey,
                anchorTimestamp: anchorTimestamp,
                selectedSubject: selectedSubject
            ) { p in
                progressHandler(p * 0.88, "Đang theo dõi chủ thể...")
            }
        }

        try Task.checkCancellation()
        progressHandler(0.92, "Đang ổn định khung hình...")

        let anchorFrameIdx = graph.nearestFrameIndex(to: anchorTimestamp)
        let frameSubjects = graph.detectionsAtFrame(anchorFrameIdx)

        // Bind selected subject cleanly to the matching detection at anchorFrameIdx (if overlapping),
        // or preserve the user's box & descriptor if it didn't match a frame detection.
        let resolvedAnchor = Self.resolveUserAnchor(
            atFrame: anchorFrameIdx,
            timestamp: graph.timestamps[anchorFrameIdx],
            selected: selectedSubject,
            frameSubjects: frameSubjects,
            isInitial: true
        )

        guard let result = graph.solveTrackAndCameraPath(anchors: [resolvedAnchor], config: config) else {
            throw MotionTrackError.solverFailed
        }

        // Persist lightweight sidecar cache off the main thread
        let sidecar = MotionTrackSidecarPayload(
            graph: graph,
            anchors: result.anchors,
            config: config
        )
        Task.detached(priority: .utility) {
            MotionTrackSidecarStore.save(sidecar)
        }

        progressHandler(1.0, "Hoàn tất")
        let elapsed = ProcessInfo.processInfo.systemUptime - startUptime
        return (graph, result, elapsed)
    }

    /// Re-runs Bidirectional Association + L1 Camera Path on cached graph (<50ms typical)
    /// when changing aspect ratio, framing scale, smoothness, or adding Multi-Anchor corrections!
    public func recomputeInMemory(
        graph: CachedVideoTrackGraph,
        anchors: [MotionTrackUserAnchor],
        config: MotionTrackConfig
    ) -> VideoMotionTrackResult? {
        guard let result = graph.solveTrackAndCameraPath(anchors: anchors, config: config) else {
            return nil
        }
        let sidecar = MotionTrackSidecarPayload(graph: graph, anchors: anchors, config: config)
        Task.detached(priority: .utility) {
            MotionTrackSidecarStore.save(sidecar)
        }
        return result
    }

    /// Builds a Multi-Anchor correction constraint at `timestamp` using cached graph detections (instant, 0 video decode).
    public func makeCorrectionAnchor(
        in graph: CachedVideoTrackGraph,
        at timestamp: Double,
        chosenSubject: MotionDetectedSubject
    ) -> MotionTrackUserAnchor {
        let frameIdx = graph.nearestFrameIndex(to: timestamp)
        let frameSubjects = graph.detectionsAtFrame(frameIdx)
        let resolvedTimestamp: Double = (frameIdx >= 0 && frameIdx < graph.timestamps.count)
            ? graph.timestamps[frameIdx]
            : (timestamp.isFinite ? max(0, timestamp) : 0)
        return Self.resolveUserAnchor(
            atFrame: frameIdx,
            timestamp: resolvedTimestamp,
            selected: chosenSubject,
            frameSubjects: frameSubjects,
            isInitial: false
        )
    }

    // MARK: - 4. Instant GPU Live Preview Composition (iOS 16+ Async API, Portrait-Safe, <= 1080p Smooth 60fps)

    public func makeLivePreviewComposition(
        for videoURL: URL,
        plan: VideoMotionTrackExportPlan
    ) async throws -> AVVideoComposition {
        let asset = AVURLAsset(url: videoURL)
        let cgOrientation: CGImagePropertyOrientation
        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
           let preferredTransform = try? await videoTrack.load(.preferredTransform) {
            let exif = VideoUprightCoordinateMapper.exifOrientationCode(from: preferredTransform)
            cgOrientation = CGImagePropertyOrientation(rawValue: UInt32(exif)) ?? .up
        } else {
            cgOrientation = .up
        }

        // Cap live preview short edge to <= 1080px for silky 60fps AVPlayer playback on 4K clips
        // (full-res 4K export still uses plan.outputSize in HighFidelityVideoExporter).
        let previewSize = SourcePixelZoomPolicy.previewRenderSize(for: plan.outputSize)
        let targetBounds = CGRect(origin: .zero, size: previewSize)
        let expectedPortrait = plan.uprightSourceSize.height > plan.uprightSourceSize.width
        let gpuCtx = Self.previewGPUContext

        let baseComposition = try await AVVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let raw = request.sourceImage
                let rawExt = raw.extent
                guard rawExt.width > 1, rawExt.height > 1 else {
                    request.finish(with: raw, context: gpuCtx)
                    return
                }

                // Auto-orient if AVFoundation delivered unrotated raw portrait buffers
                let rawIsPortrait = rawExt.height > rawExt.width
                let uprightImage: CIImage
                if rawIsPortrait != expectedPortrait && cgOrientation != .up {
                    uprightImage = raw.oriented(cgOrientation)
                } else {
                    uprightImage = raw
                }

                let ext = uprightImage.extent
                let normalized = uprightImage.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
                let tSec = request.compositionTime.seconds.isFinite ? max(0.0, request.compositionTime.seconds) : 0.0
                let normCrop = plan.normalizedCropRect(at: tSec)
                let cropRect = VideoUprightCoordinateMapper.uprightNormalizedToCoreImagePixelRect(
                    normCrop,
                    uprightPixelSize: ext.size
                )

                let cropped = normalized
                    .clampedToExtent()
                    .cropped(to: cropRect)
                    .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))

                let scaleX = previewSize.width / max(1.0, cropRect.width)
                let scaleY = previewSize.height / max(1.0, cropRect.height)
                let uniformScale = max(scaleX, scaleY)
                let scaled = cropped.transformed(by: CGAffineTransform(scaleX: uniformScale, y: uniformScale))
                let offX = (previewSize.width - cropRect.width * uniformScale) * 0.5
                let offY = (previewSize.height - cropRect.height * uniformScale) * 0.5
                let finalImage = scaled
                    .transformed(by: CGAffineTransform(translationX: offX, y: offY))
                    .cropped(to: targetBounds)

                request.finish(with: finalImage, context: gpuCtx)
            }
        )

        if let mutable = baseComposition.mutableCopy() as? AVMutableVideoComposition {
            mutable.renderSize = previewSize
            return mutable
        }
        return baseComposition
    }

    // MARK: - 5. Export Storage Pre-Flight Check

    public static func verifyDiskSpaceForExport(sourceURL: URL) throws {
        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let requiredBytes = max(64 * 1024 * 1024, Int64(Double(fileBytes) * 2.2))
        let tempDir = FileManager.default.temporaryDirectory
        if let vals = try? tempDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let avail = vals.volumeAvailableCapacityForImportantUsage,
           avail > 0, avail < requiredBytes {
            throw MotionTrackError.insufficientDiskSpace(
                requiredMB: Int(requiredBytes / (1024 * 1024)),
                availableMB: Int(avail / (1024 * 1024))
            )
        }
    }

    // MARK: - Internal Single-Pass NV12 Streaming Pipeline (Semantic + Apple Vision Tracker + C++20 ZNCC)

    private func buildTrackGraphSinglePassNV12(
        videoURL: URL,
        cacheKey: String,
        anchorTimestamp: Double,
        selectedSubject: MotionDetectedSubject,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> CachedVideoTrackGraph {
        let asset = AVURLAsset(url: videoURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw MotionTrackError.missingVideoTrack
        }

        let (naturalSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        let durCM = try await asset.load(.duration)
        let duration = durCM.seconds.isFinite ? max(0.0, durCM.seconds) : 0.0
        guard duration >= 0.4 else {
            throw MotionTrackError.videoTooShort
        }

        let uprightSize = VideoUprightCoordinateMapper.uprightSize(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform
        )
        let exifCode = VideoUprightCoordinateMapper.exifOrientationCode(from: preferredTransform)
        let cgOrientation = CGImagePropertyOrientation(rawValue: UInt32(exifCode)) ?? .up

        // Evict unused heavy still-photography models BEFORE allocating AVAssetReader + YOLO
        _ = CompositionMemoryBudget.evictAllRegisteredCaches()

        // Guard short app-switching with UIKit background task (so brief switches do not abort analysis)
        let bgToken = await beginBackgroundProtection()
        defer {
            Task { @MainActor in
                Self.endBackgroundProtection(bgToken)
            }
        }

        return try await Task.detached(priority: .userInitiated) { [self] () throws -> CachedVideoTrackGraph in
            let reader: AVAssetReader
            do {
                reader = try AVAssetReader(asset: asset)
            } catch {
                throw MotionTrackError.noFramesDecoded
            }

            // Native NV12 420YpCbCr8BiPlanarFullRange -> ~62% lower memory bandwidth than 32BGRA + direct Luma Y plane!
            let outputSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
            trackOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(trackOutput) else {
                throw MotionTrackError.noFramesDecoded
            }
            reader.add(trackOutput)
            guard reader.startReading() else {
                throw MotionTrackError.noFramesDecoded
            }
            defer {
                if reader.status == .reading {
                    reader.cancelReading()
                }
            }

            let isConstrainedDevice = (ProcessInfo.processInfo.physicalMemory < 6_000_000_000)
                || (ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical)
                || ProcessInfo.processInfo.isLowPowerModeEnabled

            let analysisFPS = SourcePixelZoomPolicy.recommendedAnalysisFPS(
                durationSeconds: duration,
                isLowMemoryOrThermal: isConstrainedDevice
            )
            let minSampleInterval = 1.0 / max(1.0, analysisFPS)
            let estimatedSamples = max(16, Int(ceil(duration * analysisFPS)) + 4)

            // Adaptive upright luma buffer shared by C++20 GMC AND Bidirectional ZNCC Visual Patch Tracker.
            // Strictly bounded so total luma history <= 14 MB regardless of video length!
            let maxLumaBytesBudget = 14_000_000.0
            let aspectRatioWH = max(0.25, Double(uprightSize.width) / max(1.0, Double(uprightSize.height)))
            let maxPixelsPerFrame = maxLumaBytesBudget / Double(max(1, estimatedSamples))
            let maxShortByBudget = sqrt(maxPixelsPerFrame / max(aspectRatioWH, 1.0 / aspectRatioWH))
            let desiredShort = min(180.0, max(72.0, maxShortByBudget))
            let gmcScale = min(1.0, desiredShort / max(1.0, min(Double(uprightSize.width), Double(uprightSize.height))))
            let gmcW = max(32, Int(round(Double(uprightSize.width) * gmcScale)) & ~1)
            let gmcH = max(32, Int(round(Double(uprightSize.height) * gmcScale)) & ~1)
            let frameLumaBytes = gmcW * gmcH
            var prevGray = [UInt8](repeating: 0, count: frameLumaBytes)
            var currGray = [UInt8](repeating: 0, count: frameLumaBytes)
            var hasPrevGray = false

            var lumaHistoryFlat: [UInt8] = []
            lumaHistoryFlat.reserveCapacity(min(15_000_000, estimatedSamples * frameLumaBytes))
            let maxLumaHistoryBytes = 15_500_000

            var timestamps: [Double] = []
            var gmcDx: [Float] = []
            var gmcDy: [Float] = []
            var frameDetOffsets: [Int32] = [0]
            var allDetections: [CachedTrackDetection] = []
            var allDescriptors: [Float] = []

            // Hardware Apple Vision Visual Tracker (tracks ANY arbitrary textured object forward from anchor!)
            let sequenceHandler = VNSequenceRequestHandler()
            var vnTrackRequest: VNTrackObjectRequest? = nil
            var visionTrackedBoxes: [(box: CGRect, conf: Float, desc: [Float]?)?] = []
            visionTrackedBoxes.reserveCapacity(estimatedSamples)

            timestamps.reserveCapacity(estimatedSamples)
            gmcDx.reserveCapacity(estimatedSamples)
            gmcDy.reserveCapacity(estimatedSamples)
            frameDetOffsets.reserveCapacity(estimatedSamples + 1)

            var lastSampledTime: Double = -10.0
            var processedSampleCount: Int = 0
            var yoloAllowed = Self.canSafelyRunYOLO()
            var lumaHistoryComplete = true

            while true {
                if Task.isCancelled {
                    throw MotionTrackError.cancelled
                }

                var reachedEnd = false

                autoreleasepool {
                    guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else {
                        reachedEnd = true
                        return
                    }

                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let ptsSec = pts.seconds.isFinite ? max(0.0, pts.seconds) : (lastSampledTime + minSampleInterval)

                    // Skip intermediate frames to honor bounded analysisFPS (always retain t=0, anchor frame, and near end)
                    let isNearEnd = (duration - ptsSec) <= (minSampleInterval * 0.65)
                    let isNearAnchor = abs(ptsSec - anchorTimestamp) <= (minSampleInterval * 0.55)
                    if hasPrevGray && (ptsSec - lastSampledTime) < (minSampleInterval * 0.92) && !isNearEnd && !isNearAnchor {
                        return
                    }
                    if hasPrevGray && ptsSec <= lastSampledTime + 1e-4 {
                        return
                    }

                    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return
                    }

                    if processedSampleCount % 16 == 0 {
                        let availBytes = CompositionMemoryBudget.availableBytes()
                        if availBytes > 0 && availBytes < 95_000_000 {
                            YOLODetectionEngine.shared.releaseTransientCaches(unloadPrimaryToo: true)
                            yoloAllowed = false
                        } else if availBytes > 0 && availBytes < 170_000_000 {
                            yoloAllowed = false
                        }
                        if ProcessInfo.processInfo.thermalState == .critical {
                            yoloAllowed = false
                        }
                    }

                    // 1. Hardware Apple Vision VNTrackObjectRequest (.accurate) BEFORE CPU pixel-buffer locking
                    var vnBoxResult: (box: CGRect, conf: Float)? = nil
                    if vnTrackRequest == nil && ptsSec >= anchorTimestamp - (minSampleInterval * 0.60) {
                        let initBox = selectedSubject.boundingBox
                        let visionRect = CGRect(
                            x: max(0.0, min(0.98, initBox.minX)),
                            y: max(0.0, min(0.98, 1.0 - initBox.maxY)),
                            width: max(0.02, min(1.0, initBox.width)),
                            height: max(0.02, min(1.0, initBox.height))
                        )
                        let obs = VNDetectedObjectObservation(boundingBox: visionRect)
                        let req = VNTrackObjectRequest(detectedObjectObservation: obs)
                        req.trackingLevel = .accurate
                        vnTrackRequest = req
                        // Prime sequence tracker on the anchor frame
                        try? sequenceHandler.perform([req], on: pixelBuffer, orientation: cgOrientation)
                        if let res = req.results?.first as? VNDetectedObjectObservation, res.confidence >= 0.30 {
                            req.inputObservation = res
                            vnBoxResult = (VideoUprightCoordinateMapper.visionToUprightTopLeft(res.boundingBox), res.confidence)
                        } else {
                            vnBoxResult = (initBox, 0.92)
                        }
                    } else if let req = vnTrackRequest {
                        try? sequenceHandler.perform([req], on: pixelBuffer, orientation: cgOrientation)
                        if let res = req.results?.first as? VNDetectedObjectObservation, res.confidence >= 0.30 {
                            req.inputObservation = res
                            let uprightBox = VideoUprightCoordinateMapper.visionToUprightTopLeft(res.boundingBox)
                            if uprightBox.width >= 0.02 && uprightBox.height >= 0.02 {
                                vnBoxResult = (uprightBox, res.confidence)
                            }
                        }
                    }

                    // 2. Hybrid Semantic Detection (Apple Vision Human/Face/Animal + YOLO12) on unlocked IOSurface
                    let semanticCandidates = self.detectSemanticCandidatesUnlocked(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        allowYOLO: yoloAllowed
                    )

                    // 3. Strictly scoped CPU ReadOnly Lock ONLY for C++20 NEON NV12 raw plane reads!
                    var stepDx: Float = 0
                    var stepDy: Float = 0
                    var detItems: [RawDetectedItem] = []
                    var vnDesc: [Float]? = nil

                    if CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess {
                        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

                        let isPlanar = CVPixelBufferIsPlanar(pixelBuffer) && CVPixelBufferGetPlaneCount(pixelBuffer) >= 2
                        let rawW = isPlanar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : 0
                        let rawH = isPlanar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : 0
                        let yRowBytes = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : 0
                        let cRowBytes = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) : 0
                        let yPtr = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self) : nil
                        let cbcrPtr = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) : nil

                        if let yBase = yPtr, rawW > 4, rawH > 4 {
                            NativeVideoMotionBridge.downsampleNV12LumaUpright(
                                yPlane: yBase,
                                rawWidth: rawW,
                                rawHeight: rawH,
                                yRowBytes: yRowBytes,
                                orientationCode: exifCode,
                                dstGray: &currGray,
                                dstWidth: gmcW,
                                dstHeight: gmcH
                            )
                            if lumaHistoryComplete && (lumaHistoryFlat.count + frameLumaBytes) <= maxLumaHistoryBytes {
                                lumaHistoryFlat.append(contentsOf: currGray)
                            } else {
                                lumaHistoryComplete = false
                            }
                            if hasPrevGray {
                                let motion = NativeVideoMotionBridge.estimateGlobalMotion(
                                    prevGray: prevGray,
                                    currGray: currGray,
                                    width: gmcW,
                                    height: gmcH
                                )
                                if motion.inlierRatio >= 0.35 {
                                    stepDx = motion.dx
                                    stepDy = motion.dy
                                }
                            }
                            swap(&prevGray, &currGray)
                            hasPrevGray = true
                        } else if lumaHistoryComplete && (lumaHistoryFlat.count + frameLumaBytes) <= maxLumaHistoryBytes {
                            // Keep luma history frame count strictly locked 1:1 with `timestamps`
                            lumaHistoryFlat.append(contentsOf: prevGray)
                        } else {
                            lumaHistoryComplete = false
                        }

                        detItems = self.extractDescriptorsLocked(
                            candidates: semanticCandidates,
                            yPtr: yPtr,
                            yRowBytes: yRowBytes,
                            cbcrPtr: cbcrPtr,
                            cbcrRowBytes: cRowBytes,
                            rawW: rawW,
                            rawH: rawH,
                            exifCode: exifCode,
                            extractDescriptors: true
                        )

                        if let vBox = vnBoxResult, let yBase = yPtr, rawW > 4, rawH > 4 {
                            vnDesc = NativeVideoMotionBridge.extractNV12Descriptor(
                                yPlane: yBase,
                                yRowBytes: yRowBytes,
                                cbcrPlane: cbcrPtr,
                                cbcrRowBytes: cRowBytes,
                                rawWidth: rawW,
                                rawHeight: rawH,
                                orientationCode: exifCode,
                                uprightBox: vBox.box
                            )
                        }
                    }

                    timestamps.append(ptsSec)
                    gmcDx.append(stepDx)
                    gmcDy.append(stepDy)
                    if let vBox = vnBoxResult {
                        visionTrackedBoxes.append((vBox.box, vBox.conf, vnDesc))
                    } else {
                        visionTrackedBoxes.append(nil)
                    }

                    for item in detItems {
                        allDetections.append(item.det)
                        if let desc = item.descriptor, desc.count == NVMTDescriptorDimension {
                            allDescriptors.append(contentsOf: desc)
                        } else {
                            allDescriptors.append(contentsOf: repeatElement(0, count: NVMTDescriptorDimension))
                        }
                    }
                    frameDetOffsets.append(Int32(allDetections.count))

                    lastSampledTime = ptsSec
                    processedSampleCount += 1

                    let prog = min(0.95, max(0.02, (ptsSec / max(0.1, duration)) * 0.94))
                    progressHandler(prog)
                }

                if reachedEnd {
                    break
                }
            }

            guard !timestamps.isEmpty else {
                throw MotionTrackError.noFramesDecoded
            }

            let baseGraph = CachedVideoTrackGraph(
                assetCacheKey: cacheKey,
                uprightWidth: Double(uprightSize.width),
                uprightHeight: Double(uprightSize.height),
                durationSeconds: duration,
                analysisFPS: analysisFPS,
                timestamps: timestamps,
                gmcDx: gmcDx,
                gmcDy: gmcDy,
                frameDetOffsets: frameDetOffsets,
                detections: allDetections,
                descriptorsFlat: allDescriptors
            )

            // 4. Bidirectional C++20 NEON Multi-Scale ZNCC Visual Patch Tracker (covers backward anchor->0 AND forward!)
            let anchorIdx = baseGraph.nearestFrameIndex(to: anchorTimestamp)
            var cppVisualDets: [NVMTDetectionC]? = nil
            if lumaHistoryComplete && lumaHistoryFlat.count == timestamps.count * frameLumaBytes {
                cppVisualDets = NativeVideoMotionBridge.trackVisualPatchBidirectional(
                    numFrames: timestamps.count,
                    lumaFramesFlat: lumaHistoryFlat,
                    width: gmcW,
                    height: gmcH,
                    gmcDx: gmcDx,
                    gmcDy: gmcDy,
                    anchorFrameIdx: anchorIdx,
                    anchorBox: selectedSubject.boundingBox,
                    categoryId: selectedSubject.category.rawValue
                )
            }
            // Free luma history immediately after C++20 bidirectional visual pass
            lumaHistoryFlat.removeAll(keepingCapacity: false)

            // 5. Fuse Apple Vision VNTrackObjectRequest + C++20 Bidirectional ZNCC into graph!
            let anchorVisionDesc = (anchorIdx < visionTrackedBoxes.count) ? visionTrackedBoxes[anchorIdx]?.desc : nil
            let fallbackDesc = selectedSubject.descriptor ?? anchorVisionDesc
            let targetCatRaw = selectedSubject.category.rawValue
            let targetLabel = selectedSubject.label
            var fusedVisual: [(det: CachedTrackDetection, descriptor: [Float]?)?] = Array(repeating: nil, count: timestamps.count)

            for f in 0..<timestamps.count {
                let vnEntry = (f < visionTrackedBoxes.count) ? visionTrackedBoxes[f] : nil
                let cppEntry: NVMTDetectionC? = {
                    guard let arr = cppVisualDets, f < arr.count, arr[f].confidence >= 0.30 else { return nil }
                    return arr[f]
                }()

                if let vn = vnEntry, vn.conf >= 0.36 {
                    // If C++ ZNCC agrees closely with Vision tracker, boost confidence & stabilize box!
                    var box = vn.box
                    var conf = min(0.95, max(0.55, vn.conf))
                    if let cpp = cppEntry {
                        let cppBox = CGRect(
                            x: Double(cpp.cx - cpp.w * 0.5),
                            y: Double(cpp.cy - cpp.h * 0.5),
                            width: Double(cpp.w),
                            height: Double(cpp.h)
                        )
                        if Self.rectIoU(vn.box, cppBox) >= 0.25 {
                            // Consensus lock between Apple Vision & C++20 ZNCC!
                            box = CGRect(
                                x: vn.box.minX * 0.65 + cppBox.minX * 0.35,
                                y: vn.box.minY * 0.65 + cppBox.minY * 0.35,
                                width: vn.box.width * 0.65 + cppBox.width * 0.35,
                                height: vn.box.height * 0.65 + cppBox.height * 0.35
                            )
                            conf = 0.94
                        }
                    }
                    let det = CachedTrackDetection(
                        cx: Float(box.midX),
                        cy: Float(box.midY),
                        w: Float(box.width),
                        h: Float(box.height),
                        headY: -1.0,
                        confidence: conf,
                        categoryRaw: targetCatRaw,
                        label: targetLabel
                    )
                    fusedVisual[f] = (det, vn.desc ?? fallbackDesc)
                } else if let cpp = cppEntry {
                    let det = CachedTrackDetection(
                        cx: cpp.cx,
                        cy: cpp.cy,
                        w: cpp.w,
                        h: cpp.h,
                        headY: -1.0,
                        confidence: cpp.confidence,
                        categoryRaw: targetCatRaw,
                        label: targetLabel
                    )
                    fusedVisual[f] = (det, fallbackDesc)
                }
            }

            progressHandler(0.99)
            return baseGraph.mergingVisualDetections(fusedVisual)
        }.value
    }

    // MARK: - Hybrid Detector Helpers (NV12 Zero-Copy + iOS 17 Foreground Mask + Class-Aware NMS <= 12 boxes)

    private struct RawDetectedItem {
        let det: CachedTrackDetection
        let descriptor: [Float]?
    }

    private typealias RawCandidateTuple = (box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)

    private func detectHybridOnNV12(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        exifCode: Int32,
        allowYOLO: Bool,
        extractDescriptors: Bool,
        extraForegroundBoxes: [CGRect] = []
    ) -> [RawDetectedItem] {
        var candidates = detectSemanticCandidatesUnlocked(
            pixelBuffer: pixelBuffer,
            cgOrientation: cgOrientation,
            allowYOLO: allowYOLO
        )
        for fgBox in extraForegroundBoxes {
            let covered = candidates.contains { Self.rectIoU($0.box, fgBox) > 0.38 }
            if !covered {
                candidates.append((fgBox, -1.0, 0.78, .object, "Vật thể"))
            }
        }
        let merged = Self.classAwareNMS(candidates, maxCount: maxDetectionsPerFrame)

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return extractDescriptorsLocked(
                candidates: merged,
                yPtr: nil,
                yRowBytes: 0,
                cbcrPtr: nil,
                cbcrRowBytes: 0,
                rawW: 0,
                rawH: 0,
                exifCode: exifCode,
                extractDescriptors: extractDescriptors
            )
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let isPlanar = CVPixelBufferIsPlanar(pixelBuffer) && CVPixelBufferGetPlaneCount(pixelBuffer) >= 2
        let yPtr = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self) : nil
        let cbcrPtr = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) : nil
        let rawW = isPlanar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : 0
        let rawH = isPlanar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : 0
        let yRow = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : 0
        let cRow = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) : 0

        return extractDescriptorsLocked(
            candidates: merged,
            yPtr: yPtr,
            yRowBytes: yRow,
            cbcrPtr: cbcrPtr,
            cbcrRowBytes: cRow,
            rawW: rawW,
            rawH: rawH,
            exifCode: exifCode,
            extractDescriptors: extractDescriptors
        )
    }

    private func detectSemanticCandidatesUnlocked(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        allowYOLO: Bool
    ) -> [RawCandidateTuple] {
        var rawCandidates: [RawCandidateTuple] = []

        // 1. Apple Vision ANE: Human full bodies + Faces (for headroom) + Animals
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let faceReq = VNDetectFaceRectanglesRequest()
        let animalReq = VNRecognizeAnimalsRequest()

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
        try? handler.perform([humanReq, faceReq, animalReq])

        let faceBoxes: [CGRect] = (faceReq.results ?? []).map {
            VideoUprightCoordinateMapper.visionToUprightTopLeft($0.boundingBox)
        }

        if let humans = humanReq.results {
            for obs in humans where obs.confidence >= 0.30 {
                let box = VideoUprightCoordinateMapper.visionToUprightTopLeft(obs.boundingBox)
                guard box.width * box.height >= 0.004 else { continue }
                let headY = Self.matchHeadY(forPersonBox: box, faces: faceBoxes)
                rawCandidates.append((box, headY, obs.confidence, .person, "Người"))
            }
        }

        if let animals = animalReq.results {
            for obs in animals where obs.confidence >= 0.35 {
                let box = VideoUprightCoordinateMapper.visionToUprightTopLeft(obs.boundingBox)
                guard box.width * box.height >= 0.005 else { continue }
                rawCandidates.append((box, -1.0, obs.confidence, .animal, "Thú cưng"))
            }
        }

        // 2. CoreML YOLO12 (80 COCO classes)
        if allowYOLO {
            let cancel = CompositionAnalysisCancellation(softTimeoutSeconds: 0.45)
            let yoloDets = YOLODetectionEngine.shared.detectObjects(
                pixelBuffer: pixelBuffer,
                orientation: cgOrientation,
                cancellation: cancel
            )
            for cand in yoloDets where !cand.isAttentionRegion && cand.confidence >= 0.20 {
                let box = cand.boundingBox
                guard box.width >= 0.025, box.height >= 0.025, box.width * box.height >= 0.0035 else { continue }
                let mapped = Self.mapCategory(cand.category, label: cand.label)
                let headY: Float = (mapped == .person) ? Self.matchHeadY(forPersonBox: box, faces: faceBoxes) : -1.0
                rawCandidates.append((box, headY, cand.confidence, mapped, cand.label))
            }
        }

        // Fallback: synthesize upper-body box from close-up face when full body wasn't returned
        for face in faceBoxes where face.width * face.height >= 0.004 {
            let covered = rawCandidates.contains { $0.cat == .person && $0.box.intersects(face) }
            if !covered {
                let expanded = CGRect(
                    x: max(0.0, face.minX - face.width * 0.55),
                    y: max(0.0, face.minY - face.height * 0.20),
                    width: min(1.0, face.width * 2.10),
                    height: min(1.0, face.height * 2.40)
                ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                rawCandidates.append((expanded, Float(face.minY), 0.72, .person, "Người"))
            }
        }

        return Self.classAwareNMS(rawCandidates, maxCount: maxDetectionsPerFrame)
    }

    private func extractDescriptorsLocked(
        candidates: [RawCandidateTuple],
        yPtr: UnsafePointer<UInt8>?,
        yRowBytes: Int,
        cbcrPtr: UnsafePointer<UInt8>?,
        cbcrRowBytes: Int,
        rawW: Int,
        rawH: Int,
        exifCode: Int32,
        extractDescriptors: Bool
    ) -> [RawDetectedItem] {
        var output: [RawDetectedItem] = []
        output.reserveCapacity(candidates.count)
        for m in candidates {
            let cached = CachedTrackDetection(
                cx: Float(m.box.midX),
                cy: Float(m.box.midY),
                w: Float(m.box.width),
                h: Float(m.box.height),
                headY: m.headY,
                confidence: m.conf,
                categoryRaw: m.cat.rawValue,
                label: m.label
            )
            var desc: [Float]? = nil
            if extractDescriptors, let yBase = yPtr, rawW > 4, rawH > 4 {
                desc = NativeVideoMotionBridge.extractNV12Descriptor(
                    yPlane: yBase,
                    yRowBytes: yRowBytes,
                    cbcrPlane: cbcrPtr,
                    cbcrRowBytes: cbcrRowBytes,
                    rawWidth: rawW,
                    rawHeight: rawH,
                    orientationCode: exifCode,
                    uprightBox: m.box
                )
            }
            output.append(RawDetectedItem(det: cached, descriptor: desc))
        }
        return output
    }

    /// iOS 17+ Neural Foreground Instance Segmentation: discovers arbitrary foreground objects (toys,
    /// cases, mugs, products, gadgets) in < 5ms with tight pixel bounding boxes.
    private static func detectForegroundInstanceBoxes(in uprightCGImage: CGImage) -> [CGRect] {
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: uprightCGImage, orientation: .up, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return []
        }
        guard let obs = req.results?.first, !obs.allInstances.isEmpty else {
            return []
        }
        let maskBuffer = obs.instanceMask
        guard CVPixelBufferGetPixelFormatType(maskBuffer) == kCVPixelFormatType_OneComponent8 else {
            return []
        }

        guard CVPixelBufferLockBaseAddress(maskBuffer, .readOnly) == kCVReturnSuccess else {
            return []
        }
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

        let w = CVPixelBufferGetWidth(maskBuffer)
        let h = CVPixelBufferGetHeight(maskBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(maskBuffer)
        guard w > 8, h > 8, let base = CVPixelBufferGetBaseAddress(maskBuffer) else {
            return []
        }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        var minX = [Int](repeating: w, count: 256)
        var minY = [Int](repeating: h, count: 256)
        var maxX = [Int](repeating: -1, count: 256)
        var maxY = [Int](repeating: -1, count: 256)
        var counts = [Int](repeating: 0, count: 256)

        // Subsample stride 2 for < 0.3ms scan over mask
        let strideStep = (max(w, h) > 360) ? 2 : 1
        var y = 0
        while y < h {
            let row = ptr + y * rowBytes
            var x = 0
            while x < w {
                let id = Int(row[x])
                if id > 0 {
                    if x < minX[id] { minX[id] = x }
                    if x > maxX[id] { maxX[id] = x }
                    if y < minY[id] { minY[id] = y }
                    if y > maxY[id] { maxY[id] = y }
                    counts[id] += 1
                }
                x += strideStep
            }
            y += strideStep
        }

        var boxes: [CGRect] = []
        let invW = 1.0 / Double(w)
        let invH = 1.0 / Double(h)
        for id in obs.allInstances where id > 0 && id < 256 {
            guard counts[id] >= 12, maxX[id] > minX[id], maxY[id] > minY[id] else { continue }
            let bx = Double(minX[id]) * invW
            let by = Double(minY[id]) * invH
            let bw = Double(maxX[id] - minX[id] + strideStep) * invW
            let bh = Double(maxY[id] - minY[id] + strideStep) * invH
            let area = bw * bh
            guard bw >= 0.04, bh >= 0.04, area >= 0.006, area <= 0.88 else { continue }
            // Pad slightly by 3% so visual patch has crisp contour boundary
            let padX = bw * 0.03
            let padY = bh * 0.03
            let padded = CGRect(
                x: max(0.0, bx - padX),
                y: max(0.0, by - padY),
                width: min(1.0, bw + padX * 2.0),
                height: min(1.0, bh + padY * 2.0)
            ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            boxes.append(padded)
        }
        return boxes
    }

    private func runVisionOnlyOnCGImage(_ cgImage: CGImage) -> [MotionDetectedSubject] {
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let faceReq = VNDetectFaceRectanglesRequest()
        let animalReq = VNRecognizeAnimalsRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([humanReq, faceReq, animalReq])

        let faces = (faceReq.results ?? []).map { VideoUprightCoordinateMapper.visionToUprightTopLeft($0.boundingBox) }
        var raw: [(box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)] = []
        for h in (humanReq.results ?? []) where h.confidence >= 0.30 {
            let box = VideoUprightCoordinateMapper.visionToUprightTopLeft(h.boundingBox)
            raw.append((box, Self.matchHeadY(forPersonBox: box, faces: faces), h.confidence, .person, "Người"))
        }
        for a in (animalReq.results ?? []) where a.confidence >= 0.35 {
            let box = VideoUprightCoordinateMapper.visionToUprightTopLeft(a.boundingBox)
            raw.append((box, -1.0, a.confidence, .animal, "Thú cưng"))
        }
        let merged = Self.classAwareNMS(raw, maxCount: maxDetectionsPerFrame)
        return merged.enumerated().map { idx, m in
            MotionDetectedSubject(
                id: "vpick_\(idx)",
                boundingBox: m.box,
                headY: m.headY >= 0 ? Double(m.headY) : nil,
                category: m.cat,
                confidence: m.conf,
                localIndex: idx,
                label: m.label
            )
        }
    }

    private static func matchHeadY(forPersonBox box: CGRect, faces: [CGRect]) -> Float {
        var bestFaceTop: Double? = nil
        for f in faces {
            let centerInUpper = box.contains(CGPoint(x: f.midX, y: f.midY)) && f.midY <= box.minY + box.height * 0.45
            if centerInUpper {
                let top = max(0.0, f.minY - f.height * 0.22)
                if bestFaceTop == nil || top < bestFaceTop! {
                    bestFaceTop = top
                }
            }
        }
        return bestFaceTop.map(Float.init) ?? Float(box.minY)
    }

    private static func mapCategory(_ cat: NeuralSubjectCategory, label: String) -> MotionSubjectCategory {
        switch cat {
        case .human, .face: return .person
        case .animal: return .animal
        case .foregroundObject, .general:
            let lower = label.lowercased()
            if lower.contains("car") || lower.contains("bus") || lower.contains("truck")
                || lower.contains("motor") || lower.contains("bike") || lower.contains("bicycle")
                || lower.contains("xe") {
                return .vehicle
            }
            return .object
        }
    }

    private static func classAwareNMS(
        _ items: [(box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)],
        maxCount: Int
    ) -> [(box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)] {
        guard !items.isEmpty else { return [] }
        // Sort by confidence + slight boost for person/animal clarity
        let sorted = items.sorted { lhs, rhs in
            let lBoost: Float = (lhs.cat == .person ? 0.08 : (lhs.cat == .animal ? 0.04 : 0.0))
            let rBoost: Float = (rhs.cat == .person ? 0.08 : (rhs.cat == .animal ? 0.04 : 0.0))
            return (lhs.conf + lBoost) > (rhs.conf + rBoost)
        }

        var kept: [(box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)] = []
        kept.reserveCapacity(min(maxCount, sorted.count))

        for cand in sorted {
            var mergedIntoExisting = false
            for i in kept.indices {
                let iou = rectIoU(kept[i].box, cand.box)
                if iou > 0.52 && (kept[i].cat == cand.cat || kept[i].cat == .object || cand.cat == .object) {
                    // Preserve tighter headY if one detector found a face anchor
                    if kept[i].headY < 0 && cand.headY >= 0 {
                        kept[i].headY = cand.headY
                    }
                    mergedIntoExisting = true
                    break
                }
            }
            if !mergedIntoExisting {
                kept.append(cand)
                if kept.count >= maxCount {
                    break
                }
            }
        }
        return kept
    }

    private static func rectIoU(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let ia = Double(inter.width * inter.height)
        let ua = Double(a.width * a.height + b.width * b.height) - ia
        return ua > 1e-8 ? (ia / ua) : 0
    }

    private static func resolveUserAnchor(
        atFrame frameIdx: Int,
        timestamp: Double,
        selected: MotionDetectedSubject,
        frameSubjects: [MotionDetectedSubject],
        isInitial: Bool
    ) -> MotionTrackUserAnchor {
        var bestIdx = -1
        var bestScore = 0.0
        for s in frameSubjects {
            let iou = rectIoU(selected.boundingBox, s.boundingBox)
            let centerDist = hypot(selected.boundingBox.midX - s.boundingBox.midX, selected.boundingBox.midY - s.boundingBox.midY)
            let score = iou - Double(centerDist) * 0.45
            if iou >= 0.25 && score > bestScore {
                bestScore = score
                bestIdx = s.localIndex
            }
        }
        if bestIdx >= 0, let matched = frameSubjects.first(where: { $0.localIndex == bestIdx }) {
            return MotionTrackUserAnchor(
                timestamp: timestamp,
                frameIndex: frameIdx,
                detIndex: matched.localIndex,
                boundingBox: matched.boundingBox,
                headY: matched.headY ?? selected.headY,
                category: matched.category,
                descriptor: matched.descriptor ?? selected.descriptor,
                isInitialAnchor: isInitial
            )
        }
        return MotionTrackUserAnchor(
            timestamp: timestamp,
            frameIndex: frameIdx,
            detIndex: -1,
            boundingBox: selected.boundingBox,
            headY: selected.headY,
            category: selected.category,
            descriptor: selected.descriptor,
            isInitialAnchor: isInitial
        )
    }

    private static func canSafelyRunYOLO() -> Bool {
        if ProcessInfo.processInfo.thermalState == .critical || ProcessInfo.processInfo.isLowPowerModeEnabled {
            return false
        }
        return CompositionMemoryBudget.hasHeadroom(minimumBytes: 180_000_000)
    }

    /// Converts an upright single-frame CGImage into a compact NV12 CVPixelBuffer for unified detection + descriptor extraction.
    private static func makeCompactNV12Buffer(from cgImage: CGImage) -> CVPixelBuffer? {
        let w = max(2, cgImage.width & ~1)
        let h = max(2, cgImage.height & ~1)
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            w, h,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let outBuffer = pb else { return nil }
        let ciImage = CIImage(cgImage: cgImage)
        Self.previewGPUContext.render(ciImage, to: outBuffer)
        return outBuffer
    }

    // MARK: - Short Background Task Guard (Protects Analysis When Switching Apps Briefly)

    #if canImport(UIKit) && os(iOS)
    private final class BackgroundTaskTokenBox: @unchecked Sendable {
        private let lock = NSLock()
        var id: UIBackgroundTaskIdentifier = .invalid

        func set(_ newID: UIBackgroundTaskIdentifier) {
            lock.withLock { id = newID }
        }

        func takeAndInvalidate() -> UIBackgroundTaskIdentifier {
            lock.withLock {
                let current = id
                id = .invalid
                return current
            }
        }
    }

    @MainActor
    private func beginBackgroundProtection() -> BackgroundTaskTokenBox {
        let box = BackgroundTaskTokenBox()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "AlignMotionTrackAnalyze") {
            let expired = box.takeAndInvalidate()
            if expired != .invalid {
                UIApplication.shared.endBackgroundTask(expired)
            }
        }
        box.set(taskID)
        return box
    }

    @MainActor
    private static func endBackgroundProtection(_ box: BackgroundTaskTokenBox) {
        let active = box.takeAndInvalidate()
        if active != .invalid {
            UIApplication.shared.endBackgroundTask(active)
        }
    }
    #else
    private func beginBackgroundProtection() async -> Int { 0 }
    private static func endBackgroundProtection(_ taskID: Int) { _ = taskID }
    #endif
}
