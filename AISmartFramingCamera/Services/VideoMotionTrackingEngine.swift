import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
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
                guard let nv12 = Self.makeCompactNV12Buffer(from: cgImage) else {
                    return self.runVisionOnlyOnCGImage(cgImage)
                }
                let rawDets = self.detectHybridOnNV12(
                    pixelBuffer: nv12,
                    cgOrientation: .up,
                    exifCode: 1,
                    allowYOLO: Self.canSafelyRunYOLO(),
                    extractDescriptors: true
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

        let graph: CachedVideoTrackGraph
        if let cached = existingGraph, cached.assetCacheKey == cacheKey, cached.frameCount > 0 {
            progressHandler(0.84, "Sử dụng dữ liệu nhận diện đã lưu...")
            graph = cached
        } else if let diskSidecar = MotionTrackSidecarStore.load(forKey: cacheKey),
                  diskSidecar.graph.frameCount > 0 {
            progressHandler(0.84, "Đã nạp dữ liệu phân tích trước đó...")
            graph = diskSidecar.graph
        } else {
            graph = try await buildTrackGraphSinglePassNV12(
                videoURL: videoURL,
                cacheKey: cacheKey
            ) { p in
                progressHandler(p * 0.85, "Đang phân tích chuyển động...")
            }
        }

        try Task.checkCancellation()
        progressHandler(0.90, "Tối ưu đường lia mượt...")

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

        // Persist lightweight sidecar cache off the main thread so reopening avoids re-decoding
        let sidecar = MotionTrackSidecarPayload(
            graph: graph,
            anchors: result.anchors,
            config: config
        )
        Task.detached(priority: .utility) {
            MotionTrackSidecarStore.save(sidecar)
        }

        progressHandler(1.0, "Hoàn tất phân tích")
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
        return Self.resolveUserAnchor(
            atFrame: frameIdx,
            timestamp: graph.timestamps[frameIdx],
            selected: chosenSubject,
            frameSubjects: frameSubjects,
            isInitial: false
        )
    }

    // MARK: - 4. Instant GPU Live Preview Composition (iOS 16+ Async API, Zero Warnings)

    public func makeLivePreviewComposition(
        for videoURL: URL,
        plan: VideoMotionTrackExportPlan
    ) async throws -> AVVideoComposition {
        let asset = AVURLAsset(url: videoURL)
        let targetSize = plan.outputSize
        let targetBounds = CGRect(origin: .zero, size: targetSize)

        let baseComposition = try await AVVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let raw = request.sourceImage
                let ext = raw.extent
                guard ext.width > 1, ext.height > 1 else {
                    request.finish(with: raw, context: nil)
                    return
                }

                let normalized = raw.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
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

                let scaleX = targetSize.width / max(1.0, cropRect.width)
                let scaleY = targetSize.height / max(1.0, cropRect.height)
                let uniformScale = max(scaleX, scaleY)
                let scaled = cropped.transformed(by: CGAffineTransform(scaleX: uniformScale, y: uniformScale))
                let offX = (targetSize.width - cropRect.width * uniformScale) * 0.5
                let offY = (targetSize.height - cropRect.height * uniformScale) * 0.5
                let finalImage = scaled
                    .transformed(by: CGAffineTransform(translationX: offX, y: offY))
                    .cropped(to: targetBounds)

                request.finish(with: finalImage, context: nil)
            }
        )

        if let mutable = baseComposition.mutableCopy() as? AVMutableVideoComposition {
            mutable.renderSize = targetSize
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

    // MARK: - Internal Single-Pass NV12 Streaming Pipeline

    private func buildTrackGraphSinglePassNV12(
        videoURL: URL,
        cacheKey: String,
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

            // Compact upright luma buffer for C++20 NEON Global Camera Motion (short side <= 240px -> ~100 KB total!)
            let gmcScale = min(1.0, 240.0 / max(1.0, min(Double(uprightSize.width), Double(uprightSize.height))))
            let gmcW = max(32, Int(round(Double(uprightSize.width) * gmcScale)) & ~1)
            let gmcH = max(32, Int(round(Double(uprightSize.height) * gmcScale)) & ~1)
            var prevGray = [UInt8](repeating: 0, count: gmcW * gmcH)
            var currGray = [UInt8](repeating: 0, count: gmcW * gmcH)
            var hasPrevGray = false

            var timestamps: [Double] = []
            var gmcDx: [Float] = []
            var gmcDy: [Float] = []
            var frameDetOffsets: [Int32] = [0]
            var allDetections: [CachedTrackDetection] = []
            var allDescriptors: [Float] = []

            let estimatedSamples = max(16, Int(ceil(duration * analysisFPS)) + 4)
            timestamps.reserveCapacity(estimatedSamples)
            gmcDx.reserveCapacity(estimatedSamples)
            gmcDy.reserveCapacity(estimatedSamples)
            frameDetOffsets.reserveCapacity(estimatedSamples + 1)

            var lastSampledTime: Double = -10.0
            var processedSampleCount: Int = 0
            var yoloAllowed = Self.canSafelyRunYOLO()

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

                    // Skip intermediate frames to honor bounded analysisFPS (always retain t=0 and near end)
                    let isNearEnd = (duration - ptsSec) <= (minSampleInterval * 0.65)
                    if hasPrevGray && (ptsSec - lastSampledTime) < (minSampleInterval * 0.92) && !isNearEnd {
                        return
                    }
                    // Guard against duplicate PTS frames
                    if hasPrevGray && ptsSec <= lastSampledTime + 1e-4 {
                        return
                    }

                    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return
                    }

                    // Periodically re-check iOS Jetsam headroom & thermal state; gracefully step down from YOLO to 0-MB Vision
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

                    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

                    // 1. Downsample NV12 Plane 0 (Y) straight into upright luma for C++20 NEON GMC
                    let rawW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
                    let rawH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
                    let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
                    var stepDx: Float = 0
                    var stepDy: Float = 0

                    if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
                        let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
                        NativeVideoMotionBridge.downsampleNV12LumaUpright(
                            yPlane: yPtr,
                            rawWidth: rawW,
                            rawHeight: rawH,
                            yRowBytes: yRowBytes,
                            orientationCode: exifCode,
                            dstGray: &currGray,
                            dstWidth: gmcW,
                            dstHeight: gmcH
                        )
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
                    }

                    // 2. Hybrid Detection (YOLO12 + Vision Human/Face + VNRecognizeAnimalsRequest) + C++20 NV12 Descriptor
                    let detItems = self.detectHybridOnNV12Locked(
                        pixelBuffer: pixelBuffer,
                        cgOrientation: cgOrientation,
                        exifCode: exifCode,
                        allowYOLO: yoloAllowed,
                        extractDescriptors: true
                    )

                    timestamps.append(ptsSec)
                    gmcDx.append(stepDx)
                    gmcDy.append(stepDy)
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

                    let prog = min(0.99, max(0.02, ptsSec / max(0.1, duration)))
                    progressHandler(prog)
                }

                if reachedEnd {
                    break
                }
            }

            guard !timestamps.isEmpty else {
                throw MotionTrackError.noFramesDecoded
            }

            return CachedVideoTrackGraph(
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
        }.value
    }

    // MARK: - Hybrid Detector Helpers (NV12 Zero-Copy + Class-Aware NMS <= 12 boxes)

    private struct RawDetectedItem {
        let det: CachedTrackDetection
        let descriptor: [Float]?
    }

    private func detectHybridOnNV12(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        exifCode: Int32,
        allowYOLO: Bool,
        extractDescriptors: Bool
    ) -> [RawDetectedItem] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        return detectHybridOnNV12Locked(
            pixelBuffer: pixelBuffer,
            cgOrientation: cgOrientation,
            exifCode: exifCode,
            allowYOLO: allowYOLO,
            extractDescriptors: extractDescriptors
        )
    }

    private func detectHybridOnNV12Locked(
        pixelBuffer: CVPixelBuffer,
        cgOrientation: CGImagePropertyOrientation,
        exifCode: Int32,
        allowYOLO: Bool,
        extractDescriptors: Bool
    ) -> [RawDetectedItem] {
        var rawCandidates: [(box: CGRect, headY: Float, conf: Float, cat: MotionSubjectCategory, label: String)] = []

        // 1. Apple Vision ANE: Human full bodies + Faces (for headroom) + Animals (real VNRecognizeAnimalsRequest!)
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

        // 2. CoreML YOLO12 (80 COCO classes: catches people in hard poses, vehicles, sports balls, pets, objects!)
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

        // Fallback: if no human body box was found around a clear face (close-up portrait), synthesize upper-body box from face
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

        // 3. Class-Aware NMS keeping up to 12 clearest boxes
        let merged = Self.classAwareNMS(rawCandidates, maxCount: maxDetectionsPerFrame)

        // 4. Zero-copy C++20 NEON Spatial 3x3 YCbCr + Edge Descriptor extraction directly from locked NV12 planes!
        let isPlanar = CVPixelBufferIsPlanar(pixelBuffer) && CVPixelBufferGetPlaneCount(pixelBuffer) >= 2
        let yPtr = isPlanar
            ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self)
            : nil
        let cbcrPtr = isPlanar
            ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self)
            : nil
        let rawW = isPlanar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : 0
        let rawH = isPlanar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : 0
        let yRow = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : 0
        let cRow = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) : 0

        var output: [RawDetectedItem] = []
        output.reserveCapacity(merged.count)
        for m in merged {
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
                    yRowBytes: yRow,
                    cbcrPlane: cbcrPtr,
                    cbcrRowBytes: cRow,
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
        let ctx = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
        ctx.render(ciImage, to: outBuffer)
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
