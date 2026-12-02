import SwiftUI
import QuartzCore

public struct ARFramingOverlayView: View {
    @ObservedObject var viewModel: CameraViewModel

    @State private var pinchBaseZoom: CGFloat = 1.0
    @State private var isPinching: Bool = false

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let screenCenter = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let topChromeInset = viewModel.isRecordingVideo ?
                max(82, min(104, size.height * 0.22)) :
                max(52, min(74, size.height * 0.14))
            let bottomChromeInset = max(70, min(96, size.height * 0.18))

            ZStack {
                Color.clear

                // 1. Composition Grid Lines (Phiên AI dùng lưới theo quy tắc AI; thủ công dùng 5 kiểu lưới trong Bảng điều khiển)
                if viewModel.isAISessionActive {
                    CompositionGridLines(rule: viewModel.activeCompositionRule, size: size)
                        .opacity(0.28)
                        .animation(.easeInOut(duration: 0.30), value: viewModel.isAISessionActive)
                } else if viewModel.viewfinderGridStyle.isVisible {
                    ViewfinderGridOverlayView(style: viewModel.viewfinderGridStyle, size: size)
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.22), value: viewModel.viewfinderGridStyle)
                }

                // 2. Detected Faces & Multi-Object Preview (Hiện khi bật trong Cài đặt > Khung ngắm và chưa có mục tiêu ghim)
                if viewModel.showDetectionBoxes && !viewModel.hasActiveTargetPoint {
                    ForEach(viewModel.heroDetectedEntities) { entity in
                        let layerRect = viewModel.convertMetadataRectToLayerRect(entity.rect, in: size)
                        if layerRect.width >= 12, layerRect.height >= 12 {
                            LiveEntityBoxView(entity: entity, layerRect: layerRect) {
                                let member = viewModel.liveDetectedEntities.first { $0.id == entity.id } ?? entity
                                viewModel.pinTargetAndStartMotion(
                                    at: CGPoint(x: member.rect.midX, y: member.rect.midY),
                                    subjectRect: entity.rect
                                )
                            }
                        }
                    }
                }

                // 2b. Subtle Apple-Style Corner Brackets Framing Detected QR / Barcodes
                // When multiple QRs appear in frame: active QR highlights in Warm Titanium;
                // secondary QRs show subtle white tappable brackets so user can tap any QR to lock onto it.
                if !viewModel.detectedQRCodes.isEmpty,
                   !viewModel.isAISessionActive,
                   !viewModel.hasActiveTargetPoint {
                    let activeRaw = viewModel.detectedQRCode?.rawValue
                    let hasMultiple = viewModel.detectedQRCodes.count > 1
                    ForEach(viewModel.detectedQRCodes) { qr in
                        if !qr.normalizedBoundingBox.isEmpty {
                            let isActive = (qr.rawValue == activeRaw)
                            let qrRect = viewModel.convertMetadataRectToLayerRect(qr.normalizedBoundingBox, in: size)
                            let clampedW = max(36, min(size.width * 0.92, qrRect.width + 10))
                            let clampedH = max(36, min(size.height * 0.92, qrRect.height + 10))
                            let bracketLen = min(18, min(clampedW, clampedH) * 0.28)

                            Group {
                                if isActive {
                                    CornerBracketsShape(bracketLength: bracketLen)
                                        .stroke(
                                            Color.white.opacity(0.92),
                                            style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
                                        )
                                        .frame(width: clampedW, height: clampedH)
                                        .shadow(color: Color.black.opacity(0.45), radius: 2, y: 0.5)
                                        .allowsHitTesting(false)
                                } else if hasMultiple {
                                    ZStack {
                                        CornerBracketsShape(bracketLength: max(10, bracketLen * 0.85))
                                            .stroke(
                                                Color.white.opacity(0.72),
                                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                                            )
                                            .shadow(color: Color.black.opacity(0.45), radius: 2, y: 0.5)
                                    }
                                    .frame(width: clampedW, height: clampedH)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        viewModel.selectQRCode(qr)
                                    }
                                }
                            }
                            .position(x: qrRect.midX, y: qrRect.midY)
                            .animation(.spring(response: 0.24, dampingFraction: 0.86), value: qrRect)
                        }
                    }
                }

                if case .analyzing = viewModel.aiSessionState {
                    ScanRadarWaveSweepView(size: size, topInset: topChromeInset, bottomInset: 120)
                        .allowsHitTesting(false)

                    ForEach(0..<viewModel.localSuggestionRects.count, id: \.self) { index in
                        let sourceRect = viewModel.localSuggestionRects[index]
                        if !viewModel.localSuggestionRects.prefix(index).contains(sourceRect),
                           !sourceRect.isEmpty, sourceRect.maxX > 0, sourceRect.maxY > 0,
                           sourceRect.minX < 1, sourceRect.minY < 1 {
                            let rect = viewModel.convertMetadataRectToLayerRect(sourceRect, in: size)
                            CornerBracketsShape(bracketLength: 16)
                                .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .allowsHitTesting(false)
                                .animation(.interpolatingSpring(stiffness: 160, damping: 27), value: rect)
                        }
                    }
                }
                if case .analyzing = viewModel.aiSessionState,
                   let message = viewModel.localSelectionMessage,
                   viewModel.localSuggestionRects.isEmpty {
                    VStack {
                        Text(message)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6.5)
                            .background(
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Capsule().fill(Color.black.opacity(0.42)))
                            )
                            .padding(.top, topChromeInset)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // 4. Huawei Pura 80 Ultra Optical Reticle System (Fixed Hollow Ring + Moving Solid Target Dot -> Yellow Bullseye -> Dissolve into AI Zoom)
                // Isolated subview observing ONLY `LiveTargetOverlayState` & `LiveZoomVisualState` (ZERO CameraMainView redraws at 60–120Hz)
                if viewModel.showTargetCircle && !viewModel.captureMode.isVideo {
                    PuraOpticalReticleOverlayView(
                        targetState: viewModel.liveTargetOverlayState,
                        zoomState: viewModel.liveZoomVisualState,
                        hasActiveTargetPoint: viewModel.hasActiveTargetPoint,
                        size: size
                    )
                }

                // 5. Huawei Pura 80 Ultra 60/120fps 3-Phase AI Zoom Choreography Overlay
                // Phase 1: Radial twinkling micro-dot matrix + 4 orbiting iridescent streaks on 1/targetZoom preview rect
                // Phase 2: World-locked 1:1 optical expansion synchronized to live CADisplayLink hardware zoom
                // Phase 3: Transient viewfinder perimeter iridescent shimmer (~1.2s) fading cleanly to 0
                PuraAIZoomChoreographyOverlay(
                    zoomState: viewModel.liveZoomVisualState,
                    size: size,
                    viewfinderCornerRadius: viewModel.captureMode.isVideo ? 18 : 20
                )

                // 7. Subtle Optical Confirmation Flash (suppressed during AI Zoom perimeter halo to avoid double borders)
                if viewModel.showAlignmentSuccessFlash && !viewModel.isRevealingZoomTarget {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.36), lineWidth: 1.4)
                        .padding(6)
                        .transition(.opacity)
                }

                // 8. Gemini analyzing toast
                if viewModel.isGeminiAnalyzing {
                    GeminiAnalyzingBadge(topInset: topChromeInset)
                }

                // 8c. Save error toast — gọn, đơn sắc, không khung đỏ rực
                if let errorMsg = viewModel.saveErrorMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white.opacity(0.88))
                            Text(errorMsg)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(Color.black.opacity(0.56)))
                        )
                        .padding(.horizontal, 24)
                        .padding(.bottom, bottomChromeInset)
                    }
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                            withAnimation { viewModel.saveErrorMessage = nil }
                        }
                    }
                }

                // 8b. Khóa AE/AF Pill (Compact Borderless Monochrome Frosted Glass)
                if viewModel.isAEAFLocked {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Đã khóa sáng & nét")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6.5)
                        .background(
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(Color.black.opacity(0.42)))
                        )
                        .padding(.top, topChromeInset)
                        .transition(.opacity)

                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // 8c. Thước Đo Cân Bằng Chân Trời & Cân Phẳng 2 Trục (Virtual Horizon & Flatlay Leveler)
                if viewModel.isHorizonLevelerEnabled && !viewModel.isAISessionActive && !viewModel.isCameraHibernating {
                    HorizonLevelerView(leveler: viewModel.horizonLevelerService)
                        .position(screenCenter)
                        .allowsHitTesting(false)
                }

                // 9. Smart Autofocus Yellow Square Indicator with Sun Exposure Slider (Apple Camera Style)
                if let focusPoint = viewModel.activeFocusSquarePoint {
                    FocusSquareWithSunSlider(
                        isLocked: viewModel.isAEAFLocked,
                        showSun: viewModel.isShowingSunSlider,
                        exposureBias: viewModel.activeSunExposureBias,
                        onAdjustBias: { delta in
                            viewModel.adjustSunExposureBias(delta: delta)
                        }
                    )
                    .position(x: focusPoint.x * size.width, y: focusPoint.y * size.height)
                    .transition(.scale.combined(with: .opacity))
                }

                // 10. Capture Flash
                if viewModel.activeFlashMode2 {
                    Color.white.opacity(0.55)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }

                // 11. Realtime Diagnostic & Experiment Overlay
                if CompositionTuning.isDebugOverlayEnabled {
                    CompositionDebugOverlayView(viewModel: viewModel, containerSize: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                let location = event.location
                let norm = convertScreenPointToBuffer(location, in: size)
                if viewModel.isAEAFLocked {
                    viewModel.unlockAEAF()
                } else if case .analyzing = viewModel.aiSessionState,
                          !viewModel.localSuggestionRects.isEmpty {
                    viewModel.chooseLocalSuggestion(at: norm)
                } else {
                    viewModel.userDidTapToFocus(at: norm)
                }
            })
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { val in
                        guard viewModel.showTargetCircle, !viewModel.captureMode.isVideo, let targetPoint = viewModel.currentTargetPoint else { return }
                        let currentScreen = convertBufferPointToScreen(targetPoint, in: size)
                        let dist = hypot(val.startLocation.x - currentScreen.x, val.startLocation.y - currentScreen.y)
                        if dist <= 44 {
                            let newNorm = convertScreenPointToBuffer(val.location, in: size)
                            viewModel.adjustTargetPoint(to: newNorm)
                        }
                    }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onEnded { value in
                        switch value {
                        case .second(true, let drag):
                            if let loc = drag?.location {
                                let norm = convertScreenPointToBuffer(loc, in: size)
                                viewModel.userDidLongPressToLockAEAF(at: norm)
                            }
                        default:
                            break
                        }
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { scale in
                        guard !viewModel.isWindowedZoomActive else { return }
                        if !isPinching {
                            isPinching = true
                            pinchBaseZoom = viewModel.displayZoom
                            viewModel.beginVideoAwareManualZoomGesture()
                        }
                        let minZ = viewModel.minAvailableDisplayZoom
                        let maxZ = viewModel.maxAvailableDisplayZoom
                        let targetZoom = max(minZ, min(pinchBaseZoom * scale, maxZ))
                        viewModel.setVideoAwareZoomContinuous(targetZoom)
                    }
                    .onEnded { scale in
                        guard !viewModel.isWindowedZoomActive else {
                            isPinching = false
                            return
                        }
                        let minZ = viewModel.minAvailableDisplayZoom
                        let maxZ = viewModel.maxAvailableDisplayZoom
                        let targetZoom = max(minZ, min(pinchBaseZoom * scale, maxZ))
                        viewModel.finishVideoAwareZoomGesture(targetZoom)
                        isPinching = false
                        pinchBaseZoom = targetZoom
                    }
            )
            .clipped()
            .animation(.easeOut(duration: 0.25), value: viewModel.showTargetCircle)
            .onChangeCompatible(of: size) { newSize in viewModel.viewfinderSize = newSize }
            .onAppear {
                viewModel.viewfinderSize = size
                SpatialTrackingEngine.shared.prepare()
            }
            // The overlay can be temporarily removed by SwiftUI or a sheet.
            // It does not own the tracking session's lifetime.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                viewModel.suspendSpatialTracking()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                SpatialTrackingEngine.shared.prepare()
            }
        }
    }

    // MARK: - AspectFill Coordinate Conversion Helpers
    // Chuyển đổi toạ độ chuẩn hóa từ Camera Buffer (4:3) sang màn hình Preview
    public static func convertBufferPointToScreen(_ point: CGPoint, in screenSize: CGSize) -> CGPoint {
        TrackingGeometry.screenPoint(point, size: screenSize,
            aspect: SpatialTrackingEngine.shared.currentBufferAspect)
    }

    public static func convertBufferRectToScreen(_ rect: CGRect, in screenSize: CGSize) -> CGRect {
        let topLeft = convertBufferPointToScreen(rect.origin, in: screenSize)
        let bottomRight = convertBufferPointToScreen(CGPoint(x: rect.maxX, y: rect.maxY), in: screenSize)
        return CGRect(
            x: topLeft.x,
            y: topLeft.y,
            width: max(0, bottomRight.x - topLeft.x),
            height: max(0, bottomRight.y - topLeft.y)
        )
    }

    private func convertBufferPointToScreen(_ point: CGPoint, in screenSize: CGSize) -> CGPoint {
        return Self.convertBufferPointToScreen(point, in: screenSize)
    }

    private func convertBufferRectToScreen(_ rect: CGRect, in screenSize: CGSize) -> CGRect {
        return Self.convertBufferRectToScreen(rect, in: screenSize)
    }

    private func convertScreenPointToBuffer(_ point: CGPoint, in screenSize: CGSize) -> CGPoint {
        let p = TrackingGeometry.bufferPoint(point, size: screenSize,
            aspect: SpatialTrackingEngine.shared.currentBufferAspect)
        // Only user input is clipped to the image domain, never estimator state.
        return CGPoint(x: max(0, min(1, p.x)), y: max(0, min(1, p.y)))
    }
}

/// Isolated lightweight subview observing ONLY `LiveTargetOverlayState` (60–120Hz).
/// Prevents per-frame tracking updates from invalidating `ARFramingOverlayView` or `CameraMainView`,
/// and only starts repeating radar/dash animations while an active target is actually mounted.
private struct LiveTargetReticleOverlayView: View {
    @ObservedObject var targetState: LiveTargetOverlayState
    let showGuidanceRay: Bool
    let size: CGSize

    @State private var radarPulse: CGFloat = 1.0
    @State private var radarOpacity: Double = 0.8
    @State private var dashOffset: CGFloat = 0

    var body: some View {
        let screenCenter = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        ZStack {
            if let targetPoint = targetState.targetPoint {
                let projectedScreen = ARFramingOverlayView.convertBufferPointToScreen(targetPoint, in: size)
                let targetScreen = TrackingGeometry.dock(projectedScreen, size: size)
                let isDocked = hypot(projectedScreen.x - targetScreen.x,
                                     projectedScreen.y - targetScreen.y) > 0.5

                let rawDistToCenter = hypot(targetScreen.x - screenCenter.x, targetScreen.y - screenCenter.y)
                let snapThresholdScreen: CGFloat = 26.0
                let outerWellRadius: CGFloat = 34.0
                let innerCoreRadius: CGFloat = 14.0
                let isSnapped = (targetState.isSnapped || rawDistToCenter <= snapThresholdScreen) && !isDocked

                let effectiveTargetScreen: CGPoint = {
                    guard !isDocked, rawDistToCenter < outerWellRadius else {
                        return targetScreen
                    }
                    let radialScale: CGFloat
                    if rawDistToCenter <= innerCoreRadius {
                        let coreT = rawDistToCenter / innerCoreRadius
                        radialScale = 0.08 * coreT
                    } else {
                        let u = min(1.0, max(0.0, (rawDistToCenter - innerCoreRadius) / (outerWellRadius - innerCoreRadius)))
                        let smoothstep = u * u * (3.0 - 2.0 * u)
                        radialScale = 0.08 + 0.92 * smoothstep
                    }
                    return CGPoint(
                        x: screenCenter.x + (targetScreen.x - screenCenter.x) * radialScale,
                        y: screenCenter.y + (targetScreen.y - screenCenter.y) * radialScale
                    )
                }()

                if showGuidanceRay {
                    GuidanceRayLine(
                        from: screenCenter,
                        to: effectiveTargetScreen,
                        dashOffset: dashOffset,
                        distance: targetState.alignmentDistance,
                        isAligned: targetState.isAligned,
                        isSnapped: isSnapped
                    )
                    .transaction { $0.animation = nil }
                }

                TargetCircleView(
                    isAligned: targetState.isAligned,
                    radarPulse: radarPulse,
                    radarOpacity: radarOpacity,
                    trackingQuality: targetState.trackingQuality,
                    isSnapped: isSnapped
                )
                .animation(.spring(response: 0.22, dampingFraction: 0.68), value: isSnapped)
                .position(effectiveTargetScreen)
                .transaction { $0.animation = nil }

                if isDocked {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.yellow)
                        .rotationEffect(Angle(radians: Double(atan2(projectedScreen.y - screenCenter.y,
                                                                     projectedScreen.x - screenCenter.x)) + Double.pi / 2.0))
                        .position(targetScreen)
                        .accessibilityLabel("Quay camera theo hướng mũi tên để tìm lại mục tiêu")
                        .allowsHitTesting(false)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                radarPulse = 1.40; radarOpacity = 0.15
            }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                dashOffset = -22
            }
        }
    }
}

// MARK: - Composition Grid

struct CompositionGridLines: View {
    let rule: CompositionRule
    let size: CGSize

    var body: some View {
        Path { path in
            switch rule {
            case .ruleOfThirds, .dynamicAI:
                for frac in [CGFloat(1)/3, CGFloat(2)/3] {
                    path.move(to: CGPoint(x: size.width * frac, y: 0))
                    path.addLine(to: CGPoint(x: size.width * frac, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * frac))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * frac))
                }
            case .goldenRatio:
                for frac in [CGFloat(0.381966), CGFloat(0.618034)] {
                    path.move(to: CGPoint(x: size.width * frac, y: 0))
                    path.addLine(to: CGPoint(x: size.width * frac, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * frac))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * frac))
                }
            case .goldenSpiral:
                let phi2: CGFloat = 0.618034
                let phi1: CGFloat = 0.381966
                path.move(to: CGPoint(x: size.width * phi2, y: 0))
                path.addLine(to: CGPoint(x: size.width * phi2, y: size.height))
                path.move(to: CGPoint(x: 0, y: size.height * phi1))
                path.addLine(to: CGPoint(x: size.width, y: size.height * phi1))
            case .centerSymmetry:
                path.move(to: CGPoint(x: size.width * 0.5, y: 0))
                path.addLine(to: CGPoint(x: size.width * 0.5, y: size.height))
                path.move(to: CGPoint(x: 0, y: size.height * 0.5))
                path.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
            case .leadingLines, .diagonal:
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: 0))
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: size.width, y: size.height))
            case .frameInFrame:
                let insetX = size.width * 0.15
                let insetY = size.height * 0.15
                path.addRect(CGRect(x: insetX, y: insetY, width: size.width - insetX * 2, height: size.height - insetY * 2))
            case .negativeSpace, .lookingRoom:
                for frac in [CGFloat(0.381966), CGFloat(0.618034)] {
                    path.move(to: CGPoint(x: size.width * frac, y: 0))
                    path.addLine(to: CGPoint(x: size.width * frac, y: size.height))
                }
            }
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 0.7, dash: [5, 4]))
    }
}

// MARK: - Center Dot (Chấm Trắng Cố Định Ở Chính Giữa Màn Hình - Chuẩn Ảnh 1)

struct CurrentCenterCrosshair: View {
    var body: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 9, height: 9)
            .shadow(color: .black.opacity(0.7), radius: 1)
            .allowsHitTesting(false)
    }
}

// MARK: - Target Vòng Tròn Bé Với Tâm Dấu Cộng (+) - Chuẩn Ảnh 2

struct PlusCrosshairShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Thanh ngang dấu cộng
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        // Thanh dọc dấu cộng
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}


struct TargetCircleView: View {
    let isAligned: Bool
    let radarPulse: CGFloat
    let radarOpacity: Double
    let trackingQuality: TrackingQuality
    var isSnapped: Bool = false

    private var ringGradient: LinearGradient {
        if isAligned {
            return LinearGradient(
                colors: [Color(red: 0.20, green: 0.95, blue: 0.55), Color(red: 0.05, green: 0.80, blue: 0.40)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if isSnapped {
            return LinearGradient(
                colors: [AlignTheme.amberGold, AlignTheme.electricCyan],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        switch trackingQuality {
        case .locked, .predicting, .reacquiring:
            // Gradient sang trọng vàng kim pha xanh cyan kiểu SenseTime
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.84, blue: 0.20), Color(red: 0.16, green: 0.71, blue: 0.96)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .lost:
            return LinearGradient(
                colors: [Color.red, Color.orange],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var shadowGlowColor: Color {
        if isAligned { return Color.green }
        if isSnapped { return AlignTheme.electricCyan }
        switch trackingQuality {
        case .locked, .predicting, .reacquiring: return Color(red: 1.0, green: 0.84, blue: 0.20)
        case .lost: return Color.red
        }
    }

    var body: some View {
        ZStack {
            // Vòng hào quang thở nhịp nhàng (Breathing Outer Halo - stcm.composition.dot.glow.breathing)
            if !isAligned && !isSnapped {
                Circle()
                    .stroke(ringGradient.opacity(radarOpacity * 0.45), lineWidth: 1.0)
                    .frame(width: 36 * radarPulse, height: 36 * radarPulse)
            }

            // Vòng tròn mục tiêu chính (Target Ring)
            Circle()
                .stroke(ringGradient, lineWidth: (isAligned || isSnapped) ? 2.5 : 1.8)
                .frame(width: (isAligned || isSnapped) ? 30 : 28, height: (isAligned || isSnapped) ? 30 : 28)
                .shadow(color: Color.black.opacity(0.5), radius: 2)
                .shadow(color: shadowGlowColor.opacity((isAligned || isSnapped) ? 0.90 : 0.55), radius: (isAligned || isSnapped) ? 8 : 4)
                .scaleEffect((isAligned || isSnapped) ? 1.06 : 1.0)

            // Dấu cộng tâm chính xác
            PlusCrosshairShape()
                .stroke(isAligned ? Color.green : (isSnapped ? AlignTheme.electricCyan : Color.white), lineWidth: isAligned ? 2.5 : 1.5)
                .frame(width: 9, height: 9)
                .shadow(color: Color.black.opacity(0.5), radius: 1)

            // Hiệu ứng sóng khóa tròn khi Snap/Aligned thành công
            if isAligned {
                Circle()
                    .stroke(Color.green.opacity(0.5), lineWidth: 3.0)
            } else if isSnapped {
                Circle()
                    .stroke(AlignTheme.electricCyan.opacity(0.4), lineWidth: 2.0)
                    .frame(width: 36, height: 36)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 36, height: 36)
        .allowsHitTesting(false)
        // Status is outside layout.
        .overlay(alignment: .top) {
            if trackingQuality == .reacquiring || trackingQuality == .lost {
                Text("Đang khôi phục tín hiệu…")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .fixedSize()
                    .offset(y: 42)
            }
        }
    }
}

// MARK: - Guidance Ray (Animated Chevron Dash Arrow - SenseTime / Kapi Style)

struct ChevronArrowHead: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Chevron > chỉ thẳng về phía trước theo hướng vector
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

struct GuidanceRayLine: View {
    let from: CGPoint
    let to: CGPoint
    let dashOffset: CGFloat
    let distance: CGFloat
    var isAligned: Bool = false
    var isSnapped: Bool = false

    var body: some View {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let totalDist = hypot(dx, dy)
        let fadeOpacity: Double = isSnapped ? 0.0 : (totalDist < 18 ? 0.0 : min(1.0, Double(totalDist - 18) / 25.0))

        if totalDist >= 18 && fadeOpacity > 0.01 {
            let angle = Angle(radians: Double(atan2(dy, dx)))
            let startPad: CGFloat = 14.0
            let endPad: CGFloat = 18.0

            let effectiveStartDist = min(startPad, totalDist * 0.3)
            let effectiveEndDist = max(effectiveStartDist, totalDist - endPad)

            let startPt = CGPoint(
                x: from.x + (dx / totalDist) * effectiveStartDist,
                y: from.y + (dy / totalDist) * effectiveStartDist
            )
            let endPt = CGPoint(
                x: from.x + (dx / totalDist) * effectiveEndDist,
                y: from.y + (dy / totalDist) * effectiveEndDist
            )

            let guideStrokeColor: Color = isAligned
                ? Color.white.opacity(0.95)
                : Color.white.opacity(0.84)

            ZStack {
                // Sợi dây đứt nét chuyển động tuần hoàn (trắng quang học, không viền phát sáng AI)
                Path { path in
                    path.move(to: startPt)
                    path.addLine(to: endPt)
                }
                .stroke(
                    guideStrokeColor,
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [6, 5], dashPhase: dashOffset)
                )
                .shadow(color: Color.black.opacity(0.42), radius: 2)

                // Đầu mũi tên Chevron hướng vào tâm target
                ChevronArrowHead()
                    .stroke(
                        guideStrokeColor,
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 8.5, height: 10)
                    .rotationEffect(angle)
                    .position(endPt)
                    .shadow(color: Color.black.opacity(0.42), radius: 2)
            }
            .opacity(fadeOpacity)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Gemini Analyzing Badge

struct GeminiAnalyzingBadge: View {
    let topInset: CGFloat
    var body: some View {
        VStack {
            HStack(spacing: 7) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(0.74)
                Text("Đang phân tích")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.black.opacity(0.42)))
            )
            Spacer()
        }
        .padding(.top, topInset)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

// MARK: - Live Entity Detection Box & Pro Corner Brackets

struct CornerBracketsShape: Shape {
    var bracketLength: CGFloat = 14
    var cornerRadius: CGFloat = 6.0

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let maxL = min(rect.width, rect.height) * 0.38
        let len = min(bracketLength, maxL)
        let r = max(1.0, min(cornerRadius, len * 0.45))

        // Top-Left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        // Top-Right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r),
                          control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        // Bottom-Right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY),
                          control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        // Bottom-Left
        path.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))

        return path
    }
}

struct LiveEntityBoxView: View {
    let entity: LiveDetectedEntity
    let layerRect: CGRect
    let onTap: () -> Void

    var body: some View {
        let color = Color.white.opacity(0.90)

        CornerBracketsShape(bracketLength: min(16, min(layerRect.width, layerRect.height) * 0.35))
            .stroke(color, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
            .frame(width: max(24, layerRect.width), height: max(24, layerRect.height))
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(color.opacity(0.015))
            )
            .shadow(color: .black.opacity(0.6), radius: 1, y: 1)
            .overlay(alignment: .topLeading) {
                Text(entity.label.uppercased())
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .tracking(1.3)
                    .foregroundStyle(color)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 3))
                    .offset(y: -22)
            }
            .position(x: layerRect.midX, y: layerRect.midY)
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }
            .animation(.interpolatingSpring(stiffness: 160, damping: 27), value: layerRect)
            .accessibilityLabel("Chủ thể chính: \(entity.label)")
    }
}

// MARK: - Smart Focus Square Indicator with Sun EV Slider (Apple Camera Style)

struct FocusSquareWithSunSlider: View {
    let isLocked: Bool
    let showSun: Bool
    let exposureBias: Float
    let onAdjustBias: (Float) -> Void

    @State private var scale: CGFloat = 1.3
    @State private var lastDragTranslationY: CGFloat = 0.0

    var body: some View {
        let reticleColor = isLocked ? AlignTheme.studioAccent : AlignTheme.studioInkPrimary
        HStack(spacing: 8) {
            // Focus Box
            ZStack {
                Rectangle()
                    .stroke(reticleColor, lineWidth: isLocked ? 2.0 : 1.5)
                    .frame(width: 65, height: 65)

                // 4 Corner tick marks
                VStack {
                    HStack {
                        Rectangle().fill(reticleColor).frame(width: 6, height: 1.5)
                        Spacer()
                        Rectangle().fill(reticleColor).frame(width: 6, height: 1.5)
                    }
                    Spacer()
                    HStack {
                        Rectangle().fill(reticleColor).frame(width: 6, height: 1.5)
                        Spacer()
                        Rectangle().fill(reticleColor).frame(width: 6, height: 1.5)
                    }
                }
                .frame(width: 65, height: 65)
            }
            .scaleEffect(scale)

            // Vertical Sun Exposure Slider
            if showSun || isLocked {
                VStack(spacing: 4) {
                    ZStack(alignment: .center) {
                        Rectangle()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: 1.5, height: 65)

                        let sunOffset = CGFloat(-exposureBias / 2.0) * 26.0
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(reticleColor)
                            .offset(y: sunOffset)
                    }
                    .frame(width: 32, height: 75)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { val in
                                let incrementalY = val.translation.height - lastDragTranslationY
                                lastDragTranslationY = val.translation.height
                                let stepDelta = Float(-incrementalY / 65.0) * 2.5
                                onAdjustBias(stepDelta)
                            }
                            .onEnded { _ in
                                lastDragTranslationY = 0.0
                            }
                    )
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) {
                scale = 1.0
            }
        }
    }
}

// MARK: - Apple Camera Style Virtual Horizon & Overhead Crosshair Leveler (Razor-Sharp Hairline, Zero Border)
struct HorizonLevelerView: View {
    @ObservedObject var leveler: HorizonLevelerService

    /// Exact Apple Camera Level Yellow (#FFD60A) when snapped dead-level
    private let levelSnapYellow = Color(red: 1.0, green: 0.84, blue: 0.04)

    var body: some View {
        ZStack {
            if leveler.isOverheadMode {
                overheadCrosshairLevel
            } else {
                appleHorizonLineLevel
            }
        }
        .opacity(leveler.isReceivingMotion && leveler.isVisible ? 1.0 : 0.0)
        .animation(.easeOut(duration: 0.20), value: leveler.isVisible)
        .animation(.easeInOut(duration: 0.14), value: leveler.isOverheadMode)
        .animation(.easeOut(duration: 0.12), value: leveler.isLevel)
    }

    // MARK: - Apple Camera Broken Hairline -> Single Continuous Yellow Line When Level (Zero Border, Zero Capsule)
    private var appleHorizonLineLevel: some View {
        let cardinalRotation = -leveler.nearestCardinalDegrees
        let deviation = leveler.cardinalDeviationDegrees

        return ZStack {
            if leveler.isLevel {
                // Hợp nhất thành 1 đường thẳng sắc nét liền mạch khóa đúng 0° (tuyệt đối không lệch mối nối)
                Rectangle()
                    .fill(levelSnapYellow)
                    .frame(width: 112, height: 1.5)
                    .rotationEffect(.degrees(cardinalRotation))
            } else {
                // Hai vạch ngắn cố định hai bên + vạch giữa xoay theo đường chân trời thật (không bo góc, không viền)
                HStack(spacing: 84) {
                    Rectangle()
                        .fill(Color.white.opacity(0.84))
                        .frame(width: 14, height: 1.2)

                    Rectangle()
                        .fill(Color.white.opacity(0.84))
                        .frame(width: 14, height: 1.2)
                }
                .rotationEffect(.degrees(cardinalRotation))

                Rectangle()
                    .fill(Color.white.opacity(0.96))
                    .frame(width: 72, height: 1.2)
                    .rotationEffect(.degrees(cardinalRotation - deviation))
            }
        }
        .shadow(color: Color.black.opacity(0.35), radius: 0.6, y: 0.3)
    }

    // MARK: - Apple Camera Twin Crosshair Overhead Level (+ trắng cố định & + vàng di động, hợp nhất khi phẳng)
    private var overheadCrosshairLevel: some View {
        let maxShift: CGFloat = 26.0
        let dx = CGFloat(leveler.overheadOffsetX) * maxShift
        let dy = CGFloat(leveler.overheadOffsetY) * maxShift

        return ZStack {
            if leveler.isLevel {
                sharpCrosshair(color: levelSnapYellow, size: 20, thickness: 1.5)
            } else {
                sharpCrosshair(color: Color.white.opacity(0.82), size: 18, thickness: 1.2)
                sharpCrosshair(color: levelSnapYellow.opacity(0.95), size: 18, thickness: 1.2)
                    .offset(x: dx, y: dy)
            }
        }
        .shadow(color: Color.black.opacity(0.35), radius: 0.6, y: 0.3)
    }

    private func sharpCrosshair(color: Color, size: CGFloat, thickness: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(color)
                .frame(width: size, height: thickness)
            Rectangle()
                .fill(color)
                .frame(width: thickness, height: size)
        }
    }
}

// MARK: - AI Zoom Reveal Cutout Mask Shape (Even-Odd Fill: Tối bên ngoài, trong suốt hoàn toàn bên trong)
public struct ZoomRevealCutoutShape: Shape {
    public var windowRect: CGRect

    public var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<CGFloat, CGFloat>
    > {
        get {
            AnimatablePair(
                AnimatablePair(windowRect.origin.x, windowRect.origin.y),
                AnimatablePair(windowRect.size.width, windowRect.size.height)
            )
        }
        set {
            windowRect = CGRect(
                x: newValue.first.first,
                y: newValue.first.second,
                width: newValue.second.first,
                height: newValue.second.second
            )
        }
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        // Toàn bộ màn hình preview
        path.addRect(rect)
        // Khoét rỗng khung chữ nhật ở giữa với bo góc 16pt (Even-Odd Fill sẽ bỏ qua vùng này)
        let r = max(0.0, min(16.0, min(windowRect.width, windowRect.height) / 2.0))
        path.addRoundedRect(in: windowRect, cornerSize: CGSize(width: r, height: r))
        return path
    }
}

// MARK: - 4 Ngoặc Vuông Góc Khung (Corner Brackets)
public struct ZoomCornerBracketsShape: Shape {
    public var cornerLength: CGFloat = 18.0
    public var cornerRadius: CGFloat = 16.0

    public init(cornerLength: CGFloat = 18.0, cornerRadius: CGFloat = 16.0) {
        self.cornerLength = cornerLength
        self.cornerRadius = cornerRadius
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = max(0.0, min(cornerRadius, min(rect.width, rect.height) / 2.0))
        let l = max(r, min(cornerLength, min(rect.width, rect.height) / 2.0))

        // Top-Left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))

        // Top-Right
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))

        // Bottom-Right
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))

        // Bottom-Left
        path.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))

        return path
    }
}

// MARK: - Huawei Pura 80 Ultra Optical Reticles (Fixed Hollow Ring + Moving Solid Dot -> Golden Yellow Bullseye)

private struct PuraOpticalReticleOverlayView: View {
    @ObservedObject var targetState: LiveTargetOverlayState
    @ObservedObject var zoomState: LiveZoomVisualState
    let hasActiveTargetPoint: Bool
    let size: CGSize

    /// Exact XMAGE / Pura 80 Ultra golden lock yellow (#F6D417)
    private static let lockYellow = Color(red: 0.965, green: 0.831, blue: 0.090)
    /// Brief warm cream-white flash at the exact frame the dot kisses the center ring
    private static let snapCreamWhite = Color(red: 1.00, green: 0.985, blue: 0.88)

    @State private var lockImpactFlash: Double = 0.0
    @State private var lockPopScale: CGFloat = 1.0
    @State private var wasLocked: Bool = false

    var body: some View {
        let screenCenter = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let hideForZoom = zoomState.phase != .idle
            || (zoomState.isAIZoomActiveHighlight && targetState.isAligned)

        let geometry = resolvedGeometry(screenCenter: screenCenter)
        let isLocked = geometry.isLocked
        let approachTighten = geometry.approachTighten

        // Fixed Center Hollow Ring: 36pt idle -> smoothly tightens to 32.5pt on approach -> 33.5pt golden bullseye lock
        let ringDiameter: CGFloat = isLocked
            ? 33.5 * lockPopScale
            : (36.0 - 3.5 * approachTighten)
        let ringStrokeWidth: CGFloat = isLocked ? 3.6 : 3.8
        let ringColor: Color = {
            if isLocked {
                return lockImpactFlash > 0.35
                    ? Self.snapCreamWhite.opacity(0.92)
                    : Self.lockYellow.opacity(0.88)
            }
            return Color.white.opacity(0.76 + 0.08 * Double(approachTighten))
        }()

        // Moving Target Solid Dot: 17.5pt crisp solid white -> 21pt cream-white kiss flash -> 17.8pt solid golden yellow
        let dotDiameter: CGFloat = {
            if isLocked {
                return 17.8 + CGFloat(lockImpactFlash) * 3.4
            }
            return 17.5
        }()
        let dotColor: Color = {
            if isLocked {
                return lockImpactFlash > 0.35 ? Self.snapCreamWhite : Self.lockYellow
            }
            if targetState.trackingQuality == .lost || targetState.trackingQuality == .reacquiring {
                return Color.white.opacity(0.62)
            }
            return Color.white.opacity(0.98)
        }()

        ZStack {
            // 1. Fixed Center Hollow Ring (Tâm Cố Định ở chính giữa khung ngắm)
            Circle()
                .stroke(ringColor, lineWidth: ringStrokeWidth)
                .frame(width: ringDiameter, height: ringDiameter)
                .shadow(color: Color.black.opacity(0.28), radius: 2.2, x: 0, y: 0.6)
                .shadow(
                    color: isLocked ? Self.lockYellow.opacity(0.32) : Color.clear,
                    radius: isLocked ? 4.5 : 0
                )
                .position(screenCenter)
                .animation(.easeOut(duration: 0.10), value: isLocked)

            // 2. Moving Target Solid Dot (Tâm Target di chuyển mượt theo chủ thể 3D)
            if hasActiveTargetPoint, let dotPos = geometry.effectiveTargetScreen {
                Circle()
                    .fill(dotColor)
                    .frame(width: dotDiameter, height: dotDiameter)
                    .shadow(color: Color.black.opacity(0.32), radius: 2.2, x: 0, y: 0.6)
                    .shadow(
                        color: isLocked ? Self.lockYellow.opacity(0.36) : Color.clear,
                        radius: isLocked ? 4.0 : 0
                    )
                    .position(dotPos)
                    .transaction { $0.animation = nil }

                // Minimal edge chevron ONLY when target moves completely off-screen
                if geometry.isDocked, let projected = geometry.projectedScreen {
                    let angleRad = Double(atan2(projected.y - screenCenter.y, projected.x - screenCenter.x))
                    let chevronOffsetX = cos(angleRad) * 15.5
                    let chevronOffsetY = sin(angleRad) * 15.5
                    Image(systemName: "chevron.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .shadow(color: Color.black.opacity(0.55), radius: 2)
                        .rotationEffect(Angle(radians: angleRad + Double.pi * 0.5))
                        .position(x: dotPos.x + CGFloat(chevronOffsetX), y: dotPos.y + CGFloat(chevronOffsetY))
                        .accessibilityLabel("Quay camera theo hướng mũi tên để tìm lại mục tiêu")
                        .transaction { $0.animation = nil }
                }

                if targetState.trackingQuality == .reacquiring || targetState.trackingQuality == .lost {
                    Text("Đang tìm lại chủ thể")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(Color.black.opacity(0.42)))
                        )
                        .fixedSize()
                        .position(x: screenCenter.x, y: screenCenter.y + 38)
                        .transition(.opacity)
                }
            }
        }
        .scaleEffect(hideForZoom ? 0.72 : 1.0)
        .opacity(hideForZoom ? 0.0 : 1.0)
        .animation(.easeOut(duration: 0.14), value: hideForZoom)
        .allowsHitTesting(false)
        .onChangeCompatible(of: isLocked) { nowLocked in
            if nowLocked && !wasLocked {
                // Frame #119 cream-white bloom + Frame #120 elastic yellow bullseye pop
                lockImpactFlash = 1.0
                lockPopScale = 1.13
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.042) {
                    withAnimation(.easeOut(duration: 0.065)) {
                        lockImpactFlash = 0.0
                    }
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.68)) {
                        lockPopScale = 1.0
                    }
                }
            } else if !nowLocked {
                lockImpactFlash = 0.0
                lockPopScale = 1.0
            }
            wasLocked = nowLocked
        }
    }

    private struct ReticleGeometry {
        let projectedScreen: CGPoint?
        let effectiveTargetScreen: CGPoint?
        let isDocked: Bool
        let isLocked: Bool
        let approachTighten: CGFloat
    }

    private func resolvedGeometry(screenCenter: CGPoint) -> ReticleGeometry {
        guard hasActiveTargetPoint, let targetPoint = targetState.targetPoint else {
            return ReticleGeometry(
                projectedScreen: nil,
                effectiveTargetScreen: nil,
                isDocked: false,
                isLocked: false,
                approachTighten: 0
            )
        }
        let projectedScreen = ARFramingOverlayView.convertBufferPointToScreen(targetPoint, in: size)
        let targetScreen = TrackingGeometry.dock(projectedScreen, size: size)
        let isDocked = hypot(projectedScreen.x - targetScreen.x, projectedScreen.y - targetScreen.y) > 0.5

        let rawDist = hypot(targetScreen.x - screenCenter.x, targetScreen.y - screenCenter.y)
        let snapThreshold: CGFloat = 23.0
        let outerWellRadius: CGFloat = 36.0
        let innerCoreRadius: CGFloat = 11.0
        let isLocked = (targetState.isAligned || targetState.isSnapped || rawDist <= snapThreshold) && !isDocked
        let approachTighten: CGFloat = isDocked ? 0 : max(0.0, min(1.0, 1.0 - rawDist / 44.0))

        // C1-continuous cushioned magnetic well:
        // - Center gain = 0.35x (~3x tremor damping inside the bullseye)
        // - Outer seam at 36pt = 1.00x (zero boundary step)
        // - Peak slope = 1.22x (down from 2.30x tremor bounce near the ring lip)
        let effectiveScreen: CGPoint = {
            if isLocked && rawDist <= innerCoreRadius {
                return screenCenter
            }
            guard !isDocked, rawDist < outerWellRadius else {
                return targetScreen
            }
            let u = min(1.0, max(0.0, rawDist / outerWellRadius))
            let oneMinusU = 1.0 - u
            let radialScale = 1.0 - 0.65 * oneMinusU * oneMinusU
            return CGPoint(
                x: screenCenter.x + (targetScreen.x - screenCenter.x) * radialScale,
                y: screenCenter.y + (targetScreen.y - screenCenter.y) * radialScale
            )
        }()

        return ReticleGeometry(
            projectedScreen: projectedScreen,
            effectiveTargetScreen: effectiveScreen,
            isDocked: isDocked,
            isLocked: isLocked,
            approachTighten: approachTighten
        )
    }
}

// MARK: - Huawei Pura 80 Ultra 60/120fps 3-Phase AI Zoom Choreography Overlay

private struct PuraAIZoomChoreographyOverlay: View {
    @ObservedObject var zoomState: LiveZoomVisualState
    let size: CGSize
    let viewfinderCornerRadius: CGFloat

    /// Continuous 7-stop pastel-iridescent spectrum sampled directly from Huawei Pura 80 Ultra XMAGE frames.
    private static let pastelStops: [(u: Double, r: Double, g: Double, b: Double)] = [
        (0.00, 1.000, 0.878, 0.494), // Top: Warm Champagne Gold
        (0.16, 0.973, 0.682, 0.612), // Top-Right: Soft Rose Peach
        (0.32, 0.933, 0.580, 0.878), // Right: Delicate Orchid Rose
        (0.48, 0.722, 0.651, 0.973), // Bottom-Right: Soft Periwinkle Lavender
        (0.62, 0.478, 0.863, 0.965), // Bottom: Misty Aqua Cyan
        (0.80, 0.973, 0.651, 0.494), // Left: Warm Apricot Coral
        (1.00, 1.000, 0.878, 0.494)  // Wrap cleanly to Warm Gold
    ]

    private static let silkGradientStopCount: Int = 64

    var body: some View {
        if zoomState.phase != .idle && size.width > 8 && size.height > 8 {
            TimelineView(.animation) { _ in
                Canvas { context, canvasSize in
                    drawChoreography(in: &context, size: canvasSize, now: CACurrentMediaTime())
                }
            }
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }
    }

    private func drawChoreography(in context: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let totalAge = max(0.0, now - zoomState.phaseStartTime)
        let previewFrac = ZoomOpticalChoreographyMath.previewBoxFraction(
            startZoom: zoomState.startDisplayZoom,
            targetZoom: zoomState.targetDisplayZoom
        )

        let appear = Self.smoothstep(0.0, 0.14, totalAge)
        let boxFrac: CGFloat
        let logProg: Double
        let arrivalFade: Double

        switch zoomState.phase {
        case .idle:
            return

        case .previewFrame:
            let settleScale = 1.0 + 0.032 * (1.0 - appear)
            boxFrac = min(0.98, previewFrac * CGFloat(settleScale))
            logProg = 0.0
            arrivalFade = 1.0

        case .expanding:
            boxFrac = ZoomOpticalChoreographyMath.worldLockedBoxFraction(
                startZoom: zoomState.startDisplayZoom,
                targetZoom: zoomState.targetDisplayZoom,
                liveZoom: zoomState.liveDisplayZoom
            )
            logProg = ZoomOpticalChoreographyMath.opticalLogProgress(
                startZoom: zoomState.startDisplayZoom,
                targetZoom: zoomState.targetDisplayZoom,
                liveZoom: zoomState.liveDisplayZoom
            )
            arrivalFade = 1.0

        case .arrivalRim:
            let arrivalAge = max(0.0, now - zoomState.arrivalStartTime)
            boxFrac = 1.0
            logProg = 1.0
            arrivalFade = arrivalAge <= 0.45
                ? 1.0
                : (1.0 - Self.smoothstep(0.45, 1.10, arrivalAge))
        }

        let masterAlpha = appear * arrivalFade
        guard masterAlpha > 0.005 else { return }

        let cornerProg = Self.smoothstep(0.15, 1.0, logProg)
        let boxCorner = 14.0 + (viewfinderCornerRadius - 14.0) * CGFloat(cornerProg)

        let inset: CGFloat = 1.4
        let maxW = max(16.0, size.width - inset * 2.0)
        let maxH = max(16.0, size.height - inset * 2.0)
        let w = maxW * boxFrac
        let h = maxH * boxFrac
        let boxRect = CGRect(
            x: (size.width - w) * 0.5,
            y: (size.height - h) * 0.5,
            width: w,
            height: h
        )
        let safeCorner = max(2.0, min(boxCorner, min(w, h) * 0.45))

        // 1. Outward Circular Pinpoint Micro-Dot Shockwave (t = 0.08s -> 0.52s)
        //    0.00-0.08s: 4 silk corners appear first; 0.08-0.52s: center -> hollow ring -> corners -> dissolve
        let waveT = (totalAge - 0.08) / 0.44
        if waveT > 0.0 && waveT < 1.05 && arrivalFade > 0.05 {
            drawShockwaveDotMatrix(
                in: &context,
                rect: boxRect,
                cornerRadius: safeCorner,
                time: totalAge,
                waveT: waveT,
                logProg: logProg
            )
        }

        // 2. Single Continuous GPU Silk-Feathered Iridescent Perimeter Wave
        //    Zero hard-capped trimmedPath sticks: 64-stop conicGradient modulated by smooth C-infinity 4-lobe cosine wave.
        let roundedPath = Path(roundedRect: boxRect, cornerRadius: safeCorner, style: .continuous)
        let centerPt = CGPoint(x: boxRect.midX, y: boxRect.midY)

        let orbitPhase = (Double.pi * 0.25)
            + totalAge * (2.0 * Double.pi * 0.34)
            + Self.smoothstep(0.05, 0.85, logProg) * (Double.pi * 0.35)
        let lobePower = 2.4 + 0.9 * Self.smoothstep(0.05, 0.55, logProg)
        let rimMerge = Self.smoothstep(0.76, 1.0, logProg)
        let baseFloor = 0.04 * (1.0 - Self.smoothstep(0.05, 0.35, logProg))
        let hueRot = totalAge * (2.0 * Double.pi * 0.14)

        var auraStops: [Gradient.Stop] = []
        var coreStops: [Gradient.Stop] = []
        auraStops.reserveCapacity(Self.silkGradientStopCount + 1)
        coreStops.reserveCapacity(Self.silkGradientStopCount + 1)

        let invCount = 1.0 / Double(Self.silkGradientStopCount)
        for i in 0...Self.silkGradientStopCount {
            let loc = Double(i) * invCount
            // SwiftUI conicGradient angle=0 starts at +X and sweeps clockwise (matching Y-down atan2)
            let theta = loc * 2.0 * Double.pi
            let rawLobe = 0.5 + 0.5 * cos(4.0 * (theta - orbitPhase))
            let silkWave = pow(max(0.0, rawLobe), lobePower)
            let angularMask = (baseFloor + (1.0 - baseFloor) * silkWave) * (1.0 - rimMerge) + rimMerge

            let rawU = (theta - hueRot + Double.pi * 0.5) / (2.0 * Double.pi)
            let uAngle = rawU - floor(rawU)
            let rgb = Self.samplePastelRGB(u: uAngle)

            let auraAlpha = min(1.0, max(0.0, angularMask * 0.19 * masterAlpha))
            let coreAlpha = min(1.0, max(0.0, angularMask * 0.90 * masterAlpha))
            let specMix = min(0.32, pow(max(0.0, angularMask), 1.8) * 0.24)

            let coreR = rgb.r * (1.0 - specMix) + specMix
            let coreG = rgb.g * (1.0 - specMix) + specMix
            let coreB = rgb.b * (1.0 - specMix) + specMix

            let cgLoc = CGFloat(loc)
            auraStops.append(
                Gradient.Stop(
                    color: Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(auraAlpha),
                    location: cgLoc
                )
            )
            coreStops.append(
                Gradient.Stop(
                    color: Color(red: coreR, green: coreG, blue: coreB).opacity(coreAlpha),
                    location: cgLoc
                )
            )
        }

        let auraShading = GraphicsContext.Shading.conicGradient(
            Gradient(stops: auraStops),
            center: centerPt,
            angle: .zero
        )
        let coreShading = GraphicsContext.Shading.conicGradient(
            Gradient(stops: coreStops),
            center: centerPt,
            angle: .zero
        )

        // Pass 1: Airy whisper glow (subtle feathered halo, zero neon bloom)
        let auraWidth: CGFloat = 2.8 + 0.8 * CGFloat(rimMerge)
        context.stroke(
            roundedPath,
            with: auraShading,
            style: StrokeStyle(lineWidth: auraWidth, lineCap: .round, lineJoin: .round)
        )

        // Pass 2: Razor-thin continuous liquid-silk perimeter core
        let coreWidth: CGFloat = 1.25 + 0.30 * CGFloat(rimMerge)
        context.stroke(
            roundedPath,
            with: coreShading,
            style: StrokeStyle(lineWidth: coreWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawShockwaveDotMatrix(
        in context: inout GraphicsContext,
        rect: CGRect,
        cornerRadius: CGFloat,
        time: TimeInterval,
        waveT: Double,
        logProg: Double
    ) {
        let hw = Double(rect.width * 0.5)
        let hh = Double(rect.height * 0.5)
        guard hw > 10.0 && hh > 10.0 else { return }

        let cx = rect.midX
        let cy = rect.midY
        let cr = Double(cornerRadius)

        let clampedT = min(1.0, max(0.0, waveT))
        let rProgress = 1.0 - pow(1.0 - clampedT, 1.40)
        let rWave = hypot(hw, hh) * 1.12 * rProgress
        let bandSigma = max(1.0, min(hw, hh) * (0.16 + 0.12 * rProgress))

        let waveEnv = Self.smoothstep(0.0, 0.14, waveT)
            * (1.0 - Self.smoothstep(0.74, 1.03, waveT))
            * (1.0 - Self.smoothstep(0.18, 0.48, logProg))
        guard waveEnv > 0.015 else { return }

        let spacing = 4.6
        let margin = 3.5
        let halfCols = Int(ceil(hw / spacing))
        let halfRows = Int(ceil(hh / spacing))

        for row in -halfRows...halfRows {
            let dy = Double(row) * spacing
            if abs(dy) > hh - margin { continue }
            for col in -halfCols...halfCols {
                let dx = Double(col) * spacing
                if abs(dx) > hw - margin { continue }

                // Clip cleanly inside rounded box corners
                let qx = max(0.0, abs(dx) - (hw - margin - cr))
                let qy = max(0.0, abs(dy) - (hh - margin - cr))
                if qx > 0.0 && qy > 0.0 && hypot(qx, qy) > cr { continue }

                let dist = hypot(dx, dy)
                let delta = (dist - rWave) / bandSigma
                let ringVal = exp(-0.5 * delta * delta)
                if ringVal < 0.04 { continue }

                // Deterministic per-dot organic twinkle
                let rawHash = sin(Double(col) * 12.9898 + Double(row) * 78.233) * 43758.5453
                let seed = rawHash - floor(rawHash)
                let twinkle = 0.62 + 0.38 * (0.5 + 0.5 * sin(time * 11.0 - dist * 0.045 + seed * 6.283185))

                let alpha = waveEnv * pow(ringVal, 1.15) * twinkle * 0.72
                if alpha < 0.025 { continue }

                // Blend ~62% luminous pearl white + ~38% angular pastel tint matching perimeter light
                let angle = atan2(dy, dx)
                let rawU = (angle + Double.pi * 0.5) / (2.0 * Double.pi)
                let pastel = Self.samplePastelRGB(u: rawU - floor(rawU))
                let mixP = 0.32 + 0.22 * seed
                let dotColor = Color(
                    red: 1.0 * (1.0 - mixP) + pastel.r * mixP,
                    green: 1.0 * (1.0 - mixP) + pastel.g * mixP,
                    blue: 1.0 * (1.0 - mixP) + pastel.b * mixP
                )

                let dotR = CGFloat(0.38 + 0.42 * ringVal * twinkle)
                let px = cx + CGFloat(dx)
                let py = cy + CGFloat(dy)

                // Soft optical halo behind pinpoint dot
                let haloR = dotR * 1.85
                let haloRect = CGRect(x: px - haloR, y: py - haloR, width: haloR * 2.0, height: haloR * 2.0)
                context.fill(Path(ellipseIn: haloRect), with: .color(dotColor.opacity(alpha * 0.22)))

                // Crisp pinpoint core
                let coreRect = CGRect(x: px - dotR, y: py - dotR, width: dotR * 2.0, height: dotR * 2.0)
                context.fill(Path(ellipseIn: coreRect), with: .color(dotColor.opacity(alpha)))
            }
        }
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let denom = max(1e-6, e1 - e0)
        let t = min(1.0, max(0.0, (x - e0) / denom))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func samplePastelRGB(u: Double) -> (r: Double, g: Double, b: Double) {
        let clampedU = min(1.0, max(0.0, u))
        for idx in 0..<(pastelStops.count - 1) {
            let s0 = pastelStops[idx]
            let s1 = pastelStops[idx + 1]
            if clampedU <= s1.u {
                let f = smoothstep(s0.u, s1.u, clampedU)
                return (
                    r: s0.r + (s1.r - s0.r) * f,
                    g: s0.g + (s1.g - s0.g) * f,
                    b: s0.b + (s1.b - s0.b) * f
                )
            }
        }
        let first = pastelStops[0]
        return (first.r, first.g, first.b)
    }
}

// MARK: - AI Zoom Reveal Overlay (Public Compatibility Wrapper)
public struct ZoomRevealOverlay: View {
    @ObservedObject var viewModel: CameraViewModel
    let containerSize: CGSize

    public init(viewModel: CameraViewModel, containerSize: CGSize) {
        self.viewModel = viewModel
        self.containerSize = containerSize
    }

    public var body: some View {
        PuraAIZoomChoreographyOverlay(
            zoomState: viewModel.liveZoomVisualState,
            size: containerSize,
            viewfinderCornerRadius: viewModel.captureMode.isVideo ? 18 : 20
        )
    }
}

// MARK: - Multi-Mode Photographic Viewfinder Grid Overlay
struct ViewfinderGridOverlayView: View {
    let style: ViewfinderGridStyle
    let size: CGSize

    var body: some View {
        ZStack {
            gridPath
                .stroke(Color.black.opacity(0.28), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            gridPath
                .stroke(Color.white.opacity(0.46), style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
        }
        .allowsHitTesting(false)
    }

    private var gridPath: Path {
        Path { path in
            let w = size.width
            let h = size.height
            switch style {
            case .off:
                break

            case .ruleOfThirds:
                for frac in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    path.move(to: CGPoint(x: w * frac, y: 0))
                    path.addLine(to: CGPoint(x: w * frac, y: h))
                    path.move(to: CGPoint(x: 0, y: h * frac))
                    path.addLine(to: CGPoint(x: w, y: h * frac))
                }

            case .goldenRatio:
                for frac in [CGFloat(0.381966), CGFloat(0.618034)] {
                    path.move(to: CGPoint(x: w * frac, y: 0))
                    path.addLine(to: CGPoint(x: w * frac, y: h))
                    path.move(to: CGPoint(x: 0, y: h * frac))
                    path.addLine(to: CGPoint(x: w, y: h * frac))
                }

            case .diagonal:
                // 2 đường chéo chính + 2 đường vuông góc hài hòa (Harmonic Armature)
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: w, y: h))
                path.move(to: CGPoint(x: w, y: 0))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.move(to: CGPoint(x: 0, y: h * 0.5))
                path.addLine(to: CGPoint(x: w, y: h * 0.5))
                path.move(to: CGPoint(x: w * 0.5, y: 0))
                path.addLine(to: CGPoint(x: w * 0.5, y: h))

            case .square4x4:
                for i in 1...3 {
                    let frac = CGFloat(i) / 4.0
                    path.move(to: CGPoint(x: w * frac, y: 0))
                    path.addLine(to: CGPoint(x: w * frac, y: h))
                    path.move(to: CGPoint(x: 0, y: h * frac))
                    path.addLine(to: CGPoint(x: w, y: h * frac))
                }

            case .centerCrosshair:
                let cx = w * 0.5
                let cy = h * 0.5
                let arm = min(w, h) * 0.10
                path.move(to: CGPoint(x: cx - arm, y: cy))
                path.addLine(to: CGPoint(x: cx + arm, y: cy))
                path.move(to: CGPoint(x: cx, y: cy - arm))
                path.addLine(to: CGPoint(x: cx, y: cy + arm))
                // Khung căn trung tâm tỷ lệ 56%
                let insetX = w * 0.22
                let insetY = h * 0.22
                path.addRect(CGRect(x: insetX, y: insetY, width: w - insetX * 2, height: h - insetY * 2))
            }
        }
    }
}

// MARK: - AI Radar Scan Wave Sweep View (Hieu ung quet laser radar bo cuc AI - Phong cach SenseTime & Doka)
struct ScanRadarWaveSweepView: View {
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat

    @State private var sweepProgress: CGFloat = 0.0

    private var scanHeight: CGFloat {
        max(100, size.height - topInset - bottomInset)
    }

    var body: some View {
        let currentY = topInset + scanHeight * sweepProgress

        ZStack(alignment: .top) {
            // Luong sang toa mem gradient theo duong quet (Doka & Kapi radar tail)
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(red: 0.91, green: 0.82, blue: 0.96).opacity(0.0),
                    Color(red: 0.50, green: 0.93, blue: 1.00).opacity(0.04),
                    Color(red: 0.06, green: 0.91, blue: 1.00).opacity(0.12),
                    Color(red: 1.00, green: 0.85, blue: 0.40).opacity(0.22)
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: size.width, height: 64)
            .offset(y: currentY - 64)
            .mask(
                LinearGradient(
                    gradient: Gradient(stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .white, location: 0.15),
                        .init(color: .white, location: 0.85),
                        .init(color: .clear, location: 1.0)
                    ]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // Tia laser sang ruc tam quet
            Rectangle()
                .fill(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color(red: 0.06, green: 0.91, blue: 1.0).opacity(0.5), location: 0.12),
                            .init(color: Color(red: 1.0, green: 0.92, blue: 0.75), location: 0.5),
                            .init(color: Color(red: 0.06, green: 0.91, blue: 1.0).opacity(0.5), location: 0.88),
                            .init(color: .clear, location: 1.0)
                        ]),
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: size.width, height: 1.6)
                .shadow(color: Color(red: 0.06, green: 0.91, blue: 1.0).opacity(0.8), radius: 5, x: 0, y: 0)
                .shadow(color: Color.white.opacity(0.9), radius: 1.5, x: 0, y: 0)
                .offset(y: currentY)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(
                .easeInOut(duration: 1.9)
                .repeatForever(autoreverses: false)
            ) {
                sweepProgress = 1.0
            }
        }
    }
}
