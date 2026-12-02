import Foundation
import Vision
import CoreMedia
import CoreVideo
import CoreImage
import CoreGraphics
import ImageIO
import QuartzCore

/// A synthetic observation is used exactly once, to create this object. Every
/// continuation must preserve the observation returned by Apple's tracker.
/// A caller-defined replacement starts a NEW tracker (VNTrackingRequest contract).
final class VisionObjectSequence {
    private let sequence = VNSequenceRequestHandler()
    private let request: VNTrackObjectRequest
    private var lastBuffer: CVPixelBuffer?
    private(set) var lastObservation: VNDetectedObjectObservation?

    init(box: CGRect) {
        request = VNTrackObjectRequest(detectedObjectObservation:
            VNDetectedObjectObservation(boundingBox: box))
        request.trackingLevel = .accurate
    }

    func advance(in buffer: CVPixelBuffer,
                 orientation: CGImagePropertyOrientation) throws -> VNDetectedObjectObservation? {
        // The selected image can also be the next admitted image. Do not tell
        // Vision that the exact same retained camera frame is a new time step.
        if let lastBuffer, lastBuffer === buffer { return lastObservation }
        try sequence.perform([request], on: buffer, orientation: orientation)
        let observation = request.results?.first as? VNDetectedObjectObservation
        if let observation {
            request.inputObservation = observation
        }
        lastObservation = observation
        lastBuffer = buffer
        return observation
    }
}

/// Hysteresis for transient blur/appearance failure. Re-ID is allowed only
/// after retiring the active sequence; never in parallel with a live tracker.
struct VisionContinuityPolicy {
    private(set) var consecutiveFailures = 0
    mutating func accept() { consecutiveFailures = 0 }
    mutating func reject() -> Bool {
        consecutiveFailures += 1
        // A short pan or exposure transition can spoil several consecutive
        // camera frames. Withhold those measurements, but keep Vision's
        // sequence long enough to resume the same object without a re-ID scan.
        return consecutiveFailures >= 6
    }
}

enum TrackingOpticalEvidence: Equatable {
    case verifiedContinuation
    case geometryContinuation
    case confirmedContinuation
    case reidentified
}

struct TrackingOpticalMeasurement {
    let point: CGPoint
    let confidence: Double
    let pixelBuffer: CVPixelBuffer
    let frame: TrackingFrameContext
    let evidence: TrackingOpticalEvidence
    let subjectBox: CGRect?
    let isFlowReliable: Bool

    init(
        point: CGPoint,
        confidence: Double,
        pixelBuffer: CVPixelBuffer,
        frame: TrackingFrameContext,
        evidence: TrackingOpticalEvidence,
        subjectBox: CGRect?,
        isFlowReliable: Bool = true
    ) {
        self.point = point
        self.confidence = confidence
        self.pixelBuffer = pixelBuffer
        self.frame = frame
        self.evidence = evidence
        self.subjectBox = subjectBox
        self.isFlowReliable = isFlowReliable
    }
}

private enum AppearanceResult {
    case match(Double)
    case mismatch
    case unavailable

    var isMatch: Bool {
        if case .match = self { return true }
        return false
    }

    var isMismatch: Bool {
        if case .mismatch = self { return true }
        return false
    }
}

/// Mutable Vision requests and templates belong exclusively to visionQueue.
/// ingressLock protects settings, callbacks, admission and session generation.
/// No synchronous dispatch to the main queue and at most one admitted frame.
public final class VisionFramingEngine: @unchecked Sendable {
    public static let shared = VisionFramingEngine()
    private let visionQueue = DispatchQueue(label: "com.alignai.vision", qos: .userInitiated,
                                            autoreleaseFrequency: .workItem)
    private let ingressLock = NSLock()
    private let context = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
    private var busy = false
    private var generation: UInt64 = 0
    private var active = false
    private var idle = false
    private var lowTexture = false
    private var scene: DetectedSceneType = .general
    private var captureNext = false
    private var captured: CGImage?
    private var lastAdmission = -Double.infinity
    private var detectionCallback: ((SubjectDetectionResult) -> Void)?
    private var detectionSourceCallback: ((SubjectDetectionResult, CVPixelBuffer, TrackingFrameContext?) -> Void)?
    private var targetCallback: ((CGPoint?, Double, CVPixelBuffer) -> Void)?
    private var timedTargetCallback: ((CGPoint?, Double, CVPixelBuffer, TrackingFrameContext) -> Void)?
    private var measurementCallback: ((TrackingOpticalMeasurement) -> Void)?
    private var focusCallback: ((CGPoint, SmartFocusType) -> Void)?
    private var captureCallback: ((CGImage) -> Void)?
    private var captureSourceCallback: ((CGImage, CVPixelBuffer?, TrackingFrameContext?) -> Void)?
    private var targetDeliveryScheduled = false
    private var pendingTargetDelivery: (CGPoint?, Double, CVPixelBuffer, TrackingFrameContext?, TrackingOpticalEvidence?, CGRect?, Bool, UInt64)?
    private var detectionDeliveryScheduled = false
    private var pendingDetectionDelivery: (SubjectDetectionResult, CVPixelBuffer, TrackingFrameContext?, CGPoint, SmartFocusType, UInt64)?

    // MARK: - Phase 3 & 4: Cadence Throttling & Scene Evidence Cache
    private var detectionFrameCount: UInt64 = 0
    private var cachedDetectedHorizonAngle: Double? = nil
    private var cachedDetectedHorizonY: CGFloat? = nil
    private var cachedDetectedScene: DetectedSceneType = .general
    private var cachedSaliencyPoints: [CGPoint] = []
    private var cachedSaliencyRects: [(rect: CGRect, confidence: Float, isObjectness: Bool)] = []
    private var previousHeroRect: CGRect? = nil
    private var previousHeroAnchor: CGPoint? = nil
    public private(set) var latestSceneEvidence: SceneCompositionEvidence? = nil

    public var isTrackingTarget: Bool { ingressLock.withLock { active } }
    public var isIdlePreviewMode: Bool {
        get { ingressLock.withLock { idle } }
        set { ingressLock.withLock { idle = newValue } }
    }
    public var isLowTextureAnchor: Bool {
        get { ingressLock.withLock { lowTexture } }
        set { ingressLock.withLock { lowTexture = newValue } }
    }
    public var currentSceneType: DetectedSceneType {
        get { ingressLock.withLock { scene } }
        set { ingressLock.withLock { scene = newValue } }
    }
    public var captureNextFrameForGemini: Bool {
        get { ingressLock.withLock { captureNext } }
        set { ingressLock.withLock { captureNext = newValue } }
    }
    public var capturedGeminiFrame: CGImage? {
        get { ingressLock.withLock { captured } }
        set { ingressLock.withLock { captured = newValue } }
    }
    public var onDetectionCompleted: ((SubjectDetectionResult) -> Void)? {
        get { ingressLock.withLock { detectionCallback } }
        set { ingressLock.withLock { detectionCallback = newValue } }
    }
    var onDetectionWithSource: ((SubjectDetectionResult, CVPixelBuffer, TrackingFrameContext?) -> Void)? {
        get { ingressLock.withLock { detectionSourceCallback } }
        set { ingressLock.withLock { detectionSourceCallback = newValue } }
    }
    public var onTargetTracked: ((CGPoint?, Double, CVPixelBuffer) -> Void)? {
        get { ingressLock.withLock { targetCallback } }
        set { ingressLock.withLock { targetCallback = newValue } }
    }
    /// Preferred public callback. If installed, it replaces the legacy public
    /// callback; the app's internal evidence callback remains independent.
    public var onTargetTrackedWithTimestamp: ((CGPoint?, Double, CVPixelBuffer, TrackingFrameContext) -> Void)? {
        get { ingressLock.withLock { timedTargetCallback } }
        set { ingressLock.withLock { timedTargetCallback = newValue } }
    }
    var onTargetMeasurement: ((TrackingOpticalMeasurement) -> Void)? {
        get { ingressLock.withLock { measurementCallback } }
        set { ingressLock.withLock { measurementCallback = newValue } }
    }
    public var onSmartFocusPointCalculated: ((CGPoint, SmartFocusType) -> Void)? {
        get { ingressLock.withLock { focusCallback } }
        set { ingressLock.withLock { focusCallback = newValue } }
    }
    public var onFrameCapturedForAI: ((CGImage) -> Void)? {
        get { ingressLock.withLock { captureCallback } }
        set { ingressLock.withLock { captureCallback = newValue } }
    }
    var onFrameCapturedForAIWithSource: ((CGImage, CVPixelBuffer?, TrackingFrameContext?) -> Void)? {
        get { ingressLock.withLock { captureSourceCallback } }
        set { ingressLock.withLock { captureSourceCallback = newValue } }
    }

    // Queue-confined state. Frozen identity is only replaced by an explicit pin.
    private var tracker: VisionObjectSequence?
    private var continuity = VisionContinuityPolicy()
    private let patchFlow = TargetPatchFlow()
    private var referencePrint: VNFeaturePrintObservation?
    private var referenceHistogram: [Float]?
    private var referenceCoreSignature: (chroma: [Float], luma: [Float])?
    private var adaptivePrint: VNFeaturePrintObservation?
    private var adaptiveHistogram: [Float]?
    private var adaptiveCoreSignature: (chroma: [Float], luma: [Float])?
    private var consecutiveAppearanceMismatches = 0
    private var lastAdaptiveUpdate = -Double.infinity
    var pinnedCategory: NeuralSubjectCategory = .foregroundObject
    var lastDetectorReIDTime = -Double.infinity
    private var lastBoxPose: simd_quatd?
    private var lastBoxTimestamp = -Double.infinity
    private var anchorUV = CGPoint(x: 0.5, y: 0.5)
    private var seedAnchorUV = CGPoint(x: 0.5, y: 0.5)
    private var boxSize = CGSize(width: 0.14, height: 0.14)
    private var lastBox: CGRect?
    private var misses = 0
    private var lastAppearanceCheck = -Double.infinity
    private var lastSearch = -Double.infinity
    private var lastInertialSearch = -Double.infinity
    private var searchCursor = 0
    private var fullFrameSearchCursor = 0
    private var previousTime = -Double.infinity
    private var seedTimestamp = -Double.infinity
    private var hasLiveObservation = false
    private var latestBuffer: CVPixelBuffer?
    private var latestOrientation: CGImagePropertyOrientation = .up
    private var seedBuffer: CVPixelBuffer?
    private var seedOrientation: CGImagePropertyOrientation = .up
    private var seedPoint = CGPoint(x: 0.5, y: 0.5)
    private var seedSize = CGSize(width: 0.14, height: 0.14)
    private var pendingSeed = false
    private var pendingRecovery: (point: CGPoint, frame: TrackingFrameContext)?
    private var pendingDetectorRecovery: (point: CGPoint, frame: TrackingFrameContext)?
    private var pendingLargeInnovation: (offset: CGPoint, timestamp: TimeInterval)?
    private var inertialRecovery: (count: Int, timestamp: TimeInterval)?
    private var offscreenSince = -Double.infinity
    private var onScreenMisses = 0
    private var unreliableFlowStreak = 0
    private var preferDetectorReIDNext = true

    public init() {}

    /// Giải phóng ngay mọi `CVPixelBuffer` / `CGImage` đang giữ từ camera pool khi ngủ đông hoặc dừng session.
    public func clearHeldBuffers() {
        ingressLock.withLock {
            pendingDetectionDelivery = nil
            pendingTargetDelivery = nil
            detectionDeliveryScheduled = false
            targetDeliveryScheduled = false
        }
        DispatchQueue.main.async { [weak self] in
            self?.capturedGeminiFrame = nil
        }
        visionQueue.async { [weak self] in
            guard let self else { return }
            self.latestBuffer = nil
            self.seedBuffer = nil
            self.context.clearCaches()
        }
    }

    public func refineAnchorBox(around point: CGPoint, in buffer: CVPixelBuffer,
                                orientation: CGImagePropertyOrientation = .up) -> CGRect? {
        // Keep the full person in the crop when the user taps a face. These
        // requests are local to this analysis; they never mutate live tracking.
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let face = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        guard (try? handler.perform([people, face, saliency])) != nil else { return nil }
        let visionPoint = CGPoint(x: point.x, y: 1 - point.y)
        func boxArea(_ r: CGRect) -> CGFloat {
            return r.width * r.height
        }
        let personBoxes: [CGRect] = (people.results ?? []).map { $0.boundingBox }
        let matchingBodies = personBoxes.filter { box in
            box.contains(visionPoint) && box.width > 0.03 && box.height > 0.03
        }
        if let body = matchingBodies.min(by: { boxArea($0) < boxArea($1) }) {
            return body
        }
        let faceBoxes: [CGRect] = (face.results ?? []).map { $0.boundingBox }
        let salientBoxes: [CGRect] = (saliency.results?.first?.salientObjects ?? []).map { $0.boundingBox }
        let boxes: [CGRect] = faceBoxes + salientBoxes
        let matchingBoxes = boxes.filter { box in
            box.contains(visionPoint) && box.width > 0.03 && box.height > 0.03
        }
        return matchingBoxes.min(by: { boxArea($0) < boxArea($1) })
    }

    public func startTrackingObject(at point: CGPoint, size: CGSize = CGSize(width: 0.12, height: 0.12),
                                    refiningBuffer: CVPixelBuffer? = nil,
                                    orientation: CGImagePropertyOrientation = .up,
                                    sourceTimestamp: TimeInterval? = nil) {
        guard point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              (0...1).contains(point.x), (0...1).contains(point.y),
              size.width > 0, size.height > 0 else { return }
        let epoch = ingressLock.withLock { () -> UInt64 in
            generation &+= 1; active = true
            pendingTargetDelivery = nil
            pendingDetectionDelivery = nil
            return generation
        }
        CameraLogger.checkpoint(
            "TRACK.start",
            detail: String(format: "epoch=%llu pt=(%.2f,%.2f) sz=(%.2f,%.2f) hasBuf=%d", epoch, point.x, point.y, size.width, size.height, refiningBuffer != nil ? 1 : 0),
            category: .tracking
        )
        visionQueue.async { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            let seedSpan = CameraLogger.beginTrace("TRACK.seed", detail: "epoch=\(epoch)", category: .tracking)
            self.resetTrackingState()
            self.seedPoint = point; self.seedSize = size
            self.seedBuffer = refiningBuffer; self.seedOrientation = orientation
            self.pendingSeed = true
            if let refiningBuffer {
                // Build the appearance template immediately so the camera-pool
                // buffer is released even if the next video frame never arrives.
                self.seed(in: refiningBuffer, orientation: orientation,
                          timestamp: sourceTimestamp ?? CACurrentMediaTime())
            }
            CameraLogger.endTrace(seedSpan, detail: "hasRefPrint=\(self.referencePrint != nil ? 1 : 0)")
        }
    }

    public func stopTrackingObject() {
        let epoch = ingressLock.withLock { () -> UInt64 in
            generation &+= 1; active = false
            pendingTargetDelivery = nil
            pendingDetectionDelivery = nil
            return generation
        }
        visionQueue.async { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            self.resetTrackingState()
        }
    }

    private func isCurrent(_ epoch: UInt64) -> Bool { ingressLock.withLock { generation == epoch } }

    private func resetTrackingState() {
        NeuralTargetTracker.shared.clearAnchor()
        tracker = nil; continuity = VisionContinuityPolicy()
        patchFlow.reset()
        referencePrint = nil; referenceHistogram = nil; referenceCoreSignature = nil; lastBox = nil
        adaptivePrint = nil; adaptiveHistogram = nil; adaptiveCoreSignature = nil
        consecutiveAppearanceMismatches = 0
        lastAdaptiveUpdate = -.infinity
        lastBoxPose = nil; lastBoxTimestamp = -.infinity
        misses = 0; lastAppearanceCheck = -.infinity
        lastSearch = -.infinity
        lastInertialSearch = -.infinity
        searchCursor = 0; fullFrameSearchCursor = 0; previousTime = -.infinity
        seedTimestamp = -.infinity; hasLiveObservation = false
        pendingRecovery = nil; pendingDetectorRecovery = nil; seedBuffer = nil; pendingSeed = false
        pendingLargeInnovation = nil
        inertialRecovery = nil
        offscreenSince = -.infinity
        onScreenMisses = 0
        unreliableFlowStreak = 0
        preferDetectorReIDNext = true
        latestBuffer = nil
        pinnedCategory = .foregroundObject
        lastDetectorReIDTime = -.infinity
    }

    private func seed(in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                      timestamp: TimeInterval) {
        seedTimestamp = timestamp
        let source = seedBuffer ?? buffer
        let sourceOrientation = seedBuffer == nil ? orientation : seedOrientation
        let w = min(0.8, max(0.04, seedSize.width)), h = min(0.8, max(0.04, seedSize.height))
        let centered = CGRect(x: seedPoint.x - w / 2, y: 1 - seedPoint.y - h / 2, width: w, height: h)
        // A user pin must keep its selected image patch. Automatic saliency/face
        // expansion can include a stronger background target in the same ROI.
        let box = centered.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, box.width > 0, box.height > 0 else { return }
        // Keep the selected physical point's relative location, not the new box center.
        anchorUV = CGPoint(x: (seedPoint.x - box.minX) / box.width,
                           y: ((1 - seedPoint.y) - box.minY) / box.height)
        seedAnchorUV = anchorUV
        boxSize = box.size; lastBox = box
        lastBoxTimestamp = timestamp
        lastBoxPose = SpatialTrackingEngine.shared.pose(at: timestamp) ?? SpatialTrackingEngine.shared.latestPose()
        referencePrint = featurePrint(source, box: box, orientation: sourceOrientation)
        if referencePrint != nil {
            lastAppearanceCheck = timestamp
        }
        referenceHistogram = histogram(source, box: box, orientation: sourceOrientation)
        referenceCoreSignature = colorLumaSignature(source, box: innerCoreBox(of: box), orientation: sourceOrientation)
        adaptivePrint = referencePrint
        adaptiveHistogram = referenceHistogram
        adaptiveCoreSignature = referenceCoreSignature
        consecutiveAppearanceMismatches = 0
        lastAdaptiveUpdate = timestamp
        pinnedCategory = classifyPinnedCategory(in: source, box: box, point: seedPoint, orientation: sourceOrientation)
        lastDetectorReIDTime = -.infinity
        if sourceOrientation == .up {
            NeuralTargetTracker.shared.setAnchorTemplate(from: source, at: seedPoint)
            patchFlow.seed(buffer: source, box: box, point: seedPoint)
        }
        let newTracker = VisionObjectSequence(box: box)
        if seedBuffer != nil {
            // Establish the template on the actual selected image, not on a later
            // frame captured after the user's hand has moved.
            _ = try? newTracker.advance(in: source, orientation: sourceOrientation)
        }
        tracker = newTracker; seedBuffer = nil; pendingSeed = false
    }

    public func processVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer,
                                         orientation: CGImagePropertyOrientation = .up) {
        let frame = orientation == .up ? TrackingFrameContext.read(sampleBuffer,
            zoom: SpatialTrackingEngine.shared.currentDisplayZoom,
            fovLongDegrees: SpatialTrackingEngine.shared.currentCameraFOV) : nil
        processVideoSampleBuffer(sampleBuffer, orientation: orientation, frameContext: frame)
    }

    func processVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer,
                                  orientation: CGImagePropertyOrientation,
                                  frameContext: TrackingFrameContext?) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let spatial = SpatialTrackingEngine.shared
        let matchesSize = frameContext.map {
            $0.imageSize == .zero ||
            (Int($0.imageSize.width) == CVPixelBufferGetWidth(buffer) &&
             Int($0.imageSize.height) == CVPixelBufferGetHeight(buffer))
        } ?? false
        let frame = orientation == .up && frameContext?.orientation == .up && matchesSize ? frameContext : nil
        if let frame { spatial.registerFrame(frame) }
        let now = CACurrentMediaTime()
        let admission = ingressLock.withLock { () -> (UInt64, Bool, Bool)? in
            // Full scene analysis runs once on the detached AI capture. Preview
            // uses ~7 Hz detection; liveEntitySmoother ensures fluid 60 FPS UI.
            // Tracking admits every non-overlapping camera frame up to 60 FPS
            // without 30Hz/24Hz beat-frequency drops.
            guard !busy, now - lastAdmission >= (active ? 1 / 60.0 : 1 / 3.0) else { return nil }
            busy = true; lastAdmission = now
            let capture = captureNext; captureNext = false
            return (generation, active, capture)
        }
        guard let (epoch, tracking, capture) = admission else { return }
        visionQueue.async { [weak self] in
            guard let self else { return }
            defer { self.ingressLock.withLock { self.busy = false } }
            self.latestBuffer = buffer; self.latestOrientation = orientation
            self.deliverCaptures(buffer, orientation: orientation, frame: frame,
                                 requested: capture, epoch: epoch)
            guard self.isCurrent(epoch) else { return }
            if tracking {
                guard let frame else { self.deliver(nil, confidence: 0, buffer: buffer, frame: nil,
                                                    evidence: nil, isFlowReliable: false, epoch: epoch); return }
                if self.pendingSeed { self.seed(in: buffer, orientation: orientation,
                                                timestamp: frame.timestamp) }
                let result = self.track(buffer, orientation: orientation, frame: frame)
                self.deliver(result?.0, confidence: result?.1 ?? 0, buffer: buffer, frame: frame,
                             evidence: result?.2, isFlowReliable: result?.3 ?? false, epoch: epoch)
            } else {
                self.detect(buffer, orientation: orientation, frame: frame, epoch: epoch)
            }
        }
    }

    private func point(in box: CGRect) -> CGPoint {
        CGPoint(x: box.minX + anchorUV.x * box.width, y: 1 - (box.minY + anchorUV.y * box.height))
    }

    private func box(at point: CGPoint, size: CGSize) -> CGRect? {
        let b = CGRect(x: point.x - anchorUV.x * size.width,
                       y: 1 - point.y - anchorUV.y * size.height, width: size.width, height: size.height)
        // Never slide/clamp a candidate onto the image edge: that changes identity.
        guard b.minX >= 0, b.minY >= 0, b.maxX <= 1, b.maxY <= 1 else { return nil }
        return b
    }

    private func shouldRetireSequence(afterFailureAt timestamp: TimeInterval) -> Bool {
        let ordinaryRetirement = continuity.reject()
        // The image used for an AI decision may be seconds old. If its VN
        // sequence never obtains a single live observation, move promptly to
        // appearance-verified recovery around the current world projection.
        let staleSource = !hasLiveObservation && seedTimestamp.isFinite &&
            timestamp - seedTimestamp > 0.8
        return ordinaryRetirement || (staleSource && continuity.consecutiveFailures >= 2)
    }

    private func track(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                       frame: TrackingFrameContext) -> (CGPoint, Double, TrackingOpticalEvidence, Bool)? {
        let prediction = SpatialTrackingEngine.shared.projection(at: frame.timestamp, calibration: frame.calibration)
        let isLivingSubject = (pinnedCategory == .face || pinnedCategory == .human || pinnedCategory == .animal)
        let reidSearchBounds = CGRect(x: -0.45, y: -0.45, width: 1.90, height: 1.90)
        // A stale bearing cannot retire a live optical sequence. When the live tracker is
        // retired and CoreMotion gyro knows the pinned target is far off-screen or behind the
        // camera, keep the gyro bearing untouched instead of sweeping unrelated background
        // objects (which previously hijacked after 20 frames = 0.33s at 60fps).
        if tracker == nil, let prediction,
           (!prediction.isInFront || !reidSearchBounds.contains(prediction.point)) {
            if !offscreenSince.isFinite {
                offscreenSince = frame.timestamp
            }
            let offscreenDuration = max(0, frame.timestamp - offscreenSince)
            if !isLivingSubject || offscreenDuration < 2.5 {
                tracker = nil; continuity = VisionContinuityPolicy()
                patchFlow.resetWorkingState()
                misses += 1; onScreenMisses = 0
                pendingRecovery = nil; pendingDetectorRecovery = nil; pendingLargeInnovation = nil
                return nil
            }
        } else {
            offscreenSince = -.infinity
        }
        let dt = previousTime.isFinite ? min(0.1, max(0.001, frame.timestamp - previousTime)) : 1 / 30.0
        previousTime = frame.timestamp
        if let tracker {
            do {
                if let observation = try tracker.advance(in: buffer, orientation: orientation),
                   observation.confidence >= 0.40 {
                    let rawBox = observation.boundingBox
                    guard rawBox.minX.isFinite, rawBox.minY.isFinite,
                          rawBox.width.isFinite, rawBox.height.isFinite,
                          rawBox.width > 0.01, rawBox.height > 0.01,
                          rawBox.minX >= 0, rawBox.minY >= 0,
                          rawBox.maxX <= 1, rawBox.maxY <= 1 else {
                        misses += 1; pendingRecovery = nil; pendingLargeInnovation = nil
                        if shouldRetireSequence(afterFailureAt: frame.timestamp) {
                            self.tracker = nil; patchFlow.resetWorkingState()
                            consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                        }
                        return nil
                    }
                    let rawPoint = point(in: rawBox)
                    let currentPose = SpatialTrackingEngine.shared.pose(at: frame.timestamp) ?? SpatialTrackingEngine.shared.latestPose()
                    let gyroShift: CGPoint
                    if orientation == .up, let lastPose = lastBoxPose, let lastBox,
                       frame.timestamp > lastBoxTimestamp, frame.timestamp - lastBoxTimestamp <= 0.25,
                       let currentPose {
                        let prevPoint = point(in: lastBox)
                        let prevRay = frame.calibration.deviceRay(at: prevPoint)
                        let worldRay = lastPose.act(prevRay)
                        let currRay = currentPose.inverse.act(worldRay)
                        let proj = frame.calibration.project(deviceRay: currRay)
                        if proj.isInFront {
                            let shiftX = proj.point.x - prevPoint.x
                            let shiftY = proj.point.y - prevPoint.y
                            if shiftX.isFinite, shiftY.isFinite, hypot(shiftX, shiftY) <= 0.5 {
                                gyroShift = CGPoint(x: shiftX, y: shiftY)
                            } else {
                                gyroShift = .zero
                            }
                        } else {
                            gyroShift = .zero
                        }
                    } else {
                        gyroShift = .zero
                    }
                    let flow = orientation == .up ? patchFlow.evaluate(buffer: buffer, box: rawBox,
                                                                       fallback: rawPoint,
                                                                       gyroNormalizedShift: gyroShift) : nil
                    let measuredPoint = (flow?.isReliable == true ? flow?.point : nil) ?? rawPoint
                    let borderMargin: CGFloat = 0.015
                    let touchesImageEdge = rawBox.minX <= borderMargin || rawBox.minY <= borderMargin ||
                        rawBox.maxX >= (1.0 - borderMargin) || rawBox.maxY >= (1.0 - borderMargin)
                    let anchorNearEdge = measuredPoint.x < 0.035 || measuredPoint.x > 0.965 ||
                        measuredPoint.y < 0.035 || measuredPoint.y > 0.965
                    // Vision coordinate Y is bottom-up while upright gyroShift.y is top-down.
                    let movingTowardClippedEdge =
                        (rawBox.minX <= borderMargin && gyroShift.x < -0.004) ||
                        (rawBox.maxX >= (1.0 - borderMargin) && gyroShift.x > 0.004) ||
                        (rawBox.minY <= borderMargin && gyroShift.y > 0.004) ||
                        (rawBox.maxY >= (1.0 - borderMargin) && gyroShift.y < -0.004)
                    // Border-clipping anti-drag guard: VNTrackObjectRequest clamps bounding boxes to [0, 1]
                    // when a subject approaches or exits a frame edge. Without rock-solid interior PatchFlow
                    // away from the rim, withhold the clamped observation so 200Hz gyro carries worldRay cleanly.
                    if touchesImageEdge &&
                        (flow?.isReliable != true || (flow?.inliers ?? 0) < 6 || anchorNearEdge || movingTowardClippedEdge) {
                        misses += 1; pendingRecovery = nil; pendingLargeInnovation = nil
                        let predictionExitedInterior = prediction.map {
                            !$0.isInFront || !CGRect(x: 0.02, y: 0.02, width: 0.96, height: 0.96).contains($0.point)
                        } ?? false
                        if predictionExitedInterior || shouldRetireSequence(afterFailureAt: frame.timestamp) {
                            self.tracker = nil; patchFlow.resetWorkingState()
                            consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                        }
                        return nil
                    }
                    let residual = prediction.map { hypot($0.point.x - measuredPoint.x,
                                                           $0.point.y - measuredPoint.y) } ?? 0
                    var confirmedInertialRecovery = false
                    if let provisional = inertialRecovery {
                        let featurePrintOK: Bool = {
                            guard referencePrint != nil else { return true }
                            return !verify(buffer, box: rawBox, orientation: orientation, strict: false).isMismatch
                        }()
                        guard let prediction, prediction.isInsideImage,
                              !touchesImageEdge,
                              frame.timestamp > provisional.timestamp,
                              frame.timestamp - provisional.timestamp < 0.20,
                              observation.confidence >= inertialRecoveryConfidence,
                              residual <= 0.10,
                              matchesReferenceColor(buffer, box: rawBox,
                                                    orientation: orientation),
                              featurePrintOK else {
                            inertialRecovery = nil
                            self.tracker = nil
                            patchFlow.resetWorkingState()
                            misses += 1
                            return nil
                        }
                        let nextCount = provisional.count + 1
                        inertialRecovery = (nextCount, frame.timestamp)
                        if nextCount < inertialRecoveryFrameCount {
                            lastBox = rawBox
                            if let flow, flow.isReliable { patchFlow.accept(flow, box: rawBox, point: measuredPoint) }
                            else { patchFlow.reseedWorking(buffer: buffer, box: rawBox, point: measuredPoint) }
                            continuity.accept()
                            return nil
                        }
                        inertialRecovery = nil
                        confirmedInertialRecovery = true
                    }
                    // Fast (< 0.05ms) per-frame inner-core color+luma guard against gradual distractor hijacking:
                    // compares the foreground 62% interior centered on anchorUV against frozen T0.
                    let liveCoreSim: (sim0: Float, effective: Float)? = {
                        guard let refCore = referenceCoreSignature,
                              let currCore = colorLumaSignature(buffer, box: innerCoreBox(of: rawBox), orientation: orientation) else {
                            return nil
                        }
                        let s0 = Self.coreSignatureSimilarity(refCore, currCore)
                        let sAdapt = adaptiveCoreSignature.map { Self.coreSignatureSimilarity($0, currCore) } ?? s0
                        return (s0, max(s0, sAdapt))
                    }()
                    let coreColorAlarm = liveCoreSim.map { $0.sim0 < 0.48 || $0.effective < 0.55 } ?? false
                    let periodicAuditDue = (frame.timestamp - lastAppearanceCheck) >= 0.55

                    // Trigger FeaturePrint verification on: (1) core color/luma alarm (immediate strict audit),
                    // (2) periodic 0.55s anti-creep audit (~1.8Hz, zero viewfinder hitch), or (3) misses / large residual.
                    let needsIdentity = !confirmedInertialRecovery && referencePrint != nil &&
                        (coreColorAlarm || periodicAuditDue ||
                         ((misses > 0 || (residual > 0.24 && flow?.isReliable != true)) &&
                          frame.timestamp - lastAppearanceCheck >= 0.35))
                    let appearance: AppearanceResult
                    if needsIdentity {
                        lastAppearanceCheck = frame.timestamp
                        appearance = verify(buffer, box: rawBox,
                                            orientation: orientation, strict: coreColorAlarm)
                    } else {
                        appearance = .unavailable
                    }
                    var evidence: TrackingOpticalEvidence
                    let ordinaryLimit = max(0.30, SpatialTrackingEngine.shared.maxObservationJump * 2)
                    let frameJump = lastBox.map { hypot(rawBox.midX - $0.midX, rawBox.midY - $0.midY) } ?? 0
                    switch appearance {
                    case .match:
                        consecutiveAppearanceMismatches = 0
                        evidence = .verifiedContinuation
                    case .unavailable:
                        // If inner-core color+luma diverges sharply from frozen T0 and FeaturePrint is unavailable,
                        // reject instead of letting VNTrackObjectRequest slide onto an adjacent distractor.
                        if coreColorAlarm {
                            misses += 1; pendingRecovery = nil; pendingLargeInnovation = nil
                            if shouldRetireSequence(afterFailureAt: frame.timestamp) {
                                self.tracker = nil; patchFlow.resetWorkingState()
                                consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                            }
                            return nil
                        }
                        // Follow the live VN sequence with patch-flow support;
                        // a very confident nearby VN point can bridge weak texture.
                        let supported = (flow?.isReliable == true && observation.confidence >= 0.55) ||
                            (!touchesImageEdge && observation.confidence >= 0.70 && (residual <= ordinaryLimit || frameJump <= 0.12))
                        guard supported else {
                            misses += 1; pendingRecovery = nil; pendingLargeInnovation = nil
                            if shouldRetireSequence(afterFailureAt: frame.timestamp) {
                                self.tracker = nil; patchFlow.resetWorkingState()
                                consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                            }
                            return nil
                        }
                        evidence = .geometryContinuation
                    case .mismatch:
                        // Anti-hijack guard: allow at most 1 brief shadow/lighting flicker ONLY if foreground core
                        // color+luma still agrees with T0 and sub-pixel flow is rock-solid. Two consecutive mismatches
                        // or a core color/luma divergence immediately retires the hijacked VN sequence so Re-ID recovers T0.
                        consecutiveAppearanceMismatches += 1
                        let coreStillCompatible = (liveCoreSim?.sim0 ?? 0.55) >= 0.52
                        guard consecutiveAppearanceMismatches < 2,
                              coreStillCompatible,
                              flow?.isReliable == true, (flow?.inliers ?? 0) >= 6,
                              observation.confidence >= 0.70,
                              (residual <= max(0.18, SpatialTrackingEngine.shared.maxObservationJump * 1.25) || frameJump <= 0.06) else {
                            misses += 1; pendingRecovery = nil; pendingLargeInnovation = nil
                            if consecutiveAppearanceMismatches >= 2 || coreColorAlarm || shouldRetireSequence(afterFailureAt: frame.timestamp) {
                                self.tracker = nil; patchFlow.resetWorkingState()
                                consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                            }
                            return nil
                        }
                        evidence = .geometryContinuation
                    }
                    if confirmedInertialRecovery { evidence = .confirmedContinuation }
                    if rawBox.width > 0.01, rawBox.height > 0.01,
                       rawBox.minX >= 0, rawBox.minY >= 0, rawBox.maxX <= 1, rawBox.maxY <= 1 {
                        let isLarge = prediction.map { !$0.isInFront || residual > ordinaryLimit } ?? false
                        if isLarge {
                            // Two consecutive, flow-or-appearance-verified offsets let a live
                            // tracker correct a badly drifted bearing without letting an
                            // unverified/edge-clipped background jump become a new anchor.
                            let scaleRatio = lastBox.map { max(rawBox.width / $0.width, $0.width / rawBox.width) } ?? 1.0
                            let isSmoothTrack = frameJump <= 0.12 && scaleRatio <= 1.35
                            let canFollow = !touchesImageEdge && !coreColorAlarm && !appearance.isMismatch && (
                                (flow?.isReliable == true && (flow?.inliers ?? 0) >= 6 && observation.confidence >= 0.60) ||
                                (appearance.isMatch && isSmoothTrack && observation.confidence >= 0.72)
                            )
                            guard canFollow, let prediction else {
                                pendingLargeInnovation = nil
                                misses += 1; pendingRecovery = nil
                                if shouldRetireSequence(afterFailureAt: frame.timestamp) {
                                    self.tracker = nil; patchFlow.resetWorkingState()
                                    consecutiveAppearanceMismatches = 0; unreliableFlowStreak = 0
                                }
                                return nil
                            }
                            let offset = CGPoint(x: measuredPoint.x - prediction.point.x,
                                                 y: measuredPoint.y - prediction.point.y)
                            let consistent = pendingLargeInnovation.map {
                                frame.timestamp > $0.timestamp &&
                                frame.timestamp - $0.timestamp < 0.25 &&
                                hypot(offset.x - $0.offset.x, offset.y - $0.offset.y) < 0.08
                            } ?? false
                            if consistent || (appearance.isMatch && observation.confidence >= 0.75 && isSmoothTrack) {
                                evidence = .confirmedContinuation
                                pendingLargeInnovation = nil
                            } else {
                                pendingLargeInnovation = (offset, frame.timestamp)
                                lastBox = rawBox
                                if let flow, flow.isReliable { patchFlow.accept(flow, box: rawBox, point: measuredPoint) }
                                continuity.accept()
                                misses = 0
                                return nil
                            }
                        } else {
                            pendingLargeInnovation = nil
                        }
                        if !touchesImageEdge {
                            // A bounded log-size step suppresses scale breathing. The
                            // actual tracked point stays fixed while the ROI resizes.
                            let gain = 1 - exp(-2 * Double.pi * 1.5 * dt)
                            func smooth(_ old: CGFloat, _ new: CGFloat) -> CGFloat {
                                let delta = min(0.12, max(-0.12, log(Double(new / old))))
                                return old * CGFloat(exp(gain * delta))
                            }
                            boxSize = CGSize(width: smooth(boxSize.width, rawBox.width),
                                             height: smooth(boxSize.height, rawBox.height))
                        }
                        // Smoothed size belongs to the recovery search only.
                        // NEVER feed a synthesized box back to the live sequence.
                        lastBox = rawBox
                        lastBoxTimestamp = frame.timestamp
                        lastBoxPose = currentPose
                        // Rebase the box fallback to the point actually followed by
                        // texture, bounded around seedAnchorUV so outer distractors cannot
                        // pull the anchor point off the subject onto a neighbor.
                        let rawUV = CGPoint(x: (measuredPoint.x - rawBox.minX) / rawBox.width,
                            y: (1 - measuredPoint.y - rawBox.minY) / rawBox.height)
                        if !touchesImageEdge, flow?.isReliable == true,
                           (0...1).contains(rawUV.x), (0...1).contains(rawUV.y) {
                            let maxDrift: CGFloat = 0.22
                            let loX = max(0.14, seedAnchorUV.x - maxDrift)
                            let hiX = min(0.86, seedAnchorUV.x + maxDrift)
                            let loY = max(0.14, seedAnchorUV.y - maxDrift)
                            let hiY = min(0.86, seedAnchorUV.y + maxDrift)
                            let selectedUV = CGPoint(
                                x: min(hiX, max(loX, rawUV.x)),
                                y: min(hiY, max(loY, rawUV.y))
                            )
                            anchorUV = selectedUV
                        }
                        if let flow, flow.isReliable {
                            unreliableFlowStreak = 0
                            patchFlow.accept(flow, box: rawBox, point: measuredPoint)
                        } else {
                            unreliableFlowStreak += 1
                            if unreliableFlowStreak >= 3 && !touchesImageEdge && !coreColorAlarm && !appearance.isMismatch {
                                patchFlow.reseedWorking(buffer: buffer, box: rawBox, point: measuredPoint)
                                unreliableFlowStreak = 0
                            }
                        }
                        continuity.accept()
                        misses = 0; onScreenMisses = 0; pendingRecovery = nil; pendingDetectorRecovery = nil
                        hasLiveObservation = true
                        if !touchesImageEdge {
                            updateAdaptiveTemplate(buffer: buffer, box: rawBox, orientation: orientation,
                                                   timestamp: frame.timestamp, evidence: evidence,
                                                   confidence: observation.confidence,
                                                   flowIsReliable: flow?.isReliable == true)
                            if orientation == .up {
                                NeuralTargetTracker.shared.updateAdaptiveTemplate(from: buffer, at: measuredPoint)
                            }
                        }
                        return (measuredPoint, Double(observation.confidence), evidence, flow?.isReliable == true)
                    }
                }
            } catch { /* An invalid observation never updates the spatial anchor. */ }
            if inertialRecovery != nil {
                inertialRecovery = nil
                self.tracker = nil
                patchFlow.resetWorkingState()
                misses += 1
                return nil
            }
            misses += 1
            pendingRecovery = nil; pendingLargeInnovation = nil
            // Withhold the optical correction on a suspect frame, but retain
            // Vision's identity through a short burst of blur instead of reseeding.
            guard shouldRetireSequence(afterFailureAt: frame.timestamp) else { return nil }
            self.tracker = nil
            patchFlow.resetWorkingState()
            consecutiveAppearanceMismatches = 0
            unreliableFlowStreak = 0
        } else {
            misses += 1
        }
        if prediction?.isInsideImage == true {
            onScreenMisses += 1
        } else {
            onScreenMisses = 0
        }
        if referencePrint == nil {
            // A white or low-texture target may never produce a FeaturePrint.
            // Re-enter a VN sequence at the gyro projection, then require
            // several new, colour-compatible camera frames before fusion.
            _ = seedInertialRecovery(buffer, orientation: orientation,
                                     frame: frame, prediction: prediction)
            return nil
        }
        // Search near the bearing first using FeaturePrint-verified Re-ID (alternating Tier 1
        // semantic detectors and Tier 2 spatial FeaturePrint grid so neither starves the other).
        let searchInterval: TimeInterval = (prediction?.isInsideImage == true) ? 0.15 : 0.30
        guard frame.timestamp - lastSearch >= searchInterval,
              referencePrint != nil else { return nil }
        lastSearch = frame.timestamp
        let center = prediction?.point ?? lastBox.map({ point(in: $0) }) ?? seedPoint
        var searchCenter = center
        if let previous = pendingRecovery,
           let oldProjection = SpatialTrackingEngine.shared.projection(
            at: previous.frame.timestamp, calibration: previous.frame.calibration) {
            searchCenter = CGPoint(x: center.x + previous.point.x - oldProjection.point.x,
                                   y: center.y + previous.point.y - oldProjection.point.y)
        }
        func checkPreviousAgrees(
            _ previous: (point: CGPoint, frame: TrackingFrameContext)?,
            candidatePoint: CGPoint
        ) -> Bool {
            guard let previous, frame.timestamp > previous.frame.timestamp,
                  frame.timestamp - previous.frame.timestamp < 0.75 else { return false }
            let previousPrediction = SpatialTrackingEngine.shared.projection(
                at: previous.frame.timestamp, calibration: previous.frame.calibration)
            let oldError = CGPoint(x: previous.point.x - (previousPrediction?.point.x ?? center.x),
                                   y: previous.point.y - (previousPrediction?.point.y ?? center.y))
            let newError = CGPoint(x: candidatePoint.x - center.x, y: candidatePoint.y - center.y)
            return hypot(newError.x - oldError.x, newError.y - oldError.y) < 0.06
        }

        // Alternate Tier 1 (YOLO/Vision Detectors) and Tier 2 (Spatial FeaturePrint Grid) across
        // search ticks so Tier 2 is never starved by Tier 1 while keeping strict single-tier compute budget.
        let runTier1ThisCycle = preferDetectorReIDNext && (frame.timestamp - lastDetectorReIDTime >= 0.24)
        preferDetectorReIDNext.toggle()

        var tier1Ran = false
        if runTier1ThisCycle {
            lastDetectorReIDTime = frame.timestamp
            tier1Ran = true
            var detectorSearchCenter = center
            if let previous = pendingDetectorRecovery,
               let oldProjection = SpatialTrackingEngine.shared.projection(
                at: previous.frame.timestamp, calibration: previous.frame.calibration) {
                detectorSearchCenter = CGPoint(x: center.x + previous.point.x - oldProjection.point.x,
                                               y: center.y + previous.point.y - oldProjection.point.y)
            }
            if let fastMatch = reidentifyWithDetectors(buffer, orientation: orientation,
                                                       frame: frame, prediction: prediction,
                                                       searchCenter: detectorSearchCenter) {
                let recoveredTracker = VisionObjectSequence(box: fastMatch.2)
                if let observation = try? recoveredTracker.advance(in: buffer, orientation: orientation),
                   observation.confidence >= 0.40 {
                    let confirmedPoint = point(in: observation.boundingBox)
                    if hypot(confirmedPoint.x - fastMatch.0.x, confirmedPoint.y - fastMatch.0.y) < 0.08 {
                        let distanceToBearing = hypot(fastMatch.0.x - center.x, fastMatch.0.y - center.y)
                        let matchesBearing = (prediction?.isInsideImage == true && distanceToBearing <= 0.14)
                        let previousAgrees = checkPreviousAgrees(pendingDetectorRecovery, candidatePoint: fastMatch.0)
                        if matchesBearing || previousAgrees {
                            tracker = recoveredTracker
                            lastBox = observation.boundingBox
                            boxSize = fastMatch.2.size
                            lastBoxTimestamp = frame.timestamp
                            lastBoxPose = SpatialTrackingEngine.shared.pose(at: frame.timestamp) ?? SpatialTrackingEngine.shared.latestPose()
                            patchFlow.reseedWorking(buffer: buffer, box: observation.boundingBox, point: confirmedPoint)
                            continuity.accept()
                            misses = 0; onScreenMisses = 0; offscreenSince = -.infinity; unreliableFlowStreak = 0
                            lastAppearanceCheck = frame.timestamp
                            hasLiveObservation = true
                            pendingRecovery = nil
                            pendingDetectorRecovery = nil
                            pendingLargeInnovation = nil
                            updateAdaptiveTemplate(buffer: buffer, box: observation.boundingBox, orientation: orientation,
                                                   timestamp: frame.timestamp, evidence: .reidentified,
                                                   confidence: observation.confidence,
                                                   flowIsReliable: true)
                            if orientation == .up {
                                NeuralTargetTracker.shared.updateAdaptiveTemplate(from: buffer, at: confirmedPoint)
                            }
                            return (confirmedPoint, min(fastMatch.1, Double(observation.confidence)), .reidentified, true)
                        }
                        pendingDetectorRecovery = (fastMatch.0, frame)
                        return nil
                    }
                }
            } else {
                pendingDetectorRecovery = nil
            }
        }

        // Tier 2: Spatial FeaturePrint Grid Search around gyro bearing (for arbitrary objects / parts)
        let allowFullFrameSweep = (prediction == nil) || (isLivingSubject && offscreenSince.isFinite && frame.timestamp - offscreenSince >= 2.5)
        if !tier1Ran, let recovered = search(buffer, center: searchCenter, orientation: orientation,
                                             allowFullFrameSweep: allowFullFrameSweep) {
            let recoveredTracker = VisionObjectSequence(box: recovered.2)
            if let observation = try? recoveredTracker.advance(in: buffer, orientation: orientation),
               observation.confidence >= 0.40 {
                let confirmedPoint = point(in: observation.boundingBox)
                if hypot(confirmedPoint.x - recovered.0.x, confirmedPoint.y - recovered.0.y) < 0.05 {
                    let distanceToBearing = hypot(recovered.0.x - center.x, recovered.0.y - center.y)
                    let lastCenter = lastBox.map { point(in: $0) }
                    let distanceToLastBox = lastCenter.map { hypot(recovered.0.x - $0.x, recovered.0.y - $0.y) } ?? 1.0
                    let matchesBearing = (prediction?.isInsideImage == true && distanceToBearing <= 0.12) ||
                        (prediction?.isInsideImage == true && distanceToLastBox <= 0.12)
                    let previousAgrees = checkPreviousAgrees(pendingRecovery, candidatePoint: recovered.0)
                    if matchesBearing || previousAgrees {
                        tracker = recoveredTracker
                        lastBox = observation.boundingBox; boxSize = recovered.2.size
                        lastBoxTimestamp = frame.timestamp
                        lastBoxPose = SpatialTrackingEngine.shared.pose(at: frame.timestamp) ?? SpatialTrackingEngine.shared.latestPose()
                        patchFlow.reseedWorking(buffer: buffer, box: observation.boundingBox, point: confirmedPoint)
                        continuity.accept()
                        misses = 0; onScreenMisses = 0; offscreenSince = -.infinity; unreliableFlowStreak = 0
                        lastAppearanceCheck = frame.timestamp
                        hasLiveObservation = true
                        pendingRecovery = nil; pendingDetectorRecovery = nil; pendingLargeInnovation = nil
                        updateAdaptiveTemplate(buffer: buffer, box: observation.boundingBox, orientation: orientation,
                                               timestamp: frame.timestamp, evidence: .reidentified,
                                               confidence: observation.confidence,
                                               flowIsReliable: true)
                        if orientation == .up {
                            NeuralTargetTracker.shared.updateAdaptiveTemplate(from: buffer, at: confirmedPoint)
                        }
                        return (confirmedPoint, min(recovered.1, Double(observation.confidence)), .reidentified, true)
                    }
                }
            }
            pendingRecovery = (recovered.0, frame)
        } else if !tier1Ran {
            pendingRecovery = nil
        }
        // Last-resort inertial re-entry ONLY after sustained on-screen FeaturePrint misses,
        // and still subject to FeaturePrint non-mismatch verification before fusion.
        if onScreenMisses >= 18 {
            _ = seedInertialRecovery(buffer, orientation: orientation,
                                     frame: frame, prediction: prediction)
        }
        return nil
    }

    private func crop(_ buffer: CVPixelBuffer, box: CGRect, orientation: CGImagePropertyOrientation) -> CGImage? {
        let image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        let bounds = image.extent
        let roi = CGRect(x: bounds.minX + box.minX * bounds.width,
                         y: bounds.minY + box.minY * bounds.height,
                         width: box.width * bounds.width, height: box.height * bounds.height).intersection(bounds)
        guard !roi.isNull, roi.width >= 8, roi.height >= 8 else { return nil }
        return context.createCGImage(image, from: roi)
    }

    private func featurePrint(_ buffer: CVPixelBuffer, box: CGRect,
                              orientation: CGImagePropertyOrientation) -> VNFeaturePrintObservation? {
        guard let image = crop(buffer, box: box, orientation: orientation) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        if #available(iOS 17.0, *) {
            req.revision = VNGenerateImageFeaturePrintRequestRevision2
        } else {
            req.revision = VNGenerateImageFeaturePrintRequestRevision1
        }
        req.imageCropAndScaleOption = .scaleFit
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([req])) != nil else { return nil }
        return req.results?.first as? VNFeaturePrintObservation
    }

    private func histogram(_ buffer: CVPixelBuffer, box: CGRect,
                           orientation: CGImagePropertyOrientation) -> [Float]? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        if orientation == .up, format == kCVPixelFormatType_32BGRA {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            guard width > 0, height > 0 else { return nil }
            var bins = [Float](repeating: 0, count: 64)
            var count: Float = 0
            for y in 0..<24 {
                let imageY = min(height - 1, max(0, Int((Double(1 - box.maxY) +
                    (Double(y) + 0.5) * Double(box.height) / 24) * Double(height))))
                for x in 0..<24 {
                    let imageX = min(width - 1, max(0, Int((Double(box.minX) +
                        (Double(x) + 0.5) * Double(box.width) / 24) * Double(width))))
                    let offset = imageY * rowBytes + imageX * 4
                    let b = Float(bytes[offset]), g = Float(bytes[offset + 1])
                    let r = Float(bytes[offset + 2]), total = r + g + b
                    guard total > 24 else { continue }
                    bins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
                    count += 1
                }
            }
            return count > 0 ? bins.map { $0 / count } : nil
        } else if orientation == .up,
                  (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                   format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                  CVPixelBufferGetPlaneCount(buffer) >= 2 {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
            let yBytes = yBase.assumingMemoryBound(to: UInt8.self)
            let uvBytes = uvBase.assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let uvWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
            let uvHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            guard width > 0, height > 0, uvWidth > 0, uvHeight > 0 else { return nil }
            var bins = [Float](repeating: 0, count: 64)
            var count: Float = 0
            for y in 0..<24 {
                let imageY = min(height - 1, max(0, Int((Double(1 - box.maxY) +
                    (Double(y) + 0.5) * Double(box.height) / 24) * Double(height))))
                let uvY = min(uvHeight - 1, max(0, imageY / 2))
                for x in 0..<24 {
                    let imageX = min(width - 1, max(0, Int((Double(box.minX) +
                        (Double(x) + 0.5) * Double(box.width) / 24) * Double(width))))
                    let uvX = min(uvWidth - 1, max(0, imageX / 2))
                    let luma = Float(yBytes[imageY * yStride + imageX])
                    let cb = Float(uvBytes[uvY * uvStride + uvX * 2]) - 128.0
                    let cr = Float(uvBytes[uvY * uvStride + uvX * 2 + 1]) - 128.0
                    let r = max(0, min(255, luma + 1.402 * cr))
                    let g = max(0, min(255, luma - 0.344136 * cb - 0.714136 * cr))
                    let b = max(0, min(255, luma + 1.772 * cb))
                    let total = r + g + b
                    guard total > 24 else { continue }
                    bins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
                    count += 1
                }
            }
            return count > 0 ? bins.map { $0 / count } : nil
        }
        guard let image = crop(buffer, box: box, orientation: orientation) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 24 * 24 * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: 24, height: 24,
                                      bitsPerComponent: 8, bytesPerRow: 96,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24)); return true
        }
        guard drawn else { return nil }
        var bins = [Float](repeating: 0, count: 64)
        var count: Float = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Float(rgba[i]), g = Float(rgba[i + 1]), b = Float(rgba[i + 2])
            let total = r + g + b
            guard total > 24 else { continue }
            bins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
            count += 1
        }
        guard count > 0 else { return nil }
        return bins.map { $0 / count }
    }

    /// Extracts the inner 62% foreground core centered on `anchorUV` (clamped inside `box`)
    /// so background walls or neighboring objects near the box rim never pollute subject color/luma.
    private func innerCoreBox(of box: CGRect) -> CGRect {
        let w = max(0.02, box.width * 0.62)
        let h = max(0.02, box.height * 0.62)
        let cx = box.minX + anchorUV.x * box.width
        let cy = box.minY + anchorUV.y * box.height
        let minX = max(box.minX, min(box.maxX - w, cx - w * 0.5))
        let minY = max(box.minY, min(box.maxY - h, cy - h * 0.5))
        return CGRect(x: minX, y: minY, width: min(w, box.width), height: min(h, box.height))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Joint 64-bin chromaticity + 16-bin luma histogram (< 0.05ms zero-copy) so dark/bright
    /// achromatic objects (e.g. black mouse vs white box or brown desk vs yellow bottle) never collide.
    private func colorLumaSignature(
        _ buffer: CVPixelBuffer,
        box: CGRect,
        orientation: CGImagePropertyOrientation
    ) -> (chroma: [Float], luma: [Float])? {
        guard !box.isNull, box.width > 0.005, box.height > 0.005 else { return nil }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var chromaBins = [Float](repeating: 0, count: 64)
        var lumaBins = [Float](repeating: 0, count: 16)
        var chromaCount: Float = 0
        var lumaCount: Float = 0

        if orientation == .up, format == kCVPixelFormatType_32BGRA {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            guard width > 0, height > 0 else { return nil }
            for y in 0..<20 {
                let imageY = min(height - 1, max(0, Int((Double(1 - box.maxY) +
                    (Double(y) + 0.5) * Double(box.height) / 20.0) * Double(height))))
                for x in 0..<20 {
                    let imageX = min(width - 1, max(0, Int((Double(box.minX) +
                        (Double(x) + 0.5) * Double(box.width) / 20.0) * Double(width))))
                    let offset = imageY * rowBytes + imageX * 4
                    let b = Float(bytes[offset]), g = Float(bytes[offset + 1]), r = Float(bytes[offset + 2])
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    lumaBins[min(15, max(0, Int(lum * (16.0 / 256.0))))] += 1
                    lumaCount += 1
                    let total = r + g + b
                    if total > 24 {
                        chromaBins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
                        chromaCount += 1
                    }
                }
            }
        } else if orientation == .up,
                  (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                   format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                  CVPixelBufferGetPlaneCount(buffer) >= 2 {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
            let yBytes = yBase.assumingMemoryBound(to: UInt8.self)
            let uvBytes = uvBase.assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let uvWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
            let uvHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            guard width > 0, height > 0, uvWidth > 0, uvHeight > 0 else { return nil }
            for y in 0..<20 {
                let imageY = min(height - 1, max(0, Int((Double(1 - box.maxY) +
                    (Double(y) + 0.5) * Double(box.height) / 20.0) * Double(height))))
                let uvY = min(uvHeight - 1, max(0, imageY / 2))
                for x in 0..<20 {
                    let imageX = min(width - 1, max(0, Int((Double(box.minX) +
                        (Double(x) + 0.5) * Double(box.width) / 20.0) * Double(width))))
                    let uvX = min(uvWidth - 1, max(0, imageX / 2))
                    let luma = Float(yBytes[imageY * yStride + imageX])
                    lumaBins[min(15, max(0, Int(luma * (16.0 / 256.0))))] += 1
                    lumaCount += 1
                    let cb = Float(uvBytes[uvY * uvStride + uvX * 2]) - 128.0
                    let cr = Float(uvBytes[uvY * uvStride + uvX * 2 + 1]) - 128.0
                    let r = max(0, min(255, luma + 1.402 * cr))
                    let g = max(0, min(255, luma - 0.344136 * cb - 0.714136 * cr))
                    let b = max(0, min(255, luma + 1.772 * cb))
                    let total = r + g + b
                    if total > 24 {
                        chromaBins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
                        chromaCount += 1
                    }
                }
            }
        } else {
            guard let image = crop(buffer, box: box, orientation: orientation) else { return nil }
            var rgba = [UInt8](repeating: 0, count: 20 * 20 * 4)
            let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let ctx = CGContext(data: bytes.baseAddress, width: 20, height: 20,
                                          bitsPerComponent: 8, bytesPerRow: 80,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 20, height: 20)); return true
            }
            guard drawn else { return nil }
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let r = Float(rgba[i]), g = Float(rgba[i + 1]), b = Float(rgba[i + 2])
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumaBins[min(15, max(0, Int(lum * (16.0 / 256.0))))] += 1
                lumaCount += 1
                let total = r + g + b
                if total > 24 {
                    chromaBins[min(7, Int(8 * r / total)) * 8 + min(7, Int(8 * g / total))] += 1
                    chromaCount += 1
                }
            }
        }

        guard lumaCount > 0 else { return nil }
        let normLuma = lumaBins.map { $0 / lumaCount }
        let normChroma = chromaCount > 0 ? chromaBins.map { $0 / chromaCount } : chromaBins
        return (normChroma, normLuma)
    }

    private static func coreSignatureSimilarity(
        _ a: (chroma: [Float], luma: [Float]),
        _ b: (chroma: [Float], luma: [Float])
    ) -> Float {
        let lumaSim = zip(a.luma, b.luma).reduce(Float(0)) { $0 + sqrt(max(0, $1.0 * $1.1)) }
        let hasChromaA = a.chroma.contains { $0 > 0 }
        let hasChromaB = b.chroma.contains { $0 > 0 }
        guard hasChromaA && hasChromaB else { return lumaSim }
        let chromaSim = zip(a.chroma, b.chroma).reduce(Float(0)) { $0 + sqrt(max(0, $1.0 * $1.1)) }
        let geo = sqrt(max(0, chromaSim * lumaSim))
        let lin = 0.60 * chromaSim + 0.40 * lumaSim
        return 0.55 * geo + 0.45 * lin
    }

    private func updateAdaptiveTemplate(buffer: CVPixelBuffer, box: CGRect,
                                        orientation: CGImagePropertyOrientation,
                                        timestamp: TimeInterval,
                                        evidence: TrackingOpticalEvidence,
                                        confidence: Float,
                                        flowIsReliable: Bool) {
        let isHighQuality = evidence == .verifiedContinuation ||
            evidence == .confirmedContinuation ||
            evidence == .reidentified ||
            (evidence == .geometryContinuation && confidence >= 0.80 && flowIsReliable)
        guard isHighQuality else { return }
        guard timestamp - lastAdaptiveUpdate >= 0.40 else { return }
        guard let referencePrint else { return }

        guard let currentPrint = featurePrint(buffer, box: box, orientation: orientation) else { return }
        var distanceToAnchor: Float = 0
        guard (try? referencePrint.computeDistance(&distanceToAnchor, to: currentPrint)) != nil,
              distanceToAnchor.isFinite, distanceToAnchor <= 0.38 else { return }

        if let refCore = referenceCoreSignature {
            guard let currCore = colorLumaSignature(buffer, box: innerCoreBox(of: box), orientation: orientation),
                  Self.coreSignatureSimilarity(refCore, currCore) >= 0.65 else { return }
            if let prevCore = adaptiveCoreSignature {
                let alpha: Float = 0.14
                var updChroma = [Float](repeating: 0, count: prevCore.chroma.count)
                var updLuma = [Float](repeating: 0, count: prevCore.luma.count)
                var sumC: Float = 0
                var sumL: Float = 0
                for i in 0..<updChroma.count {
                    let v = (1.0 - alpha) * prevCore.chroma[i] + alpha * currCore.chroma[i]
                    updChroma[i] = v
                    sumC += v
                }
                for i in 0..<updLuma.count {
                    let v = (1.0 - alpha) * prevCore.luma[i] + alpha * currCore.luma[i]
                    updLuma[i] = v
                    sumL += v
                }
                let finalC = sumC > 1e-6 ? updChroma.map { $0 / sumC } : currCore.chroma
                let finalL = sumL > 1e-6 ? updLuma.map { $0 / sumL } : currCore.luma
                adaptiveCoreSignature = (finalC, finalL)
            } else {
                adaptiveCoreSignature = currCore
            }
        }

        if let currentHistogram = histogram(buffer, box: box, orientation: orientation) {
            if let currentAdaptiveHist = adaptiveHistogram {
                let anchorSim: Float
                if let refHist = referenceHistogram {
                    anchorSim = zip(refHist, currentHistogram).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) }
                } else {
                    anchorSim = 1.0
                }
                if anchorSim >= 0.60 {
                    let alpha: Float = 0.15
                    var updated = [Float](repeating: 0, count: currentAdaptiveHist.count)
                    var sum: Float = 0
                    for i in 0..<updated.count {
                        let val = (1.0 - alpha) * currentAdaptiveHist[i] + alpha * currentHistogram[i]
                        updated[i] = val
                        sum += val
                    }
                    if sum > 1e-6 {
                        adaptiveHistogram = updated.map { $0 / sum }
                    }
                }
            } else {
                adaptiveHistogram = currentHistogram
            }
        }

        adaptivePrint = currentPrint
        lastAdaptiveUpdate = timestamp
    }

    private func verify(_ buffer: CVPixelBuffer, box: CGRect, orientation: CGImagePropertyOrientation,
                        strict: Bool) -> AppearanceResult {
        guard let referencePrint, let current = featurePrint(buffer, box: box, orientation: orientation)
            else { return .unavailable }
        var distance0: Float = 0
        guard (try? referencePrint.computeDistance(&distance0, to: current)) != nil, distance0.isFinite
            else { return .unavailable }
        var distanceAdaptive: Float?
        if let adaptivePrint {
            var distA: Float = 0
            if (try? adaptivePrint.computeDistance(&distA, to: current)) != nil, distA.isFinite {
                distanceAdaptive = distA
            }
        }
        let config = ingressLock.withLock { (lowTexture, scene.isDeformableNature) }
        // Anti-drift guard: ensure current observation has not drifted completely away from original anchor T0
        let maxAnchorDrift: Float = strict ? (config.0 ? 0.48 : 0.55) : (config.1 ? 0.72 : 0.68)
        guard distance0 <= maxAnchorDrift else { return .mismatch }

        let maximum: Float = strict ? (config.0 ? 0.35 : 0.45) : (config.1 ? 0.65 : 0.60)
        let effectiveDistance = min(distance0, distanceAdaptive ?? distance0)
        guard effectiveDistance <= maximum else { return .mismatch }

        if strict, orientation == .up, NeuralTargetTracker.shared.hasActiveTrainedModel {
            let p = point(in: box)
            // The optional CNN uses a fixed 0.16 image crop; at the image edge,
            // only the box-based feature print remains available.
            if (0.08...0.92).contains(p.x), (0.08...0.92).contains(p.y),
               NeuralTargetTracker.shared.verifyTarget(in: buffer, at: p) < 0.75 { return .mismatch }
        }
        if let referenceHistogram, let currentHistogram = histogram(buffer, box: box, orientation: orientation) {
            let sim0 = zip(referenceHistogram, currentHistogram).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) }
            let simAdapt = adaptiveHistogram.map { zip($0, currentHistogram).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) } } ?? sim0
            guard sim0 >= (strict ? 0.55 : 0.35) else { return .mismatch }
            let effectiveSim = max(sim0, simAdapt)
            guard effectiveSim >= (strict ? 0.72 : 0.45) else { return .mismatch }
        }
        if let refCore = referenceCoreSignature,
           let currCore = colorLumaSignature(buffer, box: innerCoreBox(of: box), orientation: orientation) {
            let coreSim0 = Self.coreSignatureSimilarity(refCore, currCore)
            let coreSimAdapt = adaptiveCoreSignature.map { Self.coreSignatureSimilarity($0, currCore) } ?? coreSim0
            guard coreSim0 >= (strict ? 0.54 : 0.44) else { return .mismatch }
            guard max(coreSim0, coreSimAdapt) >= (strict ? 0.66 : 0.52) else { return .mismatch }
        }
        return .match(Double(effectiveDistance))
    }

    private func matchesReferenceColor(_ buffer: CVPixelBuffer, box: CGRect,
                                        orientation: CGImagePropertyOrientation) -> Bool {
        if let refCore = referenceCoreSignature {
            guard let currCore = colorLumaSignature(buffer, box: innerCoreBox(of: box), orientation: orientation) else { return false }
            let c0 = Self.coreSignatureSimilarity(refCore, currCore)
            let cAdapt = adaptiveCoreSignature.map { Self.coreSignatureSimilarity($0, currCore) } ?? c0
            guard c0 >= (referencePrint == nil ? 0.64 : 0.68),
                  max(c0, cAdapt) >= (referencePrint == nil ? 0.74 : 0.78) else { return false }
        }
        guard let referenceHistogram else { return true }
        guard let current = histogram(buffer, box: box, orientation: orientation) else { return false }
        let sim0 = zip(referenceHistogram, current).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) }
        let simAdapt = adaptiveHistogram.map { zip($0, current).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) } } ?? sim0
        guard sim0 >= (referencePrint == nil ? 0.70 : 0.75) else { return false }
        let effectiveSim = max(sim0, simAdapt)
        return effectiveSim >= (referencePrint == nil ? 0.82 : 0.88)
    }

    private var inertialRecoveryConfidence: Float {
        if referencePrint != nil { return 0.78 }
        return referenceHistogram == nil ? 0.82 : 0.70
    }

    private var inertialRecoveryFrameCount: Int {
        2
    }

    private func seedInertialRecovery(_ buffer: CVPixelBuffer,
                                      orientation: CGImagePropertyOrientation,
                                      frame: TrackingFrameContext,
                                      prediction: TrackingProjection?) -> Bool {
        guard let prediction, prediction.isInsideImage,
              frame.timestamp - lastInertialSearch >= 0.12 else { return false }
        lastInertialSearch = frame.timestamp
        guard let candidateBox = box(at: prediction.point, size: boxSize),
              matchesReferenceColor(buffer, box: candidateBox,
                                    orientation: orientation) else { return false }
        let candidate = VisionObjectSequence(box: candidateBox)
        guard let observation = try? candidate.advance(in: buffer, orientation: orientation),
              observation.confidence >= inertialRecoveryConfidence else { return false }
        let observedBox = observation.boundingBox
        guard observedBox.minX.isFinite, observedBox.minY.isFinite,
              observedBox.width.isFinite, observedBox.height.isFinite,
              observedBox.width > 0.01, observedBox.height > 0.01,
              observedBox.minX >= 0, observedBox.minY >= 0,
              observedBox.maxX <= 1, observedBox.maxY <= 1 else { return false }
        let candidatePoint = point(in: observedBox)
        guard hypot(candidatePoint.x - prediction.point.x,
                    candidatePoint.y - prediction.point.y) <= 0.08 else { return false }
        tracker = candidate
        lastBox = observedBox
        lastBoxTimestamp = frame.timestamp
        lastBoxPose = SpatialTrackingEngine.shared.pose(at: frame.timestamp) ?? SpatialTrackingEngine.shared.latestPose()
        patchFlow.reseedWorking(buffer: buffer, box: observedBox, point: candidatePoint)
        continuity.accept()
        misses = 0
        inertialRecovery = (1, frame.timestamp)
        return true
    }

    private func search(_ buffer: CVPixelBuffer, center: CGPoint,
                        orientation: CGImagePropertyOrientation,
                        allowFullFrameSweep: Bool = false) -> (CGPoint, Double, CGRect)? {
        let step = max(0.02, min(0.06, min(boxSize.width, boxSize.height) * 0.3))
        var candidates: [(CGPoint, Double, CGRect)] = []
        let neighbors = [CGPoint(x: center.x - step, y: center.y),
                         CGPoint(x: center.x + step, y: center.y),
                         CGPoint(x: center.x, y: center.y - step),
                         CGPoint(x: center.x, y: center.y + step),
                         CGPoint(x: center.x - step, y: center.y - step),
                         CGPoint(x: center.x + step, y: center.y + step),
                         CGPoint(x: center.x - step, y: center.y + step),
                         CGPoint(x: center.x + step, y: center.y - step)]
        var proposals = [center]
        for offset in 0..<neighbors.count {
            proposals.append(neighbors[(searchCursor + offset) % neighbors.count])
        }
        searchCursor = (searchCursor + 2) % 25
        if misses >= 6 {
            let radius: CGFloat = misses < 20 ? 0.12 : 0.24
            for index in 0..<8 {
                let angle = Double((index + searchCursor) % 8) * Double.pi / 4
                proposals.append(CGPoint(x: center.x + radius * CGFloat(cos(angle)),
                                         y: center.y + radius * CGFloat(sin(angle))))
            }
        }
        if allowFullFrameSweep && misses >= 20 {
            // Sweep a 5x5 image grid ONLY when gyro is unavailable or a living subject has
            // been absent long enough to move across the scene. Never sweep unrelated rooms
            // for static/generic objects whose gyro bearing is far off-screen.
            for index in 0..<8 {
                let cell = (fullFrameSearchCursor + index) % 25
                proposals.append(CGPoint(x: (CGFloat(cell % 5) + 0.5) / 5,
                                         y: (CGFloat(cell / 5) + 0.5) / 5))
            }
            fullFrameSearchCursor = (fullFrameSearchCursor + 2) % 25
        }
        // Spread the neural checks over time so recovery cannot monopolize the
        // same queue that feeds the live camera preview.
        var checksByRegion = [0, 0, 0]
        let budgets = (allowFullFrameSweep && misses >= 20) ? [1, 0, 2] : (misses >= 6 ? [1, 2, 0] : [2, 0, 0])
        for (index, p) in proposals.prefix(25).enumerated() {
            let region = index < 9 ? 0 : (index < 17 ? 1 : 2)
            guard checksByRegion[region] < budgets[region] else { continue }
            let scale: CGFloat = index >= 17 ? [0.75, 1.0, 1.35][(searchCursor + index) % 3] : 1
            let candidateSize = CGSize(width: boxSize.width * scale, height: boxSize.height * scale)
            guard let roi = box(at: p, size: candidateSize) else { continue }
            // Cheap color evidence runs before the heavier FeaturePrint.
            if let referenceHistogram, let current = histogram(buffer, box: roi, orientation: orientation) {
                let sim0 = zip(referenceHistogram, current).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) }
                let simAdapt = adaptiveHistogram.map { zip($0, current).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) } } ?? sim0
                guard max(sim0, simAdapt) >= 0.62, sim0 >= 0.45 else { continue }
            }
            checksByRegion[region] += 1
            if case let .match(distance) = verify(buffer, box: roi, orientation: orientation, strict: true) {
                candidates.append((p, distance, roi))
            }
        }
        candidates.sort { $0.1 < $1.1 }
        guard let best = candidates.first else { return nil }
        // Nearby overlapping crops are one hypothesis. Only compare distinct ROIs.
        if let rival = candidates.dropFirst().first(where: {
            hypot($0.0.x - best.0.x, $0.0.y - best.0.y) > step * 1.5
        }), rival.1 - best.1 < 0.04 { return nil }
        return (best.0, 0.80, best.2)
    }

    private func classifyPinnedCategory(in buffer: CVPixelBuffer, box: CGRect, point: CGPoint,
                                        orientation: CGImagePropertyOrientation) -> NeuralSubjectCategory {
        let visionPoint = CGPoint(x: point.x, y: 1 - point.y)
        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        guard (try? handler.perform([faceReq, humanReq, animalReq])) != nil else {
            return .foregroundObject
        }
        if let faces = faceReq.results {
            for f in faces where f.confidence >= 0.40 {
                let inter = f.boundingBox.intersection(box)
                if f.boundingBox.contains(visionPoint) || (!inter.isNull && inter.width * inter.height > 0.20 * box.width * box.height) {
                    return .face
                }
            }
        }
        if let animals = animalReq.results {
            for a in animals where a.confidence >= 0.40 {
                let inter = a.boundingBox.intersection(box)
                if a.boundingBox.contains(visionPoint) || (!inter.isNull && inter.width * inter.height > 0.20 * box.width * box.height) {
                    return .animal
                }
            }
        }
        if let humans = humanReq.results {
            for h in humans where h.confidence >= 0.40 {
                let inter = h.boundingBox.intersection(box)
                if h.boundingBox.contains(visionPoint) || (!inter.isNull && inter.width * inter.height > 0.20 * box.width * box.height) {
                    return .human
                }
            }
        }
        return .foregroundObject
    }

    func reidentifyWithDetectors(
        _ buffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        frame: TrackingFrameContext,
        prediction: TrackingProjection?,
        searchCenter: CGPoint
    ) -> (CGPoint, Double, CGRect)? {
        guard referencePrint != nil else { return nil }
        let reidSpan = CameraLogger.beginTrace("TRACK.reidentifyWithDetectors", detail: "cat=\(pinnedCategory.rawValue)", category: .tracking)
        defer { CameraLogger.endTrace(reidSpan) }
        var candidates: [(visionBox: CGRect, category: NeuralSubjectCategory, confidence: Float)] = []

        // 1. YOLO CoreML candidates (high accuracy semantic bounding boxes)
        if YOLODetectionEngine.shared.hasYOLOModel {
            let yoloCandidates = YOLODetectionEngine.shared.detectObjects(
                pixelBuffer: buffer,
                orientation: orientation,
                cancellation: CompositionAnalysisCancellation()
            )
            for c in yoloCandidates where c.confidence >= 0.45 {
                let vBox = CompositionPureCalculations.uprightToVisionRect(c.boundingBox)
                candidates.append((vBox, c.category, c.confidence))
            }
        }

        // 2. Apple Vision Multi-Request Suite targeted to pinned category (Face, Human, Animal, Saliency)
        var requests: [VNRequest] = []
        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()
        let saliencyReq = VNGenerateObjectnessBasedSaliencyImageRequest()

        switch pinnedCategory {
        case .face:
            requests = [faceReq]
        case .human:
            requests = [humanReq, faceReq]
        case .animal:
            requests = [animalReq]
        case .foregroundObject, .general:
            requests = [saliencyReq]
        }

        if !requests.isEmpty {
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
            if (try? handler.perform(requests)) != nil {
                if let faces = faceReq.results {
                    for f in faces where f.confidence >= 0.40 {
                        candidates.append((f.boundingBox, .face, f.confidence))
                    }
                }
                if let humans = humanReq.results {
                    for h in humans where h.confidence >= 0.40 {
                        candidates.append((h.boundingBox, .human, h.confidence))
                    }
                }
                if let animals = animalReq.results {
                    for a in animals where a.confidence >= 0.40 {
                        candidates.append((a.boundingBox, .animal, a.confidence))
                    }
                }
                if let salients = saliencyReq.results?.first?.salientObjects {
                    for s in salients {
                        candidates.append((s.boundingBox, .foregroundObject, s.confidence))
                    }
                }
            }
        }

        guard !candidates.isEmpty else { return nil }

        // Deduplicate overlapping candidates across detector engines
        var uniqueCandidates: [(visionBox: CGRect, category: NeuralSubjectCategory, confidence: Float)] = []
        for cand in candidates {
            let b = cand.visionBox
            guard b.minX >= 0, b.minY >= 0, b.maxX <= 1, b.maxY <= 1,
                  b.width >= 0.03, b.height >= 0.03 else { continue }
            let isDuplicate = uniqueCandidates.contains { existing in
                let inter = existing.visionBox.intersection(b)
                guard !inter.isNull, !inter.isEmpty else { return false }
                let interArea = inter.width * inter.height
                let smallerArea = min(existing.visionBox.width * existing.visionBox.height, b.width * b.height)
                return smallerArea > 0 && (interArea / smallerArea) > 0.60
            }
            if !isDuplicate {
                uniqueCandidates.append((b, cand.category, cand.confidence))
            }
        }

        let pinnedArea = max(1e-4, boxSize.width * boxSize.height)

        struct PreCandidate {
            let visionBox: CGRect
            let category: NeuralSubjectCategory
            let point: CGPoint
            let preScore: Double
        }

        var candidatePool: [PreCandidate] = []

        for cand in uniqueCandidates {
            let b = cand.visionBox
            // Reject candidates clipped against the frame rim during Re-ID to avoid border lock-on drift.
            guard b.minX > 0.015, b.minY > 0.015, b.maxX < 0.985, b.maxY < 0.985 else { continue }
            let candArea = b.width * b.height
            let areaRatio = candArea / pinnedArea
            guard areaRatio >= 0.30, areaRatio <= 3.2 else { continue }

            let candPoint = point(in: b)
            let distToCenter = hypot(candPoint.x - searchCenter.x, candPoint.y - searchCenter.y)
            // Hard spatial proximity bound relative to the gyro bearing: covers large close-range
            // parallax (~25-30 deg) while blocking unrelated background objects across the room.
            if let prediction, prediction.isInFront {
                let maxDetectorDist: CGFloat = (pinnedCategory == .face || pinnedCategory == .human || pinnedCategory == .animal) ? 0.55 : 0.42
                guard distToCenter <= maxDetectorDist else { continue }
            }

            // Strict semantic category guard: a pinned face/human/animal cannot be hijacked by
            // an unrelated background saliency blob or different semantic class.
            switch pinnedCategory {
            case .face:
                guard cand.category == .face else { continue }
            case .animal:
                guard cand.category == .animal else { continue }
            case .human:
                guard cand.category == .human || cand.category == .face else { continue }
            case .foregroundObject, .general:
                break
            }

            if pinnedCategory == .face || pinnedCategory == .foregroundObject {
                let candAspect = b.width / b.height
                let pinnedAspect = boxSize.width / boxSize.height
                let aspectDeviation = max(candAspect / pinnedAspect, pinnedAspect / candAspect)
                guard aspectDeviation <= 2.4 else { continue }
            }

            // Quick color + luma core signature pre-filter
            var colorScore: Double = 0.5
            if let refCore = referenceCoreSignature,
               let candCore = colorLumaSignature(buffer, box: innerCoreBox(of: b), orientation: orientation) {
                let sim0 = Self.coreSignatureSimilarity(refCore, candCore)
                let simAdapt = adaptiveCoreSignature.map { Self.coreSignatureSimilarity($0, candCore) } ?? sim0
                guard max(sim0, simAdapt) >= 0.62, sim0 >= 0.46 else { continue }
                colorScore = 1.0 - Double(max(sim0, simAdapt))
            } else if let referenceHistogram, let candHist = histogram(buffer, box: b, orientation: orientation) {
                let sim0 = zip(referenceHistogram, candHist).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) }
                let simAdapt = adaptiveHistogram.map { zip($0, candHist).reduce(Float(0)) { $0 + sqrt($1.0 * $1.1) } } ?? sim0
                guard max(sim0, simAdapt) >= 0.62, sim0 >= 0.46 else { continue }
                colorScore = 1.0 - Double(max(sim0, simAdapt))
            }

            let categoryBonus = (cand.category == pinnedCategory) ? 0.0 : 0.12
            let preScore = colorScore + Double(distToCenter) * 0.42 + categoryBonus
            candidatePool.append(PreCandidate(visionBox: b, category: cand.category, point: candPoint, preScore: preScore))
        }

        // Budgeting: verify at most top 2 candidates with expensive FeaturePrint
        candidatePool.sort { $0.preScore < $1.preScore }
        let topCandidates = candidatePool.prefix(2)

        var validMatches: [(point: CGPoint, score: Double, visionBox: CGRect)] = []

        for cand in topCandidates {
            // Strict Anti-Hijacking verification: passes through Dual-Template T0 and Tt
            let verifyResult = verify(buffer, box: cand.visionBox, orientation: orientation, strict: true)
            guard case let .match(featureDistance) = verifyResult else { continue }

            let distToCenter = hypot(cand.point.x - searchCenter.x, cand.point.y - searchCenter.y)
            let categoryBonus = (cand.category == pinnedCategory) ? 0.0 : 0.12
            let combinedScore = featureDistance + Double(distToCenter) * 0.42 + categoryBonus
            validMatches.append((cand.point, combinedScore, cand.visionBox))
        }

        guard !validMatches.isEmpty else { return nil }
        validMatches.sort { $0.score < $1.score }
        guard let best = validMatches.first else { return nil }

        if let rival = validMatches.dropFirst().first {
            if hypot(rival.point.x - best.point.x, rival.point.y - best.point.y) > 0.08,
               rival.score - best.score < 0.05 {
                return nil
            }
        }

        return (best.point, 0.85, best.visionBox)
    }

    private func deliver(_ point: CGPoint?, confidence: Double, buffer: CVPixelBuffer,
                         frame: TrackingFrameContext?, evidence: TrackingOpticalEvidence?,
                         isFlowReliable: Bool, epoch: UInt64) {
        let schedule = ingressLock.withLock { () -> Bool in
            guard generation == epoch else { return false }
            // The large, verified bearing correction must reach Spatial before
            // a newer ordinary frame can replace it in the Main coalescer.
            if pendingTargetDelivery?.4 == .reidentified && evidence != .reidentified { return false }
            if pendingTargetDelivery?.4 == .confirmedContinuation &&
                evidence != .confirmedContinuation && evidence != .reidentified { return false }
            let box = lastBox.map {
                CGRect(x: $0.minX, y: 1 - $0.maxY,
                       width: $0.width, height: $0.height)
            }
            pendingTargetDelivery = (point, confidence, buffer, frame, evidence, box, isFlowReliable, epoch)
            guard !targetDeliveryScheduled else { return false }
            targetDeliveryScheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let delivery = self.ingressLock.withLock { () -> (CGPoint?, Double, CVPixelBuffer,
                TrackingFrameContext?, TrackingOpticalEvidence?, CGRect?, Bool, UInt64)? in
                let delivery = self.pendingTargetDelivery
                self.pendingTargetDelivery = nil; self.targetDeliveryScheduled = false
                return delivery
            }
            guard let (point, confidence, buffer, frame, evidence, box, isFlowReliable, epoch) = delivery,
                  self.isCurrent(epoch) else { return }
            if let measured = self.onTargetMeasurement {
                if let point, let frame, let evidence {
                    measured(TrackingOpticalMeasurement(point: point, confidence: confidence,
                        pixelBuffer: buffer, frame: frame, evidence: evidence,
                        subjectBox: box, isFlowReliable: isFlowReliable))
                }
            }
            if let timed = self.onTargetTrackedWithTimestamp {
                if let frame { timed(point, confidence, buffer, frame) }
            } else { self.onTargetTracked?(point, confidence, buffer) }
        }
    }

    private func detect(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                        frame: TrackingFrameContext?, epoch: UInt64) {
        detectionFrameCount += 1
        var result = SubjectDetectionResult()
        var candidates: [LiveDetectedEntity] = []

        // Lỗ hổng 1: Phân tầng nhịp chạy (Cadence Throttling) để chống nghẽn ANE & quá nhiệt
        // Nhịp nhanh (mỗi frame): Face, Human, Animal, YOLO
        // Nhịp chậm (mỗi 5 frame ~ 4-5 Hz): Horizon, Classify, Saliency, ForegroundMask
        let runSlowRequests = (detectionFrameCount % 5 == 1)

        let faceRequest = VNDetectFaceRectanglesRequest()
        let humanRequest = VNDetectHumanRectanglesRequest()
        humanRequest.upperBodyOnly = false
        let animalRequest = VNRecognizeAnimalsRequest()

        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        var visionRequests: [VNRequest] = [faceRequest, humanRequest, animalRequest]

        var horizonRequest: VNDetectHorizonRequest? = nil
        var classifyRequest: VNClassifyImageRequest? = nil
        var saliencyRequest: VNGenerateAttentionBasedSaliencyImageRequest? = nil
        var objectnessRequest: VNGenerateObjectnessBasedSaliencyImageRequest? = nil

        if runSlowRequests {
            let hReq = VNDetectHorizonRequest()
            horizonRequest = hReq
            visionRequests.append(hReq)

            let cReq = VNClassifyImageRequest()
            classifyRequest = cReq
            visionRequests.append(cReq)

            let sReq = VNGenerateAttentionBasedSaliencyImageRequest()
            saliencyRequest = sReq
            visionRequests.append(sReq)

            let oReq = VNGenerateObjectnessBasedSaliencyImageRequest()
            objectnessRequest = oReq
            visionRequests.append(oReq)
        }

        if (try? handler.perform(visionRequests)) != nil {
            // (a) Khuôn mặt (cho phép khuôn mặt nhỏ ở xa từ 1.8% khung để kích hoạt zoom chân dung xa)
            if let faces = faceRequest.results {
                for face in faces where face.confidence >= 0.35 {
                    let rect = CompositionPureCalculations.visionToUprightRect(face.boundingBox)
                    guard rect.width >= 0.018, rect.height >= 0.018, rect.width <= 0.95, rect.height <= 0.95 else { continue }
                    candidates.append(LiveDetectedEntity(
                        rect: rect,
                        label: "Khuôn mặt",
                        confidence: face.confidence,
                        category: .face
                    ))
                }
            }
            result.faceRectangles = candidates.filter { $0.category == .face }.map { $0.rect }

            // (b) Thân người (giữ cả người quay lưng / đứng xa chưa lộ rõ mặt khi độ tin cậy thân người >= 0.52)
            let detectedFaces = candidates.filter { $0.category == .face }
            if let humans = humanRequest.results {
                for obs in humans where obs.confidence >= 0.42 {
                    let rect = CompositionPureCalculations.visionToUprightRect(obs.boundingBox)
                    guard rect.width >= 0.035, rect.height >= 0.045, rect.width <= 0.96, rect.height <= 0.96 else { continue }
                    let hasMatchingFace = detectedFaces.contains { face in
                        rect.contains(CGPoint(x: face.rect.midX, y: face.rect.midY)) ||
                        (abs(face.rect.midX - rect.midX) < rect.width * 0.48 && face.rect.minY <= rect.minY + rect.height * 0.48)
                    }
                    guard hasMatchingFace || obs.confidence >= 0.52 else { continue }
                    let boostedConf = hasMatchingFace ? min(0.99, obs.confidence + 0.08) : obs.confidence
                    candidates.append(LiveDetectedEntity(
                        rect: rect,
                        label: "Người",
                        confidence: boostedConf,
                        category: .human
                    ))
                }
            }

            // (c) Động vật / Thú cưng
            if let animals = animalRequest.results {
                for obs in animals where obs.confidence >= 0.50 {
                    let topLabel = obs.labels.first?.identifier.lowercased() ?? ""
                    let name = topLabel.contains("cat") ? "Mèo" : (topLabel.contains("dog") ? "Chó" : "Thú cưng")
                    let rect = CompositionPureCalculations.visionToUprightRect(obs.boundingBox)
                    guard rect.width >= 0.05, rect.height >= 0.05, rect.width <= 0.95, rect.height <= 0.95 else { continue }
                    candidates.append(LiveDetectedEntity(
                        rect: rect,
                        label: name,
                        confidence: obs.confidence,
                        category: .animal
                    ))
                }
            }

            // Xử lý các request nhịp chậm hoặc tái sử dụng cache
            if runSlowRequests {
                if let horizon = horizonRequest?.results?.first {
                    cachedDetectedHorizonAngle = horizon.angle
                    let normY = 0.5 - CGFloat(horizon.transform.ty)
                    cachedDetectedHorizonY = max(0.08, min(0.92, normY))
                }
                if let classifications = classifyRequest?.results {
                    for c in classifications.prefix(5) where c.confidence >= 0.25 {
                        let id = c.identifier.lowercased()
                        if id.contains("landscape") || id.contains("mountain") || id.contains("nature") || id.contains("sky") || id.contains("water") || id.contains("sea") || id.contains("forest") {
                            cachedDetectedScene = .landscape
                            break
                        } else if id.contains("building") || id.contains("architecture") || id.contains("interior") || id.contains("room") {
                            cachedDetectedScene = .architecture
                            break
                        } else if id.contains("food") || id.contains("dish") || id.contains("meal") {
                            cachedDetectedScene = .food
                            break
                        } else if id.contains("plant") || id.contains("flower") {
                            cachedDetectedScene = .foliage
                            break
                        }
                    }
                }
                var newSaliencyPoints: [CGPoint] = []
                var newSaliencyRects: [(rect: CGRect, confidence: Float, isObjectness: Bool)] = []
                if let objectnessObjects = objectnessRequest?.results?.first?.salientObjects {
                    for obj in objectnessObjects where obj.confidence >= 0.32 {
                        let rect = CompositionPureCalculations.visionToUprightRect(obj.boundingBox)
                        let area = rect.width * rect.height
                        if rect.width >= 0.04, rect.height >= 0.04, area >= 0.008, area <= 0.45 {
                            newSaliencyPoints.append(CGPoint(x: rect.midX, y: rect.midY))
                            newSaliencyRects.append((rect: rect, confidence: obj.confidence, isObjectness: true))
                        }
                    }
                }
                if let salientObjects = saliencyRequest?.results?.first?.salientObjects {
                    for obj in salientObjects where obj.confidence >= 0.35 {
                        let rect = CompositionPureCalculations.visionToUprightRect(obj.boundingBox)
                        let area = rect.width * rect.height
                        if rect.width >= 0.04, rect.height >= 0.04, area >= 0.008, area <= 0.52 {
                            newSaliencyPoints.append(CGPoint(x: rect.midX, y: rect.midY))
                            newSaliencyRects.append((rect: rect, confidence: obj.confidence, isObjectness: false))
                        }
                    }
                }
                cachedSaliencyPoints = newSaliencyPoints
                cachedSaliencyRects = newSaliencyRects
            }
        }

        // Tái sử dụng kết quả bối cảnh / đường chân trời / Saliency từ cache
        result.detectedHorizonAngle = cachedDetectedHorizonAngle
        result.detectedHorizonY = cachedDetectedHorizonY
        result.detectedScene = cachedDetectedScene
        result.saliencyPoints = cachedSaliencyPoints

        // Bổ sung các chủ thể tiền cảnh Objectness / Saliency với đúng bounding box thực tế
        let saliencyLabel: String = {
            switch cachedDetectedScene {
            case .food: return "Món ăn / Đồ uống"
            case .foliage, .macro: return "Hoa lá / Chi tiết"
            case .architecture: return "Chi tiết kiến trúc"
            default: return "Chủ thể tiền cảnh"
            }
        }()
        for item in cachedSaliencyRects {
            let pt = CGPoint(x: item.rect.midX, y: item.rect.midY)
            let overlapsExisting = candidates.contains {
                $0.rect.contains(pt)
            }
            if !overlapsExisting {
                candidates.append(LiveDetectedEntity(
                    rect: item.rect,
                    label: item.isObjectness ? saliencyLabel : "Vùng nổi bật",
                    confidence: item.isObjectness ? min(0.92, item.confidence * 1.15) : max(0.55, item.confidence),
                    category: .foregroundObject
                ))
            }
        }

        // 2. Real YOLO CoreML (chỉ chạy ở nhịp đầy đủ khi AI active hoặc ở nhịp slowRequest khi idle để chống nóng máy)
        if YOLODetectionEngine.shared.hasYOLOModel && (!isIdlePreviewMode || runSlowRequests) {
            let yoloCandidates = YOLODetectionEngine.shared.detectObjects(
                pixelBuffer: buffer,
                orientation: orientation,
                cancellation: CompositionAnalysisCancellation()
            )
            for c in yoloCandidates where c.confidence >= 0.34 {
                guard c.boundingBox.width >= 0.04, c.boundingBox.height >= 0.04,
                      c.boundingBox.width <= 0.95, c.boundingBox.height <= 0.95 else { continue }
                candidates.append(LiveDetectedEntity(
                    rect: c.boundingBox,
                    label: c.label,
                    confidence: c.confidence,
                    category: c.category
                ))
            }
        }

        candidates = deduplicateCandidates(candidates)

        // Lỗ hổng 3: Kiểm tra sự tồn tại của đối tượng lớn ở tiền/trung cảnh
        let hasLargeForeground = candidates.contains { ($0.category == .human || $0.category == .animal || $0.category == .foregroundObject) && ($0.rect.width * $0.rect.height >= 0.07) }

        // 3. Chấm điểm Trọng số Nhiếp ảnh Động (SubjectRelevanceScore) kèm Quán tính Chủ thể (Subject Persistence)
        let scoredCandidates: [(LiveDetectedEntity, Double)] = candidates.map { c in
            let matchingFaceRect = result.faceRectangles.first(where: { c.rect.contains($0) || c.rect.intersects($0) })
            let hasMatchingFace = c.category == .face || (c.category == .human && matchingFaceRect != nil)
            let hasSaliency = result.saliencyPoints.contains { c.rect.contains($0) }
            let estimatedGaze: Double = {
                if c.category == .face {
                    let aspect = c.rect.width / max(0.001, c.rect.height)
                    return max(-0.2, min(0.85, 1.0 - abs(Double(aspect) - 0.82) * 1.4))
                } else if let faceRect = matchingFaceRect, c.rect.width > 0.01 {
                    let normOffset = abs(faceRect.midX - c.rect.midX) / (c.rect.width * 0.5)
                    return max(-0.3, min(0.85, 0.85 - Double(normOffset) * 0.9))
                }
                return 0.0
            }()
            let score = CompositionCalculator.calculateSubjectRelevance(
                rect: c.rect,
                category: c.category,
                confidence: Double(c.confidence),
                gaze: estimatedGaze,
                hasFace: hasMatchingFace,
                saliencyDensity: hasSaliency ? 0.85 : 0.45,
                previousWinningRect: previousHeroRect,
                previousWinningAnchor: previousHeroAnchor,
                hasLargeForegroundSubject: hasLargeForeground
            )
            return (c, score)
        }.sorted { $0.1 > $1.1 }

        let rankedCandidates = scoredCandidates.map { $0.0 }
        result.detectedEntities = rankedCandidates
        result.dominantSubjectRect = rankedCandidates.first?.rect ?? result.faceRectangles.first
        result.confidence = rankedCandidates.first?.confidence ?? 0

        // 4. Xác định Điểm neo Chủ thể Thực sự (S_anchor) & Điểm lấy nét thông minh (Hệ tọa độ Upright y=0 ở đỉnh trên)
        let focus: CGPoint
        let type: SmartFocusType
        if let hero = rankedCandidates.first {
            if hero.category == .face {
                focus = CGPoint(x: hero.rect.midX, y: hero.rect.midY)
                type = .face
            } else if hero.category == .human {
                // Điểm neo đặt tại 1/3 trên của cơ thể (khuôn mặt / mắt) thay vì giữa bụng
                let upperFocusY = hero.rect.minY + hero.rect.height * 0.28
                focus = CGPoint(x: hero.rect.midX, y: upperFocusY)
                type = .face
            } else if hero.category == .animal {
                let upperFocusY = hero.rect.minY + hero.rect.height * 0.35
                focus = CGPoint(x: hero.rect.midX, y: upperFocusY)
                type = .salientObject
            } else {
                focus = CGPoint(x: hero.rect.midX, y: hero.rect.midY)
                type = .salientObject
            }
            result.focalAnchorPoint = focus
            previousHeroRect = hero.rect
            previousHeroAnchor = focus
        } else {
            // Không có chủ thể rời rạc (Thiên nhiên / Kiến trúc): Neo vào chân trời hoặc trọng tâm thị giác
            if let horizonY = result.detectedHorizonY {
                focus = CGPoint(x: 0.5, y: horizonY)
            } else if let firstSaliency = result.saliencyPoints.first {
                focus = firstSaliency
            } else {
                focus = CGPoint(x: 0.5, y: 0.5)
            }
            type = .center
            result.focalAnchorPoint = focus
            previousHeroRect = nil
            previousHeroAnchor = focus
        }

        // Lỗ hổng 5: Đóng gói SceneCompositionEvidence cho Phase 4
        let totalSaliencyCount = max(1, result.saliencyPoints.count)
        let heroBox = rankedCandidates.first?.rect ?? CGRect(x: 0.25, y: 0.25, width: 0.50, height: 0.50)
        let insideSaliencyCount = result.saliencyPoints.filter { heroBox.contains($0) }.count
        let focalSaliencyRatio = Double(insideSaliencyCount) / Double(totalSaliencyCount)

        let edgeClutterCount = candidates.filter { min($0.rect.minX, min($0.rect.minY, min(1.0 - $0.rect.maxX, 1.0 - $0.rect.maxY))) < 0.05 }.count
        let edgeClutterScore = min(1.0, Double(edgeClutterCount) * 0.35)

        result.focalSaliencyRatio = focalSaliencyRatio
        result.edgeClutterScore = edgeClutterScore

        self.latestSceneEvidence = SceneCompositionEvidence(
            primarySubjectRect: heroBox,
            focalAnchorPoint: focus,
            focalCategory: rankedCandidates.first?.category ?? .general,
            focalSaliencyRatio: focalSaliencyRatio,
            edgeClutterScore: edgeClutterScore,
            detectedScene: result.detectedScene,
            detectedHorizonY: result.detectedHorizonY,
            timestamp: CACurrentMediaTime()
        )

        let photometrics = estimateScenePhotometrics(from: buffer)
        result.averageLuminance = photometrics.luminance
        result.estimatedColorTemp = photometrics.colorTemperature

        // Keep only the newest undelivered detection. A blocked main queue
        // must never accumulate camera-pool buffers at the analysis frame rate.
        let schedule = ingressLock.withLock { () -> Bool in
            guard generation == epoch else { return false }
            pendingDetectionDelivery = (result, buffer, frame, focus, type, epoch)
            guard !detectionDeliveryScheduled else { return false }
            detectionDeliveryScheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let delivery = self.ingressLock.withLock { () ->
                (SubjectDetectionResult, CVPixelBuffer, TrackingFrameContext?, CGPoint, SmartFocusType, UInt64)? in
                let delivery = self.pendingDetectionDelivery
                self.pendingDetectionDelivery = nil
                self.detectionDeliveryScheduled = false
                return delivery
            }
            guard let (result, buffer, frame, focus, type, epoch) = delivery,
                  self.isCurrent(epoch) else { return }
            self.onDetectionWithSource?(result, buffer, frame)
            self.onDetectionCompleted?(result)
            self.onSmartFocusPointCalculated?(focus, type)
        }
    }

    private func estimateScenePhotometrics(from buffer: CVPixelBuffer) -> (luminance: Float, colorTemperature: Float) {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            return (0.5, 5500.0)
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        if format == kCVPixelFormatType_32BGRA,
           let base = CVPixelBufferGetBaseAddress(buffer) {
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            guard width >= 16, height >= 16, stride >= width * 4 else {
                return (0.5, 5500.0)
            }
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var sumR: Float = 0
            var sumG: Float = 0
            var sumB: Float = 0
            var sumY: Float = 0
            let gridSize = 16
            let count = Float(gridSize * gridSize)
            for gy in 0..<gridSize {
                let y = min(height - 1, max(0, (gy * height + height / 2) / gridSize))
                let rowOffset = y * stride
                for gx in 0..<gridSize {
                    let x = min(width - 1, max(0, (gx * width + width / 2) / gridSize))
                    let idx = rowOffset + x * 4
                    let b = Float(ptr[idx]) / 255.0
                    let g = Float(ptr[idx + 1]) / 255.0
                    let r = Float(ptr[idx + 2]) / 255.0
                    sumR += r
                    sumG += g
                    sumB += b
                    sumY += 0.2126 * r + 0.7152 * g + 0.0722 * b
                }
            }
            let avgLum = max(0.02, min(0.98, sumY / count))
            let rMean = sumR / count
            let gMean = sumG / count
            let bMean = sumB / count
            let X = 0.4124 * rMean + 0.3576 * gMean + 0.1805 * bMean
            let Y = 0.2126 * rMean + 0.7152 * gMean + 0.0722 * bMean
            let Z = 0.0193 * rMean + 0.1192 * gMean + 0.9505 * bMean
            let denom = X + Y + Z
            guard denom > 0.01 else { return (avgLum, 5500.0) }
            let cx = Double(X / denom)
            let cy = Double(Y / denom)
            guard abs(0.1858 - cy) > 0.001 else { return (avgLum, 5500.0) }
            let n = (cx - 0.3320) / (0.1858 - cy)
            let cct = 449.0 * pow(n, 3) + 3525.0 * pow(n, 2) + 6823.3 * n + 5520.33
            let clampedCCT = Float(max(2500.0, min(9500.0, cct.isFinite ? cct : 5500.0)))
            return (avgLum, clampedCCT)
        } else if (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                   format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                  CVPixelBufferGetPlaneCount(buffer) >= 1,
                  let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            guard width >= 16, height >= 16, stride >= width else {
                return (0.5, 5500.0)
            }
            let ptr = lumaBase.assumingMemoryBound(to: UInt8.self)
            var sumY: Float = 0
            let gridSize = 16
            let count = Float(gridSize * gridSize)
            for gy in 0..<gridSize {
                let y = min(height - 1, max(0, (gy * height + height / 2) / gridSize))
                let rowOffset = y * stride
                for gx in 0..<gridSize {
                    let x = min(width - 1, max(0, (gx * width + width / 2) / gridSize))
                    sumY += Float(ptr[rowOffset + x]) / 255.0
                }
            }
            return (max(0.02, min(0.98, sumY / count)), 5500.0)
        }

        return (0.5, 5500.0)
    }

    private func deduplicateCandidates(_ list: [LiveDetectedEntity]) -> [LiveDetectedEntity] {
        var merged: [LiveDetectedEntity] = []
        let sorted = list.sorted {
            if $0.category.priorityWeight != $1.category.priorityWeight {
                return $0.category.priorityWeight > $1.category.priorityWeight
            }
            return $0.confidence > $1.confidence
        }

        for item in sorted {
            let clampedRect = CGRect(
                x: max(0, min(1, item.rect.minX)),
                y: max(0, min(1, item.rect.minY)),
                width: max(0, min(1 - max(0, item.rect.minX), item.rect.width)),
                height: max(0, min(1 - max(0, item.rect.minY), item.rect.height))
            )
            guard clampedRect.width >= 0.04, clampedRect.height >= 0.04 else { continue }

            // Cho phép khuôn mặt lồng bên trong thân người
            let isFaceInsideBody = (item.category == .face && merged.contains { $0.category == .human && $0.rect.contains(clampedRect) })
                                || (item.category == .human && merged.contains { $0.category == .face && clampedRect.contains($0.rect) })

            // Khử triệt để hiện tượng hộp chồng chéo / nhận diện trùng vị trí (Non-Maximum Suppression)
            let isDuplicate = merged.contains { existing in
                if isFaceInsideBody { return false }
                let inter = existing.rect.intersection(clampedRect)
                guard !inter.isNull, !inter.isEmpty else { return false }
                let interArea = inter.width * inter.height
                let unionArea = existing.rect.width * existing.rect.height + clampedRect.width * clampedRect.height - interArea
                guard unionArea > 0 else { return false }
                let iou = interArea / unionArea
                let smallerArea = min(existing.rect.width * existing.rect.height, clampedRect.width * clampedRect.height)
                let containment = smallerArea > 0 ? (interArea / smallerArea) : 0
                return iou > 0.35 || containment > 0.55
            }

            if !isDuplicate {
                merged.append(LiveDetectedEntity(
                    id: item.id,
                    rect: clampedRect,
                    label: item.label,
                    confidence: item.confidence,
                    category: item.category
                ))
            }
        }
        return Array(merged.prefix(5))
    }


    private func deliverCaptures(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                                 frame: TrackingFrameContext?, requested: Bool, epoch: UInt64? = nil) {
        guard requested else { return }
        let image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        let cg = context.createCGImage(image, from: image.extent)
        // Gemini may take seconds. Never hand its callback an AVCapture pool buffer.
        let needsSource = ingressLock.withLock { captureSourceCallback != nil }
        let detachedBuffer = needsSource ? detachedTrackingBuffer(from: buffer) : nil
        DispatchQueue.main.async { [weak self] in
            guard let self, let cg, requested else { return }
            if let epoch, !self.isCurrent(epoch) { return }
            self.capturedGeminiFrame = cg
            let callbacks = self.ingressLock.withLock {
                let callbacks = (self.captureCallback, self.captureSourceCallback)
                self.captureCallback = nil; self.captureSourceCallback = nil
                return callbacks
            }
            callbacks.1?(cg, detachedBuffer, frame)
            callbacks.0?(cg)
        }
    }

    private func detachedTrackingBuffer(from source: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return nil }
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        guard width > 0, height > 0 else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, nil, &output) == kCVReturnSuccess,
              let output else { return nil }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let sourceBase = CVPixelBufferGetBaseAddress(source),
              let outputBase = CVPixelBufferGetBaseAddress(output) else { return nil }
        let sourceStride = CVPixelBufferGetBytesPerRow(source)
        let outputStride = CVPixelBufferGetBytesPerRow(output)
        let bytesPerRow = width * 4
        guard sourceStride >= bytesPerRow, outputStride >= bytesPerRow else { return nil }
        for row in 0..<height {
            memcpy(outputBase.advanced(by: row * outputStride),
                   sourceBase.advanced(by: row * sourceStride), bytesPerRow)
        }
        return output
    }

    public func captureImmediateFrame(completion: @escaping (CGImage?) -> Void) {
        visionQueue.async { [weak self] in
            guard let self else { DispatchQueue.main.async { completion(nil) }; return }
            if let buffer = self.latestBuffer {
                let image = CIImage(cvPixelBuffer: buffer).oriented(self.latestOrientation)
                let cg = self.context.createCGImage(image, from: image.extent)
                DispatchQueue.main.async { completion(cg) }
            } else {
                // No image available: report failure rather than retaining an
                // unbounded callback until an unknown future camera session.
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }
}

// MARK: - Live Detected Entity Smoother (Zero-Jitter Adaptive EMA & Multi-Object Tracking)

/// Bộ làm mịn và theo dõi đối tượng theo thời gian thực (Adaptive EMA & Multi-Object Tracker).
/// - Khử rung giật bounding box bằng bộ lọc hàm mũ thích ứng theo vận tốc di chuyển.
/// - Bảo toàn UUID danh tính thực thể giữa các frame giúp SwiftUI không bị hủy/tạo lại view gây giật lag.
/// - Duy trì quán tính (Coasting) chống hiện tượng chớp tắt khi nhận diện bị đứt quãng tức thời.
public final class LiveDetectedEntitySmoother: @unchecked Sendable {
    private let tracker = LiveEntityTracker()

    public init() {}

    public func update(with incoming: [LiveDetectedEntity], timestamp: TimeInterval = CACurrentMediaTime()) -> [LiveDetectedEntity] {
        tracker.update(with: incoming, timestamp: timestamp)
    }

    public func reset() {
        tracker.reset()
    }
}
