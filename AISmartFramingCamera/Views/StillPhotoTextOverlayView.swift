import SwiftUI
import UIKit
import QuartzCore

// MARK: - 120 FPS Native CoreAnimation Text Selection Canvas (Zero SwiftUI Per-Word Diffs)

public struct NativeCoreAnimationTextOverlayView: UIViewRepresentable {
    public let document: StillPhotoTextDocument
    public let selectionRange: StillPhotoTextSelectionRange?
    public let zoomScale: CGFloat
    public let onSelectionChanged: (StillPhotoTextSelectionRange?) -> Void
    public let onTapEmptySpace: () -> Void

    public init(
        document: StillPhotoTextDocument,
        selectionRange: StillPhotoTextSelectionRange?,
        zoomScale: CGFloat,
        onSelectionChanged: @escaping (StillPhotoTextSelectionRange?) -> Void,
        onTapEmptySpace: @escaping () -> Void
    ) {
        self.document = document
        self.selectionRange = selectionRange
        self.zoomScale = zoomScale
        self.onSelectionChanged = onSelectionChanged
        self.onTapEmptySpace = onTapEmptySpace
    }

    public func makeUIView(context: Context) -> NativeTextOverlayCanvasView {
        let view = NativeTextOverlayCanvasView()
        view.onSelectionChanged = onSelectionChanged
        view.onTapEmptySpace = onTapEmptySpace
        view.applyState(document: document, selectionRange: selectionRange, zoomScale: zoomScale, animateEntrance: true)
        return view
    }

    public func updateUIView(_ uiView: NativeTextOverlayCanvasView, context: Context) {
        uiView.onSelectionChanged = onSelectionChanged
        uiView.onTapEmptySpace = onTapEmptySpace
        uiView.applyState(document: document, selectionRange: selectionRange, zoomScale: zoomScale, animateEntrance: false)
    }
}

@MainActor
public final class NativeTextOverlayCanvasView: UIView, UIGestureRecognizerDelegate {
    var onSelectionChanged: ((StillPhotoTextSelectionRange?) -> Void)?
    var onTapEmptySpace: (() -> Void)?

    private var document: StillPhotoTextDocument?
    private var selectionRange: StillPhotoTextSelectionRange?
    private var currentZoomScale: CGFloat = 1.0

    // Single-path batched GPU layers (0 SwiftUI body invalidations during 120Hz drag)
    private let detectedLinesLayer = CAShapeLayer()
    private let selectionFillLayer = CAShapeLayer()
    private let startHandleLayer = CAShapeLayer()
    private let endHandleLayer = CAShapeLayer()

    private let selectionFeedback = UISelectionFeedbackGenerator()

    private enum DragMode {
        case none
        case sweepingFromAnchor(Int)
        case draggingStartHandle(fixedEnd: Int)
        case draggingEndHandle(fixedStart: Int)
    }
    private var dragMode: DragMode = .none
    private var lastEmittedRange: StillPhotoTextSelectionRange?
    private var cachedStartHandleCenter: CGPoint = .zero
    private var cachedEndHandleCenter: CGPoint = .zero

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

        let accentBlue = UIColor(red: 0.16, green: 0.56, blue: 1.0, alpha: 1.0)
        selectionFillLayer.fillColor = accentBlue.withAlphaComponent(0.34).cgColor
        selectionFillLayer.strokeColor = accentBlue.withAlphaComponent(0.75).cgColor
        selectionFillLayer.lineWidth = 1.0
        selectionFillLayer.lineJoin = .round
        layer.addSublayer(selectionFillLayer)

        for handle in [startHandleLayer, endHandleLayer] {
            handle.fillColor = accentBlue.cgColor
            handle.strokeColor = UIColor.white.withAlphaComponent(0.95).cgColor
            handle.lineWidth = 1.4
            handle.shadowColor = UIColor.black.cgColor
            handle.shadowOpacity = 0.40
            handle.shadowRadius = 2.5
            handle.shadowOffset = CGSize(width: 0, height: 1)
            handle.isHidden = true
            layer.addSublayer(handle)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.minimumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        addGestureRecognizer(pan)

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
        startHandleLayer.frame = bounds
        endHandleLayer.frame = bounds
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

        // Avoid fighting an active user finger drag with stale SwiftUI state bounce-back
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

    // MARK: - Path Construction (Zero Allocations Beyond 2 CGPaths)

    private func rebuildAllPaths() {
        rebuildDetectedLinesPath()
        rebuildSelectionPath()
    }

    private func rebuildDetectedLinesPath() {
        guard let doc = document, bounds.width > 1, bounds.height > 1 else {
            detectedLinesLayer.path = nil
            return
        }
        let comp = max(1.0, sqrt(currentZoomScale))
        let path = CGMutablePath()
        for line in doc.lines {
            appendQuad(line.quad, to: path, inflatePx: 1.5 / comp)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        detectedLinesLayer.lineWidth = 0.85 / comp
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
            startHandleLayer.isHidden = true
            endHandleLayer.isHidden = true
            CATransaction.commit()
            return
        }

        let lo = max(0, min(range.startWordIndex, doc.allWords.count - 1))
        let hi = max(lo, min(range.endWordIndex, doc.allWords.count - 1))
        let comp = max(1.0, sqrt(currentZoomScale))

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
            appendQuad(mergedQuad, to: selPath, inflatePx: 2.0 / comp)
        }

        // Start & End Caret + Teardrop Lollipop Handles
        let firstWord = doc.allWords[lo]
        let lastWord = doc.allWords[hi]

        let startTop = toViewPoint(firstWord.quad.topLeft)
        let startBot = toViewPoint(firstWord.quad.bottomLeft)
        let endTop = toViewPoint(lastWord.quad.topRight)
        let endBot = toViewPoint(lastWord.quad.bottomRight)

        let knobR = 5.4 / comp
        let barW = 2.0 / comp

        let startPath = makeHandlePath(top: startTop, bottom: startBot, knobAtTop: true, radius: knobR, barWidth: barW)
        let endPath = makeHandlePath(top: endTop, bottom: endBot, knobAtTop: false, radius: knobR, barWidth: barW)

        cachedStartHandleCenter = CGPoint(x: startTop.x, y: startTop.y - knobR)
        cachedEndHandleCenter = CGPoint(x: endBot.x, y: endBot.y + knobR)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionFillLayer.lineWidth = 1.0 / comp
        selectionFillLayer.path = selPath

        startHandleLayer.isHidden = false
        startHandleLayer.lineWidth = 1.35 / comp
        startHandleLayer.path = startPath

        endHandleLayer.isHidden = false
        endHandleLayer.lineWidth = 1.35 / comp
        endHandleLayer.path = endPath
        CATransaction.commit()
    }

    private func makeHandlePath(
        top: CGPoint,
        bottom: CGPoint,
        knobAtTop: Bool,
        radius: CGFloat,
        barWidth: CGFloat
    ) -> CGPath {
        let p = CGMutablePath()
        let dx = bottom.x - top.x
        let dy = bottom.y - top.y
        let len = max(8.0, hypot(dx, dy))
        let ux = dx / len
        let uy = dy / len
        // Perpendicular unit vector
        let px = -uy * (barWidth * 0.5)
        let py = ux * (barWidth * 0.5)

        p.move(to: CGPoint(x: top.x - px, y: top.y - py))
        p.addLine(to: CGPoint(x: top.x + px, y: top.y + py))
        p.addLine(to: CGPoint(x: bottom.x + px, y: bottom.y + py))
        p.addLine(to: CGPoint(x: bottom.x - px, y: bottom.y - py))
        p.closeSubpath()

        let knobCenter: CGPoint
        if knobAtTop {
            knobCenter = CGPoint(x: top.x - ux * radius, y: top.y - uy * radius)
        } else {
            knobCenter = CGPoint(x: bottom.x + ux * radius, y: bottom.y + uy * radius)
        }
        p.addEllipse(in: CGRect(
            x: knobCenter.x - radius,
            y: knobCenter.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        ))
        return p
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

        let cornerR = min(4.0, hypot(p3.x - p0.x, p3.y - p0.y) * 0.22)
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

    // MARK: - Native UIKit Gestures (Zero Lag 120Hz Selection)

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        guard let doc = document, !doc.allWords.isEmpty else { return false }
        let loc = pan.location(in: self)
        let handleHitRadius = max(26.0, 34.0 / max(1.0, sqrt(currentZoomScale)))
        if selectionRange != nil {
            let dStart = hypot(loc.x - cachedStartHandleCenter.x, loc.y - cachedStartHandleCenter.y)
            let dEnd = hypot(loc.x - cachedEndHandleCenter.x, loc.y - cachedEndHandleCenter.y)
            if dStart <= handleHitRadius || dEnd <= handleHitRadius {
                return true
            }
        }
        let norm = toNormalizedPoint(loc)
        return doc.wordIndex(nearestTo: norm, maxDistance: 0.075) != nil
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Allow two-finger pinch to pass through while single-finger pan stays dedicated to text selection
        return otherGestureRecognizer is UIPinchGestureRecognizer
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard let doc = document else { return }
        let loc = gesture.location(in: self)
        let norm = toNormalizedPoint(loc)

        if let wordIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.032) {
            let nextRange: StillPhotoTextSelectionRange
            if let cur = selectionRange, cur.closedRange.contains(wordIdx), cur.wordCount == 1 {
                // Tapping an already single-selected word expands to the entire line
                nextRange = doc.lineSelectionRange(containingWordIndex: wordIdx)
                    ?? StillPhotoTextSelectionRange(startWordIndex: wordIdx, endWordIndex: wordIdx)
            } else {
                nextRange = StillPhotoTextSelectionRange(startWordIndex: wordIdx, endWordIndex: wordIdx)
            }
            selectionRange = nextRange
            lastEmittedRange = nextRange
            rebuildSelectionPath()
            selectionFeedback.selectionChanged()
            onSelectionChanged?(nextRange)
        } else {
            if selectionRange != nil {
                selectionRange = nil
                lastEmittedRange = nil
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
        rebuildSelectionPath()
        selectionFeedback.selectionChanged()
        onSelectionChanged?(blockRange)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let doc = document, !doc.allWords.isEmpty else { return }
        let loc = gesture.location(in: self)
        let norm = toNormalizedPoint(loc)
        let handleHitRadius = max(24.0, 32.0 / max(1.0, sqrt(currentZoomScale)))

        switch gesture.state {
        case .began:
            selectionFeedback.prepare()
            if let current = selectionRange {
                let dStart = hypot(loc.x - cachedStartHandleCenter.x, loc.y - cachedStartHandleCenter.y)
                let dEnd = hypot(loc.x - cachedEndHandleCenter.x, loc.y - cachedEndHandleCenter.y)
                if dStart <= handleHitRadius && dStart <= dEnd {
                    dragMode = .draggingStartHandle(fixedEnd: current.endWordIndex)
                    return
                } else if dEnd <= handleHitRadius {
                    dragMode = .draggingEndHandle(fixedStart: current.startWordIndex)
                    return
                }
            }

            if let anchorIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.075) {
                dragMode = .sweepingFromAnchor(anchorIdx)
                let nextRange = StillPhotoTextSelectionRange(startWordIndex: anchorIdx, endWordIndex: anchorIdx)
                updateDragSelection(nextRange)
            } else {
                dragMode = .none
            }

        case .changed:
            guard let targetIdx = doc.wordIndex(nearestTo: norm, maxDistance: 0.22) else { return }
            let nextRange: StillPhotoTextSelectionRange
            switch dragMode {
            case .none:
                return
            case .sweepingFromAnchor(let anchor):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: anchor, endWordIndex: targetIdx)
            case .draggingStartHandle(let fixedEnd):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: targetIdx, endWordIndex: fixedEnd)
            case .draggingEndHandle(let fixedStart):
                nextRange = StillPhotoTextSelectionRange(startWordIndex: fixedStart, endWordIndex: targetIdx)
            }
            updateDragSelection(nextRange)

        case .ended, .cancelled, .failed:
            dragMode = .none
            if selectionRange != lastEmittedRange {
                lastEmittedRange = selectionRange
                onSelectionChanged?(selectionRange)
            }

        default:
            break
        }
    }

    private func updateDragSelection(_ nextRange: StillPhotoTextSelectionRange) {
        guard nextRange != selectionRange else { return }
        selectionRange = nextRange
        rebuildSelectionPath()
        selectionFeedback.selectionChanged()
        lastEmittedRange = nextRange
        onSelectionChanged?(nextRange)
    }
}

// MARK: - Smoked Glass Floating Action Bar & Vietnamese Smart Entity Chips

public struct StillPhotoTextFloatingBar: View {
    public let document: StillPhotoTextDocument
    public let selectionRange: StillPhotoTextSelectionRange?
    public let onCopySelected: () -> Void
    public let onCopyAll: () -> Void
    public let onToggleSelectAll: () -> Void
    public let onOpenInspector: () -> Void
    public let onTapSmartEntity: (StillPhotoSmartTextEntity) -> Void
    public let onDismiss: () -> Void

    private var isAllSelected: Bool {
        guard let sel = selectionRange, let full = document.fullSelectionRange() else { return false }
        return sel == full
    }

    public var body: some View {
        VStack(spacing: 8) {
            // 1. Vietnamese Smart Entity Quick Chips (STK, SĐT, CCCD, Email, Link, VND)
            if !document.smartEntities.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(document.smartEntities) { entity in
                            Button {
                                onTapSmartEntity(entity)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: entity.kind.symbolName)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(chipAccentColor(for: entity.kind))
                                    Text(entity.subtitle ?? entity.kind.badgeTitle)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.70))
                                    Text(entity.displayLabel)
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(Color.black.opacity(0.76))
                                        .overlay(
                                            Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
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

    private func chipAccentColor(for kind: StillPhotoSmartTextEntity.Kind) -> Color {
        switch kind {
        case .bankAccount: return Color(red: 0.35, green: 0.85, blue: 0.55)
        case .phoneNumber: return Color(red: 0.35, green: 0.74, blue: 1.0)
        case .citizenID: return Color(red: 0.98, green: 0.76, blue: 0.30)
        case .email: return Color(red: 0.76, green: 0.62, blue: 1.0)
        case .url: return Color(red: 0.38, green: 0.82, blue: 0.98)
        case .currencyVND: return Color(red: 1.0, green: 0.68, blue: 0.32)
        }
    }
}

// MARK: - Full Editable Text & Smart Entities Inspector Sheet

public struct StillPhotoTextInspectorSheetView: View {
    public let document: StillPhotoTextDocument
    public let onCopyText: (String, String) -> Void
    public let onTapSmartEntity: (StillPhotoSmartTextEntity) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editableText: String
    @State private var isShowingShareSheet: Bool = false

    public init(
        document: StillPhotoTextDocument,
        onCopyText: @escaping (String, String) -> Void,
        onTapSmartEntity: @escaping (StillPhotoSmartTextEntity) -> Void
    ) {
        self.document = document
        self.onCopyText = onCopyText
        self.onTapSmartEntity = onTapSmartEntity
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

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Engine summary & Smart Entities Strip
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(engineSummaryBadge, systemImage: "text.viewfinder")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.68))
                        Spacer()
                        Text("\(Int(round(document.processingMilliseconds))) ms")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.42))
                    }

                    if !document.smartEntities.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(document.smartEntities) { entity in
                                    Button {
                                        onTapSmartEntity(entity)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: entity.kind.symbolName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(AlignTheme.studioAccent)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(entity.subtitle ?? entity.kind.badgeTitle)
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundColor(.white.opacity(0.55))
                                                Text(entity.displayLabel)
                                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                    .foregroundColor(.white)
                                                    .lineLimit(1)
                                            }
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(.white.opacity(0.50))
                                        }
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.white.opacity(0.08))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
                                                )
                                        )
                                    }
                                    .buttonStyle(.plain)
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
            .background(Color(white: 0.07).ignoresSafeArea())
            .navigationTitle("Văn bản trong ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                        .foregroundColor(.white)
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                TextShareActivityView(text: editableText)
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct TextShareActivityView: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
