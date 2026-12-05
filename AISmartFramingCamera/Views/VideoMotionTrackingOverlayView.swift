import SwiftUI
import UIKit

// MARK: - 1. Clean Monochrome Video Scrubber (Replaces Blue System Slider)

public struct VideoMonochromeScrubber: View {
    public let currentTime: Double
    public let duration: Double
    public let isPlaying: Bool
    public let isMuted: Bool
    public let isDisabled: Bool
    public let onTogglePlayPause: () -> Void
    public let onToggleMute: () -> Void
    public let onScrubChanged: (Double) -> Void
    public let onScrubEnded: (Double) -> Void

    @State private var isDragging: Bool = false

    public init(
        currentTime: Double,
        duration: Double,
        isPlaying: Bool,
        isMuted: Bool,
        isDisabled: Bool = false,
        onTogglePlayPause: @escaping () -> Void,
        onToggleMute: @escaping () -> Void,
        onScrubChanged: @escaping (Double) -> Void,
        onScrubEnded: @escaping (Double) -> Void
    ) {
        self.currentTime = currentTime
        self.duration = duration
        self.isPlaying = isPlaying
        self.isMuted = isMuted
        self.isDisabled = isDisabled
        self.onTogglePlayPause = onTogglePlayPause
        self.onToggleMute = onToggleMute
        self.onScrubChanged = onScrubChanged
        self.onScrubEnded = onScrubEnded
    }

    public var body: some View {
        let safeDuration = duration.isFinite ? max(duration, 0.1) : 0.1
        let safeCurrent = currentTime.isFinite ? currentTime : 0.0
        let clamped = min(max(safeCurrent, 0.0), safeDuration)
        let fraction = min(max(clamped / safeDuration, 0.0), 1.0)

        HStack(spacing: 12) {
            Button(action: onTogglePlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)

            Text(VideoPreviewMetadata.formatDuration(clamped))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.72))
                .frame(minWidth: 34, alignment: .leading)

            GeometryReader { geo in
                let w = max(1.0, geo.size.width)
                let h = geo.size.height
                let fillW = CGFloat(fraction) * w
                let trackH: CGFloat = isDragging ? 4.5 : 3.0
                let thumbD: CGFloat = isDragging ? 14.0 : 10.5

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .frame(width: w, height: trackH)

                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(trackH, fillW), height: trackH)

                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbD, height: thumbD)
                        .position(x: min(max(fillW, thumbD * 0.5), w - thumbD * 0.5), y: h * 0.5)
                        .animation(.easeOut(duration: 0.10), value: isDragging)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            guard !isDisabled else { return }
                            isDragging = true
                            let norm = min(max(Double(val.location.x / w), 0.0), 1.0)
                            onScrubChanged(norm * safeDuration)
                        }
                        .onEnded { val in
                            guard !isDisabled else { return }
                            isDragging = false
                            let norm = min(max(Double(val.location.x / w), 0.0), 1.0)
                            onScrubEnded(norm * safeDuration)
                        }
                )
            }
            .frame(height: 30)

            Text(VideoPreviewMetadata.formatDuration(safeDuration))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.42))
                .frame(minWidth: 34, alignment: .trailing)

            Button(action: onToggleMute) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(isMuted ? .white.opacity(0.45) : .white.opacity(0.88))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 2. Samsung-Style Subject Selection Overlay (Auto Boxes + Tap/Drag Any Custom Object)

public struct VideoMotionBoxOverlayLayer: View {
    public let subjects: [MotionDetectedSubject]
    public let selectedSubject: MotionDetectedSubject?
    public let selectedAspect: MotionTrackAspectRatio
    public let isScanning: Bool
    public let isCorrectionMode: Bool
    public let onSelectSubject: (MotionDetectedSubject) -> Void
    public let onClearSelection: () -> Void
    public let onCustomBoxPicked: (CGRect) -> Void

    @State private var dragStartNorm: CGPoint? = nil
    @State private var dragCurrentNorm: CGPoint? = nil

    public init(
        subjects: [MotionDetectedSubject],
        selectedSubject: MotionDetectedSubject?,
        selectedAspect: MotionTrackAspectRatio,
        isScanning: Bool,
        isCorrectionMode: Bool,
        onSelectSubject: @escaping (MotionDetectedSubject) -> Void,
        onClearSelection: @escaping () -> Void,
        onCustomBoxPicked: @escaping (CGRect) -> Void
    ) {
        self.subjects = subjects
        self.selectedSubject = selectedSubject
        self.selectedAspect = selectedAspect
        self.isScanning = isScanning
        self.isCorrectionMode = isCorrectionMode
        self.onSelectSubject = onSelectSubject
        self.onClearSelection = onClearSelection
        self.onCustomBoxPicked = onCustomBoxPicked
    }

    public var body: some View {
        GeometryReader { geo in
            let stageSize = geo.size
            let liveDragRect = currentDragRect(in: stageSize)

            ZStack(alignment: .top) {
                // Full-stage tap / drag surface so user can tap OR drag around ANY object (even non-COCO objects!)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard !isScanning else { return }
                                let p0 = CGPoint(
                                    x: min(max(value.startLocation.x / max(1, stageSize.width), 0), 1),
                                    y: min(max(value.startLocation.y / max(1, stageSize.height), 0), 1)
                                )
                                let p1 = CGPoint(
                                    x: min(max(value.location.x / max(1, stageSize.width), 0), 1),
                                    y: min(max(value.location.y / max(1, stageSize.height), 0), 1)
                                )
                                if hypot(value.translation.width, value.translation.height) >= 14 {
                                    dragStartNorm = p0
                                    dragCurrentNorm = p1
                                }
                            }
                            .onEnded { value in
                                guard !isScanning else {
                                    dragStartNorm = nil
                                    dragCurrentNorm = nil
                                    return
                                }
                                let dist = hypot(value.translation.width, value.translation.height)
                                if dist >= 16, let start = dragStartNorm, let end = dragCurrentNorm {
                                    let minX = min(start.x, end.x)
                                    let maxX = max(start.x, end.x)
                                    let minY = min(start.y, end.y)
                                    let maxY = max(start.y, end.y)
                                    let w = min(1.0, max(0.08, maxX - minX))
                                    let h = min(1.0, max(0.08, maxY - minY))
                                    let clampedX = max(0.0, min(1.0 - w, minX))
                                    let clampedY = max(0.0, min(1.0 - h, minY))
                                    let box = CGRect(x: clampedX, y: clampedY, width: w, height: h)
                                    dragStartNorm = nil
                                    dragCurrentNorm = nil
                                    onCustomBoxPicked(box)
                                } else {
                                    dragStartNorm = nil
                                    dragCurrentNorm = nil
                                    handleTap(at: value.location, in: stageSize)
                                }
                            }
                    )

                // Subtle dimmed scrim outside the selected subject framing preview (Samsung f_05 aesthetic)
                if let sel = selectedSubject, liveDragRect == nil {
                    let previewRect = framingPreviewRect(for: sel.boundingBox, in: stageSize)
                    SubjectCutoutScrim(cutoutRect: previewRect, cornerRadius: 8)
                        .fill(Color.black.opacity(0.36), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.16), value: sel.id)

                    SelectedSubjectFramingBox(size: previewRect.size)
                        .position(x: previewRect.midX, y: previewRect.midY)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.16), value: previewRect)
                }

                // Live custom drag rectangle preview
                if let dragRect = liveDragRect {
                    SelectedSubjectFramingBox(size: dragRect.size)
                        .position(x: dragRect.midX, y: dragRect.midY)
                        .allowsHitTesting(false)
                }

                // Clean thin white boxes on unselected auto-detected subjects (hidden once one is selected, like Samsung f_05!)
                if selectedSubject == nil && liveDragRect == nil && !isScanning {
                    ForEach(subjects) { subject in
                        let rect = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(
                            subject.boundingBox,
                            in: stageSize
                        )
                        UnselectedSubjectBox(size: rect.size)
                            .position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                    }
                }

                // Samsung-style borderless detecting overlay (f_02: soft dark veil + clean floating white text, ZERO modal card!)
                if isScanning {
                    ZStack {
                        Color.black.opacity(0.38)
                        VStack(spacing: 8) {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 20, weight: .light))
                                .foregroundColor(.white.opacity(0.90))
                            Text("Đang nhận diện chủ thể...")
                                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                .foregroundColor(.white)
                                .shadow(color: .black.opacity(0.55), radius: 6, y: 1)
                        }
                    }
                    .allowsHitTesting(false)
                } else if selectedSubject != nil {
                    // Samsung f_05 clean round Undo / Reset button at top of frame
                    Button(action: onClearSelection) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.black)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.88)))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)
                    .accessibilityLabel("Chọn lại chủ thể khác")
                } else {
                    // Quiet top guidance pill (Samsung f_03)
                    Text(isCorrectionMode ? "Chạm đúng chủ thể để sửa mốc" : "Chạm hoặc kéo chọn chủ thể")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6.5)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(.top, 12)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: stageSize.width, height: stageSize.height)
        }
    }

    private func handleTap(at location: CGPoint, in stageSize: CGSize) {
        // 1. Check if tap landed inside (or within 44pt padded hit area of) an auto-detected subject
        var bestSubject: MotionDetectedSubject? = nil
        var bestDist = CGFloat.greatestFiniteMagnitude
        for subject in subjects {
            let rect = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(
                subject.boundingBox,
                in: stageSize
            )
            let hitRect = rect.insetBy(
                dx: -max(0, (44 - rect.width) * 0.5),
                dy: -max(0, (44 - rect.height) * 0.5)
            )
            if hitRect.contains(location) {
                let d = hypot(location.x - rect.midX, location.y - rect.midY)
                if d < bestDist {
                    bestDist = d
                    bestSubject = subject
                }
            }
        }
        if let hit = bestSubject {
            onSelectSubject(hit)
            return
        }

        // 2. Otherwise create a clean custom tracking box right around the tapped point!
        let nx = min(max(location.x / max(1, stageSize.width), 0.06), 0.94)
        let ny = min(max(location.y / max(1, stageSize.height), 0.06), 0.94)
        let defaultW: CGFloat = 0.24
        let defaultH: CGFloat = 0.20
        let customRect = CGRect(
            x: max(0.0, min(1.0 - defaultW, nx - defaultW * 0.5)),
            y: max(0.0, min(1.0 - defaultH, ny - defaultH * 0.5)),
            width: defaultW,
            height: defaultH
        )
        onCustomBoxPicked(customRect)
    }

    private func currentDragRect(in stageSize: CGSize) -> CGRect? {
        guard let a = dragStartNorm, let b = dragCurrentNorm else { return nil }
        let minX = min(a.x, b.x) * stageSize.width
        let minY = min(a.y, b.y) * stageSize.height
        let w = abs(b.x - a.x) * stageSize.width
        let h = abs(b.y - a.y) * stageSize.height
        guard w >= 12, h >= 12 else { return nil }
        return CGRect(x: minX, y: minY, width: w, height: h)
    }

    /// Previews the selected framing box cleanly respecting the chosen aspect ratio around the subject.
    private func framingPreviewRect(for box: CGRect, in stageSize: CGSize) -> CGRect {
        let base = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(box, in: stageSize)
        guard let ratio = selectedAspect.numericAspect else {
            return base
        }
        let targetH = max(base.height * 1.45, min(stageSize.height * 0.58, base.height * 1.85))
        var h = min(stageSize.height * 0.92, max(64, targetH))
        var w = h * ratio
        if w > stageSize.width * 0.92 {
            w = stageSize.width * 0.92
            h = w / max(0.1, ratio)
        }
        let cx = min(max(base.midX, w * 0.5), stageSize.width - w * 0.5)
        let cy = min(max(base.midY, h * 0.5), stageSize.height - h * 0.5)
        return CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
    }
}

private struct UnselectedSubjectBox: View {
    let size: CGSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.84), lineWidth: 1.15)
                .frame(width: max(24, size.width), height: max(24, size.height))

            if min(size.width, size.height) >= 32 {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.42))
                        .frame(width: 22, height: 22)
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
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
            .stroke(Color.white.opacity(0.35), lineWidth: 0.55)
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white, lineWidth: 1.45)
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
        guard cutoutRect.width > 0, cutoutRect.height > 0,
              cutoutRect.minX.isFinite, cutoutRect.minY.isFinite,
              cutoutRect.width.isFinite, cutoutRect.height.isFinite else {
            return path
        }
        let safeRadius = max(0, min(cornerRadius, cutoutRect.width * 0.5, cutoutRect.height * 0.5))
        path.addRoundedRect(
            in: cutoutRect,
            cornerSize: CGSize(width: safeRadius, height: safeRadius)
        )
        return path
    }
}

// MARK: - 3. Compact Filmstrip Timeline Scrubber (Samsung f_03)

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
        let safeDuration = duration.isFinite ? max(duration, 0.1) : 0.1
        let safeCurrent = currentTime.isFinite ? min(max(currentTime, 0.0), safeDuration) : 0.0
        let fraction = min(max(safeCurrent / safeDuration, 0.0), 1.0)

        VStack(spacing: 8) {
            // Compact floating timestamp pill matching Samsung f_03
            Text("\(VideoPreviewMetadata.formatDuration(safeCurrent)) / \(VideoPreviewMetadata.formatDuration(safeDuration))")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.86))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.10)))

            GeometryReader { geo in
                let width = max(1.0, geo.size.width)
                let height = geo.size.height
                let playheadX = CGFloat(fraction) * width

                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        if thumbnails.isEmpty {
                            Color(white: 0.10)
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

                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: isDragging ? 3.5 : 2.8, height: isDragging ? height + 10 : height + 6)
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

// MARK: - 4. Samsung-Style Selection Bottom Bar (f_03 Filmstrip -> f_05 Aspect + White "Theo dõi" Pill)

public struct VideoMotionSelectionBottomBar: View {
    public let thumbnails: [UIImage]
    public let currentTime: Double
    public let duration: Double
    public let hasSelectedSubject: Bool
    public let isCorrectionMode: Bool
    @Binding public var aspectRatio: MotionTrackAspectRatio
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
        aspectRatio: Binding<MotionTrackAspectRatio>,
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
        self._aspectRatio = aspectRatio
        self.onScrubChanged = onScrubChanged
        self.onScrubEnded = onScrubEnded
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    public var body: some View {
        VStack(spacing: 14) {
            if hasSelectedSubject {
                // Samsung f_05: Aspect strip right above clean white primary CTA
                if !isCorrectionMode {
                    MonochromeAspectRatioStrip(selected: $aspectRatio)
                }

                HStack(spacing: 12) {
                    Button(action: onCancel) {
                        Text("Hủy")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.86))
                            .frame(width: 92, height: 44)
                            .background(Capsule().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)

                    Button(action: onConfirm) {
                        Text(isCorrectionMode ? "Cập nhật mốc" : "Theo dõi")
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            } else {
                // Samsung f_03: Filmstrip scrubber to find a clear frame + quiet cancel
                VideoMotionFilmstripScrubber(
                    thumbnails: thumbnails,
                    currentTime: currentTime,
                    duration: duration,
                    onScrubChanged: onScrubChanged,
                    onScrubEnded: onScrubEnded
                )
                .padding(.horizontal, 18)

                Button(action: onCancel) {
                    Text("Hủy")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(height: 36)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 6)
            }
        }
        .padding(.top, 10)
        .background(Color.black)
    }
}

// MARK: - 5. Samsung-Style Borderless Progress Overlay (f_06: NO Modal Box, NO Yellow, Pure White Typography)

public struct VideoMotionBorderlessProgressOverlay: View {
    public let progress: Double
    public let title: String
    public let footnote: String?
    public let onCancel: () -> Void

    public init(
        progress: Double,
        title: String,
        footnote: String? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.progress = progress
        self.title = title
        self.footnote = footnote
        self.onCancel = onCancel
    }

    public var body: some View {
        let safeProgress = progress.isFinite ? min(max(progress, 0.0), 1.0) : 0.0
        let pct = Int(round(safeProgress * 100.0))

        ZStack {
            Color.black.opacity(0.48)

            VStack(spacing: 6) {
                Text("\(pct)%")
                    .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 2)

                Text(title)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 1)
            }
            .padding(.horizontal, 24)

            VStack(spacing: 10) {
                Spacer()
                if let note = footnote {
                    Text(note)
                        .font(.system(size: 11.5, weight: .regular, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                Button(action: onCancel) {
                    Text("Hủy")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .frame(height: 38)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
    }
}

// MARK: - 6. Monochrome Aspect Ratio Strip (Shared by Selection & Preview)

public struct MonochromeAspectRatioStrip: View {
    @Binding public var selected: MotionTrackAspectRatio

    public init(selected: Binding<MotionTrackAspectRatio>) {
        self._selected = selected
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MotionTrackAspectRatio.allCases) { ratio in
                    let isSelected = (selected == ratio)
                    Button(action: {
                        selected = ratio
                    }) {
                        Text(ratio.rawValue)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular, design: .rounded))
                            .foregroundColor(isSelected ? .white : .white.opacity(0.48))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.white.opacity(0.15) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }
}

// MARK: - 7. Clean Monochrome Live Preview Bottom Bar (ZERO Yellow, Instant C++ Recompute)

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
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .foregroundColor(.white.opacity(0.48))
                    .lineLimit(1)
            }

            // Row 1: Monochrome Aspect Ratio Strip
            MonochromeAspectRatioStrip(selected: $config.aspectRatio)

            // Row 2: 3 Quiet Monochrome Controls (Framing · Smoothness · Multi-Anchor)
            HStack(spacing: 8) {
                inlineControlButton(
                    icon: "viewfinder",
                    label: "Cỡ: \(config.framingScale.rawValue)"
                ) {
                    config.framingScale = config.framingScale.next
                }

                inlineControlButton(
                    icon: "waveform.path",
                    label: config.smoothness.rawValue
                ) {
                    config.smoothness = config.smoothness.toggled
                }

                inlineControlButton(
                    icon: "scope",
                    label: anchorCount > 1 ? "Sửa mốc (\(anchorCount))" : "Sửa mốc"
                ) {
                    onAddCorrectionAnchor()
                }
            }
            .padding(.horizontal, 16)

            // Row 3: Monochrome Neutral "Chọn lại" + Snow White "Xong"
            HStack(spacing: 12) {
                Button(action: onReselectSubject) {
                    Text("Chọn lại")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.88))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(Color(white: 0.14)))
                }
                .buttonStyle(.plain)

                Button(action: onDone) {
                    Text("Xong")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .padding(.top, 6)
        .background(Color.black)
    }

    private func inlineControlButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.82))
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(white: 0.12))
            )
        }
        .buttonStyle(.plain)
    }
}
