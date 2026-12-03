//
//  AIComposeV2OverlayView.swift
//  AISmartFramingCamera
//
//  Ultra-clean, simplified live composition guidance overlay for AI Compose 2 (Beta).
//  Follows clean-ui-form-craft strictly:
//  - Renders the chosen composition guideline directly over the viewfinder (warm amber -> calm green when ready).
//  - Clean yellow tracked subject box with compact corner object label (zero neon glow / radar clutter).
//  - Subtle target anchor ring on the chosen guideline.
//  - ONLY 2 compact matte monochrome HUD elements (no multi-row cluttered bars, no full-screen flashing borders):
//      1) Top minimal capsule: active guideline name (tap to cycle alternative #2/#3) + compact `x` close button.
//      2) Bottom single dark frosted capsule: concise Vietnamese action coaching + optional 1-tap `Zoom` pill.
//

import SwiftUI
import UIKit

public struct AIComposeV2OverlayView: View {
    @ObservedObject var state: AIComposeV2OverlayState
    public let size: CGSize
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    public let onCycleAlternative: () -> Void
    public let onApplyZoom: (CGFloat) -> Void
    public let onClose: () -> Void

    private let guideYellow = Color(red: 0.96, green: 0.82, blue: 0.14)
    private let readyGreen = AlignTheme.studioPositive

    public init(
        state: AIComposeV2OverlayState,
        size: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat,
        onCycleAlternative: @escaping () -> Void,
        onApplyZoom: @escaping (CGFloat) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.state = state
        self.size = size
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.onCycleAlternative = onCycleAlternative
        self.onApplyZoom = onApplyZoom
        self.onClose = onClose
    }

    public var body: some View {
        if state.isActive {
            let isAligned = state.coaching?.isAligned ?? false
            let isReady = state.phase == .ready || (state.coaching?.isReadyToCapture ?? false)
            let activeColor = (isAligned || isReady) ? readyGreen : guideYellow

            ZStack {
                // 1. Active Chosen Composition Guideline (rendered directly over scene)
                if let plan = state.activePlan, plan.guideline.isVisible {
                    ExpandedViewfinderGuidelineOverlayView(
                        guideline: plan.guideline,
                        orientation: plan.orientation,
                        size: size,
                        accentColor: activeColor,
                        lineOpacity: (isAligned || isReady) ? 0.78 : 0.62,
                        lineWidth: (isAligned || isReady) ? 1.25 : 1.05
                    )
                    .animation(.easeInOut(duration: 0.22), value: isAligned)
                    .animation(.easeInOut(duration: 0.22), value: plan.id)
                }

                // 2. Clean Yellow Tracked Subject Box + Minimal Corner Label
                if let plan = state.activePlan, let normRect = state.trackedSubjectRect {
                    let screenRect = ARFramingOverlayView.convertBufferRectToScreen(normRect, in: size)
                    let clampedW = max(30, min(size.width * 0.94, screenRect.width))
                    let clampedH = max(30, min(size.height * 0.94, screenRect.height))
                    let cx = max(clampedW * 0.5 + 2, min(size.width - clampedW * 0.5 - 2, screenRect.midX))
                    let cy = max(clampedH * 0.5 + 2, min(size.height - clampedH * 0.5 - 2, screenRect.midY))

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(activeColor, lineWidth: 1.6)
                            .frame(width: clampedW, height: clampedH)
                            .shadow(color: Color.black.opacity(0.32), radius: 1.5, x: 0, y: 0.5)

                        Text(plan.subject.displayNameVietnamese)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.black.opacity(0.92))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(activeColor)
                            )
                            .offset(x: 4, y: -20)
                    }
                    .position(x: cx, y: cy)
                    .allowsHitTesting(false)
                    .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.90), value: screenRect)
                }

                // 3. Subtle Target Anchor Ring on Chosen Guideline
                if let plan = state.activePlan {
                    let anchorScreen = ARFramingOverlayView.convertBufferPointToScreen(plan.targetAnchor, in: size)
                    ZStack {
                        Circle()
                            .stroke(Color.black.opacity(0.32), lineWidth: 2.8)
                            .frame(width: 15, height: 15)
                        Circle()
                            .stroke(activeColor, lineWidth: 1.7)
                            .frame(width: 15, height: 15)
                        Circle()
                            .fill(isAligned ? readyGreen : activeColor.opacity(0.9))
                            .frame(width: isAligned ? 7 : 4, height: isAligned ? 7 : 4)
                    }
                    .position(x: anchorScreen.x, y: anchorScreen.y)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.20), value: isAligned)
                    .animation(.spring(response: 0.26, dampingFraction: 0.85), value: anchorScreen)
                }

                // 4. Single Minimal Top Pill (Guideline Title + Optional Cycle + Close)
                VStack {
                    topStatusPill(isReady: isReady)
                        .padding(.top, max(12, topInset))
                    Spacer()
                }

                // 5. Single Minimal Bottom Coaching Pill (Concise Vietnamese Guidance + Optional Zoom Action)
                if state.phase == .guiding || state.phase == .ready,
                   let coaching = state.coaching {
                    VStack {
                        Spacer()
                        bottomCoachingPill(coaching: coaching, isReady: isReady)
                            .padding(.horizontal, 16)
                            .padding(.bottom, max(56, bottomInset + 44))
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    // MARK: - Top Monochrome Capsule (Zero Borders, Zero Gradients)

    @ViewBuilder
    private func topStatusPill(isReady: Bool) -> some View {
        if state.phase == .analyzing {
            HStack(spacing: 7) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(0.66)
                    .frame(width: 13, height: 13)

                Text("Đang phân tích…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.94))
                    .lineLimit(1)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background(pillBackground)
            .transition(.opacity)
        } else if let plan = state.activePlan {
            HStack(spacing: 8) {
                Button {
                    if state.plans.count > 1 {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onCycleAlternative()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isReady ? readyGreen : guideYellow)
                            .frame(width: 6.5, height: 6.5)

                        Text(plan.guideline.englishName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.96))
                            .lineLimit(1)

                        if state.plans.count > 1 {
                            Text("\(state.activePlanIndex + 1)/\(state.plans.count)")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.52))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 0.7, height: 12)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.76))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng AI Compose 2")
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .padding(.vertical, 5)
            .background(pillBackground)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    // MARK: - Bottom Concise Coaching Pill (Zero Clutter, Max 2 Short Lines)

    private func bottomCoachingPill(coaching: AIComposeV2CoachingUpdate, isReady: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isReady ? readyGreen : guideYellow)
                .frame(width: 7, height: 7)

            Text(coaching.instruction)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.95))
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if coaching.needsZoomAction && !state.hasAppliedRecommendedZoom {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onApplyZoom(coaching.recommendedZoom)
                } label: {
                    Text(String(format: "%.1fx", Double(coaching.recommendedZoom)))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.62))
                )
        )
        .animation(.easeOut(duration: 0.16), value: coaching.instruction)
    }

    private var pillBackground: some View {
        Capsule(style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                Capsule(style: .continuous)
                    .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.60))
            )
    }
}
