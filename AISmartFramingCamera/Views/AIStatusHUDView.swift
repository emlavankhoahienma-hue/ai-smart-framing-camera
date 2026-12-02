import SwiftUI

public struct AIStatusHUDView: View {
    @ObservedObject var viewModel: CameraViewModel

    public var body: some View {
        // Nguồn hiển thị trạng thái AI DUY NHẤT (không bao giờ hiện trùng 2 panel trên/dưới)
        let isVisible = viewModel.aiSessionState != .idle || viewModel.isGeminiAnalyzing
        let showSpinner = (viewModel.aiSessionState == .analyzing && viewModel.localSuggestionRects.isEmpty)
            || (viewModel.aiSessionState == .idle && viewModel.isGeminiAnalyzing)

        if isVisible {
            HStack(spacing: 6) {
                if showSpinner {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.62)
                        .frame(width: 12, height: 12)
                }

                Text(statusText)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.96))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule(style: .continuous).fill(Color.black.opacity(0.38)))
            )
            .shadow(color: Color.black.opacity(0.22), radius: 6, x: 0, y: 1.5)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            .animation(.easeOut(duration: 0.18), value: statusText)
        }
    }

    private var statusText: String {
        if viewModel.isRevealingZoomTarget && viewModel.zoomRevealTargetZoom > 0.5 {
            return String(format: "Thu phóng lên %.1fx", Double(viewModel.zoomRevealTargetZoom))
        }
        switch viewModel.aiSessionState {
        case .idle:
            return viewModel.isGeminiAnalyzing ? "Đang phân tích" : ""
        case .analyzing:
            if !viewModel.localSuggestionRects.isEmpty {
                return viewModel.localSelectionMessage ?? "Chạm vào chủ thể muốn chụp"
            }
            return "Đang phân tích"
        case .targetPlaced:
            if viewModel.trackingQuality == .reacquiring || viewModel.trackingQuality == .lost {
                return "Đang tìm lại chủ thể"
            }
            return "Căn chấm vào vòng tròn"
        case .alignmentPerfect:
            if viewModel.hasExecutedAutoZoomForSession && !viewModel.isAutoCaptureOnAlignEnabled {
                return "Đã căn bố cục · Chạm chụp"
            }
            return "Đã khóa bố cục"
        case .capturing:
            return "Đang chụp…"
        case .done:
            return "Đã lưu ảnh"
        }
    }
}

/// Optional on-device Zoom Debug Overlay (default OFF, toggled in Settings -> Bố cục).
/// Renders hero box, detected distractor ("rác") boxes, predicted post-zoom viewport frame,
/// and live decision telemetry (role, fill ratio, clutter score, zoom state & reasonCode).
public struct ZoomDebugOverlayView: View {
    @ObservedObject var viewModel: CameraViewModel

    public init(viewModel: CameraViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack(alignment: .topLeading) {
                if let snap = viewModel.zoomDebugSnapshot {
                    // 1. Predicted post-zoom crop frame (cyan/amber dashed)
                    if snap.predictedPostZoomFrame.width < 0.985 || snap.predictedPostZoomFrame.height < 0.985 {
                        let pf = snap.predictedPostZoomFrame
                        Rectangle()
                            .stroke(
                                Color.cyan.opacity(0.92),
                                style: StrokeStyle(lineWidth: 1.8, dash: [6, 4])
                            )
                            .frame(width: max(4, pf.width * w), height: max(4, pf.height * h))
                            .position(x: pf.midX * w, y: pf.midY * h)
                    }

                    // 2. Detected clutter / distractor boxes (magenta dashed)
                    ForEach(Array(snap.distractorBoxes.prefix(12).enumerated()), id: \.offset) { _, dBox in
                        Rectangle()
                            .stroke(
                                Color(red: 1.0, green: 0.25, blue: 0.65).opacity(0.88),
                                style: StrokeStyle(lineWidth: 1.4, dash: [4, 3])
                            )
                            .frame(width: max(4, dBox.width * w), height: max(4, dBox.height * h))
                            .position(x: dBox.midX * w, y: dBox.midY * h)
                    }

                    // 3. Primary hero bounding box (emerald green)
                    let hb = snap.heroBounds
                    Rectangle()
                        .stroke(Color.green.opacity(0.95), lineWidth: 2.0)
                        .frame(width: max(6, hb.width * w), height: max(6, hb.height * h))
                        .position(x: hb.midX * w, y: hb.midY * h)

                    // 4. Compact telemetry card (top-left)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(stateBadgeColor(snap.zoomState))
                                .frame(width: 7, height: 7)
                            Text("ZOOM DEBUG · \(snap.zoomState)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        Text("Hero: \(snap.heroLabel) [\(snap.role)]")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.green)
                        Text(String(
                            format: "Fill: %.0f%%→%.0f%% (ideal %.0f%%) · Gain %+.2f",
                            snap.subjectFill * 100, snap.projectedFill * 100, snap.idealFill * 100, snap.scoreGain
                        ))
                            .font(.system(size: 9.0, weight: .regular, design: .monospaced))
                            .foregroundColor(.white.opacity(0.92))
                        Text(String(
                            format: "Clutter: %.0f%%→%.0f%% · Rác: %d · Cuts: %d→%d",
                            snap.clutterBefore * 100, snap.clutterAfter * 100,
                            snap.distractorBoxes.count, snap.partialEdgeCutsBefore, snap.partialEdgeCutsAfter
                        ))
                            .font(.system(size: 9.0, weight: .regular, design: .monospaced))
                            .foregroundColor(Color(red: 1.0, green: 0.65, blue: 0.85))
                        Text(String(
                            format: "Zoom: %.1fx → imm %.1fx / pan %.1fx",
                            Double(snap.currentZoom), Double(snap.immediateZoom), Double(snap.postPanZoom)
                        ))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.cyan)
                        Text("Reason: \(snap.reasonCode)")
                            .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioAccent)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.72))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                            )
                    )
                    .padding(.top, 52)
                    .padding(.leading, 8)
                } else {
                    Text("ZOOM DEBUG ON · Bấm AI để phân tích")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.68)))
                        .padding(.top, 52)
                        .padding(.leading, 8)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func stateBadgeColor(_ state: String) -> Color {
        switch state {
        case "ZOOM_IN", "GROUP_ZOOM": return AlignTheme.studioAccent
        case "PAN_BEFORE_ZOOM": return AlignTheme.studioWarmNotice
        case "ZOOM_OUT": return AlignTheme.studioInkPrimary
        case "NO_SUBJECT": return .gray
        default: return AlignTheme.studioPositive
        }
    }
}

/// Optional on-device Tracking Performance Debug HUD (default OFF in Settings -> Bố cục).
/// Observes ONLY `TrackingPerfHUDState` at 4Hz so it never invalidates `CameraMainView`.
public struct TrackingPerfDebugHUDView: View {
    @ObservedObject var perfState: TrackingPerfHUDState

    public init(perfState: TrackingPerfHUDState) {
        self.perfState = perfState
    }

    public var body: some View {
        let s = perfState.snapshot
        VStack(alignment: .trailing, spacing: 2.5) {
            HStack(spacing: 4) {
                Circle()
                    .fill(thermalColor(s.thermalState))
                    .frame(width: 6, height: 6)
                Text("PERF DEBUG")
                    .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
            }
            Text(String(format: "FPS cam %.0f · UI %.0f · drop %llu", s.cameraFPS, s.overlayFPS, s.droppedFrames))
                .font(.system(size: 8.8, weight: .medium, design: .monospaced))
                .foregroundColor(.green)
            Text(String(format: "F→V p50 %.1f / p95 %.1fms", s.frameToVisionP50Ms, s.frameToVisionP95Ms))
                .font(.system(size: 8.6, weight: .regular, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
            Text(String(format: "Trk p50 %.1f / p95 %.1fms", s.visionTrackP50Ms, s.visionTrackP95Ms))
                .font(.system(size: 8.6, weight: .regular, design: .monospaced))
                .foregroundColor(.cyan)
            Text(String(format: "UI  p50 %.1f / p95 %.1fms · blk %.0fms", s.trackToUIP50Ms, s.trackToUIP95Ms, s.mainThreadMaxBlockMs))
                .font(.system(size: 8.6, weight: .regular, design: .monospaced))
                .foregroundColor(.white.opacity(0.88))
            Text(String(format: "RAM %.0fMB (av %dMB) · %@ · %.2fx", s.memoryPhysMB, s.memoryAvailMB, s.thermalState, s.displayZoom))
                .font(.system(size: 8.6, weight: .semibold, design: .monospaced))
                .foregroundColor(AlignTheme.studioInkPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.74))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 52)
        .padding(.trailing, 8)
        .allowsHitTesting(false)
    }

    private func thermalColor(_ thermal: String) -> Color {
        switch thermal {
        case "nom": return AlignTheme.studioPositive
        case "fair": return AlignTheme.studioWarmNotice
        case "SERIOUS": return AlignTheme.studioWarmNotice
        default: return AlignTheme.studioRecordRed
        }
    }
}
