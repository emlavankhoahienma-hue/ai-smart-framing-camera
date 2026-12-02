import SwiftUI
import UIKit
import AVFoundation

/// Works in the space SwiftUI has already inset away from the status bar and
/// Home Indicator. The live preview and every overlay receive one exact size.
struct CameraFormFactorLayout {
    let availableSize: CGSize
    let safeAreaInsets: EdgeInsets
    var isVideo: Bool = false

    var isCompact: Bool { availableSize.height < 700 || availableSize.width < 375 }
    var topHorizontalPadding: CGFloat { availableSize.width < 375 ? 8 : (availableSize.width < 390 ? 10 : 14) }
    var topVerticalPadding: CGFloat {
        isCompact ? 2 : min(18, max(4, (availableSize.height - 700) * 0.12))
    }
    var topBottomPadding: CGFloat { isCompact ? 4 : 6 }
    var controlDeckHeight: CGFloat { isCompact ? 148 : 156 }
    var minimumGap: CGFloat { isCompact ? 4 : 8 }
    var bottomComfort: CGFloat {
        safeAreaInsets.bottom >= 20 ? (isCompact ? 8 : 14) : (isCompact ? 6 : 10)
    }
    var photoViewfinderSize: CGSize {
        let widthLimit = max(1, availableSize.width - 12)
        let heightLimit = max(1, availableSize.height - 44 - topVerticalPadding -
                              topBottomPadding - controlDeckHeight - bottomComfort - minimumGap)
        let height = min(widthLimit * 4.0 / 3.0, heightLimit)
        return CGSize(width: height * 3.0 / 4.0, height: height)
    }

    /// Khung hình 9:16 toàn chiều rộng cho chế độ Quay Video (chuẩn iOS Camera gốc):
    /// Khớp chính xác tỷ lệ 9:16 (0.5625) của video 1080p/4K -> 0px viền đen 2 bên, 1.000x đúng tiêu cự (không crop ảo 1.33x-1.6x).
    var videoViewfinderSize: CGSize {
        let targetAspect: CGFloat = 9.0 / 16.0
        let fullScreenHeight = max(1, availableSize.height + safeAreaInsets.top + safeAreaInsets.bottom)
        let width = max(1, availableSize.width)
        let idealHeight = width / targetAspect
        if idealHeight <= fullScreenHeight + 1.0 {
            return CGSize(width: width, height: idealHeight)
        } else {
            return CGSize(width: fullScreenHeight * targetAspect, height: fullScreenHeight)
        }
    }

    var viewfinderSize: CGSize {
        isVideo ? videoViewfinderSize : photoViewfinderSize
    }

    var topBarBottomY: CGFloat {
        topVerticalPadding + 44 + topBottomPadding
    }

    var deckTopY: CGFloat {
        availableSize.height - controlDeckHeight - bottomComfort
    }

    var viewfinderTopY: CGFloat {
        if isVideo {
            let vidH = videoViewfinderSize.height
            // Trên iPhone hiện đại (X/XS/12-16/Pro Max): đặt ngay dưới thanh Top Bar (không bị Top Bar che)
            if topBarBottomY + vidH <= availableSize.height + safeAreaInsets.bottom * 0.35 {
                return topBarBottomY
            }
            // Trên màn hình 16:9 ngắn (iPhone SE): căn giữa trọn màn hình 9:16, thanh trên và dưới nổi mờ phía trên
            let fullScreenHeight = availableSize.height + safeAreaInsets.top + safeAreaInsets.bottom
            return (fullScreenHeight - vidH) * 0.5 - safeAreaInsets.top
        } else {
            let middleSpan = max(0, deckTopY - topBarBottomY)
            return topBarBottomY + max(0, (middleSpan - photoViewfinderSize.height) * 0.5)
        }
    }

    var videoOverlapsTopBar: Bool {
        isVideo && (topBarBottomY > viewfinderTopY + 1.0)
    }

    var viewfinderCornerRadius: CGFloat {
        if isVideo {
            return videoOverlapsTopBar ? 0 : 18
        }
        return 20
    }

    var histogramWidth: CGFloat {
        availableSize.width < 380 ? 46 : min(62, availableSize.width * 0.15)
    }
    var viewfinderTopInset: CGFloat { max(6, min(12, viewfinderSize.height * 0.02)) }
    var viewfinderBottomInset: CGFloat { max(8, min(14, viewfinderSize.height * 0.025)) }

    /// Tự động bù phần chồng lấn thanh Top Bar (trên iPhone SE 16:9) để HUD trên-trong-khung-ngắm luôn lộ rõ.
    var viewfinderTopOverlayInset: CGFloat {
        let topOverlap = max(0, topBarBottomY - viewfinderTopY)
        return topOverlap + viewfinderTopInset
    }

    /// Tự động đẩy nút Zoom (.5 | 1x | 2 | 3) lên ngay phía trên Bottom Control Deck khi quay Video 9:16 toàn chiều rộng.
    var viewfinderBottomOverlayInset: CGFloat {
        let vfBottomY = viewfinderTopY + viewfinderSize.height
        let deckOverlap = max(0, vfBottomY - deckTopY)
        return deckOverlap + viewfinderBottomInset
    }
}

extension View {
    @ViewBuilder
    func onChangeCompatible<Value: Equatable>(of value: Value,
                                              perform action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value, initial: false) { _, newValue in action(newValue) }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

// MARK: - Camera Main View (Monochrome Carbon & Smoked Glass Pro Edition)
public struct CameraMainView: View {
    @StateObject private var viewModel = CameraViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var isBlinkingRed: Bool = false

    public init() {}

    // Simulator UI Snapshot Harness (hoàn toàn không ảnh hưởng máy thật nếu không có launch argument)
    private static let isUISnapshotMode: Bool = ProcessInfo.processInfo.arguments.contains("-UI_SNAPSHOT_MODE")

    private static var snapshotScreen: String {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-UI_SNAPSHOT_SCREEN"), idx + 1 < args.count {
            return args[idx + 1]
        }
        return "main_photo"
    }

    private static var snapshotBackdropPath: String? {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-UI_SNAPSHOT_BG"), idx + 1 < args.count {
            return args[idx + 1]
        }
        return nil
    }

    private static var snapshotSettingsTab: SettingsSheetTab {
        switch snapshotScreen {
        case "settings_ai": return .ai
        case "settings_advanced": return .advanced
        default: return .capture
        }
    }

    private let canvasBackground = AlignTheme.studioCanvas

    public var body: some View {
        GeometryReader { geometry in
            let visualIsVideo = viewModel.visualCaptureMode.isVideo
            let layout = CameraFormFactorLayout(availableSize: geometry.size,
                                                safeAreaInsets: geometry.safeAreaInsets,
                                                isVideo: visualIsVideo)
            ZStack {
                // 1. Pure Matte Carbon Canvas
                canvasBackground
                    .ignoresSafeArea()

                if (!viewModel.isShowingPermissionGate && viewModel.hasCameraPermission) || Self.isUISnapshotMode {
                    let isPhotoStylePadActive = viewModel.isShowingPhotographicStylePad
                        && !visualIsVideo
                        && !viewModel.isCameraHibernating

                    ZStack(alignment: .top) {
                        // 1. Single Persistent Viewfinder (3:4 in Photo/Pro, Full-Width Exact 9:16 in Video — 0 black bars, 1.000x true FOV)
                        ZStack {
                            if Self.isUISnapshotMode {
                                UISnapshotBackdropView(imagePath: Self.snapshotBackdropPath)
                            } else {
                                CameraPreviewView(viewModel: viewModel)
                            }

                            // Realtime Film Atmosphere Overlay
                            if viewModel.isFilmSimulationActive {
                                FilmViewfinderAtmosphereOverlay(preset: viewModel.selectedFilmPreset)
                                    .opacity(viewModel.filmSimulationIntensity)
                            }

                            // AR AI Framing Lines & Reticle
                            ARFramingOverlayView(viewModel: viewModel)

                            // Optional Zoom Debug Overlay (default OFF in Settings -> Bố cục)
                            if viewModel.isZoomDebugOverlayEnabled {
                                ZoomDebugOverlayView(viewModel: viewModel)
                            }

                            // Optional Tracking Performance Debug HUD (default OFF in Settings -> Bố cục)
                            if viewModel.isTrackingPerfHUDEnabled {
                                TrackingPerfDebugHUDView(perfState: viewModel.trackingPerfHUDState)
                            }

                            // Rangefinder Windowed Zoom Overlay (Khớp trực tiếp 1:1 khung ngắm 3:4 Photo hoặc 9:16 Video)
                            if viewModel.isWindowedZoomActive {
                                GeometryReader { proxy in
                                    WindowedZoomOverlayView(viewModel: viewModel, containerSize: proxy.size)
                                        .frame(width: proxy.size.width, height: proxy.size.height)
                                }
                                .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                            }

                            // Dual Concurrent Camera PIP Overlay
                            if viewModel.isDualCameraActive {
                                DualCameraPIPOverlayView(
                                    viewModel: viewModel,
                                    containerSize: layout.viewfinderSize,
                                    topSafeInset: layout.viewfinderTopOverlayInset + 6,
                                    bottomSafeInset: layout.viewfinderBottomOverlayInset + 44
                                )
                                .transition(.scale(scale: 0.90).combined(with: .opacity))
                            }

                            // 360° Horizon Lock HUD Badge (Borderless Frosted Monochrome)
                            if viewModel.isHorizonLockEnabled {
                                VStack {
                                    HStack {
                                        Spacer()
                                        HStack(spacing: 5) {
                                            Image(systemName: "level.fill")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundColor(.white)
                                            Text("360°")
                                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                .foregroundColor(.white)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule()
                                                .fill(.ultraThinMaterial)
                                                .overlay(Capsule().fill(Color.black.opacity(0.40)))
                                        )
                                        .padding(.top, (viewModel.isProPhotoModeEnabled && !viewModel.captureMode.isVideo) ? 72 : max(12, layout.viewfinderTopOverlayInset))
                                        .padding(.trailing, 12)
                                    }
                                    Spacer()
                                }
                                .transition(.opacity)
                            }

                            // Ultra Sharp Progress HUD & Cancel Button (Borderless Frosted Monochrome)
                            if let progressText = viewModel.ultraSharpProgressString {
                                VStack {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                            .scaleEffect(0.74)

                                        Text(progressText)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(.white)
                                            .lineLimit(1)

                                        Button(action: {
                                            viewModel.cancelUltraSharpCapture()
                                        }) {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundColor(.white.opacity(0.82))
                                                .frame(width: 22, height: 22)
                                                .background(Circle().fill(Color.white.opacity(0.14)))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.leading, 13)
                                    .padding(.trailing, 7)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule()
                                            .fill(.ultraThinMaterial)
                                            .overlay(Capsule().fill(Color.black.opacity(0.44)))
                                    )
                                    .padding(.top, max(14, layout.viewfinderTopOverlayInset + 2))
                                    Spacer()
                                }
                                .transition(.opacity)
                            }

                            // GPU Smoked-Glass Mode Transition Veil (eliminates black flash & aspect pop during Photo <-> Video switch)
                            if viewModel.isModeTransitionVeilVisible && !Self.isUISnapshotMode {
                                Rectangle()
                                    .fill(.ultraThinMaterial)
                                    .overlay(AlignTheme.studioCanvas.opacity(0.32))
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }

                            // Standby when AVFoundation is configuring
                            if !Self.isUISnapshotMode && (viewModel.isCameraHibernating || !viewModel.isCameraReady) {
                                CameraHibernationStandbyView()
                                    .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                                if !viewModel.isCameraHibernating {
                                    VStack(spacing: 8) {
                                        Spacer()
                                        Text("Đang kết nối camera")
                                            .font(.caption.weight(.medium))
                                            .foregroundColor(AlignTheme.studioInkSecondary)
                                        Button("Thử lại") {
                                            viewModel.requestPermissionsAndStart()
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.white)
                                        .padding(.bottom, max(32, layout.viewfinderBottomOverlayInset + 20))
                                    }
                                }
                            }
                        }
                        .frame(width: layout.viewfinderSize.width,
                               height: layout.viewfinderSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: layout.viewfinderCornerRadius, style: .continuous))
                        // In-Viewfinder Stereo Audio VU Level Meter (Top Leading)
                        .overlay(alignment: .topLeading) {
                            if viewModel.showAudioLevelMeter && !viewModel.isCameraHibernating && viewModel.captureMode.isVideo {
                                AudioVULevelMeterView(levels: viewModel.audioLevels)
                                    .padding(.top, layout.viewfinderTopOverlayInset)
                                    .padding(.leading, 10)
                                    .transition(.opacity)
                            }
                        }
                        // Expanded Pro RGB + Luma Scope HUD (chỉ khi người dùng tự chạm mở thanh Histogram) & Photographic Styles 2D Quick Trigger (gọn thoáng ở góc trên phải)
                        .overlay(alignment: .topTrailing) {
                            let proTopOffset: CGFloat = (viewModel.isProPhotoModeEnabled && !visualIsVideo) ? 64 : 0
                            let horizonOffset: CGFloat = viewModel.isHorizonLockEnabled ? 34 : 0

                            if !isPhotoStylePadActive && !viewModel.isPhotoboothModeActive {
                                VStack(alignment: .trailing, spacing: 8) {
                                    if viewModel.showHistogramInViewfinder && viewModel.isHistogramBarExpanded && !viewModel.isCameraHibernating {
                                        ProHistogramExpandedHUDView(viewModel: viewModel)
                                            .transition(.scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity))
                                    }
                                    if !visualIsVideo &&
                                       !viewModel.isProPhotoModeEnabled &&
                                       !viewModel.isCameraHibernating &&
                                       !viewModel.isWindowedZoomActive {
                                        PhotographicStyleQuickTriggerButton(viewModel: viewModel)
                                            .transition(.scale(scale: 0.90, anchor: .topTrailing).combined(with: .opacity))
                                    }
                                }
                                .padding(.top, layout.viewfinderTopOverlayInset + proTopOffset + horizonOffset)
                                .padding(.trailing, 10)
                            }
                        }
                        // Unobstructed Viewfinder Swipe Overlay khi bật Photographic Styles hoặc Photobooth Studio
                        .overlay {
                            if isPhotoStylePadActive {
                                PhotographicStylesViewfinderOverlay(
                                    viewModel: viewModel,
                                    topInset: layout.viewfinderTopOverlayInset,
                                    bottomInset: layout.viewfinderBottomOverlayInset
                                )
                                .transition(.opacity)
                            } else if viewModel.isPhotoboothModeActive && !viewModel.captureMode.isVideo {
                                PhotoboothViewfinderOverlay(
                                    viewModel: viewModel,
                                    topInset: layout.viewfinderTopOverlayInset,
                                    bottomInset: layout.viewfinderBottomOverlayInset
                                )
                                .transition(.opacity)
                            }
                        }
                        // Top Viewfinder Overlays (Pro Photo Telemetry / Video Timer / AI Status)
                        .overlay(alignment: .top) {
                            VStack(spacing: 6) {
                                if !isPhotoStylePadActive && viewModel.isProPhotoModeEnabled && !viewModel.captureMode.isVideo && !viewModel.isCameraHibernating {
                                    ProPhotoTelemetryHUDView(viewModel: viewModel)
                                        .transition(.move(edge: .top).combined(with: .opacity))
                                }

                                if viewModel.isRecordingVideo {
                                    videoRecordingHUD
                                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                                }

                                AIStatusHUDView(viewModel: viewModel)
                            }
                            .padding(.top, layout.viewfinderTopOverlayInset)
                        }
                        // Live 35mm Glowing Quartz Dot-Matrix Date Stamp Overlay (Vertical Left for Dazz LED 90s, Bottom-Right for Classic/Compact)
                        .overlay(alignment: viewModel.effectiveVintageDateStampStyle == .retroLED ? .bottomLeading : .bottomTrailing) {
                            if !viewModel.isCameraHibernating && viewModel.effectiveVintageDateStampStyle.isEnabled {
                                let isVerticalLeft = (viewModel.effectiveVintageDateStampStyle == .retroLED)
                                let stampBottomPadding: CGFloat = (viewModel.isProPhotoModeEnabled && !viewModel.captureMode.isVideo)
                                    ? max(82, layout.viewfinderBottomOverlayInset + 72)
                                    : (isPhotoStylePadActive ? 16 : (viewModel.isPhotoboothModeActive ? max(66, layout.viewfinderBottomOverlayInset + 56) : max(54, layout.viewfinderBottomOverlayInset + 44)))
                                VintageDateStampViewfinderOverlay(viewModel: viewModel)
                                    .padding(isVerticalLeft ? .leading : .trailing, isVerticalLeft ? 18 : 14)
                                    .padding(.bottom, stampBottomPadding)
                            }
                        }
                        // Bottom In-Viewfinder Smoked Glass QR Link Pill + Zoom Capsule / Pro Photo Manual Deck
                        .overlay(alignment: .bottom) {
                            if !viewModel.isWindowedZoomActive && !isPhotoStylePadActive && !viewModel.isPhotoboothModeActive {
                                VStack(spacing: 8) {
                                    if let qr = viewModel.detectedQRCode, !viewModel.isCameraHibernating {
                                        QRCodeFloatingBannerPill(
                                            qrCode: qr,
                                            totalCount: viewModel.detectedQRCodes.count,
                                            activeIndex: viewModel.activeQRCodeIndex,
                                            maxWidth: min(layout.viewfinderSize.width - 24, 336),
                                            onPrimaryTap: { viewModel.handleDetectedQRCodePrimaryAction(qr) },
                                            onShowAllTap: {
                                                viewModel.haptics.triggerSelectionChange()
                                                viewModel.isShowingQRMultiListSheet = true
                                            },
                                            onCopyTap: { viewModel.copyDetectedQRCode(qr) },
                                            onDismissTap: { viewModel.dismissCurrentQRCode() }
                                        )
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                    }

                                    if viewModel.isProPhotoModeEnabled && !visualIsVideo && !viewModel.isCameraHibernating {
                                        ProPhotoManualDeckView(viewModel: viewModel)
                                            .transition(.move(edge: .bottom).combined(with: .opacity))
                                    } else {
                                        VStack(spacing: 10) {
                                            PuraLiveZoomFloatingLabel(zoomState: viewModel.liveZoomVisualState)
                                            ViewfinderZoomSelectorPill(viewModel: viewModel)
                                        }
                                    }
                                }
                                .padding(.bottom, (viewModel.isProPhotoModeEnabled && !visualIsVideo) ? max(6, layout.viewfinderBottomOverlayInset - 2) : layout.viewfinderBottomOverlayInset)
                                .animation(.spring(response: 0.28, dampingFraction: 0.84), value: viewModel.detectedQRCode?.rawValue)
                            }
                        }
                        .position(
                            x: geometry.size.width * 0.5,
                            y: layout.viewfinderTopY + layout.viewfinderSize.height * 0.5
                        )
                        .animation(.spring(response: 0.28, dampingFraction: 0.90), value: visualIsVideo)
                        .animation(.easeOut(duration: 0.16), value: viewModel.isModeTransitionVeilVisible)
                        .zIndex(0)

                        // 2. Persistent Top Toolbar + Bottom Control Deck Chrome (Stands Still, Translucent over 9:16 Video)
                        VStack(spacing: 0) {
                            Group {
                                if isPhotoStylePadActive {
                                    PhotographicStylesTopHUDBar(viewModel: viewModel, compact: layout.isCompact)
                                        .transition(.opacity)
                                } else if viewModel.isPhotoboothModeActive && !viewModel.captureMode.isVideo {
                                    PhotoboothTopBar(viewModel: viewModel, compact: layout.isCompact)
                                        .transition(.opacity)
                                } else {
                                    TopCameraBar(viewModel: viewModel, histogramWidth: layout.histogramWidth)
                                        .transition(.opacity)
                                }
                            }
                            .frame(height: 44)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, layout.topHorizontalPadding)
                            .padding(.top, layout.topVerticalPadding)
                            .padding(.bottom, layout.topBottomPadding)
                            .background(
                                Group {
                                    if layout.videoOverlapsTopBar {
                                        LinearGradient(
                                            colors: [Color.black.opacity(0.55), Color.black.opacity(0.0)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                        .ignoresSafeArea(edges: .top)
                                    }
                                }
                            )
                            .animation(.easeInOut(duration: 0.22), value: isPhotoStylePadActive)

                            Spacer(minLength: 0)

                            // Unified Tactile Bottom Control Deck (hoặc Photographic Styles Control Pad khi đang bật)
                            Group {
                                if isPhotoStylePadActive {
                                    PhotographicStylesBottomControlDeck(viewModel: viewModel, compact: layout.isCompact)
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                } else {
                                    CameraControlsView(viewModel: viewModel, compact: layout.isCompact)
                                        .transition(.opacity)
                                }
                            }
                            .frame(height: layout.controlDeckHeight)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, layout.bottomComfort)
                            .background(
                                Group {
                                    if visualIsVideo && !isPhotoStylePadActive {
                                        LinearGradient(
                                            colors: [
                                                Color.black.opacity(0.30),
                                                Color.black.opacity(0.58)
                                            ],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                        .ignoresSafeArea(edges: .bottom)
                                    }
                                }
                            )
                            .animation(.spring(response: 0.30, dampingFraction: 0.84), value: isPhotoStylePadActive)
                        }
                        .zIndex(20)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .transition(.opacity.combined(with: .scale(scale: 1.015)))
                } else {
                    CameraPermissionOnboardingView(viewModel: viewModel)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .transition(.opacity)
                }

                // Low-Light Selfie Screen Flash Overlay (Warm 3000K soft flattering light)
                if viewModel.isScreenFlashOverlayVisible {
                    Color(red: 1.0, green: 0.96, blue: 0.90)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .zIndex(999)
                }

                // Self-Timer Countdown Center Display
                if viewModel.countdownSecondsRemaining > 0 {
                    ZStack {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(AlignTheme.studioGlassTint.opacity(0.55)))
                            .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
                            .frame(width: 86, height: 86)
                        Text("\(viewModel.countdownSecondsRemaining)")
                            .font(.system(size: 42, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }
                    .transition(.scale.combined(with: .opacity))
                    .zIndex(500)
                }

                // Kho Chức Năng Backdrop & Smoked Frosted Glass Sheet
                if viewModel.isFunctionDrawerOpen {
                    Color.black.opacity(0.36)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                viewModel.isFunctionDrawerOpen = false
                            }
                        }
                        .transition(.opacity)
                        .zIndex(600)

                    CameraFunctionDrawerView(viewModel: viewModel)
                        .zIndex(601)
                }

                // Abnormal Exit Crash Forensics Bar (Compact Monochrome Frosted Glass, 0 yellow)
                if viewModel.showAbnormalExitBanner && !Self.isUISnapshotMode {
                    VStack {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.circle")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.86))
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Phiên trước bị đóng đột ngột")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text(CameraLogger.lastCrashHeadlineSummary())
                                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                        .foregroundColor(Color.white.opacity(0.74))
                                        .lineLimit(2)
                                }

                                Spacer(minLength: 4)

                                Button {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        viewModel.showAbnormalExitBanner = false
                                    }
                                    CameraLogger.acknowledgeAbnormalExitBanner()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.76))
                                        .frame(width: 24, height: 24)
                                        .background(Circle().fill(Color.white.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 8) {
                                Button {
                                    viewModel.showAbnormalExitBanner = false
                                    viewModel.isShowingCrashDiagnosticsSheet = true
                                } label: {
                                    Text("Xem log")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.white)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    UIPasteboard.general.string = CameraLogger.readPreviousSessionQuickCopy(maxLines: 90)
                                    viewModel.showHUDNotice("Đã copy log gần nhất")
                                } label: {
                                    Text("Copy log")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.black.opacity(0.68))
                                )
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, max(54, geometry.safeAreaInsets.top + 8))

                        Spacer()
                    }
                    .zIndex(750)
                }

                // Live Stress Test HUD Pill (>= 30 cycles memory telemetry, Borderless Monochrome)
                if viewModel.isRunningStressTest {
                    VStack {
                        HStack(spacing: 9) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.76)
                            Text(viewModel.stressTestStatusText)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Button("Dừng") {
                                viewModel.cancelLifecycleStressTest()
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6.5)
                        .background(
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(Color.black.opacity(0.56)))
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, max(8, geometry.safeAreaInsets.top + 6))

                        Spacer()
                    }
                    .zIndex(760)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .sheet(isPresented: $viewModel.isShowingSettings) {
            SettingsSheetView(viewModel: viewModel, initialTab: Self.snapshotSettingsTab)
        }
        .sheet(isPresented: $viewModel.isShowingCrashDiagnosticsSheet) {
            PreviousSessionLogSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isShowingMasterWatermarkConfig) {
            MasterWatermarkConfigSheet(viewModel: viewModel)
        }
        .sheet(item: $viewModel.qrDetailSheetTarget) { qr in
            QRCodeDetailSheetView(
                qrCode: qr,
                onCopy: { viewModel.copyDetectedQRCode(qr) },
                onCopyCustom: { text, notice in viewModel.copyCustomQRText(text, notice: notice) },
                onOpenURL: { url in UIApplication.shared.open(url) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingQRMultiListSheet) {
            QRCodeMultiListSheetView(
                codes: viewModel.detectedQRCodes,
                activeRawValue: viewModel.detectedQRCode?.rawValue,
                onSelectFocus: { qr in viewModel.selectQRCode(qr) },
                onCopy: { qr in viewModel.copyDetectedQRCode(qr) },
                onCopyCustom: { text, notice in viewModel.copyCustomQRText(text, notice: notice) },
                onOpenURL: { url in UIApplication.shared.open(url) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $viewModel.compositionPreviewPresentation) { presentation in
            CompositionPreviewSheet(choices: viewModel.localCompositionChoices,
                onSelect: viewModel.selectCompositionPreview,
                onCancel: { viewModel.cancelCompositionPreview(id: presentation.id) })
                .onDisappear { viewModel.compositionPreviewDidDismiss(id: presentation.id) }
        }
        .sheet(isPresented: $viewModel.isCompositionRuleSheetPresented) {
            CompositionRuleSheet(viewModel: viewModel)
        }
        .fullScreenCover(isPresented: $viewModel.isShowingGallerySheet) {
            PhotoGallerySheetView(viewModel: viewModel)
        }
        .fullScreenCover(isPresented: $viewModel.isShowingPhotoDetail) {
            if let latest = viewModel.latestCapturedPhoto {
                CapturedPhotoPreviewView(item: latest, viewModel: viewModel)
            }
        }
        .fullScreenCover(isPresented: $viewModel.isShowingPhotoboothEditor) {
            PhotoboothEditorSheetView(viewModel: viewModel)
        }
        .fullScreenCover(isPresented: $viewModel.isShowingVideoPreview) {
            if let videoURL = viewModel.recordedVideoURL {
                VideoPreviewSheetView(videoURL: videoURL, viewModel: viewModel)
            }
        }
        .onAppear {
            CameraLogger.lifecycle("VIEW_APPEAR", detail: "CameraMainView", category: .general)
            if Self.isUISnapshotMode {
                viewModel.applyUISnapshotState(screen: Self.snapshotScreen)
            } else {
                viewModel.evaluatePermissionsOnLaunch()
            }
        }
        .onDisappear {
            CameraLogger.lifecycle("VIEW_DISAPPEAR", detail: "CameraMainView", category: .general)
        }
        .onChangeCompatible(of: viewModel.isRecordingVideo) { isRecording in
            if isRecording {
                withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                    isBlinkingRed = true
                }
            } else {
                isBlinkingRed = false
            }
        }
        .onChangeCompatible(of: scenePhase) { newPhase in
            if !Self.isUISnapshotMode {
                viewModel.handleScenePhaseChange(newPhase)
            }
        }
    }

    // MARK: - Video Recording Timer Badge
    private var videoRecordingHUD: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AlignTheme.studioRecordRed)
                .frame(width: 7, height: 7)
                .opacity(isBlinkingRed ? 1.0 : 0.30)

            Text(viewModel.videoRecordingTimeString)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5.5)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Color.black.opacity(0.42)))
        )
    }
}

// MARK: - Simulator UI Snapshot Backdrop (Rendered ONLY under -UI_SNAPSHOT_MODE)
private struct UISnapshotBackdropView: View {
    let imagePath: String?

    var body: some View {
        if let path = imagePath, let img = UIImage(contentsOfFile: path) {
            Image(uiImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .clipped()
        } else {
            // Subtle warm studio architectural backdrop for realistic glass-blur inspection
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.84, green: 0.82, blue: 0.78),
                        Color(red: 0.62, green: 0.58, blue: 0.52),
                        Color(red: 0.28, green: 0.22, blue: 0.17)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                VStack {
                    Spacer()
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.34, green: 0.25, blue: 0.18), Color(red: 0.18, green: 0.13, blue: 0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(height: 190)
                }
            }
        }
    }
}

// MARK: - Six Dots Icon (Custom Vector 3x2 Grid for Kho Chức Năng Drawer)
public struct SixDotsIcon: View {
    var color: Color = .white
    public init(color: Color = .white) {
        self.color = color
    }
    public var body: some View {
        HStack(spacing: 3.5) {
            VStack(spacing: 3.5) {
                Circle().fill(color).frame(width: 3.5, height: 3.5)
                Circle().fill(color).frame(width: 3.5, height: 3.5)
            }
            VStack(spacing: 3.5) {
                Circle().fill(color).frame(width: 3.5, height: 3.5)
                Circle().fill(color).frame(width: 3.5, height: 3.5)
            }
            VStack(spacing: 3.5) {
                Circle().fill(color).frame(width: 3.5, height: 3.5)
                Circle().fill(color).frame(width: 3.5, height: 3.5)
            }
        }
    }
}

// MARK: - Top Camera Bar (Balanced Twin Smoked-Glass Capsules + Center Telemetry)
struct TopCameraBar: View {
    @ObservedObject var viewModel: CameraViewModel
    let histogramWidth: CGFloat

    var body: some View {
        ZStack {
            // Center: Quiet Tabular Exposure / Mode Telemetry Pill
            HStack(spacing: 5) {
                if viewModel.isVisualProPhotoSelected {
                    Text("PRO")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 0.7, height: 10)
                }

                HStack(spacing: 3.5) {
                    Text("ISO")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                    Text(viewModel.currentLiveISO > 0 ? "\(Int(round(viewModel.currentLiveISO)))" : "AUTO")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                }

                if viewModel.isUltraSharpEnabled && !viewModel.visualCaptureMode.isVideo && !viewModel.isVisualProPhotoSelected {
                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 0.7, height: 10)

                    Text("US")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                Capsule()
                    .fill(AlignTheme.studioSurface)
            )

            // Left & Right Symmetric Smoked Glass Capsules
            HStack(alignment: .center, spacing: 0) {
                let flashAvail = viewModel.featureAvailability(.flash)
                // Left Capsule: Flash + Real Rec.709 RGB/Luma Histogram (or Format Label)
                HStack(spacing: 6) {
                    Button(action: {
                        viewModel.attemptFeature(.flash) {
                            viewModel.toggleFlash()
                        }
                    }) {
                        Image(systemName: flashIconName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(
                                !flashAvail.isAvailable
                                    ? AlignTheme.studioInkPrimary.opacity(0.30)
                                    : (viewModel.activeFlashMode == .off ? AlignTheme.studioInkPrimary.opacity(0.82) : AlignTheme.studioAccent)
                            )
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel("Đèn flash")

                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 0.6, height: 14)

                    if viewModel.showHistogramInViewfinder {
                        LiveColorHistogramHUDView(viewModel: viewModel, width: histogramWidth)
                            .frame(height: 22)
                            .padding(.trailing, 2)
                    } else {
                        Button(action: {
                            if viewModel.visualCaptureMode.isVideo {
                                viewModel.attemptFeature(.videoQualityAndCodec) {
                                    viewModel.toggleVideoFormat()
                                }
                            } else {
                                viewModel.attemptFeature(.photoFormat) {
                                    viewModel.togglePhotoFormat()
                                }
                            }
                        }) {
                            Text(currentFormatLabel)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.86))
                                .padding(.horizontal, 4)
                                .frame(height: 28)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 34)
                .background(
                    Capsule()
                        .fill(AlignTheme.studioSurface)
                )

                Spacer()

                // Right Capsule: Live Photo, Windowed Zoom, 6-Dot Control Sheet (Capability Gated)
                let liveAvail = viewModel.featureAvailability(.livePhoto)
                let windowedAvail = viewModel.featureAvailability(.windowedZoom)
                HStack(spacing: 6) {
                    Button(action: {
                        viewModel.attemptFeature(.livePhoto) {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.prepare()
                            generator.impactOccurred()
                            viewModel.isLivePhotoEnabled.toggle()
                        }
                    }) {
                        Image(systemName: (liveAvail.isAvailable && viewModel.isLivePhotoEnabled) ? "livephoto" : "livephoto.slash")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(
                                !liveAvail.isAvailable
                                    ? AlignTheme.studioInkPrimary.opacity(0.28)
                                    : (viewModel.isLivePhotoEnabled ? AlignTheme.studioAccent : AlignTheme.studioInkPrimary.opacity(0.80))
                            )
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel("Chế độ Live Photo")

                    Button(action: {
                        viewModel.attemptFeature(.windowedZoom) {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.prepare()
                            generator.impactOccurred()
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                                viewModel.isWindowedZoomActive.toggle()
                                if viewModel.isWindowedZoomActive && viewModel.windowedZoomFocalLength <= 24.5 {
                                    viewModel.windowedZoomFocalLength = 50.0
                                }
                            }
                        }
                    }) {
                        Image(systemName: viewModel.isWindowedZoomActive ? "viewfinder.circle.fill" : "viewfinder")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundColor(
                                !windowedAvail.isAvailable
                                    ? AlignTheme.studioInkPrimary.opacity(0.28)
                                    : (viewModel.isWindowedZoomActive ? AlignTheme.studioAccent : AlignTheme.studioInkPrimary.opacity(0.82))
                            )
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel("Chế độ khung ngắm Windowed Zoom")

                    Button(action: {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            viewModel.isFunctionDrawerOpen.toggle()
                        }
                    }) {
                        SixDotsIcon(color: viewModel.isFunctionDrawerOpen ? AlignTheme.studioAccent : AlignTheme.studioInkPrimary.opacity(0.86))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel("Mở kho chức năng máy ảnh")
                }
                .padding(.horizontal, 8)
                .frame(height: 34)
                .background(
                    Capsule()
                        .fill(AlignTheme.studioSurface)
                )
            }
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
    }

    private var flashIconName: String {
        switch viewModel.activeFlashMode {
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        case .off: return "bolt.slash"
        @unknown default: return "bolt"
        }
    }

    private var currentFormatLabel: String {
        if viewModel.visualCaptureMode.isVideo {
            let w = viewModel.selectedVideoFormatOption.width
            let fps = Int(round(viewModel.selectedVideoFormatOption.fps))
            return w >= 3840 ? "4K·\(fps)" : "1080·\(fps)"
        }
        switch viewModel.selectedPhotoFormat {
        case .dng: return "RAW"
        case .heif, .heic: return "HEIF"
        case .jpeg: return "JPG"
        }
    }
}

// MARK: - Huawei Pura-Style Floating Clean White AI Zoom Readout (Zero Box, Pure Floating Text)
private struct PuraLiveZoomFloatingLabel: View {
    @ObservedObject var zoomState: LiveZoomVisualState

    private var isVisible: Bool {
        zoomState.phase == .expanding || zoomState.phase == .arrivalRim
    }

    private var displayLabel: String {
        let z = (zoomState.phase == .arrivalRim) ? zoomState.targetDisplayZoom : zoomState.liveDisplayZoom
        let roundedTenth = (max(0.5, z) * 10.0).rounded() / 10.0
        return String(format: "%.1fx", roundedTenth)
    }

    var body: some View {
        Group {
            if isVisible {
                Text(displayLabel)
                    .font(.system(size: 22, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 1.5)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeOut(duration: 0.20), value: isVisible)
        .allowsHitTesting(false)
    }
}

// MARK: - Smoked Frosted Glass Optical Zoom Capsule (0.5x, 1x, 2x, 3x + 60fps Glide + AI Iridescent Ring)
struct ViewfinderZoomSelectorPill: View {
    @ObservedObject var viewModel: CameraViewModel
    @Namespace private var zoomPillNamespace
    @State private var dragStartZoom: CGFloat = 1.0
    @State private var isScrubbingZoom: Bool = false

    private var zoomOptions: [CGFloat] {
        viewModel.availableDisplayZoomOptions.filter { $0 < 4.9 }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(zoomOptions, id: \.self) { zoom in
                let isSelected = viewModel.selectedZoomPreset == zoom
                Button(action: {
                    HapticFeedbackService.shared.triggerMechanicalDialTick()
                    viewModel.setVideoAwareZoomFromButton(zoom)
                }) {
                    PuraZoomSelectorItemView(
                        presetZoom: zoom,
                        isSelected: isSelected,
                        zoomState: viewModel.liveZoomVisualState,
                        namespace: zoomPillNamespace
                    )
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel(zoom == 0.5 ? "Thu phong 0.5 lan" : "Thu phong \(Int(zoom)) lan")
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: viewModel.selectedZoomPreset)
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(StudioGlassCapsule(tintOpacity: 0.48, borderOpacity: 0.14))
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    if !isScrubbingZoom {
                        isScrubbingZoom = true
                        dragStartZoom = viewModel.liveZoomVisualState.liveDisplayZoom
                        viewModel.beginVideoAwareManualZoomGesture()
                    }
                    // Vuốt sang phải tăng zoom, sang trái giảm zoom theo thang logarit mượt mà
                    let octaves = Double(value.translation.width) / 95.0
                    let rawTarget = dragStartZoom * CGFloat(pow(2.0, octaves))
                    let minZ = viewModel.minAvailableDisplayZoom
                    let maxZ = min(5.0, viewModel.maxAvailableDisplayZoom)
                    let clamped = max(minZ, min(rawTarget, maxZ))
                    viewModel.setVideoAwareZoomContinuous(clamped)
                }
                .onEnded { value in
                    let octaves = Double(value.translation.width) / 95.0
                    let rawTarget = dragStartZoom * CGFloat(pow(2.0, octaves))
                    let minZ = viewModel.minAvailableDisplayZoom
                    let maxZ = min(5.0, viewModel.maxAvailableDisplayZoom)
                    let clamped = max(minZ, min(rawTarget, maxZ))
                    viewModel.finishVideoAwareZoomGesture(clamped)
                    isScrubbingZoom = false
                }
        )
    }
}

private struct PuraZoomSelectorItemView: View {
    let presetZoom: CGFloat
    let isSelected: Bool
    @ObservedObject var zoomState: LiveZoomVisualState
    let namespace: Namespace.ID

    /// Measured Huawei Pura 80 Ultra zoom pill ring palette: Sunset Amber-Coral -> Blush Rose -> Cool Periwinkle-Pearl
    private static let aiRingColors: [Color] = [
        Color(red: 1.000, green: 0.690, blue: 0.260),
        Color(red: 0.985, green: 0.480, blue: 0.360),
        Color(red: 0.945, green: 0.555, blue: 0.740),
        Color(red: 0.720, green: 0.790, blue: 0.990),
        Color(red: 0.905, green: 0.935, blue: 1.000),
        Color(red: 1.000, green: 0.690, blue: 0.260)
    ]

    private var labelText: String {
        if isSelected {
            let liveZ = zoomState.liveDisplayZoom
            let roundedTenth = (max(0.5, liveZ) * 10.0).rounded() / 10.0
            if abs(roundedTenth - roundedTenth.rounded()) > 0.04 || roundedTenth < 0.95 {
                return String(format: "%.1fx", roundedTenth)
            }
            return "\(Int(roundedTenth.rounded()))x"
        }
        return presetZoom == 0.5 ? ".5" : "\(Int(presetZoom))"
    }

    var body: some View {
        let showAIRing = isSelected && zoomState.isAIZoomActiveHighlight
        ZStack {
            if isSelected {
                ZStack {
                    if showAIRing {
                        Group {
                            if zoomState.phase != .idle {
                                TimelineView(.animation) { timeline in
                                    let deg = (timeline.date.timeIntervalSinceReferenceDate * 28.0)
                                        .truncatingRemainder(dividingBy: 360.0)
                                    Circle()
                                        .stroke(
                                            AngularGradient(
                                                colors: Self.aiRingColors,
                                                center: .center,
                                                angle: .degrees(135.0 + deg)
                                            ),
                                            lineWidth: 2.5
                                        )
                                        .frame(width: 33.5, height: 33.5)
                                        .shadow(color: Color(red: 0.98, green: 0.62, blue: 0.52).opacity(0.28), radius: 3.0)
                                }
                            } else {
                                Circle()
                                    .stroke(
                                        AngularGradient(
                                            colors: Self.aiRingColors,
                                            center: .center,
                                            angle: .degrees(135.0)
                                        ),
                                        lineWidth: 2.4
                                    )
                                    .frame(width: 33.5, height: 33.5)
                                    .shadow(color: Color(red: 0.98, green: 0.62, blue: 0.52).opacity(0.22), radius: 2.5)
                            }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                    }

                    Circle()
                        .fill(AlignTheme.studioActivePillFill)
                        .frame(width: showAIRing ? 29.5 : 32.0, height: showAIRing ? 29.5 : 32.0)
                }
                .matchedGeometryEffect(id: "active_viewfinder_zoom_ring", in: namespace)
                .animation(.easeOut(duration: 0.22), value: showAIRing)
            }

            Text(labelText)
                .font(.system(size: isSelected ? 11.2 : 11, weight: isSelected ? .bold : .medium, design: .rounded))
                .foregroundColor(isSelected ? AlignTheme.studioActivePillInk : Color.white.opacity(0.76))
                .monospacedDigit()
                .minimumScaleFactor(0.72)
                .lineLimit(1)
        }
        .frame(width: 35, height: 34)
        .contentShape(Rectangle())
    }
}

// MARK: - Composition Rule Quick Sheet
struct CompositionRuleSheet: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Chọn quy tắc bố cục để hệ thống tự động nhận diện chủ thể và đưa ra hướng dẫn căn góc tối ưu.")
                            .font(.system(size: 13))
                            .foregroundColor(Color(red: 0.58, green: 0.60, blue: 0.66))
                            .padding(.horizontal, 4)

                        ruleListView
                    }
                    .padding(16)
                }

                bottomActionBar
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Bố cục thông minh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                        .foregroundColor(AlignTheme.studioAccent)
                        .font(.system(size: 15, weight: .semibold))
                }
            }
        }
    }

    private var ruleListView: some View {
        VStack(spacing: 8) {
            ForEach(CompositionRule.allCases) { rule in
                CompositionRuleRow(
                    rule: rule,
                    isSelected: viewModel.activeCompositionRule == rule,
                    onSelect: { viewModel.selectRule(rule) }
                )
            }
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider().background(AlignTheme.studioHairlineSubtle)

            if viewModel.aiSessionState.isSessionActive {
                Button(action: {
                    viewModel.cancelAISession()
                    dismiss()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                        Text("Dừng căn bố cục")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AlignTheme.studioRecordRed.opacity(0.88)))
                }
                .padding(16)
            } else {
                Button(action: {
                    dismiss()
                    viewModel.startAISession()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "viewfinder")
                        Text("Bắt đầu căn bố cục")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(AlignTheme.studioAccentInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AlignTheme.studioAccent)
                    )
                }
                .padding(16)
            }
        }
        .background(AlignTheme.studioSurface)
    }
}

// MARK: - Composition Rule Row
struct CompositionRuleRow: View {
    let rule: CompositionRule
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: rule.iconName)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(isSelected ? AlignTheme.studioInkPrimary : AlignTheme.studioInkPrimary.opacity(0.68))
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.displayNameVietnamese)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                    Text(rule.descriptionVietnamese)
                        .font(.system(size: 12))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(AlignTheme.studioAccent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? AlignTheme.studioElevated : AlignTheme.studioSurface)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Native iOS Permission Onboarding View (Uses Real App Icon, Zero AI Chrome)
struct CameraPermissionOnboardingView: View {
    @ObservedObject var viewModel: CameraViewModel

    @State private var appeared: Bool = false

    private var appIconUIImage: UIImage? {
        UIImage(named: "AppLogo")
            ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "AppLogo", ofType: "png") ?? "")
    }

    var body: some View {
        let snapshot = viewModel.permissionSnapshot

        GeometryReader { geo in
            let isCompact = geo.size.height < 720
            let horizontalPad: CGFloat = isCompact ? 20 : 24

            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Optional top-right close button when manually reopened from Settings
                    HStack {
                        Spacer()
                        if viewModel.isManualPermissionReview && viewModel.hasCameraPermission {
                            Button(action: {
                                viewModel.completePermissionOnboardingAndEnterCamera()
                            }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundColor(.white.opacity(0.88))
                                    .frame(width: 34, height: 34)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Quay lại máy ảnh")
                        }
                    }
                    .frame(height: 36)
                    .padding(.top, max(geo.safeAreaInsets.top + 8, 16))

                    Spacer(minLength: isCompact ? 10 : 24)

                    // Centered Real App Icon + Concise Human Title
                    VStack(spacing: isCompact ? 12 : 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color(red: 0.09, green: 0.09, blue: 0.10))
                                .frame(width: isCompact ? 72 : 82, height: isCompact ? 72 : 82)

                            if let iconImg = appIconUIImage {
                                Image(uiImage: iconImg)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                                    .frame(width: isCompact ? 54 : 62, height: isCompact ? 54 : 62)
                            } else {
                                Image("AppLogo")
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                                    .frame(width: isCompact ? 54 : 62, height: isCompact ? 54 : 62)
                            }
                        }
                        .shadow(color: Color.black.opacity(0.55), radius: 14, y: 6)

                        VStack(spacing: 6) {
                            Text(snapshot.isAllSatisfied ? "Sẵn sàng chụp" : "Cấp quyền cho Align Studio")
                                .font(.system(size: isCompact ? 23 : 26, weight: .bold))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)

                            Text(
                                snapshot.isAllSatisfied
                                    ? "Mọi quyền đã sẵn sàng để bạn bắt đầu chụp và quay."
                                    : "Cho phép truy cập các quyền cần thiết để chụp, quay và lưu ảnh vào máy."
                            )
                            .font(.system(size: isCompact ? 13.5 : 14.5))
                            .foregroundColor(.white.opacity(0.58))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .opacity(appeared ? 1.0 : 0.0)
                    .offset(y: appeared ? 0 : 10)
                    .animation(.easeOut(duration: 0.35), value: appeared)

                    Spacer(minLength: isCompact ? 20 : 32)

                    // Single Clean iOS Grouped Card (3 Simple Rows, Zero Outer Border)
                    VStack(spacing: 0) {
                        let allKinds = AppPermissionKind.allCases
                        ForEach(Array(allKinds.enumerated()), id: \.element.id) { index, kind in
                            let state = snapshot.state(for: kind)
                            PermissionChecklistRowView(
                                kind: kind,
                                state: state,
                                compact: isCompact,
                                onTap: {
                                    viewModel.requestSinglePermission(kind)
                                }
                            )

                            if index < allKinds.count - 1 {
                                Rectangle()
                                    .fill(Color.white.opacity(0.08))
                                    .frame(height: 0.5)
                                    .padding(.leading, 62)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AlignTheme.studioSurface)
                    )
                    .opacity(appeared ? 1.0 : 0.0)
                    .offset(y: appeared ? 0 : 12)
                    .animation(.easeOut(duration: 0.38).delay(0.06), value: appeared)

                    Spacer(minLength: isCompact ? 20 : 32)

                    // Clean Native Primary Action Button
                    VStack(spacing: 12) {
                        Button(action: {
                            viewModel.runPrimaryPermissionAction()
                        }) {
                            HStack(spacing: 8) {
                                if viewModel.isSteppingPermissionsSequentially {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                        .tint(.black)
                                }
                                Text(primaryButtonTitle(for: snapshot))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.black)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: isCompact ? 48 : 52)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.white)
                            )
                        }
                        .buttonStyle(PermissionTactileButtonStyle())
                        .disabled(viewModel.isSteppingPermissionsSequentially)

                        if snapshot.canEnterCamera && snapshot.nextPendingPermission != nil {
                            Button(action: {
                                viewModel.completePermissionOnboardingAndEnterCamera()
                            }) {
                                Text("Để sau")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.white.opacity(0.60))
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("Bạn luôn có thể thay đổi quyền trong Cài đặt iPhone.")
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.38))
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.bottom, max(geo.safeAreaInsets.bottom + 14, 22))
                    .opacity(appeared ? 1.0 : 0.0)
                    .animation(.easeOut(duration: 0.40).delay(0.10), value: appeared)
                }
                .padding(.horizontal, horizontalPad)
            }
        }
        .onAppear {
            appeared = true
        }
    }

    private func primaryButtonTitle(for snapshot: AppPermissionSnapshot) -> String {
        if viewModel.isSteppingPermissionsSequentially {
            return "Đang yêu cầu quyền…"
        }
        if snapshot.isAllSatisfied {
            return "Bắt đầu chụp"
        }
        if snapshot.camera.needsSettingsRedirect {
            return "Mở Cài đặt"
        }
        return "Tiếp tục"
    }
}

// MARK: - Clean Native Permission Row
private struct PermissionChecklistRowView: View {
    let kind: AppPermissionKind
    let state: AppPermissionGrantState
    let compact: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                        .frame(width: 34, height: 34)

                    Image(systemName: kind.iconName)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(kind.title)
                            .font(.system(size: compact ? 14.5 : 15.5, weight: .semibold))
                            .foregroundColor(.white)

                        if !kind.isRequired && !state.isSatisfied {
                            Text("Tùy chọn")
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(.white.opacity(0.42))
                        }
                    }

                    Text(kind.subtitle)
                        .font(.system(size: compact ? 12 : 12.5))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                trailingStatusView
            }
            .padding(.horizontal, 14)
            .padding(.vertical, compact ? 13 : 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var trailingStatusView: some View {
        switch state {
        case .granted, .limited:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white)

        case .requesting:
            ProgressView()
                .scaleEffect(0.8)
                .tint(.white)

        case .denied:
            Text("Cài đặt")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.88))
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(Capsule().fill(Color.white.opacity(0.14)))

        case .notDetermined:
            Text("Bật")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
    }
}

private struct PermissionTactileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .brightness(configuration.isPressed ? -0.05 : 0.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// MARK: - Live Viewfinder Film Atmosphere Overlay
public struct FilmViewfinderAtmosphereOverlay: View {
    let preset: FilmPreset

    public init(preset: FilmPreset) {
        self.preset = preset
    }

    public var body: some View {
        ZStack {
            // 1. Color Tint Layer
            if let tintColor = preset.liveTintOverlayColor {
                tintColor
                    .opacity(preset.liveTintOpacity)
                    .blendMode(.color)
            }

            // 2. Optical Vignette Ring
            if preset.liveVignetteIntensity > 0 {
                GeometryReader { geo in
                    let maxDim = max(geo.size.width, geo.size.height)
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.clear,
                            Color.clear,
                            Color.black.opacity(preset.liveVignetteIntensity * 0.40),
                            Color.black.opacity(preset.liveVignetteIntensity)
                        ]),
                        center: .center,
                        startRadius: maxDim * 0.28,
                        endRadius: maxDim * 0.72
                    )
                }
            }

            // 3. Retro Video / LCD Scanline Texture
            if preset.hasScanlines {
                ScanlineRasterView()
                    .opacity(0.12)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.20), value: preset)
    }
}

// MARK: - Lightweight Scanline Raster Pattern
private struct ScanlineRasterView: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let spacing: CGFloat = 3.5
                let count = Int(geo.size.height / spacing)
                for i in 0..<count {
                    let y = CGFloat(i) * spacing
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(Color.black, lineWidth: 1.0)
        }
    }
}

// MARK: - Standby View khi Camera Ngủ Đông
struct CameraHibernationStandbyView: View {
    @AppStorage("camera_standby_is_white_bg") private var isWhiteBackground: Bool = false

    private var currentBackground: Color {
        isWhiteBackground ? Color(red: 0.965, green: 0.968, blue: 0.975) : Color(red: 0.031, green: 0.035, blue: 0.047)
    }

    private var primaryTextColor: Color {
        isWhiteBackground ? Color(red: 0.12, green: 0.13, blue: 0.16) : Color.white
    }

    private var secondaryTextColor: Color {
        isWhiteBackground ? Color.black.opacity(0.48) : Color.white.opacity(0.55)
    }

    private var pillBackground: Color {
        isWhiteBackground ? Color.black.opacity(0.06) : Color.white.opacity(0.10)
    }

    private var pillBorderColor: Color {
        isWhiteBackground ? Color.black.opacity(0.12) : Color.white.opacity(0.16)
    }

    var body: some View {
        ZStack {
            currentBackground
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.25), value: isWhiteBackground)

            VStack(spacing: 14) {
                // Biểu tượng Logo mới tách nền
                if let uiImage = UIImage(named: "AppLogo") ?? UIImage(contentsOfFile: Bundle.main.path(forResource: "AppLogo", ofType: "png") ?? "") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .shadow(color: isWhiteBackground ? Color.black.opacity(0.10) : Color.black.opacity(0.50), radius: 12, y: 4)
                } else {
                    Image("AppLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .shadow(color: isWhiteBackground ? Color.black.opacity(0.10) : Color.black.opacity(0.50), radius: 12, y: 4)
                }

                VStack(spacing: 4) {
                    Text("AlignAI Camera")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .foregroundColor(primaryTextColor)

                    Text("Hệ thống camera đang sẵn sàng")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(secondaryTextColor)
                }

                // Nút chuyển đổi nhanh Nền Đen / Nền Trắng
                Button(action: {
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.impactOccurred()
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isWhiteBackground.toggle()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: isWhiteBackground ? "moon.fill" : "sun.max.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(isWhiteBackground ? "Nền đen" : "Nền trắng")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                    }
                    .foregroundColor(primaryTextColor.opacity(0.80))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(pillBackground)
                            .overlay(
                                Capsule()
                                    .stroke(pillBorderColor, lineWidth: 0.8)
                            )
                    )
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            withAnimation(.easeInOut(duration: 0.25)) {
                isWhiteBackground.toggle()
            }
        }
    }
}


// MARK: - Animated Multi-Mode Grid Mini Icon (Hiệu ứng chuyển đổi hình học từng loại lưới ngay trong nút)
struct AnimatedGridStyleIcon: View {
    let style: ViewfinderGridStyle
    let accentColor: Color

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                gridVectorCanvas(for: style)
                    .id(style)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.70).combined(with: .opacity),
                            removal: .scale(scale: 1.18).combined(with: .opacity)
                        )
                    )
            }
            .frame(width: 19, height: 19)
            .animation(.spring(response: 0.28, dampingFraction: 0.76), value: style)

            // 5 chấm mini chỉ tiến trình chuyển đổi giữa các kiểu lưới
            HStack(spacing: 2.2) {
                ForEach(1...ViewfinderGridStyle.activeStylesCount, id: \.self) { step in
                    Circle()
                        .fill(step == style.activeStepIndex ? accentColor : Color.white.opacity(style.isVisible ? 0.20 : 0.10))
                        .frame(width: step == style.activeStepIndex ? 3.2 : 2.2, height: step == style.activeStepIndex ? 3.2 : 2.2)
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: style)
        }
    }

    private func gridVectorCanvas(for gridStyle: ViewfinderGridStyle) -> some View {
        Canvas { context, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1.2, dy: 1.2)
            let isOn = gridStyle.isVisible
            let lineCol = isOn ? accentColor : Color.white.opacity(0.55)
            let frameCol = isOn ? accentColor.opacity(0.65) : Color.white.opacity(0.32)

            // Khung vuông bo góc nhẹ bên ngoài
            let border = Path(roundedRect: r, cornerRadius: 3.0)
            context.stroke(border, with: .color(frameCol), lineWidth: 1.0)

            var inner = Path()
            switch gridStyle {
            case .off:
                for frac in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    inner.move(to: CGPoint(x: r.minX + r.width * frac, y: r.minY + 1))
                    inner.addLine(to: CGPoint(x: r.minX + r.width * frac, y: r.maxY - 1))
                    inner.move(to: CGPoint(x: r.minX + 1, y: r.minY + r.height * frac))
                    inner.addLine(to: CGPoint(x: r.maxX - 1, y: r.minY + r.height * frac))
                }
                context.stroke(inner, with: .color(Color.white.opacity(0.28)), lineWidth: 0.7)
                // Gạch chéo báo tắt
                var slash = Path()
                slash.move(to: CGPoint(x: r.minX - 0.5, y: r.maxY + 0.5))
                slash.addLine(to: CGPoint(x: r.maxX + 0.5, y: r.minY - 0.5))
                context.stroke(slash, with: .color(Color.white.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

            case .ruleOfThirds:
                for frac in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    inner.move(to: CGPoint(x: r.minX + r.width * frac, y: r.minY))
                    inner.addLine(to: CGPoint(x: r.minX + r.width * frac, y: r.maxY))
                    inner.move(to: CGPoint(x: r.minX, y: r.minY + r.height * frac))
                    inner.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * frac))
                }
                context.stroke(inner, with: .color(lineCol), lineWidth: 1.05)

            case .goldenRatio:
                for frac in [CGFloat(0.382), CGFloat(0.618)] {
                    inner.move(to: CGPoint(x: r.minX + r.width * frac, y: r.minY))
                    inner.addLine(to: CGPoint(x: r.minX + r.width * frac, y: r.maxY))
                    inner.move(to: CGPoint(x: r.minX, y: r.minY + r.height * frac))
                    inner.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * frac))
                }
                context.stroke(inner, with: .color(lineCol), lineWidth: 1.05)

            case .diagonal:
                inner.move(to: CGPoint(x: r.minX, y: r.minY))
                inner.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                inner.move(to: CGPoint(x: r.maxX, y: r.minY))
                inner.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                context.stroke(inner, with: .color(lineCol), lineWidth: 1.1)

            case .square4x4:
                for i in 1...3 {
                    let frac = CGFloat(i) / 4.0
                    inner.move(to: CGPoint(x: r.minX + r.width * frac, y: r.minY))
                    inner.addLine(to: CGPoint(x: r.minX + r.width * frac, y: r.maxY))
                    inner.move(to: CGPoint(x: r.minX, y: r.minY + r.height * frac))
                    inner.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * frac))
                }
                context.stroke(inner, with: .color(lineCol), lineWidth: 0.85)

            case .centerCrosshair:
                let cx = r.midX
                let cy = r.midY
                let arm = r.width * 0.24
                inner.move(to: CGPoint(x: cx - arm, y: cy))
                inner.addLine(to: CGPoint(x: cx + arm, y: cy))
                inner.move(to: CGPoint(x: cx, y: cy - arm))
                inner.addLine(to: CGPoint(x: cx, y: cy + arm))
                let centerBox = r.insetBy(dx: r.width * 0.24, dy: r.height * 0.24)
                inner.addRect(centerBox)
                context.stroke(inner, with: .color(lineCol), lineWidth: 1.05)
            }
        }
    }
}

// MARK: - Drawer Function Item Button (Minimalist Obsidian Squircle Tile + Capability Gating)
struct DrawerFunctionButton: View {
    let icon: String
    var customIcon: AnyView? = nil
    let title: String
    let subtitle: String?
    let isActive: Bool
    var availability: FeatureAvailability = .available
    var onBlocked: ((String) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        let isEnabled = availability.isAvailable
        let effectiveActive = isEnabled && isActive
        let displayedSubtitle = isEnabled ? subtitle : (availability.shortHint ?? "Không khả dụng")

        Button(action: {
            if isEnabled {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
                action()
            } else if let reason = availability.detailReason {
                onBlocked?(reason)
            }
        }) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    if let custom = customIcon {
                        custom
                            .frame(height: 24)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: effectiveActive ? .semibold : .medium))
                            .foregroundColor(effectiveActive ? AlignTheme.studioInkPrimary : Color.white.opacity(0.76))
                            .frame(height: 22)
                    }

                    VStack(spacing: 1.5) {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundColor(effectiveActive ? .white : .white.opacity(0.78))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)

                        if let sub = displayedSubtitle {
                            Text(sub)
                                .font(.system(size: 9.2, weight: isEnabled ? .semibold : .medium, design: .rounded))
                                .foregroundColor(
                                    !isEnabled
                                        ? .white.opacity(0.46)
                                        : (effectiveActive ? AlignTheme.studioInkPrimary.opacity(0.88) : .white.opacity(0.44))
                                )
                                .lineLimit(1)
                                .minimumScaleFactor(0.74)
                                .contentTransition(.numericText())
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 68)
                .padding(.horizontal, 4)

                if effectiveActive {
                    Circle()
                        .fill(Color.white.opacity(0.90))
                        .frame(width: 5.5, height: 5.5)
                        .padding(8)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(effectiveActive ? Color.white.opacity(0.14) : Color.white.opacity(0.055))
            )
            .opacity(isEnabled ? 1.0 : 0.40)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Drawer Hero Quick-Mode Card (Top Featured Strip + Capability Gating)
private struct DrawerHeroCard: View {
    let icon: String
    let title: String
    let valueText: String
    let isActive: Bool
    var availability: FeatureAvailability = .available
    var onBlocked: ((String) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        let isEnabled = availability.isAvailable
        let effectiveActive = isEnabled && isActive
        let shownValue = isEnabled ? valueText : (availability.shortHint ?? "Khóa")

        Button(action: {
            if isEnabled {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.prepare()
                generator.impactOccurred()
                action()
            } else if let reason = availability.detailReason {
                onBlocked?(reason)
            }
        }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(effectiveActive ? AlignTheme.studioActivePillInk : (isEnabled ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary))
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(effectiveActive ? AlignTheme.studioActivePillFill : Color.white.opacity(0.09))
                        )

                    Spacer()

                    if isEnabled {
                        Circle()
                            .fill(effectiveActive ? Color.white.opacity(0.90) : Color.white.opacity(0.16))
                            .frame(width: 6, height: 6)
                    } else {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(AlignTheme.studioInkTertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundColor(effectiveActive ? .white : .white.opacity(0.84))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    Text(shownValue)
                        .font(.system(size: 10, weight: isEnabled ? .semibold : .medium, design: .rounded))
                        .foregroundColor(effectiveActive ? AlignTheme.studioInkPrimary.opacity(0.86) : .white.opacity(0.48))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(effectiveActive ? Color.white.opacity(0.14) : Color.white.opacity(0.055))
            )
            .opacity(isEnabled ? 1.0 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Camera Function Drawer (Bảng Điều Khiển Obsidian Pro - Menu 6 Chấm)
struct CameraFunctionDrawerView: View {
    @ObservedObject var viewModel: CameraViewModel

    private let accentGold = AlignTheme.studioAccent

    private var videoQualityBadge: String {
        let w = viewModel.selectedVideoFormatOption.width
        let fps = Int(round(viewModel.selectedVideoFormatOption.fps))
        return w >= 3840 ? "4K · \(fps)fps" : "1080P · \(fps)fps"
    }

    private var photoFormatBadge: String {
        switch viewModel.selectedPhotoFormat {
        case .dng: return "RAW DNG"
        case .heif, .heic: return "HEIF 10-bit"
        case .jpeg: return "JPEG"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 14) {
                // 1. Drag Handle + Header Bar
                VStack(spacing: 10) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: 38, height: 4)
                        .padding(.top, 10)

                    HStack(spacing: 8) {
                        HStack(spacing: 7) {
                            Text("Bảng điều khiển")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)

                            Text(viewModel.captureMode.isVideo ? "VIDEO" : "ẢNH")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(AlignTheme.studioElevated)
                                )
                        }

                        Spacer()

                        // Quick Settings Pill
                        Button(action: {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.prepare()
                            generator.impactOccurred()
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                viewModel.isFunctionDrawerOpen = false
                            }
                            viewModel.isShowingSettings = true
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "gearshape.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("Cài đặt")
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(.white.opacity(0.88))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.10))
                            )
                        }
                        .buttonStyle(PlainButtonStyle())

                        // Close Button
                        Button(action: {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                viewModel.isFunctionDrawerOpen = false
                            }
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.75))
                                .frame(width: 28, height: 28)
                                .background(
                                    Circle()
                                        .fill(Color.white.opacity(0.08))
                                )
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityLabel("Đóng bảng điều khiển")
                    }
                    .padding(.horizontal, 18)
                }

                // 2. Hero Featured Strip (3 Balanced Quick-Mode Cards + Capability Gating)
                HStack(spacing: 9) {
                    if viewModel.captureMode.isVideo {
                        DrawerHeroCard(
                            icon: "video.fill",
                            title: "Chất lượng",
                            valueText: videoQualityBadge,
                            isActive: viewModel.selectedVideoFormatOption.width >= 3840,
                            availability: viewModel.featureAvailability(.videoQualityAndCodec),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.toggleVideoFormat() }
                        )
                    } else {
                        DrawerHeroCard(
                            icon: "square.stack.3d.up.fill",
                            title: "Ultra Sharp",
                            valueText: viewModel.isUltraSharpEnabled ? "Bật · 12MP" : "Tắt",
                            isActive: viewModel.isUltraSharpEnabled,
                            availability: viewModel.featureAvailability(.ultraSharp),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.isUltraSharpEnabled.toggle() }
                        )
                    }

                    DrawerHeroCard(
                        icon: "camera.filters",
                        title: "Màu phim",
                        valueText: viewModel.isFilmSimulationActive ? viewModel.selectedFilmPreset.displayName : "Tự nhiên",
                        isActive: viewModel.isFilmSimulationActive,
                        availability: viewModel.featureAvailability(.filmColor),
                        onBlocked: { reason in
                            viewModel.haptics.triggerError()
                            viewModel.showHUDNotice(reason)
                        },
                        action: {
                            if viewModel.isFilmSimulationActive {
                                viewModel.disableFilmSimulation()
                            } else {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                    viewModel.isFunctionDrawerOpen = false
                                    viewModel.isShowingFilmDrawer = true
                                }
                            }
                        }
                    )

                    if viewModel.captureMode.isVideo {
                        DrawerHeroCard(
                            icon: "film",
                            title: "Mã hóa",
                            valueText: viewModel.selectedVideoCodec == .hevc ? "HEVC" : "H.264",
                            isActive: viewModel.selectedVideoCodec == .hevc,
                            availability: viewModel.featureAvailability(.videoQualityAndCodec),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.toggleVideoCodec() }
                        )
                    } else {
                        DrawerHeroCard(
                            icon: "doc.plaintext",
                            title: "Định dạng",
                            valueText: photoFormatBadge,
                            isActive: viewModel.selectedPhotoFormat == .dng,
                            availability: viewModel.featureAvailability(.photoFormat),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.togglePhotoFormat() }
                        )
                    }
                }
                .padding(.horizontal, 16)

                Rectangle()
                    .fill(Color.white.opacity(0.065))
                    .frame(height: 0.7)
                    .padding(.horizontal, 18)

                // 3. Section 1: Khung Ngắm & Hỗ Trợ (4 Balanced Squircle Tiles + Multi-Grid Animated Cycle)
                VStack(alignment: .leading, spacing: 8) {
                    Text("KHUNG NGẮM & BỐ CỤC")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundColor(.white.opacity(0.42))
                        .padding(.horizontal, 2)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 9) {
                        DrawerFunctionButton(
                            icon: "aspectratio",
                            title: "Tỷ lệ",
                            subtitle: viewModel.windowedZoomAspectRatio.rawValue,
                            isActive: viewModel.isWindowedZoomActive,
                            availability: viewModel.featureAvailability(.aspectRatio),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.cycleAspectRatio() }
                        )

                        DrawerFunctionButton(
                            icon: "timer",
                            title: "Hẹn giờ",
                            subtitle: viewModel.captureTimerSeconds == 0 ? "Tắt" : "\(viewModel.captureTimerSeconds)s",
                            isActive: viewModel.captureTimerSeconds > 0,
                            availability: viewModel.featureAvailability(.captureTimer),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.cycleCaptureTimer() }
                        )

                        DrawerFunctionButton(
                            icon: "grid",
                            customIcon: AnyView(AnimatedGridStyleIcon(style: viewModel.viewfinderGridStyle, accentColor: accentGold)),
                            title: "Lưới",
                            subtitle: viewModel.viewfinderGridStyle.shortLabel,
                            isActive: viewModel.viewfinderGridStyle.isVisible,
                            action: { viewModel.cycleViewfinderGridStyle() }
                        )

                        DrawerFunctionButton(
                            icon: viewModel.isHorizonLevelerEnabled ? "scope" : "circle.dashed",
                            title: "Cân bằng",
                            subtitle: viewModel.isHorizonLevelerEnabled ? "Bật" : "Tắt",
                            isActive: viewModel.isHorizonLevelerEnabled,
                            availability: viewModel.featureAvailability(.horizonLeveler),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.isHorizonLevelerEnabled.toggle() }
                        )
                    }
                }
                .padding(.horizontal, 16)

                // 4. Section 2: Công Cụ Nâng Cao (4 Balanced Squircle Tiles + Capability Gating)
                VStack(alignment: .leading, spacing: 8) {
                    Text("CÔNG CỤ NÂNG CAO")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundColor(.white.opacity(0.42))
                        .padding(.horizontal, 2)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 9) {
                        DrawerFunctionButton(
                            icon: viewModel.isHorizonLockEnabled ? "level.fill" : "level",
                            title: "Chân trời",
                            subtitle: viewModel.isHorizonLockEnabled ? "360° Khóa" : "Tắt",
                            isActive: viewModel.isHorizonLockEnabled,
                            availability: viewModel.featureAvailability(.horizonLock),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.toggleHorizonLock() }
                        )

                        DrawerFunctionButton(
                            icon: viewModel.isMasterWatermarkEnabled ? "seal.fill" : "seal",
                            title: "Master",
                            subtitle: viewModel.isMasterWatermarkEnabled ? (viewModel.captureMode.isVideo ? "Ảnh & Video" : "Bật") : "Tắt",
                            isActive: viewModel.isMasterWatermarkEnabled,
                            availability: viewModel.featureAvailability(.masterWatermark),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.isMasterWatermarkEnabled.toggle() }
                        )

                        DrawerFunctionButton(
                            icon: viewModel.isDualCameraActive ? "rectangle.inset.filled.and.person.filled" : "rectangle.on.rectangle",
                            title: "Dual Cam",
                            subtitle: viewModel.isDualCameraActive ? "Bật" : "Tắt",
                            isActive: viewModel.isDualCameraActive,
                            availability: viewModel.featureAvailability(.dualCamera),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: { viewModel.toggleDualCamera() }
                        )

                        DrawerFunctionButton(
                            icon: "chart.bar.xaxis",
                            title: "Biểu đồ",
                            subtitle: viewModel.showHistogramInViewfinder ? (viewModel.isHistogramBarExpanded ? "Pro RGB" : "Bật") : "Tắt",
                            isActive: viewModel.showHistogramInViewfinder,
                            action: { viewModel.showHistogramInViewfinder.toggle() }
                        )

                        DrawerFunctionButton(
                            icon: "photo.stack.fill",
                            title: "Photobooth",
                            subtitle: viewModel.isPhotoboothModeActive ? "Đang bật" : "Ngoài tiệm",
                            isActive: viewModel.isPhotoboothModeActive,
                            availability: viewModel.featureAvailability(.photobooth),
                            onBlocked: { reason in
                                viewModel.haptics.triggerError()
                                viewModel.showHUDNotice(reason)
                            },
                            action: {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                    viewModel.isFunctionDrawerOpen = false
                                }
                                if viewModel.isPhotoboothModeActive {
                                    viewModel.exitPhotoboothMode()
                                } else {
                                    viewModel.enterPhotoboothMode()
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .background(
                StudioGlassRoundedSurface(cornerRadius: 28, tintOpacity: 0.78, borderOpacity: 0.16)
                    .shadow(color: Color.black.opacity(0.65), radius: 28, y: -8)
            )
            .gesture(
                DragGesture(minimumDistance: 15)
                    .onEnded { value in
                        if value.translation.height > 40 {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                viewModel.isFunctionDrawerOpen = false
                            }
                        }
                    }
            )
        }
        .ignoresSafeArea(edges: .bottom)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Single Compact Floating QR Link Pill (Zero Form Deformation Even With 8 Simultaneous QRs)
struct QRCodeFloatingBannerPill: View {
    let qrCode: DetectedQRCode
    let totalCount: Int
    let activeIndex: Int
    let maxWidth: CGFloat
    let onPrimaryTap: () -> Void
    let onShowAllTap: () -> Void
    let onCopyTap: () -> Void
    let onDismissTap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onPrimaryTap) {
                HStack(spacing: 7) {
                    Image(systemName: qrCode.iconName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    Text(qrCode.pillTitle)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if qrCode.openableURL != nil {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, totalCount > 1 ? 6 : 8)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if totalCount > 1 {
                Button(action: onShowAllTap) {
                    HStack(spacing: 2.5) {
                        Text("\(min(activeIndex + 1, totalCount))/\(totalCount)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                    )
                    .padding(.trailing, 6)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Xem tất cả \(totalCount) mã QR trong khung hình")
            }

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.6, height: 16)

            Button(action: onCopyTap) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.86))
                    .frame(width: 32, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sao chép mã QR")

            Button(action: onDismissTap) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .frame(width: 28, height: 36)
                    .padding(.trailing, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ẩn thông báo mã QR")
        }
        .frame(maxWidth: max(180, maxWidth))
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Color.black.opacity(0.50)))
        )
        .shadow(color: Color.black.opacity(0.32), radius: 10, y: 3)
    }
}

// MARK: - Multi-QR Picker Sheet (Shown When 2+ Codes Are In Frame)
struct QRCodeMultiListSheetView: View {
    let codes: [DetectedQRCode]
    let activeRawValue: String?
    let onSelectFocus: (DetectedQRCode) -> Void
    let onCopy: (DetectedQRCode) -> Void
    let onCopyCustom: (String, String) -> Void
    let onOpenURL: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Phát hiện \(codes.count) mã trong khung hình · Chạm vào mã để xem/mở hoặc ghim trực tiếp trên khung ngắm.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .padding(.horizontal, 2)
                        .padding(.bottom, 2)

                    ForEach(Array(codes.enumerated()), id: \.element.id) { index, code in
                        let isActive = (code.rawValue == activeRawValue)
                        multiQRRow(code: code, index: index, isActive: isActive)
                    }
                }
                .padding(16)
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Mã trong khung hình (\(codes.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") { dismiss() }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func multiQRRow(code: DetectedQRCode, index: Int, isActive: Bool) -> some View {
        HStack(spacing: 11) {
            if let url = code.openableURL {
                Button(action: {
                    onSelectFocus(code)
                    onOpenURL(url)
                    dismiss()
                }) {
                    rowSummaryContent(code: code, index: index, isActive: isActive, showsChevron: false, showsExternalArrow: true)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink {
                    QRCodeDetailContentView(
                        qrCode: code,
                        onCopy: { onCopy(code) },
                        onCopyCustom: onCopyCustom,
                        onOpenURL: { url in
                            onOpenURL(url)
                            dismiss()
                        },
                        onDoneAfterAction: { dismiss() }
                    )
                    .navigationTitle(code.categoryLabel)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    rowSummaryContent(code: code, index: index, isActive: isActive, showsChevron: true, showsExternalArrow: false)
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture().onEnded {
                    onSelectFocus(code)
                })
            }

            if !isActive {
                Button(action: {
                    onSelectFocus(code)
                    dismiss()
                }) {
                    Image(systemName: "scope")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.86))
                        .frame(width: 34, height: 34)
                        .background(
                            Circle()
                                .fill(AlignTheme.studioElevated)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ghim mã này trên khung ngắm")
            }

            Button(action: {
                onCopy(code)
            }) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.86))
                    .frame(width: 34, height: 34)
                    .background(
                        Circle()
                            .fill(AlignTheme.studioElevated)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sao chép nội dung mã")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isActive ? AlignTheme.studioElevated : AlignTheme.studioSurface)
        )
    }

    private func rowSummaryContent(
        code: DetectedQRCode,
        index: Int,
        isActive: Bool,
        showsChevron: Bool,
        showsExternalArrow: Bool
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isActive ? Color.white.opacity(0.16) : AlignTheme.studioElevated)
                    .frame(width: 36, height: 36)
                Image(systemName: code.iconName)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(code.pillTitle)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if isActive {
                        Text("ĐANG CHỌN")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(AlignTheme.studioAccent.opacity(0.16))
                            )
                    }
                }

                Text("#\(index + 1) · \(code.categoryLabel) · \(code.symbologyLabel)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if showsExternalArrow {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(AlignTheme.studioAccent)
            } else if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkTertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Studio QR Detail Sheet (Wi-Fi / VietQR / CCCD / Geo / Calendar / 2FA / Contact / Barcode / Text)
struct QRCodeDetailSheetView: View {
    let qrCode: DetectedQRCode
    let onCopy: () -> Void
    let onCopyCustom: (String, String) -> Void
    let onOpenURL: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRCodeDetailContentView(
                qrCode: qrCode,
                onCopy: onCopy,
                onCopyCustom: onCopyCustom,
                onOpenURL: onOpenURL,
                onDoneAfterAction: { dismiss() }
            )
            .navigationTitle("Nội dung mã")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") { dismiss() }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct QRCodeDetailContentView: View {
    let qrCode: DetectedQRCode
    let onCopy: () -> Void
    let onCopyCustom: (String, String) -> Void
    let onOpenURL: (URL) -> Void
    let onDoneAfterAction: () -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(AlignTheme.studioElevated)
                            .frame(width: 42, height: 42)
                        Image(systemName: qrCode.iconName)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(qrCode.categoryLabel)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                        Text("Chuẩn \(qrCode.symbologyLabel)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AlignTheme.studioSurface)
                )

                structuredContentCard

                actionButtonsRow
            }
            .padding(16)
        }
        .background(AlignTheme.studioCanvas.ignoresSafeArea())
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let url = qrCode.openableURL {
                    Button(action: {
                        onOpenURL(url)
                        onDoneAfterAction()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 13, weight: .bold))
                            Text(primaryOpenLabel)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(AlignTheme.studioInkPrimary))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    onCopy()
                    onDoneAfterAction()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13, weight: .semibold))
                        Text(primaryCopyLabel)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(qrCode.openableURL == nil ? .black : AlignTheme.studioInkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        Capsule()
                            .fill(qrCode.openableURL == nil ? AlignTheme.studioInkPrimary : AlignTheme.studioElevated)
                    )
                }
                .buttonStyle(.plain)
            }

            // Secondary action for VietQR (copy full EMVCo payload when STK is primary copy)
            if case .vietQR(_, let accountNumber, _, _, let raw) = qrCode.kind,
               accountNumber?.isEmpty == false {
                Button(action: {
                    onCopyCustom(raw, "Đã sao chép chuỗi VietQR")
                    onDoneAfterAction()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Sao chép toàn bộ chuỗi VietQR")
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        Capsule()
                            .fill(AlignTheme.studioElevated)
                    )
                }
                .buttonStyle(.plain)
            }

            // Quick call / email actions for Contact QR
            if case .contact(_, let phone, let email, _) = qrCode.kind {
                HStack(spacing: 10) {
                    if let phone, !phone.isEmpty,
                       let telURL = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                        Button(action: {
                            onOpenURL(telURL)
                            onDoneAfterAction()
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "phone.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("Gọi điện")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                Capsule()
                                    .fill(AlignTheme.studioElevated)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if let email, !email.isEmpty, let mailURL = URL(string: "mailto:\(email)") {
                        Button(action: {
                            onOpenURL(mailURL)
                            onDoneAfterAction()
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "envelope.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("Gửi Email")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                Capsule()
                                    .fill(AlignTheme.studioElevated)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var primaryOpenLabel: String {
        switch qrCode.kind {
        case .geoLocation: return "Mở Bản đồ"
        case .productBarcode: return "Tra cứu sản phẩm"
        default: return "Mở liên kết"
        }
    }

    private var primaryCopyLabel: String {
        switch qrCode.kind {
        case .wifi(_, let password, _, _):
            return password.isEmpty ? "Sao chép tên Wi-Fi" : "Sao chép mật khẩu"
        case .vietQR(_, let accountNumber, _, _, _):
            return (accountNumber?.isEmpty == false) ? "Sao chép STK" : "Sao chép VietQR"
        case .cccdVN:
            return "Sao chép số CCCD"
        case .contact(_, let phone, _, _):
            return (phone?.isEmpty == false) ? "Sao chép SĐT" : "Sao chép danh bạ"
        case .productBarcode:
            return "Sao chép mã số"
        case .otpAuth:
            return "Sao chép URI 2FA"
        default:
            return "Sao chép"
        }
    }

    @ViewBuilder
    private var structuredContentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch qrCode.kind {
            case .wifi(let ssid, let password, let security, let isHidden):
                detailRow(label: "Tên mạng (SSID)", value: ssid.isEmpty ? "—" : ssid)
                Divider().background(AlignTheme.studioHairlineSubtle)
                detailRow(label: "Mật khẩu", value: password.isEmpty ? "Không có mật khẩu" : password)
                Divider().background(AlignTheme.studioHairlineSubtle)
                detailRow(label: "Bảo mật", value: isHidden ? "\(security) (Ẩn)" : security)

            case .vietQR(let bankName, let accountNumber, let amountText, let noteText, let raw):
                if let bankName {
                    detailRow(label: "Ngân hàng", value: bankName)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                if let accountNumber {
                    detailRow(label: "Số tài khoản", value: accountNumber)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                if let amountText {
                    detailRow(label: "Số tiền", value: amountText)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                if let noteText {
                    detailRow(label: "Nội dung", value: noteText)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chuỗi EMVCo / VietQR")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                    Text(raw)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .cccdVN(let idNumber, let fullName, let birthDate, let gender, let address, let issueDate):
                detailRow(label: "Số CCCD", value: idNumber)
                if !fullName.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Họ và tên", value: fullName)
                }
                if !birthDate.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Ngày sinh", value: birthDate)
                }
                if !gender.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Giới tính", value: gender)
                }
                if !address.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Thường trú", value: address)
                }
                if !issueDate.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Ngày cấp", value: issueDate)
                }

            case .geoLocation(let lat, let lon, let label):
                if let label, !label.isEmpty {
                    detailRow(label: "Địa điểm", value: label)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                detailRow(label: "Vĩ độ", value: String(format: "%.6f", lat))
                Divider().background(AlignTheme.studioHairlineSubtle)
                detailRow(label: "Kinh độ", value: String(format: "%.6f", lon))

            case .calendarEvent(let title, let startText, let location, _):
                detailRow(label: "Sự kiện", value: title.isEmpty ? "—" : title)
                if let startText, !startText.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Bắt đầu", value: startText)
                }
                if let location, !location.isEmpty {
                    Divider().background(AlignTheme.studioHairlineSubtle)
                    detailRow(label: "Địa điểm", value: location)
                }

            case .otpAuth(let issuer, let account, _):
                if !issuer.isEmpty {
                    detailRow(label: "Dịch vụ", value: issuer)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                if !account.isEmpty {
                    detailRow(label: "Tài khoản", value: account)
                    Divider().background(AlignTheme.studioHairlineSubtle)
                }
                Text("Khóa bí mật 2FA đã được ẩn để bảo vệ tài khoản. Chỉ sao chép và dán vào ứng dụng xác thực tin cậy.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

            case .contact(let displayName, let phone, let email, _):
                if !displayName.isEmpty {
                    detailRow(label: "Họ và tên", value: displayName)
                }
                if let phone, !phone.isEmpty {
                    if !displayName.isEmpty { Divider().background(AlignTheme.studioHairlineSubtle) }
                    detailRow(label: "Điện thoại", value: phone)
                }
                if let email, !email.isEmpty {
                    if !displayName.isEmpty || (phone?.isEmpty == false) {
                        Divider().background(AlignTheme.studioHairlineSubtle)
                    }
                    detailRow(label: "Email", value: email)
                }

            case .productBarcode(let code, let formatLabel):
                detailRow(label: "Định dạng", value: formatLabel)
                Divider().background(AlignTheme.studioHairlineSubtle)
                detailRow(label: "Mã số", value: code)

            default:
                Text(qrCode.rawValue)
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AlignTheme.studioSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.7)
                )
        )
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(AlignTheme.studioInkSecondary)
            Spacer(minLength: 10)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(AlignTheme.studioInkPrimary)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        }
    }
}
