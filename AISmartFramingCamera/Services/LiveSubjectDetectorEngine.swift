//
//  LiveSubjectDetectorEngine.swift
//  AISmartFramingCamera
//
//  Ultra-lightweight Multi-Subject Live Detection Engine (Faces · Pets/Animals · Objects).
//  Fixes the 4 root causes that previously hid or flickered detection boxes:
//    1. Separate high-frequency Vision pass (10Hz ANE Face + Animal) + 5Hz read-only YOLO pass
//       (reuses existing YOLODetectionEngine without modifying it or loading any extra model!).
//    2. Stable 0.85s TTL + IoU multi-object tracker (eliminates 0.35s timeout flicker!).
//    3. Keeps up to 4 distinct subjects simultaneously (Faces + Pets + Objects) instead of capping to 1.
//    4. Preserves Face boxes even when a Person body box overlaps (Sony/Canon-style Face AF).
//  Zero idle CPU/RAM when `showDetectionBoxes == false`.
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

// MARK: - Live Subject Box Model (Pure Data — Testable on macOS CLI + iOS)

public enum LiveSubjectBoxKind: String, Sendable, Equatable {
    case face
    case animal
    case human
    case object

    public var priorityWeight: Double {
        switch self {
        case .face: return 1.35
        case .animal: return 1.25
        case .human: return 1.05
        case .object: return 1.00
        }
    }
}

public struct LiveSubjectBox: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// Upright top-left normalized `[0, 1] x [0, 1]` rect in camera buffer space.
    public var rect: CGRect
    public var kind: LiveSubjectBoxKind
    public var label: String
    public var confidence: Float
    public var lastSeen: TimeInterval
    public var isPrimary: Bool

    public init(
        id: UUID = UUID(),
        rect: CGRect,
        kind: LiveSubjectBoxKind,
        label: String,
        confidence: Float,
        lastSeen: TimeInterval,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.rect = rect
        self.kind = kind
        self.label = label
        self.confidence = confidence
        self.lastSeen = lastSeen
        self.isPrimary = isPrimary
    }
}

// MARK: - Pure Multi-Entity Tracker & NMS (Zero Flicker, Preserves Faces + Pets + Objects)

public final class LiveMultiSubjectTracker: @unchecked Sendable {
    private let maxVisibleBoxes: Int
    private let ttlSeconds: TimeInterval
    private var tracks: [LiveSubjectBox] = []

    public init(maxVisibleBoxes: Int = 4, ttlSeconds: TimeInterval = 0.85) {
        self.maxVisibleBoxes = maxVisibleBoxes
        self.ttlSeconds = ttlSeconds
    }

    public func reset() {
        tracks.removeAll()
    }

    /// Merges fresh detections from either fast (Face/Animal) or full (Face/Animal + YOLO Object) pass.
    /// `includedKinds` restricts TTL pruning/matching strictly to the categories updated by this pass,
    /// so a fast Face-only pass NEVER wipes out YOLO object boxes detected 150ms earlier!
    public func update(
        detections: [LiveSubjectBox],
        includedKinds: Set<LiveSubjectBoxKind>,
        timestamp: TimeInterval
    ) -> [LiveSubjectBox] {
        // 1. Prune expired tracks across all kinds (> TTL)
        tracks.removeAll { (timestamp - $0.lastSeen) > ttlSeconds }

        // 2. Deduplicate incoming detections (NMS within same/similar kind, NEVER suppress Face by Human!)
        let deduped = Self.deduplicate(detections)

        // 3. Match incoming detections to existing tracks via IoU + center proximity
        var matchedTrackIndices = Set<Int>()
        for det in deduped {
            var bestIdx: Int? = nil
            var bestScore: Double = 0.24
            for i in 0..<tracks.count {
                guard !matchedTrackIndices.contains(i), tracks[i].kind == det.kind else { continue }
                let iou = Self.iou(tracks[i].rect, det.rect)
                let dist = Double(hypot(tracks[i].rect.midX - det.rect.midX, tracks[i].rect.midY - det.rect.midY))
                let score = iou * 0.72 + max(0.0, 1.0 - dist * 3.8) * 0.28
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            if let idx = bestIdx {
                matchedTrackIndices.insert(idx)
                tracks[idx].rect = MainSubjectTrackerMath.smoothRect(
                    current: tracks[idx].rect,
                    target: det.rect,
                    alpha: 0.44,
                    deadband: 0.0025
                )
                tracks[idx].confidence = tracks[idx].confidence * 0.35 + det.confidence * 0.65
                tracks[idx].label = det.label
                tracks[idx].lastSeen = timestamp
            } else {
                var fresh = det
                fresh.lastSeen = timestamp
                tracks.append(fresh)
                matchedTrackIndices.insert(tracks.count - 1)
            }
        }

        // Remove stale tracks of `includedKinds` that missed multiple updates (> 0.55s)
        tracks.removeAll { track in
            includedKinds.contains(track.kind) && (timestamp - track.lastSeen) > 0.58
        }

        // 4. Rank tracks by prominence (kind priority x confidence x centrality x reasonable size)
        let ranked = tracks.sorted { Self.prominence($0) > Self.prominence($1) }
        var selected = Array(ranked.prefix(maxVisibleBoxes))
        for i in 0..<selected.count {
            selected[i].isPrimary = (i == 0)
        }
        return selected
    }

    public static func deduplicate(_ list: [LiveSubjectBox]) -> [LiveSubjectBox] {
        let sorted = list.sorted { ($0.confidence * Float($0.kind.priorityWeight)) > ($1.confidence * Float($1.kind.priorityWeight)) }
        var kept: [LiveSubjectBox] = []
        for cand in sorted {
            let area = cand.rect.width * cand.rect.height
            guard area >= 0.0025, area <= 0.86 else { continue }
            let duplicates = kept.contains { existing in
                // NEVER suppress a Face box because of an overlapping Human body box!
                if (cand.kind == .face && existing.kind == .human) || (cand.kind == .human && existing.kind == .face) {
                    return false
                }
                let overlap = iou(existing.rect, cand.rect)
                if existing.kind == cand.kind {
                    return overlap > 0.45
                }
                // Cross-category duplicate (e.g. Vision Animal + YOLO Dog): keep higher-priority one
                return overlap > 0.56
            }
            if !duplicates {
                kept.append(cand)
            }
        }
        return kept
    }

    public static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let ia = Double(inter.width * inter.height)
        let ua = Double(a.width * a.height + b.width * b.height) - ia
        return ua > 1e-6 ? ia / ua : 0
    }

    private static func prominence(_ box: LiveSubjectBox) -> Double {
        let area = Double(box.rect.width * box.rect.height)
        let sizeFactor = min(1.0, max(0.25, sqrt(area) * 2.2))
        let centerDist = Double(hypot(box.rect.midX - 0.5, box.rect.midY - 0.5))
        let centerFactor = max(0.35, 1.0 - centerDist * 0.85)
        return Double(box.confidence) * box.kind.priorityWeight * sizeFactor * centerFactor
    }
}

// MARK: - Isolated High-Frequency Overlay State (Zero CameraMainView Redraws)

#if canImport(Combine)
@MainActor
public final class LiveSubjectBoxesOverlayState: ObservableObject {
    @Published public private(set) var boxes: [LiveSubjectBox] = []

    public init() {}

    public func update(_ next: [LiveSubjectBox]) {
        if boxes != next {
            boxes = next
        }
    }

    public func clear() {
        if !boxes.isEmpty {
            boxes = []
        }
    }
}
#endif

// MARK: - Lightweight ANE + Read-Only YOLO Multi-Subject Live Engine

private struct LiveDetectPixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

public final class LiveSubjectDetectorEngine: @unchecked Sendable {
    public static let shared = LiveSubjectDetectorEngine()

    private let stateLock = NSLock()
    private let workQueue = DispatchQueue(label: "com.alignai.livesubjects.ane", qos: .userInitiated)
    private let tracker = LiveMultiSubjectTracker(maxVisibleBoxes: 4, ttlSeconds: 0.85)

    private var inFlight: Bool = false
    private var lastFastTime: CFTimeInterval = 0
    private var lastObjectTime: CFTimeInterval = 0
    private var generation: UInt64 = 0

    private var _onBoxesUpdated: (@Sendable ([LiveSubjectBox]) -> Void)?

    public var onBoxesUpdated: (@Sendable ([LiveSubjectBox]) -> Void)? {
        get { stateLock.withLock { _onBoxesUpdated } }
        set { stateLock.withLock { _onBoxesUpdated = newValue } }
    }

    public init() {}

    public func reset() {
        let cb: (@Sendable ([LiveSubjectBox]) -> Void)? = stateLock.withLock {
            generation &+= 1
            inFlight = false
            lastFastTime = 0
            lastObjectTime = 0
            tracker.reset()
            return _onBoxesUpdated
        }
        cb?([])
    }

    /// Invoked from `CameraFrameProcessor.process(_:)` ONLY when `showDetectionBoxes == true` and liveview is idle.
    public func submitIfDue(pixelBuffer: CVPixelBuffer) {
        let now = Self.monotonicTime()
        let thermal = ProcessInfo.processInfo.thermalState
        let (fastInterval, yoloInterval): (CFTimeInterval, CFTimeInterval) = {
            switch thermal {
            case .nominal: return (1.0 / 10.0, 1.0 / 5.0)   // 10Hz Face/Animal + 5Hz YOLO Objects
            case .fair:    return (1.0 / 6.0,  1.0 / 3.0)
            case .serious: return (1.0 / 3.5,  1.0 / 1.8)
            case .critical: return (1.0, 2.0)
            @unknown default: return (1.0 / 8.0, 1.0 / 4.0)
            }
        }()

        let spec: (gen: UInt64, runYOLO: Bool)? = stateLock.withLock {
            guard !inFlight else { return nil }
            let dueFast = (now - lastFastTime) >= fastInterval
            let dueYOLO = (now - lastObjectTime) >= yoloInterval
            guard dueFast || dueYOLO else { return nil }
            inFlight = true
            lastFastTime = now
            if dueYOLO { lastObjectTime = now }
            return (generation, dueYOLO)
        }
        guard let spec else { return }

        let pbBox = LiveDetectPixelBufferBox(buffer: pixelBuffer)
        workQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.withLock {
                    if self.generation == spec.gen { self.inFlight = false }
                }
            }

            let rawDetections = Self.detectEntities(
                pixelBuffer: pbBox.buffer,
                includeYOLO: spec.runYOLO,
                timestamp: now
            )

            let includedKinds: Set<LiveSubjectBoxKind> = spec.runYOLO
                ? [.face, .animal, .human, .object]
                : [.face, .animal]

            let (valid, updatedBoxes, cb): (Bool, [LiveSubjectBox], (@Sendable ([LiveSubjectBox]) -> Void)?) = self.stateLock.withLock {
                guard self.generation == spec.gen else { return (false, [], nil) }
                let boxes = self.tracker.update(
                    detections: rawDetections,
                    includedKinds: includedKinds,
                    timestamp: now
                )
                return (true, boxes, self._onBoxesUpdated)
            }
            if valid {
                cb?(updatedBoxes)
            }
        }
    }

    private static func detectEntities(
        pixelBuffer: CVPixelBuffer,
        includeYOLO: Bool,
        timestamp: TimeInterval
    ) -> [LiveSubjectBox] {
        var results: [LiveSubjectBox] = []

        // 1. Native Apple Vision ANE: Faces + Pets (Dogs/Cats) (~2-3ms)
        autoreleasepool {
            let faceReq = VNDetectFaceRectanglesRequest()
            let animalReq = VNRecognizeAnimalsRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            try? handler.perform([faceReq, animalReq])

            if let faces = faceReq.results {
                for f in faces where f.confidence >= 0.42 {
                    let rect = MainSubjectTrackerMath.fromVisionRect(f.boundingBox)
                    results.append(LiveSubjectBox(
                        rect: rect,
                        kind: .face,
                        label: "Khuôn mặt",
                        confidence: f.confidence,
                        lastSeen: timestamp
                    ))
                }
            }
            if let animals = animalReq.results {
                for a in animals where a.confidence >= 0.45 {
                    let rect = MainSubjectTrackerMath.fromVisionRect(a.boundingBox)
                    let raw = a.labels.first?.identifier ?? "animal"
                    results.append(LiveSubjectBox(
                        rect: rect,
                        kind: .animal,
                        label: localizedLiveLabel(raw),
                        confidence: a.confidence,
                        lastSeen: timestamp
                    ))
                }
            }
        }

        // 2. Read-Only Bundled YOLO (YOLOv26 ANE / YOLO12n FP16) for People, Pets & 80 Object Classes
        #if canImport(UIKit)
        if includeYOLO && YOLODetectionEngine.shared.hasYOLOModel {
            autoreleasepool {
                let cancel = CompositionAnalysisCancellation(softTimeoutSeconds: 0.16)
                let yoloHits = YOLODetectionEngine.shared.detectObjects(
                    pixelBuffer: pixelBuffer,
                    orientation: .up,
                    cancellation: cancel
                )
                for hit in yoloHits where hit.confidence >= 0.36 {
                    let rect = MainSubjectTrackerMath.clampNormalizedRect(hit.boundingBox)
                    let kind = mapYOLOCategory(hit.label)
                    results.append(LiveSubjectBox(
                        rect: rect,
                        kind: kind,
                        label: localizedLiveLabel(hit.label),
                        confidence: hit.confidence,
                        lastSeen: timestamp
                    ))
                }
            }
        }
        #endif

        return results
    }

    public static func mapYOLOCategory(_ rawLabel: String) -> LiveSubjectBoxKind {
        let l = rawLabel.lowercased()
        if l.contains("person") || l.contains("human") { return .human }
        if l.contains("dog") || l.contains("cat") || l.contains("bird") ||
           l.contains("horse") || l.contains("sheep") || l.contains("cow") ||
           l.contains("bear") || l.contains("elephant") || l.contains("zebra") ||
           l.contains("giraffe") || l.contains("animal") {
            return .animal
        }
        return .object
    }

    public static func localizedLiveLabel(_ raw: String) -> String {
        let l = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if l.contains("face") { return "Khuôn mặt" }
        if l.contains("person") || l.contains("human") { return "Người" }
        if l.contains("cat") { return "Mèo" }
        if l.contains("dog") { return "Chó" }
        if l.contains("bird") { return "Chim" }
        if l.contains("horse") { return "Ngựa" }
        if l.contains("handbag") || l.contains("backpack") || l.contains("suitcase") || l.contains("bag") { return "Túi" }
        if l.contains("cup") || l.contains("wine glass") || l.contains("mug") { return "Ly nước" }
        if l.contains("bottle") { return "Chai" }
        if l.contains("bowl") || l.contains("pizza") || l.contains("cake") || l.contains("donut") ||
           l.contains("sandwich") || l.contains("burger") || l.contains("apple") || l.contains("banana") ||
           l.contains("orange") || l.contains("food") { return "Món ăn" }
        if l.contains("potted plant") || l.contains("flower") || l.contains("vase") { return "Hoa lá" }
        if l.contains("car") || l.contains("truck") || l.contains("bus") { return "Ô tô" }
        if l.contains("motorcycle") { return "Xe máy" }
        if l.contains("bicycle") { return "Xe đạp" }
        if l.contains("cell phone") || l.contains("phone") { return "Điện thoại" }
        if l.contains("laptop") || l.contains("tv") || l.contains("monitor") || l.contains("keyboard") { return "Thiết bị" }
        if l.contains("book") { return "Sách" }
        if l.contains("chair") || l.contains("couch") || l.contains("sofa") || l.contains("table") || l.contains("bed") { return "Nội thất" }
        if l.contains("clock") || l.contains("watch") { return "Đồng hồ" }
        if l.contains("teddy bear") { return "Gấu bông" }
        if l.contains("umbrella") { return "Ô dù" }
        return "Đồ vật"
    }

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
