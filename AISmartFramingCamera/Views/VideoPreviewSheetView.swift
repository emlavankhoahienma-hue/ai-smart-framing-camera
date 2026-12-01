import SwiftUI
import AVFoundation
import Photos
import UIKit

// MARK: - Synchronized Playback Controller (Exact Aspect Layer + Seamless Looping + Clean Teardown)
@MainActor
private final class StudioVideoPlayerController: ObservableObject {
    @Published var player: AVPlayer? = nil
    @Published var playerID: UUID = UUID()
    @Published var isPlaying: Bool = false
    @Published var isMuted: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isScrubbing: Bool = false

    private var timeObserver: Any? = nil
    private var observedPlayer: AVPlayer? = nil
    private var endObserver: NSObjectProtocol? = nil
    private var activeURL: URL? = nil
    private var activeCompositionToken: UUID? = nil

    func load(
        url: URL,
        videoComposition: AVVideoComposition? = nil,
        compositionToken: UUID? = nil,
        seekTo: Double? = nil,
        autoPlay: Bool
    ) {
        if activeURL == url && activeCompositionToken == compositionToken, let existing = player {
            if let seekSec = seekTo {
                seek(to: seekSec)
            }
            if autoPlay && !isPlaying {
                existing.play()
                isPlaying = true
            } else if !autoPlay && isPlaying {
                existing.pause()
                isPlaying = false
            }
            return
        }

        let preservedDuration = duration
        teardown()
        activeURL = url
        activeCompositionToken = compositionToken
        playerID = UUID()

        let item = AVPlayerItem(url: url)
        item.videoComposition = videoComposition
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.actionAtItemEnd = .none
        newPlayer.isMuted = isMuted
        self.player = newPlayer
        self.observedPlayer = newPlayer
        self.duration = preservedDuration
        self.currentTime = max(0, seekTo ?? 0)

        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
                if let itemDur = self.player?.currentItem?.duration {
                    let durSec = CMTimeGetSeconds(itemDur)
                    if durSec.isFinite && durSec > 0.01 {
                        self.duration = durSec
                    }
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let activePlayer = self.player else { return }
                activePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if self.isPlaying {
                            self.player?.play()
                        }
                    }
                }
            }
        }

        if let seekSec = seekTo, seekSec > 0.01 {
            let target = CMTime(seconds: seekSec, preferredTimescale: 600)
            newPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        if autoPlay {
            newPlayer.play()
            isPlaying = true
        } else {
            isPlaying = false
        }
    }

    func setTemporaryVideoComposition(_ composition: AVVideoComposition?) {
        guard let player, let item = player.currentItem else { return }
        item.videoComposition = composition
        if !isPlaying {
            let target = CMTime(seconds: max(0, currentTime), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let clamped = max(0, min(seconds, max(duration, 0.01)))
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func teardown() {
        if let observer = timeObserver, let targetPlayer = observedPlayer {
            targetPlayer.removeTimeObserver(observer)
        }
        timeObserver = nil
        observedPlayer = nil
        if let endObs = endObserver {
            NotificationCenter.default.removeObserver(endObs)
            endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        activeURL = nil
        activeCompositionToken = nil
        isPlaying = false
        currentTime = 0
    }
}

private struct VideoShareActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Zero-Chrome Pixel-Fitted AVPlayerLayer Host
private struct StudioVideoLayerView: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerLayerHostView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerLayerHostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - Unified Full-Screen Studio Video Preview View
public struct VideoPreviewSheetView: View {
    let videoURL: URL
    @ObservedObject var viewModel: CameraViewModel
    let isAlreadySavedInPhotos: Bool
    @Environment(\.dismiss) private var dismiss

    @StateObject private var playback = StudioVideoPlayerController()

    private enum MotionTrackingMode: Equatable {
        case idle
        case selectingSubject
        case analyzing
        case previewing
        case correctingAnchor
    }

    @State private var activeMetadata: VideoPreviewMetadata = .placeholder
    @State private var originalVideoMetadata: VideoPreviewMetadata = .placeholder
    @State private var posterThumbnail: UIImage? = nil
    @State private var isProcessingVideo: Bool = false
    @State private var exportProgress: Double = 0.0
    @State private var processingTitle: String = "Đang xử lý video chất lượng gốc..."
    @State private var statusBannerText: String? = nil
    @State private var exportErrorMessage: String? = nil
    @State private var isSavingToLibrary: Bool = false
    @State private var hasSavedToPhotos: Bool
    @State private var processedVideoURL: URL? = nil
    @State private var isWindowedZoomAlreadyCropped: Bool = false
    @State private var hasAppliedColorGrade: Bool = false
    @State private var activeFrameStyle: VideoExportFrameStyle = .off
    @State private var isShowingInfoSheet: Bool = false
    @State private var isShowingShareSheet: Bool = false
    @State private var shareSheetURL: URL? = nil
    @State private var showCenterPlayPulse: Bool = false
    @State private var dismissDragOffsetY: CGFloat = 0
    @State private var metadataLoadTask: Task<Void, Never>? = nil
    @State private var exportTask: Task<Void, Never>? = nil

    // Video Motion Tracking Studio State (Stage 1)
    @State private var motionMode: MotionTrackingMode = .idle
    @State private var motionConfig: MotionTrackConfig = MotionTrackConfig()
    @State private var motionThumbnails: [UIImage] = []
    @State private var detectedSubjects: [MotionDetectedSubject] = []
    @State private var selectedSubjectForTracking: MotionDetectedSubject? = nil
    @State private var selectedSubjectTimestamp: Double = 0.0
    @State private var isScanningSubjects: Bool = false
    @State private var motionAnalyzeProgress: Double = 0.0
    @State private var cachedTrackGraph: CachedVideoTrackGraph? = nil
    @State private var activeMotionTrackResult: VideoMotionTrackResult? = nil
    @State private var activeMotionComposition: AVVideoComposition? = nil
    @State private var activeMotionCompositionToken: UUID? = nil
    @State private var motionTrackAnchors: [MotionTrackUserAnchor] = []
    @State private var hasExportedCurrentMotionTrack: Bool = false
    @State private var isComparingOriginalMotion: Bool = false
    @State private var motionThumbnailsTask: Task<Void, Never>? = nil
    @State private var motionScanTask: Task<Void, Never>? = nil
    @State private var motionAnalyzeTask: Task<Void, Never>? = nil
    @State private var motionRecomputeTask: Task<Void, Never>? = nil
    @State private var compareHoldTask: Task<Void, Never>? = nil

    public init(videoURL: URL, viewModel: CameraViewModel, isAlreadySavedInPhotos: Bool = false) {
        self.videoURL = videoURL
        self.viewModel = viewModel
        self.isAlreadySavedInPhotos = isAlreadySavedInPhotos
        _hasSavedToPhotos = State(initialValue: isAlreadySavedInPhotos)
    }

    private var activeDisplayURL: URL {
        processedVideoURL ?? videoURL
    }

    private var isInMotionWorkspace: Bool {
        motionMode != .idle
    }

    private var needsMotionTrackExportBeforeSaveOrShare: Bool {
        activeMotionTrackResult != nil && !hasExportedCurrentMotionTrack
    }

    private var stageDisplaySize: CGSize {
        if motionMode == .selectingSubject || motionMode == .correctingAnchor || motionMode == .analyzing {
            return originalVideoMetadata.displaySize
        }
        return activeMetadata.displaySize
    }

    private var hasWindowedParams: Bool {
        guard !isAlreadySavedInPhotos else { return false }
        if let focal = viewModel.lastRecordedVideoWindowedFocal {
            return focal > 24.1 ||
                (viewModel.lastRecordedVideoWindowedAspect != nil && viewModel.lastRecordedVideoWindowedAspect != .ratio16_9) ||
                viewModel.recordedVideoWindowedKeyframes.contains(where: { $0.focalLength > 24.1 || $0.aspectRatio != .ratio16_9 })
        }
        return viewModel.recordedVideoWindowedKeyframes.contains(where: { $0.focalLength > 24.1 || $0.aspectRatio != .ratio16_9 })
    }

    private var shouldAutoApplyMasterFrame: Bool {
        !isAlreadySavedInPhotos &&
        viewModel.isMasterWatermarkEnabled &&
        viewModel.isVideoMasterFrameEnabled &&
        !viewModel.isDualCameraActive
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AlignTheme.studioCanvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    cleanTopHeaderBar

                    videoStageViewport
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    studioBottomPanel
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .sheet(isPresented: $isShowingInfoSheet) {
                videoInfoInspectorSheet
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingShareSheet) {
                if let urlToShare = shareSheetURL {
                    VideoShareActivitySheet(items: [urlToShare])
                }
            }
            .onChange(of: motionConfig) { _, newConfig in
                guard motionMode == .previewing, cachedTrackGraph != nil else { return }
                scheduleInMemoryMotionRecompute(config: newConfig)
            }
            .onAppear {
                CameraLogger.lifecycle("VIEW_APPEAR", detail: "VideoPreviewSheetView", category: .capture)
                inspectVideoAsset(at: videoURL, isOriginalAsset: true)

                let initialStyle: VideoExportFrameStyle = shouldAutoApplyMasterFrame
                    ? .masterFrame
                    : (isAlreadySavedInPhotos ? .off : VideoExportFrameStyle(from: viewModel.videoInfoFrameStyle))
                activeFrameStyle = initialStyle

                if hasWindowedParams {
                    applyWindowedZoomCrop(autoSave: false)
                } else if initialStyle != .off {
                    processVideoExport(
                        applyColorGrading: false,
                        applyWindowCrop: false,
                        frameStyle: initialStyle,
                        autoSave: false
                    )
                } else {
                    playback.load(url: videoURL, autoPlay: true)
                }
            }
            .onDisappear {
                CameraLogger.lifecycle("VIEW_DISAPPEAR", detail: "VideoPreviewSheetView", category: .capture)
                metadataLoadTask?.cancel()
                motionThumbnailsTask?.cancel()
                motionScanTask?.cancel()
                motionAnalyzeTask?.cancel()
                motionRecomputeTask?.cancel()
                compareHoldTask?.cancel()
                exportTask?.cancel()
                playback.teardown()
            }
        }
    }

    // MARK: - 1. Clean Top Header Bar (1:1 Parity with CapturedPhotoPreviewView)
    private var cleanTopHeaderBar: some View {
        HStack {
            if isInMotionWorkspace {
                Button(action: {
                    handleMotionTopLeftClose()
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.90))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .disabled(motionMode == .analyzing)
                .accessibilityLabel("Quay lại")
            } else {
                Button(action: {
                    playback.teardown()
                    dismiss()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.90))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng")
            }

            Spacer()

            VStack(spacing: 2) {
                if isInMotionWorkspace {
                    Text(motionHeaderTitle)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    if let sub = motionHeaderSubtitle {
                        Text(sub)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                    }
                } else {
                    Text(activeMetadata.headerPrimaryLine)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    Text(activeMetadata.headerSecondaryLine)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }
            }

            Spacer()

            if motionMode == .previewing {
                Button(action: {
                    clearMotionTrackingAndRestoreOriginal()
                }) {
                    Text("Tắt")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tắt theo dõi chủ thể")
            } else if isInMotionWorkspace {
                Color.clear
                    .frame(width: 36, height: 36)
            } else {
                Button(action: { isShowingInfoSheet = true }) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.90))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Thông số video")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var motionHeaderTitle: String {
        switch motionMode {
        case .idle: return ""
        case .selectingSubject: return "Theo dõi chủ thể"
        case .analyzing: return "Đang phân tích"
        case .previewing: return "Xem trước theo dõi"
        case .correctingAnchor: return "Sửa mốc theo dõi"
        }
    }

    private var motionHeaderSubtitle: String? {
        switch motionMode {
        case .previewing:
            if let res = activeMotionTrackResult {
                return "\(Int(res.outputSize.width))×\(Int(res.outputSize.height)) · \(res.config.aspectRatio.rawValue)"
            }
            return nil
        case .selectingSubject, .correctingAnchor:
            return "\(Int(originalVideoMetadata.displaySize.width))×\(Int(originalVideoMetadata.displaySize.height))"
        case .idle, .analyzing:
            return nil
        }
    }

    // MARK: - 2. Pixel-Synced Video Stage Viewport
    private var videoStageViewport: some View {
        GeometryReader { geo in
            let insetSize = CGSize(
                width: max(1, geo.size.width - 28),
                height: max(1, geo.size.height - 12)
            )
            let fittedSize = VideoPreviewMetadata.fittedViewportSize(
                videoSize: stageDisplaySize,
                in: insetSize
            )

            ZStack {
                Color.clear

                ZStack {
                    // Instant First-Frame Poster (prevents blank box during player attach or export)
                    if let poster = posterThumbnail {
                        Image(uiImage: poster)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .clipped()
                    } else {
                        AlignTheme.studioSurface
                    }

                    // Pixel-Exact AVPlayerLayer Synced to Active Video Aspect
                    if let activePlayer = playback.player, !isProcessingVideo {
                        StudioVideoLayerView(player: activePlayer)
                            .id(playback.playerID)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                    }

                    // Subject Selection / Correction Boxes Overlay (aligned 1:1 to fitted video frame)
                    if (motionMode == .selectingSubject || motionMode == .correctingAnchor), !isProcessingVideo {
                        VideoMotionBoxOverlayLayer(
                            subjects: detectedSubjects,
                            selectedSubjectID: selectedSubjectForTracking?.id,
                            isScanning: isScanningSubjects,
                            isCorrectionMode: motionMode == .correctingAnchor,
                            onSelectSubject: { chosen in
                                viewModel.haptics.triggerSelectionChange()
                                selectedSubjectForTracking = chosen
                                selectedSubjectTimestamp = playback.currentTime
                            }
                        )
                        .frame(width: fittedSize.width, height: fittedSize.height)
                    }

                    // Single-Pass NV12 Analysis Progress Overlay
                    if motionMode == .analyzing {
                        VideoMotionAnalyzingOverlay(
                            progress: motionAnalyzeProgress,
                            onCancel: {
                                cancelMotionAnalysis()
                            }
                        )
                        .frame(width: fittedSize.width, height: fittedSize.height)
                    }

                    // Tap to Play / Pause Subtle Center Glyph (hidden during subject picking / analyzing)
                    if !isProcessingVideo &&
                        motionMode != .selectingSubject &&
                        motionMode != .correctingAnchor &&
                        motionMode != .analyzing &&
                        (!playback.isPlaying || showCenterPlayPulse) {
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.46))
                                .frame(width: 54, height: 54)
                                .overlay(
                                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.7)
                                )
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.white)
                                .offset(x: playback.isPlaying ? 0 : 1.5)
                        }
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                    }

                    // Export Progress Frosted Overlay (with Clean Cancel Button)
                    if isProcessingVideo {
                        Color.black.opacity(0.58)

                        VStack(spacing: 12) {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AlignTheme.studioAccent))
                                .scaleEffect(1.05)

                            Text(processingTitle)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .multilineTextAlignment(.center)

                            if exportProgress > 0.01 {
                                VStack(spacing: 6) {
                                    ProgressView(value: min(max(exportProgress, 0), 1))
                                        .tint(AlignTheme.studioAccent)
                                        .frame(width: 170)

                                    Text("\(Int(round(exportProgress * 100)))% · Giữ nguyên độ phân giải & âm thanh gốc")
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundColor(AlignTheme.studioInkSecondary)
                                }
                            }

                            Button(action: { cancelVideoExport() }) {
                                Text("Hủy")
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .foregroundColor(AlignTheme.studioInkPrimary)
                                    .padding(.horizontal, 20)
                                    .frame(height: 34)
                                    .background(Capsule().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .background(StudioGlassRoundedSurface(cornerRadius: 16, tintOpacity: 0.76, borderOpacity: 0.16))
                        .padding(.horizontal, 16)
                    }
                }
                .frame(width: fittedSize.width, height: fittedSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AlignTheme.studioHairline, lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.45), radius: 18, y: 8)
                .offset(y: dismissDragOffsetY)
                .animation(.spring(response: 0.30, dampingFraction: 0.86), value: stageDisplaySize)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isProcessingVideo,
                          motionMode == .idle || motionMode == .previewing else { return }
                    playback.togglePlayPause()
                    triggerPlayPulse()
                }
                .onLongPressGesture(
                    minimumDuration: 0.25,
                    maximumDistance: 24,
                    perform: {},
                    onPressingChanged: { pressing in
                        guard motionMode == .previewing, activeMotionComposition != nil else { return }
                        handleHoldToCompareOriginal(pressing: pressing)
                    }
                )
                .gesture(
                    DragGesture(minimumDistance: 14)
                        .onChanged { val in
                            guard !isProcessingVideo,
                                  motionMode == .idle,
                                  val.translation.height > 10,
                                  abs(val.translation.height) > abs(val.translation.width) * 1.35 else { return }
                            dismissDragOffsetY = max(0, val.translation.height * 0.72)
                        }
                        .onEnded { val in
                            if dismissDragOffsetY > 0 {
                                if val.translation.height > 110 || val.predictedEndTranslation.height > 190 {
                                    playback.teardown()
                                    dismiss()
                                } else {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                                        dismissDragOffsetY = 0
                                    }
                                }
                            }
                        }
                )

                // Floating Status / Error Pill (Anchored Cleanly at Bottom of Stage)
                VStack {
                    Spacer()
                    if let err = exportErrorMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(AlignTheme.studioRecordRed)
                            Text(err)
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(Color(white: 0.12).opacity(0.94))
                        )
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if let note = statusBannerText, !isProcessingVideo {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(AlignTheme.studioPositive)
                            Text(note)
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundColor(AlignTheme.studioInkPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(StudioGlassCapsule(tintOpacity: 0.68, borderOpacity: 0.14))
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: - 3. Studio Bottom Panel (Switches Cleanly Between Standard Dock & Motion Tracking Workspace)
    @ViewBuilder
    private var studioBottomPanel: some View {
        switch motionMode {
        case .selectingSubject:
            VideoMotionSelectionBottomBar(
                thumbnails: motionThumbnails,
                currentTime: playback.currentTime,
                duration: max(playback.duration, originalVideoMetadata.durationSeconds, 0.1),
                hasSelectedSubject: selectedSubjectForTracking != nil,
                isCorrectionMode: false,
                onScrubChanged: { t in
                    playback.isScrubbing = true
                    playback.seek(to: t)
                    selectedSubjectForTracking = nil
                },
                onScrubEnded: { t in
                    playback.isScrubbing = false
                    playback.seek(to: t)
                    scheduleSubjectScan(at: t, preferCachedGraph: true)
                },
                onCancel: {
                    cancelSelectionOrCorrection()
                },
                onConfirm: {
                    startMotionTrackingAnalysis()
                }
            )

        case .correctingAnchor:
            VideoMotionSelectionBottomBar(
                thumbnails: motionThumbnails,
                currentTime: playback.currentTime,
                duration: max(playback.duration, originalVideoMetadata.durationSeconds, 0.1),
                hasSelectedSubject: selectedSubjectForTracking != nil,
                isCorrectionMode: true,
                onScrubChanged: { t in
                    playback.isScrubbing = true
                    playback.seek(to: t)
                    selectedSubjectForTracking = nil
                },
                onScrubEnded: { t in
                    playback.isScrubbing = false
                    playback.seek(to: t)
                    scheduleSubjectScan(at: t, preferCachedGraph: true)
                },
                onCancel: {
                    cancelSelectionOrCorrection()
                },
                onConfirm: {
                    applyCorrectionAnchorSelection()
                }
            )

        case .analyzing:
            Color.clear
                .frame(height: 112)
                .background(AlignTheme.studioCanvas)

        case .previewing:
            VStack(spacing: 8) {
                playbackTransportBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                VideoMotionPreviewBottomBar(
                    config: $motionConfig,
                    anchorCount: motionTrackAnchors.count,
                    hitZoomCap: activeMotionTrackResult?.hitZoomCap ?? false,
                    occludedFrames: activeMotionTrackResult?.diagnostics.occludedFrames ?? 0,
                    isComparingOriginal: isComparingOriginalMotion,
                    onAddCorrectionAnchor: {
                        enterCorrectionAnchorMode()
                    },
                    onReselectSubject: {
                        enterSubjectSelectionMode(resetSelection: true)
                    },
                    onDone: {
                        finishMotionPreviewToIdle()
                    }
                )
            }
            .background(AlignTheme.studioCanvas)

        case .idle:
            standardStudioBottomPanel
        }
    }

    private var standardStudioBottomPanel: some View {
        VStack(spacing: 12) {
            // 3A. Minimalist Scrubber & Mute Transport Row
            playbackTransportBar
                .padding(.horizontal, 16)

            // 3B. Optional Windowed Zoom Quick Action
            if hasWindowedParams && !isWindowedZoomAlreadyCropped && activeMotionTrackResult == nil {
                let focal = viewModel.lastRecordedVideoWindowedFocal ?? 24.0
                Button(action: {
                    applyWindowedZoomCrop(autoSave: false)
                }) {
                    HStack(spacing: 7) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                        Text("Cắt khung Windowed Zoom (\(Int(focal))mm)")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(AlignTheme.studioInkTertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(AlignTheme.studioSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isProcessingVideo)
                .padding(.horizontal, 16)
            }

            // 3C. Compact Video Frame Style Strip
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("KHUNG VIDEO")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(AlignTheme.studioInkSecondary)

                    Spacer()

                    if activeFrameStyle == .masterFrame {
                        Text(viewModel.masterWatermarkTheme == .white ? "Trắng Leica" : "Đen Studio")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    } else if activeFrameStyle != .off {
                        Text(activeFrameStyle.rawValue)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                    }
                }
                .padding(.horizontal, 18)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VideoExportFrameStyle.allCases) { style in
                            let isSelected = (activeFrameStyle == style)
                            Button(action: {
                                selectFrameStyle(style)
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: style.icon)
                                        .font(.system(size: 11, weight: .medium))
                                    Text(style.rawValue)
                                        .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7.5)
                                .background(isSelected ? AlignTheme.studioActivePillFill : AlignTheme.studioSurface)
                                .foregroundColor(isSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isProcessingVideo)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            // 3D. Unified Bottom Action Dock (Monochrome Neutral Icons + Single Snow White Save Pill)
            HStack(spacing: 8) {
                // 1. Motion Tracking Studio Entry
                Button(action: {
                    openMotionTrackingWorkspace()
                }) {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "person.crop.square")
                                .font(.system(size: 16.5, weight: .medium))
                            if activeMotionTrackResult != nil {
                                Circle()
                                    .fill(StudioPrecisionTickSlider.applePhotosGold)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text("Theo dõi")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundColor(activeMotionTrackResult != nil ? AlignTheme.studioInkPrimary : .white.opacity(0.88))
                    .frame(width: 60, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(isProcessingVideo)

                // 2. Color Grade Action
                Button(action: {
                    processVideoExport(
                        applyColorGrading: true,
                        applyWindowCrop: hasWindowedParams && !isWindowedZoomAlreadyCropped && activeMotionTrackResult == nil,
                        frameStyle: activeFrameStyle,
                        autoSave: false,
                        autoShare: false
                    )
                }) {
                    VStack(spacing: 3) {
                        Image(systemName: hasAppliedColorGrade ? "camera.filters" : "wand.and.stars")
                            .font(.system(size: 16.5, weight: .medium))
                        Text(hasAppliedColorGrade ? "Đã màu" : "Áp màu")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundColor(hasAppliedColorGrade ? AlignTheme.studioInkPrimary : .white.opacity(0.88))
                    .frame(width: 56, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(isProcessingVideo)

                // 3. Center: High-Contrast Snow White Save Pill (Exports Full-Res Tracked Video If Needed)
                Button(action: {
                    if needsMotionTrackExportBeforeSaveOrShare {
                        processVideoExport(
                            applyColorGrading: hasAppliedColorGrade,
                            applyWindowCrop: false,
                            frameStyle: activeFrameStyle,
                            autoSave: true,
                            autoShare: false
                        )
                    } else {
                        saveVideoToPhotos()
                    }
                }) {
                    HStack(spacing: 7) {
                        if isSavingToLibrary {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .black))
                                .scaleEffect(0.78)
                        } else {
                            Image(systemName: hasSavedToPhotos ? "checkmark" : "arrow.down")
                                .font(.system(size: 13.5, weight: .bold))
                        }
                        Text(hasSavedToPhotos ? "Đã lưu" : "Lưu video")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        Capsule()
                            .fill(hasSavedToPhotos ? AlignTheme.studioPositive : Color.white)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isProcessingVideo || isSavingToLibrary)

                // 4. Right: Share (exports full-res tracked video on demand if live preview wasn't exported yet)
                if needsMotionTrackExportBeforeSaveOrShare {
                    Button(action: {
                        processVideoExport(
                            applyColorGrading: hasAppliedColorGrade,
                            applyWindowCrop: false,
                            frameStyle: activeFrameStyle,
                            autoSave: false,
                            autoShare: true
                        )
                    }) {
                        VStack(spacing: 3) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .medium))
                            Text("Chia sẻ")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(0.88))
                        .frame(width: 56, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(isProcessingVideo)
                } else {
                    ShareLink(item: activeDisplayURL) {
                        VStack(spacing: 3) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .medium))
                            Text("Chia sẻ")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(0.88))
                        .frame(width: 56, height: 44)
                    }
                    .disabled(isProcessingVideo)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
        .padding(.top, 8)
        .background(AlignTheme.studioCanvas)
    }

    // MARK: - Playback Transport Scrubber Row
    private var playbackTransportBar: some View {
        let totalDuration = max(playback.duration, activeMetadata.durationSeconds, 0.1)
        let currentClamped = min(max(playback.currentTime, 0), totalDuration)

        return HStack(spacing: 10) {
            Button(action: {
                guard !isProcessingVideo else { return }
                playback.togglePlayPause()
            }) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(AlignTheme.studioSurface))
                    .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .disabled(isProcessingVideo)

            Text(VideoPreviewMetadata.formatDuration(currentClamped))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundColor(AlignTheme.studioInkSecondary)
                .frame(minWidth: 32, alignment: .leading)

            Slider(
                value: Binding(
                    get: { currentClamped },
                    set: { newSec in
                        playback.seek(to: newSec)
                    }
                ),
                in: 0...totalDuration,
                onEditingChanged: { editing in
                    playback.isScrubbing = editing
                }
            )
            .tint(AlignTheme.studioAccent)
            .disabled(isProcessingVideo)

            Text(VideoPreviewMetadata.formatDuration(totalDuration))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundColor(AlignTheme.studioInkTertiary)
                .frame(minWidth: 32, alignment: .trailing)

            Button(action: {
                playback.toggleMute()
            }) {
                Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(playback.isMuted ? AlignTheme.studioInkSecondary : AlignTheme.studioInkPrimary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(AlignTheme.studioSurface))
                    .overlay(Circle().stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.6))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 4. Video Info Inspector Sheet (Parity with CapturedPhotoPreviewView)
    private var videoInfoInspectorSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("THÔNG SỐ VIDEO")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            infoStatCell(
                                label: "Độ phân giải",
                                value: "\(Int(round(activeMetadata.displaySize.width))) × \(Int(round(activeMetadata.displaySize.height))) (\(activeMetadata.resolutionTierLabel))"
                            )
                            infoStatCell(
                                label: "Tốc độ khung hình",
                                value: activeMetadata.nominalFPS >= 1 ? "\(Int(round(activeMetadata.nominalFPS))) fps" : "—"
                            )
                            infoStatCell(
                                label: "Thời lượng",
                                value: VideoPreviewMetadata.formatDuration(max(activeMetadata.durationSeconds, playback.duration))
                            )
                            infoStatCell(
                                label: "Định dạng & Dung lượng",
                                value: "\(activeMetadata.codecLabel) · \(VideoPreviewMetadata.formatFileSize(activeMetadata.fileSizeBytes))"
                            )
                            infoStatCell(
                                label: "Tỉ lệ khung hình",
                                value: activeMetadata.aspectRatioLabel
                            )
                            infoStatCell(
                                label: "Khung trình chiếu",
                                value: activeFrameStyle.rawValue
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("QUANG HỌC & PHƠI SÁNG")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(AlignTheme.studioInkSecondary)

                        let specs = viewModel.lastRecordedVideoSpecs
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            infoStatCell(label: "Tiêu cự & Khẩu độ", value: "\(specs.focalLength) · \(specs.aperture)")
                            infoStatCell(label: "Phơi sáng", value: "\(specs.shutterSpeed) · \(specs.iso)")
                        }
                    }
                }
                .padding(18)
            }
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Thông số video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Xong") { isShowingInfoSheet = false }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func infoStatCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundColor(AlignTheme.studioInkSecondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundColor(AlignTheme.studioInkPrimary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AlignTheme.studioSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(AlignTheme.studioHairlineSubtle, lineWidth: 0.6)
                )
        )
    }

    // MARK: - Actions & Asset Inspection
    private func triggerPlayPulse() {
        withAnimation(.easeOut(duration: 0.14)) {
            showCenterPlayPulse = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 550_000_000)
            withAnimation(.easeOut(duration: 0.22)) {
                showCenterPlayPulse = false
            }
        }
    }

    private func selectFrameStyle(_ style: VideoExportFrameStyle) {
        viewModel.haptics.triggerSelectionChange()
        activeFrameStyle = style
        viewModel.videoInfoFrameStyle = style.cinemaInfoStyle

        if let tracked = activeMotionTrackResult {
            hasExportedCurrentMotionTrack = false
            hasSavedToPhotos = false
            if style == .off && !hasAppliedColorGrade {
                processedVideoURL = nil
                statusBannerText = "Đang xem trước theo dõi (\(tracked.config.aspectRatio.rawValue))"
                Task { @MainActor in
                    await applyLiveTrackedPreview(result: tracked, seekTo: playback.currentTime, autoPlay: true)
                }
            } else {
                processVideoExport(
                    applyColorGrading: hasAppliedColorGrade,
                    applyWindowCrop: false,
                    frameStyle: style,
                    autoSave: false,
                    autoShare: false
                )
            }
            return
        }

        if style == .off && !hasWindowedParams && !hasAppliedColorGrade {
            processedVideoURL = nil
            hasSavedToPhotos = isAlreadySavedInPhotos
            statusBannerText = "Đang xem video gốc nguyên bản"
            inspectVideoAsset(at: videoURL, isOriginalAsset: false)
            playback.load(url: videoURL, autoPlay: true)
        } else {
            processVideoExport(
                applyColorGrading: hasAppliedColorGrade,
                applyWindowCrop: hasWindowedParams && !isWindowedZoomAlreadyCropped,
                frameStyle: style,
                autoSave: false,
                autoShare: false
            )
        }
    }

    private func inspectVideoAsset(at url: URL, isOriginalAsset: Bool = false) {
        metadataLoadTask?.cancel()
        metadataLoadTask = Task {
            let asset = AVURLAsset(url: url)
            let fileBytes: Int64 = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0

            var displaySize = CGSize(width: 1080, height: 1920)
            var durationSeconds: Double = 0
            var nominalFPS: Double = 0
            var codecLabel = viewModel.selectedVideoCodec == .hevc ? "HEVC" : "H.264"

            do {
                let durTime = try await asset.load(.duration)
                let sec = CMTimeGetSeconds(durTime)
                if sec.isFinite && sec > 0 {
                    durationSeconds = sec
                }
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                if let track = videoTracks.first {
                    let (natSize, transform, fps, descriptions) = try await track.load(
                        .naturalSize,
                        .preferredTransform,
                        .nominalFrameRate,
                        .formatDescriptions
                    )
                    displaySize = VideoPreviewMetadata.orientedSize(
                        naturalSize: natSize,
                        preferredTransform: transform
                    )
                    if fps.isFinite && fps > 0 {
                        nominalFPS = Double(fps)
                    }
                    if let desc = descriptions.first {
                        let subType = CMFormatDescriptionGetMediaSubType(desc)
                        switch subType {
                        case kCMVideoCodecType_HEVC: codecLabel = "HEVC"
                        case kCMVideoCodecType_H264: codecLabel = "H.264"
                        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422LT:
                            codecLabel = "ProRes"
                        default:
                            break
                        }
                    }
                }
            } catch {
                CameraLogger.warning("VideoPreviewSheetView: Không đọc được metadata video: \(error.localizedDescription)", category: .capture)
            }

            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 1280, height: 1280)
            let thumbImage: UIImage?
            if let cg = try? await gen.image(at: .zero).image {
                thumbImage = UIImage(cgImage: cg)
            } else {
                thumbImage = nil
            }

            guard !Task.isCancelled else { return }
            let meta = VideoPreviewMetadata(
                displaySize: displaySize,
                durationSeconds: durationSeconds,
                nominalFPS: nominalFPS,
                codecLabel: codecLabel,
                fileSizeBytes: fileBytes
            )
            await MainActor.run {
                self.activeMetadata = meta
                if isOriginalAsset {
                    self.originalVideoMetadata = meta
                }
                if durationSeconds > 0.01 && self.playback.duration <= 0.01 {
                    self.playback.duration = durationSeconds
                }
                if let thumbImage {
                    self.posterThumbnail = thumbImage
                }
            }
        }
    }

    private func applyWindowedZoomCrop(autoSave: Bool) {
        let fallbackFocal = viewModel.recordedVideoWindowedKeyframes.last?.focalLength ?? viewModel.windowedZoomFocalLength
        let fallbackAspect = viewModel.recordedVideoWindowedKeyframes.last?.aspectRatio ?? viewModel.windowedZoomAspectRatio
        let windowFocal = viewModel.lastRecordedVideoWindowedFocal ?? fallbackFocal
        let windowAspect = viewModel.lastRecordedVideoWindowedAspect ?? fallbackAspect
        guard !isWindowedZoomAlreadyCropped,
              (windowFocal > 24.1 || windowAspect != .ratio16_9 || viewModel.recordedVideoWindowedKeyframes.contains(where: { $0.focalLength > 24.1 || $0.aspectRatio != .ratio16_9 })) else { return }
        processVideoExport(
            applyColorGrading: hasAppliedColorGrade,
            applyWindowCrop: true,
            frameStyle: activeFrameStyle,
            autoSave: autoSave,
            autoShare: false
        )
    }

    private func cancelVideoExport() {
        exportTask?.cancel()
        exportTask = nil
    }

    // MARK: - High-Fidelity Video Rendering Pipeline (AVAssetReader + AVAssetWriter + Audio Passthrough)
    private func processVideoExport(
        applyColorGrading: Bool,
        applyWindowCrop: Bool,
        frameStyle: VideoExportFrameStyle,
        autoSave: Bool,
        autoShare: Bool = false
    ) {
        guard !isProcessingVideo else { return }
        isProcessingVideo = true
        exportProgress = 0.02
        exportErrorMessage = nil
        statusBannerText = nil
        playback.pause()

        let motionPlan = activeMotionTrackResult?.exportPlan

        if motionPlan != nil && frameStyle == .masterFrame {
            processingTitle = "Đang xuất video theo dõi & ghép Khung Master..."
        } else if motionPlan != nil {
            processingTitle = "Đang xuất video theo dõi chất lượng gốc..."
        } else if applyWindowCrop && frameStyle == .masterFrame {
            processingTitle = "Đang cắt Windowed Zoom & ghép Khung Master..."
        } else if applyWindowCrop {
            processingTitle = "Đang cắt Windowed Zoom chất lượng gốc..."
        } else if frameStyle == .masterFrame {
            processingTitle = "Đang ghép Khung Master (giữ chất lượng gốc)..."
        } else if applyColorGrading {
            processingTitle = "Đang áp màu chất lượng gốc..."
        } else {
            processingTitle = "Đang xử lý khung video chất lượng gốc..."
        }

        // Always read from full-res original videoURL when applying motionTrackExportPlan to avoid double-encoding.
        let sourceURL: URL
        if motionPlan != nil {
            sourceURL = videoURL
        } else {
            sourceURL = (isWindowedZoomAlreadyCropped && !applyWindowCrop) ? (processedVideoURL ?? videoURL) : videoURL
        }
        let windowAspect = viewModel.lastRecordedVideoWindowedAspect ?? viewModel.recordedVideoWindowedKeyframes.last?.aspectRatio ?? viewModel.windowedZoomAspectRatio
        let deviceName = viewModel.masterWatermarkDeviceName.isEmpty ? "ALIGN STUDIO" : viewModel.masterWatermarkDeviceName
        let recordedKeyframes = viewModel.recordedVideoWindowedKeyframes
        let fallbackKeyframe = WindowedZoomKeyframe(
            timestamp: 0,
            focalLength: viewModel.lastRecordedVideoWindowedFocal ?? viewModel.windowedZoomFocalLength,
            normalizedCenter: viewModel.lastRecordedVideoWindowedCenter,
            baseOpticalZoom: viewModel.lastRecordedVideoWindowedBaseZoom,
            aspectRatio: windowAspect
        )
        let proControls = ProVideoManualControlsService.shared
        let liveAperture = String(format: "f/%.1f", proControls.hardwareLensAperture > 0 ? proControls.hardwareLensAperture : 1.8)
        let activeShutterReciprocal = max(1, Int(round(proControls.isAutoShutter ? proControls.measuredLiveShutterSpeed : proControls.currentShutterSpeed)))
        let liveShutterText = "1/\(activeShutterReciprocal)s"
        let liveISOValue = max(25, Int(round(proControls.isAutoISO ? proControls.measuredLiveISO : proControls.currentISO)))
        let fallbackFPS = max(1, Int(round(viewModel.selectedVideoFormatOption.fps)))

        let masterConfig = HighFidelityVideoExporter.MasterFrameConfig(
            deviceName: deviceName,
            theme: viewModel.masterWatermarkTheme,
            logoStyle: viewModel.masterWatermarkLogoStyle,
            customLogo: viewModel.masterWatermarkCustomLogoImage,
            specs: viewModel.lastRecordedVideoSpecs,
            videoTag: "\(viewModel.selectedVideoFormatOption.width >= 3840 ? "4K" : "1080p") · \(fallbackFPS)fps"
        )

        let options = HighFidelityVideoExporter.ExportOptions(
            sourceURL: sourceURL,
            preferredCodec: viewModel.selectedVideoCodec,
            applyWindowCrop: (motionPlan == nil) && applyWindowCrop,
            windowAspect: windowAspect,
            recordedKeyframes: recordedKeyframes,
            fallbackKeyframe: fallbackKeyframe,
            applyColorGrading: applyColorGrading,
            filterPreset: viewModel.isFilmSimulationActive ? viewModel.selectedFilmPreset : .standard,
            aiColorParams: viewModel.isAIFullColorEnabled ? viewModel.currentAIColorParams : nil,
            infoFrameStyle: frameStyle,
            masterFrameConfig: masterConfig,
            liveAperture: liveAperture,
            liveShutterText: liveShutterText,
            liveISOValue: liveISOValue,
            fallbackFPS: fallbackFPS,
            motionTrackExportPlan: motionPlan
        )

        exportTask?.cancel()
        exportTask = Task {
            do {
                let finalURL = try await HighFidelityVideoExporter.export(options: options) { progress in
                    Task { @MainActor in
                        self.exportProgress = progress
                    }
                }

                await MainActor.run {
                    self.exportTask = nil
                    self.isProcessingVideo = false
                    self.exportProgress = 1.0
                    if applyWindowCrop && motionPlan == nil {
                        self.isWindowedZoomAlreadyCropped = true
                    }
                    if applyColorGrading {
                        self.hasAppliedColorGrade = true
                    }
                    if motionPlan != nil {
                        self.hasExportedCurrentMotionTrack = true
                    }
                    self.processedVideoURL = finalURL
                    self.hasSavedToPhotos = false

                    var notes: [String] = []
                    if let plan = motionPlan { notes.append("Theo dõi \(plan.aspectLabel)") }
                    else if applyWindowCrop { notes.append("Windowed \(windowAspect.rawValue)") }
                    if applyColorGrading && viewModel.selectedFilmPreset != .standard { notes.append(viewModel.selectedFilmPreset.displayName) }
                    if frameStyle != .off { notes.append(frameStyle.rawValue) }
                    notes.append("Chất lượng gốc")
                    self.statusBannerText = "Đã sẵn sàng: " + notes.joined(separator: " · ")

                    self.inspectVideoAsset(at: finalURL, isOriginalAsset: false)
                    self.playback.load(url: finalURL, autoPlay: true)
                    if autoSave {
                        self.saveVideoToPhotos(url: finalURL)
                    } else if autoShare {
                        self.shareSheetURL = finalURL
                        self.isShowingShareSheet = true
                    }
                }
            } catch {
                await MainActor.run {
                    self.exportTask = nil
                    self.isProcessingVideo = false
                    self.exportProgress = 0
                    let isUserCancel: Bool = {
                        if error is CancellationError { return true }
                        if let exp = error as? HighFidelityVideoExporter.ExportError, case .cancelled = exp { return true }
                        if let mt = error as? MotionTrackError, case .cancelled = mt { return true }
                        return false
                    }()
                    if isUserCancel {
                        self.statusBannerText = "Đã hủy xuất video"
                    } else {
                        CameraLogger.error("HighFidelityVideoExporter thất bại: \(error.localizedDescription)", category: .photoKit)
                        self.exportErrorMessage = "Xuất video thất bại: \(error.localizedDescription)"
                    }
                    if let comp = self.activeMotionComposition, let tok = self.activeMotionCompositionToken, self.activeMotionTrackResult != nil {
                        self.playback.load(url: self.videoURL, videoComposition: comp, compositionToken: tok, autoPlay: true)
                    } else if self.playback.player == nil {
                        self.playback.load(url: sourceURL, autoPlay: true)
                    }
                }
            }
        }
    }

    private func saveVideoToPhotos(url: URL? = nil) {
        guard !isSavingToLibrary else { return }
        let targetURL = url ?? activeDisplayURL
        isSavingToLibrary = true
        exportErrorMessage = nil

        Task {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: targetURL)
                }
                await MainActor.run {
                    self.isSavingToLibrary = false
                    self.hasSavedToPhotos = true
                    self.statusBannerText = "Đã lưu video vào Apple Photos"
                    self.viewModel.haptics.triggerSuccess()
                }
            } catch {
                await MainActor.run {
                    self.isSavingToLibrary = false
                    self.exportErrorMessage = "Không thể lưu video: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Video Motion Tracking Studio Actions (Stage 1)

    private func openMotionTrackingWorkspace() {
        viewModel.haptics.triggerSelectionChange()
        exportErrorMessage = nil
        statusBannerText = nil

        if let existing = activeMotionTrackResult, cachedTrackGraph != nil {
            motionMode = .previewing
            Task { @MainActor in
                await applyLiveTrackedPreview(result: existing, seekTo: playback.currentTime, autoPlay: true)
            }
            return
        }

        // Check if compact sidecar cache already exists for this video (instant resume!)
        let cacheKey = MotionTrackSidecarStore.makeCacheKey(for: videoURL)
        if cachedTrackGraph == nil, let sidecar = MotionTrackSidecarStore.load(forKey: cacheKey) {
            cachedTrackGraph = sidecar.graph
        }

        enterSubjectSelectionMode(resetSelection: true)
    }

    private func enterSubjectSelectionMode(resetSelection: Bool) {
        motionScanTask?.cancel()
        motionRecomputeTask?.cancel()
        isComparingOriginalMotion = false
        exportErrorMessage = nil
        let targetTime = max(0, playback.currentTime)
        playback.load(url: videoURL, videoComposition: nil, compositionToken: nil, seekTo: targetTime, autoPlay: false)
        if resetSelection {
            selectedSubjectForTracking = nil
        }
        selectedSubjectTimestamp = targetTime
        motionMode = .selectingSubject
        ensureMotionThumbnailsLoaded()
        scheduleSubjectScan(at: targetTime, preferCachedGraph: true)
    }

    private func enterCorrectionAnchorMode() {
        guard cachedTrackGraph != nil else { return }
        viewModel.haptics.triggerSelectionChange()
        motionScanTask?.cancel()
        motionRecomputeTask?.cancel()
        isComparingOriginalMotion = false
        exportErrorMessage = nil

        let targetTime = max(0, playback.currentTime)
        playback.load(url: videoURL, videoComposition: nil, compositionToken: nil, seekTo: targetTime, autoPlay: false)
        selectedSubjectForTracking = nil
        selectedSubjectTimestamp = targetTime
        motionMode = .correctingAnchor
        ensureMotionThumbnailsLoaded()
        scheduleSubjectScan(at: targetTime, preferCachedGraph: true)
    }

    private func ensureMotionThumbnailsLoaded() {
        guard motionThumbnails.isEmpty else { return }
        motionThumbnailsTask?.cancel()
        let url = videoURL
        motionThumbnailsTask = Task {
            let cgThumbs = await VideoMotionTrackingEngine.shared.generateTimelineThumbnails(
                for: url,
                count: 10,
                maxSide: 144
            )
            guard !Task.isCancelled else { return }
            let uiThumbs = cgThumbs.map { UIImage(cgImage: $0) }
            await MainActor.run {
                self.motionThumbnails = uiThumbs
            }
        }
    }

    private func scheduleSubjectScan(at timestamp: Double, preferCachedGraph: Bool) {
        motionScanTask?.cancel()
        let clampedTime = max(0.0, timestamp)
        selectedSubjectTimestamp = clampedTime

        // Fast-path: use cached frame detections instantaneously when available and non-empty
        if preferCachedGraph, let graph = cachedTrackGraph {
            let fIdx = graph.nearestFrameIndex(to: clampedTime)
            let cached = graph.detectionsAtFrame(fIdx)
            if !cached.isEmpty {
                isScanningSubjects = false
                detectedSubjects = cached
                return
            }
        }

        isScanningSubjects = true
        let url = videoURL
        motionScanTask = Task {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            do {
                let scanOut = try await VideoMotionTrackingEngine.shared.detectSubjects(in: url, at: clampedTime)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.isScanningSubjects = false
                    self.detectedSubjects = scanOut.subjects
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.isScanningSubjects = false
                    self.detectedSubjects = []
                    if !(error is CancellationError) {
                        self.exportErrorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func startMotionTrackingAnalysis() {
        guard let chosen = selectedSubjectForTracking else { return }
        viewModel.haptics.triggerSelectionChange()
        motionScanTask?.cancel()
        motionAnalyzeTask?.cancel()
        exportErrorMessage = nil
        statusBannerText = nil
        motionAnalyzeProgress = 0.02
        motionMode = .analyzing

        let url = videoURL
        let chosenTime = selectedSubjectTimestamp
        let currentConfig = motionConfig
        let existingGraph = cachedTrackGraph

        motionAnalyzeTask = Task {
            do {
                let output = try await VideoMotionTrackingEngine.shared.analyzeAndTrack(
                    videoURL: url,
                    anchorTimestamp: chosenTime,
                    selectedSubject: chosen,
                    existingGraph: existingGraph,
                    config: currentConfig
                ) { progress, _ in
                    Task { @MainActor in
                        self.motionAnalyzeProgress = progress
                    }
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.motionAnalyzeTask = nil
                    self.cachedTrackGraph = output.graph
                    self.activeMotionTrackResult = output.result
                    self.motionTrackAnchors = output.result.anchors
                    self.hasExportedCurrentMotionTrack = false
                    self.hasSavedToPhotos = false
                    self.processedVideoURL = nil
                    self.motionMode = .previewing
                    self.viewModel.haptics.triggerSuccess()
                }
                await applyLiveTrackedPreview(result: output.result, seekTo: 0, autoPlay: true)
            } catch {
                await MainActor.run {
                    self.motionAnalyzeTask = nil
                    self.motionAnalyzeProgress = 0
                    self.motionMode = .selectingSubject
                    if error is CancellationError { return }
                    if let mt = error as? MotionTrackError, case .cancelled = mt { return }
                    self.exportErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func cancelMotionAnalysis() {
        motionAnalyzeTask?.cancel()
        motionAnalyzeTask = nil
        motionAnalyzeProgress = 0
        motionMode = .selectingSubject
    }

    private func applyCorrectionAnchorSelection() {
        guard let graph = cachedTrackGraph, let chosen = selectedSubjectForTracking else { return }
        viewModel.haptics.triggerSelectionChange()
        motionRecomputeTask?.cancel()

        let anchorTime = selectedSubjectTimestamp
        let currentAnchors = motionTrackAnchors
        let currentConfig = motionConfig

        motionRecomputeTask = Task {
            let newAnchor = VideoMotionTrackingEngine.shared.makeCorrectionAnchor(
                in: graph,
                at: anchorTime,
                chosenSubject: chosen
            )
            guard !Task.isCancelled else { return }

            // Replace any prior anchor within 0.15s or append cleanly
            var updatedAnchors = currentAnchors.filter { abs($0.timestamp - newAnchor.timestamp) > 0.15 }
            updatedAnchors.append(newAnchor)
            updatedAnchors.sort { $0.timestamp < $1.timestamp }

            if let recomputed = VideoMotionTrackingEngine.shared.recomputeInMemory(
                graph: graph,
                anchors: updatedAnchors,
                config: currentConfig
            ) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.motionTrackAnchors = updatedAnchors
                    self.activeMotionTrackResult = recomputed
                    self.hasExportedCurrentMotionTrack = false
                    self.hasSavedToPhotos = false
                    self.processedVideoURL = nil
                    self.motionMode = .previewing
                    self.viewModel.haptics.triggerSuccess()
                }
                await applyLiveTrackedPreview(result: recomputed, seekTo: anchorTime, autoPlay: true)
            } else {
                await MainActor.run {
                    self.motionMode = .previewing
                    self.exportErrorMessage = "Không cập nhật được mốc theo dõi"
                }
            }
        }
    }

    private func scheduleInMemoryMotionRecompute(config newConfig: MotionTrackConfig) {
        guard let graph = cachedTrackGraph, !motionTrackAnchors.isEmpty else { return }
        motionRecomputeTask?.cancel()
        let anchors = motionTrackAnchors
        let resumeTime = playback.currentTime
        let wasPlaying = playback.isPlaying

        motionRecomputeTask = Task {
            try? await Task.sleep(nanoseconds: 55_000_000)
            guard !Task.isCancelled else { return }
            guard let recomputed = VideoMotionTrackingEngine.shared.recomputeInMemory(
                graph: graph,
                anchors: anchors,
                config: newConfig
            ) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.activeMotionTrackResult = recomputed
                self.hasExportedCurrentMotionTrack = false
                self.hasSavedToPhotos = false
                self.processedVideoURL = nil
            }
            await applyLiveTrackedPreview(result: recomputed, seekTo: resumeTime, autoPlay: wasPlaying)
        }
    }

    @MainActor
    private func applyLiveTrackedPreview(
        result: VideoMotionTrackResult,
        seekTo: Double?,
        autoPlay: Bool
    ) async {
        do {
            let composition = try await VideoMotionTrackingEngine.shared.makeLivePreviewComposition(
                for: videoURL,
                plan: result.exportPlan
            )
            let token = UUID()
            self.activeMotionComposition = composition
            self.activeMotionCompositionToken = token
            self.activeMetadata = VideoPreviewMetadata(
                displaySize: result.outputSize,
                durationSeconds: max(originalVideoMetadata.durationSeconds, activeMetadata.durationSeconds),
                nominalFPS: max(originalVideoMetadata.nominalFPS, activeMetadata.nominalFPS),
                codecLabel: originalVideoMetadata.codecLabel,
                fileSizeBytes: originalVideoMetadata.fileSizeBytes
            )
            self.playback.load(
                url: videoURL,
                videoComposition: composition,
                compositionToken: token,
                seekTo: seekTo,
                autoPlay: autoPlay
            )
        } catch {
            self.exportErrorMessage = "Không tạo được xem trước trực tiếp: \(error.localizedDescription)"
        }
    }

    private func handleHoldToCompareOriginal(pressing: Bool) {
        compareHoldTask?.cancel()
        if pressing {
            compareHoldTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard !Task.isCancelled else { return }
                self.isComparingOriginalMotion = true
                self.playback.setTemporaryVideoComposition(nil)
            }
        } else if isComparingOriginalMotion {
            isComparingOriginalMotion = false
            playback.setTemporaryVideoComposition(activeMotionComposition)
        }
    }

    private func cancelSelectionOrCorrection() {
        motionScanTask?.cancel()
        if motionMode == .correctingAnchor, let existing = activeMotionTrackResult {
            motionMode = .previewing
            Task { @MainActor in
                await applyLiveTrackedPreview(result: existing, seekTo: playback.currentTime, autoPlay: true)
            }
            return
        }

        motionMode = .idle
        if let existing = activeMotionTrackResult {
            if hasExportedCurrentMotionTrack, let baked = processedVideoURL {
                playback.load(url: baked, autoPlay: true)
            } else {
                Task { @MainActor in
                    await applyLiveTrackedPreview(result: existing, seekTo: playback.currentTime, autoPlay: true)
                }
            }
        } else {
            activeMetadata = originalVideoMetadata
            playback.load(url: activeDisplayURL, autoPlay: true)
        }
    }

    private func finishMotionPreviewToIdle() {
        viewModel.haptics.triggerSelectionChange()
        isComparingOriginalMotion = false
        playback.setTemporaryVideoComposition(activeMotionComposition)
        motionMode = .idle
        if let res = activeMotionTrackResult {
            statusBannerText = "Đã áp theo dõi (\(res.config.aspectRatio.rawValue)) · Bấm Lưu video để xuất gốc"
        }
    }

    private func clearMotionTrackingAndRestoreOriginal() {
        viewModel.haptics.triggerSelectionChange()
        motionRecomputeTask?.cancel()
        compareHoldTask?.cancel()
        isComparingOriginalMotion = false
        activeMotionTrackResult = nil
        activeMotionComposition = nil
        activeMotionCompositionToken = nil
        motionTrackAnchors = []
        hasExportedCurrentMotionTrack = false
        processedVideoURL = nil
        hasSavedToPhotos = isAlreadySavedInPhotos
        activeMetadata = originalVideoMetadata
        motionMode = .idle
        statusBannerText = "Đã tắt theo dõi chủ thể"
        playback.load(url: videoURL, videoComposition: nil, compositionToken: nil, autoPlay: true)
    }

    private func handleMotionTopLeftClose() {
        switch motionMode {
        case .selectingSubject, .correctingAnchor:
            cancelSelectionOrCorrection()
        case .previewing:
            finishMotionPreviewToIdle()
        case .analyzing:
            cancelMotionAnalysis()
        case .idle:
            break
        }
    }
}
