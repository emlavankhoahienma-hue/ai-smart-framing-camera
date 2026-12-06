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

// MARK: - Apple Liquid Glass Sliding Mode Switcher (ẢNH / PRO / VIDEO — Tap & Interactive Drag + 5-Tap ẢNH Photobooth)
struct CameraModeSegmentedSwitcher: View {
    @ObservedObject var viewModel: CameraViewModel
    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @Namespace private var modeAnimationNamespace

    @State private var photoTabTapCount: Int = 0
    @State private var lastPhotoTabTapTime: TimeInterval = 0

    // Interactive 120 FPS Liquid Glass crystal lens state (iOS 17–18 `.layerEffect` + iOS 26 drag scrub)
    @State private var lensCenterX: CGFloat = 34.0
    @State private var activeLift: CGFloat = 0.0
    @State private var lensHalfWidth: CGFloat = 31.0
    @State private var isDraggingLens: Bool = false
    @State private var dragHasMoved: Bool = false
    @State private var lastDragX: CGFloat = 0.0
    @State private var hoveredMode: SwitcherMode? = nil
    @State private var tapPulseToken: Int = 0

    private static let trackPadding: CGFloat = 3.0
    private static let segmentWidth: CGFloat = 62.0
    private static let segmentSpacing: CGFloat = 2.0
    private static let trackHeight: CGFloat = 40.0
    private static let trackWidth: CGFloat = trackPadding * 2.0 + segmentWidth * 3.0 + segmentSpacing * 2.0 // 196pt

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

    private func commitModeSelection(_ item: SwitcherMode, fromTap: Bool) {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()

        withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
            switch item {
            case .photo:
                if viewModel.isPhotoboothModeActive {
                    photoTabTapCount = 0
                    viewModel.exitPhotoboothMode()
                    viewModel.selectCaptureMode(.photo)
                } else {
                    if activeSwitcherMode != .photo {
                        viewModel.selectCaptureMode(.photo)
                    }
                    if fromTap {
                        let now = CACurrentMediaTime()
                        if now - lastPhotoTabTapTime <= 1.45 {
                            photoTabTapCount += 1
                        } else {
                            photoTabTapCount = 1
                        }
                        lastPhotoTabTapTime = now

                        if photoTabTapCount >= 5 {
                            photoTabTapCount = 0
                            HapticFeedbackService.shared.triggerMedium()
                            viewModel.enterPhotoboothMode()
                        } else if photoTabTapCount >= 3 {
                            HapticFeedbackService.shared.triggerLight()
                            let remain = 5 - photoTabTapCount
                            viewModel.showHUDNotice("Chạm thêm \(remain) lần vào ẢNH để mở Photobooth")
                        }
                    } else {
                        photoTabTapCount = 0
                    }
                }
            case .proPhoto:
                photoTabTapCount = 0
                if viewModel.isPhotoboothModeActive { viewModel.exitPhotoboothMode() }
                viewModel.selectProPhotoMode()
            case .video:
                photoTabTapCount = 0
                if viewModel.isPhotoboothModeActive { viewModel.exitPhotoboothMode() }
                viewModel.selectCaptureMode(.video)
            }
        }
    }

    private func animateLensGlideTo(_ mode: SwitcherMode, pulseLift: Bool) {
        let targetX = centerX(for: mode)
        let travelDist = abs(targetX - lensCenterX)

        if pulseLift && travelDist > 4.0 && !envObserver.isReduceMotionEnabled {
            tapPulseToken &+= 1
            let token = tapPulseToken
            // Lift & stretch the crystal droplet as it glides over intermediate letters (`PRO`), then settle!
            withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                activeLift = 0.88
                lensHalfWidth = 34.5
            }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
                lensCenterX = targetX
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                guard tapPulseToken == token, !isDraggingLens else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                    activeLift = 0.0
                    lensHalfWidth = 31.0
                }
            }
        } else {
            withAnimation(envObserver.isReduceMotionEnabled ? .easeOut(duration: 0.16) : .spring(response: 0.32, dampingFraction: 0.78)) {
                lensCenterX = targetX
                activeLift = 0.0
                lensHalfWidth = 31.0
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

    // MARK: - iOS 26+ Native Apple Liquid Glass Tab Bar (Zero Emulation Overhead)
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var nativeIOS26ModeSwitcher: some View {
        let proAvailability = viewModel.featureAvailability(.proPhoto)
        let highlightMode = displayedHighlightedMode
        return GlassEffectContainer(spacing: 8) {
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
                                    .glassEffect(.regular.interactive(), in: Capsule())
                                    .glassEffectID("active_mode_glass_lens", in: modeAnimationNamespace)
                            }
                        }
                        .accessibilityLabel("Chế độ \(item.rawValue)")
                }
            }
            .padding(Self.trackPadding)
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .glassEffect(
                .regular.tint(Color.black.opacity(viewModel.visualCaptureMode.isVideo ? 0.22 : 0.34)),
                in: Capsule()
            )
            .contentShape(Capsule())
            .gesture(interactiveTabScrubGesture)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: highlightMode)
    }
    #endif

    // MARK: - iOS 17–18 120 FPS Crystal Magnifying Sliding Liquid Glass Switcher (Zero Vertical Seam, Alias-Free!)
    private var ios17LiquidGlassModeSwitcher: some View {
        let proAvailability = viewModel.featureAvailability(.proPhoto)
        let opticalActive = envObserver.isOpticalActive
        let highlightMode = displayedHighlightedMode

        return ZStack {
            // 1. Outer Floating Liquid Glass Track:
            //    - Photo/Pro over #000000: 120fps SwiftUI band-limited Dark Studio Crystal (0 IOSurface, 0 VRAM!)
            //    - Video over 9:16 live camera: seamless double-buffered IOSurface live refraction!
            LiquidGlassBackgroundSurface(
                role: .modeSwitcherTrack,
                variant: .regular,
                tint: AlignTheme.studioGlassTint,
                tintOpacity: 0.20,
                borderOpacity: 0.0,
                shapeKind: .capsule,
                interactive: false,
                backdropMode: .automatic
            )
            .frame(width: Self.trackWidth, height: Self.trackHeight)

            // 2. Crisp Typography Layer Refracted & Magnified at 120 FPS by unified `LiquidGlassSlidingLensModifier`
            //    (`.compositingGroup()` + full-bounds micro-alpha backing inside modifier guarantees ZERO child-tile seams!)
            HStack(spacing: Self.segmentSpacing) {
                ForEach(SwitcherMode.allCases) { item in
                    let isSelected = (highlightMode == item)
                    let isDisabledPro = (item == .proPhoto) && !proAvailability.isAvailable

                    Text(item.rawValue)
                        .font(.system(size: 11.4, weight: isSelected ? .bold : .semibold, design: .rounded))
                        .foregroundColor(
                            isSelected
                                ? .white
                                : (isDisabledPro ? Color.white.opacity(0.32) : Color.white.opacity(0.64))
                        )
                        .frame(width: Self.segmentWidth, height: 34)
                        .background {
                            if !opticalActive && isSelected {
                                Capsule()
                                    .fill(Color.white.opacity(0.18))
                                    .matchedGeometryEffect(id: "fallback_mode_pill", in: modeAnimationNamespace)
                            }
                        }
                        .accessibilityLabel("Chế độ \(item.rawValue)")
                }
            }
            .padding(Self.trackPadding)
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .modifier(
                LiquidGlassSlidingLensModifier(
                    lensCenterX: lensCenterX,
                    lensCenterY: Self.trackHeight * 0.5,
                    lensHalfWidth: lensHalfWidth,
                    lensHalfHeight: 16.8 + activeLift * 1.4,
                    activeLift: activeLift,
                    viewSize: CGSize(width: Self.trackWidth, height: Self.trackHeight),
                    lightDirXY: CGPoint(x: -0.46, y: -0.78),
                    isLiveZoomStyle: false,
                    isEnabled: opticalActive
                )
            )
        }
        .frame(width: Self.trackWidth, height: Self.trackHeight)
        .contentShape(Capsule())
        .gesture(interactiveTabScrubGesture)
        .onAppear {
            lensCenterX = centerX(for: activeSwitcherMode)
            activeLift = 0.0
            lensHalfWidth = 31.0
        }
        .onChangeCompatible(of: activeSwitcherMode) { nextMode in
            if !isDraggingLens && abs(lensCenterX - centerX(for: nextMode)) > 1.0 {
                animateLensGlideTo(nextMode, pulseLift: true)
            }
        }
    }

    // Unified Tap + Interactive Horizontal Finger Drag/Scrub Gesture (60/120 FPS fluid crystal tracking)
    private var interactiveTabScrubGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let locX = value.location.x
                if !isDraggingLens {
                    isDraggingLens = true
                    dragHasMoved = false
                    lastDragX = locX
                    hoveredMode = activeSwitcherMode
                    if !envObserver.isReduceMotionEnabled {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                            activeLift = 0.78
                            lensHalfWidth = 32.8
                        }
                    }
                }

                if abs(value.translation.width) >= 6.0 {
                    dragHasMoved = true
                    let minX = centerX(for: .photo)
                    let maxX = centerX(for: .video)
                    // Soft rubber-band resistance beyond outer tabs
                    let boundedX: CGFloat
                    if locX < minX {
                        boundedX = minX - (minX - locX) * 0.22
                    } else if locX > maxX {
                        boundedX = maxX + (locX - maxX) * 0.22
                    } else {
                        boundedX = locX
                    }

                    let velX = abs(locX - lastDragX)
                    lastDragX = locX
                    let targetStretchW = min(36.0, 32.5 + velX * 0.42)

                    withAnimation(.interactiveSpring(response: 0.14, dampingFraction: 0.82)) {
                        lensCenterX = boundedX
                        activeLift = 1.0
                        lensHalfWidth = targetStretchW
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
                animateLensGlideTo(finalVisualMode, pulseLift: !wasDrag)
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
            // 1. Sliding Track Slot (Active when dragging to left AI Compose dock)
            if isDraggingToAI {
                Capsule()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 76, height: 46)
                    .alignLiquidGlass(.regular, tintOpacity: 0.24, in: .capsule)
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
                            if viewModel.isUltraSharpEnabled && viewModel.captureMode == .photo && viewModel.featureAvailability(.ultraSharp).isAvailable {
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
            .alignLiquidGlass(hasReachedDock ? .clear : .regular, tintOpacity: hasReachedDock ? 0.14 : 0.22, in: .circle)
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
                    .alignLiquidGlass(.regular, tintOpacity: 0.22, in: .roundedRect(12.5), interactive: false)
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
        .buttonStyle(LiquidGlassOrbButtonStyle(variant: .regular, tintOpacity: 0.22, in: .circle, pressedScale: 0.91))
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
        .buttonStyle(
            LiquidGlassOrbButtonStyle(
                variant: activeHighlight ? .clear : .regular,
                tintOpacity: activeHighlight ? 0.14 : 0.22,
                in: .circle,
                pressedScale: 0.91
            )
        )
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
        .buttonStyle(
            LiquidGlassOrbButtonStyle(
                variant: activeHighlight ? .clear : .regular,
                tintOpacity: activeHighlight ? 0.14 : 0.22,
                in: .circle,
                pressedScale: 0.91
            )
        )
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
