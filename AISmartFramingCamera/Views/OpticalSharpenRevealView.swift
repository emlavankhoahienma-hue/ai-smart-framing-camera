//
//  OpticalSharpenRevealView.swift
//  AISmartFramingCamera
//
//  Zero-SwiftUI-invalidation 60 FPS CADisplayLink + UIImageView compositor driven by
//  NativeAISharpenCore.cpp (`nas_reveal_*`).
//
//  Renders a crisp, pure monochrome optical glass focus-plane reveal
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
        duration: CFTimeInterval = 0.95,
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
    private let imageView = UIImageView()
    private var revealSession: NativeOpticalRevealSession?
    private var displayLink: CADisplayLink?
    private var startTimestamp: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.95
    private var onCompleted: (() -> Void)?
    private var hasStarted: Bool = false
    private var isStopped: Bool = false
    private var didInvokeCompletion: Bool = false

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
        self.duration = max(0.35, duration)
        self.onCompleted = onCompleted

        // Underlying SwiftUI Image already displays the original photo seamlessly while C++20
        // builds the 1080px optical contour field off the main thread (~6-12ms, avoids uploading 48MP).
        imageView.image = nil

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
                    self.imageView.image = UIImage(cgImage: sharpened)
                    self.finishIfNeeded()
                    return
                }

                self.revealSession = session
                self.startTimestamp = 0

                let link = CADisplayLink(target: self, selector: #selector(self.handleDisplayLinkTick(_:)))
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
        imageView.image = nil
    }

    deinit {
        stopDisplayLinkAndFreeNativeMemory()
    }
}
