import Foundation
import CoreGraphics

// MARK: - User-Facing Motion Tracking Options

public enum MotionTrackAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "Gốc"
    case ratio9_16 = "9:16"
    case ratio3_4 = "3:4"
    case ratio1_1 = "1:1"
    case ratio4_5 = "4:5"
    case ratio16_9 = "16:9"

    public var id: String { rawValue }

    /// Numeric width / height ratio, or nil for `.original`.
    public var numericAspect: CGFloat? {
        switch self {
        case .original: return nil
        case .ratio9_16: return 9.0 / 16.0
        case .ratio3_4: return 3.0 / 4.0
        case .ratio1_1: return 1.0
        case .ratio4_5: return 4.0 / 5.0
        case .ratio16_9: return 16.0 / 9.0
        }
    }
}

public enum MotionTrackFramingScale: String, CaseIterable, Identifiable, Codable, Sendable {
    case close = "Cận"
    case medium = "Trung"
    case wide = "Toàn"

    public var id: String { rawValue }

    /// Target fraction of crop height occupied by the tracked subject.
    public var targetSubjectHeightRatio: Float {
        switch self {
        case .close: return 0.56
        case .medium: return 0.44
        case .wide: return 0.30
        }
    }

    public var next: MotionTrackFramingScale {
        switch self {
        case .close: return .medium
        case .medium: return .wide
        case .wide: return .close
        }
    }
}

public enum MotionTrackSmoothness: String, CaseIterable, Identifiable, Codable, Sendable {
    case cinema = "Điện ảnh"
    case tight = "Bám sát"

    public var id: String { rawValue }

    public var nativeMode: Int32 {
        switch self {
        case .cinema: return NVMTSmoothModeCinema
        case .tight: return NVMTSmoothModeTight
        }
    }

    public var leadRoomGain: Float {
        switch self {
        case .cinema: return 0.065
        case .tight: return 0.035
        }
    }

    public var toggled: MotionTrackSmoothness {
        self == .cinema ? .tight : .cinema
    }
}

public enum MotionSubjectCategory: Int32, Codable, Sendable, Equatable {
    case custom = 0
    case person = 1
    case animal = 2
    case vehicle = 3
    case object = 4

    public var accessibilityLabel: String {
        switch self {
        case .custom: return "Vùng tự chọn"
        case .person: return "Người"
        case .animal: return "Thú cưng"
        case .vehicle: return "Phương tiện"
        case .object: return "Vật thể"
        }
    }
}

public struct MotionTrackConfig: Codable, Equatable, Sendable {
    public var aspectRatio: MotionTrackAspectRatio
    public var framingScale: MotionTrackFramingScale
    public var smoothness: MotionTrackSmoothness

    public init(
        aspectRatio: MotionTrackAspectRatio = .ratio9_16,
        framingScale: MotionTrackFramingScale = .medium,
        smoothness: MotionTrackSmoothness = .cinema
    ) {
        self.aspectRatio = aspectRatio
        self.framingScale = framingScale
        self.smoothness = smoothness
    }
}

// MARK: - Detected Subject & Multi-Anchor Constraint Models

public struct MotionDetectedSubject: Identifiable, Equatable, Sendable {
    public let id: String
    /// Upright top-left normalized bounding box in [0, 1] x [0, 1].
    public var boundingBox: CGRect
    /// Upright normalized top-of-head/face Y in [0, 1], if available.
    public var headY: Double?
    public var category: MotionSubjectCategory
    public var confidence: Float
    public var localIndex: Int
    public var label: String
    public var descriptor: [Float]?

    public init(
        id: String = UUID().uuidString,
        boundingBox: CGRect,
        headY: Double? = nil,
        category: MotionSubjectCategory,
        confidence: Float,
        localIndex: Int = -1,
        label: String = "",
        descriptor: [Float]? = nil
    ) {
        self.id = id
        self.boundingBox = boundingBox
        self.headY = headY
        self.category = category
        self.confidence = confidence
        self.localIndex = localIndex
        self.label = label.isEmpty ? category.accessibilityLabel : label
        self.descriptor = descriptor
    }
}

public struct MotionTrackUserAnchor: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let timestamp: Double
    public let frameIndex: Int
    public let detIndex: Int
    public let minX: Double
    public let minY: Double
    public let width: Double
    public let height: Double
    public let headY: Double?
    public let category: MotionSubjectCategory
    public let descriptor: [Float]?
    public let isInitialAnchor: Bool

    public var boundingBox: CGRect {
        CGRect(x: minX, y: minY, width: width, height: height)
    }

    public init(
        id: String = UUID().uuidString,
        timestamp: Double,
        frameIndex: Int,
        detIndex: Int,
        boundingBox: CGRect,
        headY: Double? = nil,
        category: MotionSubjectCategory,
        descriptor: [Float]? = nil,
        isInitialAnchor: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.frameIndex = frameIndex
        self.detIndex = detIndex
        self.minX = Double(boundingBox.minX)
        self.minY = Double(boundingBox.minY)
        self.width = Double(boundingBox.width)
        self.height = Double(boundingBox.height)
        self.headY = headY
        self.category = category
        self.descriptor = descriptor
        self.isInitialAnchor = isInitialAnchor
    }
}

public struct MotionTrackDiagnosticsSummary: Codable, Equatable, Sendable {
    public let totalFrames: Int
    public let lockedFrames: Int
    public let occludedFrames: Int
    public let lostFrames: Int
    public let reacquireCount: Int
    public let idSwitchRiskCount: Int

    public init(
        totalFrames: Int,
        lockedFrames: Int,
        occludedFrames: Int,
        lostFrames: Int,
        reacquireCount: Int,
        idSwitchRiskCount: Int
    ) {
        self.totalFrames = totalFrames
        self.lockedFrames = lockedFrames
        self.occludedFrames = occludedFrames
        self.lostFrames = lostFrames
        self.reacquireCount = reacquireCount
        self.idSwitchRiskCount = idSwitchRiskCount
    }

    public var lockedRatio: Double {
        guard totalFrames > 0 else { return 0 }
        return Double(lockedFrames) / Double(totalFrames)
    }
}

public enum MotionTrackError: LocalizedError, Sendable {
    case missingVideoTrack
    case videoTooShort
    case noFramesDecoded
    case insufficientDiskSpace(requiredMB: Int, availableMB: Int)
    case memoryPressureAbort
    case solverFailed
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Không tìm thấy luồng hình ảnh hợp lệ trong video."
        case .videoTooShort:
            return "Video quá ngắn (< 0,4 giây) để theo dõi chuyển động."
        case .noFramesDecoded:
            return "Không giải mã được khung hình nào từ video."
        case .insufficientDiskSpace(let req, let avail):
            return "Bộ nhớ trống không đủ để xuất video (cần khoảng \(req) MB, còn \(avail) MB)."
        case .memoryPressureAbort:
            return "Thiết bị đang thiếu RAM khả dụng. Hãy đóng bớt ứng dụng nền rồi thử lại."
        case .solverFailed:
            return "Không tính được quỹ đạo theo dõi hợp lệ cho chủ thể này."
        case .cancelled:
            return "Đã hủy theo dõi chuyển động."
        }
    }
}

// MARK: - Upright Coordinate Mapper (Single Source of Truth for UI, Vision, C++, and CoreImage)

public enum VideoUprightCoordinateMapper {
    /// Returns even upright pixel dimensions after applying AVAssetTrack.preferredTransform.
    public static func uprightSize(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> CGSize {
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let w = max(2, Int(round(abs(transformed.width))) & ~1)
        let h = max(2, Int(round(abs(transformed.height))) & ~1)
        return CGSize(width: w, height: h)
    }

    /// Maps AVAssetTrack.preferredTransform -> EXIF orientation code (1..8, identical to CGImagePropertyOrientation.rawValue).
    public static func exifOrientationCode(from t: CGAffineTransform) -> Int32 {
        let a = t.a, b = t.b, c = t.c, d = t.d
        if a > 0.5 && abs(b) < 0.5 && abs(c) < 0.5 && d > 0.5 { return 1 }       // .up
        if a < -0.5 && abs(b) < 0.5 && abs(c) < 0.5 && d > 0.5 { return 2 }      // .upMirrored
        if a < -0.5 && abs(b) < 0.5 && abs(c) < 0.5 && d < -0.5 { return 3 }     // .down
        if a > 0.5 && abs(b) < 0.5 && abs(c) < 0.5 && d < -0.5 { return 4 }      // .downMirrored
        if abs(a) < 0.5 && b > 0.5 && c > 0.5 && abs(d) < 0.5 { return 5 }       // .leftMirrored (transpose)
        if abs(a) < 0.5 && b > 0.5 && c < -0.5 && abs(d) < 0.5 { return 6 }      // .right (90 CW)
        if abs(a) < 0.5 && b < -0.5 && c < -0.5 && abs(d) < 0.5 { return 7 }     // .rightMirrored (anti-transpose)
        if abs(a) < 0.5 && b < -0.5 && c > 0.5 && abs(d) < 0.5 { return 8 }      // .left (90 CCW)

        let angleDeg = atan2(b, a) * 180.0 / .pi
        if angleDeg > 45.0 && angleDeg <= 135.0 { return 6 }
        if angleDeg < -45.0 && angleDeg >= -135.0 { return 8 }
        if abs(angleDeg) > 135.0 { return 3 }
        return 1
    }

    /// Converts Apple Vision normalized bottom-left rect -> upright top-left normalized rect clamped in [0, 1].
    public static func visionToUprightTopLeft(_ visionRect: CGRect) -> CGRect {
        let minX = max(0.0, min(1.0, Double(visionRect.minX)))
        let maxX = max(minX, min(1.0, Double(visionRect.maxX)))
        let topY = max(0.0, min(1.0, 1.0 - Double(visionRect.maxY)))
        let botY = max(topY, min(1.0, 1.0 - Double(visionRect.minY)))
        return CGRect(x: minX, y: topY, width: max(0.005, maxX - minX), height: max(0.005, botY - topY))
    }

    /// Converts upright top-left normalized crop rect -> CoreImage bottom-left pixel rect strictly within [0, W] x [0, H].
    public static func uprightNormalizedToCoreImagePixelRect(
        _ normRect: CGRect,
        uprightPixelSize: CGSize
    ) -> CGRect {
        let W = max(2.0, Double(uprightPixelSize.width))
        let H = max(2.0, Double(uprightPixelSize.height))
        let w = max(2.0, min(W, Double(normRect.width) * W))
        let h = max(2.0, min(H, Double(normRect.height) * H))
        let x = max(0.0, min(W - w, Double(normRect.minX) * W))
        let ciY = max(0.0, min(H - h, (1.0 - Double(normRect.maxY)) * H))
        return CGRect(x: x, y: ciY, width: w, height: h)
    }

    /// Computes the exact aspect-fitted video rect inside a SwiftUI viewport container.
    public static func fittedVideoRect(videoDisplaySize: CGSize, in containerSize: CGSize) -> CGRect {
        let vw = max(1.0, videoDisplaySize.width)
        let vh = max(1.0, videoDisplaySize.height)
        let cw = max(1.0, containerSize.width)
        let ch = max(1.0, containerSize.height)
        let scale = min(cw / vw, ch / vh)
        let rw = vw * scale
        let rh = vh * scale
        return CGRect(x: (cw - rw) * 0.5, y: (ch - rh) * 0.5, width: rw, height: rh)
    }

    /// Maps an upright top-left normalized box [0, 1] into view coordinates inside a fitted video frame of `stageSize`.
    public static func uprightNormalizedToViewRect(_ normRect: CGRect, in stageSize: CGSize) -> CGRect {
        let w = max(1.0, stageSize.width)
        let h = max(1.0, stageSize.height)
        let x = max(0.0, min(w, normRect.minX * w))
        let y = max(0.0, min(h, normRect.minY * h))
        let rw = max(1.0, min(w - x, normRect.width * w))
        let rh = max(1.0, min(h - y, normRect.height * h))
        return CGRect(x: x, y: y, width: rw, height: rh)
    }

    /// Maps a SwiftUI tap location inside container -> upright normalized [0, 1] point on the video (nil if outside).
    public static func viewPointToNormalized(_ pt: CGPoint, fittedRect: CGRect) -> CGPoint? {
        guard fittedRect.width > 1, fittedRect.height > 1, fittedRect.contains(pt) else { return nil }
        let nx = (pt.x - fittedRect.minX) / fittedRect.width
        let ny = (pt.y - fittedRect.minY) / fittedRect.height
        return CGPoint(x: max(0.0, min(1.0, nx)), y: max(0.0, min(1.0, ny)))
    }
}

// MARK: - Explicit Output Resolution & Source-Pixel Zoom Policy

public enum SourcePixelZoomPolicy {
    /// Computes clean, even-dimensioned output pixel resolution without artificial upscaling beyond source capability.
    public static func computeOutputSize(
        uprightSourceSize: CGSize,
        aspect: MotionTrackAspectRatio
    ) -> CGSize {
        let srcW = max(2.0, Double(uprightSourceSize.width))
        let srcH = max(2.0, Double(uprightSourceSize.height))
        guard let targetAspect = aspect.numericAspect else {
            return CGSize(width: Double(Int(round(srcW)) & ~1), height: Double(Int(round(srcH)) & ~1))
        }

        let targetA = Double(targetAspect)
        let srcShort = min(srcW, srcH)

        // Keep standard crisp delivery resolution:
        // - From 1080p landscape (1920x1080) -> 9:16 outputs 1080x1920 (standard FHD vertical, no fake 4K)
        // - From 4K landscape (3840x2160) -> 9:16 outputs 1080x1920 (gives clean ~2x optical headroom!)
        // - From 4K portrait (2160x3840) -> 9:16 outputs 2160x3840 (preserves full 4K portrait!)
        // - From 1080p portrait (1080x1920) -> 16:9 outputs 1920x1080 or 1080x608 -> cap short side cleanly
        let isTargetPortrait = targetA < 0.99
        let isSourcePortrait = srcW < srcH

        let outW: Double
        let outH: Double
        if isTargetPortrait == isSourcePortrait {
            // Same orientation family -> fit cleanly within source dimensions
            let fitH = min(srcH, srcW / targetA)
            let fitW = fitH * targetA
            outW = fitW
            outH = fitH
        } else {
            // Cross-orientation (e.g., 16:9 landscape -> 9:16 vertical FanCam):
            // Target standard 1080 short edge when source >= 1080p, otherwise match source short edge.
            let desiredShort = min(srcShort, 1080.0)
            if targetA < 1.0 {
                outW = desiredShort
                outH = desiredShort / targetA
            } else {
                outH = desiredShort
                outW = desiredShort * targetA
            }
        }

        let evenW = max(2, Int(round(outW)) & ~1)
        let evenH = max(2, Int(round(outH)) & ~1)
        return CGSize(width: evenW, height: evenH)
    }

    /// Explicit Source-Pixel Zoom Cap:
    /// - On 1080p sources: never shrinks cropped source below 55% of min(srcShort, outShort) (~594px -> <= 1.8x).
    /// - On 4K sources (>= 1800px short side): leverages 4K pixel headroom cleanly down to max(594px, 32% of srcShort) (~691px -> <= 3.1x crisp zoom!).
    public static func minimumSourceShortPixels(
        uprightSourceSize: CGSize,
        outputSize: CGSize
    ) -> Float {
        let srcShort = min(Double(uprightSourceSize.width), Double(uprightSourceSize.height))
        let outShort = min(Double(outputSize.width), Double(outputSize.height))
        if srcShort >= 1800.0 {
            let floor4K = max(594.0, srcShort * 0.32)
            return Float(min(srcShort * 0.90, floor4K))
        }
        let refShort = min(srcShort, outShort)
        return Float(max(64.0, refShort * 0.55))
    }

    /// Caps live AVPlayer preview renderSize short side to <= 1080px for silky 60fps playback on 4K clips
    /// while preserving exact output aspect ratio (full outputSize is still used by HighFidelityVideoExporter).
    public static func previewRenderSize(for outputSize: CGSize) -> CGSize {
        let w = max(2.0, Double(outputSize.width))
        let h = max(2.0, Double(outputSize.height))
        let shortSide = min(w, h)
        guard shortSide > 1080.0 else {
            return CGSize(width: Int(round(w)) & ~1, height: Int(round(h)) & ~1)
        }
        let scale = 1080.0 / shortSide
        let pw = max(2, Int(round(w * scale)) & ~1)
        let ph = max(2, Int(round(h * scale)) & ~1)
        return CGSize(width: pw, height: ph)
    }

    /// Recommended analysis sampling rate (fps) bounded for predictable time & RAM on long clips.
    public static func recommendedAnalysisFPS(durationSeconds: Double, isLowMemoryOrThermal: Bool) -> Double {
        let base: Double
        if durationSeconds <= 30.0 {
            base = 12.0
        } else if durationSeconds <= 120.0 {
            base = 10.0
        } else {
            base = 7.0
        }
        return isLowMemoryOrThermal ? max(6.0, base * 0.7) : base
    }
}

// MARK: - Single-Pass Cached Detection Graph (Compact ~3-4 MB / minute of video)

public struct CachedTrackDetection: Codable, Equatable, Sendable {
    public let cx: Float
    public let cy: Float
    public let w: Float
    public let h: Float
    public let headY: Float
    public let confidence: Float
    public let categoryRaw: Int32
    public let label: String

    public init(
        cx: Float,
        cy: Float,
        w: Float,
        h: Float,
        headY: Float = -1.0,
        confidence: Float,
        categoryRaw: Int32,
        label: String
    ) {
        self.cx = cx
        self.cy = cy
        self.w = w
        self.h = h
        self.headY = headY
        self.confidence = confidence
        self.categoryRaw = categoryRaw
        self.label = label
    }

    public var boundingBox: CGRect {
        CGRect(
            x: Double(cx - w * 0.5),
            y: Double(cy - h * 0.5),
            width: Double(w),
            height: Double(h)
        )
    }

    public var nativeStruct: NVMTDetectionC {
        NVMTDetectionC(
            cx: cx,
            cy: cy,
            w: w,
            h: h,
            headY: headY,
            confidence: confidence,
            categoryId: categoryRaw
        )
    }
}

public struct CachedVideoTrackGraph: Codable, Sendable {
    public let schemaVersion: Int
    public let assetCacheKey: String
    public let uprightWidth: Double
    public let uprightHeight: Double
    public let durationSeconds: Double
    public let analysisFPS: Double
    public let timestamps: [Double]
    public let gmcDx: [Float]
    public let gmcDy: [Float]
    public let frameDetOffsets: [Int32]
    public let detections: [CachedTrackDetection]
    /// Flat array of length `detections.count * NVMTDescriptorDimension` (108 floats per detection).
    public let descriptorsFlat: [Float]

    public static let currentSchemaVersion = 2

    public init(
        assetCacheKey: String,
        uprightWidth: Double,
        uprightHeight: Double,
        durationSeconds: Double,
        analysisFPS: Double,
        timestamps: [Double],
        gmcDx: [Float],
        gmcDy: [Float],
        frameDetOffsets: [Int32],
        detections: [CachedTrackDetection],
        descriptorsFlat: [Float]
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.assetCacheKey = assetCacheKey
        self.uprightWidth = uprightWidth
        self.uprightHeight = uprightHeight
        self.durationSeconds = durationSeconds
        self.analysisFPS = analysisFPS
        self.timestamps = timestamps
        self.gmcDx = gmcDx
        self.gmcDy = gmcDy
        self.frameDetOffsets = frameDetOffsets
        self.detections = detections
        self.descriptorsFlat = descriptorsFlat
    }

    public var uprightSourceSize: CGSize {
        CGSize(width: uprightWidth, height: uprightHeight)
    }

    public var frameCount: Int {
        timestamps.count
    }

    public func nearestFrameIndex(to timestamp: Double) -> Int {
        guard !timestamps.isEmpty else { return 0 }
        if timestamp <= timestamps[0] { return 0 }
        if timestamp >= timestamps[timestamps.count - 1] { return timestamps.count - 1 }
        var lo = 0
        var hi = timestamps.count - 1
        while lo + 1 < hi {
            let mid = lo + (hi - lo) / 2
            if timestamps[mid] <= timestamp {
                lo = mid
            } else {
                hi = mid
            }
        }
        return abs(timestamps[lo] - timestamp) <= abs(timestamps[hi] - timestamp) ? lo : hi
    }

    public func detectionsAtFrame(_ frameIdx: Int) -> [MotionDetectedSubject] {
        guard frameIdx >= 0, frameIdx + 1 < frameDetOffsets.count else { return [] }
        let begin = Int(frameDetOffsets[frameIdx])
        let end = Int(frameDetOffsets[frameIdx + 1])
        guard begin >= 0, end >= begin, end <= detections.count else { return [] }

        var result: [MotionDetectedSubject] = []
        result.reserveCapacity(end - begin)
        for idx in begin..<end {
            let d = detections[idx]
            let localIdx = idx - begin
            let descRangeStart = idx * NVMTDescriptorDimension
            let descRangeEnd = descRangeStart + NVMTDescriptorDimension
            let desc: [Float]? = (descRangeEnd <= descriptorsFlat.count)
                ? Array(descriptorsFlat[descRangeStart..<descRangeEnd])
                : nil
            result.append(MotionDetectedSubject(
                id: "f\(frameIdx)_d\(localIdx)",
                boundingBox: d.boundingBox,
                headY: d.headY >= 0 ? Double(d.headY) : nil,
                category: MotionSubjectCategory(rawValue: d.categoryRaw) ?? .object,
                confidence: d.confidence,
                localIndex: localIdx,
                label: d.label,
                descriptor: desc
            ))
        }
        return result
    }

    /// Produces a copy of this track graph with per-frame visual tracker detections fused in
    /// (so arbitrary non-COCO objects & fast/blurred subjects stay rock-solid alongside YOLO/Vision boxes).
    public func mergingVisualDetections(
        _ visualPerFrame: [(det: CachedTrackDetection, descriptor: [Float]?)?]
    ) -> CachedVideoTrackGraph {
        guard visualPerFrame.count == timestamps.count else { return self }
        var newOffsets: [Int32] = [0]
        newOffsets.reserveCapacity(timestamps.count + 1)
        var newDets: [CachedTrackDetection] = []
        newDets.reserveCapacity(detections.count + timestamps.count)
        var newDescs: [Float] = []
        newDescs.reserveCapacity(descriptorsFlat.count + timestamps.count * NVMTDescriptorDimension)

        for f in 0..<timestamps.count {
            let begin = (f < frameDetOffsets.count) ? Int(frameDetOffsets[f]) : detections.count
            let end = (f + 1 < frameDetOffsets.count) ? Int(frameDetOffsets[f + 1]) : detections.count
            if begin >= 0 && end >= begin && end <= detections.count {
                for idx in begin..<end {
                    newDets.append(detections[idx])
                    let ds = idx * NVMTDescriptorDimension
                    let de = ds + NVMTDescriptorDimension
                    if de <= descriptorsFlat.count {
                        newDescs.append(contentsOf: descriptorsFlat[ds..<de])
                    } else {
                        newDescs.append(contentsOf: repeatElement(0, count: NVMTDescriptorDimension))
                    }
                }
            }
            if let vis = visualPerFrame[f], vis.det.confidence > 0.05 {
                newDets.append(vis.det)
                if let d = vis.descriptor, d.count == NVMTDescriptorDimension {
                    newDescs.append(contentsOf: d)
                } else {
                    newDescs.append(contentsOf: repeatElement(0, count: NVMTDescriptorDimension))
                }
            }
            newOffsets.append(Int32(newDets.count))
        }

        return CachedVideoTrackGraph(
            assetCacheKey: assetCacheKey,
            uprightWidth: uprightWidth,
            uprightHeight: uprightHeight,
            durationSeconds: durationSeconds,
            analysisFPS: analysisFPS,
            timestamps: timestamps,
            gmcDx: gmcDx,
            gmcDy: gmcDy,
            frameDetOffsets: newOffsets,
            detections: newDets,
            descriptorsFlat: newDescs
        )
    }

    /// Re-runs Bidirectional Multi-Anchor Association + Unified L1 Camera Path Solver in C++20
    /// completely in-memory (ZERO video re-decoding, ZERO CoreML re-inference!).
    public func solveTrackAndCameraPath(
        anchors: [MotionTrackUserAnchor],
        config: MotionTrackConfig
    ) -> VideoMotionTrackResult? {
        guard !timestamps.isEmpty, !anchors.isEmpty else { return nil }

        let nativeDets = detections.map(\.nativeStruct)
        var nativeAnchors: [NVMTAnchorC] = []
        var anchorDescsFlat: [Float] = []
        nativeAnchors.reserveCapacity(anchors.count)
        anchorDescsFlat.reserveCapacity(anchors.count * NVMTDescriptorDimension)

        let primaryIsPerson = anchors.contains { $0.category == .person }

        for anc in anchors {
            let fIdx = min(max(0, anc.frameIndex), timestamps.count - 1)
            let box = anc.boundingBox
            nativeAnchors.append(NVMTAnchorC(
                frameIdx: Int32(fIdx),
                detIdx: Int32(anc.detIndex),
                cx: Float(box.midX),
                cy: Float(box.midY),
                w: Float(max(0.02, box.width)),
                h: Float(max(0.02, box.height)),
                headY: anc.headY.map(Float.init) ?? -1.0,
                categoryId: anc.category.rawValue
            ))
            if let d = anc.descriptor, d.count == NVMTDescriptorDimension {
                anchorDescsFlat.append(contentsOf: d)
            } else if anc.detIndex >= 0,
                      fIdx + 1 < frameDetOffsets.count {
                let frameStart = Int(frameDetOffsets[fIdx])
                let frameEnd = Int(frameDetOffsets[fIdx + 1])
                let globalIdx = frameStart + anc.detIndex
                let s = globalIdx * NVMTDescriptorDimension
                if frameStart >= 0 && globalIdx >= frameStart && globalIdx < frameEnd && globalIdx < detections.count && s >= 0 && s + NVMTDescriptorDimension <= descriptorsFlat.count {
                    anchorDescsFlat.append(contentsOf: descriptorsFlat[s..<(s + NVMTDescriptorDimension)])
                } else {
                    anchorDescsFlat.append(contentsOf: repeatElement(0, count: NVMTDescriptorDimension))
                }
            } else {
                anchorDescsFlat.append(contentsOf: repeatElement(0, count: NVMTDescriptorDimension))
            }
        }

        guard let assoc = NativeVideoMotionBridge.associateBidirectional(
            timestamps: timestamps,
            gmcDx: gmcDx,
            gmcDy: gmcDy,
            frameDetOffsets: frameDetOffsets,
            detections: nativeDets,
            detDescriptors: descriptorsFlat,
            anchors: nativeAnchors,
            anchorDescriptors: anchorDescsFlat
        ) else {
            return nil
        }

        let outputSize = SourcePixelZoomPolicy.computeOutputSize(
            uprightSourceSize: uprightSourceSize,
            aspect: config.aspectRatio
        )
        let minShortPx = SourcePixelZoomPolicy.minimumSourceShortPixels(
            uprightSourceSize: uprightSourceSize,
            outputSize: outputSize
        )

        let pathCfg = NVMTPathConfigC(
            srcWidth: Float(uprightSourceSize.width),
            srcHeight: Float(uprightSourceSize.height),
            outWidth: Float(outputSize.width),
            outHeight: Float(outputSize.height),
            targetSubjectHeightRatio: config.framingScale.targetSubjectHeightRatio,
            minCropSrcShortPx: minShortPx,
            headroomRatio: primaryIsPerson ? 0.14 : 0.0,
            leadRoomGain: config.smoothness.leadRoomGain,
            smoothnessMode: config.smoothness.nativeMode,
            isPersonSubject: primaryIsPerson ? 1 : 0
        )

        guard let solved = NativeVideoMotionBridge.solveL1CameraPath(
            track: assoc.track,
            config: pathCfg
        ) else {
            return nil
        }

        let summary = MotionTrackDiagnosticsSummary(
            totalFrames: timestamps.count,
            lockedFrames: Int(assoc.diagnostics.lockedCount),
            occludedFrames: Int(assoc.diagnostics.occludedCount),
            lostFrames: Int(assoc.diagnostics.lostCount),
            reacquireCount: Int(assoc.diagnostics.reacquireCount),
            idSwitchRiskCount: Int(assoc.diagnostics.idSwitchRiskCount)
        )

        return VideoMotionTrackResult(
            cameraPath: solved.path,
            uprightSourceSize: uprightSourceSize,
            outputSize: outputSize,
            config: config,
            anchors: anchors,
            hitZoomCap: solved.hitZoomCapAny,
            diagnostics: summary
        )
    }
}

// MARK: - Solved Camera Path Result & Export Plan

public struct VideoMotionTrackResult: Sendable {
    public let cameraPath: [NVMTCameraSampleC]
    public let uprightSourceSize: CGSize
    public let outputSize: CGSize
    public let config: MotionTrackConfig
    public let anchors: [MotionTrackUserAnchor]
    public let hitZoomCap: Bool
    public let diagnostics: MotionTrackDiagnosticsSummary

    public init(
        cameraPath: [NVMTCameraSampleC],
        uprightSourceSize: CGSize,
        outputSize: CGSize,
        config: MotionTrackConfig,
        anchors: [MotionTrackUserAnchor],
        hitZoomCap: Bool,
        diagnostics: MotionTrackDiagnosticsSummary
    ) {
        self.cameraPath = cameraPath
        self.uprightSourceSize = uprightSourceSize
        self.outputSize = outputSize
        self.config = config
        self.anchors = anchors
        self.hitZoomCap = hitZoomCap
        self.diagnostics = diagnostics
    }

    /// Evaluates the exact PCHIP-interpolated & post-clamped upright normalized crop rect at any VFR timestamp.
    public func normalizedCropRect(at timestamp: Double) -> CGRect {
        let srcAspect = Float(uprightSourceSize.width / max(1.0, uprightSourceSize.height))
        let outAspect = Float(outputSize.width / max(1.0, outputSize.height))
        return NativeVideoMotionBridge.evaluateCameraPathPCHIP(
            path: cameraPath,
            at: timestamp,
            srcAspect: srcAspect,
            outAspect: outAspect
        )
    }

    public var exportPlan: VideoMotionTrackExportPlan {
        VideoMotionTrackExportPlan(
            cameraPath: cameraPath,
            uprightSourceSize: uprightSourceSize,
            outputSize: outputSize,
            aspectLabel: config.aspectRatio.rawValue
        )
    }
}

/// Lightweight, self-contained export plan consumed by HighFidelityVideoExporter.
public struct VideoMotionTrackExportPlan: Sendable {
    public let cameraPath: [NVMTCameraSampleC]
    public let uprightSourceSize: CGSize
    public let outputSize: CGSize
    public let aspectLabel: String

    public init(
        cameraPath: [NVMTCameraSampleC],
        uprightSourceSize: CGSize,
        outputSize: CGSize,
        aspectLabel: String
    ) {
        self.cameraPath = cameraPath
        self.uprightSourceSize = uprightSourceSize
        self.outputSize = outputSize
        self.aspectLabel = aspectLabel
    }

    public func normalizedCropRect(at timestamp: Double) -> CGRect {
        let srcAspect = Float(uprightSourceSize.width / max(1.0, uprightSourceSize.height))
        let outAspect = Float(outputSize.width / max(1.0, outputSize.height))
        return NativeVideoMotionBridge.evaluateCameraPathPCHIP(
            path: cameraPath,
            at: timestamp,
            srcAspect: srcAspect,
            outAspect: outAspect
        )
    }
}

// MARK: - Compact Sidecar Cache Store (LRU <= 50 MB in Caches Directory)

public struct MotionTrackSidecarPayload: Codable, Sendable {
    public let graph: CachedVideoTrackGraph
    public let anchors: [MotionTrackUserAnchor]
    public let config: MotionTrackConfig
    public let savedAt: Date

    public init(
        graph: CachedVideoTrackGraph,
        anchors: [MotionTrackUserAnchor],
        config: MotionTrackConfig,
        savedAt: Date = Date()
    ) {
        self.graph = graph
        self.anchors = anchors
        self.config = config
        self.savedAt = savedAt
    }
}

public enum MotionTrackSidecarStore {
    private static let maxCacheBytes: Int64 = 50 * 1024 * 1024 // 50 MB strict LRU cap

    private static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AlignMotionTrack", isDirectory: true)
    }

    /// Deterministic FNV-1a 64-bit fingerprint from file size, modification date, and path tail.
    public static func makeCacheKey(for videoURL: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: videoURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let raw = "\(videoURL.lastPathComponent)|\(size)|\(Int64(mtime))"
        var hash: UInt64 = 14695981039346656037
        for b in raw.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    public static func fileURL(forKey key: String) -> URL {
        cacheDirectory.appendingPathComponent("\(key).mtgraph")
    }

    public static func save(_ payload: MotionTrackSidecarPayload) {
        let fm = FileManager.default
        let dir = cacheDirectory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(payload)
            let dest = fileURL(forKey: payload.graph.assetCacheKey)
            try data.write(to: dest, options: .atomic)
            enforceLRUBudget(in: dir)
        } catch {
            // Best-effort cache: never crash or block UX on cache I/O error.
        }
    }

    public static func load(forKey key: String) -> MotionTrackSidecarPayload? {
        let url = fileURL(forKey: key)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = PropertyListDecoder()
        guard let payload = try? decoder.decode(MotionTrackSidecarPayload.self, from: data),
              payload.graph.schemaVersion == CachedVideoTrackGraph.currentSchemaVersion else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return payload
    }

    public static func remove(forKey key: String) {
        try? FileManager.default.removeItem(at: fileURL(forKey: key))
    }

    private static func enforceLRUBudget(in dir: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let date: Date
        }
        var entries: [Entry] = []
        var totalSize: Int64 = 0
        for u in urls {
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(vals?.fileSize ?? 0)
            let dt = vals?.contentModificationDate ?? .distantPast
            entries.append(Entry(url: u, size: sz, date: dt))
            totalSize += sz
        }
        guard totalSize > maxCacheBytes else { return }
        entries.sort { $0.date < $1.date }
        for e in entries {
            try? fm.removeItem(at: e.url)
            totalSize -= e.size
            if totalSize <= (maxCacheBytes * 3) / 4 {
                break
            }
        }
    }
}
