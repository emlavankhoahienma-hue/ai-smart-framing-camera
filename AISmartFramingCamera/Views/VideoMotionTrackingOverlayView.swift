import SwiftUI
import UIKit

// MARK: - 1. Subject Detection & Selection Box Overlay (Rendered Inside Video Fitted Frame)

public struct VideoMotionBoxOverlayLayer: View {
    public let subjects: [MotionDetectedSubject]
    public let selectedSubjectID: String?
    public let isScanning: Bool
    public let isCorrectionMode: Bool
    public let onSelectSubject: (MotionDetectedSubject) -> Void

    public init(
        subjects: [MotionDetectedSubject],
        selectedSubjectID: String?,
        isScanning: Bool,
        isCorrectionMode: Bool,
        onSelectSubject: @escaping (MotionDetectedSubject) -> Void
    ) {
        self.subjects = subjects
        self.selectedSubjectID = selectedSubjectID
        self.isScanning = isScanning
        self.isCorrectionMode = isCorrectionMode
        self.onSelectSubject = onSelectSubject
    }

    public var body: some View {
        GeometryReader { geo in
            let stageSize = geo.size
            let selectedSubject = subjects.first(where: { $0.id == selectedSubjectID })

            ZStack(alignment: .top) {
                // Subtle dimmed scrim outside the selected subject box (clean cutout, zero colored border)
                if let sel = selectedSubject {
                    let selRect = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(
                        sel.boundingBox,
                        in: stageSize
                    )
                    SubjectCutoutScrim(cutoutRect: selRect, cornerRadius: 10)
                        .fill(Color.black.opacity(0.32), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.16), value: sel.id)
                }

                // Detected subject boxes (up to 12 clean thin white outlines)
                ForEach(subjects) { subject in
                    let rect = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(
                        subject.boundingBox,
                        in: stageSize
                    )
                    let isSelected = (subject.id == selectedSubjectID)
                    let hitWidth = max(44, rect.width)
                    let hitHeight = max(44, rect.height)

                    Button(action: {
                        onSelectSubject(subject)
                    }) {
                        ZStack {
                            if isSelected {
                                SelectedSubjectFramingBox(size: rect.size)
                            } else {
                                UnselectedSubjectBox(size: rect.size)
                            }
                        }
                        .frame(width: hitWidth, height: hitHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityLabel(isSelected ? "Đã chọn \(subject.label)" : "Chọn \(subject.label)")
                }

                // Single quiet top guidance pill (never stacked, zero colored stroke)
                guidancePill
                    .padding(.top, 10)
                    .allowsHitTesting(false)
            }
            .frame(width: stageSize.width, height: stageSize.height)
        }
    }

    @ViewBuilder
    private var guidancePill: some View {
        HStack(spacing: 6) {
            if isScanning {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .scaleEffect(0.72)
                Text("Đang nhận diện chủ thể...")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
            } else if isCorrectionMode {
                Text(selectedSubjectID == nil ? "Chạm đúng chủ thể để sửa mốc" : "Đã chọn mốc sửa")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
            } else if subjects.isEmpty {
                Text("Tua sang khung hình rõ chủ thể hơn")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.86))
            } else {
                Text(selectedSubjectID == nil ? "Chạm vào chủ thể để theo dõi" : "Đã chọn chủ thể")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.58))
        )
    }
}

private struct UnselectedSubjectBox: View {
    let size: CGSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.84), lineWidth: 1.2)
                .frame(width: max(22, size.width), height: max(22, size.height))

            if min(size.width, size.height) >= 28 {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 24, height: 24)
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
        }
    }
}

private struct SelectedSubjectFramingBox: View {
    let size: CGSize

    var body: some View {
        let w = max(24, size.width)
        let h = max(24, size.height)
        ZStack {
            // Subtle internal Rule-of-Thirds 3x3 guide lines
            Path { path in
                let x1 = w / 3.0
                let x2 = (2.0 * w) / 3.0
                let y1 = h / 3.0
                let y2 = (2.0 * h) / 3.0
                path.move(to: CGPoint(x: x1, y: 0))
                path.addLine(to: CGPoint(x: x1, y: h))
                path.move(to: CGPoint(x: x2, y: 0))
                path.addLine(to: CGPoint(x: x2, y: h))
                path.move(to: CGPoint(x: 0, y: y1))
                path.addLine(to: CGPoint(x: w, y: y1))
                path.move(to: CGPoint(x: 0, y: y2))
                path.addLine(to: CGPoint(x: w, y: y2))
            }
            .stroke(Color.white.opacity(0.32), lineWidth: 0.6)
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white, lineWidth: 1.6)
                .frame(width: w, height: h)
        }
    }
}

private struct SubjectCutoutScrim: Shape {
    let cutoutRect: CGRect
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRoundedRect(
            in: cutoutRect,
            cornerSize: CGSize(width: cornerRadius, height: cornerRadius)
        )
        return path
    }
}

// MARK: - 2. Compact Filmstrip Timeline Scrubber

public struct VideoMotionFilmstripScrubber: View {
    public let thumbnails: [UIImage]
    public let currentTime: Double
    public let duration: Double
    public let onScrubChanged: (Double) -> Void
    public let onScrubEnded: (Double) -> Void

    @State private var isDragging: Bool = false

    public init(
        thumbnails: [UIImage],
        currentTime: Double,
        duration: Double,
        onScrubChanged: @escaping (Double) -> Void,
        onScrubEnded: @escaping (Double) -> Void
    ) {
        self.thumbnails = thumbnails
        self.currentTime = currentTime
        self.duration = duration
        self.onScrubChanged = onScrubChanged
        self.onScrubEnded = onScrubEnded
    }

    public var body: some View {
        let safeDuration = max(duration, 0.1)
        let fraction = min(max(currentTime / safeDuration, 0.0), 1.0)

        VStack(spacing: 6) {
            HStack {
                Text(VideoPreviewMetadata.formatDuration(currentTime))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Spacer()
                Text(VideoPreviewMetadata.formatDuration(safeDuration))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkTertiary)
            }

            GeometryReader { geo in
                let width = max(1.0, geo.size.width)
                let height = geo.size.height
                let playheadX = CGFloat(fraction) * width

                ZStack(alignment: .leading) {
                    // Filmstrip thumbnails strip
                    HStack(spacing: 0) {
                        if thumbnails.isEmpty {
                            AlignTheme.studioSurface
                        } else {
                            ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, image in
                                Image(uiImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: width / CGFloat(max(1, thumbnails.count)), height: height)
                                    .clipped()
                            }
                        }
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                    )

                    // Crisp white vertical playhead indicator
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: isDragging ? 3.5 : 3.0, height: isDragging ? height + 10 : height + 6)
                        .shadow(color: Color.black.opacity(0.65), radius: 2, y: 1)
                        .position(x: min(max(playheadX, 2), width - 2), y: height * 0.5)
                        .animation(.easeOut(duration: 0.12), value: isDragging)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDragging = true
                            let norm = min(max(Double(value.location.x / width), 0.0), 1.0)
                            onScrubChanged(norm * safeDuration)
                        }
                        .onEnded { value in
                            isDragging = false
                            let norm = min(max(Double(value.location.x / width), 0.0), 1.0)
                            onScrubEnded(norm * safeDuration)
                        }
                )
            }
            .frame(height: 44)
        }
    }
}

// MARK: - 3. Minimalist Subject Selection Bottom Bar (Stage 1)

public struct VideoMotionSelectionBottomBar: View {
    public let thumbnails: [UIImage]
    public let currentTime: Double
    public let duration: Double
    public let hasSelectedSubject: Bool
    public let isCorrectionMode: Bool
    public let onScrubChanged: (Double) -> Void
    public let onScrubEnded: (Double) -> Void
    public let onCancel: () -> Void
    public let onConfirm: () -> Void

    public init(
        thumbnails: [UIImage],
        currentTime: Double,
        duration: Double,
        hasSelectedSubject: Bool,
        isCorrectionMode: Bool,
        onScrubChanged: @escaping (Double) -> Void,
        onScrubEnded: @escaping (Double) -> Void,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self.thumbnails = thumbnails
        self.currentTime = currentTime
        self.duration = duration
        self.hasSelectedSubject = hasSelectedSubject
        self.isCorrectionMode = isCorrectionMode
        self.onScrubChanged = onScrubChanged
        self.onScrubEnded = onScrubEnded
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    public var body: some View {
        VStack(spacing: 14) {
            VideoMotionFilmstripScrubber(
                thumbnails: thumbnails,
                currentTime: currentTime,
                duration: duration,
                onScrubChanged: onScrubChanged,
                onScrubEnded: onScrubEnded
            )
            .padding(.horizontal, 16)

            HStack(spacing: 12) {
                Button(action: onCancel) {
                    Text("Hủy")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            Capsule()
                                .fill(AlignTheme.studioElevated)
                        )
                }
                .buttonStyle(.plain)

                Button(action: onConfirm) {
                    Text(isCorrectionMode ? "Cập nhật mốc" : "Theo dõi")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(hasSelectedSubject ? .black : AlignTheme.studioInkTertiary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            Capsule()
                                .fill(
                                    hasSelectedSubject
                                        ? StudioPrecisionTickSlider.applePhotosGold
                                        : AlignTheme.studioSurface
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!hasSelectedSubject)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .padding(.top, 10)
        .background(AlignTheme.studioCanvas)
    }
}

// MARK: - 4. Single-Pass Analysis Progress Overlay (With Clean Cancel Button)

public struct VideoMotionAnalyzingOverlay: View {
    public let progress: Double
    public let onCancel: () -> Void

    public init(progress: Double, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.60)

            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: StudioPrecisionTickSlider.applePhotosGold))
                    .scaleEffect(1.0)

                Text("Đang phân tích chuyển động...")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)

                VStack(spacing: 6) {
                    ProgressView(value: min(max(progress, 0.02), 1.0))
                        .tint(StudioPrecisionTickSlider.applePhotosGold)
                        .frame(width: 176)

                    Text("\(Int(round(min(max(progress, 0.0), 1.0) * 100)))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }

                Button(action: onCancel) {
                    Text("Hủy")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .padding(.horizontal, 22)
                        .frame(height: 36)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AlignTheme.studioSurface.opacity(0.94))
            )
        }
    }
}

// MARK: - 5. Instant Live Preview Control Bar (Zero Re-Decode Controls + Multi-Anchor Correction)

public struct VideoMotionPreviewBottomBar: View {
    @Binding public var config: MotionTrackConfig
    public let anchorCount: Int
    public let hitZoomCap: Bool
    public let occludedFrames: Int
    public let isComparingOriginal: Bool
    public let onAddCorrectionAnchor: () -> Void
    public let onReselectSubject: () -> Void
    public let onDone: () -> Void

    public init(
        config: Binding<MotionTrackConfig>,
        anchorCount: Int,
        hitZoomCap: Bool,
        occludedFrames: Int,
        isComparingOriginal: Bool,
        onAddCorrectionAnchor: @escaping () -> Void,
        onReselectSubject: @escaping () -> Void,
        onDone: @escaping () -> Void
    ) {
        self._config = config
        self.anchorCount = anchorCount
        self.hitZoomCap = hitZoomCap
        self.occludedFrames = occludedFrames
        self.isComparingOriginal = isComparingOriginal
        self.onAddCorrectionAnchor = onAddCorrectionAnchor
        self.onReselectSubject = onReselectSubject
        self.onDone = onDone
    }

    private var quietCaption: String? {
        if isComparingOriginal {
            return "Đang xem bản gốc"
        }
        if hitZoomCap {
            return "Đã giới hạn độ phóng để giữ độ nét"
        }
        if occludedFrames > 0 {
            return "Đã nối mượt đoạn chủ thể bị che khuất"
        }
        return "Giữ vào video để so sánh bản gốc"
    }

    public var body: some View {
        VStack(spacing: 10) {
            if let caption = quietCaption {
                Text(caption)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)
                    .lineLimit(1)
            }

            // Row 1: Clean Text Aspect Ratio Strip (Single Focal Gold Underline on Active)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(MotionTrackAspectRatio.allCases) { ratio in
                        let isSelected = (config.aspectRatio == ratio)
                        Button(action: {
                            config.aspectRatio = ratio
                        }) {
                            VStack(spacing: 4) {
                                Text(ratio.rawValue)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium, design: .rounded))
                                    .foregroundColor(isSelected ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)

                                Capsule()
                                    .fill(isSelected ? StudioPrecisionTickSlider.applePhotosGold : Color.clear)
                                    .frame(width: 18, height: 2)
                            }
                            .frame(minWidth: 48, minHeight: 38)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // Row 2: 3 Monochrome Inline Controls (Framing · Smoothness · Multi-Anchor Correction)
            HStack(spacing: 8) {
                inlineControlButton(
                    icon: "viewfinder",
                    label: "Cỡ: \(config.framingScale.rawValue)"
                ) {
                    cycleFramingScale()
                }

                inlineControlButton(
                    icon: "waveform.path",
                    label: config.smoothness.rawValue
                ) {
                    config.smoothness = (config.smoothness == .cinematic) ? .responsive : .cinematic
                }

                inlineControlButton(
                    icon: "scope",
                    label: anchorCount > 1 ? "Sửa mốc (\(anchorCount))" : "Sửa mốc"
                ) {
                    onAddCorrectionAnchor()
                }
            }
            .padding(.horizontal, 16)

            // Row 3: Reselect & Primary Focal Done Action
            HStack(spacing: 12) {
                Button(action: onReselectSubject) {
                    Text("Chọn lại")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            Capsule()
                                .fill(AlignTheme.studioElevated)
                        )
                }
                .buttonStyle(.plain)

                Button(action: onDone) {
                    Text("Xong")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            Capsule()
                                .fill(StudioPrecisionTickSlider.applePhotosGold)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .padding(.top, 8)
        .background(AlignTheme.studioCanvas)
    }

    private func inlineControlButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(AlignTheme.studioInkPrimary.opacity(0.88))
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AlignTheme.studioSurface)
            )
        }
        .buttonStyle(.plain)
    }

    private func cycleFramingScale() {
        let all = MotionTrackFramingScale.allCases
        guard let idx = all.firstIndex(of: config.framingScale) else {
            config.framingScale = .medium
            return
        }
        config.framingScale = all[(idx + 1) % all.count]
    }
}
