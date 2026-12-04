//
//  AIComposeV2OverlayView.swift
//  AISmartFramingCamera
//
//  Align Studio's Next-Gen Unobstructed Full-Screen 3D Optical Director HUD for AI Compose 2.
//  100% original Align Studio hardware aesthetic (`clean-ui-form-craft`):
//    - 100% UNOBSTRUCTED FULL-SCREEN VIEWFINDER: ZERO dark crop box blocking the middle of the screen!
//    - Full-screen whisper-thin composition guidelines (`0.72pt` white -> champagne-gold on lock).
//    - Fixed Screen-Center 4-Corner Align Aperture Bracket + 120Hz 3D World-Locked Crystal Aim Diamond:
//      simply glide the center aperture onto the world-locked diamond — it stays anchored in 3D space
//      and NEVER runs away as you approach it.
//    - Quiet edge chevron ONLY if you rotate the 3D aim point off-screen; micro horizon balance tick
//      ONLY when tilted > 3.5 deg on horizon-sensitive shots.
//    - Single matte OLED black Director Dock at the bottom (zero top HUD overlap): 3 contrasting shot
//      chips + optional circular 0–100 Live Score Badge + calm 1-line Vietnamese editorial note +
//      1-tap focal-length glide pill (`50mm · 2x`) + clean `×` close.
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
            let screenCenter = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

            ZStack {
                if let plan = state.activePlan {
                    // 1. 100% Unobstructed Full-Screen Composition Guidelines (Zero Dark Middle Cutout!)
                    if plan.guideline.isVisible {
                        ExpandedViewfinderGuidelineOverlayView(
                            guideline: plan.guideline,
                            orientation: plan.orientation,
                            size: size,
                            accentColor: isSettled ? lockChampagne : .white,
                            lineOpacity: isSettled ? 0.54 : 0.26,
                            lineWidth: isSettled ? 0.85 : 0.72
                        )
                        .frame(width: size.width, height: size.height)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.22), value: plan.id)
                        .animation(.easeInOut(duration: 0.20), value: isSettled)
                    }

                    // 2. Align Studio 120Hz 3D World-Locked Optical Aim Reticle (Center Aperture + Crystal Diamond)
                    if let coaching = state.coaching {
                        let aimScreenPoint = ARFramingOverlayView.convertBufferPointToScreen(
                            coaching.filteredAimPoint,
                            in: size
                        )
                        let showHorizonTick = abs(coaching.rollDegrees) > 3.5 &&
                            (plan.genre.isHorizonSensitive || AIComposeV2LiveCoach.isHorizonSensitiveGuideline(plan.guideline))

                        OpticalWorldAimDirectorView(
                            screenCenter: screenCenter,
                            aimPoint: aimScreenPoint,
                            containerSize: size,
                            isAimOnScreen: coaching.isAimOnScreen,
                            isSettled: isSettled,
                            isReady: isReady,
                            rollDegrees: coaching.rollDegrees,
                            showHorizonTick: showHorizonTick,
                            lockColor: lockChampagne
                        )
                        .allowsHitTesting(false)
                    }
                }

                // 3. Single Quiet Floating Director Dock (Bottom ONLY — Zero Top HUD Overlap)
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

            Text("Đang phân tích khung hình…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(Color.black.opacity(0.74)))
        )
        .transition(.opacity)
    }

    // MARK: - Unified Align Director Dock (Pure Monochrome OLED Surface, Zero Colored Borders)

    private func directorDock(
        activePlan: AIComposeV2Plan,
        coaching: AIComposeV2CoachingUpdate,
        isReady: Bool,
        isSettled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Direct 3-Shot Switcher (Editorial Primary / Focal Counterpart / Creative Geometry) + Close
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

            // Row 2: Optional Subtle 0–100 Live Score Ring + Calm Editorial Insight + 1-Tap Focal Glide Pill
            HStack(spacing: 10) {
                if state.showLiveScoreMeter {
                    LiveCompositionScoreBadge(
                        score: coaching.scoreBreakdown.totalScore,
                        isSettled: isSettled,
                        lockColor: lockChampagne
                    )
                } else {
                    Circle()
                        .fill(isSettled ? lockChampagne : Color.white.opacity(0.72))
                        .frame(width: 5.5, height: 5.5)
                }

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
                        .fill(Color.black.opacity(0.78))
                )
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

// MARK: - Align Studio 120Hz 3D World-Locked Optical Aim Reticle

private struct OpticalWorldAimDirectorView: View {
    let screenCenter: CGPoint
    let aimPoint: CGPoint
    let containerSize: CGSize
    let isAimOnScreen: Bool
    let isSettled: Bool
    let isReady: Bool
    let rollDegrees: Double
    let showHorizonTick: Bool
    let lockColor: Color

    var body: some View {
        let dx = aimPoint.x - screenCenter.x
        let dy = aimPoint.y - screenCenter.y
        let dist = hypot(dx, dy)
        let activeTint: Color = isSettled ? lockColor : .white

        ZStack {
            // 1. Subtle Dashed Optical Vector Sightline (ONLY while approaching & on-screen)
            if isAimOnScreen && dist > 15 && !isSettled {
                Path { path in
                    let ux = dx / max(1e-4, dist)
                    let uy = dy / max(1e-4, dist)
                    let p0 = CGPoint(x: screenCenter.x + ux * 13.0, y: screenCenter.y + uy * 13.0)
                    let p1 = CGPoint(x: aimPoint.x - ux * 8.0, y: aimPoint.y - uy * 8.0)
                    path.move(to: p0)
                    path.addLine(to: p1)
                }
                .stroke(
                    Color.white.opacity(min(0.42, Double((dist - 14.0) / 85.0) * 0.42)),
                    style: StrokeStyle(lineWidth: 0.85, lineCap: .round, dash: [3.0, 4.0])
                )
            }

            // 2. Fixed Screen-Center 4-Corner Align Aperture Bracket (Open Precision Optical Center)
            AlignCenterApertureBracket(
                center: screenCenter,
                halfSpan: isSettled ? 9.5 : 12.0,
                armLength: isSettled ? 4.8 : 5.4,
                tint: activeTint,
                opacity: isReady ? 0.98 : (isSettled ? 0.94 : 0.84)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 1.5, y: 0.4)
            .animation(.easeOut(duration: 0.14), value: isSettled)

            // 3. Micro Horizon Balance Tick (ONLY shown when tilted > 3.5 deg on horizon-sensitive shots)
            if showHorizonTick {
                Path { path in
                    let inner: CGFloat = 17.5
                    let outer: CGFloat = 27.5
                    path.move(to: CGPoint(x: -outer, y: 0))
                    path.addLine(to: CGPoint(x: -inner, y: 0))
                    path.move(to: CGPoint(x: inner, y: 0))
                    path.addLine(to: CGPoint(x: outer, y: 0))
                }
                .stroke(Color.white.opacity(0.76), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
                .rotationEffect(.degrees(-rollDegrees))
                .position(screenCenter)
                .shadow(color: Color.black.opacity(0.45), radius: 1.2, y: 0.3)
            }

            // 4. 120Hz 3D World-Locked Crystal Aim Diamond (Zero Spring Stutter, Never Runs Away!)
            if isAimOnScreen {
                ZStack {
                    // Crisp hollow outer diamond frame
                    Rectangle()
                        .stroke(
                            activeTint.opacity(isSettled ? 0.96 : 0.88),
                            style: StrokeStyle(lineWidth: isSettled ? 1.35 : 1.15, lineJoin: .miter)
                        )
                        .frame(width: isSettled ? 9.5 : 10.5, height: isSettled ? 9.5 : 10.5)
                        .rotationEffect(.degrees(45))

                    // Precision 3pt core crystal pip
                    Circle()
                        .fill(activeTint.opacity(0.98))
                        .frame(width: 3.0, height: 3.0)
                }
                .shadow(color: Color.black.opacity(0.50), radius: 1.6, y: 0.5)
                .position(isSettled ? screenCenter : aimPoint)
                .transaction { $0.animation = nil }
            } else {
                // 5. Minimal Monochrome Off-Screen Directional Chevron (Points Back Toward 3D Aim Ray)
                OffscreenAimChevron(
                    screenCenter: screenCenter,
                    rawAimPoint: aimPoint,
                    containerSize: containerSize
                )
            }
        }
    }
}

private struct AlignCenterApertureBracket: View {
    let center: CGPoint
    let halfSpan: CGFloat
    let armLength: CGFloat
    let tint: Color
    let opacity: Double

    var body: some View {
        Path { path in
            let minX = center.x - halfSpan
            let maxX = center.x + halfSpan
            let minY = center.y - halfSpan
            let maxY = center.y + halfSpan

            // Top-left corner
            path.move(to: CGPoint(x: minX, y: minY + armLength))
            path.addLine(to: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: minX + armLength, y: minY))
            // Top-right corner
            path.move(to: CGPoint(x: maxX - armLength, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: minY + armLength))
            // Bottom-right corner
            path.move(to: CGPoint(x: maxX, y: maxY - armLength))
            path.addLine(to: CGPoint(x: maxX, y: maxY))
            path.addLine(to: CGPoint(x: maxX - armLength, y: maxY))
            // Bottom-left corner
            path.move(to: CGPoint(x: minX + armLength, y: maxY))
            path.addLine(to: CGPoint(x: minX, y: maxY))
            path.addLine(to: CGPoint(x: minX, y: maxY - armLength))
        }
        .stroke(tint.opacity(opacity), style: StrokeStyle(lineWidth: 1.15, lineCap: .square, lineJoin: .miter))
    }
}

private struct OffscreenAimChevron: View {
    let screenCenter: CGPoint
    let rawAimPoint: CGPoint
    let containerSize: CGSize

    var body: some View {
        let dx = rawAimPoint.x - screenCenter.x
        let dy = rawAimPoint.y - screenCenter.y
        let angle = atan2(dy, dx)
        let padX: CGFloat = 24
        let padY: CGFloat = 78
        let halfW = max(24, containerSize.width * 0.5 - padX)
        let halfH = max(40, containerSize.height * 0.5 - padY)
        let cosA = cos(angle)
        let sinA = sin(angle)
        let tx = abs(cosA) > 1e-4 ? (halfW / abs(cosA)) : 1e6
        let ty = abs(sinA) > 1e-4 ? (halfH / abs(sinA)) : 1e6
        let t = min(tx, ty)
        let edgePos = CGPoint(x: screenCenter.x + cosA * t, y: screenCenter.y + sinA * t)

        Path { p in
            p.move(to: CGPoint(x: -4.5, y: -5.5))
            p.addLine(to: CGPoint(x: 4.5, y: 0))
            p.addLine(to: CGPoint(x: -4.5, y: 5.5))
        }
        .stroke(Color.white.opacity(0.90), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .rotationEffect(.radians(Double(angle)))
        .position(edgePos)
        .shadow(color: Color.black.opacity(0.55), radius: 2.0)
        .transaction { $0.animation = nil }
    }
}

// MARK: - Subtle Monochrome 0–100 Live Composition Score Ring (Zero Neon / Zero Rainbow)

private struct LiveCompositionScoreBadge: View {
    let score: Int
    let isSettled: Bool
    let lockColor: Color

    var body: some View {
        let clamped = max(0, min(100, score))
        let progress = CGFloat(clamped) / 100.0
        let accent: Color = (isSettled || clamped >= 90) ? lockColor : .white

        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: 1.6)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(accent.opacity(0.92), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(clamped)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(accent.opacity(0.96))
        }
        .frame(width: 26, height: 26)
        .accessibilityLabel("Điểm bố cục \(clamped) trên 100")
    }
}
