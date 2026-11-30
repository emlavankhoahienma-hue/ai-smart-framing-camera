import SwiftUI
import UIKit
import QuartzCore
import Contacts
import ContactsUI
import EventKit
import EventKitUI

// MARK: - 120 FPS Native CoreAnimation Text Selection Canvas (Zero SwiftUI Per-Word Diffs)

public struct NativeCoreAnimationTextOverlayView: UIViewRepresentable {
    public let document: StillPhotoTextDocument
    public let selectionRange: StillPhotoTextSelectionRange?
    public let zoomScale: CGFloat
    public let onSelectionChanged: (StillPhotoTextSelectionRange?) -> Void
    public let onSelectionDragStateChanged: (Bool) -> Void
    public let onTwoFingerPanChanged: (CGSize) -> Void
    public let onTwoFingerPanEnded: () -> Void
    public let onTapEmptySpace: () -> Void

    public init(
        document: StillPhotoTextDocument,
        selectionRange: StillPhotoTextSelectionRange?,
        zoomScale: CGFloat,
        onSelectionChanged: @escaping (StillPhotoTextSelectionRange?) -> Void,
        onSelectionDragStateChanged: @escaping (Bool) -> Void = { _ in },
        onTwoFingerPanChanged: @escaping (CGSize) -> Void = { _ in },
        onTwoFingerPanEnded: @escaping () -> Void = {},
        onTapEmptySpace: @escaping () -> Void
    ) {
        self.document = document
        self.selectionRange = selectionRange
        self.zoomScale = zoomScale
        self.onSelectionChanged = onSelectionChanged
        self.onSelectionDragStateChanged = onSelectionDragStateChanged
        self.onTwoFingerPanChanged = onTwoFingerPanChanged
        self.onTwoFingerPanEnded = onTwoFingerPanEnded
        self.onTapEmptySpace = onTapEmptySpace
    }

    public func makeUIView(context: Context) -> NativeTextOverlayCanvasView {
        let view = NativeTextOverlayCanvasView()
        view.onSelectionChanged = onSelectionChanged
        view.onSelectionDragStateChanged = onSelectionDragStateChanged
        view.onTwoFingerPanChanged = onTwoFingerPanChanged
        view.onTwoFingerPanEnded = onTwoFingerPanEnded
        view.onTapEmptySpace = onTapEmptySpace
        view.applyState(document: document, selectionRange: selectionRange, zoomScale: zoomScale, animateEntrance: true)
        return view
    }

    public func updateUIView(_ uiView: NativeTextOverlayCanvasView, context: Context) {
        uiView.onSelectionChanged = onSelectionChanged
        uiView.onSelectionDragStateChanged = onSelectionDragStateChanged
        uiView.onTwoFingerPanChanged = onTwoFingerPanChanged
        uiView.onTwoFingerPanEnded = onTwoFingerPanEnded
        uiView.onTapEmptySpace = onTapEmptySpace
        uiView.applyState(document: document, selectionRange: selectionRange, zoomScale: zoomScale, animateEntrance: false)
    }
}

@MainActor
public final class NativeTextOverlayCanvasView: UIView, UIGestureRecognizerDelegate {
    var onSelectionChanged: ((StillPhotoTextSelectionRange?) -> Void)?
    var onSelectionDragStateChanged: ((Bool) -> Void)?
    var onTwoFingerPanChanged: ((CGSize) -> Void)?
    var onTwoFingerPanEnded: (() -> Void)?
    var onTapEmptySpace: (() -> Void)?

    private var document: StillPhotoTextDocument?
    private var selectionRange: StillPhotoTextSelectionRange?
    private var currentZoomScale: CGFloat = 1.0

    // Single-path batched GPU layers (0 SwiftUI body invalidations during 120Hz drag)
    private let detectedLinesLayer = CAShapeLayer()
    private let selectionFillLayer = CAShapeLayer()
    private let selectionShimmerContainer = CALayer()
    private let selectionShimmerMask = CAShapeLayer()
    private let selectionShimmerGradient = CAGradientLayer()
    private let wordStepPulseLayer = CAShapeLayer()
    private let activeHandleGlowLayer = CAShapeLayer()
    private let startHandleLayer = CAShapeLayer()
    private let endHandleLayer = CAShapeLayer()
    private let handleSpecularLayer = CAShapeLayer()

    // Floating Smoked-Glass Optical Loupe Pill (GPU CALayer + CATextLayer — 120Hz smooth follow!)
    private let loupeContainerLayer = CALayer()
    private let loupeTextLayer = CATextLayer()
    private var isLoupeVisible: Bool = false

    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let impactFeedback = UIImpactFeedbackGenerator(style: .light)

    private lazy var singleFingerPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.minimumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        return pan
    }()

    private lazy var twoFingerPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = false
        pan.delegate = self
        return pan
    }()

    private enum DragMode {
        case none
        case sweepingFromAnchor(Int)
        case draggingStartHandle(fixedEnd: Int)
        case draggingEndHandle(fixedStart: Int)
    }

    private enum ActiveHandle {
        case none
        case start
        case end
    }

    private var dragMode: DragMode = .none
    private var activeHandle: ActiveHandle = .none
    private var lastEmittedRange: StillPhotoTextSelectionRange?
    private var lastPulsedWordIndex: Int = -1
    private var cachedStartHandleCenter: CGPoint = .zero
    private var cachedEndHandleCenter: CGPoint = .zero
    private var cachedStartBarMid: CGPoint = .zero
    private var cachedEndBarMid: CGPoint = .zero

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true

        detectedLinesLayer.fillColor = UIColor.white.withAlphaComponent(0.11).cgColor
        detectedLinesLayer.strokeColor = UIColor.white.withAlphaComponent(0.30).cgColor
        detectedLinesLayer.lineWidth = 0.85
        detectedLinesLayer.lineJoin = .round
        layer.addSublayer(detectedLinesLayer)

        // Apple-native Live Text selection blue (#007AFF) & soft specular sky tint
        let systemSelectionBlue = UIColor(red: 0.0, green: 122.0 / 255.0, blue: 1.0, alpha: 1.0)
        let softSkyTint = UIColor(red: 90.0 / 255.0, green: 175.0 / 255.0, blue: 1.0, alpha: 1.0)

        // Borderless translucent highlight ribbon (keeps underlying photo text razor-sharp like iOS Live Text)
        selectionFillLayer.fillColor = systemSelectionBlue.withAlphaComponent(0.24).cgColor
        selectionFillLayer.strokeColor = nil
        selectionFillLayer.lineWidth = 0
        selectionFillLayer.lineJoin = .round
        layer.addSublayer(selectionFillLayer)

        // Subtle liquid-blue diagonal glint sweep masked to exact selected text quads
        selectionShimmerMask.fillColor = UIColor.white.cgColor
        selectionShimmerContainer.mask = selectionShimmerMask
        selectionShimmerGradient.colors = [
            UIColor.clear.cgColor,
            softSkyTint.withAlphaComponent(0.28).cgColor,
            UIColor.white.withAlphaComponent(0.42).cgColor,
            softSkyTint.withAlphaComponent(0.28).cgColor,
            UIColor.clear.cgColor,
        ]
        selectionShimmerGradient.locations = [0.0, 0.34, 0.50, 0.66, 1.0]
        selectionShimmerGradient.startPoint = CGPoint(x: 0.0, y: 0.25)
        selectionShimmerGradient.endPoint = CGPoint(x: 1.0, y: 0.75)
        selectionShimmerGradient.opacity = 0.0
        selectionShimmerContainer.addSublayer(selectionShimmerGradient)
        layer.addSublayer(selectionShimmerContainer)

        // Subtle per-word magnetic snap pulse
        wordStepPulseLayer.fillColor = softSkyTint.withAlphaComponent(0.32).cgColor
        wordStepPulseLayer.strokeColor = nil
        wordStepPulseLayer.lineWidth = 0
        wordStepPulseLayer.opacity = 0.0
        layer.addSublayer(wordStepPulseLayer)

        // Soft borderless touch bloom around whichever handle is currently grabbed
        activeHandleGlowLayer.fillColor = systemSelectionBlue.withAlphaComponent(0.22).cgColor
        activeHandleGlowLayer.strokeColor = nil
        activeHandleGlowLayer.lineWidth = 0
        activeHandleGlowLayer.shadowColor = systemSelectionBlue.cgColor
        activeHandleGlowLayer.shadowOpacity = 0.45
        activeHandleGlowLayer.shadowRadius = 7.0
        activeHandleGlowLayer.shadowOffset = .zero
        activeHandleGlowLayer.isHidden = true
        layer.addSublayer(activeHandleGlowLayer)

        // Seamless Apple-native Live Text lollipop handles (solid rounded stem + smooth droplet, ZERO white seam stroke!)
        for handle in [startHandleLayer, endHandleLayer] {
            handle.fillColor = systemSelectionBlue.cgColor
            handle.strokeColor = nil
            handle.lineWidth = 0
            handle.shadowColor = UIColor.black.cgColor
            handle.shadowOpacity = 0.34
            handle.shadowRadius = 3.8
            handle.shadowOffset = CGSize(width: 0, height: 1.4)
            handle.isHidden = true
            layer.addSublayer(handle)
        }

        // Delicate specular glass rim inside droplet heads only (never cuts across stem joint)
        handleSpecularLayer.fillColor = nil
        handleSpecularLayer.strokeColor = UIColor.white.withAlphaComponent(0.34).cgColor
        handleSpecularLayer.lineWidth = 0.75
        handleSpecularLayer.isHidden = true
        layer.addSublayer(handleSpecularLayer)

        // Smoked-Glass Floating Word Loupe Pill (clean neutral hairline, GPU-accelerated)
        loupeContainerLayer.backgroundColor = UIColor(white: 0.08, alpha: 0.92).cgColor
        loupeContainerLayer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        loupeContainerLayer.borderWidth = 0.75
        loupeContainerLayer.shadowColor = UIColor.black.cgColor
        loupeContainerLayer.shadowOpacity = 0.48
        loupeContainerLayer.shadowRadius = 8.0
        loupeContainerLayer.shadowOffset = CGSize(width: 0, height: 3)
        loupeContainerLayer.opacity = 0.0
        loupeContainerLayer.isHidden = true

        loupeTextLayer.alignmentMode = .center
        loupeTextLayer.truncationMode = .end
        loupeTextLayer.foregroundColor = UIColor.white.cgColor
        loupeTextLayer.contentsScale = currentDisplayScale
        loupeContainerLayer.addSublayer(loupeTextLayer)
        layer.addSublayer(loupeContainerLayer)

        addGestureRecognizer(singleFingerPanGesture)
        addGestureRecognizer(twoFingerPanGesture)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        detectedLinesLayer.frame = bounds
        selectionFillLayer.frame = bounds
        selectionShimmerContainer.frame = bounds
        selectionShimmerMask.frame = bounds
        selectionShimmerGradient.frame = CGRect(
            x: -bounds.width * 0.4,
            y: 0,
            width: bounds.width * 1.8,
            height: bounds.height
        )
        wordStepPulseLayer.frame = bounds
        activeHandleGlowLayer.frame = bounds
        startHandleLayer.frame = bounds
        endHandleLayer.frame = bounds
        handleSpecularLayer.frame = bounds
        CATransaction.commit()
        rebuildAllPaths()
    }

    func applyState(
        document: StillPhotoTextDocument,
        selectionRange: StillPhotoTextSelectionRange?,
        zoomScale: CGFloat,
        animateEntrance: Bool
    ) {
        let docChanged = (self.document?.fullText != document.fullText || self.document?.lines.count != document.lines.count)
        let selChanged = (self.selectionRange != selectionRange)
        let zoomChanged = abs(self.currentZoomScale - zoomScale) > 0.02

        self.document = document
        self.currentZoomScale = max(1.0, zoomScale)

        // Never fight an active finger drag with stale SwiftUI state bounce-back
        if case .none = dragMode {
            self.selectionRange = selectionRange
            self.lastEmittedRange = selectionRange
        }

        if docChanged || zoomChanged {
            rebuildDetectedLinesPath()
        }
        if docChanged || selChanged || zoomChanged {
            rebuildSelectionPath()
        }

        if animateEntrance {
            detectedLinesLayer.removeAnimation(forKey: "ocrLinesEntrance")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.24
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            detectedLinesLayer.add(fade, forKey: "ocrLinesEntrance")
        }
    }

    // MARK: - Instant Touch-Down Ownership (0ms Separation Between Text Cursor Drag & Photo Pan!)

    /// Screen-consistent local-coordinate handle hit radius (~46 screen pt regardless of 1x..8x zoom).
    private var localHandleHitRadius: CGFloat {
        max(14.0, 46.0 / max(1.0, currentZoomScale))
    }

    private func hitTestHandleOrText(at localPoint: CGPoint) -> Bool {
        guard let doc = document, !doc.allWords.isEmpty else { return false }

        // 1. Generous hit test around both teardrop handles AND vertical caret bars
        if selectionRange != nil {
            let r = localHandleHitRadius
            let dStartKnob = hypot(localPoint.x - cachedStartHandleCenter.x, localPoint.y - cachedStartHandleCenter.y)
            let dStartBar = hypot(localPoint.x - cachedStartBarMid.x, localPoint.y - cachedStartBarMid.y)
            let dEndKnob = hypot(localPoint.x - cachedEndHandleCenter.x, localPoint.y - cachedEndHandleCenter.y)
            let dEndBar = hypot(localPoint.x - cachedEndBarMid.x, localPoint.y - cachedEndBarMid.y)
            if min(min(dStartKnob, dStartBar), min(dEndKnob, dEndBar)) <= r {
                return true
            }
        }

        // 2. Direct touch on any detected word (tighter when zoomed in so empty margin pans effortlessly!)
        let norm = toNormalizedPoint(localPoint)
        let wordTol: CGFloat = (currentZoomScale > 1.05) ? 0.036 : 0.075
        if doc.wordIndex(nearestTo: norm, maxDistance: wordTol) != nil {
            return true
        }

        // 3. At 1x zoom (unzoomed), lock single-finger drags to text selection so the modal never slides away
        return currentZoomScale <= 1.02
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        let totalTouches = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if totalTouches >= 2 {
            // 2-finger pinch/pan immediately yields text-drag lock to photo zoom/pan
            onSelectionDragStateChanged?(false)
            return
        }
        guard let touch = touches.first else { return }
        let loc = touch.location(in: self)
        let ownsTouch = hitTestHandleOrText(at: loc)
        onSelectionDragStateChanged?(ownsTouch)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if case .none = dragMode {
            let remaining = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 0
            if remaining == 0 {
                onSelectionDragStateChanged?(false)
            }
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        if case .none = dragMode {
            onSelectionDragStateChanged?(false)
        }
    }

    // MARK: - Path Construction (Zero Allocations Beyond Batched CGPaths)

    private func rebuildAllPaths() {
        rebuildDetectedLinesPath()
        rebuildSelectionPath()
    }

    private func rebuildDetectedLinesPath() {
        guard let doc = document, bounds.width > 1, bounds.height > 1 else {
            detectedLinesLayer.path = nil
            return
        }
        let invScale = 1.0 / max(1.0, currentZoomScale)
        let path = CGMutablePath()
        for line in doc.lines {
            appendQuad(line.quad, to: path, inflatePx: 1.6 * invScale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        detectedLinesLayer.lineWidth = 0.9 * invScale
        detectedLinesLayer.path = path
        CATransaction.commit()
    }

    private func rebuildSelectionPath() {
        guard let doc = document,
              let range = selectionRange,
              !doc.allWords.isEmpty,
              bounds.width > 1,
              bounds.height > 1 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionFillLayer.path = nil
            selectionShimmerMask.path = nil
            startHandleLayer.isHidden = true
            endHandleLayer.isHidden = true
            handleSpecularLayer.isHidden = true
            activeHandleGlowLayer.isHidden = true
            CATransaction.commit()
            return
        }

        let lo = max(0, min(range.startWordIndex, doc.allWords.count - 1))
        let hi = max(lo, min(range.endWordIndex, doc.allWords.count - 1))
        let invScale = 1.0 / max(1.0, currentZoomScale)

        // Group selected words by line so each continuous line segment gets one clean seamless highlight ribbon
        let selPath = CGMutablePath()
        var lineBuckets: [Int: [StillPhotoTextWord]] = [:]
        for idx in lo...hi {
            let word = doc.allWords[idx]
            lineBuckets[word.lineIndex, default: []].append(word)
        }

        for (_, wordsInLine) in lineBuckets {
            guard let first = wordsInLine.first, let last = wordsInLine.last else { continue }
            let mergedQuad = StillPhotoTextQuad(
                topLeft: first.quad.topLeft,
                topRight: last.quad.topRight,
                bottomRight: last.quad.bottomRight,
                bottomLeft: first.quad.bottomLeft
            )
            appendQuad(mergedQuad, to: selPath, inflatePx: 2.0 * invScale)
        }

        let firstWord = doc.allWords[lo]
        let lastWord = doc.allWords[hi]

        let startTop = toViewPoint(firstWord.quad.topLeft)
        let startBot = toViewPoint(firstWord.quad.bottomLeft)
        let endTop = toViewPoint(lastWord.quad.topRight)
        let endBot = toViewPoint(lastWord.quad.bottomRight)

        // Refined Apple-native Live Text lollipop proportions (sleek 2.0pt stem + 5.4pt->6.8pt droplet)
        let baseKnobR = 5.4 * invScale
        let baseBarW = 2.0 * invScale
        let startKnobR = (activeHandle == .start) ? baseKnobR * 1.26 : baseKnobR
        let endKnobR = (activeHandle == .end) ? baseKnobR * 1.26 : baseKnobR

        let startBuilt = makeHandlePath(top: startTop, bottom: startBot, knobAtTop: true, radius: startKnobR, barWidth: baseBarW)
        let endBuilt = makeHandlePath(top: endTop, bottom: endBot, knobAtTop: false, radius: endKnobR, barWidth: baseBarW)

        cachedStartHandleCenter = startBuilt.knobCenter
        cachedEndHandleCenter = endBuilt.knobCenter
        cachedStartBarMid = CGPoint(x: (startTop.x + startBot.x) * 0.5, y: (startTop.y + startBot.y) * 0.5)
        cachedEndBarMid = CGPoint(x: (endTop.x + endBot.x) * 0.5, y: (endTop.y + endBot.y) * 0.5)

        // Delicate specular inner rim inside droplet heads only (never intersects stem)
        let specPath = CGMutablePath()
        let startSpecR = max(0.5, startKnobR - 0.85 * invScale)
        let endSpecR = max(0.5, endKnobR - 0.85 * invScale)
        specPath.addEllipse(in: CGRect(
            x: startBuilt.knobCenter.x - startSpecR,
            y: startBuilt.knobCenter.y - startSpecR,
            width: startSpecR * 2.0,
            height: startSpecR * 2.0
        ))
        specPath.addEllipse(in: CGRect(
            x: endBuilt.knobCenter.x - endSpecR,
            y: endBuilt.knobCenter.y - endSpecR,
            width: endSpecR * 2.0,
            height: endSpecR * 2.0
        ))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionFillLayer.path = selPath
        selectionShimmerMask.path = selPath

        startHandleLayer.isHidden = false
        startHandleLayer.path = startBuilt.path

        endHandleLayer.isHidden = false
        endHandleLayer.path = endBuilt.path

        handleSpecularLayer.isHidden = false
        handleSpecularLayer.lineWidth = 0.75 * invScale
        handleSpecularLayer.path = specPath

        // Soft borderless touch bloom around whichever handle is currently grabbed
        switch activeHandle {
        case .start:
            let haloR = startKnobR * 2.05
            activeHandleGlowLayer.isHidden = false
            activeHandleGlowLayer.path = CGPath(
                ellipseIn: CGRect(
                    x: cachedStartHandleCenter.x - haloR,
                    y: cachedStartHandleCenter.y - haloR,
                    width: haloR * 2.0,
                    height: haloR * 2.0
                ),
                transform: nil
            )
        case .end:
            let haloR = endKnobR * 2.05
            activeHandleGlowLayer.isHidden = false
            activeHandleGlowLayer.path = CGPath(
                ellipseIn: CGRect(
                    x: cachedEndHandleCenter.x - haloR,
                    y: cachedEndHandleCenter.y - haloR,
                    width: haloR * 2.0,
                    height: haloR * 2.0
                ),
                transform: nil
            )
        case .none:
            activeHandleGlowLayer.isHidden = true
            activeHandleGlowLayer.path = nil
        }
        CATransaction.commit()
    }

    private func makeHandlePath(
        top: CGPoint,
        bottom: CGPoint,
        knobAtTop: Bool,
        radius: CGFloat,
        barWidth: CGFloat
    ) -> (path: CGPath, knobCenter: CGPoint) {
        let p = CGMutablePath()
        let dx = bottom.x - top.x
        let dy = bottom.y - top.y
        let len = max(8.0, hypot(dx, dy))
        let ux = dx / len
        let uy = dy / len
        let halfW = barWidth * 0.5
        let px = -uy * halfW
        let py = ux * halfW

        // Extend caret stem slightly (~1.8pt) past selection edge for crisp anchoring
        let stemPad = barWidth * 0.85
        let sTop = CGPoint(x: top.x - ux * stemPad, y: top.y - uy * stemPad)
        let sBot = CGPoint(x: bottom.x + ux * stemPad, y: bottom.y + uy * stemPad)

        // Rounded-cap pill caret stem (smooth semicircular tips instead of boxy corners)
        let stemAngle = atan2(uy, ux)
        p.move(to: CGPoint(x: sTop.x - px, y: sTop.y - py))
        p.addArc(
            center: sTop,
            radius: halfW,
            startAngle: stemAngle - .pi * 0.5,
            endAngle: stemAngle + .pi * 0.5,
            clockwise: true
        )
        p.addLine(to: CGPoint(x: sBot.x + px, y: sBot.y + py))
        p.addArc(
            center: sBot,
            radius: halfW,
            startAngle: stemAngle + .pi * 0.5,
            endAngle: stemAngle - .pi * 0.5,
            clockwise: true
        )
        p.closeSubpath()

        // Seamlessly merge smooth droplet knob slightly overlapping the rounded stem end
        let overlap = max(0.6, radius * 0.16)
        let knobCenter: CGPoint
        if knobAtTop {
            knobCenter = CGPoint(x: sTop.x - ux * (radius - overlap), y: sTop.y - uy * (radius - overlap))
        } else {
            knobCenter = CGPoint(x: sBot.x + ux * (radius - overlap), y: sBot.y + uy * (radius - overlap))
        }
        p.addEllipse(in: CGRect(
            x: knobCenter.x - radius,
            y: knobCenter.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        ))
        return (p, knobCenter)
    }

    private func appendQuad(_ quad: StillPhotoTextQuad, to path: CGMutablePath, inflatePx: CGFloat) {
        let tl = toViewPoint(quad.topLeft)
        let tr = toViewPoint(quad.topRight)
        let br = toViewPoint(quad.bottomRight)
        let bl = toViewPoint(quad.bottomLeft)

        let cx = (tl.x + tr.x + br.x + bl.x) * 0.25
        let cy = (tl.y + tr.y + br.y + bl.y) * 0.25

        func expand(_ pt: CGPoint) -> CGPoint {
            let vx = pt.x - cx
            let vy = pt.y - cy
            let d = max(1e-3, hypot(vx, vy))
            return CGPoint(x: pt.x + (vx / d) * inflatePx, y: pt.y + (vy / d) * inflatePx)
        }

        let p0 = expand(tl)
        let p1 = expand(tr)
        let p2 = expand(br)
        let p3 = expand(bl)

        let cornerR = min(4.0 / max(1.0, currentZoomScale), hypot(p3.x - p0.x, p3.y - p0.y) * 0.22)
        let pts = [p0, p1, p2, p3]
        let mid03 = CGPoint(x: (p3.x + p0.x) * 0.5, y: (p3.y + p0.y) * 0.5)
        path.move(to: mid03)
        for i in 0..<4 {
            let curr = pts[i]
            let next = pts[(i + 1) & 3]
            path.addArc(tangent1End: curr, tangent2End: next, radius: cornerR)
        }
        path.closeSubpath()
    }

    // MARK: - 120 FPS CoreAnimation Cursor Effects (Word Ripple, Shimmer Sweep, Floating Loupe)

    private func triggerWordStepPulse(forWordIndex wordIdx: Int) {
        guard let doc = document, wordIdx >= 0, wordIdx < doc.allWords.count else { return }
        guard wordIdx != lastPulsedWordIndex else { return }
        lastPulsedWordIndex = wordIdx

        let invScale = 1.0 / max(1.0, currentZoomScale)
        let path = CGMutablePath()
        appendQuad(doc.allWords[wordIdx].quad, to: path, inflatePx: 3.4 * invScale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wordStepPulseLayer.lineWidth = 1.3 * invScale
        wordStepPulseLayer.path = path
        CATransaction.commit()

        wordStepPulseLayer.removeAnimation(forKey: "wordSnapBloom")
        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 0.72
        opacityAnim.toValue = 0.0
        opacityAnim.duration = 0.26
        opacityAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wordStepPulseLayer.add(opacityAnim, forKey: "wordSnapBloom")
    }

    private func triggerSelectionShimmerSweep() {
        guard selectionRange != nil, bounds.width > 1 else { return }
        selectionShimmerGradient.removeAnimation(forKey: "selectionShimmerSweep")

        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -bounds.width * 0.35
        slide.toValue = bounds.width * 1.35

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 0.92, 0.92, 0.0]
        fade.keyTimes = [0.0, 0.18, 0.72, 1.0]

        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = 0.48
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        selectionShimmerGradient.add(group, forKey: "selectionShimmerSweep")
    }

    private func triggerHandleGrabHaloPulse() {
        activeHandleGlowLayer.removeAnimation(forKey: "handleHaloBreathe")
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.45
        pulse.toValue = 0.98
        pulse.duration = 0.55
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        activeHandleGlowLayer.add(pulse, forKey: "handleHaloBreathe")
    }

    private func updateFloatingLoupe(wordIndex: Int, anchorPoint: CGPoint, isStartCursor: Bool) {
        guard let doc = document, wordIndex >= 0, wordIndex < doc.allWords.count, bounds.width > 1, bounds.height > 1 else {
            return
        }
        let invScale = 1.0 / max(1.0, currentZoomScale)
        let wordText = doc.allWords[wordIndex].text
        let badgeString = isStartCursor ? "◀ \(wordText)" : "\(wordText) ▶"

        let fontSize: CGFloat = 13.0 * invScale
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textSize = (badgeString as NSString).size(withAttributes: [.font: font])

        let padX = 11.0 * invScale
        let padY = 6.0 * invScale
        let pillW = min(bounds.width * 0.78, max(54.0 * invScale, textSize.width + padX * 2.0))
        let pillH = textSize.height + padY * 2.0
        let liftY = 42.0 * invScale

        let margin = 8.0 * invScale
        let clampedX = min(max(anchorPoint.x, pillW * 0.5 + margin), bounds.width - pillW * 0.5 - margin)
        let preferredY = anchorPoint.y - liftY - pillH * 0.5
        let finalY: CGFloat
        if preferredY - pillH * 0.5 < margin {
            // Flip neatly below caret if touching the very top edge of the photo
            finalY = min(bounds.height - pillH * 0.5 - margin, anchorPoint.y + liftY + pillH * 0.5)
        } else {
            finalY = preferredY
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupeContainerLayer.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        loupeContainerLayer.position = CGPoint(x: clampedX, y: finalY)
        loupeContainerLayer.cornerRadius = pillH * 0.5
        loupeContainerLayer.borderWidth = 1.05 * invScale
        loupeContainerLayer.shadowRadius = 7.0 * invScale
        loupeContainerLayer.shadowOffset = CGSize(width: 0, height: 2.5 * invScale)

        loupeTextLayer.font = font
        loupeTextLayer.fontSize = fontSize
        loupeTextLayer.string = badgeString
        loupeTextLayer.contentsScale = min(currentDisplayScale * currentZoomScale, 8.0)
        loupeTextLayer.frame = CGRect(
            x: padX * 0.5,
            y: (pillH - textSize.height) * 0.5,
            width: pillW - padX,
            height: textSize.height + 2.0 * invScale
        )
        CATransaction.commit()

        if !isLoupeVisible {
            isLoupeVisible = true
            loupeContainerLayer.isHidden = false
            loupeContainerLayer.opacity = 1.0
            let scaleIn = CABasicAnimation(keyPath: "transform.scale")
            scaleIn.fromValue = 0.80
            scaleIn.toValue = 1.0
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0.0
            fadeIn.toValue = 1.0
            let grp = CAAnimationGroup()
            grp.animations = [scaleIn, fadeIn]
            grp.duration = 0.14
            grp.timingFunction = CAMediaTimingFunction(name: .easeOut)
            loupeContainerLayer.add(grp, forKey: "loupeShow")
        }
    }

    private func hideFloatingLoupe() {
        guard isLoupeVisible else { return }
        isLoupeVisible = false
        loupeContainerLayer.removeAnimation(forKey: "loupeShow")
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        loupeContainerLayer.opacity = 0.0
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isLoupeVisible else { return }
            self.loupeContainerLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private var currentDisplayScale: CGFloat {
        let s = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        return s > 0 ? s : 2.0
    }

    private func toViewPoint(_ norm: CGPoint) -> CGPoint {
        CGPoint(x: norm.x * bounds.width, y: norm.y * bounds.height)
    }

    private func toNormalizedPoint(_ pt: CGPoint) -> CGPoint {
        guard bounds.width > 1, bounds.height > 1 else { return .zero }
        return CGPoint(
            x: max(0, min(1, pt.x / bounds.width)),
            y: max(0, min(1, pt.y / bounds.height))
        )
    }

    // MARK: - Native UIKit Gestures (Zero-Conflict 1-Finger Cursor vs 2-Finger/Margin Photo Pan)

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === twoFingerPanGesture {
            return currentZoomScale > 1.02
        }
        guard gestureRecognizer === singleFingerPanGesture else { return true }
        let loc = singleFingerPanGesture.location(in: self)
        let shouldOwn = hitTestHandleOrText(at: loc)
        if !shouldOwn {
            onSelectionDragStateChanged?(false)
        }
        return shouldOwn
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === twoFingerPanGesture {
            return otherGestureRecognizer is UIPinchGestureRecognizer
        }
        // Single-finger text cursor pan MUST NEVER run simultaneously with any pan/drag recognizer!
        if gestureRecognizer === singleFingerPanGesture {
            return false
        }
        return otherGestureRecognizer is UIPinchGestureRecognizer
    }

    @objc private func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
        guard currentZoomScale > 1.02 else { return }
        switch gesture.state {
        case .began, .changed:
            let localDelta = gesture.translation(in: self)
            let screenDelta = CGSize(
                width: localDelta.x * currentZoomScale,
                height: localDelta.y * currentZoomScale
            )
            onTwoFingerPanChanged?(screenDelta)
        case .ended, .cancelled, .failed:
            onTwoFingerPanEnded?()
        default:
            break
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard let doc = document else { return }
        let loc = gesture.location(in: self)
        let norm = toNormalizedPoint(loc)

        if let wordIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.032) {
            let nextRange: StillPhotoTextSelectionRange
            if let cur = selectionRange, cur.closedRange.contains(wordIdx), cur.wordCount == 1 {
                nextRange = doc.lineSelectionRange(containingWordIndex: wordIdx)
                    ?? StillPhotoTextSelectionRange(startWordIndex: wordIdx, endWordIndex: wordIdx)
            } else {
                nextRange = StillPhotoTextSelectionRange(startWordIndex: wordIdx, endWordIndex: wordIdx)
            }
            selectionRange = nextRange
            lastEmittedRange = nextRange
            activeHandle = .none
            rebuildSelectionPath()
            triggerWordStepPulse(forWordIndex: wordIdx)
            triggerSelectionShimmerSweep()
            selectionFeedback.selectionChanged()
            onSelectionChanged?(nextRange)
        } else {
            if selectionRange != nil {
                selectionRange = nil
                lastEmittedRange = nil
                activeHandle = .none
                rebuildSelectionPath()
                onSelectionChanged?(nil)
            } else {
                onTapEmptySpace?()
            }
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard let doc = document else { return }
        let norm = toNormalizedPoint(gesture.location(in: self))
        guard let wordIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.045),
              let blockRange = doc.blockSelectionRange(containingWordIndex: wordIdx) else {
            return
        }
        selectionRange = blockRange
        lastEmittedRange = blockRange
        activeHandle = .none
        rebuildSelectionPath()
        triggerSelectionShimmerSweep()
        impactFeedback.impactOccurred()
        onSelectionChanged?(blockRange)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let doc = document, !doc.allWords.isEmpty else { return }
        let loc = gesture.location(in: self)
        let norm = toNormalizedPoint(loc)
        let handleHitRadius = localHandleHitRadius

        switch gesture.state {
        case .began:
            onSelectionDragStateChanged?(true)
            selectionFeedback.prepare()
            impactFeedback.prepare()
            lastPulsedWordIndex = -1

            if let current = selectionRange {
                let dStart = min(
                    hypot(loc.x - cachedStartHandleCenter.x, loc.y - cachedStartHandleCenter.y),
                    hypot(loc.x - cachedStartBarMid.x, loc.y - cachedStartBarMid.y)
                )
                let dEnd = min(
                    hypot(loc.x - cachedEndHandleCenter.x, loc.y - cachedEndHandleCenter.y),
                    hypot(loc.x - cachedEndBarMid.x, loc.y - cachedEndBarMid.y)
                )
                if dStart <= handleHitRadius && dStart <= dEnd {
                    dragMode = .draggingStartHandle(fixedEnd: current.endWordIndex)
                    activeHandle = .start
                    impactFeedback.impactOccurred()
                    rebuildSelectionPath()
                    triggerHandleGrabHaloPulse()
                    updateFloatingLoupe(wordIndex: current.startWordIndex, anchorPoint: loc, isStartCursor: true)
                    return
                } else if dEnd <= handleHitRadius {
                    dragMode = .draggingEndHandle(fixedStart: current.startWordIndex)
                    activeHandle = .end
                    impactFeedback.impactOccurred()
                    rebuildSelectionPath()
                    triggerHandleGrabHaloPulse()
                    updateFloatingLoupe(wordIndex: current.endWordIndex, anchorPoint: loc, isStartCursor: false)
                    return
                }
            }

            if let anchorIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.085) {
                dragMode = .sweepingFromAnchor(anchorIdx)
                activeHandle = .end
                impactFeedback.impactOccurred()
                let nextRange = StillPhotoTextSelectionRange(startWordIndex: anchorIdx, endWordIndex: anchorIdx)
                updateDragSelection(nextRange, activeWordIndex: anchorIdx, anchorPoint: loc, isStartCursor: false)
                triggerHandleGrabHaloPulse()
            } else {
                dragMode = .none
                activeHandle = .none
            }

        case .changed:
            guard let targetIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.25) else { return }
            let nextRange: StillPhotoTextSelectionRange
            let isStart: Bool
            switch dragMode {
            case .none:
                return
            case .sweepingFromAnchor(let anchor):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: anchor, endWordIndex: targetIdx)
                isStart = targetIdx < anchor
                activeHandle = isStart ? .start : .end
            case .draggingStartHandle(let fixedEnd):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: targetIdx, endWordIndex: fixedEnd)
                isStart = targetIdx <= fixedEnd
                activeHandle = isStart ? .start : .end
            case .draggingEndHandle(let fixedStart):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: fixedStart, endWordIndex: targetIdx)
                isStart = targetIdx < fixedStart
                activeHandle = isStart ? .start : .end
            }
            updateDragSelection(nextRange, activeWordIndex: targetIdx, anchorPoint: loc, isStartCursor: isStart)

        case .ended, .cancelled, .failed:
            let hadActiveDrag: Bool
            if case .none = dragMode { hadActiveDrag = false } else { hadActiveDrag = true }
            dragMode = .none
            activeHandle = .none
            activeHandleGlowLayer.removeAnimation(forKey: "handleHaloBreathe")
            hideFloatingLoupe()
            rebuildSelectionPath()
            if hadActiveDrag && selectionRange != nil {
                triggerSelectionShimmerSweep()
            }
            if selectionRange != lastEmittedRange {
                lastEmittedRange = selectionRange
                onSelectionChanged?(selectionRange)
            }
            onSelectionDragStateChanged?(false)

        default:
            break
        }
    }

    private func updateDragSelection(
        _ nextRange: StillPhotoTextSelectionRange,
        activeWordIndex: Int,
        anchorPoint: CGPoint,
        isStartCursor: Bool
    ) {
        updateFloatingLoupe(wordIndex: activeWordIndex, anchorPoint: anchorPoint, isStartCursor: isStartCursor)
        guard nextRange != selectionRange else { return }
        selectionRange = nextRange
        rebuildSelectionPath()
        triggerWordStepPulse(forWordIndex: activeWordIndex)
        selectionFeedback.selectionChanged()
        lastEmittedRange = nextRange
        onSelectionChanged?(nextRange)
    }
}

// MARK: - Smoked Glass Floating Action Bar & Native Actionable OCR Smart Entity Chips

public struct StillPhotoTextFloatingBar: View {
    public let document: StillPhotoTextDocument
    public let selectionRange: StillPhotoTextSelectionRange?
    public let onCopySelected: () -> Void
    public let onCopyAll: () -> Void
    public let onToggleSelectAll: () -> Void
    public let onOpenInspector: () -> Void
    public let onPerformSmartEntityAction: (StillPhotoSmartEntityAction, StillPhotoSmartTextEntity) -> Void
    public let onDismiss: () -> Void

    public init(
        document: StillPhotoTextDocument,
        selectionRange: StillPhotoTextSelectionRange?,
        onCopySelected: @escaping () -> Void,
        onCopyAll: @escaping () -> Void,
        onToggleSelectAll: @escaping () -> Void,
        onOpenInspector: @escaping () -> Void,
        onPerformSmartEntityAction: @escaping (StillPhotoSmartEntityAction, StillPhotoSmartTextEntity) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.document = document
        self.selectionRange = selectionRange
        self.onCopySelected = onCopySelected
        self.onCopyAll = onCopyAll
        self.onToggleSelectAll = onToggleSelectAll
        self.onOpenInspector = onOpenInspector
        self.onPerformSmartEntityAction = onPerformSmartEntityAction
        self.onDismiss = onDismiss
    }

    private var isAllSelected: Bool {
        guard let sel = selectionRange, let full = document.fullSelectionRange() else { return false }
        return sel == full
    }

    public var body: some View {
        VStack(spacing: 8) {
            // 1. Actionable OCR Smart Entity Strip (1-tap -> Native App / Copy; Long-press -> Full Action Menu)
            if !document.smartEntities.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(document.smartEntities) { entity in
                            let primary = StillPhotoSmartEntityRouter.primaryAction(for: entity, in: document)
                            let menuActions = StillPhotoSmartEntityExecutor.visibleActions(for: entity, in: document)
                            Button {
                                onPerformSmartEntityAction(primary, entity)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: entity.kind.symbolName)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.92))
                                    Text(entity.subtitle ?? entity.kind.badgeTitle)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.66))
                                    Text(entity.displayLabel)
                                        .font(.system(size: 11.5, weight: .semibold, design: entity.kind == .address ? .default : .monospaced))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Image(systemName: entity.kind.primaryActionCueSymbol)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.62))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .background(
                                    Capsule()
                                        .fill(Color(white: 0.08).opacity(0.86))
                                        .overlay(
                                            Capsule().stroke(Color.clear, lineWidth: 0)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                ForEach(menuActions) { action in
                                    Button {
                                        onPerformSmartEntityAction(action, entity)
                                    } label: {
                                        Label(action.title, systemImage: action.systemImage)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            // 2. Main Smoked-Glass Action Capsule
            HStack(spacing: 2) {
                if let sel = selectionRange {
                    Button(action: onCopySelected) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Sao chép (\(sel.wordCount))")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)

                    dividerBar

                    Button(action: onToggleSelectAll) {
                        Text(isAllSelected ? "Bỏ chọn" : "Tất cả")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onCopyAll) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Sao chép tất cả")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }

                dividerBar

                Button(action: onOpenInspector) {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Văn bản")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)

                dividerBar

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.84))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
            .padding(4)
            .background(
                Capsule()
                    .fill(Color(white: 0.08).opacity(0.92))
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.55), radius: 14, y: 6)
            )
        }
    }

    private var dividerBar: some View {
        Rectangle()
            .fill(Color.white.opacity(0.15))
            .frame(width: 0.6, height: 18)
            .padding(.horizontal, 2)
    }
}

// MARK: - Full Editable Text & Smart Entities Inspector Sheet

public struct StillPhotoTextInspectorSheetView: View {
    public let document: StillPhotoTextDocument
    public let onCopyText: (String, String) -> Void
    public let onHapticSuccess: () -> Void
    public let onHapticSelection: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editableText: String
    @State private var isShowingShareSheet: Bool = false
    @State private var activeContactDraft: StillPhotoContactDraft? = nil
    @State private var activeCalendarDraft: StillPhotoCalendarEventDraft? = nil
    @State private var sheetToastMessage: String? = nil
    @State private var sheetToastTask: Task<Void, Never>? = nil

    public init(
        document: StillPhotoTextDocument,
        onCopyText: @escaping (String, String) -> Void,
        onHapticSuccess: @escaping () -> Void = {},
        onHapticSelection: @escaping () -> Void = {}
    ) {
        self.document = document
        self.onCopyText = onCopyText
        self.onHapticSuccess = onHapticSuccess
        self.onHapticSelection = onHapticSelection
        _editableText = State(initialValue: document.fullText)
    }

    private var engineSummaryBadge: String {
        var tags: [String] = ["\(document.lines.count) dòng", "\(document.allWords.count) từ"]
        if document.usedVietOCRRescueCount > 0 {
            tags.append("VietOCR AI +\(document.usedVietOCRRescueCount)")
        } else if document.usedHighResRescueCount > 0 {
            tags.append("48MP Quang học +\(document.usedHighResRescueCount)")
        }
        return tags.joined(separator: " · ")
    }

    private var unifiedContactDraft: StillPhotoContactDraft {
        StillPhotoSmartEntityRouter.contactDraft(focusedOn: nil, in: document)
    }

    public var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    // Engine summary & Actionable Smart Entities Strip
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Label(engineSummaryBadge, systemImage: "text.viewfinder")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white.opacity(0.68))
                            Spacer()
                            if unifiedContactDraft.fieldCount >= 2 {
                                Button {
                                    onHapticSelection()
                                    activeContactDraft = unifiedContactDraft
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "person.crop.circle.badge.plus")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Lưu danh bạ")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundColor(.white.opacity(0.92))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(Color.white.opacity(0.10))
                                            .overlay(
                                                Capsule().stroke(Color.clear, lineWidth: 0)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            Text("\(Int(round(document.processingMilliseconds))) ms")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.42))
                        }

                        if !document.smartEntities.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(document.smartEntities) { entity in
                                        inspectorEntityCard(for: entity)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.04))

                    Divider().overlay(Color.white.opacity(0.10))

                    // Full Native Selectable & Editable Text Box (supports exact sub-character selection!)
                    TextEditor(text: $editableText)
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundColor(.white)
                        .scrollContentBackground(.hidden)
                        .background(Color(white: 0.07))
                        .padding(.horizontal, 12)
                        .padding(.top, 8)

                    // Bottom Primary Copy & Share Bar
                    HStack(spacing: 10) {
                        Button {
                            onCopyText(editableText, "Đã sao chép toàn bộ văn bản")
                            dismiss()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.on.doc.fill")
                                Text("Sao chép tất cả")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.white)
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            isShowingShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 48, height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(white: 0.06))
                }

                // In-Sheet Confirmation Toast (visible above modal content, never hidden behind sheet)
                if let message = sheetToastMessage {
                    Text(message)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            Capsule()
                                .fill(Color(white: 0.12).opacity(0.96))
                                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7))
                                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        )
                        .padding(.horizontal, 20)
                        .padding(.bottom, 76)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.26, dampingFraction: 0.84), value: sheetToastMessage)
            .background(Color(white: 0.07).ignoresSafeArea())
            .navigationTitle("Văn bản trong ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") { dismiss() }
                        .foregroundColor(.white)
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                TextShareActivityView(text: editableText)
            }
            .sheet(item: $activeContactDraft) { draft in
                StillPhotoContactCreatorSheet(draft: draft) { saved in
                    activeContactDraft = nil
                    if saved {
                        onHapticSuccess()
                        showSheetToast("Đã lưu vào Danh bạ")
                    }
                }
            }
            .sheet(item: $activeCalendarDraft) { draft in
                StillPhotoCalendarEventCreatorSheet(draft: draft) { saved in
                    activeCalendarDraft = nil
                    if saved {
                        onHapticSuccess()
                        showSheetToast("Đã thêm sự kiện vào Lịch")
                    }
                }
            }
            .onDisappear {
                sheetToastTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func inspectorEntityCard(for entity: StillPhotoSmartTextEntity) -> some View {
        let primary = StillPhotoSmartEntityRouter.primaryAction(for: entity, in: document)
        let menuActions = StillPhotoSmartEntityExecutor.visibleActions(for: entity, in: document)

        HStack(spacing: 0) {
            // Primary tap body
            Button {
                executeAction(primary)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: entity.kind.symbolName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 4) {
                            Text(entity.subtitle ?? entity.kind.badgeTitle)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white.opacity(0.55))
                            Text("· \(entity.kind.primaryActionShortTitle)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white.opacity(0.62))
                        }
                        Text(entity.displayLabel)
                            .font(.system(size: 12, weight: .semibold, design: entity.kind == .address ? .default : .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    Image(systemName: entity.kind.primaryActionCueSymbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.62))
                        .padding(.leading, 2)
                }
                .padding(.leading, 11)
                .padding(.trailing, menuActions.count > 1 ? 8 : 11)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)

            // Secondary actions trigger (always accessible with 1 tap — no hidden long-press required)
            if menuActions.count > 1 {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 0.6, height: 24)

                Menu {
                    ForEach(menuActions) { action in
                        Button {
                            executeAction(action)
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(width: 30, height: 38)
                        .contentShape(Rectangle())
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.clear, lineWidth: 0)
                )
        )
        .contextMenu {
            ForEach(menuActions) { action in
                Button {
                    executeAction(action)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
            }
        }
    }

    private func executeAction(_ action: StillPhotoSmartEntityAction) {
        StillPhotoSmartEntityExecutor.execute(
            action,
            onPresentContact: { draft in
                activeContactDraft = draft
            },
            onPresentCalendar: { draft in
                activeCalendarDraft = draft
            },
            onFeedback: { isSuccess, toast in
                if isSuccess {
                    onHapticSuccess()
                } else {
                    onHapticSelection()
                }
                if let toast, !toast.isEmpty {
                    showSheetToast(toast)
                }
            }
        )
    }

    private func showSheetToast(_ message: String) {
        sheetToastTask?.cancel()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            sheetToastMessage = message
        }
        sheetToastTask = Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.20)) {
                    if sheetToastMessage == message {
                        sheetToastMessage = nil
                    }
                }
            }
        }
    }
}

// MARK: - Native Action Executor & System Sheet Bridges (ContactsUI / EventKitUI / URL Schemes)

@MainActor
public enum StillPhotoSmartEntityExecutor {
    public static func visibleActions(
        for entity: StillPhotoSmartTextEntity,
        in document: StillPhotoTextDocument?
    ) -> [StillPhotoSmartEntityAction] {
        StillPhotoSmartEntityRouter.allActions(for: entity, in: document).filter { action in
            guard action.requiresAppAvailabilityCheck else { return true }
            if case .openURL(let primary, _, _, _) = action.execution {
                return UIApplication.shared.canOpenURL(primary)
            }
            return true
        }
    }

    public static func execute(
        _ action: StillPhotoSmartEntityAction,
        onPresentContact: @escaping (StillPhotoContactDraft) -> Void,
        onPresentCalendar: @escaping (StillPhotoCalendarEventDraft) -> Void,
        onFeedback: @escaping (_ isSuccess: Bool, _ toastMessage: String?) -> Void
    ) {
        switch action.execution {
        case .openURL(let primary, let fallbacks, let copyFallbackValue, let unavailableNotice):
            openURLChain(
                urls: [primary] + fallbacks,
                index: 0,
                copyFallbackValue: copyFallbackValue,
                unavailableNotice: unavailableNotice,
                onFeedback: onFeedback
            )
        case .copy(let value, let toastMessage):
            UIPasteboard.general.string = value
            onFeedback(true, toastMessage)
        case .saveContact(let draft):
            onFeedback(false, nil)
            onPresentContact(draft)
        case .addCalendarEvent(let draft):
            onFeedback(false, nil)
            onPresentCalendar(draft)
        }
    }

    private static func openURLChain(
        urls: [URL],
        index: Int,
        copyFallbackValue: String,
        unavailableNotice: String,
        onFeedback: @escaping (_ isSuccess: Bool, _ toastMessage: String?) -> Void
    ) {
        guard index < urls.count else {
            UIPasteboard.general.string = copyFallbackValue
            onFeedback(true, unavailableNotice)
            return
        }
        let candidate = urls[index]
        if index > 0 {
            let scheme = candidate.scheme?.lowercased() ?? ""
            if scheme != "http" && scheme != "https" && !UIApplication.shared.canOpenURL(candidate) {
                openURLChain(
                    urls: urls,
                    index: index + 1,
                    copyFallbackValue: copyFallbackValue,
                    unavailableNotice: unavailableNotice,
                    onFeedback: onFeedback
                )
                return
            }
        }
        UIApplication.shared.open(candidate, options: [:]) { success in
            Task { @MainActor in
                if success {
                    onFeedback(false, nil)
                } else {
                    openURLChain(
                        urls: urls,
                        index: index + 1,
                        copyFallbackValue: copyFallbackValue,
                        unavailableNotice: unavailableNotice,
                        onFeedback: onFeedback
                    )
                }
            }
        }
    }
}

/// Native iOS "New Contact" sheet pre-populated from OCR entities (strictly avoids restricted `.note` key).
public struct StillPhotoContactCreatorSheet: UIViewControllerRepresentable {
    public let draft: StillPhotoContactDraft
    public let onFinish: (_ saved: Bool) -> Void

    public init(draft: StillPhotoContactDraft, onFinish: @escaping (_ saved: Bool) -> Void) {
        self.draft = draft
        self.onFinish = onFinish
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    public func makeUIViewController(context: Context) -> UINavigationController {
        let mutableContact = CNMutableContact()
        mutableContact.phoneNumbers = draft.phoneNumbers.enumerated().map { idx, number in
            let label = (idx == 0) ? CNLabelPhoneNumberMobile : CNLabelPhoneNumberMain
            return CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: number))
        }
        mutableContact.emailAddresses = draft.emails.map { email in
            CNLabeledValue(label: CNLabelWork, value: email as NSString)
        }
        mutableContact.urlAddresses = draft.urls.map { urlString in
            CNLabeledValue(label: CNLabelURLAddressHomePage, value: urlString as NSString)
        }
        mutableContact.postalAddresses = draft.addresses.map { address in
            let postal = CNMutablePostalAddress()
            postal.street = address
            return CNLabeledValue<CNPostalAddress>(label: CNLabelWork, value: postal)
        }

        let contactVC = CNContactViewController(forNewContact: mutableContact)
        contactVC.contactStore = CNContactStore()
        contactVC.delegate = context.coordinator
        return UINavigationController(rootViewController: contactVC)
    }

    public func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    public final class Coordinator: NSObject, CNContactViewControllerDelegate {
        private let onFinish: (_ saved: Bool) -> Void

        public init(onFinish: @escaping (_ saved: Bool) -> Void) {
            self.onFinish = onFinish
        }

        public func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
            let saved = (contact != nil)
            if let nav = viewController.navigationController {
                nav.dismiss(animated: true) {
                    self.onFinish(saved)
                }
            } else {
                viewController.dismiss(animated: true) {
                    self.onFinish(saved)
                }
            }
        }
    }
}

/// Native iOS Calendar Event Editor pre-populated from OCR date/time & address (owns its EKEventStore safely).
public struct StillPhotoCalendarEventCreatorSheet: UIViewControllerRepresentable {
    public let draft: StillPhotoCalendarEventDraft
    public let onFinish: (_ saved: Bool) -> Void

    public init(draft: StillPhotoCalendarEventDraft, onFinish: @escaping (_ saved: Bool) -> Void) {
        self.draft = draft
        self.onFinish = onFinish
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    public func makeUIViewController(context: Context) -> EKEventEditViewController {
        let store = context.coordinator.eventStore
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = Date(timeIntervalSince1970: draft.startTimestamp)
        event.endDate = Date(timeIntervalSince1970: draft.startTimestamp + draft.durationSeconds)
        event.isAllDay = draft.isAllDay
        if let location = draft.location, !location.isEmpty {
            event.location = location
        }
        if let notes = draft.notes, !notes.isEmpty {
            event.notes = notes
        }

        let editor = EKEventEditViewController()
        editor.eventStore = store
        editor.event = event
        editor.editViewDelegate = context.coordinator
        return editor
    }

    public func updateUIViewController(_ uiViewController: EKEventEditViewController, context: Context) {}

    public final class Coordinator: NSObject, EKEventEditViewDelegate {
        let eventStore = EKEventStore()
        private let onFinish: (_ saved: Bool) -> Void

        public init(onFinish: @escaping (_ saved: Bool) -> Void) {
            self.onFinish = onFinish
        }

        public func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            let saved = (action == .saved)
            controller.dismiss(animated: true) {
                self.onFinish(saved)
            }
        }
    }
}

private struct TextShareActivityView: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
