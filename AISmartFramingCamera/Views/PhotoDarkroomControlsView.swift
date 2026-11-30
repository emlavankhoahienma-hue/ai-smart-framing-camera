import SwiftUI
import UIKit

// MARK: - Live Mini Luminance Histogram (Compact Indicator)
public struct PhotoDarkroomMiniHistogramView: View {
    public let histogram: PhotoDarkroomHistogram

    public init(histogram: PhotoDarkroomHistogram) {
        self.histogram = histogram
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let bins = histogram.lumaBins
            ZStack {
                Path { path in
                    guard bins.count >= 2 else { return }
                    let stepX = w / CGFloat(bins.count - 1)
                    path.move(to: CGPoint(x: 0, y: h))
                    for (idx, val) in bins.enumerated() {
                        let clamped = CGFloat(min(1.0, max(0.02, val)))
                        path.addLine(to: CGPoint(x: CGFloat(idx) * stepX, y: h * (1.0 - clamped)))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                }
                .fill(Color.white.opacity(0.28))

                Path { path in
                    guard bins.count >= 2 else { return }
                    let stepX = w / CGFloat(bins.count - 1)
                    for (idx, val) in bins.enumerated() {
                        let clamped = CGFloat(min(1.0, max(0.02, val)))
                        let pt = CGPoint(x: CGFloat(idx) * stepX, y: h * (1.0 - clamped))
                        if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(Color.white.opacity(0.84), lineWidth: 0.9)
            }
        }
        .frame(width: 52, height: 18)
    }
}

// MARK: - Floating Active Look Capsule Pill (Bottom-Left Over Photo)
public struct PhotoDarkroomLookBadgePill: View {
    public let title: String
    public let action: () -> Void

    public init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .opacity(0.72)
            }
            .foregroundColor(AlignTheme.studioInkPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(StudioGlassCapsule(tintOpacity: 0.64, borderOpacity: 0.14))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Apple-Photos-Grade Precision Scrolling Ruler Dial (Relative Scrub · Zero Jump · Tactile Haptics)
public struct StudioPrecisionTickSlider: View {
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    public let step: Double
    public let accentColor: Color
    public let onDragChanged: (Double) -> Void
    public let onDragEnded: () -> Void

    @State private var isDragging: Bool = false
    @State private var dragStartValue: Double? = nil
    @State private var lastCrossedDefault: Bool = false
    @State private var lastDetentIndex: Int = Int.min
    @State private var selectionHaptic = UISelectionFeedbackGenerator()
    @State private var snapHaptic = UIImpactFeedbackGenerator(style: .medium)

    public init(
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        defaultValue: Double = 0.0,
        step: Double = 0.01,
        accentColor: Color = AlignTheme.studioAccent,
        onDragChanged: @escaping (Double) -> Void,
        onDragEnded: @escaping () -> Void
    ) {
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.step = step
        self.accentColor = accentColor
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = geo.size.height
            let span = max(1e-6, range.upperBound - range.lowerBound)
            let norm = (value - range.lowerBound) / span
            let defNorm = (defaultValue - range.lowerBound) / span
            let rulerTravel = max(180.0, width * 0.92)
            let centerX = width * 0.5
            let tickCount = 61
            let tickSpacing = rulerTravel / CGFloat(tickCount - 1)
            let offsetX = CGFloat(0.5 - norm) * rulerTravel
            let defOffsetFromCenter = CGFloat(defNorm - norm) * rulerTravel

            ZStack {
                // Scrolling calibrated Apple Photos tick ruler drawn in single GPU Canvas (60-120fps smooth!)
                Canvas { ctx, size in
                    let midY = size.height * 0.56
                    let activeMinX = min(centerX, centerX + defOffsetFromCenter)
                    let activeMaxX = max(centerX, centerX + defOffsetFromCenter)
                    let isMovedFromDefault = abs(value - defaultValue) >= max(step * 0.5, span * 0.004)

                    // Subtle calibrated baseline track
                    var baseLine = Path()
                    baseLine.move(to: CGPoint(x: 4, y: midY))
                    baseLine.addLine(to: CGPoint(x: size.width - 4, y: midY))
                    ctx.stroke(baseLine, with: .color(Color.white.opacity(0.12)), lineWidth: 0.8)

                    // Active highlight span between zero/default tick and center needle
                    if isMovedFromDefault {
                        let spanRect = CGRect(
                            x: max(0, activeMinX),
                            y: midY - 1.1,
                            width: max(1.5, min(size.width, activeMaxX) - max(0, activeMinX)),
                            height: 2.2
                        )
                        ctx.fill(Path(roundedRect: spanRect, cornerRadius: 1.1), with: .color(accentColor.opacity(0.75)))
                    }

                    for idx in 0..<tickCount {
                        let tickNorm = CGFloat(idx) / CGFloat(tickCount - 1)
                        let x = centerX + (tickNorm - 0.5) * rulerTravel + offsetX
                        guard x >= -4 && x <= size.width + 4 else { continue }

                        let edgeFade = max(0.0, min(1.0, 1.0 - pow(abs(x - centerX) / max(1.0, size.width * 0.52), 2.2)))
                        let isMajor = idx % 10 == 0
                        let isMid = idx % 5 == 0
                        let inActiveSpan = isMovedFromDefault && x >= activeMinX - 0.8 && x <= activeMaxX + 0.8

                        let tickH: CGFloat = isMajor ? 14.0 : (isMid ? 10.5 : 6.5)
                        let tickW: CGFloat = isMajor ? 1.45 : 1.0
                        let baseAlpha: Double = inActiveSpan ? 0.96 : (isMajor ? 0.44 : (isMid ? 0.28 : 0.16))
                        let color = (inActiveSpan ? Color.white : Color.white).opacity(baseAlpha * Double(edgeFade))

                        let rect = CGRect(x: x - tickW * 0.5, y: midY - tickH * 0.5, width: tickW, height: tickH)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 0.6), with: .color(color))
                    }

                    // Default / Zero anchor dot riding smoothly with the ruler
                    let defX = centerX + defOffsetFromCenter
                    if defX >= 4 && defX <= size.width - 4 {
                        let dotFade = max(0.0, min(1.0, 1.0 - pow(abs(defX - centerX) / max(1.0, size.width * 0.50), 2.2)))
                        let dotR: CGFloat = 2.4
                        let dotRect = CGRect(x: defX - dotR, y: midY - 12.5 - dotR, width: dotR * 2, height: dotR * 2)
                        ctx.fill(Path(ellipseIn: dotRect), with: .color(Color.white.opacity(0.82 * Double(dotFade))))
                    }
                }
                .allowsHitTesting(false)

                // Fixed Center Precision Needle (Apple Photos Style)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isDragging ? accentColor : Color.white)
                    .frame(width: isDragging ? 2.6 : 2.1, height: isDragging ? 23 : 19)
                    .shadow(color: Color.black.opacity(0.65), radius: 2.5, y: 1)
                    .position(x: centerX, y: height * 0.56)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            dragStartValue = value
                            lastCrossedDefault = abs(value - defaultValue) < max(step * 1.5, span * 0.01)
                            lastDetentIndex = Int(round(((value - range.lowerBound) / span) * 40.0))
                            selectionHaptic.prepare()
                            snapHaptic.prepare()
                        }
                        let base = dragStartValue ?? value
                        // Dragging left increases value (Apple Photos wheel direction) or dragging right increases?
                        // Standard iPhone Photos: dragging finger RIGHT moves ruler right (decreases value) OR
                        // matches intuitive slider direction? Keep natural right = + / left = - scrub so zero confusion!
                        let deltaNorm = Double(gesture.translation.width / max(160.0, rulerTravel))
                        var nextVal = base + deltaNorm * span

                        let snapBand = span * 0.018
                        if abs(nextVal - defaultValue) < snapBand {
                            nextVal = defaultValue
                            if !lastCrossedDefault {
                                lastCrossedDefault = true
                                snapHaptic.impactOccurred(intensity: 0.72)
                            }
                        } else {
                            lastCrossedDefault = false
                        }

                        if step > 0 {
                            nextVal = (nextVal / step).rounded() * step
                        }
                        nextVal = min(range.upperBound, max(range.lowerBound, nextVal))

                        if abs(nextVal - value) >= max(step * 0.45, 1e-6) {
                            let detent = Int(round(((nextVal - range.lowerBound) / span) * 40.0))
                            if detent != lastDetentIndex && !lastCrossedDefault {
                                lastDetentIndex = detent
                                selectionHaptic.selectionChanged()
                            }
                            value = nextVal
                            onDragChanged(nextVal)
                        }
                    }
                    .onEnded { _ in
                        isDragging = false
                        dragStartValue = nil
                        onDragEnded()
                    }
            )
            .onTapGesture(count: 2) {
                value = defaultValue
                snapHaptic.impactOccurred(intensity: 0.8)
                onDragChanged(defaultValue)
                onDragEnded()
            }
        }
        .frame(height: 36)
    }
}

// MARK: - Interactive 5-Point Tone Curves Canvas (RGB / Red / Green / Blue)
public struct PhotoCurvesEditorView: View {
    @Binding public var curves: PhotoCurvesState
    @Binding public var selectedChannel: PhotoCurveChannel
    public let histogram: PhotoDarkroomHistogram
    public let onCurveChanged: () -> Void
    public let onCurveCommitted: () -> Void

    @State private var activePointIndex: Int? = nil

    public init(
        curves: Binding<PhotoCurvesState>,
        selectedChannel: Binding<PhotoCurveChannel>,
        histogram: PhotoDarkroomHistogram,
        onCurveChanged: @escaping () -> Void,
        onCurveCommitted: @escaping () -> Void
    ) {
        self._curves = curves
        self._selectedChannel = selectedChannel
        self.histogram = histogram
        self.onCurveChanged = onCurveChanged
        self.onCurveCommitted = onCurveCommitted
    }

    private var channelColor: Color {
        switch selectedChannel {
        case .rgb: return .white
        case .red: return Color(red: 0.96, green: 0.34, blue: 0.32)
        case .green: return Color(red: 0.30, green: 0.86, blue: 0.48)
        case .blue: return Color(red: 0.34, green: 0.64, blue: 1.00)
        }
    }

    private var activeHistogramBins: [Double] {
        switch selectedChannel {
        case .rgb: return histogram.lumaBins
        case .red: return histogram.redBins
        case .green: return histogram.greenBins
        case .blue: return histogram.blueBins
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let activeCurve = curves[selectedChannel]
            let lut = activeCurve.buildLUT(samples: 64)

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.46))

                // Subtle 4x4 grid + diagonal identity line
                Path { path in
                    for i in 1...3 {
                        let fx = size.width * CGFloat(i) / 4.0
                        let fy = size.height * CGFloat(i) / 4.0
                        path.move(to: CGPoint(x: fx, y: 0))
                        path.addLine(to: CGPoint(x: fx, y: size.height))
                        path.move(to: CGPoint(x: 0, y: fy))
                        path.addLine(to: CGPoint(x: size.width, y: fy))
                    }
                }
                .stroke(Color.white.opacity(0.08), lineWidth: 0.7)

                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                }
                .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))

                // Live histogram backdrop for active channel
                Path { path in
                    let bins = activeHistogramBins
                    guard bins.count >= 2 else { return }
                    let stepX = size.width / CGFloat(bins.count - 1)
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for (idx, val) in bins.enumerated() {
                        path.addLine(to: CGPoint(
                            x: CGFloat(idx) * stepX,
                            y: size.height * (1.0 - CGFloat(min(1.0, max(0.0, val))) * 0.72)
                        ))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                }
                .fill(channelColor.opacity(0.15))

                // Monotone Cubic Spline Curve
                Path { path in
                    guard lut.count >= 2 else { return }
                    let stepX = size.width / CGFloat(lut.count - 1)
                    for (idx, yVal) in lut.enumerated() {
                        let pt = CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - CGFloat(yVal)))
                        if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(channelColor, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))

                // 5 Draggable Control Points
                ForEach(0..<activeCurve.points.count, id: \.self) { idx in
                    let pt = activeCurve.points[idx]
                    let isDraggingThis = activePointIndex == idx
                    Circle()
                        .fill(isDraggingThis ? channelColor : AlignTheme.studioCanvas)
                        .frame(width: isDraggingThis ? 15 : 11, height: isDraggingThis ? 15 : 11)
                        .overlay(
                            Circle()
                                .stroke(channelColor, lineWidth: 1.9)
                        )
                        .position(
                            x: CGFloat(pt.x) * size.width,
                            y: (1.0 - CGFloat(pt.y)) * size.height
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AlignTheme.studioHairline, lineWidth: 0.7)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let nx = min(1.0, max(0.0, Double(gesture.location.x / max(1, size.width))))
                        let ny = min(1.0, max(0.0, 1.0 - Double(gesture.location.y / max(1, size.height))))
                        var curve = curves[selectedChannel]
                        let chosenIndex: Int
                        if let existing = activePointIndex {
                            chosenIndex = existing
                        } else {
                            var bestIdx = 0
                            var bestDist = Double.infinity
                            for (i, p) in curve.points.enumerated() {
                                let d = hypot(p.x - nx, p.y - ny)
                                if d < bestDist {
                                    bestDist = d
                                    bestIdx = i
                                }
                            }
                            activePointIndex = bestIdx
                            chosenIndex = bestIdx
                        }
                        guard chosenIndex >= 0, chosenIndex < curve.points.count else { return }
                        let newX: Double
                        if chosenIndex == 0 {
                            newX = 0.0
                        } else if chosenIndex == curve.points.count - 1 {
                            newX = 1.0
                        } else {
                            let minX = curve.points[chosenIndex - 1].x + 0.08
                            let maxX = curve.points[chosenIndex + 1].x - 0.08
                            newX = min(maxX, max(minX, nx))
                        }
                        curve.points[chosenIndex] = PhotoCurvePoint(x: newX, y: ny)
                        curves[selectedChannel] = curve
                        onCurveChanged()
                    }
                    .onEnded { _ in
                        activePointIndex = nil
                        onCurveCommitted()
                    }
            )
        }
        .frame(height: 112)
    }
}

// MARK: - Apple-Photos-Grade Interactive Crop Overlay (Unified Fixed Coordinate Space · 4 Corners + 4 Edges + Pan + Pinch)
public struct PhotoInteractiveCropOverlayView: View {
    @Binding public var cropState: PhotoCropState
    public let imageSize: CGSize
    public let fullResPixelSize: CGSize
    public let viewportSize: CGSize
    public let onCommit: (PhotoCropState) -> Void

    @State private var activeHandle: PhotoCropGeometry.Handle? = nil
    @State private var dragStartRect: CGRect? = nil
    @State private var dragStartCropState: PhotoCropState? = nil
    @State private var pinchStartRect: CGRect? = nil
    @State private var pinchStartCropState: PhotoCropState? = nil
    @State private var isInteracting: Bool = false

    public init(
        cropState: Binding<PhotoCropState>,
        imageSize: CGSize,
        fullResPixelSize: CGSize? = nil,
        viewportSize: CGSize,
        onCommit: @escaping (PhotoCropState) -> Void
    ) {
        self._cropState = cropState
        self.imageSize = imageSize
        self.fullResPixelSize = fullResPixelSize ?? imageSize
        self.viewportSize = viewportSize
        self.onCommit = onCommit
    }

    private var fittedImageFrame: CGRect {
        let imgW = max(1, imageSize.width)
        let imgH = max(1, imageSize.height)
        let imgAspect = imgW / imgH
        let vpW = max(1, viewportSize.width - 28)
        let vpH = max(1, viewportSize.height - 28)
        let vpAspect = vpW / vpH
        let fitW = (vpAspect > imgAspect) ? (vpH * imgAspect) : vpW
        let fitH = (vpAspect > imgAspect) ? vpH : (vpW / imgAspect)
        return CGRect(
            x: (viewportSize.width - fitW) * 0.5,
            y: (viewportSize.height - fitH) * 0.5,
            width: fitW,
            height: fitH
        )
    }

    private var lockedAspect: Double? {
        if let fixed = cropState.aspectRatio.numericRatio { return fixed }
        if cropState.aspectRatio == .original && cropState.lockOriginalAspect {
            return Double(max(1, imageSize.width) / max(1, imageSize.height))
        }
        return nil
    }

    private var outputPixelBadgeText: String {
        let oriented = PhotoCropGeometry.orientedDimensions(
            baseWidth: Double(max(1, fullResPixelSize.width)),
            baseHeight: Double(max(1, fullResPixelSize.height)),
            quarterTurns: cropState.quarterTurns
        )
        let nr = cropState.normalizedRect
        let outW = max(8, Int(round(Double(oriented.width) * Double(nr.width))))
        let outH = max(8, Int(round(Double(oriented.height) * Double(nr.height))))
        let ratioTag: String
        if let _ = cropState.aspectRatio.numericRatio {
            ratioTag = cropState.aspectRatio.rawValue
        } else if cropState.lockOriginalAspect {
            ratioTag = "Gốc (Khóa)"
        } else {
            ratioTag = "Tự do"
        }
        return "\(outW) × \(outH) · \(ratioTag)"
    }

    public var body: some View {
        let imgFrame = fittedImageFrame
        let nr = cropState.normalizedRect
        let boxRect = CGRect(
            x: imgFrame.minX + nr.minX * imgFrame.width,
            y: imgFrame.minY + nr.minY * imgFrame.height,
            width: max(24, nr.width * imgFrame.width),
            height: max(24, nr.height * imgFrame.height)
        )
        let isFullFrame = nr.width >= 0.995 && nr.height >= 0.995
        let showFineGrid = isInteracting || abs(cropState.straightenDegrees) > 0.1

        ZStack {
            // 1. Dark dimmed mask outside active crop region
            Path { path in
                path.addRect(CGRect(origin: .zero, size: viewportSize))
                path.addRect(boxRect)
            }
            .fill(Color.black.opacity(isInteracting ? 0.52 : 0.66), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // 2. Crop Frame Border + 3x3 Rule-of-Thirds + Live 9x9 Fine Alignment Grid
            Canvas { ctx, _ in
                // Fine 9x9 alignment micro-grid while actively dragging or straightening (Apple Photos style)
                if showFineGrid {
                    var fine = Path()
                    for i in 1...8 {
                        if i % 3 == 0 { continue }
                        let gx = boxRect.minX + boxRect.width * CGFloat(i) / 9.0
                        let gy = boxRect.minY + boxRect.height * CGFloat(i) / 9.0
                        fine.move(to: CGPoint(x: gx, y: boxRect.minY))
                        fine.addLine(to: CGPoint(x: gx, y: boxRect.maxY))
                        fine.move(to: CGPoint(x: boxRect.minX, y: gy))
                        fine.addLine(to: CGPoint(x: boxRect.maxX, y: gy))
                    }
                    ctx.stroke(fine, with: .color(Color.white.opacity(0.22)), lineWidth: 0.5)
                }

                // Classic 3x3 Rule of Thirds lines
                var thirds = Path()
                for i in 1...2 {
                    let gx = boxRect.minX + boxRect.width * CGFloat(i) / 3.0
                    let gy = boxRect.minY + boxRect.height * CGFloat(i) / 3.0
                    thirds.move(to: CGPoint(x: gx, y: boxRect.minY))
                    thirds.addLine(to: CGPoint(x: gx, y: boxRect.maxY))
                    thirds.move(to: CGPoint(x: boxRect.minX, y: gy))
                    thirds.addLine(to: CGPoint(x: boxRect.maxX, y: gy))
                }
                ctx.stroke(thirds, with: .color(Color.white.opacity(isInteracting ? 0.62 : 0.42)), lineWidth: 0.75)

                // Outer frame hairline
                ctx.stroke(Path(boxRect), with: .color(Color.white.opacity(0.92)), lineWidth: 1.1)

                // Crisp L-shaped Corner Brackets (20pt arms, 3.2pt stroke)
                let arm: CGFloat = min(20, min(boxRect.width, boxRect.height) * 0.28)
                var corners = Path()
                // Top-Left
                corners.move(to: CGPoint(x: boxRect.minX, y: boxRect.minY + arm))
                corners.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.minY))
                corners.addLine(to: CGPoint(x: boxRect.minX + arm, y: boxRect.minY))
                // Top-Right
                corners.move(to: CGPoint(x: boxRect.maxX - arm, y: boxRect.minY))
                corners.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY))
                corners.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY + arm))
                // Bottom-Left
                corners.move(to: CGPoint(x: boxRect.minX, y: boxRect.maxY - arm))
                corners.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.maxY))
                corners.addLine(to: CGPoint(x: boxRect.minX + arm, y: boxRect.maxY))
                // Bottom-Right
                corners.move(to: CGPoint(x: boxRect.maxX - arm, y: boxRect.maxY))
                corners.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY))
                corners.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY - arm))
                ctx.stroke(corners, with: .color(.white), style: StrokeStyle(lineWidth: 3.2, lineCap: .square, lineJoin: .miter))

                // Subtle Midpoint Edge Grip Bars (shows user ALL 4 edges are directly draggable!)
                let edgeBar: CGFloat = min(22, min(boxRect.width, boxRect.height) * 0.26)
                var edges = Path()
                // Top & Bottom bars
                edges.move(to: CGPoint(x: boxRect.midX - edgeBar * 0.5, y: boxRect.minY))
                edges.addLine(to: CGPoint(x: boxRect.midX + edgeBar * 0.5, y: boxRect.minY))
                edges.move(to: CGPoint(x: boxRect.midX - edgeBar * 0.5, y: boxRect.maxY))
                edges.addLine(to: CGPoint(x: boxRect.midX + edgeBar * 0.5, y: boxRect.maxY))
                // Left & Right bars
                edges.move(to: CGPoint(x: boxRect.minX, y: boxRect.midY - edgeBar * 0.5))
                edges.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.midY + edgeBar * 0.5))
                edges.move(to: CGPoint(x: boxRect.maxX, y: boxRect.midY - edgeBar * 0.5))
                edges.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.midY + edgeBar * 0.5))
                ctx.stroke(edges, with: .color(Color.white.opacity(0.95)), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            }
            .allowsHitTesting(false)

            // 3. Live Pixel Dimensions Readout Pill at Top
            VStack {
                Text(outputPixelBadgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.58))
                    )
                    .padding(.top, 8)
                Spacer()
            }
            .allowsHitTesting(false)
        }
        .frame(width: viewportSize.width, height: viewportSize.height)
        .contentShape(Rectangle())
        .coordinateSpace(name: "cropViewport")
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("cropViewport"))
                .onChanged { val in
                    if activeHandle == nil {
                        guard let hit = PhotoCropGeometry.hitTestHandle(
                            point: val.startLocation,
                            boxRect: boxRect,
                            isFullFrame: isFullFrame
                        ) else { return }
                        activeHandle = hit
                        dragStartRect = cropState.normalizedRect
                        dragStartCropState = cropState
                        isInteracting = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    guard let handle = activeHandle, let start = dragStartRect else { return }
                    let dx = val.translation.width / max(1, imgFrame.width)
                    let dy = val.translation.height / max(1, imgFrame.height)
                    let imgAspect = Double(imgFrame.width / max(1, imgFrame.height))
                    let next = PhotoCropGeometry.applyDrag(
                        from: start,
                        handle: handle,
                        dx: dx,
                        dy: dy,
                        lockedAspect: lockedAspect,
                        imageAspect: imgAspect
                    )
                    cropState.normalizedRect = next
                }
                .onEnded { _ in
                    if let before = dragStartCropState {
                        onCommit(before)
                    }
                    activeHandle = nil
                    dragStartRect = nil
                    dragStartCropState = nil
                    isInteracting = false
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { scale in
                    if pinchStartRect == nil {
                        pinchStartRect = cropState.normalizedRect
                        pinchStartCropState = cropState
                        isInteracting = true
                    }
                    guard let start = pinchStartRect else { return }
                    cropState.normalizedRect = PhotoCropGeometry.applyPinchScale(from: start, scale: scale)
                }
                .onEnded { _ in
                    if let before = pinchStartCropState {
                        onCommit(before)
                    }
                    pinchStartRect = nil
                    pinchStartCropState = nil
                    isInteracting = false
                }
        )
    }
}

// MARK: - Lazy Live-Rendered Look / Recipe Thumbnail Card
public struct PhotoDarkroomLiveThumbCard: View {
    public let title: String
    public let badge: String?
    public let cacheKey: String
    public let previewState: PhotoDarkroomEditState
    public let fallbackOriginal: CGImage
    public let coordinator: PhotoDarkroomSessionCoordinator
    public let isSelected: Bool
    public let isFavorited: Bool
    public let showSelectedSlidersOverlay: Bool
    public let thumbSize: CGFloat
    public let onTap: () -> Void
    public let onToggleFavorite: () -> Void
    public let onDeleteCustom: (() -> Void)?

    @State private var renderedThumb: UIImage? = nil

    public init(
        title: String,
        badge: String? = nil,
        cacheKey: String,
        previewState: PhotoDarkroomEditState,
        fallbackOriginal: CGImage,
        coordinator: PhotoDarkroomSessionCoordinator,
        isSelected: Bool,
        isFavorited: Bool,
        showSelectedSlidersOverlay: Bool = true,
        thumbSize: CGFloat = 56,
        onTap: @escaping () -> Void,
        onToggleFavorite: @escaping () -> Void,
        onDeleteCustom: (() -> Void)? = nil
    ) {
        self.title = title
        self.badge = badge
        self.cacheKey = cacheKey
        self.previewState = previewState
        self.fallbackOriginal = fallbackOriginal
        self.coordinator = coordinator
        self.isSelected = isSelected
        self.isFavorited = isFavorited
        self.showSelectedSlidersOverlay = showSelectedSlidersOverlay
        self.thumbSize = thumbSize
        self.onTap = onTap
        self.onToggleFavorite = onToggleFavorite
        self.onDeleteCustom = onDeleteCustom
    }

    public var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    if let thumb = renderedThumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: thumbSize, height: thumbSize)
                            .clipped()
                    } else {
                        AlignTheme.studioElevated
                            .frame(width: thumbSize, height: thumbSize)
                    }

                    if isSelected && showSelectedSlidersOverlay {
                        Color.black.opacity(0.46)
                        StudioOpticalIconView(.tabAdjust, size: 17, color: .white)
                    }

                    if isFavorited {
                        VStack {
                            HStack {
                                Spacer()
                                StudioOpticalIconView(.favoriteHeart, size: 10, color: .white)
                                    .padding(3.5)
                                    .background(Circle().fill(Color.black.opacity(0.62)))
                                    .padding(3)
                            }
                            Spacer()
                        }
                    }

                    if !isSelected, let badge, !badge.isEmpty {
                        VStack {
                            Spacer()
                            HStack {
                                Text(badge)
                                    .font(.system(size: 7.0, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.90))
                                    .padding(.horizontal, 3.5)
                                    .padding(.vertical, 1.5)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.62)))
                                    .padding(3)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(width: thumbSize, height: thumbSize)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isSelected ? Color.white : AlignTheme.studioHairline, lineWidth: isSelected ? 1.8 : 0.7)
                )

                Text(title.uppercased())
                    .font(.system(size: 8.8, weight: isSelected ? .bold : .medium, design: .monospaced))
                    .tracking(0.25)
                    .foregroundColor(isSelected ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                    .lineLimit(1)
                    .frame(width: thumbSize + 6)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onToggleFavorite) {
                Label(isFavorited ? "Bỏ khỏi Yêu thích" : "Thêm vào Yêu thích", systemImage: isFavorited ? "heart.slash" : "heart")
            }
            if let onDeleteCustom {
                Button(role: .destructive, action: onDeleteCustom) {
                    Label("Xóa công thức", systemImage: "trash")
                }
            }
        }
        .onAppear {
            if renderedThumb == nil {
                coordinator.requestThumbnail(
                    cacheKey: cacheKey,
                    fallbackOriginal: fallbackOriginal,
                    state: previewState
                ) { img in
                    self.renderedThumb = img
                }
            }
        }
    }
}

// MARK: - Complete Zero-Stacking 4-Tab Darkroom Studio Bottom Deck (In-Place Replacement)
public struct PhotoDarkroomStudioDeckView: View {
    private enum DetailSubParam: String, CaseIterable, Identifiable {
        case sharpness = "Độ nét"
        case clarity = "Clarity"
        var id: String { rawValue }
    }

    private enum HSLSubAxis: String, CaseIterable, Identifiable {
        case hue = "Sắc màu"
        case saturation = "Bão hòa"
        case luminance = "Độ sáng"
        var id: String { rawValue }
    }

    @Binding public var editState: PhotoDarkroomEditState
    @Binding public var activeMainTab: PhotoDarkroomMainTab
    @Binding public var activeLooksSubTab: PhotoLooksSubTab
    @Binding public var selectedEffect: PhotoEffectKind?
    @Binding public var selectedTool: PhotoToolKind?
    @Binding public var selectedCropSubTool: PhotoCropSubTool?
    @Binding public var isTuningFilmIntensity: Bool
    @Binding public var selectedHSLChannel: PhotoHSLColorChannel
    @Binding public var selectedCurveChannel: PhotoCurveChannel

    public let originalImage: CGImage
    public let currentImageSize: CGSize
    public let coordinator: PhotoDarkroomSessionCoordinator
    public let histogram: PhotoDarkroomHistogram
    public let customRecipes: [PhotoDarkroomRecipe]
    public let favoriteFilmRawValues: Set<String>
    public let favoriteRecipeIDs: Set<String>

    public let onLiveChange: () -> Void
    public let onCommitChange: (PhotoDarkroomEditState) -> Void
    public let onOpenCatalogSheet: () -> Void
    public let onOpenNewRecipeSheet: () -> Void
    public let onToggleFavoriteFilm: (String) -> Void
    public let onToggleFavoriteRecipe: (String) -> Void
    public let onDeleteCustomRecipe: (String) -> Void
    public let onToggleAIEnhance: () -> Void
    public let onConfirmCrop: () -> Void
    public let aiEngineSummary: String?
    public let isAnalyzingAI: Bool

    @State private var dragStartState: PhotoDarkroomEditState? = nil
    @State private var activeDetailSubParam: DetailSubParam = .sharpness
    @State private var activeHSLSubAxis: HSLSubAxis = .saturation
    @State private var activeSecondaryEffectParam: Bool = false
    @State private var isEditingAIDial: Bool = false

    public init(
        editState: Binding<PhotoDarkroomEditState>,
        activeMainTab: Binding<PhotoDarkroomMainTab>,
        activeLooksSubTab: Binding<PhotoLooksSubTab>,
        selectedEffect: Binding<PhotoEffectKind?>,
        selectedTool: Binding<PhotoToolKind?>,
        selectedCropSubTool: Binding<PhotoCropSubTool?>,
        isTuningFilmIntensity: Binding<Bool>,
        selectedHSLChannel: Binding<PhotoHSLColorChannel>,
        selectedCurveChannel: Binding<PhotoCurveChannel>,
        originalImage: CGImage,
        currentImageSize: CGSize,
        coordinator: PhotoDarkroomSessionCoordinator,
        histogram: PhotoDarkroomHistogram,
        customRecipes: [PhotoDarkroomRecipe],
        favoriteFilmRawValues: Set<String>,
        favoriteRecipeIDs: Set<String>,
        onLiveChange: @escaping () -> Void,
        onCommitChange: @escaping (PhotoDarkroomEditState) -> Void,
        onOpenCatalogSheet: @escaping () -> Void,
        onOpenNewRecipeSheet: @escaping () -> Void,
        onToggleFavoriteFilm: @escaping (String) -> Void,
        onToggleFavoriteRecipe: @escaping (String) -> Void,
        onDeleteCustomRecipe: @escaping (String) -> Void,
        onToggleAIEnhance: @escaping () -> Void,
        onConfirmCrop: @escaping () -> Void,
        aiEngineSummary: String? = nil,
        isAnalyzingAI: Bool = false
    ) {
        self._editState = editState
        self._activeMainTab = activeMainTab
        self._activeLooksSubTab = activeLooksSubTab
        self._selectedEffect = selectedEffect
        self._selectedTool = selectedTool
        self._selectedCropSubTool = selectedCropSubTool
        self._isTuningFilmIntensity = isTuningFilmIntensity
        self._selectedHSLChannel = selectedHSLChannel
        self._selectedCurveChannel = selectedCurveChannel
        self.originalImage = originalImage
        self.currentImageSize = currentImageSize
        self.coordinator = coordinator
        self.histogram = histogram
        self.customRecipes = customRecipes
        self.favoriteFilmRawValues = favoriteFilmRawValues
        self.favoriteRecipeIDs = favoriteRecipeIDs
        self.onLiveChange = onLiveChange
        self.onCommitChange = onCommitChange
        self.onOpenCatalogSheet = onOpenCatalogSheet
        self.onOpenNewRecipeSheet = onOpenNewRecipeSheet
        self.onToggleFavoriteFilm = onToggleFavoriteFilm
        self.onToggleFavoriteRecipe = onToggleFavoriteRecipe
        self.onDeleteCustomRecipe = onDeleteCustomRecipe
        self.onToggleAIEnhance = onToggleAIEnhance
        self.onConfirmCrop = onConfirmCrop
        self.aiEngineSummary = aiEngineSummary
        self.isAnalyzingAI = isAnalyzingAI
    }

    private func beginInteractiveDragIfNeeded() {
        if dragStartState == nil {
            dragStartState = editState
        }
    }

    private func commitInteractiveDrag() {
        if let before = dragStartState {
            dragStartState = nil
            onCommitChange(before)
        }
    }

    private func applyImmediateChange(_ mutation: (inout PhotoDarkroomEditState) -> Void) {
        let before = editState
        mutation(&editState)
        onLiveChange()
        onCommitChange(before)
    }

    private var deckCardHeight: CGFloat {
        if activeMainTab == .adjust {
            if selectedTool == .curves { return 174 }
            if selectedTool == .hsl { return 128 }
            return 148
        }
        return 112
    }

    public var body: some View {
        VStack(spacing: 8) {
            // SINGLE In-Place Replacement Control Deck Card (NEVER stacks vertically!)
            ZStack {
                switch activeMainTab {
                case .looks:
                    if isTuningFilmIntensity && editState.presetRawValue != FilmPreset.standard.rawValue {
                        inPlaceFilmIntensityView
                    } else {
                        looksTrayContent
                    }
                case .adjust:
                    if selectedTool == .hsl {
                        inPlaceHSLAdjuster
                    } else if selectedTool == .curves {
                        inPlaceCurvesAdjuster
                    } else {
                        applePhotosUnifiedAdjustDeck
                    }
                case .effects:
                    if let effect = selectedEffect {
                        inPlaceEffectAdjusterView(for: effect)
                    } else {
                        effectsIconStrip
                    }
                case .crop:
                    if let sub = selectedCropSubTool {
                        inPlaceCropSubToolView(for: sub)
                    } else {
                        cropLevelOneStrip
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: deckCardHeight)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(AlignTheme.studioSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(AlignTheme.studioHairline, lineWidth: 0.7)
                    )
            )
            .animation(.easeInOut(duration: 0.18), value: activeMainTab)
            .animation(.easeInOut(duration: 0.18), value: selectedTool)
            .animation(.easeInOut(duration: 0.18), value: isEditingAIDial)
            .animation(.easeInOut(duration: 0.18), value: selectedEffect)
            .animation(.easeInOut(duration: 0.18), value: selectedCropSubTool)
            .animation(.easeInOut(duration: 0.18), value: isTuningFilmIntensity)

            // Bottom 4-Tab Pill Bar (OR Dedicated Crop Confirm Bar when activeMainTab == .crop)
            if activeMainTab == .crop {
                cropConfirmBottomBar
            } else {
                fourTabNavigationPillBar
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(AlignTheme.studioCanvas)
    }

    // MARK: - Bottom 4-Tab Pill Bar (Pure White Active Pill + Black Ink)
    private var fourTabNavigationPillBar: some View {
        HStack(spacing: 4) {
            ForEach(PhotoDarkroomMainTab.allCases) { tab in
                let isSelected = activeMainTab == tab
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeMainTab = tab
                        isTuningFilmIntensity = false
                        selectedEffect = nil
                        selectedTool = nil
                        selectedCropSubTool = nil
                        activeSecondaryEffectParam = false
                        isEditingAIDial = false
                    }
                }) {
                    HStack(spacing: 5) {
                        StudioOpticalIconView(
                            tab.opticalIcon,
                            size: 14.5,
                            color: isSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary
                        )
                        Text(tab.rawValue.uppercased())
                            .font(.system(size: 10.0, weight: isSelected ? .bold : .semibold, design: .monospaced))
                            .tracking(0.35)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundColor(isSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        Capsule()
                            .fill(isSelected ? AlignTheme.studioActivePillFill : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(height: 46)
        .background(
            Capsule()
                .fill(AlignTheme.studioSurface)
                .overlay(
                    Capsule()
                        .stroke(AlignTheme.studioHairline, lineWidth: 0.7)
                )
        )
    }

    // MARK: - Dedicated Crop Confirm Bar ([↺ | CẮT ẢNH | ✓])
    private var cropConfirmBottomBar: some View {
        let canResetCrop = !editState.tools.crop.isIdentity
        return HStack {
            Button(action: {
                applyImmediateChange { $0.tools.crop = .identity }
                selectedCropSubTool = nil
            }) {
                StudioOpticalIconView(
                    .reset,
                    size: 17,
                    color: canResetCrop ? AlignTheme.studioInkPrimary : AlignTheme.studioInkTertiary
                )
                .frame(width: 38, height: 38)
                .background(Circle().fill(AlignTheme.studioElevated.opacity(canResetCrop ? 1.0 : 0.45)))
            }
            .buttonStyle(.plain)
            .disabled(!canResetCrop)
            .accessibilityLabel("Đặt lại khung cắt")

            Spacer()

            Text("CẮT ẢNH")
                .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                .tracking(1.1)
                .foregroundColor(AlignTheme.studioInkSecondary)

            Spacer()

            Button(action: onConfirmCrop) {
                StudioOpticalIconView(
                    .confirmCheck,
                    size: 17,
                    color: AlignTheme.studioActivePillInk,
                    strokeScale: 1.15
                )
                .frame(width: 38, height: 38)
                .background(Circle().fill(AlignTheme.studioActivePillFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Xác nhận cắt ảnh")
        }
        .padding(.horizontal, 5)
        .frame(height: 46)
        .background(
            Capsule()
                .fill(AlignTheme.studioSurface)
                .overlay(
                    Capsule()
                        .stroke(AlignTheme.studioHairline, lineWidth: 0.7)
                )
        )
    }

    // MARK: - Reusable Matte Circle Tile (46pt Circle + 20pt Unified Optical Icon + 6pt Cobalt Modified Dot)
    private func studioCircleTile(
        icon: StudioOpticalIcon,
        label: String,
        isSelected: Bool = false,
        isModified: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                            .frame(width: 46, height: 46)
                            .overlay(
                                Circle()
                                    .stroke(
                                        isSelected
                                            ? AlignTheme.studioActivePillFill
                                            : (isModified ? Color.white.opacity(0.22) : AlignTheme.studioHairline),
                                        lineWidth: isSelected ? 1.0 : 0.7
                                    )
                            )

                        StudioOpticalIconView(
                            icon,
                            size: 20,
                            color: isSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary
                        )
                    }

                    if isModified {
                        Circle()
                            .fill(AlignTheme.studioAccent)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle().stroke(AlignTheme.studioSurface, lineWidth: 1.5)
                            )
                            .offset(x: -1, y: 1)
                    }
                }

                Text(label)
                    .font(.system(size: 8.6, weight: (isSelected || isModified) ? .bold : .medium, design: .monospaced))
                    .tracking(0.25)
                    .foregroundColor((isSelected || isModified) ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .frame(width: 60)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Reusable Compact In-Place Back & Reset Buttons
    private func backChipButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StudioOpticalIconView(.backChevron, size: 16, color: AlignTheme.studioInkPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(AlignTheme.studioElevated))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Quay lại")
    }

    private func resetChipButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StudioOpticalIconView(.reset, size: 14, color: AlignTheme.studioInkSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(AlignTheme.studioElevated))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Đặt lại thông số")
    }

    // MARK: - TAB 1: MÀU (Looks & Recipes — Level 1 & Level 2 In-Place)
    private var looksTrayContent: some View {
        VStack(spacing: 6) {
            // Compact Sub-Tab Selector + All Catalog Grid Icon
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(PhotoLooksSubTab.allCases) { sub in
                            let selected = activeLooksSubTab == sub
                            Button(action: {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    activeLooksSubTab = sub
                                    isTuningFilmIntensity = false
                                }
                            }) {
                                VStack(spacing: 2.5) {
                                    Text(sub.rawValue)
                                        .font(.system(size: 9.8, weight: selected ? .bold : .medium, design: .monospaced))
                                        .tracking(0.5)
                                        .foregroundColor(selected ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                    Capsule()
                                        .fill(selected ? AlignTheme.studioInkPrimary : Color.clear)
                                        .frame(width: 16, height: 1.8)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 14)
                }

                Button(action: onOpenCatalogSheet) {
                    StudioOpticalIconView(.catalogGrid, size: 15, color: AlignTheme.studioInkPrimary)
                        .frame(width: 28, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(AlignTheme.studioElevated)
                        )
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)
                .accessibilityLabel("Xem tất cả màu phim và công thức")
            }
            .padding(.top, 8)

            switch activeLooksSubTab {
            case .films:
                filmsHorizontalStrip
            case .recipes:
                recipesHorizontalStrip
            case .mine:
                mineRecipesStrip
            case .favorites:
                favoritesStrip
            }
        }
    }

    private var orderedFilmPresets: [FilmPreset] {
        var list: [FilmPreset] = [.standard]
        for p in FilmPreset.selectablePresets where p != .standard && !list.contains(p) {
            list.append(p)
        }
        return list
    }

    private var filmsHorizontalStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(orderedFilmPresets) { preset in
                    let isSelected = editState.activeRecipeID == nil && editState.presetRawValue == preset.rawValue
                    let previewState = PhotoDarkroomEditState(presetRawValue: preset.rawValue, filmIntensity: 1.0)
                    PhotoDarkroomLiveThumbCard(
                        title: preset == .standard ? "GỐC" : preset.cameraDisplayTag,
                        badge: preset == .standard ? nil : preset.deviceBadge,
                        cacheKey: "film_\(preset.rawValue)",
                        previewState: previewState,
                        fallbackOriginal: originalImage,
                        coordinator: coordinator,
                        isSelected: isSelected,
                        isFavorited: favoriteFilmRawValues.contains(preset.rawValue),
                        showSelectedSlidersOverlay: preset != .standard,
                        thumbSize: 54,
                        onTap: {
                            if isSelected && preset != .standard {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isTuningFilmIntensity = true
                                }
                            } else {
                                applyImmediateChange { st in
                                    st.presetRawValue = preset.rawValue
                                    st.filmIntensity = 1.0
                                    st.activeRecipeID = nil
                                    st.activeRecipeName = nil
                                }
                                isTuningFilmIntensity = false
                            }
                        },
                        onToggleFavorite: { onToggleFavoriteFilm(preset.rawValue) }
                    )
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 74)
    }

    private var recipesHorizontalStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(PhotoDarkroomRecipe.builtInRecipes) { recipe in
                    let isSelected = editState.activeRecipeID == recipe.id
                    let previewState = PhotoDarkroomEditState(
                        presetRawValue: recipe.presetRawValue,
                        filmIntensity: recipe.filmIntensity,
                        effects: recipe.effects,
                        tools: recipe.tools
                    )
                    PhotoDarkroomLiveThumbCard(
                        title: recipe.name,
                        badge: nil,
                        cacheKey: "recipe_\(recipe.id)",
                        previewState: previewState,
                        fallbackOriginal: originalImage,
                        coordinator: coordinator,
                        isSelected: isSelected,
                        isFavorited: favoriteRecipeIDs.contains(recipe.id),
                        showSelectedSlidersOverlay: true,
                        thumbSize: 54,
                        onTap: {
                            if isSelected {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isTuningFilmIntensity = true
                                }
                            } else {
                                applyImmediateChange { st in
                                    st = recipe.apply(preservingCropFrom: st)
                                }
                                isTuningFilmIntensity = false
                            }
                        },
                        onToggleFavorite: { onToggleFavoriteRecipe(recipe.id) }
                    )
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 74)
    }

    private var mineRecipesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button(action: onOpenNewRecipeSheet) {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AlignTheme.studioElevated)
                            .frame(width: 54, height: 54)
                            .overlay(
                                StudioOpticalIconView(.plusNew, size: 19, color: AlignTheme.studioInkPrimary)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                            )

                        Text("TẠO MỚI")
                            .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                            .tracking(0.25)
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .frame(width: 60)
                    }
                }
                .buttonStyle(.plain)

                if customRecipes.isEmpty {
                    Text("Lưu màu phim, hiệu ứng và thông số\nthành công thức riêng để dùng lại.")
                        .font(.system(size: 11.0, weight: .regular, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .lineSpacing(2.5)
                        .padding(.leading, 6)
                } else {
                    ForEach(customRecipes) { recipe in
                        let isSelected = editState.activeRecipeID == recipe.id
                        let previewState = PhotoDarkroomEditState(
                            presetRawValue: recipe.presetRawValue,
                            filmIntensity: recipe.filmIntensity,
                            effects: recipe.effects,
                            tools: recipe.tools
                        )
                        PhotoDarkroomLiveThumbCard(
                            title: recipe.name,
                            badge: nil,
                            cacheKey: "custom_\(recipe.id)",
                            previewState: previewState,
                            fallbackOriginal: originalImage,
                            coordinator: coordinator,
                            isSelected: isSelected,
                            isFavorited: favoriteRecipeIDs.contains(recipe.id),
                            showSelectedSlidersOverlay: true,
                            thumbSize: 54,
                            onTap: {
                                if isSelected {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        isTuningFilmIntensity = true
                                    }
                                } else {
                                    applyImmediateChange { st in
                                        st = recipe.apply(preservingCropFrom: st)
                                    }
                                }
                            },
                            onToggleFavorite: { onToggleFavoriteRecipe(recipe.id) },
                            onDeleteCustom: { onDeleteCustomRecipe(recipe.id) }
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 74)
    }

    private var favoritesStrip: some View {
        let favFilms = orderedFilmPresets.filter { favoriteFilmRawValues.contains($0.rawValue) }
        let allRecipes = customRecipes + PhotoDarkroomRecipe.builtInRecipes
        let favRecipes = allRecipes.filter { favoriteRecipeIDs.contains($0.id) }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if favFilms.isEmpty && favRecipes.isEmpty {
                    Text("Nhấn giữ vào màu phim hoặc công thức\nđể lưu nhanh vào Yêu thích.")
                        .font(.system(size: 11.0, weight: .regular, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                        .lineSpacing(2.5)
                        .padding(.leading, 4)
                } else {
                    ForEach(favRecipes) { recipe in
                        let isSelected = editState.activeRecipeID == recipe.id
                        let previewState = PhotoDarkroomEditState(
                            presetRawValue: recipe.presetRawValue,
                            filmIntensity: recipe.filmIntensity,
                            effects: recipe.effects,
                            tools: recipe.tools
                        )
                        PhotoDarkroomLiveThumbCard(
                            title: recipe.name,
                            badge: nil,
                            cacheKey: "fav_recipe_\(recipe.id)",
                            previewState: previewState,
                            fallbackOriginal: originalImage,
                            coordinator: coordinator,
                            isSelected: isSelected,
                            isFavorited: true,
                            thumbSize: 54,
                            onTap: {
                                applyImmediateChange { st in
                                    st = recipe.apply(preservingCropFrom: st)
                                }
                            },
                            onToggleFavorite: { onToggleFavoriteRecipe(recipe.id) }
                        )
                    }

                    ForEach(favFilms) { preset in
                        let isSelected = editState.activeRecipeID == nil && editState.presetRawValue == preset.rawValue
                        let previewState = PhotoDarkroomEditState(presetRawValue: preset.rawValue, filmIntensity: 1.0)
                        PhotoDarkroomLiveThumbCard(
                            title: preset.cameraDisplayTag,
                            badge: preset.deviceBadge,
                            cacheKey: "fav_film_\(preset.rawValue)",
                            previewState: previewState,
                            fallbackOriginal: originalImage,
                            coordinator: coordinator,
                            isSelected: isSelected,
                            isFavorited: true,
                            thumbSize: 54,
                            onTap: {
                                applyImmediateChange { st in
                                    st.presetRawValue = preset.rawValue
                                    st.filmIntensity = 1.0
                                    st.activeRecipeID = nil
                                    st.activeRecipeName = nil
                                }
                            },
                            onToggleFavorite: { onToggleFavoriteFilm(preset.rawValue) }
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 74)
    }

    private var inPlaceFilmIntensityView: some View {
        let title = editState.activeRecipeName ?? (FilmPreset(rawValue: editState.presetRawValue)?.cameraDisplayTag ?? "Màu phim")
        let canReset = abs(editState.filmIntensity - 1.0) > 0.01
        return VStack(spacing: 12) {
            HStack(spacing: 10) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) { isTuningFilmIntensity = false }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title.uppercased())
                        .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                        .tracking(0.5)
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .lineLimit(1)
                    Text("Cường độ màu phim")
                        .font(.system(size: 10.0, weight: .medium, design: .rounded))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }

                Spacer()

                Text("\(Int(round(editState.filmIntensity * 100)))%")
                    .font(.system(size: 12.0, weight: .semibold, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .monospacedDigit()

                if canReset {
                    resetChipButton {
                        applyImmediateChange { $0.filmIntensity = 1.0 }
                    }
                }
            }

            StudioPrecisionTickSlider(
                value: $editState.filmIntensity,
                in: 0.0...1.0,
                defaultValue: 1.0,
                step: 0.01,
                onDragChanged: { _ in
                    beginInteractiveDragIfNeeded()
                    onLiveChange()
                },
                onDragEnded: { commitInteractiveDrag() }
            )
        }
        .padding(.horizontal, 14)
    }

    // MARK: - TAB 2: CHỈNH (Apple Photos Real-iPhone Progress-Ring Dials + Scrolling Precision Ruler)
    private var activeSliderAdjustTool: PhotoToolKind {
        if let sel = selectedTool, sel != .hsl, sel != .curves, sel != .crop {
            return sel
        }
        return .brilliance
    }

    private var applePhotosUnifiedAdjustDeck: some View {
        let activeTool = activeSliderAdjustTool
        return VStack(spacing: 6) {
            // Row 1: Scrollable Apple-Photos-Style Circular Progress-Ring Dials (AI + All 16 Pro Tools)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 11) {
                        // AI Neural 3D-LUT Colorist Dial
                        applePhotosDialButton(
                            icon: .aiBalance,
                            label: "AI MÀU",
                            compactValue: editState.isAIEnhanced ? "\(Int(round(editState.aiEnhanceIntensity * 100)))" : nil,
                            progress: editState.isAIEnhanced ? editState.aiEnhanceIntensity : 0.0,
                            isSelected: isEditingAIDial,
                            isModified: editState.isAIEnhanced,
                            isAccentProgress: true,
                            isLoading: isAnalyzingAI
                        ) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if !editState.isAIEnhanced {
                                isEditingAIDial = true
                                selectedTool = nil
                                onToggleAIEnhance()
                            } else if !isEditingAIDial {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    isEditingAIDial = true
                                    selectedTool = nil
                                }
                            } else {
                                onToggleAIEnhance()
                            }
                            withAnimation(.easeInOut(duration: 0.18)) {
                                proxy.scrollTo("dial_ai", anchor: .center)
                            }
                        }
                        .id("dial_ai")

                        ForEach(PhotoToolKind.adjustCases) { kind in
                            let isSpecial = (kind == .hsl || kind == .curves)
                            let isSel = !isEditingAIDial && !isSpecial && (activeTool == kind)
                            let isMod = editState.tools.isActive(kind)
                            let prog = editState.tools.normalizedDialProgress(for: kind)
                            let compactVal: String? = (isSel && isMod && !isSpecial) ? compactDialValue(for: kind) : nil

                            applePhotosDialButton(
                                icon: kind.opticalIcon,
                                label: kind.localizedSubtitle.uppercased(),
                                compactValue: compactVal,
                                progress: prog,
                                isSelected: isSel,
                                isModified: isMod,
                                isAccentProgress: false,
                                isLoading: false
                            ) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    isEditingAIDial = false
                                    selectedTool = kind
                                }
                                if !isSpecial {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        proxy.scrollTo("dial_\(kind.rawValue)", anchor: .center)
                                    }
                                }
                            }
                            .id("dial_\(kind.rawValue)")
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .frame(height: 60)

            // Row 2: Active Parameter Title / Readout / Quick Reset (OR Inline Detail/AI Controls)
            if isEditingAIDial {
                HStack(spacing: 7) {
                    Text("AI CÂN MÀU")
                        .font(.system(size: 10.6, weight: .bold, design: .monospaced))
                        .tracking(0.45)
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    if let tag = aiEngineSummary, editState.isAIEnhanced {
                        Text(tag)
                            .font(.system(size: 9.2, weight: .semibold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(AlignTheme.studioElevated))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button(action: { onToggleAIEnhance() }) {
                        Text(editState.isAIEnhanced ? "BẬT" : "TẮT")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(editState.isAIEnhanced ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(editState.isAIEnhanced ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                            )
                    }
                    .buttonStyle(.plain)

                    Text("\(Int(round(editState.aiEnhanceIntensity * 100)))%")
                        .font(.system(size: 11.2, weight: .semibold, design: .monospaced))
                        .foregroundColor(editState.isAIEnhanced ? AlignTheme.studioInkPrimary : AlignTheme.studioInkTertiary)
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)

                    if editState.isAIEnhanced && abs(editState.aiEnhanceIntensity - 0.85) > 0.015 {
                        resetChipButton {
                            applyImmediateChange { $0.aiEnhanceIntensity = 0.85 }
                        }
                    }
                }
                .padding(.horizontal, 14)

                StudioPrecisionTickSlider(
                    value: $editState.aiEnhanceIntensity,
                    in: 0.0...1.0,
                    defaultValue: 0.85,
                    step: 0.01,
                    accentColor: AlignTheme.studioAccent,
                    onDragChanged: { _ in
                        beginInteractiveDragIfNeeded()
                        if !editState.isAIEnhanced {
                            onToggleAIEnhance()
                        } else {
                            onLiveChange()
                        }
                    },
                    onDragEnded: { commitInteractiveDrag() }
                )
                .padding(.horizontal, 14)
            } else if activeTool == .detail {
                let isMod = editState.tools.isActive(.detail)
                let activeReadout = activeDetailSubParam == .sharpness ? pct(editState.tools.sharpness) : pct(editState.tools.clarity)

                HStack(spacing: 6) {
                    ForEach(DetailSubParam.allCases) { sub in
                        let sel = activeDetailSubParam == sub
                        Button(sub.rawValue) {
                            activeDetailSubParam = sub
                        }
                        .font(.system(size: 10.5, weight: sel ? .bold : .medium, design: .rounded))
                        .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Text(activeReadout)
                        .font(.system(size: 11.2, weight: .semibold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .monospacedDigit()

                    if isMod {
                        resetChipButton {
                            applyImmediateChange { $0.tools.reset(.detail) }
                        }
                    }
                }
                .padding(.horizontal, 14)

                Group {
                    if activeDetailSubParam == .sharpness {
                        StudioPrecisionTickSlider(
                            value: $editState.tools.sharpness,
                            in: 0...1,
                            defaultValue: 0,
                            step: 0.01,
                            onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                            onDragEnded: { commitInteractiveDrag() }
                        )
                    } else {
                        StudioPrecisionTickSlider(
                            value: $editState.tools.clarity,
                            in: 0...1,
                            defaultValue: 0,
                            step: 0.01,
                            onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                            onDragEnded: { commitInteractiveDrag() }
                        )
                    }
                }
                .padding(.horizontal, 14)
            } else {
                let isMod = editState.tools.isActive(activeTool)
                HStack(spacing: 8) {
                    Text(activeTool.localizedSubtitle.uppercased())
                        .font(.system(size: 10.6, weight: .bold, design: .monospaced))
                        .tracking(0.45)
                        .foregroundColor(AlignTheme.studioInkPrimary)

                    Spacer()

                    Text(toolReadout(for: activeTool))
                        .font(.system(size: 11.2, weight: .semibold, design: .monospaced))
                        .foregroundColor(isMod ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                        .monospacedDigit()

                    if isMod {
                        resetChipButton {
                            applyImmediateChange { $0.tools.reset(activeTool) }
                        }
                    }
                }
                .padding(.horizontal, 14)

                toolSliderControl(for: activeTool)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 6)
    }

    private func applePhotosDialButton(
        icon: StudioOpticalIcon,
        label: String,
        compactValue: String?,
        progress: Double,
        isSelected: Bool,
        isModified: Bool,
        isAccentProgress: Bool,
        isLoading: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let clampedProg = max(-1.0, min(1.0, progress))
        let absProg = abs(clampedProg)
        let ringColor: Color = {
            if isAccentProgress && isModified { return AlignTheme.studioAccent }
            if clampedProg < -0.005 { return Color(red: 0.66, green: 0.80, blue: 0.96) }
            return isSelected ? AlignTheme.studioActivePillFill : Color.white.opacity(0.86)
        }()

        return Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.14) : AlignTheme.studioElevated)
                        .frame(width: 40, height: 40)

                    // Base hairline ring track
                    Circle()
                        .stroke(
                            isSelected ? Color.white.opacity(0.30) : AlignTheme.studioHairline,
                            lineWidth: isSelected ? 1.4 : 1.0
                        )
                        .frame(width: 40, height: 40)

                    // Apple-Photos-style live circular progress arc (clockwise for +, counter-clockwise for -)
                    if absProg > 0.005 {
                        Circle()
                            .trim(from: 0, to: CGFloat(absProg))
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .frame(width: 40, height: 40)
                            .rotationEffect(.degrees(-90))
                            .scaleEffect(x: clampedProg < 0 ? -1 : 1, y: 1)
                    }

                    if isLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.62)
                    } else if let textVal = compactValue {
                        Text(textVal)
                            .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                            .foregroundColor(AlignTheme.studioInkPrimary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else {
                        StudioOpticalIconView(
                            icon,
                            size: 18,
                            color: isSelected
                                ? AlignTheme.studioInkPrimary
                                : (isModified ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                        )
                    }
                }

                Text(label)
                    .font(.system(size: 8.2, weight: (isSelected || isModified) ? .bold : .medium, design: .monospaced))
                    .tracking(0.2)
                    .foregroundColor(isSelected ? AlignTheme.studioInkPrimary : (isModified ? AlignTheme.studioInkPrimary.opacity(0.86) : AlignTheme.studioInkSecondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
            }
            .frame(width: 54)
        }
        .buttonStyle(.plain)
    }

    private func compactDialValue(for kind: PhotoToolKind) -> String {
        switch kind {
        case .brilliance: return signedInt(editState.tools.brilliance * 100)
        case .exposure: return String(format: "%+.1f", editState.tools.exposureEV)
        case .highlights: return signedInt(editState.tools.highlights * 100)
        case .shadows: return signedInt(editState.tools.shadows * 100)
        case .contrast: return signedInt(editState.tools.contrast * 100)
        case .brightness: return signedInt(editState.tools.brightness * 100)
        case .blackPoint: return signedInt(editState.tools.blackPoint * 100)
        case .whites: return signedInt(editState.tools.whites * 100)
        case .saturation: return signedInt(editState.tools.saturation * 100)
        case .vibrance: return signedInt(editState.tools.vibrance * 100)
        case .warmth: return signedInt(editState.tools.warmth * 100)
        case .tint: return signedInt(editState.tools.tint * 100)
        case .detail:
            let v = activeDetailSubParam == .sharpness ? editState.tools.sharpness : editState.tools.clarity
            return "\(Int(round(v * 100)))"
        case .noiseReduction: return "\(Int(round(editState.tools.noiseReduction * 100)))"
        case .hsl, .curves, .crop: return ""
        }
    }

    @ViewBuilder
    private func toolSliderControl(for kind: PhotoToolKind) -> some View {
        switch kind {
        case .brilliance:
            StudioPrecisionTickSlider(value: $editState.tools.brilliance, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .exposure:
            StudioPrecisionTickSlider(value: $editState.tools.exposureEV, in: -2.0...2.0, defaultValue: 0, step: 0.02,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .highlights:
            StudioPrecisionTickSlider(value: $editState.tools.highlights, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .shadows:
            StudioPrecisionTickSlider(value: $editState.tools.shadows, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .contrast:
            StudioPrecisionTickSlider(value: $editState.tools.contrast, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .brightness:
            StudioPrecisionTickSlider(value: $editState.tools.brightness, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .blackPoint:
            StudioPrecisionTickSlider(value: $editState.tools.blackPoint, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .whites:
            StudioPrecisionTickSlider(value: $editState.tools.whites, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .saturation:
            StudioPrecisionTickSlider(value: $editState.tools.saturation, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .vibrance:
            StudioPrecisionTickSlider(value: $editState.tools.vibrance, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .warmth:
            StudioPrecisionTickSlider(value: $editState.tools.warmth, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .tint:
            StudioPrecisionTickSlider(value: $editState.tools.tint, in: -1.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .noiseReduction:
            StudioPrecisionTickSlider(value: $editState.tools.noiseReduction, in: 0.0...1.0, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .crop, .hsl, .curves, .detail:
            EmptyView()
        }
    }

    private var inPlaceHSLAdjuster: some View {
        let band = editState.tools.hsl[selectedHSLChannel]
        let rgb = selectedHSLChannel.swatchRGB
        let swatchColor = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        let activeVal: Double = {
            switch activeHSLSubAxis {
            case .hue: return band.hue
            case .saturation: return band.saturation
            case .luminance: return band.luminance
            }
        }()
        let activeBinding = Binding<Double>(
            get: {
                switch activeHSLSubAxis {
                case .hue: return editState.tools.hsl[selectedHSLChannel].hue
                case .saturation: return editState.tools.hsl[selectedHSLChannel].saturation
                case .luminance: return editState.tools.hsl[selectedHSLChannel].luminance
                }
            },
            set: { newVal in
                var b = editState.tools.hsl[selectedHSLChannel]
                switch activeHSLSubAxis {
                case .hue: b.hue = newVal
                case .saturation: b.saturation = newVal
                case .luminance: b.luminance = newVal
                }
                editState.tools.hsl[selectedHSLChannel] = b
            }
        )

        return VStack(spacing: 6) {
            // Row 1: Back + 8 Physical Color Spectrum Swatches + Reset Band
            HStack(spacing: 6) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedTool = nil }
                }

                HStack(spacing: 0) {
                    ForEach(PhotoHSLColorChannel.allCases) { ch in
                        let sel = selectedHSLChannel == ch
                        let edited = !editState.tools.hsl[ch].isIdentity
                        let c = ch.swatchRGB
                        Button(action: { selectedHSLChannel = ch }) {
                            VStack(spacing: 2) {
                                Circle()
                                    .fill(Color(red: c.0, green: c.1, blue: c.2))
                                    .frame(width: sel ? 20 : 16, height: sel ? 20 : 16)
                                    .overlay(
                                        Circle().stroke(Color.white, lineWidth: sel ? 2.0 : 0)
                                    )
                                Circle()
                                    .fill(edited ? AlignTheme.studioInkPrimary : Color.clear)
                                    .frame(width: 3.5, height: 3.5)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !band.isIdentity {
                    resetChipButton {
                        applyImmediateChange { $0.tools.hsl[selectedHSLChannel] = .zero }
                    }
                }
            }

            // Row 2: Inline H / S / L Selector + Value Readout
            HStack(spacing: 6) {
                ForEach(HSLSubAxis.allCases) { axis in
                    let sel = activeHSLSubAxis == axis
                    Button(axis.rawValue) {
                        activeHSLSubAxis = axis
                    }
                    .font(.system(size: 10.5, weight: sel ? .bold : .medium, design: .rounded))
                    .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("\(selectedHSLChannel.displayName) \(signedInt(activeVal * 100))")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .monospacedDigit()
            }

            // Row 3: Single Precision Slider (Zero 3x vertical stacking!)
            StudioPrecisionTickSlider(
                value: activeBinding,
                in: -1...1,
                defaultValue: 0,
                step: 0.02,
                accentColor: swatchColor,
                onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                onDragEnded: { commitInteractiveDrag() }
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var inPlaceCurvesAdjuster: some View {
        let canResetChannel = !editState.tools.curves[selectedCurveChannel].isIdentity
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedTool = nil }
                }

                ForEach(PhotoCurveChannel.allCases) { channel in
                    let selected = selectedCurveChannel == channel
                    let modified = !editState.tools.curves[channel].isIdentity
                    Button(action: { selectedCurveChannel = channel }) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(curveDotColor(for: channel))
                                .frame(width: 6, height: 6)
                            Text(channel.rawValue)
                                .font(.system(size: 10.5, weight: selected ? .bold : .medium, design: .monospaced))
                            if modified {
                                Circle()
                                    .fill(selected ? AlignTheme.studioActivePillInk : AlignTheme.studioAccent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .foregroundColor(selected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(selected ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if canResetChannel {
                    resetChipButton {
                        applyImmediateChange { $0.tools.curves[selectedCurveChannel] = .linear }
                    }
                }
            }

            PhotoCurvesEditorView(
                curves: $editState.tools.curves,
                selectedChannel: $selectedCurveChannel,
                histogram: histogram,
                onCurveChanged: {
                    beginInteractiveDragIfNeeded()
                    onLiveChange()
                },
                onCurveCommitted: { commitInteractiveDrag() }
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func curveDotColor(for channel: PhotoCurveChannel) -> Color {
        switch channel {
        case .rgb: return .white
        case .red: return Color(red: 0.96, green: 0.34, blue: 0.32)
        case .green: return Color(red: 0.30, green: 0.86, blue: 0.48)
        case .blue: return Color(red: 0.34, green: 0.64, blue: 1.00)
        }
    }

    // MARK: - TAB 3: HIỆU ỨNG (All 14 Optical & Analog Effects — In-Place Replacement)
    private var effectsIconStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(PhotoEffectKind.allCases) { kind in
                    studioCircleTile(
                        icon: kind.opticalIcon,
                        label: kind.localizedSubtitle.uppercased(),
                        isSelected: false,
                        isModified: editState.effects.isActive(kind)
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeSecondaryEffectParam = false
                            selectedEffect = kind
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private func inPlaceEffectAdjusterView(for kind: PhotoEffectKind) -> some View {
        switch kind {
        case .date:
            inPlaceDateStampAdjuster
        case .frame:
            inPlaceFrameAdjuster
        default:
            inPlaceSliderEffectAdjuster(for: kind)
        }
    }

    private func inPlaceSliderEffectAdjuster(for kind: PhotoEffectKind) -> some View {
        let isActive = editState.effects.isActive(kind)
        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedEffect = nil
                        activeSecondaryEffectParam = false
                    }
                }

                // Inline Title + Secondary Parameter Toggle OR Variant Menu (Zero vertical stacking!)
                effectHeaderAccessory(for: kind)

                Spacer(minLength: 4)

                Text(activeEffectDisplayReadout(for: kind))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .monospacedDigit()

                if isActive {
                    resetChipButton {
                        applyImmediateChange { $0.effects.reset(kind) }
                        activeSecondaryEffectParam = false
                    }
                }
            }

            effectPrimarySlider(for: kind)
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private func effectHeaderAccessory(for kind: PhotoEffectKind) -> some View {
        switch kind {
        case .grain:
            twoParamToggleHeader(primaryLabel: "Hạt phim", secondaryLabel: "Cỡ hạt", canUseSecondary: editState.effects.grain >= 0.01)
        case .vignette:
            twoParamToggleHeader(primaryLabel: "Tối góc", secondaryLabel: "Bán kính", canUseSecondary: editState.effects.vignette >= 0.01)
        case .bloom:
            twoParamToggleHeader(primaryLabel: "Tỏa sáng", secondaryLabel: "Độ lan", canUseSecondary: editState.effects.bloom >= 0.01)
        case .flare:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(PhotoFlareStyle.allCases) { style in
                        Button(style.displayName) {
                            applyImmediateChange {
                                $0.effects.flareStyle = style
                                if $0.effects.flare < 0.05 { $0.effects.flare = 0.55 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill(editState.effects.flareStyle.displayName)
                }
            }
        case .leak:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(0..<8, id: \.self) { idx in
                        Button("Mẫu lọt sáng \(idx + 1)") {
                            applyImmediateChange {
                                $0.effects.leakPattern = idx
                                if $0.effects.leak < 0.05 { $0.effects.leak = 0.55 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill("Mẫu \(editState.effects.leakPattern + 1)/8")
                }
                Button(action: {
                    applyImmediateChange {
                        $0.effects.leakPattern = ($0.effects.leakPattern + 1) % 8
                        if $0.effects.leak < 0.05 { $0.effects.leak = 0.55 }
                    }
                }) {
                    StudioOpticalIconView(.shuffle, size: 13.5, color: AlignTheme.studioInkPrimary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(AlignTheme.studioElevated))
                }
                .buttonStyle(.plain)
            }
        case .burn:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(PhotoBurnEdge.allCases) { edge in
                        Button(edge.displayName) {
                            applyImmediateChange {
                                $0.effects.burnEdge = edge
                                if $0.effects.burn < 0.05 { $0.effects.burn = 0.60 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill(editState.effects.burnEdge.displayName)
                }
            }
        case .dust:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(0..<5, id: \.self) { idx in
                        Button("Bụi phim \(idx + 1)") {
                            applyImmediateChange {
                                $0.effects.dustSeed = idx
                                if $0.effects.dust < 0.05 { $0.effects.dust = 0.50 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill("Bụi \(editState.effects.dustSeed + 1)/5")
                }
                Button(action: {
                    applyImmediateChange {
                        $0.effects.dustSeed = ($0.effects.dustSeed + 1) % 5
                        if $0.effects.dust < 0.05 { $0.effects.dust = 0.50 }
                    }
                }) {
                    StudioOpticalIconView(.shuffle, size: 13.5, color: AlignTheme.studioInkPrimary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(AlignTheme.studioElevated))
                }
                .buttonStyle(.plain)
            }
        case .prism:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(PhotoPrismAxis.allCases) { axis in
                        Button(axis.displayName) {
                            applyImmediateChange {
                                $0.effects.prismAxis = axis
                                if $0.effects.prism < 0.05 { $0.effects.prism = 0.55 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill(editState.effects.prismAxis.displayName)
                }
            }
        case .star:
            HStack(spacing: 6) {
                Text(kind.localizedSubtitle)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Menu {
                    ForEach(PhotoStarPoints.allCases) { pts in
                        Button(pts.displayName) {
                            applyImmediateChange {
                                $0.effects.starPoints = pts
                                if $0.effects.star < 0.05 { $0.effects.star = 0.55 }
                            }
                        }
                    }
                } label: {
                    compactVariantPill(editState.effects.starPoints.displayName)
                }
            }
        case .halation, .expired, .fade, .date, .frame:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(PhotoEffectKind.allCases) { item in
                        let sel = item == kind
                        let mod = editState.effects.isActive(item)
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                activeSecondaryEffectParam = false
                                selectedEffect = item
                            }
                        }) {
                            HStack(spacing: 4) {
                                Text(item.localizedSubtitle)
                                    .font(.system(size: 11.5, weight: sel ? .bold : .medium, design: .rounded))
                                    .foregroundColor(sel ? AlignTheme.studioInkPrimary : AlignTheme.studioInkSecondary)
                                if mod {
                                    Circle()
                                        .fill(AlignTheme.studioAccent)
                                        .frame(width: 4.5, height: 4.5)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func twoParamToggleHeader(primaryLabel: String, secondaryLabel: String, canUseSecondary: Bool) -> some View {
        HStack(spacing: 5) {
            Button(primaryLabel) {
                activeSecondaryEffectParam = false
            }
            .font(.system(size: 11.0, weight: !activeSecondaryEffectParam ? .bold : .medium, design: .rounded))
            .foregroundColor(!activeSecondaryEffectParam ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(!activeSecondaryEffectParam ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
            .buttonStyle(.plain)

            Button(secondaryLabel) {
                activeSecondaryEffectParam = true
            }
            .font(.system(size: 11.0, weight: activeSecondaryEffectParam ? .bold : .medium, design: .rounded))
            .foregroundColor(activeSecondaryEffectParam ? AlignTheme.studioActivePillInk : (canUseSecondary ? AlignTheme.studioInkSecondary : AlignTheme.studioInkTertiary))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(activeSecondaryEffectParam ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
            .buttonStyle(.plain)
            .disabled(!canUseSecondary)
        }
    }

    private func compactVariantPill(_ label: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.8, weight: .semibold, design: .rounded))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .bold))
                .opacity(0.65)
        }
        .foregroundColor(AlignTheme.studioInkPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(AlignTheme.studioElevated)
                .overlay(Capsule().stroke(AlignTheme.studioHairline, lineWidth: 0.7))
        )
    }

    @ViewBuilder
    private func effectPrimarySlider(for kind: PhotoEffectKind) -> some View {
        switch kind {
        case .grain:
            if activeSecondaryEffectParam {
                StudioPrecisionTickSlider(value: $editState.effects.grainSize, in: 0.6...2.2, defaultValue: 1.25, step: 0.05,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            } else {
                StudioPrecisionTickSlider(value: $editState.effects.grain, in: 0...1, defaultValue: 0, step: 0.01,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            }
        case .vignette:
            if activeSecondaryEffectParam {
                StudioPrecisionTickSlider(value: $editState.effects.vignetteRadius, in: 0.8...2.2, defaultValue: 1.45, step: 0.05,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            } else {
                StudioPrecisionTickSlider(value: $editState.effects.vignette, in: 0...1, defaultValue: 0, step: 0.01,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            }
        case .halation:
            StudioPrecisionTickSlider(value: $editState.effects.halation, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .bloom:
            if activeSecondaryEffectParam {
                StudioPrecisionTickSlider(value: $editState.effects.bloomRadius, in: 4...24, defaultValue: 12, step: 1,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            } else {
                StudioPrecisionTickSlider(value: $editState.effects.bloom, in: 0...1, defaultValue: 0, step: 0.01,
                                          onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                          onDragEnded: { commitInteractiveDrag() })
            }
        case .flare:
            StudioPrecisionTickSlider(value: $editState.effects.flare, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .leak:
            StudioPrecisionTickSlider(value: $editState.effects.leak, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .burn:
            StudioPrecisionTickSlider(value: $editState.effects.burn, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .expired:
            StudioPrecisionTickSlider(value: $editState.effects.expired, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .fade:
            StudioPrecisionTickSlider(value: $editState.effects.fade, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .dust:
            StudioPrecisionTickSlider(value: $editState.effects.dust, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .prism:
            StudioPrecisionTickSlider(value: $editState.effects.prism, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .star:
            StudioPrecisionTickSlider(value: $editState.effects.star, in: 0...1, defaultValue: 0, step: 0.01,
                                      onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                                      onDragEnded: { commitInteractiveDrag() })
        case .date, .frame:
            EmptyView()
        }
    }

    private var inPlaceDateStampAdjuster: some View {
        let isActive = editState.effects.isActive(.date)
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedEffect = nil }
                }
                Text("NGÀY GIỜ")
                    .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundColor(AlignTheme.studioInkPrimary)
                Spacer()
                if isActive {
                    resetChipButton {
                        applyImmediateChange { $0.effects.reset(.date) }
                    }
                }
            }

            HStack(spacing: 7) {
                ForEach(PhotoDateStampMode.allCases) { mode in
                    let sel = editState.effects.dateStamp == mode
                    Button(action: {
                        applyImmediateChange { $0.effects.dateStamp = mode }
                    }) {
                        VStack(spacing: 2.5) {
                            Text(mode == .off ? "TẮT" : (mode == .retroLED ? "'26 11 28" : "11 28 '26"))
                                .font(.system(size: 9.0, weight: .bold, design: .monospaced))
                                .foregroundColor(
                                    mode == .off
                                        ? (sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                        : Color(red: 0.94, green: 0.44, blue: 0.18)
                                )
                            Text(mode.displayName)
                                .font(.system(size: 10.0, weight: sel ? .bold : .medium, design: .rounded))
                                .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
    }

    private var inPlaceFrameAdjuster: some View {
        let isActive = editState.effects.isActive(.frame)
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                backChipButton {
                    withAnimation(.easeInOut(duration: 0.16)) { selectedEffect = nil }
                }
                Text("KHUNG ẢNH")
                    .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundColor(AlignTheme.studioInkPrimary)

                if editState.effects.frameStyle.usesMasterWatermark {
                    Menu {
                        ForEach(PhotoFrameLogoOption.allCases) { logo in
                            Button(logo.displayName) {
                                applyImmediateChange { $0.effects.frameLogo = logo }
                            }
                        }
                    } label: {
                        compactVariantPill("Logo: \(editState.effects.frameLogo.displayName)")
                    }
                }

                Spacer()

                if isActive {
                    resetChipButton {
                        applyImmediateChange { $0.effects.reset(.frame) }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(PhotoFrameStyle.allCases) { style in
                        let sel = editState.effects.frameStyle == style
                        Button(style.displayName) {
                            applyImmediateChange { $0.effects.frameStyle = style }
                        }
                        .font(.system(size: 11.2, weight: sel ? .bold : .medium, design: .rounded))
                        .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.85))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8.5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated)
                        )
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
    }

    // MARK: - TAB 4: CẮT (Dedicated Crop Tab — Freeform + Locked Ratios + Rect-Preserving Rotate/Flip)
    private var cropAspectStatusLabel: String {
        if editState.tools.crop.aspectRatio == .original {
            return editState.tools.crop.lockOriginalAspect ? "GỐC" : "TỰ DO"
        }
        return editState.tools.crop.aspectRatio.rawValue
    }

    private var cropLevelOneStrip: some View {
        let ratioModified = editState.tools.crop.aspectRatio != .original
            || editState.tools.crop.lockOriginalAspect
            || editState.tools.crop.normalizedRect != CGRect(x: 0, y: 0, width: 1, height: 1)
        let angleModified = abs(editState.tools.crop.straightenDegrees) > 0.1
        let rotModified = editState.tools.crop.quarterTurns != 0
        let flipModified = editState.tools.crop.flipHorizontal

        return HStack(spacing: 0) {
            studioCircleTile(
                icon: .aspectRatio,
                label: ratioModified ? cropAspectStatusLabel : "TỶ LỆ",
                isModified: ratioModified
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { selectedCropSubTool = .aspectRatio }
            }
            .frame(maxWidth: .infinity)

            studioCircleTile(
                icon: .straighten,
                label: angleModified ? String(format: "%+.1f°", editState.tools.crop.straightenDegrees) : "CÂN GÓC",
                isModified: angleModified
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { selectedCropSubTool = .straighten }
            }
            .frame(maxWidth: .infinity)

            studioCircleTile(
                icon: .rotate90,
                label: rotModified ? "\(editState.tools.crop.quarterTurns * 90)°" : "XOAY 90°",
                isModified: rotModified
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                applyImmediateChange { st in
                    st.tools.crop.quarterTurns = (st.tools.crop.quarterTurns + 1) % 4
                    st.tools.crop.normalizedRect = PhotoCropGeometry.rotateNormalizedRectClockwise90(st.tools.crop.normalizedRect)
                }
            }
            .frame(maxWidth: .infinity)

            studioCircleTile(
                icon: .flipHorizontal,
                label: "LẬT NGANG",
                isSelected: flipModified,
                isModified: flipModified
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                applyImmediateChange { st in
                    st.tools.crop.flipHorizontal.toggle()
                    st.tools.crop.normalizedRect = PhotoCropGeometry.flipNormalizedRectHorizontal(st.tools.crop.normalizedRect)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func inPlaceCropSubToolView(for sub: PhotoCropSubTool) -> some View {
        switch sub {
        case .aspectRatio:
            let orientedRaw = PhotoCropGeometry.orientedDimensions(
                rawSize: CGSize(width: originalImage.width, height: originalImage.height),
                quarterTurns: editState.tools.crop.quarterTurns
            )
            let isFreeSelected = editState.tools.crop.aspectRatio == .original && !editState.tools.crop.lockOriginalAspect
            let isOriginalLockSelected = editState.tools.crop.aspectRatio == .original && editState.tools.crop.lockOriginalAspect

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    backChipButton {
                        withAnimation(.easeInOut(duration: 0.16)) { selectedCropSubTool = nil }
                    }
                    Text("TỶ LỆ KHUNG")
                        .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                        .tracking(0.5)
                        .foregroundColor(AlignTheme.studioInkPrimary)
                    Spacer()
                    Text(cropAspectStatusLabel)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        // 1. Freeform (unlocks aspect ratio so user can resize/shrink/move ANY direction)
                        Button("Tự do") {
                            UISelectionFeedbackGenerator().selectionChanged()
                            applyImmediateChange { st in
                                st.tools.crop.aspectRatio = .original
                                st.tools.crop.lockOriginalAspect = false
                            }
                        }
                        .font(.system(size: 11.2, weight: isFreeSelected ? .bold : .medium, design: .monospaced))
                        .foregroundColor(isFreeSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.84))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(isFreeSelected ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                        .buttonStyle(.plain)

                        // 2. Original Aspect Locked (preserves camera aspect ratio smoothly)
                        Button("Gốc") {
                            UISelectionFeedbackGenerator().selectionChanged()
                            applyImmediateChange { st in
                                st.tools.crop.aspectRatio = .original
                                st.tools.crop.lockOriginalAspect = true
                                let origRatio = Double(max(1, orientedRaw.width)) / Double(max(1, orientedRaw.height))
                                st.tools.crop.normalizedRect = PhotoCropState.centeredNormalizedRect(
                                    for: origRatio,
                                    imageWidth: Double(max(1, orientedRaw.width)),
                                    imageHeight: Double(max(1, orientedRaw.height))
                                )
                            }
                        }
                        .font(.system(size: 11.2, weight: isOriginalLockSelected ? .bold : .medium, design: .monospaced))
                        .foregroundColor(isOriginalLockSelected ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.84))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(isOriginalLockSelected ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                        .buttonStyle(.plain)

                        // 3. Fixed Cinema / Portrait / Square Ratios
                        ForEach(PhotoCropAspectRatio.allCases.filter { $0 != .original }) { ratio in
                            let sel = editState.tools.crop.aspectRatio == ratio
                            Button(ratio.rawValue) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                applyImmediateChange { st in
                                    st.tools.crop.aspectRatio = ratio
                                    st.tools.crop.lockOriginalAspect = false
                                    if let num = ratio.numericRatio {
                                        st.tools.crop.normalizedRect = PhotoCropState.centeredNormalizedRect(
                                            for: num,
                                            imageWidth: Double(max(1, orientedRaw.width)),
                                            imageHeight: Double(max(1, orientedRaw.height))
                                        )
                                    }
                                }
                            }
                            .font(.system(size: 11.2, weight: sel ? .bold : .medium, design: .monospaced))
                            .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkPrimary.opacity(0.84))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)

        case .straighten:
            let canReset = abs(editState.tools.crop.straightenDegrees) > 0.1
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    backChipButton {
                        withAnimation(.easeInOut(duration: 0.16)) { selectedCropSubTool = nil }
                    }
                    Text("CÂN THẲNG GÓC")
                        .font(.system(size: 11.0, weight: .bold, design: .monospaced))
                        .tracking(0.5)
                        .foregroundColor(AlignTheme.studioInkPrimary)
                    Spacer()
                    Text(String(format: "%+.1f°", editState.tools.crop.straightenDegrees))
                        .font(.system(size: 12.0, weight: .semibold, design: .monospaced))
                        .foregroundColor(AlignTheme.studioInkPrimary)
                        .monospacedDigit()
                    if canReset {
                        resetChipButton {
                            applyImmediateChange { $0.tools.crop.straightenDegrees = 0.0 }
                        }
                    }
                }

                StudioPrecisionTickSlider(
                    value: $editState.tools.crop.straightenDegrees,
                    in: -45.0...45.0,
                    defaultValue: 0.0,
                    step: 0.5,
                    onDragChanged: { _ in beginInteractiveDragIfNeeded(); onLiveChange() },
                    onDragEnded: { commitInteractiveDrag() }
                )
            }
            .padding(.horizontal, 14)

        case .rotate90, .flipHorizontal:
            cropLevelOneStrip
        }
    }

    // MARK: - Formatting & Readout Helpers
    private func pct(_ val: Double) -> String { "\(Int(round(val * 100)))%" }
    private func signedInt(_ val: Double) -> String {
        let i = Int(round(val))
        return i > 0 ? "+\(i)" : "\(i)"
    }

    private func activeEffectDisplayReadout(for kind: PhotoEffectKind) -> String {
        switch kind {
        case .grain:
            return activeSecondaryEffectParam ? String(format: "%.1fx", editState.effects.grainSize) : pct(editState.effects.grain)
        case .vignette:
            return activeSecondaryEffectParam ? String(format: "%.2f", editState.effects.vignetteRadius) : pct(editState.effects.vignette)
        case .halation: return pct(editState.effects.halation)
        case .bloom:
            return activeSecondaryEffectParam ? "\(Int(round(editState.effects.bloomRadius)))" : pct(editState.effects.bloom)
        case .flare: return pct(editState.effects.flare)
        case .leak: return pct(editState.effects.leak)
        case .burn: return pct(editState.effects.burn)
        case .expired: return pct(editState.effects.expired)
        case .fade: return pct(editState.effects.fade)
        case .dust: return pct(editState.effects.dust)
        case .prism: return pct(editState.effects.prism)
        case .star: return pct(editState.effects.star)
        case .date: return editState.effects.dateStamp.displayName
        case .frame: return editState.effects.frameStyle.displayName
        }
    }

    private func toolReadout(for kind: PhotoToolKind) -> String {
        switch kind {
        case .crop: return cropAspectStatusLabel
        case .brilliance: return signedInt(editState.tools.brilliance * 100)
        case .exposure: return String(format: "%+.2f EV", editState.tools.exposureEV)
        case .highlights: return signedInt(editState.tools.highlights * 100)
        case .shadows: return signedInt(editState.tools.shadows * 100)
        case .contrast: return signedInt(editState.tools.contrast * 100)
        case .brightness: return signedInt(editState.tools.brightness * 100)
        case .blackPoint: return signedInt(editState.tools.blackPoint * 100)
        case .whites: return signedInt(editState.tools.whites * 100)
        case .saturation: return signedInt(editState.tools.saturation * 100)
        case .vibrance: return signedInt(editState.tools.vibrance * 100)
        case .warmth: return signedInt(editState.tools.warmth * 100)
        case .tint: return signedInt(editState.tools.tint * 100)
        case .detail: return pct(max(editState.tools.sharpness, editState.tools.clarity))
        case .noiseReduction: return pct(editState.tools.noiseReduction)
        case .hsl: return selectedHSLChannel.displayName
        case .curves: return selectedCurveChannel.rawValue
        }
    }
}

// MARK: - Full Looks & Recipes Grid Browser Sheet ("TẤT CẢ")
public struct PhotoDarkroomCatalogSheetView: View {
    @Environment(\.dismiss) private var dismiss

    public let initialSubTab: PhotoLooksSubTab
    public let currentEditState: PhotoDarkroomEditState
    public let originalImage: CGImage
    public let coordinator: PhotoDarkroomSessionCoordinator
    public let customRecipes: [PhotoDarkroomRecipe]
    public let favoriteFilmRawValues: Set<String>
    public let favoriteRecipeIDs: Set<String>
    public let onSelectFilm: (FilmPreset) -> Void
    public let onSelectRecipe: (PhotoDarkroomRecipe) -> Void
    public let onToggleFavoriteFilm: (String) -> Void
    public let onToggleFavoriteRecipe: (String) -> Void

    @State private var browseRecipes: Bool
    @State private var selectedCategory: FilmPresetCategory = .trending

    public init(
        initialSubTab: PhotoLooksSubTab,
        currentEditState: PhotoDarkroomEditState,
        originalImage: CGImage,
        coordinator: PhotoDarkroomSessionCoordinator,
        customRecipes: [PhotoDarkroomRecipe],
        favoriteFilmRawValues: Set<String>,
        favoriteRecipeIDs: Set<String>,
        onSelectFilm: @escaping (FilmPreset) -> Void,
        onSelectRecipe: @escaping (PhotoDarkroomRecipe) -> Void,
        onToggleFavoriteFilm: @escaping (String) -> Void,
        onToggleFavoriteRecipe: @escaping (String) -> Void
    ) {
        self.initialSubTab = initialSubTab
        self.currentEditState = currentEditState
        self.originalImage = originalImage
        self.coordinator = coordinator
        self.customRecipes = customRecipes
        self.favoriteFilmRawValues = favoriteFilmRawValues
        self.favoriteRecipeIDs = favoriteRecipeIDs
        self.onSelectFilm = onSelectFilm
        self.onSelectRecipe = onSelectRecipe
        self.onToggleFavoriteFilm = onToggleFavoriteFilm
        self.onToggleFavoriteRecipe = onToggleFavoriteRecipe
        _browseRecipes = State(initialValue: initialSubTab == .recipes || initialSubTab == .mine)
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("", selection: $browseRecipes) {
                    Text("Phim màu").tag(false)
                    Text("Công thức").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                if !browseRecipes {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(FilmPresetCategory.allCases) { cat in
                                let sel = selectedCategory == cat
                                Button(cat.displayName) { selectedCategory = cat }
                                    .font(.system(size: 11.5, weight: sel ? .bold : .medium, design: .rounded))
                                    .foregroundColor(sel ? AlignTheme.studioActivePillInk : AlignTheme.studioInkSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(sel ? AlignTheme.studioActivePillFill : AlignTheme.studioElevated))
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        if browseRecipes {
                            ForEach(customRecipes + PhotoDarkroomRecipe.builtInRecipes) { recipe in
                                PhotoDarkroomLiveThumbCard(
                                    title: recipe.name,
                                    badge: recipe.isBuiltIn ? nil : "ME",
                                    cacheKey: "cat_recipe_\(recipe.id)",
                                    previewState: PhotoDarkroomEditState(
                                        presetRawValue: recipe.presetRawValue,
                                        filmIntensity: recipe.filmIntensity,
                                        effects: recipe.effects,
                                        tools: recipe.tools
                                    ),
                                    fallbackOriginal: originalImage,
                                    coordinator: coordinator,
                                    isSelected: currentEditState.activeRecipeID == recipe.id,
                                    isFavorited: favoriteRecipeIDs.contains(recipe.id),
                                    thumbSize: 64,
                                    onTap: {
                                        onSelectRecipe(recipe)
                                        dismiss()
                                    },
                                    onToggleFavorite: { onToggleFavoriteRecipe(recipe.id) }
                                )
                            }
                        } else {
                            ForEach(selectedCategory.presets) { preset in
                                PhotoDarkroomLiveThumbCard(
                                    title: preset.cameraDisplayTag,
                                    badge: preset.deviceBadge,
                                    cacheKey: "cat_film_\(preset.rawValue)",
                                    previewState: PhotoDarkroomEditState(presetRawValue: preset.rawValue, filmIntensity: 1.0),
                                    fallbackOriginal: originalImage,
                                    coordinator: coordinator,
                                    isSelected: currentEditState.activeRecipeID == nil && currentEditState.presetRawValue == preset.rawValue,
                                    isFavorited: favoriteFilmRawValues.contains(preset.rawValue),
                                    thumbSize: 64,
                                    onTap: {
                                        onSelectFilm(preset)
                                        dismiss()
                                    },
                                    onToggleFavorite: { onToggleFavoriteFilm(preset.rawValue) }
                                )
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .padding(.top, 8)
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle(browseRecipes ? "Tất cả Công thức" : "Tất cả Màu phim")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Button("Đóng") { dismiss() }
                        .foregroundColor(AlignTheme.studioInkPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Save Custom Recipe Prompt Sheet ("+ TẠO CÔNG THỨC MỚI")
public struct PhotoSaveRecipeSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recipeName: String = ""
    public let activePresetName: String
    public let onSave: (String) -> Void

    public init(activePresetName: String, onSave: @escaping (String) -> Void) {
        self.activePresetName = activePresetName
        self.onSave = onSave
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Lưu toàn bộ màu phim (\(activePresetName)), hiệu ứng và thông số chỉnh hiện tại thành công thức riêng để áp dụng nhanh cho các ảnh sau.")
                    .font(.system(size: 13, weight: .regular, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkSecondary)

                TextField("Tên công thức (vd: Nắng Chiều Sài Gòn)", text: $recipeName)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundColor(AlignTheme.studioInkPrimary)
                    .padding(13)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AlignTheme.studioElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(AlignTheme.studioHairline, lineWidth: 0.8)
                            )
                    )

                Button(action: {
                    let trimmed = recipeName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalName = trimmed.isEmpty ? "CÔNG THỨC MỚI" : trimmed
                    onSave(finalName)
                    dismiss()
                }) {
                    Text("Lưu công thức")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(AlignTheme.studioAccentInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(AlignTheme.studioAccent))
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(20)
            .background(AlignTheme.studioCanvas.ignoresSafeArea())
            .navigationTitle("Tạo Công thức mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatibleTopBarLeading) {
                    Button("Hủy") { dismiss() }
                        .foregroundColor(AlignTheme.studioInkSecondary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
