//
//  PhotoAIBrushEditOverlayView.swift
//  AISmartFramingCamera
//
//  Interactive Darkroom AI Brush/Eraser touch mask painter (1:1 image-fitted coordinate space)
//  and 60 FPS CADisplayLink Monochrome Dust-to-Focus Dissolve overlay backed by
//  NativeAISharpenCore.cpp (`nas_mask_dust_*`).
//
//  Design: pure neutral monochrome (zero neon/purple/rainbow AI glow, zero GPU shaders).
//

import SwiftUI
import UIKit
import QuartzCore

// MARK: - Interactive Brush & Eraser Mask Overlay (Fitted Pixel-Exact Over Hero Photo)

public struct PhotoAIBrushEditOverlayView: View {
    public let imageSize: CGSize
    @Binding public var strokes: [PhotoAIBrushStroke]
    public let isEraser: Bool
    public let normalizedRadius: CGFloat
    public let isShowingSizeGuide: Bool
    public let isInteractionEnabled: Bool

    @State private var activeStroke: PhotoAIBrushStroke? = nil
    @State private var activeTouchPointInFit: CGPoint? = nil

    public init(
        imageSize: CGSize,
        strokes: Binding<[PhotoAIBrushStroke]>,
        isEraser: Bool,
        normalizedRadius: CGFloat,
        isShowingSizeGuide: Bool = false,
        isInteractionEnabled: Bool = true
    ) {
        self.imageSize = imageSize
        self._strokes = strokes
        self.isEraser = isEraser
        self.normalizedRadius = normalizedRadius
        self.isShowingSizeGuide = isShowingSizeGuide
        self.isInteractionEnabled = isInteractionEnabled
    }

    public static func fittedImageRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 1, imageSize.height > 1,
              containerSize.width > 1, containerSize.height > 1 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imgAspect = imageSize.width / imageSize.height
        let boxAspect = containerSize.width / containerSize.height
        let drawW: CGFloat
        let drawH: CGFloat
        if imgAspect > boxAspect {
            drawW = containerSize.width
            drawH = containerSize.width / imgAspect
        } else {
            drawH = containerSize.height
            drawW = containerSize.height * imgAspect
        }
        return CGRect(
            x: (containerSize.width - drawW) * 0.5,
            y: (containerSize.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let fitRect = Self.fittedImageRect(imageSize: imageSize, in: geo.size)
            let shortSide = max(1, min(fitRect.width, fitRect.height))
            let brushDiameter = max(6.0, normalizedRadius * 2.0 * shortSide)

            ZStack(alignment: .topLeading) {
                // Uniform translucent monochrome frost mask (non-stacking alpha via drawLayer + clear eraser)
                Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, _ in
                    let allStrokes: [PhotoAIBrushStroke] = activeStroke.map { strokes + [$0] } ?? strokes
                    guard !allStrokes.isEmpty else { return }

                    ctx.clip(to: Path(fitRect))
                    ctx.opacity = 0.44
                    ctx.drawLayer { layerCtx in
                        for stroke in allStrokes where !stroke.points.isEmpty {
                            let diameter = max(5.0, stroke.normalizedRadius * 2.0 * shortSide)
                            layerCtx.blendMode = stroke.isEraser ? .clear : .normal
                            let style = StrokeStyle(lineWidth: diameter, lineCap: .round, lineJoin: .round)

                            if stroke.points.count == 1 {
                                let p = CGPoint(
                                    x: fitRect.minX + stroke.points[0].x * fitRect.width,
                                    y: fitRect.minY + stroke.points[0].y * fitRect.height
                                )
                                let r = diameter * 0.5
                                layerCtx.fill(
                                    Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: diameter, height: diameter)),
                                    with: .color(.white)
                                )
                            } else {
                                var path = Path()
                                let p0 = CGPoint(
                                    x: fitRect.minX + stroke.points[0].x * fitRect.width,
                                    y: fitRect.minY + stroke.points[0].y * fitRect.height
                                )
                                path.move(to: p0)
                                for i in 1..<stroke.points.count {
                                    let prev = CGPoint(
                                        x: fitRect.minX + stroke.points[i - 1].x * fitRect.width,
                                        y: fitRect.minY + stroke.points[i - 1].y * fitRect.height
                                    )
                                    let curr = CGPoint(
                                        x: fitRect.minX + stroke.points[i].x * fitRect.width,
                                        y: fitRect.minY + stroke.points[i].y * fitRect.height
                                    )
                                    let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                                    path.addQuadCurve(to: mid, control: prev)
                                }
                                if let lastPt = stroke.points.last {
                                    path.addLine(to: CGPoint(
                                        x: fitRect.minX + lastPt.x * fitRect.width,
                                        y: fitRect.minY + lastPt.y * fitRect.height
                                    ))
                                }
                                layerCtx.stroke(path, with: .color(.white), style: style)
                            }
                        }
                    }
                }
                .allowsHitTesting(false)

                // Live brush reticle ring while actively painting
                if let pt = activeTouchPointInFit {
                    Circle()
                        .stroke(
                            Color.white.opacity(isEraser ? 0.92 : 0.85),
                            style: StrokeStyle(
                                lineWidth: 1.35,
                                dash: isEraser ? [4, 3] : []
                            )
                        )
                        .frame(width: brushDiameter, height: brushDiameter)
                        .position(x: fitRect.minX + pt.x, y: fitRect.minY + pt.y)
                        .allowsHitTesting(false)
                }

                // Live center brush-size preview ring while adjusting the size slider
                if isShowingSizeGuide {
                    Circle()
                        .fill(Color.white.opacity(0.24))
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.88), lineWidth: 1.35)
                        )
                        .frame(width: brushDiameter, height: brushDiameter)
                        .position(x: fitRect.midX, y: fitRect.midY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard isInteractionEnabled else { return }
                        if activeStroke == nil {
                            guard fitRect.insetBy(dx: -12, dy: -12).contains(value.startLocation) else {
                                return
                            }
                            let normStart = normalizedPoint(value.location, in: fitRect)
                            activeStroke = PhotoAIBrushStroke(
                                points: [normStart],
                                normalizedRadius: normalizedRadius,
                                isEraser: isEraser
                            )
                            activeTouchPointInFit = CGPoint(
                                x: normStart.x * fitRect.width,
                                y: normStart.y * fitRect.height
                            )
                        } else if var current = activeStroke {
                            let normPt = normalizedPoint(value.location, in: fitRect)
                            if let last = current.points.last {
                                let d = hypot(normPt.x - last.x, normPt.y - last.y)
                                if d >= 0.0025 {
                                    current.points.append(normPt)
                                    activeStroke = current
                                }
                            } else {
                                current.points.append(normPt)
                                activeStroke = current
                            }
                            activeTouchPointInFit = CGPoint(
                                x: normPt.x * fitRect.width,
                                y: normPt.y * fitRect.height
                            )
                        }
                    }
                    .onEnded { _ in
                        if let finished = activeStroke, !finished.points.isEmpty {
                            strokes.append(finished)
                        }
                        activeStroke = nil
                        activeTouchPointInFit = nil
                    }
            )
            .allowsHitTesting(isInteractionEnabled)
        }
    }

    private func normalizedPoint(_ location: CGPoint, in fitRect: CGRect) -> CGPoint {
        let nx = min(1.0, max(0.0, (location.x - fitRect.minX) / max(1, fitRect.width)))
        let ny = min(1.0, max(0.0, (location.y - fitRect.minY) / max(1, fitRect.height)))
        return CGPoint(x: nx, y: ny)
    }
}

// MARK: - 60 FPS C++20 Monochrome Dust-to-Focus Dissolve Overlay (`nas_mask_dust_*`)

public struct MaskDustRevealView: UIViewRepresentable {
    public let originalImage: CGImage
    public let maskAlpha: Data
    public let maskWidth: Int
    public let maskHeight: Int
    public let targetEditedImage: CGImage?
    public let resolveDuration: CFTimeInterval
    public let onResolveCompleted: () -> Void

    public init(
        originalImage: CGImage,
        maskAlpha: Data,
        maskWidth: Int,
        maskHeight: Int,
        targetEditedImage: CGImage?,
        resolveDuration: CFTimeInterval = 0.85,
        onResolveCompleted: @escaping () -> Void
    ) {
        self.originalImage = originalImage
        self.maskAlpha = maskAlpha
        self.maskWidth = maskWidth
        self.maskHeight = maskHeight
        self.targetEditedImage = targetEditedImage
        self.resolveDuration = resolveDuration
        self.onResolveCompleted = onResolveCompleted
    }

    public func makeUIView(context: Context) -> MaskDustCanvasUIView {
        let view = MaskDustCanvasUIView()
        view.startWaiting(
            original: originalImage,
            maskAlpha: maskAlpha,
            maskWidth: maskWidth,
            maskHeight: maskHeight,
            resolveDuration: resolveDuration,
            onResolveCompleted: onResolveCompleted
        )
        if let target = targetEditedImage {
            view.triggerResolve(with: target)
        }
        return view
    }

    public func updateUIView(_ uiView: MaskDustCanvasUIView, context: Context) {
        if let target = targetEditedImage {
            uiView.triggerResolve(with: target)
        }
    }

    public static func dismantleUIView(_ uiView: MaskDustCanvasUIView, coordinator: ()) {
        uiView.stopAndRelease()
    }
}

public final class MaskDustCanvasUIView: UIView {
    private let imageView = UIImageView()
    private var dustSession: NativeMaskDustSession?
    private var displayLink: CADisplayLink?
    private var waitingStartTimestamp: CFTimeInterval = 0
    private var resolveStartTimestamp: CFTimeInterval = 0
    private var resolveDuration: CFTimeInterval = 0.85
    private var isResolving: Bool = false
    private var pendingTargetImage: CGImage? = nil
    private var hasReceivedTarget: Bool = false
    private var isStopped: Bool = false
    private var didInvokeCompletion: Bool = false
    private var onResolveCompleted: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configureView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureView()
    }

    private func configureView() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true

        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        imageView.isOpaque = false
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if imageView.frame != bounds {
            imageView.frame = bounds
        }
    }

    public func startWaiting(
        original: CGImage,
        maskAlpha: Data,
        maskWidth: Int,
        maskHeight: Int,
        resolveDuration: CFTimeInterval,
        onResolveCompleted: @escaping () -> Void
    ) {
        isStopped = false
        didInvokeCompletion = false
        isResolving = false
        hasReceivedTarget = false
        pendingTargetImage = nil
        waitingStartTimestamp = 0
        resolveStartTimestamp = 0
        self.resolveDuration = max(0.35, resolveDuration)
        self.onResolveCompleted = onResolveCompleted
        imageView.image = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let session = NativeMaskDustSession(
                original: original,
                maskAlpha: maskAlpha,
                maskWidth: maskWidth,
                maskHeight: maskHeight,
                maxProxySide: 1080
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isStopped else {
                    session?.invalidate()
                    return
                }
                guard let session else {
                    if let pending = self.pendingTargetImage {
                        self.imageView.image = UIImage(cgImage: pending)
                        self.finishIfNeeded()
                    }
                    return
                }
                self.dustSession = session
                if let pending = self.pendingTargetImage {
                    self.pendingTargetImage = nil
                    if session.setTargetEditedImage(pending) {
                        self.isResolving = true
                        self.resolveStartTimestamp = 0
                    } else {
                        self.imageView.image = UIImage(cgImage: pending)
                        self.finishIfNeeded()
                        return
                    }
                }

                let link = CADisplayLink(target: self, selector: #selector(self.handleTick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                self.displayLink = link
            }
        }
    }

    public func triggerResolve(with editedImage: CGImage) {
        guard !isStopped, !hasReceivedTarget else { return }
        hasReceivedTarget = true
        guard let session = dustSession else {
            pendingTargetImage = editedImage
            return
        }
        if session.setTargetEditedImage(editedImage) {
            isResolving = true
            resolveStartTimestamp = 0
        } else {
            imageView.image = UIImage(cgImage: editedImage)
            stopDisplayLinkAndFreeNativeMemory()
            finishIfNeeded()
        }
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard !isStopped, let session = dustSession else {
            stopAndRelease()
            return
        }

        if waitingStartTimestamp <= 0 {
            waitingStartTimestamp = link.timestamp
        }
        let timeSec = Float(max(0.0, link.timestamp - waitingStartTimestamp))

        if !isResolving {
            if let frameCG = session.renderWaitingFrame(timeSec: timeSec) {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageView.image = UIImage(cgImage: frameCG)
                CATransaction.commit()
            }
            return
        }

        if resolveStartTimestamp <= 0 {
            resolveStartTimestamp = link.timestamp
        }
        let resolveElapsed = link.timestamp - resolveStartTimestamp
        let progress = Float(min(1.0, max(0.0, resolveElapsed / resolveDuration)))

        if let frameCG = session.renderResolveFrame(progress: progress, timeSec: timeSec) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageView.image = UIImage(cgImage: frameCG)
            CATransaction.commit()
        }

        if progress >= 1.0 {
            stopDisplayLinkAndFreeNativeMemory()
            finishIfNeeded()
        }
    }

    private func finishIfNeeded() {
        guard !didInvokeCompletion else { return }
        didInvokeCompletion = true
        let cb = onResolveCompleted
        onResolveCompleted = nil
        cb?()
    }

    private func stopDisplayLinkAndFreeNativeMemory() {
        displayLink?.invalidate()
        displayLink = nil
        dustSession?.invalidate()
        dustSession = nil
    }

    public func stopAndRelease() {
        isStopped = true
        onResolveCompleted = nil
        pendingTargetImage = nil
        stopDisplayLinkAndFreeNativeMemory()
        imageView.image = nil
    }

    deinit {
        stopDisplayLinkAndFreeNativeMemory()
    }
}
