//
//  AIComposeV2OverlayView.swift
//  AISmartFramingCamera
//
//  Align Studio's 100% Unobstructed Full-Screen 3D Optical Director HUD for AI Compose 2.
//  Zero dark boxes or focal-length cards inside the live viewfinder (`clean-ui-form-craft`):
//    - Inside Liveview (`AIComposeV2OverlayView`): pure optics ONLY — full-screen 0.72pt guidelines,
//      fixed center 4-corner Align aperture, 120Hz 3D world-locked crystal aim diamond, subtle off-screen
//      edge chevron, micro horizon tick (>3.5 deg tilt), and a single frameless borderless shadow text
//      status line at the top edge.
//    - Outside Liveview (`AIComposeV2TopDirectorBar`): lives in the 44pt matte-black TopChrome bar
//      ABOVE the 3:4 photo viewfinder (100% zero preview obstruction) with live 0..100 score ring,
//      3 contrasting shot tabs, 1-tap zoom glide chip, and clean `×` close.
//

import SwiftUI
import UIKit

// MARK: - 1. Pure Optical In-Viewfinder Overlay (ZERO Dark Boxes / ZERO Focal Picker in Liveview!)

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
                    // 1. 100% Unobstructed Full-Screen Composition Guidelines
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

                // 3. Frameless Whisper Status Line at Top Edge (ZERO dark card / ZERO background box!)
                VStack {
                    if state.phase == .analyzing {
                        HStack(spacing: 6) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.62)
                                .frame(width: 12, height: 12)
                            Text("Đang phân tích bố cục…")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(0.92))
                                .shadow(color: .black.opacity(0.75), radius: 3, y: 1)
                        }
                        .padding(.top, 10)
                        .transition(.opacity)
                    } else if let coaching = state.coaching {
                        Text(coaching.instruction)
                            .font(.system(size: 12, weight: isReady ? .semibold : .medium))
                            .foregroundColor((isSettled ? lockChampagne : Color.white).opacity(0.94))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .shadow(color: .black.opacity(0.82), radius: 3.5, y: 1)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .transition(.opacity)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.16), value: state.phase)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

// MARK: - 2. Matte-Black Top Bar Director Controls (100% OUTSIDE Liveview — Replaces TopCameraBar While Active)

public struct AIComposeV2TopDirectorBar: View {
    @ObservedObject var state: AIComposeV2OverlayState
    public let compact: Bool
    public let onSelectPlan: (Int) -> Void
    public let onApplyZoom: (CGFloat) -> Void
    public let onClose: () -> Void

    private let lockChampagne = Color(red: 0.93, green: 0.81, blue: 0.44)

    public init(
        state: AIComposeV2OverlayState,
        compact: Bool = false,
        onSelectPlan: @escaping (Int) -> Void,
        onApplyZoom: @escaping (CGFloat) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.state = state
        self.compact = compact
        self.onSelectPlan = onSelectPlan
        self.onApplyZoom = onApplyZoom
        self.onClose = onClose
    }

    public var body: some View {
        let isAligned = state.coaching?.isAligned ?? false
        let isReady = state.phase == .ready || (state.coaching?.isReadyToCapture ?? false)
        let isSettled = isAligned || isReady

        HStack(spacing: compact ? 6 : 8) {
            if state.phase == .analyzing {
                HStack(spacing: 7) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.68)
                        .frame(width: 14, height: 14)
                    Text("AI Compose 2")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.90))
                }
                Spacer(minLength: 8)
            } else {
                // Optional subtle circular live 0..100 composition score ring
                if state.showLiveScoreMeter, let score = state.coaching?.scoreBreakdown.totalScore {
                    LiveCompositionScoreBadge(
                        score: score,
                        isSettled: isSettled,
                        lockColor: lockChampagne
                    )
                }

                // Direct 3-shot switcher sitting cleanly on the black Top Bar (never covers preview!)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(state.plans.enumerated()), id: \.element.id) { index, plan in
                            let selected = (index == state.activePlanIndex)
                            Button {
                                guard !selected else { return }
                                UISelectionFeedbackGenerator().selectionChanged()
                                onSelectPlan(index)
                            } label: {
                                Text(plan.styleTagVietnamese)
                                    .font(.system(size: compact ? 11 : 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundColor(selected ? .black : .white.opacity(0.76))
                                    .lineLimit(1)
                                    .padding(.horizontal, compact ? 8.5 : 10)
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
                .frame(maxWidth: .infinity, alignment: .leading)

                // Compact 1-tap focal zoom glide pill (ONLY when shot wants a different zoom)
                if let plan = state.activePlan,
                   let coaching = state.coaching,
                   coaching.needsZoomAction,
                   !state.hasAppliedRecommendedZoom {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onApplyZoom(plan.recommendedZoom)
                    } label: {
                        Text(AIComposeV2FocalOptics.shortZoomTag(plan.recommendedZoom))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.black)
                            .lineLimit(1)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5.5)
                            .background(Capsule(style: .continuous).fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Clean circular monochrome dismiss button
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng AI Compose 2")
        }
        .frame(height: 44)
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
                    Rectangle()
                        .stroke(
                            activeTint.opacity(isSettled ? 0.96 : 0.88),
                            style: StrokeStyle(lineWidth: isSettled ? 1.35 : 1.15, lineJoin: .miter)
                        )
                        .frame(width: isSettled ? 9.5 : 10.5, height: isSettled ? 9.5 : 10.5)
                        .rotationEffect(.degrees(45))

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

            path.move(to: CGPoint(x: minX, y: minY + armLength))
            path.addLine(to: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: minX + armLength, y: minY))
            path.move(to: CGPoint(x: maxX - armLength, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: minY + armLength))
            path.move(to: CGPoint(x: maxX, y: maxY - armLength))
            path.addLine(to: CGPoint(x: maxX, y: maxY))
            path.addLine(to: CGPoint(x: maxX - armLength, y: maxY))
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
        let padY: CGFloat = 52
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
