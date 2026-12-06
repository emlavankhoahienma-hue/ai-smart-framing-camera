//
//  AlignStudioIcons.swift
//  AISmartFramingCamera
//
//  Bespoke 1.5pt monoline optical vector icon set & sleek native toggle style.
//  Zero chunky filled legacy icons, zero rainbow tinting, uniform optical weight.
//

import SwiftUI
import UIKit

// MARK: - Unified Clean Toggle Style (Matte Carbon Track + Crisp Bright Thumb)
public struct AlignCleanToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(configuration.isOn ? Color.white.opacity(0.24) : Color.white.opacity(0.11))
                    .frame(width: 46, height: 26)

                Circle()
                    .fill(configuration.isOn ? Color(red: 0.96, green: 0.95, blue: 0.80) : Color.white.opacity(0.42))
                    .frame(width: 20, height: 20)
                    .padding(3)
                    .shadow(color: Color.black.opacity(0.26), radius: 1.5, y: 0.5)
            }
            .frame(minWidth: 48, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "Đang bật" : "Đang tắt")
    }
}

// MARK: - Shared Thin-Line Stroke Helper
private func alignStrokeStyle(_ width: CGFloat = 1.5) -> StrokeStyle {
    StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
}

// MARK: - 1. Control Drawer Optical Vector Icons (24x24pt Optical Grid)

/// Aspect ratio corner brackets with live ratio text centered inside (e.g. 4:3, 3:4, 16:9, 1:1)
public struct AlignRatioIcon: View {
    let label: String
    let color: Color

    public init(label: String, color: Color = .white) {
        self.label = label
        self.color = color
    }

    public var body: some View {
        ZStack {
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let pad: CGFloat = 1.5
                let r: CGFloat = 4.0
                let leg: CGFloat = 5.5

                var p = Path()
                // Top-left
                p.move(to: CGPoint(x: pad, y: pad + leg))
                p.addLine(to: CGPoint(x: pad, y: pad + r))
                p.addQuadCurve(to: CGPoint(x: pad + r, y: pad), control: CGPoint(x: pad, y: pad))
                p.addLine(to: CGPoint(x: pad + leg, y: pad))
                // Top-right
                p.move(to: CGPoint(x: w - pad - leg, y: pad))
                p.addLine(to: CGPoint(x: w - pad - r, y: pad))
                p.addQuadCurve(to: CGPoint(x: w - pad, y: pad + r), control: CGPoint(x: w - pad, y: pad))
                p.addLine(to: CGPoint(x: w - pad, y: pad + leg))
                // Bottom-right
                p.move(to: CGPoint(x: w - pad, y: h - pad - leg))
                p.addLine(to: CGPoint(x: w - pad, y: h - pad - r))
                p.addQuadCurve(to: CGPoint(x: w - pad - r, y: h - pad), control: CGPoint(x: w - pad, y: h - pad))
                p.addLine(to: CGPoint(x: w - pad - leg, y: h - pad))
                // Bottom-left
                p.move(to: CGPoint(x: pad + leg, y: h - pad))
                p.addLine(to: CGPoint(x: pad + r, y: h - pad))
                p.addQuadCurve(to: CGPoint(x: pad, y: h - pad - r), control: CGPoint(x: pad, y: h - pad))
                p.addLine(to: CGPoint(x: pad, y: h - pad - leg))

                ctx.stroke(p, with: .color(color), style: alignStrokeStyle(1.45))
            }

            Text(label)
                .font(.system(size: label.count >= 4 ? 7.8 : 8.8, weight: .semibold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist thin-line stopwatch timer icon
public struct AlignTimerIcon: View {
    let seconds: Int
    let color: Color

    public init(seconds: Int, color: Color = .white) {
        self.seconds = seconds
        self.color = color
    }

    public var body: some View {
        ZStack {
            Canvas { ctx, size in
                let cx = size.width * 0.5
                let cy = size.height * 0.56
                let r: CGFloat = 8.4

                var p = Path()
                // Top crown bar & stem
                p.move(to: CGPoint(x: cx - 3.2, y: 2.2))
                p.addLine(to: CGPoint(x: cx + 3.2, y: 2.2))
                p.move(to: CGPoint(x: cx, y: 2.2))
                p.addLine(to: CGPoint(x: cx, y: cy - r))
                // Small angled pusher
                p.move(to: CGPoint(x: cx + r * 0.66, y: cy - r * 0.66))
                p.addLine(to: CGPoint(x: cx + r * 0.88, y: cy - r * 0.88))
                // Main dial circle
                p.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

                if seconds == 0 {
                    // Clean watch hand
                    p.move(to: CGPoint(x: cx, y: cy))
                    p.addLine(to: CGPoint(x: cx + 3.4, y: cy - 3.4))
                }
                ctx.stroke(p, with: .color(color), style: alignStrokeStyle(1.45))
            }

            if seconds > 0 {
                Text("\(seconds)s")
                    .font(.system(size: 8.2, weight: .bold, design: .rounded))
                    .foregroundColor(color)
                    .offset(y: 1.5)
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist thin-line 3x3 framing grid with clean diagonal slash when OFF
public struct AlignGridIcon: View {
    let isOn: Bool
    let color: Color

    public init(isOn: Bool, color: Color = .white) {
        self.isOn = isOn
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let inset: CGFloat = 3.2
            let t1 = inset + (w - inset * 2) * 0.33
            let t2 = inset + (w - inset * 2) * 0.67

            var grid = Path()
            grid.move(to: CGPoint(x: t1, y: inset))
            grid.addLine(to: CGPoint(x: t1, y: h - inset))
            grid.move(to: CGPoint(x: t2, y: inset))
            grid.addLine(to: CGPoint(x: t2, y: h - inset))
            grid.move(to: CGPoint(x: inset, y: t1))
            grid.addLine(to: CGPoint(x: w - inset, y: t1))
            grid.move(to: CGPoint(x: inset, y: t2))
            grid.addLine(to: CGPoint(x: w - inset, y: t2))

            ctx.stroke(grid, with: .color(color.opacity(isOn ? 1.0 : 0.72)), style: alignStrokeStyle(1.45))

            if !isOn {
                var slash = Path()
                slash.move(to: CGPoint(x: 3.0, y: 3.0))
                slash.addLine(to: CGPoint(x: w - 3.0, y: h - 3.0))
                ctx.stroke(slash, with: .color(Color(red: 0.12, green: 0.12, blue: 0.13)), style: alignStrokeStyle(3.4))
                ctx.stroke(slash, with: .color(color), style: alignStrokeStyle(1.5))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist overlapping 3-circle color filter / film lens mark
public struct AlignFilmLookIcon: View {
    let isOn: Bool
    let color: Color

    public init(isOn: Bool, color: Color = .white) {
        self.isOn = isOn
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.53
            let r: CGFloat = 5.4
            let d: CGFloat = 3.6
            let centers = [
                CGPoint(x: cx, y: cy - d),
                CGPoint(x: cx - d * 0.92, y: cy + d * 0.62),
                CGPoint(x: cx + d * 0.92, y: cy + d * 0.62)
            ]

            for c in centers {
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                ctx.stroke(circle, with: .color(color), style: alignStrokeStyle(1.4))
            }
            if isOn {
                let core = Path(ellipseIn: CGRect(x: cx - 1.8, y: cy - 1.8, width: 3.6, height: 3.6))
                ctx.fill(core, with: .color(color))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist rounded rectangular optical badge (DNG, HEIF, JPEG, 4K, 1080, HEVC, H264)
public struct AlignFormatBadgeIcon: View {
    let label: String
    let color: Color

    public init(label: String, color: Color = .white) {
        self.label = label
        self.color = color
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .stroke(color, style: alignStrokeStyle(1.45))
                .frame(width: 22.5, height: 17.5)

            Text(label)
                .font(.system(size: label.count >= 4 ? 6.8 : 8.0, weight: .bold, design: .rounded))
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist circular horizon level lock icon (slashed when OFF)
public struct AlignHorizonLockIcon: View {
    let isOn: Bool
    let color: Color

    public init(isOn: Bool, color: Color = .white) {
        self.isOn = isOn
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let outerR: CGFloat = 7.4
            let innerR: CGFloat = 2.6

            var p = Path()
            p.addEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))
            p.addEllipse(in: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))
            // Left & right horizon wings
            p.move(to: CGPoint(x: 1.5, y: cy))
            p.addLine(to: CGPoint(x: cx - innerR, y: cy))
            p.move(to: CGPoint(x: cx + innerR, y: cy))
            p.addLine(to: CGPoint(x: size.width - 1.5, y: cy))

            ctx.stroke(p, with: .color(color.opacity(isOn ? 1.0 : 0.72)), style: alignStrokeStyle(1.45))

            if !isOn {
                var slash = Path()
                slash.move(to: CGPoint(x: 3.2, y: 3.2))
                slash.addLine(to: CGPoint(x: size.width - 3.2, y: size.height - 3.2))
                ctx.stroke(slash, with: .color(Color(red: 0.12, green: 0.12, blue: 0.13)), style: alignStrokeStyle(3.4))
                ctx.stroke(slash, with: .color(color), style: alignStrokeStyle(1.5))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist Dual Camera Picture-in-Picture icon
public struct AlignDualCamIcon: View {
    let isOn: Bool
    let color: Color

    public init(isOn: Bool, color: Color = .white) {
        self.isOn = isOn
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let outer = CGRect(x: 2.2, y: 4.2, width: size.width - 4.4, height: size.height - 8.4)
            let pip = CGRect(x: size.width - 10.2, y: 6.8, width: 5.8, height: 6.4)

            ctx.stroke(Path(roundedRect: outer, cornerRadius: 4.0), with: .color(color), style: alignStrokeStyle(1.45))
            if isOn {
                ctx.fill(Path(roundedRect: pip, cornerRadius: 1.8), with: .color(color))
            } else {
                ctx.stroke(Path(roundedRect: pip, cornerRadius: 1.8), with: .color(color.opacity(0.85)), style: alignStrokeStyle(1.3))
            }
        }
        .frame(width: 24, height: 24)
    }
}

/// Minimalist thin-line hexagonal nut Settings icon (matching modern camera drawer style)
public struct AlignSettingsHexIcon: View {
    let color: Color

    public init(color: Color = .white) {
        self.color = color
    }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let r: CGFloat = 9.0

            var hex = Path()
            for i in 0..<6 {
                let angle = CGFloat(i) * (.pi / 3.0) - (.pi / 6.0)
                let pt = CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
                if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
            }
            hex.closeSubpath()

            let innerR: CGFloat = 3.0
            let hole = Path(ellipseIn: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))

            ctx.stroke(hex, with: .color(color), style: alignStrokeStyle(1.45))
            ctx.stroke(hole, with: .color(color), style: alignStrokeStyle(1.45))
        }
        .frame(width: 24, height: 24)
    }
}

// MARK: - 2. Settings Flat Row Floating Thin-Line Icons (20x20pt Pure Monoline)

public struct AlignSaveOriginalIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let frame = CGRect(x: 2.0, y: 2.8, width: size.width - 4.0, height: size.height - 5.6)
            ctx.stroke(Path(roundedRect: frame, cornerRadius: 3.0), with: .color(color), style: alignStrokeStyle(1.4))

            var peaks = Path()
            peaks.move(to: CGPoint(x: 2.5, y: size.height - 5.2))
            peaks.addLine(to: CGPoint(x: 7.4, y: 9.8))
            peaks.addLine(to: CGPoint(x: 11.2, y: 13.4))
            peaks.addLine(to: CGPoint(x: 13.8, y: 10.8))
            peaks.addLine(to: CGPoint(x: size.width - 2.4, y: size.height - 5.2))
            ctx.stroke(peaks, with: .color(color), style: alignStrokeStyle(1.35))

            let sun = Path(ellipseIn: CGRect(x: 12.6, y: 5.5, width: 2.4, height: 2.4))
            ctx.fill(sun, with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignOpticalSharpenIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let r: CGFloat = 7.4

            // Clean optical prism diamond (1.4pt monoline, zero AI sparkle cliché)
            var diamond = Path()
            diamond.move(to: CGPoint(x: cx, y: cy - r))
            diamond.addLine(to: CGPoint(x: cx + r, y: cy))
            diamond.addLine(to: CGPoint(x: cx, y: cy + r))
            diamond.addLine(to: CGPoint(x: cx - r, y: cy))
            diamond.closeSubpath()
            ctx.stroke(diamond, with: .color(color), style: alignStrokeStyle(1.4))

            // Fine optical focus ticks & center crisp point
            let inner: CGFloat = 3.0
            var cross = Path()
            cross.move(to: CGPoint(x: cx, y: cy - inner))
            cross.addLine(to: CGPoint(x: cx, y: cy + inner))
            cross.move(to: CGPoint(x: cx - inner, y: cy))
            cross.addLine(to: CGPoint(x: cx + inner, y: cy))
            ctx.stroke(cross, with: .color(color), style: alignStrokeStyle(1.25))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignSubjectBoxIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let pad: CGFloat = 2.2
            let w = size.width
            let h = size.height
            let leg: CGFloat = 4.6
            let r: CGFloat = 2.6

            var p = Path()
            // Top-left
            p.move(to: CGPoint(x: pad, y: pad + leg))
            p.addLine(to: CGPoint(x: pad, y: pad + r))
            p.addQuadCurve(to: CGPoint(x: pad + r, y: pad), control: CGPoint(x: pad, y: pad))
            p.addLine(to: CGPoint(x: pad + leg, y: pad))
            // Top-right
            p.move(to: CGPoint(x: w - pad - leg, y: pad))
            p.addLine(to: CGPoint(x: w - pad - r, y: pad))
            p.addQuadCurve(to: CGPoint(x: w - pad, y: pad + r), control: CGPoint(x: w - pad, y: pad))
            p.addLine(to: CGPoint(x: w - pad, y: pad + leg))
            // Bottom-right
            p.move(to: CGPoint(x: w - pad, y: h - pad - leg))
            p.addLine(to: CGPoint(x: w - pad, y: h - pad - r))
            p.addQuadCurve(to: CGPoint(x: w - pad - r, y: h - pad), control: CGPoint(x: w - pad, y: h - pad))
            p.addLine(to: CGPoint(x: w - pad - leg, y: h - pad))
            // Bottom-left
            p.move(to: CGPoint(x: pad + leg, y: h - pad))
            p.addLine(to: CGPoint(x: pad + r, y: h - pad))
            p.addQuadCurve(to: CGPoint(x: pad, y: h - pad - r), control: CGPoint(x: pad, y: h - pad))
            p.addLine(to: CGPoint(x: pad, y: h - pad - leg))

            ctx.stroke(p, with: .color(color), style: alignStrokeStyle(1.4))
            let dot = Path(ellipseIn: CGRect(x: w * 0.5 - 1.8, y: h * 0.5 - 1.8, width: 3.6, height: 3.6))
            ctx.fill(dot, with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignMasterFrameIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let outer = CGRect(x: 2.2, y: 2.0, width: size.width - 4.4, height: size.height - 4.0)
            ctx.stroke(Path(roundedRect: outer, cornerRadius: 2.8), with: .color(color), style: alignStrokeStyle(1.4))

            var bar = Path()
            bar.move(to: CGPoint(x: 2.2, y: size.height - 6.6))
            bar.addLine(to: CGPoint(x: size.width - 2.2, y: size.height - 6.6))
            // Signature tick on bottom frame strip
            bar.move(to: CGPoint(x: 5.0, y: size.height - 4.3))
            bar.addLine(to: CGPoint(x: 9.6, y: size.height - 4.3))
            ctx.stroke(bar, with: .color(color), style: alignStrokeStyle(1.3))

            let badge = Path(ellipseIn: CGRect(x: size.width - 6.8, y: size.height - 5.2, width: 1.9, height: 1.9))
            ctx.fill(badge, with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignCompositionRuleIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let frame = CGRect(x: 2.2, y: 2.8, width: size.width - 4.4, height: size.height - 5.6)
            ctx.stroke(Path(roundedRect: frame, cornerRadius: 2.8), with: .color(color), style: alignStrokeStyle(1.4))

            let gx = frame.minX + frame.width * 0.618
            let gy = frame.minY + frame.height * 0.382
            var lines = Path()
            lines.move(to: CGPoint(x: gx, y: frame.minY))
            lines.addLine(to: CGPoint(x: gx, y: frame.maxY))
            lines.move(to: CGPoint(x: frame.minX, y: gy))
            lines.addLine(to: CGPoint(x: frame.maxX, y: gy))
            ctx.stroke(lines, with: .color(color.opacity(0.68)), style: alignStrokeStyle(1.1))

            let dot = Path(ellipseIn: CGRect(x: gx - 1.7, y: gy - 1.7, width: 3.4, height: 3.4))
            ctx.fill(dot, with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignAutoCaptureIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.5
            let cy = size.height * 0.5
            let r: CGFloat = 7.4

            ctx.stroke(
                Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)),
                with: .color(color),
                style: alignStrokeStyle(1.4)
            )
            let innerR: CGFloat = 3.0
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2)),
                with: .color(color)
            )
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignGuidanceRayIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            var line = Path()
            line.move(to: CGPoint(x: 4.5, y: size.height - 4.5))
            line.addLine(to: CGPoint(x: size.width - 4.5, y: 4.5))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [2.5, 2.5]))

            var head = Path()
            head.move(to: CGPoint(x: size.width - 9.0, y: 4.2))
            head.addLine(to: CGPoint(x: size.width - 4.2, y: 4.2))
            head.addLine(to: CGPoint(x: size.width - 4.2, y: 9.0))
            ctx.stroke(head, with: .color(color), style: alignStrokeStyle(1.4))

            let origin = Path(ellipseIn: CGRect(x: 2.8, y: size.height - 6.2, width: 3.4, height: 3.4))
            ctx.fill(origin, with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignAIEngineIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let die = CGRect(x: 5.0, y: 5.0, width: size.width - 10.0, height: size.height - 10.0)
            ctx.stroke(Path(roundedRect: die, cornerRadius: 2.4), with: .color(color), style: alignStrokeStyle(1.4))

            var pins = Path()
            let ticks: [CGFloat] = [7.8, 12.2]
            for t in ticks {
                pins.move(to: CGPoint(x: t, y: 2.2)); pins.addLine(to: CGPoint(x: t, y: 4.8))
                pins.move(to: CGPoint(x: t, y: size.height - 4.8)); pins.addLine(to: CGPoint(x: t, y: size.height - 2.2))
                pins.move(to: CGPoint(x: 2.2, y: t)); pins.addLine(to: CGPoint(x: 4.8, y: t))
                pins.move(to: CGPoint(x: size.width - 4.8, y: t)); pins.addLine(to: CGPoint(x: size.width - 2.2, y: t))
            }
            ctx.stroke(pins, with: .color(color), style: alignStrokeStyle(1.3))

            let core = CGRect(x: 8.4, y: 8.4, width: 3.2, height: 3.2)
            ctx.fill(Path(roundedRect: core, cornerRadius: 0.8), with: .color(color))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignFeedbackIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            var pen = Path()
            // Minimalist slanted pencil matching Kapi Cam Feedback row
            pen.move(to: CGPoint(x: 4.2, y: 15.8))
            pen.addLine(to: CGPoint(x: 5.2, y: 11.4))
            pen.addLine(to: CGPoint(x: 13.4, y: 3.2))
            pen.addLine(to: CGPoint(x: 16.8, y: 6.6))
            pen.addLine(to: CGPoint(x: 8.6, y: 14.8))
            pen.closeSubpath()

            pen.move(to: CGPoint(x: 3.4, y: 17.4))
            pen.addLine(to: CGPoint(x: 16.6, y: 17.4))
            ctx.stroke(pen, with: .color(color), style: alignStrokeStyle(1.35))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignDonateCupIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            var cup = Path()
            // Minimalist cup body
            cup.move(to: CGPoint(x: 3.6, y: 6.2))
            cup.addLine(to: CGPoint(x: 13.8, y: 6.2))
            cup.addLine(to: CGPoint(x: 13.8, y: 11.8))
            cup.addQuadCurve(to: CGPoint(x: 10.6, y: 15.2), control: CGPoint(x: 13.8, y: 15.2))
            cup.addLine(to: CGPoint(x: 6.8, y: 15.2))
            cup.addQuadCurve(to: CGPoint(x: 3.6, y: 11.8), control: CGPoint(x: 3.6, y: 15.2))
            cup.closeSubpath()

            // Handle
            cup.move(to: CGPoint(x: 13.8, y: 7.8))
            cup.addLine(to: CGPoint(x: 15.6, y: 7.8))
            cup.addQuadCurve(to: CGPoint(x: 17.0, y: 9.6), control: CGPoint(x: 17.0, y: 7.8))
            cup.addQuadCurve(to: CGPoint(x: 15.4, y: 11.6), control: CGPoint(x: 17.0, y: 11.6))
            cup.addLine(to: CGPoint(x: 13.8, y: 11.6))

            // Minimalist saucer line
            cup.move(to: CGPoint(x: 3.0, y: 17.4))
            cup.addLine(to: CGPoint(x: 15.4, y: 17.4))

            ctx.stroke(cup, with: .color(color), style: alignStrokeStyle(1.4))
        }
        .frame(width: 20, height: 20)
    }
}

public struct AlignAboutIcon: View {
    let color: Color
    public init(color: Color = .white) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            let box = CGRect(x: 2.4, y: 2.4, width: size.width - 4.8, height: size.height - 4.8)
            ctx.stroke(Path(roundedRect: box, cornerRadius: 4.2), with: .color(color), style: alignStrokeStyle(1.4))

            let dot = Path(ellipseIn: CGRect(x: size.width * 0.5 - 0.95, y: 5.8, width: 1.9, height: 1.9))
            ctx.fill(dot, with: .color(color))

            var stem = Path()
            stem.move(to: CGPoint(x: size.width * 0.5, y: 9.4))
            stem.addLine(to: CGPoint(x: size.width * 0.5, y: 14.2))
            ctx.stroke(stem, with: .color(color), style: alignStrokeStyle(1.45))
        }
        .frame(width: 20, height: 20)
    }
}

/// Thin right disclosure chevron matching clean native list styling
public struct AlignCleanChevron: View {
    let color: Color
    public init(color: Color = Color.white.opacity(0.45)) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 4.5, y: 2.5))
            p.addLine(to: CGPoint(x: 9.8, y: size.height * 0.5))
            p.addLine(to: CGPoint(x: 4.5, y: size.height - 2.5))
            ctx.stroke(p, with: .color(color), style: alignStrokeStyle(1.45))
        }
        .frame(width: 14, height: 14)
    }
}

/// Circular matte-dark back/close button matching modern studio camera settings chrome
public struct AlignCircularBackButton: View {
    let isCloseIcon: Bool
    let action: () -> Void

    public init(isCloseIcon: Bool = false, action: @escaping () -> Void) {
        self.isCloseIcon = isCloseIcon
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.09))
                    .frame(width: 36, height: 36)

                Canvas { ctx, size in
                    var p = Path()
                    if isCloseIcon {
                        let d: CGFloat = 4.6
                        let cx = size.width * 0.5
                        let cy = size.height * 0.5
                        p.move(to: CGPoint(x: cx - d, y: cy - d))
                        p.addLine(to: CGPoint(x: cx + d, y: cy + d))
                        p.move(to: CGPoint(x: cx + d, y: cy - d))
                        p.addLine(to: CGPoint(x: cx - d, y: cy + d))
                    } else {
                        p.move(to: CGPoint(x: 11.2, y: 4.2))
                        p.addLine(to: CGPoint(x: 5.8, y: size.height * 0.5))
                        p.addLine(to: CGPoint(x: 11.2, y: size.height - 4.2))
                    }
                    ctx.stroke(p, with: .color(.white.opacity(0.92)), style: alignStrokeStyle(1.6))
                }
                .frame(width: 18, height: 18)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
