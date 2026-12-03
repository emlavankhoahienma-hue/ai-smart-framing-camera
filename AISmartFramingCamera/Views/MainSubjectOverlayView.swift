//
//  MainSubjectOverlayView.swift
//  AISmartFramingCamera
//
//  Clean, optical-native yellow Main Subject tracking box & minimal borderless English status pill.
//  Zero gradients, zero colored borders on toast, zero "AI-ified" glow/radar clutter.
//

import SwiftUI

/// Isolated high-frequency view observing ONLY `MainSubjectOverlayState` so tracking updates
/// never trigger `CameraMainView` re-diffs.
public struct MainSubjectBoxOverlayView: View {
    @ObservedObject var state: MainSubjectOverlayState
    public let size: CGSize
    public let isHiddenByComposeV2: Bool

    // Optical camera-native solid yellow (restrained, crisp daylight legibility, zero neon glow)
    private let boxYellow = Color(red: 0.96, green: 0.82, blue: 0.14)

    public init(
        state: MainSubjectOverlayState,
        size: CGSize,
        isHiddenByComposeV2: Bool = false
    ) {
        self.state = state
        self.size = size
        self.isHiddenByComposeV2 = isHiddenByComposeV2
    }

    public var body: some View {
        if !isHiddenByComposeV2, state.isLocked, let normRect = state.normalizedRect {
            let screenRect = ARFramingOverlayView.convertBufferRectToScreen(normRect, in: size)
            let clampedW = max(28, min(size.width * 0.94, screenRect.width))
            let clampedH = max(28, min(size.height * 0.94, screenRect.height))
            let cx = max(clampedW * 0.5 + 2, min(size.width - clampedW * 0.5 - 2, screenRect.midX))
            let cy = max(clampedH * 0.5 + 2, min(size.height - clampedH * 0.5 - 2, screenRect.midY))

            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(boxYellow, lineWidth: 1.65)
                .frame(width: clampedW, height: clampedH)
                .shadow(color: Color.black.opacity(0.32), radius: 1.5, x: 0, y: 0.5)
                .position(x: cx, y: cy)
                .allowsHitTesting(false)
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.90), value: screenRect)
        }
    }
}

/// Clean English monochrome toast pill ("Main subject selected" / "Main subject cleared").
/// Strictly NO gradient, NO colored border, NO glow — pure matte frosted neutral pill.
public struct MainSubjectToastPill: View {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var body: some View {
        Text(message)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white.opacity(0.95))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.62))
                    )
            )
            .allowsHitTesting(false)
    }
}
