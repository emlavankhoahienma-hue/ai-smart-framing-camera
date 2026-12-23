import SwiftUI
import QuartzCore
import UIKit

// MARK: - Camera Controls View (Minimalist Obsidian Pro + Apple Liquid Glass Edition)
public struct CameraControlsView: View {
    @ObservedObject var viewModel: CameraViewModel
    let compact: Bool

    public init(viewModel: CameraViewModel, compact: Bool = false) {
        self.viewModel = viewModel
        self.compact = compact
    }

    private var deckHeight: CGFloat { compact ? 148 : 156 }

    public var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            // Row 1: Balanced 3-Column Shutter Control Deck
            HStack(alignment: .center, spacing: 0) {
                // Left Column: Album Thumbnail
                HStack {
                    GalleryThumbnailButton(viewModel: viewModel)
                        .frame(width: 50, height: 50)
                    Spacer()
                }
                .frame(maxWidth: .infinity)

                // Center Column: Minimalist Shutter Button (Strictly Centered on Screen Axis)
                MainCaptureButton(viewModel: viewModel)
                    .frame(width: 80, height: 80)

                // Right Column: Camera Flip Button (Floating Liquid Glass Orb)
                HStack {
                    Spacer()
                    CameraFlipButton(viewModel: viewModel)
                        .frame(width: 50, height: 50)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, compact ? 16 : 22)

            // Row 2: AI Orb (Left) + Sliding Liquid Glass Mode Switcher (Center) + Film Orb (Right)
            HStack(alignment: .center, spacing: 0) {
                HStack {
                    AIViewfinderButton(viewModel: viewModel)
                        .frame(width: 44, height: 44)
                    Spacer()
                }
                .frame(maxWidth: .infinity)

                // Center: Apple-Style Sliding Crystal Liquid Glass Mode Switcher (ẢNH / PRO / VIDEO)
                CameraModeSegmentedSwitcher(viewModel: viewModel)

                HStack {
                    Spacer()
                    SelectedCameraBadgeButton(viewModel: viewModel)
                        .frame(width: 44, height: 44)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, compact ? 16 : 22)
            .padding(.bottom, 4)
        }
        .padding(.top, compact ? 2 : 4)
        .padding(.bottom, compact ? 4 : 6)
        .frame(height: deckHeight)
        .frame(maxWidth: .infinity)
        .background(
            Group {
                if viewModel.visualCaptureMode.isVideo {
                    Color.clear
                } else {
                    AlignTheme.studioCanvas
                        .ignoresSafeArea(edges: .bottom)
                }
            }
        )
        .overlay(alignment: .bottom) {
            if viewModel.isShowingFilmDrawer {
                VStack(spacing: 0) {
                    FilmPresetDrawer(viewModel: viewModel)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    Color.clear.frame(height: deckHeight).allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - Reliable Custom App Icon Component
public struct CustomAppIconView: View {
    let name: String
    let fallbackSF: String
    let size: CGFloat
    let color: Color

    @MainActor private static var iconCache: [String: UIImage?] = [:]

    @MainActor
    static func cachedBundleIcon(named name: String) -> UIImage? {
        if let entry = iconCache[name] {
            return entry
        }
        let img = UIImage(named: name) ?? Bundle.main.path(forResource: name, ofType: "png").flatMap { UIImage(contentsOfFile: $0) }
        iconCache[name] = img
        return img
    }

    public init(name: String, fallbackSF: String, size: CGFloat, color: Color = .white) {
        self.name = name
        self.fallbackSF = fallbackSF
        self.size = size
        self.color = color
    }

    public var body: some View {
        if let uiImage = Self.cachedBundleIcon(named: name) {
            Image(uiImage: uiImage)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .foregroundColor(color)
        } else {
            Image(systemName: fallbackSF)
                .font(.system(size: size * 0.70, weight: .bold))
                .foregroundColor(color)
        }
    }
}

// MARK: - Apple Liquid Glass Sliding Mode Switcher (ẢNH / PRO / VIDEO — Tap & Interactive Drag + 5-Tap Photobooth / 6-Tap Screen-Clean Live)
struct CameraModeSegmentedSwitcher: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @Namespace private var modeAnimationNamespace

    @State private var photoTabTapState = PhotoTabMultiTapStateMachine()
    @State private var pendingPhotoboothWorkItem: DispatchWorkItem? = nil

    // Interactive 120 FPS Liquid Glass crystal droplet state (iOS 17–18 padded `.layerEffect` + iOS 26 drag scrub)
    @State private var lensCenterX: CGFloat = 34.0
    @State private var activeLift: CGFloat = 0.0
    @State private var lensHalfWidth: CGFloat = 31.0
    @State private var lensHalfHeight: CGFloat = 16.5
    @State private var lightDirX: CGFloat = -0.42
    @State private var isDraggingLens: Bool = false
    @State private var dragHasMoved: Bool = false
    @State private var lastDragX: CGFloat = 0.0
    @State private var lastDragTime: CFTimeInterval = 0.0
    @State private var hoveredMode: SwitcherMode? = nil

    private static let trackPadding: CGFloat = 3.0
    private static let segmentWidth: CGFloat = 62.0
    private static let segmentSpacing: CGFloat = 2.0
    private static let trackHeight: CGFloat = 40.0
    private static let trackWidth: CGFloat = trackPadding * 2.0 + segmentWidth * 3.0 + segmentSpacing * 2.0 // 196pt
    // Extra 14pt outer canvas padding on ALL 4 sides lets the held water droplet expand cleanly above & below
    // the 40pt track with ZERO top/bottom clipping and ZERO border clamping artifacts!
    private static let canvasPad: CGFloat = 14.0
    private static let canvasWidth: CGFloat = trackWidth + canvasPad * 2.0   // 224pt
    private static let canvasHeight: CGFloat = trackHeight + canvasPad * 2.0 // 68pt
    private static let restHalfW: CGFloat = 31.0
    private static let restHalfH: CGFloat = 16.5
    private static let heldHalfW: CGFloat = 35.0
    private static let heldHalfH: CGFloat = 22.8

    private enum SwitcherMode: String, CaseIterable, Identifiable, Equatable {
        case photo = "ẢNH"
        case proPhoto = "PRO"
        case video = "VIDEO"

        var id: String { rawValue }

        var index: Int {
            switch self {
            case .photo: return 0
            case .proPhoto: return 1
            case .video: return 2
            }
        }

        static func from(index: Int) -> SwitcherMode {
            switch index {
            case 1: return .proPhoto
            case 2: return .video
            default: return .photo
            }
        }
    }

    private var activeSwitcherMode: SwitcherMode {
        if viewModel.visualCaptureMode.isVideo { return .video }
        return viewModel.isVisualProPhotoSelected ? .proPhoto : .photo
    }

    private var displayedHighlightedMode: SwitcherMode {
        hoveredMode ?? activeSwitcherMode
    }

    private func centerX(for mode: SwitcherMode) -> CGFloat {
        Self.trackPadding
            + CGFloat(mode.index) * (Self.segmentWidth + Self.segmentSpacing)
            + Self.segmentWidth * 0.5
    }

    private func modeForLocalX(_ x: CGFloat) -> SwitcherMode {
        let clamped = max(0, min(Self.trackWidth, x))
        let third = Self.trackWidth / 3.0
        if clamped < third { return .photo }
        if clamped < third * 2.0 { return .proPhoto }
        return .video
    }

    private func resetPhotoMultiTap() {
        pendingPhotoboothWorkItem?.cancel()
        pendingPhotoboothWorkItem = nil
        photoTabTapState.reset()
    }

    private func commitModeSelection(_ item: SwitcherMode, fromTap: Bool) {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()

        withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
            switch item {
            case .photo:
                if viewModel.isPhotoboothModeActive {
                    resetPhotoMultiTap()
                    viewModel.exitPhotoboothMode()
                    viewModel.selectCaptureMode(.photo)
                } else {
                    if activeSwitcherMode != .photo {
                        viewModel.selectCaptureMode(.photo)
                    }
                    if fromTap {
                        pendingPhotoboothWorkItem?.cancel()
                        pendingPhotoboothWorkItem = nil
                        let action = photoTabTapState.registerTap(at: CACurrentMediaTime())
                        switch action {
                        case .none:
                            break
                        case .hintPhotobooth(let remain):
                            HapticFeedbackService.shared.triggerLight()
                            viewModel.showHUDNotice("Chạm thêm \(remain) lần: Photobooth · \(remain + 1) lần: Live khử màn hình")
                        case .schedulePhotoboothOrAwaitSixth:
                            HapticFeedbackService.shared.triggerLight()
                            let work = DispatchWorkItem {
                                if photoTabTapState.commitPendingFifthTapIfStillWaiting() {
                                    HapticFeedbackService.shared.triggerMedium()
                                    viewModel.enterPhotoboothMode()
                                }
                            }
                            pendingPhotoboothWorkItem = work
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + PhotoTabMultiTapStateMachine.fifthTapSettleWindow,
                                execute: work
                            )
                        case .triggerScreenCleanLiveToggle:
                            HapticFeedbackService.shared.triggerMedium()
                            viewModel.toggleScreenCleanLiveMode()
                        }
                    } else {
                        resetPhotoMultiTap()
                    }
                }
            case .proPhoto:
                resetPhotoMultiTap()
                if viewModel.isPhotoboothModeActive { viewModel.exitPhotoboothMode() }
                viewModel.selectProPhotoMode()
            case .video:
                resetPhotoMultiTap()
                if viewModel.isPhotoboothModeActive { viewModel.exitPhotoboothMode() }
                viewModel.selectCaptureMode(.video)
            }
        }
    }

    private func animateLensGlideTo(_ mode: SwitcherMode, fromTap: Bool) {
        let targetX = centerX(for: mode)
        let travel = targetX - lensCenterX
        let reduceMotion = envObserver.isReduceMotionEnabled

        if fromTap && abs(travel) > 4.0 && !reduceMotion {
            // Smooth fluid spring settle with gentle horizontal momentum (zero artificial asyncAfter timer!)
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                lensCenterX = targetX
                activeLift = 0.0
                lensHalfWidth = Self.restHalfW
                lensHalfHeight = Self.restHalfH
                lightDirX = -0.42
            }
        } else {
            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.74)) {
                lensCenterX = targetX
                activeLift = 0.0
                lensHalfWidth = Self.restHalfW
                lensHalfHeight = Self.restHalfH
                lightDirX = -0.42
            }
        }
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            nativeIOS26ModeSwitcher
        } else {
            ios17LiquidGlassModeSwitcher
        }
        #else
        ios17LiquidGlassModeSwitcher
        #endif
    }

    // MARK: - iOS 26+ Native Apple Liquid Glass Tab Bar (Entire Panel + Morphing Active Lens)
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var nativeIOS26ModeSwitcher: some View {
        let proAvailability = viewModel.featureAvailability(.proPhoto)
        let highlightMode = displayedHighlightedMode
        let isVideoLiveBackdrop = viewModel.visualCaptureMode.isVideo
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: Self.segmentSpacing) {
                ForEach(SwitcherMode.allCases) { item in
                    let isSelected = (highlightMode == item)
                    let isDisabledPro = (item == .proPhoto) && !proAvailability.isAvailable

                    Text(item.rawValue)
                        .font(.system(size: 11.4, weight: isSelected ? .bold : .semibold, design: .rounded))
                        .foregroundColor(
                            isSelected
                                ? .white
                                : (isDisabledPro ? Color.white.opacity(0.32) : Color.white.opacity(0.62))
                        )
                        .frame(width: Self.segmentWidth, height: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.clear)
                                    .glassEffect(.clear.interactive(), in: Capsule())
                                    .glassEffectID("active_mode_glass_lens", in: modeAnimationNamespace)
                            }
                        }
                        .accessibilityLabel("Chế độ \(item.rawValue)")
                }
            }
            .padding(Self.trackPadding)
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .glassEffect(
                .regular
                    .tint(Color.black.opacity(isVideoLiveBackdrop ? 0.18 : 0.30))
                    .interactive(),
                in: Capsule()
            )
            .scaleEffect(isDraggingLens && !envObserver.isReduceMotionEnabled ? 1.022 : 1.0)
            .contentShape(Capsule())
            .gesture(interactiveTabScrubGesture)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.76), value: highlightMode)
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDraggingLens)
    }
    #endif

    // MARK: - iOS 17–18 120 FPS Unified Two-Body Liquid Glass Panel + Sliding Droplet (0 IOSurface, 0 CAMetalLayer, 0 Color Fringes!)
    private var ios17LiquidGlassModeSwitcher: some View {
        let proAvailability = viewModel.featureAvailability(.proPhoto)
        let opticalActive = envObserver.isOpticalActive
        let highlightMode = displayedHighlightedMode
        let isVideoLiveBackdrop = viewModel.visualCaptureMode.isVideo

        return Color.clear
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .background {
                // Live native hardware blur behind the glass panel ONLY in 9:16 Video mode (outside .compositingGroup() so UIVisualEffectView stays live!)
                if isVideoLiveBackdrop {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .frame(width: Self.trackWidth, height: Self.trackHeight)
                }
            }
            .overlay {
                // Unified 224x68pt padded canvas:
                // - When opticalActive == true: our single-pass 120 FPS Metal shader renders BOTH the entire outer 196x40pt
                //   Liquid Glass Panel (sculpted convex meniscus bevel, directional dual-arc catchlights & caustic rim coupling)
                //   AND the inner sliding crystal water droplet that refracts BOTH the outer glass rim and the 3 labels!
                // - When opticalActive == false (Reduce Transparency / User OFF / Thermal Critical): clean native flat fallback.
                ZStack {
                    if !opticalActive {
                        Capsule()
                            .fill(isVideoLiveBackdrop ? Color.black.opacity(0.32) : Color(white: 0.11).opacity(0.95))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.6)
                            )
                            .frame(width: Self.trackWidth, height: Self.trackHeight)
                    }

                    // Crisp Typography Layer
                    HStack(spacing: Self.segmentSpacing) {
                        ForEach(SwitcherMode.allCases) { item in
                            let isSelected = (highlightMode == item)
                            let isDisabledPro = (item == .proPhoto) && !proAvailability.isAvailable

                            Text(item.rawValue)
                                .font(.system(size: 11.4, weight: isSelected ? .bold : .semibold, design: .rounded))
                                .foregroundColor(
                                    isSelected
                                        ? .white
                                        : (isDisabledPro ? Color.white.opacity(0.32) : Color.white.opacity(0.62))
                                )
                                .frame(width: Self.segmentWidth, height: 34)
                                .background {
                                    if !opticalActive && isSelected {
                                        Capsule()
                                            .fill(Color.white.opacity(0.16))
                                            .matchedGeometryEffect(id: "fallback_mode_pill", in: modeAnimationNamespace)
                                    }
                                }
                                .accessibilityLabel("Chế độ \(item.rawValue)")
                        }
                    }
                    .padding(Self.trackPadding)
                    .frame(width: Self.trackWidth, height: Self.trackHeight)
                }
                .frame(width: Self.canvasWidth, height: Self.canvasHeight)
                .modifier(
                    LiquidGlassSlidingLensModifier(
                        lensCenterX: lensCenterX + Self.canvasPad,
                        lensCenterY: Self.canvasHeight * 0.5,
                        lensHalfWidth: lensHalfWidth,
                        lensHalfHeight: lensHalfHeight,
                        activeLift: activeLift,
                        viewSize: CGSize(width: Self.canvasWidth, height: Self.canvasHeight),
                        panelHalfSize: CGSize(width: Self.trackWidth * 0.5, height: Self.trackHeight * 0.5),
                        lightDirXY: CGPoint(x: lightDirX, y: -0.82),
                        isVideoBackdrop: isVideoLiveBackdrop,
                        isLiveZoomStyle: false,
                        isEnabled: opticalActive
                    )
                )
                .allowsHitTesting(false)
            }
            .contentShape(Capsule())
            .gesture(interactiveTabScrubGesture)
            .onAppear {
                lensCenterX = centerX(for: activeSwitcherMode)
                activeLift = 0.0
                lensHalfWidth = Self.restHalfW
                lensHalfHeight = Self.restHalfH
                lightDirX = -0.42
            }
            .onChangeCompatible(of: activeSwitcherMode) { nextMode in
                if !isDraggingLens && abs(lensCenterX - centerX(for: nextMode)) > 1.0 {
                    animateLensGlideTo(nextMode, fromTap: true)
                }
            }
    }

    // Unified Tap + Interactive Horizontal Finger Drag/Scrub Gesture (120 FPS velocity-coupled volume-preserving liquid physics)
    private var interactiveTabScrubGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let locX = value.location.x
                let now = CACurrentMediaTime()
                let reduceMotion = envObserver.isReduceMotionEnabled

                if !isDraggingLens {
                    isDraggingLens = true
                    dragHasMoved = false
                    lastDragX = locX
                    lastDragTime = now
                    hoveredMode = activeSwitcherMode
                    if !reduceMotion {
                        // Finger-down immediately melts resting pill into an expanded crystal-clear water droplet!
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.68)) {
                            activeLift = 1.0
                            lensHalfWidth = Self.heldHalfW
                            lensHalfHeight = Self.heldHalfH
                        }
                    }
                }

                if abs(value.translation.width) >= 5.0 {
                    dragHasMoved = true
                    let minX = centerX(for: .photo)
                    let maxX = centerX(for: .video)
                    // Organic rubber-band resistance beyond outer tabs
                    let boundedX: CGFloat
                    if locX < minX {
                        boundedX = minX - (minX - locX) * 0.20
                    } else if locX > maxX {
                        boundedX = maxX + (locX - maxX) * 0.20
                    } else {
                        boundedX = locX
                    }

                    let dt = max(1.0 / 120.0, now - lastDragTime)
                    let signedVelX = (locX - lastDragX) / CGFloat(dt)
                    lastDragX = locX
                    lastDragTime = now

                    // Volume-preserving horizontal liquid stretch & subtle vertical squash + velocity specular shimmer
                    let stretch = reduceMotion ? 0.0 : min(5.5, abs(signedVelX) * 0.0085)
                    let targetW = Self.heldHalfW + stretch
                    let targetH = max(19.6, Self.heldHalfH - stretch * 0.36)
                    let targetLightX = max(-0.72, min(-0.10, -0.42 + (signedVelX / 900.0) * 0.30))

                    withAnimation(.interactiveSpring(response: 0.14, dampingFraction: 0.78)) {
                        lensCenterX = boundedX
                        activeLift = 1.0
                        lensHalfWidth = targetW
                        lensHalfHeight = targetH
                        lightDirX = targetLightX
                    }

                    let candidate = modeForLocalX(locX)
                    if candidate != hoveredMode {
                        hoveredMode = candidate
                        let tick = UISelectionFeedbackGenerator()
                        tick.prepare()
                        tick.selectionChanged()
                    }
                }
            }
            .onEnded { value in
                let wasDrag = dragHasMoved
                let resolvedTarget: SwitcherMode = wasDrag
                    ? (hoveredMode ?? modeForLocalX(value.location.x))
                    : modeForLocalX(value.location.x)

                isDraggingLens = false
                dragHasMoved = false
                hoveredMode = nil

                let proAvail = viewModel.featureAvailability(.proPhoto)
                let finalVisualMode: SwitcherMode = (resolvedTarget == .proPhoto && !proAvail.isAvailable)
                    ? activeSwitcherMode
                    : resolvedTarget

                commitModeSelection(resolvedTarget, fromTap: !wasDrag)
                animateLensGlideTo(finalVisualMode, fromTap: !wasDrag)
            }
    }
}

// MARK: - Minimalist Shutter Button (Clean Machined Hardware Ring & Core + Liquid Glass AI Dock)
struct MainCaptureButton: View {
    @ObservedObject var viewModel: CameraViewModel
    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingToAI: Bool = false
    @State private var hasReachedDock: Bool = false
    @State private var isTouchingShutter: Bool = false

    var body: some View {
        Group {
            if viewModel.visualCaptureMode.isVideo {
                videoRecordControl
            } else {
                photoCaptureControl
            }
        }
        .allowsHitTesting(!viewModel.isModeTransitionInFlight)
    }

    // MARK: - Photo Capture Control
    private var photoCaptureControl: some View {
        ZStack {
            // 1. Sliding Track Slot (Active when dragging to left AI Compose dock — Clean Dark Studio Capsule)
            if isDraggingToAI {
                Capsule()
                    .fill(Color(white: 0.14).opacity(0.92))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.55))
                    .frame(width: 76, height: 46)
                    .offset(x: -30)
                    .opacity(trackOpacity)
                    .animation(.easeOut(duration: 0.15), value: dragOffset)
            }

            // 2. AI Compose Left Dock Target (Coordinate -56pt)
            aiComposeDockTarget

            // 3. Central Minimalist Machined Hardware Shutter (Intentionally Non-Glass!)
            minimalistPhotoShutter
        }
        .frame(width: 160, height: 80)
    }

    // MARK: - Video Record Control
    private var videoRecordControl: some View {
        minimalistVideoShutter
            .frame(width: 80, height: 80)
    }

    // MARK: - Machined Tactile Photo Shutter (Crisp Outer Ring & Subtle Ivory Core)
    private var minimalistPhotoShutter: some View {
        ZStack {
            Circle()
                .stroke(shutterRingBorderColor, lineWidth: 2.6)
                .frame(width: 74, height: 74)

            Circle()
                .fill(AlignTheme.studioInkPrimary)
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(0.10), lineWidth: 0.8)
                        .padding(1)
                )
                .frame(width: 60, height: 60)
                .offset(x: dragOffset)
                .scaleEffect((isTouchingShutter || viewModel.isShutterPressing) ? 0.91 : 1.0)

            if viewModel.isPhotoboothSequenceRunning {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AlignTheme.studioRecordRed)
                    .frame(width: 22, height: 22)
                    .offset(x: dragOffset)
            } else if viewModel.photoboothIsWaitingCameraResume {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioCanvas))
                    .scaleEffect(0.92)
                    .offset(x: dragOffset)
            } else if case .capturing = viewModel.aiSessionState {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioCanvas))
                    .scaleEffect(0.92)
                    .offset(x: dragOffset)
            }
        }
        .contentShape(Circle())
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isTouchingShutter)
        .gesture(dragAndTapGesture(isForVideo: false))
        .accessibilityLabel("Nút chụp ảnh: Chạm để chụp, giữ kéo sang trái để bật AI Bố cục")
    }

    // MARK: - Machined Tactile Video Shutter (Crisp Outer Ring & Matte Crimson Core)
    private var minimalistVideoShutter: some View {
        Button(action: {
            viewModel.toggleVideoRecording()
        }) {
            ZStack {
                Circle()
                    .stroke(AlignTheme.studioInkPrimary, lineWidth: 2.6)
                    .frame(width: 74, height: 74)

                if viewModel.isRecordingVideo {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AlignTheme.studioRecordRed)
                        .frame(width: 26, height: 26)
                        .animation(.spring(response: 0.25, dampingFraction: 0.74), value: viewModel.isRecordingVideo)
                } else {
                    Circle()
                        .fill(AlignTheme.studioRecordRed)
                        .frame(width: 60, height: 60)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassTactileButtonStyle(pressedScale: 0.94))
        .accessibilityLabel("Nút quay video: Chạm để bắt đầu hoặc dừng quay")
    }

    // MARK: - Gesture Handler (Tap & Drag to AI Dock for Photo Mode)
    private func dragAndTapGesture(isForVideo: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let transX = value.translation.width
                if !isTouchingShutter {
                    isTouchingShutter = true
                    HapticFeedbackService.shared.triggerShutterHalfPress()
                }

                if !isForVideo && !viewModel.isPhotoboothModeActive && transX < -6 && viewModel.featureAvailability(.aiComposition).isAvailable {
                    isDraggingToAI = true
                    if transX < -56 {
                        dragOffset = -56 + (transX + 56) * 0.25
                    } else {
                        dragOffset = transX
                    }

                    let reached = dragOffset <= -42
                    if reached && !hasReachedDock {
                        hasReachedDock = true
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                    } else if !reached && hasReachedDock {
                        hasReachedDock = false
                    }
                } else if transX > 0 {
                    isDraggingToAI = false
                    hasReachedDock = false
                    dragOffset = min(14, transX * 0.20)
                } else {
                    dragOffset = 0
                    isDraggingToAI = false
                    hasReachedDock = false
                }
            }
            .onEnded { value in
                let transX = value.translation.width
                let transY = value.translation.height
                let didReachDock = hasReachedDock || dragOffset <= -42

                if didReachDock && !isForVideo {
                    let generator = UIImpactFeedbackGenerator(style: .heavy)
                    generator.prepare()
                    generator.impactOccurred()

                    viewModel.attemptFeature(.aiComposition) {
                        if viewModel.aiSessionState.isSessionActive || viewModel.isAIComposeV2SessionActive {
                            viewModel.cancelAISession()
                        } else {
                            viewModel.startAISession()
                        }
                    }
                } else if !isDraggingToAI && abs(transX) < 14 && abs(transY) < 14 {
                    if isForVideo {
                        viewModel.toggleVideoRecording()
                    } else if viewModel.isPhotoboothModeActive {
                        viewModel.startPhotoboothCaptureOrSequence()
                    } else {
                        if viewModel.aiSessionState != .capturing {
                            if !viewModel.isDirectRAWEnabled && viewModel.isUltraSharpEnabled && viewModel.captureMode == .photo && viewModel.featureAvailability(.ultraSharp).isAvailable {
                                viewModel.performUltraSharpPhotoCapture()
                            } else {
                                viewModel.takePhotoManual()
                            }
                        }
                    }
                }

                withAnimation(.spring(response: 0.30, dampingFraction: 0.74)) {
                    dragOffset = 0
                    isDraggingToAI = false
                    hasReachedDock = false
                    isTouchingShutter = false
                }
            }
    }

    private var shutterRingBorderColor: Color {
        AlignTheme.studioInkPrimary
    }

    private var trackOpacity: Double {
        let offsetVal = abs(Double(dragOffset))
        let progress = (offsetVal - 6.0) / 30.0
        return min(1.0, max(0.0, progress))
    }

    private var dockOpacity: Double {
        guard isDraggingToAI else { return 0.0 }
        let offsetVal = abs(Double(dragOffset))
        let progress = (offsetVal - 6.0) / 25.0
        return min(1.0, max(0.0, progress))
    }

    private var dockScale: CGFloat {
        guard isDraggingToAI else { return 0.82 }
        let progress = min(CGFloat(1.0), abs(dragOffset) / CGFloat(56.0))
        return CGFloat(0.85) + progress * CGFloat(0.25)
    }

    // MARK: - AI Compose Left Dock Target (Crystal Liquid Glass Droplet)
    private var aiComposeDockTarget: some View {
        HStack {
            ZStack {
                Image(systemName: "viewfinder")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(hasReachedDock ? .white : AlignTheme.studioInkPrimary.opacity(0.86))
                    .scaleEffect(hasReachedDock ? 1.12 : 1.0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hasReachedDock)
            }
            .frame(width: 44, height: 44)
            .background(
                Circle()
                    .fill(hasReachedDock ? Color.white.opacity(0.20) : Color(white: 0.14).opacity(0.92))
                    .overlay(Circle().strokeBorder(Color.white.opacity(hasReachedDock ? 0.22 : 0.12), lineWidth: 0.55))
            )
            .offset(x: -56)
            .scaleEffect(dockScale)
            .opacity(dockOpacity)
            .animation(.easeOut(duration: 0.15), value: isDraggingToAI)

            Spacer()
        }
    }
}

// MARK: - Gallery Thumbnail Button (Clean Glass-Edge Photo Squircle — Never Blurs the Thumbnail!)
struct GalleryThumbnailButton: View {
    @ObservedObject var viewModel: CameraViewModel

    private var hasThumbPhoto: Bool {
        viewModel.latestAlbumThumbnail != nil || viewModel.latestCapturedPhoto != nil
    }

    var body: some View {
        Button(action: {
            let haptic = UISelectionFeedbackGenerator()
            haptic.prepare()
            haptic.selectionChanged()
            viewModel.isShowingGallerySheet = true
        }) {
            ZStack {
                if let thumb = viewModel.latestAlbumThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
                        .overlay(
                            // Whisper-thin directional top-left specular glass edge sheen (matches sibling glass orbs)
                            RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.38),
                                            Color.white.opacity(0.05),
                                            Color.white.opacity(0.16)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                        .shadow(color: Color.black.opacity(0.28), radius: 5, x: 0, y: 2)
                } else if let photo = viewModel.latestCapturedPhoto {
                    Image(decorative: photo.processedImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.38),
                                            Color.white.opacity(0.05),
                                            Color.white.opacity(0.16)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                        .shadow(color: Color.black.opacity(0.28), radius: 5, x: 0, y: 2)
                } else {
                    ZStack {
                        CustomAppIconView(
                            name: "iconnutxemanhganday",
                            fallbackSF: "photo.on.rectangle",
                            size: 20,
                            color: AlignTheme.studioInkPrimary.opacity(0.84)
                        )
                    }
                    .frame(width: 46, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                            .fill(AlignTheme.studioSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.55)
                            )
                    )
                }
            }
            .frame(width: 50, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(LiquidGlassTactileButtonStyle(pressedScale: 0.92))
        .accessibilityLabel("Mở thư viện ảnh")
    }
}

// MARK: - Camera Flip Button (Crafted Floating Liquid Glass Orb with 180° Spin)
struct CameraFlipButton: View {
    @ObservedObject var viewModel: CameraViewModel
    @State private var flipDegrees: Double = 0

    var body: some View {
        let availability = viewModel.featureAvailability(.cameraFlip)
        Button(action: {
            viewModel.attemptFeature(.cameraFlip) {
                viewModel.switchCamera { didSwitch in
                    guard didSwitch else { return }
                    let haptic = UISelectionFeedbackGenerator()
                    haptic.prepare()
                    haptic.selectionChanged()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                        flipDegrees += 180
                    }
                }
            }
        }) {
            ZStack {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.94))
                    .rotationEffect(.degrees(flipDegrees))
            }
            .frame(width: 46, height: 46)
            .contentShape(Circle())
        }
        .buttonStyle(CleanStudioOrbButtonStyle(isHighlighted: false, pressedScale: 0.91))
        .frame(width: 50, height: 50)
        .opacity(availability.isAvailable ? 1.0 : 0.36)
        .accessibilityLabel("Đổi camera trước và sau")
    }
}

// MARK: - AI Viewfinder Button (Crafted Liquid Glass Orb with Subtle Active Halo)
struct AIViewfinderButton: View {
    @ObservedObject var viewModel: CameraViewModel

    var body: some View {
        let availability = viewModel.featureAvailability(.aiComposition)
        let activeHighlight = availability.isAvailable && isPulsing

        Button(action: {
            viewModel.attemptFeature(.aiComposition) {
                let haptic = UIImpactFeedbackGenerator(style: .medium)
                haptic.prepare()
                haptic.impactOccurred()
                if viewModel.aiSessionState.isSessionActive || viewModel.isAIComposeV2SessionActive {
                    viewModel.cancelAISession()
                } else {
                    viewModel.startAISession()
                }
            }
        }) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    if activeHighlight {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 40, height: 40)
                    }

                    if let uiImage = CustomAppIconView.cachedBundleIcon(named: "nutAI") {
                        Image(uiImage: uiImage)
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 21, height: 21)
                            .foregroundColor(activeHighlight ? .white : AlignTheme.studioInkPrimary.opacity(0.88))
                    } else if let altImage = CustomAppIconView.cachedBundleIcon(named: "nuticonbocuc") {
                        Image(uiImage: altImage)
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 21, height: 21)
                            .foregroundColor(activeHighlight ? .white : AlignTheme.studioInkPrimary.opacity(0.88))
                    } else {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(activeHighlight ? .white : AlignTheme.studioInkPrimary.opacity(0.88))
                    }
                }
                .frame(width: 40, height: 40)

                if activeHighlight {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 1.0))
                        .offset(x: 1, y: -1)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(CleanStudioOrbButtonStyle(isHighlighted: activeHighlight, pressedScale: 0.91))
        .frame(width: 44, height: 44)
        .animation(.easeOut(duration: 0.18), value: activeHighlight)
        .opacity(availability.isAvailable ? 1.0 : 0.34)
        .accessibilityLabel(availability.isAvailable ? "Nút AI Bố cục" : (availability.detailReason ?? "AI Bố cục đang khóa"))
    }

    private var isPulsing: Bool {
        if viewModel.isAIComposeV2SessionActive { return true }
        switch viewModel.aiSessionState {
        case .analyzing, .targetPlaced, .alignmentPerfect:
            return true
        default:
            return false
        }
    }
}

// MARK: - Selected Camera Mini Badge Button (Symmetric Crafted Liquid Glass Orb)
public struct SelectedCameraBadgeButton: View {
    @ObservedObject var viewModel: CameraViewModel

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    private var isHighlighted: Bool {
        viewModel.isShowingFilmDrawer
            || viewModel.isFilmSimulationActive
            || !viewModel.effectiveVintageLightLeak.isIdentity
            || viewModel.effectiveVintageDateStampStyle.isEnabled
    }

    public var body: some View {
        let availability = viewModel.featureAvailability(.filmColor)
        let activeHighlight = availability.isAvailable && isHighlighted

        Button(action: {
            viewModel.attemptFeature(.filmColor) {
                HapticFeedbackService.shared.triggerSelectionChange()
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    viewModel.isShowingFilmDrawer.toggle()
                }
            }
        }) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    if activeHighlight {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 40, height: 40)
                    }

                    if viewModel.isFilmSimulationActive,
                       let camIcon = VintageCameraIconCache.shared.icon(named: viewModel.selectedFilmPreset.cameraIconAssetName) {
                        Image(uiImage: camIcon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 26, height: 24)
                    } else {
                        AlignFilmLookIcon(
                            isOn: activeHighlight,
                            color: activeHighlight ? .white : AlignTheme.studioInkPrimary.opacity(0.88)
                        )
                        .scaleEffect(0.82)
                    }
                }
                .frame(width: 40, height: 40)

                if activeHighlight {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 1.0))
                        .offset(x: 1, y: -1)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(CleanStudioOrbButtonStyle(isHighlighted: activeHighlight, pressedScale: 0.91))
        .frame(width: 44, height: 44)
        .opacity(availability.isAvailable ? 1.0 : 0.34)
        .accessibilityLabel(viewModel.isFilmSimulationActive ? "Bảng màu máy ảnh \(viewModel.selectedFilmPreset.displayName)" : "Màu giả lập đang tắt, chạm để mở bảng màu")
    }
}

// MARK: - Camera Card View (Delegates to Studio-Lit 3D Hardware Camera Card)
public struct CameraCardView: View {
    let preset: FilmPreset
    let isSelected: Bool

    public init(preset: FilmPreset, isSelected: Bool) {
        self.preset = preset
        self.isSelected = isSelected
    }

    public var body: some View {
        VintageHardwareCameraCard(preset: preset, isSelected: isSelected)
    }
}

// MARK: - Film Preset Drawer (Redesigned Dazz-Style Vintage Camera Shelf + Light Leak + Date Stamp + Sample Look)
public struct FilmPresetDrawer: View {
    @ObservedObject var viewModel: CameraViewModel

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VintageCameraDrawerView(viewModel: viewModel)
    }
}
