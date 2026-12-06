//
//  OpticalSharpenRevealView.swift
//  AISmartFramingCamera
//
//  Zero-SwiftUI-invalidation 60 FPS CADisplayLink + CALayer compositor driven by
//  NativeAISharpenCore.cpp (`nas_reveal_*`).
//
//  Renders an organic, pure monochrome optical edge-priority crystallization reveal
//  (ZERO rainbow/colored gradients, ZERO GPU shaders, bounded <= ~10MB RAM freed on completion).
//

import SwiftUI
import UIKit
import QuartzCore

public struct OpticalSharpenRevealView: UIViewRepresentable {
    public let originalImage: CGImage
    public let sharpenedImage: CGImage
    public let focalPoint: CGPoint
    public let duration: CFTimeInterval
    public let onCompleted: () -> Void

    public init(
        originalImage: CGImage,
        sharpenedImage: CGImage,
        focalPoint: CGPoint = CGPoint(x: 0.5, y: 0.45),
        duration: CFTimeInterval = 0.68,
        onCompleted: @escaping () -> Void
    ) {
        self.originalImage = originalImage
        self.sharpenedImage = sharpenedImage
        self.focalPoint = focalPoint
        self.duration = duration
        self.onCompleted = onCompleted
    }

    public func makeUIView(context: Context) -> OpticalRevealCanvasUIView {
        let view = OpticalRevealCanvasUIView()
        view.startReveal(
            original: originalImage,
            sharpened: sharpenedImage,
            focalPoint: focalPoint,
            duration: duration,
            onCompleted: onCompleted
        )
        return view
    }

    public func updateUIView(_ uiView: OpticalRevealCanvasUIView, context: Context) {
        // Reveal runs strictly once per lifecycle via CADisplayLink; avoid restarting on parent SwiftUI re-renders.
    }

    public static func dismantleUIView(_ uiView: OpticalRevealCanvasUIView, coordinator: ()) {
        uiView.stopAndRelease()
    }
}

public final class OpticalRevealCanvasUIView: UIView {
    private var revealSession: NativeOpticalRevealSession?
    private var displayLink: CADisplayLink?
    private var startTimestamp: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.68
    private var onCompleted: (() -> Void)?
    private var hasStarted: Bool = false
    private var isStopped: Bool = false
    private var didInvokeCompletion: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configureLayer()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        layer.contentsGravity = .resizeAspect
        layer.contentsScale = UIScreen.main.scale
    }

    public func startReveal(
        original: CGImage,
        sharpened: CGImage,
        focalPoint: CGPoint,
        duration: CFTimeInterval,
        onCompleted: @escaping () -> Void
    ) {
        guard !hasStarted else { return }
        hasStarted = true
        isStopped = false
        didInvokeCompletion = false
        self.duration = max(0.28, duration)
        self.onCompleted = onCompleted

        // Show original immediately so there is zero frame flash while C++20 builds the contour field (~4-6ms)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = original
        CATransaction.commit()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let session = NativeOpticalRevealSession(
                original: original,
                sharpened: sharpened,
                focalPoint: focalPoint,
                maxProxySide: 1080
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isStopped else {
                    session?.invalidate()
                    return
                }
                guard let session else {
                    // Graceful fallback if session creation fails
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.layer.contents = sharpened
                    CATransaction.commit()
                    self.finishIfNeeded()
                    return
                }

                self.revealSession = session
                self.startTimestamp = 0

                let link = CADisplayLink(target: self, selector: #selector(self.handleDisplayLinkTick(_:)))
                // Cap at 60 FPS for silky optical motion with minimal CPU/battery on ProMotion displays
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                self.displayLink = link
            }
        }
    }

    @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard !isStopped, let session = revealSession else {
            stopAndRelease()
            return
        }

        if startTimestamp <= 0 {
            startTimestamp = link.timestamp
        }

        let elapsed = link.timestamp - startTimestamp
        let progress = Float(min(1.0, max(0.0, elapsed / duration)))

        if let frameCG = session.renderFrame(progress: progress) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = frameCG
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
        let callback = onCompleted
        onCompleted = nil
        callback?()
    }

    private func stopDisplayLinkAndFreeNativeMemory() {
        displayLink?.invalidate()
        displayLink = nil
        revealSession?.invalidate()
        revealSession = nil
    }

    public func stopAndRelease() {
        isStopped = true
        onCompleted = nil
        stopDisplayLinkAndFreeNativeMemory()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = nil
        CATransaction.commit()
    }

    deinit {
        stopDisplayLinkAndFreeNativeMemory()
    }
}
