//
//  MainSubjectLockTracker.swift
//  AISmartFramingCamera
//
//  Ultra-lightweight Double-Tap Main Subject Selector & Real-Time Yellow Box Tracker.
//  Architecture for minimal RAM / CPU / GPU:
//  - Zero idle cost: `VNSequenceRequestHandler` and state remain `nil` until user locks a subject.
//  - One-shot snap on lock: reuses existing live entity rects first (< 0.5ms), then Apple native
//    `VNGenerateForegroundInstanceMaskRequest` (iOS 17+, ANE, zero extra CoreML weights) on a single
//    frame to wrap the exact object boundary, falling back to a clean default box if flat texture.
//  - Continuous tracking: Apple Vision `VNTrackObjectRequest` (`.fast`) directly on existing
//    `CVPixelBuffer` (zero pixel copy, zero GPU shader, zero CoreML model) on a dedicated serial
//    queue with non-blocking drop-if-busy gate and thermal-aware frequency throttling (20/12/8 Hz).
//  - Isolated `MainSubjectOverlayState` ObservableObject prevents full `CameraMainView` redraws.
//

import Foundation
import CoreGraphics
import CoreVideo
import Vision
#if canImport(Combine)
import Combine
#endif
#if canImport(QuartzCore)
import QuartzCore
#endif

// MARK: - Pure Coordinate & Smoothing Helpers (Testable on macOS CLI + iOS)

public enum MainSubjectTrackerMath {
    /// Converts upright top-left normalized rect `[0, 1]` to Vision bottom-left normalized rect.
    public static func toVisionRect(_ topLeftRect: CGRect) -> CGRect {
        let clamped = clampNormalizedRect(topLeftRect)
        return CGRect(
            x: clamped.minX,
            y: max(0, min(1, 1.0 - clamped.maxY)),
            width: clamped.width,
            height: clamped.height
        )
    }

    /// Converts Vision bottom-left normalized rect `[0, 1]` to upright top-left normalized rect.
    public static func fromVisionRect(_ visionRect: CGRect) -> CGRect {
        let raw = CGRect(
            x: visionRect.minX,
            y: 1.0 - visionRect.maxY,
            width: visionRect.width,
            height: visionRect.height
        )
        return clampNormalizedRect(raw)
    }

    /// Clamps a normalized rect strictly inside `[0, 1] x [0, 1]` with safe minimum dimensions.
    public static func clampNormalizedRect(_ r: CGRect, minSize: CGFloat = 0.04) -> CGRect {
        let w = max(minSize, min(0.96, r.width.isFinite ? r.width : 0.22))
        let h = max(minSize, min(0.96, r.height.isFinite ? r.height : 0.22))
        let x = max(0.0, min(1.0 - w, r.minX.isFinite ? r.minX : (0.5 - w * 0.5)))
        let y = max(0.0, min(1.0 - h, r.minY.isFinite ? r.minY : (0.5 - h * 0.5)))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Compensates tracked bounding box when hardware optical zoom changes around frame center `(0.5, 0.5)`.
    public static func scaleRectAroundCenter(_ rect: CGRect, zoomRatio: CGFloat) -> CGRect {
        guard zoomRatio.isFinite, zoomRatio > 0.1, zoomRatio < 10.0 else { return rect }
        let newW = rect.width * zoomRatio
        let newH = rect.height * zoomRatio
        let newMidX = 0.5 + (rect.midX - 0.5) * zoomRatio
        let newMidY = 0.5 + (rect.midY - 0.5) * zoomRatio
        return clampNormalizedRect(CGRect(
            x: newMidX - newW * 0.5,
            y: newMidY - newH * 0.5,
            width: newW,
            height: newH
        ))
    }

    /// Exponential smoothing with micro-jitter deadband so stationary hand tremor never jitters the box.
    public static func smoothRect(
        current: CGRect?,
        target: CGRect,
        alpha: CGFloat = 0.36,
        deadband: CGFloat = 0.0022
    ) -> CGRect {
        guard let cur = current else { return target }
        let dx = abs(target.midX - cur.midX)
        let dy = abs(target.midY - cur.midY)
        let dw = abs(target.width - cur.width)
        let dh = abs(target.height - cur.height)
        if dx < deadband && dy < deadband && dw < deadband * 1.4 && dh < deadband * 1.4 {
            return cur
        }
        // Adaptive alpha: move faster during deliberate pans, stay silky smooth on tiny shifts
        let motion = hypot(dx, dy)
        let adaptiveAlpha = min(0.72, max(alpha, alpha + motion * 1.6))
        let inv = 1.0 - adaptiveAlpha
        let nextX = cur.minX * inv + target.minX * adaptiveAlpha
        let nextY = cur.minY * inv + target.minY * adaptiveAlpha
        let nextW = cur.width * inv + target.width * adaptiveAlpha
        let nextH = cur.height * inv + target.height * adaptiveAlpha
        return clampNormalizedRect(CGRect(x: nextX, y: nextY, width: nextW, height: nextH))
    }

    /// Checks whether a normalized tap point hits an existing tracked box (with generous touch padding).
    public static func isPointInsidePaddedRect(
        _ point: CGPoint,
        rect: CGRect,
        normalizedPadding: CGFloat = 0.075
    ) -> Bool {
        let padded = rect.insetBy(dx: -normalizedPadding, dy: -normalizedPadding)
        return padded.contains(point)
    }

    /// Picks the tightest existing candidate bounding box containing `tapPoint`.
    public static func bestCandidateContaining(
        tapPoint: CGPoint,
        candidates: [(rect: CGRect, label: String?)]
    ) -> (rect: CGRect, label: String?)? {
        let matching = candidates.filter { cand in
            let r = cand.rect
            guard r.width >= 0.03, r.height >= 0.03, r.width * r.height <= 0.85 else { return false }
            return r.insetBy(dx: -0.025, dy: -0.025).contains(tapPoint)
        }
        // Prefer the tightest (smallest area) box that cleanly contains the tap point so tapping
        // a handbag or person inside a large scene never grabs the entire room background.
        return matching.min { a, b in
            (a.rect.width * a.rect.height) < (b.rect.width * b.rect.height)
        }
    }

    /// Fallback proportional lock box centered at `tapPoint`.
    public static func defaultBox(around tapPoint: CGPoint) -> CGRect {
        let sideW: CGFloat = 0.24
        let sideH: CGFloat = 0.22
        return clampNormalizedRect(CGRect(
            x: tapPoint.x - sideW * 0.5,
            y: tapPoint.y - sideH * 0.5,
            width: sideW,
            height: sideH
        ))
    }
}

// MARK: - Isolated High-Frequency Overlay State (Zero CameraMainView Re-Renders)

#if canImport(Combine)
@MainActor
public final class MainSubjectOverlayState: ObservableObject {
    @Published public private(set) var isLocked: Bool = false
    /// Upright top-left normalized bounding box `[0, 1] x [0, 1]` in buffer coordinates.
    @Published public private(set) var normalizedRect: CGRect? = nil
    /// Optional concise label (used when AI Compose 2 is active; kept nil for plain double-tap lock).
    @Published public private(set) var label: String? = nil
    @Published public private(set) var confidence: Float = 0.0

    public init() {}

    public func setLocked(rect: CGRect, label: String? = nil, confidence: Float = 1.0) {
        self.isLocked = true
        self.normalizedRect = MainSubjectTrackerMath.clampNormalizedRect(rect)
        self.label = label
        self.confidence = confidence
    }

    public func updateTracked(rect: CGRect, confidence: Float) {
        guard isLocked else { return }
        let smoothed = MainSubjectTrackerMath.smoothRect(current: normalizedRect, target: rect)
        if smoothed != normalizedRect || abs(confidence - self.confidence) > 0.08 {
            self.normalizedRect = smoothed
            self.confidence = confidence
        }
    }

    public func clear() {
        guard isLocked || normalizedRect != nil else { return }
        self.isLocked = false
        self.normalizedRect = nil
        self.label = nil
        self.confidence = 0.0
    }
}
#endif

// MARK: - Ultra-Lightweight VNTrackObjectRequest Main Subject Tracker

private struct MainSubjectPixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

public final class MainSubjectLockTracker: @unchecked Sendable {
    public static let shared = MainSubjectLockTracker()

    private let stateLock = NSLock()
    private let workQueue = DispatchQueue(label: "com.alignai.mainsubject.tracker", qos: .userInitiated)

    // Protected by `stateLock`
    private var activeFlag: Bool = false
    private var inFlightFlag: Bool = false
    private var generation: UInt64 = 0
    private var lastProcessTime: CFTimeInterval = 0
    private var lastTrackedZoom: CGFloat = 1.0
    private var lowConfidenceSince: CFTimeInterval? = nil
    private var currentNormalizedRect: CGRect? = nil

    // Accessed strictly on `workQueue`
    private var sequenceHandler: VNSequenceRequestHandler? = nil
    private var currentObservation: VNDetectedObjectObservation? = nil

    public var onTrackUpdate: (@Sendable (CGRect, Float) -> Void)?
    public var onTrackLost: (@Sendable () -> Void)?

    public init() {}

    /// O(1) lock-free-fast gate checked on every camera frame; returns `false` when idle (0 cost).
    public var isActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeFlag
    }

    public var latestNormalizedRect: CGRect? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentNormalizedRect
    }

    /// One-shot snap around `tapPoint` (normalized top-left `[0, 1]`) using live entities first,
    /// then native iOS 17+ `VNGenerateForegroundInstanceMaskRequest` on a single frame, then fallback box.
    public func snapAndLock(
        at tapPoint: CGPoint,
        pixelBuffer: CVPixelBuffer?,
        existingCandidates: [(rect: CGRect, label: String?)],
        zoom: CGFloat,
        completion: @escaping @Sendable (CGRect, String?) -> Void
    ) {
        let bufferBox = pixelBuffer.map { MainSubjectPixelBufferBox(buffer: $0) }
        workQueue.async { [weak self] in
            guard let self else { return }
            let resolved: (rect: CGRect, label: String?)
            if let direct = MainSubjectTrackerMath.bestCandidateContaining(
                tapPoint: tapPoint,
                candidates: existingCandidates
            ) {
                resolved = direct
            } else if let box = bufferBox,
                      let maskRect = Self.snapWithForegroundMask(tapPoint: tapPoint, pixelBuffer: box.buffer) {
                resolved = (maskRect, nil)
            } else {
                resolved = (MainSubjectTrackerMath.defaultBox(around: tapPoint), nil)
            }
            self.startTracking(normalizedRect: resolved.rect, zoom: zoom)
            completion(resolved.rect, resolved.label)
        }
    }

    /// Starts continuous lightweight tracking on an already-known upright normalized rect `[0, 1]`.
    public func startTracking(normalizedRect: CGRect, zoom: CGFloat) {
        let clamped = MainSubjectTrackerMath.clampNormalizedRect(normalizedRect)
        let visionBox = MainSubjectTrackerMath.toVisionRect(clamped)
        let newGen: UInt64 = stateLock.withLock {
            generation &+= 1
            activeFlag = true
            inFlightFlag = false
            lastProcessTime = 0
            lastTrackedZoom = max(0.5, zoom)
            lowConfidenceSince = nil
            currentNormalizedRect = clamped
            return generation
        }
        workQueue.async { [weak self] in
            guard let self else { return }
            let stillSame = self.stateLock.withLock { self.generation == newGen && self.activeFlag }
            guard stillSame else { return }
            self.sequenceHandler = VNSequenceRequestHandler()
            self.currentObservation = VNDetectedObjectObservation(boundingBox: visionBox)
        }
    }

    /// Immediately stops tracking and frees `VNSequenceRequestHandler` so idle memory cost is 0.
    public func stopAndRelease() {
        let newGen: UInt64 = stateLock.withLock {
            generation &+= 1
            activeFlag = false
            inFlightFlag = false
            lastProcessTime = 0
            lowConfidenceSince = nil
            currentNormalizedRect = nil
            return generation
        }
        workQueue.async { [weak self] in
            guard let self else { return }
            let stillStopped = self.stateLock.withLock { self.generation == newGen && !self.activeFlag }
            guard stillStopped else { return }
            self.sequenceHandler = nil
            self.currentObservation = nil
        }
    }

    /// Called from `CameraFrameProcessor.process(_:)`. Immediately returns in nanoseconds when idle.
    public func processFrameIfActive(pixelBuffer: CVPixelBuffer, zoom: CGFloat) {
        let now = Self.monotonicTime()
        let thermalInterval = Self.trackingInterval(for: ProcessInfo.processInfo.thermalState)

        let dispatchSpec: (gen: UInt64, zoomRatio: CGFloat)? = stateLock.withLock {
            guard activeFlag, !inFlightFlag else { return nil }
            if now - lastProcessTime < thermalInterval { return nil }
            lastProcessTime = now
            inFlightFlag = true
            let safeZoom = max(0.5, zoom)
            let ratio = safeZoom / max(0.5, lastTrackedZoom)
            lastTrackedZoom = safeZoom
            return (generation, ratio)
        }

        guard let spec = dispatchSpec else { return }
        let bufferBox = MainSubjectPixelBufferBox(buffer: pixelBuffer)

        workQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.withLock {
                    if self.generation == spec.gen {
                        self.inFlightFlag = false
                    }
                }
            }

            let stillActive = self.stateLock.withLock { self.activeFlag && self.generation == spec.gen }
            guard stillActive, let handler = self.sequenceHandler, var observation = self.currentObservation else {
                return
            }

            // Compensate bounding box if optical zoom shifted between frames
            if abs(spec.zoomRatio - 1.0) > 0.025 {
                let topLeft = MainSubjectTrackerMath.fromVisionRect(observation.boundingBox)
                let scaled = MainSubjectTrackerMath.scaleRectAroundCenter(topLeft, zoomRatio: spec.zoomRatio)
                observation = VNDetectedObjectObservation(boundingBox: MainSubjectTrackerMath.toVisionRect(scaled))
                self.currentObservation = observation
            }

            let request = VNTrackObjectRequest(detectedObjectObservation: observation)
            request.trackingLevel = .fast

            autoreleasepool {
                do {
                    try handler.perform([request], on: bufferBox.buffer, orientation: .up)
                } catch {
                    return
                }
            }

            guard let result = request.results?.first as? VNDetectedObjectObservation else {
                self.handleLowConfidence(now: now, gen: spec.gen)
                return
            }

            let conf = result.confidence
            let nextRect = MainSubjectTrackerMath.fromVisionRect(result.boundingBox)

            // Reject degenerate or wildly exploded boxes
            let area = nextRect.width * nextRect.height
            guard conf >= 0.24, area >= 0.002, area <= 0.92 else {
                self.handleLowConfidence(now: now, gen: spec.gen)
                return
            }

            self.currentObservation = result
            let cb: (@Sendable (CGRect, Float) -> Void)? = self.stateLock.withLock {
                guard self.activeFlag && self.generation == spec.gen else { return nil }
                self.lowConfidenceSince = nil
                self.currentNormalizedRect = nextRect
                return self.onTrackUpdate
            }
            cb?(nextRect, conf)
        }
    }

    // MARK: - Private Helpers

    private func handleLowConfidence(now: CFTimeInterval, gen: UInt64) {
        let shouldDrop: (@Sendable () -> Void)? = stateLock.withLock {
            guard activeFlag && generation == gen else { return nil }
            if let since = lowConfidenceSince {
                if now - since >= 1.35 {
                    activeFlag = false
                    currentNormalizedRect = nil
                    lowConfidenceSince = nil
                    return onTrackLost
                }
            } else {
                lowConfidenceSince = now
            }
            return nil
        }
        if let lostCallback = shouldDrop {
            sequenceHandler = nil
            currentObservation = nil
            lostCallback()
        }
    }

    private static func trackingInterval(for thermal: ProcessInfo.ThermalState) -> CFTimeInterval {
        switch thermal {
        case .nominal: return 1.0 / 20.0   // 20 Hz Vision + 60/120 Hz visual smoothing
        case .fair: return 1.0 / 12.0      // 12 Hz
        case .serious: return 1.0 / 8.0    // 8 Hz
        case .critical: return 1.0 / 4.0   // 4 Hz safe fallback
        @unknown default: return 1.0 / 15.0
        }
    }

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }

    /// One-shot native iOS 17+ foreground instance mask lookup at `tapPoint` (top-left normalized).
    /// Zero extra CoreML models loaded; executes strictly inside an autoreleasepool.
    private static func snapWithForegroundMask(
        tapPoint: CGPoint,
        pixelBuffer: CVPixelBuffer
    ) -> CGRect? {
        guard ProcessInfo.processInfo.thermalState != .critical else { return nil }
        guard #available(iOS 17.0, macOS 14.0, *) else { return nil }

        return autoreleasepool {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            guard (try? handler.perform([request])) != nil,
                  let observation = request.results?.first,
                  !observation.allInstances.isEmpty else {
                return nil
            }
            let maskBuffer = observation.instanceMask
            guard CVPixelBufferGetPixelFormatType(maskBuffer) == kCVPixelFormatType_OneComponent8,
                  CVPixelBufferLockBaseAddress(maskBuffer, .readOnly) == kCVReturnSuccess else {
                return nil
            }
            defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

            let width = CVPixelBufferGetWidth(maskBuffer)
            let height = CVPixelBufferGetHeight(maskBuffer)
            let stride = CVPixelBufferGetBytesPerRow(maskBuffer)
            guard width > 8, height > 8, stride >= width,
                  let base = CVPixelBufferGetBaseAddress(maskBuffer) else {
                return nil
            }

            // Sample tap neighborhood (radius ~3% of frame) to pick the foreground instance under finger
            let tapX = max(0, min(width - 1, Int(tapPoint.x * CGFloat(width))))
            let tapY = max(0, min(height - 1, Int(tapPoint.y * CGFloat(height))))
            let radius = max(3, min(width, height) / 30)

            var voteCounts: [Int: Int] = [:]
            let minSY = max(0, tapY - radius)
            let maxSY = min(height - 1, tapY + radius)
            let minSX = max(0, tapX - radius)
            let maxSX = min(width - 1, tapX + radius)
            let voteStep = max(1, radius / 4)

            var sy = minSY
            while sy <= maxSY {
                let row = base.advanced(by: sy * stride).assumingMemoryBound(to: UInt8.self)
                var sx = minSX
                while sx <= maxSX {
                    let id = Int(row[sx])
                    if id > 0 {
                        voteCounts[id, default: 0] += 1
                    }
                    sx += voteStep
                }
                sy += voteStep
            }

            guard let targetID = voteCounts.max(by: { $0.value < $1.value })?.key else {
                return nil
            }

            // Extract tight bounding box of `targetID` with fast coarse stride (~160px grid)
            let step = max(1, min(width, height) / 160)
            var minX = width
            var maxX = 0
            var minY = height
            var maxY = 0
            var hitCount = 0

            var y = 0
            while y < height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                var x = 0
                while x < width {
                    if Int(row[x]) == targetID {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        hitCount += 1
                    }
                    x += step
                }
                y += step
            }

            guard hitCount >= 4, maxX > minX, maxY > minY else { return nil }
            let invW = 1.0 / CGFloat(width)
            let invH = 1.0 / CGFloat(height)
            let x0 = CGFloat(minX) * invW
            let y0 = CGFloat(minY) * invH
            let x1 = min(1.0, CGFloat(maxX + step) * invW)
            let y1 = min(1.0, CGFloat(maxY + step) * invH)
            let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            let area = rect.width * rect.height
            guard area >= 0.004 && area <= 0.84 else { return nil }
            return MainSubjectTrackerMath.clampNormalizedRect(rect)
        }
    }
}
