//
//  AIComposeV2OverlayView.swift
//  AISmartFramingCamera
//
//  Align Studio's Original "Optical Split-Frame Rangefinder" Overlay for AI Compose 2.
//  100% original Align hardware aesthetic (clean-ui-form-craft):
//    - ZERO chunky yellow YOLO boxes or corner labels covering the subject.
//    - ZERO top HUD pill competing with Flash / Pro / Horizon 360 badges.
//    - Leica-inspired Optical Brightline Crop Preview (subtle 40% outer matte mask + crisp 0.9pt white corners)
//      showing the exact finished telephoto shot BEFORE you even zoom.
//    - Align's Signature Split-Crosshair Optical Coupler: open hairline crosshair on target + 60/120fps crystal
//      diamond pip on subject focal point + whisper-thin micro sightline (replaces robotic pan/tilt text spam!).
//    - ONE single matte OLED black floating Director Dock at the bottom: 2–3 distinct focal/style shot chips,
//      calm 1-line editorial photography note, 1-tap focal-length glide button (`50mm · 2x`), and clean `×` close.
//

import SwiftUI
import UIKit

public struct AIComposeV2OverlayView: View {
    @ObservedObject var state: AIComposeV2OverlayState
    public let size: CGSize
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    public let onSelectPlan: (Int) -> Void
    public let onApplyZoom: (CGFloat) -> Void
    public let onClose: () -> Void

    // Align Studio signature muted champagne-gold ONLY for settled optical lock (95% monochrome otherwise)
    private let lockChampagne = Color(red: 0.93, green: 0.81, blue: 0.44)

    public init(
        state: AIComposeV2OverlayState,
        size: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat,
        onSelectPlan: @escaping (Int) -> Void,
        onApplyZoom: @escaping (CGFloat) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.state = state
        self.size = size
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.onSelectPlan = onSelectPlan
        self.onApplyZoom = onApplyZoom
        self.onClose = onClose
    }

    public var body: some View {
        if state.isActive {
            let isAligned = state.coaching?.isAligned ?? false
            let isReady = state.phase == .ready || (state.coaching?.isReadyToCapture ?? false)
            let isSettled = isAligned || isReady

            ZStack {
                if let plan = state.activePlan {
                    let showCropPreview = !state.hasAppliedRecommendedZoom
                        && (state.coaching?.needsZoomAction ?? false)
                        && plan.idealCropRect.width < 0.93
                    let cropScreenRect: CGRect = showCropPreview
                        ? ARFramingOverlayView.convertBufferRectToScreen(plan.idealCropRect, in: size)
                        : CGRect(origin: .zero, size: size)
                    let activeFrame = sanitizedFrameRect(cropScreenRect, within: size)

                    // 1. Leica-Style Brightline Crop Preview Mask (ONLY when shot previews a tighter focal length)
                    if showCropPreview {
                        OpticalBrightlineCropMask(
                            cropRect: activeFrame,
                            containerSize: size,
                            accentColor: isSettled ? lockChampagne : .white
                        )
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.24), value: activeFrame)
                    }

                    // 2. Whisper-Thin Precision Composition Guideline (Rendered INSIDE the Active Frame!)
                    if plan.guideline.isVisible {
                        ExpandedViewfinderGuidelineOverlayView(
                            guideline: plan.guideline,
                            orientation: plan.orientation,
                            size: activeFrame.size,
                            accentColor: isSettled ? lockChampagne : .white,
                            lineOpacity: isSettled ? 0.56 : 0.30,
                            lineWidth: isSettled ? 0.85 : 0.72
                        )
                        .frame(width: activeFrame.width, height: activeFrame.height)
                        .position(x: activeFrame.midX, y: activeFrame.midY)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.22), value: plan.id)
                        .animation(.easeInOut(duration: 0.22), value: isSettled)
                    }

                    // 3. Align Studio Signature Split-Crosshair Optical Coupler (60/120fps, Zero Text Spam)
                    if let coaching = state.coaching {
                        let targetScreen = CGPoint(
                            x: activeFrame.minX + plan.targetAnchor.x * activeFrame.width,
                            y: activeFrame.minY + plan.targetAnchor.y * activeFrame.height
                        )
                        let rawSubjectScreen = ARFramingOverlayView.convertBufferPointToScreen(
                            coaching.liveSubjectAnchor,
                            in: size
                        )
                        let cushionedSubjectScreen = MagneticReticleWell.evaluatePoint(
                            rawTarget: rawSubjectScreen,
                            screenCenter: targetScreen,
                            outwardSpeedPtsPerSec: 0
                        )
                        SplitCrosshairCouplerView(
                            targetPoint: targetScreen,
                            subjectPoint: cushionedSubjectScreen,
                            isSettled: isSettled,
                            lockColor: lockChampagne
                        )
                        .allowsHitTesting(false)
                    }
                }

                // 4. Single Quiet Floating Director Dock (Bottom ONLY — Zero Top HUD Overlap)
                VStack {
                    Spacer()
                    if state.phase == .analyzing {
                        analyzingCapsule
                            .padding(.bottom, max(58, bottomInset + 46))
                    } else if let plan = state.activePlan, let coaching = state.coaching {
                        directorDock(activePlan: plan, coaching: coaching, isReady: isReady, isSettled: isSettled)
                            .padding(.horizontal, 14)
                            .padding(.bottom, max(52, bottomInset + 40))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: state.phase)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    // MARK: - Quiet Analyzing Capsule

    private var analyzingCapsule: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(0.66)
                .frame(width: 13, height: 13)

            Text("Đang dựng khung…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(Color.black.opacity(0.72)))
        )
        .transition(.opacity)
    }

    // MARK: - Unified Align Director Dock (2-Row Pure Monochrome OLED Card, Zero Colored Borders)

    private func directorDock(
        activePlan: AIComposeV2Plan,
        coaching: AIComposeV2CoachingUpdate,
        isReady: Bool,
        isSettled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Direct Multi-Shot Switcher (Contrasting Focal Lengths & Structures) + Exit Button
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(state.plans.enumerated()), id: \.element.id) { index, plan in
                            let selected = (index == state.activePlanIndex)
                            Button {
                                guard !selected else { return }
                                UISelectionFeedbackGenerator().selectionChanged()
                                onSelectPlan(index)
                            } label: {
                                Text(plan.styleTagVietnamese)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundColor(selected ? .black : .white.opacity(0.78))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(selected ? Color.white : Color.white.opacity(0.11))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.76))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.10)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng AI Compose 2")
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            // Row 2: Calm Editorial Insight + Optional 1-Tap Optical Focal-Length Glide Button
            HStack(spacing: 10) {
                Circle()
                    .fill(isSettled ? lockChampagne : Color.white.opacity(0.72))
                    .frame(width: 5.5, height: 5.5)

                Text(coaching.instruction)
                    .font(.system(size: 12.5, weight: isReady ? .semibold : .regular))
                    .foregroundColor(.white.opacity(isReady ? 0.98 : 0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if coaching.needsZoomAction && !state.hasAppliedRecommendedZoom {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onApplyZoom(activePlan.recommendedZoom)
                    } label: {
                        Text(AIComposeV2FocalOptics.compactFocalChip(activePlan.recommendedZoom))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.black)
                            .lineLimit(1)
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.white)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.76))
                )
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func sanitizedFrameRect(_ rect: CGRect, within bounds: CGSize) -> CGRect {
        let w = max(60, min(bounds.width, rect.width))
        let h = max(60, min(bounds.height, rect.height))
        let x = max(0, min(bounds.width - w, rect.minX))
        let y = max(0, min(bounds.height - h, rect.minY))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: - Leica-Inspired Optical Brightline Crop Preview Mask

private struct OpticalBrightlineCropMask: View {
    let cropRect: CGRect
    let containerSize: CGSize
    let accentColor: Color

    var body: some View {
        ZStack {
            // Subtle matte outer dimming via even-odd path cutout
            Path { path in
                path.addRect(CGRect(origin: .zero, size: containerSize))
                path.addRoundedRect(in: cropRect, cornerSize: CGSize(width: 4, height: 4))
            }
            .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))

            // Razor-thin optical brightline corner arms
            Path { path in
                let arm: CGFloat = min(16, min(cropRect.width, cropRect.height) * 0.14)
                let minX = cropRect.minX
                let maxX = cropRect.maxX
                let minY = cropRect.minY
                let maxY = cropRect.maxY

                // Top-left
                path.move(to: CGPoint(x: minX, y: minY + arm))
                path.addLine(to: CGPoint(x: minX, y: minY))
                path.addLine(to: CGPoint(x: minX + arm, y: minY))
                // Top-right
                path.move(to: CGPoint(x: maxX - arm, y: minY))
                path.addLine(to: CGPoint(x: maxX, y: minY))
                path.addLine(to: CGPoint(x: maxX, y: minY + arm))
                // Bottom-right
                path.move(to: CGPoint(x: maxX, y: maxY - arm))
                path.addLine(to: CGPoint(x: maxX, y: maxY))
                path.addLine(to: CGPoint(x: maxX - arm, y: maxY))
                // Bottom-left
                path.move(to: CGPoint(x: minX + arm, y: maxY))
                path.addLine(to: CGPoint(x: minX, y: maxY))
                path.addLine(to: CGPoint(x: minX, y: maxY - arm))
            }
            .stroke(accentColor.opacity(0.86), style: StrokeStyle(lineWidth: 1.0, lineCap: .square, lineJoin: .miter))
        }
    }
}

// MARK: - Align Studio Signature Split-Crosshair Optical Coupler (60/120fps)

private struct SplitCrosshairCouplerView: View {
    let targetPoint: CGPoint
    let subjectPoint: CGPoint
    let isSettled: Bool
    let lockColor: Color

    var body: some View {
        let dist = hypot(targetPoint.x - subjectPoint.x, targetPoint.y - subjectPoint.y)
        let activeTint: Color = isSettled ? lockColor : .white

        ZStack {
            // Whisper-thin dashed sightline connecting Subject Diamond -> Target Crosshair ONLY while unaligned
            if dist > 14 && !isSettled {
                Path { path in
                    let dx = targetPoint.x - subjectPoint.x
                    let dy = targetPoint.y - subjectPoint.y
                    let ux = dx / dist
                    let uy = dy / dist
                    let p0 = CGPoint(x: subjectPoint.x + ux * 6.5, y: subjectPoint.y + uy * 6.5)
                    let p1 = CGPoint(x: targetPoint.x - ux * 10.5, y: targetPoint.y - uy * 10.5)
                    path.move(to: p0)
                    path.addLine(to: p1)
                }
                .stroke(
                    Color.white.opacity(min(0.46, Double(dist / 90.0) * 0.46)),
                    style: StrokeStyle(lineWidth: 0.8, lineCap: .round, dash: [3.0, 3.5])
                )
            }

            // Target Open Hairline Crosshair (4 crisp cardinal ticks with open optical center aperture)
            Path { path in
                let gap: CGFloat = isSettled ? 4.2 : 5.2
                let arm: CGFloat = isSettled ? 4.4 : 5.2
                // Top
                path.move(to: CGPoint(x: targetPoint.x, y: targetPoint.y - gap - arm))
                path.addLine(to: CGPoint(x: targetPoint.x, y: targetPoint.y - gap))
                // Bottom
                path.move(to: CGPoint(x: targetPoint.x, y: targetPoint.y + gap))
                path.addLine(to: CGPoint(x: targetPoint.x, y: targetPoint.y + gap + arm))
                // Left
                path.move(to: CGPoint(x: targetPoint.x - gap - arm, y: targetPoint.y))
                path.addLine(to: CGPoint(x: targetPoint.x - gap, y: targetPoint.y))
                // Right
                path.move(to: CGPoint(x: targetPoint.x + gap, y: targetPoint.y))
                path.addLine(to: CGPoint(x: targetPoint.x + gap + arm, y: targetPoint.y))
            }
            .stroke(activeTint.opacity(isSettled ? 0.96 : 0.88), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
            .shadow(color: Color.black.opacity(0.45), radius: 1.5, y: 0.4)
            .animation(.easeOut(duration: 0.14), value: isSettled)

            // Live 60/120fps Subject Focal Diamond (Align Crystal Pip — Zero Spring Stutter)
            Rectangle()
                .fill(activeTint.opacity(isSettled ? 0.98 : 0.92))
                .frame(width: isSettled ? 4.8 : 5.4, height: isSettled ? 4.8 : 5.4)
                .rotationEffect(.degrees(45))
                .shadow(color: Color.black.opacity(0.48), radius: 1.5, y: 0.4)
                .position(isSettled ? targetPoint : subjectPoint)
                .transaction { $0.animation = nil }
        }
    }
}
